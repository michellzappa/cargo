import Foundation

// My streaming services, per-title availability, and the subscription advisor.
// The resident owns the data. Clients read it through the API and render the
// strings from here, so Mac, iPhone, Apple TV, `cargoctl` and MCP agree.

/// One streaming service mz pays for. `providerID` is the stable TMDB provider ID.
public struct CargoMyService: Codable, Hashable, Identifiable, Sendable {
    public let providerID: Int
    public var name: String
    /// Monthly price in euros. Nil when mz did not enter one.
    public var monthlyPrice: Double?

    public var id: Int { providerID }

    public init(providerID: Int, name: String, monthlyPrice: Double? = nil) {
        self.providerID = providerID
        self.name = name
        self.monthlyPrice = monthlyPrice
    }

    /// Largest monthly price the resident accepts.
    public static let maxPrice = 1_000.0
    public static let maxCount = 40

    /// Drops invalid and duplicate entries and bad prices. Order stays.
    public static func sanitized(_ services: [CargoMyService]) -> [CargoMyService] {
        var seen = Set<Int>()
        var result: [CargoMyService] = []
        for service in services where service.providerID > 0 && seen.insert(service.providerID).inserted {
            let name = service.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 80 else { continue }
            var price = service.monthlyPrice
            if let value = price, !(value.isFinite && value >= 0 && value <= maxPrice) { price = nil }
            result.append(CargoMyService(providerID: service.providerID, name: name, monthlyPrice: price))
            if result.count == maxCount { break }
        }
        return result
    }
}

/// What the Settings pages and `cargoctl services list` read: the region, mz's services, and the choices.
public struct CargoServicesConfig: Codable, Equatable, Sendable {
    public let region: String
    public let services: [CargoMyService]
    /// The streaming services TMDB lists for the region.
    public let options: [CargoDiscoverStreamer]

    public init(region: String, services: [CargoMyService], options: [CargoDiscoverStreamer]) {
        self.region = region
        self.services = services
        self.options = options
    }
}

/// Replaces the list of services mz pays for.
public struct CargoServicesSetRequest: Codable, Equatable, Sendable {
    public let services: [CargoMyService]

    public init(services: [CargoMyService]) {
        self.services = services
    }
}

/// How a service offers a title without a rental fee: a subscription, free, or free with ads.
public enum CargoOfferKind: String, Codable, Sendable {
    case stream, free, ads
}

public struct CargoTitleOffer: Codable, Hashable, Identifiable, Sendable {
    public let providerID: Int
    public let name: String
    public let logoURL: String?
    public let kind: CargoOfferKind
    public var id: String { "\(kind.rawValue)-\(providerID)" }

    public init(providerID: Int, name: String, logoURL: String? = nil, kind: CargoOfferKind) {
        self.providerID = providerID
        self.name = name
        self.logoURL = logoURL
        self.kind = kind
    }
}

public struct CargoAvailabilityRequest: Codable, Equatable, Sendable {
    /// A typed TMDB key, `tmdb:movie:603` or `tmdb:tv:1396`.
    public let key: String

    public init(key: String) {
        self.key = key
    }
}

/// Where one title streams in the resident's region, with mz's services marked.
public struct CargoTitleAvailability: Codable, Equatable, Sendable {
    public let key: String
    public let region: String
    public let offers: [CargoTitleOffer]
    /// IDs of the offers' providers that mz pays for.
    public let mineProviderIDs: [Int]

    public init(key: String, region: String, offers: [CargoTitleOffer], mineProviderIDs: [Int]) {
        self.key = key
        self.region = region
        self.offers = offers
        self.mineProviderIDs = mineProviderIDs
    }

    public var isOnMyServices: Bool { !mineProviderIDs.isEmpty }

