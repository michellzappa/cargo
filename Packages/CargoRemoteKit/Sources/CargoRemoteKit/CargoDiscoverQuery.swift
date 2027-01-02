import Foundation

/// Discover shows Movies or TV. It never shows both at once.
public enum CargoDiscoverKind: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case movie
    case tv

    public var id: Self { self }

    public var title: String {
        switch self {
        case .movie: "Movies"
        case .tv: "TV"
        }
    }

    public var mediaType: CargoIMDbLiteMediaType {
        switch self {
        case .movie: .movie
        case .tv: .tv
        }
    }
}

/// How Discover sorts TMDB results.
public enum CargoDiscoverSort: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case popularity
    case rating
    case newest
    case oldest

    public var id: Self { self }

    public var title: String {
        switch self {
        case .popularity: "Popular"
        case .rating: "Highest rated"
        case .newest: "Newest"
        case .oldest: "Oldest"
        }
    }
}

/// The Chill movie charts. The raw value is the stable wire name.
public enum CargoDiscoverChart: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case imdbMovieMeter
    case imdbTop250
    case rottenTomatoes
    case trakt
    case yts

    public var id: Self { self }

    public var title: String {
        switch self {
        case .imdbMovieMeter: "IMDb MovieMeter"
        case .imdbTop250: "IMDb Top 250"
        case .rottenTomatoes: "Rotten Tomatoes"
        case .trakt: "Trakt"
        case .yts: "YTS"
        }
    }

    /// Accepts the wire name or a short form such as `top250` or `rt`.
    public init?(name: String) {
        let key = name.lowercased().filter { $0.isLetter || $0.isNumber }
        switch key {
        case "imdbmoviemeter", "moviemeter", "meter": self = .imdbMovieMeter
        case "imdbtop250", "top250", "imdb": self = .imdbTop250
        case "rottentomatoes", "rt", "tomatoes": self = .rottenTomatoes
        case "trakt": self = .trakt
        case "yts": self = .yts
        default: return nil
        }
    }
}

public enum CargoDiscoverQuerySource: Codable, Hashable, Sendable {
    case trending
    /// Movies: released in the last 90 days. TV: first aired in the last 90 days.
    case new
    case topRated
    /// Streaming on any of the user's selected services (`My Services`).
    case myServices
    /// Free to watch in the resident's region.
    case free
    /// Personal recommendations built on the resident from watch history.
    case forYou
    /// TV only. Series that first aired in the last 45 days, most popular first.
    case premieres
    /// TV only. Series TMDB lists as on the air now.
    case onTheAir
    /// TV only. Series in the Library that TMDB lists as returning, with a season the Library does not hold.
    case returning
    /// Movies only.
    case chart(CargoDiscoverChart)
    /// Movies only. A TMDB movie collection or franchise.
    case collection(id: Int, name: String)
    /// Movies only. A whole film list, including the films the Library does not hold.
    case filmList(CargoFilmList)
    case streamer(providerID: Int, name: String)
    case genre(id: Int, name: String)
    case company(CargoIMDbLiteCompany)
    case person(id: Int, name: String)
    /// TV only. A TV network by its TMDB network ID. `CargoTVNetworks` lists the networks Cargo offers.
    case network(id: Int, name: String)
    /// A Discover feed of a cargo.ext.v1 extension (ADR 0004). The catalog in the extension's manifest
    /// names the kinds it offers. `CargoRemoteSnapshot.extensionCatalogSources(for:)` lists them.
    case extensionCatalog(extensionID: String, catalogID: String, name: String)

    public var isFilmList: Bool {
        if case .filmList = self { true } else { false }
    }

    /// Which kinds offer this source in the Discover interface. The API still accepts older queries.
    public func isOffered(for kind: CargoDiscoverKind) -> Bool {
        switch self {
        case .new, .premieres, .onTheAir, .returning: kind == .tv
        case .chart, .collection, .filmList: kind == .movie
        case .network: kind == .tv
        default: true
        }
    }

