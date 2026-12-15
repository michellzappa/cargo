import Foundation

/// What the Mac widget shows: one row per screen that plays (#125).
///
/// The Mac app writes it as JSON to `now-playing.json` in the App Group container. The widget reads it.
/// It is not a wire type: only the Mac app and its widget extension read it, and the extension has no
/// token and no network. Nothing in it names a path, a token or a URL.
public struct CargoNowPlayingWidgetSnapshot: Codable, Equatable, Sendable {
    public struct Row: Codable, Equatable, Identifiable, Sendable {
        /// The screen's client ID.
        public var id: UUID
        public var screenName: String
        public var title: String?
        /// "S2 E4" for an episode, nil for a movie or a video.
        public var episode: String?
        public var status: CargoRemotePlayerStatus
        /// 0 to 1, in steps of 0.01. Nil when the length is unknown.
        public var progress: Double?

        public init(
            id: UUID, screenName: String, title: String?, episode: String? = nil,
            status: CargoRemotePlayerStatus, progress: Double? = nil
        ) {
            self.id = id
            self.screenName = screenName
            self.title = title
            self.episode = episode
            self.status = status
            self.progress = progress
        }

        public var isPlaying: Bool { status == .playing }
    }

    /// The file name inside the App Group container.
    public static let fileName = "now-playing.json"
    /// The Info.plist key that holds the App Group identifier. The Mac app and the widget read the same key.
    public static let appGroupInfoKey = "CargoAppGroup"
    /// A snapshot older than this shows as empty. It covers a Mac app that quit while a screen played.
    public static let staleAfterSeconds: TimeInterval = 15 * 60
    /// The writer repeats an unchanged, non-empty snapshot after this long, so a long film never goes stale.
    public static let heartbeatSeconds: TimeInterval = 5 * 60
    /// The writer writes at most once in this time.
    public static let minimumWriteSeconds: TimeInterval = 5

    public var updatedAt: Date
    public var rows: [Row]

    public init(updatedAt: Date, rows: [Row]) {
        self.updatedAt = updatedAt
        self.rows = rows
    }

    /// The screens that play, loading or paused. Idle, ended and failed screens drop out. Playing screens
    /// come first, then loading, then paused, each group by screen name.
    public static func make(players: [CargoRemotePlayerState], now: Date) -> CargoNowPlayingWidgetSnapshot {
        func rank(_ status: CargoRemotePlayerStatus) -> Int? {
            switch status {
            case .playing: 0
            case .loading: 1
            case .paused: 2
            case .idle, .ended, .failed: nil
            }
        }
        let rows = players
            .compactMap { player -> (Int, Row)? in
                guard let rank = rank(player.status) else { return nil }
                let title = player.title?.trimmingCharacters(in: .whitespacesAndNewlines)
                var episode: String?
                if let season = player.season, let number = player.episode {
                    episode = CargoEpisodeCode.text(season: season, episode: number)
                }
                var progress: Double?
                if let duration = player.durationSeconds, duration > 0, duration.isFinite, player.positionSeconds.isFinite {
                    let fraction = min(1, max(0, player.positionSeconds / duration))
                    progress = (fraction * 100).rounded() / 100
                }
                return (rank, Row(
                    id: player.screenID, screenName: player.screenName,
                    title: title?.isEmpty == false ? title : nil, episode: episode,
                    status: player.status, progress: progress
                ))
            }
            .sorted { lhs, rhs in
                if lhs.0 != rhs.0 { return lhs.0 < rhs.0 }
                let order = lhs.1.screenName.localizedCaseInsensitiveCompare(rhs.1.screenName)
                if order != .orderedSame { return order == .orderedAscending }
                return lhs.1.id.uuidString < rhs.1.id.uuidString
            }
            .map(\.1)
        return CargoNowPlayingWidgetSnapshot(updatedAt: now, rows: rows)
    }

    public static let empty = CargoNowPlayingWidgetSnapshot(updatedAt: .distantPast, rows: [])

    /// True when the rows differ. The time of the write does not count.
    public func hasSameRows(as other: CargoNowPlayingWidgetSnapshot) -> Bool { rows == other.rows }

    public func isStale(at now: Date) -> Bool { now.timeIntervalSince(updatedAt) > Self.staleAfterSeconds }

    /// The rows the widget draws: none when the snapshot is stale.
    public func visibleRows(at now: Date) -> [Row] { isStale(at: now) ? [] : rows }

    /// Whether the writer writes `next` now.
    /// - Rows changed: write, but not more than once in `minimumWriteSeconds`.
    /// - Rows unchanged and not empty: write again after `heartbeatSeconds`.
    /// - Rows unchanged and empty: never.
    public static func shouldWrite(
        previous: CargoNowPlayingWidgetSnapshot?, next: CargoNowPlayingWidgetSnapshot, lastWriteAt: Date?, now: Date
    ) -> Bool {
        guard let previous, let lastWriteAt else { return true }
        if next.hasSameRows(as: previous) {
            return !next.rows.isEmpty && now.timeIntervalSince(lastWriteAt) >= heartbeatSeconds
        }
        return now.timeIntervalSince(lastWriteAt) >= minimumWriteSeconds
    }

    // MARK: Coding

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public func encoded() throws -> Data { try Self.encoder.encode(self) }

    /// A file that does not decode (a newer or older build) reads as empty, never as an error.
    public static func decoded(from data: Data) -> CargoNowPlayingWidgetSnapshot {
        (try? decoder.decode(CargoNowPlayingWidgetSnapshot.self, from: data)) ?? .empty
    }
}
