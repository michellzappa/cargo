import CargoRemoteKit
import Foundation
import os

/// How Cargo serves one playback session.
enum CargoStreamMode: String, Codable, Sendable {
    case direct
    case remux
    case transcode
    /// YouTube's own HLS, relayed by the resident with no ffmpeg (cargo#495).
    case youtubeRelay = "youtube-relay"

    var label: String {
        switch self {
        case .direct: "Direct file"
        case .remux: "Remux to HLS"
        case .transcode: "Transcode to HLS"
        case .youtubeRelay: "YouTube relay"
        }
    }
}

/// What Cargo knows about a stream when the player opens its session.
struct CargoStreamInfo: Codable, Equatable, Sendable {
    var title: String
    var client: String
    var mode: CargoStreamMode
    var sourceWidth: Int?
    var sourceHeight: Int?
    var videoCodec: String?
    var sourceBitsPerSecond: Double?
    /// How the resident serves the file: mode, codecs and what the client
    /// decodes (`CargoPlaybackSessionRecord.streamPlanText`). `youtube-relay` for a relayed
    /// YouTube video, nil for any other YouTube stream.
    var plan: String? = nil
    /// True for a `cargoctl playback soak` session. It shows in the stream
    /// list and slows builds like a screen, but it leaves no playback record.
    var isSoak: Bool? = nil
}

/// One active stream with its current delivery rate.
struct CargoStreamSnapshot: Codable, Equatable, Sendable {
    var id: String
    var info: CargoStreamInfo
    var startedAt: Date
    var idleSeconds: Double
    var bytesSent: Int64
    var rateBitsPerSecond: Double
    /// Seconds since Cargo last handed a byte of this stream to the network.
    var secondsSinceLastByte: Double?
    /// The player's last report, when it is recent.
    var player: CargoPlaybackHealthReport?

    var summary: String {
        var parts = [info.client, info.title, info.mode.label, "\(Self.rate(rateBitsPerSecond)) sent"]
        if let source = sourceLabel { parts.append("source \(source)") }
        if let player = playerLabel { parts.append(player) }
        return parts.joined(separator: " · ")
    }

    /// What the player reports: "stalled" or its rate, its buffer and its stalls.
    var playerLabel: String? {
        guard let player else { return nil }
        var parts: [String] = []
        if player.event == .stallStart { parts.append("STALLED") }
        if let observed = player.observedBitsPerSecond, observed > 0 { parts.append("player gets \(Self.rate(observed))") }
        if let buffered = player.bufferedSeconds { parts.append(String(format: "%.0f s buffered", buffered)) }
        parts.append(player.stallCount == 1 ? "1 stall" : "\(player.stallCount) stalls")
        return parts.joined(separator: ", ")
    }

    var sourceLabel: String? {
        var parts: [String] = []
        if let height = info.sourceHeight { parts.append("\(height)p") }
        if let codec = info.videoCodec { parts.append(Self.codecName(codec)) }
        if let bits = info.sourceBitsPerSecond, bits > 0 { parts.append(Self.rate(bits)) }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    static func rate(_ bitsPerSecond: Double) -> String {
        if bitsPerSecond >= 1_000_000 {
            return String(format: "%.1f Mbps", bitsPerSecond / 1_000_000)
        }
        return String(format: "%.0f kbps", bitsPerSecond / 1000)
    }

    static func codecName(_ codec: String) -> String {
        switch codec.lowercased() {
        case "h264": "H.264"
        case "hevc", "h265": "HEVC"
        case "av1": "AV1"
        case "vp9": "VP9"
        case "mpeg4": "MPEG-4"
        default: codec.uppercased()
        }
    }
}

/// Bytes sent in a short rolling window. The rate is bits per second over
/// the window, or over the stream's age while the stream is younger.
struct CargoRateWindow: Equatable, Sendable {
    static let seconds: TimeInterval = 5

    private var entries: [(at: Date, bytes: Int64)] = []

    mutating func add(_ bytes: Int64, at now: Date) {
        entries.append((now, bytes))
        trim(now: now)
    }

    mutating func trim(now: Date) {
        let cutoff = now.addingTimeInterval(-Self.seconds)
        entries.removeAll { $0.at < cutoff }
    }

