import CargoRemoteKit
import Foundation

// The YouTube downloader (#245): it runs yt-dlp as a child process. This file holds the pure rules (arguments,
// progress lines, refusals, failure text) and the process runner. `CargoCoordinator+YouTubeDownload.swift`
// holds the job queue and the moves into the library.

/// What `yt-dlp -J` says about one video. Only the fields Cargo reads.
struct YouTubeVideoInfo: Decodable, Equatable, Sendable {
    let id: String
    let title: String
    let channel: String?
    let uploader: String?
    let channelID: String?
    let uploadDate: String?
    let duration: Double?
    let description: String?
    let liveStatus: String?
    let availability: String?

    private enum CodingKeys: String, CodingKey {
        case id, title, channel, uploader, duration, description, availability
        case channelID = "channel_id"
        case uploadDate = "upload_date"
        case liveStatus = "live_status"
    }

    var channelName: String {
        [channel, uploader].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
            ?? "Unknown channel"
    }

    var durationSeconds: Int? { duration.flatMap { $0.isFinite && $0 >= 0 ? Int($0) : nil } }

    static func decode(_ data: Data) throws -> YouTubeVideoInfo {
        try JSONDecoder().decode(YouTubeVideoInfo.self, from: data)
    }

    var sidecar: CargoVideoSidecar {
        CargoVideoSidecar(
            videoID: id, title: title, channel: channelName, channelID: channelID,
            uploadDate: CargoVideoNaming.isoDate(fromYtDlp: uploadDate), durationSeconds: durationSeconds,
            description: description
        )
    }
}

/// The progress of one yt-dlp run. yt-dlp downloads video and audio as two files, and each prints its own
/// 0 to 100 percent. The tracker joins them into one fraction that only grows.
struct YouTubeProgress: Equatable, Sendable {
    private(set) var fraction: Double = 0
    private var phases = 2
    private var phase = -1

