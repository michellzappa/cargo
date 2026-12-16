import XCTest
@testable import CargoRemoteKit

final class CargoStreamPlanTests: XCTestCase {
    private let apple = CargoPlaybackCapabilities.appleDevice
    private let eightBitOnly = CargoPlaybackCapabilities(hevc: true, hevcMain10: false, dolbyDigital: false)

    private func facts(
        _ container: String, _ video: String?, tag: String? = nil, depth: Int? = 8, dv: Int? = nil,
        dvCompat: Int? = nil, audio: String? = "aac", channels: Int? = 2
    ) -> CargoMediaFacts {
        CargoMediaFacts(
            container: container, videoCodec: video, videoCodecTag: tag, videoBitDepth: depth,
            dolbyVisionProfile: dv, audioCodec: audio, audioChannels: channels,
            dolbyVisionLevel: dv == nil ? nil : 6, dolbyVisionCompatibility: dvCompat ?? (dv == 5 ? 0 : dv == nil ? nil : 1)
        )
    }

    private let noDolbyVision = CargoPlaybackCapabilities(hevc: true, hevcMain10: true, dolbyDigital: true)

    private func plan(_ facts: CargoMediaFacts, _ caps: CargoPlaybackCapabilities?, sidecar: Bool = false, ffmpeg: Bool = true) -> CargoStreamPlan? {
        CargoStreamPlan.decide(facts, capabilities: caps, hasSidecarSubtitles: sidecar, ffmpegAvailable: ffmpeg)
    }

    // MARK: - Older clients keep the rules from before cargo#433

    func testOlderClientCopiesOnlyH264() {
        XCTAssertEqual(plan(facts("mp4", "h264"), nil)?.video, .direct)
        XCTAssertEqual(plan(facts("mkv", "h264"), nil)?.video, .copyTS)
        XCTAssertEqual(plan(facts("mkv", "hevc"), nil)?.video, .transcode)
        XCTAssertEqual(plan(facts("mp4", "hevc", tag: "hvc1"), nil)?.video, .transcode)
        XCTAssertEqual(plan(facts("mkv", "av1"), nil)?.video, .transcode)
        // AC3 in an MP4 goes through HLS for an older client.
        XCTAssertEqual(plan(facts("mp4", "h264", audio: "ac3"), nil)?.video, .copyTS)
        XCTAssertEqual(plan(facts("mp4", "h264", audio: "eac3"), nil)?.video, .copyTS)
        XCTAssertEqual(plan(facts("mp4", "h264", audio: "mp3"), nil)?.video, .direct)
        XCTAssertEqual(plan(facts("mp4", "h264", audio: "dts"), nil)?.video, .copyTS)
    }

    func testFieldCodedH264IsConvertedAndAFlaggedProgressiveFileIsNot() {
        XCTAssertTrue(CargoMediaFacts.isFieldCoded(fieldOrder: "tt", fieldRate: "50/1", frameRate: "25/1"))
        XCTAssertFalse(CargoMediaFacts.isFieldCoded(fieldOrder: "tt", fieldRate: "25/1", frameRate: "2198425/87936"))
        XCTAssertFalse(CargoMediaFacts.isFieldCoded(fieldOrder: "progressive", fieldRate: "50/1", frameRate: "25/1"))
        XCTAssertFalse(CargoMediaFacts.isFieldCoded(fieldOrder: "tt", fieldRate: "50/1", frameRate: "0/0"))
        var broadcast = facts("ts", "h264", audio: "ac3")
        broadcast.fieldCoded = true
        XCTAssertEqual(plan(broadcast, apple)?.video, .transcode)
        XCTAssertEqual(plan(broadcast, nil)?.video, .transcode)
    }

    func testEmptyCapabilitiesMatchAnOlderClient() {
        let none = CargoPlaybackCapabilities()
        for item in [facts("mp4", "h264", audio: "ac3"), facts("mkv", "hevc"), facts("mp4", "hevc", tag: "hvc1")] {
            XCTAssertEqual(plan(item, none), plan(item, nil))
        }
    }

    // MARK: - HEVC

    func testHEVCInMKVIsCopiedIntoFragmentedMP4() {
        XCTAssertEqual(plan(facts("mkv", "hevc"), apple), CargoStreamPlan(video: .copyFMP4, audio: .copy))
        XCTAssertEqual(plan(facts("mkv", "hevc", depth: 10), apple)?.video, .copyFMP4)
        XCTAssertEqual(plan(facts("ts", "hevc"), apple)?.video, .copyFMP4)
    }

