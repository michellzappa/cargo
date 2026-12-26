import XCTest
@testable import CargoRemoteKit

final class CargoTitleRatingsTests: XCTestCase {
    func testOrderAndValues() {
        let ratings = CargoTitleRatings.ratings(imdb: 6.7, rottenTomatoes: 92, metacritic: 71, tmdb: 6.64, tmdbVotes: 322)
        XCTAssertEqual(ratings.map(\.source), [.imdb, .rottenTomatoes, .metacritic, .tmdb])
        XCTAssertEqual(ratings.map(\.value), ["6.7", "92%", "71", "6.6"])
        XCTAssertEqual(ratings[2].normalized, 0.71, accuracy: 0.0001)
        XCTAssertEqual(ratings[3].votesText, "322 votes")
    }

    func testMissingAndOutOfRangeScoresHaveNoChip() {
        XCTAssertTrue(CargoTitleRatings.ratings(imdb: 0, rottenTomatoes: nil, metacritic: 101, tmdb: nil, tmdbVotes: 9).isEmpty)
        XCTAssertEqual(CargoTitleRatings.ratings(imdb: nil, rottenTomatoes: 0, metacritic: nil, tmdb: 11, tmdbVotes: nil).map(\.source), [.rottenTomatoes])
    }

    func testTenPointBands() {
        func band(_ score: Double) -> CargoRatingBand? {
            CargoTitleRatings.ratings(imdb: score, rottenTomatoes: nil, metacritic: nil, tmdb: nil, tmdbVotes: nil).first?.band
        }
        XCTAssertEqual(band(7.0), .good)
        XCTAssertEqual(band(6.96), .good)
        XCTAssertEqual(band(6.9), .mixed)
        XCTAssertEqual(band(5.5), .mixed)
        XCTAssertEqual(band(5.4), .poor)
    }

    func testMetacriticBands() {
        func band(_ score: Int) -> CargoRatingBand? {
            CargoTitleRatings.ratings(imdb: nil, rottenTomatoes: nil, metacritic: score, tmdb: nil, tmdbVotes: nil).first?.band
        }
        XCTAssertEqual(band(61), .good)
        XCTAssertEqual(band(60), .mixed)
        XCTAssertEqual(band(40), .mixed)
        XCTAssertEqual(band(39), .poor)
    }

    func testTomatometerIsFreshOrRotten() {
        func rating(_ score: Int) -> CargoRating? {
            CargoTitleRatings.ratings(imdb: nil, rottenTomatoes: score, metacritic: nil, tmdb: nil, tmdbVotes: nil).first
        }
        XCTAssertEqual(rating(60)?.band, .good)
        XCTAssertEqual(rating(60)?.bandLabel, "Fresh")
        XCTAssertEqual(rating(59)?.band, .poor)
        XCTAssertEqual(rating(59)?.bandLabel, "Rotten")
    }

    func testFewVotesIsLowConfidence() {
        let few = CargoTitleRatings.ratings(imdb: nil, rottenTomatoes: nil, metacritic: nil, tmdb: 8, tmdbVotes: 12)
        XCTAssertEqual(few.first?.isLowConfidence, true)
        let many = CargoTitleRatings.ratings(imdb: nil, rottenTomatoes: nil, metacritic: nil, tmdb: 8, tmdbVotes: 50)
        XCTAssertEqual(many.first?.isLowConfidence, false)
        let unknown = CargoTitleRatings.ratings(imdb: 8, rottenTomatoes: nil, metacritic: nil, tmdb: nil, tmdbVotes: nil)
        XCTAssertEqual(unknown.first?.isLowConfidence, false)
    }

    func testBestSkipsLowConfidence() {
        let ratings = CargoTitleRatings.ratings(imdb: nil, rottenTomatoes: nil, metacritic: 70, tmdb: 9, tmdbVotes: 3)
        XCTAssertEqual(CargoTitleRatings.best(ratings)?.source, .metacritic)
        let onlyFew = CargoTitleRatings.ratings(imdb: nil, rottenTomatoes: nil, metacritic: nil, tmdb: 9, tmdbVotes: 3)
        XCTAssertEqual(CargoTitleRatings.best(onlyFew)?.source, .tmdb)
    }

