import CargoRemoteKit
import XCTest

final class CargoFixMatchTests: XCTestCase {
    private func item(_ kind: CargoRemoteLibraryKind, title: String = "Heat", path: String = "Movies/Heat (1995)/Heat.mkv",
                      metadata: CargoRemoteTitleMetadata? = nil) -> CargoRemoteLibraryItem {
        CargoRemoteLibraryItem(
            id: "\(kind.rawValue):a", kind: kind, title: title, year: 1995, relativePath: path, sizeBytes: 1,
            addedAt: Date(timeIntervalSince1970: 0), seasonCount: 0, episodeCount: 0, episodes: [:], metadata: metadata
        )
    }

    private func hit(_ id: Int, _ type: CargoIMDbLiteMediaType, episode: Int? = nil) -> CargoIMDbLiteSearchHit {
        CargoIMDbLiteSearchHit(
            tmdbID: id, imdbID: nil, mediaType: type, title: "T\(id)", year: 2000, overview: nil, posterURL: nil,
            tmdbRating: nil, libraryItemID: nil, isWatchlisted: false, season: episode == nil ? nil : 1, episode: episode
        )
    }

    func testKindGivesTheMediaType() {
        XCTAssertEqual(CargoFixMatch.mediaType(for: .movie), .movie)
        XCTAssertEqual(CargoFixMatch.mediaType(for: .show), .tv)
        XCTAssertNil(CargoFixMatch.mediaType(for: .video))
        XCTAssertFalse(CargoFixMatch.applies(to: item(.video)))
        XCTAssertTrue(CargoFixMatch.applies(to: item(.show)))
    }

    func testInitialQueryIsTheFileTitle() {
        XCTAssertEqual(CargoFixMatch.initialQuery(for: item(.movie)), "Heat")
        XCTAssertEqual(CargoFixMatch.initialQuery(for: item(.movie, title: " ", path: "Movies/Heat.1995.1080p.mkv")), "Heat 1995")
    }

    func testCandidatesKeepTheKindOnceWithoutEpisodes() {
        let hits = [hit(1, .movie), hit(2, .tv), hit(1, .movie), hit(3, .tv, episode: 2), hit(4, .movie)]
        XCTAssertEqual(CargoFixMatch.candidates(hits, for: .movie).map(\.tmdbID), [1, 4])
        XCTAssertEqual(CargoFixMatch.candidates(hits, for: .show).map(\.tmdbID), [2])
        XCTAssertEqual(CargoFixMatch.candidates(hits, for: .video), [])
    }

    func testRefusalNamesTheKind() {
        XCTAssertNil(CargoFixMatch.refusal(pick: .movie, kind: .movie))
        XCTAssertNil(CargoFixMatch.refusal(pick: .tv, kind: .show))
        XCTAssertEqual(CargoFixMatch.refusal(pick: .tv, kind: .movie), "This title is a movie. Pick a movie.")
        XCTAssertEqual(CargoFixMatch.refusal(pick: .movie, kind: .show), "This title is a TV show. Pick a TV show.")
        XCTAssertNotNil(CargoFixMatch.refusal(pick: .movie, kind: .video))
    }

    func testCurrentLine() {
        XCTAssertEqual(CargoFixMatch.currentLine(for: item(.movie), matchedTitle: nil), "Not matched")
        let matched = item(.movie, metadata: CargoRemoteTitleMetadata(
            tmdbID: 949, mediaType: "movie", year: 1995, posterURL: nil, overview: nil, rating: nil,
            externalURL: "", episodeCounts: [:]
        ))
        XCTAssertEqual(CargoFixMatch.currentLine(for: matched, matchedTitle: "Heat"), "Matched to Heat (1995)")
    }

    func testReferenceReadsIDsAndLinks() {
        XCTAssertEqual(CargoFixMatch.reference("603"), .tmdbID(603))
        XCTAssertEqual(CargoFixMatch.reference("TT0133093"), .imdb("tt0133093"))
        XCTAssertEqual(CargoFixMatch.reference("tmdb:tv:1396"), .tmdb(.tv, 1396))
        XCTAssertEqual(CargoFixMatch.reference("https://www.imdb.com/title/tt0133093/?ref_=x"), .imdb("tt0133093"))
        XCTAssertEqual(CargoFixMatch.reference("https://www.themoviedb.org/movie/603-the-matrix"), .tmdb(.movie, 603))
        XCTAssertEqual(CargoFixMatch.reference("https://www.themoviedb.org/tv/1396"), .tmdb(.tv, 1396))
        XCTAssertNil(CargoFixMatch.reference("https://example.com/movie/603"))
        XCTAssertNil(CargoFixMatch.reference("The Matrix"))
        XCTAssertNil(CargoFixMatch.reference("0"))
    }

    func testMenuListsFixMatchForALibraryTitleOnly() throws {
        let ref = try XCTUnwrap(CargoTitleRef(mediaType: .movie, tmdbID: 949, imdbID: nil))
        var state = CargoTitleState(ref: ref)
        XCTAssertFalse(CargoTitleMenu.items(for: state).contains { $0.action == .fixMatch })
        state.libraryItemIDs = ["movie:a"]
        let items = CargoTitleMenu.items(for: state).map(\.title)
        XCTAssertEqual(items.suffix(2), ["Fix Match", "Trash"])
        XCTAssertFalse(CargoTitleMenu.items(for: state, supported: [.play, .trash]).contains { $0.action == .fixMatch })
    }

    func testLibraryItemCarriesTheManualFlagOnlyWhenSet() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let plain = String(decoding: try encoder.encode(item(.movie)), as: UTF8.self)
        XCTAssertFalse(plain.contains("manualMatch"))
        let manual = CargoRemoteLibraryItem(
            id: "m", kind: .movie, title: "Heat", year: nil, relativePath: "x", sizeBytes: 0,
            addedAt: Date(timeIntervalSince1970: 0), seasonCount: 0, episodeCount: 0, episodes: [:], manualMatch: true
        )
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(CargoRemoteLibraryItem.self, from: encoder.encode(manual)).manualMatch, true)
    }
}
