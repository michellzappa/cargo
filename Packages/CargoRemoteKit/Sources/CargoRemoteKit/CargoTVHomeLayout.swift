import Foundation

/// One row on the Apple TV Home tab. Stored on the resident in `CargoTVHomeLayout` so changes from
/// iPhone, Mac, Apple TV or `cargoctl` apply across every paired Apple TV.
public enum CargoTVHomeRow: Hashable, Identifiable, Sendable {
    case continueWatching
    case following
    case watchlist
    case leavingSoon
    case recentlyAdded
    case movies
    case shows
    case pinnedViews
    case youtube
    /// A dedicated Home row for one custom Library shelf (by `CargoShelf.id`).
    case shelf(String)

    public static let shelfPrefix = "shelf:"

    /// All built-in rows in their default display order.
    public static let builtInRows: [CargoTVHomeRow] = [
        .continueWatching,
        .following,
        .watchlist,
        .leavingSoon,
        .recentlyAdded,
        .movies,
        .shows,
        .pinnedViews,
        .youtube
    ]

    /// Custom shelves that can appear as dedicated Home rows. The YouTube shelf already has the
    /// dedicated `.youtube` row and is excluded so it does not appear twice.
    public static func homeShelves(from shelves: [CargoShelf]) -> [CargoShelf] {
        shelves.filter { $0.id != CargoShelf.youtubeID }
    }

    /// Default display order for built-in rows plus any custom Library shelves.
    public static func defaultOrder(shelves: [CargoShelf] = []) -> [CargoTVHomeRow] {
        builtInRows + homeShelves(from: shelves).map { .shelf($0.id) }
    }

    /// Stable wire and storage key.
    public var rawKey: String {
        switch self {
        case .continueWatching: "continueWatching"
        case .following: "following"
        case .watchlist: "watchlist"
        case .leavingSoon: "leavingSoon"
        case .recentlyAdded: "recentlyAdded"
        case .movies: "movies"
        case .shows: "shows"
        case .pinnedViews: "pinnedViews"
        case .youtube: "youtube"
        case .shelf(let id): "\(Self.shelfPrefix)\(id)"
        }
    }

    public init?(rawKey: String) {
        switch rawKey {
        case "continueWatching": self = .continueWatching
        case "following": self = .following
        case "watchlist": self = .watchlist
        case "leavingSoon": self = .leavingSoon
        case "recentlyAdded": self = .recentlyAdded
        case "movies": self = .movies
        case "shows": self = .shows
        case "pinnedViews": self = .pinnedViews
        case "youtube": self = .youtube
        default:
            guard rawKey.hasPrefix(Self.shelfPrefix) else { return nil }
            let id = String(rawKey.dropFirst(Self.shelfPrefix.count))
            guard !id.isEmpty, id != CargoShelf.youtubeID else { return nil }
            self = .shelf(id)
        }
    }

    public var id: String { rawKey }

    /// Whether this row is shown by default when the user has not changed it. Movies, TV Shows and
    /// custom Library shelves are opt-in so Home stays focused until enabled.
    public var isShownByDefault: Bool {
        switch self {
        case .continueWatching, .following, .watchlist, .leavingSoon, .recentlyAdded, .pinnedViews, .youtube:
            true
        case .movies, .shows, .shelf:
            false
        }
    }

    /// The row heading shown on Apple TV Home and in Settings.
    public var title: String {
        title(shelves: [])
    }

    public func title(shelves: [CargoShelf]) -> String {
        switch self {
        case .continueWatching: "Continue Watching"
        case .following: CargoStatusLabel.following.text
        case .watchlist: "On Your Watchlist"
        case .leavingSoon: "Leaving Soon"
        case .recentlyAdded: "Recently Added"
        case .movies: "Movies"
        case .shows: "TV Shows"
        case .pinnedViews: "Pinned Discover Views"
        case .youtube: "YouTube"
        case .shelf(let id):
            shelves.first(where: { $0.id == id })?.name ?? id
        }
    }

    /// SF Symbol shown beside the row name in Settings.
    public var symbolName: String {
        symbolName(shelves: [])
    }