    private enum CodingKeys: String, CodingKey {
        case type, chart, id, name, company, extensionID, catalogID, list
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "trending": self = .trending
        case "new": self = .new
        case "topRated": self = .topRated
        case "myServices": self = .myServices
        case "free": self = .free
        case "forYou": self = .forYou
        case "premieres": self = .premieres
        case "onTheAir": self = .onTheAir
        case "returning": self = .returning
        case "chart": self = .chart(try c.decode(CargoDiscoverChart.self, forKey: .chart))
        case "collection":
            self = .collection(id: try c.decode(Int.self, forKey: .id), name: try c.decodeIfPresent(String.self, forKey: .name) ?? "")
        case "filmList": self = .filmList(try c.decode(CargoFilmList.self, forKey: .list))
        case "streamer":
            self = .streamer(providerID: try c.decode(Int.self, forKey: .id), name: try c.decodeIfPresent(String.self, forKey: .name) ?? "")
        case "genre":
            self = .genre(id: try c.decode(Int.self, forKey: .id), name: try c.decodeIfPresent(String.self, forKey: .name) ?? "")
        case "company": self = .company(try c.decode(CargoIMDbLiteCompany.self, forKey: .company))
        case "person":
            self = .person(id: try c.decode(Int.self, forKey: .id), name: try c.decodeIfPresent(String.self, forKey: .name) ?? "")
        case "network":
            self = .network(id: try c.decode(Int.self, forKey: .id), name: try c.decodeIfPresent(String.self, forKey: .name) ?? "")
        case "extensionCatalog":
            self = .extensionCatalog(
                extensionID: try c.decode(String.self, forKey: .extensionID),
                catalogID: try c.decode(String.self, forKey: .catalogID),
                name: try c.decodeIfPresent(String.self, forKey: .name) ?? ""
            )
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Unknown Discover source \(type).")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .trending: try c.encode("trending", forKey: .type)
        case .new: try c.encode("new", forKey: .type)
        case .topRated: try c.encode("topRated", forKey: .type)
        case .myServices: try c.encode("myServices", forKey: .type)
        case .free: try c.encode("free", forKey: .type)
        case .forYou: try c.encode("forYou", forKey: .type)
        case .premieres: try c.encode("premieres", forKey: .type)
        case .onTheAir: try c.encode("onTheAir", forKey: .type)
        case .returning: try c.encode("returning", forKey: .type)
        case .chart(let chart):
            try c.encode("chart", forKey: .type)
            try c.encode(chart, forKey: .chart)
        case .collection(let id, let name):
            try c.encode("collection", forKey: .type)
            try c.encode(id, forKey: .id)
            try c.encode(name, forKey: .name)
        case .filmList(let list):
            try c.encode("filmList", forKey: .type)
            try c.encode(list, forKey: .list)
        case .streamer(let id, let name):
            try c.encode("streamer", forKey: .type)
            try c.encode(id, forKey: .id)
            try c.encode(name, forKey: .name)
        case .genre(let id, let name):
            try c.encode("genre", forKey: .type)
            try c.encode(id, forKey: .id)
            try c.encode(name, forKey: .name)
        case .company(let company):
            try c.encode("company", forKey: .type)
            try c.encode(company, forKey: .company)
        case .person(let id, let name):
            try c.encode("person", forKey: .type)
            try c.encode(id, forKey: .id)
            try c.encode(name, forKey: .name)
        case .network(let id, let name):
            try c.encode("network", forKey: .type)
            try c.encode(id, forKey: .id)
            try c.encode(name, forKey: .name)
        case .extensionCatalog(let extensionID, let catalogID, let name):
            try c.encode("extensionCatalog", forKey: .type)
            try c.encode(extensionID, forKey: .extensionID)
            try c.encode(catalogID, forKey: .catalogID)
            try c.encode(name, forKey: .name)
        }
    }
}

public struct CargoDiscoverFilters: Codable, Hashable, Sendable {
    public var genreID: Int?
    public var yearFrom: Int?
    public var yearTo: Int?
    public var minRating: Double?
    public var hideInLibrary: Bool
    public var hideOnWatchlist: Bool
    public var keywordID: Int?
    public var originCountry: String?
    public var originalLanguage: String?
    public var minRuntime: Int?
    public var maxRuntime: Int?
    public var freeOnly: Bool
    public var sortBy: CargoDiscoverSort?
    /// Film lists only. A film list shows every film, so hiding watched ones is a filter of its own.
    public var hideWatched: Bool

    public init(
        genreID: Int? = nil, yearFrom: Int? = nil, yearTo: Int? = nil, minRating: Double? = nil,
        hideInLibrary: Bool = false, hideOnWatchlist: Bool = false,
        keywordID: Int? = nil, originCountry: String? = nil, originalLanguage: String? = nil,
        minRuntime: Int? = nil, maxRuntime: Int? = nil, freeOnly: Bool = false, sortBy: CargoDiscoverSort? = nil,
        hideWatched: Bool = false
    ) {
        self.hideWatched = hideWatched
        self.genreID = genreID
        self.yearFrom = yearFrom
        self.yearTo = yearTo
        self.minRating = minRating
        self.hideInLibrary = hideInLibrary
        self.hideOnWatchlist = hideOnWatchlist
        self.keywordID = keywordID
        self.originCountry = originCountry
        self.originalLanguage = originalLanguage
        self.minRuntime = minRuntime
        self.maxRuntime = maxRuntime
        self.freeOnly = freeOnly
        self.sortBy = sortBy
    }

