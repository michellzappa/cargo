import XCTest
@testable import CargoRemoteKit

final class CargoExtensionVideoTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testManifestBackwardCompatibleWithoutVideoSourcesOrRichCatalogs() throws {
        let json = """
        {
          "protocolVersion": 1,
          "id": "watch-folder",
          "name": "Watch Folder",
          "version": "1.0.0",
          "capabilities": {
            "catalogs": [
              { "id": "folder", "name": "Watch Folder", "kinds": ["movie"] }
            ],
            "titleActions": [],
            "hooks": []
          }
        }
        """
        let decoder = JSONDecoder()
        let decoded = try decoder.decode(CargoExtensionManifest.self, from: Data(json.utf8))
        let validated = try XCTUnwrap(decoded.validated())
        XCTAssertTrue(validated.capabilities.videoSources.isEmpty)
        XCTAssertNil(validated.capabilities.catalogs.first?.group)
        XCTAssertNil(validated.capabilities.catalogs.first?.presentation)

        let summary = CargoRemoteExtensionSummary(
            id: validated.id,
            name: validated.name,
            enabled: true,
            online: true,
            catalogs: validated.capabilities.catalogs
        )
        let encoded = try JSONEncoder().encode(summary)
        let encodedText = String(decoding: encoded, as: UTF8.self)
        XCTAssertFalse(encodedText.contains("videoSources"))
    }

    func testManifestValidatesVideoSourcesAndRichCatalogs() throws {
        let json = """
        {
          "protocolVersion": 1,
          "id": "documentaries",
          "name": "Documentaries",
          "version": "1.0.0",
          "capabilities": {
            "catalogs": [
              {
                "id": "pbs-nova",
                "name": "PBS NOVA",
                "kinds": ["tv"],
                "group": "Documentaries",
                "presentation": "episode"
              }
            ],
            "videoSources": [
              {
                "id": "arte",
                "name": "ARTE.tv Documentaries",
                "supportsSearch": true,
                "supportsChannels": true,
                "supportsStream": true,
                "supportsDownload": true,
                "supportsLive": true,
                "defaultMinDurationSeconds": 1200,
                "allowBackCatalog": true
              },
              {
                "id": "arte",
                "name": "Duplicate should drop"
              },
              {
                "id": "bad/id",
                "name": "Bad ID should drop"
              }
            ],
            "titleActions": [],
            "hooks": []
          }
        }
        """
        let decoded = try JSONDecoder().decode(CargoExtensionManifest.self, from: Data(json.utf8))
        let validated = try XCTUnwrap(decoded.validated())
        XCTAssertEqual(validated.capabilities.catalogs.count, 1)
        XCTAssertEqual(validated.capabilities.catalogs[0].group, "Documentaries")
        XCTAssertEqual(validated.capabilities.catalogs[0].presentation, .episode)
        XCTAssertEqual(validated.capabilities.videoSources.count, 1)
        let source = validated.capabilities.videoSources[0]
        XCTAssertEqual(source.id, "arte")
        XCTAssertTrue(source.supportsSearch)
        XCTAssertTrue(source.supportsChannels)
        XCTAssertTrue(source.supportsStream)
        XCTAssertTrue(source.supportsDownload)
        XCTAssertTrue(source.supportsLive)
        XCTAssertEqual(source.defaultMinDurationSeconds, 1200)
        XCTAssertTrue(source.allowBackCatalog)
    }

    func testCatalogItemAnthologyEpisodeFieldsAndRowKey() {
        let validItem = CargoExtensionCatalogItem(
            mediaType: .tv,
            tmdbID: 3562,
            imdbID: "tt0206501",
            title: "NOVA",
            year: 1974,
            subtitle: "PBS NOVA",
            season: 46,
            episode: 2,
            episodeTitle: "Einstein's Quantum Riddle",
            stillURL: "https://image.tmdb.org/t/p/w780/example.jpg",
            runtimeMinutes: 54,
            airDate: "2019-01-09"
        )
        XCTAssertEqual(validItem.season, 46)
        XCTAssertEqual(validItem.episode, 2)
        XCTAssertEqual(validItem.stillURL, "https://image.tmdb.org/t/p/w780/example.jpg")
        XCTAssertEqual(validItem.titleRef?.season, 46)
        XCTAssertEqual(validItem.titleRef?.episode, 2)

        let unsafeStill = CargoExtensionCatalogItem(
            mediaType: .tv,
            tmdbID: 3562,
            title: "NOVA",
            stillURL: "http://127.0.0.1/still.jpg"
        )
        XCTAssertNil(unsafeStill.stillURL)

        let hitA = CargoIMDbLiteSearchHit(
            tmdbID: 3562, imdbID: "tt0206501", mediaType: .tv, title: "NOVA", year: 1974,
            overview: nil, posterURL: nil, tmdbRating: nil, libraryItemID: nil, isWatchlisted: false,
            episodeTitle: "Ep 1", season: 46, episode: 1
        )
        let hitB = CargoIMDbLiteSearchHit(
            tmdbID: 3562, imdbID: "tt0206501", mediaType: .tv, title: "NOVA", year: 1974,
            overview: nil, posterURL: nil, tmdbRating: nil, libraryItemID: nil, isWatchlisted: false,
            episodeTitle: "Ep 2", season: 46, episode: 2
        )
        XCTAssertEqual(hitA.id, "tmdb:tv:3562")
        XCTAssertEqual(hitB.id, "tmdb:tv:3562")
        XCTAssertNotEqual(hitA.rowKey, hitB.rowKey)
        XCTAssertEqual(hitA.episodeLabel, "S46E1 · Ep 1")
    }

    func testResolveSanitizationBlocksSSRFHeadersAndCredentials() {
        let unsafeURLs = [
            "http://cdn.arte.tv/master.m3u8",
            "https://localhost/master.m3u8",
            "https://internal.local/master.m3u8",
            "https://127.0.0.1/master.m3u8",
            "https://10.0.0.1/master.m3u8",
            "https://172.16.4.1/master.m3u8",
            "https://192.168.1.50/master.m3u8",
            "https://100.64.0.10/master.m3u8",
            "https://169.254.169.254/latest/meta-data",
            "https://[::1]/master.m3u8",
            "https://[::ffff:127.0.0.1]/master.m3u8",
            "https://user:pass@cdn.arte.tv/master.m3u8",
            "https://cdn.arte.tv/master.m3u8\nX-Inject: 1"
        ]
        for url in unsafeURLs {
            let response = CargoExtensionVideoResolveResponse(videoURL: url, format: .hls)
            XCTAssertNil(response.sanitized(), "Expected rejection for \(url)")
        }

        let badAudio = CargoExtensionVideoResolveResponse(
            videoURL: "https://cdn.arte.tv/video.mp4",
            audioURL: "https://127.0.0.1/audio.m4a",
            format: .mp4
        )
        XCTAssertNil(badAudio.sanitized())

        let mixed = CargoExtensionVideoResolveResponse(
            videoURL: "https://cdn.arte.tv/master.m3u8",
            headers: [
                "user-agent": "Cargo/1.0",
                "Referer": "https://www.arte.tv/",
                "Authorization": "Bearer secret",
                "Cookie": "session=abc",
                "X-Forwarded-For": "127.0.0.1"
            ],
            format: .hls,
            captions: [
                CargoExtensionVideoCaption(language: "en", url: "https://cdn.arte.tv/en.vtt"),
                CargoExtensionVideoCaption(language: "bad", url: "http://10.0.0.1/bad.vtt")
            ],
            skipSegments: [
                CargoExtensionVideoSkipSegment(startSeconds: 0, endSeconds: 15, kind: "intro"),
                CargoExtensionVideoSkipSegment(startSeconds: 20, endSeconds: 10, kind: "invalid")
            ]
        )
        let sanitized = mixed.sanitized()
        XCTAssertNotNil(sanitized)
        XCTAssertEqual(sanitized?.headers, ["User-Agent": "Cargo/1.0", "Referer": "https://www.arte.tv/"])
        XCTAssertEqual(sanitized?.captions.count, 1)
        XCTAssertEqual(sanitized?.captions.first?.language, "en")
        XCTAssertEqual(sanitized?.skipSegments.count, 1)
    }

    func testExtensionVideoHitRowAndPlayIDRoundTrip() throws {
        let item = CargoExtensionVideoItem(
            id: "arte-105579-003-A",
            title: "Quantum Reality",
            channelID: "science",
            channelName: "ARTE Science",
            publishedAt: now.addingTimeInterval(-3 * 86_400),
            durationSeconds: 1800,
            thumbnailURL: "https://static-cdn.arte.tv/thumb.jpg",
            evergreen: true,
            captionsLanguages: ["en", "fr"]
        )
        let hit = item.searchHit(extensionID: "documentaries", sourceID: "arte")
        let row = try XCTUnwrap(CargoYouTubeResultRow(hit: hit, now: now))
        XCTAssertTrue(row.isExtensionVideo)
        XCTAssertEqual(row.extensionID, "documentaries")
        XCTAssertEqual(row.sourceID, "arte")
        XCTAssertEqual(row.videoID, "arte-105579-003-A")
        XCTAssertEqual(row.playID, "extvideo:documentaries:arte:arte-105579-003-A")

        let target = try XCTUnwrap(CargoExtensionVideoPlayID.target(from: row.playID))
        XCTAssertEqual(target.extensionID, "documentaries")
        XCTAssertEqual(target.sourceID, "arte")
        XCTAssertEqual(target.videoID, "arte-105579-003-A")
        XCTAssertNil(CargoExtensionVideoPlayID.target(from: "extvideo:bad:id"))
        XCTAssertNil(CargoExtensionVideoPlayID.target(from: "youtube:dQw4w9WgXcQ"))

        let encoded = try JSONEncoder().encode(hit)
        let decoded = try JSONDecoder().decode(CargoSearchHit.self, from: encoded)
        XCTAssertEqual(decoded, hit)
    }

    func testRankerEvergreenMinDurationAndLiveNow() {
        let oldEvergreen = CargoDiscoverCandidate(
            videoID: "ia-1969-moon",
            title: "Apollo 11 Restoration",
            channelID: "nasa",
            channelTitle: "Internet Archive",
            publishedAt: now.addingTimeInterval(-365 * 5 * 86_400),
            durationSeconds: 3600,
            viewCount: 5000,
            thumbnailURL: nil,
            source: .extensionSource,
            fetchedAt: now,
            extensionID: "documentaries",
            videoSourceID: "internet-archive",
            videoSourceName: "Internet Archive Films",
            evergreen: true,
            minDurationSeconds: 1200
        )
        let shortClip = CargoDiscoverCandidate(
            videoID: "arte-trailer",
            title: "Short Trailer",
            channelID: "science",
            channelTitle: "ARTE",
            publishedAt: now.addingTimeInterval(-86_400),
            durationSeconds: 90,
            viewCount: 1000,
            thumbnailURL: nil,
            source: .extensionSource,
            fetchedAt: now,
            extensionID: "documentaries",
            videoSourceID: "arte",
            videoSourceName: "ARTE.tv",
            evergreen: true,
            minDurationSeconds: 1200
        )
        let liveBroadcast = CargoDiscoverCandidate(
            videoID: "nhk-live",
            title: "NHK World Live",
            channelID: "nhk",
            channelTitle: "NHK World",
            publishedAt: now,
            durationSeconds: nil,
            viewCount: nil,
            thumbnailURL: nil,
            isLive: true,
            source: .extensionSource,
            fetchedAt: now,
            extensionID: "documentaries",
            videoSourceID: "nhk",
            videoSourceName: "NHK World"
        )
        XCTAssertTrue(CargoDiscoverRanker.isEligible(oldEvergreen, now: now, excluded: []))
        XCTAssertFalse(CargoDiscoverRanker.isEligible(shortClip, now: now, excluded: []))
        XCTAssertFalse(CargoDiscoverRanker.isEligible(liveBroadcast, now: now, excluded: []))

        let rows = CargoDiscoverRanker.rows(
            candidates: [oldEvergreen, shortClip, liveBroadcast],
            signals: [],
            excluded: [],
            channelTitles: [:],
            now: now,
            random: { _ in 0 }
        )
        XCTAssertEqual(rows.map(\.id), ["for-you", "live-now", "ext-documentaries-internet-archive"])
        XCTAssertEqual(rows.first { $0.id == "live-now" }?.items.first?.videoID, "nhk-live")

        let state = CargoYouTubeDiscoverState(rows: rows)
        let hid = state.hiding(videoID: oldEvergreen.trackingID)
        XCTAssertFalse(hid.rows.contains { $0.items.contains { $0.videoID == "ia-1969-moon" } })
    }

    func testSnapshotVideoSourcesAndGroupedCatalogs() {
        let docCatalog = CargoExtensionCatalog(id: "nova", name: "PBS NOVA", kinds: [.tv], group: "Documentaries", presentation: .episode)
        let letterboxd = CargoExtensionCatalog(id: "lb", name: "Top 250", kinds: [.movie], group: "Lists")
        let other = CargoExtensionCatalog(id: "misc", name: "Featured", kinds: [.movie])
        let source = CargoExtensionVideoSource(id: "arte", name: "ARTE", supportsSearch: true, supportsStream: true)

        let ext1 = CargoRemoteExtensionSummary(
            id: "doc", name: "Documentaries", enabled: true, online: true,
            catalogs: [docCatalog, letterboxd], videoSources: [source]
        )
        let ext2 = CargoRemoteExtensionSummary(
            id: "lists", name: "Lists Extension", enabled: true, online: true,
            catalogs: [other]
        )
        var snap = CargoRemoteSnapshot(
            generatedAt: now,
            lastUpdated: now,
            putIO: CargoRemoteConnection(connected: false, status: "Off"),
            chill: CargoRemoteConnection(connected: false, status: "Off"),
            appleTV: nil,
            disk: nil,
            remoteFolderID: 0,
            remoteFolderName: "Root",
            canGoBackRemoteFolder: false,
            transfers: [],
            files: [],
            mediaFiles: [],
            syncJobs: [],
            library: [],
            watchlist: [],
            history: [],
            chillSearch: CargoRemoteSearchState(query: "", status: "Idle", results: []),
            watchlistStatus: "Idle",
            watchlistURL: nil
        )
        XCTAssertFalse(snap.hasVideoDiscover)
        snap.extensions = [ext1, ext2]
        XCTAssertTrue(snap.hasVideoDiscover)
        XCTAssertEqual(snap.extensionVideoSources.count, 1)
        XCTAssertEqual(snap.extensionVideoSources.first?.id, "doc:arte")

        let movieGroups = CargoRemoteSnapshot.groupedExtensionCatalogSources([ext1, ext2], kind: .movie)
        XCTAssertEqual(movieGroups.map(\.title), ["Lists", "Lists Extension"])
        let tvGroups = CargoRemoteSnapshot.groupedExtensionCatalogSources([ext1, ext2], kind: .tv)
        XCTAssertEqual(tvGroups.map(\.title), ["Documentaries"])
    }
}
