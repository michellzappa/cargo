import Foundation

public struct CargoLibraryTrashPlan: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let title: String
    public let isSeries: Bool
    public let protectingShares: Int

    public init(id: UUID, title: String, isSeries: Bool, protectingShares: Int) {
        self.id = id
        self.title = title
        self.isSeries = isSeries
        self.protectingShares = protectingShares
    }

    public var actionTitle: String { protectingShares > 0 ? "Trash after shares expire" : CargoTitleMenu.trash.title }

    /// The undo toast of a Trash that waits: it names what moves. A series moves with all its seasons.
    public static func pendingMessage(title: String, isSeries: Bool) -> String {
        isSeries ? "Moving \(title), all seasons, to Trash…" : "Moving \(title) to Trash…"
    }

    public var confirmationDetail: String {
        let target = isSeries ? "Cargo will move the entire show folder, including all seasons, to macOS Trash."
            : "Cargo will move the movie file to macOS Trash."
        if protectingShares == 0 { return target }
        return target + " Cargo will wait until the last Theater link that needs it expires or is revoked."
    }
}

public struct CargoLibraryTrashRequest: Codable, Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable {
        case waitingForShares, libraryUnavailable, targetChanged, failed

        public var label: String {
            switch self {
            case .waitingForShares: "Trash Pending · Theater Shares"
            case .libraryUnavailable: "Trash Pending · Library Unavailable"
            case .targetChanged: "Trash Blocked · Item Changed"
            case .failed: "Couldn’t Move to Trash"
            }
        }
    }

    public let id: UUID
    public let libraryItemID: String
    public let title: String
    public let requestedAt: Date
    public var status: Status
    /// The Theater links that hold the item while the status is `waitingForShares`. Nil in state from
    /// before the hold summary, and while no link holds the item.
    public var hold: CargoTheaterHold.Summary?

    public init(
        id: UUID, libraryItemID: String, title: String, requestedAt: Date, status: Status,
        hold: CargoTheaterHold.Summary? = nil
    ) {
        self.id = id
        self.libraryItemID = libraryItemID
        self.title = title
        self.requestedAt = requestedAt
        self.status = status
        self.hold = hold
    }

    /// The status with what holds it, for a menu or a list: "Trash Pending · 2 Theater links · until
    /// 12 Dec". A badge uses the shorter `status.label`.
    public var statusDetail: String {
        guard status == .waitingForShares, let hold else { return status.label }
        return "Trash Pending · \(hold.detail)"
    }
}