    private enum CodingKeys: String, CodingKey {
        case genreID, yearFrom, yearTo, minRating, hideInLibrary, hideOnWatchlist
        case keywordID, originCountry, originalLanguage, minRuntime, maxRuntime, freeOnly, sortBy, hideWatched
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        genreID = try c.decodeIfPresent(Int.self, forKey: .genreID)
        yearFrom = try c.decodeIfPresent(Int.self, forKey: .yearFrom)
        yearTo = try c.decodeIfPresent(Int.self, forKey: .yearTo)
        minRating = try c.decodeIfPresent(Double.self, forKey: .minRating)
        hideInLibrary = try c.decodeIfPresent(Bool.self, forKey: .hideInLibrary) ?? false
        hideOnWatchlist = try c.decodeIfPresent(Bool.self, forKey: .hideOnWatchlist) ?? false
        keywordID = try c.decodeIfPresent(Int.self, forKey: .keywordID)
        originCountry = try c.decodeIfPresent(String.self, forKey: .originCountry)
        originalLanguage = try c.decodeIfPresent(String.self, forKey: .originalLanguage)
        minRuntime = try c.decodeIfPresent(Int.self, forKey: .minRuntime)
        maxRuntime = try c.decodeIfPresent(Int.self, forKey: .maxRuntime)
        freeOnly = try c.decodeIfPresent(Bool.self, forKey: .freeOnly) ?? false
        sortBy = try c.decodeIfPresent(CargoDiscoverSort.self, forKey: .sortBy)
        hideWatched = try c.decodeIfPresent(Bool.self, forKey: .hideWatched) ?? false
    }

    /// Leaves out new optional fields when nil or false, keeping older wire JSON identical.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(genreID, forKey: .genreID)
        try c.encodeIfPresent(yearFrom, forKey: .yearFrom)
        try c.encodeIfPresent(yearTo, forKey: .yearTo)
        try c.encodeIfPresent(minRating, forKey: .minRating)
        try c.encode(hideInLibrary, forKey: .hideInLibrary)
        try c.encode(hideOnWatchlist, forKey: .hideOnWatchlist)
        try c.encodeIfPresent(keywordID, forKey: .keywordID)
        try c.encodeIfPresent(originCountry, forKey: .originCountry)
        try c.encodeIfPresent(originalLanguage, forKey: .originalLanguage)
        try c.encodeIfPresent(minRuntime, forKey: .minRuntime)
        try c.encodeIfPresent(maxRuntime, forKey: .maxRuntime)
        if freeOnly { try c.encode(true, forKey: .freeOnly) }
        try c.encodeIfPresent(sortBy, forKey: .sortBy)
        if hideWatched { try c.encode(true, forKey: .hideWatched) }
    }

    public var isEmpty: Bool { self == CargoDiscoverFilters() }

    /// The same filters without the two flags the resident applies after it adds library status.
    public var providerFilters: CargoDiscoverFilters {
        var copy = self
        copy.hideInLibrary = false
        copy.hideOnWatchlist = false
        copy.hideWatched = false
        return copy
    }
}

/// One Discover request: a kind, one source, filters, optional search text and a page.
/// The resident resolves it to a `CargoIMDbLiteSearchPage` for Mac, iPhone, `cargoctl` and MCP.
public struct CargoDiscoverQuery: Codable, Hashable, Sendable {
    public var kind: CargoDiscoverKind
    public var source: CargoDiscoverQuerySource
    public var filters: CargoDiscoverFilters
    public var searchText: String
    public var page: Int
    /// Bring watched titles back into the list. Not Interested titles stay hidden. Off by default.
    public var showWatched: Bool

    public init(
        kind: CargoDiscoverKind = .movie,
        source: CargoDiscoverQuerySource = .trending,
        filters: CargoDiscoverFilters = .init(),
        searchText: String = "",
        page: Int = 1,
        showWatched: Bool = false
    ) {
        self.showWatched = showWatched
        self.kind = kind
        self.source = source
        self.filters = filters
        self.searchText = searchText
        self.page = page
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(CargoDiscoverKind.self, forKey: .kind)
        source = try c.decodeIfPresent(CargoDiscoverQuerySource.self, forKey: .source) ?? .trending
        filters = try c.decodeIfPresent(CargoDiscoverFilters.self, forKey: .filters) ?? .init()
        searchText = try c.decodeIfPresent(String.self, forKey: .searchText) ?? ""
        page = try c.decodeIfPresent(Int.self, forKey: .page) ?? 1
        showWatched = try c.decodeIfPresent(Bool.self, forKey: .showWatched) ?? false
    }

    private enum CodingKeys: String, CodingKey {
        case kind, source, filters, searchText, page, showWatched
    }

