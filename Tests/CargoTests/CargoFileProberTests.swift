import CargoRemoteKit
import Foundation
import XCTest
@testable import Cargo

/// The format the file health probe reads from ffprobe JSON (#531).
final class CargoFileProberTests: XCTestCase {
    private func probe(_ json: String) -> CargoFileProbe {
        CargoFileProber.parse(ffprobeJSON: Data(json.utf8))
    }

    func testHEVCDolbyVisionWithDefaultEAC3() {
        let result = probe("""
        {"format": {"duration": "7200.5"},
         "streams": [
          {"index": 0, "codec_type": "video", "codec_name": "hevc", "width": 3840, "height": 1600,
           "pix_fmt": "yuv420p10le", "profile": "Main 10", "color_transfer": "smpte2084",
           "side_data_list": [{"side_data_type": "DOVI configuration record", "dv_profile": 8, "dv_level": 6,
                               "dv_bl_signal_compatibility_id": 1}]},
          {"index": 1, "codec_type": "audio", "codec_name": "aac", "channels": 2, "disposition": {"default": 0},
           "tags": {"language": "eng"}},
          {"index": 2, "codec_type": "audio", "codec_name": "eac3", "channels": 6, "disposition": {"default": 1},
           "tags": {"language": "eng"}},
          {"index": 3, "codec_type": "subtitle", "codec_name": "subrip", "tags": {"language": "por"}}
         ]}
        """)
        XCTAssertTrue(result.readable)
        XCTAssertEqual(result.videoStreams, 1)
        XCTAssertEqual(result.audioLanguages, ["eng", "eng"])
        XCTAssertEqual(result.format, CargoMediaFormat(
            width: 3840, height: 1600, videoCodec: "hevc", bitDepth: 10, dynamicRange: .dolbyVision,
            dolbyVisionProfile: 8, audioCodec: "eac3", audioChannels: 6
        ))
        XCTAssertEqual(result.format?.line, "4K · HEVC · Dolby Vision · Dolby Digital Plus 5.1")
    }

    func testH264WithAACAndACoverPicture() {
        let result = probe("""
        {"format": {"duration": "5400"},
         "streams": [
          {"index": 0, "codec_type": "video", "codec_name": "mjpeg", "width": 600, "height": 900,
           "disposition": {"attached_pic": 1}},
          {"index": 1, "codec_type": "video", "codec_name": "h264", "width": 1920, "height": 800,
           "pix_fmt": "yuv420p", "color_transfer": "bt709", "disposition": {"attached_pic": 0}},
          {"index": 2, "codec_type": "audio", "codec_name": "aac", "channels": 2}
         ]}
        """)
        XCTAssertEqual(result.videoStreams, 1)
        XCTAssertEqual(result.format, CargoMediaFormat(
            width: 1920, height: 800, videoCodec: "h264", bitDepth: 8, dynamicRange: .sdr,
            audioCodec: "aac", audioChannels: 2
        ))
        XCTAssertEqual(result.format?.line, "1080p · H.264 · AAC 2.0")
    }

    func testAFileWithNoStreamsHasNoFormat() {
        XCTAssertNil(probe(#"{"format": {"duration": "10"}, "streams": []}"#).format)
        XCTAssertNil(probe("not json").format)
    }

    func testAnOldProbeDecodesWithoutFormatAndIsProbedAgain() throws {
        let json = #"{"readable":true,"durationSeconds":60,"videoStreams":1,"audioLanguages":["en"],"subtitleLanguages":[]}"#
        let old = try JSONDecoder().decode(CargoFileProbe.self, from: Data(json.utf8))
        XCTAssertNil(old.format)
        XCTAssertTrue(CargoCoordinator.needsFormatProbe(old))
        XCTAssertFalse(CargoCoordinator.needsFormatProbe(.unreadable))
        var filled = old
        filled.format = CargoMediaFormat(videoCodec: "h264")
        XCTAssertFalse(CargoCoordinator.needsFormatProbe(filled))
    }
}