    func testCounts() {
        XCTAssertEqual(CargoTitleRatings.compactCount(850), "850")
        XCTAssertEqual(CargoTitleRatings.compactCount(14_200), "14.2K")
        XCTAssertEqual(CargoTitleRatings.compactCount(41_000), "41K")
        XCTAssertEqual(CargoTitleRatings.compactCount(999_960), "1M")
        XCTAssertEqual(CargoTitleRatings.compactCount(1_300_000), "1.3M")
        XCTAssertEqual(CargoTitleRatings.spokenCount(41_000), "41 thousand")
        XCTAssertEqual(CargoTitleRatings.spokenCount(1_300_000), "1.3 million")
    }

    func testAccessibilityLabels() {
        let ratings = CargoTitleRatings.ratings(
            imdb: 6.7, imdbVotes: 41_000, rottenTomatoes: 92, metacritic: 71, tmdb: 6.6, tmdbVotes: 1
        )
        XCTAssertEqual(ratings.map(\.accessibilityLabel), [
            "IMDb 6.7 out of 10, 41 thousand votes",
            "Rotten Tomatoes 92 percent",
            "Metacritic 71 out of 100",
            "TMDB 6.6 out of 10, 1 vote"
        ])
        XCTAssertEqual(ratings[1].helpText, "Rotten Tomatoes 92% · Fresh")
        XCTAssertEqual(ratings[0].helpText, "IMDb 6.7 out of 10 · Mixed · 41K votes")
    }
}

final class CargoProviderChipsTests: XCTestCase {
    private func offer(_ id: Int, _ name: String, _ kind: CargoOfferKind = .stream) -> CargoTitleOffer {
        CargoTitleOffer(providerID: id, name: name, logoURL: "https://image.tmdb.org/t/p/w92/\(id).jpg", kind: kind)
    }

    private let link = "https://www.themoviedb.org/movie/603-the-matrix/watch?locale=NL"

    func testMineFirstThenOverflow() {
        let availability = CargoTitleAvailability(
            key: "tmdb:movie:603", region: "NL",
            offers: [offer(1899, "Max"), offer(337, "Disney Plus"), offer(8, "Netflix"), offer(300, "Pluto TV", .free), offer(9, "Prime Video")],
            mineProviderIDs: [8], link: link
        )
        let chips = availability.chips()
        XCTAssertEqual(chips.shown.map(\.name), ["Netflix", "Max", "Disney Plus"])
        XCTAssertEqual(chips.shown.map(\.isMine), [true, false, false])
        XCTAssertEqual(chips.overflowText, "+2")
        XCTAssertEqual(chips.overflowLabel, "2 more: Pluto TV, Prime Video")
        XCTAssertNil(chips.emptyText)
        XCTAssertEqual(chips.shown.first?.link?.absoluteString, link)
        XCTAssertEqual(chips.shown.first?.logoURL?.absoluteString, "https://image.tmdb.org/t/p/w92/8.jpg")
    }

    func testDuplicateProvidersShowOnce() {
        let availability = CargoTitleAvailability(
            key: "k", region: "NL", offers: [offer(8, "Netflix"), offer(8, "Netflix", .ads)], mineProviderIDs: []
        )
        XCTAssertEqual(availability.chips().shown.count, 1)
        XCTAssertNil(availability.chips().overflowText)
    }

    func testEmptyText() {
        let chips = CargoTitleAvailability(key: "k", region: "NL", offers: [], mineProviderIDs: []).chips()
        XCTAssertEqual(chips.emptyText, "Not streaming in NL")
        XCTAssertTrue(chips.shown.isEmpty)
    }

    func testOnlyTMDBLinksPass() {
        func url(_ link: String?) -> URL? {
            CargoTitleAvailability(key: "k", region: "NL", offers: [], mineProviderIDs: [], link: link).linkURL
        }
        XCTAssertNotNil(url(link))
        XCTAssertNil(url("http://www.themoviedb.org/movie/603/watch"))
        XCTAssertNil(url("https://evil.example/themoviedb.org"))
        XCTAssertNil(url("https://themoviedb.org.evil.example/"))
        XCTAssertNil(url(nil))
    }

    func testLabels() {
        let availability = CargoTitleAvailability(
            key: "k", region: "NL", offers: [offer(8, "Netflix"), offer(300, "Pluto TV", .ads)], mineProviderIDs: [8], link: link
        )
        let chips = availability.chips().shown
        XCTAssertEqual(chips[0].accessibilityLabel(opensLink: true), "Netflix, one of your services, opens in browser")
        XCTAssertEqual(chips[0].accessibilityLabel(opensLink: false), "Netflix, one of your services")
        XCTAssertEqual(chips[1].accessibilityLabel(opensLink: true), "Pluto TV, free with ads, opens in browser")
        XCTAssertEqual(chips[0].helpText, "Netflix · Stream · One of your services")
        XCTAssertEqual(chips[1].helpText, "Pluto TV · Free with ads")
    }

