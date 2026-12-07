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
    /// TV only. Series that first aired in the last 45 days, most popular first.
    case premieres
    /// TV only. Series TMDB lists as on the air now.
    case onTheAir
    /// TV only. Series in the Library that TMDB lists as returning, with a season the Library does not hold.
    case returning
    /// Movies only.
    case chart(CargoDiscoverChart)
    case streamer(providerID: Int, name: String)
    case genre(id: Int, name: String)
    case company(CargoIMDbLiteCompany)
    case person(id: Int, name: String)
    /// TV only. A TV network by its TMDB network ID. `CargoTVNetworks` lists the networks Cargo offers.
    case network(id: Int, name: String)
    /// A Discover feed of a cargo.ext.v1 extension (ADR 0004). The catalog in the extension's manifest
    /// names the kinds it offers. `CargoRemoteSnapshot.extensionCatalogSources(for:)` lists them.
    case extensionCatalog(extensionID: String, catalogID: String, name: String)

    /// Which kinds offer this source in the Discover interface. The API still accepts older queries.
    public func isOffered(for kind: CargoDiscoverKind) -> Bool {
        switch self {
        case .new, .premieres, .onTheAir, .returning: kind == .tv
        case .chart: kind == .movie
        case .network: kind == .tv
        default: true
        }
    }

    private enum CodingKeys: String, CodingKey {
        case type, chart, id, name, company, extensionID, catalogID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "trending": self = .trending
        case "new": self = .new
        case "topRated": self = .topRated
        case "premieres": self = .premieres
        case "onTheAir": self = .onTheAir
        case "returning": self = .returning
        case "chart": self = .chart(try c.decode(CargoDiscoverChart.self, forKey: .chart))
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
        case .premieres: try c.encode("premieres", forKey: .type)
        case .onTheAir: try c.encode("onTheAir", forKey: .type)
        case .returning: try c.encode("returning", forKey: .type)
        case .chart(let chart):
            try c.encode("chart", forKey: .type)
            try c.encode(chart, forKey: .chart)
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

    public init(
        genreID: Int? = nil, yearFrom: Int? = nil, yearTo: Int? = nil, minRating: Double? = nil,
        hideInLibrary: Bool = false, hideOnWatchlist: Bool = false
    ) {
        self.genreID = genreID
        self.yearFrom = yearFrom
        self.yearTo = yearTo
        self.minRating = minRating
        self.hideInLibrary = hideInLibrary
        self.hideOnWatchlist = hideOnWatchlist
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        genreID = try c.decodeIfPresent(Int.self, forKey: .genreID)
        yearFrom = try c.decodeIfPresent(Int.self, forKey: .yearFrom)
        yearTo = try c.decodeIfPresent(Int.self, forKey: .yearTo)
        minRating = try c.decodeIfPresent(Double.self, forKey: .minRating)
        hideInLibrary = try c.decodeIfPresent(Bool.self, forKey: .hideInLibrary) ?? false
        hideOnWatchlist = try c.decodeIfPresent(Bool.self, forKey: .hideOnWatchlist) ?? false
    }

    public var isEmpty: Bool { self == CargoDiscoverFilters() }

    /// The same filters without the two flags the resident applies after it adds library status.
    public var providerFilters: CargoDiscoverFilters {
        var copy = self
        copy.hideInLibrary = false
        copy.hideOnWatchlist = false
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
        switch source {
        case .trending, .new, .topRated: break
        case .premieres, .onTheAir, .returning: guard kind == .tv else { return nil }
        case .chart: guard kind == .movie else { return nil }
        case .streamer(let id, _), .genre(let id, _), .person(let id, _): guard id > 0 else { return nil }
        case .company(let company): guard company.id > 0 else { return nil }
        case .network(let id, _): guard kind == .tv, id > 0 else { return nil }
        case .extensionCatalog(let extensionID, let catalogID, _):
            guard CargoExtensionProtocol.isValidIdentifier(extensionID),
                  CargoExtensionProtocol.isValidIdentifier(catalogID) else { return nil }
        }
        var copy = self
        copy.searchText = text
        return copy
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
