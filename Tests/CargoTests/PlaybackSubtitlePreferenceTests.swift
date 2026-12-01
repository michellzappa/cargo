import XCTest
@testable import Cargo

final class PlaybackSubtitlePreferenceTests: XCTestCase {
    func testMissingOrInvalidStoredPreferenceDefaultsToSystem() {
        XCTAssertEqual(CargoPlaybackSubtitlePreference(storageValue: nil), .system)
        XCTAssertEqual(CargoPlaybackSubtitlePreference(storageValue: "unknown"), .system)
        XCTAssertEqual(CargoPlaybackSubtitlePreference(storageValue: "language:und"), .system)
    }

    func testExplicitPreferencesRoundTripAsStableValues() {
        XCTAssertEqual(CargoPlaybackSubtitlePreference(storageValue: "system").storageValue, "system")
        XCTAssertEqual(CargoPlaybackSubtitlePreference(storageValue: "off").storageValue, "off")
        XCTAssertEqual(
            CargoPlaybackSubtitlePreference(storageValue: "language:EN-us"),
            .language("en")
        )
        XCTAssertEqual(CargoPlaybackSubtitlePreference.language("fr").storageValue, "language:fr")
    }

    func testSavedLanguageMatchesAvailableBCP47LanguageSubtag() {
        let preference = CargoPlaybackSubtitlePreference.language("en")

        XCTAssertEqual(preference.resolved(for: ["fr-FR", "EN-GB"]), .language("en"))
        XCTAssertEqual(preference.resolved(for: ["fr-FR", nil, "und"]), .system)
    }

    func testSystemAndOffRemainExplicitPolicies() {
        XCTAssertEqual(CargoPlaybackSubtitlePreference.system.resolved(for: ["en"]), .system)
        XCTAssertEqual(CargoPlaybackSubtitlePreference.off.resolved(for: ["en"]), .off)
    }
}
