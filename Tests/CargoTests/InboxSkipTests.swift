import XCTest
@testable import Cargo

/// An entry whose file left the Inbox outside Cargo must not stay forever.
@MainActor
final class InboxSkipTests: XCTestCase {
    private var directory = URL(fileURLWithPath: "/")

    private func coordinator(withInboxFolder: Bool) throws -> (CargoCoordinator, UUID) {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("cargo-inbox-\(UUID().uuidString)")
        let root = directory.appendingPathComponent("Library")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let made = directory
        addTeardownBlock { try? FileManager.default.removeItem(at: made) }
        let coordinator = CargoCoordinator(store: CargoStore(stateURL: directory.appendingPathComponent("state.json")))
        coordinator.state.settings.libraryRootBookmark = nil
        coordinator.state.settings.libraryRootPath = root.path
        let inbox = root.appendingPathComponent(coordinator.state.settings.stagingDirectoryName)
        if withInboxFolder {
            try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        }
        let id = UUID()
        coordinator.state.localJobs = [LocalSyncJob(
            id: id, remoteFileID: 1, name: "Gone.mkv", status: .needsReview, progress: 1,
            destination: inbox.appendingPathComponent("Gone.mkv").path, errorMessage: nil, updatedAt: Date()
        )]
        return (coordinator, id)
    }

    func testSkipRemovesAnEntryWithoutAFile() throws {
        let (coordinator, id) = try coordinator(withInboxFolder: true)
        try coordinator.skipInboxJob(jobID: id)
        XCTAssertTrue(coordinator.state.localJobs.isEmpty)
    }

    func testSkipKeepsTheEntryWhileTheInboxIsAway() throws {
        let (coordinator, id) = try coordinator(withInboxFolder: false)
        XCTAssertThrowsError(try coordinator.skipInboxJob(jobID: id))
        XCTAssertEqual(coordinator.state.localJobs.count, 1)
    }
}
