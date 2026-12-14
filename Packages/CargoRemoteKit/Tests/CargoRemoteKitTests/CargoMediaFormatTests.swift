import XCTest
@testable import CargoRemoteKit

final class CargoMediaFormatTests: XCTestCase {
    func testResolutionLabelReadsWidthAndHeight() {
        XCTAssertEqual(CargoMediaFormat.resolutionLabel(width: 3840, height: 1600), "4K")
        XCTAssertEqual(CargoMediaFormat.resolutionLabel(width: 3840, height: 2160), "4K")
        XCTAssertEqual(CargoMediaFormat.resolutionLabel(width: 1920, height: 800), "1080p")
        XCTAssertEqual(CargoMediaFormat.resolutionLabel(width: 1920, height: 1080), "1080p")
        XCTAssertEqual(CargoMediaFormat.resolutionLabel(width: 1280, height: 536), "720p")
        XCTAssertEqual(CargoMediaFormat.resolutionLabel(width: 720, height: 480), "480p")
        XCTAssertEqual(CargoMediaFormat.resolutionLabel(width: nil, height: 2160), "4K")
        XCTAssertEqual(CargoMediaFormat.resolutionLabel(width: nil, height: 576), "576p")
        XCTAssertNil(CargoMediaFormat.resolutionLabel(width: nil, height: nil))
    }

    func testCodecNames() {
        XCTAssertEqual(CargoMediaFormat.videoCodecName("h264"), "H.264")
        XCTAssertEqual(CargoMediaFormat.videoCodecName("hevc"), "HEVC")
        XCTAssertEqual(CargoMediaFormat.videoCodecName("av1"), "AV1")
        XCTAssertEqual(CargoMediaFormat.videoCodecName("vp9"), "VP9")
        XCTAssertEqual(CargoMediaFormat.videoCodecName("mpeg4"), "MPEG4")
        XCTAssertEqual(CargoMediaFormat.audioCodecName("aac"), "AAC")
        XCTAssertEqual(CargoMediaFormat.audioCodecName("ac3"), "Dolby Digital")
        XCTAssertEqual(CargoMediaFormat.audioCodecName("eac3"), "Dolby Digital Plus")
        XCTAssertEqual(CargoMediaFormat.audioCodecName("truehd"), "TrueHD")
        XCTAssertEqual(CargoMediaFormat.audioCodecName("dts"), "DTS")
        XCTAssertEqual(CargoMediaFormat.audioCodecName("flac"), "FLAC")
    }

    func testRangeNamesSkipSDR() {
        XCTAssertEqual(CargoMediaFormat.rangeName(.dolbyVision), "Dolby Vision")
        XCTAssertEqual(CargoMediaFormat.rangeName(.hdr10), "HDR10")
        XCTAssertEqual(CargoMediaFormat.rangeName(.hlg), "HLG")
        XCTAssertNil(CargoMediaFormat.rangeName(.sdr))
        XCTAssertNil(CargoMediaFormat.rangeName(nil))
        XCTAssertEqual(CargoDynamicRange.from(colorTransfer: "smpte2084", hasDolbyVision: true), .dolbyVision)
        XCTAssertEqual(CargoDynamicRange.from(colorTransfer: "smpte2084", hasDolbyVision: false), .hdr10)
        XCTAssertEqual(CargoDynamicRange.from(colorTransfer: "arib-std-b67", hasDolbyVision: false), .hlg)
        XCTAssertEqual(CargoDynamicRange.from(colorTransfer: "bt709", hasDolbyVision: false), .sdr)
        XCTAssertEqual(CargoDynamicRange.from(colorTransfer: nil, hasDolbyVision: false), .sdr)
    }

    func testChannelLayouts() {
        XCTAssertEqual(CargoMediaFormat.channelLayout(1), "1.0")
        XCTAssertEqual(CargoMediaFormat.channelLayout(2), "2.0")
        XCTAssertEqual(CargoMediaFormat.channelLayout(6), "5.1")
        XCTAssertEqual(CargoMediaFormat.channelLayout(8), "7.1")
        XCTAssertNil(CargoMediaFormat.channelLayout(nil))
        XCTAssertNil(CargoMediaFormat.channelLayout(0))
    }

    func testLineJoinsTheKnownParts() {
        let dolbyVision = CargoMediaFormat(
            width: 3840, height: 1600, videoCodec: "hevc", bitDepth: 10, dynamicRange: .dolbyVision,
            dolbyVisionProfile: 8, audioCodec: "eac3", audioChannels: 6
        )
        XCTAssertEqual(dolbyVision.line, "4K · HEVC · Dolby Vision · Dolby Digital Plus 5.1")
        let plain = CargoMediaFormat(width: 1920, height: 1080, videoCodec: "h264", dynamicRange: .sdr, audioCodec: "aac", audioChannels: 2)
        XCTAssertEqual(plain.line, "1080p · H.264 · AAC 2.0")
        XCTAssertEqual(CargoMediaFormat(audioCodec: "truehd").line, "TrueHD")
        XCTAssertEqual(CargoMediaFormat(height: 720, dynamicRange: .hdr10).line, "720p · HDR10")
        XCTAssertNil(CargoMediaFormat().line)
        XCTAssertNil(CargoMediaFormat(dynamicRange: .sdr).line)
    }

    func testUnknownDynamicRangeDecodesAsNil() throws {
        let json = Data(#"{"width":1920,"height":1080,"videoCodec":"h264","dynamicRange":"hdr10plus","audioChannels":2}"#.utf8)
        let format = try JSONDecoder().decode(CargoMediaFormat.self, from: json)
        XCTAssertNil(format.dynamicRange)
        XCTAssertEqual(format.width, 1920)
        XCTAssertEqual(format.videoCodec, "h264")
        XCTAssertEqual(format.audioChannels, 2)

        let known = try JSONDecoder().decode(CargoMediaFormat.self, from: Data(#"{"dynamicRange":"dolbyVision"}"#.utf8))
        XCTAssertEqual(known.dynamicRange, .dolbyVision)
        XCTAssertEqual(try JSONDecoder().decode(CargoMediaFormat.self, from: Data("{}".utf8)), CargoMediaFormat())
    }

    func testRoundTrip() throws {
        let format = CargoMediaFormat(
            width: 3840, height: 2160, videoCodec: "hevc", bitDepth: 10, dynamicRange: .hlg,
            dolbyVisionProfile: nil, audioCodec: "ac3", audioChannels: 6
        )
        XCTAssertEqual(try JSONDecoder().decode(CargoMediaFormat.self, from: JSONEncoder().encode(format)), format)
    }
}
