import Foundation

/// One row on the Apple TV Home tab. Stored on the resident in `CargoTVHomeLayout` so changes from
/// iPhone, Mac, Apple TV or `cargoctl` apply across every paired Apple TV.
public enum CargoTVHomeRow: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    case continueWatching
    case following
    case watchlist
    case leavingSoon
    case recentlyAdded
    case pinnedViews
    case youtube

    public var id: String { rawValue }

    /// The row heading shown on Apple TV Home and in Settings.
    public var title: String {
        switch self {
        case .continueWatching: "Continue Watching"
        case .following: CargoStatusLabel.following.text
        case .watchlist: "On Your Watchlist"
        case .leavingSoon: "Leaving Soon"
        case .recentlyAdded: "Recently Added"
        case .pinnedViews: "Pinned Discover Views"
        case .youtube: "YouTube"
        }
    }

    /// SF Symbol shown beside the row name in Settings.
    public var symbolName: String {
        switch self {
        case .continueWatching: "play.circle"
        case .following: "tv.and.mediabox"
        case .watchlist: "bookmark"
        case .leavingSoon: "clock.arrow.circlepath"
        case .recentlyAdded: "sparkles"
        case .pinnedViews: "pin"
        case .youtube: "play.rectangle"
        }
    }

    /// Kebab-case slug accepted by `cargoctl home`.
    public var cliName: String {
        switch self {
        case .continueWatching: "continue-watching"
        case .following: "following"
        case .watchlist: "watchlist"
        case .leavingSoon: "leaving-soon"
        case .recentlyAdded: "recently-added"
        case .pinnedViews: "pinned-views"
        case .youtube: "youtube"
        }
    }

    /// Parses a CLI name (kebab-case or camelCase, case-insensitive).
    public init?(cliName: String) {
        let cleaned = cliName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleaned.isEmpty else { return nil }
        for row in Self.allCases {
            if row.cliName == cleaned || row.rawValue.lowercased() == cleaned {
                self = row
                return
            }
        }
        return nil
    }
}

/// Which rows appear on Apple TV Home and in what order. Stored on the resident so every paired
/// Apple TV shares one layout and updates live when edited from iPhone, Mac or Apple TV.
public struct CargoTVHomeLayout: Codable, Equatable, Hashable, Sendable {
    public static let defaultOrder: [CargoTVHomeRow] = CargoTVHomeRow.allCases
    public static let `default` = CargoTVHomeLayout(order: defaultOrder, hidden: [])

    /// Row order. Any row missing from an older saved value is appended in default order.
    public var order: [CargoTVHomeRow]
    /// Rows hidden from Apple TV Home.
    public var hidden: [CargoTVHomeRow]

    public init(order: [CargoTVHomeRow] = CargoTVHomeLayout.defaultOrder, hidden: [CargoTVHomeRow] = []) {
        self.order = order
        self.hidden = hidden
    }

    /// Deduplicated row order containing every known row.
    public var normalizedOrder: [CargoTVHomeRow] {
        var seen = Set<CargoTVHomeRow>()
        var result: [CargoTVHomeRow] = []
        for row in order where seen.insert(row).inserted {
            result.append(row)
        }
        for row in Self.defaultOrder where seen.insert(row).inserted {
            result.append(row)
        }
        return result
    }

    /// Returns a normalized copy with every row present once and hidden rows ordered canonically.
    public func normalized() -> CargoTVHomeLayout {
        let fullOrder = normalizedOrder
        let hiddenSet = Set(hidden)
        return CargoTVHomeLayout(
            order: fullOrder,
            hidden: fullOrder.filter { hiddenSet.contains($0) }
        )
    }

    public func isShown(_ row: CargoTVHomeRow) -> Bool {
        !hidden.contains(row)
    }

    /// Rows currently visible on Apple TV Home, in display order.
    public var visibleRows: [CargoTVHomeRow] {
        let hiddenSet = Set(hidden)
        return normalizedOrder.filter { !hiddenSet.contains($0) }
    }

    public mutating func setShown(_ row: CargoTVHomeRow, _ shown: Bool) {
        order = normalizedOrder
        hidden.removeAll { $0 == row }
        if !shown { hidden.append(row) }
        self = normalized()
    }

    /// Reorders rows using the same semantics as SwiftUI `Array.move(fromOffsets:toOffset:)`.
    public mutating func move(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        var items = normalizedOrder
        let moving = offsets.sorted().compactMap { items.indices.contains($0) ? items[$0] : nil }
        guard !moving.isEmpty else { return }
        let removedBeforeDestination = offsets.filter { $0 < destination }.count
        for index in offsets.sorted(by: >) where items.indices.contains(index) {
            items.remove(at: index)
        }
        let target = max(0, min(items.count, destination - removedBeforeDestination))
        items.insert(contentsOf: moving, at: target)
        order = items
        self = normalized()
    }

    /// Moves a single row up (`delta < 0`) or down (`delta > 0`).
    public mutating func move(_ row: CargoTVHomeRow, by delta: Int) {
        var items = normalizedOrder
        guard let index = items.firstIndex(of: row) else { return }
        let target = max(0, min(items.count - 1, index + delta))
        guard target != index else { return }
        items.remove(at: index)
        items.insert(row, at: target)
        order = items
        self = normalized()
    }

    private enum CodingKeys: String, CodingKey {
        case order, hidden
    }

    /// Lenient decode: unknown row keys from newer residents are dropped instead of failing snapshot decode.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawOrder = try c.decodeIfPresent([String].self, forKey: .order) ?? []
        let rawHidden = try c.decodeIfPresent([String].self, forKey: .hidden) ?? []
        self = CargoTVHomeLayout(
            order: rawOrder.compactMap(CargoTVHomeRow.init(rawValue:)),
            hidden: rawHidden.compactMap(CargoTVHomeRow.init(rawValue:))
        ).normalized()
    }

    public func encode(to encoder: Encoder) throws {
        let clean = normalized()
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(clean.order.map(\.rawValue), forKey: .order)
        try c.encode(clean.hidden.map(\.rawValue), forKey: .hidden)
    }
}
