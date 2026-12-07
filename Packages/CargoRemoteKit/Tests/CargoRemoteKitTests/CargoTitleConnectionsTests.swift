import Foundation
import XCTest
@testable import CargoRemoteKit

/// The IMDb connections parser and the connections model. The fixtures are hand-built in the
/// `__NEXT_DATA__` shapes the parser documents: the page data (`contentData.categories`) and the
/// GraphQL edges.
final class CargoTitleConnectionsTests: XCTestCase {
    private func fixture(_ name: String) throws -> String {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    func testPageDataGivesGroupsInIMDbOrderWithTitleIDs() throws {
        let groups = CargoIMDbConnectionsParser.groups(nextData: try fixture("IMDbConnectionsNextData"), excluding: "tt0080684")
        XCTAssertEqual(groups.map(\.id), ["follows", "followed_by", "referenced_in", "fan_edit_of"])
        XCTAssertEqual(groups.map(\.name), ["Follows", "Followed by", "Referenced in", "Fan edit of"])
        XCTAssertEqual(groups[0].items, [CargoConnectionItem(imdbID: "tt0076759", title: "Star Wars", year: 1977)])
        // A link in the text names the title, a repeated title counts once, and an item with no title ID is dropped.
        XCTAssertEqual(groups[1].items, [CargoConnectionItem(imdbID: "tt0086190", title: "Return of the Jedi", year: 1983)])
        XCTAssertEqual(
            groups[2].items,
            [CargoConnectionItem(imdbID: "tt0100001", title: "Spaceballs", year: 1987, note: "Mel Brooks & co. quote it.")]
        )
        XCTAssertEqual(groups[3].items.first?.line, "A Fan Edit (2010)")
        // A title ID outside a category is not a connection.
        XCTAssertFalse(groups.flatMap(\.items).contains { $0.imdbID == "tt0999999" || $0.imdbID == "tt0080684" })
    }

    func testGraphQLShapeMapsCategoryIDsAndYears() throws {
        let groups = CargoIMDbConnectionsParser.groups(nextData: try fixture("IMDbConnectionsGraphQL"))
        XCTAssertEqual(groups.map(\.id), ["followed_by", "spoofs"])
        XCTAssertEqual(groups[0].items, [CargoConnectionItem(imdbID: "tt0086190", title: "Return of the Jedi", year: 1983)])
        XCTAssertEqual(groups[1].items.first?.imdbID, "tt0100001")
        XCTAssertEqual(groups[1].items.first?.note, "Parody of the trilogy.")
    }

    func testCategoryNamesMapToOneCategory() throws {
        for raw in ["Followed by", "followed_by", "followedBy", "followed-by", "  FOLLOWED BY "] {
            XCTAssertEqual(CargoConnectionCategory(raw: raw)?.id, "followed_by", raw)
        }
        let spin = try XCTUnwrap(CargoConnectionCategory(raw: "Spin-off from"))
        XCTAssertEqual(spin.id, "spin_off_from")
        XCTAssertEqual(spin.name, "Spin-off from")
        XCTAssertTrue(spin.isKnown)
        let other = try XCTUnwrap(CargoConnectionCategory(raw: "something_new"))
        XCTAssertFalse(other.isKnown)
        XCTAssertEqual(other.name, "Something new")
        XCTAssertGreaterThan(other.order, spin.order)
        XCTAssertNil(CargoConnectionCategory(raw: "  "))
    }

    func testRenderedLinksAreTheFallback() {
        let result = CargoIMDbConnectionsParser.parse(nextData: "{\"props\":{}}", links: [
            CargoConnectionPageLink(href: "/title/tt0086190/?ref_=tt_cn", text: " Return of the Jedi ", section: "Followed by", context: "Return of the Jedi (1983)"),
            CargoConnectionPageLink(href: "/title/tt0086190/", text: "Return of the Jedi", section: "Followed by"),
            CargoConnectionPageLink(href: "/title/tt0080684/", text: "Itself", section: "Follows"),
            CargoConnectionPageLink(href: "/title/tt0000001/", text: "Cast film", section: "Top cast"),
            CargoConnectionPageLink(href: "/name/nm0000001/", text: "A person", section: "Follows"),
            CargoConnectionPageLink(href: "/title/tt0000002/", text: "No heading", section: nil)
        ], imdbID: "tt0080684")
        XCTAssertNil(result.reason)
        XCTAssertEqual(result.groups, [CargoConnectionGroup(id: "followed_by", name: "Followed by", items: [
            CargoConnectionItem(imdbID: "tt0086190", title: "Return of the Jedi", year: 1983)
        ])])
    }

    func testMoreLinksThanDataKeepTheDataNotes() throws {
        let data = #"{"props":{"pageProps":{"contentData":{"categories":[{"id":"follows","name":"Follows","section":{"items":[{"id":"cn1","text":"x","title":{"id":"tt0000010","titleText":{"text":"Ten"}},"displayableArticle":{"body":{"plainText":"note"}}}]}}]}}}}"#
        let links = [
            CargoConnectionPageLink(href: "/title/tt0000010/", text: "Ten", section: "Follows"),
            CargoConnectionPageLink(href: "/title/tt0000011/", text: "Eleven", section: "Follows"),
            CargoConnectionPageLink(href: "/title/tt0000012/", text: "Twelve", section: "Follows")
        ]
        let dataOnly = CargoIMDbConnectionsParser.groups(nextData: data)
        let result = CargoIMDbConnectionsParser.parse(nextData: data, links: links)
        XCTAssertEqual(result.groups.first?.items.map(\.imdbID), ["tt0000010", "tt0000011", "tt0000012"])
        XCTAssertEqual(result.groups.first?.items.first, dataOnly.first?.items.first)
    }

    func testMalformedAndEmptyPagesGiveNoGroupsAndAReason() {
        XCTAssertTrue(CargoIMDbConnectionsParser.groups(nextData: "").isEmpty)
        XCTAssertTrue(CargoIMDbConnectionsParser.groups(nextData: "{not json").isEmpty)
        XCTAssertTrue(CargoIMDbConnectionsParser.groups(nextData: "[1, \"tt1\", null]").isEmpty)
        XCTAssertTrue(CargoIMDbConnectionsParser.groups(nextData: "{\"id\":\"tt0000001\"}").isEmpty)
        XCTAssertEqual(
            CargoIMDbConnectionsParser.parse(nextData: nil, links: []).reason,
            "The IMDb page had no page data and no connection links."
        )
        XCTAssertEqual(
            CargoIMDbConnectionsParser.parse(nextData: "{broken", links: []).reason,
            "The IMDb page data is not valid JSON, and the page had no connection links."
        )
        let empty = CargoIMDbConnectionsParser.parse(nextData: "{\"props\":{\"pageProps\":{\"contentData\":{\"categories\":[]}}}}", links: [])
        XCTAssertTrue(empty.groups.isEmpty)
        XCTAssertEqual(empty.reason, "The IMDb page lists no connections, or its shape changed.")
    }

    func testLinkedTitleKeysAreValidIMDbIDs() {
        XCTAssertEqual(CargoIMDbConnectionsParser.titleID(inLink: "/title/tt0076759/?ref_=x"), "tt0076759")
        XCTAssertNil(CargoIMDbConnectionsParser.titleID(inLink: "/name/nm0000001/"))
        XCTAssertEqual(CargoTitleConnectionsRequest(imdbID: " TT0076759 ").validIMDbID, "tt0076759")
        XCTAssertNil(CargoTitleConnectionsRequest(imdbID: "tmdb:movie:603").validIMDbID)
    }

    func testPreviewShowsAFewItemsPerGroupAndShowAllShowsEveryItem() {
        let items = (1...5).map { CargoConnectionItem(imdbID: "tt000000\($0)", title: "Title \($0)") }
        let connections = CargoTitleConnections(
            imdbID: "tt0080684",
            groups: [
                CargoConnectionGroup(id: "follows", name: "Follows", items: items),
                CargoConnectionGroup(id: "spoofs", name: "Spoofs", items: Array(items.prefix(1)))
            ],
            fetchedAt: Date(), sourceURL: CargoTitleConnections.sourceURL(imdbID: "tt0080684")
        )
        XCTAssertEqual(connections.itemCount, 6)
        XCTAssertTrue(connections.hasMore)
        XCTAssertEqual(connections.showAllTitle, "Show All 6")
        XCTAssertEqual(connections.shownGroups(showAll: false).map(\.items.count), [3, 1])
        XCTAssertEqual(connections.shownGroups(showAll: true).map(\.items.count), [5, 1])
        let failed = CargoTitleConnections(
            imdbID: "tt0080684", groups: [], fetchedAt: Date(), sourceURL: "", reason: "IMDb did not load."
        )
        XCTAssertTrue(failed.isEmpty)
        XCTAssertFalse(failed.hasMore)
    }

    func testDiscoverHitFromAConnectedTitle() throws {
        let title = CargoIMDbLiteTitle(
            tmdbID: 1892, imdbID: "tt0086190", mediaType: "movie", title: "Return of the Jedi", year: 1983, overview: nil,
            posterURL: nil, runtimeMinutes: nil, seasons: nil, tmdbRating: 7.9, imdbRating: nil, cast: [], directorOrCreator: [],
            triviaURL: nil, connectionsURL: nil
        )
        let hit = try XCTUnwrap(title.searchHit)
        XCTAssertEqual(hit.imdbID, "tt0086190")
        XCTAssertEqual(hit.tmdbID, 1892)
        XCTAssertEqual(hit.mediaType, .movie)
    }
}
