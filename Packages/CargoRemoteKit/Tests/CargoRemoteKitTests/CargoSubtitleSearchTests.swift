import CargoRemoteKit
import XCTest

final class CargoSubtitleSearchTests: XCTestCase {
    func testTargetNeedsOneFile() {
        XCTAssertTrue(CargoSubtitleTarget(playbackSessionID: "abc").isValid)
        XCTAssertTrue(CargoSubtitleTarget(libraryItemID: "movie-1").isValid)
        XCTAssertTrue(CargoSubtitleTarget(libraryItemID: "show-1", season: 1, episode: 2).isValid)
        XCTAssertFalse(CargoSubtitleTarget().isValid)
        XCTAssertFalse(CargoSubtitleTarget(playbackSessionID: "").isValid)
        XCTAssertFalse(CargoSubtitleTarget(libraryItemID: "show-1", season: 1).isValid)
        XCTAssertFalse(CargoSubtitleTarget(libraryItemID: "show-1", season: 1, episode: 0).isValid)
        XCTAssertFalse(CargoSubtitleGetRequest(target: CargoSubtitleTarget(libraryItemID: "m"), fileID: 0).isValid)
    }

    func testSidecarNameKeepsTheFolderAndAddsTheLanguage() {
        XCTAssertEqual(CargoSubtitleSearch.sidecarName(forMediaFile: "Movie (2020).mkv", language: "en"), "Movie (2020).en.srt")
        XCTAssertEqual(CargoSubtitleSearch.sidecarName(forMediaFile: "Show S01E02.mp4", language: "PT-BR"), "Show S01E02.pt-br.srt")
        XCTAssertNil(CargoSubtitleSearch.sidecarName(forMediaFile: "Movie.mkv", language: "../en"))
        XCTAssertNil(CargoSubtitleSearch.sidecarName(forMediaFile: "Movie.mkv", language: "en/x"))
        XCTAssertNil(CargoSubtitleSearch.sidecarName(forMediaFile: "Movie.mkv", language: ""))
        XCTAssertNil(CargoSubtitleSearch.sidecarName(forMediaFile: "Movie.mkv", language: "en-us-x"))
    }

    func testOnlyLibraryFilesCanSearch() {
        XCTAssertTrue(CargoSubtitleSearch.canSearch(libraryItemID: "movie:abc"))
        XCTAssertFalse(CargoSubtitleSearch.canSearch(libraryItemID: ""))
        XCTAssertFalse(CargoSubtitleSearch.canSearch(libraryItemID: CargoYouTubePlayID.id(forVideo: "dQw4w9WgXcQ")))
    }

    func testResultLine() {
        let hash = CargoSubtitleCandidate(fileID: 1, releaseName: "A", language: "en", match: .hash, downloads: 1234, hearingImpaired: true)
        XCTAssertEqual(CargoSubtitleSearch.detailLine(hash), "Exact file match · 1,234 downloads · Hearing impaired")
        let name = CargoSubtitleCandidate(fileID: 2, releaseName: "B", language: "en", match: .name, downloads: 1, hearingImpaired: false)
        XCTAssertEqual(CargoSubtitleSearch.detailLine(name), "Name match · 1 download")
    }

    func testBestIsTheFirstResult() {
        XCTAssertNil(CargoSubtitleSearch.best(in: []))
        let hash = CargoSubtitleCandidate(fileID: 1, releaseName: "A", language: "en", match: .hash, downloads: 3, hearingImpaired: false)
        let name = CargoSubtitleCandidate(fileID: 2, releaseName: "B", language: "en", match: .name, downloads: 9000, hearingImpaired: false)
        XCTAssertEqual(CargoSubtitleSearch.best(in: [hash, name]), hash)
        XCTAssertFalse(CargoSubtitleBestRequest(target: CargoSubtitleTarget()).isValid)
        XCTAssertTrue(CargoSubtitleBestRequest(target: CargoSubtitleTarget(playbackSessionID: "abc")).isValid)
    }

    func testTriedResultsGoLastAndSaySo() throws {
        let hash = CargoSubtitleCandidate(fileID: 1, releaseName: "A", language: "en", match: .hash, downloads: 3, hearingImpaired: false)
        let name = CargoSubtitleCandidate(fileID: 2, releaseName: "B", language: "en", match: .name, downloads: 9, hearingImpaired: false)
        let results = CargoSubtitleSearch.triedLast([hash, name]) { $0.fileID == 1 }
        XCTAssertEqual(results.map(\.fileID), [2, 1])
        XCTAssertEqual(results.map(\.tried), [nil, true])
        XCTAssertEqual(CargoSubtitleSearch.resultLabel(results[1]), "Tried: A")
        XCTAssertEqual(CargoSubtitleSearch.detailLine(results[1]), "Tried · Exact file match · 3 downloads")
        // A resident without the field still decodes.
        let old = try JSONEncoder().encode(name)
        XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("tried"))
        XCTAssertNil(try JSONDecoder().decode(CargoSubtitleCandidate.self, from: old).tried)
    }

    func testResultSheetWords() {
        let hash = CargoSubtitleCandidate(fileID: 1, releaseName: "A", language: "en", match: .hash, downloads: 3, hearingImpaired: false)
        let name = CargoSubtitleCandidate(fileID: 2, releaseName: "B", language: "en", match: .name, downloads: 9, hearingImpaired: false)
        XCTAssertEqual(CargoSubtitleSearch.resultLabel(hash), "Exact match: A")
        XCTAssertEqual(CargoSubtitleSearch.resultLabel(name), "B")
        let sdh = CargoSubtitleCandidate(fileID: 3, releaseName: "B", language: "en", match: .name, downloads: 1, hearingImpaired: true)
        XCTAssertEqual(CargoSubtitleSearch.resultLabel(sdh), "SDH: B")
        XCTAssertEqual(CargoSubtitleSearch.downloadDialogTitle(languageName: "English"), "Download English Subtitles")
        XCTAssertEqual(CargoSubtitleSearch.downloadDialogTitle(languageName: nil), "Download Subtitles")
    }

    func testWordsHaveNoEmDash() {
        let words = [
            CargoSubtitleSearch.noBestResult,
            CargoSubtitleSearch.menuTitle, CargoSubtitleSearch.downloadItem, CargoSubtitleSearch.otherLanguage, CargoSubtitleSearch.sheetTitle,
            CargoSubtitleSearch.searching, CargoSubtitleSearch.saving, CargoSubtitleSearch.adding,
            CargoSubtitleSearch.addedBanner(languageName: "English"), CargoSubtitleSearch.addedBanner(languageName: nil),
            CargoEmptyState.make(.subtitleResults).title,
        ]
        for word in words {
            XCTAssertFalse(word.isEmpty)
            XCTAssertFalse(word.contains("\u{2014}"), word)
        }
        XCTAssertEqual(CargoSubtitleSearch.addedBanner(languageName: "English"), "English subtitles added")
        XCTAssertEqual(CargoEmptyState.make(.subtitleResults, CargoEmptyContext(failure: "No account.")).detail, "No account.")
    }
}
