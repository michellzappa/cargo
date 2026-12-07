import CargoRemoteKit
import Foundation
import Observation

/// A year range preset for the Discover filter menu.
enum CargoDiscoverYearPreset: CaseIterable, Hashable, Sendable {
    case any, thisYear, lastFiveYears, twentyTens, twoThousands, nineties, older

    var title: String {
        switch self {
        case .any: "Any year"
        case .thisYear: "This year"
        case .lastFiveYears: "Last 5 years"
        case .twentyTens: "2010s"
        case .twoThousands: "2000s"
        case .nineties: "1990s"
        case .older: "Older"
        }
    }

    func range(currentYear: Int) -> (from: Int?, to: Int?) {
        switch self {
        case .any: (nil, nil)
        case .thisYear: (currentYear, currentYear)
        case .lastFiveYears: (currentYear - 4, currentYear)
        case .twentyTens: (2010, 2019)
        case .twoThousands: (2000, 2009)
        case .nineties: (1990, 1999)
        case .older: (nil, 1989)
        }
    }

    static func matching(_ filters: CargoDiscoverFilters, currentYear: Int) -> CargoDiscoverYearPreset? {
        allCases.first {
            let range = $0.range(currentYear: currentYear)
            return range.from == filters.yearFrom && range.to == filters.yearTo
        }
    }
}

/// One removable item in the active source and filter row.
struct CargoDiscoverChip: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case source, genre, year, rating, hideInLibrary, hideOnWatchlist, showWatched
    }

    let kind: Kind
    let label: String

    var id: Kind { kind }
}

struct CargoDiscoverSourceItem: Identifiable, Hashable, Sendable {
    let source: CargoDiscoverQuerySource
    let title: String
    let isSelected: Bool

    var id: CargoDiscoverQuerySource { source }
}

struct CargoDiscoverSourceGroup: Identifiable, Hashable, Sendable {
    let title: String
    let items: [CargoDiscoverSourceItem]

    var id: String { title }
}

/// The presentation model behind Discover on every platform. It owns the kind, the source,
/// the filters and the search text, and it builds the `CargoDiscoverQuery` for each page.
/// Mac (AppKit) and iPhone (SwiftUI) read it and call its methods. They do not duplicate this logic.
@MainActor
@Observable
final class CargoDiscoverBrowser {
    private(set) var kind: CargoDiscoverKind
    private(set) var source: CargoDiscoverQuerySource
    private(set) var filters: CargoDiscoverFilters
    private(set) var genreName: String?
    var searchText: String
    /// Bring watched titles back into Discover. Not Interested titles stay hidden. Kept across launches.
    private(set) var showWatched: Bool

    /// Streaming services per kind. The page loads them from the resident.
    private(set) var streamers: [CargoDiscoverKind: [CargoDiscoverStreamer]] = [:]
    private(set) var genres: [CargoIMDbLiteGenre] = []
    /// The resident's extensions. Nil until the page passes them, so a remembered extension catalog stays
    /// until the list is known. Empty: no extension, so the source menu has no extension catalogs.
    private(set) var extensions: [CargoRemoteExtensionSummary]?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let currentYear: Int

    static let ratingChoices: [Double?] = [nil, 6, 7, 8]
    static let defaultsKeyPrefix = "cargo.discover.lastSource."
    static let showWatchedKey = "cargo.discover.showWatched"

    init(
        kind: CargoDiscoverKind = .movie,
        defaults: UserDefaults = .standard,
        currentYear: Int = Calendar.current.component(.year, from: Date())
    ) {
        self.kind = kind
        self.defaults = defaults
        self.currentYear = currentYear
        self.source = Self.remembered(for: kind, in: defaults) ?? .trending
        self.filters = CargoDiscoverFilters()
        self.searchText = ""
        self.showWatched = defaults.bool(forKey: Self.showWatchedKey)
    }

    // MARK: Query

    func query(page: Int = 1) -> CargoDiscoverQuery {
        CargoDiscoverQuery(
            kind: kind, source: source, filters: filters, searchText: searchText, page: page, showWatched: showWatched
        )
    }

    // MARK: Kind and source

    func setKind(_ newKind: CargoDiscoverKind) {
        guard newKind != kind else { return }
        remember(source, for: kind)
        kind = newKind
        // A person, company or genre stays when the kind changes.
        if !source.isBrowse {
            source = Self.remembered(for: newKind, in: defaults).flatMap { fits($0) ? $0 : nil }
                ?? (fits(source) ? source : .trending)
        }
        dropGenreFilterIfUnavailable()
    }

