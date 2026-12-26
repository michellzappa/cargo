import Foundation

/// How a release row shows its facts. iPhone and Apple TV share these rules,
/// so a chip or an age reads the same on both.
public enum CargoReleaseDisplay {
    public enum ChipKind: Equatable, Sendable {
        /// The resolution. Shown first and strong.
        case resolution
        /// HDR or Dolby Vision. Shown strong.
        case highlight
        case plain
    }

    public struct Chip: Equatable, Identifiable, Sendable {
        public let text: String
        public let kind: ChipKind
        public var id: String { text }
    }

    /// Every non-empty release field as a short chip, most useful first.
    /// A value that repeats an earlier chip is dropped.
    public static func chips(_ result: CargoRemoteSearchResult) -> [Chip] {
        guard let info = result.releaseInfo else { return [] }
        var chips: [Chip] = []
        var seen = Set<String>()
        func add(_ value: String, _ kind: ChipKind = .plain) {
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, seen.insert(text.lowercased()).inserted else { return }
            chips.append(Chip(text: text, kind: kind))
        }
        add(info.resolution, .resolution)
        add(info.hdr, .highlight)
        add(info.quality)
        add(info.source)
        add(info.codec)
        add(info.bitDepth)
        add(info.audio)
        add(info.edition)
        add(info.language)
        add(info.region)
        add(info.container)
        if let episode = episodeLabel(info) { add(episode) }
        if info.complete { add("Complete") }
        add(info.group)
        return chips
    }

    /// "S2", "S2 E5" or "S2 E5-E7" (`CargoEpisodeCode`). Nil for a movie.
    public static func episodeLabel(_ info: CargoRemoteReleaseInfo) -> String? {
        guard let season = info.season, season > 0 else {
            if let episode = info.episode, episode > 0 { return CargoEpisodeCode.episode(episode) }
            return nil
        }
        var label = CargoEpisodeCode.season(season)
        if let episode = info.episode, episode > 0 {
            label = CargoEpisodeCode.text(season: season, episode: episode)
            if let end = info.episodeEnd, end > episode { label += "-" + CargoEpisodeCode.episode(end) }
        }
        return label
    }

    /// "2.1 GB". Nil when the size is unknown.
    public static func sizeText(_ result: CargoRemoteSearchResult) -> String? {
        result.size > 0 ? ByteCountFormatter.string(fromByteCount: result.size, countStyle: .file) : nil
    }

    /// "3d", "5h", "2mo", "1y". Nil when the date is empty or unreadable.
    public static func ageText(_ uploadedAt: String, now: Date = Date()) -> String? {
        guard let date = parseDate(uploadedAt) else { return nil }
        let seconds = max(now.timeIntervalSince(date), 0)
        let minutes = Int(seconds / 60)
        let hours = minutes / 60
        let days = hours / 24
        if minutes < 60 { return "\(max(minutes, 1))m" }
        if hours < 24 { return "\(hours)h" }
        if days < 60 { return "\(days)d" }
        if days < 730 { return "\(days / 30)mo" }
        return "\(days / 365)y"
    }

    static func parseDate(_ value: String) -> Date? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: text) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: text) { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    /// "Top pick: 1080p, normal size, 340 seeders". Nil for an empty list.
    public static func topPickReason(_ ranked: [CargoRemoteSearchResult]) -> String? {
        guard let top = ranked.first else { return nil }
        var parts: [String] = []
        if CargoReleaseRanking.isHighDefinition(top) {
            let resolution = top.releaseInfo?.resolution ?? ""
            parts.append(resolution.isEmpty ? "HD" : resolution)
        }
        if CargoReleaseRanking.isSaneSize(top) { parts.append("normal size") }
        parts.append(top.seeders == 1 ? "1 seeder" : "\(top.seeders) seeders")
        return "Top pick: " + parts.joined(separator: ", ")
    }
}

/// Text for the facts on a title page. Missing facts give nil or no row.
public enum CargoTitleFacts {
    public struct Fact: Equatable, Identifiable, Sendable {
        public let label: String
        public let value: String
        public var id: String { label }

