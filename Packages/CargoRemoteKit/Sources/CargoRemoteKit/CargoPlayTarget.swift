import Foundation

/// Where a play command goes: the device that asks, or one screen.
public enum CargoPlayTarget: Hashable, Sendable {
    case thisDevice
    case screen(UUID)
}

/// The one rule for the current play target on a phone.
public enum CargoPlayTargetRule {
    /// - `defaultScreenID`: the Default Screen from Settings. It always wins.
    /// - `sessionTarget`: a one-off choice made since the Default Screen was set.
    /// - `lastTarget`: the target of the last play.
    /// - `frontScreenIDs`: Apple TVs whose Cargo app runs in front, in list order.
    /// - `knownScreenIDs`: every Apple TV the phone can list.
    ///
    /// With no Default Screen, an Apple TV in front is the target: the last
    /// used one among them, else the first. With none in front, the last
    /// target stays when its screen is listed. Else the target is this device.
    public static func resolve(
        defaultScreenID: UUID?,
        sessionTarget: CargoPlayTarget?,
        lastTarget: CargoPlayTarget,
        frontScreenIDs: [UUID],
        knownScreenIDs: [UUID]
    ) -> CargoPlayTarget {
        if let defaultScreenID {
            return sessionTarget ?? .screen(defaultScreenID)
        }
        if let first = frontScreenIDs.first {
            if case .screen(let id) = lastTarget, frontScreenIDs.contains(id) { return .screen(id) }
            return .screen(first)
        }
        if case .screen(let id) = lastTarget, knownScreenIDs.contains(id) { return lastTarget }
        return .thisDevice
    }

    /// The screens that show the remote bar: the target is a screen that runs in front.
    public static func isFront(_ target: CargoPlayTarget, frontScreenIDs: [UUID]) -> Bool {
        if case .screen(let id) = target { return frontScreenIDs.contains(id) }
        return false
    }
}