    private static let percent = try! NSRegularExpression(pattern: #"^\[download\]\s+(\d+(?:\.\d+)?)%"#)
    private static let formats = try! NSRegularExpression(pattern: #"Downloading \d+ format\(s\):\s*(\S+)"#)

    /// Reads one output line. Returns true when the fraction changed.
    @discardableResult
    mutating func feed(_ line: String) -> Bool {
        let range = NSRange(line.startIndex..., in: line)
        if let match = Self.formats.firstMatch(in: line, range: range), let formatRange = Range(match.range(at: 1), in: line) {
            phases = max(1, line[formatRange].split(separator: "+").count)
            return false
        }
        if line.hasPrefix("[download] Destination:") {
            phase += 1
            return false
        }
        guard let match = Self.percent.firstMatch(in: line, range: range),
              let numberRange = Range(match.range(at: 1), in: line),
              let value = Double(line[numberRange]) else { return false }
        let done = (Double(max(phase, 0)) + min(max(value, 0), 100) / 100) / Double(phases)
        // 1 means "finished". Only the finished job reports it, after the files are in the shelf.
        let next = min(max(fraction, done), 0.99)
        guard next != fraction else { return false }
        fraction = next
        return true
    }
}

/// How a failed yt-dlp run reads to the person.
struct YouTubeFailure: Error, Equatable, Sendable {
    let message: String
    /// The text says that an old yt-dlp is the likely cause. The resident also posts a notification.
    let needsUpgrade: Bool
}

enum YouTubeDownloadRules {
    static let upgradeHint = "Run brew upgrade yt-dlp, then try again."

    static func watchURL(videoID: String) -> String { "https://www.youtube.com/watch?v=\(videoID)" }

    /// H.264 up to 1080p plus AAC, joined into MP4. Without an H.264 stream: the best MP4.
    static let format = "bv*[vcodec^=avc1][height<=1080]+ba[ext=m4a]/b[ext=mp4]/b"

    /// Arguments for the metadata run. It downloads nothing.
    static func infoArguments(videoID: String) -> [String] {
        ["-J", "--no-playlist", "--no-warnings", "--", watchURL(videoID: videoID)]
    }

    /// Arguments for the download run. Cargo never passes cookies, so there is no cookie option here.
    /// `directory` is the staging folder of this job. The files get the video ID as their name.
    static func downloadArguments(
        videoID: String, directory: URL, ffmpegDirectory: String, captionLanguages: [String] = []
    ) -> [String] {
        // Captions (#307): manual first, auto captions as the fallback, as SRT beside the video. A caption that
        // YouTube refuses is a warning in yt-dlp, so it never fails the download.
        let captions: [String] = captionLanguages.isEmpty ? [] : [
            "--write-subs", "--write-auto-subs", "--sub-langs", captionLanguages.joined(separator: ","),
            "--sub-format", "srt/vtt/best", "--convert-subs", "srt"
        ]
        return [
            "-f", format,
            "--merge-output-format", "mp4",
            "--ffmpeg-location", ffmpegDirectory,
            "--no-playlist",
            "--write-thumbnail", "--convert-thumbnails", "jpg"
        ] + captions + [
            "--newline", "--progress", "--no-colors",
            "-o", directory.appendingPathComponent("%(id)s.%(ext)s").path,
            "--", watchURL(videoID: videoID)
        ]
    }

    /// The caption languages of the subtitle setting (`en` or `en, nl`). Only letters, digits and a hyphen pass,
    /// so a setting never adds a yt-dlp option. Empty when the setting is empty.
    static func captionLanguages(fromSetting setting: String) -> [String] {
        let parts = setting.split(whereSeparator: { ",; ".contains($0) }).map { String($0).lowercased() }
        let valid = parts.filter { part in
            !part.isEmpty && part.count <= 12 && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
                && !part.hasPrefix("-")
        }
        var seen = Set<String>()
        return valid.filter { seen.insert($0).inserted }
    }

    /// The environment of the child. deno and ffmpeg sit on its PATH, so yt-dlp finds them.
    static func environment(
        base: [String: String] = ProcessInfo.processInfo.environment, denoDirectory: String, ffmpegDirectory: String
    ) -> [String: String] {
        var environment = base
        var directories = [denoDirectory, ffmpegDirectory]
        directories += (base["PATH"] ?? "/usr/bin:/bin").split(separator: ":").map(String.init)
        var seen = Set<String>()
        environment["PATH"] = directories.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ":")
        return environment
    }

    /// The reason to refuse a video before any download, or nil. Cargo downloads finished, public videos.
    static func refusal(for info: YouTubeVideoInfo) -> String? {
        switch info.liveStatus {
        case "is_live": return "This video is a live stream. Cargo downloads finished videos only."
        case "is_upcoming": return "This video has not started yet. Cargo downloads finished videos only."
        default: break
        }
        switch info.availability {
        case "subscriber_only": return "This video is for channel members only. Cargo cannot download it."
        case "needs_auth": return "This video needs a YouTube login. Cargo never uses browser cookies, so it cannot download it."
        case "premium_only": return "This video needs YouTube Premium. Cargo cannot download it."
        default: return nil
        }
    }

    /// The failure of a yt-dlp run that did not end with status 0, from the end of its error output.
    static func failure(errorOutput: String) -> YouTubeFailure {
        let lines = errorOutput.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let detail = lines.last { $0.hasPrefix("ERROR:") } ?? lines.last ?? "yt-dlp stopped with no message."
        let text = detail.hasPrefix("ERROR:") ? String(detail.dropFirst(6)).trimmingCharacters(in: .whitespaces) : detail
        let short = text.count > 240 ? String(text.prefix(240)) + "..." : text
        let lower = errorOutput.lowercased()
        // An age check also says "Sign in". It is not a stale yt-dlp, so it comes first.
        if lower.contains("confirm your age") || lower.contains("age-restricted") || lower.contains("age restricted") {
            return YouTubeFailure(
                message: "This video is age-restricted and needs a login. Cargo never uses browser cookies, so it cannot download it.",
                needsUpgrade: false
            )
        }
        let staleMarkers = ["unable to extract", "extractor", "signature", "nsig", "sign in", "http error 403", "403: forbidden"]
        if staleMarkers.contains(where: { lower.contains($0) }) {
            return YouTubeFailure(message: "yt-dlp could not read this video (\(short)). \(upgradeHint)", needsUpgrade: true)
        }
        return YouTubeFailure(message: "yt-dlp failed: \(short)", needsUpgrade: false)
    }
}

/// Joins the output lines of a run into progress, and reports each change. The pipe handler calls it on a
/// background thread, so the state sits behind a lock.
final class YouTubeProgressTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var progress = YouTubeProgress()
    private let publish: @Sendable (Double) -> Void

