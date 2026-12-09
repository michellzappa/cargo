import Foundation

/// The answer of one fetch from YouTube for a live stream.
struct CargoYouTubeLiveResponse: Sendable {
    let data: Data
    let status: Int
    let contentType: String?
}

/// The pure parts of the live proxy. YouTube's live URLs work only from this Mac's IP address, so the
/// resident serves its own playlists and fetches every segment itself. It never runs ffmpeg for a live
/// stream: YouTube live HLS is H.264 and AAC already.
enum CargoYouTubeLive {
    /// The tracks of a live stream: video and audio playlists.
    static let video = "v"
    static let audio = "a"

    /// Fetches one URL with the headers that yt-dlp reported. `Accept-Encoding` stays out, so URLSession
    /// unpacks the body.
    static let liveFetch: @Sendable (URL, [String: String]) async -> CargoYouTubeLiveResponse? = { url, headers in
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        for (key, value) in headers where key.caseInsensitiveCompare("Accept-Encoding") != .orderedSame {
            request.setValue(value, forHTTPHeaderField: key)
        }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        return CargoYouTubeLiveResponse(
            data: data, status: http.statusCode, contentType: http.value(forHTTPHeaderField: "Content-Type")
        )
    }

    /// The resource name of a segment (or of the init segment) of a track.
    static func segmentName(track: String, sequence: Int) -> String { "live-\(track)-\(sequence).seg" }
    static func initName(track: String) -> String { "live-\(track)-init.mp4" }
    static func playlistName(track: String) -> String { "live-\(track).m3u8" }

    /// The track of a live resource name (`live-v-12.seg`, `live-a-init.mp4`). Nil for other names.
    static func track(ofSegmentName name: String) -> String? {
        guard name.range(of: #"^live-[va]-([0-9]+\.seg|init\.mp4)$"#, options: .regularExpression) != nil else { return nil }
        return String(name.dropFirst(5).prefix(1))
    }

    /// The track of a live playlist name (`live-v.m3u8`). Nil for other names.
    static func track(ofPlaylistName name: String) -> String? {
        guard name.range(of: #"^live-[va]\.m3u8$"#, options: .regularExpression) != nil else { return nil }
        return String(name.dropFirst(5).prefix(1))
    }

    /// The master playlist of a live session. It lists the one video variant and the audio playlist
    /// (when audio is a separate playlist). Every URL points at the resident.
    static func masterPlaylist(
        stream: CargoYouTubeStream,
        sessionID: String,
        subtitleTracks: [TheaterSubtitleTrack] = []
    ) -> String {
        func url(_ name: String) -> String { "/v1/playback/stream/\(name)?session=\(sessionID)" }
        var lines = ["#EXTM3U", "#EXT-X-VERSION:6", "#EXT-X-INDEPENDENT-SEGMENTS"]
        var info = "#EXT-X-STREAM-INF:BANDWIDTH=\(stream.bitsPerSecond ?? 4_000_000)"
        if let width = stream.width, let height = stream.height { info += ",RESOLUTION=\(width)x\(height)" }
        if !subtitleTracks.isEmpty {
            for track in subtitleTracks {
                let name = track.label
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"")
                let language = track.language.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
                lines.append(
                    "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"captions\",NAME=\"\(name)\",LANGUAGE=\"\(language)\",DEFAULT=NO,AUTOSELECT=YES,URI=\"\(url("subtitles/\(track.id).m3u8"))\""
                )
            }
            info += ",SUBTITLES=\"captions\""
        }
        if stream.audioURL != nil {
            lines.append(
                "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"audio\",NAME=\"Audio\",DEFAULT=YES,AUTOSELECT=YES,URI=\"\(url(playlistName(track: audio)))\""
            )
            info += ",AUDIO=\"audio\""
        }
        lines.append(info)
        lines.append(url(playlistName(track: video)))
        return lines.joined(separator: "\n") + "\n"
    }

    struct Rewrite: Equatable {
        let text: String
        /// The upstream URL of each segment name in the playlist.
        let segments: [String: URL]
        /// True when the playlist has `EXT-X-ENDLIST`: a video that is not live, so no name leaves it.
        var isComplete = false
    }

    /// The content type of a proxied segment. YouTube answers `application/octet-stream`, so the name
    /// decides then: an init segment is MP4, an audio segment is packed AAC, a video segment MPEG-TS.
    static func segmentContentType(name: String, upstream: String?) -> String {
        if let upstream, !upstream.isEmpty, !upstream.lowercased().hasPrefix("application/octet-stream") {
            return upstream
        }
        if name.hasSuffix(".mp4") { return "video/mp4" }
        return track(ofSegmentName: name) == audio ? "audio/aac" : "video/mp2t"
    }

    /// Rewrites a YouTube media playlist: every segment line (and the `EXT-X-MAP` init segment) points
    /// at the resident under a stable name. The name carries the media sequence number, so the same
    /// segment keeps its name when the player loads the playlist again.
    static func rewrite(_ text: String, base: URL, track: String, sessionID: String) -> Rewrite {
        func url(_ name: String) -> String { "/v1/playback/stream/\(name)?session=\(sessionID)" }
        func resolve(_ reference: String) -> URL? { URL(string: reference, relativeTo: base)?.absoluteURL }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var sequence = 0
        for line in lines where line.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") {
            sequence = Int(line.dropFirst("#EXT-X-MEDIA-SEQUENCE:".count).trimmingCharacters(in: .whitespaces)) ?? 0
        }
        var output: [String] = []
        var segments: [String: URL] = [:]
        var index = 0
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("#EXT-X-MAP:"), let range = trimmed.range(of: #"URI="[^"]*""#, options: .regularExpression) {
                let reference = String(trimmed[range].dropFirst(5).dropLast())
                let name = initName(track: track)
                if let upstream = resolve(reference) { segments[name] = upstream }
                output.append(trimmed.replacingCharacters(in: range, with: "URI=\"\(url(name))\""))
            } else if trimmed.hasPrefix("#") {
                output.append(trimmed)
            } else if let upstream = resolve(trimmed) {
                let name = segmentName(track: track, sequence: sequence + index)
                index += 1
                segments[name] = upstream
                output.append(url(name))
            }
        }
        return Rewrite(
            text: output.joined(separator: "\n") + "\n",
            segments: segments,
            isComplete: lines.contains { $0.trimmingCharacters(in: .whitespaces) == "#EXT-X-ENDLIST" }
        )
    }

    /// The most segment names the resident keeps for one session. A player may ask for a segment that
    /// left the playlist a moment ago.
    static let segmentLimit = 600

    /// Drops the oldest names, by sequence number, when the table is too long.
    static func trimmed(_ table: [String: URL], limit: Int = segmentLimit) -> [String: URL] {
        guard table.count > limit else { return table }
        func sequence(_ name: String) -> Int {
            if name.hasSuffix("init.mp4") { return Int.max }
            let digits = name.drop { !$0.isNumber }.prefix { $0.isNumber }
            return Int(digits) ?? Int.max
        }
        let keep = table.keys.sorted { sequence($0) > sequence($1) }.prefix(limit)
        return table.filter { keep.contains($0.key) }
    }
}
