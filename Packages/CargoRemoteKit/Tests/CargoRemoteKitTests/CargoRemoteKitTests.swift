import Foundation
import XCTest
@testable import CargoRemoteKit

private final class IMDbLiteFixtureURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == "cargo.example"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let path = request.url?.path
        let body = bodyData().flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let hasPairedHeaders = request.httpMethod == "POST"
            && request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-token"
            && request.value(forHTTPHeaderField: "X-Cargo-Client-ID") == "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        let responseFixture: String?
        let isExpectedRequest: Bool
        switch path {
        case "/v1/imdb-lite/title":
            responseFixture = "IMDbLiteTitle"
            isExpectedRequest = hasPairedHeaders && ["tt14218830", "tmdb:tv:125935"].contains(body?["key"] as? String ?? "")
        case "/v1/imdb-lite/season":
            responseFixture = "IMDbLiteSeason"
            isExpectedRequest = hasPairedHeaders
                && (body?["tmdbID"] as? Int) == 125935
                && (body?["season"] as? Int) == 1
        case "/v1/imdb-lite/search":
            responseFixture = "IMDbLiteSearchPage"
            let query = body?["query"] as? String
            let mediaType = body?["mediaType"] as? String
            let page = body?["page"] as? Int
            let companyID = body?["companyID"] as? Int
            let isTitleSearch = query == "tt14218830" && companyID == nil
            let isCompanyBrowse = query == "" && companyID == 41077
            let genreID = body?["genreID"] as? Int
            let isGenreBrowse = query == "" && companyID == nil && genreID == 35
            isExpectedRequest = hasPairedHeaders && mediaType == "tv" && page == 1
                && (isGenreBrowse || (genreID == nil && (isTitleSearch || isCompanyBrowse)))
        case "/v1/imdb-lite/genres":
            responseFixture = "IMDbLiteGenres"
            isExpectedRequest = hasPairedHeaders && body?.isEmpty == true
        case "/v1/imdb-lite/recent":
            responseFixture = "IMDbLiteRecentPage"
            isExpectedRequest = hasPairedHeaders && (body?["mediaType"] as? String) == "tv"
                && (body?["page"] as? Int) == 2
        case "/v1/imdb-lite/companies":
            responseFixture = "IMDbLiteCompanies"
            isExpectedRequest = hasPairedHeaders && (body?["query"] as? String) == "A24"
        case "/v1/imdb-lite/person":
            responseFixture = "IMDbLitePerson"
            isExpectedRequest = hasPairedHeaders && (body?["id"] as? Int) == 12345
        case "/v1/imdb-lite/trending":
            responseFixture = "IMDbLiteTrendingPage"
            isExpectedRequest = hasPairedHeaders && (body?["page"] as? Int) == 1
        case "/v1/imdb-lite/people":
            responseFixture = "IMDbLitePeoplePage"
            isExpectedRequest = hasPairedHeaders
                && (body?["query"] as? String) == "Quinta Brunson"
                && (body?["page"] as? Int) == 1
        case "/v1/imdb-lite/bookmark":
            let isSaved = body?["isSaved"] as? Bool
            let key = body?["key"] as? String
            let title = body?["title"] as? [String: Any]
            let validSave = isSaved == true && key == "tmdb:tv:125935" && (title?["tmdbID"] as? Int) == 125935
            let validRemove = isSaved == false && key == "tmdb:tv:125935" && title == nil
            if hasPairedHeaders && (validSave || validRemove) {
                let bookmarks: [[String: Any]] = validSave ? [[
                    "title": [
                        "tmdbID": 125935,
                        "imdbID": "tt14218830",
                        "mediaType": "tv",
                        "title": "Abbott Elementary",
                        "year": 2021,
                        "overview": "Teachers at a Philadelphia public school.",
                        "posterURL": "https://image.tmdb.org/t/p/w500/abbott.jpg",
                        "tmdbRating": 8.0,
                        "libraryItemID": "show:Abbott Elementary (2021)",
                        "isWatchlisted": false
                    ],
                    "savedAt": "2026-11-29T14:00:00Z"
                ]] : []
                let snapshotPayload: [String: Any] = [
                    "generatedAt": "2026-11-29T14:00:00Z",
                    "lastUpdated": "2026-11-29T14:00:00Z",
                    "putIO": ["connected": true, "status": "Connected"],
                    "chill": ["connected": false, "status": "Not configured"],
                    "remoteFolderID": 0,
                    "remoteFolderName": "Put.io root",
                    "canGoBackRemoteFolder": false,
                    "transfers": [],
                    "files": [],
                    "mediaFiles": [],
                    "syncJobs": [],
                    "library": [],
                    "watchlist": [],
                    "imdbLiteBookmarks": bookmarks,
                    "history": [],
                    "chillSearch": ["query": "", "status": "Ready", "results": []],
                    "chillCatalog": ["status": "Ready", "movies": [], "series": []],
                    "watchlistStatus": "Synced"
                ]
                let responseBody = (try? JSONSerialization.data(withJSONObject: [
                    "ok": true,
                    "requestID": "fixture-request",
                    "data": snapshotPayload
                ])) ?? Data()
                let response = HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]
                )!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: responseBody)
                client?.urlProtocolDidFinishLoading(self)
                return
            }
            responseFixture = nil
            isExpectedRequest = false
        default:
            responseFixture = nil
            isExpectedRequest = false
        }

        let responseBody: Data
        let statusCode: Int
        if let responseFixture,
           isExpectedRequest,
           let fixtureURL = Bundle.module.url(forResource: responseFixture, withExtension: "json"),
           let fixtureData = try? Data(contentsOf: fixtureURL),
           let payload = try? JSONSerialization.jsonObject(with: fixtureData) {
            responseBody = (try? JSONSerialization.data(withJSONObject: [
                "ok": true,
                "requestID": "fixture-request",
                "data": payload
            ])) ?? Data()
            statusCode = 200
        } else {
            responseBody = (try? JSONSerialization.data(withJSONObject: [
                "ok": false,
                "requestID": "fixture-request",
                "data": NSNull(),
                "error": ["code": "bad_request", "message": "Fixture contract mismatch."]
            ])) ?? Data()
            statusCode = 400
        }

        let response = HTTPURLResponse(
            url: request.url!, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: responseBody)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private func bodyData() -> Data? {
        if let httpBody = request.httpBody { return httpBody }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while true {
            let count = buffer.withUnsafeMutableBufferPointer { pointer in
                stream.read(pointer.baseAddress!, maxLength: pointer.count)
            }
            if count < 0 { return nil }
            if count == 0 { return data }
            data.append(contentsOf: buffer.prefix(count))
        }
    }
}

