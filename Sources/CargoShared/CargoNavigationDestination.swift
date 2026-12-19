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
    case subscriptions
    case transfers
    /// The jobs of the cargo.ext.v1 extensions (ADR 0004). Shown only while `snapshot.showsActivity`.
    case activity
    case inbox
    case files
    case theater
    case history
    case settings

    var id: Self { self }

    var section: CargoNavigationSection {
        switch self {
        case .discover, .watchlist, .library: .primary
        case .subscriptions, .transfers, .activity, .inbox, .files, .theater, .history: .secondary
        case .settings: .system
        }
    }

    var title: String {
        switch self {
        case .discover: "Discover"
        case .watchlist: "Watchlist"
        case .library: "Library"
        case .subscriptions: "Following"
        case .transfers: "Transfers"
        case .activity: "Jobs"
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
        case .subscriptions: "dot.radiowaves.up.forward"
        case .transfers: "arrow.down.circle"
        case .activity: "puzzlepiece.extension"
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

    /// Destinations that show only on a condition. Activity needs an extension with jobs (zero-extension rule).
    static let conditionalDestinations: Set<Self> = [.activity]

    /// Whether a destination shows now. `showsActivity` is `snapshot.showsActivity`.
    func isShown(showsActivity: Bool) -> Bool {
        self != .activity || showsActivity
    }

    /// Grouped sections rendered directly in the macOS sidebar.
    static func macSidebarSections(showsActivity: Bool) -> [(section: CargoNavigationSection, items: [Self])] {
        [
            (.primary, primaryDestinations),
            (.secondary, secondaryDestinations.filter { $0.isShown(showsActivity: showsActivity) })
        ]
    }

    /// The fixed macOS page order for the View menu and its shortcuts. It leaves out the conditional pages,
    /// so a shortcut never moves when Activity shows.
    static var macSidebarOrder: [Self] {
        macSidebarSections(showsActivity: false).flatMap(\.items)
    }

    /// Primary tabs rendered directly in the iPhone tab bar (More opens from the top-left button on each root page).
    static var compactPrimary: [Self] { primaryDestinations }

    /// Grouped sections rendered inside the iPhone More hub.
    static func compactMoreSections(showsActivity: Bool) -> [(section: CargoNavigationSection, items: [Self])] {
        [
            (.secondary, secondaryDestinations.filter { $0.isShown(showsActivity: showsActivity) }),
            (.system, systemDestinations)
        ]
    }

    /// The destinations a person can pick to start in on iPhone. A conditional page is not one.
    static var compactAll: [Self] {
        (primaryDestinations + secondaryDestinations + systemDestinations).filter { !conditionalDestinations.contains($0) }
    }

    /// Resolves persisted startup identifiers. Legacy `"titles"` and the removed `"chill"` page open `.discover`.
    static func fromStoredIdentifier(_ raw: String?) -> Self? {
        guard let raw else { return nil }
        if raw == "titles" || raw == "chill" { return .discover }
        return Self(rawValue: raw)
    }
}
