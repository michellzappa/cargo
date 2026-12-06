import Foundation

/// One finished playback session, as the resident saw it. The resident keeps
/// the last `CargoPlaybackReport.historyLimit` records on disk.
public struct CargoPlaybackRun: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var client: String
    /// `direct`, `remux` or `transcode`.
    public var mode: String
    public var startedAt: Date
    public var endedAt: Date
    /// Seconds from the session create call to the first media byte.
    public var startSeconds: Double?
    public var bytes: Int64
    /// The highest stall count the player reported.
    public var stalls: Int
    /// The sum of the stall lengths the player reported.
    public var stallSeconds: Double
    /// Player failures the screen posted to `/v1/playback/errors`.
    public var errors: Int
    public var lastError: String?

    public init(
        id: String, title: String, client: String, mode: String, startedAt: Date, endedAt: Date,
        startSeconds: Double?, bytes: Int64, stalls: Int, stallSeconds: Double, errors: Int, lastError: String?
    ) {
        self.id = id
        self.title = title
        self.client = client
        self.mode = mode
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.startSeconds = startSeconds
        self.bytes = bytes
        self.stalls = stalls
        self.stallSeconds = stallSeconds
        self.errors = errors
        self.lastError = lastError
    }

    public var seconds: Double { max(0, endedAt.timeIntervalSince(startedAt)) }
    public var hasProblem: Bool { stalls > 0 || errors > 0 }
}

/// The playback numbers to improve (cargo#196): start time, stalls per hour
/// and errors, over the sessions since a date. `cargoctl playback report`.
public struct CargoPlaybackReport: Codable, Equatable, Sendable {
    public static let historyLimit = 1000

    public struct Count: Codable, Equatable, Sendable {
        public var name: String
        public var sessions: Int
        public var stalls: Int
        public var errors: Int
    }

    public var since: Date
    public var sessions: Int
    public var hours: Double
    public var medianStartSeconds: Double?
    public var p95StartSeconds: Double?
    public var stalls: Int
    public var stallSeconds: Double
    public var stallsPerHour: Double?
    public var errors: Int
    public var sessionsWithProblems: Int
    public var byMode: [Count]
    public var byClient: [Count]
    public var commonErrors: [Count]
    /// The sessions with stalls or errors, worst first, at most 10.
    public var worst: [CargoPlaybackRun]

    public static func make(records: [CargoPlaybackRun], since: Date) -> CargoPlaybackReport {
        let sessions = records.filter { $0.endedAt >= since }
        let seconds = sessions.reduce(0) { $0 + $1.seconds }
        let hours = seconds / 3600
        let starts = sessions.compactMap(\.startSeconds).sorted()
        let stalls = sessions.reduce(0) { $0 + $1.stalls }
        func counts(_ key: (CargoPlaybackRun) -> String?) -> [Count] {
            var result: [String: Count] = [:]
            for session in sessions {
                guard let name = key(session) else { continue }
                var count = result[name] ?? Count(name: name, sessions: 0, stalls: 0, errors: 0)
                count.sessions += 1
                count.stalls += session.stalls
                count.errors += session.errors
                result[name] = count
            }
            return result.values.sorted { ($0.sessions, $1.name) > ($1.sessions, $0.name) }
        }
        let worst = sessions.filter(\.hasProblem).sorted {
            ($0.errors, $0.stalls, $0.stallSeconds) > ($1.errors, $1.stalls, $1.stallSeconds)
        }
        return CargoPlaybackReport(
            since: since,
            sessions: sessions.count,
            hours: hours,
            medianStartSeconds: percentile(starts, 0.5),
            p95StartSeconds: percentile(starts, 0.95),
            stalls: stalls,
            stallSeconds: sessions.reduce(0) { $0 + $1.stallSeconds },
            stallsPerHour: hours >= 0.05 ? Double(stalls) / hours : nil,
            errors: sessions.reduce(0) { $0 + $1.errors },
            sessionsWithProblems: worst.count,
            byMode: counts { $0.mode },
            byClient: counts { $0.client },
            commonErrors: Array(counts { $0.lastError }.prefix(5)),
            worst: Array(worst.prefix(10))
        )
    }

    /// Nearest-rank percentile of sorted values. Nil for no values.
    static func percentile(_ sorted: [Double], _ fraction: Double) -> Double? {
        guard !sorted.isEmpty else { return nil }
        let rank = Int((fraction * Double(sorted.count)).rounded(.up))
        return sorted[min(sorted.count, max(1, rank)) - 1]
    }
}
