import CargoRemoteKit
import Foundation
import XCTest
@testable import Cargo

@MainActor
private final class FakeWaker: CargoScreenWaking {
    var wakeDevices: [CargoWakeDevice]
    var woken: [(CargoWakeTarget, String)] = []

    init(devices: [CargoWakeDevice]) { wakeDevices = devices }

    func wake(_ target: CargoWakeTarget, screenName: String) async -> CargoWakeOutcome {
        woken.append((target, screenName))
        return .launched(deviceName: target.deviceName)
    }

    private(set) var volumePresses: [Bool] = []

    func pressVolume(up: Bool, target: CargoWakeTarget) async -> CargoWakeOutcome {
        volumePresses.append(up)
        return .sent(deviceName: target.deviceName)
    }

    private(set) var slept: [CargoWakeTarget] = []

    func sleep(_ target: CargoWakeTarget, screenName: String) async -> CargoWakeOutcome {
        slept.append(target)
        return .sent(deviceName: target.deviceName)
    }
}

@MainActor
final class ScreenWakeTests: XCTestCase {
    private let screenID = UUID()
    private let play = CargoRemotePlayerAction.play(libraryItemID: "movie:x", season: nil, episode: nil, startAt: nil)
    private let livingRoom = CargoWakeDevice(id: "AA:BB", name: "Living Room")

    private func peer(_ platform: String = "tvOS", name: String = "Living Room", id: UUID? = nil) -> CargoRemotePeer {
        CargoRemotePeer(id: id ?? screenID, name: name, platform: platform, connectedAt: Date(), lastSeenAt: Date())
    }

    func testOnlyTvOSScreensAreRemembered() {
        let known = CargoKnownScreens()
        known.record(peer("iOS"))
        XCTAssertTrue(known.screens.isEmpty)
        known.record(peer("tvOS"))
        XCTAssertEqual(known.screens.map(\.name), ["Living Room"])
    }

    func testKnownScreensPersistThroughOnChangeAndKeepTheLink() throws {
        let known = CargoKnownScreens()
        var saved: [CargoKnownScreen] = []
        known.onChange = { saved = $0 }
        known.record(peer())
        known.setWakeLink(.device(id: "AA:BB", name: "Living Room"), for: screenID)
        let data = try JSONEncoder().encode(saved)
        let restored = CargoKnownScreens(screens: try JSONDecoder().decode([CargoKnownScreen].self, from: data))
        XCTAssertEqual(restored.screen(id: screenID)?.wakeLink, .device(id: "AA:BB", name: "Living Room"))
        XCTAssertTrue(restored.contains(screenID))
    }

