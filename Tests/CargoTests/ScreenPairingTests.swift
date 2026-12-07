import Foundation
import XCTest
@testable import Cargo

@MainActor
final class ScreenPairingTests: XCTestCase {
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeStore(codes: [String] = []) -> CargoScreenPairingStore {
        var queue = codes
        var secrets = 0
        return CargoScreenPairingStore(
            now: { [unowned self] in self.clock },
            randomCode: { queue.isEmpty ? CargoScreenPairingStore.makeCode() : queue.removeFirst() },
            randomSecret: { secrets += 1; return "secret-\(secrets)" }
        )
    }

    func testCodesHaveSixDigitsAndSecretsAreLong() {
        for _ in 0..<200 {
            let code = CargoScreenPairingStore.makeCode()
            XCTAssertEqual(code.count, 6)
            XCTAssertTrue(code.allSatisfy(\.isNumber))
        }
        let secret = CargoScreenPairingStore.makeSecret()
        XCTAssertEqual(secret.count, 43) // 32 bytes as unpadded base64url
        XCTAssertNotEqual(secret, CargoScreenPairingStore.makeSecret())
    }

    func testApproveThenPollReturnsApprovedOnce() throws {
        let store = makeStore(codes: ["123456"])
        let created = try store.create(screenName: "Living Room", platform: "tvOS", address: "10.0.0.5")
        XCTAssertEqual(store.pending().map(\.code), ["123456"])
        XCTAssertEqual(try store.poll(requestID: created.requestID, secret: created.secret, address: "10.0.0.5"), .pending)

        try store.approve(requestID: nil, code: "123456")
        XCTAssertTrue(store.pending().isEmpty)
        XCTAssertEqual(try store.poll(requestID: created.requestID, secret: created.secret, address: "10.0.0.5"), .approved)
        // The token goes out once. A second poll gets nothing.
        XCTAssertEqual(try store.poll(requestID: created.requestID, secret: created.secret, address: "10.0.0.5"), .expired)
    }

    func testWrongSecretLearnsNothing() throws {
        let store = makeStore(codes: ["111111"])
        let created = try store.create(screenName: "TV", platform: nil, address: nil)
        try store.approve(requestID: created.requestID, code: nil)
        XCTAssertEqual(try store.poll(requestID: created.requestID, secret: "wrong", address: nil), .expired)
        XCTAssertEqual(try store.poll(requestID: UUID(), secret: created.secret, address: nil), .expired)
        // The real screen still collects.
        XCTAssertEqual(try store.poll(requestID: created.requestID, secret: created.secret, address: nil), .approved)
    }

    func testDenyReachesTheScreen() throws {
        let store = makeStore()
        let created = try store.create(screenName: "TV", platform: nil, address: nil)
        try store.deny(requestID: created.requestID, code: nil)
        XCTAssertEqual(try store.poll(requestID: created.requestID, secret: created.secret, address: nil), .denied)
    }

    func testRequestsExpireAfterFiveMinutes() throws {
        let store = makeStore(codes: ["222222"])
        let created = try store.create(screenName: "TV", platform: nil, address: nil)
        clock.addTimeInterval(299)
        XCTAssertEqual(store.pending().count, 1)
        clock.addTimeInterval(2)
        XCTAssertTrue(store.pending().isEmpty)
        XCTAssertThrowsError(try store.approve(requestID: nil, code: "222222")) {
            XCTAssertEqual($0 as? CargoScreenPairingStore.DecisionError, .notFound)
        }
        XCTAssertEqual(try store.poll(requestID: created.requestID, secret: created.secret, address: nil), .expired)
    }

    func testCodeMismatchOnApprove() throws {
        let store = makeStore(codes: ["333333"])
        let created = try store.create(screenName: "TV", platform: nil, address: nil)
        XCTAssertThrowsError(try store.approve(requestID: created.requestID, code: "999999")) {
            XCTAssertEqual($0 as? CargoScreenPairingStore.DecisionError, .codeMismatch)
        }
        XCTAssertEqual(store.pending().count, 1)
    }

