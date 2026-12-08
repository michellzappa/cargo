import Foundation
import XCTest
@testable import CargoRemoteKit

/// The IMDb trivia parser. The fixtures are hand-built in the `__NEXT_DATA__` shapes the parser
/// documents: the page data (`contentData.categories`, each with `section` and `spoilerSection`) and the
/// GraphQL edges. `IMDbTriviaPageText` is what the read script returns for the rendered page after the
/// see-more and Spoilers clicks.
final class CargoTitleTriviaTests: XCTestCase {
    private func fixture(_ name: String) throws -> String {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    func testPageDataGivesItemsWithCategoriesSpoilersAndVotes() throws {
        let items = CargoIMDbTriviaParser.items(nextData: try fixture("IMDbTriviaNextData"))
        XCTAssertEqual(items.map(\.id), ["tr0000001", "tr0000002", "tr0000004", "tr0000003"])
        XCTAssertEqual(items[0].text, "Stephen King sold the rights for $1. He never cashed the check.")
        XCTAssertNil(items[0].category)
        XCTAssertEqual(items[0].interested, 312)
        XCTAssertEqual(items[0].votes, 340)
        XCTAssertEqual(items[0].interestLine, "312 of 340 found this interesting")
        XCTAssertEqual(items[1].text, "Shot at the Ohio State Reformatory & nearby \"Mansfield\" \u{2014} in 1993.")
        XCTAssertEqual(items[3].category, "Director trademark")
        XCTAssertNil(items[3].votes)
        XCTAssertFalse(items[3].isSpoiler)
        // An item under `spoilerSection` is a spoiler, with no category. Votes come from up and down.
        XCTAssertTrue(items[2].isSpoiler)
        XCTAssertNil(items[2].category)
        XCTAssertEqual(items[2].interested, 99)
        XCTAssertEqual(items[2].votes, 100)
        XCTAssertFalse(items[0].isSpoiler)
        XCTAssertFalse(items[1].isSpoiler)
    }

    func testGraphQLShapeGivesItems() throws {
        let items = CargoIMDbTriviaParser.items(nextData: try fixture("IMDbTriviaGraphQL"))
        XCTAssertEqual(items.map(\.id), ["tr0000010", "tr0000011"])
        XCTAssertEqual(items[0].text, "A GraphQL fact.")
        XCTAssertEqual(items[0].category, "Cameo")
        XCTAssertEqual(items[0].interested, 5)
        XCTAssertEqual(items[0].votes, 8)
        XCTAssertTrue(items[1].isSpoiler)
        XCTAssertEqual(items[1].text, "A spoiler fact.")
    }

    func testMalformedAndEmptyDataGiveNoItemsAndAReason() {
        XCTAssertTrue(CargoIMDbTriviaParser.items(nextData: "").isEmpty)
        XCTAssertTrue(CargoIMDbTriviaParser.items(nextData: "{not json").isEmpty)
        XCTAssertTrue(CargoIMDbTriviaParser.items(nextData: "{\"props\":{\"pageProps\":{}}}").isEmpty)
        XCTAssertTrue(CargoIMDbTriviaParser.items(nextData: "[1, \"tr1\", null]").isEmpty)
        XCTAssertTrue(CargoIMDbTriviaParser.items(nextData: "{\"id\":\"tr123\"}").isEmpty)

        let missing = CargoIMDbTriviaParser.parse(nextData: nil, pageText: [])
        XCTAssertTrue(missing.items.isEmpty)
        XCTAssertEqual(missing.reason, "The IMDb page had no page data and no trivia text.")
        let broken = CargoIMDbTriviaParser.parse(nextData: "{broken", pageText: [])
        XCTAssertEqual(broken.reason, "The IMDb page data is not valid JSON, and the page had no trivia text.")
        let empty = CargoIMDbTriviaParser.parse(nextData: "{}", pageText: [])
        XCTAssertEqual(empty.reason, "The IMDb page lists no trivia, or its shape changed.")
    }

    func testPageTextIsTheFallback() {
        let result = CargoIMDbTriviaParser.parse(nextData: "{\"props\":{}}", pageText: [
            CargoTriviaPageText(text: "  First  fact. ", section: "Uncategorized", spoiler: false),
            CargoTriviaPageText(text: "First fact.", section: "Uncategorized", spoiler: false),
            CargoTriviaPageText(text: "", section: nil),
            CargoTriviaPageText(text: "The twist.", section: "Spoilers", spoiler: false),
            CargoTriviaPageText(text: "A cameo.", section: "Cameo", spoiler: false)
        ])
        XCTAssertNil(result.reason)
        XCTAssertEqual(result.items.map(\.text), ["First fact.", "The twist.", "A cameo."])
        XCTAssertEqual(result.items.map(\.id), ["text-1", "text-2", "text-3"])
        XCTAssertNil(result.items[0].category)
        XCTAssertTrue(result.items[1].isSpoiler)
        XCTAssertEqual(result.items[2].category, "Cameo")
    }

    func testPageDataWinsOverPageText() throws {
        let result = CargoIMDbTriviaParser.parse(
            nextData: try fixture("IMDbTriviaGraphQL"), pageText: [CargoTriviaPageText(text: "Other text.")]
        )
        XCTAssertEqual(result.items.count, 2)
    }

    func testPageTextWithMoreItemsMergesWithPageData() throws {
        // The data holds the first items. The text holds all of them, after the see-more clicks.
        let data = try fixture("IMDbTriviaNextData")
        let first = CargoIMDbTriviaParser.items(nextData: data)
        let text = first.map { CargoTriviaPageText(text: $0.text, section: "Uncategorized", spoiler: false) }
            + [CargoTriviaPageText(text: "A late item.", section: "Cameo", id: "tr0000099", spoiler: false),
               CargoTriviaPageText(text: "A late spoiler.", section: "Uncategorized", spoiler: true)]
        let result = CargoIMDbTriviaParser.parse(nextData: data, pageText: text)
        XCTAssertEqual(result.items.count, first.count + 2)
        // The data's spoiler flag wins over a text that says otherwise.
        XCTAssertEqual(Array(result.items.prefix(first.count)), first)
        XCTAssertEqual(result.items[first.count].id, "tr0000099")
        XCTAssertEqual(result.items[first.count].category, "Cameo")
        XCTAssertEqual(result.items[first.count + 1].isSpoiler, true)
        XCTAssertNil(result.items[first.count + 1].category)
    }

    func testRenderedPageGivesEveryItemItsCategorySpoilerFlagAndVotes() throws {
        let text = try JSONDecoder().decode(
            [CargoTriviaPageText].self, from: Data(try fixture("IMDbTriviaPageText").utf8)
        )
        let result = CargoIMDbTriviaParser.parse(nextData: try fixture("IMDbTriviaNextData"), pageText: text)
        XCTAssertNil(result.reason)
        let items = result.items
        XCTAssertEqual(items.map(\.id), [
            "tr0000001", "tr0000002", "tr0000005", "tr0000006", "tr0000004", "tr0000007",
            "tr0000003", "tr0000008", "tr0000009", "text-10"
        ])
        // Data items keep the data's votes.
        XCTAssertEqual(items[0].votes, 340)
        XCTAssertEqual(items[0].text, "Stephen King sold the rights for $1. He never cashed the check.")
        // Loaded items: uncategorized, not spoilers, votes from the exact counts.
        XCTAssertNil(items[2].category)
        XCTAssertFalse(items[2].isSpoiler)
        XCTAssertEqual(items[2].interested, 41)
        XCTAssertEqual(items[2].votes, 44)
        // A rounded count gives no votes.
        XCTAssertNil(items[3].votes)
        XCTAssertNil(items[3].interested)
        // The spoilers of a category, from the data and from the loaded page.
        XCTAssertTrue(items[4].isSpoiler)
        XCTAssertEqual(items[4].votes, 100)
        XCTAssertTrue(items[5].isSpoiler)
        XCTAssertNil(items[5].category)
        XCTAssertEqual(items[5].votes, 662)
        // Categories from the section title, and from the category ID when there is no title.
        XCTAssertEqual(items[6].category, "Director trademark")
        XCTAssertEqual(items[7].category, "Director Trademark")
        XCTAssertFalse(items[7].isSpoiler)
        XCTAssertEqual(items[8].category, "Cameo")
        // An item the page does not place is a spoiler (fail closed).
        XCTAssertTrue(items[9].isSpoiler)
        XCTAssertEqual(items.filter(\.isSpoiler).count, 3)
    }

    func testPageTextWithoutASpoilerFlagIsASpoiler() {
        let items = CargoIMDbTriviaParser.items(pageText: [
            CargoTriviaPageText(text: "Unknown.", section: "Cameo"),
            CargoTriviaPageText(text: "Known.", section: "Cameo", spoiler: false)
        ])
        XCTAssertEqual(items.map(\.isSpoiler), [true, false])
        XCTAssertNil(items[0].category)
        XCTAssertEqual(items[1].category, "Cameo")
    }

    func testMergeKeepsASpoilerFromEitherSide() {
        let data = [CargoTriviaItem(id: "tr0000001", text: "One.", isSpoiler: false, category: "Cameo", interested: 3, votes: 4)]
        let text = [CargoTriviaItem(id: "tr0000001", text: "One.", isSpoiler: true, category: "Cameo")]
        let merged = CargoIMDbTriviaParser.merged(text: text, data: data)
        XCTAssertTrue(merged[0].isSpoiler)
        XCTAssertNil(merged[0].category)
        XCTAssertEqual(merged[0].votes, 4)
    }

    func testExactCountReadsOnlyPlainNumbers() {
        XCTAssertEqual(CargoIMDbTriviaParser.exactCount(" 312 "), 312)
        XCTAssertEqual(CargoIMDbTriviaParser.exactCount("0"), 0)
        XCTAssertNil(CargoIMDbTriviaParser.exactCount("4.4K"))
        XCTAssertNil(CargoIMDbTriviaParser.exactCount("1M"))
        XCTAssertNil(CargoIMDbTriviaParser.exactCount(""))
        XCTAssertNil(CargoIMDbTriviaParser.exactCount("-3"))
    }

    func testMergeMatchesByIDThenByText() {
        let data = [CargoTriviaItem(id: "tr0000001", text: "One.", isSpoiler: false, category: "Cameo", interested: 3, votes: 4)]
        let text = [
            CargoTriviaItem(id: "tr0000001", text: "One changed.", category: nil),
            CargoTriviaItem(id: "text-2", text: "Two."),
            CargoTriviaItem(id: "text-3", text: "One.")
        ]
        let merged = CargoIMDbTriviaParser.merged(text: text, data: data)
        XCTAssertEqual(merged.map(\.id), ["tr0000001", "text-2"])
        XCTAssertEqual(merged[0].votes, 4)
    }

    func testPlainTextFromHTML() {
        XCTAssertEqual(CargoIMDbTriviaParser.plainText(fromHTML: "a<br>b<i>c</i> &lt;d&gt; &#x41;&nbsp;e"), "a bc <d> A e")
        XCTAssertEqual(CargoIMDbTriviaParser.plainText(fromHTML: "5 < 6 & 7 &unknown; x"), "5 < 6 & 7 &unknown; x")
    }

    func testSectionsGroupByCategoryAndPutSpoilersLast() {
        let items = [
            CargoTriviaItem(id: "tr1", text: "Twist", isSpoiler: true),
            CargoTriviaItem(id: "tr2", text: "Cameo 1", category: "Cameo"),
            CargoTriviaItem(id: "tr3", text: "Plain"),
            CargoTriviaItem(id: "tr4", text: "Cameo 2", category: "Cameo"),
            CargoTriviaItem(id: "tr5", text: "Trademark", category: "Director trademark"),
            CargoTriviaItem(id: "tr6", text: "Named trivia", category: "Trivia")
        ]
        let trivia = CargoTitleTrivia(imdbID: "tt1", items: items, fetchedAt: Date(), sourceURL: CargoTitleTrivia.sourceURL(imdbID: "tt1"))
        let sections = trivia.sections
        XCTAssertEqual(sections.map(\.name), ["Cameo", "Trivia", "Director trademark", "Spoilers"])
        XCTAssertEqual(sections.map { $0.items.map(\.id) }, [["tr2", "tr4"], ["tr3", "tr6"], ["tr5"], ["tr1"]])
        XCTAssertEqual(sections.map(\.isSpoilers), [false, false, false, true])
        XCTAssertEqual(Set(sections.map(\.id)).count, sections.count)
        XCTAssertEqual(sections.reduce(0) { $0 + $1.items.count }, items.count)
        let empty = CargoTitleTrivia(imdbID: "tt1", items: [], fetchedAt: Date(), sourceURL: "", reason: "IMDb did not load.")
        XCTAssertTrue(empty.sections.isEmpty)
        XCTAssertEqual(CargoTitleTrivia.sourceURL(imdbID: "tt1"), "https://www.imdb.com/title/tt1/trivia/")
    }

    func testRequestValidatesTheIMDbID() {
        XCTAssertEqual(CargoTitleTriviaRequest(imdbID: " TT0111161 ").validIMDbID, "tt0111161")
        XCTAssertNil(CargoTitleTriviaRequest(imdbID: "tmdb:movie:603").validIMDbID)
        XCTAssertNil(CargoTitleTriviaRequest(imdbID: "tt12ab").validIMDbID)
        XCTAssertNil(CargoTitleTriviaRequest(imdbID: "../etc").validIMDbID)
    }
}
