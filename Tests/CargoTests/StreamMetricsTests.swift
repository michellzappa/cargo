import XCTest
import CargoRemoteKit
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

    func testEndedStreamBecomesASessionRecord() {
        var tracker = CargoStreamTracker()
        tracker.register(session: "s1", info: info(), now: t0)
        let key = tracker.begin(session: "s1", remote: nil, now: t0.addingTimeInterval(2))
        tracker.add(bytes: 500, key: key, now: t0.addingTimeInterval(3))
        tracker.end(key: key, now: t0.addingTimeInterval(3))
        let stall = CargoPlaybackHealthReport(
            playbackSessionID: "s1", platform: "tvOS", event: .stallEnd, positionSeconds: 10, bufferedSeconds: 0,
            observedBitsPerSecond: nil, indicatedBitsPerSecond: nil, stallCount: 2, stallSeconds: 4
        )
        _ = tracker.recordPlayer(stall, now: t0.addingTimeInterval(5))
        tracker.recordError(session: "s1", message: "CoreMediaErrorDomain -12971: Cannot play", now: t0.addingTimeInterval(6))
        XCTAssertEqual(tracker.snapshots(now: t0.addingTimeInterval(10)).count, 1)
        XCTAssertTrue(tracker.takeFinished().isEmpty)
        XCTAssertEqual(tracker.snapshots(now: t0.addingTimeInterval(30)).count, 0)
        let records = tracker.takeFinished()
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.startSeconds ?? -1, 3, accuracy: 0.001)
        XCTAssertEqual(records.first?.stalls, 2)
        XCTAssertEqual(records.first?.stallSeconds, 4)
        XCTAssertEqual(records.first?.errors, 1)
        XCTAssertEqual(records.first?.mode, "transcode")
        XCTAssertTrue(tracker.takeFinished().isEmpty)
    }

    /// A pause longer than the idle limit ends the stream. The stream after
    /// the pause is the same session: it must not count the pause as its start time.
    func testStreamAfterAPauseHasNoStartTime() {
        var tracker = CargoStreamTracker()
        tracker.register(session: "s1", info: info(), now: t0)
        var key = tracker.begin(session: "s1", remote: nil, now: t0.addingTimeInterval(1))
        tracker.add(bytes: 500, key: key, now: t0.addingTimeInterval(1))
        tracker.end(key: key, now: t0.addingTimeInterval(1))
        _ = tracker.snapshots(now: t0.addingTimeInterval(30))
        key = tracker.begin(session: "s1", remote: nil, now: t0.addingTimeInterval(1200))
        tracker.add(bytes: 500, key: key, now: t0.addingTimeInterval(1200))
        tracker.end(key: key, now: t0.addingTimeInterval(1200))
        _ = tracker.snapshots(now: t0.addingTimeInterval(1230))
        let records = tracker.takeFinished()
        XCTAssertEqual(records.map(\.id), ["s1", "s1"])
        XCTAssertEqual(records.first?.startSeconds ?? -1, 1, accuracy: 0.001)
        XCTAssertNil(records.last?.startSeconds)
    }

    func testSoakStreamShowsButLeavesNoRecord() {
        var tracker = CargoStreamTracker()
        var soak = info("127.0.0.1")
        soak.isSoak = true
        tracker.register(session: "soak", info: soak, now: t0)
        let key = tracker.begin(session: "soak", remote: "127.0.0.1", now: t0)
        tracker.add(bytes: 500, key: key, now: t0)
        tracker.end(key: key, now: t0)
        XCTAssertEqual(tracker.snapshots(now: t0.addingTimeInterval(1)).count, 1)
        XCTAssertEqual(tracker.snapshots(now: t0.addingTimeInterval(30)).count, 0)
        XCTAssertTrue(tracker.takeFinished().isEmpty)
    }

    func testStreamWithoutSessionLeavesNoRecord() {
        var tracker = CargoStreamTracker()
        let key = tracker.begin(session: nil, remote: "100.64.0.9", now: t0)
        tracker.end(key: key, now: t0)
        _ = tracker.snapshots(now: t0.addingTimeInterval(60))
        XCTAssertTrue(tracker.takeFinished().isEmpty)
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
            "Living Room · Dune: Part Two · Transcode to HLS · 4.2 Mbps sent · source 2160p HEVC 18.3 Mbps"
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

    private func report(_ event: CargoPlaybackHealthReport.Event, buffered: Double = 38, stalls: Int = 0) -> CargoPlaybackHealthReport {
        CargoPlaybackHealthReport(
            playbackSessionID: "s1", platform: "tvOS", event: event, positionSeconds: 120,
            bufferedSeconds: buffered, observedBitsPerSecond: 40_000_000, indicatedBitsPerSecond: nil,
            stallCount: stalls
        )
    }

    func testPlayerReportShowsOnStreamAndKeepsItAlive() {
        var tracker = CargoStreamTracker()
        tracker.register(session: "s1", info: info(), now: t0)
        let key = tracker.begin(session: "s1", remote: nil, now: t0)
        tracker.add(bytes: 1000, key: key, now: t0)
        tracker.end(key: key, now: t0)
        // A player with a long buffer sends no request for 40 s, but reports.
        let later = t0.addingTimeInterval(40)
        let stream = tracker.recordPlayer(report(.sample, stalls: 1), now: later)
        XCTAssertEqual(stream?.secondsSinceLastByte ?? -1, 40, accuracy: 0.001)
        let shown = tracker.snapshots(now: later.addingTimeInterval(5)).first
        XCTAssertEqual(shown?.player?.bufferedSeconds, 38)
        XCTAssertEqual(shown?.playerLabel, "player gets 40.0 Mbps, 38 s buffered, 1 stall")
    }

    func testPlayerReportForUnknownSessionIsIgnored() {
        var tracker = CargoStreamTracker()
        XCTAssertNil(tracker.recordPlayer(report(.sample), now: t0))
        XCTAssertTrue(tracker.snapshots(now: t0).isEmpty)
    }

    func testOldPlayerReportStopsShowing() {
        var tracker = CargoStreamTracker()
        tracker.register(session: "s1", info: info(), now: t0)
        _ = tracker.recordPlayer(report(.stallStart, stalls: 1), now: t0)
        let key = tracker.begin(session: "s1", remote: nil, now: t0.addingTimeInterval(50))
        XCTAssertEqual(key, "s1")
        XCTAssertNil(tracker.snapshots(now: t0.addingTimeInterval(50)).first?.player)
    }

    func testStallCauseGuess() {
        var context = CargoStallContext(
            loadAverage: 60, cores: 12, secondsSinceLastByte: 8, sendBitsPerSecond: 0,
            sourceBitsPerSecond: 2_000_000, buildsThrottled: 0
        )
        XCTAssertEqual(context.likelyCause, "Mac busy: load 60.0 on 12 cores")
        context.loadAverage = 4
        XCTAssertEqual(context.likelyCause, "no request: Cargo sent nothing for 8 s")
        context.secondsSinceLastByte = 1
        XCTAssertEqual(context.likelyCause, "network: Cargo was sending, the player did not get it in time")
        XCTAssertEqual(
            context.text,
            "load 4.0/12 cores, sending 0 kbps, source 2.0 Mbps, last byte 1.0 s ago, builds in background 0"
        )
    }

    func testBuildThrottleTargetsBuildTreesOfThisUserOnly() {
        let home = "/Users/mz"
        let processes = [
            CargoProcessEntry(pid: 10, parent: 1, uid: 501, name: "Runner.Listener", path: "/Users/mz/actions-runners/a/bin/Runner.Listener"),
            CargoProcessEntry(pid: 11, parent: 10, uid: 501, name: "Runner.Worker", path: "/Users/mz/actions-runners/a/bin/Runner.Worker"),
            CargoProcessEntry(pid: 12, parent: 11, uid: 501, name: "bash", path: "/bin/bash"),
            CargoProcessEntry(pid: 13, parent: 12, uid: 501, name: "swift-frontend", path: "/x/swift-frontend"),
            CargoProcessEntry(pid: 20, parent: 1, uid: 501, name: "xcodebuild", path: "/x/xcodebuild"),
            CargoProcessEntry(pid: 21, parent: 20, uid: 501, name: "clang", path: "/x/clang"),
            CargoProcessEntry(pid: 30, parent: 1, uid: 501, name: "java", path: "/Users/mz/opt/jdk-21/bin/java"),
            CargoProcessEntry(pid: 31, parent: 1, uid: 501, name: "java", path: "/usr/bin/java"),
            CargoProcessEntry(pid: 40, parent: 1, uid: 0, name: "xcodebuild", path: "/x/xcodebuild"),
            CargoProcessEntry(pid: 50, parent: 1, uid: 501, name: "Cargo", path: "/Users/mz/Applications/Cargo.app/Contents/MacOS/Cargo"),
            CargoProcessEntry(pid: 51, parent: 50, uid: 501, name: "ffmpeg", path: "/opt/homebrew/bin/ffmpeg"),
        ]
        let targets = CargoBuildThrottle.targets(in: processes, home: home, ownPID: 50, uid: 501)
        XCTAssertEqual(targets, [11, 12, 13, 20, 21, 30])
    }
}
