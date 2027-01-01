import Foundation

/// Sections available on Apple TV Home, in their default display order.
public enum CargoHomeSection: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case continueWatching
    case upcomingTV
    case watchlist
    case leavingSoon
    case recentMovies
    case recentShows
    case unwatchedCriterion
    case unwatchedLetterboxd
    case unwatchedIMDb
    case pinnedDiscover
    case youtube

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .continueWatching: "Continue Watching"
        case .upcomingTV: "Upcoming TV"
        case .watchlist: "On Your Watchlist"
        case .leavingSoon: "Leaving Soon"
        case .recentMovies: "Recent Movies"
        case .recentShows: "Recent TV Shows"
        case .unwatchedCriterion, .unwatchedLetterboxd, .unwatchedIMDb: filmList?.unwatchedTitle ?? ""
        case .pinnedDiscover: "Pinned Discover Views"
        case .youtube: "YouTube"
        }
    }

    /// The film list of an unwatched row. Nil for every other section.
    public var filmList: CargoFilmList? {
        switch self {
        case .unwatchedCriterion: .criterion
        case .unwatchedLetterboxd: .letterboxd500
        case .unwatchedIMDb: .imdbTop250
        default: nil
        }
    }
}

/// Configurable visibility and order for Apple TV Home sections (cargo#611).
public struct CargoHomeLayout: Codable, Equatable, Sendable {
    public static let storageKey = "tvosHomeLayout"

    public static let `default` = CargoHomeLayout(order: CargoHomeSection.allCases, hidden: [])

    public private(set) var order: [CargoHomeSection]
    public private(set) var hidden: Set<CargoHomeSection>

    public init(order: [CargoHomeSection] = CargoHomeSection.allCases, hidden: Set<CargoHomeSection> = []) {
        self.order = Self.normalized(order)
        self.hidden = hidden
    }

    public init(storageValue: String) {
        guard !storageValue.isEmpty,
              let data = storageValue.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(CargoHomeLayout.self, from: data) else {
            self = .default
            return
        }
        self.order = Self.normalized(decoded.order)
        self.hidden = decoded.hidden
    }

    public var storageValue: String {
        guard let data = try? JSONEncoder().encode(self),
              let text = String(data: data, encoding: .utf8) else {
            return ""
        }
        return text
    }

    public var visibleSections: [CargoHomeSection] {
        order.filter { !hidden.contains($0) }
    }

    public func isVisible(_ section: CargoHomeSection) -> Bool {
        !hidden.contains(section)
    }

    public func canMoveUp(_ section: CargoHomeSection) -> Bool {
        guard let idx = order.firstIndex(of: section) else { return false }
        return idx > 0
    }

    public func canMoveDown(_ section: CargoHomeSection) -> Bool {
        guard let idx = order.firstIndex(of: section) else { return false }
        return idx < order.count - 1
    }

    public mutating func toggle(_ section: CargoHomeSection) {
        if hidden.contains(section) {
            hidden.remove(section)
        } else {
            hidden.insert(section)
        }
    }

    public mutating func moveUp(_ section: CargoHomeSection) {
        guard let idx = order.firstIndex(of: section), idx > 0 else { return }
        order.swapAt(idx, idx - 1)
    }

    public mutating func moveDown(_ section: CargoHomeSection) {
        guard let idx = order.firstIndex(of: section), idx < order.count - 1 else { return }
        order.swapAt(idx, idx + 1)
    }

    public mutating func reset() {
        self = .default
    }

    public var summaryText: String {
        let shown = visibleSections.count
        let total = CargoHomeSection.allCases.count
        return shown == total ? "All" : "\(shown) of \(total)"
    }

    private static func normalized(_ rawOrder: [CargoHomeSection]) -> [CargoHomeSection] {
        var seen = Set<CargoHomeSection>()
        var result: [CargoHomeSection] = []
        for section in rawOrder where seen.insert(section).inserted {
            result.append(section)
        }
        for section in CargoHomeSection.allCases where seen.insert(section).inserted {
            result.append(section)
        }
        return result
    }
}
