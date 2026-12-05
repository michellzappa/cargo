import Foundation
import Observation

// MARK: - Command receipts
//
// The resident keeps one receipt for each player command. A controller reads
// the receipts after the lifetime of a command and tells the person when the
// screen did not take it. See REMOTE_PLAYER_PLAN.md, "Command path".

/// What happened to one player command on the resident.
public enum CargoRemotePlayerCommandStatus: String, Codable, Equatable, Sendable {
    /// Queued. No screen took it yet.
    case pending
    /// The screen took the command from its long-poll.
    case delivered
    /// The command expired (60 s) before the screen took it.
    case expired
}

/// The record of one player command on the resident. `id` is the command ID.
public struct CargoRemotePlayerCommandReceipt: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let targetScreenID: UUID
    public let screenName: String
    /// Nil when the issuer sent no client ID, for example `cargoctl`.
    public let issuedByClientID: UUID?
    public let issuedByName: String
    public let issuedAt: Date
    public let expiresAt: Date
    public var status: CargoRemotePlayerCommandStatus
    /// When the screen first took the command.
    public var deliveredAt: Date?
    /// When the screen confirmed that it handled the command: its next poll sends `after`.
    public var acknowledgedAt: Date?

    private enum CodingKeys: String, CodingKey {
        case id, targetScreenID, screenName, issuedByClientID, issuedByName, issuedAt, expiresAt
        case status, deliveredAt, acknowledgedAt
    }

    public init(
        command: CargoRemotePlayerCommand,
        screenName: String,
        status: CargoRemotePlayerCommandStatus = .pending,
        deliveredAt: Date? = nil,
        acknowledgedAt: Date? = nil
    ) {
        self.id = command.id
        self.targetScreenID = command.targetScreenID
        self.screenName = screenName
        self.issuedByClientID = command.issuedByClientID
        self.issuedByName = command.issuedByName
        self.issuedAt = command.issuedAt
        self.expiresAt = command.expiresAt
        self.status = status
        self.deliveredAt = deliveredAt
        self.acknowledgedAt = acknowledgedAt
    }

    /// The text a controller shows when the command expired.
    public var notice: String { "\(screenName) did not respond" }
}

/// The commands that one controller sent and still waits on. It is pure: the
/// caller supplies the receipts and the time.
public struct CargoPlayerCommandWatch: Sendable {
    /// Time after `expiresAt` before the first check.
    public static let graceSeconds: TimeInterval = 2
    /// Time after `expiresAt` after which a command with no answer is dropped.
    public static let giveUpSeconds: TimeInterval = 30
    public static let toastID = "player.expired"

    private var expiries: [UUID: Date] = [:]

    public init() {}

    public var isEmpty: Bool { expiries.isEmpty }

    public mutating func watch(_ command: CargoRemotePlayerCommand) {
        expiries[command.id] = command.expiresAt
    }

    /// The first moment when a watched command can have expired on the resident.
    public func nextCheck() -> Date? {
        expiries.values.min()?.addingTimeInterval(Self.graceSeconds)
    }

    /// Reads the receipts of the resident. Returns each watched command that
    /// expired, once, oldest first. Drops delivered commands, and commands
    /// with no answer 30 s after their expiry (an older resident, or no link).
    public mutating func resolve(
        _ receipts: [CargoRemotePlayerCommandReceipt], now: Date
    ) -> [CargoRemotePlayerCommandReceipt] {
        let byID = Dictionary(receipts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var expired: [CargoRemotePlayerCommandReceipt] = []
        for (id, expiresAt) in expiries {
            switch byID[id]?.status {
            case .delivered:
                expiries[id] = nil
            case .expired:
                expiries[id] = nil
                if let receipt = byID[id] { expired.append(receipt) }
            case .pending, nil:
                if now >= expiresAt.addingTimeInterval(Self.giveUpSeconds) { expiries[id] = nil }
            }
        }
        return expired.sorted { $0.issuedAt < $1.issuedAt }
    }

    /// One toast for the commands that expired: "Living Room did not respond".
    public static func toast(for expired: [CargoRemotePlayerCommandReceipt]) -> CargoToast? {
        guard let last = expired.last else { return nil }
        var names: [String] = []
        for receipt in expired where !names.contains(receipt.screenName) { names.append(receipt.screenName) }
        let message = names.count > 1 ? "\(names.joined(separator: " and ")) did not respond" : last.notice
        return .error(id: toastID, message: message, symbol: "tv")
    }
}

/// Owns the watch of one controller and publishes the "did not respond"
/// toast. iPhone and Mac each have one and show `toast` in their toast host.
@MainActor
@Observable
public final class CargoPlayerCommandNotices {
    private static let shownSeconds: TimeInterval = 5
    private static let retrySeconds: TimeInterval = 5

    public private(set) var toast: CargoToast?
    /// Called after the toast changes. AppKit hosts use it.
    @ObservationIgnored public var onChange: (() -> Void)?
    /// Reads the receipts of the resident. Nil when the resident cannot be reached.
    @ObservationIgnored public var fetch: (@MainActor () async -> [CargoRemotePlayerCommandReceipt]?)?
    @ObservationIgnored private var commands = CargoPlayerCommandWatch()
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    @ObservationIgnored private var dismissTask: Task<Void, Never>?

    public init() {}

    /// Watches a command that the resident accepted.
    public func watch(_ command: CargoRemotePlayerCommand) {
        commands.watch(command)
        schedule(minimumDelay: 0)
    }

    private func schedule(minimumDelay: TimeInterval) {
        guard checkTask == nil, let due = commands.nextCheck() else { return }
        let delay = max(due.timeIntervalSinceNow, minimumDelay, 0.1)
        checkTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.check()
        }
    }

    private func check() async {
        let receipts = await fetch?() ?? []
        checkTask = nil
        if let toast = CargoPlayerCommandWatch.toast(for: commands.resolve(receipts, now: Date())) {
            show(toast)
        }
        schedule(minimumDelay: Self.retrySeconds)
    }

    private func show(_ next: CargoToast) {
        toast = next
        onChange?()
        dismissTask?.cancel()
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.shownSeconds))
            guard !Task.isCancelled, let self else { return }
            self.toast = nil
            self.onChange?()
        }
    }
}
