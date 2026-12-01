import enum CargoRemoteKit.CargoRemotePlayerStatus
import struct CargoRemoteKit.CargoRemoteKnownScreen
import struct CargoRemoteKit.CargoRemotePlayerState
import Foundation
import XCTest
@testable import Cargo

final class DeviceListTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let phone = UUID()
    private let tv = UUID()
    private let sleepingTV = UUID()
    private let oldTV = UUID()

    private func peer(_ id: UUID, _ name: String, _ platform: String, ago: TimeInterval = 7200) -> CargoRemotePeer {
        CargoRemotePeer(id: id, name: name, platform: platform, connectedAt: now - ago, lastSeenAt: now)
    }

    private func player(_ id: UUID, status: CargoRemotePlayerStatus = .playing, season: Int? = 2, episode: Int? = 3) -> CargoRemotePlayerState {
        CargoRemotePlayerState(
            screenID: id, screenName: "x", platform: "tvOS", status: status,
            title: "The Bear", season: season, episode: episode,
            positionSeconds: 600, durationSeconds: 2400, updatedAt: now
        )
    }

    private func build(thisDevice: UUID?, players: [CargoRemotePlayerState] = []) -> [CargoDeviceListItem] {
        CargoDeviceListItem.build(
            residentName: "Studio Mac",
            peers: [peer(tv, "Living Room", "tvOS"), peer(phone, "Ana's iPhone", "iOS")],
            knownScreens: [
                CargoRemoteKnownScreen(id: tv, name: "Living Room", lastSeenAt: now),
                CargoRemoteKnownScreen(id: sleepingTV, name: "Bedroom", lastSeenAt: now - 86_400),
                CargoRemoteKnownScreen(id: oldTV, name: "Office", lastSeenAt: now - 5 * 86_400)
            ],
            players: players,
            thisDeviceID: thisDevice
        )
    }

    func testKindMapping() {
        XCTAssertEqual(CargoDeviceListItem.Kind(platform: "macOS", name: "Mac"), .mac)
        XCTAssertEqual(CargoDeviceListItem.Kind(platform: "iOS", name: "Ana's iPhone"), .iPhone)
        XCTAssertEqual(CargoDeviceListItem.Kind(platform: "iOS", name: "Ana's iPad"), .iPad)
        XCTAssertEqual(CargoDeviceListItem.Kind(platform: "iPadOS", name: "x"), .iPad)
        XCTAssertEqual(CargoDeviceListItem.Kind(platform: "tvOS", name: "x"), .appleTV)
        XCTAssertEqual(CargoDeviceListItem.Kind(platform: "visionOS", name: "x"), .other)
        XCTAssertEqual(CargoDeviceListItem.symbolName(kind: .mac, name: "Ana's MacBook Pro"), "laptopcomputer")
        XCTAssertEqual(CargoDeviceListItem.symbolName(kind: .mac, name: "Mac mini"), "desktopcomputer")
        XCTAssertEqual(CargoDeviceListItem.symbolName(kind: .other, name: "x"), "questionmark.circle")
    }

    func testSortsResidentThenThisDeviceThenOnlineThenOfflineByRecency() {
        let items = build(thisDevice: phone)
        XCTAssertEqual(items.map(\.name), ["Studio Mac", "Ana's iPhone", "Living Room", "Bedroom", "Office"])
        XCTAssertTrue(items[0].isResident)
        XCTAssertTrue(items[1].isThisDevice)
        XCTAssertEqual(items.map(\.status), [.online, .online, .online, .offline, .offline])
    }

    func testResidentIsThisDeviceOnTheMac() {
        let items = build(thisDevice: nil)
        XCTAssertTrue(items[0].isThisDevice)
        XCTAssertEqual(items[0].tags, ["This device", "Resident"])
        XCTAssertEqual(items.filter(\.isThisDevice).count, 1)
        XCTAssertEqual(items.map(\.name), ["Studio Mac", "Ana's iPhone", "Living Room", "Bedroom", "Office"])
    }

    func testOnlineScreenIsNotListedTwice() {
        let items = build(thisDevice: phone)
        XCTAssertEqual(items.filter { $0.name == "Living Room" }.count, 1)
        XCTAssertEqual(items.first { $0.name == "Living Room" }?.role, .screen)
        XCTAssertEqual(items.first { $0.name == "Ana's iPhone" }?.role, .controller)
        XCTAssertEqual(items.first { $0.name == "Bedroom" }?.status, .offline)
        XCTAssertEqual(items.first { $0.name == "Bedroom" }?.kind, .appleTV)
    }

    func testNowPlayingTextAndProgress() {
        let items = build(thisDevice: phone, players: [player(tv)])
        let living = items.first { $0.name == "Living Room" }
        XCTAssertEqual(living?.nowPlayingText, "Playing The Bear S02E03")
        XCTAssertEqual(living?.progress ?? 0, 0.25, accuracy: 0.0001)
        let paused = build(thisDevice: phone, players: [player(tv, status: .paused, season: nil, episode: nil)])
        XCTAssertEqual(paused.first { $0.name == "Living Room" }?.nowPlayingText, "Paused The Bear")
        let idle = build(thisDevice: phone, players: [player(tv, status: .idle)])
        XCTAssertNil(idle.first { $0.name == "Living Room" }?.nowPlayingText)
        XCTAssertNil(items.first { $0.name == "Ana's iPhone" }?.nowPlayingText)
    }

    func testDetailText() {
        let items = build(thisDevice: phone)
        XCTAssertTrue(items[1].detailText(now: now).hasPrefix("Controller · iPhone · Connected "))
        XCTAssertTrue(items[3].detailText(now: now).hasPrefix("Screen · Apple TV · Last seen "))
        XCTAssertEqual(items[0].detailText(now: now), "Mac · Online")
        XCTAssertEqual(CargoDeviceListItem.relative(now - 10, now: now), "just now")
    }

    func testPresenceDecodesWithoutKnownScreens() throws {
        let json = #"{"residentName":"Mac","revision":3,"generatedAt":"2026-01-01T00:00:00Z","clients":[]}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let presence = try decoder.decode(CargoRemotePresence.self, from: Data(json.utf8))
        XCTAssertTrue(presence.knownScreens.isEmpty)
    }
}
