import XCTest
@testable import CargoRemoteKit

final class CargoNeutralizerTests: XCTestCase {
    func testLettersAndDigitsBecomeBlocksAndTheLineKeepsItsShape() {
        XCTAssertEqual(CargoNeutralizer.blocks("12 Angry Men (1957)"), "██ █████ ███ (████)")
        XCTAssertEqual(CargoNeutralizer.blocks("Amélie"), "██████")
        XCTAssertEqual(CargoNeutralizer.blocks(""), "")
    }

    func testTheSwitchDecidesWhatIsShown() {
        let defaults = UserDefaults.standard
        defer { defaults.removeObject(forKey: CargoNeutralizer.defaultsKey) }
        defaults.set(false, forKey: CargoNeutralizer.defaultsKey)
        XCTAssertEqual(CargoNeutralizer.shown("Heat"), "Heat")
        defaults.set(true, forKey: CargoNeutralizer.defaultsKey)
        XCTAssertEqual(CargoNeutralizer.shown("Heat"), "████")
        XCTAssertNil(CargoNeutralizer.shown(nil as String?))
    }
}