        public init(label: String, value: String) {
            self.label = label
            self.value = value
        }
    }

    /// "1 hr 52 min" or "48 min".
    public static func runtime(minutes: Int) -> String {
        let hours = minutes / 60
        let rest = minutes % 60
        if hours == 0 { return "\(rest) min" }
        return rest == 0 ? "\(hours) hr" : "\(hours) hr \(rest) min"
    }

    /// "Ends at 23:42" (or localized short time) for a movie's remaining or total duration.
    public static func endsAt(
        minutes: Int? = nil,
        remainingSeconds: Double? = nil,
        now: Date = Date(),
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> String? {
        let durationSeconds: TimeInterval
        if let remainingSeconds, remainingSeconds > 60 {
            durationSeconds = remainingSeconds
        } else if let minutes, minutes > 0 {
            durationSeconds = TimeInterval(minutes * 60)
        } else {
            return nil
        }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return "Ends at \(formatter.string(from: now.addingTimeInterval(durationSeconds)))"
    }

    /// "en" becomes "English". Unknown codes stay as given.
    public static func languageName(_ code: String) -> String {
        if let name = Locale(identifier: "en_US").localizedString(forLanguageCode: code), !name.isEmpty { return name }
        return code.uppercased()
    }

    /// "NL" becomes "Netherlands". Unknown codes stay as given.
    public static func regionName(_ code: String) -> String {
        if let name = Locale(identifier: "en_US").localizedString(forRegionCode: code), !name.isEmpty { return name }
        return code
    }

    /// "2024-03-01" becomes "1 Mar 2024". Other text stays as given.
    public static func dateText(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(identifier: "UTC")
        parser.dateFormat = "yyyy-MM-dd"
        guard let date = parser.date(from: value) else { return value }
        let output = DateFormatter()
        output.locale = Locale(identifier: "en_US")
        output.timeZone = TimeZone(identifier: "UTC")
        output.dateFormat = "d MMM yyyy"
        return output.string(from: date)
    }

    /// "S2 E4  First Day, 1 Mar 2024". Nil without an episode.
    public static func episodeText(_ stub: CargoIMDbLiteEpisodeStub?) -> String? {
        guard let stub else { return nil }
        var text = CargoEpisodeCode.text(season: stub.seasonNumber, episode: stub.episodeNumber)
        if let name = stub.name, !name.isEmpty { text += "  " + name }
        if let date = dateText(stub.airDate) { text += ", " + date }
        return text
    }

    /// "1.2M" or "340K" vote count. Nil for zero.
    public static func votes(_ count: Int?) -> String? {
        guard let count, count > 0 else { return nil }
        if count >= 1_000_000 { return String(format: "%.1fM", Double(count) / 1_000_000) }
        if count >= 1_000 { return String(format: "%.0fK", Double(count) / 1_000) }
        return String(count)
    }

    /// The label and value rows of a title page, empty ones left out.
    public static func facts(_ title: CargoIMDbLiteTitle) -> [Fact] {
        var rows: [Fact] = []
        func add(_ label: String, _ value: String?) {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return }
            rows.append(Fact(label: label, value: value))
        }
        func list(_ values: [String]?) -> String? {
            let items = (values ?? []).filter { !$0.isEmpty }
            return items.isEmpty ? nil : items.joined(separator: ", ")
        }
        add("Status", title.status)
        add("Released", dateText(title.releaseDate))
        if let original = title.originalTitle, original != title.title { add("Original title", original) }
        if let code = title.originalLanguage, !code.isEmpty { add("Language", languageName(code)) }
        add("Country", list(title.originCountries?.map(regionName)))
        add("Networks", list(title.networks))
        add("Studios", list(title.productionCompanies?.map(\.name)))
        let makers = title.directorOrCreatorCredits?.map(\.name) ?? title.directorOrCreator
        add(title.mediaType == "tv" ? "Created by" : "Directed by", list(makers))
        add("Awards", title.awards)
        return rows
    }
}
