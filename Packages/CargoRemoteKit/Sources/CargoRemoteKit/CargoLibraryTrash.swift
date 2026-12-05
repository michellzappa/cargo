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

    public var actionTitle: String { protectingShares > 0 ? "Trash after shares expire" : "Move to Trash" }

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

    public init(id: UUID, libraryItemID: String, title: String, requestedAt: Date, status: Status) {
        self.id = id
        self.libraryItemID = libraryItemID
        self.title = title
        self.requestedAt = requestedAt
        self.status = status
    }
}