    public func symbolName(shelves: [CargoShelf]) -> String {
        switch self {
        case .continueWatching: "play.circle"
        case .following: "tv.and.mediabox"
        case .watchlist: "bookmark"
        case .leavingSoon: "clock.arrow.circlepath"
        case .recentlyAdded: "sparkles"
        case .movies: "film"
        case .shows: "tv"
        case .pinnedViews: "pin"
        case .youtube: "play.rectangle"
        case .shelf(let id):
            shelves.first(where: { $0.id == id })?.displaySymbol ?? "rectangle.stack"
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
        case .movies: "movies"
        case .shows: "shows"
        case .pinnedViews: "pinned-views"
        case .youtube: "youtube"
        case .shelf(let id): "\(Self.shelfPrefix)\(id)"
        }
    }

    /// Parses a CLI name (kebab-case, camelCase, `shelf:<id>`, or a custom shelf ID/name).
    public init?(cliName: String, shelves: [CargoShelf] = []) {
        let cleaned = cliName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleaned.isEmpty else { return nil }
        for row in Self.builtInRows {
            if row.cliName == cleaned || row.rawKey.lowercased() == cleaned {
                self = row
                return
            }
        }
        if cleaned == "tv-shows" || cleaned == "tvshows" || cleaned == "series" {
            self = .shows
            return
        }
        let customShelves = Self.homeShelves(from: shelves)
        if cleaned.hasPrefix(Self.shelfPrefix) {
            let rawID = String(cleaned.dropFirst(Self.shelfPrefix.count))
            guard !rawID.isEmpty, rawID != CargoShelf.youtubeID else { return nil }
            if let match = customShelves.first(where: { $0.id.lowercased() == rawID }) {
                self = .shelf(match.id)
            } else {
                self = .shelf(rawID)
            }
            return
        }
        if let match = customShelves.first(where: {
            $0.id.lowercased() == cleaned || $0.name.lowercased() == cleaned
        }) {
            self = .shelf(match.id)
            return
        }
        return nil
    }
}

extension CargoTVHomeRow: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let row = CargoTVHomeRow(rawKey: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown Home row: \(raw)")
        }
        self = row
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawKey)
    }
}

/// Which rows appear on Apple TV Home and in what order. Stored on the resident so every paired
/// Apple TV shares one layout and updates live when edited from iPhone, Mac or Apple TV.
public struct CargoTVHomeLayout: Codable, Equatable, Hashable, Sendable {
    public static let defaultOrder: [CargoTVHomeRow] = CargoTVHomeRow.builtInRows
    public static let `default` = CargoTVHomeLayout(order: defaultOrder, hidden: [], enabled: [])

    /// Row order. Any row missing from an older saved value is appended in default order.
    public var order: [CargoTVHomeRow]
    /// Default-on rows hidden from Apple TV Home.
    public var hidden: [CargoTVHomeRow]
    /// Opt-in rows (Movies, TV Shows, custom Library shelves) enabled on Apple TV Home.
    public var enabled: [CargoTVHomeRow]

    public init(
        order: [CargoTVHomeRow] = CargoTVHomeLayout.defaultOrder,
        hidden: [CargoTVHomeRow] = [],
        enabled: [CargoTVHomeRow] = []
    ) {
        self.order = order
        self.hidden = hidden
        self.enabled = enabled
    }

    /// Deduplicated row order containing every built-in row and, when `shelves` is supplied, every
    /// current custom Library shelf (dropping shelves that no longer exist).
    public var normalizedOrder: [CargoTVHomeRow] {
        normalizedOrder(shelves: nil)
    }

    public func normalizedOrder(shelves: [CargoShelf]?) -> [CargoTVHomeRow] {
        let allowedShelfIDs = shelves.map { Set(CargoTVHomeRow.homeShelves(from: $0).map(\.id)) }
        var seen = Set<CargoTVHomeRow>()
        var result: [CargoTVHomeRow] = []
        for row in order {
            if case .shelf(let id) = row, let allowedShelfIDs, !allowedShelfIDs.contains(id) {
                continue
            }
            if seen.insert(row).inserted {
                result.append(row)
            }
        }
        for row in CargoTVHomeRow.defaultOrder(shelves: shelves ?? []) where seen.insert(row).inserted {
            result.append(row)
        }
        return result
    }

