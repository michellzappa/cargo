import Foundation

/// Logical groups shared by the macOS sidebar and the iOS navigation shell.
enum CargoNavigationSection: String, CaseIterable, Hashable, Identifiable, Sendable {
    case primary
    case secondary
    case system

    var id: Self { self }

    var title: String {
        switch self {
        case .primary: "Catalog"
        case .secondary: "Pipeline"
        case .system: "App"
        }
    }
}

/// The single 1:1 destination registry shared by Cargo for Mac and Cargo for iPhone.
///
/// Both platforms expose the exact same content surfaces, names, symbols, and
/// ordering. Only `.settings` is a platform shell exception (Settings window on
/// macOS; inside the More hub on iOS).
enum CargoNavigationDestination: String, CaseIterable, Hashable, Identifiable, Sendable {
    case discover
    case watchlist
    case library
    case chill
    case subscriptions
    case transfers
    case inbox
    case files
    case theater
    case history
    case settings

    var id: Self { self }

    var section: CargoNavigationSection {
        switch self {
        case .discover, .watchlist, .library: .primary
        case .chill, .subscriptions, .transfers, .inbox, .files, .theater, .history: .secondary
        case .settings: .system
        }
    }

    var title: String {
        switch self {
        case .discover: "Discover"
        case .watchlist: "Watchlist"
        case .library: "Library"
        case .chill: "Chill"
        case .subscriptions: "Subscriptions"
        case .transfers: "Transfers"
        case .inbox: "Inbox"
        case .files: "Put.io Files"
        case .theater: "Theater"
        case .history: "History"
        case .settings: "Settings"
        }
    }

    var symbolName: String {
        switch self {
        case .discover: "sparkles"
        case .watchlist: "star"
        case .library: "film.stack"
        case .chill: "magnifyingglass"
        case .subscriptions: "dot.radiowaves.up.forward"
        case .transfers: "arrow.down.circle"
        case .inbox: "tray"
        case .files: "folder"
        case .theater: "popcorn"
        case .history: "clock"
        case .settings: "gearshape"
        }
    }

    static let defaultDestination: Self = .discover
    static let primaryDestinations: [Self] = allCases.filter { $0.section == .primary }
    static let secondaryDestinations: [Self] = allCases.filter { $0.section == .secondary }
    static let systemDestinations: [Self] = allCases.filter { $0.section == .system }

    /// Chill is a release search window on Mac. It has no sidebar page. iPhone still lists it until its Discover rework.
    static let macHiddenDestinations: Set<Self> = [.chill]

    /// Grouped sections rendered directly in the macOS sidebar.
    static var macSidebarSections: [(section: CargoNavigationSection, items: [Self])] {
        [
            (.primary, primaryDestinations),
            (.secondary, secondaryDestinations.filter { !macHiddenDestinations.contains($0) })
        ]
    }

    /// Flat macOS sidebar order matching the shared registry, without hidden destinations.
    static var macSidebarOrder: [Self] { macSidebarSections.flatMap(\.items) }

    /// Primary tabs rendered directly in the iPhone tab bar (plus a 4th More hub tab).
    static var compactPrimary: [Self] { primaryDestinations }

    /// Grouped sections rendered inside the iPhone More hub.
    static var compactMoreSections: [(section: CargoNavigationSection, items: [Self])] {
        [
            (.secondary, secondaryDestinations),
            (.system, systemDestinations)
        ]
    }

    /// Flat order of destinations reachable inside the iPhone More hub.
    static var compactMore: [Self] { secondaryDestinations + systemDestinations }

    /// All destinations reachable on iPhone, in canonical registry order.
    static var compactAll: [Self] { primaryDestinations + secondaryDestinations + systemDestinations }

    /// Resolves persisted startup identifiers, migrating legacy `"titles"` to `.discover`.
    static func fromStoredIdentifier(_ raw: String?) -> Self? {
        guard let raw else { return nil }
        if raw == "titles" { return .discover }
        return Self(rawValue: raw)
    }
}
