import CargoRemoteKit
import Foundation

/// How the resident picks the Apple TV that wakes one screen.
enum CargoScreenWakeLink: Codable, Equatable, Sendable {
    /// Match the screen name to a Companion device name. Case, spaces and
    /// punctuation do not count. With no name match and exactly one Apple TV
    /// on the network, use that Apple TV.
    case automatic
    /// Never wake this screen.
    case none
    /// Always use this Companion device. The name is for display.
    case device(id: String, name: String)
}

/// A tvOS screen that registered with the resident at least once. It stays
/// targetable after its presence lease expires. It holds no secret.
struct CargoKnownScreen: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var name: String
    var lastSeenAt: Date
    var wakeLink: CargoScreenWakeLink = .automatic
}

/// A Companion device that can wake a screen.
struct CargoWakeTarget: Equatable, Sendable {
    let deviceID: String
    let deviceName: String
}

/// A Companion device the resident can see on the network.
struct CargoWakeDevice: Equatable, Sendable {
    let id: String
    let name: String
}

enum CargoPlayRejection: Equatable, Sendable {
    /// The screen is not connected and the resident cannot wake it with this command.
    case offline
    /// The screen is a known tvOS screen, but no Apple TV is linked to it.
    case notLinked
}

enum CargoPlayRoute: Equatable, Sendable {
    case deliver
    case deliverAndWake(CargoWakeTarget)
    case reject(CargoPlayRejection)
}

extension CargoKnownScreen {
    /// The Apple TV that wakes this screen, or nil when none is linked.
    func wakeTarget(devices: [CargoWakeDevice]) -> CargoWakeTarget? {
        switch wakeLink {
        case .none:
            return nil
        case .device(let id, let name):
            let live = devices.first { $0.id == id }
            return CargoWakeTarget(deviceID: id, deviceName: live?.name ?? name)
        case .automatic:
            let wanted = Self.normalized(name)
            guard !wanted.isEmpty,
                  let match = devices.first(where: { Self.normalized($0.name) == wanted })
                    ?? (devices.count == 1 ? devices.first : nil) else { return nil }
            return CargoWakeTarget(deviceID: match.id, deviceName: match.name)
        }
    }

    static func normalized(_ name: String) -> String {
        String(name.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// Decides what a player command does for one target screen.
    /// - `online`: the screen holds a live presence lease.
    /// - `suspended`: the screen is online but has not polled for a while.
    /// - `known`: the screen as the resident remembers it, if any.
    static func route(
        action: CargoRemotePlayerAction,
        online: Bool,
        suspended: Bool,
        known: CargoKnownScreen?,
        devices: [CargoWakeDevice]
    ) -> CargoPlayRoute {
        guard case .play = action else {
            return online ? .deliver : .reject(.offline)
        }
        if online && !suspended { return .deliver }
        guard let known else { return online ? .deliver : .reject(.offline) }
        if let target = known.wakeTarget(devices: devices) { return .deliverAndWake(target) }
        return online ? .deliver : .reject(.notLinked)
    }
}

/// The tvOS screens the resident remembers. State lives in `state.json` through
/// `onChange`, which receives the full list after every change.
@MainActor
final class CargoKnownScreens {
    /// A screen's `lastSeenAt` is rewritten at most this often, so a heartbeat
    /// does not write the state file every time.
    static let lastSeenWriteInterval: TimeInterval = 300

    private(set) var screens: [CargoKnownScreen]
    var onChange: (([CargoKnownScreen]) -> Void)?

    init(screens: [CargoKnownScreen] = []) {
        self.screens = screens
    }

    func screen(id: UUID) -> CargoKnownScreen? {
        screens.first { $0.id == id }
    }

    func contains(_ id: UUID) -> Bool {
        screens.contains { $0.id == id }
    }

    /// Remembers a client that registered presence. Only tvOS clients count.
    func record(_ peer: CargoRemotePeer, now: Date = Date()) {
        guard peer.platform.caseInsensitiveCompare("tvOS") == .orderedSame else { return }
        if let index = screens.firstIndex(where: { $0.id == peer.id }) {
            var screen = screens[index]
            let renamed = screen.name != peer.name
            let stale = now.timeIntervalSince(screen.lastSeenAt) > Self.lastSeenWriteInterval
            guard renamed || stale else { return }
            screen.name = peer.name
            screen.lastSeenAt = now
            screens[index] = screen
        } else {
            screens.append(CargoKnownScreen(id: peer.id, name: peer.name, lastSeenAt: now))
        }
        onChange?(screens)
    }

    func setWakeLink(_ link: CargoScreenWakeLink, for id: UUID) {
        guard let index = screens.firstIndex(where: { $0.id == id }), screens[index].wakeLink != link else { return }
        screens[index].wakeLink = link
        onChange?(screens)
    }

    func sorted() -> [CargoKnownScreen] {
        screens.sorted { ($0.name.lowercased(), $0.id.uuidString) < ($1.name.lowercased(), $1.id.uuidString) }
    }
}

enum CargoWakeOutcome: Equatable, Sendable {
    case launched(deviceName: String)
    /// A button press went to the Apple TV.
    case sent(deviceName: String)
    case deviceNotFound(String)
    case needsPairing(String)
    case failed(String)

    var succeeded: Bool {
        switch self {
        case .launched, .sent: true
        case .deviceNotFound, .needsPairing, .failed: false
        }
    }

    var message: String {
        switch self {
        case .launched(let name): "Launched Cargo on \(name)."
        case .sent(let name): "Sent to \(name)."
        case .deviceNotFound(let name): "Apple TV \(name) is not visible on the network."
        case .needsPairing(let name): "Apple TV \(name) is not paired. Pair it in Settings > Devices."
        case .failed(let reason): reason
        }
    }
}

/// Wakes an Apple TV and opens Cargo on it. Tests inject a fake.
@MainActor
protocol CargoScreenWaking: AnyObject {
    /// The Companion devices the waker can see now.
    var wakeDevices: [CargoWakeDevice] { get }
    func wake(_ target: CargoWakeTarget, screenName: String) async -> CargoWakeOutcome
    /// Presses the Apple TV's volume button once.
    func pressVolume(up: Bool, target: CargoWakeTarget) async -> CargoWakeOutcome
    func sleep(_ target: CargoWakeTarget, screenName: String) async -> CargoWakeOutcome
}
