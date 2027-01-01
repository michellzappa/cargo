import Foundation

/// What the shelf layout needs to know about one video on a video shelf. A downloaded YouTube video and a
/// local video (a class on the Practice shelf) both fit. The apps build it from their Library item.
public struct CargoVideoShelfVideo: Equatable, Identifiable, Sendable {
    /// The Library item ID.
    public var id: String
    public var title: String
    /// The channel or the folder that holds the file. Nil when the item has none.
    public var channel: String?
    /// The YouTube channel ID, when the sidecar has it. Follow needs it.
    public var channelID: String?
    /// The day of the upload. Nil for a local video and for older downloads.
    public var uploadDate: Date?
    /// When the file arrived in the Library.
    public var addedAt: Date
    public var durationSeconds: Int?
    public var isWatched: Bool
    /// The share played, 0 to 1, while the video can resume. Nil otherwise.
    public var progress: Double?
    /// When the person last played the video. Continue Watching sorts by it.
    public var lastPlayedAt: Date?

    public init(
        id: String, title: String, channel: String? = nil, channelID: String? = nil, uploadDate: Date? = nil,
        addedAt: Date, durationSeconds: Int? = nil, isWatched: Bool = false, progress: Double? = nil,
        lastPlayedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.channel = channel
        self.channelID = channelID
        self.uploadDate = uploadDate
        self.addedAt = addedAt
        self.durationSeconds = durationSeconds
        self.isWatched = isWatched
        self.progress = progress
        self.lastPlayedAt = lastPlayedAt
    }

    /// The date that orders the video: the upload, else the day it arrived in the Library.
    public var date: Date { uploadDate ?? addedAt }

    /// The video started and can resume.
    public var isStarted: Bool { progress != nil && !isWatched }

    /// The video belongs in the Continue Watching row (`CargoContinueWatching`).
    public func isContinuing(now: Date) -> Bool {
        guard isStarted, let progress, let lastPlayedAt else { return false }
        let length = durationSeconds.map(Double.init) ?? 0
        let position = progress * length
        let barelyStarted = CargoContinueWatching.isBarelyStarted(position: position, duration: length)
        guard !CargoContinueWatching.isIdle(since: lastPlayedAt, now: now, barelyStarted: barelyStarted) else { return false }
        guard length > 0 else { return true }
        return position >= CargoContinueWatching.minimumSeconds
            && !CargoContinueWatching.isAtEnd(position: position, duration: length)
    }
}

/// The sort and filter bar of a video grid: Newest, Oldest, Unwatched and Longest.
public enum CargoVideoShelfSort: String, CaseIterable, Codable, Identifiable, Sendable {
    case newest, oldest, unwatched, longest

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .newest: "Newest"
        case .oldest: "Oldest"
        case .unwatched: "Unwatched"
        case .longest: "Longest"
        }
    }

    /// The stored value, or Newest for nil and an unknown value.
    public init(stored: String?) {
        self = stored.flatMap(Self.init(rawValue:)) ?? .newest
    }
}

/// One channel of a video shelf, for a channel outline or a channel page header.
public struct CargoVideoShelfChannel: Equatable, Identifiable, Sendable {
    public let name: String
    public let channelID: String?
    public let count: Int
    /// The newest upload of the channel. Channels sort by it.
    public let newest: Date

    public var id: String { name }

    /// `12 videos`.
    public var countText: String { CargoVideoShelfLayout.countText(count) }
}

/// What a section of a video shelf holds.
public enum CargoVideoShelfSectionKind: Hashable, Sendable {
    /// A small shelf: one grid, no grouping.
    case all
    case continueWatching
    case new
    /// The row of one channel with 3 or more videos.
    case channel(String)
    /// Channels with 1 or 2 videos share this row.
    case otherChannels
    /// The full grid under the rows, with the sort bar.
    case allVideos
}

/// One section of a video shelf. A row scrolls sideways; a grid wraps.
public struct CargoVideoShelfSection<Item> {
    public typealias Kind = CargoVideoShelfSectionKind

    public let kind: Kind
    public let items: [Item]
    /// How many videos the section stands for. A channel row shows at most `rowLimit` of them.
    public let totalCount: Int