final class CargoRemoteKitTests: XCTestCase {
    func testDisplayTitleKeepsExtensionlessReleaseNames() {
        XCTAssertEqual(CargoRemoteMediaTitle.clean("www.UIndex.org    -    Close-Up 1990 Criterion 1080p BluRay x264-OFT"), "Close-Up 1990 Criterion")
        XCTAssertEqual(CargoRemoteMediaTitle.clean("Close.Up.1990.1080p"), "Close Up 1990")
    }

    func testPersonalCatalogAndTrashCommandsRoundTrip() throws {
        let title = CargoPersonalTitle(mediaType: .movie, tmdbID: 123, imdbID: "tt123", title: "Fixture", year: 2024)
        let requestID = UUID()
        let commands: [(String, CargoRemoteCommand)] = [
            ("editPersonalCatalog", .editPersonalCatalog(.setWatched(title: title, episode: nil, watched: true, requestID: requestID))),
            ("prepareLibraryTrash", .prepareLibraryTrash(id: "movie:Fixture (2024)")),
            ("confirmLibraryTrash", .confirmLibraryTrash(planID: requestID)),
            ("cancelLibraryTrash", .cancelLibraryTrash(id: requestID))
        ]
        for (expectedType, command) in commands {
            let data = try JSONEncoder().encode(command)
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(body["type"] as? String, expectedType)
            XCTAssertEqual(try JSONDecoder().decode(CargoRemoteCommand.self, from: data), command)
        }
        XCTAssertEqual(title.key, "tmdb:movie:123")
        XCTAssertTrue(title.matches(.init(mediaType: .movie, tmdbID: nil, imdbID: "tt123", title: "Fixture", year: 2024)))
        XCTAssertFalse(title.matches(.init(mediaType: .tv, tmdbID: 123, imdbID: nil, title: "Fixture", year: 2024)))
    }

