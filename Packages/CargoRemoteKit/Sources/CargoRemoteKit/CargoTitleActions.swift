import Foundation

/// One title action. The case order is the menu order on every platform.
public enum CargoTitleAction: String, CaseIterable, Codable, Sendable {
    case play
    case get
    case open
    case watchlist
    /// Dismiss an imported IMDb Watchlist row. The IMDb list does not change.
    case dismiss
    case watched
    case notInterested
    case logAnotherWatch
    case shareInTheater
    case follow
    case keep
    /// Fix Match: pick the TMDB title of a Library movie or series (`CargoFixMatch`).
    case fixMatch
    case trash
    /// A title action of a cargo.ext.v1 extension (ADR 0004). The menu item carries which one in
    /// `CargoTitleMenuItem.extensionAction`. A platform lists them when `supported` has this case.
    case extensionAction
    /// Page extras. `CargoTitleMenu.sections` never lists them. Only `pageActions` does.
    case findReleases
    /// Page extra of a Library movie: the release list narrowed to releases that beat the file (`CargoBetterRelease`).
    case findBetter
    /// The trailer. No menu lists it: the title artwork plays it on every platform
    /// (`CargoTrailerPlay`). The case names the artwork button.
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
    /// The extension action this item runs. Nil for every built-in action.
    public let extensionAction: CargoTitleExtensionAction?

    init(
        action: CargoTitleAction, title: String, symbolName: String, isDestructive: Bool,
        extensionAction: CargoTitleExtensionAction? = nil
    ) {
        self.action = action
        self.title = title
        self.symbolName = symbolName
        self.isDestructive = isDestructive
        self.extensionAction = extensionAction
    }

    /// The action name, or `ext:<extension>:<action>` for an extension action, so two extension items differ.
    public var id: String { extensionAction.map { "ext:\($0.id)" } ?? action.rawValue }
}

/// One group of the title menu. Every platform renders the sections in order, with a separator
/// between them. A section with a `title` is a submenu.
public struct CargoTitleMenuSection: Equatable, Identifiable, Sendable {
    public enum Kind: String, Sendable {
        /// Play, Resume or Get.
        case primary
        /// Open.
        case open
        /// The "Watch Status" submenu: Watchlist or Dismiss, Watched, Not Interested, Log Another Watch.
        case watchStatus
        /// Page extras: Start Over, Find Releases. Only `pageActions` returns this section.
        case page
        /// The title actions of the extensions, for a title outside the Library. Empty with no extension.
        case extensions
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
    public static let play = CargoTitleMenuItem(
        action: .play, title: "Play", symbolName: "play.fill", isDestructive: false
    )
    public static let resume = CargoTitleMenuItem(
        action: .play, title: "Resume", symbolName: "play.fill", isDestructive: false
    )
    /// Get sends one thing to download: a release row or a YouTube video.
    public static let get = CargoTitleMenuItem(
        action: .get, title: "Get", symbolName: "arrow.down.circle", isDestructive: false
    )
    /// The primary item of a movie or series that is not in the Library. It opens the release search,
    /// so it says Search, not Get. A release row in that search has Get.
    public static let search = CargoTitleMenuItem(
        action: .get, title: "Search", symbolName: "magnifyingglass", isDestructive: false
    )
    public static let shareInTheater = CargoTitleMenuItem(
        action: .shareInTheater, title: "Share in Theater", symbolName: "person.2.wave.2", isDestructive: false
    )

    /// Opens the title page. Every row that opens a title uses this name.
    public static let open = CargoTitleMenuItem(
        action: .open, title: "Open", symbolName: "info.circle", isDestructive: false
    )
    public static let follow = CargoTitleMenuItem(
        action: .follow, title: "Follow", symbolName: "bell", isDestructive: false
    )
    public static let unfollow = CargoTitleMenuItem(
        action: .follow, title: "Unfollow", symbolName: "bell.slash", isDestructive: false
    )
    public static let trash = CargoTitleMenuItem(
        action: .trash, title: "Trash", symbolName: "trash", isDestructive: true
    )
    /// Opens the Fix Match sheet of a Library movie or series. The sheet also holds Reset Match.
    public static let fixMatch = CargoTitleMenuItem(
        action: .fixMatch, title: "Fix Match", symbolName: "arrow.triangle.2.circlepath", isDestructive: false
    )

