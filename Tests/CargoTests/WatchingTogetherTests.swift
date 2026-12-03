import Foundation
import struct CargoRemoteKit.CargoAudienceID
import struct CargoRemoteKit.CargoPersonalEpisode
import struct CargoRemoteKit.CargoPersonalTitle
import struct CargoRemoteKit.CargoRemotePlaybackProgress
import struct CargoRemoteKit.CargoRemotePlaybackProgressUpdate
import struct CargoRemoteKit.CargoRemotePlaybackProgressUpdateResult
import struct CargoRemoteKit.CargoRemotePlaybackSession
import struct CargoRemoteKit.CargoRemotePlaybackSessionRequest
import XCTest
@testable import Cargo

/// Audiences on the resident (docs/adr/0001-watching-together.md).
final class WatchingTogetherTests: XCTestCase {
    private let show = CargoPersonalTitle(mediaType: .tv, tmdbID: 77, imdbID: "tt7777", title: "Series", year: 2022)
    private let movie = CargoPersonalTitle(mediaType: .movie, tmdbID: 78, imdbID: nil, title: "Movie", year: 2023)
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    @MainActor
    private func makeCoordinator() -> (CargoCoordinator, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let coordinator = CargoCoordinator(
            store: CargoStore(stateURL: directory.appendingPathComponent("state.json")), client: UnconfiguredPutIOClient()
        )
        return (coordinator, directory)
    }

