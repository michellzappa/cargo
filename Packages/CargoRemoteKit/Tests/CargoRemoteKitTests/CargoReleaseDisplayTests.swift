import Foundation
import Testing
@testable import CargoRemoteKit

@Suite struct CargoReleaseDisplayTests {
    @Test func ageUsesShortUnits() {
        let now = ISO8601DateFormatter().date(from: "2026-12-03T12:00:00Z")!
        #expect(CargoReleaseDisplay.ageText("2026-12-03T08:00:00Z", now: now) == "4h")
        #expect(CargoReleaseDisplay.ageText("2026-11-30T12:00:00Z", now: now) == "3d")
        #expect(CargoReleaseDisplay.ageText("2026-08-03T12:00:00Z", now: now) == "4mo")
        #expect(CargoReleaseDisplay.ageText("2022-12-03", now: now) == "4y")
        #expect(CargoReleaseDisplay.ageText("", now: now) == nil)
        #expect(CargoReleaseDisplay.ageText("garbage", now: now) == nil)
    }

    @Test func dateAndRuntimeText() {
        #expect(CargoTitleFacts.dateText("2024-03-01") == "1 Mar 2024")
        #expect(CargoTitleFacts.dateText("soon") == "soon")
        #expect(CargoTitleFacts.dateText(nil) == nil)
        #expect(CargoTitleFacts.runtime(minutes: 112) == "1 hr 52 min")
        #expect(CargoTitleFacts.votes(1_250_000) == "1.2M")
        #expect(CargoTitleFacts.votes(0) == nil)
    }
}
