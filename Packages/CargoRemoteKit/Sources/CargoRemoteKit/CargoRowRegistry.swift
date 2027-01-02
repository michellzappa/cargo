import Foundation

// The row registry (cargo#439 batch C). Each list has one pure presentation here: the text lines of a
// row, its badge, the filters and sorts the list offers, their names and their predicates. Mac, iPhone
// and Apple TV only render it. Status words come from `CargoStatusRegistry.swift`, shared nouns and
// dates from `CargoCopyRegistry.swift`.

// MARK: - Relative dates

/// The one "updated" or "checked" date of a row: relative ("2 hours ago"), with a stale flag.
public struct CargoRelativeStamp: Equatable, Sendable {
    public let text: String
    /// True when the date is older than the limit of the list. The row shows it dimmed or marked.
    public let isStale: Bool

    /// "2 hours ago", in the device locale.
    public static func relative(_ date: Date, now: Date = Date()) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .named
        return formatter.localizedString(for: date, relativeTo: now)
    }
}

// MARK: - Following

/// The filter of the Following list on Mac and iPhone: All, Series, Feeds, or Calendar (the episodes of the followed
/// series by air day, `CargoFollowingCalendar`).
public enum CargoFollowingFilter: String, CaseIterable, Identifiable, Sendable {
    case all, series, feeds, calendar

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: "All"
        case .series: "Series"
        case .feeds: "Feeds"
        case .calendar: "Calendar"
        }
    }

    public func includes(_ subscription: CargoRemoteSubscription) -> Bool {
        switch (self, subscription.kind) {
        case (.all, _), (.series, .series), (.calendar, .series), (.feeds, .feed): true
        default: false
        }
    }
}

/// A section of the Following list.
public enum CargoFollowingSection: String, CaseIterable, Sendable {
    /// Followed series with an episode that airs today or later, in schedule order.
    case upcoming
    /// The other followed series.
    case following
    case feeds

    public var title: String {
        switch self {
        case .upcoming: "Upcoming"
        case .following: CargoStatusLabel.following.text
        case .feeds: "Feeds"
        }
    }
}

/// One row of the Following list: a followed series or feed, and its schedule entry when it has one.
public struct CargoFollowingRow: Identifiable, Equatable, Sendable {
    public let subscription: CargoRemoteSubscription
    public let schedule: CargoRemoteSubscriptionSchedule?
    public var id: UUID { subscription.id }
}

/// One section of the Following list and its rows.
public struct CargoFollowingGroup: Identifiable, Equatable, Sendable {
    public let section: CargoFollowingSection
    public let rows: [CargoFollowingRow]
    public var id: CargoFollowingSection { section }
}

/// The sections of the Following list. Mac and iPhone show the same sections in the same order.
public enum CargoFollowingList {
    /// `subscriptions` keeps the order of the caller (the sort of the list). Upcoming keeps the schedule order.
    public static func sections(
        subscriptions: [CargoRemoteSubscription], schedule: [CargoRemoteSubscriptionSchedule],
        filter: CargoFollowingFilter = .all, now: Date = Date()
    ) -> [CargoFollowingGroup] {
        let shown = subscriptions.filter(filter.includes)
        let series = shown.filter { if case .series = $0.kind { true } else { false } }
        let feeds = shown.filter { if case .feed = $0.kind { true } else { false } }
        let byID = Dictionary(series.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let entries = Dictionary(schedule.map { ($0.subscriptionID, $0) }, uniquingKeysWith: { first, _ in first })
        var upcomingIDs = Set<UUID>()
        let upcoming = schedule.compactMap { entry -> CargoFollowingRow? in
            guard entry.isUpcoming(now: now), let subscription = byID[entry.subscriptionID],
                  upcomingIDs.insert(entry.subscriptionID).inserted else { return nil }
            return CargoFollowingRow(subscription: subscription, schedule: entry)
        }
        let following = series.filter { !upcomingIDs.contains($0.id) }
            .map { CargoFollowingRow(subscription: $0, schedule: entries[$0.id]) }
        let feedRows = feeds.map { CargoFollowingRow(subscription: $0, schedule: nil) }
        return [
            CargoFollowingGroup(section: .upcoming, rows: upcoming),
            CargoFollowingGroup(section: .following, rows: following),
            CargoFollowingGroup(section: .feeds, rows: feedRows)
        ].filter { !$0.rows.isEmpty }
    }
}

/// One title of the Upcoming TV row on the Apple TV Home.
public struct CargoHomeFollowingTitle: Identifiable, Equatable, Sendable {
    public let hit: CargoIMDbLiteSearchHit
    /// "S1 E5 · Sun", "S2 E9 · 14 Jan", or the episode code when the date cannot be parsed.
    public let line: String?
    public var id: String { hit.id }
}

/// The Upcoming TV row on the Apple TV Home: followed series with an episode today or later,
/// soonest first. Series with no future episode listed, paused series and feeds stay out.
public enum CargoHomeFollowing {
    public static func titles(
        subscriptions: [CargoRemoteSubscription], schedule: [CargoRemoteSubscriptionSchedule],
        now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current
    ) -> [CargoHomeFollowingTitle] {
        let entries = Dictionary(schedule.map { ($0.subscriptionID, $0) }, uniquingKeysWith: { first, _ in first })
        let rows = subscriptions.compactMap { subscription -> (title: CargoHomeFollowingTitle, day: String)? in
            guard !subscription.paused,
                  case .series(let imdbID, let tmdbID, let name, let year) = subscription.kind,
                  let entry = entries[subscription.id],
                  entry.isUpcoming(now: now),
                  let airDate = entry.airDate else { return nil }
            let hit = CargoIMDbLiteSearchHit(
                tmdbID: tmdbID, imdbID: imdbID, mediaType: .tv, title: name, year: year, overview: nil,
                posterURL: entry.posterURL, tmdbRating: nil, libraryItemID: nil, isWatchlisted: false
            )
            let line = line(entry, now: now, calendar: calendar, locale: locale)
            return (CargoHomeFollowingTitle(hit: hit, line: line), airDate)
        }
        return rows.sorted { lhs, rhs in
            if lhs.day != rhs.day { return lhs.day < rhs.day }
            return lhs.title.hit.title.localizedCaseInsensitiveCompare(rhs.title.hit.title) == .orderedAscending
        }
        .map(\.title)
    }