    func select(_ newSource: CargoDiscoverQuerySource) {
        source = fits(newSource) ? newSource : .trending
        remember(source, for: kind)
    }

    /// Whether the current kind and streamer list support this source.
    func fits(_ candidate: CargoDiscoverQuerySource) -> Bool {
        guard candidate.isOffered(for: kind) else { return false }
        switch candidate {
        case .streamer(let id, _):
            return streamers[kind].map { $0.isEmpty || $0.contains { $0.providerID == id } } ?? true
        case .extensionCatalog(let extensionID, let catalogID, _):
            guard let extensions else { return true }
            return CargoRemoteSnapshot.extensionCatalogSources(extensions, kind: kind).contains {
                guard case .extensionCatalog(let otherExtension, let otherCatalog, _) = $0 else { return false }
                return otherExtension == extensionID && otherCatalog == catalogID
            }
        default: return true
        }
    }

    func setStreamers(_ list: [CargoDiscoverStreamer], for kind: CargoDiscoverKind) {
        streamers[kind] = list
        if kind == self.kind, !fits(source) { source = .trending }
    }

    /// Passes the resident's extensions (`snapshot.extensions`). A catalog that left falls back to Trending.
    func setExtensions(_ list: [CargoRemoteExtensionSummary]) {
        guard list != extensions else { return }
        extensions = list
        if !fits(source) { source = .trending }
    }

    func setGenres(_ list: [CargoIMDbLiteGenre]) {
        genres = list
        if let id = filters.genreID, genreName == nil { genreName = list.first { $0.id == id }?.name }
        dropGenreFilterIfUnavailable()
    }

    /// The genres that exist for the current kind.
    var kindGenres: [CargoIMDbLiteGenre] {
        genres.filter { $0.mediaTypes.isEmpty || $0.mediaTypes.contains(kind.mediaType) }
    }

    // MARK: Filters

    func setGenre(id: Int?, name: String?) {
        filters.genreID = id
        genreName = id == nil ? nil : name
    }

    var yearPreset: CargoDiscoverYearPreset? {
        CargoDiscoverYearPreset.matching(filters, currentYear: currentYear)
    }

    func setYear(_ preset: CargoDiscoverYearPreset) {
        let range = preset.range(currentYear: currentYear)
        filters.yearFrom = range.from
        filters.yearTo = range.to
    }

    func setMinRating(_ rating: Double?) { filters.minRating = rating }
    func setHideInLibrary(_ value: Bool) { filters.hideInLibrary = value }
    func setHideOnWatchlist(_ value: Bool) { filters.hideOnWatchlist = value }

    func setShowWatched(_ value: Bool) {
        showWatched = value
        defaults.set(value, forKey: Self.showWatchedKey)
    }

    /// Resets to Trending with no filters. The search text stays.
    func clear() {
        source = .trending
        filters = CargoDiscoverFilters()
        genreName = nil
        remember(source, for: kind)
    }

    var hasActiveState: Bool { source != .trending || !filters.isEmpty }

    // MARK: Chips

    var chips: [CargoDiscoverChip] {
        var chips: [CargoDiscoverChip] = []
        if source != .trending { chips.append(.init(kind: .source, label: Self.sourceTitle(source))) }
        if filters.genreID != nil { chips.append(.init(kind: .genre, label: genreName ?? "Genre")) }
        if filters.yearFrom != nil || filters.yearTo != nil {
            chips.append(.init(kind: .year, label: yearPreset?.title ?? yearLabel))
        }
        if let rating = filters.minRating { chips.append(.init(kind: .rating, label: "Rating \(Int(rating))+")) }
        if filters.hideInLibrary { chips.append(.init(kind: .hideInLibrary, label: "Hide in Library")) }
        if filters.hideOnWatchlist { chips.append(.init(kind: .hideOnWatchlist, label: "Hide on Watchlist")) }
        if showWatched { chips.append(.init(kind: .showWatched, label: "Showing Watched")) }
        return chips
    }

    func remove(_ chip: CargoDiscoverChip) {
        switch chip.kind {
        case .source: select(.trending)
        case .genre: setGenre(id: nil, name: nil)
        case .year: setYear(.any)
        case .rating: setMinRating(nil)
        case .hideInLibrary: setHideInLibrary(false)
        case .hideOnWatchlist: setHideOnWatchlist(false)
        case .showWatched: setShowWatched(false)
        }
    }

