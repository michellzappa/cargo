import Foundation

/// Whether a series still makes new episodes, from TMDB's `status` on the Mac's metadata.
public enum CargoSeriesStatus: String, Codable, Sendable {
    case returning
    case ended

    /// "Ended" and "Canceled" end a series. Every other known status ("Returning Series",
    /// "In Production", "Planned", "Pilot") is returning. Nil or empty is unknown.
    public init?(tmdbStatus: String?) {
        guard let status = tmdbStatus?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !status.isEmpty else { return nil }
        self = status.contains("ended") || status.contains("cancel") ? .ended : .returning
    }

    public var label: String {
        switch self {
        case .returning: "Returning"
        case .ended: "Ended"
        }
    }
}

/// How far a person is through a series.
public struct CargoSeriesProgress: Codable, Equatable, Sendable {
    public var episodesWatched: Int
    /// The furthest watched episode.
    public var upTo: CargoPersonalEpisode?
    /// A series subscription follows the show.
    public var isFollowed: Bool
    /// Ended or returning. Nil when the Mac has no metadata for the series.
    public var status: CargoSeriesStatus?
    /// The series has ended and the person watched every episode it has.
    public var isWatchedToEnd: Bool

    public init(
        episodesWatched: Int = 0, upTo: CargoPersonalEpisode? = nil, isFollowed: Bool = false,
        status: CargoSeriesStatus? = nil, isWatchedToEnd: Bool = false
    ) {
        self.episodesWatched = episodesWatched
        self.upTo = upTo
        self.isFollowed = isFollowed
        self.status = status
        self.isWatchedToEnd = isWatchedToEnd
    }

    private enum CodingKeys: String, CodingKey {
        case episodesWatched, upTo, isFollowed, status, isWatchedToEnd
    }

    /// Fields added after the first release decode as their defaults. An unknown status decodes as nil.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        episodesWatched = try c.decodeIfPresent(Int.self, forKey: .episodesWatched) ?? 0
        upTo = try c.decodeIfPresent(CargoPersonalEpisode.self, forKey: .upTo)
        isFollowed = try c.decodeIfPresent(Bool.self, forKey: .isFollowed) ?? false
        status = (try? c.decodeIfPresent(String.self, forKey: .status)).flatMap(CargoSeriesStatus.init(rawValue:))
        isWatchedToEnd = try c.decodeIfPresent(Bool.self, forKey: .isWatchedToEnd) ?? false
    }

    /// "S3 E4", or nil when no episode has a watch.
    public var upToLabel: String? {
        upTo.map { CargoEpisodeCode.text(season: $0.season, episode: $0.episode) }
    }
}

/// Everything the app knows about one title, in one value. The resident computes it, the snapshot serves it,
/// and Mac, iPhone and Apple TV read it. No surface keeps its own copy of these rules.
public struct CargoTitleState: Codable, Equatable, Sendable {
    public var ref: CargoTitleRef
    /// Library items that hold the title. Empty when Cargo has no file.
    public var libraryItemIDs: [String]
    /// Where the title is on its way to the Library.
    public var stage: CargoTitleStage
    /// On the Watchlist, from a Cargo save or an imported IMDb row. A watched title is never on it.
    public var onWatchlist: Bool
    /// Cargo saved the title itself, so Cargo can also remove it.
    public var savedInCargo: Bool
    public var isWatched: Bool
    /// The latest watch of the movie or series.
    public var watchedAt: Date?
    /// How many watches the log holds for the title.
    public var watchCount: Int
    public var isNotInterested: Bool
    public var notInterestedAt: Date?
    /// A saved position exists for a file of this title.
    public var canResume: Bool
    /// Set for series.
    public var series: CargoSeriesProgress?
    /// A library item of the title waits in the trash queue, in any status.
    public var isTrashPending: Bool
    /// When the library item went to the macOS Trash. Nil when the title was never trashed, or when the person
    /// saved it again after that date.
    public var trashedAt: Date?
    /// The person keeps the title forever, so clean-up never moves it.
    public var isKept: Bool
    /// An imported IMDb Watchlist row holds the title, and the person did not dismiss it.
    public var isImported: Bool
    /// The person dismissed the imported IMDb Watchlist row of the title. The IMDb list still holds it.
    public var isDismissed: Bool

