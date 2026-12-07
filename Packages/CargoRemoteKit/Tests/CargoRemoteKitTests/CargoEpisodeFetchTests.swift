import Foundation
import XCTest
@testable import CargoRemoteKit

final class CargoEpisodeFetchTests: XCTestCase {
    private typealias Fetch = CargoEpisodeFetch

    private func day(_ value: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)!
    }

    private func release(
        _ id: String, _ title: String, seeders: Int64 = 100, megabytes: Int64 = 1_500,
        info: CargoRemoteReleaseInfo? = nil, imdbID: String? = nil
    ) -> CargoRemoteSearchResult {
        CargoRemoteSearchResult(
            id: id, title: title, indexer: "x", link: "magnet:\(id)", imdbID: imdbID, peers: 0, seeders: seeders,
            size: megabytes * 1_000_000, source: "", uploadedAt: "", releaseInfo: info
        )
    }

    private func info(season: Int?, episode: Int?, end: Int? = nil, resolution: String = "1080p", complete: Bool = false) -> CargoRemoteReleaseInfo {
        CargoRemoteReleaseInfo(
            title: "Show", year: nil, season: season, episode: episode, episodeEnd: end,
            resolution: resolution, quality: "", source: "", codec: "", hdr: "", audio: "", group: "",
            container: "", language: "", region: "", size: "", bitDepth: "", edition: "", complete: complete
        )
    }

    // MARK: - Air time and wanted episodes

    func testMissingEpisodesOfSeasonSkipsKnownUnairedAndOtherSeasons() {
        let episodes = [
            Fetch.Episode(season: 2, episode: 1, airDate: "2026-02-01"),
            Fetch.Episode(season: 2, episode: 2, airDate: "2026-02-08"),
            Fetch.Episode(season: 2, episode: 3, airDate: "2026-02-15"),
            Fetch.Episode(season: 2, episode: 4, airDate: "2027-01-01"),
            Fetch.Episode(season: 2, episode: 5, airDate: nil),
            Fetch.Episode(season: 1, episode: 1, airDate: "2025-02-01")
        ]
        let missing = Fetch.missingEpisodes(ofSeason: 2, in: episodes, now: day("2026-06-01T00:00:00Z")) { _, episode in
            episode == 2
        }
        XCTAssertEqual(missing.map(\.episode), [1, 3])
        XCTAssertTrue(Fetch.missingEpisodes(ofSeason: 0, in: episodes, now: day("2026-06-01T00:00:00Z")) { _, _ in false }.isEmpty)
    }

    func testAiredAtIsTheEndOfTheAirDayInUTC() {
        XCTAssertEqual(Fetch.airedAt(airDate: "2026-03-01"), day("2026-03-02T00:00:00Z"))
        XCTAssertNil(Fetch.airedAt(airDate: nil))
        XCTAssertNil(Fetch.airedAt(airDate: "soon"))
        XCTAssertEqual(Fetch.firstSearch(airedAt: day("2026-03-02T00:00:00Z")), day("2026-03-02T06:00:00Z"))
    }

    func testNewOnlyWantsOnlyEpisodesThatAiredAfterTheFollow() {
        let episodes = [
            Fetch.Episode(season: 2, episode: 1, airDate: "2026-02-20"),
            Fetch.Episode(season: 2, episode: 2, airDate: "2026-02-27"),
            Fetch.Episode(season: 2, episode: 3, airDate: "2026-03-06"),
            Fetch.Episode(season: 2, episode: 4, airDate: "2026-03-13")
        ]
        let wanted = Fetch.wantedEpisodes(
            episodes, backfill: .newOnly, followedAt: day("2026-02-25T12:00:00Z"), now: day("2026-03-10T00:00:00Z"),
            isKnown: { _, _ in false }
        )
        // E1 aired before the follow, E4 has not aired.
        XCTAssertEqual(wanted.map(\.episode), [2, 3])
    }

    func testKnownEpisodesSpecialsAndMissingDatesAreNotWanted() {
        let episodes = [
            Fetch.Episode(season: 0, episode: 1, airDate: "2026-03-01"),
            Fetch.Episode(season: 1, episode: 1, airDate: "2026-03-01"),
            Fetch.Episode(season: 1, episode: 2, airDate: "2026-03-02"),
            Fetch.Episode(season: 1, episode: 3, airDate: nil)
        ]
        let wanted = Fetch.wantedEpisodes(
            episodes, backfill: .all, followedAt: day("2026-01-01T00:00:00Z"), now: day("2026-04-01T00:00:00Z"),
            isKnown: { season, episode in season == 1 && episode == 1 }
        )
        XCTAssertEqual(wanted, [Fetch.Episode(season: 1, episode: 2, airDate: "2026-03-02")])
    }

    func testCurrentSeasonWantsTheNewestAiredSeason() {
        let episodes = [
            Fetch.Episode(season: 1, episode: 8, airDate: "2025-01-01"),
            Fetch.Episode(season: 2, episode: 1, airDate: "2026-01-01"),
            Fetch.Episode(season: 2, episode: 2, airDate: "2026-01-08"),
            Fetch.Episode(season: 3, episode: 1, airDate: "2027-01-01")
        ]
        let wanted = Fetch.wantedEpisodes(
            episodes, backfill: .currentSeason, followedAt: day("2026-02-01T00:00:00Z"), now: day("2026-03-01T00:00:00Z"),
            isKnown: { _, _ in false }
        )
        XCTAssertEqual(wanted.map { "\($0.season)x\($0.episode)" }, ["2x1", "2x2"])
    }

    func testSeasonsToRead() {
        XCTAssertEqual(Fetch.seasonsToRead(lastSeason: 3, nextSeason: nil, backfill: .newOnly), [2, 3])
        XCTAssertEqual(Fetch.seasonsToRead(lastSeason: 1, nextSeason: 2, backfill: .currentSeason), [1, 2])
        XCTAssertEqual(Fetch.seasonsToRead(lastSeason: 1, nextSeason: nil, backfill: .newOnly), [1])
        XCTAssertEqual(Fetch.seasonsToRead(lastSeason: 3, nextSeason: nil, backfill: .all), [1, 2, 3])
        XCTAssertEqual(Fetch.seasonsToRead(lastSeason: nil, nextSeason: nil, backfill: .all), [])
    }

    // MARK: - Retries

    func testAnEpisodeIsDueSixHoursAfterItAired() {
        let aired = day("2026-03-02T00:00:00Z")
        XCTAssertFalse(Fetch.isDue(nextAttemptAt: nil, airedAt: aired, now: day("2026-03-02T05:59:00Z")))
        XCTAssertTrue(Fetch.isDue(nextAttemptAt: nil, airedAt: aired, now: day("2026-03-02T06:00:00Z")))
        XCTAssertFalse(Fetch.isDue(nextAttemptAt: day("2026-03-03T00:00:00Z"), airedAt: aired, now: day("2026-03-02T12:00:00Z")))
        XCTAssertTrue(Fetch.isDue(nextAttemptAt: nil, airedAt: nil, now: aired))
    }

    func testBackoffIsSixTwelveTwentyFourHoursThenDaily() {
        XCTAssertEqual((1...6).map { Fetch.retryWait(attempts: $0) / 3600 }, [6, 12, 24, 24, 24, 24])
        XCTAssertEqual(Fetch.retryWait(attempts: 0), 6 * 3600)
    }

    func testCargoGivesUpSevenDaysAfterTheEpisodeAired() {
        let aired = day("2026-03-02T00:00:00Z")
        XCTAssertFalse(Fetch.shouldGiveUp(airedAt: aired, now: day("2026-03-08T23:00:00Z")))
        XCTAssertTrue(Fetch.shouldGiveUp(airedAt: aired, now: day("2026-03-09T00:00:00Z")))
        XCTAssertFalse(Fetch.shouldGiveUp(airedAt: nil, now: day("2030-01-01T00:00:00Z")))
    }

    // MARK: - Release choice

    func testEpisodesInName() {
        XCTAssertEqual(Fetch.episodes(inName: "Show.S02E05.1080p.WEB")?.first, 5)
        XCTAssertEqual(Fetch.episodes(inName: "Show S02E05E06 720p")?.last, 6)
        XCTAssertEqual(Fetch.episodes(inName: "Show.S02E05-E06.1080p")?.last, 6)
        XCTAssertEqual(Fetch.episodes(inName: "Show 2x05 HDTV")?.season, 2)
        XCTAssertEqual(Fetch.episodes(inName: "Show.S02E05.720p")?.last, 5)
        XCTAssertNil(Fetch.episodes(inName: "Show.S02.1080p.WEB"))
        XCTAssertNil(Fetch.episodes(inName: "Show Season 2 Complete 1080p"))
        XCTAssertNil(Fetch.episodes(inName: "Show 2021 1920x1080"))
    }

    func testASeasonPackIsNeverSentForOneEpisode() {
        let results = [
            release("pack", "Show.S02.1080p.WEB", seeders: 900),
            release("packInfo", "Show Season 2", seeders: 800, info: info(season: 2, episode: nil)),
            release("complete", "Show.S02E01-E10.Complete", seeders: 700, info: info(season: 2, episode: 1, end: 10, complete: true))
        ]
        XCTAssertNil(Fetch.pick(results, season: 2, episode: 5, imdbID: nil, profile: CargoRemoteQualityProfile()))
    }

    func testPickKeepsTheEpisodeAndTheProfile() {
        let results = [
            release("other", "Show.S02E04.1080p.WEB", seeders: 900),
            release("big", "Show.S02E05.1080p.REMUX", seeders: 800, megabytes: 9_000),
            release("sd", "Show.S02E05.720p.WEB", seeders: 700),
            release("hd-small", "Show.S02E05.1080p.WEB.x265", seeders: 300, megabytes: 900),
            release("hd-large", "Show.S02E05.1080p.WEB.x264", seeders: 500, megabytes: 2_500),
            release("dead", "Show.S02E05.1080p.WEB", seeders: 0),
            release("sample", "Show.S02E05.1080p.sample", seeders: 999, megabytes: 20),
            release("wrong", "Show.S02E05.1080p", seeders: 999, imdbID: "tt999")
        ]
        let picked = Fetch.pick(results, season: 2, episode: 5, imdbID: "tt123", profile: CargoRemoteQualityProfile())
        // 4 GB cap drops the remux; 1080p beats 720p; of the top 3 by seeders the smallest wins.
        XCTAssertEqual(picked?.id, "hd-small")

        let x264 = CargoRemoteQualityProfile(preferredCodec: "avc")
        XCTAssertEqual(Fetch.pick(results, season: 2, episode: 5, imdbID: "tt123", profile: x264)?.id, "hd-large")

        let topOne = CargoRemoteQualityProfile(topSeedersPoolSize: 1)
        XCTAssertEqual(Fetch.pick(results, season: 2, episode: 5, imdbID: "tt123", profile: topOne)?.id, "hd-large")
    }

    func testPickFallsBackToAnotherResolution() {
        let results = [release("sd", "Show.S01E01.720p.HDTV", seeders: 50)]
        XCTAssertEqual(Fetch.pick(results, season: 1, episode: 1, imdbID: nil, profile: CargoRemoteQualityProfile())?.id, "sd")
    }

    func testPickUsesReleaseInfoAndAcceptsADoubleEpisode() {
        let results = [release("double", "Show 1080p", info: info(season: 1, episode: 1, end: 2))]
        XCTAssertEqual(Fetch.pick(results, season: 1, episode: 2, imdbID: nil, profile: CargoRemoteQualityProfile())?.id, "double")
        XCTAssertNil(Fetch.pick(results, season: 1, episode: 3, imdbID: nil, profile: CargoRemoteQualityProfile()))
    }
}