    public init(kind: Kind, items: [Item], totalCount: Int? = nil) {
        self.kind = kind
        self.items = items
        self.totalCount = totalCount ?? items.count
    }

    public var id: String {
        switch kind {
        case .all: "all"
        case .continueWatching: "continue"
        case .new: "new"
        case .channel(let name): "channel:" + name
        case .otherChannels: "other"
        case .allVideos: "allVideos"
        }
    }

    /// The header. Nil for the single grid of a small shelf.
    public var title: String? {
        switch kind {
        case .all: nil
        case .continueWatching: "Continue Watching"
        case .new: "New"
        case .channel(let name): name
        case .otherChannels: "Other Channels"
        case .allVideos: "All Videos"
        }
    }

    /// The channel a "See All" header opens. Only a channel row has one.
    public var channel: String? {
        if case .channel(let name) = kind { return name }
        return nil
    }

    /// True for a horizontal row. The single grid and All Videos wrap.
    public var isRow: Bool {
        switch kind {
        case .all, .allVideos: false
        default: true
        }
    }

    /// The sort bar sits above the grids.
    public var showsSortBar: Bool { !isRow }

    /// The same section with other items, for an app that maps the layout onto its own type.
    public func map<Other>(_ transform: (Item) -> Other) -> CargoVideoShelfSection<Other> {
        CargoVideoShelfSection<Other>(kind: kind, items: items.map(transform), totalCount: totalCount)
    }
}

extension CargoVideoShelfSection: Equatable where Item: Equatable {}
extension CargoVideoShelfSection: Sendable where Item: Sendable {}
extension CargoVideoShelfSection: Identifiable {}

/// One layout rule for every video shelf (cargo#346). It turns a shelf's videos and their play positions into
/// sections. Mac, iPhone and Apple TV only draw the sections.
///
/// - Up to `gridLimit` videos: one grid, newest first, no grouping.
/// - More: Continue Watching, New, one row per channel with `channelRowMinimum` or more videos (ordered by
///   newest upload), Other Channels, then All Videos with the sort bar.
public enum CargoVideoShelfLayout {
    /// A shelf with more videos than this shows rows.
    public static let gridLimit = 24
    /// A channel needs this many videos for its own row.
    public static let channelRowMinimum = 3
    /// New lists unwatched videos that arrived in the Library in this many days.
    public static let newDays = 14
    /// The most videos in one row. A channel row header opens the rest.
    public static let rowLimit = 20
    /// A list row section (iPhone list view) shows this many videos. See All opens a channel.
    public static let compactRowLimit = 5

    public enum Mode: Equatable, Sendable { case grid, rows }

    public static func mode(count: Int) -> Mode { count > gridLimit ? .rows : .grid }

