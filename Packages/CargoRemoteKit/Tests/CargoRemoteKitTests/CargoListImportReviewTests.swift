import XCTest
@testable import CargoRemoteKit

final class CargoListImportReviewTests: XCTestCase {
    private func match(_ id: Int, confidence: Double, onWatchlist: Bool = false) -> CargoListImportMatch {
        let hit = CargoIMDbLiteSearchHit(
            tmdbID: id, imdbID: nil, mediaType: .movie, title: "Title \(id)", year: 2024, overview: nil, posterURL: nil,
            tmdbRating: nil, libraryItemID: nil, isWatchlisted: false
        )
        return CargoListImportMatch(
            extractedTitle: "Title \(id)", extractedYear: nil, blurb: nil, hit: hit, confidence: confidence,
            inLibrary: false, onWatchlist: onWatchlist, isWatched: false
        )
    }

    private func review(
        _ method: CargoListImportReview.Method, _ matches: [CargoListImportMatch], notice: String? = nil,
        truncated: Bool = false, incomplete: Bool? = nil
    ) -> CargoListImportReview {
        CargoListImportReview(
            sourceURL: "https://example.com/list", sourceName: "Example", pageTitle: nil, method: method,
            matches: matches, unmatched: [], truncated: truncated, notice: notice, incomplete: incomplete
        )
    }

    func testModelGuessesNeedTitleAndYearToBeTicked() {
        let matches = [match(1, confidence: 1), match(2, confidence: 0.9), match(3, confidence: 0.85), match(4, confidence: 0.6)]
        XCTAssertEqual(review(.model, matches).defaultSelection, ["tmdb:movie:1", "tmdb:movie:2"])
    }

    func testStructuredTitlesWithAnExactNameAreTicked() {
        let matches = [match(1, confidence: 0.85), match(2, confidence: 0.6), match(3, confidence: 1, onWatchlist: true)]
        XCTAssertEqual(review(.structured, matches).defaultSelection, ["tmdb:movie:1"])
    }

    func testANoticeTicksNothing() {
        let matches = [match(1, confidence: 1)]
        XCTAssertEqual(review(.structured, matches, notice: "The site showed Cargo a sign-in page.").defaultSelection, [])
    }

    func testPartialTextTellsWhyTheListIsPartial() {
        XCTAssertNil(review(.model, []).partialText)
        XCTAssertFalse(review(.model, []).isPartial)
        XCTAssertEqual(review(.model, [], truncated: true).partialText, "Partial list: the page is longer than Cargo reads.")
        XCTAssertEqual(review(.model, [], incomplete: true).partialText, "Partial list: Cargo could not read part of the page.")
        XCTAssertTrue(review(.model, [], incomplete: true).isPartial)
    }

    func testOldReviewJSONDecodesWithoutNotice() throws {
        let json = #"{"sourceURL":"https://example.com/","sourceName":"Example","method":"model","matches":[],"unmatched":[],"truncated":false}"#
        let decoded = try JSONDecoder().decode(CargoListImportReview.self, from: Data(json.utf8))
        XCTAssertNil(decoded.notice)
        XCTAssertNil(decoded.incomplete)
    }

    func testExtractRequestWithoutPageEncodesOnlyTheURL() throws {
        let data = try JSONEncoder().encode(CargoListImportExtractRequest(url: "https://example.com/"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["url"])
        let old = try JSONDecoder().decode(CargoListImportExtractRequest.self, from: Data(#"{"url":"https://example.com/"}"#.utf8))
        XCTAssertNil(old.pageHTML)
        XCTAssertNil(old.progressID)
    }

    func testPageCaptureIsCutToTheByteLimit() {
        let long = String(repeating: "é", count: CargoListImportExtractRequest.maxPageHTMLBytes)
        let trimmed = CargoListImportExtractRequest.trimmedPage(long)
        XCTAssertLessThanOrEqual(trimmed.utf8.count, CargoListImportExtractRequest.maxPageHTMLBytes + 3)
        XCTAssertEqual(CargoListImportExtractRequest.trimmedPage("<p>Anora</p>"), "<p>Anora</p>")
    }

    func testProgressTextAndFraction() {
        XCTAssertEqual(CargoListImportProgress(stage: .loading).text, "Loading the page.")
        XCTAssertNil(CargoListImportProgress(stage: .loading).fraction)
        let reading = CargoListImportProgress(stage: .reading, completed: 2, total: 8)
        XCTAssertEqual(reading.text, "Finding titles: part 3 of 8.")
        XCTAssertEqual(reading.fraction ?? 0, 0.25, accuracy: 0.001)
        XCTAssertEqual(CargoListImportProgress(stage: .matching, completed: 12, total: 40).text, "Matching titles: 12 of 40.")
        XCTAssertEqual(CargoListImportProgress(stage: .matching, completed: 50, total: 40).completed, 40)
    }

    func testProgressIDMustBePlain() {
        XCTAssertTrue(CargoListImportProgressRequest(id: UUID().uuidString).isValid)
        XCTAssertFalse(CargoListImportProgressRequest(id: "").isValid)
        XCTAssertFalse(CargoListImportProgressRequest(id: "a|b").isValid)
        XCTAssertFalse(CargoListImportProgressRequest(id: String(repeating: "a", count: 65)).isValid)
    }
}