    init(publish: @escaping @Sendable (Double) -> Void) {
        self.publish = publish
    }

    func feed(_ line: String) {
        lock.lock()
        let changed = progress.feed(line)
        let fraction = progress.fraction
        lock.unlock()
        if changed { publish(fraction) }
    }
}

/// Moves the finished files of one job from the staging folder into the shelf.
enum YouTubeShelfWriter {
    /// Puts `<Title> [<id>].mp4`, its sidecar and its thumbnail under `<folder>/<Channel>/`. It never overwrites.
    /// When a step fails, it removes what it placed, so the shelf keeps nothing of the job. The caller removes the
    /// staging folder. Returns the video file.
    @discardableResult
    static func place(info: YouTubeVideoInfo, staging: URL, root: URL, folder: String) throws -> URL {
        let manager = FileManager.default
        let video = staging.appendingPathComponent("\(info.id).mp4")
        guard manager.fileExists(atPath: video.path) else {
            throw YouTubeFailure(message: "yt-dlp finished but wrote no MP4 file.", needsUpgrade: false)
        }
        let destination = root.appendingPathComponent(
            CargoVideoNaming.relativePath(folder: folder, channel: info.channelName, title: info.title, videoID: info.id)
        )
        let directory = destination.deletingLastPathComponent()
        let sidecarURL = CargoVideoSidecar.url(forVideoAt: destination)
        let imageURL = sidecarURL.deletingLastPathComponent()
            .appendingPathComponent(destination.deletingPathExtension().lastPathComponent + ".jpg")
        guard ![destination, sidecarURL, imageURL].contains(where: { manager.fileExists(atPath: $0.path) }) else {
            throw YouTubeFailure(message: "A file with this name is already on the YouTube shelf. Cargo does not overwrite it.", needsUpgrade: false)
        }
        let createdDirectory = !manager.fileExists(atPath: directory.path)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        var placed: [URL] = []
        do {
            try manager.moveItem(at: video, to: destination)
            placed.append(destination)
            try info.sidecar.encoded().write(to: sidecarURL, options: .withoutOverwriting)
            placed.append(sidecarURL)
            for caption in captionFiles(in: staging, videoID: info.id) {
                let target = directory.appendingPathComponent(
                    destination.deletingPathExtension().lastPathComponent + "." + caption.language + ".srt"
                )
                guard !manager.fileExists(atPath: target.path) else { continue }
                try manager.moveItem(at: caption.url, to: target)
                placed.append(target)
            }
            let thumbnail = staging.appendingPathComponent("\(info.id).jpg")
            if manager.fileExists(atPath: thumbnail.path) {
                try manager.moveItem(at: thumbnail, to: imageURL)
                placed.append(imageURL)
            }
        } catch {
            for url in placed { try? manager.removeItem(at: url) }
            if createdDirectory, (try? manager.contentsOfDirectory(atPath: directory.path))?.isEmpty == true {
                try? manager.removeItem(at: directory)
            }
            throw error
        }
        return destination
    }

    /// The SRT caption files that yt-dlp wrote for a video: `<id>.<language>.srt`. Sorted by language.
    static func captionFiles(in staging: URL, videoID: String) -> [(language: String, url: URL)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? []
        let prefix = videoID + "."
        return names.compactMap { name -> (language: String, url: URL)? in
            guard name.hasPrefix(prefix), name.hasSuffix(".srt") else { return nil }
            let language = String(name.dropFirst(prefix.count).dropLast(4))
            guard !language.isEmpty, !language.contains(".") else { return nil }
            return (language, staging.appendingPathComponent(name))
        }.sorted { $0.language < $1.language }
    }
}

/// The result of one child process run.
struct YouTubeProcessResult: Sendable {
    let status: Int32
    /// The whole standard output. Empty unless the caller asked to keep it.
    let output: Data
    /// The end of the error output.
    let errorOutput: String
}

