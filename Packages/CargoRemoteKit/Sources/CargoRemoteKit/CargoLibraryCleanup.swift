import Foundation

// Clean-up of watched titles (#105). The rule is pure. The resident feeds it the library, the personal
// catalog and the clock, and moves the due titles to the Trash through the library trash queue.

/// The two settings of clean-up. Both live on the resident.
public struct CargoCleanupSettings: Codable, Equatable, Sendable {
    public static let defaultWaitDays = 30
    public static let waitDaysRange = 1...365

    public var enabled: Bool
    public var waitDays: Int
    /// When clean-up became active. A title never leaves earlier than `waitDays` after this date, so old
    /// history cannot make the whole library due at once. Nil means not set yet: the rule then counts from now.
    public var cleanupActiveSince: Date?

    public init(enabled: Bool = true, waitDays: Int = defaultWaitDays, cleanupActiveSince: Date? = nil) {
        self.enabled = enabled
        self.waitDays = Self.clamped(waitDays)
        self.cleanupActiveSince = cleanupActiveSince
    }

    /// Sets the active-since date the first time clean-up is on, and clears it when clean-up is off, so a
    /// later turn-on starts a new grace period. Returns true when the value changed.
    @discardableResult
    public mutating func syncActiveSince(now: Date) -> Bool {
        if enabled {
            guard cleanupActiveSince == nil else { return false }
            cleanupActiveSince = now
            return true
        }
        guard cleanupActiveSince != nil else { return false }
        cleanupActiveSince = nil
        return true
    }

    public static func clamped(_ days: Int) -> Int {
        min(max(days, waitDaysRange.lowerBound), waitDaysRange.upperBound)
    }

    private enum CodingKeys: String, CodingKey { case enabled, waitDays, cleanupActiveSince }

    /// A field that is missing decodes as its default.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        waitDays = Self.clamped(try c.decodeIfPresent(Int.self, forKey: .waitDays) ?? Self.defaultWaitDays)
        cleanupActiveSince = try c.decodeIfPresent(Date.self, forKey: .cleanupActiveSince)
    }
}

/// One library item as the rule sees it. It holds no path.
public struct CargoCleanupLibraryItem: Equatable, Sendable {
    public let id: String
    public let title: String
    /// The movie or series the item is. Nil when the item has no TMDB or IMDb match. Such an item has no
    /// viewing events, so clean-up never touches it.
    public let personalTitle: CargoPersonalTitle?
    /// Season to episode numbers on the SSD. Empty for a movie.
    public let episodes: [Int: [Int]]

    public init(id: String, title: String, personalTitle: CargoPersonalTitle?, episodes: [Int: [Int]] = [:]) {
        self.id = id
        self.title = title
        self.personalTitle = personalTitle
        self.episodes = episodes
    }
}

/// A title that is done. The kept flag blocks the move, not the date.
public struct CargoCleanupTitle: Codable, Equatable, Identifiable, Sendable {
    /// The library item ID.
    public let id: String
    public let title: String
    /// The date of the last watch that finished the title.
    public let doneAt: Date
    /// The later of `doneAt` and the active-since date, plus the wait days.
    public let leavesAt: Date
    public let isKept: Bool

    public init(id: String, title: String, doneAt: Date, leavesAt: Date, isKept: Bool) {
        self.id = id
        self.title = title
        self.doneAt = doneAt
        self.leavesAt = leavesAt
        self.isKept = isKept
    }
}

/// The result of one evaluation. The snapshot serves it to the clients.
public struct CargoCleanupReport: Codable, Equatable, Sendable {
    /// "Leaving soon" covers this many days ahead.
    public static let leavingSoonDays = 7

    public var settings: CargoCleanupSettings
    public var evaluatedAt: Date
    /// True when the library volume is offline or its state is not known. Nothing is due then.
    public var libraryOffline: Bool
    /// Every done title, the soonest to leave first.
    public var titles: [CargoCleanupTitle]

    public init(
        settings: CargoCleanupSettings, evaluatedAt: Date, libraryOffline: Bool, titles: [CargoCleanupTitle]
    ) {
        self.settings = settings
        self.evaluatedAt = evaluatedAt
        self.libraryOffline = libraryOffline
        self.titles = titles
    }