    private static func line(
        _ entry: CargoRemoteSubscriptionSchedule, now: Date, calendar: Calendar, locale: Locale
    ) -> String? {
        let code = entry.season.flatMap { season in
            entry.episode.map { CargoEpisodeCode.text(season: season, episode: $0) }
        }
        guard let code, let airDate = entry.airDate,
              let date = CargoFollowingCalendar.date(airDate, calendar: calendar) else {
            return code
        }
        return code + CargoTitleLine.separator + shortDay(date, now: now, calendar: calendar, locale: locale)
    }

    /// "Today", "Tomorrow", the short weekday within a week, else the day and short month. A tile is narrow.
    private static func shortDay(_ date: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)
        ).day ?? 0
        if days == 0 { return "Today" }
        if days == 1 { return "Tomorrow" }
        let format = DateFormatter()
        format.calendar = calendar
        format.timeZone = calendar.timeZone
        format.locale = locale
        format.setLocalizedDateFormatFromTemplate(days > 1 && days < 7 ? "EEE" : "dMMM")
        return format.string(from: date)
    }
}

/// One episode of the Following calendar. The lines and the badge come from `CargoScheduleRowPresentation`.
public struct CargoFollowingCalendarRow: Identifiable, Equatable, Sendable {
    public let entry: CargoRemoteSubscriptionSchedule
    public let presentation: CargoScheduleRowPresentation
    /// Unique per episode: a series has more than one row.
    public var id: String {
        "\(entry.subscriptionID.uuidString)-\(entry.season ?? 0)-\(entry.episode ?? 0)"
    }
}

/// One air day of the Following calendar.
public struct CargoFollowingCalendarDay: Identifiable, Equatable, Sendable {
    /// YYYY-MM-DD.
    public let day: String
    /// "Today", "Tomorrow", else "Thursday 11 December" in the device locale.
    public let title: String
    public let rows: [CargoFollowingCalendarRow]
    public var id: String { day }
}

/// The Following calendar: the announced episodes of the followed series that air today or later, grouped by air
/// day, soonest first. Mac and iPhone show the same days and rows. The resident sends one entry per episode
/// (`CargoRemoteSnapshot.upcomingEpisodes`). An older resident sends none: the calendar then falls back to the
/// next episode of each series from the schedule.
public enum CargoFollowingCalendar {
    public static func days(
        episodes: [CargoRemoteSubscriptionSchedule]?, schedule: [CargoRemoteSubscriptionSchedule],
        subscriptions: [CargoRemoteSubscription], isConnected: Bool = true,
        now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current
    ) -> [CargoFollowingCalendarDay] {
        let followed = Set(subscriptions.filter(CargoFollowingFilter.calendar.includes).map(\.id))
        let today = dayString(now, calendar: calendar)
        var seen = Set<String>()
        let rows = (episodes ?? schedule).compactMap { entry -> CargoFollowingCalendarRow? in
            guard followed.contains(entry.subscriptionID), entry.season != nil, entry.episode != nil,
                  let airDate = entry.airDate, isValidDay(airDate), airDate >= today else { return nil }
            let row = CargoFollowingCalendarRow(
                entry: entry, presentation: CargoScheduleRowPresentation(entry, isConnected: isConnected, now: now)
            )
            return seen.insert(row.id).inserted ? row : nil
        }
        .sorted { lhs, rhs in
            let left = lhs.entry, right = rhs.entry
            if left.airDate != right.airDate { return (left.airDate ?? "") < (right.airDate ?? "") }
            let order = left.title.localizedCaseInsensitiveCompare(right.title)
            if order != .orderedSame { return order == .orderedAscending }
            return ((left.season ?? 0), (left.episode ?? 0)) < ((right.season ?? 0), (right.episode ?? 0))
        }
        var days: [CargoFollowingCalendarDay] = []
        for row in rows {
            let day = row.entry.airDate ?? ""
            if let last = days.last, last.day == day {
                days[days.count - 1] = CargoFollowingCalendarDay(day: day, title: last.title, rows: last.rows + [row])
            } else {
                days.append(CargoFollowingCalendarDay(
                    day: day, title: title(day: day, today: now, calendar: calendar, locale: locale), rows: [row]
                ))
            }
        }
        return days
    }

    /// "Today", "Tomorrow", else the weekday and the date ("Thursday 11 December"). A day in another year adds it.
    public static func title(day: String, today now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        guard let date = date(day, calendar: calendar) else { return day }
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return "Tomorrow"
        }
        let format = DateFormatter()
        format.calendar = calendar
        format.timeZone = calendar.timeZone
        format.locale = locale
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        format.setLocalizedDateFormatFromTemplate(sameYear ? "EEEEdMMMM" : "EEEEdMMMMyyyy")
        return format.string(from: date)
    }

    static func dayString(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func date(_ day: String, calendar: Calendar) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    static func isValidDay(_ day: String) -> Bool {
        day.count == 10 && date(day, calendar: Calendar(identifier: .gregorian)) != nil
    }
}

