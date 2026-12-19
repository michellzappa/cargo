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
}