    private enum CodingKeys: String, CodingKey { case settings, evaluatedAt, libraryOffline, titles }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        settings = try c.decodeIfPresent(CargoCleanupSettings.self, forKey: .settings) ?? .init()
        evaluatedAt = try c.decode(Date.self, forKey: .evaluatedAt)
        libraryOffline = try c.decodeIfPresent(Bool.self, forKey: .libraryOffline) ?? false
        titles = try c.decodeIfPresent([CargoCleanupTitle].self, forKey: .titles) ?? []
    }

    /// Titles that the resident moves to the Trash now. Empty when clean-up is off or the library is offline.
    public func due(at now: Date) -> [CargoCleanupTitle] {
        guard settings.enabled, !libraryOffline else { return [] }
        return titles.filter { !$0.isKept && $0.leavesAt <= now }
    }

    /// Titles that leave in the next 7 days, and the ones that are overdue. Empty when clean-up is off.
    public func leavingSoon(at now: Date) -> [CargoCleanupTitle] {
        guard settings.enabled else { return [] }
        let horizon = now.addingTimeInterval(Double(Self.leavingSoonDays) * 86_400)
        return titles.filter { !$0.isKept && $0.leavesAt <= horizon }
    }

    /// The done title of a library item.
    public func title(forLibraryItem id: String) -> CargoCleanupTitle? {
        titles.first { $0.id == id }
    }

    /// The line of a title page: "Leaves the SSD on 12 Jan 2027." or "Kept forever." Nil for any other title.
    public func pageLine(forLibraryItem id: String, now: Date = Date()) -> String? {
        guard let title = title(forLibraryItem: id) else { return nil }
        if title.isKept { return "Kept forever." }
        guard settings.enabled else { return nil }
        if title.leavesAt <= now { return "Leaves the SSD soon." }
        return "Leaves the SSD on \(Self.dateText(title.leavesAt))."
    }

    /// The short badge of a list row. Nil unless the title is in the "leaving soon" window.
    public func badge(forLibraryItem id: String, now: Date = Date()) -> String? {
        guard let title = leavingSoon(at: now).first(where: { $0.id == id }) else { return nil }
        return title.leavesAt <= now ? "Leaving soon" : "Leaves \(Self.dateText(title.leavesAt))"
    }

    /// True when the title page offers Keep: the title is done, clean-up is on and the title is not kept.
    public func canKeep(forLibraryItem id: String) -> Bool {
        guard settings.enabled, let title = title(forLibraryItem: id) else { return false }
        return !title.isKept
    }

    /// The notification for titles that entered the "leaving soon" window and that no earlier notice named.
    /// Nil when there is none. A title that is already due is not in it: the History entry covers that.
    public func leavingSoonNotice(at now: Date, alreadyNoticed: Set<String>) -> CargoLeavingSoonNotice? {
        let fresh = leavingSoon(at: now).filter { $0.leavesAt > now && !alreadyNoticed.contains($0.id) }
        guard !fresh.isEmpty else { return nil }
        let names = fresh.prefix(Self.noticeNameLimit).map(\.title)
        var list = names.joined(separator: ", ")
        if fresh.count > names.count { list += " and \(fresh.count - names.count) more" }
        let count = fresh.count == 1 ? "1 title leaves" : "\(fresh.count) titles leave"
        return CargoLeavingSoonNotice(
            title: "Leaving the SSD soon", body: "\(count) the SSD next week: \(list)", titleIDs: fresh.map(\.id)
        )
    }

    private static let noticeNameLimit = 3

    /// One line for the command line: "3 done, 1 leaving in 7 days, 0 due now".
    public func summaryLine(at now: Date) -> String {
        guard settings.enabled else { return "Clean-up is off." }
        let done = titles.count
        let kept = titles.filter(\.isKept).count
        var parts = ["\(done) done", "\(leavingSoon(at: now).count) leaving in \(Self.leavingSoonDays) days"]
        if kept > 0 { parts.append("\(kept) kept") }
        parts.append("\(due(at: now).count) due now")
        if libraryOffline { parts.append("library offline") }
        return parts.joined(separator: ", ")
    }

    private static func dateText(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).year())
    }
}

/// The daily notification of titles that enter the "leaving soon" window.
public struct CargoLeavingSoonNotice: Equatable, Sendable {
    public let title: String
    public let body: String
    /// The library items the notice names. The resident stores them so it names each title once.
    public let titleIDs: [String]
}

