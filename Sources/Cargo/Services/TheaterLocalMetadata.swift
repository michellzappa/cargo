import Foundation

/// Title, description and year that a video file carries in its container tags (ffprobe `format.tags`).
struct TheaterContainerTags: Equatable, Sendable {
    var title: String?
    var overview: String?
    var year: Int?

    static let maximumTitleLength = 200
    static let maximumOverviewLength = 1000

    init(title: String? = nil, overview: String? = nil, year: Int? = nil) {
        self.title = title
        self.overview = overview
        self.year = year
    }

    /// Reads the tag dictionary of `format.tags`. Tag names differ in case between containers.
    /// `comment` and `description` both fill the overview (`description` first). The year comes from
    /// `date`, `year` or `creation_time`. A value that is empty after trimming is nil.
    init(formatTags: [String: Any]?) {
        var tags: [String: String] = [:]
        for (key, value) in formatTags ?? [:] {
            if let text = value as? String { tags[key.lowercased()] = text }
        }
        func clean(_ text: String?, limit: Int) -> String? {
            guard let text else { return nil }
            let scalars = text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) || $0 == "\n" }
            let trimmed = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : String(trimmed.prefix(limit))
        }
        self.title = clean(tags["title"], limit: Self.maximumTitleLength)
        self.overview = clean(tags["description"] ?? tags["comment"] ?? tags["synopsis"], limit: Self.maximumOverviewLength)
        self.year = ["date", "year", "creation_time"]
            .compactMap { tags[$0] }
            .compactMap { Self.year(from: $0) }
            .first
    }

    /// The first four digits of a date such as `2019`, `2019-04-02` or `2019-04-02T10:00:00Z`.
    static func year(from text: String) -> Int? {
        let digits = text.trimmingCharacters(in: .whitespaces).prefix(4)
        guard digits.count == 4, let year = Int(digits), (1888...2100).contains(year) else { return nil }
        return year
    }
}

/// The Theater metadata and artwork precedence of ADR 0004 (#395):
/// 1. user-entered overrides, 2. Library metadata, 3. container tags and sidecar artwork,
/// 4. a frame of the video, 5. no automatic TMDB guess for a file outside the Library.
/// Each step fills only what the steps before it left empty.
enum TheaterLocalMetadata {
    /// The share fields the container tags can fill.
    struct Fields: Equatable, Sendable {
        var title: String
        var overview: String?
        var year: Int?
    }

    /// Step 3: fills the title only while it is the file name fallback (`titleIsDefault`), and fills the
    /// overview and the year only while they are empty.
    static func filled(_ fields: Fields, with tags: TheaterContainerTags, titleIsDefault: Bool) -> Fields {
        var result = fields
        if titleIsDefault, let title = tags.title { result.title = title }
        if result.overview?.isEmpty != false, let overview = tags.overview { result.overview = overview }
        if result.year == nil, let year = tags.year { result.year = year }
        return result
    }

    // MARK: - Artwork next to the video

    static let artworkExtensions = ["jpg", "jpeg", "png"]
    /// Shared names for a folder, after the file's own `<stem>.jpg`.
    static let folderArtworkNames = ["poster", "cover"]
    static let maximumArtworkBytes = 8 * 1024 * 1024

    /// File names to try beside a video, best first: `<stem>.jpg|jpeg|png`, then `poster.*`, then `cover.*`.
    /// `videoStem` is nil for a shared folder above the video: only `poster.*` and `cover.*` count there.
    static func artworkFileNames(videoStem: String?) -> [String] {
        ((videoStem.map { [$0] } ?? []) + folderArtworkNames).flatMap { base in artworkExtensions.map { "\(base).\($0)" } }
    }

    /// The folders to look in, best first: the video's folder, then the shared folder of a collection.
    /// A collection root only counts when it is the video's folder or above it.
    static func artworkFolders(video: URL, collectionRoot: URL?) -> [URL] {
        let folder = video.deletingLastPathComponent()
        var folders = [folder]
        if let root = collectionRoot, TheaterPathPolicy.isInside(folder, root: root),
           TheaterPathPolicy.resolved(root) != TheaterPathPolicy.resolved(folder) {
            folders.append(root)
        }
        return folders
    }

    /// The image type of the bytes: JPEG or PNG. Nil for anything else, so a renamed file never serves.
    static func imageContentType(of data: Data) -> String? {
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        return nil
    }

    struct Artwork: Sendable {
        let data: Data
        let contentType: String
    }

    /// Step 3: image files beside the video. A symlink that leaves the folder is not read.
    nonisolated static func sidecarArtwork(video: URL, collectionRoot: URL?) -> Artwork? {
        let fileManager = FileManager.default
        for folder in artworkFolders(video: video, collectionRoot: collectionRoot) {
            let ownFolder = folder == video.deletingLastPathComponent()
            let stem = ownFolder ? video.deletingPathExtension().lastPathComponent : nil
            for name in artworkFileNames(videoStem: stem) {
                let candidate = folder.appendingPathComponent(name)
                guard fileManager.fileExists(atPath: candidate.path),
                      TheaterPathPolicy.isInside(candidate, root: folder),
                      let values = try? TheaterPathPolicy.resolved(candidate).resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                      values.isRegularFile == true, let size = values.fileSize,
                      size > 0, size <= maximumArtworkBytes,
                      let data = try? Data(contentsOf: TheaterPathPolicy.resolved(candidate)),
                      let type = imageContentType(of: data) else { continue }
                return Artwork(data: data, contentType: type)
            }
        }
        return nil
    }

    /// Step 3: the cover picture inside the container (an attached picture stream).
    nonisolated static func embeddedCover(video: URL, streamIndex: Int?) -> Artwork? {
        guard let streamIndex, let ffmpeg = TheaterMediaEngine.ffmpegPath() else { return nil }
        let process = Process()
        let stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = [
            "-hide_banner", "-loglevel", "error", "-i", video.path, "-map", "0:\(streamIndex)",
            "-frames:v", "1", "-c", "copy", "-f", "image2pipe", "pipe:1"
        ]
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: killer)
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        killer.cancel()
        guard process.terminationStatus == 0, !data.isEmpty, data.count <= maximumArtworkBytes,
              let type = imageContentType(of: data) else { return nil }
        return Artwork(data: data, contentType: type)
    }

    /// Steps 3 and 4 for one video: a sidecar image, then the embedded cover, then a frame of the video
    /// (`CargoLocalVideoArt`). `makeFrame` false skips the frame, which can take seconds on first use.
    static func artwork(
        video: URL, collectionRoot: URL?, coverStreamIndex: Int?, makeFrame: Bool
    ) async -> Artwork? {
        let local = await Task.detached(priority: .utility) {
            sidecarArtwork(video: video, collectionRoot: collectionRoot)
                ?? embeddedCover(video: video, streamIndex: coverStreamIndex)
        }.value
        if let local { return local }
        let file = CargoLocalVideoArt.File(path: video.path, url: video)
        let frame: URL?
        if let cached = CargoLocalVideoArt.shared.fileURL(forPath: video.path) {
            frame = cached
        } else if makeFrame {
            frame = await CargoLocalVideoArt.shared.ensureThumbnail(for: file)
        } else {
            frame = nil
        }
        guard let frame, let data = try? Data(contentsOf: frame),
              data.count <= maximumArtworkBytes, let type = imageContentType(of: data) else { return nil }
        return Artwork(data: data, contentType: type)
    }
}