extension CargoRemoteSubscriptionSchedule {
    /// True when the next episode airs today or later.
    public func isUpcoming(now: Date) -> Bool {
        guard let airDate, season != nil, episode != nil else { return false }
        let format = DateFormatter()
        format.calendar = Calendar(identifier: .gregorian)
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = .current
        format.dateFormat = "yyyy-MM-dd"
        return airDate >= format.string(from: now)
    }

    /// True when TMDB says the show ended or was cancelled. TMDB sends "Ended" or "Canceled".
    public var showHasEnded: Bool {
        guard let showStatus else { return false }
        let value = showStatus.lowercased()
        return value.contains("ended") || value.contains("canceled") || value.contains("cancelled")
    }
}

extension CargoRemoteSubscription {
    /// "The Bear (2022)", or the feed name.
    public var displayTitle: String {
        switch kind {
        case .series(_, _, let title, let year): year.map { "\(title) (\($0))" } ?? title
        case .feed(_, let title, _, _): title
        }
    }
}

extension CargoRemoteSubscriptionBackfillPolicy {
    /// The words of the backfill choice. A feed says "New items only".
    public func label(isFeed: Bool = false) -> String {
        switch self {
        case .newOnly: isFeed ? "New items only" : "New episodes only"
        case .currentSeason: "Current season"
        case .all: "All episodes"
        }
    }
}

/// A Following row with a schedule entry: the next episode, its air date and how fresh the schedule is.
public struct CargoScheduleRowPresentation: Equatable, Sendable {
    /// "The Bear (2022)".
    public let title: String
    /// "S2 E4 · Episode name", "No upcoming episode · Ended" or "No upcoming episode reported".
    public let episodeLine: String
    /// True when `episodeLine` names an episode. The row shows other lines dimmed.
    public let hasEpisode: Bool
    /// "4 Dec 2026" (`CargoTitleFacts.dateText`) or "Air date not announced".
    public let airDateLine: String
    /// "Updated 2 hours ago", "Offline · cached 2 hours ago" or "Schedule unavailable".
    public let freshness: CargoRelativeStamp
    /// Paused, else the schedule status. The row shows no other status word.
    public let badge: CargoStatusLabel

    /// A schedule older than this is stale.
    public static let staleAfter: TimeInterval = 6 * 60 * 60

    public init(_ entry: CargoRemoteSubscriptionSchedule, isConnected: Bool = true, now: Date = Date()) {
        title = entry.year.map { "\(entry.title) (\($0))" } ?? entry.title
        if let season = entry.season, let number = entry.episode {
            let code = CargoEpisodeCode.text(season: season, episode: number)
            episodeLine = CargoTitleLine.metadata(noun: code, year: nil, extras: [entry.episodeTitle])
            hasEpisode = true
        } else {
            episodeLine = entry.showHasEnded
                ? "No upcoming episode" + CargoTitleLine.separator + CargoStatusLabel.ended.text
                : "No upcoming episode reported"
            hasEpisode = false
        }
        airDateLine = CargoTitleFacts.dateText(entry.airDate) ?? "Air date not announced"
        if let updatedAt = entry.scheduleUpdatedAt {
            let relative = CargoRelativeStamp.relative(updatedAt, now: now)
            let stale = now.timeIntervalSince(updatedAt) > Self.staleAfter
            freshness = CargoRelativeStamp(
                text: (isConnected ? "Updated " : "Offline · cached ") + relative + (stale ? " · Stale" : ""),
                isStale: stale
            )
        } else {
            freshness = CargoRelativeStamp(text: CargoStatusLabel.scheduleUnavailable.text, isStale: true)
        }
        badge = entry.badge
    }
}

/// A Following row without a schedule entry: a feed, or a series the schedule does not list yet.
public struct CargoSubscriptionRowPresentation: Equatable, Sendable {
    public let title: String
    /// "TV Show · New episodes only" or "Feed · New items only · must match 1080p · skips CAM".
    public let detail: String
    /// "Checked 2 hours ago · 4 episodes · 1 sent to put.io", or "Not checked yet".
    public let checked: CargoRelativeStamp
    /// The last check error, when there is one.
    public let error: String?
    /// Paused, Error or Active.
    public let badge: CargoStatusLabel

    /// A check older than this is stale.
    public static let staleAfter: TimeInterval = 24 * 60 * 60

    public init(
        _ subscription: CargoRemoteSubscription, ledger: [CargoRemoteEpisodeLedgerEntry] = [], now: Date = Date()
    ) {
        title = subscription.displayTitle
        switch subscription.kind {
        case .series:
            detail = CargoTitleLine.metadata(
                noun: CargoIMDbLiteMediaType.tv.noun, year: nil, extras: [subscription.backfill.label()]
            )
        case .feed(_, _, let keywords, let unwanted):
            detail = CargoTitleLine.metadata(noun: "Feed", year: nil, extras: [
                subscription.backfill.label(isFeed: true),
                keywords.isEmpty ? nil : "must match " + keywords.joined(separator: ", "),
                unwanted.isEmpty ? nil : "skips " + unwanted.joined(separator: ", ")
            ])
        }
        let summary = Self.ledgerSummary(Self.entries(of: subscription, in: ledger))
        if let checkedAt = subscription.lastCheckedAt {
            let stale = now.timeIntervalSince(checkedAt) > Self.staleAfter
            checked = CargoRelativeStamp(
                text: CargoTitleLine.metadata(
                    noun: "Checked " + CargoRelativeStamp.relative(checkedAt, now: now), year: nil, extras: [summary]
                ),
                isStale: stale
            )
        } else {
            checked = CargoRelativeStamp(
                text: CargoTitleLine.metadata(noun: "Not checked yet", year: nil, extras: [summary]), isStale: true
            )
        }
        error = subscription.lastError.flatMap { $0.isEmpty ? nil : $0 }
        badge = subscription.badge
    }

