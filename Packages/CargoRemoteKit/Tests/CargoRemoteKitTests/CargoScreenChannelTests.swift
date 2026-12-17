import Foundation
import XCTest
@testable import CargoRemoteKit

@MainActor
private final class FakePlayer: CargoScreenPlayer {
    var calls: [String] = []
    var screenReport = CargoScreenPlayerReport(status: .playing, libraryItemID: "movie:fixture", positionSeconds: 100)

    func pause() { calls.append("pause") }
    func resume() { calls.append("resume") }
    func seek(to seconds: Double) async { calls.append("seek \(Int(seconds))") }
    func skip(by seconds: Double) async { calls.append("skip \(Int(seconds))") }
    func selectSubtitle(trackID: String?) { calls.append("subtitle \(trackID ?? "off")") }
    func selectAudio(trackID: String) { calls.append("audio \(trackID)") }
    func setSleepTimer(_ setting: CargoSleepTimerSetting) { calls.append("sleep \(setting.title)") }
    func stepVolume(_ step: Int) { calls.append("volume \(step)") }
    func setMuted(_ muted: Bool) { calls.append("mute \(muted)") }
    func useSubtitle(language: String) { calls.append("use subtitle \(language)") }
}

@MainActor
private final class FakeHost: CargoScreenHost {
    var player: FakePlayer?
    var calls: [String] = []
    var screenPlayer: (any CargoScreenPlayer)? { player }
    var screenName = "Phone"
    var screenIsInFront = true
    var snapshot: CargoRemoteSnapshot?

    func screenPlay(itemID: String, season: Int?, episode: Int?, startAt: Double?, issuedBy: String) async {
        calls.append("play \(itemID) \(startAt.map { "\(Int($0))" } ?? "resume") from \(issuedBy)")
    }
    func screenStop() { calls.append("stop") }
    func screenResidentAnswered(_ api: CargoRemoteAPIClient) {}
    func screenReregister(_ api: CargoRemoteAPIClient) async -> Bool { false }
    func screenTick() {}
}

@MainActor
final class CargoScreenChannelTests: XCTestCase {
    private func state(platform: String, status: CargoRemotePlayerStatus, inFront: Bool = true, name: String = "Screen") -> CargoRemotePlayerState {
        CargoRemotePlayerState(
            screenID: UUID(), screenName: name, platform: platform, status: status, inFront: inFront, updatedAt: Date()
        )
    }

    private func command(_ action: CargoRemotePlayerAction) -> CargoRemotePlayerCommand {
        CargoRemotePlayerCommand(targetScreenID: UUID(), issuedByName: "Kitchen iPhone", issuedAt: Date(), action: action)
    }

    func testAppleTVIsAlwaysAScreenAndAnIPhoneOnlyWhileItsPlayerIsOpenInFront() {
        XCTAssertTrue(CargoScreenList.isPlayTarget(state(platform: "tvOS", status: .idle, inFront: false)))
        XCTAssertTrue(CargoScreenList.isPlayTarget(state(platform: "iOS", status: .playing)))
        XCTAssertTrue(CargoScreenList.isPlayTarget(state(platform: "iOS", status: .paused)))
        XCTAssertFalse(CargoScreenList.isPlayTarget(state(platform: "iOS", status: .idle)))
        XCTAssertFalse(CargoScreenList.isPlayTarget(state(platform: "iOS", status: .playing, inFront: false)))
    }

    func testTargetsListAppleTVsFirstAndLeaveOutTheAskingDevice() {
        let phone = state(platform: "iOS", status: .playing, name: "A Phone")
        let closedPhone = state(platform: "iOS", status: .idle, name: "B Phone")
        let tv = state(platform: "tvOS", status: .idle, name: "Living Room")
        XCTAssertEqual(CargoScreenList.targets([phone, closedPhone, tv]).map(\.screenID), [tv.screenID, phone.screenID])
        XCTAssertEqual(CargoScreenList.targets([phone, tv], excluding: phone.screenID).map(\.screenID), [tv.screenID])
        XCTAssertEqual(CargoHandoff.targets(from: tv, among: [phone, closedPhone, tv]).map(\.screenID), [phone.screenID])
    }

