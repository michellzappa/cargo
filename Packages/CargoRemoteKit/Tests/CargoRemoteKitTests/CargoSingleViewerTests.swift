import XCTest
@testable import CargoRemoteKit

/// Cargo has one viewer. State that the audience model wrote (2026-12-03, #134) must still decode.
final class CargoSingleViewerTests: XCTestCase {
    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private let series = CargoPersonalTitle(mediaType: .tv, tmdbID: 77, imdbID: nil, title: "Series", year: nil)

    /// A catalog as the audience model saved it: audiences on entries and events, people, default audiences.
    private let audienceCatalog = #"""
    {"entries":[
      {"title":{"mediaType":"tv","tmdbID":77,"title":"Series"},"episode":{"season":1,"episode":1},"isWatched":true,"audiences":["me","partner"],"updatedAt":"2026-12-03T10:00:00Z"},
      {"title":{"mediaType":"tv","tmdbID":77,"title":"Series"},"episode":{"season":1,"episode":2},"isWatched":true,"audiences":["partner"],"updatedAt":"2026-12-03T11:00:00Z"},
      {"title":{"mediaType":"movie","tmdbID":78,"title":"Movie"},"isWatched":true,"audiences":["me+partner"],"updatedAt":"2026-12-03T12:00:00Z"}],
     "viewingHistory":[
      {"id":"00000000-0000-0000-0000-000000000001","title":{"mediaType":"tv","tmdbID":77,"title":"Series"},"episode":{"season":1,"episode":2},"watchedAt":"2026-12-03T11:00:00Z","source":"playback","audience":"partner"}],
     "titleAudiences":{"tmdb:tv:77":"me+partner"},
     "people":[{"id":"me","name":"Me"},{"id":"partner","name":"Anna"}],
     "keepForever":["tmdb:tv:77"]}
    """#

    func testCatalogFromTheAudienceModelDecodesAndCountsAnyAudienceAsWatched() throws {
        let catalog = try decoder.decode(CargoPersonalCatalog.self, from: Data(audienceCatalog.utf8))
        XCTAssertEqual(catalog.entries.count, 3)
        XCTAssertTrue(catalog.isWatched(series, episode: .init(season: 1, episode: 1)))
        XCTAssertTrue(catalog.isWatched(series, episode: .init(season: 1, episode: 2)))
        XCTAssertTrue(catalog.isWatched(.init(mediaType: .movie, tmdbID: 78, imdbID: nil, title: "Movie", year: nil)))
        XCTAssertEqual(catalog.viewingHistory.count, 1)
        XCTAssertTrue(catalog.isKept(series))
    }

    func testSavingDropsTheAudienceFields() throws {
        let catalog = try decoder.decode(CargoPersonalCatalog.self, from: Data(audienceCatalog.utf8))
        let text = try XCTUnwrap(String(data: encoder.encode(catalog), encoding: .utf8))
        for word in ["audience", "people", "partner", "anna"] { XCTAssertFalse(text.lowercased().contains(word), word) }
        XCTAssertEqual(try decoder.decode(CargoPersonalCatalog.self, from: Data(text.utf8)).entries.count, 3)
    }

    func testCatalogFromBeforeTheAudienceModelDecodes() throws {
        let json = #"""
        {"entries":[{"title":{"mediaType":"tv","tmdbID":77,"title":"Series"},"episode":{"season":1,"episode":1},"isWatched":true,"updatedAt":"2026-11-01T10:00:00Z"}],
         "viewingHistory":[{"id":"00000000-0000-0000-0000-000000000002","title":{"mediaType":"tv","tmdbID":77,"title":"Series"},"episode":{"season":1,"episode":1},"watchedAt":"2026-11-01T10:00:00Z","source":"manual"}]}
        """#
        let catalog = try decoder.decode(CargoPersonalCatalog.self, from: Data(json.utf8))
        XCTAssertTrue(catalog.isWatched(series, episode: .init(season: 1, episode: 1)))
        XCTAssertEqual(catalog.viewingHistory.count, 1)
        XCTAssertTrue(catalog.keepForever.isEmpty)
    }

    func testProgressRecordWithAnAudienceDecodes() throws {
        let json = #"""
        {"libraryItemID":"show:x","season":1,"episode":2,"positionSeconds":90,"durationSeconds":3000,
         "updatedAt":"2026-12-03T10:00:00Z","audience":"me+partner"}
        """#
        let progress = try decoder.decode(CargoRemotePlaybackProgress.self, from: Data(json.utf8))
        XCTAssertEqual(progress.positionSeconds, 90)
        XCTAssertEqual(progress.id, CargoRemotePlaybackProgress.episodeID(libraryItemID: "show:x", season: 1, episode: 2))
    }

    func testRequestsAndPeersFromOldClientsDecode() throws {
        let request = #"{"libraryItemID":"show:x","season":1,"episode":2,"audience":"partner"}"#
        XCTAssertEqual(try decoder.decode(CargoRemotePlaybackSessionRequest.self, from: Data(request.utf8)).episode, 2)
        let play = #"{"type":"play","libraryItemID":"show:x","season":1,"episode":2,"audience":"me+partner"}"#
        XCTAssertEqual(
            try decoder.decode(CargoRemotePlayerAction.self, from: Data(play.utf8)),
            .play(libraryItemID: "show:x", season: 1, episode: 2, startAt: nil)
        )
        let registration = #"{"id":"00000000-0000-0000-0000-000000000003","name":"iPhone","platform":"ios","owner":"partner"}"#
        XCTAssertEqual(try decoder.decode(CargoRemotePresenceRegistration.self, from: Data(registration.utf8)).name, "iPhone")
    }

    func testSetWatchedFromAnOldClientDecodes() throws {
        let change = CargoPersonalCatalogChange.setWatched(title: series, episode: nil, watched: true, requestID: UUID())
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(change)) as? [String: Any])
        var inner = try XCTUnwrap(object["setWatched"] as? [String: Any])
        inner["audience"] = "partner"
        object["setWatched"] = inner
        let data = try JSONSerialization.data(withJSONObject: object)
        XCTAssertEqual(try decoder.decode(CargoPersonalCatalogChange.self, from: data), change)
    }
}
