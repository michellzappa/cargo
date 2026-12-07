import CargoRemoteKit
import CryptoKit
import Foundation

/// How a paired device got its own token.
enum CargoPairingMethod: String, Codable, Equatable, Sendable {
    /// A screen asked to join and a person approved it (QR code or 6-digit code).
    case screenCode
    /// Settings > Devices > Copy pairing link.
    case pairingLink
    /// Settings > Devices > Copy token.
    case copiedToken
}

/// One paired device. The resident keeps only the SHA-256 of its token, never
/// the token. A revoked device has no record.
struct CargoPairedDevice: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    var name: String
    var platform: String?
    let method: CargoPairingMethod
    /// Lowercase hex SHA-256 of the token. The token has 256 random bits, so a
    /// plain hash is enough: nobody can guess a token from its hash.
    let tokenHash: String
    let pairedAt: Date
    var lastSeenAt: Date?
    /// The `X-Cargo-Client-ID` the device sent last.
    var clientID: UUID?
}

/// A client that still signs in with the shared resident token. The resident
/// records it so mz can see who must pair again before he rotates that token.
struct CargoSharedTokenUser: Codable, Equatable, Sendable {
    /// The client ID, or `address:<ip>` when the client sends no ID.
    let key: String
    var name: String
    var platform: String?
    var lastSeenAt: Date
}

/// What the resident stores in `state.json`. It holds hashes, never a token.
struct CargoPairedDevicesState: Codable, Equatable, Sendable {
    var devices: [CargoPairedDevice] = []
    var sharedTokenUsers: [CargoSharedTokenUser] = []
}

/// The device list as `cargoctl devices paired` and Settings show it. It holds
/// no token and no hash.
struct CargoPairedDeviceSummary: Codable, Equatable, Sendable {
    let id: UUID
    let name: String
    let platform: String?
    let method: CargoPairingMethod
    let pairedAt: Date
    let lastSeenAt: Date?
    let clientID: UUID?
}

struct CargoPairedDevicesReport: Codable, Equatable, Sendable {
    let devices: [CargoPairedDeviceSummary]
    /// Clients that still use the shared resident token.
    let sharedTokenUsers: [CargoSharedTokenUser]
    /// Requests refused with 401 since Cargo started: the count and the latest few. No token is in it.
    let authFailures: CargoAuthFailureLog
    /// The Network setting the resident runs with: `localhost`, `localNetwork` or `off`. Nil when unknown.
    let networkScope: String?
}

/// The body of `POST /v1/local/devices/revoke` (CLI token, loopback only).
struct CargoRevokeDeviceRequest: Codable, Equatable, Sendable {
    let id: UUID
}

/// The paired devices and their token hashes. State lives in `state.json`
/// through `onChange`, which receives the full state after every change.
@MainActor
final class CargoPairedDevices {
    static let didChange = Notification.Name("CargoPairedDevices.didChange")
    /// `lastSeenAt` is written at most this often, so each request does not write the state file.
    static let lastSeenWriteInterval: TimeInterval = 300
    /// The resident remembers at most this many shared-token clients. The oldest goes first.
    static let sharedTokenUserLimit = 32

    private(set) var state: CargoPairedDevicesState
    /// Failed sign-ins since Cargo started. Memory only: a restart starts the count again.
    private(set) var authFailures = CargoAuthFailureLog()
    /// Runs after a device is revoked. The API router ends the device's playback sessions here.
    var onRevoke: ((UUID) -> Void)?
    var onChange: ((CargoPairedDevicesState) -> Void)?
    private let now: () -> Date
    private let makeToken: () -> String

    init(
        state: CargoPairedDevicesState = .init(),
        now: @escaping () -> Date = { Date() },
        makeToken: @escaping () -> String = CargoScreenPairingStore.makeSecret
    ) {
        self.state = state
        self.now = now
        self.makeToken = makeToken
    }

    // MARK: Tokens

