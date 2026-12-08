import Foundation

/// A TMDB keyword returned by `v1/discover/keywords`.
public struct CargoDiscoverKeyword: Codable, Hashable, Identifiable, Sendable {
    public let id: Int
    public let name: String

    public init(id: Int, name: String) {
        self.id = id
        self.name = name
    }
}

/// A TMDB collection returned by `v1/discover/collections`.
public struct CargoDiscoverCollection: Codable, Hashable, Identifiable, Sendable {
    public let id: Int
    public let name: String
    public let posterURL: String?
    public let backdropURL: String?

    public init(id: Int, name: String, posterURL: String? = nil, backdropURL: String? = nil) {
        self.id = id
        self.name = name
        self.posterURL = posterURL
        self.backdropURL = backdropURL
    }
}

/// A named Discover query saved on the resident and optionally pinned to Apple TV Home.
public struct CargoSavedDiscoverView: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public var name: String
    public var query: CargoDiscoverQuery
    public var pinnedOnHome: Bool
    public let createdAt: Date

    public static let maxCount = 30

    public init(
        id: String = UUID().uuidString.lowercased(),
        name: String,
        query: CargoDiscoverQuery,
        pinnedOnHome: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.query = query
        self.pinnedOnHome = pinnedOnHome
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, query, pinnedOnHome, createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        query = try c.decode(CargoDiscoverQuery.self, forKey: .query)
        pinnedOnHome = try c.decodeIfPresent(Bool.self, forKey: .pinnedOnHome) ?? false
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
    }

    /// Trims and validates the ID, name, and query, resetting the saved page to 1.
    public func sanitized() -> CargoSavedDiscoverView? {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty, trimmedID.count <= 64,
              !trimmedName.isEmpty,
              var validQuery = query.validated() else {
            return nil
        }
        let cleanName = trimmedName.count <= 80 ? trimmedName : String(trimmedName.prefix(80))
        validQuery.page = 1
        return CargoSavedDiscoverView(
            id: trimmedID,
            name: cleanName,
            query: validQuery,
            pinnedOnHome: pinnedOnHome,
            createdAt: createdAt
        )
    }

    /// Drops invalid and duplicate saved views and caps the list at `maxCount`.
    public static func sanitized(_ list: [CargoSavedDiscoverView]) -> [CargoSavedDiscoverView] {
        var seen = Set<String>()
        var result: [CargoSavedDiscoverView] = []
        for view in list {
            guard let clean = view.sanitized(), seen.insert(clean.id).inserted else { continue }
            result.append(clean)
            if result.count == maxCount { break }
        }
        return result
    }
}

public struct CargoDiscoverLookupRequest: Codable, Hashable, Sendable {
    public let query: String

    public init(query: String) {
        self.query = query
    }
}

public struct CargoDiscoverNetworksRequest: Codable, Hashable, Sendable {
    public let query: String?

    public init(query: String? = nil) {
        self.query = query
    }
}

public struct CargoDiscoverNetworkCountry: Codable, Hashable, Identifiable, Sendable {
    public let code: String
    public let name: String
    public let networks: [CargoTVNetwork]

    public var id: String { code }

    public init(code: String, name: String, networks: [CargoTVNetwork]) {
        self.code = code
        self.name = name
        self.networks = networks
    }

    public init(_ country: CargoTVNetworks.Country) {
        self.init(code: country.code, name: country.name, networks: country.networks)
    }
}

public struct CargoDiscoverNetworksResponse: Codable, Equatable, Sendable {
    public let countries: [CargoDiscoverNetworkCountry]
    public let matches: [CargoTVNetwork]

    public init(countries: [CargoDiscoverNetworkCountry], matches: [CargoTVNetwork] = []) {
        self.countries = countries
        self.matches = matches
    }
}

public struct CargoSavedDiscoverViewRequest: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable {
        case list, save, remove
    }

    public let action: Action
    public let view: CargoSavedDiscoverView?
    public let id: String?

    public init(action: Action, view: CargoSavedDiscoverView? = nil, id: String? = nil) {
        self.action = action
        self.view = view
        self.id = id
    }
}

public struct CargoCustomNetworkRequest: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable {
        case list, add, remove
    }

    public let action: Action
    public let network: CargoTVNetwork?
    public let id: Int?

    public init(action: Action, network: CargoTVNetwork? = nil, id: Int? = nil) {
        self.action = action
        self.network = network
        self.id = id
    }
}

public struct CargoDiscoverRecommendationsRequest: Codable, Equatable, Sendable {
    public let kind: CargoDiscoverKind
    public let showWatched: Bool

    public init(kind: CargoDiscoverKind, showWatched: Bool = false) {
        self.kind = kind
        self.showWatched = showWatched
    }
}