    func bitsPerSecond(now: Date, since start: Date) -> Double {
        let cutoff = now.addingTimeInterval(-Self.seconds)
        let bytes = entries.filter { $0.at >= cutoff }.reduce(Int64(0)) { $0 + $1.bytes }
        let span = min(Self.seconds, max(1, now.timeIntervalSince(start)))
        return Double(bytes) * 8 / span
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entries.count == rhs.entries.count
            && zip(lhs.entries, rhs.entries).allSatisfy { $0.at == $1.at && $0.bytes == $1.bytes }
    }
}

/// The pure state of all streams. HLS segment requests of one session
/// share one stream key. A stream ends after `idleLimit` seconds without a
/// byte or an open request. The caller passes the clock.
struct CargoStreamTracker: Sendable {
    static let idleLimit: TimeInterval = 15
    static let sessionLifetime: TimeInterval = 6 * 60 * 60

    private struct Stream {
        var info: CargoStreamInfo
        let startedAt: Date
        var lastActivity: Date
        var bytes: Int64 = 0
        var openRequests = 0
        var window = CargoRateWindow()
        var lastByte: Date?
        var player: (report: CargoPlaybackHealthReport, at: Date)?
        var registeredAt: Date?
        var firstByte: Date?
        var stalls = 0
        var stallSeconds: Double = 0
        var errors = 0
        var lastError: String?
    }

    /// A player report older than this no longer shows.
    static let playerReportLifetime: TimeInterval = 45

    private var sessions: [String: (info: CargoStreamInfo, registeredAt: Date)] = [:]
    /// Sessions whose stream already sent a first byte. A later stream of the
    /// same session (after a pause longer than `idleLimit`) gets no start
    /// time: the time since the create call is then the pause (cargo#196).
    private var startedSessions: Set<String> = []
    private var streams: [String: Stream] = [:]
    /// Streams of a known session that ended since the last `takeFinished`.
    private var finished: [CargoPlaybackRun] = []

    mutating func register(session: String, info: CargoStreamInfo, now: Date) {
        sessions = sessions.filter { now.timeIntervalSince($0.value.registeredAt) < Self.sessionLifetime }
        startedSessions = startedSessions.filter { sessions[$0] != nil }
        sessions[session] = (info, now)
    }

    /// `session` is the playback session ID of the request, if any.
    /// A request without a known session falls back to its remote address.
    private func resolve(session: String?, remote: String?) -> (key: String, info: CargoStreamInfo) {
        if let session, let known = sessions[session] { return (session, known.info) }
        let client = remote ?? "Unknown client"
        let key = "remote:\(client)"
        return (key, CargoStreamInfo(title: "Unknown title", client: client, mode: .direct))
    }

    @discardableResult
    mutating func begin(session: String?, remote: String?, now: Date) -> String {
        let resolved = resolve(session: session, remote: remote)
        var stream = streams[resolved.key] ?? newStream(key: resolved.key, info: resolved.info, now: now)
        stream.openRequests += 1
        stream.lastActivity = now
        streams[resolved.key] = stream
        return resolved.key
    }

    mutating func add(bytes: Int64, key: String, now: Date) {
        guard var stream = streams[key] else { return }
        stream.bytes += bytes
        stream.lastActivity = now
        stream.lastByte = now
        if stream.firstByte == nil {
            stream.firstByte = now
            if sessions[key] != nil { startedSessions.insert(key) }
        }
        stream.window.add(bytes, at: now)
        streams[key] = stream
    }

    mutating func end(key: String, now: Date) {
        guard var stream = streams[key] else { return }
        stream.openRequests = max(0, stream.openRequests - 1)
        stream.lastActivity = now
        streams[key] = stream
    }

    /// A player report keeps its stream alive: a player with a long buffer
    /// can go longer than `idleLimit` without a request. Returns the stream
    /// as it is now, for the log line. Nil for an unknown session.
    mutating func recordPlayer(_ report: CargoPlaybackHealthReport, now: Date) -> CargoStreamSnapshot? {
        let key = report.playbackSessionID
        if streams[key] == nil {
            guard let known = sessions[key] else { return nil }
            streams[key] = newStream(key: key, info: known.info, now: now)
        }
        streams[key]?.player = (report, now)
        if let stalls = streams[key]?.stalls, report.stallCount > stalls { streams[key]?.stalls = report.stallCount }
        if report.event == .stallEnd, let seconds = report.stallSeconds, seconds > 0 {
            streams[key]?.stallSeconds += seconds
        }
        streams[key]?.lastActivity = now
        return streams[key].map { snapshot(key: key, stream: $0, now: now) }
    }

    /// Counts a player failure on the session's stream. Unknown sessions are ignored.
    mutating func recordError(session: String, message: String, now: Date) {
        if streams[session] == nil {
            guard let known = sessions[session] else { return }
            streams[session] = newStream(key: session, info: known.info, now: now)
        }
        streams[session]?.errors += 1
        streams[session]?.lastError = message
        streams[session]?.lastActivity = now
    }

    /// The finished sessions since the last call.
    mutating func takeFinished() -> [CargoPlaybackRun] {
        defer { finished = [] }
        return finished
    }

