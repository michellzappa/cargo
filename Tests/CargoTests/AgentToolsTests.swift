import Foundation
import XCTest
@testable import Cargo

/// The MCP tools for agents map to the cargoctl verbs.
final class AgentToolsTests: XCTestCase {
    func testGetPreviewAndConfirm() throws {
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_get", input: ["key": "tt35511966"]), ["get", "tt35511966"])
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_discover_networks", input: [:]), ["discover", "networks"])
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_get", input: [
                "key": "tmdb:tv:1396", "season": 2, "episode": 5, "pick": 3, "confirm": true
            ]),
            ["get", "tmdb:tv:1396", "--season", "2", "--episode", "5", "--pick", "3", "--confirm"]
        )
    }

    func testLibraryActivityPlayback() throws {
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_library", input: ["action": "find", "text": "bola", "limit": 3]),
            ["library", "find", "bola", "--limit", "3"]
        )
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_library", input: ["action": "show", "id": "movie:X (2020)"]),
            ["library", "show", "movie:X (2020)"]
        )
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_activity", input: ["since": "12h", "warnings_only": true]),
            ["activity", "--since", "12h", "--warnings"]
        )
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_playback", input: ["action": "check", "id": "show:S", "season": 1, "episode": 2]),
            ["playback", "check", "show:S", "--season", "1", "--episode", "2"]
        )
        XCTAssertThrowsError(try CargoMCP.cliArguments(forTool: "cargo_playback", input: ["action": "check"]))
    }

    func testWritesNeedTheirArguments() throws {
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_watched", input: ["key": "tmdb:tv:1", "season": 1, "episode": 3, "watched": false]),
            ["watched", "set", "tmdb:tv:1", "1", "3", "--unwatched"]
        )
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_viewing_entry", input: ["action": "date", "id": "E", "date": "2026-11-30"]),
            ["watched", "date", "E", "2026-11-30"]
        )
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_viewing_entry", input: ["action": "remove", "id": "E"]), ["watched", "remove", "E"])
        XCTAssertThrowsError(try CargoMCP.cliArguments(forTool: "cargo_viewing_entry", input: ["action": "date", "id": "E"]))
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_trash", input: ["action": "prepare", "id": "movie:X"]), ["trash", "movie:X"])
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_trash", input: ["action": "confirm", "id": "P"]), ["trash", "confirm", "P"])
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_transfer", input: ["action": "retry", "id": 7]), ["transfer", "retry", "7"])
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_transfer", input: ["action": "add", "url": "magnet:?x"]), ["transfer", "add", "magnet:?x"])
        XCTAssertThrowsError(try CargoMCP.cliArguments(forTool: "cargo_transfer", input: ["action": "retry"]))
    }

    func testSinceParsing() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(CargoCLI.parseSince("12h", now: now), now.addingTimeInterval(-12 * 3600))
        XCTAssertEqual(CargoCLI.parseSince("3d", now: now), now.addingTimeInterval(-3 * 86_400))
        XCTAssertEqual(CargoCLI.parseSince("30m", now: now), now.addingTimeInterval(-1800))
        XCTAssertNotNil(CargoCLI.parseSince("2026-12-05T10:00:00Z", now: now))
        XCTAssertNil(CargoCLI.parseSince("soon", now: now))
    }
}
