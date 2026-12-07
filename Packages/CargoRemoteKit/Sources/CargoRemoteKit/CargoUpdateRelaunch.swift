import Foundation

/// The rule that holds a Sparkle install relaunch while a screen plays. A relaunch quits Cargo and
/// stops every stream. The relaunch waits until nothing plays, then a quiet period passes, then it runs.
/// A time cap keeps an always-busy house from blocking an update for ever: after the cap the relaunch
/// runs at the next idle moment, and the quiet period no longer applies.
public enum CargoUpdateRelaunch {
    /// Quiet time after the last stream ends before the relaunch runs.
    public static let quietPeriod: TimeInterval = 30
    /// Longest total wait. After this, the relaunch runs as soon as nothing plays.
    public static let maximumWait: TimeInterval = 6 * 3_600

    public enum Decision: Equatable, Sendable {
        /// Run the relaunch now.
        case relaunch
        /// Hold. Ask again at `checkAt`, or earlier when a stream starts or ends.
        case postpone(checkAt: Date)
    }

    /// - Parameters:
    ///   - playing: True while a player plays or a stream sends bytes.
    ///   - heldSince: When Sparkle first asked to relaunch.
    ///   - lastActiveAt: The last moment `playing` was true, or nil if it never was while held.
    ///   - now: The current time.
    public static func decide(
        playing: Bool, heldSince: Date, lastActiveAt: Date?, now: Date,
        quietPeriod: TimeInterval = CargoUpdateRelaunch.quietPeriod,
        maximumWait: TimeInterval = CargoUpdateRelaunch.maximumWait
    ) -> Decision {
        let capAt = heldSince.addingTimeInterval(maximumWait)
        let capped = now >= capAt
        if playing {
            return capped ? .postpone(checkAt: now.addingTimeInterval(quietPeriod)) : .postpone(checkAt: min(capAt, now.addingTimeInterval(quietPeriod)))
        }
        if capped { return .relaunch }
        guard let lastActiveAt else { return .relaunch }
        let quietAt = lastActiveAt.addingTimeInterval(quietPeriod)
        return now >= quietAt ? .relaunch : .postpone(checkAt: min(quietAt, capAt))
    }

    /// One line for the log when a relaunch is held.
    public static func logLine(version: String?, playing: Bool, checkAt: Date, now: Date) -> String {
        let seconds = max(0, Int(checkAt.timeIntervalSince(now).rounded()))
        let what = version.map { "update \($0)" } ?? "update"
        return "Holding the relaunch for \(what): \(playing ? "a screen plays" : "waiting for a quiet moment"), next check in \(seconds) s"
    }
}
