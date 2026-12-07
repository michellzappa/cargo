import XCTest
@testable import CargoRemoteKit

final class CargoAuthFailureLogTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testEmptyLogHasNoLastFailure() {
        let log = CargoAuthFailureLog()
        XCTAssertEqual(log.count, 0)
        XCTAssertNil(log.last)
    }

    func testRecordCountsAndKeepsTimeAddressAndRoute() {
        var log = CargoAuthFailureLog()
        log.record(at: now, address: "192.168.1.20", path: "/v1/state")
        log.record(at: now.addingTimeInterval(5), address: "100.64.0.9", path: "/v1/commands")
        XCTAssertEqual(log.count, 2)
        XCTAssertEqual(log.last, CargoAuthFailure(at: now.addingTimeInterval(5), address: "100.64.0.9", route: "/v1/commands"))
        XCTAssertEqual(log.recent.map(\.route), ["/v1/commands", "/v1/state"])
    }

    func testRecentListIsCappedButCountKeepsGrowing() {
        var log = CargoAuthFailureLog()
        for index in 0..<(CargoAuthFailureLog.recentLimit + 7) {
            log.record(at: now.addingTimeInterval(Double(index)), address: nil, path: "/v1/state")
        }
        XCTAssertEqual(log.count, CargoAuthFailureLog.recentLimit + 7)
        XCTAssertEqual(log.recent.count, CargoAuthFailureLog.recentLimit)
        XCTAssertEqual(log.last?.at, now.addingTimeInterval(Double(CargoAuthFailureLog.recentLimit + 6)))
    }

    func testRouteDropsQueryAndSessionCapability() {
        XCTAssertEqual(CargoAuthFailureLog.cleanRoute("/v1/calendar.ics?token=secret"), "/v1/calendar.ics")
        XCTAssertEqual(CargoAuthFailureLog.cleanRoute("/v1/playback/stream/abc123/playlist.m3u8"), "/v1/playback/stream/...")
    }

    func testRouteIsCutAndStripsControlCharacters() {
        let long = "/" + String(repeating: "a", count: 500)
        XCTAssertLessThanOrEqual(CargoAuthFailureLog.cleanRoute(long).count, CargoAuthFailureLog.routeLimit + 3)
        XCTAssertEqual(CargoAuthFailureLog.cleanRoute("/v1/\nstate\u{7}"), "/v1/state")
        XCTAssertEqual(CargoAuthFailureLog.cleanRoute(""), "/")
    }

    func testLogRoundTripsAsJSONWithoutExtraFields() throws {
        var log = CargoAuthFailureLog()
        log.record(at: now, address: "10.0.0.2", path: "/v1/state")
        let data = try JSONEncoder().encode(log)
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys.sorted()
        XCTAssertEqual(keys, ["count", "recent"])
        XCTAssertEqual(try JSONDecoder().decode(CargoAuthFailureLog.self, from: data), log)
    }
}

final class CargoRemoteAccessPolicyTests: XCTestCase {
    func testOnAllowsEveryCaller() {
        XCTAssertEqual(CargoRemoteAccessPolicy.verdict(remoteAccessOn: true, isLocalCLI: false, isLocalPlaybackStream: false), .allow)
    }

    func testOffRefusesPairedDevicesSharedTokenAndPublicRoutes() {
        XCTAssertEqual(
            CargoRemoteAccessPolicy.verdict(remoteAccessOn: false, isLocalCLI: false, isLocalPlaybackStream: false),
            .refuseRemoteAccessOff
        )
    }

    func testOffStillServesTheLocalCLIAndLocalPlaybackStreams() {
        XCTAssertEqual(CargoRemoteAccessPolicy.verdict(remoteAccessOn: false, isLocalCLI: true, isLocalPlaybackStream: false), .allow)
        XCTAssertEqual(CargoRemoteAccessPolicy.verdict(remoteAccessOn: false, isLocalCLI: false, isLocalPlaybackStream: true), .allow)
    }
}
