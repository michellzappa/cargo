import XCTest
@testable import CargoRemoteKit

final class CargoShelfTests: XCTestCase {
    private let documentaries = CargoShelf.documentaries
    private let anime = CargoShelf(id: "anime", name: "Anime", folderName: "Anime", media: .tv, genreIDs: [16])

    func testDefaultShelfRoutesDocumentaryGenre() {
        XCTAssertEqual(documentaries.genreIDs, [99])
        XCTAssertEqual(CargoShelf.route(kind: .movie, genreIDs: [18, 99], shelves: [documentaries])?.id, "documentaries")
        XCTAssertEqual(CargoShelf.route(kind: .show, genreIDs: [99], shelves: [documentaries])?.id, "documentaries")
    }

    func testNoMatchingGenreStaysOnBuiltInFolder() {
        XCTAssertNil(CargoShelf.route(kind: .movie, genreIDs: [18, 28], shelves: [documentaries]))
        XCTAssertNil(CargoShelf.route(kind: .movie, genreIDs: [], shelves: [documentaries]))
        XCTAssertNil(CargoShelf.route(kind: .movie, genreIDs: [99], shelves: []))
    }

    func testShelfOnlyTakesItsMedia() {
        XCTAssertNil(CargoShelf.route(kind: .movie, genreIDs: [16], shelves: [anime]))
        XCTAssertEqual(CargoShelf.route(kind: .show, genreIDs: [16], shelves: [anime])?.id, "anime")
    }

    func testFirstMatchingShelfWins() {
        let both = CargoShelf(id: "kids", name: "Kids", folderName: "Kids", media: .both, genreIDs: [16, 99])
        XCTAssertEqual(CargoShelf.route(kind: .show, genreIDs: [16, 99], shelves: [anime, both])?.id, "anime")
        XCTAssertEqual(CargoShelf.route(kind: .show, genreIDs: [16, 99], shelves: [both, anime])?.id, "kids")
    }

    func testValidationRejectsBadFolders() {
        let reserved = ["_Inbox", "Movies", "TV Shows"]
        XCTAssertNil(CargoShelf.validationError([documentaries, anime], reserved: reserved))
        func bad(_ folder: String) -> CargoShelf { CargoShelf(id: "x", name: "X", folderName: folder) }
        for folder in ["", "a/b", "..", ".hidden", "movies", "TV SHOWS", " Docs"] {
            XCTAssertNotNil(CargoShelf.validationError([bad(folder)], reserved: reserved), folder)
        }
        XCTAssertNotNil(CargoShelf.validationError([documentaries, documentaries], reserved: reserved))
        let clash = CargoShelf(id: "two", name: "Two", folderName: "documentaries")
        XCTAssertNotNil(CargoShelf.validationError([documentaries, clash], reserved: reserved))
    }

    func testMakeIDIsStableAndUnique() {
        XCTAssertEqual(CargoShelf.makeID(from: "Stand-Up Comedy!", existing: []), "stand-up-comedy")
        XCTAssertEqual(CargoShelf.makeID(from: "Anime", existing: ["anime"]), "anime-2")
        XCTAssertEqual(CargoShelf.makeID(from: "Movies", existing: []), "movies-2")
        XCTAssertEqual(CargoShelf.makeID(from: "???", existing: []), "shelf")
    }

    func testDestinationSwapsOnlyTheFolder() {
        XCTAssertEqual(CargoShelfMovePlan.destination(for: "Movies/Arrival (2016).mkv", folderName: "Documentaries"),
                       "Documentaries/Arrival (2016).mkv")
        XCTAssertEqual(CargoShelfMovePlan.destination(for: "TV Shows/Show (2020)", folderName: "Documentaries"),
                       "Documentaries/Show (2020)")
        XCTAssertNil(CargoShelfMovePlan.destination(for: "Loose.mkv", folderName: "Documentaries"))
    }