    func testHEVCInMP4PlaysDirectOnlyWithTheHvc1Tag() {
        XCTAssertEqual(plan(facts("mp4", "hevc", tag: "hvc1"), apple)?.video, .direct)
        XCTAssertEqual(plan(facts("MOV", "hevc", tag: "HVC1"), apple)?.video, .direct)
        // hev1 does not play in AVPlayer: remux to hvc1.
        XCTAssertEqual(plan(facts("mp4", "hev1-is-not-a-codec"), apple)?.video, .transcode)
        XCTAssertEqual(plan(facts("mp4", "hevc", tag: "hev1"), apple)?.video, .copyFMP4)
        XCTAssertEqual(plan(facts("mp4", "hevc", tag: nil), apple)?.video, .copyFMP4)
    }

    func testTenBitHEVCNeedsMain10() {
        XCTAssertEqual(plan(facts("mkv", "hevc", depth: 8), eightBitOnly)?.video, .copyFMP4)
        XCTAssertEqual(plan(facts("mkv", "hevc", depth: 10), eightBitOnly)?.video, .transcode)
        XCTAssertEqual(plan(facts("mp4", "hevc", tag: "hvc1", depth: 10), eightBitOnly)?.video, .transcode)
        // Unknown bit depth counts as 10-bit.
        XCTAssertEqual(plan(facts("mkv", "hevc", depth: nil), eightBitOnly)?.video, .transcode)
        XCTAssertEqual(plan(facts("mkv", "hevc", depth: nil), apple)?.video, .copyFMP4)
        // Main 10 without HEVC is not a decoder.
        let main10Only = CargoPlaybackCapabilities(hevc: false, hevcMain10: true)
        XCTAssertEqual(plan(facts("mkv", "hevc", depth: 10), main10Only)?.video, .transcode)
    }

    // MARK: - Dolby Vision (cargo#441)

    func testDolbyVisionProfileFiveCopiesOnlyForADolbyVisionClient() {
        XCTAssertEqual(
            plan(facts("mkv", "hevc", depth: 10, dv: 5, audio: "eac3", channels: 6), apple),
            CargoStreamPlan(video: .copyDolbyVision, audio: .copy)
        )
        XCTAssertEqual(plan(facts("mp4", "hevc", tag: "hvc1", depth: 10, dv: 5), apple)?.video, .copyDolbyVision)
        // A client without Dolby Vision: profile 5 has no HDR10 or SDR base layer.
        XCTAssertEqual(plan(facts("mkv", "hevc", depth: 10, dv: 5), noDolbyVision)?.video, .transcode)
        XCTAssertEqual(plan(facts("mp4", "hevc", tag: "hvc1", depth: 10, dv: 5), noDolbyVision)?.video, .transcode)
        XCTAssertEqual(plan(facts("mkv", "hevc", depth: 10, dv: 5), nil)?.video, .transcode)
        // Dolby Vision needs HEVC and Main 10 too.
        let dolbyVisionOnly = CargoPlaybackCapabilities(dolbyVision: true)
        XCTAssertEqual(plan(facts("mkv", "hevc", depth: 10, dv: 5), dolbyVisionOnly)?.video, .transcode)
        XCTAssertEqual(plan(facts("mkv", "hevc", depth: 10, dv: 5), eightBitOnly)?.video, .transcode)
    }

    func testDolbyVisionProfileEightKeepsItsRecordForADolbyVisionClient() {
        XCTAssertEqual(plan(facts("mkv", "hevc", depth: 10, dv: 8, dvCompat: 1), apple)?.video, .copyDolbyVision)
        XCTAssertEqual(plan(facts("mkv", "hevc", depth: 10, dv: 8, dvCompat: 4), apple)?.video, .copyDolbyVision)
        // Without Dolby Vision the HDR10 base layer copies as plain HEVC.
        XCTAssertEqual(plan(facts("mkv", "hevc", depth: 10, dv: 8, dvCompat: 1), noDolbyVision)?.video, .copyFMP4)
        // Profile 7 (enhancement layer) and an unknown base layer copy as plain HEVC.
        XCTAssertEqual(plan(facts("mkv", "hevc", depth: 10, dv: 7, dvCompat: 6), apple)?.video, .copyFMP4)
        XCTAssertEqual(plan(facts("mkv", "hevc", depth: 10, dv: 8, dvCompat: 0), apple)?.video, .copyFMP4)
        // An unknown Dolby Vision level gives no codec name: plain HEVC.
        var noLevel = facts("mkv", "hevc", depth: 10, dv: 8)
        noLevel.dolbyVisionLevel = nil
        XCTAssertEqual(plan(noLevel, apple)?.video, .copyFMP4)
    }

