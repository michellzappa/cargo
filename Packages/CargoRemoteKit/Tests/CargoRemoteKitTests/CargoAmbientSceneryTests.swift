import XCTest
@testable import CargoRemoteKit

final class CargoAmbientSceneryTests: XCTestCase {
    private func date(_ text: String) -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = CargoAmbientScenery.timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.date(from: text)!
    }

    func testSunFollowsTheDayOfTheYear() {
        let winter = CargoAmbientScenery.sun(date("2026-12-21 12:00"))
        XCTAssertEqual(winter.rise, 8.8, accuracy: 0.2)
        XCTAssertEqual(winter.set, 16.5, accuracy: 0.2)
        let summer = CargoAmbientScenery.sun(date("2026-06-21 12:00"))
        XCTAssertEqual(summer.rise, 5.3, accuracy: 0.2)
        XCTAssertEqual(summer.set, 22.1, accuracy: 0.2)
    }

    func testEveningIsNightInWinterAndDayInSummer() {
        func brightness(_ text: String) -> Float {
            let middle = CargoAmbientScenery.palette(date(text))[1]
            return middle.x + middle.y + middle.z
        }
        XCTAssertLessThan(brightness("2026-12-17 19:00"), brightness("2026-06-17 19:00"))
    }

    func testSeasonChangesTheColourOfTheSameHour() {
        let winter = CargoAmbientScenery.season(date("2026-01-15 12:00"))
        let autumn = CargoAmbientScenery.season(date("2026-10-15 12:00"))
        XCTAssertGreaterThan(winter.tint.z, winter.tint.x)
        XCTAssertGreaterThan(autumn.tint.x, autumn.tint.z)
        let newYear = CargoAmbientScenery.season(date("2027-01-01 12:00"))
        XCTAssertGreaterThan(newYear.tint.z, 1)
    }

    func testEveryMinuteHasThreeColours() {
        for hour in 0..<24 {
            let colours = CargoAmbientScenery.palette(date(String(format: "2026-06-21 %02d:59", hour)))
            XCTAssertEqual(colours.count, 3)
        }
    }

    func testWeatherFromTheReply() throws {
        let reply = Data(#"{"current":{"weather_code":63,"cloud_cover":96,"wind_speed_10m":25}}"#.utf8)
        let weather = try XCTUnwrap(CargoAmbientWeather.parse(reply))
        XCTAssertEqual(weather, CargoAmbientWeather(cloud: 0.96, rain: 0.75, wind: 0.5))
        XCTAssertEqual(CargoAmbientWeather.from(code: 75, cloudCover: 100, windSpeed: 0).snow, 1)
        XCTAssertEqual(CargoAmbientWeather.from(code: 45, cloudCover: 100, windSpeed: 0).fog, 1)
        XCTAssertNil(CargoAmbientWeather.parse(Data("{}".utf8)))
    }
}
