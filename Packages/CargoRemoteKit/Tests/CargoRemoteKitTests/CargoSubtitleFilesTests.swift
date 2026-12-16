import XCTest
@testable import CargoRemoteKit

final class CargoSubtitleFilesTests: XCTestCase {
    private let video = "Obsession (2026)"

    private func belongs(_ subtitle: String, _ others: [String] = ["Digger (2026)"]) -> Bool {
        CargoSubtitleFiles.belongs(subtitle: subtitle, toVideo: video, otherVideos: others)
    }

    func testNamesThatStartWithTheVideoNameBelong() {
        XCTAssertTrue(belongs("Obsession (2026)"))
        XCTAssertTrue(belongs("obsession (2026).en"))
        XCTAssertTrue(belongs("Obsession (2026) - SDH"))
        XCTAssertTrue(belongs("Obsession (2026)_por"))
        XCTAssertFalse(belongs("Obsession (2026)x"))
        XCTAssertFalse(belongs("Digger (2026)"))
    }

    func testACloserVideoNameTakesTheFile() {
        XCTAssertFalse(CargoSubtitleFiles.belongs(subtitle: "Alien.3.en", toVideo: "Alien", otherVideos: ["Alien.3"]))
        XCTAssertTrue(CargoSubtitleFiles.belongs(subtitle: "Alien.en", toVideo: "Alien", otherVideos: ["Alien.3"]))
    }

    func testEpisodeCodeMatchesAReleaseName() {
        let episode = "Mare Of Easttown - S01E02"
        XCTAssertTrue(CargoSubtitleFiles.belongs(
            subtitle: "Mare.of.Easttown.s01e02.1080p.eng", toVideo: episode, otherVideos: ["Mare Of Easttown - S01E03"]
        ))
        XCTAssertFalse(CargoSubtitleFiles.belongs(
            subtitle: "Mare.of.Easttown.S01E03.1080p", toVideo: episode, otherVideos: []
        ))
    }

    func testTheOnlyVideoOfAFolderTakesEveryFile() {
        XCTAssertTrue(belongs("2_English", []))
        XCTAssertFalse(belongs("2_English"))
    }

    private func describe(_ subtitle: String) -> String {
        CargoSubtitleFiles.languageLabel(CargoSubtitleFiles.describe(subtitle: subtitle, video: video))
    }

    func testLabels() {
        XCTAssertEqual(describe("Obsession (2026)"), "English")
        XCTAssertEqual(describe("Obsession (2026).en"), "English")
        XCTAssertEqual(describe("Obsession (2026).eng.sdh"), "English SDH")
        XCTAssertEqual(describe("Obsession (2026).en.hi"), "English SDH")
        XCTAssertEqual(describe("Obsession (2026).hi"), "Hindi")
        XCTAssertEqual(describe("Obsession (2026).nl.forced"), "Dutch Forced")
        XCTAssertEqual(describe("Obsession (2026).pt-br"), "Portuguese (Brazil)")
        XCTAssertEqual(describe("Obsession (2026).en.Obsession.2026.No.It.WEB"), "English")
        XCTAssertEqual(describe("Obsession (2026).commentary"), "Unknown language")
        XCTAssertEqual(describe("2_English"), "English")
    }

    func testNamesAreUniqueAndHaveNoQuote() {
        XCTAssertEqual(
            CargoSubtitleFiles.uniqueNames(["English · in video", "English · in video", "a \"b\""]),
            ["English · in video", "English · in video (2)", "a 'b'"]
        )
    }

    func testDownloadNames() {
        XCTAssertEqual(
            CargoSubtitleFiles.downloadName(
                forMediaFile: "Obsession (2026).mkv", language: "EN", releaseName: "Obsession.2026.1080p/WEB-DL",
                hearingImpaired: false, fileID: 7
            ),
            "Obsession (2026).en.Obsession.2026.1080p WEB-DL.srt"
        )
        XCTAssertEqual(
            CargoSubtitleFiles.downloadName(
                forMediaFile: "Movie.mp4", language: "en", releaseName: nil, hearingImpaired: true, fileID: 7
            ),
            "Movie.en.sdh.7.srt"
        )
        XCTAssertNil(CargoSubtitleFiles.downloadName(
            forMediaFile: "Movie.mp4", language: "../en", releaseName: "x", hearingImpaired: false, fileID: 1
        ))
    }
}
