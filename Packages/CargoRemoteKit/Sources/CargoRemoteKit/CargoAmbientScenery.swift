import Foundation

// What the moving background shows: the sun where it stands, the colours that its height gives, shifted by
// the season, and the weather where the screen is. Pure rules, no drawing.

/// The weather of the background, each value from 0 to 1.
public struct CargoAmbientWeather: Codable, Equatable, Sendable {
    public var cloud: Float
    public var rain: Float
    public var snow: Float
    public var fog: Float
    public var wind: Float

    public init(cloud: Float = 0, rain: Float = 0, snow: Float = 0, fog: Float = 0, wind: Float = 0) {
        self.cloud = cloud
        self.rain = rain
        self.snow = snow
        self.fog = fog
        self.wind = wind
    }

    public static let calm = CargoAmbientWeather()

    /// From a WMO weather code, the cloud cover in percent and the wind in km/h.
    public static func from(code: Int, cloudCover: Double, windSpeed: Double) -> CargoAmbientWeather {
        var weather = CargoAmbientWeather(cloud: unit(cloudCover / 100), wind: unit(windSpeed / 50))
        switch code {
        case 45, 48: weather.fog = 1
        case 51, 56: weather.rain = 0.25
        case 53, 55, 57: weather.rain = 0.4
        case 61, 66, 80: weather.rain = 0.55
        case 63, 81: weather.rain = 0.75
        case 65, 67, 82, 95...99: weather.rain = 1
        case 71, 77, 85: weather.snow = 0.5
        case 73: weather.snow = 0.75
        case 75, 86: weather.snow = 1
        default: break
        }
        return weather
    }

    private static func unit(_ value: Double) -> Float { Float(max(0, min(1, value))) }

    /// The reply of the forecast call.
    public static func parse(_ data: Data) -> CargoAmbientWeather? {
        struct Reply: Decodable {
            struct Current: Decodable {
                var weather_code: Int
                var cloud_cover: Double
                var wind_speed_10m: Double
            }
            var current: Current
        }
        guard let current = try? JSONDecoder().decode(Reply.self, from: data).current else { return nil }
        return from(code: current.weather_code, cloudCover: current.cloud_cover, windSpeed: current.wind_speed_10m)
    }

    /// A named weather, to look at one without waiting for it.
    public static func named(_ name: String) -> CargoAmbientWeather? {
        switch name {
        case "clear": calm
        case "cloudy": CargoAmbientWeather(cloud: 1, wind: 0.3)
        case "rain": CargoAmbientWeather(cloud: 0.9, rain: 0.8, wind: 0.5)
        case "snow": CargoAmbientWeather(cloud: 0.8, snow: 0.8, wind: 0.2)
        case "fog": CargoAmbientWeather(cloud: 0.6, fog: 1)
        default: nil
        }
    }
}

/// Where the screen is, to about 10 km. The position is rounded before it is kept or sent.
public struct CargoAmbientPlace: Equatable, Sendable {
    public let latitude: Double
    public let longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = (latitude * 10).rounded() / 10
        self.longitude = (longitude * 10).rounded() / 10
    }

    /// Used while the screen has no location.
    public static let amsterdam = CargoAmbientPlace(latitude: 52.4, longitude: 4.9)
}

/// The sun at a moment and a place.
public struct CargoAmbientSun: Equatable, Sendable {
    /// Degrees above the horizon.
    public var elevation: Float
    /// Degrees clockwise from north.
    public var azimuth: Float
    public var isRising: Bool

    /// Where the sun is on the screen, from 0 to 1, with 0 at the left and the bottom. The screen looks
    /// towards the noon sun, so the sun travels left to right north of the equator. The horizon is a third
    /// of the way up.
    public func screenPosition(at place: CargoAmbientPlace) -> SIMD2<Float> {
        let across = place.latitude < 0
            ? -(azimuth > 180 ? azimuth - 360 : azimuth)
            : azimuth - 180
        return SIMD2(0.5 + across / 260, 0.35 + elevation / 65 * 0.57)
    }

    /// 1 while the sun is up, fading to 0 just after it sets.
    public var visibility: Float { max(0, min(1, (elevation + 5) / 6)) }
}

public enum CargoAmbientScenery {
    /// The current weather from Open-Meteo, which needs no key.
    public static func weatherURL(_ place: CargoAmbientPlace) -> URL {
        URL(string: "https://api.open-meteo.com/v1/forecast?latitude=\(place.latitude)&longitude=\(place.longitude)"
            + "&current=weather_code,cloud_cover,wind_speed_10m")!
    }

