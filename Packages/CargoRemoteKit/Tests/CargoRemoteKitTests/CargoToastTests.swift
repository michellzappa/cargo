import Foundation
import Testing
@testable import CargoRemoteKit

@Suite struct CargoToastTests {
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }
    private func input(_ phase: CargoLinkPhase, snapshot: Bool = true, first: Bool = false) -> CargoConnectionToastRule.Input {
        .init(phase: phase, residentName: "Studio", hasSnapshot: snapshot, isFirstConnect: first)
    }

    @Test func userDisconnectStaysSilent() {
        var rule = CargoConnectionToastRule()
        rule.update(input(.connected), now: at(0))
        let chosen = CargoConnectionToastRule.Input(
            phase: .down, residentName: "Studio", hasSnapshot: false, isFirstConnect: false, isUserDisconnected: true
        )
        rule.update(chosen, now: at(10))
        #expect(rule.toast(now: at(14)) == nil)
        #expect(rule.nextChange(now: at(14)) == nil)
        rule.update(chosen, now: at(30))
        #expect(rule.toast(now: at(40)) == nil)
        // A new connect clears the flag. A later outage shows the toast again.
        rule.update(input(.connecting), now: at(50))
        rule.update(input(.connected), now: at(51))
        rule.update(input(.down), now: at(60))
        #expect(rule.toast(now: at(63))?.message == "Can\u{2019}t reach Studio")
    }

    @Test func blipShowsNothing() {
        var rule = CargoConnectionToastRule()
        rule.update(input(.connected), now: at(0))
        rule.update(input(.down), now: at(10))
        #expect(rule.toast(now: at(11)) == nil)
        #expect(rule.nextChange(now: at(11)) == at(13))
        rule.update(input(.connected), now: at(12))
        #expect(rule.toast(now: at(12.5)) == nil)
        #expect(rule.toast(now: at(20)) == nil)
    }

    @Test func downShowsRetryAfterGrace() throws {
        var rule = CargoConnectionToastRule()
        rule.update(input(.down), now: at(0))
        let toast = try #require(rule.toast(now: at(3)))
        #expect(toast.message == "Can\u{2019}t reach Studio")
        #expect(toast.detail == "Showing saved data")
        #expect(toast.actionLabel == "Try Again")
        #expect(toast.dismissal == .sticky)
    }

    @Test func noDetailWithoutSnapshot() throws {
        var rule = CargoConnectionToastRule()
        rule.update(input(.down, snapshot: false), now: at(0))
        #expect(try #require(rule.toast(now: at(4))).detail == nil)
    }

    @Test func reconnectingShowsAfterGraceOnly() throws {
        var rule = CargoConnectionToastRule()
        rule.update(input(.connecting), now: at(0))
        #expect(rule.toast(now: at(2.9)) == nil)
        let toast = try #require(rule.toast(now: at(3)))
        #expect(toast.message == "Reconnecting to Studio…")
        #expect(toast.showsProgress)
    }

    @Test func retryKeepsTheOutageClock() throws {
        var rule = CargoConnectionToastRule()
        rule.update(input(.down), now: at(0))
        rule.update(input(.connecting), now: at(5))
        #expect(try #require(rule.toast(now: at(5))).message == "Reconnecting to Studio…")
        rule.update(input(.down), now: at(6))
        #expect(try #require(rule.toast(now: at(6))).message == "Can\u{2019}t reach Studio")
        #expect(rule.nextChange(now: at(6)) == at(10))
        #expect(rule.toast(now: at(10)) == nil)
        rule.update(input(.connecting), now: at(15))
        #expect(rule.toast(now: at(15)) == nil)
        #expect(rule.nextChange(now: at(15)) == nil)
    }

    @Test func recoveryShowsConnectedForTwoSeconds() throws {
        var rule = CargoConnectionToastRule()
        rule.update(input(.down), now: at(0))
        rule.update(input(.connected), now: at(10))
        let toast = try #require(rule.toast(now: at(11.9)))
        #expect(toast.message == "Connected")
        #expect(toast.dismissal == .after(2))
        #expect(rule.toast(now: at(12)) == nil)
        #expect(rule.nextChange(now: at(11)) == at(12))
        #expect(rule.nextChange(now: at(12)) == nil)
    }

    private func restoring(_ phase: CargoLinkPhase) -> CargoConnectionToastRule.Input {
        .init(phase: phase, residentName: "Studio", hasSnapshot: true, isFirstConnect: false, isRestoring: true)
    }

    @Test func fastRestoreShowsNothing() {
        var rule = CargoConnectionToastRule()
        rule.update(restoring(.connecting), now: at(0))
        #expect(rule.toast(now: at(1)) == nil)
        #expect(rule.nextChange(now: at(1)) == at(1.5))
        rule.update(input(.connected), now: at(1.2))
        #expect(rule.toast(now: at(1.3)) == nil)
    }

    @Test func slowRestoreSaysConnectingThenConnected() throws {
        var rule = CargoConnectionToastRule()
        rule.update(restoring(.connecting), now: at(0))
        let toast = try #require(rule.toast(now: at(2)))
        #expect(toast.id == "connection.restoring")
        #expect(toast.message == "Connecting to Studio…")
        #expect(!toast.showsProgress)
        rule.update(input(.connected), now: at(2.5))
        #expect(rule.toast(now: at(3))?.id == "connection.connected")
    }

    @Test func failedRestoreStaysUntilTheResidentAnswers() throws {
        var rule = CargoConnectionToastRule()
        rule.update(restoring(.connecting), now: at(0))
        rule.update(restoring(.down), now: at(4))
        let toast = try #require(rule.toast(now: at(60)))
        #expect(toast.id == "connection.down")
        #expect(toast.detail == "Showing saved data")
        #expect(rule.nextChange(now: at(60)) == nil)
        rule.update(restoring(.connecting), now: at(75))
        #expect(rule.toast(now: at(75))?.id == "connection.restoring")
        rule.update(input(.connected), now: at(76))
        #expect(rule.toast(now: at(76))?.id == "connection.connected")
    }

    @Test func firstConnectNeverShowsAToast() {
        var rule = CargoConnectionToastRule()
        rule.update(input(.down, first: true), now: at(0))
        #expect(rule.toast(now: at(30)) == nil)
        rule.update(input(.connected, first: true), now: at(31))
        #expect(rule.toast(now: at(31)) == nil)
    }

    @Test func unknownNameReadsYourMac() throws {
        var rule = CargoConnectionToastRule()
        rule.update(.init(phase: .down, residentName: nil, hasSnapshot: false, isFirstConnect: false), now: at(0))
        #expect(try #require(rule.toast(now: at(3))).message == "Can\u{2019}t reach your Mac")
    }

    @Test func orderIsConnectionUndoError() {
        let error = CargoToast.error(message: "x")
        let undo = CargoToast.undo(message: "y", actionLabel: "Undo")
        let connection = CargoToast(id: "c", kind: .connection, symbol: "s", message: "z")
        #expect(CargoToast.ordered([error, undo, nil, connection]).map(\.id) == ["c", "undo", "error"])
    }
}
