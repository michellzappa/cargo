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

    // MARK: Per-shelf settings (#238, #118)

    func testOldShelfJSONDecodesWithDefaults() throws {
        let json = #"{"folderName":"Docs","genreIDs":[99],"id":"docs","media":"both","name":"Docs"}"#
        let shelf = try JSONDecoder().decode(CargoShelf.self, from: Data(json.utf8))
        XCTAssertNil(shelf.showInHome)
        XCTAssertNil(shelf.keepTitles)
        XCTAssertNil(shelf.sort)
        XCTAssertTrue(shelf.showsInHome)
        XCTAssertFalse(shelf.keepsTitles)
        // Nil fields stay off the wire, so an older client reads the same JSON.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        XCTAssertEqual(String(decoding: try encoder.encode(shelf), as: UTF8.self), json)
    }

    func testShelfFromBeforeSymbolsDecodes() throws {
        let json = #"{"folderName":"Docs","id":"docs","name":"Docs"}"#
        let shelf = try JSONDecoder().decode(CargoShelf.self, from: Data(json.utf8))
        XCTAssertEqual(shelf.media, .both)
        XCTAssertEqual(shelf.genreIDs, [])
        XCTAssertNil(shelf.symbol)
    }

    func testShelfSettingsRoundTrip() throws {
        let shelf = CargoShelf(
            id: "practice", name: "Practice", folderName: "Practice", media: .video, showInHome: false,
            keepTitles: true, sort: .title
        )
        let again = try JSONDecoder().decode(CargoShelf.self, from: try JSONEncoder().encode(shelf))
        XCTAssertEqual(again, shelf)
        XCTAssertFalse(again.showsInHome)
        XCTAssertTrue(again.keepsTitles)
    }

    func testUnknownSortDecodesAsNil() throws {
        let json = #"{"folderName":"Docs","id":"docs","media":"both","name":"Docs","sort":"rating","genreIDs":[]}"#
        XCTAssertNil(try JSONDecoder().decode(CargoShelf.self, from: Data(json.utf8)).sort)
    }

    func testShowsInHome() {
        let practice = CargoShelf(id: "practice", name: "Practice", folderName: "Practice", showInHome: false)
        let shelves = [practice, documentaries]
        XCTAssertFalse(CargoShelf.showsInHome(shelfID: "practice", shelves: shelves))
        XCTAssertTrue(CargoShelf.showsInHome(shelfID: "documentaries", shelves: shelves))
        XCTAssertTrue(CargoShelf.showsInHome(shelfID: nil, shelves: shelves))
        XCTAssertTrue(CargoShelf.showsInHome(shelfID: "gone", shelves: shelves))
    }

    func testShelfSortOrders() {
        struct Item { let title: String; let added: Double; let year: Int? }
        let items = [
            Item(title: "b", added: 2, year: 2001), Item(title: "A", added: 3, year: nil),
            Item(title: "c", added: 1, year: 2020)
        ]
        func titles(_ sort: CargoShelfSort) -> [String] {
            sort.ordered(items, added: { Date(timeIntervalSince1970: $0.added) }, title: \.title, year: \.year).map(\.title)
        }
        XCTAssertEqual(titles(.added), ["A", "b", "c"])
        XCTAssertEqual(titles(.oldest), ["c", "b", "A"])
        XCTAssertEqual(titles(.title), ["A", "b", "c"])
        XCTAssertEqual(titles(.year), ["c", "b", "A"])
        XCTAssertEqual(CargoShelf.sort(shelfID: "x", shelves: [CargoShelf(id: "x", name: "X", folderName: "X", sort: .year)]), .year)
        XCTAssertNil(CargoShelf.sort(shelfID: nil, shelves: []))
    }
}
