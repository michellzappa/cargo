import Foundation
import Observation

/// One transient message. Every app shows these through one host, so the
/// words and the order match on iPhone, Apple TV and Mac.
public struct CargoToast: Identifiable, Equatable, Sendable {
    public enum Kind: Int, Sendable { case connection, undo, error, info }
    public enum Tint: Sendable { case accent, warning, success }
    public enum Dismissal: Equatable, Sendable {
        case sticky
        case after(TimeInterval)
    }

    public let id: String
    public let kind: Kind
    public let symbol: String
    public let message: String
    public let detail: String?
    public let actionLabel: String?
    public let dismissal: Dismissal
    public let tint: Tint
    /// True shows a spinner in place of the symbol.
    public let showsProgress: Bool

    public init(
        id: String,
        kind: Kind,
        symbol: String,
        message: String,
        detail: String? = nil,
        actionLabel: String? = nil,
        dismissal: Dismissal = .sticky,
        tint: Tint = .accent,
        showsProgress: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.symbol = symbol
        self.message = message
        self.detail = detail
        self.actionLabel = actionLabel
        self.dismissal = dismissal
        self.tint = tint
        self.showsProgress = showsProgress
    }

    public static func error(id: String = "error", message: String, symbol: String = "exclamationmark.triangle.fill") -> CargoToast {
        CargoToast(id: id, kind: .error, symbol: symbol, message: message, dismissal: .after(5), tint: .warning)
    }

    public static func undo(message: String, actionLabel: String) -> CargoToast {
        CargoToast(id: "undo", kind: .undo, symbol: "clock", message: message, actionLabel: actionLabel)
    }

    /// Connection first, then undo, then errors and info. The sort is stable.
    public static func ordered(_ toasts: [CargoToast?]) -> [CargoToast] {
        let present = toasts.compactMap { $0 }
        return present.enumerated()
            .sorted { ($0.element.kind.rawValue, $0.offset) < ($1.element.kind.rawValue, $1.offset) }
            .map(\.element)
    }
}

/// What a client reports about its link to the resident.
public enum CargoLinkPhase: Equatable, Sendable {
    case connecting
    case connected
    case down
}

/// Turns the link state into at most one connection toast. The rule takes the
/// time as an argument, so tests drive it with a fake clock.
public struct CargoConnectionToastRule: Sendable {
    public static let graceSeconds: TimeInterval = 3
    public static let recoveredSeconds: TimeInterval = 2
    /// The wait before a launch from saved data says that it connects.
    public static let restoringGraceSeconds: TimeInterval = 1.5
    private static let outageSeconds: TimeInterval = 10

    public struct Input: Equatable, Sendable {
        public var phase: CargoLinkPhase
        public var residentName: String?
        public var hasSnapshot: Bool
        /// True while the connect screen owns the state: no saved resident, or
        /// the first connect or pairing has not worked yet. Nothing shows then.
        public var isFirstConnect: Bool
        /// True after the user chose Disconnect. A link the user ended is not an
        /// outage, so nothing shows until the user connects again.
        public var isUserDisconnected: Bool
        /// True while the app shows saved data from an earlier launch and the
        /// resident has not answered yet. The toast then says "Connecting", and
        /// "Can't reach" stays until the resident answers.
        public var isRestoring: Bool

        public init(
            phase: CargoLinkPhase, residentName: String?, hasSnapshot: Bool, isFirstConnect: Bool,
            isUserDisconnected: Bool = false, isRestoring: Bool = false
        ) {
            self.phase = phase
            self.residentName = residentName
            self.hasSnapshot = hasSnapshot
            self.isFirstConnect = isFirstConnect
            self.isUserDisconnected = isUserDisconnected
            self.isRestoring = isRestoring
        }
    }

    private var input = Input(phase: .connected, residentName: nil, hasSnapshot: false, isFirstConnect: true)
    private var downSince: Date?
    private var recoveredAt: Date?

    public init() {}

