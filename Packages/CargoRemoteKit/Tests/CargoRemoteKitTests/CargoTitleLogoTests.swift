import CargoRemoteKit
import XCTest

final class CargoTitleLogoTests: XCTestCase {
    private typealias Candidate = CargoTitleLogo.Candidate

    func testPrefersEnglishThenNoLanguageAndSkipsOtherLanguages() {
        let logos = [
            Candidate(filePath: "/pt.png", language: "pt", voteAverage: 9),
            Candidate(filePath: "/none.png", language: nil, voteAverage: 8),
            Candidate(filePath: "/en.png", language: "en", voteAverage: 1)
        ]
        XCTAssertEqual(CargoTitleLogo.pick(logos), "https://image.tmdb.org/t/p/w500/en.png")
        XCTAssertEqual(CargoTitleLogo.pick(Array(logos.prefix(2))), "https://image.tmdb.org/t/p/w500/none.png")
        XCTAssertNil(CargoTitleLogo.pick([logos[0]]))
        XCTAssertEqual(CargoTitleLogo.pick([logos[0]], preferredLanguage: "pt"), "https://image.tmdb.org/t/p/w500/pt.png")
    }

    func testEmptyLanguageCountsAsNoLanguage() {
        XCTAssertEqual(
            CargoTitleLogo.pick([Candidate(filePath: "/x.png", language: "")]),
            "https://image.tmdb.org/t/p/w500/x.png"
        )
    }

    func testSkipsSVGAndBadPaths() {
        let logos = [
            Candidate(filePath: "/vector.svg", language: "en", voteAverage: 10),
            Candidate(filePath: "relative.png", language: "en", voteAverage: 10),
            Candidate(filePath: "/raster.PNG", language: "en", voteAverage: 2)
        ]
        XCTAssertEqual(CargoTitleLogo.pick(logos), "https://image.tmdb.org/t/p/w500/raster.PNG")
        XCTAssertNil(CargoTitleLogo.pick([logos[0]]))
        XCTAssertNil(CargoTitleLogo.pick([]))
    }

    func testHighestVoteThenWidestThenFirst() {
        XCTAssertEqual(CargoTitleLogo.pick([
            Candidate(filePath: "/low.png", language: "en", voteAverage: 3, width: 2000),
            Candidate(filePath: "/high.png", language: "en", voteAverage: 5, width: 500)
        ]), "https://image.tmdb.org/t/p/w500/high.png")
        XCTAssertEqual(CargoTitleLogo.pick([
            Candidate(filePath: "/narrow.png", language: "en", voteAverage: 5, width: 500),
            Candidate(filePath: "/wide.png", language: "en", voteAverage: 5, width: 1500)
        ]), "https://image.tmdb.org/t/p/w500/wide.png")
        XCTAssertEqual(CargoTitleLogo.pick([
            Candidate(filePath: "/first.png", language: "en"),
            Candidate(filePath: "/second.png", language: "en")
        ]), "https://image.tmdb.org/t/p/w500/first.png")
    }

    func testImageLanguages() {
        XCTAssertEqual(CargoTitleLogo.imageLanguages(), "en,null")
        XCTAssertEqual(CargoTitleLogo.imageLanguages(preferred: "pt"), "pt,en,null")
    }

    func testLegibility() {
        // A white logo reads on a dark page, not on a light one.
        XCTAssertTrue(CargoTitleLogo.isLegible(luminance: 0.95, coverage: 0.3, onDarkBackground: true))
        XCTAssertFalse(CargoTitleLogo.isLegible(luminance: 0.95, coverage: 0.3, onDarkBackground: false))
        // A black logo is the reverse.
        XCTAssertFalse(CargoTitleLogo.isLegible(luminance: 0.05, coverage: 0.3, onDarkBackground: true))
        XCTAssertTrue(CargoTitleLogo.isLegible(luminance: 0.05, coverage: 0.3, onDarkBackground: false))
        // A mid-tone colour logo reads on both.
        XCTAssertTrue(CargoTitleLogo.isLegible(luminance: 0.5, coverage: 0.3, onDarkBackground: true))
        XCTAssertTrue(CargoTitleLogo.isLegible(luminance: 0.5, coverage: 0.3, onDarkBackground: false))
        // An almost empty or broken image never shows.
        XCTAssertFalse(CargoTitleLogo.isLegible(luminance: 0.9, coverage: 0.001, onDarkBackground: true))
        XCTAssertFalse(CargoTitleLogo.isLegible(luminance: .nan, coverage: 0.3, onDarkBackground: true))
    }
}