    func testStateFileFromBeforeAudiencesDecodesAsMe() throws {
        let json = #"""
        {"transfers":[],"localJobs":[],"lastUpdated":"2026-11-01T10:00:00Z","personalCatalog":{"entries":[{"title":{"mediaType":"tv","tmdbID":77,"title":"Series"},"episode":{"season":1,"episode":1},"isWatched":true,"updatedAt":"2026-11-01T10:00:00Z"}],
          "viewingHistory":[{"id":"00000000-0000-0000-0000-000000000001","title":{"mediaType":"tv","tmdbID":77,"title":"Series"},"episode":{"season":1,"episode":1},"watchedAt":"2026-11-01T10:00:00Z","source":"manual"}]},
         "playbackProgress":{"show:x:S01E02":{"libraryItemID":"show:x","season":1,"episode":2,"positionSeconds":90,"durationSeconds":3000,"updatedAt":"2026-11-02T10:00:00Z"}}}
        """#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let state = try decoder.decode(CargoState.self, from: Data(json.utf8))
        let episode = CargoPersonalEpisode(season: 1, episode: 1)
        XCTAssertEqual(state.personalCatalog.entry(for: show, episode: episode)?.audiences, [.me])
        XCTAssertEqual(state.personalCatalog.viewingHistory.first?.audience, .me)
        XCTAssertEqual(state.playbackProgress["show:x:S01E02"]?.audience, .me)
        XCTAssertEqual(state.playbackProgress["show:x:S01E02"]?.id, "show:x:S01E02")
        // Saving and loading again keeps the data.
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let again = try decoder.decode(CargoState.self, from: try encoder.encode(state))
        XCTAssertEqual(again.personalCatalog, state.personalCatalog)
        XCTAssertEqual(again.playbackProgress, state.playbackProgress)
    }

    @MainActor
    func testEachAudienceKeepsItsOwnWatchedState() throws {
        let (coordinator, directory) = makeCoordinator()
        defer { try? FileManager.default.removeItem(at: directory) }
        let episode = CargoPersonalEpisode(season: 1, episode: 1)
        try coordinator.applyPersonalCatalogChange(
            .setWatched(title: show, episode: episode, watched: true, requestID: UUID(), audience: .together), now: date
        )
        var catalog = coordinator.state.personalCatalog
        XCTAssertTrue(catalog.isWatched(show, episode: episode))
        XCTAssertTrue(catalog.hasWatched(show, episode: episode, by: .together))
        XCTAssertFalse(catalog.hasWatched(show, episode: episode, by: .me))
        XCTAssertEqual(catalog.viewingHistory.first?.audience, .together)

        // Me watches the same episode alone. Both audiences watched it, with one event each.
        try coordinator.applyPersonalCatalogChange(.setWatched(title: show, episode: episode, watched: true, requestID: UUID()), now: date)
        catalog = coordinator.state.personalCatalog
        XCTAssertEqual(catalog.entry(for: show, episode: episode)?.audiences, [.me, .together])
        XCTAssertEqual(catalog.viewingHistory.map(\.audience), [.me, .together])

        // Removing the Together event leaves Me.
        let togetherEvent = try XCTUnwrap(catalog.viewingHistory.first { $0.audience == .together })
        try coordinator.applyPersonalCatalogChange(.removeViewingEvent(id: togetherEvent.id), now: date)
        catalog = coordinator.state.personalCatalog
        XCTAssertEqual(catalog.entry(for: show, episode: episode)?.audiences, [.me])
        XCTAssertTrue(catalog.isWatched(show, episode: episode))

        // Unmarking with no audience clears every audience.
        try coordinator.applyPersonalCatalogChange(
            .setWatched(title: show, episode: episode, watched: true, requestID: UUID(), audience: .together), now: date
        )
        try coordinator.applyPersonalCatalogChange(.setWatched(title: show, episode: episode, watched: false, requestID: UUID()), now: date)
        XCTAssertFalse(coordinator.state.personalCatalog.isWatched(show, episode: episode))
    }

    @MainActor
    func testUnmarkingOneAudienceKeepsTheTitleWatchedForTheOther() throws {
        let (coordinator, directory) = makeCoordinator()
        defer { try? FileManager.default.removeItem(at: directory) }
        try coordinator.applyPersonalCatalogChange(.setWatched(title: movie, episode: nil, watched: true, requestID: UUID()), now: date)
        try coordinator.applyPersonalCatalogChange(
            .setWatched(title: movie, episode: nil, watched: true, requestID: UUID(), audience: .together), now: date
        )
        try coordinator.applyPersonalCatalogChange(
            .setWatched(title: movie, episode: nil, watched: false, requestID: UUID(), audience: .together), now: date
        )
        XCTAssertTrue(coordinator.state.personalCatalog.isWatched(movie))
        XCTAssertFalse(coordinator.state.personalCatalog.hasWatched(movie, by: .together))
        XCTAssertTrue(coordinator.state.personalCatalog.hasWatched(movie, by: .me))
    }

    @MainActor
    func testWatchingASeriesTogetherMarksItsEpisodesForTogetherOnly() throws {
        let (coordinator, directory) = makeCoordinator()
        defer { try? FileManager.default.removeItem(at: directory) }
        let episodes = [CargoPersonalEpisode(season: 1, episode: 1), CargoPersonalEpisode(season: 1, episode: 2)]
        try coordinator.applyPersonalCatalogChange(
            .setWatched(title: show, episode: nil, watched: true, requestID: UUID(), audience: .together),
            airedEpisodes: episodes, now: date
        )
        let catalog = coordinator.state.personalCatalog
        XCTAssertTrue(catalog.hasWatched(show, episode: episodes[1], by: .together))
        XCTAssertFalse(catalog.hasWatched(show, episode: episodes[1], by: .me))
        XCTAssertTrue(catalog.isWatched(show))
    }

    @MainActor
    func testDefaultAudienceAndPartnerNameAreValidatedAndStored() throws {
        let (coordinator, directory) = makeCoordinator()
        defer { try? FileManager.default.removeItem(at: directory) }
        try coordinator.applyPersonalCatalogChange(.setDefaultAudience(title: show, audience: .together), now: date)
        // Found from either key of the title.
        XCTAssertEqual(coordinator.state.personalCatalog.defaultAudience(for: show), .together)
        let imdbOnly = CargoPersonalTitle(mediaType: .tv, tmdbID: nil, imdbID: "tt7777", title: "Series", year: nil)
        XCTAssertEqual(coordinator.state.personalCatalog.defaultAudience(for: imdbOnly), .together)
        XCTAssertThrowsError(try coordinator.applyPersonalCatalogChange(
            .setDefaultAudience(title: show, audience: CargoAudienceID(rawValue: "friends")), now: date
        ))
        try coordinator.applyPersonalCatalogChange(.setDefaultAudience(title: show, audience: nil), now: date)
        XCTAssertNil(coordinator.state.personalCatalog.rememberedAudience(for: show))
        try coordinator.applyPersonalCatalogChange(.setPersonName(person: .partner, name: "  Anna  "), now: date)
        XCTAssertEqual(coordinator.state.personalCatalog.audienceNames.partnerName, "Anna")
        XCTAssertEqual(coordinator.state.personalCatalog.audienceNames.name(for: .together), "Me & Anna")
        try coordinator.applyPersonalCatalogChange(.setPersonName(person: .partner, name: " "), now: date)
        XCTAssertNil(coordinator.state.personalCatalog.audienceNames.partnerName)
        // The state survives a restart.
        try coordinator.applyPersonalCatalogChange(.setDefaultAudience(title: show, audience: .together), now: date)
        let restarted = CargoStore(stateURL: directory.appendingPathComponent("state.json")).snapshot()
        XCTAssertEqual(restarted.personalCatalog.defaultAudience(for: show), .together)
    }

    @MainActor
    func testEachAudienceSavesItsOwnPosition() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoTogetherTests-\(UUID().uuidString)", isDirectory: true)
        let library = directory.appendingPathComponent("Library", isDirectory: true)
        let showFolder = library.appendingPathComponent("TV Shows/Fixture", isDirectory: true)
        try FileManager.default.createDirectory(at: showFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("episode".utf8).write(to: showFolder.appendingPathComponent("Fixture S01E01.mp4"))

        let stateURL = directory.appendingPathComponent("state.json")
        let coordinator = CargoCoordinator(
            store: CargoStore(stateURL: stateURL), client: UnconfiguredPutIOClient(), chillClient: UnconfiguredChillClient()
        )
        coordinator.state.settings.libraryRootPath = library.path
        coordinator.state.libraryItems = [
            LibraryItem(
                id: "show:fixture", kind: .show, title: "Fixture", year: nil, relativePath: "TV Shows/Fixture",
                sizeBytes: 7, addedAt: Date(), episodes: [1: [1]]
            )
        ]
        let router = CargoRemoteAPIRouter(
            controller: CargoRemoteController(coordinator: coordinator),
            token: "test-token",
            playbackSessions: CargoPlaybackSessionStore(mediaEngine: TheaterMediaEngine(cacheRoot: directory.appendingPathComponent("cache")))
        )
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        func post<T: Codable>(_ path: String, _ body: some Encodable, as type: T.Type) async throws -> (Int, T?) {
            let response = await router.handle(CargoAPIRequest(
                method: "POST", uri: path, headers: ["authorization": "Bearer test-token"], body: try JSONEncoder().encode(body)
            ))
            return (response.statusCode, try? decoder.decode(CargoAPIEnvelope<T>.self, from: response.body).data)
        }

        let meReply = try await post(
            "/v1/playback/sessions", CargoRemotePlaybackSessionRequest(libraryItemID: "show:fixture", season: 1, episode: 1),
            as: CargoRemotePlaybackSession.self
        )
        let togetherReply = try await post(
            "/v1/playback/sessions",
            CargoRemotePlaybackSessionRequest(libraryItemID: "show:fixture", season: 1, episode: 1, audience: .together),
            as: CargoRemotePlaybackSession.self
        )
        let me = try XCTUnwrap(meReply.1)
        let together = try XCTUnwrap(togetherReply.1)
        XCTAssertEqual(me.audience, .me)
        XCTAssertEqual(together.audience, .together)
        _ = try await post("/v1/playback/progress", CargoRemotePlaybackProgressUpdate(playbackSessionID: me.id, sequence: 1, positionSeconds: 5), as: CargoRemotePlaybackProgressUpdateResult.self)
        _ = try await post("/v1/playback/progress", CargoRemotePlaybackProgressUpdate(playbackSessionID: together.id, sequence: 1, positionSeconds: 40), as: CargoRemotePlaybackProgressUpdateResult.self)

        let saved = CargoStore(stateURL: stateURL).snapshot().playbackProgress
        XCTAssertEqual(saved["show:fixture:S01E01"]?.positionSeconds, 5)
        XCTAssertEqual(saved["show:fixture:S01E01"]?.audience, .me)
        XCTAssertEqual(saved["show:fixture:S01E01@me+partner"]?.positionSeconds, 40)
        XCTAssertEqual(saved["show:fixture:S01E01@me+partner"]?.audience, .together)

        let unknown = try await post(
            "/v1/playback/sessions",
            CargoRemotePlaybackSessionRequest(libraryItemID: "show:fixture", season: 1, episode: 1, audience: CargoAudienceID(rawValue: "friends")),
            as: CargoRemotePlaybackSession.self
        )
        XCTAssertEqual(unknown.0, 400)
    }
}
