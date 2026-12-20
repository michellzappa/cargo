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

    private let tracks = [
        CargoSubtitlePick.Track(languageTag: "en", isForcedOnly: true, name: "English (Forced) · in video"),
        CargoSubtitlePick.Track(languageTag: "en", isForcedOnly: false, name: "English · in video"),
        CargoSubtitlePick.Track(languageTag: "en", isForcedOnly: false, name: "English · Show.S01E01.srt"),
        CargoSubtitlePick.Track(languageTag: "de", isForcedOnly: false, name: "German · in video")
    ]

    private func pick(
        _ preference: CargoPlaybackSubtitlePreference, exact: String? = nil,
        allowsOff: Bool = true, captions: Bool = false
    ) -> CargoSubtitlePick {
        CargoSubtitlePick.choose(
            tracks: tracks, preference: preference, exactName: exact, allowsOff: allowsOff, closedCaptionsOn: captions
        )
    }

    func testNoSavedLanguageLeavesTheChoiceToTheSystem() {
        XCTAssertEqual(pick(.system), .automatic)
    }

    func testSavedLanguageTakesItsFirstFullTrack() {
        XCTAssertEqual(pick(.language("en")), .track(1))
        XCTAssertEqual(pick(.language("de")), .track(3))
        XCTAssertEqual(pick(.language("fr")), .automatic)
    }

    func testForcedOnlyTrackIsTakenWhenTheLanguageHasNoOther() {
        let forced = [CargoSubtitlePick.Track(languageTag: "en", isForcedOnly: true, name: "English (Forced)")]
        XCTAssertEqual(
            CargoSubtitlePick.choose(
                tracks: forced, preference: .language("en"), exactName: nil, allowsOff: true, closedCaptionsOn: false
            ),
            .track(0)
        )
    }

    func testExactPickWinsOverTheLanguage() {
        XCTAssertEqual(pick(.language("en"), exact: "English · Show.S01E01.srt"), .track(2))
        XCTAssertEqual(pick(.system, exact: "German · in video"), .track(3))
        XCTAssertEqual(pick(.language("en"), exact: "Gone · old.srt"), .track(1))
    }

    func testOffWinsOverTheExactPick() {
        XCTAssertEqual(pick(.off, exact: "English · in video"), .off)
        XCTAssertEqual(pick(.off, allowsOff: false), .automatic)
    }

    func testClosedCaptionsLeaveTheChoiceToTheSystem() {
        XCTAssertEqual(pick(.language("en"), exact: "German · in video", captions: true), .automatic)
    }

    func testPickSavesItsLanguage() {
        XCTAssertEqual(CargoSubtitlePick.preference(afterPicking: tracks[3]), .language("de"))
        XCTAssertEqual(CargoSubtitlePick.preference(afterPicking: nil), .off)
        XCTAssertEqual(
            CargoSubtitlePick.preference(afterPicking: .init(languageTag: "und", isForcedOnly: false, name: "Unknown")),
            .system
        )
    }
}