public struct CargoPersonalRecommendationSection: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let reason: String
    public let items: [CargoIMDbLiteSearchHit]

    public init(id: String, title: String, reason: String, items: [CargoIMDbLiteSearchHit]) {
        self.id = id
        self.title = title
        self.reason = reason
        self.items = items
    }
}

public struct CargoDiscoverRecommendationsResponse: Codable, Equatable, Sendable {
    public let kind: CargoDiscoverKind
    public let sections: [CargoPersonalRecommendationSection]
    public let generatedAt: Date

    public init(kind: CargoDiscoverKind, sections: [CargoPersonalRecommendationSection], generatedAt: Date = Date()) {
        self.kind = kind
        self.sections = sections
        self.generatedAt = generatedAt
    }
}

/// Builds private on-resident Movie and TV recommendation sections and a ranked For You list
/// from recently watched titles, recurring people, and recurring studios.
public enum CargoPersonalRecommendations {
    public struct CreditRef: Hashable, Sendable {
        public let id: Int
        public let name: String

        public init(id: Int, name: String) {
            self.id = id
            self.name = name
        }
    }

    public struct SeedTitle: Equatable, Sendable {
        public let tmdbID: Int
        public let title: String
        public let mediaType: CargoIMDbLiteMediaType
        public let watchedAt: Date
        public let recommendations: [CargoIMDbLiteSearchHit]
        public let people: [CreditRef]
        public let studios: [CreditRef]

        public init(
            tmdbID: Int,
            title: String,
            mediaType: CargoIMDbLiteMediaType,
            watchedAt: Date,
            recommendations: [CargoIMDbLiteSearchHit],
            people: [CreditRef] = [],
            studios: [CreditRef] = []
        ) {
            self.tmdbID = tmdbID
            self.title = title
            self.mediaType = mediaType
            self.watchedAt = watchedAt
            self.recommendations = recommendations
            self.people = people
            self.studios = studios
        }
    }

    public struct CandidatePool: Equatable, Sendable {
        public let ref: CreditRef
        public let items: [CargoIMDbLiteSearchHit]

        public init(ref: CreditRef, items: [CargoIMDbLiteSearchHit]) {
            self.ref = ref
            self.items = items
        }
    }

    /// Picks the strongest recurring person or studio across watched seeds.
    public static func topCredits(
        from seeds: [SeedTitle],
        selector: (SeedTitle) -> [CreditRef],
        limit: Int = 1,
        now: Date = Date()
    ) -> [CreditRef] {
        guard limit > 0 else { return [] }
        var counts: [Int: Int] = [:]
        var weights: [Int: Double] = [:]
        var refs: [Int: CreditRef] = [:]
        for seed in seeds {
            let decay = recencyWeight(seed.watchedAt, now: now)
            var seenInSeed = Set<Int>()
            for credit in selector(seed) where credit.id > 0 && !credit.name.isEmpty && seenInSeed.insert(credit.id).inserted {
                counts[credit.id, default: 0] += 1
                weights[credit.id, default: 0] += decay
                if refs[credit.id] == nil { refs[credit.id] = credit }
            }
        }
        return refs.keys.sorted { lhs, rhs in
            let lc = counts[lhs, default: 0]
            let rc = counts[rhs, default: 0]
            if lc != rc { return lc > rc }
            let lw = weights[lhs, default: 0]
            let rw = weights[rhs, default: 0]
            if abs(lw - rw) > 0.0001 { return lw > rw }
            return lhs < rhs
        }
        .prefix(limit)
        .compactMap { refs[$0] }
    }

    /// Builds up to 2 "Because you watched", 1 "From <Person>", and 1 "From <Studio>" rows.
    public static func sections(
        seeds: [SeedTitle],
        personPool: CandidatePool?,
        studioPool: CandidatePool?,
        excludedTMDBIDs: Set<Int>
    ) -> [CargoPersonalRecommendationSection] {
        let blocked = excludedTMDBIDs.union(seeds.map(\.tmdbID))
        var result: [CargoPersonalRecommendationSection] = []
        let orderedSeeds = seeds.sorted {
            if $0.watchedAt != $1.watchedAt { return $0.watchedAt > $1.watchedAt }
            return $0.tmdbID < $1.tmdbID
        }
        for seed in orderedSeeds {
            let items = deduplicated(seed.recommendations, blocked: blocked, limit: 20)
            guard !items.isEmpty else { continue }
            result.append(CargoPersonalRecommendationSection(
                id: "watched:\(seed.tmdbID)",
                title: "Because you watched \(seed.title)",
                reason: seed.title,
                items: items
            ))
            if result.count == 2 { break }
        }
        if let personPool {
            let items = deduplicated(personPool.items, blocked: blocked, limit: 20)
            if !items.isEmpty {
                result.append(CargoPersonalRecommendationSection(
                    id: "person:\(personPool.ref.id)",
                    title: "From \(personPool.ref.name)",
                    reason: personPool.ref.name,
                    items: items
                ))
            }
        }
        if let studioPool {
            let items = deduplicated(studioPool.items, blocked: blocked, limit: 20)
            if !items.isEmpty {
                result.append(CargoPersonalRecommendationSection(
                    id: "studio:\(studioPool.ref.id)",
                    title: "From \(studioPool.ref.name)",
                    reason: studioPool.ref.name,
                    items: items
                ))
            }
        }
        return result
    }

