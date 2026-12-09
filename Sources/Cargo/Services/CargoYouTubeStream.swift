import Foundation

/// One YouTube video that the resident streams (Play now). The URLs work only
/// from this Mac's IP address and expire after about 6 hours. The resident
/// keeps them and never sends them to a screen.
struct CargoYouTubeStream: Equatable, Sendable {
    let videoID: String
    let title: String
    let durationSeconds: Double
    let videoURL: URL
    /// Nil when the video URL is a progressive file with the audio inside.
    let audioURL: URL?
    /// The headers that yt-dlp reports for the format. ffmpeg sends them.
    let headers: [String: String]
    let width: Int?
    let height: Int?
    /// True for a live stream. `videoURL` and `audioURL` are then HLS media playlists. The resident
    /// proxies them: it serves a rewritten playlist and fetches each segment on request, with no ffmpeg.
    var isLive = false
    /// The video bit rate of a live stream, in bits per second, for the master playlist.
    var bitsPerSecond: Int?
    /// True when the audio is AAC (YouTube `m4a` or `mp4a`). The segmenter then copies the audio
    /// frames instead of encoding them again, so the segments join without a click.
    var audioIsAAC = false
    /// True for a stream resolved by a cargo.ext.v1 extension video source.
    var isExtensionStream = false
    /// True when an HLS stream should be proxied by playlist/segment instead of segmented by ffmpeg.
    var useHLSProxy = false
    /// The progressive formats of a relayed video (cargo#495). The session falls back to the ffmpeg
    /// segmenter with them when YouTube's HLS playlist does not answer at the start.
    var segmentedFallback: CargoYouTubeSegmentedSource?

    var isHLSProxy: Bool { isLive || useHLSProxy }

    /// True for a YouTube video (not live) that the resident relays from YouTube's own HLS: no ffmpeg,
    /// no encode, no cut (cargo#495).
    var isRelay: Bool { useHLSProxy && !isLive && !isExtensionStream }

    /// The same video for the ffmpeg segmenter. Nil when YouTube offered no progressive format.
    func segmented() -> CargoYouTubeStream? {
        guard isRelay else { return self }
        guard let source = segmentedFallback else { return nil }
        return CargoYouTubeStream(
            videoID: videoID,
            title: title,
            durationSeconds: durationSeconds,
            videoURL: source.videoURL,
            audioURL: source.audioURL,
            headers: source.headers,
            width: source.width,
            height: source.height,
            audioIsAAC: source.audioIsAAC
        )
    }
}

/// The formats the ffmpeg segmenter reads, kept next to a relayed stream for the fallback.
struct CargoYouTubeSegmentedSource: Equatable, Sendable {
    let videoURL: URL
    let audioURL: URL?
    let headers: [String: String]
    let width: Int?
    let height: Int?
    let audioIsAAC: Bool
}

enum CargoYouTubeResolveError: LocalizedError, Equatable, Sendable {
    case toolMissing(String)
    case live
    case loginRequired
    case unavailable(String)
    case noFormat
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .toolMissing(let tool):
            "Play now needs \(tool) on the resident Mac. Install it with: brew install \(tool)"
        case .live:
            "This YouTube broadcast has not started yet. Cargo plays a live stream only while it is on air."
        case .loginRequired:
            "This video needs a login or a membership. Cargo never uses browser cookies, so it cannot play it."
        case .unavailable(let detail):
            detail
        case .noFormat:
            "YouTube offers no H.264 stream of this video that Cargo can play."
        case .failed(let detail):
            "yt-dlp could not read this video: \(detail) Try: brew upgrade yt-dlp"
        }
    }
}

/// Picks the streams of a video from the `yt-dlp -J` JSON. This code is pure.
enum CargoYouTubeFormats {
    /// The highest video height Play now takes. Above it YouTube serves only VP9 and AV1.
    static let maximumHeight = 1080