    public init(
        ref: CargoTitleRef, libraryItemIDs: [String] = [], stage: CargoTitleStage = .none, onWatchlist: Bool = false,
        savedInCargo: Bool = false, isWatched: Bool = false, watchedAt: Date? = nil, watchCount: Int = 0,
        isNotInterested: Bool = false, notInterestedAt: Date? = nil, canResume: Bool = false,
        series: CargoSeriesProgress? = nil, isTrashPending: Bool = false, trashedAt: Date? = nil,
        isKept: Bool = false, isImported: Bool = false, isDismissed: Bool = false
    ) {
        self.isKept = isKept
        self.isImported = isImported
        self.isDismissed = isDismissed
        self.isTrashPending = isTrashPending
        self.trashedAt = trashedAt
        self.ref = ref
        self.libraryItemIDs = libraryItemIDs
        self.stage = stage
        self.onWatchlist = onWatchlist
        self.savedInCargo = savedInCargo
        self.isWatched = isWatched
        self.watchedAt = watchedAt
        self.watchCount = watchCount
        self.isNotInterested = isNotInterested
        self.notInterestedAt = notInterestedAt
        self.canResume = canResume
        self.series = series
    }

    /// Fields added after the first release decode as their defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ref = try c.decode(CargoTitleRef.self, forKey: .ref)
        libraryItemIDs = try c.decodeIfPresent([String].self, forKey: .libraryItemIDs) ?? []
        stage = try c.decodeIfPresent(CargoTitleStage.self, forKey: .stage) ?? .none
        onWatchlist = try c.decodeIfPresent(Bool.self, forKey: .onWatchlist) ?? false
        savedInCargo = try c.decodeIfPresent(Bool.self, forKey: .savedInCargo) ?? false
        isWatched = try c.decodeIfPresent(Bool.self, forKey: .isWatched) ?? false
        watchedAt = try c.decodeIfPresent(Date.self, forKey: .watchedAt)
        watchCount = try c.decodeIfPresent(Int.self, forKey: .watchCount) ?? 0
        isNotInterested = try c.decodeIfPresent(Bool.self, forKey: .isNotInterested) ?? false
        notInterestedAt = try c.decodeIfPresent(Date.self, forKey: .notInterestedAt)
        canResume = try c.decodeIfPresent(Bool.self, forKey: .canResume) ?? false
        series = try c.decodeIfPresent(CargoSeriesProgress.self, forKey: .series)
        isTrashPending = try c.decodeIfPresent(Bool.self, forKey: .isTrashPending) ?? false
        trashedAt = try c.decodeIfPresent(Date.self, forKey: .trashedAt)
        isKept = try c.decodeIfPresent(Bool.self, forKey: .isKept) ?? false
        isImported = try c.decodeIfPresent(Bool.self, forKey: .isImported) ?? false
        isDismissed = try c.decodeIfPresent(Bool.self, forKey: .isDismissed) ?? false
    }

    /// The Watchlist hides the title: its library item waits for the trash, it went to the trash, the
    /// person marked it Not Interested, or the person dismissed its imported IMDb row and Cargo has no save
    /// of it. Not Interested excludes the Watchlist, also for a row the imported IMDb list holds.
    public var isHiddenFromWatchlist: Bool {
        isTrashPending || trashedAt != nil || isNotInterested || (isDismissed && !savedInCargo)
    }

    public var isInLibrary: Bool { !libraryItemIDs.isEmpty }

    /// True when a person has any record on the title. The snapshot serves only these states.
    public var isNoteworthy: Bool {
        isInLibrary || stage != .none || onWatchlist || isWatched || isNotInterested
            || (series?.episodesWatched ?? 0) > 0 || series?.isFollowed == true || isTrashPending || trashedAt != nil
            || isDismissed
    }
}

/// Finds the refs of a list that match a title, by ID instead of by a scan.
struct CargoTitleRefLookup: Sendable {
    private struct Key: Hashable, Sendable {
        let mediaType: CargoIMDbLiteMediaType
        let id: String
    }

    private var refs: [CargoTitleRef] = []
    private var positions: [Key: [Int]] = [:]

    init(_ refs: [CargoTitleRef] = []) {
        for ref in refs { append(ref) }
    }

    private static func keys(_ ref: CargoTitleRef) -> [Key] {
        [ref.tmdbID.map { Key(mediaType: ref.mediaType, id: String($0)) },
         ref.imdbID.map { Key(mediaType: ref.mediaType, id: $0) }].compactMap { $0 }
    }

    mutating func append(_ ref: CargoTitleRef) {
        refs.append(ref)
        for key in Self.keys(ref) { positions[key, default: []].append(refs.count - 1) }
    }