    /// Combines seed recommendations and person/studio pools into one ranked list for the For You feed.
    public static func forYouHits(
        seeds: [SeedTitle],
        personPool: CandidatePool?,
        studioPool: CandidatePool?,
        excludedTMDBIDs: Set<Int>,
        limit: Int = 40,
        now: Date = Date()
    ) -> [CargoIMDbLiteSearchHit] {
        guard limit > 0 else { return [] }
        let blocked = excludedTMDBIDs.union(seeds.map(\.tmdbID))
        var scores: [Int: Double] = [:]
        var hitsByID: [Int: CargoIMDbLiteSearchHit] = [:]

        for seed in seeds {
            let seedWeight = recencyWeight(seed.watchedAt, now: now)
            for (rank, hit) in seed.recommendations.enumerated() where !blocked.contains(hit.tmdbID) {
                let rankDecay = max(0.25, 1.0 - Double(rank) * 0.04)
                scores[hit.tmdbID, default: 0] += seedWeight * rankDecay
                if hitsByID[hit.tmdbID] == nil { hitsByID[hit.tmdbID] = hit }
            }
        }
        for pool in [personPool, studioPool].compactMap({ $0 }) {
            for (rank, hit) in pool.items.enumerated() where !blocked.contains(hit.tmdbID) {
                let rankDecay = max(0.2, 0.7 - Double(rank) * 0.03)
                scores[hit.tmdbID, default: 0] += rankDecay
                if hitsByID[hit.tmdbID] == nil { hitsByID[hit.tmdbID] = hit }
            }
        }

        return hitsByID.values.sorted { lhs, rhs in
            let lScore = scores[lhs.tmdbID, default: 0] + (lhs.tmdbRating ?? 0) * 0.02
            let rScore = scores[rhs.tmdbID, default: 0] + (rhs.tmdbRating ?? 0) * 0.02
            if abs(lScore - rScore) > 0.0001 { return lScore > rScore }
            return lhs.tmdbID < rhs.tmdbID
        }
        .prefix(limit)
        .map { $0 }
    }

    private static func recencyWeight(_ date: Date, now: Date) -> Double {
        let days = max(0, now.timeIntervalSince(date) / 86_400)
        return pow(0.5, days / 30.0)
    }

    private static func deduplicated(
        _ hits: [CargoIMDbLiteSearchHit],
        blocked: Set<Int>,
        limit: Int
    ) -> [CargoIMDbLiteSearchHit] {
        var seen = Set<Int>()
        var result: [CargoIMDbLiteSearchHit] = []
        for hit in hits where !blocked.contains(hit.tmdbID) && seen.insert(hit.tmdbID).inserted {
            result.append(hit)
            if result.count == limit { break }
        }
        return result
    }
}

extension CargoRemoteAPIClient {
    public func discoverKeywords(query: String) async throws -> [CargoDiscoverKeyword] {
        try await post("v1/discover/keywords", body: CargoDiscoverLookupRequest(query: query))
    }

    public func discoverCollections(query: String) async throws -> [CargoDiscoverCollection] {
        try await post("v1/discover/collections", body: CargoDiscoverLookupRequest(query: query))
    }

    public func discoverNetworks(query: String? = nil) async throws -> CargoDiscoverNetworksResponse {
        try await post("v1/discover/networks", body: CargoDiscoverNetworksRequest(query: query))
    }

    public func discoverSavedViews(_ request: CargoSavedDiscoverViewRequest) async throws -> [CargoSavedDiscoverView] {
        try await post("v1/discover/views", body: request)
    }

    public func discoverCustomNetworks(_ request: CargoCustomNetworkRequest) async throws -> [CargoTVNetwork] {
        try await post("v1/discover/custom-networks", body: request)
    }

    public func discoverRecommendations(
        kind: CargoDiscoverKind,
        showWatched: Bool = false
    ) async throws -> CargoDiscoverRecommendationsResponse {
        try await post("v1/discover/recommendations", body: CargoDiscoverRecommendationsRequest(kind: kind, showWatched: showWatched))
    }
}