    func testShelfAndItemDecodeFromOlderPayloads() throws {
        let shelf = try JSONDecoder().decode(CargoShelf.self, from: Data(
            #"{"id":"a","name":"A","folderName":"A","media":"both","genreIDs":[99]}"#.utf8))
        XCTAssertEqual(shelf.genreIDs, [99])
        let data = try JSONEncoder().encode(documentaries)
        XCTAssertEqual(try JSONDecoder().decode(CargoShelf.self, from: data), documentaries)
    }
}

final class CargoShelfSymbolTests: XCTestCase {
    func testOldStateWithoutSymbolDecodesToGenericSymbol() throws {
        let json = #"{"id":"music","name":"Music","folderName":"Music","media":"both","genreIDs":[10402]}"#
        let shelf = try JSONDecoder().decode(CargoShelf.self, from: Data(json.utf8))
        XCTAssertNil(shelf.symbol)
        XCTAssertEqual(shelf.displaySymbol, CargoShelf.genericSymbol)
    }

    func testChosenSymbolRoundTrips() throws {
        let shelf = CargoShelf(id: "music", name: "Music", folderName: "Music", symbol: "music.note")
        let decoded = try JSONDecoder().decode(CargoShelf.self, from: JSONEncoder().encode(shelf))
        XCTAssertEqual(decoded.displaySymbol, "music.note")
    }
}

final class CargoShelfPerformanceRoutingTests: XCTestCase {
    private let documentaries = CargoShelf.documentaries
    private let music = CargoShelf(id: "music", name: "Music", folderName: "Music", genreIDs: [10402])
    private let musicAndDoc = [10402, 99]

    func testPerformanceGoesToMusicWhateverTheOrder() {
        for shelves in [[documentaries, music], [music, documentaries]] {
            XCTAssertEqual(CargoShelf.route(kind: .movie, genreIDs: musicAndDoc, shelves: shelves, isPerformance: true)?.id, "music")
        }
    }

    func testStoryGoesToDocumentariesWhateverTheOrder() {
        for shelves in [[documentaries, music], [music, documentaries]] {
            XCTAssertEqual(CargoShelf.route(kind: .movie, genreIDs: musicAndDoc, shelves: shelves, isPerformance: false)?.id, "documentaries")
        }
    }

    func testSingleMatchIgnoresThePerformanceTest() {
        XCTAssertEqual(CargoShelf.route(kind: .movie, genreIDs: [10402], shelves: [documentaries, music])?.id, "music")
        XCTAssertEqual(CargoShelf.route(kind: .movie, genreIDs: [99], shelves: [documentaries, music], isPerformance: true)?.id, "documentaries")
        XCTAssertFalse(CargoShelf.needsPerformanceTest([documentaries]))
    }

    func testPerformanceWords() {
        XCTAssertTrue(CargoShelf.isPerformance(["Radiohead The King of Limbs Live from the Basement (2011).mp4"]))
        XCTAssertTrue(CargoShelf.isPerformance(["Nine.Inch.Noize.Coachella.2026.1080p.WEB.mp4"]))
        XCTAssertTrue(CargoShelf.isPerformance(["concert film"]))
        XCTAssertTrue(CargoShelf.isPerformance(["Akhnaten (Met Opera, 2019)"]))
        XCTAssertTrue(CargoShelf.isPerformance(["filmed theater"]))
        XCTAssertFalse(CargoShelf.isPerformance(["Eat That Question Frank Zappa in His Own Words (2016).mp4"]))
        XCTAssertFalse(CargoShelf.isPerformance(["Searching for Sugar Man", "musician", "biography"]))
        XCTAssertFalse(CargoShelf.isPerformance(["Operation Finale", "Piano Concerto"]))
    }

    func testYouTubeDownloadPrefersTheYouTubeShelfOverAnEarlierVideoShelf() {
        let practice = CargoShelf(id: "practice", name: "Practice", folderName: "Practice", media: .video, genreIDs: [])
        XCTAssertEqual(CargoShelf.youtubeDownloadShelf(in: [documentaries, practice, .youtube])?.id, "youtube")
        XCTAssertEqual(CargoShelf.youtubeDownloadShelf(in: [documentaries, practice])?.id, "practice")
        XCTAssertNil(CargoShelf.youtubeDownloadShelf(in: [CargoShelf.documentaries]))
    }
}
