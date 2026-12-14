import CargoRemoteKit
import Foundation
import XCTest
@testable import Cargo

@MainActor
final class PlayerChannelTests: XCTestCase {
    private let screenID = UUID()

    private func makeRegistries(lease: TimeInterval = 45) -> (CargoRemotePresenceRegistry, CargoRemotePlayerRegistry) {
        let presence = CargoRemotePresenceRegistry(residentName: "Test", leaseDuration: lease)
        return (presence, CargoRemotePlayerRegistry(presence: presence))
    }

    private func command(issuedAt: Date = Date(), action: CargoRemotePlayerAction = .pause) -> CargoRemotePlayerCommand {
        CargoRemotePlayerCommand(targetScreenID: screenID, issuedByName: "test", issuedAt: issuedAt, action: action)
    }

    func testCLIParsesPlayerCommands() throws {
        XCTAssertEqual(try CargoCLI.parsePlayerAction(["pause"]), .pause)
        XCTAssertEqual(try CargoCLI.parsePlayerAction(["off"]), .setSubtitle(trackID: nil))
        XCTAssertEqual(try CargoCLI.parsePlayerAction(["subtitle", "sub-en"]), .setSubtitle(trackID: "sub-en"))
        XCTAssertEqual(try CargoCLI.parsePlayerAction(["skip", "-10"]), .skip(seconds: -10))
        XCTAssertEqual(try CargoCLI.parsePlayerAction(["seek", "1:02:03"]), .seek(seconds: 3723))
        XCTAssertEqual(
            try CargoCLI.parsePlayerAction(["play", "show:x", "2", "3", "1:30"]),
            .play(libraryItemID: "show:x", season: 2, episode: 3, startAt: 90)
        )
        XCTAssertEqual(
            try CargoCLI.parsePlayerAction(["play", "movie:x", "45"]),
            .play(libraryItemID: "movie:x", season: nil, episode: nil, startAt: 45)
        )
        XCTAssertThrowsError(try CargoCLI.parsePlayerAction(["seek"]))
        XCTAssertThrowsError(try CargoCLI.parsePlayerAction(["dance"]))
        XCTAssertEqual(try CargoCLI.parsePlayerAction(["use-subtitle", "pt-br"]), .useSubtitle(language: "pt-br"))
        XCTAssertThrowsError(try CargoCLI.parsePlayerAction(["use-subtitle"]))
    }

    func testCommandsExpireSixtySecondsAfterIssueAndAreDropped() throws {
        let (_, players) = makeRegistries()
        let now = Date()
        try players.enqueue(command(issuedAt: now), now: now)
        XCTAssertEqual(players.pending(for: screenID, now: now.addingTimeInterval(59)).count, 1)
        XCTAssertTrue(players.pending(for: screenID, now: now.addingTimeInterval(61)).isEmpty)
    }

    func testNextReturnsQueuedCommandAtOnceAndKeepsItUntilAcknowledged() async throws {
        let (_, players) = makeRegistries()
        let first = command(action: .pause)
        let second = command(action: .resume)
        try players.enqueue(first)
        try players.enqueue(second)

        let started = Date()
        let delivered = await players.next(for: screenID, after: nil, wait: 25)
        XCTAssertEqual(delivered?.id, first.id)
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.5)

