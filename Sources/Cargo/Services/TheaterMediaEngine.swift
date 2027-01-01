import CryptoKit
import CargoRemoteKit
import Foundation
import os

/// Converts SubRip (`.srt`) subtitles into browser-ready WebVTT (`.vtt`).
enum TheaterSubtitleConverter {
    static func srtToWebVTT(_ data: Data) -> Data {
        let text = decodeText(data)
        let normalized = text
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        if normalized.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("WEBVTT") {
            return Data(normalized.utf8)
        }

        var lines: [String] = ["WEBVTT", ""]
        let blocks = normalized.components(separatedBy: "\n\n")
        for block in blocks {
            let rawLines = block
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map(String.init)
                .drop(while: { $0.trimmingCharacters(in: .whitespaces).isEmpty })
            guard !rawLines.isEmpty else { continue }
            var remaining = Array(rawLines)
            // Drop numeric SRT cue index if present.
            if remaining.count >= 2,
               remaining[0].trimmingCharacters(in: .whitespaces).allSatisfy(\.isNumber),
               remaining[1].contains("-->") {
                remaining.removeFirst()
            }
            guard let timing = remaining.first, timing.contains("-->") else { continue }
            lines.append(convertTimingLine(timing))
            for cueLine in remaining.dropFirst() {
                lines.append(cueLine)
            }
            lines.append("")
        }
        return Data(lines.joined(separator: "\n").utf8)
    }

    private static func convertTimingLine(_ line: String) -> String {
        // SRT uses commas for milliseconds: 00:01:23,456 --> 00:01:25,789
        // WebVTT requires periods: 00:01:23.456 --> 00:01:25.789
        let parts = line.components(separatedBy: "-->")
        guard parts.count == 2 else { return line }
        let start = normalizeTimestamp(parts[0])
        let end = normalizeTimestamp(parts[1])
        return "\(start) --> \(end)"
    }

    private static func normalizeTimestamp(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        // Preserve any trailing cue settings on the end timestamp.
        let tokens = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard let timeToken = tokens.first else { return trimmed }
        var time = String(timeToken).replacingOccurrences(of: ",", with: ".")
        // Ensure HH:MM:SS.mmm has two-digit components where needed.
        if time.split(separator: ":").count == 2 {
            time = "00:" + time
        }
        if tokens.count == 2 {
            return "\(time) \(tokens[1])"
        }
        return time
    }

    private static func decodeText(_ data: Data) -> String {
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        if let utf16 = String(data: data, encoding: .utf16) { return utf16 }
        if let cp1252 = String(data: data, encoding: .windowsCP1252) { return cp1252 }
        if let latin1 = String(data: data, encoding: .isoLatin1) { return latin1 }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Probes media files, discovers sidecar/embedded subtitles, and runs on-demand
/// `ffmpeg` HLS remuxing/transcoding for MKV and non-web codecs.
actor TheaterMediaEngine {
    static let shared = TheaterMediaEngine()

    private let logger = Logger(subsystem: "app.cargo.Cargo", category: "theater-media")

    private struct CachedProbe {
        let mtime: Date
        let size: Int64
        let probe: TheaterMediaProbe
    }

    private final class ActiveHLSSession: @unchecked Sendable {
        let token: String
        let directory: URL
        let process: Process
        /// Index of the first segment this ffmpeg run writes.
        let startSegment: Int
        let usesHardwareEncoder: Bool
        private(set) var lastTouched: Date
        private(set) var isSuspended = false
        var finished: Bool = false

        init(token: String, directory: URL, process: Process, startSegment: Int, usesHardwareEncoder: Bool) {
            self.token = token
            self.directory = directory
            self.process = process
            self.startSegment = startSegment
            self.usesHardwareEncoder = usesHardwareEncoder
            self.lastTouched = Date()
        }

        /// A screen asked for this stream: a suspended run goes on.
        func touch() {
            lastTouched = Date()
            resume()
        }

        /// The run keeps its place and uses no CPU until the next `touch`.
        func suspend() -> Bool {
            guard !isSuspended, process.isRunning, process.suspend() else { return false }
            isSuspended = true
            return true
        }

        /// A suspended process does not handle `terminate`, so it resumes first.
        func stop() {
            resume()
            if process.isRunning { process.terminate() }
        }

        private func resume() {
            if isSuspended, process.resume() { isSuspended = false }
        }
    }

    /// Where the browser player gets the bytes for one video file.
    enum StreamState: Sendable, Equatable {
        /// The original file already plays in a browser and starts fast. No copy is made.
        case original
        /// One shared, streamlined MP4 copy (faststart) exists for this file.
        case ready(URL)
        case preparing
        case failed
    }

    private var preparing: [String: Task<URL?, Never>] = [:]
    private var failedStreams: Set<String> = []

    private var probeCache: [String: CachedProbe] = [:]
    private var hlsSessions: [String: ActiveHLSSession] = [:]
    /// How long a run goes on after the last request. A player that died without
    /// closing would leave ffmpeg converting to the end of the file.
    private let idleLimit: Duration
    private var idleWatch: Task<Void, Never>?
    /// A fixed cache folder (tests). Nil in the app: the cache follows the library root.
    private let fixedCacheRoot: URL?
    /// The library root that the coordinator set last.
    private var libraryRoot: URL?
    private var lastUnavailableReason: String?

    init(cacheRoot: URL? = nil, idleLimit: Duration = .seconds(60)) {
        self.fixedCacheRoot = cacheRoot
        self.idleLimit = idleLimit
    }

    // MARK: - Cache location

    /// The hidden cache folder at the library root. The library scan and the
    /// other library walkers skip hidden folders.
    nonisolated static let libraryCacheFolderName = ".cargo-cache"

    /// `<libraryRoot>/.cargo-cache/theater`: MP4 copies, HLS segment folders and
    /// subtitle files of Theater links and of Apple TV and iPhone playback sessions.
    nonisolated static func cacheRoot(inLibrary root: URL) -> URL {
        libraryCacheFolder("theater", inLibrary: root)
    }

    /// `<libraryRoot>/.cargo-cache/<name>`. Every cache that moved to the library volume uses it.
    nonisolated static func libraryCacheFolder(_ name: String, inLibrary root: URL) -> URL {
        root.appendingPathComponent(libraryCacheFolderName, isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
    }

    /// True when the library folder exists now. False for an unmounted volume.
    nonisolated static func libraryFolderIsMounted(_ root: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// The folder on the internal disk that older builds used.
    nonisolated static var legacyCacheRoot: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Cargo/theater", isDirectory: true)
    }

    /// The coordinator calls this when it resolves, changes or clears the library root.
    func setLibraryRoot(_ root: URL?) {
        guard root != libraryRoot else { return }
        libraryRoot = root
        lastUnavailableReason = nil
        if let root {
            logger.info("theater cache root \(Self.cacheRoot(inLibrary: root).path, privacy: .public)")
        }
    }

    /// The cache folder now. Nil when no library root is set or its volume is
    /// not mounted. Cargo never falls back to the internal disk: the media is
    /// on the library volume, so nothing could play anyway.
    func currentCacheRoot() -> URL? {
        if let fixedCacheRoot { return fixedCacheRoot }
        guard let libraryRoot else {
            noteCacheUnavailable("no library folder is set")
            return nil
        }
        guard Self.libraryFolderIsMounted(libraryRoot) else {
            noteCacheUnavailable("the library folder \(libraryRoot.path) is not mounted")
            return nil
        }
        lastUnavailableReason = nil
        return Self.cacheRoot(inLibrary: libraryRoot)
    }

    /// Logs once for each new reason, so a player that asks for segments does not flood the log.
    private func noteCacheUnavailable(_ reason: String) {
        guard reason != lastUnavailableReason else { return }
        lastUnavailableReason = reason
        logger.error("theater cache unavailable: \(reason, privacy: .public). Copies and HLS segments fail until the library volume is back.")
    }

    /// Bytes on disk of a folder and everything in it. Zero when it does not exist.
    nonisolated static func allocatedSize(of folder: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: Set(keys))
            total += Int64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? 0)
        }
        return total
    }