    /// Follow or Unfollow: a series, or a YouTube channel.
    public static func follow(isFollowed: Bool) -> CargoTitleMenuItem { isFollowed ? unfollow : follow }

    public static let findReleases = CargoTitleMenuItem(
        action: .findReleases, title: "Find Releases", symbolName: "magnifyingglass", isDestructive: false
    )
    public static let findBetter = CargoTitleMenuItem(
        action: .findBetter, title: "Find Better Release", symbolName: "arrow.up.circle", isDestructive: false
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
    /// - Find Better Release: the same, and a page supports it only for a movie whose file has a measured format.
    /// - Watch Trailer is never listed. The title artwork plays the trailer.
    public static func pageActions(
        for state: CargoTitleState, supported: Set<CargoTitleAction>,
        extensionActions: [CargoTitleExtensionAction] = [],
        cleanup: @autoclosure () -> CargoCleanupReport? = nil
    ) -> (primary: CargoTitleMenuItem?, more: [CargoTitleMenuSection]) {
        var sections = sections(
            for: state, supported: supported, extensionActions: extensionActions, cleanup: cleanup()
        )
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
        if supported.contains(.findBetter), state.isInLibrary { extras.append(findBetter) }
        if !extras.isEmpty {
            sections.insert(CargoTitleMenuSection(kind: .page, title: nil, symbolName: nil, items: extras), at: 0)
        }
        return (primary, sections)
    }

    /// The name and accessibility label of the Watch Status button and submenu.
    public static let watchStatusTitle = "Watch Status"

    /// The symbol of the Watch Status button: `bookmark.fill` when the title is on the Watchlist,
    /// watched or Not Interested, else `bookmark`.
    public static func watchStatusSymbol(for state: CargoTitleState) -> String {
        let isSet = state.onWatchlist || state.savedInCargo || state.isWatched || state.isNotInterested
        return isSet ? "bookmark.fill" : "bookmark"
    }

    /// The symbol of the primary button while another screen holds the title.
    public static let playingSymbol = "play.tv"

    /// The primary button while another screen holds the title: "Playing on Living Room", or
    /// "Paused on Living Room".
    public static func playingTitle(on screen: CargoRemotePlayerState) -> String {
        "\(screen.status == .paused ? "Paused" : "Playing") on \(screen.screenName)"
    }

    /// The action row of a title page on every platform, in this order: the primary button, the
    /// Watch Status button, and one More menu. One route per `CargoTitleRef` shows this row.
    ///
    /// - Primary: Play or Resume for a title in the Library, with `playTitle` when the page knows
    ///   what plays ("Resume S2 E4"). Else the live transfer stage while Cargo moves the title
    ///   ("Transferring 40%"), else Get. The page keeps the same button through the whole change.
    ///   With `playingOn` (`CargoScreenList.playingScreen`), Play or Resume becomes "Playing on <screen>"
    ///   and `CargoTitlePageRow.playingOn` is set, so the page decides what the tap does.
    /// - Watch Status: one bookmark button with a menu that holds every watch action of the title
    ///   (the Watch Status section of `sections(for:supported:)`). A title in the Library gets no
    ///   Add to Watchlist. A saved title in the Library keeps Remove from Watchlist.
    /// - More: `pageActions(for:supported:cleanup:)` without the Watch Status section.
    public static func pageRow(
        for state: CargoTitleState, supported: Set<CargoTitleAction>, playTitle: String? = nil,
        extensionActions: [CargoTitleExtensionAction] = [],
        cleanup: @autoclosure () -> CargoCleanupReport? = nil,
        playingOn: CargoRemotePlayerState? = nil
    ) -> CargoTitlePageRow {
        let page = pageActions(
            for: state, supported: supported, extensionActions: extensionActions, cleanup: cleanup()
        )
        var primary = page.primary
        var isWorking = false
        var owned = state.isInLibrary
        if case .ready = state.stage { owned = true }
        var shownPlayingOn: CargoRemotePlayerState?
        if let playingOn, primary?.action == .play {
            shownPlayingOn = playingOn
            primary = CargoTitleMenuItem(
                action: .play, title: playingTitle(on: playingOn), symbolName: playingSymbol, isDestructive: false
            )
        } else if let current = primary, current.action == .play, let playTitle, !playTitle.isEmpty {
            primary = CargoTitleMenuItem(action: .play, title: playTitle, symbolName: current.symbolName, isDestructive: false)
        } else if !state.isInLibrary, case .ready = state.stage, supported.contains(.play) {
            // The Library has the file, but no ID links it to the title yet.
            primary = CargoTitleMenuItem(action: .play, title: playTitle ?? "Play", symbolName: "play.fill", isDestructive: false)
        } else if !state.isInLibrary, state.stage.isInProgress, supported.contains(.get) {
            primary = CargoTitleMenuItem(
                action: .get, title: state.stage.badge?.text ?? "Working", symbolName: state.stage.symbolName,
                isDestructive: false
            )
            isWorking = true
        }

        var watchStatus: CargoTitleMenuSection?
        var more: [CargoTitleMenuSection] = []
        for section in page.more {
            guard section.kind == .watchStatus else {
                more.append(section)
                continue
            }
            // A title in the Library gets no Add to Watchlist.
            let items = section.items.filter { $0.action != .watchlist || !owned || state.savedInCargo }
            guard !items.isEmpty else { continue }
            watchStatus = CargoTitleMenuSection(
                kind: .watchStatus, title: watchStatusTitle, symbolName: watchStatusSymbol(for: state), items: items
            )
        }
        return CargoTitlePageRow(
            primary: primary, isWorking: isWorking, watchStatus: watchStatus, more: more, playingOn: shownPlayingOn
        )
    }

    /// The sections for a title, in menu order: primary (Play, Resume or Get), open, Watch Status
    /// (a submenu) and more. A section with no items is left out.
    ///
    /// - Open: always. Play or Resume: when the Library has the title. Get: when it does not.
    /// - Watchlist and Not Interested: hidden for a watched title. Watched: always.
    /// - Dismiss from Watchlist: a title on the Watchlist only through the imported IMDb list.
    /// - Log Another Watch: a watched movie.
    /// - Share in Theater and Trash: only for a title in the Library.
    /// - Follow: series only. Keep Forever: titles in Leaving Soon.
    /// - Fix Match: a movie or series in the Library, before Trash.
    /// - Extension actions (`extensionActions`, from `snapshot.titleExtensionActions(for:)`): a title that is
    ///   not in the Library and that no transfer or job moves yet. With no extension the list is empty.
    /// - `supported` removes actions a platform cannot run, such as Trash on Apple TV.
    public static func sections(
        for state: CargoTitleState, supported: Set<CargoTitleAction> = Set(CargoTitleAction.allCases),
        extensionActions: [CargoTitleExtensionAction] = [],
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
            primary.append(search)
        }

        var status: [CargoTitleMenuItem?] = []
        // A title on the Watchlist only through the imported IMDb list has Dismiss. The IMDb list does not change.
        if !state.isWatched, state.savedInCargo || !state.onWatchlist {
            status.append(item(.watchlist, state.savedInCargo ? "Remove from Watchlist" : "Add to Watchlist",
                               state.savedInCargo ? "bookmark.slash" : "bookmark"))
        } else if !state.isWatched, state.isImported {
            status.append(item(.dismiss, "Dismiss from Watchlist", "bookmark.slash"))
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

        var extensions: [CargoTitleMenuItem] = []
        if supported.contains(.extensionAction), !state.isInLibrary, !state.stage.isInProgress {
            if case .ready = state.stage {} else {
                extensions = extensionActions.map(extensionItem)
            }
        }

        var more: [CargoTitleMenuItem?] = []
        if state.isInLibrary, supported.contains(.shareInTheater) { more.append(shareInTheater) }
        if state.ref.mediaType == .tv {
            let followed = state.series?.isFollowed == true
            let named = follow(isFollowed: followed)
            more.append(item(.follow, named.title, named.symbolName))
        }
        if state.isInLibrary {
            if supported.contains(.keep),
               state.isKept || cleanup().map({ report in
                   state.libraryItemIDs.contains { report.canKeep(forLibraryItem: $0) }
               }) == true {
                more.append(item(.keep, state.isKept ? "Allow Clean-up" : "Keep Forever", state.isKept ? "pin.slash" : "pin"))
            }
            more.append(item(.fixMatch, fixMatch.title, fixMatch.symbolName))
            more.append(item(.trash, trash.title, trash.symbolName, destructive: true))
        }

        let sections = [
            CargoTitleMenuSection(kind: .primary, title: nil, symbolName: nil, items: primary.compactMap { $0 }),
            CargoTitleMenuSection(kind: .open, title: nil, symbolName: nil, items: [item(.open, open.title, open.symbolName)].compactMap { $0 }),
            CargoTitleMenuSection(kind: .extensions, title: nil, symbolName: nil, items: extensions),
            CargoTitleMenuSection(kind: .watchStatus, title: watchStatusTitle, symbolName: "bookmark", items: status.compactMap { $0 }),
            CargoTitleMenuSection(kind: .more, title: nil, symbolName: nil, items: more.compactMap { $0 }),
        ]
        return sections.filter { !$0.items.isEmpty }
    }

    /// The same items as `sections(for:supported:)`, in one flat list.
    public static func items(
        for state: CargoTitleState, supported: Set<CargoTitleAction> = Set(CargoTitleAction.allCases),
        extensionActions: [CargoTitleExtensionAction] = [],
        cleanup: @autoclosure () -> CargoCleanupReport? = nil
    ) -> [CargoTitleMenuItem] {
        sections(for: state, supported: supported, extensionActions: extensionActions, cleanup: cleanup())
            .flatMap(\.items)
    }

    /// The menu item of one extension action: its declared label and symbol.
    public static func extensionItem(_ action: CargoTitleExtensionAction) -> CargoTitleMenuItem {
        CargoTitleMenuItem(
            action: .extensionAction, title: action.title, symbolName: action.symbolName, isDestructive: false,
            extensionAction: action
        )
    }
}

/// The action row of a title page: primary, Watch Status, More. `CargoTitleMenu.pageRow` builds it.
public struct CargoTitlePageRow: Equatable, Sendable {
    /// Play, Resume, Get, or the transfer stage. Nil when the page can run none of them.
    public let primary: CargoTitleMenuItem?
    /// True while the primary button shows the transfer stage. The button then runs no Get.
    public let isWorking: Bool
    /// The Watch Status button: a bookmark (`symbolName`, filled when the title has a watch state)
    /// with a menu of every watch action (`items`). Nil hides it.
    public let watchStatus: CargoTitleMenuSection?
    /// The More menu.
    public let more: [CargoTitleMenuSection]
    /// The screen the primary button names. Set only while the button reads "Playing on" or "Paused on".
    public let playingOn: CargoRemotePlayerState?

    public init(
        primary: CargoTitleMenuItem?, isWorking: Bool = false, watchStatus: CargoTitleMenuSection? = nil,
        more: [CargoTitleMenuSection] = [], playingOn: CargoRemotePlayerState? = nil
    ) {
        self.primary = primary
        self.isWorking = isWorking
        self.watchStatus = watchStatus
        self.more = more
        self.playingOn = playingOn
    }
}

extension CargoNextUp {
    /// The name of the primary button: "Play", "Resume", "Play S1 E1" or "Resume S2 E4". A series
    /// names the episode that plays.
    public func playTitle(isSeries: Bool) -> String {
        let verb = progress == nil ? "Play" : "Resume"
        guard isSeries, let episode else { return verb }
        return "\(verb) \(episode.label)"
    }
}
