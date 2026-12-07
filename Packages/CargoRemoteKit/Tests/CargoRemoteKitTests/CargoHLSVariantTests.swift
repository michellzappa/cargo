import XCTest
@testable import CargoRemoteKit

final class CargoHLSVariantTests: XCTestCase {
    private func hevc(
        profile: String? = "Main 10", level: Int? = 153, transfer: String? = "smpte2084",
        dv: Int? = nil, dvLevel: Int? = 6, dvCompat: Int? = nil, audio: String? = "eac3"
    ) -> CargoMediaFacts {
        CargoMediaFacts(
            container: "mkv", videoCodec: "hevc", videoBitDepth: 10, dolbyVisionProfile: dv,
            audioCodec: audio, audioChannels: 6, videoProfile: profile, videoLevel: level,
            videoTransfer: transfer, dolbyVisionLevel: dv == nil ? nil : dvLevel, dolbyVisionCompatibility: dvCompat
        )
    }

    private func h264(profile: String? = "High", level: Int? = 41, audio: String? = "aac", audioProfile: String? = "LC") -> CargoMediaFacts {
        CargoMediaFacts(
            container: "mkv", videoCodec: "h264", audioCodec: audio, audioChannels: 2,
            videoProfile: profile, videoLevel: level, audioProfile: audioProfile
        )
    }

    func testH264Copy() {
        let variant = CargoHLSVariant.make(h264(), video: .copyH264, audio: .copy)
        XCTAssertEqual(variant.codecs, ["avc1.640029", "mp4a.40.2"])
        XCTAssertEqual(variant.videoRange, "SDR")
        XCTAssertEqual(variant.streamInfAttributes, #",CODECS="avc1.640029,mp4a.40.2",VIDEO-RANGE=SDR"#)
        XCTAssertEqual(CargoHLSVariant.make(h264(profile: "Main", level: 31), video: .copyH264, audio: .copy).codecs.first, "avc1.4D401F")
        XCTAssertEqual(CargoHLSVariant.make(h264(audio: "ac3"), video: .copyH264, audio: .copy).codecs.last, "ac-3")
        XCTAssertEqual(CargoHLSVariant.make(h264(audio: "mp3"), video: .copyH264, audio: .copy).codecs.last, "mp4a.40.34")
        XCTAssertEqual(CargoHLSVariant.make(h264(audioProfile: "HE-AAC"), video: .copyH264, audio: .copy).codecs.last, "mp4a.40.5")
        XCTAssertEqual(CargoHLSVariant.make(h264(audio: "dts"), video: .copyH264, audio: .aacStereo).codecs.last, "mp4a.40.2")
        XCTAssertEqual(CargoHLSVariant.make(h264(audio: nil), video: .copyH264, audio: .copy).codecs, ["avc1.640029"])
    }

    func testUnknownCodecLeavesCodecsOut() {
        let noLevel = CargoHLSVariant.make(h264(level: nil), video: .copyH264, audio: .copy)
        XCTAssertEqual(noLevel.codecs, [])
        XCTAssertEqual(noLevel.streamInfAttributes, ",VIDEO-RANGE=SDR")
        XCTAssertEqual(CargoHLSVariant.make(h264(audio: "truehd"), video: .copyH264, audio: .copy).codecs, [])
        XCTAssertEqual(CargoHLSVariant.make(hevc(profile: "Rext"), video: .copyHEVC(tag: "hvc1", dolbyVision: false), audio: .copy).codecs, [])
    }

    func testHEVCCopy() {
        let ten = CargoHLSVariant.make(hevc(), video: .copyHEVC(tag: "hvc1", dolbyVision: false), audio: .copy)
        XCTAssertEqual(ten.codecs, ["hvc1.2.4.L153.B0", "ec-3"])
        XCTAssertEqual(ten.videoRange, "PQ")
        XCTAssertNil(ten.supplementalCodecs)
        let eight = CargoHLSVariant.make(
            hevc(profile: "Main", level: 120, transfer: "bt709"), video: .copyHEVC(tag: "hvc1", dolbyVision: false), audio: .aacStereo
        )
        XCTAssertEqual(eight.codecs, ["hvc1.1.6.L120.B0", "mp4a.40.2"])
        XCTAssertEqual(eight.videoRange, "SDR")
        let hlg = CargoHLSVariant.make(hevc(transfer: "arib-std-b67"), video: .copyHEVC(tag: "hvc1", dolbyVision: false), audio: .copy)
        XCTAssertEqual(hlg.videoRange, "HLG")
    }

    func testDolbyVisionProfileFive() {
        let variant = CargoHLSVariant.make(
            hevc(transfer: nil, dv: 5, dvCompat: 0), video: .copyHEVC(tag: "dvh1", dolbyVision: true), audio: .copy
        )
        XCTAssertEqual(variant.codecs, ["dvh1.05.06", "ec-3"])
        XCTAssertNil(variant.supplementalCodecs)
        XCTAssertEqual(variant.videoRange, "PQ")
        XCTAssertEqual(variant.streamInfAttributes, #",CODECS="dvh1.05.06,ec-3",VIDEO-RANGE=PQ"#)
    }

    func testDolbyVisionProfileEightKeepsItsBaseLayer() {
        let pq = CargoHLSVariant.make(hevc(dv: 8, dvCompat: 1), video: .copyHEVC(tag: "hvc1", dolbyVision: true), audio: .copy)
        XCTAssertEqual(pq.codecs, ["hvc1.2.4.L153.B0", "ec-3"])
        XCTAssertEqual(pq.supplementalCodecs, "dvh1.08.06/db1p")
        XCTAssertEqual(pq.videoRange, "PQ")
        XCTAssertEqual(
            pq.streamInfAttributes,
            #",CODECS="hvc1.2.4.L153.B0,ec-3",SUPPLEMENTAL-CODECS="dvh1.08.06/db1p",VIDEO-RANGE=PQ"#
        )
        let hlg = CargoHLSVariant.make(
            hevc(transfer: "arib-std-b67", dv: 8, dvCompat: 4), video: .copyHEVC(tag: "hvc1", dolbyVision: true), audio: .copy
        )
        XCTAssertEqual(hlg.supplementalCodecs, "dvh1.08.06/db4h")
        XCTAssertEqual(hlg.videoRange, "HLG")
        // Copied without the record: HDR10 only.
        let plain = CargoHLSVariant.make(hevc(dv: 8, dvCompat: 1), video: .copyHEVC(tag: "hvc1", dolbyVision: false), audio: .copy)
        XCTAssertNil(plain.supplementalCodecs)
        XCTAssertEqual(plain.codecs.first, "hvc1.2.4.L153.B0")
    }

    func testTranscode() {
        let hd = CargoHLSVariant.make(hevc(transfer: "bt709", audio: "dts"), video: .transcodeH264(height: 1080), audio: .aacStereo)
        XCTAssertEqual(hd.codecs, ["avc1.64002A", "mp4a.40.2"])
        XCTAssertEqual(hd.videoRange, "SDR")
        // ffmpeg keeps the source color tags.
        let uhd = CargoHLSVariant.make(hevc(), video: .transcodeH264(height: 2160), audio: .aacStereo)
        XCTAssertEqual(uhd.codecs.first, "avc1.640034")
        XCTAssertEqual(uhd.videoRange, "PQ")
        XCTAssertEqual(CargoHLSVariant.make(h264(), video: .transcodeH264(height: 720), audio: .copy).codecs.first, "avc1.64001F")
    }
}
