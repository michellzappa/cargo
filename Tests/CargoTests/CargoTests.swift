import CargoRemoteKit
import AppKit
import struct CargoRemoteKit.CargoConnectionMetrics
import Foundation
import XCTest
@testable import Cargo


final class CargoTests: XCTestCase {
    func testYouTubeTrailerUsesEmbeddedPlayerAndIdentifiesCargo() throws {
        let watchPage = try XCTUnwrap(URL(string: "https://www.youtube.com/watch?v=abc_123-X&feature=share"))
        let request = try XCTUnwrap(CargoTrailerEmbed.playbackRequest(for: watchPage, bundleID: "app.cargo.Cargo"))
        XCTAssertEqual(request.url?.absoluteString, "https://www.youtube.com/embed/abc_123-X?autoplay=1&playsinline=1")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Referer"), "https://app.cargo.cargo")
        let invalid = try XCTUnwrap(URL(string: "https://www.youtube.com/watch?v=abc%0A"))
        XCTAssertNil(CargoTrailerEmbed.playbackRequest(for: invalid, bundleID: nil))
    }

    @MainActor
    func testUndoQueueCancelsPendingActionsAndAllowsRescheduling() async throws {
        let queue = CargoUndoQueue(delay: .milliseconds(50))
        var executed: [CargoUndoAction] = []
        let file = CargoUndoAction.putIOFile(7)
        let transfer = CargoUndoAction.transfer(8)
        queue.enqueue(file) { executed.append(file) }
        queue.enqueue(file) { XCTFail("Duplicate operation was executed") }
        XCTAssertEqual(queue.pending, [file])
        XCTAssertEqual(queue.undoLabel, "Undo")
        queue.enqueue(transfer) { executed.append(transfer) }
        XCTAssertEqual(queue.undoLabel, "Undo All")
        XCTAssertTrue(executed.isEmpty)

        queue.undoAll()
        XCTAssertNil(queue.message)
        let completion = expectation(description: "Rescheduled operation executes")
        queue.enqueue(file) {
            executed.append(file)
            completion.fulfill()
        }
        await fulfillment(of: [completion], timeout: 2)
        XCTAssertEqual(executed, [file])
        XCTAssertNil(queue.message)
    }

    @MainActor
    func testUndoQueueHidesItemsUntilTheActionFinishes() async throws {
        let queue = CargoUndoQueue(delay: .milliseconds(10))
        let file = CargoUndoAction.putIOFile(7)
        queue.enqueue(file) {}
        XCTAssertTrue(queue.hides(file))
        queue.undoAll()
        XCTAssertFalse(queue.hides(file))

        let started = expectation(description: "Action runs")
        queue.runNow(file) {
            XCTAssertTrue(queue.hides(file))
            started.fulfill()
        }
        XCTAssertTrue(queue.hides(file))
        XCTAssertNil(queue.message)
        await fulfillment(of: [started], timeout: 2)
        while queue.hides(file) { await Task.yield() }
    }

    func testDefaultCargoStoreIsIsolatedUnderXCTest() {
        let store = CargoStore()
        XCTAssertNotEqual(store.stateURL.standardizedFileURL, CargoStore.defaultStateURL.standardizedFileURL)
    }

    @MainActor
    func testMacAppearanceDefaultsToDarkAndSupportsLightAndSystem() throws {
        let suite = "CargoAppearanceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = NSApplication.shared
        let original = app.appearance
        defer { app.appearance = original }

        XCTAssertEqual(CargoMacAppearance.selected(in: defaults), .dark)
        CargoMacAppearance.selected(in: defaults).apply(to: app)
        XCTAssertEqual(app.appearance?.name, .darkAqua)

        CargoMacAppearance.light.save(in: defaults)
        CargoMacAppearance.selected(in: defaults).apply(to: app)
        XCTAssertEqual(app.appearance?.name, .aqua)

        CargoMacAppearance.system.save(in: defaults)
        XCTAssertEqual(CargoMacAppearance.selected(in: defaults), .system)
        CargoMacAppearance.selected(in: defaults).apply(to: app)
        XCTAssertNil(app.appearance)
    }

    @MainActor
    func testCargoBookmarkIsIdempotentAndSurvivesRestartWithoutChangingIMDbOrTransfers() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("CargoBookmarks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let stateURL = folder.appendingPathComponent("state.json")
        let store = CargoStore(stateURL: stateURL)
        var state = store.snapshot()
        state.imdbWatchlistItems = [
            IMDbWatchlistItem(id: "tt0133093", title: "The Matrix", year: 1999, titleType: "Movie", addedAt: nil)
        ]
        try store.replace(with: state)
        let coordinator = CargoCoordinator(store: store, client: StubPutIOClient(), chillClient: StubChillClient())
        let controller = CargoRemoteController(coordinator: coordinator)
        let router = CargoRemoteAPIRouter(controller: controller, token: "test-token")
        let title = CargoIMDbLiteSearchHit(
            tmdbID: 603, imdbID: "tt0133093", mediaType: .movie, title: " The Matrix ", year: 1999,
            overview: nil, posterURL: "https://image.tmdb.org/t/p/w500/example.jpg", tmdbRating: 8.2,
            libraryItemID: "untrusted-client-value", isWatchlisted: true
        )

        func send(_ request: CargoIMDbLiteBookmarkRequest, authorized: Bool = true) async throws -> CargoAPIResponse {
            let body = try JSONEncoder().encode(request)
            return await router.handle(CargoAPIRequest(
                method: "POST", uri: "/v1/imdb-lite/bookmark",
                headers: authorized ? ["authorization": "Bearer test-token"] : [:], body: body
            ))
        }

        let save = CargoIMDbLiteBookmarkRequest(key: title.id, title: title, isSaved: true)
        let denied = try await send(save, authorized: false)
        XCTAssertEqual(denied.statusCode, 401)
        XCTAssertTrue(coordinator.state.imdbLiteBookmarks.isEmpty)
        let mismatch = try await send(CargoIMDbLiteBookmarkRequest(key: "tmdb:tv:603", title: title, isSaved: true))
        XCTAssertEqual(mismatch.statusCode, 400)

        let first = try await send(save)
        let repeated = try await send(save)
        XCTAssertEqual(first.statusCode, 200)
        XCTAssertEqual(repeated.statusCode, 200)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let saved = try XCTUnwrap(try decoder.decode(CargoAPIEnvelope<CargoRemoteSnapshot>.self, from: repeated.body).data)
        XCTAssertEqual(saved.imdbLiteBookmarks.map(\.title.title), ["The Matrix"])
        XCTAssertNil(saved.imdbLiteBookmarks.first?.title.libraryItemID)
        XCTAssertTrue(saved.transfers.isEmpty)
        XCTAssertEqual(saved.watchlist.map(\.id), ["tt0133093"])
        XCTAssertEqual(CargoStore(stateURL: stateURL).snapshot().imdbLiteBookmarks.map(\.id), [title.id])

        let remove = try await send(CargoIMDbLiteBookmarkRequest(key: title.id, title: nil, isSaved: false))
        XCTAssertEqual(remove.statusCode, 200)
        let reopened = CargoStore(stateURL: stateURL).snapshot()
        XCTAssertTrue(reopened.imdbLiteBookmarks.isEmpty)
        XCTAssertEqual(reopened.imdbWatchlistItems.map(\.id), ["tt0133093"])
        XCTAssertTrue(reopened.transfers.isEmpty)
    }

    func testIMDbLiteTrendingAndSeriesCastUseProviderRankingAndAggregatedRoles() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [IMDbLiteProviderFixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = TMDBClient(apiKey: "fixture", session: session)

        let trending = try await client.imdbLiteTrending(page: 1)
        XCTAssertEqual(trending.results.map(\.title), ["Ranked First", "Ranked Second"])
        XCTAssertEqual(trending.nextPage, 2)

        let details = try await client.imdbLiteTitle(for: .tmdb(.tv, 25)).remoteTitle(imdbRating: nil)
        XCTAssertEqual(details.genres, ["Comedy"])
        XCTAssertEqual(details.genreOptions, [.init(id: 35, name: "Comedy", mediaTypes: [.tv])])
        XCTAssertEqual(details.cast.count, 13)
        XCTAssertEqual(details.cast.first?.role, "Lead / Guest")
        XCTAssertEqual(details.directorOrCreatorCredits?.first?.id, 23)
    }

    func testIMDbLiteTitleEnrichesTMDBAppendFieldsAndOMDBRatings() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [IMDbLiteEnrichedFixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = TMDBClient(apiKey: "fixture", session: session)
        let omdb = OMDBRatings(
            imdbRating: 8.3,
            rottenTomatoes: 94,
            metacritic: 86,
            awards: "Won 2 Oscars. 15 wins & 30 nominations total"
        )

        let movie = try await client.imdbLiteTitle(for: .tmdb(.movie, 101)).remoteTitle(ratings: omdb)
        XCTAssertEqual(movie.imdbID, "tt9990101")
        XCTAssertEqual(movie.tagline, "Every frame matters.")
        XCTAssertEqual(movie.backdropURL, "https://image.tmdb.org/t/p/w1280/movie-backdrop.jpg")
        XCTAssertEqual(movie.logoURL, "https://image.tmdb.org/t/p/w500/logo-en.png")
        XCTAssertEqual(movie.status, "Released")
        XCTAssertEqual(movie.releaseDate, "2024-05-17")
        XCTAssertEqual(movie.originalTitle, "Film Fixtura")
        XCTAssertEqual(movie.originalLanguage, "fr")
        XCTAssertEqual(movie.originCountries, ["FR"])
        XCTAssertEqual(movie.certification, "R")
        XCTAssertEqual(movie.voteCount, 14_200)
        XCTAssertEqual(movie.imdbRating, 8.3)
        XCTAssertEqual(movie.rottenTomatoes, 94)
        XCTAssertEqual(movie.metacritic, 86)
        XCTAssertEqual(movie.awards, "Won 2 Oscars. 15 wins & 30 nominations total")
        XCTAssertEqual(movie.directorOrCreator, ["Director Name"])
        XCTAssertEqual(movie.crew?.map(\.name), ["Writer Name", "Composer Name"])
        XCTAssertEqual(movie.crew?.map(\.role), ["Writer", "Original Music Composer"])
        XCTAssertEqual(movie.trailerURL, URL(string: "https://www.youtube.com/watch?v=official123"))
        XCTAssertEqual(movie.watchProviders?.map(\.id), ["stream-8", "rent-2", "buy-2", "buy-3"])
        XCTAssertEqual(movie.watchProviders?.first?.logoURL, "https://image.tmdb.org/t/p/w92/netflix.png")
        XCTAssertEqual(movie.recommendations?.first?.id, "tmdb:movie:301")
        XCTAssertEqual(movie.recommendations?.first?.year, 2023)

        let series = try await client.imdbLiteTitle(for: .tmdb(.tv, 202)).remoteTitle(ratings: omdb)
        XCTAssertEqual(series.imdbID, "tt9990202")
        XCTAssertEqual(series.tagline, "Season after season.")
        XCTAssertEqual(series.backdropURL, "https://image.tmdb.org/t/p/w1280/tv-backdrop.jpg")
        XCTAssertEqual(series.status, "Returning Series")
        XCTAssertEqual(series.releaseDate, "2022-09-01")
        XCTAssertEqual(series.originalTitle, "Serie Fixtura")
        XCTAssertEqual(series.originalLanguage, "es")
        XCTAssertEqual(series.originCountries, ["ES"])
        XCTAssertEqual(series.certification, "TV-MA")
        XCTAssertEqual(series.voteCount, 850)
        XCTAssertEqual(series.networks, ["HBO"])
        XCTAssertEqual(series.crew?.map(\.name), ["Head Writer"])
        XCTAssertEqual(series.crew?.map(\.role), ["Writer / Story"])
        XCTAssertEqual(series.trailerURL, URL(string: "https://www.youtube.com/watch?v=tvtrailer99"))
        XCTAssertEqual(series.watchProviders?.map(\.id), ["stream-1899"])
        XCTAssertEqual(series.recommendations?.first?.id, "tmdb:tv:303")
        XCTAssertEqual(series.seasonSummaries?.map(\.seasonNumber), [1, 2])
        XCTAssertEqual(series.seasonSummaries?.last?.posterURL, "https://image.tmdb.org/t/p/w500/s2.jpg")
        XCTAssertEqual(series.nextEpisodeToAir, CargoIMDbLiteEpisodeStub(
            seasonNumber: 2, episodeNumber: 5, name: "Next Ep", airDate: "2026-12-01"
        ))
        XCTAssertEqual(series.lastEpisodeToAir, CargoIMDbLiteEpisodeStub(
            seasonNumber: 2, episodeNumber: 4, name: "Last Ep", airDate: "2026-11-24"
        ))
        XCTAssertEqual(series.rottenTomatoes, 94)
        XCTAssertEqual(series.metacritic, 86)
        XCTAssertEqual(series.awards, "Won 2 Oscars. 15 wins & 30 nominations total")
    }

    func testCargoTitlePresentationFormatsFactsRatingsCreditsAndProviders() {
        XCTAssertEqual(CargoTitlePresentation.formatVoteCount(850), "850")
        XCTAssertEqual(CargoTitlePresentation.formatVoteCount(14_200), "14.2K")
        XCTAssertEqual(CargoTitlePresentation.formatVoteCount(1_300_000), "1.3M")

        XCTAssertEqual(CargoTitleFacts.runtime(minutes: 45), "45 min")
        XCTAssertEqual(CargoTitleFacts.runtime(minutes: 120), "2 hr")
        XCTAssertEqual(CargoTitleFacts.runtime(minutes: 136), "2 hr 16 min")

        let cast = [CargoIMDbLiteCastMember(id: 1, name: "Song Kang-ho", role: "Ki-taek", profileURL: nil)]
        let directors = [CargoIMDbLiteCastMember(id: 2, name: "Bong Joon-ho", role: "Director", profileURL: nil)]
        let crew = [CargoIMDbLiteCastMember(id: 3, name: "Han Jin-won", role: "Writer", profileURL: nil)]
        let providers = [
            CargoIMDbLiteWatchProvider(providerID: 8, name: "Netflix", logoURL: nil, category: "stream"),
            CargoIMDbLiteWatchProvider(providerID: 15, name: "Hulu", logoURL: nil, category: "stream"),
            CargoIMDbLiteWatchProvider(providerID: 2, name: "Apple TV", logoURL: nil, category: "rent"),
            CargoIMDbLiteWatchProvider(providerID: 2, name: "Apple TV", logoURL: nil, category: "buy"),
            CargoIMDbLiteWatchProvider(providerID: 3, name: "Google Play", logoURL: nil, category: "buy"),
            CargoIMDbLiteWatchProvider(providerID: 99, name: "Ad Supported", logoURL: nil, category: "ads")
        ]

        let distinctMovie = CargoIMDbLiteTitle(
            tmdbID: 496243,
            imdbID: "tt6751668",
            mediaType: "movie",
            title: "Parasite",
            year: 2019,
            overview: "Greed and class discrimination threaten a symbiotic relationship.",
            posterURL: nil,
            runtimeMinutes: 136,
            seasons: nil,
            tmdbRating: 8.5,
            imdbRating: 8.5,
            cast: cast,
            directorOrCreator: ["Bong Joon-ho"],
            triviaURL: nil,
            connectionsURL: nil,
            directorOrCreatorCredits: directors,
            tagline: "  Act like you own the place.  ",
            status: "Released",
            originalTitle: "기생충",
            originalLanguage: "ko",
            originCountries: ["kr"],
            certification: "R",
            voteCount: 14_200,
            rottenTomatoes: 99,
            metacritic: 96,
            awards: "  Won 4 Oscars. 309 wins & 266 nominations total  ",
            crew: crew,
            watchProviders: providers
        )

        let presentation = CargoTitlePresentation(title: distinctMovie)
        XCTAssertEqual(presentation.tagline, "Act like you own the place.")
        XCTAssertEqual(presentation.displayOriginalTitle, "기생충")
        XCTAssertEqual(presentation.factPills, ["R", "2019", "2 hr 16 min", "Released", "KO · KR"])
        XCTAssertEqual(presentation.awards, "Won 4 Oscars. 309 wins & 266 nominations total")
        XCTAssertEqual(presentation.ratings.map(\.source), [.imdb, .rottenTomatoes, .metacritic, .tmdb])
        XCTAssertEqual(presentation.ratings.map(\.value), ["8.5", "99%", "96", "8.5"])
        XCTAssertEqual(presentation.ratings.last?.accessibilityLabel, "TMDB 8.5 out of 10, 14.2 thousand votes")
        XCTAssertEqual(presentation.creditSections, [
            CargoTitleCreditSection(id: "cast", title: "Cast", members: cast),
            CargoTitleCreditSection(id: "director-or-creator", title: "Director / Creator", members: directors),
            CargoTitleCreditSection(id: "crew", title: "Crew", members: crew)
        ])
        XCTAssertEqual(presentation.streamingProviders.map(\.providerID), [8, 15])
        XCTAssertEqual(presentation.rentOrBuyProviders.map(\.providerID), [2, 3])
        XCTAssertEqual(presentation.rentOrBuyProviders.first?.category, "rent")

        let matchingOriginalSeries = CargoIMDbLiteTitle(
            tmdbID: 125935,
            imdbID: "tt14218830",
            mediaType: "tv",
            title: "Abbott Elementary",
            year: 2021,
            overview: nil,
            posterURL: nil,
            runtimeMinutes: 22,
            seasons: 5,
            tmdbRating: nil,
            imdbRating: nil,
            cast: cast,
            directorOrCreator: [],
            triviaURL: nil,
            connectionsURL: nil,
            status: "Returning Series",
            originalTitle: "abbott elementary",
            originalLanguage: "en",
            originCountries: ["US"],
            certification: "TV-PG"
        )
        let tvPresentation = CargoTitlePresentation(title: matchingOriginalSeries)
        XCTAssertNil(tvPresentation.displayOriginalTitle)
        XCTAssertEqual(tvPresentation.factPills, ["TV-PG", "2021", "5 seasons", "Returning Series", "EN · US"])
        XCTAssertEqual(tvPresentation.creditSections.map(\.id), ["cast"])
        XCTAssertTrue(tvPresentation.ratings.isEmpty)
        XCTAssertTrue(tvPresentation.streamingProviders.isEmpty)
        XCTAssertTrue(tvPresentation.rentOrBuyProviders.isEmpty)
    }

    func testCargoDiscoverRowPresentationFormatsBrowseDataAndStatuses() {
        let hit = CargoIMDbLiteSearchHit(
            tmdbID: 1,
            imdbID: nil,
            mediaType: .movie,
            title: "A title",
            year: 2020,
            overview: "  A  short\nsynopsis with spacing.  ",
            posterURL: nil,
            tmdbRating: 7.8,
            libraryItemID: nil,
            isWatchlisted: false
        )

        let presentation = CargoDiscoverRowPresentation(hit: hit, isSaved: false)
        XCTAssertEqual(presentation.metadata, "Movie · 2020 · TMDB 7.8")
        XCTAssertEqual(presentation.synopsis, "A short synopsis with spacing.")
        XCTAssertNil(presentation.status)
        XCTAssertEqual(
            CargoDiscoverRowPresentation.shortSynopsis("A short synopsis that is much longer.", maximumLength: 20),
            "A short synopsis…"
        )

        XCTAssertEqual(
            CargoDiscoverRowPresentation(hit: hit, isSaved: true).status,
            .savedInCargo
        )
        let libraryHit = CargoIMDbLiteSearchHit(
            tmdbID: hit.tmdbID,
            imdbID: hit.imdbID,
            mediaType: hit.mediaType,
            title: hit.title,
            year: hit.year,
            overview: hit.overview,
            posterURL: hit.posterURL,
            tmdbRating: hit.tmdbRating,
            libraryItemID: "movie:a-title-2020",
            isWatchlisted: true
        )
        XCTAssertEqual(CargoDiscoverRowPresentation(hit: libraryHit, isSaved: true).status, .inLibrary)
    }