    func testStateWithoutKnownScreensStillDecodes() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(CargoState.empty)) as? [String: Any])
        object.removeValue(forKey: "knownScreens")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let state = try decoder.decode(CargoState.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertTrue(state.knownScreens.isEmpty)
    }

    func testLastSeenIsNotRewrittenOnEveryRegistration() {
        let known = CargoKnownScreens()
        var writes = 0
        known.onChange = { _ in writes += 1 }
        let now = Date()
        known.record(peer(), now: now)
        known.record(peer(), now: now.addingTimeInterval(10))
        XCTAssertEqual(writes, 1)
        known.record(peer(name: "Den"), now: now.addingTimeInterval(20))
        XCTAssertEqual(writes, 2)
    }

    func testAutomaticLinkMatchesTheNameIgnoringCase() {
        let screen = CargoKnownScreen(id: screenID, name: "living room ", lastSeenAt: Date())
        XCTAssertEqual(screen.wakeTarget(devices: [livingRoom])?.deviceID, "AA:BB")
        let bedroom = CargoWakeDevice(id: "X", name: "Bedroom")
        XCTAssertNil(screen.wakeTarget(devices: [bedroom, CargoWakeDevice(id: "Y", name: "Den")]))
    }

    func testAutomaticLinkIgnoresSpacesAndPunctuation() {
        let screen = CargoKnownScreen(id: screenID, name: "Apple TV", lastSeenAt: Date())
        let appleTV = CargoWakeDevice(id: "AT", name: "AppleTV")
        XCTAssertEqual(screen.wakeTarget(devices: [livingRoom, appleTV])?.deviceID, "AT")
    }

    func testAutomaticLinkUsesTheOnlyAppleTVWhenNoNameMatches() {
        let screen = CargoKnownScreen(id: screenID, name: "Bedroom", lastSeenAt: Date())
        XCTAssertEqual(screen.wakeTarget(devices: [livingRoom])?.deviceID, "AA:BB")
    }

    func testExplicitLinkWinsAndNoneDisablesWake() {
        var screen = CargoKnownScreen(id: screenID, name: "Living Room", lastSeenAt: Date())
        screen.wakeLink = .device(id: "CC:DD", name: "Den")
        XCTAssertEqual(screen.wakeTarget(devices: [livingRoom])?.deviceID, "CC:DD")
        screen.wakeLink = CargoScreenWakeLink.none
        XCTAssertNil(screen.wakeTarget(devices: [livingRoom]))
    }

    func testOfflinePlayIsAcceptedOnlyForALinkedKnownScreen() {
        let screen = CargoKnownScreen(id: screenID, name: "Living Room", lastSeenAt: Date())
        let target = CargoWakeTarget(deviceID: "AA:BB", deviceName: "Living Room")
        func route(_ action: CargoRemotePlayerAction, known: CargoKnownScreen?, devices: [CargoWakeDevice]) -> CargoPlayRoute {
            CargoKnownScreen.route(action: action, online: false, suspended: false, known: known, devices: devices)
        }
        XCTAssertEqual(route(play, known: screen, devices: [livingRoom]), .deliverAndWake(target))
        XCTAssertEqual(route(play, known: screen, devices: []), .reject(.notLinked))
        XCTAssertEqual(route(play, known: nil, devices: [livingRoom]), .reject(.offline))
        XCTAssertEqual(route(.pause, known: screen, devices: [livingRoom]), .reject(.offline))
    }

    func testOnlineScreenWakesOnlyWhenSuspendedAndPlaying() {
        let screen = CargoKnownScreen(id: screenID, name: "Living Room", lastSeenAt: Date())
        let target = CargoWakeTarget(deviceID: "AA:BB", deviceName: "Living Room")
        func route(_ action: CargoRemotePlayerAction, suspended: Bool) -> CargoPlayRoute {
            CargoKnownScreen.route(action: action, online: true, suspended: suspended, known: screen, devices: [livingRoom])
        }
        XCTAssertEqual(route(play, suspended: false), .deliver)
        XCTAssertEqual(route(play, suspended: true), .deliverAndWake(target))
        XCTAssertEqual(route(.pause, suspended: true), .deliver)
    }

    func testSuspendedMeansNoPollFor30Seconds() async {
        let presence = CargoRemotePresenceRegistry(residentName: "Test")
        let players = CargoRemotePlayerRegistry(presence: presence)
        let connected = Date()
        XCTAssertFalse(players.isSuspended(screenID, connectedAt: connected, now: connected.addingTimeInterval(20)))
        XCTAssertTrue(players.isSuspended(screenID, connectedAt: connected, now: connected.addingTimeInterval(31)))
        _ = await players.next(for: screenID, after: nil, wait: 0)
        XCTAssertFalse(players.isSuspended(screenID, connectedAt: connected))
    }

    func testRouterQueuesAndWakesAnOfflineKnownScreenAndRejectsOtherActions() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoWakeRouteTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = CargoStore(stateURL: directory.appendingPathComponent("state.json"))
        let presence = CargoRemotePresenceRegistry(residentName: "Test")
        let players = CargoRemotePlayerRegistry(presence: presence)
        let known = CargoKnownScreens(screens: [CargoKnownScreen(id: screenID, name: "Living Room", lastSeenAt: Date())])
        let waker = FakeWaker(devices: [livingRoom])
        let router = CargoRemoteAPIRouter(
            controller: CargoRemoteController(coordinator: CargoCoordinator(store: store)),
            token: "t",
            presenceRegistry: presence,
            playerRegistry: players,
            knownScreens: known,
            waker: waker
        )
        func post(_ action: String) async throws -> (Int, [String: Any]) {
            let body = #"{"target":"\#(screenID.uuidString)","action":\#(action)}"#
            let response = await router.handle(CargoAPIRequest(
                method: "POST", uri: "/v1/players/commands",
                headers: ["authorization": "Bearer t"], body: Data(body.utf8)
            ))
            return (response.statusCode, try XCTUnwrap(try JSONSerialization.jsonObject(with: response.body) as? [String: Any]))
        }

        let (pauseStatus, _) = try await post(#"{"type":"pause"}"#)
        XCTAssertEqual(pauseStatus, 404)
        XCTAssertTrue(waker.woken.isEmpty)

        let (playStatus, _) = try await post(#"{"type":"play","libraryItemID":"movie:x"}"#)
        XCTAssertEqual(playStatus, 200)
        XCTAssertEqual(players.pending(for: screenID).count, 1)
        for _ in 0..<50 where waker.woken.isEmpty { await Task.yield() }
        XCTAssertEqual(waker.woken.first?.0.deviceID, "AA:BB")

        // The screen's queue survives players() while it is offline.
        _ = players.players()
        XCTAssertEqual(players.pending(for: screenID).count, 1)

        // Volume goes to the Apple TV's own button, never to the screen's queue.
        let (volumeStatus, _) = try await post(#"{"type":"volume","step":1}"#)
        XCTAssertEqual(volumeStatus, 200)
        XCTAssertEqual(waker.volumePresses, [true])
        XCTAssertEqual(players.pending(for: screenID).count, 1)
        let (badStep, _) = try await post(#"{"type":"volume","step":5}"#)
        XCTAssertEqual(badStep, 400)

        // Sleep reaches the linked Apple TV of a screen that is offline in Cargo.
        func sleep(_ id: UUID) async -> Int {
            await router.handle(CargoAPIRequest(
                method: "POST", uri: "/v1/screens/sleep",
                headers: ["authorization": "Bearer t"], body: Data(#"{"target":"\#(id.uuidString)"}"#.utf8)
            )).statusCode
        }
        let slept = await sleep(screenID)
        XCTAssertEqual(slept, 200)
        XCTAssertEqual(waker.slept.map(\.deviceID), ["AA:BB"])
        let unknown = await sleep(UUID())
        XCTAssertNotEqual(unknown, 200)
        XCTAssertEqual(waker.slept.count, 1)

        waker.wakeDevices = []
        let (unlinkedVolume, _) = try await post(#"{"type":"volume","step":-1}"#)
        XCTAssertEqual(unlinkedVolume, 404)
        let (unlinkedStatus, unlinked) = try await post(#"{"type":"play","libraryItemID":"movie:x"}"#)
        XCTAssertEqual(unlinkedStatus, 404)
        let message = (unlinked["error"] as? [String: Any])?["message"] as? String
        XCTAssertTrue(message?.contains("Settings > Devices") == true)
    }
}