    /// The ledger entries of one followed series: its own, and the ones of its IMDb ID.
    public static func entries(
        of subscription: CargoRemoteSubscription, in ledger: [CargoRemoteEpisodeLedgerEntry]
    ) -> [CargoRemoteEpisodeLedgerEntry] {
        let imdbID: String? = if case .series(let id, _, _, _) = subscription.kind { normalize(id) } else { nil }
        return ledger.filter { entry in
            entry.subscriptionID == subscription.id || (imdbID != nil && normalize(entry.imdbID) == imdbID)
        }
    }

    /// "4 episodes · 1 sent to put.io · 3 completed". Nil for no entries.
    public static func ledgerSummary(_ entries: [CargoRemoteEpisodeLedgerEntry]) -> String? {
        guard !entries.isEmpty else { return nil }
        var parts = ["\(entries.count) episode\(entries.count == 1 ? "" : "s")"]
        let counts = Dictionary(grouping: entries, by: \.state).mapValues(\.count)
        for state in CargoRemoteEpisodeLedgerState.allCases {
            if let count = counts[state], count > 0 { parts.append("\(count) \(state.badge.text.lowercased())") }
        }
        return parts.joined(separator: CargoTitleLine.separator)
    }

    private static func normalize(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

// MARK: - Watchlist

/// The tabs of the Watchlist on Mac and iPhone. One name and one predicate per tab.
public enum CargoWatchlistFilter: String, CaseIterable, Identifiable, Sendable {
    case all, wanted, onPutIO, inInbox, inLibrary, onMyServices, notOnMyServices

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: "All"
        case .wanted: CargoPipelineStep.wanted.label.text
        case .onPutIO: CargoStatusLabel.onPutIO.text
        case .inInbox: CargoPipelineStep.inInbox.label.text
        case .inLibrary: CargoPipelineStep.inLibrary.label.text
        case .onMyServices: "On My Services"
        case .notOnMyServices: "Not on My Services"
        }
    }

    /// The filters that read the pipeline. The service filters need the service report.
    public var readsServices: Bool { self == .onMyServices || self == .notOnMyServices }

    /// True when a row with this progress and service status shows under the tab. On Put.io means Put.io
    /// or the Mac holds the file and the Inbox does not (`isOnPutIO`). The service report covers saved
    /// titles only, so an imported row has no service status and never matches a service tab.
    public func matches(_ progress: CargoWatchlistProgress, service: CargoWatchlistServiceStatus?) -> Bool {
        switch self {
        case .all: true
        case .wanted: progress == .wanted
        case .onPutIO: progress.isOnPutIO
        case .inInbox: progress == .inInbox
        case .inLibrary: progress == .inLibrary
        case .onMyServices: service == .onMine
        case .notOnMyServices: service.map { $0 != .onMine } ?? false
        }
    }
}

extension CargoWatchlistProgress {
    /// The progress of a title saved in Cargo, from its title state. The resident sends a progress only for
    /// imported rows, so a saved title reads its Library item and its transfer stage.
    public static func saved(isInLibrary: Bool, stage: CargoTitleStage?) -> CargoWatchlistProgress {
        if isInLibrary { return .inLibrary }
        guard let stage else { return .wanted }
        switch stage {
        case .unconfirmed: return .submissionUncertain
        case .sentToPutIO, .downloading: return .transferring
        case .copying: return .syncing
        case .needsReview: return .inInbox
        case .failed: return .failed
        case .ready: return .inLibrary
        case .externalJob, .none: return .wanted
        }
    }
}

/// The sorts of the Watchlist on Mac and iPhone.
public enum CargoWatchlistSort: String, CaseIterable, Identifiable, Sendable {
    case added, year, title, status

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .added: "Recently Added"
        case .year: "Year"
        case .title: "Title"
        case .status: "Status"
        }
    }

    /// Recently Added: newest first, undated last. Year: newest first. Status: along the journey
    /// (`journeyOrder`). Every tie goes to the title, A to Z.
    public func ordered<Item>(
        _ items: [Item], added: (Item) -> Date?, year: (Item) -> Int?, title: (Item) -> String,
        progress: (Item) -> CargoWatchlistProgress
    ) -> [Item] {
        items.sorted { first, second in
            let byTitle = title(first).localizedStandardCompare(title(second)) == .orderedAscending
            switch self {
            case .added:
                let left = added(first) ?? .distantPast
                let right = added(second) ?? .distantPast
                return left == right ? byTitle : left > right
            case .year:
                let left = year(first) ?? 0
                let right = year(second) ?? 0
                return left == right ? byTitle : left > right
            case .title:
                return byTitle
            case .status:
                let left = progress(first).step.journeyOrder
                let right = progress(second).step.journeyOrder
                return left == right ? byTitle : left < right
            }
        }
    }
}

// MARK: - Releases

/// The resolution groups of a release list. A group has one title.
public enum CargoReleaseResolution: String, CaseIterable, Identifiable, Sendable {
    case uhd, fullHD, hd, sd

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .uhd: "2160p"
        case .fullHD: "1080p"
        case .hd: "720p"
        case .sd: "SD"
        }
    }

    /// Reads the `releaseInfo.resolution` text: 2160p and 4K are `uhd`, 480p, 576p and SD are `sd`.
    /// Empty or unknown text gives nil.
    public init?(resolution: String) {
        switch resolution.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "2160p", "4k": self = .uhd
        case "1080p": self = .fullHD
        case "720p": self = .hd
        case "480p", "576p", "sd": self = .sd
        default: return nil
        }
    }
}

/// The resolution filter of a release list on Mac, iPhone and Apple TV.
public enum CargoReleaseFilter: Hashable, Identifiable, Sendable {
    case all
    case resolution(CargoReleaseResolution)

    public var id: String {
        switch self {
        case .all: "all"
        case .resolution(let value): value.rawValue
        }
    }