    func testCreateIsRateLimitedPerAddress() throws {
        let store = makeStore()
        for _ in 0..<CargoScreenPairingStore.createLimit {
            _ = try store.create(screenName: "TV", platform: nil, address: "10.0.0.5")
        }
        XCTAssertThrowsError(try store.create(screenName: "TV", platform: nil, address: "10.0.0.5")) {
            XCTAssertEqual($0 as? CargoScreenPairingStore.StoreError, .rateLimited)
        }
        // Another address has its own budget.
        _ = try store.create(screenName: "TV", platform: nil, address: "10.0.0.6")
        clock.addTimeInterval(61)
        _ = try store.create(screenName: "TV", platform: nil, address: "10.0.0.5")
    }

    func testOpenRequestsAreCapped() throws {
        let store = makeStore()
        for index in 0..<8 {
            _ = try store.create(screenName: "TV", platform: nil, address: "10.0.0.\(index)")
        }
        XCTAssertThrowsError(try store.create(screenName: "TV", platform: nil, address: "10.0.1.1")) {
            XCTAssertEqual($0 as? CargoScreenPairingStore.StoreError, .tooManyOpenRequests)
        }
        XCTAssertEqual(Set(store.pending().map(\.code)).count, 8)
    }

    func testScreenNameIsCleaned() {
        XCTAssertEqual(CargoScreenPairingStore.sanitizedName("  \n "), "Apple TV")
        XCTAssertEqual(CargoScreenPairingStore.sanitizedName("Living\u{0007} Room"), "Living Room")
        XCTAssertEqual(CargoScreenPairingStore.sanitizedName(String(repeating: "a", count: 90)).count, 40)
    }

    // MARK: Router

    /// A paired phone's own token. Only a device token or the CLI token decides a pairing (#358).
    private var phoneToken = ""

    private func makeRouter(store: CargoScreenPairingStore) -> CargoRemoteAPIRouter {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScreenPairingTests-\(UUID().uuidString)", isDirectory: true)
        let coordinator = CargoCoordinator(store: CargoStore(stateURL: directory.appendingPathComponent("state.json")))
        let devices = CargoPairedDevices()
        phoneToken = devices.issue(name: "Phone", platform: "iOS", method: .pairingLink).token
        return CargoRemoteAPIRouter(
            controller: CargoRemoteController(coordinator: coordinator),
            token: "resident-token",
            pairedDevices: devices,
            presenceRegistry: CargoRemotePresenceRegistry(residentName: "Test Mac"),
            screenPairings: store
        )
    }

    private func call(
        _ router: CargoRemoteAPIRouter, _ method: String, _ path: String,
        body: String = "", token: Bool = false, sharedToken: Bool = false, address: String = "10.0.0.9"
    ) async throws -> (status: Int, json: [String: Any]) {
        var headers: [String: String] = [:]
        if token { headers["authorization"] = "Bearer \(phoneToken)" }
        if sharedToken { headers["authorization"] = "Bearer resident-token" }
        let response = await router.handle(CargoAPIRequest(
            method: method, uri: path,
            headers: headers,
            body: Data(body.utf8), remoteAddress: address
        ))
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        return (response.statusCode, json)
    }

