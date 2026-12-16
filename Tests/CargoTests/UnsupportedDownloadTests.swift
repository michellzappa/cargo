import XCTest
@testable import Cargo

@MainActor
final class UnsupportedDownloadTests: XCTestCase {
    func testAQueuedDVDFileFailsWithTheReason() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let store = CargoStore(stateURL: directory.appendingPathComponent("state.json"))
        var state = store.snapshot()
        state.localJobs = [
            LocalSyncJob(id: UUID(), remoteFileID: 1, name: "VTS_01_1.VOB", status: .queued, progress: 0, destination: nil, errorMessage: nil, updatedAt: .distantPast)
        ]
        try store.replace(with: state)
        let coordinator = CargoCoordinator(store: store, client: UnconfiguredPutIOClient())

        await coordinator.processLocalSync(remoteFileID: 1)

        XCTAssertEqual(coordinator.state.localJobs.first?.status, .failed)
        XCTAssertEqual(coordinator.state.localJobs.first?.errorMessage, "Cargo can’t use VOB files. Get an MKV or MP4 release.")
    }
}
