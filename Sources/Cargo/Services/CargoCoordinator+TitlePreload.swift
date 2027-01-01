import CargoRemoteKit
import Foundation
import os

/// What one preload run may still do. OMDb gives a free key about 1000 requests a day, so a day has a limit too.
struct CargoTitlePreloadBudget {
    static let perRun = 40
    static let perDay = 400
    static let pagesPerRun = 3
    /// A source that failed is not asked again before this.
    static let retryAfter: TimeInterval = 86_400

    private var day: Date?
    private var usedToday = 0

    mutating func take(now: Date = Date()) -> Bool {
        let today = Calendar.current.startOfDay(for: now)
        if day != today {
            day = today
            usedToday = 0
        }
        guard usedToday < Self.perDay else { return false }
        usedToday += 1
        return true
    }
}

extension CargoCoordinator {
    private struct PreloadTitle {
        let key: CargoIMDbLiteTitleKey
        /// The seasons the Library holds.
        var seasons: Set<Int> = []
    }

    /// Saves the title pages of the Library, the Watchlists and the Cargo saves before someone opens them. It
    /// loads one title at a time with a pause, so a page that someone opens comes first. The app starts a run
    /// after each background cycle; a run that still works continues instead.
    func startTitlePreload() {
        guard !isRemoteClientMode, titlePreloadTask == nil,
              let key = keychain.readTMDBKey(), !key.isEmpty else { return }
        titlePreloadTask = Task { @MainActor [weak self] in
            await self?.preloadTitles()
            self?.titlePreloadTask = nil
        }
    }

    private func preloadTitles() async {
        let logger = Logger(subsystem: "app.cargo.Cargo", category: "title-cache")
        await titleCache.titles.removeUnused()
        await titleCache.seasons.removeUnused()
        let controller = CargoRemoteController(coordinator: self)
        let wanted = preloadList()
        var loads = 0
        var known: [CargoIMDbLiteTitle] = []

        /// False ends the run: the budget is used or the source does not answer.
        func load(_ work: () async throws -> Void) async -> Bool {
            guard loads < CargoTitlePreloadBudget.perRun, titlePreloadBudget.take() else { return false }
            loads += 1
            do {
                try await work()
            } catch CargoRemoteAPIError.titleNotFound {
                // TMDB does not know this title. The next one can still load.
            } catch {
                logger.info("Title preload stops: \(error.localizedDescription, privacy: .public)")
                return false
            }
            try? await Task.sleep(for: .seconds(1))
            return !Task.isCancelled
        }

        titles: for item in wanted {
            let saved = await titleCache.titles.files.answer(for: item.key.text)
            var title = saved?.value
            if saved.map({ $0.age > Self.preloadLifetime(of: $0) }) ?? true {
                guard await load({ title = try await controller.imdbLiteTitle(for: item.key, mustBeFresh: true) }) else { break }
            }
            guard let title else { continue }
            known.append(title)
            guard !item.seasons.isEmpty else { continue }
            let latest = title.seasonSummaries?.map(\.seasonNumber).max()
            let isAiring = Self.isAiring(title)
            for season in item.seasons.union(latest.map { [$0] } ?? []).sorted() where season > 0 {
                let key = CargoTitleCache.seasonKey(tmdbID: title.tmdbID, season: season)
                let lifetime: TimeInterval = isAiring && season == latest ? 86_400 : 30 * 86_400
                if let saved = await titleCache.seasons.files.answer(for: key), saved.age < lifetime { continue }
                guard await load({
                    _ = try await controller.imdbLiteSeason(tmdbID: title.tmdbID, season: season, mustBeFresh: true)
                }) else { break titles }
            }
        }
        let pages = await preloadIMDbPages(of: known.compactMap(\.imdbID))
        if loads > 0 || pages > 0 {
            logger.info("Preloaded \(loads, privacy: .public) title answers and \(pages, privacy: .public) IMDb pages")
        }
    }

    /// Trivia and connections of a few titles. An IMDb page runs in a web view, so none loads while a screen plays.
    private func preloadIMDbPages(of imdbIDs: [String]) async -> Int {
        var titles = 0
        var pages = 0
        for imdbID in imdbIDs where titles < CargoTitlePreloadBudget.pagesPerRun {
            let needsTrivia = CargoIMDbTriviaService.shared.needsPreload(imdbID: imdbID)
            let needsConnections = CargoIMDbConnectionsService.shared.needsPreload(imdbID: imdbID)
            guard needsTrivia || needsConnections else { continue }
            let isPlaying = playerRegistry?.players().contains { $0.libraryItemID != nil } == true
            guard !Task.isCancelled, !isPlaying else { break }
            titles += 1
            if needsTrivia {
                pages += 1
                guard await CargoIMDbTriviaService.shared.trivia(imdbID: imdbID, refresh: true).reason == nil else { break }
            }
            if needsConnections {
                pages += 1
                guard await CargoIMDbConnectionsService.shared.connections(imdbID: imdbID, refresh: true).reason == nil else { break }
            }
        }
        return pages
    }

    /// The Library first, then the saves and the Watchlists. Each title once.
    private func preloadList() -> [PreloadTitle] {
        var result: [PreloadTitle] = []
        var positions: [String: Int] = [:]
        func add(_ metadata: TMDBMetadata?, imdbID: String?, seasons: Set<Int> = []) {
            let imdbID = metadata?.imdbID ?? imdbID
            let key: CargoIMDbLiteTitleKey? = metadata.map { .tmdb($0.mediaType, $0.tmdbID) }
                ?? imdbID.flatMap { CargoIMDbLiteTitleKey($0) }
            guard let key else { return }
            let names = [key.text, imdbID].compactMap { $0 }
            if let position = names.lazy.compactMap({ positions[$0] }).first {
                result[position].seasons.formUnion(seasons)
            } else {
                for name in names { positions[name] = result.count }
                result.append(PreloadTitle(key: key, seasons: seasons))
            }
        }
        for item in state.libraryItems where item.kind != .video {
            add(state.metadata[item.id], imdbID: nil, seasons: item.kind == .show ? Set(item.episodes.keys) : [])
        }
        for bookmark in state.imdbLiteBookmarks {
            guard let ref = bookmark.ref, let key = CargoIMDbLiteTitleKey(ref.key),
                  !ref.keys.contains(where: { positions[$0] != nil }) else { continue }
            for name in ref.keys { positions[name] = result.count }
            result.append(PreloadTitle(key: key))
        }
        for item in state.imdbWatchlistItems + state.clientWatchlists.values.flatMap(\.items) {
            add(state.metadata[item.id], imdbID: item.id)
        }
        return result
    }

    private static func isAiring(_ title: CargoIMDbLiteTitle) -> Bool {
        title.mediaType == "tv" && !["Ended", "Canceled"].contains(title.status ?? "")
    }

    private static func preloadLifetime(of saved: CargoSavedAnswer<CargoIMDbLiteTitle>) -> TimeInterval {
        guard saved.isComplete else { return CargoTitlePreloadBudget.retryAfter }
        return isAiring(saved.value) ? 86_400 : 7 * 86_400
    }
}