    func testCommandsUseResidentWireFormat() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let commands: [CargoRemoteCommand] = [
            .refresh,
            .addTransfer(url: "magnet:?xt=urn:btih:test"),
            .cancelTransfer(id: 42),
            .enqueueLocalSync(remoteFileID: 99),
            .openRemoteFolder(remoteFolderID: 12),
            .goBackRemoteFolder,
            .refreshPersonalWatchlist(url: "https://www.imdb.com/user/ur123/watchlist/"),
            .createTheaterShare(filePath: nil, libraryItemID: "show-1", season: 2, episode: 7, title: "Screening",
                expiresAfterDays: 7, maxFullViews: 10, maxUniqueViewers: 0, allowDownload: false),
            .updateTheaterShare(idOrToken: "tok-123", expiresAfterDays: 14, maxFullViews: 15, maxUniqueViewers: 3, allowDownload: true),
            .revokeTheaterShare(idOrToken: "tok-123"),
            .deleteTheaterShare(idOrToken: "tok-123"),
            .matchTheaterShare(idOrToken: "tok-123", title: "Heat", year: 1995),
            .refreshTheaterExposure,
            .addSeriesSubscription(imdbID: "tt11280740", tmdbID: 95396, title: "Severance", year: 2022, backfill: .newOnly),
            .addSeriesSubscription(imdbID: "tt0000001", tmdbID: nil, title: "Fixture Series", year: nil, backfill: .newOnly),
            .refreshSubscriptionSchedule(),
            .refreshSubscriptionSchedule(onlyIfMissing: true),
            .addFeedSubscription(url: "https://showrss.info/user/42.rss", title: "showRSS", keywords: ["1080p"], unwantedKeywords: ["cam"], backfill: nil),
            .removeSubscription(id: UUID()),
            .setSubscriptionPaused(id: UUID(), paused: true),
            .checkSubscriptions(id: UUID()),
            .checkSubscriptions(id: nil),
            .getSeason(subscriptionID: UUID(), season: 2),
            .setSubscriptionQuality(id: UUID(), profile: CargoRemoteQualityProfile(preferredResolution: "720p")),
            .setSubscriptionQuality(id: UUID(), profile: nil),
            .setEpisodeLedgerState(imdbID: "tt11280740", season: 2, episode: 3, state: .skipped)
        ]