    /// `showWatched` is left out when off, so the wire format of an older query does not change.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encode(source, forKey: .source)
        try c.encode(filters, forKey: .filters)
        try c.encode(searchText, forKey: .searchText)
        try c.encode(page, forKey: .page)
        if showWatched { try c.encode(true, forKey: .showWatched) }
    }

    /// The query with trimmed text, or nil when a field is out of range.
    public func validated() -> Self? {
        let text = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...500).contains(page), text.count <= 300 else { return nil }
        if let genreID = filters.genreID, genreID <= 0 { return nil }
        if let from = filters.yearFrom, !(1870...2200).contains(from) { return nil }
        if let to = filters.yearTo, !(1870...2200).contains(to) { return nil }
        if let from = filters.yearFrom, let to = filters.yearTo, from > to { return nil }
        if let rating = filters.minRating, !(0...10).contains(rating) { return nil }
        if let keywordID = filters.keywordID, keywordID <= 0 { return nil }
        if let minRuntime = filters.minRuntime, !(1...600).contains(minRuntime) { return nil }
        if let maxRuntime = filters.maxRuntime, !(1...600).contains(maxRuntime) { return nil }
        if let minRuntime = filters.minRuntime, let maxRuntime = filters.maxRuntime, minRuntime > maxRuntime { return nil }

        var copy = self
        if let rawCountry = filters.originCountry?.trimmingCharacters(in: .whitespacesAndNewlines), !rawCountry.isEmpty {
            guard Self.isTwoASCIILetters(rawCountry) else { return nil }
            copy.filters.originCountry = rawCountry.uppercased()
        } else {
            copy.filters.originCountry = nil
        }
        if let rawLanguage = filters.originalLanguage?.trimmingCharacters(in: .whitespacesAndNewlines), !rawLanguage.isEmpty {
            guard Self.isTwoASCIILetters(rawLanguage) else { return nil }
            copy.filters.originalLanguage = rawLanguage.lowercased()
        } else {
            copy.filters.originalLanguage = nil
        }

        switch source {
        case .trending, .new, .topRated, .myServices, .free, .forYou: break
        case .premieres, .onTheAir, .returning: guard kind == .tv else { return nil }
        case .chart: guard kind == .movie else { return nil }
        case .collection(let id, _): guard kind == .movie, id > 0 else { return nil }
        case .filmList: guard kind == .movie else { return nil }
        case .streamer(let id, _), .genre(let id, _), .person(let id, _): guard id > 0 else { return nil }
        case .company(let company): guard company.id > 0 else { return nil }
        case .network(let id, _): guard kind == .tv, id > 0 else { return nil }
        case .extensionCatalog(let extensionID, let catalogID, _):
            guard CargoExtensionProtocol.isValidIdentifier(extensionID),
                  CargoExtensionProtocol.isValidIdentifier(catalogID) else { return nil }
        }
        // A film list has no TMDB query behind it. Drop the filters it cannot apply, so that a saved view
        // from another source still runs. Other sources have no use for Hide Watched.
        if source.isFilmList {
            copy.filters.keywordID = nil
            copy.filters.originCountry = nil
            copy.filters.originalLanguage = nil
            copy.filters.minRuntime = nil
            copy.filters.maxRuntime = nil
            copy.filters.freeOnly = false
            copy.showWatched = false
        } else {
            copy.filters.hideWatched = false
        }
        copy.searchText = text
        return copy
    }

    private static func isTwoASCIILetters(_ value: String) -> Bool {
        value.unicodeScalars.count == 2 && value.unicodeScalars.allSatisfy {
            ($0.value >= 65 && $0.value <= 90) || ($0.value >= 97 && $0.value <= 122)
        }
    }
}

/// A streaming service TMDB lists for the resident's region.
public struct CargoDiscoverStreamer: Codable, Hashable, Identifiable, Sendable {
    public let providerID: Int
    public let name: String
    public let logoURL: String?

    public var id: Int { providerID }

    public init(providerID: Int, name: String, logoURL: String?) {
        self.providerID = providerID
        self.name = name
        self.logoURL = logoURL
    }
}

public struct CargoDiscoverStreamersRequest: Codable, Hashable, Sendable {
    public let kind: CargoDiscoverKind

    public init(kind: CargoDiscoverKind) {
        self.kind = kind
    }
}

extension CargoRemoteAPIClient {
    public func discover(_ query: CargoDiscoverQuery) async throws -> CargoIMDbLiteSearchPage {
        guard let query = query.validated() else { throw ClientError.invalidRequest }
        return try await post("v1/discover/query", body: query)
    }

    public func discoverStreamers(kind: CargoDiscoverKind) async throws -> [CargoDiscoverStreamer] {
        try await post("v1/discover/streamers", body: CargoDiscoverStreamersRequest(kind: kind))
    }
}
