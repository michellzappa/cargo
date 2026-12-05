import Foundation

/// One title action. The case order is the menu order on every platform.
public enum CargoTitleAction: String, CaseIterable, Codable, Sendable {
    case play
    case get
    case open
    case watchlist
    case watched
    case notInterested
    case logAnotherWatch
    case shareInTheater
    case follow
    case keep
    case trash
    /// Page extras. `CargoTitleMenu.sections` never lists them. Only `pageActions` does.
    case findReleases
    case watchTrailer
    case startOver
}

/// The one title menu: the same names and the same order on Mac, iPhone and Apple TV.
/// Each platform renders the list and runs the actions it supports.
public struct CargoTitleMenuItem: Equatable, Identifiable, Sendable {
    public let action: CargoTitleAction
    public let title: String
    /// An SF Symbol name.
    public let symbolName: String
    public let isDestructive: Bool

    public var id: CargoTitleAction { action }
}

/// One group of the title menu. Every platform renders the sections in order, with a separator
/// between them. A section with a `title` is a submenu.
public struct CargoTitleMenuSection: Equatable, Identifiable, Sendable {
    public enum Kind: String, Sendable {
        /// Play, Resume or Get.
        case primary
        /// Open.
        case open
        /// The "Watch Status" submenu: Watchlist, Watched, Not Interested, Log Another Watch.
        case watchStatus
        /// Page extras: Start Over, Find Releases, Watch Trailer. Only `pageActions` returns this section.
        case page
        /// Share in Theater, Follow, Keep Forever, Trash.
        case more
    }

    public let kind: Kind
    /// The submenu title. Nil means the items sit in the main menu.
    public let title: String?
    /// An SF Symbol name for the submenu.
    public let symbolName: String?
    public let items: [CargoTitleMenuItem]

    public var id: Kind { kind }
    public var isSubmenu: Bool { title != nil }
}

public enum CargoTitleMenu {
    public static let get = CargoTitleMenuItem(
        action: .get, title: "Get", symbolName: "arrow.down.circle", isDestructive: false
    )
    public static let shareInTheater = CargoTitleMenuItem(
        action: .shareInTheater, title: "Share in Theater", symbolName: "person.2.wave.2", isDestructive: false
    )

    public static let findReleases = CargoTitleMenuItem(
        action: .findReleases, title: "Find Releases", symbolName: "magnifyingglass", isDestructive: false
    )
    public static let watchTrailer = CargoTitleMenuItem(
        action: .watchTrailer, title: "Watch Trailer", symbolName: "play.rectangle", isDestructive: false
    )
    public static let startOver = CargoTitleMenuItem(
        action: .startOver, title: "Start Over", symbolName: "arrow.counterclockwise", isDestructive: false
    )

    /// The action row of a title page on every platform: one primary button and one More menu.
    /// The primary item is the first item of the primary section (Play, Resume or Get). The More
    /// menu lists the page extras first, then the other sections of `sections(for:supported:)`.
    ///
    /// - Start Over: when `supported` has it and the title has progress.
    /// - Find Releases: when `supported` has it and the title is in the Library.
    /// - Watch Trailer: when `supported` has it. The page adds it only when a trailer exists.
    public static func pageActions(
        for state: CargoTitleState, supported: Set<CargoTitleAction>,
        cleanup: @autoclosure () -> CargoCleanupReport? = nil
    ) -> (primary: CargoTitleMenuItem?, more: [CargoTitleMenuSection]) {
        var sections = sections(for: state, supported: supported, cleanup: cleanup())
        var primary: CargoTitleMenuItem?
        if let first = sections.first, first.kind == .primary {
            primary = first.items.first
            let rest = Array(first.items.dropFirst())
            sections.removeFirst()
            if !rest.isEmpty {
                sections.insert(
                    CargoTitleMenuSection(kind: .primary, title: nil, symbolName: nil, items: rest), at: 0
                )
            }
        }
        var extras: [CargoTitleMenuItem] = []
        if supported.contains(.startOver), state.canResume { extras.append(startOver) }
        if supported.contains(.findReleases), state.isInLibrary { extras.append(findReleases) }
        if supported.contains(.watchTrailer) { extras.append(watchTrailer) }
        if !extras.isEmpty {
            sections.insert(CargoTitleMenuSection(kind: .page, title: nil, symbolName: nil, items: extras), at: 0)
        }
        return (primary, sections)
    }