/// Holds one child process and its pipes. The pipe handlers run on background threads, so the buffers sit behind a lock.
final class YouTubeProcessBox: @unchecked Sendable {
    let process = Process()
    let outPipe = Pipe()
    let errPipe = Pipe()
    private let lock = NSLock()
    private let keepOutput: Bool
    private let onLine: (@Sendable (String) -> Void)?
    private var kept = Data()
    private var partial = Data()
    private var errors = Data()
    private static let errorLimit = 16_384

    init(keepOutput: Bool, onLine: (@Sendable (String) -> Void)?) {
        self.keepOutput = keepOutput
        self.onLine = onLine
    }

    func consumeOutput(_ handle: FileHandle) {
        let data = handle.availableData
        if data.isEmpty { handle.readabilityHandler = nil } else { appendOutput(data) }
    }

    func consumeErrors(_ handle: FileHandle) {
        let data = handle.availableData
        if data.isEmpty { handle.readabilityHandler = nil } else { appendErrors(data) }
    }

    private func appendOutput(_ data: Data) {
        var lines: [String] = []
        lock.lock()
        if keepOutput { kept.append(data) }
        if onLine != nil {
            partial.append(data)
            while let newline = partial.firstIndex(of: 0x0A) {
                let lineData = partial[partial.startIndex..<newline]
                lines.append(String(decoding: lineData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
                partial.removeSubrange(partial.startIndex...newline)
            }
        }
        lock.unlock()
        for line in lines where !line.isEmpty { onLine?(line) }
    }

    private func appendErrors(_ data: Data) {
        lock.lock()
        errors.append(data)
        if errors.count > Self.errorLimit { errors = errors.suffix(Self.errorLimit) }
        lock.unlock()
    }

    /// Reads what is left in the pipes after the process ended.
    func finish() -> YouTubeProcessResult {
        outPipe.fileHandleForReading.readabilityHandler = nil
        errPipe.fileHandleForReading.readabilityHandler = nil
        if let rest = try? outPipe.fileHandleForReading.readToEnd(), !rest.isEmpty { appendOutput(rest) }
        if let rest = try? errPipe.fileHandleForReading.readToEnd(), !rest.isEmpty { appendErrors(rest) }
        lock.lock()
        let last = String(decoding: partial, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        partial.removeAll()
        let output = kept
        let errorText = String(decoding: errors, as: UTF8.self)
        lock.unlock()
        if !last.isEmpty { onLine?(last) }
        return YouTubeProcessResult(status: process.terminationStatus, output: output, errorOutput: errorText)
    }
}

enum YouTubeProcess {
    /// Runs a tool and waits for it, off the main actor. Cancelling the task ends the child.
    nonisolated static func run(
        executable: String, arguments: [String], environment: [String: String],
        keepOutput: Bool = false, onLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> YouTubeProcessResult {
        let box = YouTubeProcessBox(keepOutput: keepOutput, onLine: onLine)
        box.process.executableURL = URL(fileURLWithPath: executable)
        box.process.arguments = arguments
        box.process.environment = environment
        box.process.standardInput = FileHandle.nullDevice
        box.process.standardOutput = box.outPipe
        box.process.standardError = box.errPipe
        box.outPipe.fileHandleForReading.readabilityHandler = { [box] handle in box.consumeOutput(handle) }
        box.errPipe.fileHandleForReading.readabilityHandler = { [box] handle in box.consumeErrors(handle) }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<YouTubeProcessResult, Error>) in
                box.process.terminationHandler = { [box] _ in
                    continuation.resume(returning: box.finish())
                }
                do {
                    try box.process.run()
                } catch {
                    box.outPipe.fileHandleForReading.readabilityHandler = nil
                    box.errPipe.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            if box.process.isRunning { box.process.terminate() }
        }
    }
}

/// `youtube`: downloads a YouTube video with yt-dlp into the YouTube shelf.
@MainActor
struct YouTubeDownloader: CargoDownloader {
    let coordinator: CargoCoordinator
    let id = "youtube"
    let displayName = "YouTube"
    let accepts: Set<CargoAcquisitionKind> = [.youtubeVideo]

    func start(_ ref: CargoAcquisitionRef, title: String?) async throws -> CargoDownloadJob? {
        guard case .youtubeVideo(let videoID) = ref else { throw CargoSourceError.noDownloader(ref.kind) }
        return try coordinator.getYouTubeVideo(id: videoID, title: title)
    }
}