        // A second poll without `after` sees the same command again.
        let again = await players.next(for: screenID, after: nil, wait: 25)
        XCTAssertEqual(again?.id, first.id)
        let following = await players.next(for: screenID, after: first.id, wait: 25)
        XCTAssertEqual(following?.id, second.id)
        let none = await players.next(for: screenID, after: second.id, wait: 0)
        XCTAssertNil(none)
    }

    func testReceiptExpiresWhenNoScreenTakesTheCommand() throws {
        let (_, players) = makeRegistries()
        let now = Date()
        let queued = command(issuedAt: now)
        try players.enqueue(queued, screenName: "Living Room", now: now)
        XCTAssertEqual(players.commandReceipts(now: now).map(\.status), [.pending])
        let receipt = try XCTUnwrap(players.commandReceipts(now: now.addingTimeInterval(61)).first)
        XCTAssertEqual(receipt.id, queued.id)
        XCTAssertEqual(receipt.status, .expired)
        XCTAssertEqual(receipt.notice, "Living Room did not respond")
        // A receipt stays two minutes after the command expires.
        XCTAssertTrue(players.commandReceipts(now: now.addingTimeInterval(60 + 121)).isEmpty)
        XCTAssertTrue(CargoMCP.toolNames.contains("cargo_player_commands"))
    }

    func testReceiptIsDeliveredWhenTheScreenTakesTheCommandAndAcknowledgedWithAfter() async throws {
        let (_, players) = makeRegistries()
        let first = command(action: .pause)
        let second = command(action: .resume)
        try players.enqueue(first, screenName: "Living Room")
        try players.enqueue(second, screenName: "Living Room")

        _ = await players.next(for: screenID, after: nil, wait: 0)
        var receipts = players.commandReceipts()
        XCTAssertEqual(receipts.map(\.status), [.delivered, .pending])
        XCTAssertNotNil(receipts[0].deliveredAt)
        XCTAssertNil(receipts[0].acknowledgedAt)

        _ = await players.next(for: screenID, after: first.id, wait: 0)
        _ = await players.next(for: screenID, after: second.id, wait: 0)
        receipts = players.commandReceipts()
        XCTAssertEqual(receipts.map(\.status), [.delivered, .delivered])
        XCTAssertTrue(receipts.allSatisfy { $0.acknowledgedAt != nil })
        // A delivered command never expires.
        XCTAssertEqual(players.commandReceipts(now: Date().addingTimeInterval(61)).map(\.status), [.delivered, .delivered])
    }

    func testLongPollWakesWhenACommandArrives() async throws {
        let (_, players) = makeRegistries()
        let poll = Task { @MainActor in await players.next(for: screenID, after: nil, wait: 25) }
        while players.waiterCount == 0 { await Task.yield() }
        let queued = command()
        try players.enqueue(queued)
        let delivered = await poll.value
        XCTAssertEqual(delivered?.id, queued.id)
        XCTAssertEqual(players.waiterCount, 0)
    }

    func testLongPollEndsWhenTheTaskIsCancelled() async {
        let (_, players) = makeRegistries()
        let poll = Task { @MainActor in await players.next(for: screenID, after: nil, wait: 25) }
        while players.waiterCount == 0 { await Task.yield() }
        poll.cancel()
        let delivered = await poll.value
        XCTAssertNil(delivered)
        XCTAssertEqual(players.waiterCount, 0)
    }

    func testPlayerStateIsDroppedWhenPresenceExpires() {
        let (presence, players) = makeRegistries(lease: 10)
        let now = Date()
        _ = presence.register(CargoRemotePresenceRegistration(id: screenID, name: "Living Room", platform: "tvOS"), now: now)
        let peer = presence.peer(id: screenID, now: now)!
        players.update(CargoRemotePlayerState(screenID: UUID(), screenName: "ignored", platform: "x", status: .playing, updatedAt: now), peer: peer, now: now)
        XCTAssertEqual(players.players(now: now).map(\.screenName), ["Living Room"])
        XCTAssertEqual(players.players(now: now).first?.screenID, screenID)
        XCTAssertTrue(players.players(now: now.addingTimeInterval(11)).isEmpty)
    }

    func testRoutesPostStateQueueCommandsAndBumpTheEventRevision() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoPlayerRouteTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CargoStore(stateURL: directory.appendingPathComponent("state.json"))
        let feed = CargoRemoteEventFeed()
        let (presence, players) = makeRegistries()
        let router = CargoRemoteAPIRouter(
            controller: CargoRemoteController(coordinator: CargoCoordinator(store: store)),
            token: "t",
            eventFeed: feed,
            presenceRegistry: presence,
            playerRegistry: players
        )
        _ = presence.register(CargoRemotePresenceRegistration(id: screenID, name: "Living Room", platform: "tvOS"))

        func call(_ method: String, _ uri: String, body: String = "", client: UUID? = nil) async throws -> (Int, [String: Any]) {
            var headers = ["authorization": "Bearer t"]
            if let client { headers["x-cargo-client-id"] = client.uuidString }
            let response = await router.handle(CargoAPIRequest(method: method, uri: uri, headers: headers, body: Data(body.utf8)))
            let envelope = try XCTUnwrap(try JSONSerialization.jsonObject(with: response.body) as? [String: Any])
            return (response.statusCode, envelope)
        }

        let before = feed.revision
        let stateBody = #"{"screenID":"\#(UUID().uuidString)","screenName":"x","platform":"x","status":"playing","title":"Fixture","positionSeconds":5,"updatedAt":"2026-12-01T10:00:00Z"}"#
        let (stateStatus, _) = try await call("POST", "/v1/players/state", body: stateBody, client: screenID)
        XCTAssertEqual(stateStatus, 200)
        XCTAssertGreaterThan(feed.revision, before)

        let (_, listed) = try await call("GET", "/v1/players")
        let list = try XCTUnwrap(listed["data"] as? [[String: Any]])
        XCTAssertEqual(list.first?["screenName"] as? String, "Living Room")
        XCTAssertEqual(list.first?["status"] as? String, "playing")

        let (_, events) = try await call("GET", "/v1/events")
        let snapshot = try XCTUnwrap((events["data"] as? [String: Any])?["snapshot"] as? [String: Any])
        XCTAssertEqual((snapshot["players"] as? [Any])?.count, 1)

        let (missingStatus, missing) = try await call(
            "POST", "/v1/players/commands",
            body: #"{"target":"\#(UUID().uuidString)","action":{"type":"pause"}}"#
        )
        XCTAssertEqual(missingStatus, 404)
        XCTAssertEqual((missing["error"] as? [String: Any])?["code"] as? String, "player_target_offline")

        let (badStatus, _) = try await call(
            "POST", "/v1/players/commands",
            body: #"{"target":"\#(screenID.uuidString)","action":{"type":"seek","seconds":-4}}"#
        )
        XCTAssertEqual(badStatus, 400)

        let (sentStatus, sent) = try await call(
            "POST", "/v1/players/commands",
            body: #"{"target":"\#(screenID.uuidString)","action":{"type":"seek","seconds":90}}"#
        )
        XCTAssertEqual(sentStatus, 200)
        let sentID = try XCTUnwrap((sent["data"] as? [String: Any])?["id"] as? String)

        let started = Date()
        let (nextStatus, next) = try await call("GET", "/v1/players/commands/next?wait=25", client: screenID)
        XCTAssertEqual(nextStatus, 200)
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.5)
        let delivered = try XCTUnwrap((next["data"] as? [String: Any])?["command"] as? [String: Any])
        XCTAssertEqual((delivered["id"] as? String)?.lowercased(), sentID.lowercased())

        let (emptyStatus, empty) = try await call(
            "GET", "/v1/players/commands/next?after=\(sentID)&wait=0", client: screenID
        )
        XCTAssertEqual(emptyStatus, 200)
        XCTAssertNil((empty["data"] as? [String: Any])?["command"])

        let (receiptsStatus, receipts) = try await call("GET", "/v1/players/commands")
        XCTAssertEqual(receiptsStatus, 200)
        let receipt = try XCTUnwrap((receipts["data"] as? [[String: Any]])?.last)
        XCTAssertEqual((receipt["id"] as? String)?.lowercased(), sentID.lowercased())
        XCTAssertEqual(receipt["status"] as? String, "delivered")
        XCTAssertEqual(receipt["screenName"] as? String, "Living Room")
        XCTAssertNotNil(receipt["acknowledgedAt"])

        let (noClient, _) = try await call("GET", "/v1/players/commands/next")
        XCTAssertEqual(noClient, 400)
    }

    func testWithdrawDropsTheStateAndTheQueueOfOneScreen() throws {
        let (presence, players) = makeRegistries()
        let now = Date()
        let phoneID = UUID()
        _ = presence.register(CargoRemotePresenceRegistration(id: screenID, name: "Living Room", platform: "tvOS"), now: now)
        _ = presence.register(CargoRemotePresenceRegistration(id: phoneID, name: "Cargo iPhone", platform: "iOS"), now: now)
        let playing = CargoRemotePlayerState(screenID: UUID(), screenName: "x", platform: "x", status: .playing, updatedAt: now)
        players.update(playing, peer: presence.peer(id: screenID, now: now)!, now: now)
        players.update(playing, peer: presence.peer(id: phoneID, now: now)!, now: now)
        try players.enqueue(CargoRemotePlayerCommand(targetScreenID: phoneID, issuedByName: "test", issuedAt: now, action: .pause), now: now)
        var changes = 0
        players.onChange = { changes += 1 }

        XCTAssertTrue(players.remove(screenID: phoneID))
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(players.players(now: now).map(\.screenID), [screenID])
        XCTAssertTrue(players.pending(for: phoneID, now: now).isEmpty)
        XCTAssertFalse(players.remove(screenID: phoneID))
        XCTAssertEqual(changes, 1)
    }
}
