import XCTest
@testable import CargoRemoteKit

final class CargoSegmentCutTests: XCTestCase {
    /// ffmpeg's two rules for copied packets (fftools `of_streamcopy`): a
    /// segment keeps a packet when `seek <= start` and `start - seek < length`.
    /// Matroska times are whole milliseconds, and ffmpeg rounds the seek to
    /// the stream time base (half away from zero) before it compares.
    private func keeps(_ cut: CargoSegmentCut, packetMillis: Int) -> Bool {
        let seekMillis = Int((cut.seek * 1000).rounded(.toNearestOrAwayFromZero))
        let relativeMicros = (packetMillis - seekMillis) * 1000
        let lengthMicros = Int((cut.length * 1_000_000).rounded())
        return relativeMicros >= 0 && relativeMicros < lengthMicros
    }

    private func cuts(keyframes: [Double], duration: Double, audioFrame: Double) -> [CargoSegmentCut] {
        keyframes.indices.map { i in
            let next = i + 1 < keyframes.count ? keyframes[i + 1] : nil
            return CargoSegmentCut(
                keyframe: keyframes[i],
                nextKeyframe: next,
                mediaLength: (next ?? duration) - keyframes[i],
                videoPackets: next == nil ? nil : 100,
                audioFrame: audioFrame
            )
        }
    }

    func testEdgeLiesHalfAPacketBeforeTheKeyframeOnAHalfMillisecond() {
        XCTAssertEqual(CargoSegmentCut.edge(before: 6.5, audioFrame: 0.032), 6.4835, accuracy: 1e-9)
        XCTAssertEqual(CargoSegmentCut.edge(before: 3419.729, audioFrame: 0.0213), 3419.7175, accuracy: 1e-9)
        // Encoded audio: the decoder trims it to the keyframe.
        XCTAssertEqual(CargoSegmentCut.edge(before: 12.345, audioFrame: 0), 12.345)
        // Never before the file start.
        XCTAssertEqual(CargoSegmentCut.edge(before: 0, audioFrame: 0.032), 0)
        XCTAssertEqual(CargoSegmentCut.edge(before: 0.01, audioFrame: 0.032), 0)
    }

    func testEachSegmentEndsWhereTheNextStarts() {
        let frames = [0.032, 1024.0 / 48000, 1152.0 / 48000]
        for frame in frames {
            let list = cuts(keyframes: [0, 6.006, 12.012, 17.851, 3419.729, 3425.235], duration: 3431, audioFrame: frame)
            for (a, b) in zip(list, list.dropFirst()) where a.videoPacketLimit != nil {
                XCTAssertEqual(a.seek + a.length, b.seek, accuracy: 1e-9)
            }
        }
    }

    /// Every audio packet of a Matroska file lands in exactly one segment,
    /// across a two-hour file, for AAC (21.333 ms) and AC-3 (32 ms) phases.
    func testNoAudioPacketIsLostOrDoubled() {
        var keyframes: [Double] = [0]
        var t = 0.0
        var step = 0
        while t < 7200 {
            // Uneven GOPs on the 1 ms grid of Matroska, at 23.976 fps.
            step += 1
            t += Double(96 + (step * 37) % 101) * 1001 / 24000
            keyframes.append((t * 1000).rounded() / 1000)
        }
        for (frameMillis, frame) in [(1024.0 / 48.0, 0.0213), (32.0, 0.032)] {
            let list = cuts(keyframes: keyframes, duration: t + 5, audioFrame: frame)
            var packet = 0.0
            var current = 0
            while packet < t * 1000 {
                let millis = Int(packet.rounded())
                while current + 1 < list.count, list[current + 1].seek * 1000 <= packet { current += 1 }
                let near = list[max(0, current - 1)...min(list.count - 1, current + 1)]
                let owners = near.filter { keeps($0, packetMillis: millis) }.count
                XCTAssertEqual(owners, 1, "audio packet at \(millis) ms is in \(owners) segments")
                if owners != 1 { return }
                packet += frameMillis
            }
        }
    }

    /// Apocalypto (2006): key frames at 0, 3.086 and 13.513 s, the first AC-3
    /// packet at 12.405 s. Segment 0 has no audio packet, so the init segment
    /// comes from segment 1 (cargo#491).
    func testInitComesFromTheFirstRunWithAnAudioPacket() {
        let list = cuts(keyframes: [0, 3.086, 13.513, 25.734], duration: 8300, audioFrame: 0.032)
        XCTAssertFalse(list[0].reaches(audioStart: 12.405))
        XCTAssertTrue(list[1].reaches(audioStart: 12.405))
        XCTAssertEqual(CargoSegmentCut.firstRun(reaching: 12.405, in: list), 1)
        // The run that reaches the first packet keeps it, by ffmpeg's rule.
        XCTAssertTrue(keeps(list[1], packetMillis: 12_405))
        XCTAssertFalse(keeps(list[0], packetMillis: 12_405))
        // Audio from 0 s: segment 0 holds the init, as before.
        XCTAssertEqual(CargoSegmentCut.firstRun(reaching: 0, in: list), 0)
        // A packet just before an edge belongs to the earlier run, and that run
        // reaches it. The edge before 13.513 is 13.4965.
        XCTAssertEqual(CargoSegmentCut.firstRun(reaching: 13.496, in: list), 1)
        XCTAssertEqual(CargoSegmentCut.firstRun(reaching: 13.497, in: list), 2)
        // The last run reaches every packet up to the end of the file.
        XCTAssertEqual(CargoSegmentCut.firstRun(reaching: 8000, in: list), 3)
        XCTAssertNil(CargoSegmentCut.firstRun(reaching: 9000, in: list))
    }

    func testVideoLimitIsABitstreamFilterAndTheLastSegmentHasNone() {
        let list = cuts(keyframes: [0, 6.5, 13], duration: 20, audioFrame: 0.032)
        XCTAssertEqual(list[1].videoPacketLimit, 100)
        // No comma: the filter joins another one in the same -bsf:v list.
        XCTAssertEqual(list[1].videoLimitFilter, "noise=drop=trunc(n/100)")
        XCTAssertNil(list[2].videoPacketLimit)
        XCTAssertNil(list[2].videoLimitFilter)
        // The last segment keeps the audio up to the end of the file.
        XCTAssertGreaterThan(list[2].seek + list[2].length, 20)
    }
}
