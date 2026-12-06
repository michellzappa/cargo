import Foundation

// My streaming services, per-title availability, and the Watchlist service status.
// The resident owns the data. Clients read it through the API and render the
// strings from here, so Mac, iPhone, Apple TV, `cargoctl` and MCP agree.

/// One streaming service mz has. `providerID` is the stable TMDB provider ID.
public struct CargoMyService: Codable, Hashable, Identifiable, Sendable {
    public let providerID: Int
    public var name: String

    public var id: Int { providerID }

    public init(providerID: Int, name: String) {
        self.providerID = providerID
        self.name = name
    }

    public static let maxCount = 40

    /// Drops invalid and duplicate entries. Order stays.
    public static func sanitized(_ services: [CargoMyService]) -> [CargoMyService] {
        var seen = Set<Int>()
        var result: [CargoMyService] = []
        for service in services where service.providerID > 0 && seen.insert(service.providerID).inserted {
            let name = service.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 80 else { continue }
            result.append(CargoMyService(providerID: service.providerID, name: name))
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

extension CargoServicesConfig {
    /// Splits the Discover streaming services of one kind: My services first, in the order mz
    /// set, then the other services in the order the list has. A service of mine that the list
    /// does not have for this kind is left out.
    public static func split(
        _ streamers: [CargoDiscoverStreamer], mine: [CargoMyService]
    ) -> (mine: [CargoDiscoverStreamer], others: [CargoDiscoverStreamer]) {
        let byID = Dictionary(streamers.map { ($0.providerID, $0) }, uniquingKeysWith: { first, _ in first })
        let mineStreamers = mine.compactMap { byID[$0.providerID] }
        let mineIDs = Set(mineStreamers.map(\.providerID))
        return (mineStreamers, streamers.filter { !mineIDs.contains($0.providerID) })
    }
}

/// Replaces the list of services mz has.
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
    /// TMDB's watch page for the title in the region. TMDB gives one link per title, not per service.
    public let link: String?

    public init(key: String, region: String, offers: [CargoTitleOffer], mineProviderIDs: [Int], link: String? = nil) {
        self.key = key
        self.region = region
        self.offers = offers
        self.mineProviderIDs = mineProviderIDs
        self.link = link
    }

    public var isOnMyServices: Bool { !mineProviderIDs.isEmpty }

    /// The watch page as a URL. Only an https link on themoviedb.org passes.
    public var linkURL: URL? {
        guard let link, let url = URL(string: link), url.scheme == "https",
              let host = url.host?.lowercased(), host == "themoviedb.org" || host.hasSuffix(".themoviedb.org")
        else { return nil }
        return url
    }

    /// The provider chips for a title page: mz's services first, at most `maxShown`, then "+N".
    public func chips(maxShown: Int = 3) -> CargoProviderChips {
        let mine = Set(mineProviderIDs)
        var seen = Set<Int>()
        let unique = offers.filter { seen.insert($0.providerID).inserted }
        let ordered = unique.filter { mine.contains($0.providerID) } + unique.filter { !mine.contains($0.providerID) }
        let url = linkURL
        let all = ordered.map { offer in
            CargoProviderChip(
                providerID: offer.providerID, name: offer.name,
                logoURL: offer.logoURL.flatMap(URL.init(string:)), kind: offer.kind,
                isMine: mine.contains(offer.providerID), link: url
            )
        }
        let count = max(0, maxShown)
        return CargoProviderChips(
            shown: Array(all.prefix(count)), hidden: Array(all.dropFirst(count)),
            emptyText: all.isEmpty ? "Not streaming in \(region)" : nil
        )
    }

    /// A title page shows availability only while Cargo cannot play the title itself. An owned
    /// Library title skips it. A title that waits in the trash queue shows it again.
    public static func showsOnTitlePage(state: CargoTitleState?) -> Bool {
        guard let state else { return true }
        return state.libraryItemIDs.isEmpty || state.isTrashPending
    }
}

/// One streaming service on a title page.
public struct CargoProviderChip: Equatable, Identifiable, Sendable {
    public let providerID: Int
    public let name: String
    public let logoURL: URL?
    public let kind: CargoOfferKind
    /// The service is one of mz's services. The chip shows a check badge.
    public let isMine: Bool
    /// TMDB's watch page for the title. Nil when TMDB gave no valid link.
    public let link: URL?

    public var id: Int { providerID }

    public init(providerID: Int, name: String, logoURL: URL?, kind: CargoOfferKind, isMine: Bool, link: URL?) {
        self.providerID = providerID
        self.name = name
        self.logoURL = logoURL
        self.kind = kind
        self.isMine = isMine
        self.link = link
    }

    /// "Stream", "Free" or "Free with ads".
    public var kindLabel: String {
        switch kind {
        case .stream: "Stream"
        case .free: "Free"
        case .ads: "Free with ads"
        }
    }

    /// The tooltip and long-press text: "Netflix · Stream · One of your services".
    public var helpText: String {
        [name, kindLabel, isMine ? "One of your services" : nil].compactMap { $0 }.joined(separator: " · ")
    }

    /// What VoiceOver reads: "Netflix, one of your services, opens in browser".
    /// `opensLink` is false where the chip is info only (Apple TV).
    public func accessibilityLabel(opensLink: Bool) -> String {
        var parts = [name]
        if isMine { parts.append("one of your services") }
        if kind != .stream { parts.append(kindLabel.lowercased()) }
        if opensLink, link != nil { parts.append("opens in browser") }
        return parts.joined(separator: ", ")
    }
}

/// The provider chips of one title: what shows, what hides behind "+N", or the empty text.
public struct CargoProviderChips: Equatable, Sendable {
    public let shown: [CargoProviderChip]
    public let hidden: [CargoProviderChip]
    /// "Not streaming in NL" when no service offers the title.
    public let emptyText: String?

    public init(shown: [CargoProviderChip], hidden: [CargoProviderChip], emptyText: String?) {
        self.shown = shown
        self.hidden = hidden
        self.emptyText = emptyText
    }

    /// "+2", or nil.
    public var overflowText: String? { hidden.isEmpty ? nil : "+\(hidden.count)" }

    /// "2 more: Max, Disney Plus", for the tooltip and VoiceOver.
    public var overflowLabel: String? {
        hidden.isEmpty ? nil : "\(hidden.count) more: " + hidden.map(\.name).joined(separator: ", ")
    }
}

/// Where a watchlist title stands against mz's services.
public enum CargoWatchlistServiceStatus: String, Codable, Sendable {
    case onMine, notOnMine, notStreaming
}

/// Where each Watchlist title stands against mz's services. It fills the
/// "On My Services" badges and the Watchlist service filter.
public struct CargoWatchlistServiceReport: Codable, Equatable, Sendable {
    public let region: String
    /// Watchlist titles the report looked at.
    public let watchlistCount: Int
    /// Titles TMDB could not check right now. They have no status.
    public let unchecked: Int
    /// Keyed by the title ID (`tmdb:movie:603`).
    public let statuses: [String: CargoWatchlistServiceStatus]

    public init(region: String, watchlistCount: Int, unchecked: Int, statuses: [String: CargoWatchlistServiceStatus]) {
        self.region = region
        self.watchlistCount = watchlistCount
        self.unchecked = unchecked
        self.statuses = statuses
    }
}

/// The Watchlist status math. Pure: no network, no state.
public enum CargoWatchlistServices {
    public struct Title: Sendable {
        public let key: String
        public let offers: [CargoTitleOffer]
        public init(key: String, offers: [CargoTitleOffer]) {
            self.key = key
            self.offers = offers
        }
    }

    public static func report(
        region: String, titles: [Title], unchecked: Int, mine: [CargoMyService]
    ) -> CargoWatchlistServiceReport {
        let mineIDs = Set(mine.map(\.providerID))
        var statuses: [String: CargoWatchlistServiceStatus] = [:]
        for title in titles {
            let ids = Set(title.offers.map(\.providerID))
            statuses[title.key] = ids.isEmpty ? .notStreaming : (ids.isDisjoint(with: mineIDs) ? .notOnMine : .onMine)
        }
        return CargoWatchlistServiceReport(
            region: region, watchlistCount: titles.count + unchecked, unchecked: unchecked, statuses: statuses
        )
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

    public func watchlistServiceReport() async throws -> CargoWatchlistServiceReport {
        try await post("v1/services/watchlist", body: [String: String]())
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
