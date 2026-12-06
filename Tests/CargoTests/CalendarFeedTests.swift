import CargoRemoteKit
import Foundation
import XCTest
@testable import Cargo

/// The calendar feed opens with its own token only, and that token opens nothing else.
final class CalendarFeedTests: XCTestCase {
    @MainActor
    private func makeRouter() -> (CargoRemoteAPIRouter, CargoCoordinator, URL) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoCalendarFeed-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let coordinator = CargoCoordinator(
            store: CargoStore(stateURL: base.appendingPathComponent("state.json")),
            client: UnconfiguredPutIOClient(),
            chillClient: UnconfiguredChillClient()
        )
        let router = CargoRemoteAPIRouter(
            controller: CargoRemoteController(coordinator: coordinator), token: "paired", localCLIToken: "cli"
        )
        return (router, coordinator, base)
    }

    @MainActor
    func testFeedNeedsTheFeedTokenAndTheTokenOpensNothingElse() async throws {
        let (router, coordinator, base) = makeRouter()
        defer { try? FileManager.default.removeItem(at: base) }
        func get(_ uri: String, bearer: String? = nil) async -> CargoAPIResponse {
            await router.handle(CargoAPIRequest(
                method: "GET", uri: uri, headers: bearer.map { ["authorization": "Bearer \($0)"] } ?? [:], body: Data()
            ))
        }

        let offNoToken = await get("/v1/calendar.ics").statusCode
        XCTAssertEqual(offNoToken, 401)
        let offEmpty = await get("/v1/calendar.ics?token=").statusCode
        XCTAssertEqual(offEmpty, 401)
        let bearerOnly = await get("/v1/calendar.ics", bearer: "paired").statusCode
        XCTAssertEqual(bearerOnly, 401)

        let feedToken = try coordinator.calendarFeedTokens.rotate()
        let wrong = await get("/v1/calendar.ics?token=wrong").statusCode
        XCTAssertEqual(wrong, 401)
        let bearerStill = await get("/v1/calendar.ics", bearer: "paired").statusCode
        XCTAssertEqual(bearerStill, 401)

        let feed = await get("/v1/calendar.ics?token=\(feedToken)")
        XCTAssertEqual(feed.statusCode, 200)
        XCTAssertEqual(feed.contentType, "text/calendar; charset=utf-8")
        XCTAssertTrue(String(decoding: feed.body, as: UTF8.self).hasPrefix("BEGIN:VCALENDAR\r\n"))

        let stateWithQuery = await get("/v1/state?token=\(feedToken)").statusCode
        XCTAssertEqual(stateWithQuery, 401)
        let stateWithBearer = await get("/v1/state", bearer: feedToken).statusCode
        XCTAssertEqual(stateWithBearer, 401)

        let rotated = try coordinator.calendarFeedTokens.rotate()
        let oldToken = await get("/v1/calendar.ics?token=\(feedToken)").statusCode
        XCTAssertEqual(oldToken, 401)
        let newToken = await get("/v1/calendar.ics?token=\(rotated)").statusCode
        XCTAssertEqual(newToken, 200)

        try coordinator.calendarFeedTokens.revoke()
        let revoked = await get("/v1/calendar.ics?token=\(rotated)").statusCode
        XCTAssertEqual(revoked, 401)
    }

    @MainActor
    func testLocalCalendarRouteNeedsTheCLITokenAndALoopbackPeer() async throws {
        let (router, _, base) = makeRouter()
        defer { try? FileManager.default.removeItem(at: base) }
        let body = try JSONEncoder().encode(CargoLocalCalendarRequest(action: .status))
        func post(_ token: String, from address: String?) async -> CargoAPIResponse {
            await router.handle(CargoAPIRequest(
                method: "POST", uri: CargoRemoteAPIRouter.localCalendarPath,
                headers: ["authorization": "Bearer \(token)"], body: body, remoteAddress: address
            ))
        }
        let paired = await post("paired", from: "127.0.0.1").statusCode
        XCTAssertEqual(paired, 401)
        let remote = await post("cli", from: "100.64.0.9").statusCode
        XCTAssertEqual(remote, 401)
        let local = await post("cli", from: "127.0.0.1")
        XCTAssertEqual(local.statusCode, 200)
        let text = String(decoding: local.body, as: UTF8.self)
        XCTAssertTrue(text.contains("\"enabled\":false"), text)
        XCTAssertFalse(text.contains("token="), text)
    }

    func testCalendarCommandsMapToTheCLIAndTheMCPNeverAsksForTheURL() throws {
        XCTAssertEqual(try CargoCLI.parseCalendarAction([]), .status)
        XCTAssertEqual(try CargoCLI.parseCalendarAction(["rotate"]), .rotate)
        XCTAssertThrowsError(try CargoCLI.parseCalendarAction(["share"]))
        XCTAssertThrowsError(try CargoCLI.parseCalendarAction(["url", "extra"]))
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_calendar", input: [:]), ["calendar", "status"])
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_calendar", input: ["action": "check"]), ["calendar", "check"])
        XCTAssertThrowsError(try CargoMCP.cliArguments(forTool: "cargo_calendar", input: ["action": "url"]))
    }
}
