import Foundation

/// The film lists Cargo follows. A list never downloads anything: it only marks, filters and shows films.
/// ("Collection" already means a TMDB franchise in Discover, so these are film lists in code and UI.)
public enum CargoFilmList: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case criterion
    case letterboxd500
    case imdbTop250

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .criterion: "Criterion Collection"
        case .letterboxd500: "Letterboxd Top 500"
        case .imdbTop250: "IMDb Top 250"
        }
    }

    /// The Home row and the Library section that list the films the Library holds and the person has not watched.
    public var unwatchedTitle: String { "Unwatched: \(title)" }

    /// The name of the list's own order in a sort menu.
    public var orderTitle: String { self == .criterion ? "Spine number" : "List rank" }

    /// "Spine 12" for Criterion, "#12" for a ranked list.
    public func rankLabel(_ rank: Int) -> String {
        self == .criterion ? "Spine \(rank)" : "#\(rank)"
    }

    /// A fetch with fewer films is a broken source, and Cargo keeps the saved list.
    public var minimumCount: Int {
        switch self {
        case .criterion: 1000
        case .letterboxd500: 480
        case .imdbTop250: 240
        }
    }
}

/// One film of a list. The wire keys are short because a snapshot carries about two thousand of these.
public struct CargoFilmListEntry: Codable, Equatable, Hashable, Sendable {
    /// The position on the list, or the Criterion spine number.
    public var rank: Int
    public var title: String
    public var year: Int?
    public var tmdbID: Int?
    public var imdbID: String?
    /// A few Criterion spines are television.
    public var isTV: Bool

    public init(rank: Int, title: String, year: Int? = nil, tmdbID: Int? = nil, imdbID: String? = nil, isTV: Bool = false) {
        self.rank = rank
        self.title = title
        self.year = year
        self.tmdbID = tmdbID
        self.imdbID = imdbID
        self.isTV = isTV
    }

    private enum CodingKeys: String, CodingKey {
        case rank = "r", title = "n", year = "y", tmdbID = "t", imdbID = "i", isTV = "v"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rank = try c.decode(Int.self, forKey: .rank)
        title = try c.decode(String.self, forKey: .title)
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        tmdbID = try c.decodeIfPresent(Int.self, forKey: .tmdbID)
        imdbID = try c.decodeIfPresent(String.self, forKey: .imdbID)
        isTV = try c.decodeIfPresent(Bool.self, forKey: .isTV) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(rank, forKey: .rank)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(year, forKey: .year)
        try c.encodeIfPresent(tmdbID, forKey: .tmdbID)
        try c.encodeIfPresent(imdbID, forKey: .imdbID)
        if isTV { try c.encode(true, forKey: .isTV) }
    }

    /// Nil for a film that has neither ID. Such a film never matches a Library title.
    public var ref: CargoTitleRef? {
        CargoTitleRef(mediaType: isTV ? .tv : .movie, tmdbID: tmdbID, imdbID: imdbID)
    }
}

/// A list as the resident holds it and the snapshot carries it. Entries are in rank order.
public struct CargoFilmListData: Codable, Equatable, Sendable, Identifiable {
    public var list: CargoFilmList
    public var entries: [CargoFilmListEntry]
    public var refreshedAt: Date

    public var id: CargoFilmList { list }

    public init(list: CargoFilmList, entries: [CargoFilmListEntry], refreshedAt: Date) {
        self.list = list
        self.entries = entries.sorted { $0.rank < $1.rank }
        self.refreshedAt = refreshedAt
    }
}

/// "42 of 250 in Library · 17 watched".
public struct CargoFilmListProgress: Equatable, Sendable {
    public var total: Int
    public var owned: Int
    public var watched: Int

    public init(total: Int, owned: Int, watched: Int) {
        self.total = total
        self.owned = owned
        self.watched = watched
    }

    public var line: String { "\(owned) of \(total) in Library · \(watched) watched" }
}

/// A list that holds a title, and where.
public struct CargoFilmListMembership: Equatable, Hashable, Identifiable, Sendable {
    public var list: CargoFilmList
    public var rank: Int

    public var id: CargoFilmList { list }
    /// "IMDb Top 250 · #12"
    public var line: String { "\(list.title) · \(list.rankLabel(rank))" }
}