    nonisolated static func hash(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Makes a token for one new device. The caller gets the token once. The
    /// store keeps only its hash.
    func issue(name: String, platform: String?, method: CargoPairingMethod) -> (device: CargoPairedDevice, token: String) {
        let token = makeToken()
        let device = CargoPairedDevice(
            id: UUID(),
            name: CargoScreenPairingStore.sanitizedName(name, fallback: "Device"),
            platform: platform.map { String($0.prefix(20)) },
            method: method,
            tokenHash: Self.hash(token),
            pairedAt: now(),
            lastSeenAt: nil,
            clientID: nil
        )
        state.devices.append(device)
        changed()
        return (device, token)
    }

    /// The device that owns this token, or nil. The check compares the hash
    /// with every record in constant time and reads the whole list.
    func device(forToken token: String) -> CargoPairedDevice? {
        guard !token.isEmpty else { return nil }
        let presented = Self.hash(token)
        var match: CargoPairedDevice?
        for device in state.devices where CargoScreenPairingStore.constantTimeEquals(device.tokenHash, presented) {
            if match == nil { match = device }
        }
        return match
    }

    /// Cuts one device. Its token stops working at the next request.
    @discardableResult
    func revoke(id: UUID) -> CargoPairedDevice? {
        guard let index = state.devices.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = state.devices.remove(at: index)
        changed()
        onRevoke?(removed.id)
        return removed
    }

    // MARK: Use

    /// Records a request from a paired device. `name` and `platform` come from
    /// the device's presence registration, when it has one.
    func noteDeviceUse(id: UUID, clientID: UUID?, name: String?, platform: String?) {
        guard let index = state.devices.firstIndex(where: { $0.id == id }) else { return }
        var device = state.devices[index]
        let date = now()
        let stale = device.lastSeenAt.map { date.timeIntervalSince($0) > Self.lastSeenWriteInterval } ?? true
        let newName = name.map { CargoScreenPairingStore.sanitizedName($0, fallback: device.name) }
        let renamed = newName != nil && newName != device.name
        let newPlatform = platform.map { String($0.prefix(20)) }
        let moved = (clientID != nil && clientID != device.clientID) || (newPlatform != nil && newPlatform != device.platform)
        device.lastSeenAt = date
        if let newName { device.name = newName }
        if let clientID { device.clientID = clientID }
        if let newPlatform { device.platform = newPlatform }
        state.devices[index] = device
        if stale || renamed || moved { changed() }
    }

    /// Records a request that used the shared resident token.
    func noteSharedTokenUse(clientID: UUID?, address: String?, name: String?, platform: String?) {
        let key = clientID.map { $0.uuidString.lowercased() } ?? "address:\(address ?? "unknown")"
        let date = now()
        let label = name.map { CargoScreenPairingStore.sanitizedName($0, fallback: "Unknown client") }
        if let index = state.sharedTokenUsers.firstIndex(where: { $0.key == key }) {
            var user = state.sharedTokenUsers[index]
            let stale = date.timeIntervalSince(user.lastSeenAt) > Self.lastSeenWriteInterval
            let renamed = label != nil && label != user.name
            user.lastSeenAt = date
            if let label { user.name = label }
            if let platform { user.platform = String(platform.prefix(20)) }
            state.sharedTokenUsers[index] = user
            if stale || renamed { changed() }
            return
        }
        state.sharedTokenUsers.append(CargoSharedTokenUser(
            key: key,
            name: label ?? (address.map { "Client at \($0)" } ?? "Unknown client"),
            platform: platform.map { String($0.prefix(20)) },
            lastSeenAt: date
        ))
        if state.sharedTokenUsers.count > Self.sharedTokenUserLimit {
            state.sharedTokenUsers.sort { $0.lastSeenAt > $1.lastSeenAt }
            state.sharedTokenUsers.removeLast(state.sharedTokenUsers.count - Self.sharedTokenUserLimit)
        }
        changed()
    }

    /// Records a request the resident refused with 401. It keeps the time, the peer address and the route, never a token.
    func recordAuthFailure(address: String?, path: String) {
        authFailures.record(at: now(), address: address, path: path)
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// After a rotation no client holds the shared token, so the list starts again.
    func forgetSharedTokenUsers() {
        guard !state.sharedTokenUsers.isEmpty else { return }
        state.sharedTokenUsers = []
        changed()
    }

    // MARK: Lists

    func report(networkScope: CargoRemoteNetworkScope? = nil) -> CargoPairedDevicesReport {
        CargoPairedDevicesReport(
            devices: sortedDevices().map(Self.summary),
            sharedTokenUsers: state.sharedTokenUsers.sorted { $0.lastSeenAt > $1.lastSeenAt },
            authFailures: authFailures,
            networkScope: networkScope?.rawValue
        )
    }

    /// Last seen first, then never-seen devices, newest pairing first.
    func sortedDevices() -> [CargoPairedDevice] {
        state.devices.sorted { lhs, rhs in
            switch (lhs.lastSeenAt, rhs.lastSeenAt) {
            case let (left?, right?): left > right
            case (.some, .none): true
            case (.none, .some): false
            case (.none, .none): lhs.pairedAt > rhs.pairedAt
            }
        }
    }

    static func summary(_ device: CargoPairedDevice) -> CargoPairedDeviceSummary {
        CargoPairedDeviceSummary(
            id: device.id,
            name: device.name,
            platform: device.platform,
            method: device.method,
            pairedAt: device.pairedAt,
            lastSeenAt: device.lastSeenAt,
            clientID: device.clientID
        )
    }

    private func changed() {
        onChange?(state)
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}
