import Foundation
import XCTest
@testable import CargoRemoteKit

final class CargoDiscoverViewsTests: XCTestCase {
    private func hit(_ id: Int, _ title: String, rating: Double? = 7.5) -> CargoIMDbLiteSearchHit {
        CargoIMDbLiteSearchHit(
            tmdbID: id, imdbID: nil, mediaType: .movie, title: title, year: 2022,
            overview: nil, posterURL: nil, tmdbRating: rating, libraryItemID: nil, isWatchlisted: false
        )
    }

    func testSavedViewSanitizationAndCap() {
        let badQuery = CargoDiscoverQuery(kind: .tv, source: .collection(id: 10, name: "Bad"))
        let invalidView = CargoSavedDiscoverView(id: "v1", name: "Bad", query: badQuery)
        XCTAssertNil(invalidView.sanitized())

        let emptyName = CargoSavedDiscoverView(id: "v2", name: "   ", query: CargoDiscoverQuery())
        XCTAssertNil(emptyName.sanitized())

        let valid = CargoSavedDiscoverView(
            id: "docs",
            name: "  Science Docs  ",
            query: CargoDiscoverQuery(
                kind: .movie,
                source: .trending,
                filters: .init(genreID: 99, minRating: 7, originCountry: "gb", originalLanguage: "EN"),
                page: 4
            ),
            pinnedOnHome: true
        )
        let cleaned = valid.sanitized()
        XCTAssertEqual(cleaned?.name, "Science Docs")
        XCTAssertEqual(cleaned?.query.page, 1)
        XCTAssertEqual(cleaned?.query.filters.originCountry, "GB")
        XCTAssertEqual(cleaned?.query.filters.originalLanguage, "en")
        XCTAssertEqual(cleaned?.pinnedOnHome, true)

        let overflow = (1...35).map { idx in
            CargoSavedDiscoverView(id: "view-\(idx)", name: "View \(idx)", query: CargoDiscoverQuery())
        }
        let capped = CargoSavedDiscoverView.sanitized(overflow + [valid, valid])
        XCTAssertEqual(capped.count, CargoSavedDiscoverView.maxCount)
    }

    func testTVNetworksSanitizedAndWithCustom() {
        let custom = [
            CargoTVNetwork(id: 0, name: "Bad"),
            CargoTVNetwork(id: 14, name: "PBS"), // duplicate of built-in
            CargoTVNetwork(id: 493, name: " BBC Earth "),
            CargoTVNetwork(id: 493, name: "Duplicate"),
            CargoTVNetwork(id: 3186, name: "NHK World")
        ]
        let countries = CargoTVNetworks.withCustom(custom, region: "nl")
        XCTAssertEqual(countries.first?.code, "CUSTOM")
        XCTAssertEqual(countries.first?.networks, [
            CargoTVNetwork(id: 493, name: "BBC Earth"),
            CargoTVNetwork(id: 3186, name: "NHK World")
        ])
        XCTAssertEqual(countries.dropFirst().map(\.code), ["GB", "BR", "US"])

        // When custom only repeats built-in IDs, Custom section stays hidden.
        let duplicatesOnly = CargoTVNetworks.withCustom([CargoTVNetwork(id: 14, name: "PBS")], region: "US")
        XCTAssertEqual(duplicatesOnly.map(\.code), ["US", "GB", "BR"])
    }

