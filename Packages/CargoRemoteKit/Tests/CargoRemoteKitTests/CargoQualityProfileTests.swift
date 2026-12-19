import XCTest
@testable import CargoRemoteKit

final class CargoQualityProfileTests: XCTestCase {
    func testParsesResolutionHDRAtmosDubAndGroup() {
        let signal = CargoReleaseQualitySignal.parse(
            title: "Dune.Part.Two.2024.2160p.WEB-DL.DDP5.1.Atmos.DV.HDR.H.265-FLUX.mkv",
            sizeBytes: 24_000_000_000,
            runtimeMinutes: 166
        )
        XCTAssertEqual(signal.resolutionHeight, 2160)
        XCTAssertTrue(signal.isDolbyVision)
        XCTAssertTrue(signal.isHDR10)
        XCTAssertTrue(signal.isAtmos)
        XCTAssertFalse(signal.isDubbed)
        XCTAssertEqual(signal.releaseGroup, "FLUX")
        XCTAssertEqual(signal.megabytesPerMinute ?? 0, 144.57, accuracy: 0.1)
    }

    func testRejectsBannedGroupsAndOverSizeCap() {
        var profile = CargoHardwareQualityProfile.appleTV4K
        profile.bannedReleaseGroups = ["YTS", "RARBG"]
        profile.maxMegabytesPerMinute = 150

        let banned = CargoReleaseQualitySignal.parse(title: "Movie.2024.1080p.WEB-DL-YTS")
        XCTAssertFalse(CargoQualityScorer.isAllowed(banned, profile: profile))

        let huge = CargoReleaseQualitySignal.parse(
            title: "Movie.2024.2160p.REMUX-FraMeSToR",
            sizeBytes: 60_000_000_000,
            runtimeMinutes: 100
        )
        XCTAssertFalse(CargoQualityScorer.isAllowed(huge, profile: profile))

        let ok = CargoReleaseQualitySignal.parse(
            title: "Movie.2024.2160p.WEB-DL.DV.Atmos-FLUX",
            sizeBytes: 12_000_000_000,
            runtimeMinutes: 100
        )
        XCTAssertTrue(CargoQualityScorer.isAllowed(ok, profile: profile))
    }

    func testUpgradeBeatsCurrentAndRespectsTheaterHold() {
        let profile = CargoHardwareQualityProfile.appleTV4K
        let current = CargoReleaseQualitySignal.parse(title: "Movie.2024.1080p.WEB-DL-NTb")
        let better = CargoReleaseQualitySignal.parse(title: "Movie.2024.2160p.WEB-DL.DV.Atmos-FLUX")
        let dubbed = CargoReleaseQualitySignal.parse(title: "Movie.2024.2160p.DUBBED-GRP")

        XCTAssertTrue(CargoQualityScorer.isUpgrade(candidate: better, over: current, profile: profile))
        XCTAssertFalse(CargoQualityScorer.isUpgrade(candidate: better, over: current, profile: profile, hasActiveTheaterShare: true))
        XCTAssertFalse(CargoQualityScorer.isUpgrade(candidate: dubbed, over: current, profile: profile))

        let pick = CargoQualityScorer.bestUpgrade(
            over: current,
            from: [("dub", dubbed), ("dv", better)],
            profile: profile
        )
        XCTAssertEqual(pick, "dv")
    }

    func testEpisodeFetchHonorsHardwareProfileAndBannedGroups() {
        var hw = CargoHardwareQualityProfile.appleTV4K
        hw.bannedReleaseGroups = ["BADGRP"]
        let results = [
            CargoRemoteSearchResult(
                id: "1", title: "Show.S01E02.1080p.WEB-DL-BADGRP", indexer: "x", link: "magnet:?1",
                imdbID: "tt1", peers: 10, seeders: 100, size: 1_000_000_000, source: "x", uploadedAt: "", releaseInfo: nil
            ),
            CargoRemoteSearchResult(
                id: "2", title: "Show.S01E02.1080p.WEB-DL-NTb", indexer: "x", link: "magnet:?2",
                imdbID: "tt1", peers: 10, seeders: 80, size: 1_000_000_000, source: "x", uploadedAt: "", releaseInfo: nil
            ),
            CargoRemoteSearchResult(
                id: "3", title: "Show.S01E02.1080p.WEB-DL.DV.Atmos-FLUX", indexer: "x", link: "magnet:?3",
                imdbID: "tt1", peers: 10, seeders: 50, size: 1_500_000_000, source: "x", uploadedAt: "", releaseInfo: nil
            )
        ]
        let picked = CargoEpisodeFetch.pick(
            results, season: 1, episode: 2, imdbID: "tt1",
            profile: CargoRemoteQualityProfile(preferredResolution: "1080p"),
            hardwareProfile: hw
        )
        XCTAssertEqual(picked?.id, "3")
    }

    func testReleaseRankingHonorsHardwareProfileAndBannedGroups() {
        var hw = CargoHardwareQualityProfile.appleTV4K
        hw.bannedReleaseGroups = ["BADGRP"]
        let results = [
            CargoRemoteSearchResult(
                id: "1", title: "Movie.2024.2160p.WEB-DL-BADGRP", indexer: "x", link: "magnet:?1",
                imdbID: "tt1", peers: 10, seeders: 200, size: 8_000_000_000, source: "x", uploadedAt: "", releaseInfo: nil
            ),
            CargoRemoteSearchResult(
                id: "2", title: "Movie.2024.1080p.WEB-DL-NTb", indexer: "x", link: "magnet:?2",
                imdbID: "tt1", peers: 10, seeders: 150, size: 4_000_000_000, source: "x", uploadedAt: "", releaseInfo: nil
            ),
            CargoRemoteSearchResult(
                id: "3", title: "Movie.2024.2160p.WEB-DL.DV.Atmos-FLUX", indexer: "x", link: "magnet:?3",
                imdbID: "tt1", peers: 10, seeders: 80, size: 12_000_000_000, source: "x", uploadedAt: "", releaseInfo: nil
            )
        ]
        let ranked = CargoReleaseRanking.ranked(results, imdbID: "tt1", hardwareProfile: hw)
        XCTAssertEqual(ranked.map(\.id), ["3", "2"])
    }

    func testCutoffUnmetDetectsLowerQualityAndSkipsTheaterHold() {
        let profile = CargoHardwareQualityProfile.appleTV4K
        let low = CargoReleaseQualitySignal.parse(title: "Movie.2024.1080p.WEB-DL-NTb")
        let ideal = CargoReleaseQualitySignal.parse(title: "Movie.2024.2160p.WEB-DL.DV.HDR.Atmos-FLUX")

        XCTAssertTrue(CargoQualityScorer.isBelowCutoff(low, profile: profile))
        XCTAssertFalse(CargoQualityScorer.isBelowCutoff(low, profile: profile, hasActiveTheaterShare: true))
        XCTAssertFalse(CargoQualityScorer.isBelowCutoff(ideal, profile: profile))
    }
}
