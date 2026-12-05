import Foundation

/// How a player on iPhone or Apple TV gets back a stream it lost. The resident
/// keeps playback sessions in memory only. After a restart it answers every
/// request of an old session with 410 `playback_session_gone`. The player then
/// asks for a new session for the same item and resumes at its position.
///
/// The player starts a check on three triggers: its item failed, its error log
/// shows HTTP 410, or it stalled for `stallSeconds`. The check asks the stream
/// URL for one byte until `action` returns something other than `.wait`.
public enum CargoPlaybackRecovery {
    /// The error code of an unknown or expired playback session.
    public static let sessionGoneCode = "playback_session_gone"
    public static let sessionGoneStatus = 410
    /// A stall this long starts a check. Shorter stalls are buffering.
    public static let stallSeconds: TimeInterval = 8
    /// The wait between two checks while the resident does not answer.
    public static let probeIntervalSeconds: TimeInterval = 3
    /// After this long without an answer the player shows its failure.
    public static let giveUpSeconds: TimeInterval = 90
    /// New sessions one player opens at most. More means a loop, not a restart.
    public static let maxRecoveries = 3

    public enum Trigger: Equatable, Sendable {
        case itemFailed
        case sessionGone
        case stalled
    }

    /// What one check of the stream URL found.
    public enum Probe: Equatable, Sendable {
        /// The resident serves the session.
        case alive
        /// The resident answered 410: the session is gone.
        case gone
        /// No answer, or a 5xx: the resident is down or restarting.
        case unreachable
    }

    public enum Action: Equatable, Sendable {
        /// Ask for a new session for the same item and resume.
        case recreate
        /// Check again after `probeIntervalSeconds`.
        case wait
        /// The stream is fine. AVPlayer recovers on its own.
        case keepPlaying
        /// Show the failure. The stream cannot come back.
        case fail
    }

    /// Maps the HTTP status of a check. `nil` means no answer.
    public static func probe(statusCode: Int?) -> Probe {
        guard let statusCode else { return .unreachable }
        if statusCode == sessionGoneStatus { return .gone }
        if statusCode >= 500 { return .unreachable }
        return .alive
    }

    /// The decision after one check. `elapsed` counts from the first check.
    public static func action(trigger: Trigger, probe: Probe, elapsed: TimeInterval, recoveries: Int) -> Action {
        switch probe {
        case .gone:
            return recoveries < maxRecoveries ? .recreate : .fail
        case .unreachable:
            return elapsed < giveUpSeconds ? .wait : .fail
        case .alive:
            switch trigger {
            case .stalled: return .keepPlaying
            case .itemFailed: return .fail
            // The log showed 410 but the session answers now: nothing to do.
            case .sessionGone: return .keepPlaying
            }
        }
    }

    /// True when an HTTP status in the player's error log means the session is gone.
    public static func isSessionGone(statusCode: Int) -> Bool {
        statusCode == sessionGoneStatus
    }

    /// Checks the stream URL until the rule decides. A cancelled task returns `.keepPlaying`.
    /// `onWaiting` runs once, when the first check finds no resident.
    @MainActor
    public static func decide(
        trigger: Trigger,
        recoveries: Int,
        interval: TimeInterval = probeIntervalSeconds,
        check: @escaping @Sendable () async -> Probe,
        onWaiting: () -> Void = {}
    ) async -> Action {
        let start = Date()
        var toldWaiting = false
        while !Task.isCancelled {
            let result = await check()
            let next = action(trigger: trigger, probe: result, elapsed: Date().timeIntervalSince(start), recoveries: recoveries)
            guard next == .wait else { return next }
            if !toldWaiting {
                toldWaiting = true
                onWaiting()
            }
            try? await Task.sleep(for: .seconds(interval))
        }
        return .keepPlaying
    }

    /// Asks the stream URL for its first byte. Stream URLs carry the session
    /// as their capability, so the request needs no token.
    public static func check(_ url: URL) async -> Probe {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else { return .unreachable }
        return probe(statusCode: http.statusCode)
    }
}