    /// The sections for a title, in menu order: primary (Play, Resume or Get), open, Watch Status
    /// (a submenu) and more. A section with no items is left out.
    ///
    /// - Open: always. Play or Resume: when the Library has the title. Get: when it does not.
    /// - Watchlist and Not Interested: hidden for a watched title. Watched: always.
    /// - Log Another Watch: a watched movie.
    /// - Share in Theater and Trash: only for a title in the Library.
    /// - Follow: series only. Keep Forever: titles in Leaving Soon.
    /// - `supported` removes actions a platform cannot run, such as Trash on Apple TV.
    public static func sections(
        for state: CargoTitleState, supported: Set<CargoTitleAction> = Set(CargoTitleAction.allCases),
        cleanup: @autoclosure () -> CargoCleanupReport? = nil
    ) -> [CargoTitleMenuSection] {
        func item(_ action: CargoTitleAction, _ title: String, _ symbol: String, destructive: Bool = false) -> CargoTitleMenuItem? {
            guard supported.contains(action) else { return nil }
            return CargoTitleMenuItem(action: action, title: title, symbolName: symbol, isDestructive: destructive)
        }

        var primary: [CargoTitleMenuItem?] = []
        if state.isInLibrary {
            primary.append(item(.play, state.canResume ? "Resume" : "Play", "play.fill"))
        } else if supported.contains(.get) {
            primary.append(get)
        }

        var status: [CargoTitleMenuItem?] = []
        // A title from the imported IMDb list is already on the Watchlist and Cargo cannot remove it.
        if !state.isWatched, state.savedInCargo || !state.onWatchlist {
            status.append(item(.watchlist, state.savedInCargo ? "Remove from Watchlist" : "Add to Watchlist",
                               state.savedInCargo ? "bookmark.slash" : "bookmark"))
        }
        status.append(item(.watched, state.isWatched ? "Mark Unwatched" : "Mark Watched",
                           state.isWatched ? "arrow.uturn.backward.circle" : "checkmark.circle"))
        if !state.isWatched {
            status.append(item(.notInterested, state.isNotInterested ? "Undo Not Interested" : "Not Interested",
                               state.isNotInterested ? "eye" : "eye.slash"))
        }
        if state.isWatched, state.ref.mediaType == .movie {
            status.append(item(.logAnotherWatch, "Log Another Watch", "arrow.counterclockwise.circle"))
        }

        var more: [CargoTitleMenuItem?] = []
        if state.isInLibrary, supported.contains(.shareInTheater) { more.append(shareInTheater) }
        if state.ref.mediaType == .tv {
            let followed = state.series?.isFollowed == true
            more.append(item(.follow, followed ? "Unfollow" : "Follow", followed ? "bell.slash" : "bell"))
        }
        if state.isInLibrary {
            if supported.contains(.keep),
               state.isKept || cleanup().map({ report in
                   state.libraryItemIDs.contains { report.canKeep(forLibraryItem: $0) }
               }) == true {
                more.append(item(.keep, state.isKept ? "Allow Clean-up" : "Keep Forever", state.isKept ? "pin.slash" : "pin"))
            }
            more.append(item(.trash, "Trash", "trash", destructive: true))
        }

        let sections = [
            CargoTitleMenuSection(kind: .primary, title: nil, symbolName: nil, items: primary.compactMap { $0 }),
            CargoTitleMenuSection(kind: .open, title: nil, symbolName: nil, items: [item(.open, "Open", "info.circle")].compactMap { $0 }),
            CargoTitleMenuSection(kind: .watchStatus, title: "Watch Status", symbolName: "bookmark", items: status.compactMap { $0 }),
            CargoTitleMenuSection(kind: .more, title: nil, symbolName: nil, items: more.compactMap { $0 }),
        ]
        return sections.filter { !$0.items.isEmpty }
    }

    /// The same items as `sections(for:supported:)`, in one flat list.
    public static func items(
        for state: CargoTitleState, supported: Set<CargoTitleAction> = Set(CargoTitleAction.allCases),
        cleanup: @autoclosure () -> CargoCleanupReport? = nil
    ) -> [CargoTitleMenuItem] {
        sections(for: state, supported: supported, cleanup: cleanup()).flatMap(\.items)
    }
}
