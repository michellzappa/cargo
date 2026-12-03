import Foundation

/// Moves a title from one screen to another at the same position.
public enum CargoHandoff {
    /// A position this close to the end restarts at 0. The viewer saw it all.
    public static let restartWithinSeconds: Double = 15

    /// The position to hand over. Nil means "from the start".
    public static func startPosition(positionSeconds: Double, durationSeconds: Double?) -> Double? {
        guard positionSeconds.isFinite, positionSeconds > 0 else { return nil }
        if let duration = durationSeconds, duration > 0, positionSeconds >= duration - restartWithinSeconds {
            return nil
        }
        return positionSeconds.rounded(.down)
    }

    /// The `play` command a target screen needs to continue what `player`
    /// shows, with the position the caller measured (the screen's reported
    /// position plus the time since the report). Nil when `player` plays nothing.
    public static func playAction(
        for player: CargoRemotePlayerState,
        positionSeconds: Double? = nil
    ) -> CargoRemotePlayerAction? {
        guard let itemID = player.libraryItemID, isTransferable(player.status) else { return nil }
        let position = startPosition(
            positionSeconds: positionSeconds ?? player.positionSeconds,
            durationSeconds: player.durationSeconds
        )
        return .play(libraryItemID: itemID, season: player.season, episode: player.episode, startAt: position ?? 0, audience: player.audience)
    }

    public static func isTransferable(_ status: CargoRemotePlayerStatus) -> Bool {
        [.playing, .paused, .loading].contains(status)
    }

    /// The position of a screen now: the reported position plus the time that
    /// passed since the report while it plays.
    public static func estimatedPosition(of player: CargoRemotePlayerState, at now: Date) -> Double {
        var value = player.positionSeconds
        if player.status == .playing { value += max(0, now.timeIntervalSince(player.updatedAt)) }
        if let duration = player.durationSeconds { value = min(value, duration) }
        return max(0, value)
    }

    /// Screens a title can move to: every other online screen.
    public static func targets(from source: CargoRemotePlayerState, among players: [CargoRemotePlayerState]) -> [CargoRemotePlayerState] {
        players.filter { $0.screenID != source.screenID && $0.platform == "tvOS" }
    }
}
