import XCTest
@testable import CargoRemoteKit

final class CargoAmbientSceneryTests: XCTestCase {
    private let zone = TimeZone(identifier: "Europe/Amsterdam")!
    private let place = CargoAmbientPlace.amsterdam

    private func date(_ text: String) -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.date(from: text)!
    }

    func testTheSunIsLowInWinterAndHighInSummer() {
        let winter = CargoAmbientScenery.sun(date("2026-12-21 12:40"), at: place)
        XCTAssertEqual(winter.elevation, 14.2, accuracy: 0.5)
        XCTAssertEqual(winter.azimuth, 180, accuracy: 2)
        let summer = CargoAmbientScenery.sun(date("2026-06-21 13:40"), at: place)
        XCTAssertEqual(summer.elevation, 61, accuracy: 0.5)
        XCTAssertGreaterThan(summer.screenPosition(at: place).y, winter.screenPosition(at: place).y)
        XCTAssertEqual(CargoAmbientScenery.sun(date("2026-12-21 08:49"), at: place).elevation, -0.8, accuracy: 0.6)
    }

    func testTheSunCrossesTheScreenFromEastToWest() {
        let morning = CargoAmbientScenery.sun(date("2026-03-21 08:00"), at: place)
        let evening = CargoAmbientScenery.sun(date("2026-03-21 17:00"), at: place)
        XCTAssertTrue(morning.isRising)
        XCTAssertFalse(evening.isRising)
        XCTAssertLessThan(morning.screenPosition(at: place).x, 0.5)
        XCTAssertGreaterThan(evening.screenPosition(at: place).x, 0.5)
        XCTAssertEqual(CargoAmbientScenery.sun(date("2026-12-21 23:00"), at: place).visibility, 0)
    }

    func testEveningIsNightInWinterAndDayInSummer() {
        func brightness(_ text: String) -> Float {
            let middle = CargoAmbientScenery.palette(date(text), at: place, timeZone: zone)[1]
            return middle.x + middle.y + middle.z
        }
        XCTAssertLessThan(brightness("2026-12-17 19:00"), brightness("2026-06-17 19:00"))
    }

    func testSeasonChangesTheColourOfTheSameHour() {
        let winter = CargoAmbientScenery.season(date("2026-01-15 12:00"), at: place, timeZone: zone)
        let autumn = CargoAmbientScenery.season(date("2026-10-15 12:00"), at: place, timeZone: zone)
        XCTAssertGreaterThan(winter.tint.z, winter.tint.x)
        XCTAssertGreaterThan(autumn.tint.x, autumn.tint.z)
        let newYear = CargoAmbientScenery.season(date("2027-01-01 12:00"), at: place, timeZone: zone)
        XCTAssertGreaterThan(newYear.tint.z, 1)
    }

    func testEveryHourHasThreeColoursEverywhere() {
        for latitude in [-77.8, -33.9, 0, 52.4, 78.2] {
            let place = CargoAmbientPlace(latitude: latitude, longitude: 4.9)
            for hour in 0..<24 {
                let time = date(String(format: "2026-06-21 %02d:59", hour))
                let colours = CargoAmbientScenery.palette(time, at: place, timeZone: zone)
                XCTAssertEqual(colours.count, 3)
                XCTAssertTrue(colours.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
            }
        }
    }

    func testTheSouthHasTheOtherSeason() {
        let south = CargoAmbientPlace(latitude: -33.9, longitude: 151.2)
        let july = CargoAmbientScenery.season(date("2026-07-15 12:00"), at: south, timeZone: zone)
        XCTAssertGreaterThan(july.tint.z, july.tint.x)
    }

    func testThePlaceIsRounded() {
        XCTAssertEqual(CargoAmbientPlace(latitude: 52.3728, longitude: 4.8936), .amsterdam)
        XCTAssertTrue(CargoAmbientScenery.weatherURL(.amsterdam).absoluteString.contains("latitude=52.4&longitude=4.9&"))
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
