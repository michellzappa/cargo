import CargoRemoteKit
import Foundation
import XCTest
@testable import Cargo

/// The Mac widget file (#125). The rules are `CargoNowPlayingWidgetSnapshot`, tested in CargoRemoteKit.
/// These tests cover the writer: the file, the reload and the throttle.
@MainActor
final class NowPlayingWidgetWriterTests: XCTestCase {
    private var directory: URL!
    private var current: [CargoRemotePlayerState] = []
    private var reloads = 0

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("NowPlayingWidgetWriterTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        current = []
        reloads = 0
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeWriter() -> CargoNowPlayingWidgetWriter {
        CargoNowPlayingWidgetWriter(directory: directory, reload: { [unowned self] in reloads += 1 }, players: { [unowned self] in current })
    }

    private func player(_ status: CargoRemotePlayerStatus, position: Double = 0) -> CargoRemotePlayerState {
        CargoRemotePlayerState(
            screenID: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, screenName: "Apple TV", platform: "tvOS",
            status: status, title: "Heat", positionSeconds: position, durationSeconds: 100, updatedAt: Date()
        )
    }

    private func readRows() throws -> [CargoNowPlayingWidgetSnapshot.Row] {
        let data = try Data(contentsOf: directory.appendingPathComponent(CargoNowPlayingWidgetSnapshot.fileName))
        return CargoNowPlayingWidgetSnapshot.decoded(from: data).rows
    }

    func testFirstPublishWritesAnEmptyFileAndReloads() throws {
        let writer = makeWriter()
        writer.playersChanged(now: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(writer.writeCount, 1)
        XCTAssertEqual(reloads, 1)
        XCTAssertEqual(try readRows(), [])
    }

    func testAPlayWritesTheRowAndAChangeInsideTheGapWaits() throws {
        let writer = makeWriter()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        writer.playersChanged(now: start)
        current = [player(.playing, position: 10)]
        writer.playersChanged(now: start.addingTimeInterval(10))
        XCTAssertEqual(writer.writeCount, 2)
        XCTAssertEqual(try readRows().map(\.title), ["Heat"])
        XCTAssertEqual(try readRows().first?.status, .playing)

        // A pause 1 s later is a change inside the 5 s gap: no write yet.
        current = [player(.paused, position: 10)]
        writer.playersChanged(now: start.addingTimeInterval(11))
        XCTAssertEqual(writer.writeCount, 2)
        XCTAssertEqual(try readRows().first?.status, .playing)
        // After the gap it writes.
        writer.playersChanged(now: start.addingTimeInterval(16))
        XCTAssertEqual(writer.writeCount, 3)
        XCTAssertEqual(try readRows().first?.status, .paused)
        XCTAssertEqual(reloads, 3)
    }

    func testUnchangedRowsDoNotWriteAgain() {
        let writer = makeWriter()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        current = [player(.playing, position: 10)]
        writer.playersChanged(now: start)
        // The position moves 0.4 s: the rounded progress stays at 0.1.
        current = [player(.playing, position: 10.4)]
        writer.playersChanged(now: start.addingTimeInterval(30))
        XCTAssertEqual(writer.writeCount, 1)
    }

    func testNoContainerMeansNoWork() {
        let writer = CargoNowPlayingWidgetWriter(directory: nil, reload: { [unowned self] in reloads += 1 }, players: { [] })
        writer.playersChanged()
        XCTAssertEqual(writer.writeCount, 0)
        XCTAssertEqual(reloads, 0)
    }

    func testTheBundleKeyNamesTheGroup() {
        // A build that has not expanded the setting yields no container, never a literal "$(" group.
        let bundle = Bundle(for: Self.self)
        XCTAssertNil(CargoNowPlayingWidgetWriter.groupContainer(bundle: bundle))
    }
}
