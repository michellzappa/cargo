import XCTest
@testable import CargoRemoteKit

final class CargoPosterPlaceholdersTests: XCTestCase {
    func testFirstLoadShowsPlaceholders() {
        XCTAssertEqual(
            CargoPosterPlaceholders.phase(itemCount: 0, isLoading: true, hasLoaded: false, count: 8),
            .placeholders(count: 8)
        )
        // Before the load starts, the view still holds its layout.
        XCTAssertEqual(
            CargoPosterPlaceholders.phase(itemCount: 0, isLoading: false, hasLoaded: false),
            .placeholders(count: CargoPosterPlaceholders.gridCount)
        )
    }

    func testRefreshKeepsLoadedCards() {
        XCTAssertEqual(CargoPosterPlaceholders.phase(itemCount: 3, isLoading: true, hasLoaded: true), .content)
        XCTAssertEqual(CargoPosterPlaceholders.phase(itemCount: 3, isLoading: false, hasLoaded: true, error: "Offline"), .content)
    }

    func testEmptyAndErrorStayDistinct() {
        XCTAssertEqual(CargoPosterPlaceholders.phase(itemCount: 0, isLoading: false, hasLoaded: true), .empty)
        XCTAssertEqual(
            CargoPosterPlaceholders.phase(itemCount: 0, isLoading: false, hasLoaded: false, error: "Offline"),
            .failed("Offline")
        )
    }

    func testRetryAfterAnErrorShowsPlaceholders() {
        XCTAssertTrue(
            CargoPosterPlaceholders.phase(itemCount: 0, isLoading: true, hasLoaded: false, error: "Offline").isPlaceholder
        )
    }

    func testPlaceholdersHaveThePosterShape() {
        XCTAssertEqual(CargoPosterPlaceholders.posterAspect, 2.0 / 3.0, accuracy: 0.0001)
        XCTAssertEqual(CargoPosterPlaceholders.phase(itemCount: 0, isLoading: true, hasLoaded: false, count: 0), .placeholders(count: 1))
    }
}