    func testDiscoverFiltersKeepLegacyJSONAndRoundTripNewFields() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]

        let legacy = CargoDiscoverQuery(kind: .tv, source: .streamer(providerID: 8, name: "Netflix"), page: 2)
        let legacyJSON = String(decoding: try encoder.encode(legacy), as: UTF8.self)
        XCTAssertEqual(
            legacyJSON,
            #"{"filters":{"hideInLibrary":false,"hideOnWatchlist":false},"kind":"tv","page":2,"searchText":"","source":{"id":8,"name":"Netflix","type":"streamer"}}"#
        )

        let rich = CargoDiscoverQuery(
            kind: .movie,
            source: .myServices,
            filters: .init(
                genreID: 99,
                minRating: 7.5,
                hideInLibrary: true,
                keywordID: 1234,
                originCountry: "de",
                originalLanguage: "DE",
                minRuntime: 45,
                maxRuntime: 95,
                freeOnly: true,
                sortBy: .rating
            )
        )
        let validated = try XCTUnwrap(rich.validated())
        XCTAssertEqual(validated.filters.originCountry, "DE")
        XCTAssertEqual(validated.filters.originalLanguage, "de")

        let data = try encoder.encode(validated)
        XCTAssertEqual(try JSONDecoder().decode(CargoDiscoverQuery.self, from: data), validated)

        // Validation guards
        XCTAssertNil(CargoDiscoverQuery(filters: .init(originCountry: "USA")).validated())
        XCTAssertNil(CargoDiscoverQuery(filters: .init(minRuntime: 120, maxRuntime: 60)).validated())
        XCTAssertNil(CargoDiscoverQuery(kind: .tv, source: .collection(id: 10, name: "C")).validated())
        XCTAssertNotNil(CargoDiscoverQuery(kind: .movie, source: .collection(id: 10, name: "C")).validated())
        XCTAssertNotNil(CargoDiscoverQuery(kind: .tv, source: .forYou).validated())
        XCTAssertNotNil(CargoDiscoverQuery(kind: .movie, source: .free).validated())
    }

    func testPersonalRecommendationsRankDeduplicateAndExclude() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let directorA = CargoPersonalRecommendations.CreditRef(id: 10, name: "Werner Herzog")
        let studioA = CargoPersonalRecommendations.CreditRef(id: 20, name: "A24")

        let seed1 = CargoPersonalRecommendations.SeedTitle(
            tmdbID: 100,
            title: "Grizzly Man",
            mediaType: .movie,
            watchedAt: now.addingTimeInterval(-86_400),
            recommendations: [hit(201, "Encounters at the End of the World", rating: 7.6), hit(202, "Excluded Hit")],
            people: [directorA],
            studios: [studioA]
        )
        let seed2 = CargoPersonalRecommendations.SeedTitle(
            tmdbID: 101,
            title: "Into the Inferno",
            mediaType: .movie,
            watchedAt: now.addingTimeInterval(-2 * 86_400),
            recommendations: [hit(201, "Encounters at the End of the World", rating: 7.6), hit(203, "Cave of Forgotten Dreams", rating: 7.4)],
            people: [directorA],
            studios: []
        )
        let personPool = CargoPersonalRecommendations.CandidatePool(
            ref: directorA,
            items: [hit(204, "Fitzcarraldo", rating: 8.1), hit(100, "Grizzly Man")]
        )
        let studioPool = CargoPersonalRecommendations.CandidatePool(
            ref: studioA,
            items: [hit(205, "Past Lives", rating: 7.8)]
        )

        let topPeople = CargoPersonalRecommendations.topCredits(from: [seed1, seed2], selector: \.people, now: now)
        XCTAssertEqual(topPeople, [directorA])

        let sections = CargoPersonalRecommendations.sections(
            seeds: [seed1, seed2],
            personPool: personPool,
            studioPool: studioPool,
            excludedTMDBIDs: [202]
        )
        XCTAssertEqual(sections.map(\.title), [
            "Because you watched Grizzly Man",
            "Because you watched Into the Inferno",
            "From Werner Herzog",
            "From A24"
        ])
        XCTAssertEqual(sections[0].items.map(\.tmdbID), [201])
        XCTAssertEqual(sections[2].items.map(\.tmdbID), [204])

        let forYou = CargoPersonalRecommendations.forYouHits(
            seeds: [seed1, seed2],
            personPool: personPool,
            studioPool: studioPool,
            excludedTMDBIDs: [202],
            now: now
        )
        // 201 appears in both seeds, so it outranks single-seed items. 100 and 202 are excluded.
        XCTAssertEqual(forYou.first?.tmdbID, 201)
        XCTAssertFalse(forYou.contains { $0.tmdbID == 100 || $0.tmdbID == 202 })
    }
}
