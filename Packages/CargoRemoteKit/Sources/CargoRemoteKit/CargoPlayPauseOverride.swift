import Foundation

/// The play state a remote shows right after a tap on Play or Pause, until the screen reports it.
public struct CargoPlayPauseOverride: Equatable, Sendable {
    /// After this time the remote shows what the screen reports again, also when the command failed.
    public static let lifetime: TimeInterval = 6

    public let status: CargoRemotePlayerStatus
    /// The position of the title at the tap.
    public let position: Double
    public let date: Date

    public init(status: CargoRemotePlayerStatus, position: Double, date: Date) {
        self.status = status
        self.position = position
        self.date = date
    }

    /// True when the report of the screen replaces the override: the screen reached the state,
    /// it plays nothing now, or the override is too old.
    public func isDone(reported: CargoRemotePlayerStatus, now: Date) -> Bool {
        reported == status || [.idle, .ended, .failed].contains(reported)
            || now.timeIntervalSince(date) >= Self.lifetime
    }
}