    func testCommandsRunOnThePlayer() async {
        let host = FakeHost()
        let player = FakePlayer()
        host.player = player
        let channel = CargoScreenChannel(clientID: UUID(), platform: "iOS", defaults: UserDefaults(suiteName: UUID().uuidString)!)
        channel.host = host
        for action: CargoRemotePlayerAction in [
            .pause, .resume, .seek(seconds: 90), .skip(seconds: -10), .setSubtitle(trackID: nil),
            .setSubtitle(trackID: "sub-1"), .setAudio(trackID: "aud-0"), .sleepTimer(.minutes(30))
        ] {
            await channel.run(command(action))
        }
        XCTAssertEqual(player.calls, [
            "pause", "resume", "seek 90", "skip -10", "subtitle off", "subtitle sub-1", "audio aud-0", "sleep 30 minutes"
        ])
        await channel.run(command(.play(libraryItemID: "show:x", season: 1, episode: 2, startAt: nil)))
        await channel.run(command(.stop))
        XCTAssertEqual(host.calls, ["play show:x resume from Kitchen iPhone", "stop"])
        XCTAssertNil(channel.currentError)
    }

    func testSleepTimerWithoutAPlayerAndMissingNextEpisodeReportAnError() async {
        let host = FakeHost()
        let channel = CargoScreenChannel(clientID: UUID(), platform: "iOS", defaults: UserDefaults(suiteName: UUID().uuidString)!)
        channel.host = host
        await channel.run(command(.sleepTimer(.minutes(15))))
        XCTAssertEqual(channel.currentError, CargoScreenChannel.noPlayerForSleepTimer)

        host.player = FakePlayer()
        await channel.run(command(.nextEpisode))
        XCTAssertEqual(channel.currentError, CargoScreenChannel.noNextEpisode)
        XCTAssertTrue(host.calls.isEmpty)
    }

    func testUseSubtitleRunsOnThePlayerAndReportsAnErrorWithoutOne() async {
        let host = FakeHost()
        let channel = CargoScreenChannel(clientID: UUID(), platform: "tvOS", defaults: UserDefaults(suiteName: UUID().uuidString)!)
        channel.host = host
        await channel.run(command(.useSubtitle(language: "pt-br")))
        XCTAssertEqual(channel.currentError, CargoScreenChannel.noPlayerForSubtitle)

        let player = FakePlayer()
        host.player = player
        await channel.run(command(.useSubtitle(language: "en")))
        XCTAssertEqual(player.calls, ["use subtitle en"])
        XCTAssertTrue(host.calls.isEmpty)
    }

    func testSignatureIgnoresPositionButNotTracksOrFront() {
        let base = CargoRemotePlayerState(screenID: UUID(), screenName: "Phone", platform: "iOS", status: .playing, positionSeconds: 10, updatedAt: Date())
        let moved = CargoRemotePlayerState(screenID: base.screenID, screenName: "Phone", platform: "iOS", status: .playing, positionSeconds: 20, updatedAt: Date())
        let behind = CargoRemotePlayerState(screenID: base.screenID, screenName: "Phone", platform: "iOS", status: .playing, positionSeconds: 10, inFront: false, updatedAt: Date())
        XCTAssertEqual(CargoScreenChannel.signature(of: base), CargoScreenChannel.signature(of: moved))
        XCTAssertNotEqual(CargoScreenChannel.signature(of: base), CargoScreenChannel.signature(of: behind))
    }

    func testWithdrawalRoundTrips() throws {
        let data = try JSONEncoder().encode(CargoRemotePlayerWithdrawal(removed: true))
        XCTAssertEqual(try JSONDecoder().decode(CargoRemotePlayerWithdrawal.self, from: data), CargoRemotePlayerWithdrawal(removed: true))
    }
}
