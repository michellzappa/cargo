import XCTest
@testable import CargoRemoteKit

final class CargoResidentAddressTests: XCTestCase {
    func testResidentPathResolvesAgainstTheAddress() {
        CargoResidentAddress.baseURL = URL(string: "http://mini.tail.ts.net:39817")
        XCTAssertEqual(
            CargoResidentAddress.resolve("/v1/library/thumbnails/ab.jpg")?.absoluteString,
            "http://mini.tail.ts.net:39817/v1/library/thumbnails/ab.jpg"
        )
        XCTAssertEqual(CargoResidentAddress.resolve("https://i.ytimg.com/vi/x/hq.jpg")?.host, "i.ytimg.com")
        CargoResidentAddress.baseURL = nil
        XCTAssertNil(CargoResidentAddress.resolve("/v1/library/thumbnails/ab.jpg"))
    }
}