    /// Deletes the old cache folder on the internal disk. Its copies rebuild on
    /// demand on the library volume. Returns the bytes freed, or nil when the folder was not there.
    nonisolated static func removeLegacyCache() -> Int64? {
        removeFolder(legacyCacheRoot)
    }

    /// Deletes a folder and returns the bytes freed, or nil when the folder was not there.
    nonisolated static func removeFolder(_ folder: URL?) -> Int64? {
        guard let folder, FileManager.default.fileExists(atPath: folder.path) else { return nil }
        let bytes = allocatedSize(of: folder)
        try? FileManager.default.removeItem(at: folder)
        return bytes
    }

    // MARK: - Video item discovery (single file or series/folder)

    private nonisolated static let videoExtensions: Set<String> = [
        "avi", "m4v", "mkv", "mov", "mp4", "mpeg", "mpg", "ts", "webm", "wmv"
    ]

    nonisolated static func discoverPlayableItems(at rootURL: URL) -> [TheaterPlayableItem] {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: rootURL.path, isDirectory: &isDirectory) else {
            return []
        }

        if !isDirectory.boolValue {
            let size = Int64((try? rootURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            let ep = LibraryIndex.seasonEpisode(from: rootURL.lastPathComponent)
            return [TheaterPlayableItem(
                index: 0,
                title: rootURL.deletingPathExtension().lastPathComponent,
                season: ep?.0,
                episode: ep?.1,
                fileName: rootURL.lastPathComponent,
                fileURL: rootURL,
                fileSizeBytes: size
            )]
        }

        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: rootURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        struct Candidate {
            let url: URL
            let size: Int64
            let season: Int?
            let episode: Int?
        }

        var candidates: [Candidate] = []
        for case let url as URL in enumerator {
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true,
                  videoExtensions.contains(url.pathExtension.lowercased()),
                  TheaterPathPolicy.isInside(url, root: rootURL) else {
                continue
            }
            let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            let ep = LibraryIndex.seasonEpisode(from: url.lastPathComponent)
            candidates.append(Candidate(url: url, size: size, season: ep?.0, episode: ep?.1))
        }

        candidates.sort { lhs, rhs in
            switch (lhs.season, lhs.episode, rhs.season, rhs.episode) {
            case (let ls?, let le?, let rs?, let re?):
                if ls != rs { return ls < rs }
                if le != re { return le < re }
                return lhs.url.lastPathComponent.localizedStandardCompare(rhs.url.lastPathComponent) == .orderedAscending
            case (_?, _?, nil, _):
                return true
            case (nil, _, _?, _?):
                return false
            default:
                return lhs.url.path.localizedStandardCompare(rhs.url.path) == .orderedAscending
            }
        }

        return candidates.enumerated().map { idx, item in
            let title: String
            if let s = item.season, let e = item.episode {
                title = String(format: "Season %d · Episode %d", s, e)
            } else {
                title = item.url.deletingPathExtension().lastPathComponent
            }
            return TheaterPlayableItem(
                index: idx,
                title: title,
                season: item.season,
                episode: item.episode,
                fileName: item.url.lastPathComponent,
                fileURL: item.url,
                fileSizeBytes: item.size
            )
        }
    }

    // MARK: - Tool discovery

    nonisolated static func ffmpegPath() -> String? {
        executablePath(named: "ffmpeg")
    }

    nonisolated static func ffprobePath() -> String? {
        executablePath(named: "ffprobe")
    }

    /// Finds a tool in the Homebrew folders, `/usr/bin` and `PATH`. Shared by ffmpeg, yt-dlp and deno.
    nonisolated static func executablePath(named name: String) -> String? {
        let candidates = [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "/usr/bin/\(name)"
        ]
        if let hit = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            return hit
        }
        let envPaths = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
        for dir in envPaths {
            let candidate = URL(fileURLWithPath: dir).appendingPathComponent(name).path
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    // MARK: - Probing

    func probe(fileURL: URL) async -> TheaterMediaProbe {
        let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = Int64(values?.fileSize ?? 0)
        let mtime = values?.contentModificationDate ?? .distantPast
        let key = fileURL.path

        if let cached = probeCache[key], cached.mtime == mtime, cached.size == size {
            return cached.probe
        }

        let ext = fileURL.pathExtension.lowercased()
        let fallback = TheaterMediaProbe(
            durationSeconds: nil,
            fileSizeBytes: size,
            containerFormat: ext,
            videoCodec: nil,
            audioCodec: nil,
            audioChannels: nil,
            width: nil,
            height: nil,
            embeddedSubtitles: []
        )

        guard let ffprobe = Self.ffprobePath() else {
            probeCache[key] = CachedProbe(mtime: mtime, size: size, probe: fallback)
            return fallback
        }

        let probed = await Task.detached(priority: .utility) {
            Self.runFFProbe(executable: ffprobe, fileURL: fileURL, fileSize: size) ?? fallback
        }.value

        probeCache[key] = CachedProbe(mtime: mtime, size: size, probe: probed)
        return probed
    }

    /// The sample entry tag from ffprobe `codec_tag_string`. A container
    /// without tags (MKV) reports `[0][0][0][0]`, which is nil here.
    nonisolated static func codecTag(_ raw: String?) -> String? {
        guard let raw = raw?.lowercased(), raw.count == 4,
              raw.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return raw
    }

    /// Bits per sample from the pixel format (`yuv420p10le`, `p010le`), the
    /// profile (`Main 10`) or `bits_per_raw_sample`, in that order.
    nonisolated static func bitDepth(pixelFormat: String?, profile: String?, bitsPerRawSample: String?) -> Int? {
        if let format = pixelFormat?.lowercased() {
            if format.contains("12") { return 12 }
            if format.contains("10") { return 10 }
        }
        if let profile = profile?.lowercased() {
            if profile.contains("12") { return 12 }
            if profile.contains("10") { return 10 }
        }
        if let raw = bitsPerRawSample.flatMap(Int.init), raw > 0 { return raw }
        if let format = pixelFormat?.lowercased(),
           ["yuv420p", "yuvj420p", "nv12", "yuv422p", "yuv444p"].contains(format) { return 8 }
        return nil
    }

    private nonisolated static func runFFProbe(
        executable: String,
        fileURL: URL,
        fileSize: Int64
    ) -> TheaterMediaProbe? {
        let process = Process()
        let stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = [
            "-v", "quiet",
            "-print_format", "json",
            "-show_format",
            "-show_streams",
            fileURL.path
        ]
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0,
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }
            let format = root["format"] as? [String: Any]
            let duration = (format?["duration"] as? String).flatMap(Double.init)
            let streams = root["streams"] as? [[String: Any]] ?? []

            var videoCodec: String?
            var videoCodecTag: String?
            var videoBitDepth: Int?
            var dolbyVisionProfile: Int?
            var dolbyVisionLevel: Int?
            var dolbyVisionCompatibility: Int?
            var videoProfile: String?
            var videoLevel: Int?
            var videoTransfer: String?
            var audioProfile: String?
            var fieldCoded = false
            var width: Int?
            var height: Int?
            var audioCodec: String?
            var audioChannels: Int?
            var audioStreams: [TheaterAudioStream] = []
            var embeddedSubs: [TheaterSubtitleTrack] = []
            var coverStreamIndex: Int?

            let textSubCodecs: Set<String> = ["subrip", "srt", "ass", "ssa", "webvtt", "mov_text", "text"]

            for stream in streams {
                guard let codecType = stream["codec_type"] as? String else { continue }
                let codecName = (stream["codec_name"] as? String)?.lowercased()
                switch codecType {
                case "video":
                    // Skip attached cover-art MJPEG/PNG pictures.
                    let disposition = stream["disposition"] as? [String: Any]
                    if (disposition?["attached_pic"] as? Int) == 1 {
                        if coverStreamIndex == nil { coverStreamIndex = stream["index"] as? Int }
                        continue
                    }
                    if videoCodec == nil {
                        videoCodec = codecName
                        width = stream["width"] as? Int
                        height = stream["height"] as? Int
                        videoCodecTag = Self.codecTag(stream["codec_tag_string"] as? String)
                        videoBitDepth = Self.bitDepth(
                            pixelFormat: stream["pix_fmt"] as? String,
                            profile: stream["profile"] as? String,
                            bitsPerRawSample: stream["bits_per_raw_sample"] as? String
                        )
                        videoProfile = stream["profile"] as? String
                        videoLevel = (stream["level"] as? Int).flatMap { $0 > 0 ? $0 : nil }
                        videoTransfer = stream["color_transfer"] as? String
                        fieldCoded = CargoMediaFacts.isFieldCoded(
                            fieldOrder: stream["field_order"] as? String,
                            fieldRate: stream["r_frame_rate"] as? String,
                            frameRate: stream["avg_frame_rate"] as? String
                        )
                        let sideData = stream["side_data_list"] as? [[String: Any]] ?? []
                        if let record = sideData.first(where: { $0["dv_profile"] is Int }) {
                            dolbyVisionProfile = record["dv_profile"] as? Int
                            dolbyVisionLevel = record["dv_level"] as? Int
                            dolbyVisionCompatibility = record["dv_bl_signal_compatibility_id"] as? Int
                        }
                    }
                case "audio":
                    let audioTags = stream["tags"] as? [String: Any]
                    audioStreams.append(TheaterAudioStream(
                        codec: codecName,
                        channels: stream["channels"] as? Int,
                        profile: stream["profile"] as? String,
                        language: audioTags?["language"] as? String,
                        title: audioTags?["title"] as? String
                    ))
                    if audioCodec == nil {
                        audioCodec = codecName
                        audioChannels = stream["channels"] as? Int
                        audioProfile = stream["profile"] as? String
                    }
                case "subtitle":
                    guard let codecName, textSubCodecs.contains(codecName),
                          let index = stream["index"] as? Int else { continue }
                    let tags = stream["tags"] as? [String: Any]
                    let lang = (tags?["language"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "und"
                    let title = (tags?["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let label = Self.subtitleLabel(language: lang, title: title, fallback: "Embedded #\(embeddedSubs.count + 1)")
                    embeddedSubs.append(TheaterSubtitleTrack(
                        id: "emb-\(index)",
                        label: label,
                        language: Self.isoLanguage(from: lang),
                        source: .embedded,
                        localPath: nil,
                        streamIndex: index,
                        originalExtension: "vtt",
                        detail: "in video",
                        isHearingImpaired: (stream["disposition"] as? [String: Any])?["hearing_impaired"] as? Int == 1
                            || title?.uppercased().contains("SDH") == true
                    ))
                default:
                    break
                }
            }

            return TheaterMediaProbe(
                durationSeconds: duration,
                fileSizeBytes: fileSize,
                containerFormat: fileURL.pathExtension.lowercased(),
                videoCodec: videoCodec,
                audioCodec: audioCodec,
                audioChannels: audioChannels,
                width: width,
                height: height,
                embeddedSubtitles: embeddedSubs,
                containerTags: TheaterContainerTags(formatTags: format?["tags"] as? [String: Any]),
                coverStreamIndex: coverStreamIndex,
                videoCodecTag: videoCodecTag,
                videoBitDepth: videoBitDepth,
                dolbyVisionProfile: dolbyVisionProfile,
                videoProfile: videoProfile,
                videoLevel: videoLevel,
                videoTransfer: videoTransfer,
                dolbyVisionLevel: dolbyVisionLevel,
                dolbyVisionCompatibility: dolbyVisionCompatibility,
                audioProfile: audioProfile,
                audioStreams: audioStreams,
                fieldCoded: fieldCoded
            )
        } catch {
            return nil
        }
    }

    // MARK: - Subtitle discovery and serving

    func subtitleTracks(for fileURL: URL) async -> [TheaterSubtitleTrack] {
        var tracks = Self.discoverSidecarSubtitles(for: fileURL)
        let probed = await probe(fileURL: fileURL)
        tracks.append(contentsOf: probed.embeddedSubtitles)
        return tracks
    }

    /// The subtitle files of a video: beside it and in a Subs folder (`CargoSubtitleFiles`).
    /// Full tracks come before forced ones, and the newest file before the older ones, so a
    /// screen that picks by language takes the one the person downloaded last.
    nonisolated static func discoverSidecarSubtitles(for videoURL: URL) -> [TheaterSubtitleTrack] {
        let directory = videoURL.deletingLastPathComponent()
        let stem = videoURL.deletingPathExtension().lastPathComponent
        func contents(_ folder: URL) -> [URL] {
            (try? FileManager.default.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )) ?? []
        }
        let siblings = contents(directory)
        let otherVideos = siblings
            .filter { $0.lastPathComponent != videoURL.lastPathComponent && LibraryOrganizer.isMediaFile(named: $0.lastPathComponent) }
            .map { $0.deletingPathExtension().lastPathComponent }
        let folders = siblings.filter { CargoSubtitleFiles.folderNames.contains($0.lastPathComponent.lowercased()) }
        let matching = (siblings + folders.flatMap(contents)).filter { url in
            CargoSubtitleFiles.extensions.contains(url.pathExtension.lowercased())
                && CargoSubtitleFiles.belongs(
                    subtitle: url.deletingPathExtension().lastPathComponent, toVideo: stem, otherVideos: otherVideos
                )
        }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }

        let found = matching.enumerated().map { index, url in
            let described = CargoSubtitleFiles.describe(subtitle: url.deletingPathExtension().lastPathComponent, video: stem)
            let track = TheaterSubtitleTrack(
                id: "side-\(index)",
                label: CargoSubtitleFiles.languageLabel(described),
                language: described.language,
                source: .sidecar,
                localPath: url.path,
                streamIndex: nil,
                originalExtension: url.pathExtension.lowercased(),
                detail: url.lastPathComponent,
                isHearingImpaired: described.isHearingImpaired
            )
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return (track: track, forced: described.isForced, modified: modified ?? .distantPast)
        }
        return found.sorted { first, second in
            if first.forced != second.forced { return !first.forced }
            return first.modified > second.modified
        }.map(\.track)
    }

    func webVTTData(for track: TheaterSubtitleTrack, videoURL: URL, token: String, itemIndex: Int = 0) async -> Data? {
        switch track.source {
        case .sidecar:
            guard let path = track.localPath,
                  let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
            if track.originalExtension == "vtt" {
                return data
            }
            return TheaterSubtitleConverter.srtToWebVTT(data)

        case .embedded:
            guard let streamIndex = track.streamIndex, let ffmpeg = Self.ffmpegPath() else { return nil }
            guard let shareDir = cacheDirectory(for: token) else { return nil }
            let cached = shareDir.appendingPathComponent("sub-\(itemIndex)-\(streamIndex).vtt")
            if let existing = try? Data(contentsOf: cached), !existing.isEmpty {
                return existing
            }
            try? FileManager.default.createDirectory(at: shareDir, withIntermediateDirectories: true)
            let extracted = await Task.detached(priority: .utility) {
                Self.extractEmbeddedVTT(ffmpeg: ffmpeg, videoURL: videoURL, streamIndex: streamIndex)
            }.value
            if let extracted, !extracted.isEmpty {
                try? extracted.write(to: cached, options: .atomic)
                return extracted
            }
            return nil
        }
    }

    private nonisolated static func extractEmbeddedVTT(
        ffmpeg: String,
        videoURL: URL,
        streamIndex: Int
    ) -> Data? {
        let process = Process()
        let stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = [
            "-v", "error",
            "-i", videoURL.path,
            "-map", "0:\(streamIndex)",
            "-f", "webvtt",
            "pipe:1"
        ]
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? data : nil
        } catch {
            return nil
        }
    }

    private nonisolated static func firstVideoPacketPTS(ffprobe: String, segmentURL: URL) -> Int64? {
        let process = Process()
        let stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: ffprobe)
        process.arguments = [
            "-v", "error",
            "-select_streams", "v:0",
            "-show_packets",
            "-show_entries", "packet=pts",
            "-of", "default=noprint_wrappers=1:nokey=1",
            "-read_intervals", "%+#1",
            segmentURL.path
        ]
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0,
                  let text = String(data: data, encoding: .utf8),
                  let pts = text.split(whereSeparator: \.isNewline)
                    .compactMap({ Int64($0.trimmingCharacters(in: .whitespaces)) }).first else {
                return nil
            }
            let wrap = Int64(1) << 33
            return ((pts % wrap) + wrap) % wrap
        } catch {
            return nil
        }
    }

    // MARK: - One streamlined MP4 per video file (Theater web player)

    /// Stable key for one video file. It uses the file name, size and modified date, not the folder path,
    /// because a share bookmark can resolve to a different path than the one used at creation.
    /// A changed file gets a new key, so a stale copy is never served.
    nonisolated static func streamKey(for fileURL: URL) -> String {
        let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = values?.fileSize ?? 0
        let mtime = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        let digest = SHA256.hash(data: Data("\(fileURL.lastPathComponent)|\(size)|\(mtime)".utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private var streamsRoot: URL? { currentCacheRoot()?.appendingPathComponent("streams", isDirectory: true) }

    private func streamFile(key: String) -> URL? {
        streamsRoot?.appendingPathComponent(key, isDirectory: true).appendingPathComponent("stream.mp4")
    }

    /// Current state of the browser stream for a file. Starts the copy when it is missing.
    func streamState(for videoURL: URL) async -> StreamState {
        let probed = await probe(fileURL: videoURL)
        // ffprobe could not read the file: nothing to convert, serve the bytes as they are.
        if probed.videoCodec == nil && probed.durationSeconds == nil { return .original }
        if probed.isDirectPlayCompatible, Self.hasFastStart(videoURL) {
            return .original
        }
        guard Self.ffmpegPath() != nil else {
            // No ffmpeg: serve the original and let the browser try.
            return .original
        }
        let key = Self.streamKey(for: videoURL)
        // No cache folder: the library volume is gone, so no copy can be made.
        guard let file = streamFile(key: key) else { return .failed }
        if FileManager.default.fileExists(atPath: file.path) { return .ready(file) }
        if failedStreams.contains(key) { return .failed }
        startPreparing(videoURL: videoURL, key: key, output: file, probe: probed)
        return .preparing
    }

    /// Starts the shared copy in the background so it is ready before the first viewer arrives.
    func prepareStream(for videoURL: URL) async {
        _ = await streamState(for: videoURL)
    }

    /// Waits until the copy exists. Used to run copies one at a time for a folder share.
    func prepareStreamAndWait(for videoURL: URL) async {
        if case .preparing = await streamState(for: videoURL),
           let task = preparing[Self.streamKey(for: videoURL)] {
            _ = await task.value
        }
    }

    private func startPreparing(videoURL: URL, key: String, output: URL, probe: TheaterMediaProbe) {
        guard preparing[key] == nil, let ffmpeg = Self.ffmpegPath() else { return }
        let logger = self.logger
        let task = Task.detached(priority: .utility) { () -> URL? in
            // Write outside `streams/` so a prune can never remove a copy that is still being made.
            let work = output.deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("work", isDirectory: true)
            try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let partial = work.appendingPathComponent("\(key).partial.mp4")
            for hardware in [true, false] {
                try? FileManager.default.removeItem(at: partial)
                if Self.runMP4Copy(ffmpeg: ffmpeg, input: videoURL, output: partial, probe: probe, hardware: hardware) {
                    do {
                        try FileManager.default.createDirectory(
                            at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try FileManager.default.moveItem(at: partial, to: output)
                        logger.info("theater mp4 copy ready \(key, privacy: .public)")
                        return output
                    } catch {
                        break
                    }
                }
                if probe.canCopyVideoIntoHLS { break }
            }
            try? FileManager.default.removeItem(at: partial)
            logger.error("theater mp4 copy failed for \(key, privacy: .public)")
            return nil
        }
        preparing[key] = task
        Task { [weak self] in
            let result = await task.value
            await self?.finishPreparing(key: key, succeeded: result != nil)
        }
    }

    private func finishPreparing(key: String, succeeded: Bool) {
        preparing[key] = nil
        if !succeeded { failedStreams.insert(key) }
    }

    private nonisolated static func runMP4Copy(
        ffmpeg: String,
        input: URL,
        output: URL,
        probe: TheaterMediaProbe,
        hardware: Bool
    ) -> Bool {
        var args = ["-hide_banner", "-loglevel", "error", "-y", "-i", input.path,
                    "-map", "0:v:0?", "-map", "0:a:\(probe.audioStreamIndex)?", "-sn", "-dn"]
        args += probe.deinterlaceArguments
        if probe.canCopyVideoIntoHLS {
            args += ["-c:v", "copy"]
        } else if hardware {
            args += ["-c:v", "h264_videotoolbox", "-b:v", "6000k", "-pix_fmt", "yuv420p", "-g", "96"]
        } else {
            args += ["-c:v", "libx264", "-preset", "veryfast", "-crf", "21", "-pix_fmt", "yuv420p", "-g", "96"]
        }
        if probe.canCopyAudioIntoHLS || ["aac", "mp3"].contains(probe.audioCodec ?? "") && (probe.audioChannels ?? 2) <= 2 {
            args += ["-c:a", "copy"]
        } else {
            args += ["-c:a", "aac", "-ac", "2", "-b:a", "192k"]
        }
        args += ["-movflags", "+faststart", "-f", "mp4", output.path]

        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = args
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    /// True when the `moov` atom comes before `mdat`, so playback starts without reading the whole file.
    nonisolated static func hasFastStart(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        var offset: UInt64 = 0
        for _ in 0..<64 {
            guard (try? handle.seek(toOffset: offset)) != nil,
                  let header = try? handle.read(upToCount: 16), header.count >= 8 else { return false }
            let bytes = [UInt8](header)
            var size = UInt64(bytes[0]) << 24 | UInt64(bytes[1]) << 16 | UInt64(bytes[2]) << 8 | UInt64(bytes[3])
            let type = String(decoding: bytes[4..<8], as: UTF8.self)
            if type == "moov" { return true }
            if type == "mdat" { return false }
            if size == 1 {
                guard bytes.count >= 16 else { return false }
                size = bytes[8..<16].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            }
            guard size >= 8 else { return false }
            offset += size
        }
        return false
    }

    /// Removes every shared copy whose key is not in `keep`. Called when shares end or the app starts.
    func pruneStreams(keeping keep: Set<String>) {
        guard let streamsRoot else { return }
        let dirs = (try? FileManager.default.contentsOfDirectory(
            at: streamsRoot, includingPropertiesForKeys: nil)) ?? []
        logger.info("prune streams: keep=\(keep.sorted().joined(separator: ","), privacy: .public) dirs=\(dirs.map(\.lastPathComponent).joined(separator: ","), privacy: .public) preparing=\(self.preparing.keys.sorted().joined(separator: ","), privacy: .public)")
        for dir in dirs where !keep.contains(dir.lastPathComponent) && preparing[dir.lastPathComponent] == nil {
            logger.info("prune streams: removing \(dir.lastPathComponent, privacy: .public)")
            try? FileManager.default.removeItem(at: dir)
        }
    }

    // MARK: - On-demand HLS transcoding / remuxing

    func ensureHLSSession(token: String, itemIndex: Int = 0, videoURL: URL, audioStream: Int = 0) async -> URL? {
        pruneIdleSessions()
        guard let ffmpeg = Self.ffmpegPath() else { return nil }

        let sessionKey = "\(token):\(itemIndex)"
        guard let dir = cacheDirectory(for: token)?
            .appendingPathComponent("hls-\(itemIndex)", isDirectory: true) else { return nil }
        let playlist = dir.appendingPathComponent("playlist.m3u8")

        if let existing = hlsSessions[sessionKey] {
            existing.touch()
            if FileManager.default.fileExists(atPath: playlist.path) {
                return dir
            }
        } else if FileManager.default.fileExists(atPath: playlist.path) {
            return dir
        }

        let probed = await probe(fileURL: videoURL).selectingAudio(audioStream)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        if hlsSessions[sessionKey] == nil {
            let started = startFFmpegHLS(
                ffmpeg: ffmpeg,
                sessionKey: sessionKey,
                token: token,
                videoURL: videoURL,
                outputDir: dir,
                probe: probed,
                useHardwareEncoder: true
            )
            if !started {
                return nil
            }
        }

        // Wait up to 12 seconds for the playlist and first segment to appear.
        for _ in 0..<60 {
            // A screen waits for this run, so it is not idle.
            hlsSessions[sessionKey]?.touch()
            if let data = try? Data(contentsOf: playlist),
               let text = String(data: data, encoding: .utf8),
               text.contains(".ts") {
                return dir
            }
            if let session = hlsSessions[sessionKey], !session.process.isRunning {
                // Hardware encoder failed? Retry once with software x264.
                if !probed.canCopyVideoIntoHLS && !session.finished {
                    hlsSessions.removeValue(forKey: sessionKey)
                    let retried = startFFmpegHLS(
                        ffmpeg: ffmpeg,
                        sessionKey: sessionKey,
                        token: token,
                        videoURL: videoURL,
                        outputDir: dir,
                        probe: probed,
                        useHardwareEncoder: false
                    )
                    if !retried { return nil }
                } else {
                    break
                }
            }
            try? await Task.sleep(for: .milliseconds(200))
        }

        return FileManager.default.fileExists(atPath: playlist.path) ? dir : nil
    }

    func hlsFileURL(token: String, itemIndex: Int = 0, name: String) -> URL? {
        // Strict filename check: prevent path traversal.
        guard !name.isEmpty,
              !name.contains("/"),
              !name.contains("\\"),
              !name.contains(".."),
              name == "playlist.m3u8" || (name.hasPrefix("seg_") && name.hasSuffix(".ts")) else {
            return nil
        }
        let sessionKey = "\(token):\(itemIndex)"
        hlsSessions[sessionKey]?.touch()
        guard let fileURL = cacheDirectory(for: token)?
            .appendingPathComponent("hls-\(itemIndex)", isDirectory: true)
            .appendingPathComponent(name) else { return nil }
        return FileManager.default.fileExists(atPath: fileURL.path) ? fileURL : nil
    }

    /// Returns the segment file for `index`, started on demand.
    ///
    /// ffmpeg writes segments in order. A request for a segment that is near
    /// the ffmpeg run waits for it. A request far ahead of the run, or before
    /// it, restarts ffmpeg at that segment. Only transcoded streams restart,
    /// because only they have the fixed segment layout of `CargoHLSPlan`.
    func hlsSegmentURL(
        token: String,
        itemIndex: Int = 0,
        index: Int,
        videoURL: URL,
        audioStream: Int = 0,
        timeout: Duration = .seconds(45)
    ) async -> URL? {
        let name = CargoHLSPlan.segmentName(index)
        if let ready = hlsFileURL(token: token, itemIndex: itemIndex, name: name) { return ready }
        guard let ffmpeg = Self.ffmpegPath() else { return nil }
        let probed = await probe(fileURL: videoURL).selectingAudio(audioStream)
        let key = "\(token):\(itemIndex)"
        guard let directory = cacheDirectory(for: token)?
            .appendingPathComponent("hls-\(itemIndex)", isDirectory: true) else { return nil }

        func restart(useHardwareEncoder: Bool) -> Bool {
            hlsSessions.removeValue(forKey: key)?.stop()
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return startFFmpegHLS(
                ffmpeg: ffmpeg,
                sessionKey: key,
                token: token,
                videoURL: videoURL,
                outputDir: directory,
                probe: probed,
                useHardwareEncoder: useHardwareEncoder,
                startSegment: index
            )
        }

        if !probed.canCopyVideoIntoHLS {
            let lookahead = 6
            var near = false
            if let session = hlsSessions[key], session.process.isRunning, index >= session.startSegment {
                var frontier = session.startSegment
                while frontier < index,
                      FileManager.default.fileExists(atPath: directory.appendingPathComponent(CargoHLSPlan.segmentName(frontier)).path) {
                    frontier += 1
                }
                near = index - frontier <= lookahead
            }
            if !near {
                let hardware = hlsSessions[key]?.usesHardwareEncoder ?? true
                guard restart(useHardwareEncoder: hardware) else { return nil }
            }
        }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        var retriedInSoftware = false
        while clock.now < deadline {
            if let ready = hlsFileURL(token: token, itemIndex: itemIndex, name: name) { return ready }
            if Task.isCancelled { return nil }
            guard let session = hlsSessions[key] else { return nil }
            if !session.process.isRunning {
                if let ready = hlsFileURL(token: token, itemIndex: itemIndex, name: name) { return ready }
                // A failed hardware encode gets one software retry.
                guard !probed.canCopyVideoIntoHLS, session.usesHardwareEncoder, !retriedInSoftware,
                      session.process.terminationStatus != 0,
                      restart(useHardwareEncoder: false) else { return nil }
                retriedInSoftware = true
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return nil
    }

    /// Returns the first H.264 packet timestamp in the HLS transport stream.
    /// HLS WebVTT renditions use this 90 kHz MPEG-TS clock in X-TIMESTAMP-MAP.
    func firstHLSPacketPTS(token: String, itemIndex: Int = 0) async -> Int64? {
        guard let ffprobe = Self.ffprobePath() else { return nil }
        guard let directory = cacheDirectory(for: token)?
            .appendingPathComponent("hls-\(itemIndex)", isDirectory: true) else { return nil }
        let segment = directory.appendingPathComponent("seg_00000.ts")
        guard FileManager.default.fileExists(atPath: segment.path) else { return nil }
        return await Task.detached(priority: .utility) {
            Self.firstVideoPacketPTS(ffprobe: ffprobe, segmentURL: segment)
        }.value
    }

    func cleanupSession(token: String) {
        let prefix = "\(token):"
        for key in Array(hlsSessions.keys) where key == token || key.hasPrefix(prefix) {
            hlsSessions.removeValue(forKey: key)?.stop()
        }
        // An unmounted volume keeps the folder. The next clean-up pass removes it.
        if let dir = cacheDirectory(for: token) {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    func stopAll() {
        for session in hlsSessions.values { session.stop() }
        hlsSessions.removeAll()
        // Keep `streams/`: the shared MP4 copies outlive the app for active shares.
        guard let cacheRoot = currentCacheRoot() else { return }
        let entries = (try? FileManager.default.contentsOfDirectory(at: cacheRoot, includingPropertiesForKeys: nil)) ?? []
        for entry in entries where entry.lastPathComponent != "streams" {
            try? FileManager.default.removeItem(at: entry)
        }
    }

    /// A finished run leaves the list after 30 minutes. A suspended run stays for as long
    /// as a playback session can live, then stops and takes its files with it, so no screen
    /// gets a playlist that ends in the middle.
    private func pruneIdleSessions() {
        let finishedCutoff = Date().addingTimeInterval(-30 * 60)
        let abandonedCutoff = Date().addingTimeInterval(-CargoPlaybackSessionStore.sessionLifetime)
        for (key, session) in hlsSessions {
            if session.process.isRunning {
                guard session.lastTouched < abandonedCutoff else { continue }
                session.stop()
                try? FileManager.default.removeItem(at: session.directory)
            } else if session.lastTouched >= finishedCutoff {
                continue
            }
            hlsSessions.removeValue(forKey: key)
        }
    }

    /// The state of one ffmpeg run, for the tests.
    enum ConversionState: Equatable { case none, running, suspended, finished }

    func conversionState(token: String, itemIndex: Int = 0) -> ConversionState {
        guard let session = hlsSessions["\(token):\(itemIndex)"] else { return .none }
        if !session.process.isRunning { return .finished }
        return session.isSuspended ? .suspended : .running
    }

    private func watchIdleRuns() {
        guard idleWatch == nil else { return }
        let interval = min(Duration.seconds(10), idleLimit / 2)
        idleWatch = Task { [weak self] in
            while await self?.suspendIdleRuns() == true {
                try? await Task.sleep(for: interval)
            }
        }
    }

    /// False: no ffmpeg run is left, so the watch ends.
    private func suspendIdleRuns() -> Bool {
        let now = Date()
        var isRunning = false
        for session in hlsSessions.values where session.process.isRunning {
            isRunning = true
            if Duration.seconds(now.timeIntervalSince(session.lastTouched)) >= idleLimit, session.suspend() {
                logger.info("suspended HLS ffmpeg for token \(session.token.prefix(6), privacy: .public): no request")
            }
        }
        if !isRunning { idleWatch = nil }
        return isRunning
    }

    private func startFFmpegHLS(
        ffmpeg: String,
        sessionKey: String,
        token: String,
        videoURL: URL,
        outputDir: URL,
        probe: TheaterMediaProbe,
        useHardwareEncoder: Bool,
        startSegment: Int = 0
    ) -> Bool {
        let segmentSeconds = CargoHLSPlan.segmentSeconds
        let startTime = Double(startSegment * segmentSeconds)
        var args: [String] = [
            "-hide_banner",
            "-loglevel", "error",
            "-y"
        ]
        // A restart at a later segment seeks the input to that segment.
        if startSegment > 0 {
            args += ["-ss", String(format: "%.3f", startTime)]
        }
        args += [
            "-i", videoURL.path,
            "-map", "0:v:0?",
            "-map", "0:a:\(probe.audioStreamIndex)?"
        ]

        args += probe.deinterlaceArguments
        if probe.canCopyVideoIntoHLS {
            // See CargoVODPlanner.ffmpegArguments: force the Annex B conversion.
            args += ["-c:v", "copy", "-bsf:v", "h264_mp4toannexb"]
        } else if useHardwareEncoder {
            args += [
                "-c:v", "h264_videotoolbox",
                "-b:v", "6000k",
                "-pix_fmt", "yuv420p",
                "-g", "1000",
                "-force_key_frames", "expr:gte(t,n_forced*\(segmentSeconds))"
            ]
        } else {
            args += [
                "-c:v", "libx264",
                "-preset", "veryfast",
                "-crf", "21",
                "-pix_fmt", "yuv420p",
                "-g", "1000",
                "-sc_threshold", "0",
                "-force_key_frames", "expr:gte(t,n_forced*\(segmentSeconds))"
            ]
        }

        if probe.canCopyAudioIntoHLS {
            args += ["-c:a", "copy"]
        } else {
            args += ["-c:a", "aac", "-ac", "2", "-b:a", "192k"]
        }

        let segmentPattern = outputDir.appendingPathComponent("seg_%05d.ts").path
        let playlistPath = outputDir.appendingPathComponent("playlist.m3u8").path
        // The forced key frames above cut every segment at the same length.
        // `CargoHLSPlan` relies on that layout.
        if startSegment > 0 {
            args += ["-output_ts_offset", String(format: "%.3f", startTime), "-start_number", String(startSegment)]
        }
        args += [
            "-sn",
            "-f", "hls",
            "-hls_time", String(segmentSeconds),
            "-hls_list_size", "0",
            "-hls_playlist_type", "event",
            "-hls_flags", "independent_segments+temp_file",
            "-hls_segment_filename", segmentPattern,
            playlistPath
        ]

        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = args
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        let session = ActiveHLSSession(
            token: token,
            directory: outputDir,
            process: process,
            startSegment: startSegment,
            usesHardwareEncoder: useHardwareEncoder
        )
        process.terminationHandler = { _ in
            session.finished = true
        }

        do {
            try process.run()
            hlsSessions[sessionKey] = session
            watchIdleRuns()
            logger.info("started HLS ffmpeg for token \(token.prefix(6), privacy: .public) (copyVideo=\(probe.canCopyVideoIntoHLS, privacy: .public))")
            return true
        } catch {
            logger.error("failed to start HLS ffmpeg: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    private func cacheDirectory(for token: String) -> URL? {
        currentCacheRoot()?.appendingPathComponent(token, isDirectory: true)
    }

    // MARK: - Language helpers

    private nonisolated static func isoLanguage(from raw: String) -> String {
        let lower = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let firstPart = lower.split(whereSeparator: { $0 == "." || $0 == "_" || $0 == "-" || $0 == " " }).first.map(String.init) ?? lower
        let map: [String: String] = [
            "eng": "en", "english": "en", "en": "en",
            "por": "pt", "portuguese": "pt", "pt": "pt", "ptbr": "pt",
            "spa": "es", "spanish": "es", "es": "es",
            "fre": "fr", "fra": "fr", "french": "fr", "fr": "fr",
            "ger": "de", "deu": "de", "german": "de", "de": "de",
            "ita": "it", "italian": "it", "it": "it",
            "jpn": "ja", "japanese": "ja", "ja": "ja",
            "kor": "ko", "korean": "ko", "ko": "ko",
            "chi": "zh", "zho": "zh", "chinese": "zh", "zh": "zh",
            "dut": "nl", "nld": "nl", "dutch": "nl", "nl": "nl",
            "swe": "sv", "swedish": "sv", "sv": "sv",
            "rus": "ru", "russian": "ru", "ru": "ru"
        ]
        if let mapped = map[firstPart] { return mapped }
        if firstPart.count == 2 { return firstPart }
        return "en"
    }

    private nonisolated static func subtitleLabel(language: String, title: String?, fallback: String) -> String {
        let code = isoLanguage(from: language)
        let localeName = Locale(identifier: "en").localizedString(forLanguageCode: code)?.capitalized
        let base = localeName ?? fallback
        if let title, !title.isEmpty, title.lowercased() != base.lowercased() {
            return "\(base) (\(title))"
        }
        if language.lowercased().contains("forced") {
            return "\(base) (Forced)"
        }
        if language.lowercased().contains("sdh") || language.lowercased().contains("hi") {
            return "\(base) (SDH)"
        }
        return base
    }
}
