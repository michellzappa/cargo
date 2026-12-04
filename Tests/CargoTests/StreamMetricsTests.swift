import XCTest
@testable import Cargo

final class StreamMetricsTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func info(_ client: String = "Living Room") -> CargoStreamInfo {
        CargoStreamInfo(
            title: "Dune: Part Two", client: client, mode: .transcode,
            sourceWidth: 3840, sourceHeight: 2160, videoCodec: "hevc", sourceBitsPerSecond: 18_300_000
        )
    }

    func testRateWindowAveragesLastFiveSeconds() {
        var window = CargoRateWindow()
        window.add(1_000_000, at: t0)
        window.add(1_000_000, at: t0.addingTimeInterval(4))
        // 2 MB over the 5 s window = 3.2 Mbps.
        XCTAssertEqual(window.bitsPerSecond(now: t0.addingTimeInterval(4), since: t0.addingTimeInterval(-60)), 3_200_000, accuracy: 1)
        // The first entry leaves the window.
        XCTAssertEqual(window.bitsPerSecond(now: t0.addingTimeInterval(6), since: t0.addingTimeInterval(-60)), 1_600_000, accuracy: 1)
    }

    func testRateOfYoungStreamUsesItsAgeWithOneSecondFloor() {
        var window = CargoRateWindow()
        window.add(500_000, at: t0)
        XCTAssertEqual(window.bitsPerSecond(now: t0, since: t0), 4_000_000, accuracy: 1)
        XCTAssertEqual(window.bitsPerSecond(now: t0.addingTimeInterval(2), since: t0), 2_000_000, accuracy: 1)
    }

    func testSegmentsOfOneSessionShareOneStream() {
        var tracker = CargoStreamTracker()
        tracker.register(session: "s1", info: info(), now: t0)
        for index in 0..<3 {
            let now = t0.addingTimeInterval(Double(index) * 4)
            let key = tracker.begin(session: "s1", remote: "100.1.1.1", now: now)
            tracker.add(bytes: 1_000_000, key: key, now: now)
            tracker.end(key: key, now: now)
        }
        let streams = tracker.snapshots(now: t0.addingTimeInterval(9))
        XCTAssertEqual(streams.count, 1)
        XCTAssertEqual(streams[0].bytesSent, 3_000_000)
        XCTAssertEqual(streams[0].info.client, "Living Room")
    }

    func testStreamExpiresAfterIdleLimitButNotWhileARequestIsOpen() {
        var tracker = CargoStreamTracker()
        tracker.register(session: "s1", info: info(), now: t0)
        let key = tracker.begin(session: "s1", remote: nil, now: t0)
        tracker.add(bytes: 1000, key: key, now: t0)
        XCTAssertEqual(tracker.snapshots(now: t0.addingTimeInterval(60)).count, 1)
        tracker.end(key: key, now: t0.addingTimeInterval(60))
        XCTAssertEqual(tracker.snapshots(now: t0.addingTimeInterval(74)).count, 1)
        XCTAssertEqual(tracker.snapshots(now: t0.addingTimeInterval(76)).count, 0)
    }

    func testUnknownSessionFallsBackToRemoteAddress() {
        var tracker = CargoStreamTracker()
        let key = tracker.begin(session: "unknown", remote: "100.64.0.9", now: t0)
        tracker.add(bytes: 10, key: key, now: t0)
        let stream = tracker.snapshots(now: t0).first
        XCTAssertEqual(stream?.info.client, "100.64.0.9")
        XCTAssertEqual(stream?.info.title, "Unknown title")
    }

    func testSummaryLine() {
        let snapshot = CargoStreamSnapshot(
            id: "s1", info: info(), startedAt: t0, idleSeconds: 0, bytesSent: 1, rateBitsPerSecond: 4_200_000
        )
        XCTAssertEqual(
            snapshot.summary,
            "Living Room · Dune: Part Two · Transcode to HLS · 4.2 Mbps now · source 2160p HEVC 18.3 Mbps"
        )
        XCTAssertEqual(CargoStreamSnapshot.rate(640_000), "640 kbps")
    }

    func testMetricsKeepTransferCounts() {
        let metrics = CargoStreamMetrics()
        metrics.register(session: "s1", info: info(), now: t0)
        let key = metrics.beginTransfer(session: "s1", now: t0)
        metrics.recordBytes(2_000_000, stream: key, now: t0)
        XCTAssertEqual(metrics.snapshot().activeTransfers, 1)
        XCTAssertEqual(metrics.streams(now: t0).count, 1)
        metrics.endTransfer(bytes: 2_000_000, duration: .seconds(1), completed: true, stream: key, now: t0)
        XCTAssertEqual(metrics.snapshot().activeTransfers, 0)
        XCTAssertEqual(metrics.snapshot().completedTransfers, 1)
    }

    func testCPUPercentIsShareOfWholeMac() {
        // 2 CPU seconds in 4 s of wall time on 10 cores = 5 %.
        XCTAssertEqual(CargoCPUShare.percent(cpuSeconds: 2, wallSeconds: 4, cores: 10), 5, accuracy: 1e-9)
        let before = CargoProcessCPUCounters(selfSeconds: 10, childSeconds: 100)
        let after = CargoProcessCPUCounters(selfSeconds: 11, childSeconds: 103)
        let share = CargoCPUShare.between(before, after, wallSeconds: 2, cores: 10)
        XCTAssertEqual(share.cargoPercent, 20, accuracy: 1e-9)
        XCTAssertEqual(share.childPercent, 15, accuracy: 1e-9)
        // A counter that drops reads as zero, not as negative CPU.
        let drop = CargoCPUShare.between(after, before, wallSeconds: 2, cores: 10)
        XCTAssertEqual(drop.cargoPercent, 0)
        XCTAssertEqual(CargoCPUShare.percent(cpuSeconds: 1, wallSeconds: 0, cores: 10), 0)
    }

    func testProcessCountersAreReadable() {
        let counters = CargoProcessCPUCounters.read()
        XCTAssertGreaterThan(counters.selfSeconds, 0)
        XCTAssertGreaterThanOrEqual(counters.childSeconds, 0)
    }
}
