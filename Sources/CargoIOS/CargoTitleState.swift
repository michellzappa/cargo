import CargoRemoteKit
import SwiftUI
import UIKit

/// Title state for the iPhone and iPad. The rules live in `CargoRemoteKit`; this reads the resident's state
/// and runs the actions the one title menu offers.
extension CargoClientModel {
    func titleState(for title: CargoPersonalTitle?) -> CargoTitleState? {
        snapshot?.titleState(for: title, viewer: ownerAudience)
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

    func titleMarks(for title: CargoPersonalTitle?, inLibrary: Bool = false) -> [CargoTitleMark] {
        CargoTitleMark.marks(for: titleState(for: title), inLibrary: inLibrary)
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

    /// The Watchlist hides what the shared visibility rule hides: titles in the trash queue and trashed titles.
    func isVisibleOnWatchlist(_ title: CargoPersonalTitle) -> Bool {
        guard let state = titleState(for: title) else { return true }
        return CargoTitleVisibility.isVisible(state, in: .watchlist)
    }

    /// Discover hides what the shared visibility rule hides. The state is live, so a title that leaves
    /// leaves at once and comes back after Undo.
    func isVisibleInDiscover(_ hit: CargoIMDbLiteSearchHit, showWatched: Bool) -> Bool {
        guard let state = titleState(for: hit.personalTitle) else { return true }
        return CargoTitleVisibility.isVisible(state, in: .discover, showWatched: showWatched)
    }
}

/// The one title menu. Names, order and eligibility come from `CargoTitleMenu`. The call site supplies
/// the actions only it can run (open, get, share, follow, trash) and the Play control. Watchlist, Watched,
/// Not Interested and Copy run here.
struct CargoTitleMenuView: View {
    @Environment(CargoClientModel.self) private var model
    let title: CargoPersonalTitle?
    var hit: CargoIMDbLiteSearchHit?
    /// Actions the call site runs. An action with no handler is not listed, except the ones this view runs.
    var handlers: [CargoTitleAction: () -> Void] = [:]
    /// Controls that own their behavior, such as Play, Follow and the Theater share choices.
    var custom: [CargoTitleAction: AnyView] = [:]

    var body: some View {
        if let title, let state = model.titleState(for: title) {
            ForEach(CargoTitleMenu.items(for: state)) { item in
                if let view = custom[item.action] {
                    view
                } else {
                    row(item, title: title, state: state)
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ item: CargoTitleMenuItem, title: CargoPersonalTitle, state: CargoTitleState) -> some View {
        switch item.action {
        case .watchlist, .watched, .notInterested, .copy, .keep:
            stateButton(item, title: title, state: state)
        default:
            if let handler = handlers[item.action] {
                Button(item.title, systemImage: item.symbolName, role: item.isDestructive ? .destructive : nil, action: handler)
            }
        }
    }

    @ViewBuilder
    private func stateButton(_ item: CargoTitleMenuItem, title: CargoPersonalTitle, state: CargoTitleState) -> some View {
        switch item.action {
        case .watchlist:
            if let hit = hit ?? title.watchlistHit {
                Button(item.title, systemImage: item.symbolName) {
                    if state.savedInCargo {
                        model.undoQueue.runNow(.leaveToWatch(title.listKey)) { [model] in
                            await model.setIMDbLiteBookmark(hit, isSaved: false)
                        }
                    } else {
                        Task { await model.setIMDbLiteBookmark(hit, isSaved: true) }
                    }
                }
                .disabled(!model.isConnected)
            }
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
        case .copy:
            Button(item.title, systemImage: item.symbolName) { UIPasteboard.general.string = title.displayTitle }
        default:
            EmptyView()
        }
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