    func testIMDbLiteFilmographyPreservesRolesAndTypedTitleIdentity() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [IMDbLiteProviderFixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = TMDBClient(apiKey: "fixture", session: session)

        let person = try await client.imdbLitePerson(id: 23)
        XCTAssertEqual(person.name, "Example Actor")
        XCTAssertEqual(person.credits.map(\.title.id), ["tmdb:tv:25", "tmdb:movie:25"])
        let film = try XCTUnwrap(person.credits.last)
        XCTAssertEqual(film.actingRoles, ["Lead", "Voice"])
        XCTAssertEqual(film.crewJobs, ["Director"])
        XCTAssertTrue(film.isActing)
        XCTAssertTrue(film.isCrew)
        XCTAssertTrue(person.credits[0].isActing)
        XCTAssertFalse(person.credits[0].isCrew)
    }

    func testTMDBCompanyBrowseKeepsPagingAfterOneMediaTypeRunsOut() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [IMDbLiteProviderFixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = TMDBClient(apiKey: "fixture", session: session)

        let page = try await client.imdbLiteSearch(CargoIMDbLiteSearchRequest(
            query: "", mediaType: .all, companyID: 12, page: 2
        ))
        XCTAssertEqual(page.results.map(\.title), ["Movie on Page Two"])
        XCTAssertEqual(page.nextPage, 3)
    }

    @MainActor
    func testLibraryTrashWaitsAcrossRestartAndHonorsAllTheaterHolds() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let movie = root.appendingPathComponent("Fixture.mkv")
        try Data("video".utf8).write(to: movie)
        let now = Date()
        let item = LibraryItem(id: "movie:Fixture (2024)", kind: .movie, title: "Fixture", year: 2024,
                               relativePath: "Fixture.mkv", sizeBytes: 5, addedAt: now, episodes: [:])
        var state = CargoState.empty
        state.settings.libraryRootPath = root.path
        state.libraryItems = [item]
        state.theaterShares = [
            TheaterShare(title: "Folder", filePath: root.path, isCollection: true, expiresAt: now.addingTimeInterval(10)),
            TheaterShare(title: "Movie", filePath: movie.path, expiresAt: now.addingTimeInterval(20), maxFullViews: 1, fullViews: 1)
        ]
        let stateURL = folder.appendingPathComponent("state.json")
        let store = CargoStore(stateURL: stateURL)
        try store.replace(with: state)
        let coordinator = CargoCoordinator(store: store, client: StubPutIOClient())
        defer { coordinator.libraryTrashTask?.cancel() }
        let clientID = UUID()
        let plan = try coordinator.prepareLocalLibraryTrash(itemID: item.id, clientID: clientID, now: now)
        XCTAssertEqual(plan.protectingShares, 2)
        XCTAssertThrowsError(try coordinator.confirmLocalLibraryTrash(planID: plan.id, clientID: UUID(), now: now) { _ in
            XCTFail("An unrelated client must not confirm the plan")
        })
        try coordinator.confirmLocalLibraryTrash(planID: plan.id, clientID: clientID, now: now) { _ in
            XCTFail("An active share must hold the file")
        }

        let restarted = CargoCoordinator(store: CargoStore(stateURL: stateURL), client: StubPutIOClient())
        defer { restarted.libraryTrashTask?.cancel() }
        restarted.recheckPendingLibraryTrash(now: now.addingTimeInterval(11)) { _ in
            XCTFail("The second link still needs the file")
        }
        XCTAssertEqual(restarted.dashboardPendingLibraryTrash.first?.status, .waitingForShares)

