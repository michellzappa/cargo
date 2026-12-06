import CargoRemoteKit
import Foundation
import XCTest
@testable import Cargo

/// Each paired device has its own token (#73). The resident keeps only hashes,
/// revokes one device alone and still accepts the shared token from old clients.
@MainActor
final class PairedDeviceTokenTests: XCTestCase {
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)
    private let sharedToken = "shared-resident-token"
    private let cliToken = "local-cli-token"

    private func makeDevices() -> CargoPairedDevices {
        CargoPairedDevices(now: { [unowned self] in self.clock })
    }

    // MARK: Store

    func testIssuedTokenIsStoredOnlyAsAHash() throws {
        let devices = makeDevices()
        let issued = devices.issue(name: "Living Room", platform: "tvOS", method: .screenCode)
        XCTAssertEqual(issued.token.count, 43)
        XCTAssertEqual(issued.device.tokenHash, CargoPairedDevices.hash(issued.token))
        XCTAssertEqual(issued.device.tokenHash.count, 64)
        XCTAssertNotEqual(issued.device.tokenHash, issued.token)

        let encoded = String(decoding: try JSONEncoder().encode(devices.state), as: UTF8.self)
        XCTAssertFalse(encoded.contains(issued.token))
        let report = String(decoding: try JSONEncoder().encode(devices.report()), as: UTF8.self)
        XCTAssertFalse(report.contains(issued.token))
        XCTAssertFalse(report.contains(issued.device.tokenHash))
    }

    func testTokensAreUniquePerDevice() {
        let devices = makeDevices()
        let first = devices.issue(name: "A", platform: nil, method: .pairingLink)
        let second = devices.issue(name: "B", platform: nil, method: .pairingLink)
        XCTAssertNotEqual(first.token, second.token)
        XCTAssertEqual(devices.device(forToken: first.token)?.id, first.device.id)
        XCTAssertEqual(devices.device(forToken: second.token)?.id, second.device.id)
    }

    func testWrongAndRevokedTokensFindNoDevice() {
        let devices = makeDevices()
        let kept = devices.issue(name: "Phone", platform: "iOS", method: .pairingLink)
        let cut = devices.issue(name: "TV", platform: "tvOS", method: .screenCode)
        XCTAssertNil(devices.device(forToken: "wrong"))
        XCTAssertNil(devices.device(forToken: ""))
        XCTAssertNil(devices.device(forToken: CargoPairedDevices.hash(kept.token)))

        XCTAssertEqual(devices.revoke(id: cut.device.id)?.id, cut.device.id)
        XCTAssertNil(devices.device(forToken: cut.token))
        XCTAssertEqual(devices.device(forToken: kept.token)?.id, kept.device.id)
        XCTAssertNil(devices.revoke(id: cut.device.id))
    }

    func testConstantTimeComparison() {
        XCTAssertTrue(CargoScreenPairingStore.constantTimeEquals("abc", "abc"))
        XCTAssertFalse(CargoScreenPairingStore.constantTimeEquals("abc", "abd"))
        XCTAssertFalse(CargoScreenPairingStore.constantTimeEquals("abc", "abcd"))
        XCTAssertFalse(CargoScreenPairingStore.constantTimeEquals("", "a"))
    }

    func testLastSeenIsWrittenAtMostEveryFiveMinutes() {
        let devices = makeDevices()
        var writes = 0
        devices.onChange = { _ in writes += 1 }
        let issued = devices.issue(name: "Phone", platform: nil, method: .pairingLink)
        XCTAssertEqual(writes, 1)
        devices.noteDeviceUse(id: issued.device.id, clientID: nil, name: nil, platform: nil)
        XCTAssertEqual(writes, 2)
        clock.addTimeInterval(60)
        devices.noteDeviceUse(id: issued.device.id, clientID: nil, name: nil, platform: nil)
        XCTAssertEqual(writes, 2)
        XCTAssertEqual(devices.state.devices.first?.lastSeenAt, clock)
        clock.addTimeInterval(301)
        devices.noteDeviceUse(id: issued.device.id, clientID: nil, name: "Kitchen iPhone", platform: "iOS")
        XCTAssertEqual(writes, 3)
        XCTAssertEqual(devices.state.devices.first?.name, "Kitchen iPhone")
    }

    func testStateSurvivesARoundTrip() throws {
        let devices = makeDevices()
        let issued = devices.issue(name: "TV", platform: "tvOS", method: .screenCode)
        let data = try JSONEncoder().encode(devices.state)
        let restored = CargoPairedDevices(state: try JSONDecoder().decode(CargoPairedDevicesState.self, from: data))
        XCTAssertEqual(restored.device(forToken: issued.token)?.id, issued.device.id)
    }

    // MARK: Router

    private func makeRouter(devices: CargoPairedDevices, presence: CargoRemotePresenceRegistry = CargoRemotePresenceRegistry(residentName: "Test Mac")) -> CargoRemoteAPIRouter {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PairedDeviceTokenTests-\(UUID().uuidString)", isDirectory: true)
        let coordinator = CargoCoordinator(store: CargoStore(stateURL: directory.appendingPathComponent("state.json")))
        return CargoRemoteAPIRouter(
            controller: CargoRemoteController(coordinator: coordinator),
            token: sharedToken,
            localCLIToken: cliToken,
            pairedDevices: devices,
            presenceRegistry: presence
        )
    }

    private func call(
        _ router: CargoRemoteAPIRouter, _ method: String = "GET", _ path: String = "/v1/presence",
        token: String?, body: String = "", address: String = "10.0.0.9", headers: [String: String] = [:]
    ) async -> CargoAPIResponse {
        var all = headers
        if let token { all["authorization"] = "Bearer \(token)" }
        return await router.handle(CargoAPIRequest(
            method: method, uri: path, headers: all, body: Data(body.utf8), remoteAddress: address
        ))
    }

    func testRouterAcceptsADeviceTokenAndRefusesAWrongOne() async {
        let devices = makeDevices()
        let issued = devices.issue(name: "Phone", platform: "iOS", method: .pairingLink)
        let router = makeRouter(devices: devices)

        let accepted = await call(router, token: issued.token)
        XCTAssertEqual(accepted.statusCode, 200)
        XCTAssertNotNil(devices.state.devices.first?.lastSeenAt)

        let wrong = await call(router, token: issued.token + "x")
        XCTAssertEqual(wrong.statusCode, 401)
        let none = await call(router, token: nil)
        XCTAssertEqual(none.statusCode, 401)
        let hash = await call(router, token: issued.device.tokenHash)
        XCTAssertEqual(hash.statusCode, 401)
    }

    func testRevokeCutsOnlyThatDevice() async throws {
        let devices = makeDevices()
        let phone = devices.issue(name: "Phone", platform: "iOS", method: .pairingLink)
        let tv = devices.issue(name: "TV", platform: "tvOS", method: .screenCode)
        let router = makeRouter(devices: devices)

        let body = #"{"id":"\#(tv.device.id.uuidString)"}"#
        let revoked = await call(router, "POST", CargoRemoteAPIRouter.localDevicesRevokePath, token: cliToken, body: body, address: "127.0.0.1")
        XCTAssertEqual(revoked.statusCode, 200)

        let tvAfter = await call(router, token: tv.token)
        XCTAssertEqual(tvAfter.statusCode, 401)
        let phoneAfter = await call(router, token: phone.token)
        XCTAssertEqual(phoneAfter.statusCode, 200)
        let shared = await call(router, token: sharedToken)
        XCTAssertEqual(shared.statusCode, 200)

        let again = await call(router, "POST", CargoRemoteAPIRouter.localDevicesRevokePath, token: cliToken, body: body, address: "127.0.0.1")
        XCTAssertEqual(again.statusCode, 404)
    }

    func testOnlyTheLocalCLITokenListsOrRevokesDevices() async {
        let devices = makeDevices()
        let phone = devices.issue(name: "Phone", platform: "iOS", method: .pairingLink)
        let router = makeRouter(devices: devices)
        let body = #"{"id":"\#(phone.device.id.uuidString)"}"#

        let byDevice = await call(router, "GET", CargoRemoteAPIRouter.localDevicesPath, token: phone.token, address: "127.0.0.1")
        XCTAssertEqual(byDevice.statusCode, 401)
        let byShared = await call(router, "POST", CargoRemoteAPIRouter.localDevicesRevokePath, token: sharedToken, body: body, address: "127.0.0.1")
        XCTAssertEqual(byShared.statusCode, 401)
        let remoteCLI = await call(router, "GET", CargoRemoteAPIRouter.localDevicesPath, token: cliToken, address: "10.0.0.9")
        XCTAssertEqual(remoteCLI.statusCode, 401)
        XCTAssertNotNil(devices.device(forToken: phone.token))

        let list = await call(router, "GET", CargoRemoteAPIRouter.localDevicesPath, token: cliToken, address: "127.0.0.1")
        XCTAssertEqual(list.statusCode, 200)
        let text = String(decoding: list.body, as: UTF8.self)
        XCTAssertTrue(text.contains(phone.device.id.uuidString.lowercased()) || text.contains(phone.device.id.uuidString))
        XCTAssertFalse(text.contains(phone.token))
        XCTAssertFalse(text.contains(phone.device.tokenHash))
    }

    func testSharedTokenStillWorksAndIsRecorded() async {
        let devices = makeDevices()
        let presence = CargoRemotePresenceRegistry(residentName: "Test Mac")
        let clientID = UUID()
        _ = presence.register(CargoRemotePresenceRegistration(id: clientID, name: "Old iPhone", platform: "iOS"))
        let router = makeRouter(devices: devices, presence: presence)

        let response = await call(router, token: sharedToken, headers: ["x-cargo-client-id": clientID.uuidString])
        XCTAssertEqual(response.statusCode, 200)
        let users = devices.report().sharedTokenUsers
        XCTAssertEqual(users.map(\.name), ["Old iPhone"])
        XCTAssertEqual(users.first?.key, clientID.uuidString.lowercased())

        devices.forgetSharedTokenUsers()
        XCTAssertTrue(devices.report().sharedTokenUsers.isEmpty)
    }

    func testCLITokenOpensNormalRoutesOnlyFromThisMac() async {
        let router = makeRouter(devices: makeDevices())
        let local = await call(router, token: cliToken, address: "127.0.0.1")
        XCTAssertEqual(local.statusCode, 200)
        let remote = await call(router, token: cliToken, address: "10.0.0.9")
        XCTAssertEqual(remote.statusCode, 401)
    }

    func testDeviceTokenNeverAppearsInTheSnapshot() async throws {
        let devices = makeDevices()
        let phone = devices.issue(name: "Phone", platform: "iOS", method: .pairingLink)
        let router = makeRouter(devices: devices)
        let snapshot = await call(router, "GET", "/v1/state", token: phone.token)
        XCTAssertEqual(snapshot.statusCode, 200)
        let text = String(decoding: snapshot.body, as: UTF8.self)
        XCTAssertFalse(text.contains(phone.token))
        XCTAssertFalse(text.contains(phone.device.tokenHash))
        XCTAssertFalse(text.contains(sharedToken))
    }

    func testMCPListsDevicesButNeverRevokes() throws {
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_paired_devices", input: [:]), ["devices", "paired"])
        let probe: [String: Any] = ["action": "revoke", "id": UUID().uuidString]
        for name in CargoMCP.toolNames {
            let arguments = (try? CargoMCP.cliArguments(forTool: name, input: probe)) ?? []
            XCTAssertFalse(arguments.starts(with: ["devices", "revoke"]), name)
        }
    }

    // MARK: Who decides a pairing (#358)

    func testOnlyADeviceOrTheCLIMayDecideAPairing() {
        XCTAssertTrue(CargoRemoteAPIRouter.mayDecidePairing(.device(UUID())))
        XCTAssertTrue(CargoRemoteAPIRouter.mayDecidePairing(.localCLI))
        XCTAssertFalse(CargoRemoteAPIRouter.mayDecidePairing(.sharedToken))
        XCTAssertFalse(CargoRemoteAPIRouter.mayDecidePairing(nil))
    }

    func testSharedTokenCannotApproveItsOwnPairing() async throws {
        let devices = makeDevices()
        let phone = devices.issue(name: "Phone", platform: "iOS", method: .pairingLink)
        var codes = ["616161", "626262"]
        let pairings = CargoScreenPairingStore(randomCode: { codes.isEmpty ? CargoScreenPairingStore.makeCode() : codes.removeFirst() })
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PairedDeviceTokenTests-\(UUID().uuidString)", isDirectory: true)
        let coordinator = CargoCoordinator(store: CargoStore(stateURL: directory.appendingPathComponent("state.json")))
        let router = CargoRemoteAPIRouter(
            controller: CargoRemoteController(coordinator: coordinator),
            token: sharedToken,
            localCLIToken: cliToken,
            pairedDevices: devices,
            presenceRegistry: CargoRemotePresenceRegistry(residentName: "Test Mac"),
            screenPairings: pairings
        )
        _ = await call(router, "POST", "/v1/pairing/requests", token: nil, body: #"{"screenName":"Den"}"#)
        _ = await call(router, "POST", "/v1/pairing/requests", token: nil, body: #"{"screenName":"Attic"}"#)

        for path in ["/v1/pairing/approve", "/v1/pairing/deny"] {
            let refused = await call(router, "POST", path, token: sharedToken, body: #"{"code":"616161"}"#)
            XCTAssertEqual(refused.statusCode, 403, path)
            let text = String(decoding: refused.body, as: UTF8.self)
            XCTAssertTrue(text.contains("pairing_needs_device_token"), path)
        }
        XCTAssertEqual(pairings.pending().count, 2)
        XCTAssertEqual(devices.state.devices.count, 1)

        let byDevice = await call(router, "POST", "/v1/pairing/approve", token: phone.token, body: #"{"code":"616161"}"#)
        XCTAssertEqual(byDevice.statusCode, 200)
        let byCLI = await call(router, "POST", "/v1/pairing/deny", token: cliToken, body: #"{"code":"626262"}"#, address: "127.0.0.1")
        XCTAssertEqual(byCLI.statusCode, 200)
        XCTAssertTrue(pairings.pending().isEmpty)
    }

    func testScreenPairingIssuesATokenThatWorks() async throws {
        let devices = makeDevices()
        let pairings = CargoScreenPairingStore(randomCode: { "515151" })
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PairedDeviceTokenTests-\(UUID().uuidString)", isDirectory: true)
        let coordinator = CargoCoordinator(store: CargoStore(stateURL: directory.appendingPathComponent("state.json")))
        let router = CargoRemoteAPIRouter(
            controller: CargoRemoteController(coordinator: coordinator),
            token: sharedToken,
            localCLIToken: cliToken,
            pairedDevices: devices,
            presenceRegistry: CargoRemotePresenceRegistry(residentName: "Test Mac"),
            screenPairings: pairings
        )

        let created = await call(router, "POST", "/v1/pairing/requests", token: nil, body: #"{"screenName":"Den","platform":"tvOS"}"#)
        let ticket = try XCTUnwrap((try JSONSerialization.jsonObject(with: created.body) as? [String: Any])?["data"] as? [String: Any])
        let requestID = try XCTUnwrap(ticket["requestID"] as? String)
        let secret = try XCTUnwrap(ticket["secret"] as? String)
        try pairings.approve(requestID: nil, code: "515151")

        let polled = await call(router, "POST", "/v1/pairing/poll", token: nil, body: #"{"requestID":"\#(requestID)","secret":"\#(secret)"}"#)
        let status = try XCTUnwrap((try JSONSerialization.jsonObject(with: polled.body) as? [String: Any])?["data"] as? [String: Any])
        let token = try XCTUnwrap(status["token"] as? String)
        XCTAssertNotEqual(token, sharedToken)

        XCTAssertEqual(devices.state.devices.count, 1)
        XCTAssertEqual(devices.state.devices.first?.name, "Den")
        XCTAssertEqual(devices.state.devices.first?.platform, "tvOS")
        XCTAssertEqual(devices.state.devices.first?.method, .screenCode)
        let works = await call(router, token: token)
        XCTAssertEqual(works.statusCode, 200)
    }
}