    public init?(id: String) {
        if id == "all" {
            self = .all
        } else if let value = CargoReleaseResolution(rawValue: id) {
            self = .resolution(value)
        } else {
            return nil
        }
    }

    public var title: String {
        switch self {
        case .all: "All"
        case .resolution(let value): value.title
        }
    }

    /// All, then only the resolutions that the results hold, in the order 2160p, 1080p, 720p, SD.
    public static func available<Item>(in items: [Item], resolution: (Item) -> String) -> [CargoReleaseFilter] {
        let held = Set(items.compactMap { CargoReleaseResolution(resolution: resolution($0)) })
        return [.all] + CargoReleaseResolution.allCases.filter { held.contains($0) }.map { .resolution($0) }
    }

    /// Keeps the incoming order. A release with an unknown resolution shows only under All.
    public func filtered<Item>(_ items: [Item], resolution: (Item) -> String) -> [Item] {
        switch self {
        case .all: items
        case .resolution(let wanted): items.filter { CargoReleaseResolution(resolution: resolution($0)) == wanted }
        }
    }
}

/// The sorts of a release list on Mac, iPhone and Apple TV.
public enum CargoReleaseSort: String, CaseIterable, Identifiable, Sendable {
    case best, seeders, size, date

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .best: "Best"
        case .seeders: "Seeders"
        case .size: "Size"
        case .date: "Date"
        }
    }

    /// Best keeps the incoming order (`CargoReleaseRanking`). Seeders: most first. Size: largest first.
    /// Date: newest first, undated last. A tie keeps the incoming order.
    public func ordered<Item>(
        _ items: [Item], seeders: (Item) -> Int64, size: (Item) -> Int64, uploadedAt: (Item) -> String
    ) -> [Item] {
        if self == .best { return items }
        let keyed = items.enumerated().map { entry in
            (offset: entry.offset, item: entry.element, seeders: seeders(entry.element), size: size(entry.element),
             date: CargoReleaseDisplay.parseDate(uploadedAt(entry.element)) ?? .distantPast)
        }
        return keyed.sorted { left, right in
            switch self {
            case .best: return left.offset < right.offset
            case .seeders: return left.seeders == right.seeders ? left.offset < right.offset : left.seeders > right.seeders
            case .size: return left.size == right.size ? left.offset < right.offset : left.size > right.size
            case .date: return left.date == right.date ? left.offset < right.offset : left.date > right.date
            }
        }.map(\.item)
    }
}

// MARK: - Library

/// A narrower look inside a Library tab or shelf: the "Show Only" choice on Mac and iPhone.
public enum CargoLibraryCheck: String, CaseIterable, Identifiable, Sendable {
    case incomplete, unmatched, leavingSoon, health, betterVersion

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .incomplete: CargoStatusLabel.incomplete.text
        case .unmatched: CargoStatusLabel.unmatched.text
        case .leavingSoon: "Leaving Soon"
        case .health: "Health"
        case .betterVersion: "Better Version"
        }
    }

    /// Incomplete: a show that lacks episodes TMDB lists. Unmatched: a title with no TMDB match (a video
    /// never has one, so it never shows). Leaving Soon: the clean-up window. Health: a file finding. Better Version:
    /// the file is below the hardware quality profile (cargo#103, `CargoQualityUpgradeCandidate`).
    public func matches(
        _ item: CargoRemoteLibraryItem, leavingSoonIDs: Set<String>, health: CargoFileHealthReport?,
        betterVersionIDs: Set<String> = []
    ) -> Bool {
        switch self {
        case .incomplete: item.isIncomplete
        case .unmatched: item.kind != .video && item.metadata == nil
        case .leavingSoon: leavingSoonIDs.contains(item.id)
        case .health: health?.findings(forLibraryItem: item.id).isEmpty == false
        case .betterVersion: betterVersionIDs.contains(item.id)
        }
    }
}

/// The filter menu of the Library on Mac and iPhone: Hide Watched and one Show Only check.
public struct CargoLibraryFilter: Equatable, Sendable {
    public var hideWatched: Bool
    public var check: CargoLibraryCheck?
    /// Only the films of one film list. Combines with the two above.
    public var list: CargoFilmList?
    /// With a film list: rows follow the list's rank (`CargoFilmList.orderTitle`). A sort choice turns it off.
    public var listOrder: Bool

    public static let filmListTitle = "Film List"
    public static let hideWatchedTitle = "Hide Watched"
    public static let showOnlyTitle = "Show Only"
    public static let everythingTitle = "Everything"

    public init(
        hideWatched: Bool = false, check: CargoLibraryCheck? = nil, list: CargoFilmList? = nil, listOrder: Bool = true
    ) {
        self.hideWatched = hideWatched
        self.check = check
        self.list = list
        self.listOrder = listOrder
    }

    /// True when the filter hides some rows.
    public var isActive: Bool { hideWatched || check != nil || list != nil }

    /// The menu value for VoiceOver: the check, else Hide Watched, else None.
    public var summary: String {
        let parts = [list?.title, check?.title ?? (hideWatched ? Self.hideWatchedTitle : nil)].compactMap { $0 }
        return parts.isEmpty ? "None" : parts.joined(separator: ", ")
    }

