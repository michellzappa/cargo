import Foundation

/// Reads the video ID from a YouTube link. It makes no network call.
public enum CargoYouTubeLink {
    /// The public thumbnail link of a video, for every app.
    public static func thumbnailURL(videoID: String) -> String {
        "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg"
    }

    /// A video ID is 11 characters of letters, digits, `_` and `-`.
    public static func isValidID(_ text: String) -> Bool {
        text.utf8.count == 11 && text.utf8.allSatisfy { byte in
            (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
                || (byte >= 0x30 && byte <= 0x39) || byte == 0x5F || byte == 0x2D
        }
    }

    /// The video ID of a link, or nil when the text is not a YouTube video link.
    /// Takes `youtube.com/watch?v=`, `m.youtube.com`, `music.youtube.com/watch`,
    /// `youtu.be/<id>`, `youtube.com/shorts/<id>` and `youtube.com/live/<id>`.
    /// A link without a scheme works too.
    public static func videoID(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
        let lower = trimmed.lowercased()
        let withScheme = (lower.hasPrefix("http://") || lower.hasPrefix("https://")) ? trimmed : "https://" + trimmed
        guard let components = URLComponents(string: withScheme), var host = components.host?.lowercased() else {
            return nil
        }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        let segments = components.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let candidate: String?
        switch host {
        case "youtu.be":
            candidate = segments.first
        case "youtube.com", "m.youtube.com", "music.youtube.com":
            if segments.first == "watch" {
                candidate = components.queryItems?.first(where: { $0.name == "v" })?.value
            } else if host != "music.youtube.com", segments.count >= 2, segments[0] == "shorts" || segments[0] == "live" {
                candidate = segments[1]
            } else {
                candidate = nil
            }
        default:
            candidate = nil
        }
        guard let candidate, isValidID(candidate) else { return nil }
        return candidate
    }
}

/// Reads the ISO 8601 duration that `videos.list` returns, such as `PT1H2M3S`.
public enum CargoYouTubeDuration {
    /// The length in seconds, or nil when the text is not a duration.
    /// Takes days, hours, minutes and seconds (`P1DT2H3M4S`).
    public static func seconds(fromISO8601 text: String) -> Int? {
        var rest = Substring(text.uppercased())
        guard rest.first == "P" else { return nil }
        rest = rest.dropFirst()
        var total = 0
        var inTime = false
        var number = ""
        var sawUnit = false
        for character in rest {
            if character == "T" {
                guard !inTime, number.isEmpty else { return nil }
                inTime = true
            } else if character.isASCII, character.isNumber {
                number.append(character)
            } else {
                guard let value = Int(number) else { return nil }
                number = ""
                switch (character, inTime) {
                case ("D", false): total += value * 86_400
                case ("H", true): total += value * 3_600
                case ("M", true): total += value * 60
                case ("S", true): total += value
                default: return nil
                }
                sawUnit = true
            }
        }
        guard number.isEmpty, sawUnit else { return nil }
        return total
    }

    /// `1:02:03` or `4:05`, for a list row. The apps and the CLI share this.
    public static func clock(seconds: Int) -> String {
        let seconds = max(0, seconds)
        let hours = seconds / 3_600
        let minutes = (seconds % 3_600) / 60
        let rest = seconds % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, rest)
            : String(format: "%d:%02d", minutes, rest)
    }
}

/// The YouTube Data API quota resets at midnight Pacific time.
public enum CargoYouTubeQuota {
    public static let message = "YouTube search quota used up for today"
    public static let timeZone = TimeZone(identifier: "America/Los_Angeles") ?? TimeZone(secondsFromGMT: -8 * 3_600)!

    /// The next midnight in America/Los_Angeles after `date`.
    public static func nextReset(after date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let startOfDay = calendar.startOfDay(for: date)
        return calendar.date(byAdding: .day, value: 1, to: startOfDay) ?? date.addingTimeInterval(86_400)
    }
}

/// The answer of the YouTube search route: the query and its hits.
public struct CargoYouTubeSearchState: Codable, Equatable, Sendable {
    public let query: String
    public let hits: [CargoSearchHit]

    public init(query: String, hits: [CargoSearchHit]) {
        self.query = query
        self.hits = hits
    }
}
