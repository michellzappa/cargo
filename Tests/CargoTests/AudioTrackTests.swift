import XCTest
@testable import Cargo

final class AudioTrackTests: XCTestCase {
    private var probe: TheaterMediaProbe {
        TheaterMediaProbe(
            durationSeconds: 60, fileSizeBytes: 1, containerFormat: "mkv", videoCodec: "h264",
            audioCodec: "eac3", audioChannels: 8, width: 1920, height: 1080, embeddedSubtitles: [],
            audioStreams: [
                TheaterAudioStream(codec: "eac3", channels: 8, profile: nil, language: "eng", title: nil),
                TheaterAudioStream(codec: "ac3", channels: 2, profile: nil, language: "eng", title: "Commentary")
            ]
        )
    }

    func testAnotherTrackBringsItsOwnFacts() {
        let selected = probe.selectingAudio(1)
        XCTAssertEqual(selected.audioStreamIndex, 1)
        XCTAssertEqual(selected.audioCodec, "ac3")
        XCTAssertEqual(selected.audioChannels, 2)
    }

    func testAnUnknownTrackKeepsTheFirst() {
        XCTAssertEqual(probe.selectingAudio(nil), probe)
        XCTAssertEqual(probe.selectingAudio(7), probe)
        XCTAssertEqual(probe.selectingAudio(-1), probe)
    }
}
