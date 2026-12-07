import CargoRemoteKit
import Foundation
import XCTest
@testable import Cargo

/// The Network setting Off (#410) and the failed sign-in counter.
@MainActor
final class RemoteAccessOffTests: XCTestCase {
    private let sharedToken = "shared-resident-token"
    private let cliToken = "local-cli-token"

    private func makeRouter(scope: CargoRemoteNetworkScope, devices: CargoPairedDevices) -> CargoRemoteAPIRouter {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RemoteAccessOffTests-\(UUID().uuidString)", isDirectory: true)
        let coordinator = CargoCoordinator(store: CargoStore(stateURL: directory.appendingPathComponent("state.json")))
        return CargoRemoteAPIRouter(
            controller: CargoRemoteController(coordinator: coordinator),
            token: sharedToken,
            localCLIToken: cliToken,
            networkScope: scope,
            pairedDevices: devices,
            presenceRegistry: CargoRemotePresenceRegistry(residentName: "Test Mac")
        )
    }

    private func call(
        _ router: CargoRemoteAPIRouter, _ path: String = "/v1/presence", token: String?, address: String = "10.0.0.9"
    ) async -> CargoAPIResponse {
        var headers: [String: String] = [:]
        if let token { headers["authorization"] = "Bearer \(token)" }
        return await router.handle(CargoAPIRequest(
            method: "GET", uri: path, headers: headers, body: Data(), remoteAddress: address
        ))
    }

    func testOffScopeBindsLoopbackAndAcceptsNoRemoteClient() {
        XCTAssertEqual(CargoRemoteNetworkScope.off.bindHost, "127.0.0.1")
        XCTAssertFalse(CargoRemoteNetworkScope.off.acceptsRemoteClients)
        XCTAssertTrue(CargoRemoteNetworkScope.localhost.acceptsRemoteClients)
        XCTAssertTrue(CargoRemoteNetworkScope.localNetwork.acceptsRemoteClients)
    }

    func testOffRefusesDeviceTokenSharedTokenAndPublicRoutes() async {
        let devices = CargoPairedDevices()
        let phone = devices.issue(name: "Phone", platform: "iOS", method: .pairingLink)
        let router = makeRouter(scope: .off, devices: devices)

        for token in [phone.token, sharedToken, nil] {
            let response = await call(router, token: token)
            XCTAssertEqual(response.statusCode, 403)
        }
        let discovery = await call(router, "/v1/discovery", token: nil)
        XCTAssertEqual(discovery.statusCode, 403)
        // A refusal for Off is not a failed sign-in.
        XCTAssertEqual(devices.authFailures.count, 0)
        XCTAssertNil(devices.state.devices.first?.lastSeenAt)
    }

    func testOffStillAnswersTheLocalCLIToken() async {
        let router = makeRouter(scope: .off, devices: CargoPairedDevices())
        let response = await call(router, token: cliToken, address: "127.0.0.1")
        XCTAssertEqual(response.statusCode, 200)
        // The CLI token from another address does not open anything.
        let remote = await call(router, token: cliToken, address: "10.0.0.9")
        XCTAssertEqual(remote.statusCode, 403)
    }

    func testOnStillAnswersDevicesAndSharedToken() async {
        let devices = CargoPairedDevices()
        let phone = devices.issue(name: "Phone", platform: "iOS", method: .pairingLink)
        let router = makeRouter(scope: .localNetwork, devices: devices)
        let byDevice = await call(router, token: phone.token)
        let byShared = await call(router, token: sharedToken)
        XCTAssertEqual(byDevice.statusCode, 200)
        XCTAssertEqual(byShared.statusCode, 200)
    }

    func testWrongTokenCountsAsAFailedSignInWithoutTheToken() async throws {
        let devices = CargoPairedDevices()
        let router = makeRouter(scope: .localNetwork, devices: devices)

        let wrong = await call(router, "/v1/state", token: "wrong-secret-value", address: "192.168.1.50")
        XCTAssertEqual(wrong.statusCode, 401)
        let missing = await call(router, "/v1/state", token: nil, address: "192.168.1.51")
        XCTAssertEqual(missing.statusCode, 401)
        let fine = await call(router, token: sharedToken)
        XCTAssertEqual(fine.statusCode, 200)

        XCTAssertEqual(devices.authFailures.count, 2)
        XCTAssertEqual(devices.authFailures.last?.address, "192.168.1.51")
        XCTAssertEqual(devices.authFailures.last?.route, "/v1/state")
        let report = String(decoding: try JSONEncoder().encode(devices.report(networkScope: .localNetwork)), as: UTF8.self)
        XCTAssertFalse(report.contains("wrong-secret-value"))
        XCTAssertTrue(report.contains("\"count\":2"))
    }
}
