import Foundation

/// The app's main destinations, shared by the macOS sidebar and the iOS tab bar.
///
/// The platform shells deliberately present these differently: macOS can show
/// every destination in its sidebar, while compact iOS has a fixed primary set
/// and a More surface. Keeping those policies here prevents a new destination
/// from silently changing the meaning of either shell's ordering.
enum CargoNavigationDestination: String, CaseIterable, Hashable, Identifiable, Sendable {
    case titles
    case transfers
    case library
    case discover
    case watchlist
    case subscriptions
    case theater
    case files
    case inbox
    case history
    case settings

    var id: Self { self }

    var title: String {
        switch self {
        case .titles: "Titles"
        case .transfers: "Transfers"
        case .library: "Library"
        case .discover: "Discover"
        case .watchlist: "Watchlist"
        case .subscriptions: "Subscriptions"
        case .theater: "Theater"
        case .files: "Files"
        case .inbox: "Inbox"
        case .history: "History"
        case .settings: "Settings"
        }
    }

    var symbolName: String {
        switch self {
        case .titles: "magnifyingglass"
        case .transfers: "arrow.down.circle"
        case .library: "film.stack"
        case .discover: "sparkles"
        case .watchlist: "star"
        case .subscriptions: "dot.radiowaves.up.forward"
        case .theater: "popcorn"
        case .files: "folder"
        case .inbox: "tray"
        case .history: "clock"
        case .settings: "gearshape"
        }
    }

    var compactTitle: String { self == .discover ? "Chill" : title }

    static let compactDefault: Self = .titles
    /// Destinations that remain directly reachable on a compact iPhone tab bar.
    static let compactPrimary: [Self] = [.titles, .watchlist, .library, .discover]

    /// Destinations exposed from iOS More, in stable product order.
    static let compactMore: [Self] = [.subscriptions, .transfers, .files, .inbox, .history, .settings]

    static var compactTabOrder: [Self] { compactPrimary + compactMore }

    /// The Mac keeps its operations-first sidebar.
    static let macSidebarOrder: [Self] = [
        .transfers, .library, .discover, .watchlist, .subscriptions, .theater, .files, .inbox, .history
    ]
}