    /// The order of a filtered list: under Leaving Soon the title that leaves first comes first, else the
    /// order stays as given. A film list without that check is in list order while `listOrder` is on, else it
    /// keeps the chosen sort.
    public func ordered<Item>(
        _ items: [Item], id: (Item) -> String, leavingSoon: [CargoCleanupTitle], listRank: [String: Int] = [:]
    ) -> [Item] {
        let rank: [String: Int]
        if check == .leavingSoon {
            rank = Dictionary(leavingSoon.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        } else if list != nil, listOrder {
            rank = listRank
        } else {
            return items
        }
        return items.enumerated().sorted { first, second in
            let left = rank[id(first.element)] ?? Int.max
            let right = rank[id(second.element)] ?? Int.max
            return left == right ? first.offset < second.offset : left < right
        }.map(\.element)
    }

    /// Leaving Soon ignores Hide Watched: a watched title is the one that leaves.
    /// `showsWhenHidingWatched` runs only while Hide Watched is on.
    public func includes(
        _ item: CargoRemoteLibraryItem, leavingSoonIDs: Set<String>, health: CargoFileHealthReport?,
        betterVersionIDs: Set<String> = [], listItemIDs: Set<String> = [], showsWhenHidingWatched: () -> Bool
    ) -> Bool {
        if list != nil, !listItemIDs.contains(item.id) { return false }
        if hideWatched, check != .leavingSoon, !showsWhenHidingWatched() { return false }
        return check?.matches(item, leavingSoonIDs: leavingSoonIDs, health: health, betterVersionIDs: betterVersionIDs) ?? true
    }
}

extension CargoTitleVisibility {
    /// Hide Watched for a Library item, from the title state and the catalog. The Mac reads its own state.
    public static func showsWhenHidingWatched(
        _ item: CargoRemoteLibraryItem, state: CargoTitleState?, catalog: CargoPersonalCatalog
    ) -> Bool {
        guard let state else { return true }
        return showsWhenHidingWatched(state, for: item) { episode in
            guard let title = item.personalTitle else { return false }
            return catalog.isWatched(title, episode: episode.personalEpisode)
        }
    }
}

extension CargoRemoteLibraryItem {
    /// The seasons that lack episodes TMDB lists, in season order. Empty for a movie or with no metadata.
    public var missingSeasons: [(season: Int, have: Int, expected: Int)] {
        guard kind == .show, let counts = metadata?.episodeCounts else { return [] }
        return counts.keys.sorted().compactMap { season in
            let expected = counts[season] ?? 0
            let have = episodes[season, default: []].count
            return season > 0 && expected > 0 && have < expected ? (season, have, expected) : nil
        }
    }

    /// A show that lacks episodes TMDB lists.
    public var isIncomplete: Bool { !missingSeasons.isEmpty }
}

/// One Library row on every platform: the detail line, the notes and the badge. Mac local, Mac remote and
/// iPhone show the same row. A row never shows a folder path.
public struct CargoLibraryRowPresentation: Equatable, Sendable {
    /// "Movie · 2020 · 2.1 GB · Added 3 Dec 2026", "TV Show · 2020 · 2 seasons · 18 episodes · …",
    /// "Channel · 4:05 · 1.2 GB · Added …".
    public let detail: String
    /// "Season 2 · 6 of 10" for an incomplete show, then the file health lines.
    public let notes: [String]
    /// One badge, in one order: pending Trash, Leaving Soon, file health, Unmatched or Not Looked Up,
    /// Incomplete, Complete.
    public let badge: CargoStatusLabel?

    /// The most health lines a row shows. The rest is "N more".
    public static let healthLineLimit = 6

    /// `lookedUp` is nil when the client cannot look a title up (no TMDB key): the row shows no match badge.
    /// False means Cargo did not try yet.
    public init(
        _ item: CargoRemoteLibraryItem, pendingTrash: CargoLibraryTrashRequest? = nil,
        cleanup: CargoCleanupReport? = nil, health: CargoFileHealthReport? = nil,
        healthExcluding: CargoHealthKind? = nil, lookedUp: Bool? = true, now: Date = Date()
    ) {
        detail = Self.detail(item)
        var notes: [String] = []
        let missing = item.missingSeasons
        if !missing.isEmpty {
            notes.append(missing.map { "Season \($0.season) · \($0.have) of \($0.expected)" }.joined(separator: "  ·  "))
        }
        let findings = health?.findings(forLibraryItem: item.id) ?? []
        notes += findings.prefix(Self.healthLineLimit).map(\.line)
        if findings.count > Self.healthLineLimit { notes.append("\(findings.count - Self.healthLineLimit) more") }
        self.notes = notes

        if let pendingTrash {
            badge = pendingTrash.status.badge
        } else if let leaving = cleanup?.badgeLabel(forLibraryItem: item.id, now: now) {
            badge = leaving
        } else if let healthBadge = health?.badgeLabel(forLibraryItem: item.id, excluding: healthExcluding) {
            badge = healthBadge
        } else if item.kind != .video, item.metadata == nil, let lookedUp {
            badge = lookedUp ? .unmatched : .notLookedUp
        } else if !missing.isEmpty {
            badge = .incomplete
        } else if item.kind == .show, item.metadata?.episodeCounts.isEmpty == false {
            badge = .complete
        } else {
            badge = nil
        }
    }

    /// The one detail line of a Library item.
    public static func detail(_ item: CargoRemoteLibraryItem) -> String {
        let size = item.sizeBytes > 0 ? CargoDiskText.bytes(item.sizeBytes) : nil
        let added = "Added " + CargoTitleLine.date(item.addedAt)
        switch item.kind {
        case .movie:
            return CargoTitleLine.metadata(noun: item.kind.noun, year: item.year, extras: [size, added])
        case .show:
            return CargoTitleLine.metadata(noun: item.kind.noun, year: item.year, extras: [
                count(item.seasonCount, "season"), count(item.episodeCount, "episode"), size, added
            ])
        case .video:
            let channel = item.channel ?? (item.videoID == nil ? item.kind.noun : "YouTube")
            let length = item.durationSeconds.map { CargoYouTubeDuration.clock(seconds: $0) }
            return CargoTitleLine.metadata(noun: channel, year: nil, extras: [length, size, added])
        }
    }