    /// Gives the ref at a position the IDs that `other` adds.
    mutating func merge(_ other: CargoTitleRef, at position: Int) {
        let old = Self.keys(refs[position])
        refs[position] = refs[position].merging(other)
        for key in Self.keys(refs[position]) where !old.contains(key) { positions[key, default: []].append(position) }
    }

    subscript(position: Int) -> CargoTitleRef { refs[position] }

    /// The positions of every ref that matches, in list order.
    func positions(matching ref: CargoTitleRef) -> [Int] {
        let found = Self.keys(ref).compactMap { positions[$0] }
        guard let first = found.first else { return [] }
        let all = found.count == 1 ? first : Array(Set(first).union(found[1]))
        return all.filter { refs[$0].matches(ref) }.sorted()
    }

    func contains(_ ref: CargoTitleRef) -> Bool {
        Self.keys(ref).contains { key in positions[key]?.contains { refs[$0].matches(ref) } == true }
    }
}

/// The inputs of title state, without the live transfer state. The resident builds one from its own state
/// to filter lists. A snapshot builds one to serve states. The init resolves every source to a ref once,
/// so a lookup compares small values only.
public struct CargoTitleStateIndex: Sendable {
    private let personalCatalog: CargoPersonalCatalog
    private let entries: [(ref: CargoTitleRef, entry: CargoPersonalMediaEntry)]
    private let events: [(ref: CargoTitleRef, date: Date)]
    private let entryLookup: CargoTitleRefLookup
    private let eventLookup: CargoTitleRefLookup
    private let savedRows: [(ref: CargoTitleRef, item: CargoIMDbLiteBookmark)]
    private let savedLookup: CargoTitleRefLookup
    private let importedRows: [(ref: CargoTitleRef, item: CargoRemoteWatchlistItem)]
    private let importedLookup: CargoTitleRefLookup
    private let libraryLookup: CargoTitleRefLookup
    private let seriesLookup: CargoTitleRefLookup
    private let library: [(ref: CargoTitleRef, id: String)]
    private let followed: CargoTitleRefLookup
    private let progress: [CargoRemotePlaybackProgress]
    private let identities: CargoTitleRefLookup
    private let libraryItems: [CargoRemoteLibraryItem]
    private let importedItems: [CargoRemoteWatchlistItem]
    private let savedItems: [CargoIMDbLiteBookmark]
    private let subscriptionItems: [CargoRemoteSubscription]
    private let syncJobs: [CargoRemoteSyncJob]
    private let transfers: [CargoRemoteTransfer]
    private let pendingTrash: [CargoLibraryTrashRequest]
    private let stageLookup: CargoTitleStageLookup
    /// TMDB status and episode counts of series, from Library and imported Watchlist metadata.
    private let seriesMetadata: [(ref: CargoTitleRef, metadata: CargoRemoteTitleMetadata)]

    public init(
        personalCatalog: CargoPersonalCatalog, saved: [CargoIMDbLiteBookmark] = [],
        importedWatchlist: [CargoRemoteWatchlistItem] = [], library: [CargoRemoteLibraryItem] = [],
        subscriptions: [CargoRemoteSubscription] = [], playbackProgress: [CargoRemotePlaybackProgress] = [],
        syncJobs: [CargoRemoteSyncJob] = [], transfers: [CargoRemoteTransfer] = [],
        pendingLibraryTrash: [CargoLibraryTrashRequest] = [], seriesMetadata: [CargoRemoteTitleMetadata] = [],
        externalJobs: [CargoRemoteExternalJob] = []
    ) {
        pendingTrash = pendingLibraryTrash
        // The metadata the caller passes, then the metadata the lists carry.
        let carried = library.compactMap(\.metadata) + importedWatchlist.compactMap(\.metadata)
        self.seriesMetadata = (seriesMetadata + carried).compactMap { metadata -> (ref: CargoTitleRef, metadata: CargoRemoteTitleMetadata)? in
            guard metadata.mediaType == "tv",
                  let ref = CargoTitleRef(mediaType: .tv, tmdbID: metadata.tmdbID, imdbID: metadata.imdbID) else { return nil }
            return (ref, metadata)
        }
        libraryItems = library
        importedItems = importedWatchlist
        savedItems = saved
        subscriptionItems = subscriptions
        self.syncJobs = syncJobs
        self.transfers = transfers
        stageLookup = CargoTitleStageLookup(
            library: library, syncJobs: syncJobs, transfers: transfers, watchlist: importedWatchlist,
            externalJobs: externalJobs
        )
        self.personalCatalog = personalCatalog
        entries = personalCatalog.entries.compactMap { entry in entry.ref.map { ($0, entry) } }
        events = personalCatalog.viewingHistory.compactMap { event in
            event.episode == nil ? event.ref.map { ($0, event.watchedAt) } : nil
        }
        entryLookup = CargoTitleRefLookup(entries.map(\.ref.title))
        eventLookup = CargoTitleRefLookup(events.map(\.ref))
        savedRows = saved.compactMap { bookmark in bookmark.ref.map { ($0, bookmark) } }
        savedLookup = CargoTitleRefLookup(savedRows.map(\.ref))
        importedRows = importedWatchlist.compactMap { item in item.ref.map { ($0, item) } }
        importedLookup = CargoTitleRefLookup(importedRows.map(\.ref))
        self.library = library.compactMap { item in item.ref.map { ($0, item.id) } }
        libraryLookup = CargoTitleRefLookup(self.library.map(\.ref))
        seriesLookup = CargoTitleRefLookup(self.seriesMetadata.map(\.ref))
        let followedRefs = subscriptions.compactMap(\.ref)
        followed = CargoTitleRefLookup(followedRefs)
        progress = playbackProgress
        // Refs with both IDs let a ref with one ID find records that hold the other.
        let known = entries.map(\.ref) + savedRows.map(\.ref) + importedRows.map(\.ref)
            + self.library.map(\.ref) + followedRefs
        identities = CargoTitleRefLookup(known.filter { $0.tmdbID != nil && $0.imdbID != nil }.map(\.title))
    }

