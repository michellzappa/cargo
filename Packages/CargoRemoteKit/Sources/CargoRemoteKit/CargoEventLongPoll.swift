import Foundation

/// The client rule for the resident's long poll (`GET /v1/events?since=&wait=`, cargo#474).
/// A client asks with `wait` and reads the answer. This type says how long to pause before the next
/// call, so that a resident that ignores `wait` (an older build) never makes the loop spin.
public enum CargoEventLongPoll {
    /// Seconds a client asks the resident to hold the request. The resident clamps it to the same value.
    public static let waitSeconds = 25
    /// An answer that comes back sooner than this with no change did not wait.
    public static let heldAtLeast: TimeInterval = 1
    /// Least time between two calls after an answer with a change.
    public static let minimumSpacing: TimeInterval = 0.5

    /// - Parameters:
    ///   - elapsed: seconds from the call to its answer.
    ///   - changed: `true` when the answer carried a change, `false` when it carried none, `nil` when the call failed.
    ///   - fallback: the pause an older resident gets (the client's old poll interval).
    public static func pause(afterAnswerIn elapsed: TimeInterval, changed: Bool?, fallback: TimeInterval) -> TimeInterval {
        switch changed {
        case nil:
            return fallback
        case true?:
            return max(0, minimumSpacing - elapsed)
        case false?:
            return elapsed >= heldAtLeast ? 0 : fallback
        }
    }
}
