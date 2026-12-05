import AppKit
import AVFoundation
import CryptoKit
import Foundation

/// Thumbnails and lengths of local videos: files on a video shelf with no YouTube ID, such as the yoga
/// classes on the Practice shelf. YouTube videos keep YouTube's own thumbnail.
///
/// The resident grabs one frame with ffmpeg (AVFoundation when ffmpeg is missing) and reads the length
/// with the file prober. Everything lives in the Caches folder, never on the SSD. A thumbnail's file name is
/// an HMAC of the file's path, size and date with a key only this Mac holds, so the name is the capability:
/// the API serves it without a bearer token, like a playback stream URL.
final class CargoLocalVideoArt: @unchecked Sendable {
    static let shared = CargoLocalVideoArt()

    /// The API path a client loads a thumbnail from. The name follows.
    static let apiPrefix = "/v1/library/thumbnails/"

    struct Entry: Codable, Equatable, Sendable {
        var sizeBytes: Int64
        var modifiedAt: Date
        var durationSeconds: Int?
        /// The file name in the cache folder. Nil when no frame could be read.
        var thumbnail: String?
    }

    /// One local video to look at: its library path and its file.
    struct File: Sendable {
        let path: String
        let url: URL
    }

    private let lock = NSLock()
    private var index: [String: Entry] = [:]
    private var running = false
    private let folder: URL
    private let key: SymmetricKey

    init(folder: URL? = nil) {
        let base = folder ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("app.cargo.Cargo/LocalVideoArt", isDirectory: true)
        self.folder = base
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let keyURL = base.appendingPathComponent("key")
        if let data = try? Data(contentsOf: keyURL), data.count == 32 {
            key = SymmetricKey(data: data)
        } else {
            let fresh = SymmetricKey(size: .bits256)
            let data = fresh.withUnsafeBytes { Data($0) }
            try? data.write(to: keyURL, options: [.atomic])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyURL.path)
            key = fresh
        }
        if let data = try? Data(contentsOf: base.appendingPathComponent("index.json")),
           let saved = try? JSONDecoder().decode([String: Entry].self, from: data) {
            index = saved
        }
    }

    // MARK: - Reading

    func entry(forPath path: String) -> Entry? {
        lock.withLock { index[path] }
    }

    /// The API path of the thumbnail of a library file, or nil when there is none yet.
    func apiPath(forPath path: String) -> String? {
        entry(forPath: path)?.thumbnail.map { Self.apiPrefix + $0 }
    }

    /// The cached thumbnail of a library file on this Mac.
    func fileURL(forPath path: String) -> URL? {
        entry(forPath: path)?.thumbnail.map { folder.appendingPathComponent($0) }
    }

    /// The thumbnail for an API request name. Nil for a name that is not one of ours.
    func fileURL(forThumbnailName name: String) -> URL? {
        guard name.range(of: #"^[0-9a-f]{40}\.jpg$"#, options: .regularExpression) != nil else { return nil }
        let known = lock.withLock { index.values.contains { $0.thumbnail == name } }
        guard known else { return nil }
        let url = folder.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: - Refreshing

    /// Makes the missing thumbnails and lengths, and drops entries of files that are gone.
    /// Returns true when an entry changed. A second call while one runs does nothing.
    func refresh(_ files: [File]) async -> Bool {
        let start = lock.withLock { () -> Bool in
            guard !running else { return false }
            running = true
            return true
        }
        guard start else { return false }
        defer { lock.withLock { running = false } }

        var changed = false
        let live = Set(files.map(\.path))
        let gone = lock.withLock { index.keys.filter { !live.contains($0) } }
        for path in gone {
            let removed = lock.withLock { index.removeValue(forKey: path) }
            if let name = removed?.thumbnail { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
            changed = true
        }

        for file in files {
            guard let values = try? file.url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let size = values.fileSize, let modified = values.contentModificationDate else { continue }
            if let old = entry(forPath: file.path), old.sizeBytes == Int64(size), old.modifiedAt == modified { continue }
            let probe = await CargoFileProber.probe(file.url)
            let duration = probe?.durationSeconds.map { Int($0.rounded()) }
            let name = thumbnailName(path: file.path, size: Int64(size), modified: modified)
            let output = folder.appendingPathComponent(name)
            let made = await Self.makeThumbnail(of: file.url, at: Self.frameTime(duration: duration), to: output)
            let entry = Entry(sizeBytes: Int64(size), modifiedAt: modified, durationSeconds: duration, thumbnail: made ? name : nil)
            let old = lock.withLock { () -> Entry? in
                let old = index[file.path]
                index[file.path] = entry
                return old
            }
            if let oldName = old?.thumbnail, oldName != name {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(oldName))
            }
            changed = true
        }
        if changed { save() }
        return changed
    }

    private func save() {
        let snapshot = lock.withLock { index }
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: folder.appendingPathComponent("index.json"), options: [.atomic])
    }

    private func thumbnailName(path: String, size: Int64, modified: Date) -> String {
        let message = Data("\(path)|\(size)|\(modified.timeIntervalSince1970)".utf8)
        let mac = HMAC<Insecure.SHA1>.authenticationCode(for: message, using: key)
        return mac.map { String(format: "%02x", $0) }.joined() + ".jpg"
    }

    /// A frame a quarter in, at most 90 seconds: past a title card, early enough to show the class.
    static func frameTime(duration: Int?) -> Double {
        guard let duration, duration > 0 else { return 10 }
        return min(90, Double(duration) * 0.25)
    }

    private static func makeThumbnail(of source: URL, at seconds: Double, to output: URL) async -> Bool {
        if let ffmpeg = TheaterMediaEngine.ffmpegPath() {
            let ok = await Task.detached(priority: .utility) {
                runFFmpeg(executable: ffmpeg, source: source, seconds: seconds, output: output)
            }.value
            if ok { return true }
        }
        return await frameWithAVFoundation(of: source, at: seconds, to: output)
    }

    private static func runFFmpeg(executable: String, source: URL, seconds: Double, output: URL) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = [
            "-hide_banner", "-loglevel", "error", "-ss", String(format: "%.1f", seconds), "-i", source.path,
            "-frames:v", "1", "-vf", "scale=640:-2", "-q:v", "4", "-y", output.path
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: killer)
        process.waitUntilExit()
        killer.cancel()
        return process.terminationStatus == 0 && FileManager.default.fileExists(atPath: output.path)
    }

    private static func frameWithAVFoundation(of source: URL, at seconds: Double, to output: URL) async -> Bool {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: source))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        guard let (image, _) = try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)) else {
            return false
        }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let data = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else { return false }
        return (try? data.write(to: output, options: [.atomic])) != nil
    }
}