    /// The ref with every ID the index knows for the title.
    private func canonical(_ ref: CargoTitleRef) -> CargoTitleRef {
        guard ref.tmdbID == nil || ref.imdbID == nil,
              let position = identities.positions(matching: ref).first else { return ref }
        return ref.merging(identities[position])
    }

    /// The state of a movie or series. An episode ref answers for its series.
    public func state(for ref: CargoTitleRef, stage: CargoTitleStage = .none) -> CargoTitleState {
        let title = canonical(ref.title)
        let related = entryLookup.positions(matching: title).map { entries[$0] }
        let own = related.first { $0.ref.season == nil }?.entry
        let watched = own?.isWatched == true
        let dates = eventLookup.positions(matching: title).map { events[$0].date }
        let savedItems = savedLookup.positions(matching: title).map { savedRows[$0].item }
        let savedInCargo = !savedItems.isEmpty
        // The imported IMDb list is an intake source. A dismissed row stays hidden until IMDb adds the title again.
        let dismissedAt = related.compactMap { $0.ref.season == nil ? $0.entry.dismissedAt : nil }.max()
        let importedItems = importedLookup.positions(matching: title).map { importedRows[$0].item }
        let isImported = importedItems.contains {
            !CargoPersonalCatalog.isDismissed(addedAt: $0.addedAt, dismissedAt: dismissedAt)
        }
        let isDismissed = !importedItems.isEmpty && !isImported
        let itemIDs = libraryLookup.positions(matching: title).map { library[$0].id }
        let resumable = progress.contains { itemIDs.contains($0.libraryItemID) && $0.isResumable }
        var series: CargoSeriesProgress?
        if title.mediaType == .tv {
            let watchedEpisodes = related.compactMap { item -> CargoPersonalEpisode? in
                item.entry.isWatched == true ? item.entry.episode : nil
            }
            let furthest = watchedEpisodes.max { ($0.season, $0.episode) < ($1.season, $1.episode) }
            let candidates = seriesLookup.positions(matching: title).map { seriesMetadata[$0].metadata }
            let metadata = candidates.first { $0.showStatus != nil } ?? candidates.first
            let status = CargoSeriesStatus(tmdbStatus: metadata?.showStatus)
            series = CargoSeriesProgress(
                episodesWatched: watchedEpisodes.count, upTo: furthest, isFollowed: followed.contains(title),
                status: status,
                isWatchedToEnd: status == .ended && (watched || Self.coversEveryEpisode(
                    watched: Set(watchedEpisodes.map { CargoEpisodeKey(season: $0.season, episode: $0.episode) }),
                    episodeCounts: metadata?.episodeCounts ?? [:]
                ))
            )
        }
        let notInterested = own?.isNotInterested == true && !watched
        let pending = pendingTrash.contains { itemIDs.contains($0.libraryItemID) }
        // A save or an IMDb add after the trash date brings the title back.
        let trashedAt = related.compactMap { $0.ref.season == nil ? $0.entry.trashedAt : nil }.max().flatMap { date -> Date? in
            let savedAgain = savedItems.contains { $0.savedAt > date }
            let addedAgain = importedItems.contains { ($0.addedAt ?? .distantPast) > date }
            return savedAgain || addedAgain ? nil : date
        }
        return CargoTitleState(
            ref: title,
            libraryItemIDs: itemIDs,
            stage: stage,
            onWatchlist: !watched && !notInterested && trashedAt == nil && (savedInCargo || isImported),
            savedInCargo: savedInCargo,
            isWatched: watched,
            watchedAt: watched ? (dates.max() ?? own?.updatedAt) : nil,
            watchCount: dates.count,
            isNotInterested: notInterested,
            notInterestedAt: notInterested ? own?.notInterestedAt : nil,
            canResume: resumable,
            series: series,
            isTrashPending: pending,
            trashedAt: trashedAt,
            isKept: title.keys.contains { personalCatalog.keepForever.contains($0) },
            isImported: isImported,
            isDismissed: isDismissed
        )
    }
}

