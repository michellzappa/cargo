import CargoRemoteKit
import Foundation
import XCTest
@testable import Cargo

/// Cargo has one viewer. A state file that the audience model wrote must still load.
final class SingleViewerStateTests: XCTestCase {
    private func decode(_ json: String) throws -> CargoState {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(CargoState.self, from: Data(json.utf8))
    }

    private let show = CargoPersonalTitle(mediaType: .tv, tmdbID: 77, imdbID: nil, title: "Series", year: nil)

    func testStateFromTheAudienceModelKeepsTheLatestProgressPerTitle() throws {
        let json = #"""
        {"transfers":[],"localJobs":[],"lastUpdated":"2026-12-03T10:00:00Z",
         "personalCatalog":{"entries":[{"title":{"mediaType":"tv","tmdbID":77,"title":"Series"},"episode":{"season":1,"episode":1},"isWatched":true,"audiences":["partner"],"updatedAt":"2026-12-03T10:00:00Z"}],
           "viewingHistory":[{"id":"00000000-0000-0000-0000-000000000001","title":{"mediaType":"tv","tmdbID":77,"title":"Series"},"episode":{"season":1,"episode":1},"watchedAt":"2026-12-03T10:00:00Z","source":"playback","audience":"partner"}],
           "titleAudiences":{"tmdb:tv:77":"me+partner"},"people":[{"id":"me","name":"Me"},{"id":"partner","name":"Anna"}]},
         "playbackProgress":{
           "show:x:S01E02":{"libraryItemID":"show:x","season":1,"episode":2,"positionSeconds":90,"durationSeconds":3000,"updatedAt":"2026-12-03T10:00:00Z"},
           "show:x:S01E02@partner":{"libraryItemID":"show:x","season":1,"episode":2,"positionSeconds":500,"durationSeconds":3000,"updatedAt":"2026-12-03T11:00:00Z","audience":"partner"},
           "show:x:S01E02@me+partner":{"libraryItemID":"show:x","season":1,"episode":2,"positionSeconds":700,"durationSeconds":3000,"updatedAt":"2026-12-03T12:00:00Z","audience":"me+partner"},
           "movie:y@partner":{"libraryItemID":"movie:y","positionSeconds":10,"durationSeconds":3000,"updatedAt":"2026-12-03T12:00:00Z","audience":"partner"}}}
        """#
        let state = try decode(json)
        XCTAssertEqual(Set(state.playbackProgress.keys), ["show:x:S01E02", "movie:y"])
        XCTAssertEqual(state.playbackProgress["show:x:S01E02"]?.positionSeconds, 700)
        XCTAssertEqual(state.playbackProgress["movie:y"]?.positionSeconds, 10)
        XCTAssertTrue(state.personalCatalog.isWatched(show, episode: .init(season: 1, episode: 1)))
        XCTAssertEqual(state.personalCatalog.viewingHistory.count, 1)
    }

    func testStateFromBeforeTheAudienceModelDecodes() throws {
        let json = #"""
        {"transfers":[],"localJobs":[],"lastUpdated":"2026-11-01T10:00:00Z","personalCatalog":{"entries":[{"title":{"mediaType":"tv","tmdbID":77,"title":"Series"},"episode":{"season":1,"episode":1},"isWatched":true,"updatedAt":"2026-11-01T10:00:00Z"}],
          "viewingHistory":[{"id":"00000000-0000-0000-0000-000000000001","title":{"mediaType":"tv","tmdbID":77,"title":"Series"},"episode":{"season":1,"episode":1},"watchedAt":"2026-11-01T10:00:00Z","source":"manual"}]},
         "playbackProgress":{"show:x:S01E02":{"libraryItemID":"show:x","season":1,"episode":2,"positionSeconds":90,"durationSeconds":3000,"updatedAt":"2026-11-02T10:00:00Z"}}}
        """#
        let state = try decode(json)
        XCTAssertEqual(state.playbackProgress["show:x:S01E02"]?.positionSeconds, 90)
        XCTAssertTrue(state.personalCatalog.isWatched(show, episode: .init(season: 1, episode: 1)))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let again = try decode(String(decoding: try encoder.encode(state), as: UTF8.self))
        XCTAssertEqual(again.personalCatalog, state.personalCatalog)
        XCTAssertEqual(again.playbackProgress, state.playbackProgress)
    }
}