    private static func count(_ value: Int, _ noun: String) -> String? {
        value > 0 ? "\(value) \(noun)\(value == 1 ? "" : "s")" : nil
    }
}

// MARK: - Theater

/// The filter of the Theater list on Mac and iPhone: All, Active or Ended.
public enum CargoTheaterFilter: String, CaseIterable, Identifiable, Sendable {
    case all, active, ended

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: "All"
        case .active: CargoStatusLabel.active.text
        case .ended: CargoStatusLabel.ended.text
        }
    }

    /// Ended is every link that does not serve: expired, views used, revoked or file missing.
    public func matches(_ status: CargoRemoteTheaterShareStatus) -> Bool {
        switch self {
        case .all: true
        case .active: status == .active
        case .ended: status != .active
        }
    }
}

/// One Theater link row on Mac and iPhone: one detail line and the status badge from the registry.
public enum CargoTheaterShareLine {
    /// "Episode 2 · Expires in 3 days · 1/3 full views · 2 viewers · Stream only".
    public static func detail(_ share: CargoRemoteTheaterShare, now: Date = Date()) -> String {
        var parts: [String?] = [share.subtitle, expiry(share.expiresAt, now: now)]
        parts.append(share.maxFullViews.map { "\(share.fullViews)/\($0) full views" }
            ?? "\(share.fullViews) full view\(share.fullViews == 1 ? "" : "s")")
        if let maxViewers = share.maxUniqueViewers {
            parts.append("\(share.uniqueViewerCount)/\(maxViewers) viewers")
        } else if share.uniqueViewerCount > 0 {
            parts.append("\(share.uniqueViewerCount) viewer\(share.uniqueViewerCount == 1 ? "" : "s")")
        }
        parts.append(share.allowDownload ? "\(share.downloads) download\(share.downloads == 1 ? "" : "s")" : "Stream only")
        if share.blockedViewerAttempts > 0 { parts.append("\(share.blockedViewerAttempts) blocked") }
        return CargoTitleLine.metadata(noun: nil, year: nil, extras: parts)
    }

    /// "Expires in 3 days", "Expired 3 Dec 2026" or "No time expiry".
    public static func expiry(_ expiresAt: Date?, now: Date = Date()) -> String {
        guard let expiresAt else { return "No time expiry" }
        if now >= expiresAt { return "Expired " + CargoTitleLine.date(expiresAt) }
        let days = max(1, Int((expiresAt.timeIntervalSince(now) / 86_400).rounded(.up)))
        return days == 1 ? "Expires in 1 day" : "Expires in \(days) days"
    }
}

// MARK: - Releases

/// Where the Get button of a release row stands. iPhone and Apple TV show it the same way.
public enum CargoReleaseSendState: Equatable, Sendable {
    /// The release can go to Put.io now.
    case ready
    /// Another release of the list is on its way. This one waits.
    case waiting
    case sending
    case sent
    /// The release has no link, or Chill or Put.io is not connected.
    case unavailable

    /// The state of one release in a list that sends one release at a time.
    public static func state(
        releaseID: String, link: String, sendingID: String?, sentID: String?, canSend: Bool
    ) -> CargoReleaseSendState {
        if sentID == releaseID { return .sent }
        if sendingID == releaseID { return .sending }
        if link.isEmpty || !canSend { return .unavailable }
        if sendingID != nil { return .waiting }
        return .ready
    }

    /// The button text: Get, Getting…, Sent or Unavailable.
    public var title: String {
        switch self {
        case .ready, .waiting: CargoTitleMenu.get.title
        case .sending: "Getting…"
        case .sent: "Sent"
        case .unavailable: "Unavailable"
        }
    }

    /// The SF Symbol of the button. Nil while it sends: the row shows a spinner.
    public var symbolName: String? {
        switch self {
        case .ready: "arrow.down.circle.fill"
        case .waiting: "arrow.down.circle"
        case .sending: nil
        case .sent: "checkmark.circle.fill"
        case .unavailable: "nosign"
        }
    }

    public var accessibilityValue: String {
        switch self {
        case .ready: ""
        case .waiting: "Wait for the other release"
        case .sending: "Getting"
        case .sent: "Sent"
        case .unavailable: "Not available"
        }
    }

    /// Only a ready release takes a tap.
    public var canSend: Bool { self == .ready }

    /// The message when a send fails: "Couldn’t send this release. <reason>".
    public static func failureMessage(_ reason: String) -> String {
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        let lead = "Couldn\u{2019}t send this release"
        return reason.isEmpty ? lead : "\(lead). \(reason)"
    }

    /// A failed send shows as an error toast, never an alert. The button goes back to Get.
    public static func failureToast(_ reason: String) -> CargoToast {
        .error(id: "release-send", message: failureMessage(reason), symbol: "arrow.down.circle")
    }
}

extension CargoReleaseDisplay {
    /// The chips as one line of text: "1080p · HDR · WEB-DL · x265".
    public static func chipLine(_ result: CargoRemoteSearchResult) -> String {
        chips(result).map(\.text).joined(separator: CargoTitleLine.separator)
    }

    /// "YTS · Chill": the indexer and the source, each once.
    public static func sourceLine(_ result: CargoRemoteSearchResult) -> String {
        [result.indexer, result.source].filter { !$0.isEmpty }
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            .joined(separator: CargoTitleLine.separator)
    }

    /// "340 seeds · 12 peers · 2.1 GB · 3d". Without the seeds when the row shows them as a badge.
    public static func numbersLine(_ result: CargoRemoteSearchResult, includesSeeds: Bool = true, now: Date = Date()) -> String {
        var parts: [String] = includesSeeds ? ["\(result.seeders) seeds"] : []
        if result.peers > 0 { parts.append("\(result.peers) peers") }
        if let size = sizeText(result) { parts.append(size) }
        if let age = ageText(result.uploadedAt, now: now) { parts.append(age) }
        return parts.joined(separator: CargoTitleLine.separator)
    }
}