    /// The one-line text for title pages: "On Netflix (yours)", "On Max, Disney+", "Not streaming in NL".
    public var summary: String {
        guard !offers.isEmpty else { return "Not streaming in \(region)" }
        let mine = Set(mineProviderIDs)
        var seen = Set<Int>()
        let unique = offers.filter { seen.insert($0.providerID).inserted }
        let ordered = unique.filter { mine.contains($0.providerID) } + unique.filter { !mine.contains($0.providerID) }
        let shown = ordered.prefix(4).map { offer -> String in
            var text = offer.name
            if mine.contains(offer.providerID) { text += " (yours)" }
            else if offer.kind != .stream { text += offer.kind == .free ? " (free)" : " (ads)" }
            return text
        }
        let extra = ordered.count - shown.count
        return "On " + shown.joined(separator: ", ") + (extra > 0 ? " +\(extra)" : "")
    }
}

/// Where a watchlist title stands against mz's services.
public enum CargoWatchlistServiceStatus: String, Codable, Sendable {
    case onMine, notOnMine, notStreaming
}

/// One row of the advisor: a service and how many watchlist titles it streams.
public struct CargoAdvisorServiceRow: Codable, Equatable, Identifiable, Sendable {
    public let providerID: Int
    public let name: String
    public let isMine: Bool
    public let titleCount: Int
    public let monthlyPrice: Double?
    /// Monthly price divided by the title count. Nil without a price or without titles.
    public let costPerTitle: Double?
    public var id: Int { providerID }

    public init(providerID: Int, name: String, isMine: Bool, titleCount: Int, monthlyPrice: Double?, costPerTitle: Double?) {
        self.providerID = providerID
        self.name = name
        self.isMine = isMine
        self.titleCount = titleCount
        self.monthlyPrice = monthlyPrice
        self.costPerTitle = costPerTitle
    }
}

public struct CargoAdvisorReport: Codable, Equatable, Sendable {
    public let region: String
    /// Watchlist titles the advisor looked at.
    public let watchlistCount: Int
    /// Titles TMDB could not check right now. They count in no row.
    public let unchecked: Int
    /// Mz's services first, then the top services he does not have.
    public let rows: [CargoAdvisorServiceRow]
    /// Keyed by the title ID (`tmdb:movie:603`).
    public let statuses: [String: CargoWatchlistServiceStatus]
    public let pauseCandidate: CargoAdvisorServiceRow?
    public let addCandidate: CargoAdvisorServiceRow?
    /// Plain sentences, ready to show.
    public let suggestions: [String]

    public init(
        region: String, watchlistCount: Int, unchecked: Int, rows: [CargoAdvisorServiceRow],
        statuses: [String: CargoWatchlistServiceStatus], pauseCandidate: CargoAdvisorServiceRow?,
        addCandidate: CargoAdvisorServiceRow?, suggestions: [String]
    ) {
        self.region = region
        self.watchlistCount = watchlistCount
        self.unchecked = unchecked
        self.rows = rows
        self.statuses = statuses
        self.pauseCandidate = pauseCandidate
        self.addCandidate = addCandidate
        self.suggestions = suggestions
    }
}

/// The advisor math. Pure: no network, no state.
public enum CargoServiceAdvisor {
    public struct Title: Sendable {
        public let key: String
        public let offers: [CargoTitleOffer]
        public init(key: String, offers: [CargoTitleOffer]) {
            self.key = key
            self.offers = offers
        }
    }

    /// How many services he does not have the advisor lists.
    public static let otherLimit = 5