    /// The sections of a shelf. `video` describes an item. `sort` orders the grid (and All Videos).
    public static func sections<Item>(
        _ items: [Item], sort: CargoVideoShelfSort = .newest, now: Date = Date(),
        video: (Item) -> CargoVideoShelfVideo
    ) -> [CargoVideoShelfSection<Item>] {
        guard !items.isEmpty else { return [] }
        let pairs = items.map { (item: $0, video: video($0)) }
        let all = ordered(pairs, by: sort)
        guard mode(count: items.count) == .rows else {
            return [CargoVideoShelfSection(kind: .all, items: all.map(\.item))]
        }
        var sections: [CargoVideoShelfSection<Item>] = []

        let started = pairs.filter { $0.video.isContinuing(now: now) }
            .sorted { ($0.video.lastPlayedAt ?? .distantPast) > ($1.video.lastPlayedAt ?? .distantPast) }
        if !started.isEmpty {
            sections.append(row(.continueWatching, started))
        }

        let cutoff = now.addingTimeInterval(-Double(newDays) * 86_400)
        let fresh = pairs.filter { !$0.video.isWatched && $0.video.addedAt >= cutoff }
            .sorted { lhs, rhs in
                lhs.video.addedAt != rhs.video.addedAt ? lhs.video.addedAt > rhs.video.addedAt : lhs.video.date > rhs.video.date
            }
        if !fresh.isEmpty {
            sections.append(row(.new, fresh))
        }

        var byChannel: [String: [(item: Item, video: CargoVideoShelfVideo)]] = [:]
        var others: [(item: Item, video: CargoVideoShelfVideo)] = []
        for pair in pairs {
            if let name = channelName(pair.video) {
                byChannel[name, default: []].append(pair)
            } else {
                others.append(pair)
            }
        }
        let channelRows = byChannel.filter { $0.value.count >= channelRowMinimum }
            .map { (name: $0.key, videos: ordered($0.value, by: .newest)) }
            .sorted { lhs, rhs in
                let left = lhs.videos.first?.video.date ?? .distantPast
                let right = rhs.videos.first?.video.date ?? .distantPast
                return left != right ? left > right : lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        for channel in channelRows {
            sections.append(row(.channel(channel.name), channel.videos))
        }
        others += byChannel.filter { $0.value.count < channelRowMinimum }.flatMap(\.value)
        if !others.isEmpty {
            sections.append(row(.otherChannels, ordered(others, by: .newest)))
        }

        sections.append(CargoVideoShelfSection(kind: .allVideos, items: all.map(\.item), totalCount: items.count))
        return sections
    }

    /// The sections of plain `CargoVideoShelfVideo` values.
    public static func sections(
        _ videos: [CargoVideoShelfVideo], sort: CargoVideoShelfSort = .newest, now: Date = Date()
    ) -> [CargoVideoShelfSection<CargoVideoShelfVideo>] {
        sections(videos, sort: sort, now: now) { $0 }
    }

    /// Items in the order of `sort`. Unwatched hides the watched videos and lists the rest newest first.
    public static func sorted<Item>(
        _ items: [Item], by sort: CargoVideoShelfSort, video: (Item) -> CargoVideoShelfVideo
    ) -> [Item] {
        ordered(items.map { (item: $0, video: video($0)) }, by: sort).map(\.item)
    }

    /// The videos of one channel, in the order of `sort`. The Library channel page shows them.
    public static func videos<Item>(
        _ items: [Item], inChannel name: String, sort: CargoVideoShelfSort = .newest,
        video: (Item) -> CargoVideoShelfVideo
    ) -> [Item] {
        let pairs = items.map { (item: $0, video: video($0)) }.filter { channelName($0.video) == name }
        return ordered(pairs, by: sort).map(\.item)
    }

    /// Every channel of the shelf, newest upload first. The Mac channel outline lists them.
    public static func channels<Item>(_ items: [Item], video: (Item) -> CargoVideoShelfVideo) -> [CargoVideoShelfChannel] {
        var order: [String] = []
        var groups: [String: [CargoVideoShelfVideo]] = [:]
        for item in items {
            let value = video(item)
            guard let name = channelName(value) else { continue }
            if groups[name] == nil { order.append(name) }
            groups[name, default: []].append(value)
        }
        return order.compactMap { name -> CargoVideoShelfChannel? in
            guard let videos = groups[name] else { return nil }
            return CargoVideoShelfChannel(
                name: name, channelID: videos.lazy.compactMap(\.channelID).first, count: videos.count,
                newest: videos.map(\.date).max() ?? .distantPast
            )
        }
        .sorted { $0.newest != $1.newest ? $0.newest > $1.newest : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// `1 video`, `12 videos`.
    public static func countText(_ count: Int) -> String {
        count == 1 ? "1 video" : "\(count) videos"
    }

    /// `2009-10-25` to a date at midnight UTC. Nil for any other text.
    public static func uploadDate(_ text: String?) -> Date? {
        guard let text, text.utf8.count == 10 else { return nil }
        let parts = text.split(separator: "-")
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        return calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    // MARK: Private

    private static func channelName(_ video: CargoVideoShelfVideo) -> String? {
        guard let name = video.channel?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return name
    }

    private static func row<Item>(
        _ kind: CargoVideoShelfSectionKind, _ pairs: [(item: Item, video: CargoVideoShelfVideo)]
    ) -> CargoVideoShelfSection<Item> {
        CargoVideoShelfSection(kind: kind, items: pairs.prefix(rowLimit).map(\.item), totalCount: pairs.count)
    }

    private static func ordered<Item>(
        _ pairs: [(item: Item, video: CargoVideoShelfVideo)], by sort: CargoVideoShelfSort
    ) -> [(item: Item, video: CargoVideoShelfVideo)] {
        func newer(_ lhs: CargoVideoShelfVideo, _ rhs: CargoVideoShelfVideo) -> Bool {
            if lhs.date != rhs.date { return lhs.date > rhs.date }
            if lhs.addedAt != rhs.addedAt { return lhs.addedAt > rhs.addedAt }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
        switch sort {
        case .newest:
            return pairs.sorted { newer($0.video, $1.video) }
        case .oldest:
            return pairs.sorted { newer($1.video, $0.video) }
        case .unwatched:
            return pairs.filter { !$0.video.isWatched }.sorted { newer($0.video, $1.video) }
        case .longest:
            return pairs.sorted { lhs, rhs in
                let left = lhs.video.durationSeconds ?? -1
                let right = rhs.video.durationSeconds ?? -1
                return left != right ? left > right : newer(lhs.video, rhs.video)
            }
        }
    }
}

extension CargoVideoShelfLayout {
    /// A describer for Library items. It reads the play positions and the watched log once, so a shelf of
    /// hundreds of videos costs one pass.
    public static func describer(
        playbackProgress: [CargoRemotePlaybackProgress], personalCatalog: CargoPersonalCatalog
    ) -> (CargoRemoteLibraryItem) -> CargoVideoShelfVideo {
        var progressByItem: [String: CargoRemotePlaybackProgress] = [:]
        for entry in playbackProgress where entry.season == nil && entry.episode == nil {
            if let current = progressByItem[entry.libraryItemID], current.updatedAt >= entry.updatedAt { continue }
            progressByItem[entry.libraryItemID] = entry
        }
        let watched = Set(personalCatalog.entries.compactMap { entry -> String? in
            guard entry.episode == nil, entry.isWatched == true else { return nil }
            return entry.title.youtubeID
        })
        return { item in
            let progress = progressByItem[item.id]
            let share: Double? = progress.flatMap { entry in
                guard entry.isResumable else { return nil }
                let length = entry.durationSeconds ?? item.durationSeconds.map(Double.init)
                guard let length, length > 0 else { return 0 }
                return min(max(entry.positionSeconds / length, 0), 1)
            }
            return CargoVideoShelfVideo(
                id: item.id, title: item.title, channel: item.channel, channelID: item.channelID,
                uploadDate: uploadDate(item.uploadDate), addedAt: item.addedAt,
                durationSeconds: item.durationSeconds, isWatched: item.videoID.map { watched.contains($0) } ?? false,
                progress: share, lastPlayedAt: progress?.updatedAt
            )
        }
    }
}

extension CargoRemoteSnapshot {
    /// A describer for the videos of this snapshot.
    public func videoShelfDescriber() -> (CargoRemoteLibraryItem) -> CargoVideoShelfVideo {
        CargoVideoShelfLayout.describer(playbackProgress: playbackProgress, personalCatalog: personalCatalog)
    }

    /// The sections of a video shelf from Library items.
    public func videoShelfSections(
        _ items: [CargoRemoteLibraryItem], sort: CargoVideoShelfSort = .newest, now: Date = Date()
    ) -> [CargoVideoShelfSection<CargoRemoteLibraryItem>] {
        CargoVideoShelfLayout.sections(items, sort: sort, now: now, video: videoShelfDescriber())
    }

    /// The channels of a video shelf, newest upload first.
    public func videoShelfChannels(_ items: [CargoRemoteLibraryItem]) -> [CargoVideoShelfChannel] {
        CargoVideoShelfLayout.channels(items, video: videoShelfDescriber())
    }

    /// The videos of one channel for the Library channel page.
    public func videoShelfChannelVideos(
        _ items: [CargoRemoteLibraryItem], channel: String, sort: CargoVideoShelfSort = .newest
    ) -> [CargoRemoteLibraryItem] {
        CargoVideoShelfLayout.videos(items, inChannel: channel, sort: sort, video: videoShelfDescriber())
    }
}