// MARK: - Put.io Files

/// One Put.io Files row on Mac and iPhone: the detail line and the badge. A row never shows a folder path.
public struct CargoPutIOFileRowPresentation: Equatable, Sendable {
    public enum Kind: Sendable { case folder, media, archive }

    /// "Folder", or the size of a media file or an archive.
    public let detail: String
    /// A deleted file, else the badge of its Library sync job. An archive says Archive, or Extracting.
    public let badge: CargoStatusLabel?

    public init(
        kind: Kind, sizeBytes: Int64, jobBadge: CargoStatusLabel? = nil,
        isDeleted: Bool = false, extractionRequested: Bool = false
    ) {
        switch kind {
        case .folder:
            detail = CargoRowText.folder
            badge = nil
        case .media:
            detail = CargoDiskText.bytes(sizeBytes)
            badge = isDeleted ? .deleted : jobBadge
        case .archive:
            detail = CargoDiskText.bytes(sizeBytes)
            badge = extractionRequested ? .extracting : .archive
        }
    }
}

// MARK: - Inbox

/// One Inbox row: its detail lines, its error and its badge. Mac and iPhone show the same row.
/// The destination is the display path the Mac resident knows. A remote client has none and passes nil.
public struct CargoInboxRowPresentation: Equatable, Sendable {
    /// "→ destination", "Review manually · reason", "Not tracked by Cargo".
    public let lines: [String]
    /// The failure of a sync job, shown under the lines.
    public let error: String?
    public let badge: CargoStatusLabel

    private init(lines: [String], error: String? = nil, badge: CargoStatusLabel) {
        self.lines = lines
        self.error = error
        self.badge = badge
    }

    /// A sync job that runs or waits. It shows a line only when it has a destination.
    public static func job(
        destination: String?, libraryRoot: String? = nil, errorMessage: String?, badge: CargoStatusLabel
    ) -> Self {
        Self(
            lines: destination.map { [CargoRowText.destination($0, libraryRoot: libraryRoot)] } ?? [],
            error: errorMessage.flatMap { $0.isEmpty ? nil : $0 }, badge: badge
        )
    }

    /// A file that waits in the Inbox. `canOrganize` is true when Cargo can name it. `exists` is false when
    /// the file left the folder.
    public static func waiting(
        destination: String?, libraryRoot: String? = nil, canOrganize: Bool, reason: String?, isTracked: Bool,
        exists: Bool = true
    ) -> Self {
        var lines: [String] = []
        if let destination {
            lines.append(CargoRowText.destination(destination, libraryRoot: libraryRoot))
        } else if !canOrganize {
            lines.append(CargoRowText.reviewManually(reason: reason))
        }
        if !isTracked { lines.append(CargoRowText.notTracked) }
        let badge: CargoStatusLabel = if !exists {
            .fileMissing
        } else if !canOrganize {
            .needsReview
        } else {
            CargoPipelineStep.inInbox.label
        }
        return Self(lines: lines, badge: badge)
    }

    /// A file Cargo organized.
    public static func organized(destination: String?, libraryRoot: String? = nil) -> Self {
        Self(
            lines: [destination.map { CargoRowText.destination($0, libraryRoot: libraryRoot) }
                ?? CargoRowText.destinationUnavailable],
            badge: CargoPipelineStep.completed.label
        )
    }
}

// MARK: - History (Activity)

/// One Activity row: the date and detail line, the badge and the tone of the title.
public struct CargoHistoryRowPresentation: Equatable, Sendable {
    /// The exact time of the entry. The Mac formats it, the iPhone shows it relative.
    public let date: Date
    /// The entry detail text.
    public let detail: String
    /// "Title · detail", for Copy Entry.
    public let copyText: String
    /// Nothing for info, OK for success, Warning, Failed.
    public let badge: CargoStatusLabel?
    /// The title tone: nil for info and success, else the tone of the kind.
    public let titleTone: CargoStatusTone?

    public init(title: String, detail: String, date: Date, kind: CargoRemoteHistoryKind) {
        self.date = date
        self.detail = detail
        copyText = detail.isEmpty ? title : title + CargoTitleLine.separator + detail
        switch kind {
        case .info:
            badge = nil
            titleTone = nil
        case .success:
            badge = .ok
            titleTone = nil
        case .warning:
            badge = .warning
            titleTone = .warning
        case .failure:
            badge = CargoPipelineStep.failed.label
            titleTone = .failure
        }
    }
}

// MARK: - Search window

/// The second line of a Mac search window result.
public enum CargoSearchHitLine {
    /// The first result: it opens Discover.
    public static var findReleases: String { CargoTitleMenu.findReleases.title }

    /// "Library · Movie".
    public static func library(noun: String) -> String { CargoRowText.library + CargoTitleLine.separator + noun }

    /// "Watchlist · On Watchlist".
    public static func watchlist(status: CargoStatusLabel) -> String { CargoRowText.watchlist + CargoTitleLine.separator + status.text }
}

// MARK: - Imported Watchlist rows

/// The subtitle of a row from the imported IMDb list: year, then the IMDb title type, then any extras.
public enum CargoWatchlistRowLine {
    /// "2022 · TV Series · Added 3 Dec 2026". With no year, type or date it falls back to the IMDb ID.
    public static func imported(
        year: Int?, titleType: String?, addedAt: Date? = nil, imdbID: String? = nil, extras: [String?] = []
    ) -> String {
        let added = addedAt.map { "Added " + CargoTitleLine.date($0) }
        let line = CargoTitleLine.metadata(noun: nil, year: year, extras: [titleType, added] + extras)
        return line.isEmpty ? (imdbID ?? "") : line
    }
}