extension CargoTitleStateIndex {
    /// True when `watched` holds every episode TMDB lists, specials left out. False when TMDB lists none.
    static func coversEveryEpisode(watched: Set<CargoEpisodeKey>, episodeCounts: [Int: Int]) -> Bool {
        let seasons = episodeCounts.filter { $0.key > 0 && $0.value > 0 }
        guard !seasons.isEmpty else { return false }
        return seasons.allSatisfy { season, count in
            (1...count).allSatisfy { watched.contains(CargoEpisodeKey(season: season, episode: $0)) }
        }
    }

    /// Every title the resident knows by name: Library, Cargo saves, imported Watchlist, personal catalog
    /// and followed series. Refs of one title merge, so each title appears once with all its IDs.
    public var knownTitles: [CargoKnownTitle] {
        var result: [CargoKnownTitle] = []
        var lookup = CargoTitleRefLookup()
        func add(_ ref: CargoTitleRef?, _ name: String, _ year: Int?) {
            guard let ref else { return }
            if let index = lookup.positions(matching: ref).first {
                lookup.merge(ref, at: index)
                result[index].ref = lookup[index]
            } else {
                lookup.append(ref)
                result.append(CargoKnownTitle(ref: ref, name: name, year: year))
            }
        }
        for item in libraryItems { add(item.ref, item.title, item.year) }
        for bookmark in savedItems { add(bookmark.ref, bookmark.title.title, bookmark.title.year) }
        for item in importedItems { add(item.ref, item.title, item.year) }
        for entry in personalCatalog.entries where entry.episode == nil { add(entry.ref, entry.title.title, entry.title.year) }
        for subscription in subscriptionItems {
            if case .series(_, _, let name, let year) = subscription.kind { add(subscription.ref, name, year) }
        }
        return result
    }

    /// The state of one title with its transfer stage.
    public func fullState(for ref: CargoTitleRef, known: [CargoKnownTitle]? = nil) -> CargoTitleState {
        let title = ref.title
        let names = known ?? knownTitles
        return state(for: title, stage: stage(of: names.first { $0.ref.matches(title) }, ref: title))
    }

    /// Every title with a record, by each key it goes by.
    public func allStates() -> [String: CargoTitleState] {
        let names = knownTitles
        var result: [String: CargoTitleState] = [:]
        for known in names {
            let state = state(for: known.ref, stage: stage(of: known, ref: known.ref))
            guard state.isNoteworthy else { continue }
            for key in known.ref.keys { result[key] = state }
        }
        return result
    }

    private func stage(of known: CargoKnownTitle?, ref: CargoTitleRef) -> CargoTitleStage {
        guard let known else { return .none }
        return stageLookup.stage(
            title: known.name, year: known.year, imdbID: known.ref.imdbID ?? ref.imdbID, mediaType: ref.mediaType,
            tmdbID: known.ref.tmdbID ?? ref.tmdbID
        )
    }
}

extension CargoRemoteSnapshot {
    public var titleStateIndex: CargoTitleStateIndex {
        CargoTitleStateIndex(
            personalCatalog: personalCatalog, saved: imdbLiteBookmarks, importedWatchlist: watchlist,
            library: library, subscriptions: subscriptions, playbackProgress: playbackProgress,
            syncJobs: syncJobs, transfers: transfers, pendingLibraryTrash: pendingLibraryTrash,
            externalJobs: externalJobs ?? []
        )
    }

    /// The state of one title computed here, without the transfer stage. The resident serves the full value in
    /// `titleStates`. An older resident serves none, so the client runs the same rules on the snapshot.
    public func computedTitleState(for ref: CargoTitleRef) -> CargoTitleState {
        titleStateIndex.state(for: ref.title)
    }
}
