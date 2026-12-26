import XCTest
@testable import CargoRemoteKit

final class CargoTitleStateTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func movie(_ tmdb: Int?, _ imdb: String?, _ name: String = "Heat") -> CargoPersonalTitle {
        CargoPersonalTitle(mediaType: .movie, tmdbID: tmdb, imdbID: imdb, title: name, year: 1995)
    }

    private func series(_ tmdb: Int?, _ imdb: String?, _ name: String = "Severance") -> CargoPersonalTitle {
        CargoPersonalTitle(mediaType: .tv, tmdbID: tmdb, imdbID: imdb, title: name, year: 2022)
    }

    private func index(
        _ catalog: CargoPersonalCatalog = .init(), saved: [CargoIMDbLiteSearchHit] = [],
        imported: [CargoRemoteWatchlistItem] = [], library: [CargoRemoteLibraryItem] = []
    ) -> CargoTitleStateIndex {
        CargoTitleStateIndex(
            personalCatalog: catalog,
            saved: saved.map { CargoIMDbLiteBookmark(title: $0, savedAt: now) },
            importedWatchlist: imported, library: library
        )
    }

    private func hit(_ title: CargoPersonalTitle) -> CargoIMDbLiteSearchHit {
        CargoIMDbLiteSearchHit(
            tmdbID: title.tmdbID ?? 0, imdbID: title.imdbID, mediaType: title.mediaType, title: title.title,
            year: title.year, overview: nil, posterURL: nil, tmdbRating: nil, libraryItemID: nil, isWatchlisted: false
        )
    }

    private func libraryItem(_ id: String, tmdb: Int, imdb: String?, kind: CargoRemoteLibraryKind = .movie) -> CargoRemoteLibraryItem {
        CargoRemoteLibraryItem(
            id: id, kind: kind, title: "Heat", year: 1995, relativePath: id, sizeBytes: 1, addedAt: now,
            seasonCount: 0, episodeCount: 0, episodes: [:],
            metadata: CargoRemoteTitleMetadata(
                tmdbID: tmdb, imdbID: imdb, mediaType: kind == .movie ? "movie" : "tv", posterURL: nil,
                overview: nil, rating: nil, externalURL: "", episodeCounts: [:]
            )
        )
    }

    private func seriesLibraryItem(episodes: [Int: [Int]], metadataCounts: [Int: Int]) -> CargoRemoteLibraryItem {
        CargoRemoteLibraryItem(
            id: "series", kind: .show, title: "Severance", year: 2022, relativePath: "series", sizeBytes: 1,
            addedAt: now, seasonCount: episodes.count, episodeCount: episodes.values.reduce(0) { $0 + $1.count },
            episodes: episodes,
            metadata: CargoRemoteTitleMetadata(
                tmdbID: 95396, imdbID: "tt11280740", mediaType: "tv", posterURL: nil, overview: nil,
                rating: nil, externalURL: "", episodeCounts: metadataCounts
            )
        )
    }

    // MARK: Ref

    func testRefReconcilesImdbAndTmdbKeys() throws {
        let imdbOnly = try XCTUnwrap(CargoTitleRef(mediaType: .movie, tmdbID: nil, imdbID: "tt0113277"))
        let both = try XCTUnwrap(CargoTitleRef(mediaType: .movie, tmdbID: 949, imdbID: "TT0113277"))
        let tmdbOnly = try XCTUnwrap(CargoTitleRef(mediaType: .movie, tmdbID: 949, imdbID: nil))
        XCTAssertTrue(imdbOnly.matches(both))
        XCTAssertTrue(tmdbOnly.matches(both))
        XCTAssertEqual(both.key, "tmdb:movie:949")
        XCTAssertEqual(imdbOnly.key, "tt0113277")
        XCTAssertFalse(imdbOnly.matches(tmdbOnly), "two refs with no shared ID are not the same title")
    }

    func testRefKeepsMovieAndSeriesApart() throws {
        let film = try XCTUnwrap(CargoTitleRef(mediaType: .movie, tmdbID: 5, imdbID: nil))
        let show = try XCTUnwrap(CargoTitleRef(mediaType: .tv, tmdbID: 5, imdbID: nil))
        XCTAssertFalse(film.matches(show))
        XCTAssertNil(CargoTitleRef(mediaType: .all, tmdbID: 5, imdbID: nil))
        XCTAssertNil(CargoTitleRef(mediaType: .movie, tmdbID: 0, imdbID: "nope"))
    }

    func testRefBuildsFromEverySource() throws {
        let title = movie(949, "tt0113277")
        XCTAssertEqual(title.ref?.key, "tmdb:movie:949")
        XCTAssertEqual(hit(title).ref?.key, "tmdb:movie:949")
        XCTAssertEqual(libraryItem("a", tmdb: 949, imdb: "tt0113277").ref?.key, "tmdb:movie:949")
        let imported = CargoRemoteWatchlistItem(id: "tt0113277", title: "Heat", year: 1995, titleType: "movie", addedAt: nil)
        XCTAssertEqual(imported.ref?.key, "tt0113277")
        let importedSeries = CargoRemoteWatchlistItem(id: "tt1", title: "X", year: nil, titleType: "tvSeries", addedAt: nil)
        XCTAssertEqual(importedSeries.ref?.mediaType, .tv)
        let sub = CargoRemoteSubscription(
            id: UUID(), kind: .series(imdbID: "tt11280740", tmdbID: 95396, title: "Severance", year: 2022), createdAt: now
        )
        XCTAssertEqual(sub.ref?.key, "tmdb:tv:95396")
        let feed = CargoRemoteSubscription(
            id: UUID(), kind: .feed(url: "https://x", title: "x", keywords: [], unwantedKeywords: []), createdAt: now
        )
        XCTAssertNil(feed.ref)
        let event = CargoViewingEvent(
            id: UUID(), title: series(95396, nil), episode: .init(season: 1, episode: 2), watchedAt: now, source: .manual
        )
        XCTAssertEqual(event.ref?.season, 1)
        XCTAssertEqual(event.ref?.title.key, "tmdb:tv:95396")
    }

    func testSubscriptionMatchesThroughTheRef() throws {
        let sub = CargoRemoteSubscription(
            id: UUID(), kind: .series(imdbID: "tt11280740", tmdbID: 95396, title: "Severance", year: 2022), createdAt: now
        )
        let feed = CargoRemoteSubscription(
            id: UUID(), kind: .feed(url: "https://x", title: "x", keywords: [], unwantedKeywords: []), createdAt: now
        )
        let subscriptions = [feed, sub]
        // Either ID finds it. A movie ref never does.
        XCTAssertEqual(subscriptions.series(matching: try XCTUnwrap(CargoTitleRef(mediaType: .tv, tmdbID: 95396, imdbID: nil)))?.id, sub.id)
        XCTAssertEqual(subscriptions.series(matching: try XCTUnwrap(CargoTitleRef(mediaType: .tv, tmdbID: nil, imdbID: " TT11280740 ")))?.id, sub.id)
        XCTAssertNil(subscriptions.series(matching: try XCTUnwrap(CargoTitleRef(mediaType: .movie, tmdbID: 95396, imdbID: nil))))
        XCTAssertNil(subscriptions.series(matching: try XCTUnwrap(CargoTitleRef(mediaType: .tv, tmdbID: 1, imdbID: nil))))
    }

    // MARK: State

    func testStateReconcilesAcrossSources() throws {
        // The catalog knows the film by IMDb ID. The Library knows it by TMDB ID and IMDb ID.
        var catalog = CargoPersonalCatalog()
        catalog.entries = [.init(title: movie(nil, "tt0113277"), episode: nil, isWatched: true, updatedAt: now)]
        let state = index(catalog, library: [libraryItem("lib", tmdb: 949, imdb: "tt0113277")])
            .state(for: try XCTUnwrap(CargoTitleRef(mediaType: .movie, tmdbID: 949, imdbID: nil)))
        XCTAssertTrue(state.isWatched)
        XCTAssertEqual(state.libraryItemIDs, ["lib"])
    }

    func testWatchedBeatsWatchlist() throws {
        var catalog = CargoPersonalCatalog()
        let title = movie(949, "tt0113277")
        catalog.entries = [.init(title: title, episode: nil, isWatched: true, updatedAt: now)]
        let state = index(catalog, saved: [hit(title)]).state(for: try XCTUnwrap(title.ref))
        XCTAssertTrue(state.isWatched)
        XCTAssertFalse(state.onWatchlist)
        XCTAssertEqual(state.badges, [.watched(now)])
    }

    func testImportedWatchlistCountsAndOffersDismiss() throws {
        let title = movie(949, "tt0113277")
        let imported = CargoRemoteWatchlistItem(id: "tt0113277", title: "Heat", year: 1995, titleType: "movie", addedAt: nil)
        let state = index(imported: [imported]).state(for: try XCTUnwrap(title.ref))
        XCTAssertTrue(state.onWatchlist)
        XCTAssertTrue(state.isImported)
        XCTAssertFalse(state.savedInCargo)
        let menu = CargoTitleMenu.items(for: state)
        XCTAssertFalse(menu.map(\.action).contains(.watchlist))
        XCTAssertEqual(menu.first { $0.action == .dismiss }?.title, "Dismiss from Watchlist")
        let status = try XCTUnwrap(CargoTitleMenu.sections(for: state).first { $0.kind == .watchStatus })
        XCTAssertEqual(status.items.map(\.action), [.dismiss, .watched, .notInterested])
    }

    func testSeriesProgressAndWatchCount() throws {
        var catalog = CargoPersonalCatalog()
        let show = series(95396, "tt11280740")
        catalog.entries = [
            .init(title: show, episode: .init(season: 1, episode: 2), isWatched: true, updatedAt: now),
            .init(title: show, episode: .init(season: 2, episode: 4), isWatched: true, updatedAt: now),
            .init(title: show, episode: .init(season: 2, episode: 1), isWatched: false, updatedAt: now)
        ]
        let ref = try XCTUnwrap(show.ref).withEpisode(season: 2, episode: 4)
        let state = index(catalog).state(for: ref)
        XCTAssertEqual(state.series?.episodesWatched, 2)
        XCTAssertEqual(state.series?.upToLabel, "S2 E4")
        XCTAssertFalse(state.isWatched)
        XCTAssertEqual(state.badges, [.upTo("S2 E4")])
        XCTAssertTrue(CargoTitleVisibility.isVisible(state, in: .discover))
    }

    func testRewatchCount() throws {
        var catalog = CargoPersonalCatalog()
        let title = movie(949, nil)
        catalog.entries = [.init(title: title, episode: nil, isWatched: true, updatedAt: now)]
        catalog.viewingHistory = [
            .init(id: UUID(), title: title, episode: nil, watchedAt: now, source: .manual),
            .init(id: UUID(), title: title, episode: nil, watchedAt: now.addingTimeInterval(-9), source: .manual)
        ]
        let state = index(catalog).state(for: try XCTUnwrap(title.ref))
        XCTAssertEqual(state.watchCount, 2)
        XCTAssertEqual(state.watchedAt, now)
    }

    // MARK: Not Interested

    func testNotInterestedExcludesWatchedAndIsIdempotent() throws {
        var catalog = CargoPersonalCatalog()
        let title = movie(949, "tt0113277")
        catalog.entries = [.init(title: title, episode: nil, isWatched: true, updatedAt: now)]
        XCTAssertTrue(catalog.setNotInterested(title, true, now: now))
        XCTAssertFalse(catalog.setNotInterested(title, true, now: now.addingTimeInterval(5)), "second call changes nothing")
        XCTAssertEqual(catalog.entries.count, 1)
        XCTAssertEqual(catalog.entries.first?.notInterestedAt, now)
        XCTAssertFalse(catalog.isWatched(title))
        XCTAssertTrue(catalog.isNotInterested(title))
        XCTAssertEqual(catalog.notInterestedTitles.count, 1)
        XCTAssertTrue(catalog.setNotInterested(title, false, now: now))
        XCTAssertNil(catalog.entries.first?.isNotInterested)
        XCTAssertFalse(catalog.setNotInterested(title, false, now: now))
        var fresh = CargoPersonalCatalog()
        fresh.setNotInterested(title, true, now: now)
        fresh.setNotInterested(title, false, now: now)
        XCTAssertTrue(fresh.entries.isEmpty, "an entry with no state is dropped")
    }

    func testNotInterestedMatchesAcrossIDs() throws {
        var catalog = CargoPersonalCatalog()
        catalog.setNotInterested(movie(nil, "tt0113277"), true, now: now)
        XCTAssertTrue(catalog.isNotInterested(movie(949, "tt0113277")))
        // A TMDB-only record of the same title reconciles through the shared IMDb ID.
        XCTAssertFalse(catalog.setNotInterested(movie(949, "tt0113277"), true, now: now))
        XCTAssertEqual(catalog.entries.count, 1)
    }

    func testCatalogChangeRoundTripsAndOldCatalogDecodes() throws {
        let change = CargoPersonalCatalogChange.setNotInterested(
            title: movie(949, "tt0113277"), notInterested: true, requestID: UUID()
        )
        let data = try JSONEncoder().encode(change)
        XCTAssertEqual(try JSONDecoder().decode(CargoPersonalCatalogChange.self, from: data), change)
        let old = Data(#"{"entries":[{"title":{"mediaType":"movie","tmdbID":1,"title":"A"},"isWatched":true,"updatedAt":0}],"viewingHistory":[]}"#.utf8)
        let catalog = try JSONDecoder().decode(CargoPersonalCatalog.self, from: old)
        XCTAssertNil(catalog.entries.first?.isNotInterested)
    }

    // MARK: Visibility

    func testDiscoverHidesWatchedAndNotInterested() throws {
        let ref = try XCTUnwrap(movie(949, nil).ref)
        var state = CargoTitleState(ref: ref)
        XCTAssertTrue(CargoTitleVisibility.isVisible(state, in: .discover))
        state.isWatched = true
        XCTAssertFalse(CargoTitleVisibility.isVisible(state, in: .discover))
        XCTAssertTrue(CargoTitleVisibility.isVisible(state, in: .discover, showWatched: true))
        state.isWatched = false
        state.isNotInterested = true
        XCTAssertFalse(CargoTitleVisibility.isVisible(state, in: .discover))
        XCTAssertFalse(CargoTitleVisibility.isVisible(state, in: .discover, showWatched: true), "Show Watched keeps Not Interested hidden")
    }

    func testHideWatchedKeepsSeriesWithUnwatchedEpisodes() throws {
        var watchedMovie = CargoTitleState(ref: try XCTUnwrap(movie(949, nil).ref))
        watchedMovie.isWatched = true
        XCTAssertFalse(CargoTitleVisibility.showsWhenHidingWatched(
            watchedMovie, for: libraryItem("movie", tmdb: 949, imdb: nil)
        ) { _ in true })

        var watchedSeries = CargoTitleState(ref: try XCTUnwrap(series(95396, nil).ref))
        watchedSeries.isWatched = true
        let completeLibrary = seriesLibraryItem(episodes: [1: [1, 2]], metadataCounts: [1: 2])
        XCTAssertFalse(CargoTitleVisibility.showsWhenHidingWatched(watchedSeries, for: completeLibrary) { _ in true })
        XCTAssertTrue(CargoTitleVisibility.showsWhenHidingWatched(watchedSeries, for: completeLibrary) { $0.episode == 1 })

        watchedSeries.isWatched = false
        watchedSeries.series = .init(episodesWatched: 2)
        XCTAssertFalse(CargoTitleVisibility.showsWhenHidingWatched(watchedSeries, for: completeLibrary) { _ in true })

        let missingEpisode = seriesLibraryItem(episodes: [1: [1, 2]], metadataCounts: [1: 3])
        XCTAssertTrue(CargoTitleVisibility.showsWhenHidingWatched(watchedSeries, for: missingEpisode) { _ in true })

        watchedSeries.series = .init(episodesWatched: 1)
        var episodeChecks = 0
        XCTAssertTrue(CargoTitleVisibility.showsWhenHidingWatched(watchedSeries, for: completeLibrary) { _ in
            episodeChecks += 1
            return false
        })
        XCTAssertEqual(episodeChecks, 0, "an ordinary series does not scan episode states")
        XCTAssertTrue(CargoTitleVisibility.isVisible(watchedMovie, in: .library))
    }

    func testOtherContextsShowEverything() throws {
        let ref = try XCTUnwrap(movie(949, nil).ref)
        var state = CargoTitleState(ref: ref)
        state.isWatched = true
        state.isNotInterested = true
        for context in CargoTitleVisibility.Context.allCases where context != .discover && context != .watchlist {
            XCTAssertTrue(CargoTitleVisibility.isVisible(state, in: context), "\(context)")
        }
        // Not Interested excludes the Watchlist.
        XCTAssertFalse(CargoTitleVisibility.isVisible(state, in: .watchlist))
        state.isNotInterested = false
        XCTAssertTrue(CargoTitleVisibility.isVisible(state, in: .watchlist))
    }

    func testFilterKeepsItemsWithoutRef() throws {
        let watched = try XCTUnwrap(movie(1, nil).ref)
        let fresh = try XCTUnwrap(movie(2, nil).ref)
        let items: [CargoTitleRef?] = [watched, fresh, nil]
        let result = CargoTitleVisibility.filter(items, in: .discover, ref: { $0 }, state: { ref in
            var state = CargoTitleState(ref: ref)
            state.isWatched = ref.tmdbID == 1
            return state
        })
        XCTAssertEqual(result.count, 2)
    }

    func testDiscoverQueryShowWatchedWire() throws {
        let off = try JSONEncoder().encode(CargoDiscoverQuery())
        XCTAssertFalse(String(decoding: off, as: UTF8.self).contains("showWatched"))
        let on = try JSONEncoder().encode(CargoDiscoverQuery(showWatched: true))
        XCTAssertEqual(try JSONDecoder().decode(CargoDiscoverQuery.self, from: on).showWatched, true)
        XCTAssertFalse(try JSONDecoder().decode(CargoDiscoverQuery.self, from: off).showWatched)
    }

    // MARK: Menu

    func testMenuOrderForOwnedMovie() throws {
        var state = CargoTitleState(ref: try XCTUnwrap(movie(949, nil).ref))
        state.libraryItemIDs = ["a"]
        state.canResume = true
        XCTAssertEqual(
            CargoTitleMenu.items(for: state).map(\.title),
            ["Resume", "Open", "Add to Watchlist", "Mark Watched", "Not Interested", "Share in Theater", "Fix Match", "Trash"]
        )
    }

    func testMenuForMissingSeriesAndWatchedTitle() throws {
        var state = CargoTitleState(ref: try XCTUnwrap(series(95396, nil).ref))
        XCTAssertEqual(
            CargoTitleMenu.items(for: state).map(\.title),
            ["Search", "Open", "Add to Watchlist", "Mark Watched", "Not Interested", "Follow"]
        )
        state.isWatched = true
        state.series = CargoSeriesProgress(isFollowed: true)
        XCTAssertEqual(
            CargoTitleMenu.items(for: state).map(\.title), ["Search", "Open", "Mark Unwatched", "Unfollow"]
        )
        state.isWatched = false
        state.isNotInterested = true
        XCTAssertTrue(CargoTitleMenu.items(for: state).map(\.title).contains("Undo Not Interested"))
    }

    func testMenuHonoursSupportedSet() throws {
        var state = CargoTitleState(ref: try XCTUnwrap(movie(949, nil).ref))
        state.libraryItemIDs = ["a"]
        let actions = CargoTitleMenu.items(for: state, supported: [.open, .play, .watched]).map(\.action)
        XCTAssertEqual(actions, [.play, .open, .watched])
    }

    func testSectionsGroupTheMenu() throws {
        var state = CargoTitleState(ref: try XCTUnwrap(movie(949, nil).ref))
        state.libraryItemIDs = ["a"]
        let sections = CargoTitleMenu.sections(for: state)
        XCTAssertEqual(sections.map(\.kind), [.primary, .open, .watchStatus, .more])
        let status = try XCTUnwrap(sections.first { $0.kind == .watchStatus })
        XCTAssertEqual(status.title, "Watch Status")
        XCTAssertEqual(status.symbolName, "bookmark")
        XCTAssertEqual(status.items.map(\.action), [.watchlist, .watched, .notInterested])
        XCTAssertEqual(sections.filter(\.isSubmenu).map(\.kind), [.watchStatus])
        XCTAssertEqual(sections.last?.items.map(\.action), [.shareInTheater, .fixMatch, .trash])
        XCTAssertEqual(CargoTitleMenu.items(for: state).map(\.action), sections.flatMap(\.items).map(\.action))
    }

    func testPageActionsForLibraryMovie() throws {
        var state = CargoTitleState(ref: try XCTUnwrap(movie(949, nil).ref))
        state.libraryItemIDs = ["a"]
        let page = CargoTitleMenu.pageActions(
            for: state, supported: [.play, .watchlist, .watched, .notInterested, .keep, .findReleases, .watchTrailer, .startOver]
        )
        XCTAssertEqual(page.primary?.title, "Play")
        XCTAssertEqual(page.more.map(\.kind), [.page, .watchStatus])
        XCTAssertEqual(page.more.first?.items.map(\.title), ["Find Releases"], "the artwork plays the trailer")
        XCTAssertFalse(page.more.flatMap(\.items).map(\.action).contains(.play))
    }

    func testPageActionsForLibrarySeriesWithProgress() throws {
        var state = CargoTitleState(ref: try XCTUnwrap(series(95396, nil).ref))
        state.libraryItemIDs = ["a"]
        state.canResume = true
        let page = CargoTitleMenu.pageActions(
            for: state, supported: [.play, .watched, .follow, .findReleases, .startOver]
        )
        XCTAssertEqual(page.primary?.title, "Resume")
        XCTAssertEqual(page.more.first?.items.map(\.action), [.startOver, .findReleases])
        XCTAssertEqual(page.more.flatMap(\.items).map(\.action), [.startOver, .findReleases, .watched, .follow])
    }

    func testPageActionsForTitleNotInLibrary() throws {
        let state = CargoTitleState(ref: try XCTUnwrap(movie(949, nil).ref))
        let page = CargoTitleMenu.pageActions(
            for: state, supported: [.get, .watchlist, .watched, .findReleases, .startOver, .watchTrailer]
        )
        XCTAssertEqual(page.primary?.title, "Search")
        XCTAssertEqual(page.more.map(\.kind), [.watchStatus])
        XCTAssertFalse(page.more.flatMap(\.items).map(\.action).contains(.watchTrailer))
    }

    func testPageActionsForWatchedTitle() throws {
        var state = CargoTitleState(ref: try XCTUnwrap(movie(949, nil).ref))
        state.libraryItemIDs = ["a"]
        state.isWatched = true
        let page = CargoTitleMenu.pageActions(for: state, supported: [.play, .watchlist, .watched, .logAnotherWatch])
        XCTAssertEqual(page.primary?.title, "Play")
        XCTAssertEqual(page.more.map(\.kind), [.watchStatus])
        XCTAssertEqual(page.more.first?.items.map(\.action), [.watched, .logAnotherWatch])
    }

    func testLogAnotherWatchOnlyForWatchedMovie() throws {
        var movieState = CargoTitleState(ref: try XCTUnwrap(movie(949, nil).ref))
        XCTAssertFalse(CargoTitleMenu.items(for: movieState).map(\.action).contains(.logAnotherWatch))
        movieState.isWatched = true
        let status = try XCTUnwrap(CargoTitleMenu.sections(for: movieState).first { $0.kind == .watchStatus })
        XCTAssertEqual(status.items.map(\.action), [.watched, .logAnotherWatch])
        XCTAssertFalse(CargoTitleMenu.items(for: movieState, supported: [.watched]).map(\.action).contains(.logAnotherWatch))
        var showState = CargoTitleState(ref: try XCTUnwrap(series(95396, nil).ref))
        showState.isWatched = true
        XCTAssertFalse(CargoTitleMenu.items(for: showState).map(\.action).contains(.logAnotherWatch))
    }

    func testSectionsDropEmptyGroups() throws {
        var state = CargoTitleState(ref: try XCTUnwrap(movie(949, nil).ref))
        state.libraryItemIDs = ["a"]
        let sections = CargoTitleMenu.sections(for: state, supported: [.play, .keep])
        XCTAssertEqual(sections.map(\.kind), [.primary])
    }

    // MARK: Wire

    func testStateDecodesWithOnlyARef() throws {
        let ref = try XCTUnwrap(movie(949, nil).ref)
        let data = try JSONEncoder().encode(["ref": ref])
        let state = try JSONDecoder().decode(CargoTitleState.self, from: data)
        XCTAssertEqual(state, CargoTitleState(ref: ref))
    }

    func testStageIsCodable() throws {
        let stage = CargoTitleStage.downloading(progress: 0.4)
        let data = try JSONEncoder().encode(stage)
        XCTAssertEqual(try JSONDecoder().decode(CargoTitleStage.self, from: data), stage)
    }

    func testCompletedTransferWithCompletedJobIsNotStuckCopyingAfterTrash() {
        let transferTime = Date(timeIntervalSince1970: 1_766_469_638)
        let jobTime = Date(timeIntervalSince1970: 1_766_469_664)
        let transfer = CargoRemoteTransfer(
            id: 110139626,
            name: "Stick.S02E09.1080p.HEVC.x265-MeGusta.mkv",
            displayName: "Stick · S02E09",
            status: .completed,
            statusLabel: "Completed",
            progress: 1,
            sizeBytes: 706_347_239,
            updatedAt: transferTime
        )
        let job = CargoRemoteSyncJob(
            id: UUID(),
            remoteFileID: 1630843869,
            name: "Stick.S02E09.1080p.HEVC.x265-MeGusta.mkv",
            displayName: "Stick · S02E09",
            status: .completed,
            statusLabel: "Completed",
            progress: 1,
            hasError: false,
            updatedAt: jobTime
        )
        let stage = CargoRemoteSnapshot.stage(
            title: "Stick", year: 2025, imdbID: "tt31710249", mediaType: .tv,
            library: [], syncJobs: [job], transfers: [transfer], watchlist: []
        )
        XCTAssertEqual(stage, CargoTitleStage.none)
    }

    func testCompletedTransferNewerThanOldCompletedJobShowsCopying() {
        let oldJobTime = Date(timeIntervalSince1970: 1_765_864_846)
        let newTransferTime = Date(timeIntervalSince1970: 1_766_469_638)
        let oldJob = CargoRemoteSyncJob(
            id: UUID(),
            remoteFileID: 1629374880,
            name: "Stick.S02E08.1080p.HEVC.x265-MeGusta.mkv",
            displayName: "Stick · S02E08",
            status: .completed,
            statusLabel: "Completed",
            progress: 1,
            hasError: false,
            updatedAt: oldJobTime
        )
        let newTransfer = CargoRemoteTransfer(
            id: 110139626,
            name: "Stick.S02E09.1080p.HEVC.x265-MeGusta.mkv",
            displayName: "Stick · S02E09",
            status: .completed,
            statusLabel: "Completed",
            progress: 1,
            sizeBytes: 706_347_239,
            updatedAt: newTransferTime
        )
        let stage = CargoRemoteSnapshot.stage(
            title: "Stick", year: 2025, imdbID: "tt31710249", mediaType: .tv,
            library: [], syncJobs: [oldJob], transfers: [newTransfer], watchlist: []
        )
        XCTAssertEqual(stage, CargoTitleStage.copying(progress: nil))
    }

    // MARK: Library trash and the Watchlist

    private func trashIndex(
        catalog: CargoPersonalCatalog = .init(), savedAt: Date? = nil, importedAt: Date? = nil,
        library: [CargoRemoteLibraryItem] = [], pending: [CargoLibraryTrashRequest] = []
    ) -> CargoTitleStateIndex {
        let title = movie(949, "tt0113277")
        return CargoTitleStateIndex(
            personalCatalog: catalog,
            saved: savedAt.map { [CargoIMDbLiteBookmark(title: hit(title), savedAt: $0)] } ?? [],
            importedWatchlist: importedAt.map { date in
                [CargoRemoteWatchlistItem(id: "tt0113277", title: "Heat", year: 1995, titleType: "movie", addedAt: date, metadata: nil)]
            } ?? [],
            library: library, pendingLibraryTrash: pending
        )
    }

    private func request(_ itemID: String, status: CargoLibraryTrashRequest.Status = .waitingForShares) -> CargoLibraryTrashRequest {
        CargoLibraryTrashRequest(id: UUID(), libraryItemID: itemID, title: "Heat", requestedAt: now, status: status)
    }

    private func watchlistVisible(_ index: CargoTitleStateIndex) -> Bool {
        CargoTitleVisibility.isVisible(index.state(for: movie(949, "tt0113277").ref!), in: .watchlist)
    }

    func testPendingTrashHidesTitleFromWatchlistInEveryStatus() {
        let item = libraryItem("heat", tmdb: 949, imdb: "tt0113277")
        let statuses: [CargoLibraryTrashRequest.Status] = [.waitingForShares, .libraryUnavailable, .targetChanged, .failed]
        for status in statuses {
            let index = trashIndex(savedAt: now, library: [item], pending: [request("heat", status: status)])
            XCTAssertFalse(watchlistVisible(index), "\(status)")
            XCTAssertTrue(index.state(for: movie(949, "tt0113277").ref!).isTrashPending)
        }
    }

    func testPendingTrashDoesNotHideOtherContexts() {
        let item = libraryItem("heat", tmdb: 949, imdb: "tt0113277")
        let statuses: [CargoLibraryTrashRequest.Status] = [.waitingForShares, .libraryUnavailable, .targetChanged, .failed]
        for status in statuses {
            let state = trashIndex(savedAt: now, library: [item], pending: [request("heat", status: status)])
                .state(for: movie(949, "tt0113277").ref!)
            XCTAssertFalse(CargoTitleVisibility.isVisible(state, in: .library), "\(status)")
            XCTAssertTrue(CargoTitleVisibility.isVisible(state, in: .discover), "\(status)")
            XCTAssertTrue(CargoTitleVisibility.isVisible(state, in: .search), "\(status)")
            XCTAssertTrue(CargoTitleVisibility.isVisible(state, in: .history), "\(status)")
        }
    }

    func testPendingTrashHidesLibraryItemsFromVisibleLibraryContinueWatchingAndTopShelf() {
        let poster = "https://image.tmdb.org/t/p/w500/poster.jpg"
        let heldMovie = CargoRemoteLibraryItem(
            id: "movie:Heat", kind: .movie, title: "Heat", year: 1995, relativePath: "Movies/Heat.mkv",
            sizeBytes: 1, addedAt: now, seasonCount: 0, episodeCount: 0, episodes: [:],
            metadata: CargoRemoteTitleMetadata(
                tmdbID: 949, imdbID: "tt0113277", mediaType: "movie", posterURL: poster,
                overview: nil, rating: nil, externalURL: "", episodeCounts: [:]
            )
        )
        let keptVideo = CargoRemoteLibraryItem(
            id: "video:Clip", kind: .video, title: "Clip", year: nil, relativePath: "Practice/Clip.mp4",
            sizeBytes: 1, addedAt: now, seasonCount: 0, episodeCount: 0, episodes: [:]
        )
        let pending = [request("movie:Heat"), request("video:Clip", status: .libraryUnavailable)]
        XCTAssertFalse(CargoTitleVisibility.isVisibleInLibrary(itemID: "movie:Heat", pendingLibraryTrash: pending))
        XCTAssertFalse(CargoTitleVisibility.isVisibleInLibrary(itemID: "video:Clip", pendingLibraryTrash: pending))
        XCTAssertTrue(CargoTitleVisibility.isVisibleInLibrary(itemID: "movie:Heat", pendingLibraryTrash: []))

        let activeMovie = CargoRemoteLibraryItem(
            id: "movie:Alien", kind: .movie, title: "Alien", year: 1979, relativePath: "Movies/Alien.mkv",
            sizeBytes: 1, addedAt: now, seasonCount: 0, episodeCount: 0, episodes: [:],
            metadata: CargoRemoteTitleMetadata(
                tmdbID: 348, imdbID: "tt0078748", mediaType: "movie", posterURL: poster,
                overview: nil, rating: nil, externalURL: "", episodeCounts: [:]
            )
        )
        let snapshot = CargoRemoteSnapshot(
            generatedAt: now, lastUpdated: now,
            putIO: CargoRemoteConnection(connected: true, status: "OK"),
            chill: CargoRemoteConnection(connected: true, status: "OK"),
            appleTV: nil, disk: nil, remoteFolderID: 0, remoteFolderName: "Root", canGoBackRemoteFolder: false,
            transfers: [], files: [], mediaFiles: [], syncJobs: [],
            library: [heldMovie, keptVideo, activeMovie],
            watchlist: [], pendingLibraryTrash: [request("movie:Heat")],
            history: [],
            chillSearch: CargoRemoteSearchState(query: "", status: "", results: []),
            watchlistStatus: "", watchlistURL: nil,
            playbackProgress: [
                CargoRemotePlaybackProgress(
                    libraryItemID: "movie:Heat", season: nil, episode: nil,
                    positionSeconds: 120, durationSeconds: 600, updatedAt: now
                ),
                CargoRemotePlaybackProgress(
                    libraryItemID: "movie:Alien", season: nil, episode: nil,
                    positionSeconds: 90, durationSeconds: 600, updatedAt: now
                )
            ]
        )

        XCTAssertEqual(snapshot.library.map(\.id), ["movie:Heat", "video:Clip", "movie:Alien"])
        XCTAssertEqual(snapshot.visibleLibrary.map(\.id), ["video:Clip", "movie:Alien"])
        XCTAssertEqual(snapshot.continueWatching.map(\.libraryItem.id), ["movie:Alien"])

        let cache = CargoTopShelfCache(snapshot: snapshot, now: now)
        XCTAssertEqual(cache.items.map(\.libraryItemID), ["movie:Alien"])
    }

    func testCancelledTrashShowsTitleAgain() {
        let item = libraryItem("heat", tmdb: 949, imdb: "tt0113277")
        XCTAssertTrue(watchlistVisible(trashIndex(savedAt: now, library: [item], pending: [])))
    }

    func testCompletedTrashHidesSavedAndImportedTitle() {
        var catalog = CargoPersonalCatalog()
        catalog.setTrashed(movie(949, "tt0113277"), at: now.addingTimeInterval(100))
        XCTAssertFalse(watchlistVisible(trashIndex(catalog: catalog, savedAt: now)))
        XCTAssertFalse(watchlistVisible(trashIndex(catalog: catalog, importedAt: now)))
        XCTAssertFalse(trashIndex(catalog: catalog, importedAt: now).state(for: movie(949, "tt0113277").ref!).onWatchlist)
    }

    func testSavingAfterTrashShowsTitleAgain() {
        var catalog = CargoPersonalCatalog()
        catalog.setTrashed(movie(949, "tt0113277"), at: now)
        XCTAssertTrue(watchlistVisible(trashIndex(catalog: catalog, savedAt: now.addingTimeInterval(60))))
        XCTAssertTrue(watchlistVisible(trashIndex(catalog: catalog, importedAt: now.addingTimeInterval(60))))
        XCTAssertTrue(catalog.clearTrashed(movie(949, "tt0113277")))
        XCTAssertTrue(catalog.entries.isEmpty)
        XCTAssertFalse(catalog.clearTrashed(movie(949, "tt0113277")))
    }

    func testTrashKeepsWatchedAndNotInterested() {
        var catalog = CargoPersonalCatalog()
        let title = movie(949, "tt0113277")
        catalog.entries = [CargoPersonalMediaEntry(title: title, episode: nil, isWatched: true, updatedAt: now)]
        catalog.setTrashed(title, at: now)
        XCTAssertTrue(catalog.isWatched(title))
        XCTAssertEqual(catalog.trashedAt(title), now)
        XCTAssertEqual(catalog.entries.count, 1)
        catalog.clearTrashed(title)
        XCTAssertTrue(catalog.isWatched(title))
        XCTAssertNil(catalog.trashedAt(title))
    }

    func testOldEntryAndStateDecodeWithoutTrashFields() throws {
        let entry = CargoPersonalMediaEntry(title: movie(949, "tt0113277"), episode: nil, isWatched: true, updatedAt: now)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])
        object.removeValue(forKey: "trashedAt")
        let decoded = try JSONDecoder().decode(CargoPersonalMediaEntry.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(decoded.trashedAt)
        let state = CargoTitleState(ref: movie(949, "tt0113277").ref!)
        var stateObject = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        stateObject.removeValue(forKey: "isTrashPending")
        stateObject.removeValue(forKey: "trashedAt")
        let decodedState = try JSONDecoder().decode(CargoTitleState.self, from: JSONSerialization.data(withJSONObject: stateObject))
        XCTAssertFalse(decodedState.isHiddenFromWatchlist)
    }

    // MARK: Ended and returning series

    private func endedSeriesIndex(status: String?, watched: [(Int, Int)], counts: [Int: Int] = [1: 2]) -> CargoTitleStateIndex {
        let show = series(95396, "tt11280740")
        var catalog = CargoPersonalCatalog()
        catalog.entries = watched.map { .init(title: show, episode: .init(season: $0.0, episode: $0.1), isWatched: true, updatedAt: now) }
        let item = CargoRemoteLibraryItem(
            id: "series", kind: .show, title: "Severance", year: 2022, relativePath: "series", sizeBytes: 1,
            addedAt: now, seasonCount: 1, episodeCount: 2, episodes: [1: [1, 2]],
            metadata: CargoRemoteTitleMetadata(
                tmdbID: 95396, imdbID: "tt11280740", mediaType: "tv", posterURL: nil, overview: nil,
                rating: nil, externalURL: "", episodeCounts: counts, showStatus: status
            )
        )
        return index(catalog, library: [item])
    }

    func testSeriesStatusReadsTMDBStatus() {
        XCTAssertEqual(CargoSeriesStatus(tmdbStatus: "Ended"), .ended)
        XCTAssertEqual(CargoSeriesStatus(tmdbStatus: "Canceled"), .ended)
        XCTAssertEqual(CargoSeriesStatus(tmdbStatus: "Returning Series"), .returning)
        XCTAssertEqual(CargoSeriesStatus(tmdbStatus: "In Production"), .returning)
        XCTAssertNil(CargoSeriesStatus(tmdbStatus: nil))
        XCTAssertNil(CargoSeriesStatus(tmdbStatus: " "))
    }

    func testEndedSeriesWatchedToTheEndLeavesDiscover() throws {
        let ref = try XCTUnwrap(series(95396, "tt11280740").ref)
        let done = endedSeriesIndex(status: "Ended", watched: [(1, 1), (1, 2)]).state(for: ref)
        XCTAssertEqual(done.series?.status, .ended)
        XCTAssertEqual(done.series?.isWatchedToEnd, true)
        XCTAssertFalse(done.isWatched, "the whole series is not marked watched")
        XCTAssertFalse(CargoTitleVisibility.isVisible(done, in: .discover))
        XCTAssertTrue(CargoTitleVisibility.isVisible(done, in: .discover, showWatched: true))
        XCTAssertTrue(CargoTitleVisibility.isVisible(done, in: .search))

        let halfway = endedSeriesIndex(status: "Ended", watched: [(1, 1)]).state(for: ref)
        XCTAssertEqual(halfway.series?.isWatchedToEnd, false)
        XCTAssertTrue(CargoTitleVisibility.isVisible(halfway, in: .discover))

        let returning = endedSeriesIndex(status: "Returning Series", watched: [(1, 1), (1, 2)]).state(for: ref)
        XCTAssertEqual(returning.series?.status, .returning)
        XCTAssertEqual(returning.series?.isWatchedToEnd, false)
        XCTAssertTrue(CargoTitleVisibility.isVisible(returning, in: .discover))

        let unknown = endedSeriesIndex(status: nil, watched: [(1, 1), (1, 2)]).state(for: ref)
        XCTAssertNil(unknown.series?.status)
        XCTAssertTrue(CargoTitleVisibility.isVisible(unknown, in: .discover))

        let noCounts = endedSeriesIndex(status: "Ended", watched: [(1, 1), (1, 2)], counts: [:]).state(for: ref)
        XCTAssertEqual(noCounts.series?.isWatchedToEnd, false, "no episode list means Cargo cannot know")
    }

    func testSeriesStatusFromMetadataTheCallerPasses() throws {
        let show = series(95396, "tt11280740")
        var catalog = CargoPersonalCatalog()
        catalog.entries = [.init(title: show, episode: .init(season: 1, episode: 1), isWatched: true, updatedAt: now)]
        let metadata = CargoRemoteTitleMetadata(
            tmdbID: 95396, mediaType: "tv", posterURL: nil, overview: nil, rating: nil, externalURL: "",
            episodeCounts: [1: 1], showStatus: "Ended"
        )
        let index = CargoTitleStateIndex(personalCatalog: catalog, seriesMetadata: [metadata])
        let state = index.state(for: try XCTUnwrap(show.ref))
        XCTAssertEqual(state.series?.isWatchedToEnd, true)
    }

    func testSeriesProgressWireKeepsOldShape() throws {
        let old = Data(#"{"episodesWatched":2,"isFollowed":true}"#.utf8)
        let decoded = try JSONDecoder().decode(CargoSeriesProgress.self, from: old)
        XCTAssertEqual(decoded, CargoSeriesProgress(episodesWatched: 2, isFollowed: true))
        let future = Data(#"{"episodesWatched":1,"isFollowed":false,"status":"paused","isWatchedToEnd":false}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(CargoSeriesProgress.self, from: future).status, "an unknown status decodes as nil")
        let ended = CargoSeriesProgress(episodesWatched: 3, status: .ended, isWatchedToEnd: true)
        XCTAssertEqual(try JSONDecoder().decode(CargoSeriesProgress.self, from: JSONEncoder().encode(ended)), ended)
        let metadata = try JSONDecoder().decode(
            CargoRemoteTitleMetadata.self,
            from: Data(#"{"tmdbID":1,"mediaType":"tv","externalURL":"","episodeCounts":{}}"#.utf8)
        )
        XCTAssertNil(metadata.showStatus)
    }

    // MARK: Page row

    func testPageRowForLibraryTitle() throws {
        var state = CargoTitleState(ref: try XCTUnwrap(series(95396, nil).ref))
        state.libraryItemIDs = ["a"]
        let supported: Set<CargoTitleAction> = [.play, .watchlist, .watched, .notInterested, .follow]
        let next = CargoNextUp(episode: CargoEpisodeKey(season: 2, episode: 4), progress: nil, date: nil)
        let row = CargoTitleMenu.pageRow(for: state, supported: supported, playTitle: next.playTitle(isSeries: true))
        XCTAssertEqual(row.primary?.title, "Play S2 E4")
        XCTAssertEqual(row.primary?.action, .play)
        XCTAssertFalse(row.isWorking)
        let status = try XCTUnwrap(row.watchStatus)
        XCTAssertEqual(status.title, "Watch Status")
        XCTAssertEqual(status.symbolName, "bookmark")
        XCTAssertEqual(status.items.map(\.action), [.watched, .notInterested], "a title in the Library gets no Add to Watchlist")
        XCTAssertFalse(row.more.contains { $0.kind == .watchStatus }, "watch actions leave the More menu")
        XCTAssertEqual(row.more.flatMap(\.items).map(\.action), [.follow])

        state.savedInCargo = true
        state.onWatchlist = true
        let saved = CargoTitleMenu.pageRow(for: state, supported: supported)
        XCTAssertEqual(saved.watchStatus?.symbolName, "bookmark.fill")
        XCTAssertEqual(saved.watchStatus?.items.first?.title, "Remove from Watchlist")
    }

    func testPageRowForTitleNotInLibrary() throws {
        var state = CargoTitleState(ref: try XCTUnwrap(movie(949, nil).ref))
        let supported: Set<CargoTitleAction> = [.get, .play, .watchlist, .watched, .notInterested]
        let row = CargoTitleMenu.pageRow(for: state, supported: supported)
        XCTAssertEqual(row.primary?.action, .get)
        XCTAssertEqual(row.watchStatus?.items.map(\.title), ["Add to Watchlist", "Mark Watched", "Not Interested"])
        XCTAssertEqual(row.watchStatus?.symbolName, "bookmark")
        XCTAssertTrue(row.more.isEmpty)

        state.savedInCargo = true
        state.onWatchlist = true
        let saved = CargoTitleMenu.pageRow(for: state, supported: supported)
        XCTAssertEqual(saved.watchStatus?.symbolName, "bookmark.fill")
        XCTAssertEqual(saved.watchStatus?.items.first?.title, "Remove from Watchlist")

        state.stage = .downloading(progress: 0.4)
        let working = CargoTitleMenu.pageRow(for: state, supported: supported)
        XCTAssertEqual(working.primary?.title, "Transferring 40%")
        XCTAssertTrue(working.isWorking)

        state.stage = .ready(libraryItemID: "a")
        let ready = CargoTitleMenu.pageRow(for: state, supported: supported)
        XCTAssertEqual(ready.primary?.action, .play)
        XCTAssertFalse(ready.isWorking)
        XCTAssertEqual(ready.watchStatus?.items.first?.title, "Remove from Watchlist", "a saved title keeps Remove")

        state.stage = .failed(message: nil)
        XCTAssertEqual(CargoTitleMenu.pageRow(for: state, supported: supported).primary?.title, "Search")

        var imported = CargoTitleState(ref: try XCTUnwrap(movie(949, nil).ref))
        imported.onWatchlist = true
        let importedRow = CargoTitleMenu.pageRow(for: imported, supported: supported)
        XCTAssertFalse(importedRow.watchStatus?.items.map(\.action).contains(.watchlist) ?? true, "Cargo cannot remove an imported title")
        XCTAssertEqual(importedRow.watchStatus?.symbolName, "bookmark.fill")
    }

    func testWatchStatusSymbolFillsForAnyWatchState() throws {
        var state = CargoTitleState(ref: try XCTUnwrap(movie(949, nil).ref))
        XCTAssertEqual(CargoTitleMenu.watchStatusSymbol(for: state), "bookmark")
        state.isWatched = true
        XCTAssertEqual(CargoTitleMenu.watchStatusSymbol(for: state), "bookmark.fill")
        state.isWatched = false
        state.isNotInterested = true
        XCTAssertEqual(CargoTitleMenu.watchStatusSymbol(for: state), "bookmark.fill")
        let row = CargoTitleMenu.pageRow(for: state, supported: [.get, .watched, .notInterested])
        XCTAssertEqual(row.watchStatus?.items.map(\.title), ["Mark Watched", "Undo Not Interested"])
    }

    func testPlayTitleNamesTheEpisode() {
        let progress = CargoRemotePlaybackProgress(libraryItemID: "a", season: 1, episode: 3, positionSeconds: 60, durationSeconds: 600, updatedAt: now)
        XCTAssertEqual(CargoNextUp(episode: nil, progress: nil, date: nil).playTitle(isSeries: false), "Play")
        XCTAssertEqual(CargoNextUp(episode: .init(season: 1, episode: 3), progress: progress, date: nil).playTitle(isSeries: true), "Resume S1 E3")
        XCTAssertEqual(CargoNextUp(episode: .init(season: 1, episode: 1), progress: nil, date: nil).playTitle(isSeries: true), "Play S1 E1")
        XCTAssertEqual(CargoNextUp(episode: .init(season: 1, episode: 3), progress: progress, date: nil).playTitle(isSeries: false), "Resume")
    }

    // MARK: Imported Watchlist intake and Dismiss

    private func importedRow(addedAt: Date?, tmdb: Int? = nil) -> CargoRemoteWatchlistItem {
        CargoRemoteWatchlistItem(
            id: "tt0113277", title: "Heat", year: 1995, titleType: "movie", addedAt: addedAt,
            metadata: tmdb.map {
                CargoRemoteTitleMetadata(
                    tmdbID: $0, imdbID: "tt0113277", mediaType: "movie", posterURL: nil, overview: nil, rating: nil,
                    externalURL: "", episodeCounts: [:]
                )
            }
        )
    }

    private func dismissed(at date: Date, title: CargoPersonalTitle? = nil) -> CargoPersonalCatalog {
        var catalog = CargoPersonalCatalog()
        XCTAssertTrue(catalog.setDismissed(title ?? movie(nil, "tt0113277"), at: date))
        return catalog
    }

    func testDismissHidesImportedRowAndKeepsTheSourceRow() throws {
        let rows = [importedRow(addedAt: now)]
        let state = index(dismissed(at: now.addingTimeInterval(60)), imported: rows).state(for: try XCTUnwrap(movie(949, "tt0113277").ref))
        XCTAssertFalse(state.onWatchlist)
        XCTAssertFalse(state.isImported)
        XCTAssertTrue(state.isDismissed)
        XCTAssertTrue(state.isNoteworthy)
        XCTAssertFalse(CargoTitleVisibility.isVisible(state, in: .watchlist))
        XCTAssertFalse(state.badges.contains(.onWatchlist))
        // The source row stays in the imported list. Cargo only hides it.
        XCTAssertEqual(rows.count, 1)
        // Dismiss leaves Discover, Search and the Library alone.
        XCTAssertTrue(CargoTitleVisibility.isVisible(state, in: .discover))
        XCTAssertTrue(CargoTitleVisibility.isVisible(state, in: .search))
        XCTAssertTrue(CargoTitleVisibility.isVisible(state, in: .library))
        // A dismissed title can go on the Watchlist again as a Cargo save.
        XCTAssertEqual(CargoTitleMenu.items(for: state).first?.title, "Search")
        XCTAssertTrue(CargoTitleMenu.items(for: state).map(\.title).contains("Add to Watchlist"))
    }

    func testDismissalLastsAcrossRefreshesWhileIMDbHoldsTheRow() throws {
        let catalog = dismissed(at: now)
        let ref = try XCTUnwrap(movie(949, "tt0113277").ref)
        // A refresh brings the same row with the same IMDb date, or with no date.
        XCTAssertTrue(index(catalog, imported: [importedRow(addedAt: now.addingTimeInterval(-60))]).state(for: ref).isDismissed)
        XCTAssertTrue(index(catalog, imported: [importedRow(addedAt: nil)]).state(for: ref).isDismissed)
        XCTAssertTrue(index(catalog, imported: [importedRow(addedAt: now)]).state(for: ref).isDismissed)
        // The dismissal survives a restart: the catalog decodes with it.
        let data = try JSONEncoder().encode(catalog)
        let decoded = try JSONDecoder().decode(CargoPersonalCatalog.self, from: data)
        XCTAssertTrue(index(decoded, imported: [importedRow(addedAt: nil)]).state(for: ref).isDismissed)
    }

    func testIMDbAddAfterDismissalImportsTheTitleAgain() throws {
        let state = index(dismissed(at: now), imported: [importedRow(addedAt: now.addingTimeInterval(60))])
            .state(for: try XCTUnwrap(movie(949, "tt0113277").ref))
        XCTAssertTrue(state.isImported)
        XCTAssertFalse(state.isDismissed)
        XCTAssertTrue(state.onWatchlist)
    }

    func testNewIMDbAdditionsStillImportNextToADismissedRow() throws {
        let other = CargoRemoteWatchlistItem(id: "tt0133093", title: "The Matrix", year: 1999, titleType: "movie", addedAt: now)
        let state = index(dismissed(at: now), imported: [importedRow(addedAt: nil), other]).state(for: try XCTUnwrap(movie(nil, "tt0133093", "The Matrix").ref))
        XCTAssertTrue(state.isImported)
        XCTAssertTrue(state.onWatchlist)
    }

    func testDismissalReconcilesTitleIdentity() throws {
        // Dismissed from a surface that knew only the TMDB ID. The imported row has only the IMDb ID.
        let catalog = dismissed(at: now, title: movie(949, nil))
        let item = libraryItem("heat", tmdb: 949, imdb: "tt0113277")
        let state = index(catalog, imported: [importedRow(addedAt: nil)], library: [item])
            .state(for: try XCTUnwrap(movie(nil, "tt0113277").ref))
        XCTAssertTrue(state.isDismissed)
        XCTAssertFalse(state.onWatchlist)
        // The Library item stays.
        XCTAssertEqual(state.libraryItemIDs, ["heat"])
    }

    func testCargoSaveKeepsADismissedTitleOnTheWatchlist() throws {
        let title = movie(949, "tt0113277")
        let state = index(dismissed(at: now), saved: [hit(title)], imported: [importedRow(addedAt: nil)])
            .state(for: try XCTUnwrap(title.ref))
        XCTAssertTrue(state.onWatchlist)
        XCTAssertTrue(CargoTitleVisibility.isVisible(state, in: .watchlist))
        XCTAssertFalse(CargoTitleMenu.items(for: state).map(\.action).contains(.dismiss))
    }

    func testNotInterestedTakesAnImportedRowOffTheWatchlist() throws {
        let title = movie(949, "tt0113277")
        let ref = try XCTUnwrap(title.ref)
        var catalog = CargoPersonalCatalog()
        catalog.setNotInterested(title, true, now: now)
        let state = index(catalog, imported: [importedRow(addedAt: now)]).state(for: ref)
        XCTAssertTrue(state.isImported)
        XCTAssertFalse(state.onWatchlist)
        XCTAssertFalse(CargoTitleVisibility.isVisible(state, in: .watchlist))
        XCTAssertFalse(CargoTitleMenu.items(for: state).map(\.action).contains(.dismiss))
        // Undo Not Interested brings the imported row back. No dismissal was stored.
        catalog.setNotInterested(title, false, now: now)
        let back = index(catalog, imported: [importedRow(addedAt: now)]).state(for: ref)
        XCTAssertTrue(back.onWatchlist)
        XCTAssertNil(catalog.dismissedAt(title))
    }

    func testNoteSavedClearsWatchedNotInterestedTrashAndDismissal() {
        let title = movie(949, "tt0113277")
        var catalog = CargoPersonalCatalog()
        catalog.setNotInterested(title, true, now: now)
        catalog.setTrashed(title, at: now)
        catalog.setDismissed(title, at: now)
        catalog.noteSaved(title, now: now.addingTimeInterval(10))
        XCTAssertFalse(catalog.isNotInterested(title))
        XCTAssertNil(catalog.trashedAt(title))
        XCTAssertNil(catalog.dismissedAt(title))
        XCTAssertTrue(catalog.entries.isEmpty, "an entry with no record left goes")

        var watched = CargoPersonalCatalog()
        watched.entries = [CargoPersonalMediaEntry(title: title, episode: nil, isWatched: true, updatedAt: now)]
        watched.noteSaved(title, now: now)
        XCTAssertFalse(watched.isWatched(title))
    }

    func testDismissKeepsWatchedNotInterestedAndTrash() {
        let title = movie(949, "tt0113277")
        var catalog = CargoPersonalCatalog()
        catalog.entries = [CargoPersonalMediaEntry(title: title, episode: nil, isWatched: true, updatedAt: now)]
        catalog.setTrashed(title, at: now)
        catalog.setDismissed(title, at: now.addingTimeInterval(10))
        XCTAssertTrue(catalog.isWatched(title))
        XCTAssertEqual(catalog.trashedAt(title), now)
        XCTAssertEqual(catalog.dismissedAt(title), now.addingTimeInterval(10))
        catalog.setNotInterested(title, true, now: now)
        catalog.setTrashed(title, at: now.addingTimeInterval(20))
        XCTAssertEqual(catalog.dismissedAt(title), now.addingTimeInterval(10))
        XCTAssertTrue(catalog.isNotInterested(title))
        XCTAssertEqual(catalog.entries.count, 1)
        XCTAssertFalse(catalog.setDismissed(title, at: now.addingTimeInterval(10)))
        XCTAssertTrue(catalog.setDismissed(title, at: nil))
        XCTAssertNil(catalog.dismissedAt(title))
        XCTAssertTrue(catalog.isNotInterested(title))
    }

    func testClearingTheOnlyDismissalDropsTheEntry() {
        var catalog = dismissed(at: now)
        XCTAssertEqual(catalog.entries.count, 1)
        XCTAssertTrue(catalog.setDismissed(movie(nil, "tt0113277"), at: nil))
        XCTAssertTrue(catalog.entries.isEmpty)
        XCTAssertFalse(catalog.setDismissed(movie(nil, "tt0113277"), at: nil))
    }

    func testOldEntryAndStateDecodeWithoutDismissFields() throws {
        let entry = CargoPersonalMediaEntry(title: movie(949, "tt0113277"), episode: nil, isWatched: true, updatedAt: now)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])
        XCTAssertNil(object["dismissedAt"])
        let decoded = try JSONDecoder().decode(CargoPersonalMediaEntry.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(decoded.dismissedAt)
        let state = CargoTitleState(ref: movie(949, "tt0113277").ref!, onWatchlist: true)
        var stateObject = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        stateObject.removeValue(forKey: "isImported")
        stateObject.removeValue(forKey: "isDismissed")
        let decodedState = try JSONDecoder().decode(CargoTitleState.self, from: JSONSerialization.data(withJSONObject: stateObject))
        XCTAssertFalse(decodedState.isDismissed)
        XCTAssertFalse(decodedState.isImported)
        XCTAssertFalse(decodedState.isHiddenFromWatchlist)
    }

    // MARK: Viewing history outlives the media

    func testHistoryReconnectsToAFileAddedAgainUnderAnotherName() throws {
        let watch = CargoViewingEvent(id: UUID(), title: movie(949, "tt0113277"), episode: nil, watchedAt: now, source: .playback)
        XCTAssertFalse(watch.isAvailable(in: [], libraryAvailable: true), "the file left the SSD")
        // The same movie comes back under another file name, with only its TMDB ID.
        let again = libraryItem("Movies/Heat Directors Cut (1995)/heat.dc.mkv", tmdb: 949, imdb: nil)
        XCTAssertTrue(watch.isAvailable(in: [again], libraryAvailable: true))
        XCTAssertFalse(watch.isAvailable(in: [again], libraryAvailable: false), "the SSD is not connected")

        let show = series(95396, "tt11280740")
        let episode = CargoPersonalEpisode(season: 1, episode: 2, name: "Half Loop")
        let episodeWatch = CargoViewingEvent(id: UUID(), title: show, episode: episode, watchedAt: now, source: .manual)
        let library = seriesLibraryItem(episodes: [1: [2]], metadataCounts: [:])
        XCTAssertTrue(episodeWatch.isAvailable(in: [library], libraryAvailable: nil))
        XCTAssertFalse(episodeWatch.isAvailable(in: [seriesLibraryItem(episodes: [1: [3]], metadataCounts: [:])], libraryAvailable: nil))
        XCTAssertEqual(episodeWatch.episode?.label, "S1 E2 · Half Loop", "the label stays without metadata")
    }

    func testCorrectingOneWatchKeepsTheRewatch() {
        let title = movie(949, "tt0113277")
        let first = CargoViewingEvent(id: UUID(), title: title, episode: nil, watchedAt: now, source: .playback)
        let rewatch = CargoViewingEvent(id: UUID(), title: title, episode: nil, watchedAt: now.addingTimeInterval(3600), source: .manual)
        var catalog = CargoPersonalCatalog(
            entries: [CargoPersonalMediaEntry(title: title, episode: nil, isWatched: true, updatedAt: now)],
            viewingHistory: [rewatch, first]
        )
        let corrected = now.addingTimeInterval(-86_400 * 30)
        XCTAssertTrue(catalog.setViewingEventDate(id: first.id, watchedAt: corrected))
        XCTAssertEqual(catalog.viewingHistory.count, 2)
        XCTAssertEqual(catalog.viewingHistory.first { $0.id == first.id }?.watchedAt, corrected)
        XCTAssertEqual(catalog.viewingHistory.first { $0.id == first.id }?.source, .playback)
        XCTAssertEqual(catalog.viewingHistory.first { $0.id == rewatch.id }, rewatch)
        XCTAssertTrue(catalog.isWatched(title))
        XCTAssertFalse(catalog.setViewingEventDate(id: first.id, watchedAt: corrected), "the same date changes nothing")
        XCTAssertFalse(catalog.setViewingEventDate(id: UUID(), watchedAt: corrected))
        let state = CargoTitleStateIndex(personalCatalog: catalog).state(for: title.ref!)
        XCTAssertEqual(state.watchCount, 2)
        XCTAssertEqual(state.watchedAt, rewatch.watchedAt)
    }

    func testWatchDateRange() {
        XCTAssertTrue(CargoViewingEvent.isValidDate(now, now: now))
        XCTAssertTrue(CargoViewingEvent.isValidDate(CargoViewingEvent.earliestDate, now: now))
        XCTAssertFalse(CargoViewingEvent.isValidDate(CargoViewingEvent.earliestDate.addingTimeInterval(-1), now: now))
        XCTAssertFalse(CargoViewingEvent.isValidDate(now.addingTimeInterval(86_400 * 2), now: now))
    }

    func testOldStateWithHistoryDecodes() throws {
        let json = """
        {"entries":[{"title":{"mediaType":"movie","tmdbID":949,"imdbID":"tt0113277","title":"Heat","year":1995},\
        "isWatched":true,"updatedAt":"2025-01-02T20:00:00Z"},\
        {"title":{"mediaType":"tv","imdbID":"tt11280740","title":"Severance","year":2022},\
        "episode":{"season":1,"episode":2},"isWatched":true,"updatedAt":"2025-01-03T20:00:00Z"}],\
        "viewingHistory":[{"id":"11111111-1111-1111-1111-111111111111",\
        "title":{"mediaType":"movie","tmdbID":949,"imdbID":"tt0113277","title":"Heat","year":1995},\
        "watchedAt":"2025-01-02T20:00:00Z","source":"playback"},\
        {"id":"22222222-2222-2222-2222-222222222222",\
        "title":{"mediaType":"tv","imdbID":"tt11280740","title":"Severance","year":2022},\
        "episode":{"season":1,"episode":2},"watchedAt":"2025-01-03T20:00:00Z","source":"manual"}],\
        "titleAudiences":{},"people":[]}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let catalog = try decoder.decode(CargoPersonalCatalog.self, from: Data(json.utf8))
        XCTAssertEqual(catalog.viewingHistory.count, 2)
        XCTAssertEqual(catalog.viewingHistory.last?.episode?.label, "S1 E2")
        XCTAssertEqual(catalog.viewingHistory.first?.source, .playback)
        XCTAssertTrue(catalog.isWatched(movie(nil, "tt0113277")))
        XCTAssertTrue(catalog.keepForever.isEmpty)
        XCTAssertNil(catalog.entries.first?.trashedAt)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let again = try decoder.decode(CargoPersonalCatalog.self, from: encoder.encode(catalog))
        XCTAssertEqual(again, catalog)
    }
}