    private func newStream(key: String, info: CargoStreamInfo, now: Date) -> Stream {
        var stream = Stream(info: info, startedAt: now, lastActivity: now)
        stream.registeredAt = startedSessions.contains(key) ? nil : sessions[key]?.registeredAt
        return stream
    }

    mutating func snapshots(now: Date) -> [CargoStreamSnapshot] {
        for (key, stream) in streams
        where stream.openRequests == 0 && now.timeIntervalSince(stream.lastActivity) >= Self.idleLimit {
            streams[key] = nil
            guard sessions[key] != nil, stream.info.isSoak != true else { continue }
            finished.append(CargoPlaybackRun(
                id: key, title: stream.info.title, client: stream.info.client, mode: stream.info.mode.rawValue,
                startedAt: stream.startedAt, endedAt: stream.lastActivity,
                startSeconds: stream.registeredAt.flatMap { registered in
                    stream.firstByte.map { max(0, $0.timeIntervalSince(registered)) }
                },
                bytes: stream.bytes, stalls: stream.stalls, stallSeconds: stream.stallSeconds,
                errors: stream.errors, lastError: stream.lastError
            ))
        }
        return streams.map { key, stream in snapshot(key: key, stream: stream, now: now) }
            .sorted { ($0.info.client, $0.startedAt) < ($1.info.client, $1.startedAt) }
    }

    private func snapshot(key: String, stream: Stream, now: Date) -> CargoStreamSnapshot {
        let player = stream.player.flatMap { now.timeIntervalSince($0.at) < Self.playerReportLifetime ? $0.report : nil }
        return CargoStreamSnapshot(
            id: key,
            info: stream.info,
            startedAt: stream.startedAt,
            idleSeconds: max(0, now.timeIntervalSince(stream.lastActivity)),
            bytesSent: stream.bytes,
            rateBitsPerSecond: stream.window.bitsPerSecond(now: now, since: stream.startedAt),
            secondsSinceLastByte: stream.lastByte.map { max(0, now.timeIntervalSince($0)) },
            player: player
        )
    }
}

/// The HTTP event loop records media writes. The Mac settings page reads a copy.
final class CargoStreamMetrics: Sendable {
    struct Delivery: Sendable {
        let bytes: Int64
        let duration: Duration
        let finishedAt: Date
    }

    struct Snapshot: Sendable {
        var activeTransfers = 0
        var completedTransfers = 0
        var interruptedTransfers = 0
        var failedRequests = 0
        var lastFailureStatus: Int?
        var lastDelivery: Delivery?
    }

    private struct State: Sendable {
        var totals = Snapshot()
        var tracker = CargoStreamTracker()
        /// Finished sessions, oldest first, at most `CargoPlaybackReport.historyLimit`.
        var history: [CargoPlaybackRun] = []
    }

    private let state: OSAllocatedUnfairLock<State>
    /// The file that keeps finished sessions across restarts. Nil keeps them in memory only.
    private let historyURL: URL?
    private let writer = DispatchQueue(label: "app.cargo.Cargo.playback-history")

    init(historyURL: URL? = nil) {
        self.historyURL = historyURL
        var initial = State()
        if let historyURL, let data = try? Data(contentsOf: historyURL) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            initial.history = (try? decoder.decode([CargoPlaybackRun].self, from: data)) ?? []
        }
        state = OSAllocatedUnfairLock(initialState: initial)
    }