    public static func report(
        region: String, titles: [Title], unchecked: Int, mine: [CargoMyService]
    ) -> CargoAdvisorReport {
        let mineIDs = Set(mine.map(\.providerID))
        var counts: [Int: Int] = [:]
        var names: [Int: String] = [:]
        var statuses: [String: CargoWatchlistServiceStatus] = [:]
        for title in titles {
            let ids = Set(title.offers.map(\.providerID))
            for offer in title.offers where names[offer.providerID] == nil { names[offer.providerID] = offer.name }
            for id in ids { counts[id, default: 0] += 1 }
            statuses[title.key] = ids.isEmpty ? .notStreaming : (ids.isDisjoint(with: mineIDs) ? .notOnMine : .onMine)
        }

        func row(_ id: Int, name: String, price: Double?, isMine: Bool) -> CargoAdvisorServiceRow {
            let count = counts[id] ?? 0
            let perTitle = (price != nil && count > 0) ? price.map { $0 / Double(count) } : nil
            return CargoAdvisorServiceRow(
                providerID: id, name: name, isMine: isMine, titleCount: count, monthlyPrice: price, costPerTitle: perTitle
            )
        }
        let mineRows = mine.map { row($0.providerID, name: $0.name, price: $0.monthlyPrice, isMine: true) }
            .sorted { ($0.titleCount, $1.name) > ($1.titleCount, $0.name) }
        let otherRows = counts.filter { !mineIDs.contains($0.key) }
            .map { row($0.key, name: names[$0.key] ?? "Service \($0.key)", price: nil, isMine: false) }
            .sorted { $0.titleCount != $1.titleCount ? $0.titleCount > $1.titleCount : $0.name < $1.name }
            .prefix(otherLimit)

        // Pause candidate: fewest titles; the higher price wins a tie.
        let pause = mineRows.min {
            if $0.titleCount != $1.titleCount { return $0.titleCount < $1.titleCount }
            return ($0.monthlyPrice ?? 0) > ($1.monthlyPrice ?? 0)
        }
        let add = otherRows.first

        var suggestions: [String] = []
        if titles.isEmpty {
            suggestions.append("Your Watchlist has no titles to check yet.")
        } else {
            if let pause {
                var text = "\(pause.name) streams \(titleWord(pause.titleCount)) from your Watchlist. It is the first to pause."
                if let price = pause.monthlyPrice { text += " You pay \(euro(price)) a month." }
                suggestions.append(text)
            } else {
                suggestions.append("Add your services in Settings to get a pause suggestion.")
            }
            if let add {
                suggestions.append("\(add.name) streams \(titleWord(add.titleCount)) from your Watchlist. It is the best service to add.")
            }
            let off = statuses.values.filter { $0 == .notOnMine }.count
            if !mine.isEmpty {
                suggestions.append("\(titleWord(off)) from your Watchlist \(off == 1 ? "is" : "are") not on your services.")
            }
        }
        if unchecked > 0 {
            suggestions.append("\(titleWord(unchecked)) could not be checked. Try again later.")
        }
        return CargoAdvisorReport(
            region: region, watchlistCount: titles.count + unchecked, unchecked: unchecked,
            rows: mineRows + otherRows, statuses: statuses, pauseCandidate: pause, addCandidate: add,
            suggestions: suggestions
        )
    }

    public static func euro(_ value: Double) -> String {
        String(format: "€%.2f", value)
    }

    private static func titleWord(_ count: Int) -> String {
        count == 1 ? "1 title" : "\(count) titles"
    }
}

extension CargoRemoteAPIClient {
    public func servicesConfig() async throws -> CargoServicesConfig {
        try await post("v1/services", body: [String: String]())
    }

    public func setServices(_ services: [CargoMyService]) async throws -> CargoServicesConfig {
        try await post("v1/services/set", body: CargoServicesSetRequest(services: services))
    }

    public func availability(key: String) async throws -> CargoTitleAvailability {
        try await post("v1/availability", body: CargoAvailabilityRequest(key: key))
    }

    public func advisorReport() async throws -> CargoAdvisorReport {
        try await post("v1/services/advisor", body: [String: String]())
    }
}

extension CargoWatchlistServiceStatus {
    /// Short text for a Watchlist row.
    public var badge: String {
        switch self {
        case .onMine: "On My Services"
        case .notOnMine: "Not on My Services"
        case .notStreaming: "Not streaming"
        }
    }
}