    func testOwnedLibraryTitleSkipsAvailability() throws {
        let ref = try XCTUnwrap(CargoTitleRef(mediaType: .movie, tmdbID: 603, imdbID: nil))
        XCTAssertTrue(CargoTitleAvailability.showsOnTitlePage(state: nil))
        XCTAssertTrue(CargoTitleAvailability.showsOnTitlePage(state: CargoTitleState(ref: ref)))
        XCTAssertFalse(CargoTitleAvailability.showsOnTitlePage(state: CargoTitleState(ref: ref, libraryItemIDs: ["a"])))
        XCTAssertTrue(CargoTitleAvailability.showsOnTitlePage(
            state: CargoTitleState(ref: ref, libraryItemIDs: ["a"], isTrashPending: true)
        ))
    }

    func testOldPayloadWithoutLinkDecodes() throws {
        let json = #"{"key":"k","region":"NL","offers":[],"mineProviderIDs":[]}"#
        let decoded = try JSONDecoder().decode(CargoTitleAvailability.self, from: Data(json.utf8))
        XCTAssertNil(decoded.link)
    }
}

final class CargoRatingHistogramTests: XCTestCase {
    private let votes = [60, 10, 10, 20, 50, 100, 200, 240, 210, 100]

    func testSummarisesTheVotes() throws {
        let histogram = try XCTUnwrap(CargoRatingHistogram(votes: votes, rating: 7.4))
        XCTAssertEqual(histogram.totalVotes, 1000)
        XCTAssertEqual(histogram.peakScore, 8)
        XCTAssertEqual(histogram.heights.max(), 1)
        XCTAssertEqual(histogram.shareText(of: 8), "24%")
        XCTAssertEqual(histogram.share(of: 11), 0)
        XCTAssertEqual(histogram.breakdownLines.count, 10)
        XCTAssertTrue(histogram.breakdownLines[0].hasPrefix("10: 10%"))
        XCTAssertEqual(
            histogram.accessibilityLabel,
            "IMDb votes by score. Most voted 8, 24%. 9 or 10, 31%. 1 or 2, 7%."
        )
    }

    func testAHigherScoreWinsATie() {
        XCTAssertEqual(CargoRatingHistogram(votes: [5, 0, 0, 0, 0, 0, 0, 0, 0, 5], rating: nil)?.peakScore, 10)
    }

    func testRejectsBadCounts() {
        XCTAssertNil(CargoRatingHistogram(votes: [1, 2], rating: nil))
        XCTAssertNil(CargoRatingHistogram(votes: Array(repeating: 0, count: 10), rating: nil))
        XCTAssertNil(CargoRatingHistogram(votes: [-1] + Array(repeating: 1, count: 9), rating: nil))
        XCTAssertNil(CargoRatingHistogram(votes: Array(repeating: Int.max, count: 10), rating: nil))
        XCTAssertNil(CargoRatingHistogram(votes: votes, rating: 42)?.rating)
    }

    func testPairsComeInAnyOrder() {
        XCTAssertEqual(
            CargoRatingHistogram(pairs: [(10, 3), (1, 2)], rating: nil)?.votes,
            [2, 0, 0, 0, 0, 0, 0, 0, 0, 3]
        )
        XCTAssertNil(CargoRatingHistogram(pairs: [(11, 3)], rating: nil))
        XCTAssertNil(CargoRatingHistogram(pairs: [(4, 3), (4, 1)], rating: nil))
    }

