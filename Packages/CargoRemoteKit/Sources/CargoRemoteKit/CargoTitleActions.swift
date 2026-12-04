import Foundation

/// One title action. The case order is the menu order on every platform.
public enum CargoTitleAction: String, CaseIterable, Codable, Sendable {
    case open
    case play
    case get
    case watchlist
    case watched
    case notInterested
    case shareInTheater
    case follow
    case copy
    case keep
    case trash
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

public enum CargoTitleMenu {
    public static let get = CargoTitleMenuItem(
        action: .get, title: "Get", symbolName: "arrow.down.circle", isDestructive: false
    )
    public static let shareInTheater = CargoTitleMenuItem(
        action: .shareInTheater, title: "Share in Theater", symbolName: "person.2.wave.2", isDestructive: false
    )

    /// The items for a title.
    ///
    /// - Open: always. Play or Resume: when the Library has the title. Get: when it does not.
    /// - Watchlist and Not Interested: hidden for a watched title. Watched: always.
    /// - Share in Theater and Trash: only for a title in the Library.
    /// - Follow: series only.
    /// - `supported` removes actions a platform cannot run, such as Trash on Apple TV.
    public static func items(
        for state: CargoTitleState, supported: Set<CargoTitleAction> = Set(CargoTitleAction.allCases)
    ) -> [CargoTitleMenuItem] {
        var items: [CargoTitleMenuItem] = []
        func add(_ action: CargoTitleAction, _ title: String, _ symbol: String, destructive: Bool = false) {
            guard supported.contains(action) else { return }
            items.append(CargoTitleMenuItem(action: action, title: title, symbolName: symbol, isDestructive: destructive))
        }
        add(.open, "Open", "info.circle")
        if state.isInLibrary {
            add(.play, state.canResume ? "Resume" : "Play", "play.fill")
        } else if supported.contains(.get) {
            items.append(get)
        }
        if !state.isWatched {
            // A title from the imported IMDb list is already on the Watchlist and Cargo cannot remove it.
            if state.savedInCargo || !state.onWatchlist {
                add(.watchlist, state.savedInCargo ? "Remove from Watchlist" : "Add to Watchlist",
                    state.savedInCargo ? "bookmark.slash" : "bookmark")
            }
        }
        add(.watched, state.isWatched ? "Mark Unwatched" : "Mark Watched",
            state.isWatched ? "arrow.uturn.backward.circle" : "checkmark.circle")
        if !state.isWatched {
            add(.notInterested, state.isNotInterested ? "Undo Not Interested" : "Not Interested",
                state.isNotInterested ? "eye" : "eye.slash")
        }
        if state.isInLibrary, supported.contains(.shareInTheater) { items.append(shareInTheater) }
        if state.ref.mediaType == .tv {
            let followed = state.series?.isFollowed == true
            add(.follow, followed ? "Unfollow" : "Follow", followed ? "bell.slash" : "bell")
        }
        add(.copy, "Copy", "doc.on.doc")
        if state.isInLibrary {
            add(.keep, state.isKept ? "Allow Clean-up" : "Keep Forever", state.isKept ? "pin.slash" : "pin")
        }
        if state.isInLibrary { add(.trash, "Trash", "trash", destructive: true) }
        return items
    }
}
