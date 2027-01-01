import CargoRemoteKit
import SwiftUI
import UIKit

/// Title state for the iPhone and iPad. The rules live in `CargoRemoteKit`; this reads the resident's state
/// and runs the actions the one title menu offers.
extension CargoClientModel {
    func titleState(for title: CargoPersonalTitle?) -> CargoTitleState? {
        snapshot?.titleState(for: title)
    }

    func isOnWatchlist(_ title: CargoPersonalTitle) -> Bool {
        titleState(for: title)?.onWatchlist == true
    }

    func isWatched(_ title: CargoPersonalTitle) -> Bool {
        titleState(for: title)?.isWatched == true
    }

    func isNotInterested(_ title: CargoPersonalTitle) -> Bool {
        titleState(for: title)?.isNotInterested == true
    }

    func titleMarks(for title: CargoPersonalTitle?, inLibrary: Bool = false, following: Bool = false) -> [CargoTitleMark] {
        CargoTitleMark.marks(for: titleState(for: title), inLibrary: inLibrary, following: following)
    }

    /// Adds a title to the Watchlist, or removes it with Undo. One place for the title menu and the
    /// Watchlist button of a title page.
    func toggleWatchlist(_ hit: CargoIMDbLiteSearchHit, title: CargoPersonalTitle, saved: Bool) {
        if saved {
            undoQueue.runNow(.leaveToWatch(title.listKey)) { [weak self] in
                await self?.setIMDbLiteBookmark(hit, isSaved: false)
            }
        } else {
            Task { await setIMDbLiteBookmark(hit, isSaved: true) }
        }
    }

    func setWatched(_ title: CargoPersonalTitle, _ watched: Bool) async {
        await execute(.editPersonalCatalog(.setWatched(title: title, episode: nil, watched: watched, requestID: UUID())))
    }

    func setKeepForever(_ title: CargoPersonalTitle, _ keep: Bool) async {
        await execute(.editPersonalCatalog(.setKeepForever(title: title, keep: keep)))
    }

    func setNotInterested(_ title: CargoPersonalTitle, _ notInterested: Bool) async {
        await execute(.editPersonalCatalog(.setNotInterested(title: title, notInterested: notInterested, requestID: UUID())))
    }

    /// Dismisses the imported IMDb row of a title. The IMDb list and the Library do not change.
    func setDismissed(_ title: CargoPersonalTitle, _ dismissed: Bool) async {
        await execute(.editPersonalCatalog(.setDismissed(title: title, dismissed: dismissed)))
    }

    /// The Watchlist hides what the shared visibility rule hides: titles in the trash queue and trashed titles.
    func isVisibleOnWatchlist(_ title: CargoPersonalTitle) -> Bool {
        guard let state = titleState(for: title) else { return true }
        return CargoTitleVisibility.isVisible(state, in: .watchlist)
    }

    /// Discover hides what the shared visibility rule hides. The state is live, so a title that leaves
    /// leaves at once and comes back after Undo.
    func isVisibleInDiscover(_ hit: CargoIMDbLiteSearchHit, showWatched: Bool) -> Bool {
        // A film list shows every film, watched ones too.
        if hit.rankLabel != nil { return true }
        guard let state = titleState(for: hit.personalTitle) else { return true }
        return CargoTitleVisibility.isVisible(state, in: .discover, showWatched: showWatched)
    }
}

/// The one title menu. Names, order and eligibility come from `CargoTitleMenu`. The call site supplies
/// the actions only it can run and any custom controls. This view runs Watchlist, Dismiss, Watched, Not Interested
/// and Keep Forever.
struct CargoTitleMenuView: View {
    @Environment(CargoClientModel.self) private var model
    let title: CargoPersonalTitle?
    var hit: CargoIMDbLiteSearchHit?
    /// Actions the call site runs. An action with no handler is not listed, except the ones this view runs.
    var handlers: [CargoTitleAction: () -> Void] = [:]
    /// Controls that own their behavior, such as Play and pending trash requests.
    var custom: [CargoTitleAction: AnyView] = [:]
    var follow: CargoTitleDetailAction?
    var theaterItem: CargoRemoteLibraryItem?
    var onShare: ((CargoTheaterShareSelection) -> Void)?
    var showsRewatch = false
    /// A title page shows the More menu of `CargoTitleMenu.pageRow`: page extras first, no primary item,
    /// and no watch actions (the Watch Status button holds them).
    var isPage = false
    /// The menu of the Watch Status button on a title page: the watch actions of `CargoTitleMenu.pageRow`.
    var isWatchStatus = false
    /// The state the page row reads, with its transfer stage. Nil reads the served state.
    var pageState: CargoTitleState? = nil

    private func sections(for state: CargoTitleState, title: CargoPersonalTitle) -> [CargoTitleMenuSection] {
        let supported = supported(for: title)
        let cleanup = model.snapshot?.libraryCleanup
        let extensionActions = model.snapshot?.titleExtensionActions(for: state) ?? []
        guard isPage || isWatchStatus else {
            return CargoTitleMenu.sections(
                for: state, supported: supported, extensionActions: extensionActions, cleanup: cleanup
            )
        }
        let row = CargoTitleMenu.pageRow(
            for: state, supported: supported, extensionActions: extensionActions, cleanup: cleanup
        )
        return isWatchStatus ? (row.watchStatus.map { [$0] } ?? []) : row.more
    }

