import XCTest
@testable import CargoRemoteKit

final class CargoTitlePlayingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func state(inLibrary: Bool = true) throws -> CargoTitleState {
        let ref = try XCTUnwrap(CargoTitleRef(mediaType: .movie, tmdbID: 949, imdbID: nil))
        return CargoTitleState(ref: ref, libraryItemIDs: inLibrary ? ["heat"] : [])
    }

    private func screen(
        _ name: String = "Living Room", platform: String = "tvOS",
        status: CargoRemotePlayerStatus = .playing, item: String? = "heat", inFront: Bool = true
    ) -> CargoRemotePlayerState {
        CargoRemotePlayerState(
            screenID: UUID(), screenName: name, platform: platform, status: status,
            libraryItemID: item, inFront: inFront, updatedAt: now
        )
    }

    private func row(_ state: CargoTitleState, on screen: CargoRemotePlayerState?) -> CargoTitlePageRow {
        let playing = screen.flatMap {
            CargoScreenList.playingScreen(for: state, among: [$0], excluding: nil)
        }
        return CargoTitleMenu.pageRow(
            for: state, supported: Set(CargoTitleAction.allCases), playTitle: "Resume S2 E4", playingOn: playing
        )
    }

    func testPlayingAndLoadingNameTheScreen() throws {
        for status in [CargoRemotePlayerStatus.playing, .loading] {
            let screen = screen(status: status)
            let row = row(try state(), on: screen)
            XCTAssertEqual(row.primary?.action, .play)
            XCTAssertEqual(row.primary?.title, "Playing on Living Room")
            XCTAssertEqual(row.primary?.symbolName, CargoTitleMenu.playingSymbol)
            XCTAssertEqual(row.playingOn, screen)
        }
    }

    func testPausedSaysPaused() throws {
        XCTAssertEqual(row(try state(), on: screen(status: .paused)).primary?.title, "Paused on Living Room")
    }

    func testScreenThatDoesNotHoldTheTitleChangesNothing() throws {
        let screens = [
            screen(status: .idle), screen(status: .ended), screen(status: .failed),
            screen(item: "ronin"), screen(item: nil), screen(inFront: false),
        ]
        for screen in screens {
            let row = row(try state(), on: screen)
            XCTAssertEqual(row.primary?.title, "Resume S2 E4")
            XCTAssertNil(row.playingOn)
        }
    }

    func testTheAskingScreenDoesNotCount() throws {
        let own = screen()
        XCTAssertNil(CargoScreenList.playingScreen(for: try state(), among: [own], excluding: own.screenID))
    }

    func testAppleTVComesBeforeIPhone() throws {
        let phone = screen("iPhone", platform: "iOS")
        let television = screen()
        XCTAssertEqual(
            CargoScreenList.playingScreen(for: try state(), among: [phone, television], excluding: nil), television
        )
    }

    func testTitleOutsideTheLibraryChangesNothing() throws {
        let state = try state(inLibrary: false)
        XCTAssertNil(CargoScreenList.playingScreen(for: state, among: [screen()], excluding: nil))
        let row = CargoTitleMenu.pageRow(
            for: state, supported: Set(CargoTitleAction.allCases), playingOn: screen()
        )
        XCTAssertEqual(row.primary?.action, .get)
        XCTAssertNil(row.playingOn)
    }
}