    /// The file in Application Support that the resident uses.
    static var defaultHistoryURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Cargo", isDirectory: true)
            .appendingPathComponent("playback-sessions.json")
    }

    /// Finished sessions, newest first.
    func sessionHistory() -> [CargoPlaybackRun] {
        _ = streams()
        return state.withLock { Array($0.history.reversed()) }
    }

    func recordError(session: String, message: String, now: Date = .now) {
        state.withLock { $0.tracker.recordError(session: session, message: message, now: now) }
    }

    func snapshot() -> Snapshot {
        state.withLock { $0.totals }
    }

    /// The active streams, one per playback session.
    func streams(now: Date = .now) -> [CargoStreamSnapshot] {
        let (streams, history) = state.withLock { state -> ([CargoStreamSnapshot], [CargoPlaybackRun]?) in
            let streams = state.tracker.snapshots(now: now)
            let finished = state.tracker.takeFinished()
            guard !finished.isEmpty else { return (streams, nil) }
            state.history.append(contentsOf: finished)
            if state.history.count > CargoPlaybackReport.historyLimit {
                state.history.removeFirst(state.history.count - CargoPlaybackReport.historyLimit)
            }
            return (streams, state.history)
        }
        if let history, let historyURL { save(history, to: historyURL) }
        return streams
    }

    private func save(_ history: [CargoPlaybackRun], to url: URL) {
        writer.async {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            guard let data = try? encoder.encode(history) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    /// Records a player report. Returns the stream as it is now, or nil for an unknown session.
    func recordPlayer(_ report: CargoPlaybackHealthReport, now: Date = .now) -> CargoStreamSnapshot? {
        state.withLock { $0.tracker.recordPlayer(report, now: now) }
    }

    func register(session: String, info: CargoStreamInfo, now: Date = .now) {
        state.withLock { $0.tracker.register(session: session, info: info, now: now) }
    }

    /// Starts one media transfer. Returns the key of its stream.
    @discardableResult
    func beginTransfer(session: String? = nil, remote: String? = nil, now: Date = .now) -> String {
        state.withLock {
            $0.totals.activeTransfers += 1
            return $0.tracker.begin(session: session, remote: remote, now: now)
        }
    }

    func recordBytes(_ bytes: Int64, stream key: String, now: Date = .now) {
        state.withLock { $0.tracker.add(bytes: bytes, key: key, now: now) }
    }

    func endTransfer(bytes: Int64, duration: Duration, completed: Bool, stream key: String? = nil, now: Date = .now) {
        state.withLock {
            $0.totals.activeTransfers -= 1
            if let key { $0.tracker.end(key: key, now: now) }
            if completed {
                $0.totals.completedTransfers += 1
                $0.totals.lastDelivery = Delivery(bytes: bytes, duration: duration, finishedAt: now)
            } else {
                $0.totals.interruptedTransfers += 1
            }
        }
    }

    func recordFailure(status: Int? = nil) {
        state.withLock {
            $0.totals.failedRequests += 1
            if let status { $0.totals.lastFailureStatus = status }
        }
    }
}

/// What the resident saw when a player reported a stall, and a first guess
/// at the cause. The guess only points where to look: the numbers stay in the log.
struct CargoStallContext: Equatable, Sendable {
    /// A sample with less media than this ahead of the play head is logged.
    static let lowBufferSeconds: Double = 10
    /// A load average this many times the core count means work waits for a core.
    static let busyLoadPerCore: Double = 1.5
    /// Cargo sent a byte this recently: it was not the one that stopped.
    static let recentByteSeconds: Double = 3

    var loadAverage: Double?
    var cores: Int?
    var secondsSinceLastByte: Double?
    var sendBitsPerSecond: Double?
    var sourceBitsPerSecond: Double?
    var buildsThrottled: Int

    var isMacBusy: Bool {
        guard let loadAverage, let cores, cores > 0 else { return false }
        return loadAverage >= Double(cores) * Self.busyLoadPerCore
    }

    var likelyCause: String {
        if isMacBusy {
            return "Mac busy: load \(Self.number(loadAverage)) on \(cores ?? 0) cores"
        }
        if let since = secondsSinceLastByte, since <= Self.recentByteSeconds {
            return "network: Cargo was sending, the player did not get it in time"
        }
        if let since = secondsSinceLastByte {
            return String(format: "no request: Cargo sent nothing for %.0f s", since)
        }
        return "no request: Cargo has sent nothing on this stream"
    }

    var text: String {
        var parts = ["load \(Self.number(loadAverage))/\(cores.map(String.init) ?? "?") cores"]
        if let send = sendBitsPerSecond { parts.append("sending \(CargoStreamSnapshot.rate(send))") }
        if let source = sourceBitsPerSecond, source > 0 { parts.append("source \(CargoStreamSnapshot.rate(source))") }
        if let since = secondsSinceLastByte { parts.append(String(format: "last byte %.1f s ago", since)) }
        parts.append("builds in background \(buildsThrottled)")
        return parts.joined(separator: ", ")
    }

    static func playerText(_ report: CargoPlaybackHealthReport) -> String {
        var parts = [report.platform]
        if let position = report.positionSeconds { parts.append(String(format: "at %.0f s", position)) }
        if let buffered = report.bufferedSeconds { parts.append(String(format: "%.1f s buffered", buffered)) }
        if let observed = report.observedBitsPerSecond, observed > 0 { parts.append("gets \(CargoStreamSnapshot.rate(observed))") }
        if let indicated = report.indicatedBitsPerSecond, indicated > 0 { parts.append("needs \(CargoStreamSnapshot.rate(indicated))") }
        parts.append("stalls \(report.stallCount)")
        return parts.joined(separator: ", ")
    }

    private static func number(_ value: Double?) -> String {
        value.map { String(format: "%.1f", $0) } ?? "?"
    }
}
