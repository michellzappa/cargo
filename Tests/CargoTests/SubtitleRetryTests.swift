import Foundation
import XCTest
@testable import Cargo

/// The automatic subtitle of Inbox files and the daily retry (#527).
final class SubtitleRetryTests: XCTestCase {
    /// A stub stands for OpenSubtitles with no account, so the test reads no Keychain and calls no network.
    @MainActor
    func testOrganizingAnInboxFileRunsTheSubtitleStep() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoSubtitleTests-\(UUID().uuidString)", isDirectory: true)
        let libraryRoot = directory.appendingPathComponent("Library", isDirectory: true)
        let inbox = libraryRoot.appendingPathComponent("_Inbox", isDirectory: true)
        let source = inbox.appendingPathComponent("Untracked.Movie.2026.mp4")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        try Data("test file".utf8).write(to: source)

        let store = CargoStore(stateURL: directory.appendingPathComponent("state.json"))
        var state = store.snapshot()
        state.settings = CargoSettings(libraryRootPath: libraryRoot.path)
        try store.replace(with: state)
        let coordinator = CargoCoordinator(
            store: store,
            client: UnconfiguredPutIOClient(),
            chillClient: UnconfiguredChillClient(),
            youtubeKeySet: false
        )
        let fetches = SubtitleFetchRecorder()
        coordinator.openSubtitlesFetch = { video in
            fetches.videos.append(video)
            return .noCredentials
        }

        let destination = try coordinator.organizeInboxFile(at: source)

        for _ in 0..<100 where !coordinator.state.history.contains(where: { $0.title == "No subtitle" }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(fetches.videos, [destination])
        let line = try XCTUnwrap(coordinator.state.history.first { $0.title == "No subtitle" })
        XCTAssertEqual(line.detail, "Untracked Movie (2026).mp4: OpenSubtitles is not set up")
    }

    func testRetryTakesRecentFilesWithNoSubtitleNewestFirst() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func candidate(_ name: String, daysAgo: Double, hasSubtitle: Bool = false) -> CargoSubtitleRetryPlan.Candidate {
            CargoSubtitleRetryPlan.Candidate(
                video: URL(fileURLWithPath: "/library/\(name).mkv"),
                added: now.addingTimeInterval(-daysAgo * 86_400),
                hasSubtitle: hasSubtitle
            )
        }

        let picked = CargoSubtitleRetryPlan.pick(
            [
                candidate("older", daysAgo: 13),
                candidate("too-old", daysAgo: 15),
                candidate("has-subtitle", daysAgo: 1, hasSubtitle: true),
                candidate("newer", daysAgo: 2)
            ],
            now: now
        )

        XCTAssertEqual(picked.map(\.lastPathComponent), ["newer.mkv", "older.mkv"])
    }

    func testRetryTakesAtMostTheCap() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let candidates = (0..<15).map { index in
            CargoSubtitleRetryPlan.Candidate(
                video: URL(fileURLWithPath: "/library/\(index).mkv"),
                added: now.addingTimeInterval(-Double(index) * 3_600),
                hasSubtitle: false
            )
        }

        let picked = CargoSubtitleRetryPlan.pick(candidates, now: now)

        XCTAssertEqual(picked.map(\.lastPathComponent), (0..<CargoSubtitleRetryPlan.cap).map { "\($0).mkv" })
    }
}

@MainActor
private final class SubtitleFetchRecorder {
    var videos: [URL] = []
}