    /// Picks the streams of a video. A video with YouTube's own HLS (a video-only H.264 playlist up to
    /// `maximumHeight` and a separate audio playlist) gets the relay (cargo#495), with the progressive
    /// formats kept as its fallback. Any other video gets the ffmpeg segmenter.
    static func select(from data: Data, videoID: String) throws -> CargoYouTubeStream {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CargoYouTubeResolveError.failed("The answer was not JSON.")
        }
        let status = root["live_status"] as? String
        if status == "is_upcoming" { throw CargoYouTubeResolveError.live }
        if let availability = root["availability"] as? String,
           ["needs_auth", "subscriber_only", "premium_only"].contains(availability) {
            throw CargoYouTubeResolveError.loginRequired
        }
        if root["is_live"] as? Bool == true || status == "is_live" {
            return try selectLive(from: root, videoID: videoID)
        }
        guard let duration = number(root["duration"]), duration > 0 else {
            throw CargoYouTubeResolveError.unavailable("YouTube gives no length for this video.")
        }
        let segmented = try? selectSegmented(from: root, videoID: videoID, duration: duration)
        if var relay = selectRelay(from: root, videoID: videoID, duration: duration) {
            relay.segmentedFallback = segmented.map {
                CargoYouTubeSegmentedSource(
                    videoURL: $0.videoURL, audioURL: $0.audioURL, headers: $0.headers,
                    width: $0.width, height: $0.height, audioIsAAC: $0.audioIsAAC
                )
            }
            return relay
        }
        guard let segmented else { throw CargoYouTubeResolveError.noFormat }
        return segmented
    }

    /// The relay streams of a video that is not live: the best video-only H.264 HLS playlist up to
    /// `maximumHeight` and the audio playlist with the highest format ID. Nil when one of them is missing.
    static func selectRelay(from root: [String: Any], videoID: String, duration: Double) -> CargoYouTubeStream? {
        let formats = (root["formats"] as? [[String: Any]] ?? []).filter { format in
            guard let url = format["url"] as? String, URL(string: url) != nil else { return false }
            return (format["protocol"] as? String ?? "").hasPrefix("m3u8")
        }
        func codec(_ format: [String: Any], _ key: String) -> String {
            (format[key] as? String)?.lowercased() ?? "none"
        }
        func height(_ format: [String: Any]) -> Int { number(format["height"]).map(Int.init) ?? 0 }
        func rate(_ format: [String: Any]) -> Double { number(format["tbr"]) ?? 0 }
        var video: [String: Any]?
        for format in formats where codec(format, "vcodec").hasPrefix("avc1") && codec(format, "acodec") == "none"
            && height(format) > 0 && height(format) <= maximumHeight {
            if let current = video, (height(current), rate(current)) >= (height(format), rate(format)) { continue }
            video = format
        }
        var audio: [String: Any]?
        for format in formats where codec(format, "vcodec") == "none" && height(format) == 0 {
            let id = Int(format["format_id"] as? String ?? "") ?? 0
            if let current = audio, (Int(current["format_id"] as? String ?? "") ?? 0) >= id { continue }
            audio = format
        }
        guard let video, let audio,
              let videoURL = (video["url"] as? String).flatMap(URL.init(string:)),
              let audioURL = (audio["url"] as? String).flatMap(URL.init(string:)) else { return nil }
        let headers = (video["http_headers"] as? [String: Any] ?? root["http_headers"] as? [String: Any] ?? [:])
            .compactMapValues { $0 as? String }
        return CargoYouTubeStream(
            videoID: videoID,
            title: (root["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? videoID,
            durationSeconds: duration,
            videoURL: videoURL,
            audioURL: audioURL,
            headers: headers,
            width: number(video["width"]).map(Int.init),
            height: height(video),
            bitsPerSecond: rate(video) > 0 ? Int(rate(video) * 1000) : nil,
            audioIsAAC: true,
            useHLSProxy: true
        )
    }

    /// The progressive streams of a video for the ffmpeg segmenter.
    static func selectSegmented(from root: [String: Any], videoID: String, duration: Double) throws -> CargoYouTubeStream {
        let formats = (root["formats"] as? [[String: Any]] ?? []).filter { format in
            guard let url = format["url"] as? String, URL(string: url) != nil else { return false }
            let proto = format["protocol"] as? String ?? "https"
            return proto == "https" || proto == "http"
        }

        func codec(_ format: [String: Any], _ key: String) -> String {
            (format[key] as? String)?.lowercased() ?? "none"
        }
        func height(_ format: [String: Any]) -> Int { number(format["height"]).map(Int.init) ?? 0 }
        func rate(_ format: [String: Any]) -> Double { number(format["tbr"]) ?? number(format["abr"]) ?? 0 }
        func isBetter(_ a: [String: Any], than b: [String: Any]) -> Bool {
            (height(a), rate(a)) > (height(b), rate(b))
        }
        func best(_ candidates: [[String: Any]]) -> [String: Any]? {
            var winner: [String: Any]?
            for candidate in candidates where winner.map({ isBetter(candidate, than: $0) }) ?? true {
                winner = candidate
            }
            return winner
        }

        let videoOnly = best(formats.filter {
            codec($0, "vcodec").hasPrefix("avc1") && codec($0, "acodec") == "none"
                && height($0) > 0 && height($0) <= maximumHeight
        })
        let audioOnly = best(formats.filter {
            codec($0, "vcodec") == "none"
                && ($0["ext"] as? String == "m4a" || codec($0, "acodec").hasPrefix("mp4a"))
        })
        let progressive = best(formats.filter {
            codec($0, "vcodec") != "none" && codec($0, "acodec") != "none"
                && $0["ext"] as? String == "mp4" && height($0) <= maximumHeight
        })

        let video: [String: Any]
        let audio: [String: Any]?
        let audioIsAAC: Bool
        if let videoOnly, let audioOnly {
            video = videoOnly
            audio = audioOnly
            audioIsAAC = true
        } else if let progressive {
            video = progressive
            audio = nil
            audioIsAAC = codec(progressive, "acodec").hasPrefix("mp4a")
        } else {
            throw CargoYouTubeResolveError.noFormat
        }
        let headers = (video["http_headers"] as? [String: Any] ?? root["http_headers"] as? [String: Any] ?? [:])
            .compactMapValues { $0 as? String }
        return CargoYouTubeStream(
            videoID: videoID,
            title: (root["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? videoID,
            durationSeconds: duration,
            videoURL: URL(string: video["url"] as! String)!,
            audioURL: audio.flatMap { ($0["url"] as? String).flatMap(URL.init(string:)) },
            headers: headers,
            width: number(video["width"]).map(Int.init),
            height: height(video) > 0 ? height(video) : nil,
            audioIsAAC: audioIsAAC
        )
    }

    /// Picks the HLS media playlists of a live stream. YouTube serves live video and audio as separate
    /// playlists (`protocol` m3u8). The video is the best H.264 variant up to `maximumHeight`. The audio
    /// is the AAC playlist with the highest format ID, which is the highest bit rate.
    static func selectLive(from root: [String: Any], videoID: String) throws -> CargoYouTubeStream {
        let formats = (root["formats"] as? [[String: Any]] ?? []).filter { format in
            guard let url = format["url"] as? String, URL(string: url) != nil else { return false }
            return (format["protocol"] as? String ?? "").hasPrefix("m3u8")
        }
        func codec(_ format: [String: Any], _ key: String) -> String {
            (format[key] as? String)?.lowercased() ?? "none"
        }
        func height(_ format: [String: Any]) -> Int { number(format["height"]).map(Int.init) ?? 0 }
        func rate(_ format: [String: Any]) -> Double { number(format["tbr"]) ?? 0 }
        var video: [String: Any]?
        for format in formats where codec(format, "vcodec").hasPrefix("avc1") && height(format) > 0
            && height(format) <= maximumHeight && codec(format, "acodec") == "none" {
            if let current = video, (height(current), rate(current)) >= (height(format), rate(format)) { continue }
            video = format
        }
        var audio: [String: Any]?
        for format in formats where codec(format, "vcodec") == "none" && height(format) == 0 {
            let id = Int(format["format_id"] as? String ?? "") ?? 0
            if let current = audio, (Int(current["format_id"] as? String ?? "") ?? 0) >= id { continue }
            audio = format
        }
        // A muxed variant (video and audio in one playlist) needs no audio playlist.
        var muxed: [String: Any]?
        if video == nil || audio == nil {
            for format in formats where codec(format, "vcodec").hasPrefix("avc1") && codec(format, "acodec") != "none"
                && height(format) > 0 && height(format) <= maximumHeight {
                if let current = muxed, height(current) >= height(format) { continue }
                muxed = format
            }
        }
        let chosen: [String: Any]
        let audioFormat: [String: Any]?
        if let video, let audio {
            chosen = video
            audioFormat = audio
        } else if let muxed {
            chosen = muxed
            audioFormat = nil
        } else {
            throw CargoYouTubeResolveError.noFormat
        }
        let headers = (chosen["http_headers"] as? [String: Any] ?? root["http_headers"] as? [String: Any] ?? [:])
            .compactMapValues { $0 as? String }
        return CargoYouTubeStream(
            videoID: videoID,
            title: (root["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? videoID,
            durationSeconds: 0,
            videoURL: URL(string: chosen["url"] as! String)!,
            audioURL: audioFormat.flatMap { ($0["url"] as? String).flatMap(URL.init(string:)) },
            headers: headers,
            width: number(chosen["width"]).map(Int.init),
            height: height(chosen) > 0 ? height(chosen) : nil,
            isLive: true,
            bitsPerSecond: rate(chosen) > 0 ? Int(rate(chosen) * 1000) : nil
        )
    }

    /// A clear message for a failed `yt-dlp -J` run, from its error text.
    static func failure(fromStandardError text: String) -> CargoYouTubeResolveError {
        let lower = text.lowercased()
        if lower.contains("members-only") || lower.contains("join this channel")
            || lower.contains("sign in to confirm your age") || lower.contains("confirm your age")
            || lower.contains("private video") || lower.contains("sign in") {
            return .loginRequired
        }
        if lower.contains("video unavailable") || lower.contains("not available") {
            return .unavailable("YouTube says this video is not available.")
        }
        if lower.contains("live event will begin") || lower.contains("premieres in") {
            return .live
        }
        let line = text.split(whereSeparator: \.isNewline).last.map(String.init) ?? "No error text."
        return .failed(String(line.prefix(200)))
    }

    private static func number(_ value: Any?) -> Double? {
        if let value = value as? Double { return value }
        if let value = value as? Int { return Double(value) }
        return nil
    }
}

/// Runs yt-dlp and ffmpeg for Play now.
enum CargoYouTubeRunner {
    struct Run: Sendable {
        let status: Int32
        let output: Data
        let errorText: String
    }

    /// The tools Play now needs. Throws for the first one that is missing.
    nonisolated static func requireTools() throws {
        for tool in ["ffmpeg", "yt-dlp"] where CargoYouTubeTools.path(of: tool) == nil {
            throw CargoYouTubeResolveError.toolMissing(tool)
        }
    }

    /// Reads a video with `yt-dlp -J --no-playlist` off the main actor and picks the streams.
    nonisolated static func resolve(videoID: String) async throws -> CargoYouTubeStream {
        guard let ytDlp = CargoYouTubeTools.path(of: "yt-dlp") else { throw CargoYouTubeResolveError.toolMissing("yt-dlp") }
        // `--ignore-config` keeps a user config (and its cookie options) out. Cargo never passes cookies.
        let result = await run(
            executable: ytDlp,
            arguments: [
                "-J", "--no-playlist", "--no-warnings", "--ignore-config", "--",
                "https://www.youtube.com/watch?v=\(videoID)"
            ],
            environment: toolEnvironment(),
            timeout: 90
        )
        guard result.status == 0 else { throw CargoYouTubeFormats.failure(fromStandardError: result.errorText) }
        return try CargoYouTubeFormats.select(from: result.output, videoID: videoID)
    }

    /// PATH with the folder of deno first, so yt-dlp finds it.
    nonisolated static func toolEnvironment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        var folders: [String] = []
        if let deno = CargoYouTubeTools.path(of: "deno") {
            folders.append(URL(fileURLWithPath: deno).deletingLastPathComponent().path)
        }
        folders += ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        if let path = environment["PATH"], !path.isEmpty { folders.append(path) }
        environment["PATH"] = folders.joined(separator: ":")
        return environment
    }

    /// Runs a tool, and stops it after `timeout` seconds. Output goes to temporary files,
    /// so a full pipe never blocks the tool.
    nonisolated static func run(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil,
        timeout: TimeInterval
    ) async -> Run {
        await Task.detached(priority: .userInitiated) { () -> Run in
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("cargo-youtube-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let outURL = folder.appendingPathComponent("out")
            let errURL = folder.appendingPathComponent("err")
            FileManager.default.createFile(atPath: outURL.path, contents: nil)
            FileManager.default.createFile(atPath: errURL.path, contents: nil)
            guard let outHandle = try? FileHandle(forWritingTo: outURL),
                  let errHandle = try? FileHandle(forWritingTo: errURL) else {
                return Run(status: -1, output: Data(), errorText: "Cargo could not make a temporary file.")
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            if let environment { process.environment = environment }
            process.standardOutput = outHandle
            process.standardError = errHandle
            process.standardInput = FileHandle.nullDevice
            do { try process.run() } catch {
                return Run(status: -1, output: Data(), errorText: error.localizedDescription)
            }
            let deadline = Date().addingTimeInterval(timeout)
            var stopped = false
            while process.isRunning {
                if Date() >= deadline || Task.isCancelled {
                    process.terminate()
                    stopped = true
                    break
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            process.waitUntilExit()
            try? outHandle.close()
            try? errHandle.close()
            let output = (try? Data(contentsOf: outURL)) ?? Data()
            var text = String(decoding: (try? Data(contentsOf: errURL)) ?? Data(), as: UTF8.self)
            if stopped { text += "\nThe tool took too long and Cargo stopped it." }
            return Run(status: stopped ? -1 : process.terminationStatus, output: output, errorText: text)
        }.value
    }
}

/// Makes one HLS segment of a YouTube stream with ffmpeg.
enum CargoYouTubeSegmenter {
    enum Outcome: Equatable, Sendable {
        case made
        /// An input answered HTTP 403: the URLs expired.
        case forbidden
        case failed
    }

    /// The headers as one `-headers` value. `Accept-Encoding` stays out, because ffmpeg does not unpack it.
    nonisolated static func headerText(_ headers: [String: String]) -> String {
        headers
            .filter { $0.key.caseInsensitiveCompare("Accept-Encoding") != .orderedSame }
            .sorted { $0.key < $1.key }
            .map { "\($0.key): \($0.value)\r\n" }
            .joined()
    }

    /// True when ffmpeg's error text says an input answered HTTP 403.
    nonisolated static func isForbidden(_ errorText: String) -> Bool {
        let lower = errorText.lowercased()
        return lower.contains("403 forbidden") || lower.contains("http error 403") || lower.contains("returned 403")
    }

    /// The ffmpeg arguments for the segment that starts at `start` and lasts `length` seconds.
    /// ffmpeg seeks each HTTP input with `-ss`, cuts at `length`, and forces a key frame at
    /// the segment start, so every segment decodes alone. `-output_ts_offset` puts the
    /// segment at its place on the playlist timeline.
    ///
    /// Each segment comes from its own ffmpeg run, so the audio must join without a click.
    /// An AAC encoder run per segment starts with its priming frame and fades in, and a
    /// 4 s cut is not a whole number of AAC frames. Cargo therefore copies the source AAC
    /// frames (`-c:a copy`). `-ss` and `-t` on the input, with `-copypriorss:a 0`, keep exactly
    /// the frames with a time in `[start, start + length)`. The next segment starts with the
    /// next frame, so the audio has no gap and no overlap. Audio that is not AAC is still encoded
    /// per segment and can click (YouTube serves AAC, so this is a fallback). The muxer must not
    /// shift the first segment (`-avoid_negative_ts disabled`), or its audio and video start
    /// 80 ms late and overlap segment 1.
    nonisolated static func arguments(
        stream: CargoYouTubeStream,
        start: Double,
        length: Double,
        output: URL,
        hardwareEncoder: Bool
    ) -> [String] {
        let headers = headerText(stream.headers)
        let seek = String(format: "%.3f", start)
        let span = String(format: "%.3f", length)
        var args = ["-hide_banner", "-loglevel", "error", "-y"]
        func input(_ url: URL) {
            if !headers.isEmpty { args += ["-headers", headers] }
            args += ["-ss", seek, "-t", span, "-i", url.absoluteString]
        }
        input(stream.videoURL)
        // A progressive file with AAC audio opens a second time for the audio. Only a separate input
        // drops the frames before `start`, so the copied frames cut exactly.
        if let audio = stream.audioURL ?? (stream.audioIsAAC ? stream.videoURL : nil) {
            input(audio)
            args += ["-map", "0:v:0", "-map", "1:a:0"]
        } else {
            args += ["-map", "0:v:0", "-map", "0:a:0?"]
        }
        args += ["-t", span]
        if hardwareEncoder {
            args += ["-c:v", "h264_videotoolbox", "-b:v", "6000k", "-pix_fmt", "yuv420p", "-g", "1000"]
        } else {
            args += ["-c:v", "libx264", "-preset", "veryfast", "-crf", "21", "-pix_fmt", "yuv420p", "-g", "1000", "-sc_threshold", "0"]
        }
        args += ["-force_key_frames", "0"]
        if stream.audioIsAAC {
            args += ["-c:a", "copy", "-copypriorss:a", "0"]
        } else {
            args += ["-c:a", "aac", "-ac", "2", "-b:a", "192k"]
        }
        args += [
            "-sn",
            "-avoid_negative_ts", "disabled",
            "-output_ts_offset", seek,
            "-f", "mpegts",
            output.path
        ]
        return args
    }

    /// Makes the segment file. It tries the hardware encoder first, then x264.
    nonisolated static func make(
        stream: CargoYouTubeStream,
        start: Double,
        length: Double,
        output: URL
    ) async -> Outcome {
        guard let ffmpeg = TheaterMediaEngine.ffmpegPath() else { return .failed }
        try? FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        let partial = output.deletingLastPathComponent().appendingPathComponent(output.lastPathComponent + ".part")
        for hardware in [true, false] {
            try? FileManager.default.removeItem(at: partial)
            let result = await CargoYouTubeRunner.run(
                executable: ffmpeg,
                arguments: arguments(stream: stream, start: start, length: length, output: partial, hardwareEncoder: hardware),
                timeout: 60
            )
            if result.status == 0, FileManager.default.fileExists(atPath: partial.path) {
                try? FileManager.default.removeItem(at: output)
                do { try FileManager.default.moveItem(at: partial, to: output) } catch { return .failed }
                return .made
            }
            try? FileManager.default.removeItem(at: partial)
            if isForbidden(result.errorText) { return .forbidden }
            if Task.isCancelled { return .failed }
        }
        return .failed
    }
}
