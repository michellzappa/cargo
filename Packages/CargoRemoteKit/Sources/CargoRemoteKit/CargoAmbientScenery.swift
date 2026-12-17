import Foundation

// What the moving background shows: the colours of the hour, anchored to sunrise and sunset, shifted by
// the season, and the weather. The place is fixed: Amsterdam. Pure rules, no drawing.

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

public enum CargoAmbientScenery {
    /// Amsterdam.
    public static let latitude = 52.37
    public static let longitude = 4.89
    public static let timeZone = TimeZone(identifier: "Europe/Amsterdam") ?? .current

    /// The current weather from Open-Meteo, which needs no key.
    public static var weatherURL: URL {
        URL(string: "https://api.open-meteo.com/v1/forecast?latitude=\(latitude)&longitude=\(longitude)"
            + "&current=weather_code,cloud_cover,wind_speed_10m")!
    }

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    /// The local hour with a fraction, such as 17.5.
    public static func hour(_ date: Date) -> Float {
        let parts = calendar.dateComponents([.hour, .minute, .second], from: date)
        return Float(parts.hour ?? 12) + Float(parts.minute ?? 0) / 60 + Float(parts.second ?? 0) / 3600
    }

    private static func dayOfYear(_ date: Date) -> Int { calendar.ordinality(of: .day, in: .year, for: date) ?? 1 }

    /// Local sunrise and sunset as hours (NOAA's approximation, good to a few minutes).
    public static func sun(_ date: Date) -> (rise: Float, set: Float) {
        let gamma = 2 * Double.pi / 365 * Double(dayOfYear(date) - 1)
        let equation = 229.18 * (0.000075 + 0.001868 * cos(gamma) - 0.032077 * sin(gamma)
            - 0.014615 * cos(2 * gamma) - 0.040849 * sin(2 * gamma))
        let declination = 0.006918 - 0.399912 * cos(gamma) + 0.070257 * sin(gamma) - 0.006758 * cos(2 * gamma)
            + 0.000907 * sin(2 * gamma) - 0.002697 * cos(3 * gamma) + 0.00148 * sin(3 * gamma)
        let north = latitude * .pi / 180
        let cosine = cos(90.833 * .pi / 180) / (cos(north) * cos(declination)) - tan(north) * tan(declination)
        let angle = acos(max(-1, min(1, cosine))) * 180 / .pi
        let offset = Double(timeZone.secondsFromGMT(for: date)) / 60
        func local(_ utcMinutes: Double) -> Float { Float((utcMinutes + offset) / 60) }
        return (local(720 - 4 * (longitude + angle) - equation), local(720 - 4 * (longitude - angle) - equation))
    }

    /// The base, middle and light colour of a moment: the hour against the sun, then the season.
    public static func palette(_ date: Date) -> [SIMD3<Float>] {
        let sun = sun(date)
        let noon = (sun.rise + sun.set) / 2
        let night: [UInt32] = [0x05060f, 0x10142b, 0x3a4a8c]
        let keys: [(hour: Float, colours: [UInt32])] = [
            (0, night),
            (sun.rise - 1.6, [0x0b1026, 0x2c2346, 0x8a5a8c]),
            (sun.rise + 0.2, [0x2b3f6e, 0xc4685a, 0xffc27a]),
            (sun.rise + 2, [0x24558f, 0x5f97bd, 0xffe2a8]),
            (noon, [0x1b5a9c, 0x4fa0c4, 0xeaf6ff]),
            (sun.set - 1.8, [0x2a4a80, 0xb0785a, 0xffc066]),
            (sun.set, [0x2a1d4a, 0xb8435a, 0xff8a4a]),
            (min(23.9, sun.set + 1.5), [0x0d1130, 0x3a2458, 0x9a5a9a]),
            (24, night)
        ]
        let now = hour(date)
        let next = max(1, keys.firstIndex { $0.hour > now } ?? keys.count - 1)
        let low = keys[next - 1], high = keys[next]
        let share = max(0, min(1, (now - low.hour) / max(0.01, high.hour - low.hour)))
        let season = season(date)
        return zip(low.colours, high.colours).map { a, b in
            let colour = rgb(a) + (rgb(b) - rgb(a)) * share
            let grey = SIMD3<Float>(repeating: (colour.x + colour.y + colour.z) / 3)
            let shifted = (grey + (colour - grey) * season.saturation) * season.tint
            return shifted.clamped(lowerBound: .zero, upperBound: .one)
        }
    }

    /// Winter is cool and pale, spring fresh, summer warm and full, autumn amber. Each season peaks in its
    /// middle month and blends into the next.
    static func season(_ date: Date) -> (saturation: Float, tint: SIMD3<Float>) {
        let peaks: [(day: Int, saturation: Float, tint: SIMD3<Float>)] = [
            (15, 0.7, SIMD3(0.88, 0.97, 1.14)),
            (105, 1.05, SIMD3(0.94, 1.1, 0.97)),
            (196, 1.25, SIMD3(1.1, 1.03, 0.88)),
            (288, 1.05, SIMD3(1.18, 0.95, 0.78))
        ]
        var day = dayOfYear(date)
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