/// The matching rules. Each takes the title state of a ref, so the resident and a client apply the same rule.
public enum CargoFilmListIndex {
    public static func memberships(of ref: CargoTitleRef?, in lists: [CargoFilmListData]) -> [CargoFilmListMembership] {
        guard let ref else { return [] }
        return lists.compactMap { data in
            data.entries.first { entry in
                (ref.imdbID != nil && entry.imdbID == ref.imdbID)
                    || (ref.tmdbID != nil && entry.tmdbID == ref.tmdbID && entry.isTV == (ref.mediaType == .tv))
            }.map { CargoFilmListMembership(list: data.list, rank: $0.rank) }
        }
    }

    public static func progress(
        of data: CargoFilmListData, state: (CargoTitleRef) -> CargoTitleState?
    ) -> CargoFilmListProgress {
        var owned = 0
        var watched = 0
        for entry in data.entries {
            guard let ref = entry.ref, let value = state(ref) else { continue }
            if !value.libraryItemIDs.isEmpty, !value.isTrashPending { owned += 1 }
            if value.isWatched { watched += 1 }
        }
        return CargoFilmListProgress(total: data.entries.count, owned: owned, watched: watched)
    }

    /// The Library items that hold a film of the list, with the best rank of each.
    public static func rankByLibraryItemID(
        _ data: CargoFilmListData, state: (CargoTitleRef) -> CargoTitleState?
    ) -> [String: Int] {
        var ranks: [String: Int] = [:]
        for entry in data.entries {
            guard let ref = entry.ref, let value = state(ref) else { continue }
            for id in value.libraryItemIDs where ranks[id] == nil { ranks[id] = entry.rank }
        }
        return ranks
    }

    /// The Library item IDs of the films the person has not watched, in rank order.
    public static func unwatchedLibraryItemIDs(
        _ data: CargoFilmListData, state: (CargoTitleRef) -> CargoTitleState?
    ) -> [String] {
        var seen = Set<String>()
        return data.entries.compactMap { entry in
            guard let ref = entry.ref, let value = state(ref), !value.isWatched, !value.isTrashPending,
                  let id = value.libraryItemIDs.first, seen.insert(id).inserted else { return nil }
            return id
        }
    }
}

extension CargoRemoteSnapshot {
    /// The list, once the resident has fetched it. Nil on an older resident.
    public func filmList(_ list: CargoFilmList) -> CargoFilmListData? {
        filmLists?.first { $0.list == list }
    }

    public func filmListProgress(_ list: CargoFilmList) -> CargoFilmListProgress? {
        filmList(list).map { data in CargoFilmListIndex.progress(of: data) { titleState(for: $0) } }
    }

    public func filmListMemberships(of ref: CargoTitleRef?) -> [CargoFilmListMembership] {
        CargoFilmListIndex.memberships(of: ref, in: filmLists ?? [])
    }

    /// The lists that hold the title of a title page. The title state adds the ID the page does not know.
    public func filmListMemberships(of title: CargoPersonalTitle?) -> [CargoFilmListMembership] {
        guard let title, let ref = CargoTitleRef(mediaType: title.mediaType, tmdbID: title.tmdbID, imdbID: title.imdbID)
        else { return [] }
        return filmListMemberships(of: titleState(for: ref).ref)
    }

    public func filmListRankByItemID(_ list: CargoFilmList) -> [String: Int] {
        filmList(list).map { data in CargoFilmListIndex.rankByLibraryItemID(data) { titleState(for: $0) } } ?? [:]
    }

    /// The Library films of a list that the person has not watched, in rank order.
    public func unwatchedFilms(_ list: CargoFilmList) -> [CargoRemoteLibraryItem] {
        guard let data = filmList(list) else { return [] }
        let ids = CargoFilmListIndex.unwatchedLibraryItemIDs(data) { titleState(for: $0) }
        let items = Dictionary(visibleLibrary.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { items[$0] }
    }
}

/// When the resident fetches a list again.
public enum CargoFilmListRefreshPolicy {
    public static let interval: TimeInterval = 7 * 86_400
    public static let retryInterval: TimeInterval = 6 * 3600

    public static func isDue(refreshedAt: Date?, attemptedAt: Date?, now: Date = Date()) -> Bool {
        if let refreshedAt, now.timeIntervalSince(refreshedAt) < interval { return false }
        guard let attemptedAt else { return true }
        return now.timeIntervalSince(attemptedAt) >= retryInterval
    }

    /// A fetch replaces the saved list only when it is long enough and not much shorter than the saved one.
    public static func accepts(count: Int, savedCount: Int?, list: CargoFilmList) -> Bool {
        count >= list.minimumCount && count * 10 >= (savedCount ?? 0) * 9
    }
}
