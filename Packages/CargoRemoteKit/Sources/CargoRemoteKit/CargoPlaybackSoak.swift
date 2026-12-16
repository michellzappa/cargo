import Foundation

/// The rules of `cargoctl playback soak` (cargo#196). The soak opens a real
/// playback session for a Library title, then fetches the playlists and the
/// media the way AVPlayer does: the first segments at once, then segments at
/// playback speed, then a seek to 25 %, 50 % and 90 %. It times each request.
/// This type holds the pure parts: the clients, the sample of titles, the
/// playlist reader, the fetch schedule and the summary.
public enum CargoPlaybackSoak {
    /// A request slower than this (last byte) counts as slow.
    public static let slowSeconds: Double = 2
    /// AVPlayer gives up on a media request with no answer after about this long.
    public static let timeoutSeconds: Double = 4
    /// The default time of the playback speed phase.
    public static let defaultPacedSeconds: Double = 30
    /// Segments the player loads before the first frame.
    public static let startSegments = 3
    /// Segments the soak loads after each seek.
    public static let seekSegments = 3
    public static let seekFractions: [Double] = [0.25, 0.5, 0.9]
    /// A direct file has no segments. The soak reads it in pieces of this many
    /// seconds of media, at the file's average bit rate.
    public static let directPieceSeconds: Double = 6
    /// The soak sends this header with value `1` on its session create call.
    /// The resident then keeps no playback record for the session, so the
    /// soak does not change `cargoctl playback report`.
    public static let headerName = "X-Cargo-Soak"
    /// The sample stops probing Library files after this many.
    public static let maxProbes = 150

    /// The stream modes the resident can pick, in report order. The names are
    /// `CargoPlaybackSessionRecord.streamMode` on the resident.
    public static let modes = ["direct", "vod-hls", "vod-hls-fmp4", "vod-hls-dovi", "hls", "transcode"]

    /// The player the soak plays as.
    public enum Client: String, Codable, CaseIterable, Sendable {
        case appletv
        case iphone
        case legacy

        /// The decoder list the client sends. A current iPhone and an Apple
        /// TV 4K send the same list. `legacy` is an older app that sends none.
        public var capabilities: CargoPlaybackCapabilities? {
            self == .legacy ? nil : .appleDevice
        }

        /// The modes the sample tries to cover for this client. `hls` is only
        /// a fallback (no key-frame index), so the sample does not look for it.
        public var sampleModes: [String] {
            self == .legacy
                ? ["direct", "vod-hls", "transcode"]
                : ["direct", "vod-hls", "vod-hls-fmp4", "vod-hls-dovi", "transcode"]
        }
    }

    /// The mode name of a video plan, as the resident names a session that
    /// gets its key-frame index.
    public static func modeName(_ video: CargoStreamVideoPlan) -> String {
        switch video {
        case .direct: "direct"
        case .copyTS: "vod-hls"
        case .copyFMP4: "vod-hls-fmp4"
        case .copyDolbyVision: "vod-hls-dovi"
        case .transcode: "transcode"
        }
    }

    /// The mode at the start of a stream plan line (`vod-hls-fmp4 | mkv hevc ...`),
    /// as `cargoctl streams` shows it.
    public static func modeName(fromPlan plan: String) -> String? {
        let name = plan.split(separator: "|").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return modes.contains(name) ? name : nil
    }

    // MARK: - Sample

    /// One probed Library title with the mode the planner picks for it.
    public struct Candidate: Codable, Equatable, Sendable {
        public var libraryItemID: String
        public var title: String
        public var mode: String

        public init(libraryItemID: String, title: String, mode: String) {
            self.libraryItemID = libraryItemID
            self.title = title
            self.mode = mode
        }
    }

    /// The first title of each wanted mode, in the order of `modes`.
    public static func pick(_ candidates: [Candidate], modes wanted: [String]) -> [Candidate] {
        wanted.compactMap { mode in candidates.first { $0.mode == mode } }
    }

    /// True when the candidates hold every wanted mode, so probing can stop.
    public static func covers(_ candidates: [Candidate], modes wanted: [String]) -> Bool {
        Set(wanted).isSubset(of: Set(candidates.map(\.mode)))
    }

    // MARK: - Playlist