    func testDecodingValidates() {
        XCTAssertThrowsError(try JSONDecoder().decode(CargoRatingHistogram.self, from: Data(#"{"votes":[1,2]}"#.utf8)))
    }

    func testReadsTheIMDbAnswer() throws {
        let json = #"{"title":{"ratingsSummary":{"aggregateRating":8.7},"aggregateRatingsBreakdown":{"histogram":{"histogramValues":[{"rating":10,"voteCount":30},{"rating":9,"voteCount":70}]}}}}"#
        let answer = try JSONDecoder().decode(CargoIMDbHistogramQuery.Answer.self, from: Data(json.utf8))
        XCTAssertEqual(answer.histogram?.totalVotes, 100)
        XCTAssertEqual(answer.histogram?.rating, 8.7)
        let missing = try JSONDecoder().decode(CargoIMDbHistogramQuery.Answer.self, from: Data(#"{"title":null}"#.utf8))
        XCTAssertNil(missing.histogram)
    }
}

final class CargoTitleAssessmentTests: XCTestCase {
    private func answer(_ rows: [(String, String)]) -> Data {
        let bindings = rows.map {
            #"{"assessment":{"value":"http://www.wikidata.org/entity/\#($0.0)"},"outcome":{"value":"http://www.wikidata.org/entity/\#($0.1)"}}"#
        }
        return Data(#"{"results":{"bindings":[\#(bindings.joined(separator: ","))]}}"#.utf8)
    }

    func testReadsKnownTestsInOrder() throws {
        let result = try CargoWikidataAssessments.assessments(from: answer([
            ("Q93605402", "Q105773155"), ("Q4165246", "Q105773168"),
            ("Q1", "Q105773168"), ("Q85783379", "Q105773168"),
        ]))
        XCTAssertEqual(result.map(\.kind), [.bechdel])
        XCTAssertEqual(result.map(\.outcome), [.passes])
        XCTAssertTrue(result[0].helpText.hasPrefix("Passes the Bechdel test"))
    }

    func testDropsAContradiction() throws {
        XCTAssertEqual(try CargoWikidataAssessments.assessments(from: answer([
            ("Q4165246", "Q105773168"), ("Q4165246", "Q105773155"),
        ])), [])
    }

    func testThrowsOnAnotherShape() {
        XCTAssertThrowsError(try CargoWikidataAssessments.assessments(from: Data("{}".utf8)))
    }

    func testTheQueryTakesOnlyATitleID() {
        XCTAssertEqual(CargoWikidataAssessments.query(imdbID: "tt0133093")?.contains("tt0133093"), true)
        for bad in ["nm0000206", "tt1", "tt0133093\" }", "", "tt٠١٣٣٠٩٣"] {
            XCTAssertNil(CargoWikidataAssessments.query(imdbID: bad), bad)
        }
    }

    func testReadsAwardsAndSummarises() throws {
        let json = """
        {"results":{"bindings":[
          {"assessment":{"value":"http://www.wikidata.org/entity/Q4165246"},"outcome":{"value":"http://www.wikidata.org/entity/Q105773168"}},
          {"award":{"value":"http://www.wikidata.org/entity/Q102427"}},
          {"award":{"value":"http://www.wikidata.org/entity/Q103360"}},
          {"award":{"value":"http://www.wikidata.org/entity/Q179808"}},
          {"award":{"value":"http://www.wikidata.org/entity/Q999999"}}
        ]}}
        """
        let signals = try CargoWikidataAssessments.signals(from: Data(json.utf8))
        XCTAssertEqual(signals.assessments, [CargoTitleAssessment(kind: .bechdel, outcome: .passes)])
        XCTAssertEqual(signals.awards.map(\.kind), [.oscarBestPicture, .oscarBestDirector, .palmeDor])
        let summary = try XCTUnwrap(CargoTitleAward.summary(signals.awards))
        XCTAssertEqual(summary.label, "2 Oscars · Palme d'Or")
        XCTAssertTrue(summary.helpText.contains("Oscar: Best Picture"))
        XCTAssertTrue(summary.helpText.contains("Palme d'Or"))
    }

    func testEpisodeHeatmapParsesAndAverages() throws {
        let json = """
        {"title":{"episodes":{"episodes":{
          "edges":[
            {"node":{"titleText":{"text":"Pilot"},"series":{"episodeNumber":{"seasonNumber":1,"episodeNumber":1}},"ratingsSummary":{"aggregateRating":9.1,"voteCount":89000}}},
            {"node":{"titleText":{"text":"Ep 2"},"series":{"episodeNumber":{"seasonNumber":1,"episodeNumber":2}},"ratingsSummary":{"aggregateRating":8.5,"voteCount":60000}}},
            {"node":{"titleText":{"text":"Special"},"series":{"episodeNumber":{"seasonNumber":0,"episodeNumber":1}},"ratingsSummary":{"aggregateRating":7.0,"voteCount":100}}},
            {"node":{"titleText":{"text":"S2E1"},"series":{"episodeNumber":{"seasonNumber":2,"episodeNumber":1}},"ratingsSummary":{"aggregateRating":7.4,"voteCount":50000}}}
          ],
          "pageInfo":{"hasNextPage":false,"endCursor":null}
        }}}}
        """
        let answer = try JSONDecoder().decode(CargoIMDbEpisodesQuery.Answer.self, from: Data(json.utf8))
        let heatmap = try XCTUnwrap(CargoEpisodeHeatmap(episodes: answer.episodes))
        XCTAssertEqual(heatmap.seasons, [1, 2])
        XCTAssertEqual(heatmap.maxEpisodeNumber, 2)
        XCTAssertEqual(heatmap.seasonAverageText(1), "8.8")
        XCTAssertEqual(heatmap.seasonAverageText(2), "7.4")
        XCTAssertEqual(heatmap.byCoordinate["1-1"]?.band, .awesome)
        XCTAssertEqual(heatmap.byCoordinate["2-1"]?.band, .good)
    }
}

final class CargoContentAdvisoryTests: XCTestCase {
    func testDecodesParentsGuideFromIMDbAnswer() throws {
        let json = """
        {"title":{
          "parentsGuide":{"categories":[
            {"category":{"id":"VIOLENCE"},"severity":{"id":"severeVotes"}},
            {"category":{"id":"NUDITY"},"severity":{"id":"mildVotes"}},
            {"category":{"id":"PROFANITY"},"severity":{"id":"moderateVotes"}},
            {"category":{"id":"FRIGHTENING"},"severity":{"id":"moderateVotes"}},
            {"category":{"id":"ALCOHOL"},"severity":{"id":"noneVotes"}}
          ]}
        }}
        """
        let answer = try JSONDecoder().decode(CargoIMDbHistogramQuery.Answer.self, from: Data(json.utf8))
        let advisory = try XCTUnwrap(answer.contentAdvisory)
        XCTAssertEqual(advisory.highestSeverity, .severe)
        XCTAssertEqual(advisory.notable.map(\.kind), [.violence, .profanity, .frightening])
        XCTAssertEqual(advisory.pillLabel, "Violence · Profanity")
        XCTAssertTrue(advisory.helpText.contains("Violence & Gore: Severe"))
        XCTAssertTrue(advisory.helpText.contains("Sex & Nudity: Mild"))
    }

    func testMildOnlyHasNoPillLabel() throws {
        let advisory = try XCTUnwrap(CargoContentAdvisory(items: [
            .init(kind: .violence, severity: .mild),
            .init(kind: .alcohol, severity: .none),
        ]))
        XCTAssertNil(advisory.pillLabel)
        XCTAssertEqual(advisory.highestSeverity, .mild)
    }
}

final class CargoPostCreditsSceneTests: XCTestCase {
    func testDetectsStingerKeywords() {
        XCTAssertEqual(CargoPostCreditsScene.from(keywords: ["superhero", "duringcreditsstinger"]), .during)
        XCTAssertEqual(CargoPostCreditsScene.from(keywords: ["aftercreditsstinger"]), .after)
        XCTAssertEqual(CargoPostCreditsScene.from(keywords: ["AfterCreditsStinger", "duringcreditsstinger"]), .both)
        XCTAssertNil(CargoPostCreditsScene.from(keywords: ["based on novel", "time travel"]))
    }
}

final class CargoSeasonYearTests: XCTestCase {
    func testExtractsPremiereYearsFromSeasonSummaries() {
        let summaries = [
            CargoIMDbLiteSeasonSummary(seasonNumber: 1, name: "Season 1", episodeCount: 6, airDate: "2024-09-25"),
            CargoIMDbLiteSeasonSummary(seasonNumber: 2, name: "Season 2", episodeCount: 6, airDate: "2026-10-01"),
            CargoIMDbLiteSeasonSummary(seasonNumber: 3, name: "Season 3", episodeCount: 0, airDate: "TBD"),
        ]
        XCTAssertEqual(summaries[0].airYear, "2024")
        XCTAssertEqual(summaries[1].airYear, "2026")
        XCTAssertNil(summaries[2].airYear)
        XCTAssertEqual(CargoIMDbLiteSeasonSummary.seasonYears(from: summaries), [1: "2024", 2: "2026"])
    }

    func testEndsAtFormatsFinishClockTime() {
        let base = Date(timeIntervalSince1970: 1_700_000_000) // 2023-11-14 22:13:20 UTC
        let tz = TimeZone(secondsFromGMT: 0)!
        let locale = Locale(identifier: "en_GB")
        XCTAssertEqual(CargoTitleFacts.endsAt(minutes: 107, now: base, locale: locale, timeZone: tz), "Ends at 00:00")
        XCTAssertEqual(CargoTitleFacts.endsAt(minutes: 107, remainingSeconds: 1800, now: base, locale: locale, timeZone: tz), "Ends at 22:43")
        XCTAssertNil(CargoTitleFacts.endsAt(minutes: 0, now: base, locale: locale, timeZone: tz))
    }
}
