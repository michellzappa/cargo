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

    func testCutoffUsesTheMeasuredFormat() {
        let profile = CargoHardwareQualityProfile.appleTV4K
        let hd = CargoReleaseQualitySignal(format: CargoMediaFormat(width: 1920, height: 800, dynamicRange: .sdr))
        let uhdSDR = CargoReleaseQualitySignal(format: CargoMediaFormat(width: 3840, height: 1600, dynamicRange: .sdr))
        let uhdDV = CargoReleaseQualitySignal(format: CargoMediaFormat(width: 3840, height: 2160, dynamicRange: .dolbyVision))
        let unknown = CargoReleaseQualitySignal(format: CargoMediaFormat())

        XCTAssertEqual(hd.resolutionHeight, 1080)
        XCTAssertEqual(uhdSDR.resolutionHeight, 2160)
        XCTAssertTrue(CargoQualityScorer.isBelowCutoff(hd, profile: profile))
        XCTAssertFalse(CargoQualityScorer.isBelowCutoff(hd, profile: profile, hasActiveTheaterShare: true))
        XCTAssertTrue(CargoQualityScorer.isBelowCutoff(uhdSDR, profile: profile))
        XCTAssertFalse(CargoQualityScorer.isBelowCutoff(uhdDV, profile: profile))
        XCTAssertFalse(CargoQualityScorer.isBelowCutoff(unknown, profile: profile))
    }

    func testMeasuredUpgradeNeedsMoreResolutionOrDynamicRange() {
        let profile = CargoHardwareQualityProfile.appleTV4K
        let current = CargoReleaseQualitySignal(format: CargoMediaFormat(width: 1920, height: 1080, dynamicRange: .sdr))
        let uhd = CargoReleaseQualitySignal.parse(title: "Movie.2024.2160p.WEB-DL.DV-FLUX")
        let sameHeightAtmos = CargoReleaseQualitySignal.parse(title: "Movie.2024.1080p.WEB-DL.Atmos-NTb")
        let sameHeightHDR = CargoReleaseQualitySignal.parse(title: "Movie.2024.1080p.WEB-DL.HDR10-NTb")

        XCTAssertTrue(CargoQualityScorer.isMeasuredUpgrade(candidate: uhd, over: current, profile: profile))
        XCTAssertFalse(CargoQualityScorer.isMeasuredUpgrade(candidate: sameHeightAtmos, over: current, profile: profile))
        XCTAssertTrue(CargoQualityScorer.isMeasuredUpgrade(candidate: sameHeightHDR, over: current, profile: profile))
    }

    func testBetterReleaseReadsTheMovieFileAndFiltersTheList() {
        let profile = CargoHardwareQualityProfile.appleTV4K
        let files = CargoLibraryFiles(libraryItemID: "m", files: [
            CargoLibraryFile(fileName: "Movie.mkv", format: CargoMediaFormat(width: 1920, height: 1080, dynamicRange: .sdr))
        ])
        let better = CargoBetterRelease(files: files)
        XCTAssertEqual(better?.headline, "Better than your 1080p file")
        XCTAssertEqual(better?.replacesLine, "Replaces your 1080p file")
        XCTAssertNil(CargoBetterRelease(files: nil))
        XCTAssertNil(CargoBetterRelease(files: CargoLibraryFiles(libraryItemID: "m", files: [
            CargoLibraryFile(fileName: "Movie.mkv")
        ])), "a file with no format read yet has no Find Better Release")
        let episodes = CargoLibraryFiles(libraryItemID: "s", files: [
            CargoLibraryFile(season: 1, episode: 1, fileName: "S01E01.mkv", format: CargoMediaFormat(width: 1920, height: 1080))
        ])
        XCTAssertNil(CargoBetterRelease(files: episodes), "a series has none")

        func release(_ id: String, _ title: String) -> CargoRemoteSearchResult {
            CargoRemoteSearchResult(
                id: id, title: title, indexer: "x", link: "magnet:?\(id)", imdbID: "tt1", peers: 1, seeders: 10,
                size: 8_000_000_000, source: "x", uploadedAt: "", releaseInfo: nil
            )
        }
        let kept = better?.filter([
            release("a", "Movie.2024.2160p.WEB-DL.DV-FLUX"),
            release("b", "Movie.2024.1080p.WEB-DL-NTb"),
            release("c", "Movie.2024.1080p.WEB-DL.Atmos-NTb")
        ], profile: profile)
        XCTAssertEqual(kept?.map(\.id), ["a"])

        let hdr = CargoBetterRelease(height: 2160, dynamicRange: .dolbyVision)
        XCTAssertEqual(hdr.headline, "Better than your 4K Dolby Vision file")
    }

    func testPageRowListsFindBetterOnlyWhenSupportedAndInTheLibrary() throws {
        let ref = try XCTUnwrap(CargoTitleRef(mediaType: .movie, tmdbID: 389, imdbID: "tt0050083"))
        var state = CargoTitleState(ref: ref)
        state.libraryItemIDs = ["movie:12 Angry Men (1957)"]
        let with = CargoTitleMenu.pageActions(for: state, supported: [.play, .findReleases, .findBetter])
        XCTAssertEqual(with.more.first?.items.map(\.title), ["Find Releases", "Find Better Release"])
        let without = CargoTitleMenu.pageActions(for: state, supported: [.play, .findReleases])
        XCTAssertEqual(without.more.first?.items.map(\.title), ["Find Releases"])
        state.libraryItemIDs = []
        XCTAssertTrue(CargoTitleMenu.pageActions(for: state, supported: [.findBetter]).more.isEmpty)
    }

    func testBannedGroupsComeFromOneLineOfText() {
        XCTAssertEqual(CargoHardwareQualityProfile.groups(from: " YIFY, , rarbg ,yify"), ["YIFY", "rarbg"])
        XCTAssertEqual(CargoHardwareQualityProfile.groups(from: ""), [])
        XCTAssertEqual(CargoHardwareQualityProfile.resolutions, ["2160p", "1080p", "720p"])
    }
}