    func testRouterFlowDeliversTokenOnceToTheScreen() async throws {
        let router = makeRouter(store: makeStore(codes: ["424242"]))

        let created = try await call(router, "POST", "/v1/pairing/requests", body: #"{"screenName":"Den"}"#)
        XCTAssertEqual(created.status, 200)
        let ticket = try XCTUnwrap(created.json["data"] as? [String: Any])
        let requestID = try XCTUnwrap(ticket["requestID"] as? String)
        let secret = try XCTUnwrap(ticket["secret"] as? String)
        XCTAssertEqual(ticket["code"] as? String, "424242")
        XCTAssertEqual(ticket["residentName"] as? String, "Test Mac")
        XCTAssertNil(ticket["token"])

        let pollBody = #"{"requestID":"\#(requestID)","secret":"\#(secret)"}"#
        let waiting = try await call(router, "POST", "/v1/pairing/poll", body: pollBody)
        XCTAssertEqual((waiting.json["data"] as? [String: Any])?["state"] as? String, "pending")
        XCTAssertNil((waiting.json["data"] as? [String: Any])?["token"])

        // Listing and deciding need the bearer token.
        let anonymousList = try await call(router, "GET", "/v1/pairing/requests")
        XCTAssertEqual(anonymousList.status, 401)
        let anonymousApprove = try await call(router, "POST", "/v1/pairing/approve", body: #"{"code":"424242"}"#)
        XCTAssertEqual(anonymousApprove.status, 401)
        let list = try await call(router, "GET", "/v1/pairing/requests", token: true)
        XCTAssertEqual((list.json["data"] as? [[String: Any]])?.count, 1)
        XCTAssertNil((list.json["data"] as? [[String: Any]])?.first?["secret"])

        // The shared token lists but cannot decide (#358).
        let sharedApprove = try await call(router, "POST", "/v1/pairing/approve", body: #"{"code":"424242"}"#, sharedToken: true)
        XCTAssertEqual(sharedApprove.status, 403)
        XCTAssertEqual((sharedApprove.json["error"] as? [String: Any])?["code"] as? String, "pairing_needs_device_token")
        let sharedDeny = try await call(router, "POST", "/v1/pairing/deny", body: #"{"code":"424242"}"#, sharedToken: true)
        XCTAssertEqual(sharedDeny.status, 403)
        let stillWaiting = try await call(router, "POST", "/v1/pairing/poll", body: pollBody)
        XCTAssertEqual((stillWaiting.json["data"] as? [String: Any])?["state"] as? String, "pending")

        let approve = try await call(router, "POST", "/v1/pairing/approve", body: #"{"code":"424242"}"#, token: true)
        XCTAssertEqual(approve.status, 200)

        let approved = try await call(router, "POST", "/v1/pairing/poll", body: pollBody)
        let data = try XCTUnwrap(approved.json["data"] as? [String: Any])
        XCTAssertEqual(data["state"] as? String, "approved")
        // The screen gets its own device token, never the shared resident token.
        let deviceToken = try XCTUnwrap(data["token"] as? String)
        XCTAssertNotEqual(deviceToken, "resident-token")
        XCTAssertEqual(deviceToken.count, 43)

        let again = try await call(router, "POST", "/v1/pairing/poll", body: pollBody)
        let second = try XCTUnwrap(again.json["data"] as? [String: Any])
        XCTAssertEqual(second["state"] as? String, "expired")
        XCTAssertNil(second["token"])
    }

    func testRouterRateLimitAnswers429() async throws {
        let router = makeRouter(store: makeStore())
        for _ in 0..<CargoScreenPairingStore.createLimit {
            let ok = try await call(router, "POST", "/v1/pairing/requests", body: #"{"screenName":"TV"}"#)
            XCTAssertEqual(ok.status, 200)
        }
        let limited = try await call(router, "POST", "/v1/pairing/requests", body: #"{"screenName":"TV"}"#)
        XCTAssertEqual(limited.status, 429)
    }

    func testRouterRejectsBadCodes() async throws {
        let router = makeRouter(store: makeStore())
        let short = try await call(router, "POST", "/v1/pairing/approve", body: #"{"code":"12"}"#, token: true)
        XCTAssertEqual(short.status, 400)
        let unknown = try await call(router, "POST", "/v1/pairing/deny", body: #"{"code":"123456"}"#, token: true)
        XCTAssertEqual(unknown.status, 404)
    }

    func testTXTRecordHoldsNoSecrets() {
        let id = UUID()
        let record = CargoBonjourAdvertiser.txtRecord(id: id, name: "Mini")
        XCTAssertEqual(Set(record.keys), ["id", "name", "api"])
        XCTAssertEqual(String(data: record["id"] ?? Data(), encoding: .utf8), id.uuidString.lowercased())
    }
}
