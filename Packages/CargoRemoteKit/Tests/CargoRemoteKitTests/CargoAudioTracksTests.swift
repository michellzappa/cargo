import XCTest
@testable import CargoRemoteKit

final class CargoAudioTracksTests: XCTestCase {
    func testLabelNamesTheLanguageAndTheTitle() {
        XCTAssertEqual(
            CargoAudioTracks.label(language: "eng", title: "Commentary", codec: "ac3", channels: 2),
            "English · Commentary"
        )
    }

    func testLabelFallsBackToTheFormat() {
        XCTAssertEqual(
            CargoAudioTracks.label(language: "fre", title: nil, codec: "eac3", channels: 6),
            "French · Dolby Digital Plus 5.1"
        )
        // A title that only repeats the language says nothing more.
        XCTAssertEqual(
            CargoAudioTracks.label(language: "eng", title: "English", codec: "aac", channels: 2),
            "English · AAC 2.0"
        )
    }

    func testLabelWithoutALanguage() {
        XCTAssertEqual(CargoAudioTracks.label(language: "und", title: nil, codec: "dts", channels: nil), "DTS")
        XCTAssertEqual(CargoAudioTracks.label(language: nil, title: nil, codec: nil, channels: nil), "Unknown audio")
    }
}