    private var yearLabel: String {
        switch (filters.yearFrom, filters.yearTo) {
        case (let from?, let to?): "\(from) to \(to)"
        case (let from?, nil): "From \(from)"
        case (nil, let to?): "Until \(to)"
        case (nil, nil): ""
        }
    }

    // MARK: Source menu

    var sourceGroups: [CargoDiscoverSourceGroup] {
        func item(_ source: CargoDiscoverQuerySource) -> CargoDiscoverSourceItem {
            .init(source: source, title: Self.sourceTitle(source), isSelected: source == self.source)
        }
        let feeds: [CargoDiscoverQuerySource] = [.trending, .new, .topRated, .premieres, .onTheAir, .returning]
        var groups = [CargoDiscoverSourceGroup(title: "Feeds", items: feeds.filter(fits).map(item))]
        if kind == .movie {
            groups.append(.init(title: "Charts", items: CargoDiscoverChart.allCases.map { item(.chart($0)) }))
        }
        let streamerItems = (streamers[kind] ?? []).map { item(.streamer(providerID: $0.providerID, name: $0.name)) }
        if !streamerItems.isEmpty { groups.append(.init(title: "Streamers", items: streamerItems)) }
        // One group per extension, named after it. With no extension there is no group.
        for summary in extensions ?? [] {
            let items = CargoRemoteSnapshot.extensionCatalogSources([summary], kind: kind).map(item)
            if !items.isEmpty { groups.append(.init(title: summary.name, items: items)) }
        }
        if source.isBrowse { groups.append(.init(title: "Browse", items: [item(source)])) }
        return groups
    }

    static func sourceTitle(_ source: CargoDiscoverQuerySource) -> String {
        switch source {
        case .trending: "Trending"
        case .new: "New"
        case .topRated: "Top rated"
        case .premieres: "Premieres"
        case .onTheAir: "On the air"
        case .returning: "Returning from your library"
        case .chart(let chart): chart.title
        case .streamer(_, let name): name
        case .genre(_, let name): name
        case .company(let company): company.name
        case .person(_, let name): name
        case .network(_, let name): name
        case .extensionCatalog(_, _, let name): name.isEmpty ? "Extension" : name
        }
    }

    // MARK: Text

    var heading: String {
        let text = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { return "Results for \"\(text)\"" }
        switch source {
        case .trending: return "Trending \(kind.title)"
        case .new: return "New \(kind.title)"
        case .topRated: return "Top rated \(kind.title)"
        case .premieres: return "Premieres"
        case .onTheAir: return "\(kind.title) on the air"
        case .returning: return "Returning from your library"
        case .chart(let chart): return chart.title
        case .streamer(_, let name): return "\(kind.title) on \(name)"
        case .genre(_, let name): return "\(name) \(kind.title)"
        case .company(let company): return company.name
        case .person(_, let name): return "\(kind.title) with \(name)"
        case .network(_, let name): return "\(kind.title) on \(name)"
        case .extensionCatalog(_, _, let name): return name.isEmpty ? "Extension" : name
        }
    }

    var emptyDetail: String {
        let text = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { return "No results for \"\(text)\"." }
        return filters.isEmpty ? heading : "\(heading). Try removing a filter."
    }

    nonisolated static func cacheLabel(fetchedAt: Date) -> String {
        "Cached results from \(fetchedAt.formatted(date: .abbreviated, time: .shortened))"
    }

    // MARK: Memory

    private func dropGenreFilterIfUnavailable() {
        guard let id = filters.genreID, !genres.isEmpty, !kindGenres.contains(where: { $0.id == id }) else { return }
        setGenre(id: nil, name: nil)
    }

    private func remember(_ source: CargoDiscoverQuerySource, for kind: CargoDiscoverKind) {
        guard !source.isBrowse else { return }
        guard let data = try? JSONEncoder().encode(source) else { return }
        defaults.set(data, forKey: Self.defaultsKeyPrefix + kind.rawValue)
    }

    private static func remembered(for kind: CargoDiscoverKind, in defaults: UserDefaults) -> CargoDiscoverQuerySource? {
        guard let data = defaults.data(forKey: defaultsKeyPrefix + kind.rawValue) else { return nil }
        guard let source = try? JSONDecoder().decode(CargoDiscoverQuerySource.self, from: data),
              source.isOffered(for: kind) else { return nil }
        return source
    }
}

extension CargoDiscoverQuerySource {
    /// Genre, company and person sources open from a title or a person. They show as the active source.
    var isBrowse: Bool {
        switch self {
        case .genre, .company, .person: true
        default: false
        }
    }
}