    var body: some View {
        if let title, let state = pageState ?? model.titleState(for: title), isWatchStatus {
            // The button is the submenu: its items sit in the menu itself.
            ForEach(sections(for: state, title: title).flatMap(\.items)) { item in row(item, title: title, state: state) }
        } else if let title, let state = pageState ?? model.titleState(for: title) {
            ForEach(sections(for: state, title: title)) { section in
                if let name = section.title, let symbol = section.symbolName {
                    Menu(name, systemImage: symbol) {
                        ForEach(section.items) { item in row(item, title: title, state: state) }
                    }
                } else {
                    ForEach(section.items) { item in row(item, title: title, state: state) }
                }
            }
        }
    }

    private func supported(for title: CargoPersonalTitle) -> Set<CargoTitleAction> {
        Self.supported(
            handled: Set(handlers.keys).union(custom.keys), hasWatchlistHit: hit != nil || title.watchlistHit != nil,
            canFollow: follow != nil, showsRewatch: showsRewatch, canShare: theaterItem != nil && onShare != nil
        )
    }

    /// The actions the menu lists. A title page asks the same question to hide an empty More button.
    static func supported(
        handled: Set<CargoTitleAction>, hasWatchlistHit: Bool, canFollow: Bool, showsRewatch: Bool, canShare: Bool
    ) -> Set<CargoTitleAction> {
        var supported: Set<CargoTitleAction> = [.dismiss, .watched, .notInterested, .keep, .fixMatch, .extensionAction]
        supported.formUnion(handled)
        if hasWatchlistHit { supported.insert(.watchlist) }
        if canFollow { supported.insert(.follow) }
        if showsRewatch { supported.insert(.logAnotherWatch) }
        if canShare { supported.insert(.shareInTheater) }
        return supported
    }

    @ViewBuilder
    private func row(_ item: CargoTitleMenuItem, title: CargoPersonalTitle, state: CargoTitleState) -> some View {
        if let view = custom[item.action] {
            view
        } else {
            switch item.action {
            case .watchlist, .dismiss, .watched, .notInterested, .keep:
                stateButton(item, title: title, state: state)
            case .shareInTheater:
                if let theaterItem, let onShare {
                    CargoTheaterShareMenuAction(item: theaterItem, action: item, onShare: onShare)
                }
            case .logAnotherWatch:
                CargoLogAnotherWatchButton(title: title, episode: nil)
            case .follow:
                CargoSeriesSubscriptionMenuAction(action: follow, item: item)
            case .fixMatch:
                if let itemID = state.libraryItemIDs.first {
                    Button(item.title, systemImage: item.symbolName) { model.presentFixMatch(libraryItemID: itemID) }
                        .disabled(!model.isConnected)
                }
            case .extensionAction:
                if let action = item.extensionAction {
                    Button(item.title, systemImage: item.symbolName) {
                        model.presentExtensionAction(action, title: title)
                    }
                    .disabled(!model.isConnected)
                }
            default:
                if let handler = handlers[item.action] {
                    Button(item.title, systemImage: item.symbolName, role: item.isDestructive ? .destructive : nil, action: handler)
                }
            }
        }
    }

    @ViewBuilder
    private func stateButton(_ item: CargoTitleMenuItem, title: CargoPersonalTitle, state: CargoTitleState) -> some View {
        switch item.action {
        case .watchlist:
            if let hit = hit ?? title.watchlistHit {
                Button(item.title, systemImage: item.symbolName) {
                    model.toggleWatchlist(hit, title: title, saved: state.savedInCargo)
                }
                .disabled(!model.isConnected)
            }
        case .dismiss:
            Button(item.title, systemImage: item.symbolName) {
                model.undoQueue.runNow(.leaveToWatch(title.listKey)) { [model] in
                    await model.setDismissed(title, true)
                }
            }
            .disabled(!model.isConnected)
        case .watched:
            Button(item.title, systemImage: item.symbolName) {
                let leaving: CargoUndoAction = state.isWatched ? .leaveWatched(title.listKey) : .leaveToWatch(title.listKey)
                model.undoQueue.runNow(leaving) { [model] in await model.setWatched(title, !state.isWatched) }
            }
            .disabled(!model.isConnected)
        case .notInterested:
            Button(item.title, systemImage: item.symbolName) {
                if state.isNotInterested {
                    Task { await model.setNotInterested(title, false) }
                } else {
                    model.undoQueue.runNow(.leaveToWatch(title.listKey)) { [model] in
                        await model.setNotInterested(title, true)
                    }
                }
            }
            .disabled(!model.isConnected)
        case .keep:
            Button(item.title, systemImage: item.symbolName) {
                Task { await model.setKeepForever(title, !state.isKept) }
            }
            .disabled(!model.isConnected)
        default:
            EmptyView()
        }
    }
}

struct CargoLogAnotherWatchButton: View {
    @Environment(CargoClientModel.self) private var model
    let title: CargoPersonalTitle
    let episode: CargoPersonalEpisode?

    var body: some View {
        Button("Log Another Watch") {
            Task {
                await model.execute(.editPersonalCatalog(.recordRewatch(
                    title: title, episode: episode, requestID: UUID()
                )))
            }
        }
        .disabled(!model.isConnected)
    }
}

extension CargoRemoteWatchlistItem {
    var personalTitle: CargoPersonalTitle {
        let type = titleType?.lowercased() ?? ""
        let isSeries = metadata.map { $0.mediaType == "tv" }
            ?? (type != "tvmovie" && (type.contains("series") || type.contains("tv")))
        return CargoPersonalTitle(
            mediaType: isSeries ? .tv : .movie, tmdbID: metadata?.tmdbID, imdbID: id, title: title, year: year,
            posterURL: metadata?.posterURL
        )
    }
}