        let trash = folder.appendingPathComponent("discarded.mkv")
        restarted.recheckPendingLibraryTrash(now: now.addingTimeInterval(21)) { target in
            XCTAssertEqual(target.resolvingSymlinksInPath(), movie.resolvingSymlinksInPath())
            try FileManager.default.moveItem(at: target, to: trash)
        }
        XCTAssertTrue(restarted.dashboardPendingLibraryTrash.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: movie.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: trash.path))
    }

    @MainActor
    func testLibraryTrashHoldsForALinkWithoutEndDateUntilRevoked() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let movie = root.appendingPathComponent("Fixture.mkv")
        let other = root.appendingPathComponent("Other.mkv")
        try Data("video".utf8).write(to: movie)
        try Data("other".utf8).write(to: other)
        let now = Date()
        let item = LibraryItem(id: "movie:Fixture (2024)", kind: .movie, title: "Fixture", year: 2024,
                               relativePath: "Fixture.mkv", sizeBytes: 5, addedAt: now, episodes: [:])
        var state = CargoState.empty
        state.settings.libraryRootPath = root.path
        state.libraryItems = [item]
        state.theaterShares = [
            // No end date, and every view used: the link still holds the file.
            TheaterShare(title: "Movie", filePath: movie.path, expiresAt: nil, maxFullViews: 1, fullViews: 1),
            TheaterShare(title: "Other", filePath: other.path, expiresAt: nil)
        ]
        let store = CargoStore(stateURL: folder.appendingPathComponent("state.json"))
        try store.replace(with: state)
        let coordinator = CargoCoordinator(store: store, client: StubPutIOClient())
        defer { coordinator.libraryTrashTask?.cancel() }
        let plan = try coordinator.prepareLocalLibraryTrash(itemID: item.id, clientID: nil, now: now)
        XCTAssertEqual(plan.protectingShares, 1, "An unrelated link must not hold the file")
        try coordinator.confirmLocalLibraryTrash(planID: plan.id, clientID: nil, now: now) { _ in
            XCTFail("A link without an end date must hold the file")
        }
        let pending = try XCTUnwrap(coordinator.dashboardPendingLibraryTrash.first)
        XCTAssertEqual(pending.status, .waitingForShares)
        XCTAssertEqual(pending.hold, CargoTheaterHold.Summary(links: 1, releasesAt: nil, untilRevoked: true))
        XCTAssertNil(coordinator.libraryTrashTask, "A link without an end date sets no timer")

        coordinator.recheckPendingLibraryTrash(now: now.addingTimeInterval(86_400 * 400)) { _ in
            XCTFail("Time alone must not release a link without an end date")
        }

        coordinator.state.theaterShares[0].revokedAt = now
        var moved: [URL] = []
        coordinator.recheckPendingLibraryTrash(now: now.addingTimeInterval(1)) { target in
            moved.append(target.resolvingSymlinksInPath())
        }
        XCTAssertEqual(moved, [movie.resolvingSymlinksInPath()])
        XCTAssertTrue(coordinator.dashboardPendingLibraryTrash.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
    }

    @MainActor
    func testLibraryTrashRefusesAReplacementAfterConfirmation() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let show = folder.appendingPathComponent("Series")
        try FileManager.default.createDirectory(at: show, withIntermediateDirectories: true)
        let episode = show.appendingPathComponent("S01E01.mkv")
        try Data("original".utf8).write(to: episode)
        var state = CargoState.empty
        state.settings.libraryRootPath = folder.path
        let item = LibraryItem(id: "show:Series", kind: .show, title: "Series", year: nil,
                               relativePath: "Series", sizeBytes: 8, addedAt: Date(), episodes: [1: [1]])
        state.libraryItems = [item]
        let now = Date()
        state.theaterShares = [TheaterShare(title: "Episode", filePath: episode.path, expiresAt: now.addingTimeInterval(10))]
        let store = CargoStore(stateURL: folder.appendingPathComponent("state.json"))
        try store.replace(with: state)
        let coordinator = CargoCoordinator(store: store, client: StubPutIOClient())
        defer { coordinator.libraryTrashTask?.cancel() }
        let plan = try coordinator.prepareLocalLibraryTrash(itemID: item.id, clientID: nil, now: now)
        XCTAssertEqual(plan.protectingShares, 1)
        try coordinator.confirmLocalLibraryTrash(planID: plan.id, clientID: nil, now: now) { _ in
            XCTFail("An episode share must protect its series folder")
        }

        try Data("replacement file".utf8).write(to: episode, options: .atomic)
        coordinator.recheckPendingLibraryTrash(now: now.addingTimeInterval(11)) { _ in
            XCTFail("A replaced episode must never be removed by the previous request")
        }
        XCTAssertEqual(coordinator.dashboardPendingLibraryTrash.first?.status, .targetChanged)
        try coordinator.cancelLocalLibraryTrash(id: plan.id, now: now.addingTimeInterval(12))
        XCTAssertTrue(coordinator.dashboardPendingLibraryTrash.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: episode.path))
    }

    @MainActor
    func testPendingLibraryTrashProtectedByTheaterHidesFromLibraryUntilCancelled() throws {
        let defaults = UserDefaults.standard
        let oldTab = defaults.object(forKey: LibraryPageViewController.Tab.defaultsKey)
        let oldShelf = defaults.object(forKey: "cargo.library.shelf")
        defer {
            if let oldTab { defaults.set(oldTab, forKey: LibraryPageViewController.Tab.defaultsKey) } else { defaults.removeObject(forKey: LibraryPageViewController.Tab.defaultsKey) }
            if let oldShelf { defaults.set(oldShelf, forKey: "cargo.library.shelf") } else { defaults.removeObject(forKey: "cargo.library.shelf") }
        }
        defaults.removeObject(forKey: LibraryPageViewController.Tab.defaultsKey)
        defaults.removeObject(forKey: "cargo.library.shelf")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("CargoPendingTrashHide-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let movies = folder.appendingPathComponent("Movies", isDirectory: true)
        try FileManager.default.createDirectory(at: movies, withIntermediateDirectories: true)
        let file = movies.appendingPathComponent("Heat (1995).mkv")
        try Data("video".utf8).write(to: file)

        let now = Date()
        let item = LibraryItem(
            id: "movie:Heat (1995)", kind: .movie, title: "Heat", year: 1995,
            relativePath: "Movies/Heat (1995).mkv", sizeBytes: 5, addedAt: now, episodes: [:]
        )
        let title = CargoPersonalTitle(mediaType: .movie, tmdbID: 949, imdbID: "tt0113277", title: "Heat", year: 1995)
        var state = CargoState.empty
        state.settings.libraryRootPath = folder.path
        state.settings.libraryCleanup.enabled = true
        state.libraryItems = [item]
        state.metadata[item.id] = TMDBMetadata(
            tmdbID: 949, mediaType: .movie, title: "Heat", year: 1995,
            imdbID: "tt0113277", episodeCounts: [:], fetchedAt: now
        )
        state.personalCatalog.entries = [
            CargoPersonalMediaEntry(title: title, episode: nil, isWatched: true, updatedAt: now)
        ]
        state.personalCatalog.viewingHistory = [
            CargoViewingEvent(id: UUID(), title: title, episode: nil, watchedAt: now, source: .manual)
        ]
        state.theaterShares = [
            TheaterShare(title: "Heat", filePath: file.path, expiresAt: now.addingTimeInterval(3600))
        ]
        let store = CargoStore(stateURL: folder.appendingPathComponent("state.json"))
        try store.replace(with: state)
        let coordinator = CargoCoordinator(store: store, client: StubPutIOClient())
        defer { coordinator.libraryTrashTask?.cancel() }

        let plan = try coordinator.prepareLocalLibraryTrash(itemID: item.id, clientID: nil, now: now)
        XCTAssertEqual(plan.protectingShares, 1)
        try coordinator.confirmLocalLibraryTrash(planID: plan.id, clientID: nil, now: now) { _ in
            XCTFail("Active Theater share must hold the file")
        }

        XCTAssertEqual(coordinator.dashboardPendingLibraryTrash.map(\.libraryItemID), [item.id])
        XCTAssertTrue(coordinator.visibleDashboardLibraryItems.isEmpty)
        XCTAssertEqual(Page.library.count(in: coordinator), 0)
        XCTAssertTrue(coordinator.libraryCleanupReport(now: now).titles.isEmpty)

        let page = LibraryPageViewController(page: .library, coordinator: coordinator)
        page.loadViewIfNeeded()
        XCTAssertTrue(page.sections().flatMap(\.rows).isEmpty)

        try coordinator.cancelLocalLibraryTrash(id: plan.id, now: now.addingTimeInterval(1))
        XCTAssertTrue(coordinator.dashboardPendingLibraryTrash.isEmpty)
        XCTAssertEqual(coordinator.visibleDashboardLibraryItems.map(\.id), [item.id])
        XCTAssertEqual(Page.library.count(in: coordinator), 1)
        XCTAssertEqual(coordinator.libraryCleanupReport(now: now).titles.map(\.id), [item.id])
        page.reload()
        XCTAssertEqual(page.sections().flatMap(\.rows).map(\.id), [item.id])
    }

    @MainActor
    func testLibraryCleanupMigrationTurnsOffExistingScheduleOnce() throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601

        let oldSettingsJSON = #"{"libraryCleanup":{"enabled":true,"waitDays":14,"cleanupActiveSince":"2026-12-03T00:00:00Z"}}"#
        let migrated = try decoder.decode(CargoSettings.self, from: Data(oldSettingsJSON.utf8))
        XCTAssertFalse(migrated.libraryCleanup.enabled)
        XCTAssertEqual(migrated.libraryCleanup.waitDays, 14)
        XCTAssertNil(migrated.libraryCleanup.cleanupActiveSince)
        XCTAssertTrue(migrated.libraryCleanupOffMigrated)

        // Turning it back on after the migration stays on across saves.
        var reenabled = migrated
        reenabled.libraryCleanup.enabled = true
        let reloaded = try decoder.decode(CargoSettings.self, from: try encoder.encode(reenabled))
        XCTAssertTrue(reloaded.libraryCleanup.enabled)
        XCTAssertEqual(reloaded.libraryCleanup.waitDays, 14)

        // Loading an old state file clears the active schedule and notice history.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("CargoCleanupOff-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let now = Date()
        let item = LibraryItem(
            id: "movie:Heat (1995)", kind: .movie, title: "Heat", year: 1995,
            relativePath: "Movies/Heat (1995).mkv", sizeBytes: 5, addedAt: now, episodes: [:]
        )
        let title = CargoPersonalTitle(mediaType: .movie, tmdbID: 949, imdbID: "tt0113277", title: "Heat", year: 1995)
        var state = CargoState.empty
        state.settings.libraryRootPath = folder.path
        state.settings.libraryCleanup = CargoCleanupSettings(
            enabled: true, waitDays: 30, cleanupActiveSince: now.addingTimeInterval(-60 * 86_400)
        )
        state.libraryItems = [item]
        state.metadata[item.id] = TMDBMetadata(
            tmdbID: 949, mediaType: .movie, title: "Heat", year: 1995,
            imdbID: "tt0113277", episodeCounts: [:], fetchedAt: now
        )
        state.personalCatalog.entries = [
            CargoPersonalMediaEntry(title: title, episode: nil, isWatched: true, updatedAt: now.addingTimeInterval(-40 * 86_400))
        ]
        state.personalCatalog.viewingHistory = [
            CargoViewingEvent(id: UUID(), title: title, episode: nil, watchedAt: now.addingTimeInterval(-40 * 86_400), source: .manual)
        ]
        state.leavingNoticeIDs = [item.id]
        state.lastLeavingNoticeAt = now

        let stateURL = folder.appendingPathComponent("state.json")
        let encoded = try encoder.encode(state)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var settingsObject = try XCTUnwrap(object["settings"] as? [String: Any])
        settingsObject.removeValue(forKey: "libraryCleanupOffMigrated")
        object["settings"] = settingsObject
        try JSONSerialization.data(withJSONObject: object).write(to: stateURL)

        let store = CargoStore(stateURL: stateURL)
        let coordinator = CargoCoordinator(store: store, client: StubPutIOClient())
        XCTAssertFalse(coordinator.state.settings.libraryCleanup.enabled)
        XCTAssertNil(coordinator.state.settings.libraryCleanup.cleanupActiveSince)
        XCTAssertTrue(coordinator.state.leavingNoticeIDs.isEmpty)
        XCTAssertNil(coordinator.state.lastLeavingNoticeAt)
        XCTAssertTrue(coordinator.libraryCleanupReport(now: now).due(at: now).isEmpty)
        XCTAssertTrue(coordinator.libraryCleanupReport(now: now).leavingSoon(at: now).isEmpty)
        XCTAssertTrue(coordinator.runLibraryCleanup(now: now).isEmpty)
    }

    @MainActor
    func testMacLibraryUsesShelfPillsWithBlackTextOnSelectedYellowPill() throws {
        let defaults = UserDefaults.standard
        let oldTab = defaults.object(forKey: LibraryPageViewController.Tab.defaultsKey)
        let oldShelf = defaults.object(forKey: "cargo.library.shelf")
        defer {
            if let oldTab { defaults.set(oldTab, forKey: LibraryPageViewController.Tab.defaultsKey) } else { defaults.removeObject(forKey: LibraryPageViewController.Tab.defaultsKey) }
            if let oldShelf { defaults.set(oldShelf, forKey: "cargo.library.shelf") } else { defaults.removeObject(forKey: "cargo.library.shelf") }
        }
        defaults.removeObject(forKey: LibraryPageViewController.Tab.defaultsKey)
        defaults.removeObject(forKey: "cargo.library.shelf")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("CargoLibraryPills-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        var state = CargoState.empty
        state.settings.libraryRootPath = folder.path
        state.settings.shelves = [CargoShelf(id: "docs", name: "Documentaries", folderName: "Documentaries", media: .movies, genreIDs: [99])]
        let now = Date()
        let movie = LibraryItem(
            id: "movie:Heat", kind: .movie, title: "Heat", year: 1995,
            relativePath: "Movies/Heat.mkv", sizeBytes: 5, addedAt: now, episodes: [:]
        )
        let show = LibraryItem(
            id: "show:Severance", kind: .show, title: "Severance", year: 2022,
            relativePath: "TV Shows/Severance", sizeBytes: 5, addedAt: now, episodes: [1: [1]]
        )
        let unmatched = LibraryItem(
            id: "movie:Unmatched", kind: .movie, title: "Mystery", year: 2020,
            relativePath: "Movies/Mystery.mkv", sizeBytes: 5, addedAt: now, episodes: [:]
        )
        state.libraryItems = [movie, show, unmatched]
        state.metadata[movie.id] = TMDBMetadata(tmdbID: 949, mediaType: .movie, title: "Heat", year: 1995, episodeCounts: [:], fetchedAt: now)
        state.metadata[show.id] = TMDBMetadata(tmdbID: 95396, mediaType: .tv, title: "Severance", year: 2022, episodeCounts: [1: 1], fetchedAt: now)

        let store = CargoStore(stateURL: folder.appendingPathComponent("state.json"))
        try store.replace(with: state)
        let coordinator = CargoCoordinator(store: store, client: StubPutIOClient())
        let page = LibraryPageViewController(page: .library, coordinator: coordinator)
        page.loadViewIfNeeded()

        func allSubviews(in root: NSView) -> [NSView] {
            [root] + root.subviews.flatMap(allSubviews(in:))
        }

        let subviews = allSubviews(in: page.view)
        let pills = subviews.compactMap { $0 as? CargoShelfPillButton }
        XCTAssertEqual(pills.map(\.key), ["movies", "shows", "shelf:docs"])
        XCTAssertTrue(
            subviews.compactMap { $0 as? NSPopUpButton }.allSatisfy {
                $0 is SortPullDownButton || $0 is LibraryFilterPullDownButton
                    || ($0.accessibilityLabel() == "Channel" && $0.isHidden)
            }
        )

        let moviesPill = try XCTUnwrap(pills.first { $0.key == "movies" })
        let showsPill = try XCTUnwrap(pills.first { $0.key == "shows" })
        XCTAssertTrue(moviesPill.isSelected)
        XCTAssertFalse(showsPill.isSelected)
        XCTAssertEqual(
            moviesPill.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor,
            .black
        )

        showsPill.performClick(nil)
        XCTAssertTrue(showsPill.isSelected)
        XCTAssertFalse(moviesPill.isSelected)
        XCTAssertEqual(page.sections().flatMap(\.rows).map(\.id), ["show:Severance"])
    }

    @MainActor
    func testNowPlayingDestinationAndMenuItemsLinkToTitleOrVideoPage() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("CargoNowPlayingLink-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let now = Date()
        var state = CargoState.empty
        state.libraryItems = [
            LibraryItem(
                id: "movie:Heat", kind: .movie, title: "Heat", year: 1995,
                relativePath: "Movies/Heat.mkv", sizeBytes: 5, addedAt: now, episodes: [:]
            ),
            LibraryItem(
                id: "video:yt", kind: .video, title: "Clip", year: nil,
                relativePath: "YouTube/Clip.mp4", sizeBytes: 5, addedAt: now, episodes: [:],
                videoID: "dQw4w9WgXcQ"
            ),
            LibraryItem(
                id: "video:local", kind: .video, title: "Drill", year: nil,
                relativePath: "Practice/Drill.mp4", sizeBytes: 5, addedAt: now, episodes: [:]
            )
        ]
        let store = CargoStore(stateURL: folder.appendingPathComponent("state.json"))
        try store.replace(with: state)
        let coordinator = CargoCoordinator(store: store, client: StubPutIOClient())

        func screen(itemID: String) -> CargoRemotePlayerState {
            CargoRemotePlayerState(
                screenID: UUID(), screenName: "Living Room", platform: "tvOS", status: .playing,
                libraryItemID: itemID, title: "Item", updatedAt: now
            )
        }

        let movieScreen = screen(itemID: "movie:Heat")
        XCTAssertEqual(coordinator.nowPlayingDestination(for: movieScreen), .title(libraryItemID: "movie:Heat"))
        XCTAssertEqual(coordinator.nowPlayingMenuItems(for: movieScreen).first?.title, "Open Title Page")

        let videoScreen = screen(itemID: "video:yt")
        XCTAssertEqual(coordinator.nowPlayingDestination(for: videoScreen), .youtubeVideo(videoID: "dQw4w9WgXcQ"))
        XCTAssertEqual(coordinator.nowPlayingMenuItems(for: videoScreen).first?.title, "Open Video Page")

        let localVideoScreen = screen(itemID: "video:local")
        XCTAssertNil(coordinator.nowPlayingDestination(for: localVideoScreen))
        XCTAssertFalse(coordinator.nowPlayingMenuItems(for: localVideoScreen).contains { $0.title == "Open Title Page" || $0.title == "Open Video Page" })
    }

    @MainActor
    func testPersonalHistorySurvivesRemovalsAndMergesTitleIDs() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stateURL = directory.appendingPathComponent("state.json")
        let coordinator = CargoCoordinator(store: CargoStore(stateURL: stateURL), client: StubPutIOClient())
        let imdb = CargoPersonalTitle(mediaType: .movie, tmdbID: nil, imdbID: "tt1234", title: "Fixture", year: 2024)
        let movie = CargoPersonalTitle(mediaType: .movie, tmdbID: 42, imdbID: "tt1234", title: "Fixture", year: 2024)
        let show = CargoPersonalTitle(mediaType: .tv, tmdbID: 42, imdbID: "tt1235", title: "Series", year: 2022)
        let episode = CargoPersonalEpisode(season: 1, episode: 2, name: "Second")
        let first = UUID()
        let second = UUID()
        let date = Date(timeIntervalSince1970: 123)
        try coordinator.applyPersonalCatalogChange(.setWatched(title: movie, episode: nil, watched: true, requestID: first), now: date)
        try coordinator.applyPersonalCatalogChange(.setWatched(title: movie, episode: nil, watched: true, requestID: first), now: date)
        try coordinator.applyPersonalCatalogChange(.recordRewatch(title: movie, episode: nil, requestID: second), now: date)
        try coordinator.applyPersonalCatalogChange(.setWatched(title: show, episode: episode, watched: true, requestID: UUID()), now: date)
        try coordinator.applyPersonalCatalogChange(.removeViewingEvent(id: first), now: date)

        let restarted = CargoStore(stateURL: stateURL).snapshot()
        XCTAssertTrue(restarted.libraryItems.isEmpty)
        XCTAssertTrue(restarted.transfers.isEmpty)
        XCTAssertEqual(restarted.personalCatalog.viewingHistory.count, 2)
        XCTAssertEqual(restarted.personalCatalog.viewingHistory.first?.episode?.label, "S1 E2 · Second")
        XCTAssertTrue(restarted.personalCatalog.viewingHistory.contains { $0.id == second && $0.watchedAt == date })
        XCTAssertEqual(restarted.personalCatalog.entry(for: imdb)?.isWatched, true)
        XCTAssertEqual(restarted.personalCatalog.entry(for: show, episode: episode)?.isWatched, true)
        XCTAssertThrowsError(try coordinator.applyPersonalCatalogChange(
            .setWatched(title: movie, episode: episode, watched: true, requestID: UUID())
        ))
    }

    @MainActor
    func testCorrectingAViewingDateKeepsTheOtherWatches() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stateURL = directory.appendingPathComponent("state.json")
        let coordinator = CargoCoordinator(store: CargoStore(stateURL: stateURL), client: StubPutIOClient())
        let movie = CargoPersonalTitle(mediaType: .movie, tmdbID: 42, imdbID: "tt1234", title: "Fixture", year: 2024)
        let first = UUID()
        let second = UUID()
        let date = Date(timeIntervalSince1970: 1_000_000)
        try coordinator.applyPersonalCatalogChange(.setWatched(title: movie, episode: nil, watched: true, requestID: first), now: date)
        try coordinator.applyPersonalCatalogChange(
            .recordRewatch(title: movie, episode: nil, requestID: second), now: date.addingTimeInterval(60)
        )
        let corrected = Date(timeIntervalSince1970: 500_000)
        try coordinator.applyPersonalCatalogChange(
            .setViewingEventDate(id: first, watchedAt: corrected), now: date.addingTimeInterval(120)
        )

        let restarted = CargoStore(stateURL: stateURL).snapshot()
        XCTAssertEqual(restarted.personalCatalog.viewingHistory.count, 2)
        XCTAssertEqual(restarted.personalCatalog.viewingHistory.first { $0.id == first }?.watchedAt, corrected)
        XCTAssertEqual(
            restarted.personalCatalog.viewingHistory.first { $0.id == second }?.watchedAt, date.addingTimeInterval(60)
        )
        XCTAssertTrue(restarted.personalCatalog.isWatched(movie))
        XCTAssertThrowsError(try coordinator.applyPersonalCatalogChange(
            .setViewingEventDate(id: second, watchedAt: date.addingTimeInterval(86_400 * 10)), now: date
        ))
        XCTAssertThrowsError(try coordinator.applyPersonalCatalogChange(
            .setViewingEventDate(id: UUID(), watchedAt: corrected), now: date
        ))
    }

    @MainActor
    func testWatchedAndWatchlistExcludeEachOther() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let coordinator = CargoCoordinator(
            store: CargoStore(stateURL: directory.appendingPathComponent("state.json")), client: StubPutIOClient()
        )
        let hit = CargoIMDbLiteSearchHit(
            tmdbID: 603, imdbID: "tt0133093", mediaType: .movie, title: "Fixture", year: 1999, overview: nil,
            posterURL: "https://image.tmdb.org/t/p/w500/example.jpg", tmdbRating: nil, libraryItemID: nil,
            isWatchlisted: false
        )
        try await coordinator.setIMDbLiteBookmark(hit, isSaved: true)
        try coordinator.applyPersonalCatalogChange(
            .setWatched(title: hit.personalTitle, episode: nil, watched: true, requestID: UUID())
        )
        XCTAssertTrue(coordinator.state.imdbLiteBookmarks.isEmpty)
        XCTAssertEqual(coordinator.state.personalCatalog.watchedTitles.first?.title.posterURL, hit.posterURL)

        try await coordinator.setIMDbLiteBookmark(hit, isSaved: true)
        XCTAssertFalse(coordinator.state.personalCatalog.isWatched(hit.personalTitle))
        XCTAssertEqual(coordinator.state.personalCatalog.viewingHistory.count, 1)

        let show = CargoPersonalTitle(mediaType: .tv, tmdbID: 25, imdbID: nil, title: "Series", year: 2022)
        let episodes = [CargoPersonalEpisode(season: 1, episode: 1), CargoPersonalEpisode(season: 1, episode: 2)]
        try coordinator.applyPersonalCatalogChange(
            .setWatched(title: show, episode: nil, watched: true, requestID: UUID()), airedEpisodes: episodes
        )
        XCTAssertTrue(coordinator.state.personalCatalog.isWatched(show, episode: episodes[1]))
        try coordinator.applyPersonalCatalogChange(
            .setWatched(title: show, episode: episodes[1], watched: false, requestID: UUID())
        )
        XCTAssertFalse(coordinator.state.personalCatalog.isWatched(show))
        XCTAssertTrue(coordinator.state.personalCatalog.isWatched(show, episode: episodes[0]))
    }

    @MainActor
    func testNotInterestedExcludesWatchlistAndWatchedAndIsIdempotent() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stateURL = directory.appendingPathComponent("state.json")
        let coordinator = CargoCoordinator(store: CargoStore(stateURL: stateURL), client: StubPutIOClient())
        let hit = CargoIMDbLiteSearchHit(
            tmdbID: 603, imdbID: "tt0133093", mediaType: .movie, title: "Fixture", year: 1999, overview: nil,
            posterURL: nil, tmdbRating: nil, libraryItemID: nil, isWatchlisted: false
        )
        let title = hit.personalTitle
        try await coordinator.setIMDbLiteBookmark(hit, isSaved: true)
        let request = UUID()
        let date = Date(timeIntervalSince1970: 500)
        try coordinator.applyPersonalCatalogChange(.setNotInterested(title: title, notInterested: true, requestID: request), now: date)
        XCTAssertTrue(coordinator.state.imdbLiteBookmarks.isEmpty)
        XCTAssertTrue(coordinator.state.personalCatalog.isNotInterested(title))
        try coordinator.applyPersonalCatalogChange(
            .setNotInterested(title: title, notInterested: true, requestID: request), now: date.addingTimeInterval(60)
        )
        XCTAssertEqual(coordinator.state.personalCatalog.notInterestedTitles.first?.notInterestedAt, date)
        XCTAssertTrue(CargoStore(stateURL: stateURL).snapshot().personalCatalog.isNotInterested(title), "survives a restart")

        // Marking watched clears Not Interested. Adding to the Watchlist clears it too.
        try coordinator.applyPersonalCatalogChange(.setWatched(title: title, episode: nil, watched: true, requestID: UUID()))
        XCTAssertFalse(coordinator.state.personalCatalog.isNotInterested(title))
        XCTAssertTrue(coordinator.state.personalCatalog.isWatched(title))
        try coordinator.applyPersonalCatalogChange(.setNotInterested(title: title, notInterested: true, requestID: UUID()))
        XCTAssertFalse(coordinator.state.personalCatalog.isWatched(title))
        XCTAssertEqual(coordinator.state.personalCatalog.viewingHistory.count, 1, "history stays")
        try await coordinator.setIMDbLiteBookmark(hit, isSaved: true)
        XCTAssertFalse(coordinator.state.personalCatalog.isNotInterested(title))
        XCTAssertEqual(coordinator.state.imdbLiteBookmarks.count, 1)
    }

    @MainActor
    func testDismissHidesImportedRowAndRemoveFromWatchlistDismissesIt() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stateURL = directory.appendingPathComponent("state.json")
        let coordinator = CargoCoordinator(store: CargoStore(stateURL: stateURL), client: StubPutIOClient())
        coordinator.state.imdbWatchlistItems = [
            IMDbWatchlistItem(id: "tt0133093", title: "Fixture", year: 1999, titleType: "movie", addedAt: nil)
        ]
        let imported = coordinator.state.imdbWatchlistItems[0].personalTitle(metadata: nil)
        let date = Date(timeIntervalSince1970: 500)
        try coordinator.applyPersonalCatalogChange(.setDismissed(title: imported, dismissed: true), now: date)
        XCTAssertEqual(coordinator.state.personalCatalog.dismissedAt(imported), date)
        XCTAssertEqual(coordinator.state.imdbWatchlistItems.count, 1, "the source row stays")
        XCTAssertTrue(
            CargoStore(stateURL: stateURL).snapshot().personalCatalog.isDismissed(imported, addedAt: nil),
            "survives a restart"
        )

        // A Cargo save clears the dismissal. Remove from Watchlist dismisses the imported row again.
        let hit = CargoIMDbLiteSearchHit(
            tmdbID: 603, imdbID: "tt0133093", mediaType: .movie, title: "Fixture", year: 1999, overview: nil,
            posterURL: nil, tmdbRating: nil, libraryItemID: nil, isWatchlisted: false
        )
        try await coordinator.setIMDbLiteBookmark(hit, isSaved: true)
        XCTAssertNil(coordinator.state.personalCatalog.dismissedAt(imported))
        try await coordinator.setIMDbLiteBookmark(hit, isSaved: false)
        XCTAssertNotNil(coordinator.state.personalCatalog.dismissedAt(imported))
        XCTAssertTrue(coordinator.state.imdbLiteBookmarks.isEmpty)
    }

    @MainActor
    func testWrappingViewKeepsItemsInsideItsWidthAndReflowsAfterResize() {
        func item(width: CGFloat) -> NSView {
            let view = NSView()
            view.widthAnchor.constraint(equalToConstant: width).isActive = true
            view.heightAnchor.constraint(equalToConstant: 24).isActive = true
            return view
        }

        let first = item(width: 70)
        let second = item(width: 60)
        let third = item(width: 130)
        let flow = CargoWrappingView(views: [first, second, third])
        flow.setFrameSize(NSSize(width: 110, height: 90))
        flow.layout()
        XCTAssertEqual(flow.intrinsicContentSize.width, NSView.noIntrinsicMetric)
        XCTAssertEqual(flow.intrinsicContentSize.height, 84)
        XCTAssertGreaterThan(third.frame.minY, second.frame.minY)
        XCTAssertLessThanOrEqual(third.frame.maxX, flow.bounds.width)

        flow.setFrameSize(NSSize(width: 150, height: 60))
        flow.layout()
        XCTAssertEqual(first.frame.minY, second.frame.minY)
        XCTAssertEqual(flow.intrinsicContentSize.height, 54)

        third.isHidden = true
        flow.refreshLayout()
        XCTAssertEqual(flow.intrinsicContentSize.height, 24)
    }

    func testTitleCardReferenceStripsReleaseMarkersAndRespectsMediaIdentity() {
        let release = CargoTitleReference(
            releaseName: "Abbott.Elementary.S04E03.1080p.WEB-DL.mkv", displayName: nil
        )
        XCTAssertEqual(release.title, "Abbott Elementary")
        XCTAssertEqual(release.mediaType, .tv)
        XCTAssertTrue(release.matches(title: "Abbott Elementary", year: 2021, mediaType: .tv))
        XCTAssertFalse(release.matches(title: "Abbott Elementary", year: 2021, mediaType: .movie))

        let movie = CargoTitleReference(releaseName: "Amélie", displayName: "Amélie (2001)")
        XCTAssertEqual(movie.releaseQuery, "Amélie 2001")
        XCTAssertTrue(movie.matches(title: "Amelie", year: 2001, mediaType: .movie))
        XCTAssertFalse(movie.matches(title: "Amelie", year: 2024, mediaType: .movie))
        XCTAssertFalse(movie.matches(title: "Amelie Again", year: 2001, mediaType: .movie))

        let sequel = CargoTitleReference(releaseName: "Blade Runner 2049", displayName: nil)
        XCTAssertEqual(sequel.title, "Blade Runner 2049")
        XCTAssertNil(sequel.year)
    }

    func testTitleCardReferenceLeavesAmbiguousProviderHitsUnresolved() {
        func hit(_ id: Int, year: Int) -> CargoIMDbLiteSearchHit {
            .init(tmdbID: id, imdbID: nil, mediaType: .movie, title: "Dune", year: year,
                  overview: nil, posterURL: nil, tmdbRating: nil, libraryItemID: nil, isWatchlisted: false)
        }
        let page = CargoIMDbLiteSearchPage(results: [hit(1, year: 1984), hit(2, year: 2021)], nextPage: nil)
        XCTAssertNil(CargoTitleReference(releaseName: "Dune", displayName: nil).uniqueHit(in: page))
        XCTAssertEqual(
            CargoTitleReference(releaseName: "Dune", displayName: "Dune (2021)").uniqueHit(in: page)?.tmdbID,
            2
        )
    }

    func testIMDbLiteGenreAndRecentProviderQueries() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [IMDbLiteProviderFixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = TMDBClient(apiKey: "fixture", session: session)
        let genres = try await client.imdbLiteGenres()
        XCTAssertEqual(genres.map(\.name), ["Comedy", "Drama", "Western"])
        XCTAssertEqual(genres.first?.mediaTypes, [.movie, .tv])
        XCTAssertEqual(genres.last?.mediaTypes, [.movie])
        let genre = try await client.imdbLiteSearch(.init(query: "", mediaType: .tv, genreID: 35, page: 2))
        XCTAssertEqual(genre.results.map(\.id), ["tmdb:tv:26"])
        XCTAssertEqual(genre.nextPage, 3)

        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-04-01T12:00:00Z"))
        let movies = try await client.imdbLiteRecent(.init(), now: now)
        XCTAssertEqual(movies.results.map(\.title), ["Today", "Earlier"])
        XCTAssertEqual(movies.nextPage, 2)
        let shows = try await client.imdbLiteRecent(.init(mediaType: .tv, page: 2), now: now)
        XCTAssertEqual(shows.results.map(\.title), ["New Series"])
        XCTAssertNil(shows.nextPage)
    }

    func testIMDbLiteCacheServesStalePagesAfterFailureAndEvictsOldEntries() async throws {
        let cache = CargoIMDbLiteCache<Int, String>(capacity: 1, lifetime: 0, fallbackLifetime: 60)
        _ = try await cache.value(for: 1) { "Cached" }
        let (value, cachedAt) = try await cache.value(for: 1) { throw URLError(.notConnectedToInternet) }
        XCTAssertEqual(value, "Cached")
        XCTAssertNotNil(cachedAt)
        _ = try await cache.value(for: 2) { "New" }
        do {
            _ = try await cache.value(for: 1) { throw URLError(.notConnectedToInternet) }
            XCTFail("The oldest entry should have been evicted.")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .notConnectedToInternet)
        }
    }

    @MainActor
    func testIMDbLiteGenreAndRecentRoutesValidateInputAndRequirePairing() async throws {
        let controller = StubIMDbLiteController()
        let router = CargoRemoteAPIRouter(controller: controller, token: "test-token")
        let clientID = UUID()
        func request(_ route: String, _ json: String, authorized: Bool = true) async -> CargoAPIResponse {
            await router.handle(CargoAPIRequest(
                method: "POST", uri: "/v1/imdb-lite/" + route, headers: authorized
                    ? ["authorization": "Bearer test-token", "x-cargo-client-id": clientID.uuidString]
                    : [:],
                body: Data(json.utf8)
            ))
        }

        let unauthorized = await request("genres", "{}", authorized: false)
        XCTAssertEqual(unauthorized.statusCode, 401)
        let genres = await request("genres", "{}")
        XCTAssertEqual(genres.statusCode, 200)
        let list = try JSONDecoder().decode(CargoAPIEnvelope<[CargoIMDbLiteGenre]>.self, from: genres.body)
        XCTAssertEqual(list.data?.map(\.id), [35])

        let mixed = await request("search", #"{"query":"","mediaType":"tv","companyID":12,"genreID":35,"page":1}"#)
        let mixedQuery = await request("search", #"{"query":"Comedy","mediaType":"tv","genreID":35,"page":1}"#)
        let invalidID = await request("search", #"{"query":"","mediaType":"tv","genreID":0,"page":1}"#)
        XCTAssertEqual([mixed.statusCode, mixedQuery.statusCode, invalidID.statusCode], [400, 400, 400])
        XCTAssertNil(controller.searchRequest)

        let browse = await request("search", #"{"query":" ","mediaType":"tv","genreID":35,"page":2}"#)
        XCTAssertEqual(browse.statusCode, 200)
        XCTAssertEqual(controller.searchRequest, .init(query: "", mediaType: .tv, genreID: 35, page: 2))
        XCTAssertEqual(controller.searchClientID, clientID)

        let invalidRecent = await request("recent", #"{"mediaType":"all","page":1}"#)
        XCTAssertEqual(invalidRecent.statusCode, 400)
        XCTAssertNil(controller.recentRequest)
        let recent = await request("recent", #"{"mediaType":"tv","page":2}"#)
        XCTAssertEqual(recent.statusCode, 200)
        XCTAssertEqual(controller.recentRequest, .init(mediaType: .tv, page: 2))
        XCTAssertEqual(controller.recentClientID, clientID)
    }

    @MainActor
    func testIMDbLiteSearchAndCompanyRoutesValidateAndForwardPairing() async throws {
        let controller = StubIMDbLiteController()
        let router = CargoRemoteAPIRouter(controller: controller, token: "test-token")
        let clientID = UUID()
        let search = "/v1/imdb-lite/search"
        let companies = "/v1/imdb-lite/companies"

        func request(_ route: String, _ json: String, authorized: Bool = true) async -> CargoAPIResponse {
            await router.handle(CargoAPIRequest(
                method: "POST", uri: route, headers: authorized
                    ? ["authorization": "Bearer test-token", "x-cargo-client-id": clientID.uuidString]
                    : [:],
                body: Data(json.utf8)
            ))
        }

        let unauthorized = await request(companies, #"{"query":"A24"}"#, authorized: false)
        let invalid = await request(search, #"{"query":"A24","mediaType":"all","companyID":0,"page":1}"#)
        let invalidPage = await request(search, #"{"query":"","mediaType":"tv","companyID":12,"page":501}"#)
        XCTAssertEqual(unauthorized.statusCode, 401)
        XCTAssertEqual(invalid.statusCode, 400)
        XCTAssertEqual(invalidPage.statusCode, 400)
        XCTAssertNil(controller.searchRequest)
        XCTAssertNil(controller.companyQuery)

        let lookup = await request(companies, #"{"query":" A24 "}"#)
        let browse = await request(search, #"{"query":"","mediaType":"movie","companyID":12,"page":2}"#)
        let list = try JSONDecoder().decode(CargoAPIEnvelope<[CargoIMDbLiteCompany]>.self, from: lookup.body)
        let page = try JSONDecoder().decode(CargoAPIEnvelope<CargoIMDbLiteSearchPage>.self, from: browse.body)
        XCTAssertEqual(lookup.statusCode, 200)
        XCTAssertEqual(browse.statusCode, 200)
        XCTAssertEqual(controller.companyQuery, "A24")
        XCTAssertEqual(controller.searchRequest?.companyID, 12)
        XCTAssertEqual(controller.searchRequest?.page, 2)
        XCTAssertEqual(controller.searchClientID, clientID)
        XCTAssertEqual(list.data?.map(\.name), ["A24"])
        XCTAssertEqual(page.data?.nextPage, 3)
    }

    @MainActor
    func testIMDbLiteTitleRouteRequiresPairingAndUsesTypedIdentity() async throws {
        let controller = StubIMDbLiteController()
        let router = CargoRemoteAPIRouter(controller: controller, token: "test-token")
        let route = "/v1/imdb-lite/title"
        let auth = ["authorization": "Bearer test-token"]
        let valid = Data(#"{"key":"tmdb:tv:125935"}"#.utf8)

        let unauthorized = await router.handle(CargoAPIRequest(method: "POST", uri: route, headers: [:], body: valid))
        let invalid = await router.handle(CargoAPIRequest(
            method: "POST", uri: route, headers: auth, body: Data(#"{"key":"tt12/foo"}"#.utf8)
        ))
        XCTAssertEqual(unauthorized.statusCode, 401)
        XCTAssertEqual(invalid.statusCode, 400)
        XCTAssertTrue(controller.keys.isEmpty)

        let response = await router.handle(CargoAPIRequest(method: "POST", uri: route, headers: auth, body: valid))
        let payload = try JSONDecoder().decode(CargoAPIEnvelope<CargoIMDbLiteTitle>.self, from: response.body)
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(controller.keys, [.tmdb(.tv, 125935)])
        XCTAssertEqual(payload.data?.directorOrCreator, ["Quinta Brunson"])
        XCTAssertEqual(payload.data?.cast.first?.role, "Janine Teagues")
        XCTAssertEqual(payload.data?.triviaURL?.host, "www.imdb.com")
        XCTAssertEqual(payload.data?.productionCompanies?.first?.name, "Fixture Productions")
    }

    @MainActor
    func testIMDbLiteSeasonRouteMergesLibraryAndLedgerStatus() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoSeasonRouteTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CargoStore(stateURL: directory.appendingPathComponent("state.json"))

        let item = LibraryItem(
            id: "show:Fixture Series (2022)",
            kind: .show,
            title: "Fixture Series",
            year: 2022,
            relativePath: "TV Shows/Fixture Series (2022)",
            sizeBytes: 100,
            addedAt: Date(),
            episodes: [1: [1]]
        )
        var state = store.snapshot()
        state.libraryItems = [item]
        state.metadata[item.id] = TMDBMetadata(
            tmdbID: 202,
            mediaType: .tv,
            title: "Fixture Series",
            year: 2022,
            posterPath: nil,
            overview: nil,
            voteAverage: nil,
            voteCount: nil,
            imdbID: "tt9990202",
            episodeCounts: [1: 3],
            fetchedAt: Date()
        )
        state.episodeLedger = [
            EpisodeLedgerEntry(imdbID: "tt9990202", season: 1, episode: 2, state: .skipped)
        ]
        try store.replace(with: state)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [IMDbLiteEnrichedFixtureProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let tmdbClient = TMDBClient(apiKey: "fixture", session: session)

        let coordinator = CargoCoordinator(store: store, client: StubPutIOClient(), chillClient: StubChillClient())
        let controller = CargoRemoteController(coordinator: coordinator, imdbLiteClient: tmdbClient)
        let router = CargoRemoteAPIRouter(controller: controller, token: "test-token")
        let route = "/v1/imdb-lite/season"
        let auth = ["authorization": "Bearer test-token"]
        let validBody = Data(#"{"tmdbID":202,"season":1}"#.utf8)

        let unauthorized = await router.handle(CargoAPIRequest(
            method: "POST", uri: route, headers: [:], body: validBody
        ))
        XCTAssertEqual(unauthorized.statusCode, 401)

        let invalidSeason = await router.handle(CargoAPIRequest(
            method: "POST", uri: route, headers: auth, body: Data(#"{"tmdbID":202,"season":0}"#.utf8)
        ))
        XCTAssertEqual(invalidSeason.statusCode, 400)

        let authorized = await router.handle(CargoAPIRequest(
            method: "POST", uri: route, headers: auth, body: validBody
        ))
        XCTAssertEqual(authorized.statusCode, 200)

        let envelope = try JSONDecoder().decode(CargoAPIEnvelope<CargoIMDbLiteSeason>.self, from: authorized.body)
        let season = try XCTUnwrap(envelope.data)
        XCTAssertEqual(season.tmdbID, 202)
        XCTAssertEqual(season.seasonNumber, 1)
        XCTAssertEqual(season.episodes.count, 3)

        let ep1 = season.episodes[0]
        XCTAssertEqual(ep1.episodeNumber, 1)
        XCTAssertEqual(ep1.libraryItemID, item.id)
        XCTAssertTrue(ep1.isAired)

        let ep2 = season.episodes[1]
        XCTAssertEqual(ep2.episodeNumber, 2)
        XCTAssertNil(ep2.libraryItemID)
        XCTAssertEqual(ep2.ledgerState, "skipped")
        XCTAssertTrue(ep2.isAired)

        let ep3 = season.episodes[2]
        XCTAssertEqual(ep3.episodeNumber, 3)
        XCTAssertNil(ep3.libraryItemID)
        XCTAssertFalse(ep3.isAired)
    }

    func testMacAndIPhoneShareOneToOneNavigationRegistry() {
        let expectedPrimary: [CargoNavigationDestination] = [.discover, .watchlist, .library]
        let expectedSecondary: [CargoNavigationDestination] = [
            .subscriptions, .transfers, .inbox, .files, .theater, .history
        ]
        XCTAssertEqual(CargoNavigationDestination.primaryDestinations, expectedPrimary)
        XCTAssertEqual(
            CargoNavigationDestination.secondaryDestinations,
            [.subscriptions, .transfers, .activity, .inbox, .files, .theater, .history]
        )
        XCTAssertEqual(CargoNavigationDestination.compactPrimary, expectedPrimary)
        // Zero-extension rule: Activity shows only while an extension has jobs.
        XCTAssertEqual(
            CargoNavigationDestination.compactMoreSections(showsActivity: false).flatMap(\.items),
            expectedSecondary + [.settings]
        )
        XCTAssertEqual(
            CargoNavigationDestination.macSidebarSections(showsActivity: true).flatMap(\.items),
            expectedPrimary + [.subscriptions, .transfers, .activity, .inbox, .files, .theater, .history]
        )
        XCTAssertEqual(CargoNavigationDestination.macSidebarOrder, expectedPrimary + expectedSecondary)
        XCTAssertEqual(
            CargoNavigationDestination.compactAll.filter { $0 != .settings },
            CargoNavigationDestination.macSidebarOrder
        )
        XCTAssertEqual(CargoNavigationDestination.defaultDestination, .discover)
        XCTAssertEqual(CargoNavigationDestination.discover.title, "Discover")
        XCTAssertEqual(CargoNavigationDestination.fromStoredIdentifier("titles"), .discover)
        XCTAssertEqual(CargoNavigationDestination.fromStoredIdentifier("chill"), .discover)
        XCTAssertEqual(try JSONDecoder().decode(CargoStartPage.self, from: Data(#""chill""#.utf8)), .discover)
    }

    func testChillModelsDecodeProtoJSONShape() throws {
        let resultData = Data(#"""
        {
          "id": "release-1",
          "title": "The Bear S03E02 1080p",
          "indexer": "example",
          "link": "magnet:?xt=urn:btih:release",
          "imdbId": "tt14452776",
          "peers": "3",
          "seeders": "42",
          "size": "1234567890",
          "releaseInfo": {
            "title": "The Bear",
            "year": 2024,
            "season": 3,
            "episode": 2,
            "resolution": "1080p",
            "codec": "x265"
          }
        }
        """#.utf8)

        let result = try JSONDecoder().decode(ChillSearchResult.self, from: resultData)
        XCTAssertEqual(result.seeders, 42)
        XCTAssertEqual(result.size, 1_234_567_890)
        XCTAssertEqual(result.releaseInfo?.season, 3)
        XCTAssertEqual(result.releaseInfo?.episode, 2)
        XCTAssertEqual(result.releaseTitle, "The Bear")

        let episodeData = Data(#"""
        {
          "title": "The Bear S03E02",
          "link": "magnet:?xt=urn:btih:episode",
          "size": "987654321",
          "seeders": "18",
          "seasonNumber": 3,
          "episodeNumber": 2
        }
        """#.utf8)
        let episode = try JSONDecoder().decode(ChillEpisodeDownload.self, from: episodeData)
        XCTAssertEqual(episode.size, 987_654_321)
        XCTAssertEqual(episode.seeders, 18)
        XCTAssertEqual(episode.seasonNumber, 3)
        XCTAssertEqual(episode.episodeNumber, 2)
    }

    func testChillMovieCatalogDecodesProtoJSONShape() throws {
        let movies = Data(#"""
        {
          "movies": [{
            "id": "movie-1",
            "title": "Arrival",
            "year": 2016,
            "titlePretty": "Arrival (2016)",
            "link": "magnet:?xt=urn:btih:movie",
            "peers": "12",
            "seeders": "8",
            "size": "2345678901",
            "posterUrl": "https://image.example/poster.jpg",
            "rating": 7.9,
            "externalUrl": "https://www.imdb.com/title/tt2543164/",
            "genres": ["Drama", "Science Fiction"]
          }]
        }
        """#.utf8)
        let movieResponse = try JSONDecoder().decode(CatalogMoviesEnvelope.self, from: movies)
        XCTAssertEqual(movieResponse.movies.first?.displayTitle, "Arrival (2016)")
        XCTAssertEqual(movieResponse.movies.first?.seeders, 8)
        XCTAssertEqual(movieResponse.movies.first?.size, 2_345_678_901)
        XCTAssertEqual(movieResponse.movies.first?.genres, ["Drama", "Science Fiction"])
    }

    private struct CatalogMoviesEnvelope: Decodable { let movies: [ChillMovie] }

    func testStateRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoTests-\(UUID().uuidString)", isDirectory: true)
        let stateURL = directory.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = CargoStore(stateURL: stateURL)
        var state = store.snapshot()
        state.transfers = [
            RemoteTransfer(
                id: 1001,
                name: "Roundtrip Episode",
                status: .downloading,
                progress: 0.5,
                sizeBytes: 1_000,
                updatedAt: Date()
            ),
            RemoteTransfer(
                id: 1002,
                name: "Roundtrip Movie",
                status: .completed,
                progress: 1,
                sizeBytes: 2_000,
                updatedAt: Date()
            )
        ]
        state.remoteFiles = [
            RemoteFile(
                id: 2001,
                name: "Roundtrip Movie.mkv",
                type: .video,
                parentID: 0,
                sizeBytes: 2_000,
                createdAt: Date()
            ),
            RemoteFile(
                id: 2002,
                name: "Roundtrip Shows",
                type: .folder,
                parentID: 0,
                sizeBytes: 0,
                createdAt: Date()
            )
        ]
        state.localJobs = [
            LocalSyncJob(
                id: UUID(),
                remoteFileID: 1002,
                name: "Roundtrip Movie",
                status: .queued,
                progress: 0,
                destination: nil,
                errorMessage: nil,
                updatedAt: Date()
            )
        ]
        state.history = [
            CargoHistoryEntry(
                id: UUID(),
                date: Date(),
                kind: .success,
                title: "Downloaded",
                detail: "Roundtrip Movie"
            )
        ]
        state.remoteMediaFiles = [state.remoteFiles[0]]
        state.remoteFolders = [state.remoteFiles[1]]
        let watchlistAddedAt = Date(timeIntervalSince1970: 1_735_689_600)
        state.imdbWatchlistItems = [
            IMDbWatchlistItem(
                id: "tt1234567",
                title: "Roundtrip Movie",
                year: 2026,
                titleType: "movie",
                addedAt: watchlistAddedAt
            )
        ]
        state.imdbWatchlistLastUpdated = Date()
        state.deletedRemoteFileIDs = [2001]
        state.seenRemoteMediaFileIDs = [2001]
        state.remoteMediaBaselineEstablished = true
        state.settings = CargoSettings(
            automaticSyncEnabled: false,
            automaticOrganizationEnabled: true,
            notificationsEnabled: false,
            launchAtLoginEnabled: false
        )
        try store.replace(with: state)

        XCTAssertEqual(store.snapshot().transfers.count, 2)

        let reloaded = CargoStore(stateURL: stateURL)
        XCTAssertEqual(reloaded.snapshot().transfers.map(\.id), [1001, 1002])
        XCTAssertEqual(reloaded.snapshot().remoteFiles.count, 2)
        XCTAssertEqual(reloaded.snapshot().localJobs.count, 1)
        XCTAssertEqual(reloaded.snapshot().history.count, 1)
        XCTAssertEqual(reloaded.snapshot().remoteMediaFiles.map(\.id), [2001])
        XCTAssertEqual(reloaded.snapshot().imdbWatchlistItems.map(\.id), ["tt1234567"])
        XCTAssertEqual(reloaded.snapshot().imdbWatchlistItems.first?.year, 2026)
        XCTAssertEqual(reloaded.snapshot().imdbWatchlistItems.first?.addedAt, watchlistAddedAt)
        XCTAssertNotNil(reloaded.snapshot().imdbWatchlistLastUpdated)
        XCTAssertEqual(reloaded.snapshot().deletedRemoteFileIDs, [2001])
        XCTAssertEqual(reloaded.snapshot().remoteFolders.map(\.id), [2002])
        XCTAssertEqual(reloaded.snapshot().seenRemoteMediaFileIDs, [2001])
        XCTAssertTrue(reloaded.snapshot().remoteMediaBaselineEstablished)
        XCTAssertFalse(reloaded.snapshot().settings.automaticSyncEnabled)
        XCTAssertTrue(reloaded.snapshot().settings.automaticOrganizationEnabled)
        XCTAssertFalse(reloaded.snapshot().settings.notificationsEnabled)
        XCTAssertFalse(reloaded.snapshot().settings.launchAtLoginEnabled)
        XCTAssertTrue(reloaded.snapshot().settings.automaticRemoteCleanupEnabled)
        XCTAssertTrue(reloaded.snapshot().settings.automaticInboxCleanupEnabled)
    }

    func testStatusesHaveHumanReadableNames() {
        XCTAssertEqual(RemoteTransferStatus.downloading.badge.text, "Transferring")
        XCTAssertEqual(LocalSyncStatus.needsReview.badge.text, "In Inbox")
    }

    func testRemoteCommandsRoundTripAsStableJSON() throws {
        let commands: [CargoRemoteCommand] = [
            .refresh,
            .searchChill(query: "The Bear 2024"),
            .sendChillResult(id: "release-1"),
            .sendChillRelease(url: "magnet:?xt=urn:btih:release", title: "Release 1"),
            .sendWatchlistRelease(imdbID: "tt2543164", url: "magnet:?xt=urn:btih:release", title: "Arrival", requestID: UUID()),
            .addTransfer(url: "magnet:?xt=urn:btih:release"),
            .cancelTransfer(id: 42),
            .retryTransfer(id: 43),
            .cleanFinishedTransfers,
            .requestExtraction(remoteFileID: 44),
            .openRemoteFolder(remoteFolderID: 46),
            .goBackRemoteFolder,
            .deleteRemoteFile(remoteFileID: 45),
            .enqueueLocalSync(remoteFileID: 99),
            .organizeLocalJob(id: UUID()),
            .skipInboxJob(id: UUID()),
            .organizeInboxItem(id: "Show/Show.S01E02.mkv"),
            .skipInboxItem(id: "Show/Show.S01E02.mkv"),
            .replaceInboxItem(id: "Movie.2024.2160p.mkv"),
            .refreshWatchlist,
            .refreshPersonalWatchlist(url: "https://www.imdb.com/user/ur123/watchlist/"),
            .clearFailedJobs,
            .clearHistory
        ]
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        for command in commands {
            let data = try encoder.encode(command)
            XCTAssertEqual(try decoder.decode(CargoRemoteCommand.self, from: data), command)
        }
    }

    @MainActor
    func testRemoteSnapshotDoesNotExposeLocalSecretsOrAbsolutePaths() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoRemoteTests-\(UUID().uuidString)", isDirectory: true)
        let store = CargoStore(stateURL: directory.appendingPathComponent("state.json"))
        defer { try? FileManager.default.removeItem(at: directory) }

        var state = store.snapshot()
        state.settings = CargoSettings(
            libraryRootBookmark: Data("SECURITY-SCOPED-BOOKMARK".utf8),
            libraryRootPath: "/Users/example/Media Library",
            openSubtitlesUsername: "subtitle-user",
            openSubtitlesAPIKey: "subtitle-secret"
        )
        state.localJobs = [
            LocalSyncJob(
                id: UUID(),
                remoteFileID: 100,
                name: "Movie.mkv",
                status: .failed,
                progress: 0.4,
                destination: "/Users/example/Media Library/_Inbox/Movie.mkv",
                errorMessage: "Could not read /Users/example/Media Library/_Inbox/Movie.mkv",
                updatedAt: Date()
            )
        ]
        state.libraryItems = [
            LibraryItem(
                id: "movie:Arrival (2016)",
                kind: .movie,
                title: "Arrival",
                year: 2016,
                relativePath: "Movies/Arrival (2016).mkv",
                sizeBytes: 100,
                addedAt: Date(),
                episodes: [:]
            )
        ]
        try store.replace(with: state)

        let controller = CargoRemoteController(coordinator: CargoCoordinator(store: store))
        let data = try JSONEncoder().encode(controller.snapshot())
        let json = String(decoding: data, as: UTF8.self)

        XCTAssertFalse(json.contains("SECURITY-SCOPED-BOOKMARK"))
        XCTAssertFalse(json.contains("/Users/example/Media Library"))
        XCTAssertFalse(json.contains("subtitle-user"))
        XCTAssertFalse(json.contains("subtitle-secret"))
        XCTAssertTrue(json.replacingOccurrences(of: "\\/", with: "/").contains("Movies/Arrival (2016).mkv"))
    }

    @MainActor
    func testRemoteSnapshotUsesTheRequestingClientsPersonalWatchlist() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoClientWatchlistTests-\(UUID().uuidString)", isDirectory: true)
        let store = CargoStore(stateURL: directory.appendingPathComponent("state.json"))
        defer { try? FileManager.default.removeItem(at: directory) }

        let clientID = UUID()
        var state = store.snapshot()
        state.imdbWatchlistItems = [IMDbWatchlistItem(id: "tt-shared", title: "Shared")]
        state.clientWatchlists[clientID.uuidString.lowercased()] = CargoClientWatchlist(
            url: "https://www.imdb.com/user/ur123/watchlist/",
            items: [IMDbWatchlistItem(id: "tt-personal", title: "Personal")],
            status: "Updated just now · 1 title"
        )
        try store.replace(with: state)

        let controller = CargoRemoteController(coordinator: CargoCoordinator(store: store))
        let personal = controller.snapshot(clientID: clientID)
        let resident = controller.snapshot()

        XCTAssertEqual(personal.watchlist.map(\.id), ["tt-personal"])
        XCTAssertEqual(personal.watchlistURL, "https://www.imdb.com/user/ur123/watchlist/")
        XCTAssertEqual(resident.watchlist.map(\.id), ["tt-shared"])
        let unconfigured = controller.snapshot(clientID: UUID())
        XCTAssertEqual(unconfigured.watchlist.map(\.id), ["tt-shared"])
        XCTAssertNil(unconfigured.watchlistURL)
    }

    @MainActor
    func testWatchlistReleaseTracksTransferAndSkipsDuplicateRequests() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoWatchlistAcquisitionTests-\(UUID().uuidString)", isDirectory: true)
        let store = CargoStore(stateURL: directory.appendingPathComponent("state.json"))
        defer { try? FileManager.default.removeItem(at: directory) }
        let item = IMDbWatchlistItem(id: "tt2543164", title: "Arrival", year: 2016, titleType: "movie")
        let release = "Arrival.2016.1080p"
        let recorder = WatchlistHandoffRecorder()
        let coordinator = CargoCoordinator(
            store: store,
            client: StubPutIOClient(transfers: [RemoteTransfer(
                id: 42, name: release, status: .downloading, progress: 0, sizeBytes: 9, updatedAt: Date()
            )]),
            chillClient: StubChillClient(handoff: { try await recorder.addTransfer() })
        )
        coordinator.putIOStatus = "Connected as test"
        coordinator.state.imdbWatchlistItems = [item]
        let controller = CargoRemoteController(coordinator: coordinator)
        let command = CargoRemoteCommand.sendWatchlistRelease(
            imdbID: item.id, url: "magnet:?xt=urn:btih:release", title: release, requestID: UUID()
        )
        let snapshot = try await controller.execute(command)
        XCTAssertEqual(snapshot.watchlist.first?.progress, .transferring)
        _ = try await controller.execute(command)
        let count = await recorder.count
        XCTAssertEqual(count, 1)
        let reloaded = CargoStore(stateURL: store.stateURL).snapshot()
        XCTAssertEqual(reloaded.watchlistAcquisitions.values.first?.transferID, 42)

        let fileID = 111
        coordinator.state.transfers[0].fileID = fileID
        coordinator.reconcileWatchlistAcquisitions()
        coordinator.state.localJobs = [LocalSyncJob(
            id: UUID(), remoteFileID: fileID, name: "alternate-release.mkv", status: .needsReview,
            progress: 1, destination: nil, errorMessage: nil, updatedAt: Date()
        )]
        XCTAssertEqual(controller.snapshot().watchlist.first?.progress, .inInbox)
        let relativePath = "Movies/Alternate Title (2016).mkv"
        coordinator.state.settings.libraryRootPath = directory.path
        coordinator.state.localJobs[0].status = .completed
        coordinator.state.localJobs[0].destination = directory.appendingPathComponent(relativePath).path
        coordinator.state.libraryItems = [LibraryItem(
            id: "movie:Alternate Title (2016)", kind: .movie, title: "Alternate Title", year: 2016,
            relativePath: relativePath, sizeBytes: 9, addedAt: Date(), episodes: [:]
        )]
        coordinator.watchlistLibraryAvailable = true
        XCTAssertEqual(controller.snapshot().watchlist.first?.progress, .inLibrary)
        coordinator.watchlistLibraryAvailable = false
        XCTAssertEqual(controller.snapshot().watchlist.first?.progress, .libraryOffline)
    }

    @MainActor
    func testWatchlistReleaseReconcilesALostResponseBeforeRetrying() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoWatchlistRetryTests-\(UUID().uuidString)", isDirectory: true)
        let store = CargoStore(stateURL: directory.appendingPathComponent("state.json"))
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = WatchlistHandoffRecorder(losesResponse: true)
        let coordinator = CargoCoordinator(store: store, client: StubPutIOClient(),
            chillClient: StubChillClient(handoff: { try await recorder.addTransfer() }))
        coordinator.putIOStatus = "Connected as test"
        let item = IMDbWatchlistItem(id: "tt2543164", title: "Arrival", year: 2016, titleType: "movie")
        let release = "Arrival.2016.1080p"
        let requestID = UUID()
        let url = "magnet:?xt=urn:btih:release"
        for id in [requestID, requestID, UUID()] {
            do {
                try await coordinator.sendWatchlistRelease(for: item, url: url, title: release, requestID: id)
                XCTFail("An unconfirmed transfer must not report success")
            } catch {
                XCTAssertEqual(coordinator.watchlistProgress(for: item), .submissionUncertain)
            }
        }

        coordinator.state.transfers = [RemoteTransfer(
            id: 42, name: release, status: .downloading, progress: 0, sizeBytes: 9, updatedAt: Date(), createdAt: Date()
        )]
        coordinator.reconcileWatchlistAcquisitions()
        try await coordinator.sendWatchlistRelease(for: item, url: url, title: release, requestID: requestID)
        XCTAssertEqual(coordinator.watchlistProgress(for: item), .transferring)
        let count = await recorder.count
        XCTAssertEqual(count, 1)
    }

    @MainActor
    func testRemoteAPIRequiresBearerTokenAndUsesStableEnvelopes() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoAPITests-\(UUID().uuidString)", isDirectory: true)
        let store = CargoStore(stateURL: directory.appendingPathComponent("state.json"))
        defer { try? FileManager.default.removeItem(at: directory) }

        var state = store.snapshot()
        state.settings = CargoSettings(
            libraryRootBookmark: Data("BOOKMARK".utf8),
            libraryRootPath: "/Users/example/Library",
            openSubtitlesAPIKey: "secret"
        )
        try store.replace(with: state)

        // Stub clients: without them the test reads the Keychain token and calls
        // the live Chill API, which CI cannot do.
        let coordinator = CargoCoordinator(store: store, client: StubPutIOClient(), chillClient: StubChillClient())
        await coordinator.verifyChillConnection()
        let controller = CargoRemoteController(coordinator: coordinator)
        let router = CargoRemoteAPIRouter(controller: controller, token: "test-token")

        let unauthorized = await router.handle(
            CargoAPIRequest(method: "GET", uri: "/v1/health", headers: [:], body: Data())
        )
        XCTAssertEqual(unauthorized.statusCode, 401)
        XCTAssertTrue(String(decoding: unauthorized.body, as: UTF8.self).contains("\"ok\":false"))

        let health = await router.handle(
            CargoAPIRequest(
                method: "GET",
                uri: "/v1/health",
                headers: ["authorization": "Bearer test-token"],
                body: Data()
            )
        )
        XCTAssertEqual(health.statusCode, 200)
        let healthJSON = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: health.body) as? [String: Any]
        )
        XCTAssertEqual(healthJSON["ok"] as? Bool, true)
        XCTAssertNotNil(healthJSON["requestID"] as? String)
        XCTAssertEqual(
            (healthJSON["data"] as? [String: Any])?["apiVersion"] as? String,
            "v1"
        )

        let metricsPath = "/v1/connection/metrics"
        let unauthorizedMetrics = await router.handle(
            CargoAPIRequest(method: "GET", uri: metricsPath, headers: [:], body: Data())
        )
        XCTAssertEqual(unauthorizedMetrics.statusCode, 401)
        let metrics = await router.handle(
            CargoAPIRequest(method: "GET", uri: metricsPath, headers: ["authorization": "Bearer test-token"], body: Data())
        )
        XCTAssertEqual(metrics.statusCode, 200)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let sample = try XCTUnwrap(try decoder.decode(CargoAPIEnvelope<CargoConnectionMetrics>.self, from: metrics.body).data)
        XCTAssertLessThan(abs(sample.sampledAt.timeIntervalSinceNow), 5)

        let stateResponse = await router.handle(
            CargoAPIRequest(
                method: "GET",
                uri: "/v1/state",
                headers: ["authorization": "Bearer test-token"],
                body: Data()
            )
        )
        let stateJSON = String(decoding: stateResponse.body, as: UTF8.self)
        XCTAssertEqual(stateResponse.statusCode, 200)
        XCTAssertFalse(stateJSON.contains("BOOKMARK"))
        XCTAssertFalse(stateJSON.contains("/Users/example/Library"))
        XCTAssertFalse(stateJSON.contains("secret"))

        let searchBody = try JSONEncoder().encode(CargoAPISearchRequest(query: "Arrival 2016"))
        let search = await router.handle(
            CargoAPIRequest(
                method: "POST",
                uri: "/v1/discover/search",
                headers: ["authorization": "Bearer test-token"],
                body: searchBody
            )
        )
        XCTAssertEqual(search.statusCode, 200)
        let searchJSON = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: search.body) as? [String: Any]
        )
        XCTAssertEqual(searchJSON["ok"] as? Bool, true)
        XCTAssertEqual(
            (searchJSON["data"] as? [String: Any])?["query"] as? String,
            "Arrival 2016"
        )
    }

    @MainActor
    func testRemoteDiscoveryRouteIsPublicAndIdentifiesCargo() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoDiscoveryAPITests-\(UUID().uuidString)", isDirectory: true)
        let store = CargoStore(stateURL: directory.appendingPathComponent("state.json"))
        defer { try? FileManager.default.removeItem(at: directory) }

        let residentID = UUID()
        let registry = CargoRemotePresenceRegistry(residentID: residentID, residentName: "Main Cargo")
        let controller = CargoRemoteController(coordinator: CargoCoordinator(store: store))
        let router = CargoRemoteAPIRouter(controller: controller, token: "test-token", presenceRegistry: registry)
        let response = await router.handle(
            CargoAPIRequest(method: "GET", uri: "/v1/discovery", headers: [:], body: Data())
        )

        XCTAssertEqual(response.statusCode, 200)
        let envelope = try JSONDecoder().decode(CargoAPIEnvelope<CargoRemoteDiscovery>.self, from: response.body)
        XCTAssertTrue(envelope.ok)
        XCTAssertEqual(envelope.data?.service, "Cargo")
        XCTAssertEqual(envelope.data?.instanceID, residentID)
        XCTAssertEqual(envelope.data?.name, "Main Cargo")
    }

    func testTailscaleStatusParserReadsPeerNamesAndAddresses() throws {
        let status = Data(#"""
        {
          "Self": {"DNSName":"this.tailnet.ts.net.","HostName":"this","OS":"macOS","Online":true,"TailscaleIPs":["100.64.0.1"]},
          "Peer": {
            "node-key:abc": {"DNSName":"cargo.tailnet.ts.net.","HostName":"cargo","OS":"macOS","Online":true,"TailscaleIPs":["100.64.0.2"]}
          }
        }
        """#.utf8)

        let peers = try CargoTailscaleDiscovery.parseStatus(status)
        XCTAssertEqual(peers.count, 1)
        XCTAssertEqual(peers.first?.name, "cargo.tailnet.ts.net.")
        XCTAssertEqual(peers.first?.address, "100.64.0.2")
        XCTAssertEqual(peers.first?.platform, "macOS")
    }

    func testTailscaleStatusParserAcceptsEmptyAndArrayPeerLists() throws {
        let emptyStatus = Data(#"{"Self":{"DNSName":"this.tailnet.ts.net."},"Peer":null}"#.utf8)
        XCTAssertTrue(try CargoTailscaleDiscovery.parseStatus(emptyStatus).isEmpty)

        let arrayStatus = Data(#"{"Self":{"DNSName":"this.tailnet.ts.net."},"Peer":[{"DNSName":"cargo.tailnet.ts.net.","TailscaleIPs":["100.64.0.2"]}]}"#.utf8)
        let peers = try CargoTailscaleDiscovery.parseStatus(arrayStatus)
        XCTAssertEqual(peers.first?.name, "cargo.tailnet.ts.net.")
        XCTAssertEqual(peers.first?.address, "100.64.0.2")
    }

    func testPairingLinkRoundTripsAndRejectsOtherInput() {
        let link = CargoPairingLink(serverURL: "http://mini-4p.tailb7e9cf.ts.net:39817", token: "ab+c/d=e")
        let string = link.urlString
        XCTAssertTrue(string.hasPrefix("cargo://pair?"))
        XCTAssertEqual(CargoPairingLink(parsing: " \(string)\n"), link)
        XCTAssertEqual(CargoPairingLink(parsing: URL(string: string)!), link)
        XCTAssertNil(CargoPairingLink(parsing: "http://192.168.1.20:39817"))
        XCTAssertNil(CargoPairingLink(parsing: "cargo://pair?url=http://x:1"))
    }

    func testTailscaleStatusParserSurfacesPlainTextCLIMessages() {
        // The App Store binary prints this (and exits 0) when it thinks it is the GUI.
        let text = Data("The Tailscale GUI failed to start: The operation couldn’t be completed.\n".utf8)
        XCTAssertThrowsError(try CargoTailscaleDiscovery.parseStatus(text)) { error in
            guard case .cliMessage(let message) = error as? CargoTailscaleDiscoveryError else {
                return XCTFail("expected cliMessage, got \(error)")
            }
            XCTAssertTrue(message.hasPrefix("The Tailscale GUI failed to start"))
        }
    }

    @MainActor
    func testRemoteAPIExecutesCommandsThroughCommandRoute() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoCommandAPITests-\(UUID().uuidString)", isDirectory: true)
        let store = CargoStore(stateURL: directory.appendingPathComponent("state.json"))
        defer { try? FileManager.default.removeItem(at: directory) }

        let controller = CargoRemoteController(coordinator: CargoCoordinator(store: store))
        let router = CargoRemoteAPIRouter(controller: controller, token: "test-token")
        let body = try JSONEncoder().encode(CargoRemoteCommand.searchChill(query: ""))

        let response = await router.handle(
            CargoAPIRequest(
                method: "POST",
                uri: "/v1/commands",
                headers: ["authorization": "Bearer test-token"],
                body: body
            )
        )

        XCTAssertEqual(response.statusCode, 200)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        XCTAssertEqual(json["ok"] as? Bool, true)
        XCTAssertNotNil((json["data"] as? [String: Any])?["generatedAt"])
    }

    @MainActor
    func testRemoteEventsExposeRevisionedChanges() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoEventAPITests-\(UUID().uuidString)", isDirectory: true)
        let store = CargoStore(stateURL: directory.appendingPathComponent("state.json"))
        defer { try? FileManager.default.removeItem(at: directory) }

        let feed = CargoRemoteEventFeed()
        let controller = CargoRemoteController(coordinator: CargoCoordinator(store: store))
        let router = CargoRemoteAPIRouter(controller: controller, token: "test-token", eventFeed: feed)

        func eventData(_ uri: String) async throws -> [String: Any] {
            let response = await router.handle(
                CargoAPIRequest(
                    method: "GET",
                    uri: uri,
                    headers: ["authorization": "Bearer test-token"],
                    body: Data()
                )
            )
            XCTAssertEqual(response.statusCode, 200)
            let envelope = try XCTUnwrap(try JSONSerialization.jsonObject(with: response.body) as? [String: Any])
            return try XCTUnwrap(envelope["data"] as? [String: Any])
        }

        let initial = try await eventData("/v1/events")
        XCTAssertEqual(initial["revision"] as? Int, 0)
        XCTAssertEqual(initial["changed"] as? Bool, true)

        let unchanged = try await eventData("/v1/events?since=0")
        XCTAssertEqual(unchanged["changed"] as? Bool, false)
        XCTAssertNil(unchanged["snapshot"])

        feed.publish()
        let changed = try await eventData("/v1/events?since=0")
        XCTAssertEqual(changed["revision"] as? Int, 1)
        XCTAssertEqual(changed["changed"] as? Bool, true)
        XCTAssertNotNil(changed["snapshot"])
    }

    @MainActor
    func testEventLongPollHoldsUntilAChangeOrTheTimeEnds() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoLongPollTests-\(UUID().uuidString)", isDirectory: true)
        let store = CargoStore(stateURL: directory.appendingPathComponent("state.json"))
        defer { try? FileManager.default.removeItem(at: directory) }

        let feed = CargoRemoteEventFeed()
        let controller = CargoRemoteController(coordinator: CargoCoordinator(store: store))
        let router = CargoRemoteAPIRouter(controller: controller, token: "test-token", eventFeed: feed)

        func eventResponse(_ uri: String) async -> CargoAPIResponse {
            await router.handle(
                CargoAPIRequest(method: "GET", uri: uri, headers: ["authorization": "Bearer test-token"], body: Data())
            )
        }
        func data(_ response: CargoAPIResponse) throws -> [String: Any] {
            XCTAssertEqual(response.statusCode, 200)
            let envelope = try XCTUnwrap(try JSONSerialization.jsonObject(with: response.body) as? [String: Any])
            return try XCTUnwrap(envelope["data"] as? [String: Any])
        }

        // No change: the answer comes at the end of the wait with `changed: false`.
        let started = Date()
        let idle = try data(await eventResponse("/v1/events?since=0&wait=1"))
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.9)
        XCTAssertEqual(idle["changed"] as? Bool, false)
        XCTAssertNil(idle["snapshot"])

        // A publish during the wait ends it at once, with the snapshot.
        let held = Task { @MainActor in await eventResponse("/v1/events?since=0&wait=20") }
        try await Task.sleep(nanoseconds: 200_000_000)
        let publishedAt = Date()
        feed.publish()
        let woken = try data(await held.value)
        XCTAssertLessThan(Date().timeIntervalSince(publishedAt), 2)
        XCTAssertEqual(woken["revision"] as? Int, 1)
        XCTAssertEqual(woken["changed"] as? Bool, true)
        XCTAssertNotNil(woken["snapshot"])

        // A client that is behind gets the answer at once, and a call with no wait never holds.
        let behind = Date()
        let late = try data(await eventResponse("/v1/events?since=0&wait=20"))
        XCTAssertEqual(late["changed"] as? Bool, true)
        let noWait = try data(await eventResponse("/v1/events?since=1"))
        XCTAssertEqual(noWait["changed"] as? Bool, false)
        XCTAssertLessThan(Date().timeIntervalSince(behind), 2)

        // A bad wait is a 400, like a bad since.
        let bad = await eventResponse("/v1/events?since=1&wait=soon")
        XCTAssertEqual(bad.statusCode, 400)
        let negative = await eventResponse("/v1/events?since=1&wait=-3")
        XCTAssertEqual(negative.statusCode, 400)
    }

    @MainActor
    func testEventFeedWaiterEndsOnCancelAndOnPublish() async {
        let feed = CargoRemoteEventFeed()
        let cancelled = Task { @MainActor in await feed.waitForChange(after: 0, timeout: 30) }
        try? await Task.sleep(nanoseconds: 100_000_000)
        let started = Date()
        cancelled.cancel()
        await cancelled.value
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)

        let first = Task { @MainActor in await feed.waitForChange(after: 0, timeout: 30) }
        let second = Task { @MainActor in await feed.waitForChange(after: 0, timeout: 30) }
        try? await Task.sleep(nanoseconds: 100_000_000)
        feed.publish()
        await first.value
        await second.value
        XCTAssertEqual(feed.revision, 1)
    }

    @MainActor
    func testRemoteAPIClientReadsAndCommandsAgainstHTTPServer() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoClientAPITests-\(UUID().uuidString)", isDirectory: true)
        let store = CargoStore(stateURL: directory.appendingPathComponent("state.json"))
        defer { try? FileManager.default.removeItem(at: directory) }

        let controller = CargoRemoteController(coordinator: CargoCoordinator(store: store))
        let router = CargoRemoteAPIRouter(controller: controller, token: "test-token")
        let server = CargoHTTPServer(configuration: .init(host: "127.0.0.1", port: 0)) { request in
            await router.handle(request)
        }
        try server.start()
        defer { server.stop() }

        let port = try XCTUnwrap(server.localAddress?.port)
        let client = CargoRemoteAPIClient(
            baseURL: try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)")),
            token: "test-token"
        )
        let health = try await client.health()
        let snapshot = try await client.snapshot()
        XCTAssertEqual(health.apiVersion, "v1")
        XCTAssertEqual(snapshot.remoteFolderID, 0)
        _ = try await client.execute(.searchChill(query: ""))

        let clientID = UUID()
        let registered = try await client.registerPresence(
            CargoRemotePresenceRegistration(id: clientID, name: "Bedroom Cargo", platform: "macOS")
        )
        XCTAssertEqual(registered.clients.map(\.id), [clientID])
        let heartbeat = try await client.heartbeatPresence(clientID: clientID)
        XCTAssertEqual(heartbeat.clients.first?.name, "Bedroom Cargo")
        let unregistered = try await client.unregisterPresence(clientID: clientID)
        XCTAssertTrue(unregistered.clients.isEmpty)
    }

    @MainActor
    func testRemotePresenceLeasesExpireAfterMissingHeartbeats() {
        let registry = CargoRemotePresenceRegistry(residentName: "Main Cargo", leaseDuration: 10)
        let start = Date(timeIntervalSince1970: 100)
        let id = UUID()

        _ = registry.register(
            CargoRemotePresenceRegistration(id: id, name: "Travel Cargo", platform: "macOS"),
            now: start
        )
        XCTAssertEqual(registry.snapshot(now: start.addingTimeInterval(9)).clients.count, 1)
        XCTAssertTrue(registry.snapshot(now: start.addingTimeInterval(11)).clients.isEmpty)
    }

    func testRemoteNetworkScopeDefaultsToLoopbackAndPersists() throws {
        let settings = CargoSettings()
        XCTAssertEqual(settings.remoteNetworkScope, .localhost)
        XCTAssertEqual(settings.remoteNetworkScope.bindHost, "127.0.0.1")
        XCTAssertEqual(CargoHTTPServer.Configuration.localNetwork.host, "0.0.0.0")

        let encoded = try JSONEncoder().encode(CargoSettings(remoteNetworkScope: .localNetwork))
        let decoded = try JSONDecoder().decode(CargoSettings.self, from: encoded)
        XCTAssertEqual(decoded.remoteNetworkScope, .localNetwork)
    }

    func testRemoteProjectionDoesNotExposeTokenizedLinks() throws {
        let result = try JSONDecoder().decode(
            ChillSearchResult.self,
            from: Data(#"{"id":"1","title":"Arrival","indexer":"test","link":"https://api.chill.institute/download/test?download_token=secret","peers":1,"seeders":2,"size":3,"source":"test","uploadedAt":"2026-01-01T00:00:00Z"}"#.utf8)
        )

        XCTAssertEqual(CargoRemoteSearchResult(result).link, "")
    }

    func testRemoteHTTPServerStartsAndStopsCleanly() throws {
        let server = CargoHTTPServer(
            configuration: .init(host: "127.0.0.1", port: 0)
        ) { _ in
            CargoAPIResponse(
                statusCode: 200,
                requestID: UUID().uuidString,
                body: Data(#"{"ok":true}"#.utf8)
            )
        }
        try server.start()
        XCTAssertNotNil(server.localAddress?.port)
        server.stop()
        server.stop()
    }

    func testLibraryOrganizerPreviewsMovieAndTVDestinations() {
        let settings = CargoSettings(
            stagingDirectoryName: ".inbox",
            moviesDirectoryName: "Films",
            tvShowsDirectoryName: "Series"
        )

        let movie = LibraryOrganizer.preview(for: "Arrival.2016.1080p.mkv", settings: settings)
        XCTAssertEqual(movie.kind, .movie)
        XCTAssertEqual(movie.relativePath, "Films/Arrival (2016).mkv")

        let episode = LibraryOrganizer.preview(for: "Severance.S02E03.1080p.mkv", settings: settings)
        XCTAssertEqual(episode.kind, .tvEpisode)
        XCTAssertEqual(episode.relativePath, "Series/Severance/Season 02/Severance - S02E03.mkv")
    }

    func testLibraryOrganizerCleansMovieAndTVReleaseNames() {
        let settings = CargoSettings()

        let dune = LibraryOrganizer.preview(
            for: "Jodorowsky's Dune (2013) (1080p BDRip x265 10bit EAC3 5.1 - timesuck).mkv",
            settings: settings
        )
        XCTAssertEqual(dune.relativePath, "Movies/Jodorowsky's Dune (2013).mkv")

        let sin = LibraryOrganizer.preview(
            for: "A.Touch.Of.Sin.2013.1080p.BluRay.x264.AAC5.1-[YTS.MX].mkv",
            settings: settings
        )
        XCTAssertEqual(sin.relativePath, "Movies/A Touch Of Sin (2013).mkv")

        let episode = LibraryOrganizer.preview(
            for: "Adults.2025.S02E01.1080p.WEB.h264-ETHEL[EZTVx.to].mkv",
            settings: settings
        )
        XCTAssertEqual(
            episode.relativePath,
            "TV Shows/Adults (2025)/Season 02/Adults (2025) - S02E01.mkv"
        )

        let subtitle = LibraryOrganizer.preview(for: "Adults.S02E01.srt", settings: settings)
        XCTAssertEqual(subtitle.kind, .review)
        XCTAssertNil(subtitle.relativePath)
    }

    func testLibraryOrganizerUsesTheExistingShowFolder() {
        func show(_ relativePath: String) -> Cargo.LibraryItem {
            let (title, year) = LibraryIndex.titleAndYear(from: (relativePath as NSString).lastPathComponent)
            return Cargo.LibraryItem(
                id: "show:\(relativePath)", kind: .show, title: title, year: year, relativePath: relativePath,
                sizeBytes: 1, addedAt: .distantPast, episodes: [1: [1]]
            )
        }
        func path(_ fileName: String, _ folders: [String], shelf: CargoShelf? = nil) -> String? {
            LibraryOrganizer.preview(
                for: fileName, settings: CargoSettings(), shelf: shelf, existingShows: folders.map(show)
            ).relativePath
        }

        XCTAssertEqual(
            path("Adults.2025.S02E01.1080p.WEB.h264-ETHEL.mkv", ["TV Shows/Adults"]),
            "TV Shows/Adults/Season 02/Adults - S02E01.mkv"
        )
        XCTAssertEqual(
            path("Adults.S03E01.mkv", ["TV Shows/Adults (2025)"]),
            "TV Shows/Adults (2025)/Season 03/Adults (2025) - S03E01.mkv"
        )
        XCTAssertEqual(
            path("Dune.S01E01.mkv", ["TV Shows/Dune (1984)", "TV Shows/Dune (2021)"]),
            "TV Shows/Dune/Season 01/Dune - S01E01.mkv"
        )
        XCTAssertEqual(
            path("Dune.2021.S01E01.mkv", ["TV Shows/Dune (1984)"]),
            "TV Shows/Dune (2021)/Season 01/Dune (2021) - S01E01.mkv"
        )
        let docs = CargoShelf(id: "docs", name: "Docs", folderName: "Docs")
        XCTAssertEqual(
            path("Planet.Earth.2006.S02E01.mkv", ["Docs/Planet Earth"], shelf: docs),
            "Docs/Planet Earth/Season 02/Planet Earth - S02E01.mkv"
        )
        XCTAssertEqual(
            path("Planet.Earth.2006.S02E01.mkv", ["Docs/Planet Earth"]),
            "TV Shows/Planet Earth (2006)/Season 02/Planet Earth (2006) - S02E01.mkv"
        )
    }

    func testLibraryOrganizerCleansIndexerPrefixesAndReleaseLabels() {
        let movie = "www.UIndex.org    -    Close-Up 1990 Criterion 1080p BluRay x264-OFT"
        XCTAssertEqual(LibraryOrganizer.displayTitle(for: movie), "Close-Up (1990)")
        XCTAssertEqual(LibraryOrganizer.preview(for: movie + ".mkv", settings: .default).relativePath, "Movies/Close-Up (1990).mkv")
        XCTAssertEqual(LibraryOrganizer.displayTitle(for: "Close.Up.1990.1080p"), "Close Up (1990)")
        XCTAssertEqual(LibraryOrganizer.displayTitle(for: "Blade.Runner.2049.2017.1080p.mkv"), "Blade Runner 2049 (2017)")

        let episode = "www.UIndex.org - Blade Runner 2099 S01E01 Hades 2160p WEB-DL"
        XCTAssertEqual(LibraryOrganizer.displayTitle(for: episode), "Blade Runner 2099 · S01E01")
        XCTAssertEqual(LibraryOrganizer.parsedEpisode(from: episode)?.showTitle, "Blade Runner 2099")
        XCTAssertNil(LibraryOrganizer.parsedEpisode(from: episode)?.year)
    }

    @MainActor
    func testOnlyVideoRemoteFilesCanBeQueued() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoMediaQueueTests-\(UUID().uuidString)", isDirectory: true)
        let stateURL = directory.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = CargoStore(stateURL: stateURL)
        var state = store.snapshot()
        state.remoteFiles = [
            RemoteFile(
                id: 61,
                name: "Movie.mkv",
                type: .video,
                parentID: 0,
                sizeBytes: 4,
                createdAt: Date()
            ),
            RemoteFile(
                id: 62,
                name: "Movie.srt",
                type: .other,
                parentID: 0,
                sizeBytes: 1,
                createdAt: Date()
            ),
            RemoteFile(
                id: 63,
                name: "Movie.jpg",
                type: .image,
                parentID: 0,
                sizeBytes: 1,
                createdAt: Date()
            )
        ]
        try store.replace(with: state)

        let coordinator = CargoCoordinator(store: store, client: StubPutIOClient())
        coordinator.enqueueLocalSync(remoteFileID: 62)
        coordinator.enqueueLocalSync(remoteFileID: 63)
        XCTAssertTrue(coordinator.state.localJobs.isEmpty)

        coordinator.enqueueLocalSync(remoteFileID: 61)
        XCTAssertEqual(coordinator.state.localJobs.map(\.remoteFileID), [61])
    }

    @MainActor
    func testBackgroundQueueOrdersEpisodesForEachSeries() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoBackgroundTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CargoStore(stateURL: directory.appendingPathComponent("state.json"))
        let coordinator = CargoCoordinator(store: store, client: StubPutIOClient())
        let files: [(name: String, status: LocalSyncStatus)] = [
            ("Show.S02E01.mkv", .queued),
            ("Another.Show.S01E02.mkv", .queued),
            ("Film.2026.mkv", .queued),
            ("Show.S01E01.mkv", .downloading),
            ("Another.Show.S01E01.mkv", .failed),
            ("Show.S01E03.mkv", .queued)
        ]
        let jobs = files.enumerated().map { index, file in
            LocalSyncJob(
                id: UUID(), remoteFileID: index + 1, name: file.name, status: file.status,
                progress: 0, destination: nil, errorMessage: nil, updatedAt: .distantPast
            )
        }
        coordinator.state.localJobs = jobs

        XCTAssertEqual(coordinator.queuedLocalSyncIDs(), [jobs[3].id, jobs[1].id, jobs[2].id, jobs[5].id, jobs[0].id])
    }

    @MainActor
    func testBackgroundCycleDownloadsAndOrganizesNewCompletedTransfer() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoBackgroundTests-\(UUID().uuidString)", isDirectory: true)
        let stateURL = directory.appendingPathComponent("state.json")
        let libraryRoot = directory.appendingPathComponent("Library", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let newFile = RemoteFile(
            id: 71,
            name: "New.Movie.2026.1080p.mkv",
            type: .video,
            parentID: 0,
            sizeBytes: 9,
            createdAt: Date()
        )
        let showsFolder = RemoteFile(
            id: 80,
            name: "Shows",
            type: .folder,
            parentID: 0,
            sizeBytes: 0,
            createdAt: Date()
        )
        let previousTransfer = RemoteTransfer(
            id: 70,
            name: "Previous.Movie.mkv",
            status: .completed,
            progress: 1,
            sizeBytes: 4,
            updatedAt: Date()
        )
        let newTransfer = RemoteTransfer(
            id: 71,
            name: newFile.name,
            status: .completed,
            progress: 1,
            sizeBytes: 4,
            updatedAt: Date()
        )

        let store = CargoStore(stateURL: stateURL)
        var state = store.snapshot()
        state.settings = CargoSettings(libraryRootPath: libraryRoot.path, imdbWatchlistURL: "")
        // The subtitle step runs in its own task and would add a History line at any point.
        state.settings.automaticSubtitlesEnabled = false
        state.seenRemoteMediaFileIDs = [previousTransfer.id]
        state.remoteMediaBaselineEstablished = true
        try store.replace(with: state)

        let coordinator = CargoCoordinator(
            store: store,
            client: StubPutIOClient(
                transfers: [previousTransfer, newTransfer],
                filesByParent: [0: [showsFolder], 80: [newFile]]
            )
        )
        let summary = await coordinator.runBackgroundCycle()

        let job = try XCTUnwrap(coordinator.state.localJobs.first)
        XCTAssertEqual(job.status, .completed)
        XCTAssertTrue(job.destination?.hasSuffix("Movies/New Movie (2026).mkv") == true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: job.destination!))
        XCTAssertEqual(summary.discovered, ["Shows/New.Movie.2026.1080p.mkv"])
        XCTAssertEqual(summary.downloaded, [newFile.name])
        XCTAssertEqual(summary.organized, [newFile.name])
        XCTAssertEqual(summary.deleted, [newFile.name])
        XCTAssertTrue(summary.failures.isEmpty)
        XCTAssertEqual(
            coordinator.state.history.map(\.title),
            ["Organized", "Deleted from Put.io", "Downloaded", "New Put.io media found"]
        )
    }

    func testPutIOTransferMappingNormalizesPercentAndStatus() throws {
        let data = Data(
            """
            {"transfers":[{"id":7,"name":"Episode.mkv","status":"COMPLETED","size":2048,"percent_done":100,"created_at":"2026-09-12T08:00:00.000Z","finished_at":"2026-09-12T09:30:00.123Z"}]}
            """.utf8
        )
        let envelope = try JSONDecoder().decode(PutIOTransferListEnvelope.self, from: data)
        let transfer = PutIOAPIClient.mapTransfer(envelope.transfers[0])

        XCTAssertEqual(transfer.id, 7)
        XCTAssertEqual(transfer.status, .completed)
        XCTAssertEqual(transfer.progress, 1)
        XCTAssertEqual(transfer.sizeBytes, 2048)
        let expectedDate = ISO8601DateFormatter()
        expectedDate.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        XCTAssertEqual(transfer.updatedAt, expectedDate.date(from: "2026-09-12T09:30:00.123Z"))
    }

    func testPutIOFileMappingPreservesFolderAndSize() throws {
        let data = Data(
            """
            {"files":[{"id":42,"name":"Shows","file_type":"FOLDER","parent_id":0,"size":0,"created_at":"2026-09-12T08:00:00Z"},{"id":43,"name":"episode.mkv","file_type":"VIDEO","parent_id":42,"size":4096,"created_at":"2026-09-12T08:00:00Z"}]}
            """.utf8
        )
        let envelope = try JSONDecoder().decode(PutIOFileListEnvelope.self, from: data)
        let folder = PutIOAPIClient.mapFile(envelope.files[0])
        let video = PutIOAPIClient.mapFile(envelope.files[1])

        XCTAssertTrue(folder.isFolder)
        XCTAssertEqual(folder.type, .folder)
        XCTAssertFalse(video.isFolder)
        XCTAssertEqual(video.parentID, 42)
        XCTAssertEqual(video.sizeBytes, 4096)
    }

    func testPutIOOAuthBuildsAndParsesCallback() throws {
        let authorizationURL = try PutIOOAuth.authorizationURL(state: "state-123")
        let queryItems = try XCTUnwrap(URLComponents(url: authorizationURL, resolvingAgainstBaseURL: false)?.queryItems)
        let query = queryItems.reduce(into: [String: String]()) { values, item in
            if let value = item.value {
                values[item.name] = value
            }
        }

        XCTAssertEqual(query["client_id"], "9732")
        XCTAssertEqual(query["response_type"], "token")
        XCTAssertEqual(query["redirect_uri"], "cargo://oauth/callback")
        XCTAssertEqual(query["state"], "state-123")

        let callbackURL = try XCTUnwrap(
            URL(string: "cargo://oauth/callback#access_token=token-abc&state=state-123")
        )
        let callback = try PutIOOAuth.parseCallback(callbackURL, expectedState: "state-123")
        XCTAssertEqual(callback.accessToken, "token-abc")
    }

    func testPutIOOAuthRejectsStateMismatch() throws {
        let callbackURL = try XCTUnwrap(
            URL(string: "cargo://oauth/callback#access_token=token-abc&state=wrong")
        )
        XCTAssertThrowsError(try PutIOOAuth.parseCallback(callbackURL, expectedState: "expected")) { error in
            XCTAssertEqual(error as? PutIOOAuth.OAuthError, .stateMismatch)
        }
    }

    @MainActor
    func testLocalSyncWritesToStagingAndNeedsReview() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoSyncTests-\(UUID().uuidString)", isDirectory: true)
        let stateURL = directory.appendingPathComponent("state.json")
        let libraryRoot = directory.appendingPathComponent("Library", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = CargoStore(stateURL: stateURL)
        var state = store.snapshot()
        state.remoteFiles = [
            RemoteFile(
                id: 55,
                name: "Movie/2026.mkv",
                type: .video,
                parentID: 0,
                sizeBytes: 9,
                createdAt: Date()
            )
        ]
        state.localJobs = []
        state.settings = CargoSettings(libraryRootPath: libraryRoot.path)
        try store.replace(with: state)

        let coordinator = CargoCoordinator(store: store, client: StubPutIOClient())
        coordinator.enqueueLocalSync(remoteFileID: 55)
        await coordinator.processLocalSync(remoteFileID: 55)

        let job = try XCTUnwrap(coordinator.state.localJobs.first)
        XCTAssertEqual(job.status, .needsReview)
        XCTAssertEqual(job.progress, 1)
        // Each download gets its own inbox folder, named by Put.io file ID.
        XCTAssertEqual(job.destination?.hasSuffix("_Inbox/55/Movie-2026.mkv"), true)
        XCTAssertEqual(
            try Data(contentsOf: URL(fileURLWithPath: job.destination!)),
            StubPutIOClient.videoPayload(for: "mkv")
        )
    }

    @MainActor
    func testVerifiedLocalCopyDeletesRemoteFileAndEmptyParentFolder() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoCleanupTests-\(UUID().uuidString)", isDirectory: true)
        let stateURL = directory.appendingPathComponent("state.json")
        let libraryRoot = directory.appendingPathComponent("Library", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let folder = RemoteFile(
            id: 80,
            name: "Movies",
            type: .folder,
            parentID: 0,
            sizeBytes: 0,
            createdAt: Date()
        )
        let file = RemoteFile(
            id: 81,
            name: "Movie.2026.mkv",
            path: "Movies/Movie.2026.mkv",
            type: .video,
            parentID: folder.id,
            sizeBytes: 9,
            createdAt: Date()
        )

        let store = CargoStore(stateURL: stateURL)
        var state = store.snapshot()
        state.remoteFiles = [file]
        state.remoteMediaFiles = [file]
        state.remoteFolders = [folder]
        state.settings = CargoSettings(
            libraryRootPath: libraryRoot.path,
            automaticOrganizationEnabled: false,
            automaticRemoteCleanupEnabled: true
        )
        try store.replace(with: state)

        let recorder = StubDeleteRecorder()
        let coordinator = CargoCoordinator(
            store: store,
            client: StubPutIOClient(deleteRecorder: recorder)
        )
        coordinator.enqueueLocalSync(remoteFileID: file.id)
        await coordinator.processLocalSync(remoteFileID: file.id)

        XCTAssertEqual(recorder.ids, [file.id, folder.id])
        // Cleanup sends to the Put.io trash, so a bad cleanup can be undone.
        XCTAssertEqual(recorder.skippedTrash, [false, false])
        XCTAssertEqual(coordinator.state.deletedRemoteFileIDs, [file.id])
        XCTAssertEqual(coordinator.state.deletedRemoteFolderIDs, [folder.id])
        XCTAssertEqual(coordinator.state.localJobs.first?.status, .needsReview)
    }

    @MainActor
    func testUnknownRemoteSizeNeverDeletesRemoteFile() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoUnknownSizeTests-\(UUID().uuidString)", isDirectory: true)
        let stateURL = directory.appendingPathComponent("state.json")
        let libraryRoot = directory.appendingPathComponent("Library", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let file = RemoteFile(
            id: 91,
            name: "Movie.2026.mkv",
            path: "Movie.2026.mkv",
            type: .video,
            parentID: 0,
            sizeBytes: 0,
            createdAt: Date()
        )
        let store = CargoStore(stateURL: stateURL)
        var state = store.snapshot()
        state.remoteFiles = [file]
        state.remoteMediaFiles = [file]
        state.settings = CargoSettings(
            libraryRootPath: libraryRoot.path,
            automaticOrganizationEnabled: false,
            automaticRemoteCleanupEnabled: true
        )
        try store.replace(with: state)

        let recorder = StubDeleteRecorder()
        let coordinator = CargoCoordinator(store: store, client: StubPutIOClient(deleteRecorder: recorder))
        coordinator.enqueueLocalSync(remoteFileID: file.id)
        await coordinator.processLocalSync(remoteFileID: file.id)

        XCTAssertEqual(recorder.ids, [])
        XCTAssertTrue(coordinator.state.deletedRemoteFileIDs.isEmpty)
    }

    func testStoreKeepsBackupAndPreservesUndecodableState() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoStoreTests-\(UUID().uuidString)", isDirectory: true)
        let stateURL = directory.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = CargoStore(stateURL: stateURL)
        var state = store.snapshot()
        state.settings.refreshIntervalMinutes = 7
        try store.replace(with: state)
        state.settings.refreshIntervalMinutes = 9
        try store.replace(with: state)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(CargoState.self, from: Data(contentsOf: store.backupURL))
        XCTAssertEqual(backup.settings.refreshIntervalMinutes, 7)

        try Data("{not json".utf8).write(to: stateURL)
        let reloaded = CargoStore(stateURL: stateURL)
        XCTAssertEqual(reloaded.snapshot().settings.refreshIntervalMinutes, CargoState.empty.settings.refreshIntervalMinutes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: stateURL.appendingPathExtension("corrupt").path))
        XCTAssertEqual(try String(contentsOf: stateURL.appendingPathExtension("corrupt"), encoding: .utf8), "{not json")
    }

    @MainActor
    func testOrganizeLocalJobMovesInboxFileToMovies() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoOrganizeTests-\(UUID().uuidString)", isDirectory: true)
        let stateURL = directory.appendingPathComponent("state.json")
        let libraryRoot = directory.appendingPathComponent("Library", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = CargoStore(stateURL: stateURL)
        var state = store.snapshot()
        state.remoteFiles = [
            RemoteFile(
                id: 56,
                name: "Arrival.2016.1080p.mkv",
                type: .video,
                parentID: 0,
                sizeBytes: 9,
                createdAt: Date()
            )
        ]
        state.settings = CargoSettings(libraryRootPath: libraryRoot.path)
        try store.replace(with: state)

        let coordinator = CargoCoordinator(store: store, client: StubPutIOClient())
        coordinator.enqueueLocalSync(remoteFileID: 56)
        await coordinator.processLocalSync(remoteFileID: 56)
        let jobBeforeOrganize = try XCTUnwrap(coordinator.state.localJobs.first)

        try coordinator.organizeLocalJob(jobID: jobBeforeOrganize.id)

        let job = try XCTUnwrap(coordinator.state.localJobs.first)
        XCTAssertEqual(job.status, .completed)
        XCTAssertEqual(job.destination?.hasSuffix("Movies/Arrival (2016).mkv"), true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: job.destination!))
    }

    @MainActor
    func testSkipInboxRefusesFilesOutsideTheInbox() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoSkipTests-\(UUID().uuidString)", isDirectory: true)
        let stateURL = directory.appendingPathComponent("state.json")
        let libraryRoot = directory.appendingPathComponent("Library", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let inbox = libraryRoot.appendingPathComponent("_Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let outside = libraryRoot.appendingPathComponent("Movie.mkv")
        try Data("x".utf8).write(to: outside)

        let store = CargoStore(stateURL: stateURL)
        var state = store.snapshot()
        state.settings = CargoSettings(libraryRootPath: libraryRoot.path)
        let escaping = LocalSyncJob(
            id: UUID(), remoteFileID: 1, name: "Movie.mkv", status: .needsReview, progress: 1,
            destination: inbox.appendingPathComponent("../Movie.mkv").path, errorMessage: nil, updatedAt: Date()
        )
        state.localJobs = [escaping]
        try store.replace(with: state)
        let coordinator = CargoCoordinator(store: store, client: StubPutIOClient())

        XCTAssertThrowsError(try coordinator.skipInboxFile(at: outside))
        XCTAssertThrowsError(try coordinator.skipInboxFile(at: inbox))
        XCTAssertThrowsError(try coordinator.skipInboxJob(jobID: escaping.id))
        XCTAssertThrowsError(try coordinator.skipInboxJob(jobID: UUID()))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
        XCTAssertEqual(coordinator.state.localJobs.map(\.id), [escaping.id])
    }

    /// An Inbox item ID from a client resolves only to a file that the listing holds and that stays
    /// inside `_Inbox` after symlinks resolve (#515).
    @MainActor
    func testInboxItemIDResolvesOnlyInsideTheInbox() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoInboxItemTests-\(UUID().uuidString)", isDirectory: true)
        let libraryRoot = directory.appendingPathComponent("Library", isDirectory: true)
        let inbox = libraryRoot.appendingPathComponent("_Inbox", isDirectory: true)
        let show = inbox.appendingPathComponent("Show", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: show, withIntermediateDirectories: true)
        let inside = show.appendingPathComponent("Show.S01E02.mkv")
        try Data("inside".utf8).write(to: inside)
        let outside = libraryRoot.appendingPathComponent("Outside.mkv")
        try Data("outside".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: inbox.appendingPathComponent("Link.mkv"), withDestinationURL: outside
        )

        let store = CargoStore(stateURL: directory.appendingPathComponent("state.json"))
        var state = store.snapshot()
        state.settings = CargoSettings(libraryRootPath: libraryRoot.path)
        state.settings.automaticSubtitlesEnabled = false
        try store.replace(with: state)
        let coordinator = CargoCoordinator(store: store, client: StubPutIOClient())
        coordinator.refreshInboxListing()
        for _ in 0..<100 where coordinator.inboxListing.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }

        let ids = coordinator.remoteInboxItems().map(\.id)
        XCTAssertTrue(ids.contains("Show/Show.S01E02.mkv"))
        XCTAssertEqual(
            try coordinator.inboxFileURL(forItemID: "Show/Show.S01E02.mkv"),
            TheaterPathPolicy.resolved(inside)
        )
        for id in ["../Outside.mkv", "/etc/hosts", "Show/Missing.mkv", "", "Show/../Show/Show.S01E02.mkv"] {
            XCTAssertThrowsError(try coordinator.inboxFileURL(forItemID: id), id)
        }
        // A symlink in the Inbox that points outside is in the listing and still refused.
        if ids.contains("Link.mkv") {
            XCTAssertThrowsError(try coordinator.inboxFileURL(forItemID: "Link.mkv"))
        }
        do {
            try await coordinator.skipInboxItemRouted(id: "Link.mkv")
            XCTFail("A symlink out of the Inbox must not be skipped")
        } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: inside.path))
    }

    /// Skip by ID moves the file to the Trash and removes it from the listing (#515).
    @MainActor
    func testSkipInboxItemMovesTheFileToTheTrash() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoSkipItemTests-\(UUID().uuidString)", isDirectory: true)
        let libraryRoot = directory.appendingPathComponent("Library", isDirectory: true)
        let inbox = libraryRoot.appendingPathComponent("_Inbox", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let file = inbox.appendingPathComponent("Untracked.Movie.2026.mp4")
        try Data("x".utf8).write(to: file)

        let store = CargoStore(stateURL: directory.appendingPathComponent("state.json"))
        var state = store.snapshot()
        state.settings = CargoSettings(libraryRootPath: libraryRoot.path)
        try store.replace(with: state)
        let coordinator = CargoCoordinator(store: store, client: StubPutIOClient())
        coordinator.refreshInboxListing()
        for _ in 0..<100 where coordinator.inboxListing.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(coordinator.remoteInboxItems().map(\.id), ["Untracked.Movie.2026.mp4"])

        try await coordinator.skipInboxItemRouted(id: "Untracked.Movie.2026.mp4")

        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        for _ in 0..<100 where !coordinator.inboxListing.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(coordinator.remoteInboxItems().isEmpty)
        // The ID is gone from the listing, so a second skip is refused.
        do {
            try await coordinator.skipInboxItemRouted(id: "Untracked.Movie.2026.mp4")
            XCTFail("The ID is no longer in the listing")
        } catch {}
    }

    @MainActor
    func testInboxScanFindsAndOrganizesUntrackedFile() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoInboxTests-\(UUID().uuidString)", isDirectory: true)
        let stateURL = directory.appendingPathComponent("state.json")
        let libraryRoot = directory.appendingPathComponent("Library", isDirectory: true)
        let inboxURL = libraryRoot.appendingPathComponent("_Inbox", isDirectory: true)
        let nestedInboxURL = inboxURL.appendingPathComponent("Legacy", isDirectory: true)
        let sourceURL = nestedInboxURL.appendingPathComponent("Untracked.Movie.2026.mp4")
        defer { try? FileManager.default.removeItem(at: directory) }

        try FileManager.default.createDirectory(at: nestedInboxURL, withIntermediateDirectories: true)
        try Data("test file".utf8).write(to: sourceURL)
        try Data().write(to: nestedInboxURL.appendingPathComponent(".DS_Store"))
        try Data().write(to: nestedInboxURL.appendingPathComponent("Untracked.Movie.2026.srt"))
        try Data().write(to: nestedInboxURL.appendingPathComponent("Untracked.Movie.2026.jpg"))
        try Data().write(to: nestedInboxURL.appendingPathComponent("Untracked.Movie.2026.nfo"))

        let store = CargoStore(stateURL: stateURL)
        var state = store.snapshot()
        state.settings = CargoSettings(libraryRootPath: libraryRoot.path)
        // The subtitle step would run after the test ends, with no sidecar left to stop it.
        state.settings.automaticSubtitlesEnabled = false
        try store.replace(with: state)

        let coordinator = CargoCoordinator(store: store, client: StubPutIOClient())
        XCTAssertEqual(coordinator.inboxFileURLs().map(\.lastPathComponent), ["Untracked.Movie.2026.mp4"])

        // The dashboard reads the listing that the off-main scan publishes.
        coordinator.refreshInboxListing()
        for _ in 0..<100 where coordinator.inboxListing.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(coordinator.inboxListing.map(\.lastPathComponent), ["Untracked.Movie.2026.mp4"])

        try coordinator.organizeInboxFile(at: sourceURL)

        let destination = libraryRoot.appendingPathComponent("Movies/Untracked Movie (2026).mp4")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sourceURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: nestedInboxURL.path))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: nestedInboxURL.appendingPathComponent("Untracked.Movie.2026.srt").path
            )
        )
    }

    @MainActor
    func testRemoteFolderNavigationTracksParent() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoFolderTests-\(UUID().uuidString)", isDirectory: true)
        let stateURL = directory.appendingPathComponent("state.json")
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = CargoStore(stateURL: stateURL)
        var state = store.snapshot()
        state.remoteFiles = [
            RemoteFile(
                id: 42,
                name: "Shows",
                type: .folder,
                parentID: 0,
                sizeBytes: 0,
                createdAt: Date()
            )
        ]
        try store.replace(with: state)

        let coordinator = CargoCoordinator(store: store, client: StubPutIOClient())
        try await coordinator.openRemoteFolder(remoteFolderID: 42)

        XCTAssertEqual(coordinator.remoteFolderName, "Shows")
        XCTAssertTrue(coordinator.canGoBackRemoteFolder)
        XCTAssertEqual(coordinator.state.remoteFiles.map(\.id), [56])

        await coordinator.refreshFromPutIO(force: false)
        XCTAssertEqual(coordinator.remoteFolderName, "Shows")
        XCTAssertEqual(coordinator.state.remoteFiles.map(\.id), [56])

        try await coordinator.goBackRemoteFolder()
        XCTAssertEqual(coordinator.remoteFolderName, "Put.io root")
        XCTAssertFalse(coordinator.canGoBackRemoteFolder)
    }
}

@MainActor
private final class StubIMDbLiteController: CargoRemoteControlling {
    var keys: [CargoIMDbLiteTitleKey] = []
    var searchRequest: CargoIMDbLiteSearchRequest?
    var searchClientID: UUID?
    var companyQuery: String?
    var recentRequest: CargoIMDbLiteRecentRequest?
    var recentClientID: UUID?

    func imdbLiteGenres() async throws -> [CargoIMDbLiteGenre] {
        [.init(id: 35, name: "Comedy", mediaTypes: [.movie, .tv])]
    }

    func imdbLiteRecent(_ request: CargoIMDbLiteRecentRequest, clientID: UUID?) async throws -> CargoIMDbLiteSearchPage {
        recentRequest = request
        recentClientID = clientID
        return CargoIMDbLiteSearchPage(results: [], nextPage: nil)
    }

    func imdbLiteSearch(_ request: CargoIMDbLiteSearchRequest, clientID: UUID?) async throws -> CargoIMDbLiteSearchPage {
        searchRequest = request
        searchClientID = clientID
        return CargoIMDbLiteSearchPage(results: [], nextPage: request.page + 1)
    }

    func discover(_ query: CargoDiscoverQuery, clientID: UUID?) async throws -> CargoIMDbLiteSearchPage {
        CargoIMDbLiteSearchPage(results: [], nextPage: nil)
    }

    func discoverStreamers(kind: CargoDiscoverKind) async throws -> [CargoDiscoverStreamer] { [] }

    func imdbLiteCompanies(query: String) async throws -> [CargoIMDbLiteCompany] {
        companyQuery = query
        return [CargoIMDbLiteCompany(id: 12, name: "A24", logoURL: nil, originCountry: "US")]
    }

    func imdbLiteTrending(page: Int, showWatched: Bool, clientID: UUID?) async throws -> CargoIMDbLiteSearchPage {
        CargoIMDbLiteSearchPage(results: [], nextPage: nil)
    }

    func imdbLitePerson(id: Int, clientID: UUID?) async throws -> CargoIMDbLitePerson {
        CargoIMDbLitePerson(id: id, name: "Example Actor", profileURL: nil, biography: nil, credits: [])
    }

    func imdbLitePeople(query: String, page: Int) async throws -> CargoIMDbLitePeoplePage {
        CargoIMDbLitePeoplePage(results: [], nextPage: nil)
    }

    func setIMDbLiteBookmark(_ request: CargoIMDbLiteBookmarkRequest, clientID: UUID?) throws -> CargoRemoteSnapshot {
        throw CargoRemoteAPIError.notFound
    }

    func listImportExtract(_ request: CargoListImportExtractRequest, clientID: UUID?) async throws -> CargoListImportReview {
        throw CargoRemoteAPIError.notFound
    }

    func listImportProgress(id: String, clientID: UUID?) -> CargoListImportProgress? { nil }

    func listImportCancel(id: String, clientID: UUID?) {}

    func listImportConfirm(_ request: CargoListImportConfirmRequest, clientID: UUID?) throws -> CargoListImportResult {
        throw CargoRemoteAPIError.notFound
    }

    func imdbLiteSeason(tmdbID: Int, season: Int) async throws -> CargoIMDbLiteSeason {
        CargoIMDbLiteSeason(tmdbID: tmdbID, seasonNumber: season, name: "Season \(season)", episodes: [])
    }

    func imdbLiteTitle(for key: CargoIMDbLiteTitleKey) async throws -> CargoIMDbLiteTitle {
        keys.append(key)
        let fixture = Data(#"""
        {
            "id": 125935, "name": "Abbott Elementary", "number_of_seasons": 6,
            "credits": {"cast": [{"id": 123, "name": "Quinta Brunson", "character": "Janine Teagues"}]},
            "created_by": [{"id": 123, "name": "Quinta Brunson"}],
            "production_companies": [{"id": 12, "name": "Fixture Productions", "origin_country": "US"}]
        }
        """#.utf8)
        var details = try JSONDecoder().decode(TMDBClient.IMDbLiteDetails.self, from: fixture)
        details.type = .tv
        details.imdbID = "tt14218830"
        return details.remoteTitle(imdbRating: nil)
    }

    func snapshot(clientID: UUID?) -> CargoRemoteSnapshot { fatalError("Unexpected snapshot") }
    func search(query: String) async throws -> CargoRemoteSearchState { throw CargoRemoteAPIError.notFound }
    func execute(_ command: CargoRemoteCommand, clientID: UUID?) async throws -> CargoRemoteSnapshot {
        throw CargoRemoteAPIError.notFound
    }
}

private final class IMDbLiteProviderFixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url,
              let values = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let json: String
        switch url.path {
        case "/3/genre/movie/list":
            json = #"{"genres":[{"id":37,"name":"Western"},{"id":35,"name":"Comedy"}]}"#
        case "/3/genre/tv/list":
            json = #"{"genres":[{"id":35,"name":"Comedy"},{"id":18,"name":"Drama"}]}"#
        case "/3/discover/tv" where values.contains(URLQueryItem(name: "with_genres", value: "35"))
            && values.contains(URLQueryItem(name: "page", value: "2")):
            json = #"{"total_pages":3,"results":[{"id":26,"name":"Comedy Series","first_air_date":"2026-01-01"}]}"#
        case "/3/discover/movie" where values.contains(URLQueryItem(name: "primary_release_date.gte", value: "2026-01-01"))
            && values.contains(URLQueryItem(name: "primary_release_date.lte", value: "2026-04-01"))
            && values.contains(URLQueryItem(name: "sort_by", value: "primary_release_date.desc")):
            json = #"""
            {"total_pages":2,"results":[
              {"id":27,"title":"Earlier","release_date":"2026-01-01"},
              {"id":28,"title":"Upcoming","release_date":"2026-04-02"},
              {"id":29,"title":"Today","release_date":"2026-04-01"},
              {"id":30,"title":"Old","release_date":"2025-12-31"},
              {"id":31,"title":"Undated"}
            ]}
            """#
        case "/3/discover/tv" where values.contains(URLQueryItem(name: "first_air_date.gte", value: "2026-01-01"))
            && values.contains(URLQueryItem(name: "first_air_date.lte", value: "2026-04-01"))
            && values.contains(URLQueryItem(name: "sort_by", value: "first_air_date.desc"))
            && values.contains(URLQueryItem(name: "page", value: "2")):
            json = #"{"total_pages":2,"results":[{"id":26,"name":"New Series","first_air_date":"2026-03-20"}]}"#
        case "/3/discover/movie" where values.contains(URLQueryItem(name: "with_companies", value: "12"))
            && values.contains(URLQueryItem(name: "page", value: "2")):
            json = #"{"total_pages":3,"results":[{"id":25,"title":"Movie on Page Two","release_date":"2026-01-01"}]}"#
        case "/3/discover/tv" where values.contains(URLQueryItem(name: "with_companies", value: "12"))
            && values.contains(URLQueryItem(name: "page", value: "2")):
            json = #"{"total_pages":1,"results":[]}"#
        case "/3/person/23" where values.contains(URLQueryItem(name: "append_to_response", value: "combined_credits")):
            json = #"""
            {"id":23,"name":"Example Actor","combined_credits":{
              "cast":[
                {"id":25,"media_type":"movie","title":"Fixture Film","release_date":"2025-01-01","character":"Lead"},
                {"id":25,"media_type":"movie","title":"Fixture Film","release_date":"2025-01-01","character":"Voice"},
                {"id":25,"media_type":"movie","title":"Fixture Film","release_date":"2025-01-01","character":"Lead"},
                {"id":25,"media_type":"tv","name":"Fixture Show","first_air_date":"2026-01-01"}
              ],
              "crew":[{"id":25,"media_type":"movie","title":"Fixture Film","release_date":"2025-01-01","job":"Director"}]
            }}
            """#
        case "/3/trending/movie/week" where values.contains(URLQueryItem(name: "page", value: "1")):
            json = #"{"total_pages":2,"results":[{"id":2,"title":"Ranked First"},{"id":1,"title":"Ranked Second"}]}"#
        case "/3/tv/25" where values.contains(URLQueryItem(
            name: "append_to_response",
            value: "aggregate_credits,external_ids,content_ratings,videos,watch/providers,recommendations,images,keywords"
        )):
            let cast = (1...13).map { id in
                #"{"id":\#(id),"name":"Actor \#(id)","roles":[{"character":"Lead"},{"character":"Guest"}]}"#
            }.joined(separator: ",")
            json = """
            {"id":25,"name":"Fixture Show","genres":[{"id":35,"name":"Comedy"}],
             "created_by":[{"id":23,"name":"Example Creator"}],"aggregate_credits":{"cast":[\(cast)]}}
            """
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class IMDbLiteEnrichedFixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url,
              let values = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let json: String
        switch url.path {
        case "/3/movie/101" where values.contains(URLQueryItem(
            name: "append_to_response",
            value: "credits,external_ids,release_dates,videos,watch/providers,recommendations,images,keywords"
        )):
            json = #"""
            {
              "id":101,
              "title":"Fixture Movie",
              "images":{"logos":[
                {"file_path":"/logo-fr.png","iso_639_1":"fr","vote_average":9},
                {"file_path":"/logo-en.svg","iso_639_1":"en","vote_average":8},
                {"file_path":"/logo-en.png","iso_639_1":"en","vote_average":5}
              ]},
              "original_title":"Film Fixtura",
              "original_language":"fr",
              "origin_country":["FR"],
              "overview":"A movie overview.",
              "tagline":"Every frame matters.",
              "status":"Released",
              "release_date":"2024-05-17",
              "runtime":136,
              "poster_path":"/movie-poster.jpg",
              "backdrop_path":"/movie-backdrop.jpg",
              "vote_average":8.1,
              "vote_count":14200,
              "external_ids":{"imdb_id":"tt9990101"},
              "genres":[{"name":"Drama"}],
              "credits":{
                "cast":[{"id":1,"name":"Lead Actor","character":"Protagonist","profile_path":"/lead.jpg"}],
                "crew":[
                  {"id":2,"name":"Director Name","job":"Director","profile_path":"/dir.jpg"},
                  {"id":3,"name":"Writer Name","job":"Writer","profile_path":"/writer.jpg"},
                  {"id":4,"name":"Composer Name","job":"Original Music Composer"},
                  {"id":5,"name":"Grip Name","job":"Best Boy"}
                ]
              },
              "release_dates":{
                "results":[
                  {"iso_3166_1":"FR","release_dates":[{"certification":"12"}]},
                  {"iso_3166_1":"US","release_dates":[{"certification":""},{"certification":"R"}]}
                ]
              },
              "videos":{
                "results":[
                  {"key":"unofficial1","site":"YouTube","type":"Trailer","official":false},
                  {"key":"official123","site":"YouTube","type":"Trailer","official":true},
                  {"key":"teaser1","site":"YouTube","type":"Teaser","official":true}
                ]
              },
              "watch/providers":{
                "results":{
                  "US":{
                    "flatrate":[{"provider_id":8,"provider_name":"Netflix","logo_path":"/netflix.png"}],
                    "rent":[{"provider_id":2,"provider_name":"Apple TV","logo_path":"/apple.png"}],
                    "buy":[
                      {"provider_id":2,"provider_name":"Apple TV","logo_path":"/apple.png"},
                      {"provider_id":3,"provider_name":"Google Play","logo_path":"/gplay.png"}
                    ]
                  }
                }
              },
              "recommendations":{
                "total_pages":1,
                "results":[
                  {"id":301,"title":"Recommended Movie","release_date":"2023-03-10","poster_path":"/rec.jpg","vote_average":7.6}
                ]
              }
            }
            """#
        case "/3/tv/202" where values.contains(URLQueryItem(
            name: "append_to_response",
            value: "aggregate_credits,external_ids,content_ratings,videos,watch/providers,recommendations,images,keywords"
        )):
            json = #"""
            {
              "id":202,
              "name":"Fixture Series",
              "original_name":"Serie Fixtura",
              "original_language":"es",
              "origin_country":["ES"],
              "tagline":"Season after season.",
              "status":"Returning Series",
              "first_air_date":"2022-09-01",
              "episode_run_time":[48],
              "number_of_seasons":2,
              "backdrop_path":"/tv-backdrop.jpg",
              "vote_average":8.7,
              "vote_count":850,
              "external_ids":{"imdb_id":"tt9990202"},
              "networks":[{"name":"HBO"}],
              "created_by":[{"id":10,"name":"Show Creator"}],
              "aggregate_credits":{
                "cast":[{"id":11,"name":"Series Lead","roles":[{"character":"Detective"}]}],
                "crew":[{"id":12,"name":"Head Writer","jobs":[{"job":"Writer"},{"job":"Story"}]}]
              },
              "content_ratings":{
                "results":[
                  {"iso_3166_1":"GB","rating":"15"},
                  {"iso_3166_1":"US","rating":"TV-MA"}
                ]
              },
              "videos":{
                "results":[{"key":"tvtrailer99","site":"YouTube","type":"Trailer","official":true}]
              },
              "watch/providers":{
                "results":{
                  "US":{"flatrate":[{"provider_id":1899,"provider_name":"Max","logo_path":"/max.png"}]}
                }
              },
              "recommendations":{
                "total_pages":1,
                "results":[{"id":303,"name":"Recommended Show","first_air_date":"2021-01-01"}]
              },
              "seasons":[
                {"season_number":0,"name":"Specials","episode_count":2},
                {"season_number":2,"name":"Season 2","episode_count":8,"air_date":"2024-10-01","poster_path":"/s2.jpg","overview":"Second season."},
                {"season_number":1,"name":"Season 1","episode_count":10,"air_date":"2022-09-01"}
              ],
              "next_episode_to_air":{"season_number":2,"episode_number":5,"name":"Next Ep","air_date":"2026-12-01"},
              "last_episode_to_air":{"season_number":2,"episode_number":4,"name":"Last Ep","air_date":"2026-11-24"}
            }
            """#
        case "/3/tv/202/season/1":
            json = #"""
            {
              "season_number":1,
              "name":"Season 1",
              "overview":"First season.",
              "air_date":"2022-09-01",
              "poster_path":"/s1.jpg",
              "episodes":[
                {"episode_number":1,"season_number":1,"name":"Pilot","overview":"First episode.","air_date":"2022-09-01","runtime":48,"still_path":"/ep1.jpg","vote_average":8.2},
                {"episode_number":2,"season_number":1,"name":"Episode Two","overview":"Second episode.","air_date":"2022-09-08","runtime":46,"still_path":"/ep2.jpg","vote_average":8.4},
                {"episode_number":3,"season_number":1,"name":"Future Episode","overview":"Upcoming episode.","air_date":"2099-01-01","runtime":45,"still_path":null,"vote_average":0.0}
              ]
            }
            """#
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class StubDeleteRecorder: @unchecked Sendable {
    var ids: [Int] = []
    var skippedTrash: [Bool] = []
    var extracted: [Int] = []
    var extractions: [PutIOExtraction] = []
}

extension CargoTests {
    @MainActor
    func testBackgroundCycleAsksPutIOToExtractArchivesThenRemovesThem() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoArchiveTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CargoStore(stateURL: directory.appendingPathComponent("state.json"))
        var state = store.snapshot()
        state.settings = CargoSettings(imdbWatchlistURL: "")
        try store.replace(with: state)

        let archive = RemoteFile(id: 90, name: "Release.rar", type: .archive, parentID: 0, sizeBytes: 5, createdAt: Date())
        let recorder = StubDeleteRecorder()
        let coordinator = CargoCoordinator(
            store: store,
            client: StubPutIOClient(filesByParent: [0: [archive]], deleteRecorder: recorder)
        )

        // First cycle: the archive is discovered and extraction requested.
        _ = await coordinator.runBackgroundCycle()
        XCTAssertEqual(recorder.extracted, [archive.id])
        XCTAssertEqual(coordinator.state.requestedExtractionFileIDs, [archive.id])
        XCTAssertTrue(recorder.ids.isEmpty)

        // Put.io reports it done: the archive goes to the Put.io trash.
        recorder.extractions = [PutIOExtraction(id: 1, name: archive.name, status: .completed, message: nil)]
        _ = await coordinator.runBackgroundCycle()
        XCTAssertEqual(recorder.extracted, [archive.id], "no second extraction request")
        XCTAssertEqual(recorder.ids, [archive.id])
        XCTAssertEqual(recorder.skippedTrash, [false])
        XCTAssertTrue(coordinator.state.requestedExtractionFileIDs.isEmpty)
    }
}

private struct StubChillClient: ChillClient {
    var handoff: (@Sendable () async throws -> ChillTransferResponse)? = nil

    func fetchProfile() async throws -> ChillProfile {
        try JSONDecoder().decode(ChillProfile.self, from: Data(#"{"userId":"1","username":"test"}"#.utf8))
    }
    func search(query: String) async throws -> [ChillSearchResult] { [] }
    func fetchMovies() async throws -> [ChillMovie] { [] }
    func addTransfer(url: String) async throws -> ChillTransferResponse {
        guard let handoff else { throw UnconfiguredChillClient.ClientError.notConfigured }
        return try await handoff()
    }
}

private actor WatchlistHandoffRecorder {
    let losesResponse: Bool
    private(set) var count = 0

    init(losesResponse: Bool = false) {
        self.losesResponse = losesResponse
    }

    func addTransfer() throws -> ChillTransferResponse {
        count += 1
        if losesResponse { throw URLError(.timedOut) }
        return try JSONDecoder().decode(ChillTransferResponse.self, from: Data(#"{"status":"OK","transfer":{"id":42}}"#.utf8))
    }
}

private struct StubPutIOClient: PutIOClient {
    let transfers: [RemoteTransfer]
    let filesByParent: [Int: [RemoteFile]]
    let deleteRecorder: StubDeleteRecorder

    init(
        transfers: [RemoteTransfer] = [],
        filesByParent: [Int: [RemoteFile]] = [:],
        deleteRecorder: StubDeleteRecorder = StubDeleteRecorder()
    ) {
        self.transfers = transfers
        self.filesByParent = filesByParent
        self.deleteRecorder = deleteRecorder
    }

    func fetchAccount() async throws -> PutIOAccountSummary {
        PutIOAccountSummary(id: 1, username: "test")
    }

    func fetchTransfers() async throws -> [RemoteTransfer] { transfers }

    func fetchFiles(parentID: Int, types: [String]?) async throws -> [RemoteFile] {
        if let files = filesByParent[parentID] {
            return files
        }
        guard parentID == 42 else { return [] }
        return [
            RemoteFile(
                id: 56,
                name: "Episode.mkv",
                type: .video,
                parentID: 42,
                sizeBytes: 4,
                createdAt: Date()
            )
        ]
    }

    func downloadFile(fileID: Int, to destinationURL: URL, progress: PutIODownloadProgress?) async throws {
        try FileManager.default.createDirectory(
            at: destinationURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Self.videoPayload(for: destinationURL.pathExtension).write(to: destinationURL)
    }

    /// Nine bytes, the size the fixtures declare, that open like the named
    /// container so `DownloadCheck` accepts them.
    static func videoPayload(for fileExtension: String) -> Data {
        let header: [UInt8] = switch fileExtension.lowercased() {
        case "mkv", "webm": [0x1A, 0x45, 0xDF, 0xA3]
        case "mp4", "m4v", "mov": [0x00, 0x00, 0x00, 0x09] + Array("ftyp".utf8)
        default: []
        }
        return Data((header + Array("test file".utf8)).prefix(9))
    }

    func deleteFile(fileID: Int, skipTrash: Bool) async throws {
        deleteRecorder.ids.append(fileID)
        deleteRecorder.skippedTrash.append(skipTrash)
    }

    func extractFiles(ids: [Int]) async throws {
        deleteRecorder.extracted.append(contentsOf: ids)
    }

    func fetchExtractions() async throws -> [PutIOExtraction] { deleteRecorder.extractions }
}
