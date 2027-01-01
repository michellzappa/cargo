import Foundation
import XCTest
@testable import CargoRemoteKit

/// The fixtures hold the JSON the resident wrote before CargoRemoteKit became
/// the only home of the wire types. A phone or an Apple TV in the field reads
/// and writes this JSON, so the encoding of every command and of the snapshot
/// must not change.
final class CargoRemoteWireFormatTests: XCTestCase {
    private func fixture(_ name: String) throws -> String {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json"))
        return try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// One command per line: `"name": {json}`.
    private func commandFixtures() throws -> [(name: String, json: String)] {
        try fixture("RemoteWireCommands").split(separator: "\n").compactMap { line in
            guard line.hasPrefix("\"") else { return nil }
            let text = line.hasSuffix(",") ? String(line.dropLast()) : String(line)
            let split = try XCTUnwrap(text.range(of: "\": "))
            return (String(text[text.index(after: text.startIndex)..<split.lowerBound]), String(text[split.upperBound...]))
        }
    }

    func testEveryCommandKeepsItsWireFormat() throws {
        let fixtures = try commandFixtures()
        XCTAssertEqual(fixtures.count, 65)
        for (name, json) in fixtures {
            let command = try decoder.decode(CargoRemoteCommand.self, from: Data(json.utf8))
            let encoded = String(decoding: try encoder.encode(command), as: UTF8.self)
            XCTAssertEqual(encoded, json, "command \(name)")
        }
    }

    func testFixturesCoverEveryCommandType() throws {
        let types = try Set(commandFixtures().compactMap { fixture -> String? in
            let object = try JSONSerialization.jsonObject(with: Data(fixture.json.utf8)) as? [String: Any]
            return object?["type"] as? String
        })
        XCTAssertEqual(types.count, 51)
        XCTAssertTrue(types.isSuperset(of: ["saveShelf", "removeShelf", "moveToShelf", "setLibraryMatch", "clearLibraryMatch", "createTheaterShare", "matchTheaterShare", "editPersonalCatalog", "youtubeGet", "youtubeFollow", "youtubeUnfollow"]))
    }

    func testCommandsBuiltInCodeEncodeToTheFixtures() throws {
        let id = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let cases: [(String, CargoRemoteCommand)] = [
            ("refresh", .refresh),
            ("editPersonalCatalog_dismiss", .editPersonalCatalog(.setDismissed(
                title: CargoPersonalTitle(mediaType: .movie, tmdbID: nil, imdbID: "tt1", title: "W", year: 1999),
                dismissed: true
            ))),
            ("editPersonalCatalog_note", .editPersonalCatalog(.setViewingNote(
                title: CargoPersonalTitle(mediaType: .movie, tmdbID: nil, imdbID: "tt1", title: "W", year: 1999),
                note: "Pacino and De Niro."
            ))),
            ("editPersonalCatalog_date", .editPersonalCatalog(.setViewingEventDate(
                id: id, watchedAt: ISO8601DateFormatter().date(from: "2026-11-30T20:00:00Z")!
            ))),
            ("youtubeGet", .youtubeGet(videoID: "dQw4w9WgXcQ")),
            ("youtubeFollow", .youtubeFollow(channel: "@veritasium")),
            ("youtubeUnfollow", .youtubeUnfollow(channelID: "UCHnyfMqiRRG1u-2MsSQLbXA")),
            ("moveToShelf", .moveToShelf(libraryItemID: "movie:a", shelfID: "docs")),
            ("moveToShelf_nil", .moveToShelf(libraryItemID: "movie:a", shelfID: nil)),
            ("setLibraryMatch", .setLibraryMatch(libraryItemID: "movie:a", tmdbID: 603, mediaType: .movie)),
            ("clearLibraryMatch", .clearLibraryMatch(libraryItemID: "movie:a")),
            ("removeShelf", .removeShelf(id: "docs")),
            ("skipInboxJob", .skipInboxJob(id: id)),
            ("organizeInboxItem", .organizeInboxItem(id: "Show/Show.S01E02.mkv")),
            ("skipInboxItem", .skipInboxItem(id: "Show/Show.S01E02.mkv")),
            ("replaceInboxItem", .replaceInboxItem(id: "Movie.2024.2160p.mkv")),
            ("setSubscriptionPaused", .setSubscriptionPaused(id: id, paused: true)),
            ("refreshSubscriptionSchedule_default", .refreshSubscriptionSchedule()),
            ("refreshFilmLists", .refreshFilmLists),
            ("checkSubscriptions", .checkSubscriptions(id: id)),
            ("checkSubscriptions_all", .checkSubscriptions(id: nil)),
            ("getSeason", .getSeason(subscriptionID: id, season: 2)),
            ("setSubscriptionQuality", .setSubscriptionQuality(id: id, profile: CargoRemoteQualityProfile(
                preferredResolution: "2160p", maxSizeBytes: 2_000_000_000, preferredCodec: "x265", topSeedersPoolSize: 5
            ))),
            ("setSubscriptionQuality_clear", .setSubscriptionQuality(id: id, profile: nil)),
            ("createTheaterShare_path", .createTheaterShare(
                filePath: "/Volumes/x/a.mkv", libraryItemID: nil, season: nil, episode: nil, title: nil,
                expiresAfterDays: nil, maxFullViews: nil, maxUniqueViewers: nil, allowDownload: nil
            )),
            ("matchTheaterShare", .matchTheaterShare(idOrToken: "tok", title: "Heat", year: 1995)),
            ("matchTheaterShare_min", .matchTheaterShare(idOrToken: "tok", title: nil, year: nil)),
            ("createTheaterShare_min", .createTheaterShare(
                filePath: nil, libraryItemID: "movie:a", season: nil, episode: nil, title: nil,
                expiresAfterDays: nil, maxFullViews: nil, maxUniqueViewers: nil, allowDownload: nil
            ))
        ]
        let fixtures = Dictionary(uniqueKeysWithValues: try commandFixtures().map { ($0.name, $0.json) })
        for (name, command) in cases {
            XCTAssertEqual(String(decoding: try encoder.encode(command), as: UTF8.self), fixtures[name], name)
        }
    }

    func testSnapshotKeepsItsWireFormat() throws {
        let expected = try fixture("RemoteWireSnapshot")
        let snapshot = try decoder.decode(CargoRemoteSnapshot.self, from: Data(try fixture("RemoteWireSnapshotInput").utf8))
        XCTAssertEqual(String(decoding: try encoder.encode(snapshot), as: UTF8.self), expected)
        let again = try decoder.decode(CargoRemoteSnapshot.self, from: Data(expected.utf8))
        XCTAssertEqual(again, snapshot)
    }

    func testOlderResidentLibraryItemDecodesWithDefaults() throws {
        let snapshot = try decoder.decode(CargoRemoteSnapshot.self, from: Data(try fixture("RemoteWireSnapshotInput").utf8))
        let item = try XCTUnwrap(snapshot.library.first { $0.id == "movie:c" })
        XCTAssertEqual(item.seasonCount, 0)
        XCTAssertEqual(item.episodeCount, 0)
        XCTAssertEqual(item.episodes, [:])
        XCTAssertNil(item.shelfID)
    }

    func testVideoLibraryItemAndDownloadJobsRoundTrip() throws {
        let item = CargoRemoteLibraryItem(
            id: "video:dQw4w9WgXcQ", kind: .video, title: "A video", year: nil,
            relativePath: "YouTube/A channel/A video [dQw4w9WgXcQ].mp4", sizeBytes: 10,
            addedAt: Date(timeIntervalSince1970: 0), seasonCount: 0, episodeCount: 0, episodes: [:],
            shelfID: "youtube", videoID: "dQw4w9WgXcQ", channel: "A channel", durationSeconds: 212,
            thumbnailURL: "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg"
        )
        let text = String(decoding: try encoder.encode(item), as: UTF8.self)
        XCTAssertTrue(text.contains("\"kind\":\"video\""))
        XCTAssertEqual(try decoder.decode(CargoRemoteLibraryItem.self, from: Data(text.utf8)), item)
        // A movie has none of the four video fields on the wire.
        let movie = CargoRemoteLibraryItem(
            id: "movie:a", kind: .movie, title: "A", year: 2001, relativePath: "Movies/A.mkv", sizeBytes: 1,
            addedAt: Date(timeIntervalSince1970: 0), seasonCount: 0, episodeCount: 0, episodes: [:]
        )
        let movieText = String(decoding: try encoder.encode(movie), as: UTF8.self)
        for key in ["videoID", "channel", "durationSeconds", "thumbnailURL"] {
            XCTAssertFalse(movieText.contains(key), key)
        }
    }

    func testSnapshotDownloadJobsAreOptionalOnDecode() throws {
        var snapshot = try decoder.decode(CargoRemoteSnapshot.self, from: Data(try fixture("RemoteWireSnapshotInput").utf8))
        XCTAssertNil(snapshot.downloadJobs)
        let job = CargoDownloadJob(id: "youtube-dQw4w9WgXcQ", sourceID: "youtube", title: "A video", state: .running, progress: 0.4)
        snapshot.downloadJobs = [job]
        let text = String(decoding: try encoder.encode(snapshot), as: UTF8.self)
        XCTAssertTrue(text.contains("\"downloadJobs\":[{"))
        XCTAssertEqual(try decoder.decode(CargoRemoteSnapshot.self, from: Data(text.utf8)).downloadJobs, [job])
    }

    func testSnapshotCarriesTransferProblemAndNoLocalPath() throws {
        let snapshot = try decoder.decode(CargoRemoteSnapshot.self, from: Data(try fixture("RemoteWireSnapshot").utf8))
        XCTAssertEqual(snapshot.transfers.first?.problem, "slow")
        let text = try fixture("RemoteWireSnapshot")
        XCTAssertFalse(text.contains("bookmark"))
        XCTAssertFalse(text.contains("/Users/"))
    }

    /// Each line of the sources fixture: `"name": {json}`.
    private func sourceFixtures() throws -> [(name: String, json: String)] {
        try fixture("RemoteWireSources").split(separator: "\n").compactMap { line in
            guard line.hasPrefix("\"") else { return nil }
            let text = line.hasSuffix(",") ? String(line.dropLast()) : String(line)
            let split = try XCTUnwrap(text.range(of: "\": "))
            return (String(text[text.index(after: text.startIndex)..<split.lowerBound]), String(text[split.upperBound...]))
        }
    }

    private func assertRoundTrip<T: Codable & Equatable>(_ type: T.Type, _ json: String, _ name: String) throws {
        let value = try decoder.decode(T.self, from: Data(json.utf8))
        XCTAssertEqual(String(decoding: try encoder.encode(value), as: UTF8.self), json, name)
    }

    func testSourceWireTypesKeepTheirWireFormat() throws {
        let fixtures = try sourceFixtures()
        XCTAssertEqual(fixtures.count, 23)
        for (name, json) in fixtures {
            switch name.split(separator: "_").first {
            case "youtube":
                if name == "youtube_status" {
                    try assertRoundTrip(CargoYouTubeStatus.self, json, name)
                } else {
                    try assertRoundTrip(CargoLocalYouTubeRequest.self, json, name)
                }
            case "ytpage":
                switch name {
                case "ytpage_video": try assertRoundTrip(CargoYouTubeVideoDetail.self, json, name)
                case "ytpage_channel": try assertRoundTrip(CargoYouTubeChannelPage.self, json, name)
                case "ytpage_videorequest": try assertRoundTrip(CargoYouTubeVideoRequest.self, json, name)
                default: try assertRoundTrip(CargoYouTubeChannelRequest.self, json, name)
                }
            case "ytdiscover":
                switch name {
                case "ytdiscover_state": try assertRoundTrip(CargoYouTubeDiscoverState.self, json, name)
                case "ytdiscover_request": try assertRoundTrip(CargoYouTubeDiscoverRequest.self, json, name)
                default: try assertRoundTrip(CargoYouTubeFeedbackRequest.self, json, name)
                }
            case "ytseed":
                if name == "ytseed_list" {
                    try assertRoundTrip(CargoYouTubeSeedList.self, json, name)
                } else {
                    try assertRoundTrip(CargoYouTubeSeedRequest.self, json, name)
                }
            case "playaction": try assertRoundTrip(CargoRemotePlayerAction.self, json, name)
            case "playsession": try assertRoundTrip(CargoRemotePlaybackSessionRequest.self, json, name)
            case "search": try assertRoundTrip(CargoYouTubeSearchState.self, json, name)
            case "hit": try assertRoundTrip(CargoSearchHit.self, json, name)
            case "ref": try assertRoundTrip(CargoAcquisitionRef.self, json, name)
            case "job": try assertRoundTrip(CargoDownloadJob.self, json, name)
            case "receipt": try assertRoundTrip(CargoRemotePlayerCommandReceipt.self, json, name)
            default: XCTFail("unknown fixture \(name)")
            }
        }
    }

    func testSourceWireTypesBuiltInCodeEncodeToTheFixtures() throws {
        let fixtures = Dictionary(uniqueKeysWithValues: try sourceFixtures().map { ($0.name, $0.json) })
        func text<T: Encodable>(_ value: T) throws -> String { String(decoding: try encoder.encode(value), as: UTF8.self) }
        XCTAssertEqual(try text(CargoSearchHit(
            sourceID: "chill", title: "Free Solo 2018 1080p", artworkURL: "poster-a.jpg",
            ref: .release(url: "magnet:?xt=urn:btih:abc")
        )), fixtures["hit_release"])
        XCTAssertEqual(try text(CargoSearchHit(
            sourceID: "youtube", title: "A video", ref: .youtubeVideo(id: "dQw4w9WgXcQ")
        )), fixtures["hit_youtube"])
        let video = CargoSearchHit(
            sourceID: "youtube", title: "A video",
            artworkURL: "https://i.ytimg.com/vi/dQw4w9WgXcQ/mqdefault.jpg",
            ref: .youtubeVideo(id: "dQw4w9WgXcQ"),
            channel: "A channel", durationSeconds: 212, publishedAt: "2009-10-25T06:57:33Z"
        )
        XCTAssertEqual(try text(video), fixtures["hit_youtubeFull"])
        XCTAssertEqual(try text(CargoYouTubeSearchState(query: "a video", hits: [video])), fixtures["search_youtube"])
        let discoverState = CargoYouTubeDiscoverState(
            rows: [CargoYouTubeDiscoverRow(id: "for-you", title: "For You", items: [
                CargoYouTubeDiscoverItem(hit: video, channelID: "UCuAXFkgsw1L7xaCfnd5JJOw", source: "following")
            ])],
            refreshedAt: Date(timeIntervalSince1970: 1_796_504_400), unitsUsed: 1_500, unitsBudget: 1_500,
            note: "The Discover budget for today is used up. The mix shows what Cargo saved."
        )
        XCTAssertEqual(try text(discoverState), fixtures["ytdiscover_state"])
        XCTAssertEqual(try text(CargoYouTubeDiscoverRequest(row: "trending", refresh: true)), fixtures["ytdiscover_request"])
        XCTAssertEqual(
            try text(CargoYouTubeFeedbackRequest(videoID: "dQw4w9WgXcQ", action: .fewerFromChannel)), fixtures["ytdiscover_feedback"]
        )
        let created = Date(timeIntervalSince1970: 1_796_504_400)
        let seedList = CargoYouTubeSeedList(seeds: [
            CargoYouTubeSeed(
                id: "seed-1", kind: .channel, value: "UCuAXFkgsw1L7xaCfnd5JJOw", title: "A channel", weight: .boost,
                until: CargoYouTubeSeedText.day(from: "2026-12-31"), createdAt: created
            ),
            CargoYouTubeSeed(id: "seed-2", kind: .topic, value: "synth repair", createdAt: created)
        ], now: created)
        XCTAssertEqual(try text(seedList), fixtures["ytseed_list"])
        XCTAssertEqual(
            try text(CargoYouTubeSeedRequest(action: .add, text: "@achannel", weight: .boost, until: "2026-12-31")),
            fixtures["ytseed_request"]
        )
        XCTAssertEqual(try text(CargoAcquisitionRef.chillEpisode(imdbID: "tt0795176", season: 1, episode: 2)), fixtures["ref_chillEpisode"])
        XCTAssertEqual(try text(CargoDownloadJob(
            id: "job-1", sourceID: "youtube", title: "A video", state: .running, progress: 0.5
        )), fixtures["job_running"])
        XCTAssertEqual(try text(CargoDownloadJob(
            id: "job-2", sourceID: "youtube", title: "B video", state: .failed, error: "yt-dlp failed"
        )), fixtures["job_failed"])
        XCTAssertEqual(try text(CargoYouTubeStatus(keySet: false, tools: [
            CargoYouTubeTool(name: "yt-dlp", found: true, version: "2026.11.30"),
            CargoYouTubeTool(name: "deno", found: false),
            CargoYouTubeTool(name: "ffmpeg", found: true)
        ])), fixtures["youtube_status"])
        XCTAssertEqual(try text(CargoLocalYouTubeRequest(action: .setKey, key: "k")), fixtures["youtube_request"])
        let playID = CargoYouTubePlayID.id(forVideo: "dQw4w9WgXcQ")
        XCTAssertEqual(
            try text(CargoRemotePlayerAction.play(libraryItemID: playID, season: nil, episode: nil, startAt: 30)),
            fixtures["playaction_youtube"]
        )
        XCTAssertEqual(try text(CargoRemotePlaybackSessionRequest(libraryItemID: playID)), fixtures["playsession_youtube"])
        XCTAssertEqual(try text(CargoRemotePlaybackSessionRequest(
            libraryItemID: "show:Show (2020)", season: 1, episode: 2,
            capabilities: CargoPlaybackCapabilities(hevc: true, dolbyDigital: true)
        )), fixtures["playsession_capabilities"])
        XCTAssertEqual(try text(CargoYouTubeVideoDetail(
            videoID: "dQw4w9WgXcQ", title: "A video", channelID: "UCuAXFkgsw1L7xaCfnd5JJOw", channelTitle: "A channel",
            publishedAt: "2009-10-25T06:57:33Z", durationSeconds: 212, viewCount: 1_234_567,
            description: "Line one\nLine two", thumbnailURL: "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg"
        )), fixtures["ytpage_video"])
        XCTAssertEqual(try text(CargoYouTubeChannelPage(
            channelID: "UCuAXFkgsw1L7xaCfnd5JJOw", title: "A channel", handle: "@achannel",
            avatarURL: "https://yt3.ggpht.com/avatar", subscriberCount: 4200, uploads: [video],
            nextPageToken: "EAAaBlBUOkNBVQ"
        )), fixtures["ytpage_channel"])
        XCTAssertEqual(try text(CargoYouTubeVideoRequest(videoID: "dQw4w9WgXcQ")), fixtures["ytpage_videorequest"])
        XCTAssertEqual(
            try text(CargoYouTubeChannelRequest(channel: "@achannel", pageToken: "EAAaBlBUOkNBVQ")),
            fixtures["ytpage_channelrequest"]
        )
        let command = CargoRemotePlayerCommand(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
            targetScreenID: UUID(uuidString: "33333333-3333-3333-3333-333333333333")!,
            issuedByName: "cargoctl",
            issuedAt: Date(timeIntervalSince1970: 1_796_119_200),
            action: .pause
        )
        XCTAssertEqual(
            try text(CargoRemotePlayerCommandReceipt(command: command, screenName: "Living Room", status: .expired)),
            fixtures["receipt_expired"]
        )
    }

    func testPlayIDCarriesAValidVideoIDOnly() {
        XCTAssertEqual(CargoYouTubePlayID.videoID(from: "youtube:dQw4w9WgXcQ"), "dQw4w9WgXcQ")
        XCTAssertNil(CargoYouTubePlayID.videoID(from: "youtube:short"))
        XCTAssertNil(CargoYouTubePlayID.videoID(from: "tt0795176"))
        XCTAssertTrue(CargoYouTubePlayID.isYouTube("youtube:short"))
    }

    func testYouTubeStatusSaysWhatIsMissingAndHowToFixIt() {
        let none = CargoYouTubeStatus(keySet: false, tools: CargoYouTubeStatus.toolNames.map { CargoYouTubeTool(name: $0, found: false) })
        XCTAssertFalse(none.isReady)
        XCTAssertEqual(none.summary, "No API key · Missing yt-dlp, deno, ffmpeg")
        XCTAssertEqual(none.installCommand, "brew install yt-dlp deno ffmpeg")
        XCTAssertEqual(none.fixes.count, 2)
        let ready = CargoYouTubeStatus(keySet: true, tools: CargoYouTubeStatus.toolNames.map { CargoYouTubeTool(name: $0, found: true) })
        XCTAssertTrue(ready.isReady)
        XCTAssertEqual(ready.connection, CargoRemoteConnection(connected: true, status: "Ready"))
        XCTAssertTrue(ready.fixes.isEmpty)
    }

    func testOlderResidentSnapshotHasNoYouTubeConnection() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try fixture("RemoteWireSnapshot").utf8)) as? [String: Any])
        XCTAssertNotNil(object.removeValue(forKey: "youtube"))
        let snapshot = try decoder.decode(CargoRemoteSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(snapshot.youtube)
    }

    func testTitleTriviaKeepsItsWireFormat() throws {
        let lines = try fixture("TitleTriviaWire").split(separator: "\n").map { line -> (String, String) in
            let text = String(line)
            let split = try XCTUnwrap(text.range(of: "\": "))
            return (String(text[text.index(after: text.startIndex)..<split.lowerBound]), String(text[split.upperBound...]))
        }
        let fixtures = Dictionary(uniqueKeysWithValues: lines)
        XCTAssertEqual(fixtures.count, 3)
        try assertRoundTrip(CargoTitleTrivia.self, try XCTUnwrap(fixtures["trivia"]), "trivia")
        try assertRoundTrip(CargoTitleTrivia.self, try XCTUnwrap(fixtures["failed"]), "failed")
        try assertRoundTrip(CargoTitleTriviaRequest.self, try XCTUnwrap(fixtures["request"]), "request")
        func text<T: Encodable>(_ value: T) throws -> String { String(decoding: try encoder.encode(value), as: UTF8.self) }
        let fetched = Date(timeIntervalSince1970: 1_796_551_200)
        let source = CargoTitleTrivia.sourceURL(imdbID: "tt0111161")
        XCTAssertEqual(try text(CargoTitleTrivia(imdbID: "tt0111161", items: [
            CargoTriviaItem(id: "tr0000001", text: "A plain fact & a \"quote\".", category: "Cameo", interested: 312, votes: 340),
            CargoTriviaItem(id: "tr0000002", text: "The ending.", isSpoiler: true)
        ], fetchedAt: fetched, sourceURL: source)), fixtures["trivia"])
        XCTAssertEqual(try text(CargoTitleTrivia(
            imdbID: "tt0111161", items: [], fetchedAt: fetched, sourceURL: source, reason: "IMDb did not answer in 25 seconds."
        )), fixtures["failed"])
        XCTAssertEqual(try text(CargoTitleTriviaRequest(imdbID: "tt0111161", refresh: true)), fixtures["request"])
    }

    func testSubtitleSearchKeepsItsWireFormat() throws {
        let lines = try fixture("SubtitleSearchWire").split(separator: "\n").map { line -> (String, String) in
            let text = String(line)
            let split = try XCTUnwrap(text.range(of: "\": "))
            return (String(text[text.index(after: text.startIndex)..<split.lowerBound]), String(text[split.upperBound...]))
        }
        let fixtures = Dictionary(uniqueKeysWithValues: lines)
        XCTAssertEqual(fixtures.count, 8)
        try assertRoundTrip(CargoSubtitleSearchRequest.self, try XCTUnwrap(fixtures["search"]), "search")
        try assertRoundTrip(CargoSubtitleSearchRequest.self, try XCTUnwrap(fixtures["searchLibrary"]), "searchLibrary")
        try assertRoundTrip(CargoSubtitleSearchResult.self, try XCTUnwrap(fixtures["result"]), "result")
        try assertRoundTrip(CargoSubtitleSearchResult.self, try XCTUnwrap(fixtures["empty"]), "empty")
        try assertRoundTrip(CargoSubtitleGetRequest.self, try XCTUnwrap(fixtures["get"]), "get")
        try assertRoundTrip(CargoSubtitleGetResult.self, try XCTUnwrap(fixtures["saved"]), "saved")
        try assertRoundTrip(CargoSubtitleBestRequest.self, try XCTUnwrap(fixtures["best"]), "best")
        try assertRoundTrip(CargoSubtitleBestResult.self, try XCTUnwrap(fixtures["bestResult"]), "bestResult")
        func text<T: Encodable>(_ value: T) throws -> String { String(decoding: try encoder.encode(value), as: UTF8.self) }
        let session = CargoSubtitleTarget(playbackSessionID: "abc123")
        XCTAssertEqual(try text(CargoSubtitleSearchRequest(target: session, language: "en")), fixtures["search"])
        XCTAssertEqual(try text(CargoSubtitleSearchRequest(
            target: CargoSubtitleTarget(libraryItemID: "show-1", season: 2, episode: 4)
        )), fixtures["searchLibrary"])
        XCTAssertEqual(try text(CargoSubtitleSearchResult(
            title: "Movie", fileName: "Movie (2020).mkv", language: "en",
            languages: [CargoSubtitleLanguage(code: "en", name: "English"), CargoSubtitleLanguage(code: "nl", name: "Dutch")],
            results: [CargoSubtitleCandidate(
                fileID: 42, releaseName: "Movie.2020.1080p.BluRay", language: "en", match: .hash, downloads: 1234, hearingImpaired: false
            )]
        )), fixtures["result"])
        XCTAssertEqual(try text(CargoSubtitleGetRequest(target: session, fileID: 42, language: "en")), fixtures["get"])
        XCTAssertEqual(try text(CargoSubtitleGetResult(fileName: "Movie (2020).en.srt", language: "en", replaced: true)), fixtures["saved"])
        XCTAssertEqual(try text(CargoSubtitleBestRequest(target: CargoSubtitleTarget(libraryItemID: "movie-1"))), fixtures["best"])
        XCTAssertEqual(try text(CargoSubtitleBestResult(
            saved: CargoSubtitleGetResult(fileName: "Movie (2020).en.srt", language: "en", replaced: false),
            candidate: CargoSubtitleCandidate(
                fileID: 42, releaseName: "Movie.2020.1080p.BluRay", language: "en", match: .hash, downloads: 1234, hearingImpaired: false
            )
        )), fixtures["bestResult"])
    }

    func testTitleConnectionsKeepTheirWireFormat() throws {
        let lines = try fixture("TitleConnectionsWire").split(separator: "\n").map { line -> (String, String) in
            let text = String(line)
            let split = try XCTUnwrap(text.range(of: "\": "))
            return (String(text[text.index(after: text.startIndex)..<split.lowerBound]), String(text[split.upperBound...]))
        }
        let fixtures = Dictionary(uniqueKeysWithValues: lines)
        XCTAssertEqual(fixtures.count, 3)
        try assertRoundTrip(CargoTitleConnections.self, try XCTUnwrap(fixtures["connections"]), "connections")
        try assertRoundTrip(CargoTitleConnections.self, try XCTUnwrap(fixtures["failed"]), "failed")
        try assertRoundTrip(CargoTitleConnectionsRequest.self, try XCTUnwrap(fixtures["request"]), "request")
        func text<T: Encodable>(_ value: T) throws -> String { String(decoding: try encoder.encode(value), as: UTF8.self) }
        let fetched = Date(timeIntervalSince1970: 1_796_551_200)
        let source = CargoTitleConnections.sourceURL(imdbID: "tt0080684")
        XCTAssertEqual(try text(CargoTitleConnections(imdbID: "tt0080684", groups: [
            CargoConnectionGroup(id: "follows", name: "Follows", items: [
                CargoConnectionItem(imdbID: "tt0076759", title: "Star Wars", year: 1977, note: "The story continues."),
                CargoConnectionItem(imdbID: "tt0086190", title: "Return of the Jedi")
            ])
        ], fetchedAt: fetched, sourceURL: source)), fixtures["connections"])
        XCTAssertEqual(try text(CargoTitleConnections(
            imdbID: "tt0080684", groups: [], fetchedAt: fetched, sourceURL: source, reason: "IMDb did not answer in 25 seconds."
        )), fixtures["failed"])
        XCTAssertEqual(try text(CargoTitleConnectionsRequest(imdbID: "tt0080684", refresh: true)), fixtures["request"])
    }

    func testDiaryWireTypesKeepTheirWireFormat() throws {
        let lines = try fixture("DiaryWire").split(separator: "\n").map { line -> (String, String) in
            let text = String(line)
            let split = try XCTUnwrap(text.range(of: "\": "))
            return (String(text[text.index(after: text.startIndex)..<split.lowerBound]), String(text[split.upperBound...]))
        }
        let fixtures = Dictionary(uniqueKeysWithValues: lines)
        XCTAssertEqual(fixtures.count, 6)
        try assertRoundTrip(CargoDiaryRequest.self, try XCTUnwrap(fixtures["request"]), "request")
        try assertRoundTrip(CargoDiary.self, try XCTUnwrap(fixtures["diary"]), "diary")
        try assertRoundTrip(CargoYearInReviewRequest.self, try XCTUnwrap(fixtures["yearRequest"]), "yearRequest")
        try assertRoundTrip(CargoYearInReview.self, try XCTUnwrap(fixtures["year"]), "year")
        try assertRoundTrip(CargoDiaryExportRequest.self, try XCTUnwrap(fixtures["exportRequest"]), "exportRequest")
        try assertRoundTrip(CargoDiaryExport.self, try XCTUnwrap(fixtures["export"]), "export")
        func text<T: Encodable>(_ value: T) throws -> String { String(decoding: try encoder.encode(value), as: UTF8.self) }
        XCTAssertEqual(try text(CargoDiaryExportRequest(format: .letterboxd, year: 2026)), fixtures["exportRequest"])
        let entry = CargoDiaryEntry(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!, title: "Heat", year: 1995, mediaType: "movie",
            key: "tmdb:movie:949", imdbID: "tt0113277", tmdbID: 949, watchedAt: Date(timeIntervalSince1970: 1_796_551_200),
            source: "playback", rewatch: true, note: "Pacino."
        )
        XCTAssertEqual(try text(CargoDiary(year: 2026, total: 1, entries: [entry])), fixtures["diary"])
    }

    func testEventKeepsItsWireFormat() throws {
        let expected = try fixture("RemoteWireEvent")
        let event = try decoder.decode(CargoRemoteEvent.self, from: Data(expected.utf8))
        XCTAssertEqual(String(decoding: try encoder.encode(event), as: UTF8.self), expected)
    }

    /// A screen collects its own device token in this body. Old screens read
    /// the same shape, so the field names must not change.
    func testPairingStatusKeepsItsWireFormat() throws {
        let expected = try fixture("RemoteWirePairingStatus")
        let status = try decoder.decode(CargoScreenPairingStatus.self, from: Data(expected.utf8))
        XCTAssertEqual(status, CargoScreenPairingStatus(state: .approved, token: "device-token-for-one-screen"))
        XCTAssertEqual(String(decoding: try encoder.encode(status), as: UTF8.self), expected)
        let pending = String(decoding: try encoder.encode(CargoScreenPairingStatus(state: .pending)), as: UTF8.self)
        XCTAssertEqual(pending, #"{"state":"pending"}"#)
    }

    /// A companion that writes into `_Inbox` reads this body after `POST /v1/inbox/scan`.
    func testInboxScanResultKeepsItsWireFormat() throws {
        let expected = try fixture("InboxScanWire")
        let result = try decoder.decode(CargoInboxScanResult.self, from: Data(expected.utf8))
        XCTAssertEqual(result, CargoInboxScanResult(
            found: 3,
            organized: ["a.mkv"],
            failed: [.init(name: "c.mkv", reason: "Cargo could not tell if this is a movie or an episode.")],
            automaticOrganization: true
        ))
        XCTAssertEqual(String(decoding: try encoder.encode(result), as: UTF8.self), expected)
        XCTAssertEqual(result.summary, "3 video files in the Inbox: 1 organized, 1 failed.")
        XCTAssertEqual(CargoInboxScanResult(found: 0, automaticOrganization: false).summary, "The Inbox has no video files.")
    }
}