    private static func calendar(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    private static func dayOfYear(_ date: Date, _ timeZone: TimeZone) -> Int {
        calendar(timeZone).ordinality(of: .day, in: .year, for: date) ?? 1
    }

    /// Where the sun stands (NOAA's approximation, good to a fraction of a degree). The azimuth is degrees
    /// clockwise from north. It needs no time zone: the moment and the place are enough.
    public static func sun(_ date: Date, at place: CargoAmbientPlace) -> CargoAmbientSun {
        let utc = TimeZone(secondsFromGMT: 0) ?? .gmt
        let parts = calendar(utc).dateComponents([.hour, .minute, .second], from: date)
        let minutes = Double(parts.hour ?? 12) * 60 + Double(parts.minute ?? 0) + Double(parts.second ?? 0) / 60
        let gamma = 2 * Double.pi / 365 * (Double(dayOfYear(date, utc) - 1) + (minutes / 60 - 12) / 24)
        let equation = 229.18 * (0.000075 + 0.001868 * cos(gamma) - 0.032077 * sin(gamma)
            - 0.014615 * cos(2 * gamma) - 0.040849 * sin(2 * gamma))
        let declination = 0.006918 - 0.399912 * cos(gamma) + 0.070257 * sin(gamma) - 0.006758 * cos(2 * gamma)
            + 0.000907 * sin(2 * gamma) - 0.002697 * cos(3 * gamma) + 0.00148 * sin(3 * gamma)
        let north = place.latitude * .pi / 180
        var solar = (minutes + equation + 4 * place.longitude).truncatingRemainder(dividingBy: 1440)
        if solar < 0 { solar += 1440 }
        let angle = (solar / 4 - 180) * .pi / 180
        let height = sin(north) * sin(declination) + cos(north) * cos(declination) * cos(angle)
        let bearing = atan2(sin(angle), cos(angle) * sin(north) - tan(declination) * cos(north))
        return CargoAmbientSun(
            elevation: Float(asin(max(-1, min(1, height))) * 180 / .pi),
            azimuth: Float(bearing * 180 / .pi + 180),
            isRising: angle < 0
        )
    }

    /// The base, middle and light colour of a moment: the height of the sun, then the season.
    public static func palette(_ date: Date, at place: CargoAmbientPlace, timeZone: TimeZone = .current) -> [SIMD3<Float>] {
        let sun = sun(date, at: place)
        let night: [UInt32] = [0x05060f, 0x10142b, 0x3a4a8c]
        let morning = sun.isRising
        let keys: [(elevation: Float, colours: [UInt32])] = [
            (-18, night),
            (-7, morning ? [0x0b1026, 0x2c2346, 0x8a5a8c] : [0x0d1130, 0x3a2458, 0x9a5a9a]),
            (0, morning ? [0x2b3f6e, 0xc4685a, 0xffc27a] : [0x2a1d4a, 0xb8435a, 0xff8a4a]),
            (8, morning ? [0x24558f, 0x8a8aa8, 0xffd89a] : [0x2a4a80, 0xb0785a, 0xffc066]),
            (25, [0x24558f, 0x5f97bd, 0xffe2a8]),
            (55, [0x1b5a9c, 0x4fa0c4, 0xeaf6ff])
        ]
        let next = max(1, keys.firstIndex { $0.elevation > sun.elevation } ?? keys.count - 1)
        let low = keys[next - 1], high = keys[next]
        let share = max(0, min(1, (sun.elevation - low.elevation) / (high.elevation - low.elevation)))
        let season = season(date, at: place, timeZone: timeZone)
        return zip(low.colours, high.colours).map { a, b in
            let colour = rgb(a) + (rgb(b) - rgb(a)) * share
            let grey = SIMD3<Float>(repeating: (colour.x + colour.y + colour.z) / 3)
            let shifted = (grey + (colour - grey) * season.saturation) * season.tint
            return shifted.clamped(lowerBound: .zero, upperBound: .one)
        }
    }

    /// Winter is cool and pale, spring fresh, summer warm and full, autumn amber. Each season peaks in its
    /// middle month and blends into the next. South of the equator the year is half a year on.
    static func season(_ date: Date, at place: CargoAmbientPlace, timeZone: TimeZone = .current) -> (saturation: Float, tint: SIMD3<Float>) {
        let peaks: [(day: Int, saturation: Float, tint: SIMD3<Float>)] = [
            (15, 0.7, SIMD3(0.88, 0.97, 1.14)),
            (105, 1.05, SIMD3(0.94, 1.1, 0.97)),
            (196, 1.25, SIMD3(1.1, 1.03, 0.88)),
            (288, 1.05, SIMD3(1.18, 0.95, 0.78))
        ]
        var day = dayOfYear(date, timeZone)
        if place.latitude < 0 { day = (day + 182) % 365 + 1 }
        if day < peaks[0].day { day += 365 }
        let index = peaks.lastIndex { $0.day <= day } ?? 0
        let low = peaks[index], high = peaks[(index + 1) % peaks.count]
        let end = high.day > low.day ? high.day : high.day + 365
        let share = Float(day - low.day) / Float(end - low.day)
        return (low.saturation + (high.saturation - low.saturation) * share, low.tint + (high.tint - low.tint) * share)
    }

    private static func rgb(_ value: UInt32) -> SIMD3<Float> {
        SIMD3(Float(value >> 16 & 0xff), Float(value >> 8 & 0xff), Float(value & 0xff)) / 255
    }
}