    /// The parts of an HLS playlist the soak needs.
    public struct Playlist: Equatable, Sendable {
        public struct Segment: Equatable, Sendable {
            public var uri: String
            public var duration: Double
        }

        /// Variant playlists of a master playlist, in order.
        public var variants: [String] = []
        /// The `EXT-X-MAP` URI of a fragmented MP4 playlist.
        public var initURI: String?
        public var segments: [Segment] = []

        public var totalSeconds: Double { segments.reduce(0) { $0 + $1.duration } }

        /// Reads a master or media playlist. Unknown tags are skipped.
        public static func parse(_ text: String) -> Playlist {
            var playlist = Playlist()
            var pendingDuration: Double?
            var pendingVariant = false
            for raw in text.split(whereSeparator: \.isNewline) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.isEmpty { continue }
                if line.hasPrefix("#EXTINF:") {
                    let value = line.dropFirst("#EXTINF:".count).split(separator: ",").first.map(String.init) ?? ""
                    pendingDuration = Double(value) ?? 0
                } else if line.hasPrefix("#EXT-X-STREAM-INF") {
                    pendingVariant = true
                } else if line.hasPrefix("#EXT-X-MAP:") {
                    playlist.initURI = attribute("URI", in: line)
                } else if !line.hasPrefix("#") {
                    if let duration = pendingDuration {
                        playlist.segments.append(Segment(uri: line, duration: duration))
                    } else if pendingVariant {
                        playlist.variants.append(line)
                    }
                    pendingDuration = nil
                    pendingVariant = false
                }
            }
            return playlist
        }

        /// The segment that holds a time, clamped to the playlist.
        public func segmentIndex(at seconds: Double) -> Int {
            var end = 0.0
            for (index, segment) in segments.enumerated() {
                end += segment.duration
                if seconds < end { return index }
            }
            return max(0, segments.count - 1)
        }

