import XCTest
@testable import CargoRemoteKit

final class CargoViewingDiaryTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text + "T20:00:00Z")! }

    private let heat = CargoPersonalTitle(mediaType: .movie, tmdbID: 949, imdbID: "tt0113277", title: "Heat, Director's Cut", year: 1995)
    private let doc = CargoPersonalTitle(mediaType: .movie, tmdbID: 5, imdbID: nil, title: "Free Solo", year: 2018)
    private let show = CargoPersonalTitle(mediaType: .tv, tmdbID: 7, imdbID: "tt7", title: "Show", year: 2020)

    private func event(_ title: CargoPersonalTitle, _ day: String, episode: CargoPersonalEpisode? = nil) -> CargoViewingEvent {
        CargoViewingEvent(id: UUID(), title: title, episode: episode, watchedAt: date(day), source: .playback)
    }

    private func catalog() -> CargoPersonalCatalog {
        var catalog = CargoPersonalCatalog(viewingHistory: [
            event(heat, "2026-03-01"),
            event(heat, "2025-12-31"),
            event(doc, "2026-06-10"),
            event(show, "2026-06-11", episode: CargoPersonalEpisode(season: 1, episode: 1)),
            event(show, "2026-06-12", episode: CargoPersonalEpisode(season: 1, episode: 2)),
            event(show, "2026-06-20", episode: CargoPersonalEpisode(season: 1, episode: 1))
        ])
        catalog.setViewingNote(heat, "  Pacino\nand De Niro. ")
        return catalog
    }

    func testNoteIsOneLineAndClears() {
        var catalog = catalog()
        XCTAssertEqual(catalog.viewingNote(for: heat), "Pacino and De Niro.")
        XCTAssertEqual(catalog.viewingNote(for: CargoPersonalTitle(mediaType: .movie, tmdbID: nil, imdbID: "tt0113277", title: "Heat", year: nil)),
                       "Pacino and De Niro.")
        XCTAssertFalse(catalog.setViewingNote(heat, "Pacino and De Niro."))
        XCTAssertTrue(catalog.setViewingNote(heat, "   "))
        XCTAssertNil(catalog.viewingNote(for: heat))
        XCTAssertTrue(catalog.viewingNotes.isEmpty)
        XCTAssertEqual(CargoViewingDiary.normalizedNote(String(repeating: "a", count: 400))?.count, CargoViewingDiary.maxNoteLength)
    }

    func testNotesStayOutOfOldStateAndSurviveEncoding() throws {
        let empty = try JSONEncoder().encode(CargoPersonalCatalog())
        XCTAssertFalse(String(decoding: empty, as: UTF8.self).contains("viewingNotes"))
        let round = try JSONDecoder().decode(CargoPersonalCatalog.self, from: JSONEncoder().encode(catalog()))
        XCTAssertEqual(round.viewingNote(for: heat), "Pacino and De Niro.")
    }

    func testDiaryIsNewestFirstAndFlagsRewatchFromTheWholeHistory() {
        let all = CargoViewingDiary.entries(catalog(), calendar: calendar)
        XCTAssertEqual(all.count, 6)
        XCTAssertEqual(all.first?.watchedAt, date("2026-06-20"))
        XCTAssertEqual(all.filter(\.rewatch).count, 2)
        let inYear = CargoViewingDiary.entries(catalog(), year: 2026, calendar: calendar)
        XCTAssertEqual(inYear.count, 5)
        // The 2025 watch of Heat is the first, so the 2026 one is a rewatch although 2025 is out of the list.
        XCTAssertTrue(try XCTUnwrap(inYear.first { $0.title.hasPrefix("Heat") }).rewatch)
        XCTAssertEqual(try XCTUnwrap(inYear.first { $0.title.hasPrefix("Heat") }).note, "Pacino and De Niro.")
        XCTAssertEqual(CargoViewingDiary.diary(catalog(), year: 2026, limit: 2, calendar: calendar).entries.count, 2)
        XCTAssertEqual(CargoViewingDiary.diary(catalog(), year: 2026, limit: 2, calendar: calendar).total, 5)
    }

    func testYearInReviewCountsHoursAndNamesWhatItCannotSay() {
        let catalog = catalog()
        let facts: [UUID: CargoDiaryFacts] = Dictionary(uniqueKeysWithValues: catalog.viewingHistory.compactMap { event in
            switch event.title.title {
            case "Free Solo": return (event.id, CargoDiaryFacts(runtimeMinutes: 100, genreIDs: [99]))
            case "Show": return (event.id, CargoDiaryFacts(runtimeMinutes: 50, genreIDs: [18]))
            default: return nil
            }
        })
        let review = CargoViewingDiary.yearInReview(catalog, year: 2026, facts: facts, calendar: calendar)
        XCTAssertEqual(review.watches, 5)
        XCTAssertEqual(review.titles, 3)
        XCTAssertEqual(review.rewatches, 2)
        XCTAssertEqual(review.movies, 2)
        XCTAssertEqual(review.episodes, 3)
        XCTAssertEqual(review.hoursWatched, 4.2)
        XCTAssertEqual(review.watchesWithRuntime, 4)
        XCTAssertEqual(review.watchesWithoutRuntime, 1)
        XCTAssertEqual(review.documentaryVsOther, CargoDocumentarySplit(documentary: 1, other: 3, unknown: 1))
        XCTAssertEqual(review.byMonth[5].watches, 4)
        XCTAssertEqual(review.byMonth[2].watches, 1)
        XCTAssertEqual(review.topTitles.first, CargoReviewTitle(title: "Show", year: 2020, watches: 3))
        XCTAssertEqual(Set(review.unsupported.map(\.stat)), ["topDirectors", "togetherVsSolo"])
    }

    func testYearInReviewDropsStatsWithNoData() {
        let review = CargoViewingDiary.yearInReview(catalog(), year: 2026, facts: [:], calendar: calendar)
        XCTAssertNil(review.hoursWatched)
        XCTAssertNil(review.documentaryVsOther)
        XCTAssertEqual(Set(review.unsupported.map(\.stat)), ["topDirectors", "togetherVsSolo", "hoursWatched", "documentaryVsOther"])
        XCTAssertEqual(CargoViewingDiary.yearInReview(catalog(), year: 1999, facts: [:], calendar: calendar).summary, "No watches in 1999.")
    }

    func testLetterboxdCSVHasTheImportColumnsAndQuotes() {
        let entries = CargoViewingDiary.entries(catalog(), calendar: calendar)
        let file = CargoViewingDiary.letterboxdCSV(entries, calendar: calendar)
        XCTAssertEqual(file.count, 3)
        XCTAssertEqual(file.skipped, 3)
        XCTAssertEqual(file.csv.split(separator: "\n").map(String.init), [
            "Title,Year,imdbID,tmdbID,WatchedDate,Rewatch,Review",
            "\"Heat, Director's Cut\",1995,tt0113277,949,2025-12-31,false,Pacino and De Niro.",
            "\"Heat, Director's Cut\",1995,tt0113277,949,2026-03-01,true,Pacino and De Niro.",
            "Free Solo,2018,,5,2026-06-10,false,"
        ])
        XCTAssertEqual(CargoViewingDiary.csvField("say \"hi\""), "\"say \"\"hi\"\"\"")
    }

    func testExportNamesFilesAndHonorsYear() throws {
        let csv = try CargoViewingDiary.export(catalog(), format: .letterboxd, year: 2026, calendar: calendar)
        XCTAssertEqual(csv.filename, "cargo-letterboxd-2026.csv")
        XCTAssertEqual(csv.count, 2)
        let json = try CargoViewingDiary.export(catalog(), format: .json, now: date("2026-12-07"), calendar: calendar)
        XCTAssertEqual(json.filename, "cargo-diary.json")
        XCTAssertEqual(json.count, 6)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.content.utf8)) as? [String: Any])
        XCTAssertEqual(object["kind"] as? String, "viewing-diary")
        XCTAssertEqual((object["entries"] as? [Any])?.count, 6)
    }
}