public enum CargoLibraryCleanup {
    /// Evaluates every library item. Pure: the same input gives the same report.
    ///
    /// - A title is done when every audience that started it has watched it to the end. A title that nobody
    ///   started is never done.
    /// - A series is done when each such audience has watched every episode on the SSD.
    /// - A title leaves `waitDays` after the later of its done date and `cleanupActiveSince`. A missing
    ///   `cleanupActiveSince` counts as `now`.
    /// - `libraryAvailable` must be true. Nil (not known yet) counts as offline.
    public static func evaluate(
        items: [CargoCleanupLibraryItem], catalog: CargoPersonalCatalog, settings: CargoCleanupSettings,
        now: Date, libraryAvailable: Bool?
    ) -> CargoCleanupReport {
        let index = CatalogIndex(catalog)
        let activeSince = settings.cleanupActiveSince ?? now
        var titles: [CargoCleanupTitle] = []
        for item in items {
            guard let personal = item.personalTitle,
                  let doneAt = doneDate(of: item, personalTitle: personal, index: index) else { continue }
            titles.append(CargoCleanupTitle(
                id: item.id, title: item.title, doneAt: doneAt,
                leavesAt: max(doneAt, activeSince).addingTimeInterval(Double(settings.waitDays) * 86_400),
                isKept: catalog.isKept(personal)
            ))
        }
        titles.sort { ($0.leavesAt, $0.title) < ($1.leavesAt, $1.title) }
        return CargoCleanupReport(
            settings: settings, evaluatedAt: now, libraryOffline: libraryAvailable != true, titles: titles
        )
    }

    /// Entries and events of the catalog by title key, so one item finds its records without a full scan.
    private struct CatalogIndex {
        let entries: [CargoPersonalMediaEntry]
        let events: [CargoViewingEvent]
        private let entriesByKey: [String: [Int]]
        private let eventsByKey: [String: [Int]]

        init(_ catalog: CargoPersonalCatalog) {
            entries = catalog.entries.filter { $0.isWatched == true }
            events = catalog.viewingHistory
            entriesByKey = Self.group(entries.map(\.title))
            eventsByKey = Self.group(events.map(\.title))
        }

        private static func group(_ titles: [CargoPersonalTitle]) -> [String: [Int]] {
            var result: [String: [Int]] = [:]
            for (index, title) in titles.enumerated() {
                for key in title.keys { result[key, default: []].append(index) }
            }
            return result
        }

        private static func pick<T>(_ title: CargoPersonalTitle, from items: [T], by index: [String: [Int]],
                                    _ itemTitle: (T) -> CargoPersonalTitle) -> [T] {
            let positions = Set(title.keys.flatMap { index[$0] ?? [] }).sorted()
            return positions.map { items[$0] }.filter { itemTitle($0).matches(title) }
        }

        func entries(of title: CargoPersonalTitle) -> [CargoPersonalMediaEntry] {
            Self.pick(title, from: entries, by: entriesByKey, \.title)
        }

        func events(of title: CargoPersonalTitle) -> [CargoViewingEvent] {
            Self.pick(title, from: events, by: eventsByKey, \.title)
        }
    }

    /// The date of the last watch that finished the title, or nil when the title is not done.
    private static func doneDate(
        of item: CargoCleanupLibraryItem, personalTitle title: CargoPersonalTitle, index: CatalogIndex
    ) -> Date? {
        let events = index.events(of: title)
        let started = Set(events.map(\.audience))
        guard !started.isEmpty else { return nil }
        let entries = index.entries(of: title)
        let isSeries = title.mediaType == .tv
        // What an audience has to watch: the movie, or each episode on the SSD.
        let parts: [CargoPersonalEpisode?]
        if isSeries {
            parts = item.episodes.sorted { $0.key < $1.key }.flatMap { season, numbers in
                numbers.sorted().map { CargoPersonalEpisode(season: season, episode: $0) }
            }
            guard !parts.isEmpty else { return nil }
        } else {
            parts = [nil]
        }
        var latest: Date?
        for audience in started {
            for part in parts {
                guard let finished = finishDate(of: part, by: audience, entries: entries, events: events) else { return nil }
                latest = max(latest ?? finished, finished)
            }
        }
        return latest
    }

    /// When the audience watched this part, or nil when it did not. A watch by a larger audience counts.
    /// The entry says whether the part counts as watched. The latest covering event gives the date.
    private static func finishDate(
        of part: CargoPersonalEpisode?, by audience: CargoAudienceID,
        entries: [CargoPersonalMediaEntry], events: [CargoViewingEvent]
    ) -> Date? {
        let entry = entries.first { item in
            switch (item.episode, part) {
            case (nil, nil): return true
            case (let stored?, let wanted?): return stored.matches(wanted)
            default: return false
            }
        }
        guard let entry, entry.audiences.contains(where: { $0.isSuperset(of: audience) }) else { return nil }
        // An event on the whole series covers each episode.
        let covering = events.filter { event in
            guard event.audience.isSuperset(of: audience) else { return false }
            guard let part else { return event.episode == nil }
            return event.episode == nil || event.episode?.matches(part) == true
        }
        return covering.map(\.watchedAt).max() ?? entry.updatedAt
    }
}