        private static func attribute(_ name: String, in line: String) -> String? {
            guard let range = line.range(of: "\(name)=\"") else { return nil }
            let rest = line[range.upperBound...]
            guard let end = rest.firstIndex(of: "\"") else { return nil }
            return String(rest[..<end])
        }
    }

    // MARK: - Schedule

    public enum Phase: String, Codable, CaseIterable, Sendable {
        /// The session create call.
        case open
        /// The playlists and the first segments, before the first frame.
        case start
        /// Segments at playback speed.
        case paced
        case seek25 = "seek-25"
        case seek50 = "seek-50"
        case seek90 = "seek-90"

        static func seek(_ fraction: Double) -> Phase {
            switch fraction {
            case ..<0.375: .seek25
            case ..<0.7: .seek50
            default: .seek90
            }
        }
    }

    /// One request of the schedule.
    public struct Step: Equatable, Sendable {
        public var phase: Phase
        /// The resident path with its query, as the playlist names it.
        public var path: String
        /// A byte range for a direct file.
        public var range: ClosedRange<Int64>?
        /// Seconds after the phase starts. The soak sends the request at this
        /// time or, when the earlier request took longer, at once.
        public var at: Double

        public init(phase: Phase, path: String, range: ClosedRange<Int64>? = nil, at: Double = 0) {
            self.phase = phase
            self.path = path
            self.range = range
            self.at = at
        }
    }

    /// The media requests of an HLS session after its playlists: the init
    /// segment and the first segments, the segments at playback speed for
    /// `pacedSeconds`, then the first segments after each seek.
    public static func hlsSteps(_ playlist: Playlist, pacedSeconds: Double) -> [Step] {
        let segments = playlist.segments
        var steps: [Step] = []
        if let initURI = playlist.initURI { steps.append(Step(phase: .start, path: initURI)) }
        let first = min(startSegments, segments.count)
        steps += segments[0..<first].map { Step(phase: .start, path: $0.uri) }
        var at = 0.0
        var index = first
        while index < segments.count, at < pacedSeconds {
            steps.append(Step(phase: .paced, path: segments[index].uri, at: at))
            at += segments[index].duration
            index += 1
        }
        for fraction in seekFractions where !segments.isEmpty {
            let start = playlist.segmentIndex(at: fraction * playlist.totalSeconds)
            let end = min(segments.count, start + seekSegments)
            steps += segments[start..<end].map { Step(phase: .seek(fraction), path: $0.uri) }
        }
        return steps
    }

    /// The byte ranges of a direct file. AVPlayer first reads two bytes, then
    /// pieces. A piece is `directPieceSeconds` of media at the average bit
    /// rate, from 1 MB to 16 MB.
    public static func directSteps(
        path: String, fileSize: Int64, durationSeconds: Double?, pacedSeconds: Double
    ) -> [Step] {
        guard fileSize > 0 else { return [] }
        let piece = pieceBytes(fileSize: fileSize, durationSeconds: durationSeconds)
        func range(from offset: Int64) -> ClosedRange<Int64>? {
            guard offset < fileSize else { return nil }
            return offset...min(fileSize - 1, offset + piece - 1)
        }
        var steps = [Step(phase: .start, path: path, range: 0...min(1, fileSize - 1))]
        for index in 0..<Int64(startSegments) {
            guard let next = range(from: index * piece) else { break }
            steps.append(Step(phase: .start, path: path, range: next))
        }
        var at = 0.0
        var offset = Int64(startSegments) * piece
        while at < pacedSeconds, let next = range(from: offset) {
            steps.append(Step(phase: .paced, path: path, range: next, at: at))
            at += directPieceSeconds
            offset += piece
        }
        for fraction in seekFractions {
            let start = Int64(Double(fileSize) * fraction) / piece * piece
            for index in 0..<Int64(seekSegments) {
                guard let next = range(from: start + index * piece) else { break }
                steps.append(Step(phase: .seek(fraction), path: path, range: next))
            }
        }
        return steps
    }

    static func pieceBytes(fileSize: Int64, durationSeconds: Double?) -> Int64 {
        let megabyte: Int64 = 1_048_576
        guard let duration = durationSeconds, duration > 0 else { return 4 * megabyte }
        let bytes = Int64(Double(fileSize) / duration * directPieceSeconds)
        return min(16 * megabyte, max(megabyte, bytes))
    }

    // MARK: - Results

    /// One timed request.
    public struct Fetch: Codable, Equatable, Sendable {
        public var phase: Phase
        /// The file name (`seg_00012.m4s`, `playlist.m3u8`) or the byte range.
        public var resource: String
        public var status: Int?
        public var bytes: Int64
        /// Seconds from the request to the first byte of the answer.
        public var firstByteSeconds: Double?
        /// Seconds from the request to the last byte.
        public var lastByteSeconds: Double?
        public var error: String?

        public init(
            phase: Phase, resource: String, status: Int?, bytes: Int64,
            firstByteSeconds: Double?, lastByteSeconds: Double?, error: String? = nil
        ) {
            self.phase = phase
            self.resource = resource
            self.status = status
            self.bytes = bytes
            self.firstByteSeconds = firstByteSeconds
            self.lastByteSeconds = lastByteSeconds
            self.error = error
        }

        public var failed: Bool { error != nil || !(200..<300).contains(status ?? 0) }
        /// The session create call is the app's request, not AVPlayer's: it
        /// does not count against the media limits.
        public var isMedia: Bool { phase != .open }
        public var isSlow: Bool { isMedia && !failed && (lastByteSeconds ?? 0) > slowSeconds }
        /// No first byte within the AVPlayer limit, or no answer at all.
        public var isOverTimeout: Bool {
            isMedia && (firstByteSeconds.map { $0 > timeoutSeconds } ?? true)
        }
    }

    /// The numbers of one title or one mode.
    public struct Summary: Codable, Equatable, Sendable {
        public enum Verdict: String, Codable, Sendable {
            /// Every request answered within the slow limit.
            case ok
            /// At least one request took longer than `slowSeconds`.
            case slow
            /// A request failed or passed the AVPlayer limit.
            case failing
        }

        public var requests: Int
        public var failed: Int
        public var slow: Int
        public var overTimeout: Int
        /// The session create call.
        public var openSeconds: Double?
        /// From the create call to the last byte of the first media segment:
        /// what a viewer waits before the first frame.
        public var startSeconds: Double?
        /// The last byte of the first segment after each seek, by phase name.
        public var seekSeconds: [String: Double]
        public var firstByteP50: Double?
        public var firstByteP95: Double?
        public var lastByteP50: Double?
        public var lastByteP95: Double?
        public var lastByteMax: Double?
        /// The slowest media requests, at most 3.
        public var slowest: [Fetch]
        public var verdict: Verdict
    }

    /// Sums the requests of one title (or several titles of one mode).
    /// `startSeconds` and `seekSeconds` read the fetches in order, so pass the
    /// fetches of one title only when you need them.
    public static func summarize(_ fetches: [Fetch]) -> Summary {
        let media = fetches.filter(\.isMedia)
        let firstBytes = media.compactMap(\.firstByteSeconds).sorted()
        let lastBytes = media.filter { !$0.failed }.compactMap(\.lastByteSeconds).sorted()
        let open = fetches.first { $0.phase == .open }
        var start: Double?
        var elapsed = open?.lastByteSeconds ?? 0
        for fetch in fetches where fetch.phase == .start {
            elapsed += fetch.lastByteSeconds ?? 0
            if isMediaSegment(fetch.resource) {
                start = fetch.failed ? nil : elapsed
                break
            }
        }
        var seeks: [String: Double] = [:]
        for phase in [Phase.seek25, .seek50, .seek90] {
            if let fetch = fetches.first(where: { $0.phase == phase }), !fetch.failed, let seconds = fetch.lastByteSeconds {
                seeks[phase.rawValue] = seconds
            }
        }
        let failed = media.filter(\.failed).count
        let slow = media.filter(\.isSlow).count
        let overTimeout = media.filter(\.isOverTimeout).count
        let verdict: Summary.Verdict = failed > 0 || overTimeout > 0 || open?.failed == true
            ? .failing : (slow > 0 ? .slow : .ok)
        let slowest = media.filter { !$0.failed }
            .sorted { ($0.lastByteSeconds ?? 0) > ($1.lastByteSeconds ?? 0) }
        return Summary(
            requests: media.count,
            failed: failed,
            slow: slow,
            overTimeout: overTimeout,
            openSeconds: open?.failed == false ? open?.lastByteSeconds : nil,
            startSeconds: start,
            seekSeconds: seeks,
            firstByteP50: CargoPlaybackReport.percentile(firstBytes, 0.5),
            firstByteP95: CargoPlaybackReport.percentile(firstBytes, 0.95),
            lastByteP50: CargoPlaybackReport.percentile(lastBytes, 0.5),
            lastByteP95: CargoPlaybackReport.percentile(lastBytes, 0.95),
            lastByteMax: lastBytes.last,
            slowest: Array(slowest.prefix(3)),
            verdict: verdict
        )
    }

    /// A segment or a direct byte range: what the player decodes. Playlists
    /// and the init segment are not.
    static func isMediaSegment(_ resource: String) -> Bool {
        resource.hasPrefix("bytes ") && resource != "bytes 0-1"
            || resource.hasSuffix(".ts") || resource.hasSuffix(".m4s")
    }

    /// The file name of a resident path: `/v1/playback/stream/seg_00001.ts?session=x` is `seg_00001.ts`.
    public static func resourceName(path: String, range: ClosedRange<Int64>?) -> String {
        if let range { return "bytes \(range.lowerBound)-\(range.upperBound)" }
        let name = path.split(separator: "?").first.map(String.init) ?? path
        return name.split(separator: "/").last.map(String.init) ?? name
    }

    /// What Apple's own player did with a title (`--player`). The fetches say
    /// that the resident answers. Only this says that a screen can play it.
    public struct PlayerCheck: Codable, Equatable, Sendable {
        public var passed: Bool
        /// Why it did not pass: the player's error, or what did not happen.
        public var reason: String?
        /// From play to the first second of playback.
        public var startSeconds: Double?
        /// What the check left out, when it could not play the whole stream.
        public var note: String?

        public init(passed: Bool, reason: String?, startSeconds: Double?, note: String? = nil) {
            self.passed = passed
            self.reason = reason
            self.startSeconds = startSeconds
            self.note = note
        }
    }

    /// The media playlist of a master playlist that declares HDR or Dolby
    /// Vision. A player with no HDR screen drops such a variant before it
    /// loads one segment, so the check plays the media playlist in its place.
    /// Nil for any other master.
    public static func hdrVariant(master: String) -> String? {
        let marks = ["VIDEO-RANGE=PQ", "VIDEO-RANGE=HLG", "SUPPLEMENTAL-CODECS="]
        guard marks.contains(where: master.contains) else { return nil }
        return Playlist.parse(master).variants.first
    }

    /// One soaked title.
    public struct ItemResult: Codable, Equatable, Sendable {
        public var libraryItemID: String
        public var title: String
        /// The mode the planner picked from the probe. Nil for a title you named.
        public var plannedMode: String?
        /// The mode the resident used, from its stream list.
        public var mode: String?
        public var durationSeconds: Double?
        public var fetches: [Fetch]
        public var summary: Summary
        /// Why the soak of this title stopped early.
        public var stopped: String?
        /// Set when the soak ran with `--player`. A failed check makes the
        /// title failing, whatever the fetches say.
        public var player: PlayerCheck?

        public init(
            libraryItemID: String, title: String, plannedMode: String?, mode: String?,
            durationSeconds: Double?, fetches: [Fetch], stopped: String?, player: PlayerCheck? = nil
        ) {
            self.libraryItemID = libraryItemID
            self.title = title
            self.plannedMode = plannedMode
            self.mode = mode
            self.durationSeconds = durationSeconds
            self.fetches = fetches
            self.summary = CargoPlaybackSoak.summarize(fetches)
            if player?.passed == false { self.summary.verdict = .failing }
            self.stopped = stopped
            self.player = player
        }
    }

    /// The answer of `cargoctl playback soak`.
    public struct Report: Codable, Equatable, Sendable {
        public var generatedAt: Date
        public var client: Client
        public var pacedSeconds: Double
        /// One line per title: mode, title and the numbers.
        public var lines: [String]
        public var items: [ItemResult]
        /// The modes the sample wanted but found no title for.
        public var missingModes: [String]
        /// Set when the soak stopped, for example because a screen started to play.
        public var stopped: String?

        public init(
            generatedAt: Date, client: Client, pacedSeconds: Double, items: [ItemResult],
            missingModes: [String], stopped: String?
        ) {
            self.generatedAt = generatedAt
            self.client = client
            self.pacedSeconds = pacedSeconds
            self.items = items
            self.missingModes = missingModes
            self.stopped = stopped
            self.lines = items.map(CargoPlaybackSoak.line)
        }
    }

    /// `vod-hls · Lady Bird (2017): ok. open 0.4 s, start 0.9 s, seeks 0.5/0.6/0.5 s, 23 requests, last byte p95 0.4 s, max 0.6 s`
    public static func line(_ item: ItemResult) -> String {
        let summary = item.summary
        var parts: [String] = []
        if let open = summary.openSeconds { parts.append("open \(seconds(open))") }
        if let start = summary.startSeconds { parts.append("start \(seconds(start))") }
        let seeks = [Phase.seek25, .seek50, .seek90].map { summary.seekSeconds[$0.rawValue].map(number) ?? "?" }
        if !summary.seekSeconds.isEmpty { parts.append("seeks \(seeks.joined(separator: "/")) s") }
        parts.append("\(summary.requests) requests")
        if let p95 = summary.lastByteP95 { parts.append("last byte p95 \(seconds(p95))") }
        if let max = summary.lastByteMax { parts.append("max \(seconds(max))") }
        if summary.slow > 0 { parts.append("\(summary.slow) over \(Int(slowSeconds)) s") }
        if summary.overTimeout > 0 { parts.append("\(summary.overTimeout) past the \(Int(timeoutSeconds)) s player limit") }
        if summary.failed > 0 { parts.append("\(summary.failed) failed") }
        if let stopped = item.stopped { parts.append("stopped: \(stopped)") }
        if let player = item.player {
            if player.passed {
                parts.append("player plays" + (player.startSeconds.map { " in \(seconds($0))" } ?? "")
                    + (player.note.map { " (\($0))" } ?? ""))
            } else {
                parts.append("player failed: \(player.reason ?? "no reason")")
            }
        }
        let mode = item.mode ?? item.plannedMode ?? "unknown mode"
        return "\(mode) · \(item.title): \(summary.verdict.rawValue). " + parts.joined(separator: ", ")
    }

    static func seconds(_ value: Double) -> String { "\(number(value)) s" }

    static func number(_ value: Double) -> String {
        String(format: value < 10 ? "%.2f" : "%.1f", value)
    }
}
