import Foundation

/// The rules that keep a library item on the SSD while a Theater link needs it. A Trash request for a
/// held item waits. The resident moves the item only when no link holds it.
///
/// A link holds an item while it is not revoked and its end date is in the future. A link without an end
/// date holds until someone revokes it or gives it an end date. A used-up view cap does not release the
/// hold: the owner can still extend the link. A link that ends never creates a Trash request.
public enum CargoTheaterHold {
    /// What the hold rules need to know about one Theater link.
    public struct Link: Equatable, Sendable {
        /// The path components of the shared file or folder, with symlinks resolved.
        public let pathComponents: [String]
        /// True when the link shares a folder (a series or a set of videos).
        public let isCollection: Bool
        public let expiresAt: Date?
        public let revokedAt: Date?

        public init(pathComponents: [String], isCollection: Bool, expiresAt: Date?, revokedAt: Date?) {
            self.pathComponents = pathComponents
            self.isCollection = isCollection
            self.expiresAt = expiresAt
            self.revokedAt = revokedAt
        }
    }

    /// True when the link can still play at `now`. View caps do not count.
    public static func isActive(_ link: Link, now: Date) -> Bool {
        guard link.revokedAt == nil else { return false }
        guard let expiresAt = link.expiresAt else { return true }
        return expiresAt > now
    }

    /// True when the link uses some part of the target. The target is a movie file, an episode file or a
    /// folder (a series or a season). A link inside the target depends on it: an episode link protects
    /// its series folder. A folder link depends on everything inside it: a series link protects each
    /// episode. Paths compare by whole components, so `/lib/A 2` is not inside `/lib/A`.
    public static func depends(_ link: Link, onTarget target: [String]) -> Bool {
        guard !target.isEmpty, !link.pathComponents.isEmpty else { return false }
        if link.pathComponents.starts(with: target) { return true }
        return link.isCollection && target.starts(with: link.pathComponents)
    }

    /// True when the link keeps the target on the SSD at `now`.
    public static func holds(_ link: Link, target: [String], now: Date) -> Bool {
        isActive(link, now: now) && depends(link, onTarget: target)
    }

    /// The summary of the links that hold a target, or nil when no link holds it.
    public static func summary(of holding: [Link]) -> Summary? {
        guard !holding.isEmpty else { return nil }
        let expiries = holding.compactMap(\.expiresAt)
        let untilRevoked = expiries.count < holding.count
        return Summary(links: holding.count, releasesAt: untilRevoked ? nil : expiries.max(), untilRevoked: untilRevoked)
    }

    /// When the resident must check the hold again: the first end date among the holding links. Nil when
    /// no holding link has an end date. Then only a change to a link (revoke, extend, edit) releases it.
    public static func nextCheck(of holding: [Link]) -> Date? {
        holding.compactMap(\.expiresAt).min()
    }

    /// What holds a pending Trash request, as the apps and `cargoctl` show it.
    public struct Summary: Codable, Equatable, Sendable {
        /// The number of Theater links that hold the item.
        public let links: Int
        /// When the last holding link ends. Nil while a link without an end date holds the item.
        public let releasesAt: Date?
        /// True when at least one holding link has no end date.
        public let untilRevoked: Bool

        public init(links: Int, releasesAt: Date?, untilRevoked: Bool) {
            self.links = links
            self.releasesAt = releasesAt
            self.untilRevoked = untilRevoked
        }

        /// One line for a menu or a list, such as "2 Theater links · until 12 Dec".
        public var detail: String {
            let count = links == 1 ? "1 Theater link" : "\(links) Theater links"
            if untilRevoked { return "\(count) · held until revoked" }
            guard let releasesAt else { return count }
            return "\(count) · until \(releasesAt.formatted(.dateTime.day().month(.abbreviated).hour().minute()))"
        }
    }
}