    /// Returns a normalized copy with every row present once and visibility lists ordered canonically.
    public func normalized() -> CargoTVHomeLayout {
        var fullOrder = normalizedOrder(shelves: nil)
        var seen = Set(fullOrder)
        for row in enabled where !row.isShownByDefault && seen.insert(row).inserted {
            fullOrder.append(row)
        }
        let hiddenSet = Set(hidden.filter(\.isShownByDefault))
        let enabledSet = Set(enabled.filter { !$0.isShownByDefault })
        return CargoTVHomeLayout(
            order: fullOrder,
            hidden: fullOrder.filter { hiddenSet.contains($0) },
            enabled: fullOrder.filter { enabledSet.contains($0) }
        )
    }

    /// True when the layout matches the default visibility and order for `shelves`.
    public func isDefault(shelves: [CargoShelf]? = nil) -> Bool {
        let clean = normalized()
        return clean.hidden.isEmpty
            && clean.enabled.isEmpty
            && clean.normalizedOrder(shelves: shelves) == CargoTVHomeRow.defaultOrder(shelves: shelves ?? [])
    }

    public func isShown(_ row: CargoTVHomeRow) -> Bool {
        row.isShownByDefault ? !hidden.contains(row) : enabled.contains(row)
    }

    /// Rows currently visible on Apple TV Home, in display order.
    public var visibleRows: [CargoTVHomeRow] {
        visibleRows(shelves: nil)
    }

    public func visibleRows(shelves: [CargoShelf]?) -> [CargoTVHomeRow] {
        normalizedOrder(shelves: shelves).filter { isShown($0) }
    }

    public mutating func setShown(_ row: CargoTVHomeRow, _ shown: Bool, shelves: [CargoShelf]? = nil) {
        order = normalizedOrder(shelves: shelves)
        if row.isShownByDefault {
            hidden.removeAll { $0 == row }
            if !shown { hidden.append(row) }
        } else {
            enabled.removeAll { $0 == row }
            if shown { enabled.append(row) }
        }
        self = normalized()
    }

    /// Reorders rows using the same semantics as SwiftUI `Array.move(fromOffsets:toOffset:)`.
    public mutating func move(fromOffsets offsets: IndexSet, toOffset destination: Int, shelves: [CargoShelf]? = nil) {
        var items = normalizedOrder(shelves: shelves)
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
    public mutating func move(_ row: CargoTVHomeRow, by delta: Int, shelves: [CargoShelf]? = nil) {
        var items = normalizedOrder(shelves: shelves)
        guard let index = items.firstIndex(of: row) else { return }
        let target = max(0, min(items.count - 1, index + delta))
        guard target != index else { return }
        items.remove(at: index)
        items.insert(row, at: target)
        order = items
        self = normalized()
    }

    private enum CodingKeys: String, CodingKey {
        case order, hidden, enabled
    }

    /// Lenient decode: unknown row keys from newer residents are dropped instead of failing snapshot decode.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawOrder = try c.decodeIfPresent([String].self, forKey: .order) ?? []
        let rawHidden = try c.decodeIfPresent([String].self, forKey: .hidden) ?? []
        let rawEnabled = try c.decodeIfPresent([String].self, forKey: .enabled) ?? []
        self = CargoTVHomeLayout(
            order: rawOrder.compactMap(CargoTVHomeRow.init(rawKey:)),
            hidden: rawHidden.compactMap(CargoTVHomeRow.init(rawKey:)),
            enabled: rawEnabled.compactMap(CargoTVHomeRow.init(rawKey:))
        ).normalized()
    }

    public func encode(to encoder: Encoder) throws {
        let clean = normalized()
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(clean.order.map(\.rawKey), forKey: .order)
        try c.encode(clean.hidden.map(\.rawKey), forKey: .hidden)
        try c.encode(clean.enabled.map(\.rawKey), forKey: .enabled)
    }
}
