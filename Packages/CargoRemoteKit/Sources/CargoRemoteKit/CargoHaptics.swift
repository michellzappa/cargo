import SwiftUI

/// The house haptic vocabulary (factory standards/haptics.md, section 2).
/// This file is the only place in Cargo that calls a platform haptic API.
/// Screens play a haptic by name, through `cargoHaptics(_:)`.
public enum CargoHaptic: Equatable, Sendable {
    /// A choice changed: a view mode, a scope, a filter.
    case tick
    /// The person adds a mark or turns something on: watched, or the undo of a removal.
    case on
    /// The person removes the mark or turns it off.
    case off
    /// A press did a real thing at once: a remote transport button.
    case tap
}

/// A request to play one haptic. Each `play` changes the value, so the view modifier fires every time.
public struct CargoHapticPulse: Equatable, Sendable {
    public private(set) var haptic: CargoHaptic?
    public private(set) var count = 0

    public init() {}

    public mutating func play(_ haptic: CargoHaptic) {
        self.haptic = haptic
        count += 1
    }
}

#if os(iOS)
extension CargoHaptic {
    var feedback: SensoryFeedback {
        switch self {
        case .tick: .selection
        case .on: .impact(flexibility: .soft, intensity: 0.8)
        case .off: .impact(flexibility: .solid, intensity: 0.4)
        case .tap: .impact(weight: .light)
        }
    }
}
#endif

public extension View {
    /// Plays the pulse's haptic each time the pulse plays. Apple TV has no haptics, so it does nothing there.
    @ViewBuilder
    func cargoHaptics(_ pulse: CargoHapticPulse) -> some View {
        #if os(iOS)
        sensoryFeedback(trigger: pulse) { _, new in new.haptic?.feedback }
        #else
        self
        #endif
    }
}