    func testDolbyVisionInMP4PlaysDirectWithTheDvh1Tag() {
        XCTAssertEqual(plan(facts("mp4", "hevc", tag: "dvh1", depth: 10, dv: 5), apple)?.video, .direct)
        XCTAssertEqual(plan(facts("mp4", "hevc", tag: "dvh1", depth: 10, dv: 8), apple)?.video, .direct)
        XCTAssertEqual(plan(facts("mp4", "hevc", tag: "hvc1", depth: 10, dv: 8), apple)?.video, .direct)
        XCTAssertEqual(plan(facts("mp4", "hevc", tag: "dvhe", depth: 10, dv: 5), apple)?.video, .copyDolbyVision)
        // A client without Dolby Vision: profile 8 is retagged hvc1, profile 5 transcodes.
        XCTAssertEqual(plan(facts("mp4", "hevc", tag: "dvh1", depth: 10, dv: 8), noDolbyVision)?.video, .copyFMP4)
        XCTAssertEqual(plan(facts("mp4", "hevc", tag: "dvh1", depth: 10, dv: 5), noDolbyVision)?.video, .transcode)
    }

    func testFragmentedMP4VideoTag() {
        let five = facts("mkv", "hevc", depth: 10, dv: 5)
        let eight = facts("mkv", "hevc", depth: 10, dv: 8)
        XCTAssertEqual(CargoStreamPlan.fmp4VideoTag(five, video: .copyDolbyVision), "dvh1")
        XCTAssertEqual(CargoStreamPlan.fmp4VideoTag(eight, video: .copyDolbyVision), "hvc1")
        XCTAssertEqual(CargoStreamPlan.fmp4VideoTag(eight, video: .copyFMP4), "hvc1")
        XCTAssertEqual(CargoStreamPlan.fmp4VideoTag(facts("mkv", "hevc"), video: .copyFMP4), "hvc1")
    }

    // MARK: - Audio

    func testDolbyDigitalInMP4PlaysDirectWhenTheClientTakesIt() {
        XCTAssertEqual(plan(facts("mp4", "h264", audio: "ac3", channels: 6), apple)?.video, .direct)
        XCTAssertEqual(plan(facts("m4v", "h264", audio: "eac3", channels: 6), apple)?.video, .direct)
        XCTAssertEqual(plan(facts("mp4", "hevc", tag: "hvc1", audio: "eac3", channels: 6), apple)?.video, .direct)
        XCTAssertEqual(plan(facts("mp4", "h264", audio: "ac3"), eightBitOnly)?.video, .copyTS)
        XCTAssertEqual(plan(facts("mp4", "h264", audio: "truehd"), apple)?.video, .copyTS)
    }

    func testFragmentedMP4Audio() {
        XCTAssertEqual(plan(facts("mkv", "hevc", audio: "aac", channels: 2), apple)?.audio, .copy)
        XCTAssertEqual(plan(facts("mkv", "hevc", audio: "aac", channels: 6), apple)?.audio, .aac)
        XCTAssertEqual(plan(facts("mkv", "hevc", audio: "ac3", channels: 6), apple)?.audio, .copy)
        XCTAssertEqual(plan(facts("mkv", "hevc", audio: "eac3", channels: 6), apple)?.audio, .copy)
        XCTAssertEqual(plan(facts("mkv", "hevc", audio: "eac3", channels: 6), eightBitOnly)?.audio, .aac)
        for codec in ["dts", "truehd", "flac", "opus", "mp3", "vorbis"] {
            XCTAssertEqual(plan(facts("mkv", "hevc", audio: codec), apple)?.audio, .aac, codec)
        }
        XCTAssertEqual(plan(facts("mkv", "hevc", audio: nil), apple)?.audio, .copy)
    }

    // MARK: - Sidecars and FFmpeg

    func testSidecarSubtitlesNeedHLS() {
        XCTAssertEqual(plan(facts("mp4", "h264"), apple, sidecar: true)?.video, .copyTS)
        XCTAssertEqual(plan(facts("mp4", "hevc", tag: "hvc1"), apple, sidecar: true)?.video, .copyFMP4)
    }

    func testWithoutFFmpegOnlyDirectPlays() {
        XCTAssertEqual(plan(facts("mp4", "h264"), nil, sidecar: true, ffmpeg: false)?.video, .direct)
        XCTAssertEqual(plan(facts("mp4", "hevc", tag: "hvc1"), apple, ffmpeg: false)?.video, .direct)
        XCTAssertNil(plan(facts("mkv", "h264"), apple, ffmpeg: false))
        XCTAssertNil(plan(facts("mp4", "hevc", tag: "hvc1"), nil, ffmpeg: false))
    }

    func testCapabilitiesDecodeMissingKeysAsFalse() throws {
        let decoded = try JSONDecoder().decode(CargoPlaybackCapabilities.self, from: Data(#"{"hevc":true}"#.utf8))
        XCTAssertEqual(decoded, CargoPlaybackCapabilities(hevc: true))
        XCTAssertFalse(decoded.dolbyVision)
        let request = try JSONDecoder().decode(
            CargoRemotePlaybackSessionRequest.self, from: Data(#"{"libraryItemID":"movie:x"}"#.utf8)
        )
        XCTAssertNil(request.capabilities)
    }
}