    public mutating func update(_ new: Input, now: Date) {
        let grace = input.isRestoring ? Self.restoringGraceSeconds : Self.graceSeconds
        input = new
        if new.isFirstConnect || new.isUserDisconnected {
            downSince = nil
            recoveredAt = nil
            return
        }
        switch new.phase {
        case .connected:
            if let downSince, now.timeIntervalSince(downSince) >= grace {
                recoveredAt = now
            }
            downSince = nil
        case .connecting, .down:
            if downSince == nil {
                downSince = now
                recoveredAt = nil
            }
        }
    }

    public func toast(now: Date) -> CargoToast? {
        guard !input.isFirstConnect, !input.isUserDisconnected else { return nil }
        let name = input.residentName.flatMap { $0.isEmpty ? nil : $0 } ?? "your Mac"
        if input.isRestoring {
            guard let downSince, now.timeIntervalSince(downSince) >= Self.restoringGraceSeconds else { return nil }
            if input.phase == .connecting {
                return CargoToast(
                    id: "connection.restoring", kind: .connection, symbol: "arrow.triangle.2.circlepath",
                    message: "Connecting to \(name)…"
                )
            }
            return downToast(name: name)
        }
        if let downSince, (Self.graceSeconds..<Self.outageSeconds).contains(now.timeIntervalSince(downSince)) {
            if input.phase == .connecting {
                return CargoToast(
                    id: "connection.reconnecting", kind: .connection, symbol: "arrow.triangle.2.circlepath",
                    message: "Reconnecting to \(name)…", tint: .warning, showsProgress: true
                )
            }
            return downToast(name: name)
        }
        if let recoveredAt, now.timeIntervalSince(recoveredAt) < Self.recoveredSeconds {
            return CargoToast(
                id: "connection.connected", kind: .connection, symbol: "checkmark.circle.fill",
                message: "Connected", dismissal: .after(Self.recoveredSeconds), tint: .success
            )
        }
        return nil
    }

    private func downToast(name: String) -> CargoToast {
        CargoToast(
            id: "connection.down", kind: .connection, symbol: "wifi.exclamationmark",
            message: CargoErrorCopy.cantReach(name),
            detail: input.hasSnapshot ? "Showing saved data" : nil,
            actionLabel: CargoErrorCopy.retry, tint: .warning
        )
    }

    /// The next moment when `toast(now:)` changes without a new input.
    public func nextChange(now: Date) -> Date? {
        if input.isRestoring, let downSince {
            let starts = downSince.addingTimeInterval(Self.restoringGraceSeconds)
            return now < starts ? starts : nil
        }
        if let downSince {
            let starts = downSince.addingTimeInterval(Self.graceSeconds)
            let ends = downSince.addingTimeInterval(Self.outageSeconds)
            if now < starts { return starts }
            return now < ends ? ends : nil
        }
        if let recoveredAt {
            let due = recoveredAt.addingTimeInterval(Self.recoveredSeconds)
            return due > now ? due : nil
        }
        return nil
    }
}

/// Owns the rule for one client and publishes the current connection toast.
@MainActor
@Observable
public final class CargoConnectionToastController {
    public private(set) var toast: CargoToast?
    /// Called after the toast changes. AppKit hosts use it.
    @ObservationIgnored public var onChange: (() -> Void)?
    @ObservationIgnored private var rule = CargoConnectionToastRule()
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private let now: @MainActor () -> Date

    public init(now: @escaping @MainActor () -> Date = { Date() }) {
        self.now = now
    }

    public func update(_ input: CargoConnectionToastRule.Input) {
        rule.update(input, now: now())
        refresh()
    }

    private func refresh() {
        let current = now()
        let next = rule.toast(now: current)
        if next != toast {
            toast = next
            onChange?()
        }
        timer?.cancel()
        timer = nil
        if let due = rule.nextChange(now: current) {
            let delay = max(due.timeIntervalSince(current), 0.01)
            timer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                self?.refresh()
            }
        }
    }
}