        for command in commands {
            let data = try encoder.encode(command)
            XCTAssertEqual(try decoder.decode(CargoRemoteCommand.self, from: data), command)
        }
    }

    func testPairingLinkRoundTripsPlusCharacters() {
        let link = CargoPairingLink(serverURL: "http://cargo.tailnet.ts.net:39817", token: "ab+c/d=e")
        XCTAssertEqual(CargoPairingLink(parsing: link.urlString), link)
        XCTAssertNil(CargoPairingLink(parsing: "http://cargo.tailnet.ts.net:39817"))
    }

    func testResidentSnapshotFixtureDecodes() throws {
        let json = #"""
        {
          "generatedAt":"2026-09-21T20:00:00Z",
          "lastUpdated":"2026-09-21T19:59:00Z",
          "putIO":{"connected":true,"status":"Connected as test"},
          "chill":{"connected":false,"status":"Not configured"},
          "remoteFolderID":0,
          "remoteFolderName":"Put.io root",
          "canGoBackRemoteFolder":false,
          "transfers":[{"id":1,"name":"Arrival.mkv","status":"downloading","statusLabel":"Downloading","progress":0.5,"sizeBytes":100,"updatedAt":"2026-09-21T19:58:00Z"}],
          "files":[],
          "mediaFiles":[],
          "syncJobs":[],
          "library":[],
          "watchlist":[],
          "history":[],
          "chillSearch":{"query":"","status":"Search Chill for a release","results":[]},
          "chillCatalog":{"status":"Top movies and series appear here","movies":[],"series":[]},
          "watchlistStatus":"Not synced yet"
        }
        """#.data(using: .utf8)!

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let snapshot = try decoder.decode(CargoRemoteSnapshot.self, from: json)
        XCTAssertEqual(snapshot.transfers.first?.name, "Arrival.mkv")
        XCTAssertEqual(snapshot.transfers.first?.status, .downloading)
        XCTAssertTrue(snapshot.putIO.connected)
        XCTAssertNil(snapshot.disk)
        XCTAssertTrue(snapshot.subscriptions.isEmpty)
        XCTAssertTrue(snapshot.imdbLiteBookmarks.isEmpty)
        XCTAssertTrue(snapshot.personalCatalog.viewingHistory.isEmpty)
        XCTAssertTrue(snapshot.pendingLibraryTrash.isEmpty)
        XCTAssertNil(snapshot.libraryTrashPlan)
        XCTAssertTrue(snapshot.theaterShares.isEmpty)
        XCTAssertTrue(snapshot.subscriptionSchedule.isEmpty)
        XCTAssertTrue(snapshot.episodeLedger.isEmpty)
        XCTAssertTrue(snapshot.playbackProgress.isEmpty)
        XCTAssertTrue(snapshot.players.isEmpty)
        XCTAssertNil(snapshot.qualityProfile)

        let progressJSON = String(decoding: json, as: UTF8.self).replacingOccurrences(
            of: #""watchlistStatus":"Not synced yet""#,
            with: #""watchlistStatus":"Not synced yet","playbackProgress":[{"libraryItemID":"movie:fixture","positionSeconds":12.5,"durationSeconds":100.0,"updatedAt":"2026-09-21T19:58:00Z"}]"#
        )
        let progressed = try decoder.decode(CargoRemoteSnapshot.self, from: Data(progressJSON.utf8))
        XCTAssertEqual(progressed.playbackProgress.first?.libraryItemID, "movie:fixture")
        XCTAssertEqual(progressed.playbackProgress.first?.positionSeconds, 12.5)
    }

    func testSnapshotCarriesDiskUsageAndDetailedSyncErrors() throws {
        let json = #"""
        {
          "generatedAt":"2026-09-21T20:00:00Z",
          "lastUpdated":"2026-09-21T19:59:00Z",
          "putIO":{"connected":true,"status":"Connected as test"},
          "chill":{"connected":false,"status":"Not configured"},
          "disk":{"availableBytes":67000000000,"usedBytes":33000000000,"totalBytes":100000000000},
          "remoteFolderID":0,
          "remoteFolderName":"Put.io root",
          "canGoBackRemoteFolder":false,
          "transfers":[],
          "files":[],
          "mediaFiles":[],
          "syncJobs":[{"id":"00000000-0000-0000-0000-000000000001","remoteFileID":7,"name":"Movie.mkv","status":"failed","statusLabel":"Failed","progress":0,"hasError":true,"errorMessage":"Saved SSD access bookmark could not be resolved.","updatedAt":"2026-09-21T19:58:00Z"}],
          "library":[],
          "watchlist":[],
          "history":[],
          "chillSearch":{"query":"","status":"Search Chill for a release","results":[]},
          "chillCatalog":{"status":"Top movies and series appear here","movies":[],"series":[]},
          "watchlistStatus":"Not synced yet"
        }
        """#.data(using: .utf8)!

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let snapshot = try decoder.decode(CargoRemoteSnapshot.self, from: json)
        XCTAssertEqual(snapshot.disk?.availableBytes, 67_000_000_000)
        XCTAssertEqual(snapshot.syncJobs.first?.errorMessage, "Saved SSD access bookmark could not be resolved.")
    }

    func testTitleMetadataIsOptionalAndDecodesForBrowseSurfaces() throws {
        let json = #"""
        {
          "id":"movie:Arrival (2016)",
          "kind":"movie",
          "title":"Arrival",
          "year":2016,
          "relativePath":"Movies/Arrival (2016).mkv",
          "sizeBytes":100,
          "addedAt":"2026-09-21T19:59:00Z",
          "seasonCount":0,
          "episodeCount":0,
          "episodes":{},
          "metadata":{
            "tmdbID":329865,
            "mediaType":"movie",
            "posterURL":"https://image.tmdb.org/t/p/w185/poster.jpg",
            "overview":"A linguist works to communicate with visitors.",
            "rating":7.9,
            "externalURL":"https://www.themoviedb.org/movie/329865",
            "episodeCounts":{}
          }
        }
        """#.data(using: .utf8)!

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let item = try decoder.decode(CargoRemoteLibraryItem.self, from: json)
        XCTAssertEqual(item.metadata?.posterURL, "https://image.tmdb.org/t/p/w185/poster.jpg")
        XCTAssertEqual(item.metadata?.rating, 7.9)

        let legacy = #"""
        {
          "id":"movie:Old",
          "kind":"movie",
          "title":"Old",
          "year":null,
          "relativePath":"Movies/Old.mkv",
          "sizeBytes":100,
          "addedAt":"2026-09-21T19:59:00Z",
          "seasonCount":0,
          "episodeCount":0,
          "episodes":{}
        }
        """#.data(using: .utf8)!
        XCTAssertNil(try decoder.decode(CargoRemoteLibraryItem.self, from: legacy).metadata)
    }

    func testIMDbLiteTitleFixtureAndPairedPostContract() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [IMDbLiteFixtureURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = CargoRemoteAPIClient(
            baseURL: URL(string: "https://cargo.example")!,
            token: "fixture-token",
            clientID: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!,
            session: session
        )

        let byIMDbID = try await client.imdbLiteTitle(key: " tt14218830 ")
        XCTAssertEqual(byIMDbID.tmdbID, 125935)
        XCTAssertEqual(byIMDbID.imdbID, "tt14218830")
        XCTAssertEqual(byIMDbID.mediaType, "tv")
        XCTAssertEqual(byIMDbID.runtimeMinutes, 22)
        XCTAssertEqual(byIMDbID.cast.first?.role, "Janine Teagues")
        XCTAssertEqual(byIMDbID.triviaURL?.host, "www.imdb.com")
        XCTAssertEqual(byIMDbID.productionCompanies?.first?.name, "A24")
        XCTAssertEqual(byIMDbID.genres, ["Comedy"])
        XCTAssertEqual(byIMDbID.directorOrCreatorCredits?.first?.role, "Creator")
        XCTAssertEqual(byIMDbID.tagline, "Teachers with a lot to learn.")
        XCTAssertEqual(byIMDbID.backdropURL, "https://image.tmdb.org/t/p/w1280/backdrop.jpg")
        XCTAssertEqual(byIMDbID.status, "Returning Series")
        XCTAssertEqual(byIMDbID.releaseDate, "2021-12-07")
        XCTAssertEqual(byIMDbID.originalTitle, "Abbott Elementary")
        XCTAssertEqual(byIMDbID.originalLanguage, "en")
        XCTAssertEqual(byIMDbID.originCountries, ["US"])
        XCTAssertEqual(byIMDbID.certification, "TV-PG")
        XCTAssertEqual(byIMDbID.voteCount, 1420)
        XCTAssertEqual(byIMDbID.rottenTomatoes, 98)
        XCTAssertEqual(byIMDbID.metacritic, 80)
        XCTAssertEqual(byIMDbID.awards, "Won 4 Primetime Emmys. 32 wins & 112 nominations total")
        XCTAssertEqual(byIMDbID.networks, ["ABC"])
        XCTAssertEqual(byIMDbID.crew?.first?.id, 67890)
        XCTAssertEqual(byIMDbID.crew?.first?.name, "Randall Einhorn")
        XCTAssertEqual(byIMDbID.crew?.first?.role, "Director of Photography")
        XCTAssertEqual(byIMDbID.trailerURL, URL(string: "https://www.youtube.com/watch?v=cO-_7oi-61Y"))
        XCTAssertEqual(byIMDbID.watchProviders?.map(\.id), ["stream-15", "buy-2"])
        XCTAssertEqual(byIMDbID.watchProviders?.first?.name, "Hulu")
        XCTAssertEqual(byIMDbID.recommendations?.first?.id, "tmdb:tv:8592")
        XCTAssertEqual(byIMDbID.recommendations?.first?.title, "Parks and Recreation")
        XCTAssertEqual(byIMDbID.seasonSummaries?.first?.seasonNumber, 1)
        XCTAssertEqual(byIMDbID.seasonSummaries?.first?.episodeCount, 13)
        XCTAssertEqual(byIMDbID.nextEpisodeToAir, CargoIMDbLiteEpisodeStub(
            seasonNumber: 5, episodeNumber: 12, name: "Field Trip", airDate: "2026-12-09"
        ))
        XCTAssertEqual(byIMDbID.lastEpisodeToAir, CargoIMDbLiteEpisodeStub(
            seasonNumber: 5, episodeNumber: 11, name: "Parent-Teacher Conference", airDate: "2026-11-18"
        ))
        XCTAssertEqual(byIMDbID.logoURL, "https://image.tmdb.org/t/p/w500/abbott-logo.png")

        let byTMDBID = try await client.imdbLiteTitle(key: "TMDB:TV:125935")
        XCTAssertEqual(byTMDBID.title, "Abbott Elementary")

        do {
            _ = try await client.imdbLiteTitle(key: " \n ")
            XCTFail("An empty key must not make a request.")
        } catch let error as CargoRemoteAPIClient.ClientError {
            XCTAssertEqual(error, .invalidRequest)
        }

        let fixtureURL = try XCTUnwrap(Bundle.module.url(forResource: "IMDbLiteTitle", withExtension: "json"))
        var legacyTitle = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL)) as? [String: Any])
        for optionalKey in [
            "productionCompanies", "genres", "directorOrCreatorCredits",
            "tagline", "backdropURL", "status", "releaseDate",
            "originalTitle", "originalLanguage", "originCountries", "certification",
            "voteCount", "rottenTomatoes", "metacritic", "awards",
            "networks", "crew", "trailerURL", "watchProviders",
            "recommendations", "seasonSummaries", "nextEpisodeToAir", "lastEpisodeToAir", "logoURL", "enrichment"
        ] {
            legacyTitle.removeValue(forKey: optionalKey)
        }
        let legacyData = try JSONSerialization.data(withJSONObject: legacyTitle)
        let legacyDecoded = try JSONDecoder().decode(CargoIMDbLiteTitle.self, from: legacyData)
        XCTAssertNil(legacyDecoded.productionCompanies)
        XCTAssertNil(legacyDecoded.genres)
        XCTAssertNil(legacyDecoded.directorOrCreatorCredits)
        XCTAssertNil(legacyDecoded.tagline)
        XCTAssertNil(legacyDecoded.backdropURL)
        XCTAssertNil(legacyDecoded.status)
        XCTAssertNil(legacyDecoded.releaseDate)
        XCTAssertNil(legacyDecoded.originalTitle)
        XCTAssertNil(legacyDecoded.originalLanguage)
        XCTAssertNil(legacyDecoded.originCountries)
        XCTAssertNil(legacyDecoded.certification)
        XCTAssertNil(legacyDecoded.voteCount)
        XCTAssertNil(legacyDecoded.rottenTomatoes)
        XCTAssertNil(legacyDecoded.metacritic)
        XCTAssertNil(legacyDecoded.awards)
        XCTAssertNil(legacyDecoded.networks)
        XCTAssertNil(legacyDecoded.crew)
        XCTAssertNil(legacyDecoded.trailerURL)
        XCTAssertNil(legacyDecoded.watchProviders)
        XCTAssertNil(legacyDecoded.recommendations)
        XCTAssertNil(legacyDecoded.seasonSummaries)
        XCTAssertNil(legacyDecoded.nextEpisodeToAir)
        XCTAssertNil(legacyDecoded.lastEpisodeToAir)
        XCTAssertNil(legacyDecoded.logoURL)
        XCTAssertNil(legacyDecoded.enrichment)
    }

    func testIMDbLiteSeasonPostFixtureAndClientValidation() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [IMDbLiteFixtureURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = CargoRemoteAPIClient(
            baseURL: URL(string: "https://cargo.example")!,
            token: "fixture-token",
            clientID: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!,
            session: session
        )

        let season = try await client.imdbLiteSeason(tmdbID: 125935, season: 1)
        XCTAssertEqual(season.tmdbID, 125935)
        XCTAssertEqual(season.seasonNumber, 1)
        XCTAssertEqual(season.name, "Season 1")
        XCTAssertEqual(season.airDate, "2021-12-07")
        XCTAssertEqual(season.posterURL, "https://image.tmdb.org/t/p/w500/season1.jpg")
        XCTAssertEqual(season.episodes.count, 2)

        let first = try XCTUnwrap(season.episodes.first)
        XCTAssertEqual(first.id, "S1E1")
        XCTAssertEqual(first.episodeNumber, 1)
        XCTAssertEqual(first.title, "Pilot")
        XCTAssertEqual(first.stillURL, "https://image.tmdb.org/t/p/w300/s01e01.jpg")
        XCTAssertEqual(first.libraryItemID, "show:Abbott Elementary (2021)")
        XCTAssertTrue(first.isAired)

        let second = try XCTUnwrap(season.episodes.last)
        XCTAssertEqual(second.id, "S1E2")
        XCTAssertEqual(second.episodeNumber, 2)
        XCTAssertEqual(second.title, "Light Bulb")
        XCTAssertNil(second.libraryItemID)
        XCTAssertNil(second.ledgerState)
        XCTAssertFalse(second.isAired)

        for (tmdbID, seasonNumber) in [(0, 1), (-1, 1), (125935, 0), (125935, -1)] {
            do {
                _ = try await client.imdbLiteSeason(tmdbID: tmdbID, season: seasonNumber)
                XCTFail("Non-positive tmdbID (\(tmdbID)) or season (\(seasonNumber)) must not make a request.")
            } catch let error as CargoRemoteAPIClient.ClientError {
                XCTAssertEqual(error, .invalidRequest)
            }
        }
    }

    func testIMDbLiteSearchAndCompanyPostFixtures() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [IMDbLiteFixtureURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = CargoRemoteAPIClient(
            baseURL: URL(string: "https://cargo.example")!,
            token: "fixture-token",
            clientID: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!,
            session: session
        )

        let search = try await client.searchIMDbLite(query: "tt14218830", mediaType: .tv)
        XCTAssertEqual(search.results.first?.id, "tmdb:tv:125935")
        XCTAssertEqual(search.results.first?.libraryItemID, "show:Abbott Elementary (2021)")
        XCTAssertTrue(search.results.first?.isWatchlisted == true)
        XCTAssertEqual(search.nextPage, 2)

        let companyTitles = try await client.searchIMDbLite(query: "", mediaType: .tv, companyID: 41077)
        XCTAssertEqual(companyTitles.results.first?.title, "Abbott Elementary")

        let companies = try await client.searchIMDbLiteCompanies(query: "A24")
        XCTAssertEqual(companies.first?.id, 41077)
        XCTAssertEqual(companies.first?.name, "A24")

        do {
            _ = try await client.searchIMDbLite(query: "Abbott", mediaType: .tv, companyID: 41077)
            XCTFail("Title search and company browse must stay separate requests.")
        } catch let error as CargoRemoteAPIClient.ClientError {
            XCTAssertEqual(error, .invalidRequest)
        }
    }

    func testIMDbLiteGenreAndRecentPostFixtures() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [IMDbLiteFixtureURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = CargoRemoteAPIClient(
            baseURL: URL(string: "https://cargo.example")!,
            token: "fixture-token",
            clientID: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!,
            session: session
        )
        let genres = try await client.imdbLiteGenres()
        XCTAssertEqual(genres.first, .init(id: 35, name: "Comedy", mediaTypes: [.movie, .tv]))
        let genreTitles = try await client.searchIMDbLite(query: "", mediaType: .tv, genreID: 35)
        XCTAssertEqual(genreTitles.results.first?.title, "Abbott Elementary")
        let recent = try await client.imdbLiteRecent(.init(mediaType: .tv, page: 2))
        XCTAssertEqual(recent.results.first?.id, "tmdb:tv:125935")
        XCTAssertEqual(recent.nextPage, 3)
        XCTAssertNotNil(recent.cachedAt)
        XCTAssertNil(CargoIMDbLiteSearchRequest(query: "", companyID: 1, genreID: 35).validated())
    }

    func testIMDbLitePersonTrendingAndPeoplePostFixtures() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [IMDbLiteFixtureURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = CargoRemoteAPIClient(
            baseURL: URL(string: "https://cargo.example")!,
            token: "fixture-token",
            clientID: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!,
            session: session
        )

        let person = try await client.imdbLitePerson(id: 12345)
        XCTAssertEqual(person.id, 12345)
        XCTAssertEqual(person.name, "Quinta Brunson")
        XCTAssertEqual(person.credits.first?.id, "tmdb:tv:125935")
        XCTAssertEqual(person.credits.first?.actingRoles, ["Janine Teagues"])
        XCTAssertTrue(person.credits.first?.isCrew == true)

        let trending = try await client.imdbLiteTrending(page: 1)
        XCTAssertEqual(trending.results.first?.title, "Abbott Elementary")
        XCTAssertEqual(trending.nextPage, 2)

        let people = try await client.searchIMDbLitePeople(query: " Quinta Brunson ", page: 1)
        XCTAssertEqual(people.results.first?.name, "Quinta Brunson")
        XCTAssertEqual(people.results.first?.knownForDepartment, "Acting")
        XCTAssertEqual(people.nextPage, 2)

        do {
            _ = try await client.imdbLitePerson(id: 0)
            XCTFail("A nonpositive person ID must not make a request.")
        } catch let error as CargoRemoteAPIClient.ClientError {
            XCTAssertEqual(error, .invalidRequest)
        }
        do {
            _ = try await client.imdbLiteTrending(page: 0)
            XCTFail("Trending pages must be positive.")
        } catch let error as CargoRemoteAPIClient.ClientError {
            XCTAssertEqual(error, .invalidRequest)
        }
        do {
            _ = try await client.searchIMDbLitePeople(query: " \n ")
            XCTFail("An empty people query must not make a request.")
        } catch let error as CargoRemoteAPIClient.ClientError {
            XCTAssertEqual(error, .invalidRequest)
        }
    }

    func testIMDbLiteBookmarkClientValidationAndSnapshotRoundTrip() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [IMDbLiteFixtureURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let client = CargoRemoteAPIClient(
            baseURL: URL(string: "https://cargo.example")!,
            token: "fixture-token",
            clientID: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!,
            session: session
        )
        let hit = CargoIMDbLiteSearchHit(
            tmdbID: 125935,
            imdbID: "tt14218830",
            mediaType: .tv,
            title: "Abbott Elementary",
            year: 2021,
            overview: "Teachers at a Philadelphia public school.",
            posterURL: "https://image.tmdb.org/t/p/w500/abbott.jpg",
            tmdbRating: 8.0,
            libraryItemID: nil,
            isWatchlisted: false
        )

        let savedSnapshot = try await client.setIMDbLiteBookmark(
            CargoIMDbLiteBookmarkRequest(key: hit.id, title: hit, isSaved: true)
        )
        XCTAssertEqual(savedSnapshot.imdbLiteBookmarks.map(\.id), ["tmdb:tv:125935"])
        XCTAssertEqual(savedSnapshot.imdbLiteBookmarks.first?.title.libraryItemID, "show:Abbott Elementary (2021)")

        let removedSnapshot = try await client.setIMDbLiteBookmark(
            CargoIMDbLiteBookmarkRequest(key: hit.id, title: nil, isSaved: false)
        )
        XCTAssertTrue(removedSnapshot.imdbLiteBookmarks.isEmpty)

        for invalid in [
            CargoIMDbLiteBookmarkRequest(key: "TMDB:TV:125935", title: hit, isSaved: true),
            CargoIMDbLiteBookmarkRequest(key: "tmdb:movie:125935", title: hit, isSaved: true),
            CargoIMDbLiteBookmarkRequest(key: hit.id, title: nil, isSaved: true),
            CargoIMDbLiteBookmarkRequest(key: hit.id, title: hit, isSaved: false)
        ] {
            do {
                _ = try await client.setIMDbLiteBookmark(invalid)
                XCTFail("Invalid bookmark request must be rejected client-side.")
            } catch let error as CargoRemoteAPIClient.ClientError {
                XCTAssertEqual(error, .invalidRequest)
            }
        }
    }

    func testSubscriptionScheduleRoundTripsMissingAirDate() throws {
        let schedule = CargoRemoteSubscriptionSchedule(
            subscriptionID: UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!,
            imdbID: "tt0000002",
            tmdbID: 42,
            title: "Fixture Series",
            year: 2024,
            posterURL: nil,
            showStatus: "Returning Series",
            season: 2,
            episode: 3,
            episodeTitle: "Fixture Episode",
            airDate: nil,
            status: .dateUnknown,
            paused: true,
            scheduleUpdatedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(CargoRemoteSubscriptionSchedule.self, from: encoder.encode(schedule))
        XCTAssertEqual(decoded, schedule)
        XCTAssertEqual(decoded.status.badge.text, "Date Not Announced")
    }
}
