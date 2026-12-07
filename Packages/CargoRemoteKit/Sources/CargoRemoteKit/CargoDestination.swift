import Foundation

// Additive declarative destinations capability for cargo.ext.v1 and built-in Discover portals
// (ADR 0004, #453). Extensions return structured JSON sections and facets that Cargo maps onto
// native SwiftUI and AppKit UI controls.

// MARK: - Capability declaration and facets

public enum CargoDestinationKind: String, Codable, CaseIterable, Equatable, Sendable {
    case broadcaster
    case channel
    case curator
    case network
    case collection
    case archive

    public var label: String {
        switch self {
        case .broadcaster: "Broadcaster"
        case .channel: "Channel"
        case .curator: "Curator"
        case .network: "TV Network"
        case .collection: "Collection"
        case .archive: "Archive"
        }
    }

    public var defaultSymbol: String {
        switch self {
        case .broadcaster: "tv.and.mediabox"
        case .channel: "play.rectangle"
        case .curator: "star.square.on.square"
        case .network: "antenna.radiowaves.left.and.right"
        case .collection: "square.stack"
        case .archive: "archivebox"
        }
    }
}

public struct CargoDestinationFacetOption: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let label: String

    public init(id: String, label: String) {
        self.id = id
        self.label = label
    }

    public func sanitized() -> CargoDestinationFacetOption? {
        let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty, cleanID.count <= 64,
              let cleanLabel = CargoExtensionProtocol.sanitizeText(label, maxLength: 60) else {
            return nil
        }
        return CargoDestinationFacetOption(id: cleanID, label: cleanLabel)
    }
}

public struct CargoDestinationFacet: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let label: String
    public let options: [CargoDestinationFacetOption]

    public init(id: String, label: String, options: [CargoDestinationFacetOption]) {
        self.id = id
        self.label = label
        self.options = options
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, options
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try c.decode(String.self, forKey: .label)
        options = try c.decodeIfPresent([CargoDestinationFacetOption].self, forKey: .options) ?? []
    }

    public func sanitized() -> CargoDestinationFacet? {
        let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CargoExtensionProtocol.isValidIdentifier(cleanID),
              let cleanLabel = CargoExtensionProtocol.sanitizeText(label, maxLength: 60) else {
            return nil
        }
        var seen = Set<String>()
        var cleanOptions: [CargoDestinationFacetOption] = []
        for option in options {
            guard let cleanOption = option.sanitized(),
                  seen.insert(cleanOption.id).inserted else { continue }
            cleanOptions.append(cleanOption)
            if cleanOptions.count == CargoExtensionProtocol.maxFacetOptions { break }
        }
        guard !cleanOptions.isEmpty else { return nil }
        return CargoDestinationFacet(id: cleanID, label: cleanLabel, options: cleanOptions)
    }
}

public struct CargoDestinationSort: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let label: String

    public init(id: String, label: String) {
        self.id = id
        self.label = label
    }

    public func sanitized() -> CargoDestinationSort? {
        let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty, cleanID.count <= 64,
              let cleanLabel = CargoExtensionProtocol.sanitizeText(label, maxLength: 60) else {
            return nil
        }
        return CargoDestinationSort(id: cleanID, label: cleanLabel)
    }
}

public struct CargoExtensionDestination: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let tagline: String?
    public let symbol: String?
    public let logoURL: String?
    public let kind: CargoDestinationKind
    public let supportsSearch: Bool
    public let supportsSurprise: Bool
    public let facets: [CargoDestinationFacet]
    public let sorts: [CargoDestinationSort]

    public init(
        id: String,
        name: String,
        tagline: String? = nil,
        symbol: String? = nil,
        logoURL: String? = nil,
        kind: CargoDestinationKind = .collection,
        supportsSearch: Bool = false,
        supportsSurprise: Bool = false,
        facets: [CargoDestinationFacet] = [],
        sorts: [CargoDestinationSort] = []
    ) {
        self.id = id
        self.name = name
        self.tagline = tagline
        self.symbol = symbol
        self.logoURL = logoURL
        self.kind = kind
        self.supportsSearch = supportsSearch
        self.supportsSurprise = supportsSurprise
        self.facets = facets
        self.sorts = sorts
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, tagline, symbol, logoURL, kind
        case supportsSearch, supportsSurprise, facets, sorts
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        tagline = try c.decodeIfPresent(String.self, forKey: .tagline)
        symbol = try c.decodeIfPresent(String.self, forKey: .symbol)
        logoURL = try c.decodeIfPresent(String.self, forKey: .logoURL)
        let rawKind = try c.decodeIfPresent(String.self, forKey: .kind)
        kind = rawKind.flatMap(CargoDestinationKind.init(rawValue:)) ?? .collection
        supportsSearch = try c.decodeIfPresent(Bool.self, forKey: .supportsSearch) ?? false
        supportsSurprise = try c.decodeIfPresent(Bool.self, forKey: .supportsSurprise) ?? false
        facets = try c.decodeIfPresent([CargoDestinationFacet].self, forKey: .facets) ?? []
        sorts = try c.decodeIfPresent([CargoDestinationSort].self, forKey: .sorts) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(tagline, forKey: .tagline)
        try c.encodeIfPresent(symbol, forKey: .symbol)
        try c.encodeIfPresent(logoURL, forKey: .logoURL)
        try c.encode(kind, forKey: .kind)
        if supportsSearch { try c.encode(true, forKey: .supportsSearch) }
        if supportsSurprise { try c.encode(true, forKey: .supportsSurprise) }
        if !facets.isEmpty { try c.encode(facets, forKey: .facets) }
        if !sorts.isEmpty { try c.encode(sorts, forKey: .sorts) }
    }

    public func sanitized() -> CargoExtensionDestination? {
        let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CargoExtensionProtocol.isValidIdentifier(cleanID),
              let cleanName = CargoExtensionProtocol.sanitizeText(name, maxLength: 80) else {
            return nil
        }
        var seenFacets = Set<String>()
        var cleanFacets: [CargoDestinationFacet] = []
        for facet in facets {
            guard let cleanFacet = facet.sanitized(),
                  seenFacets.insert(cleanFacet.id).inserted else { continue }
            cleanFacets.append(cleanFacet)
            if cleanFacets.count == CargoExtensionProtocol.maxFacets { break }
        }
        var seenSorts = Set<String>()
        var cleanSorts: [CargoDestinationSort] = []
        for sort in sorts {
            guard let cleanSort = sort.sanitized(),
                  seenSorts.insert(cleanSort.id).inserted else { continue }
            cleanSorts.append(cleanSort)
            if cleanSorts.count == 12 { break }
        }
        return CargoExtensionDestination(
            id: cleanID,
            name: cleanName,
            tagline: CargoExtensionProtocol.sanitizeText(tagline, maxLength: 140),
            symbol: Self.sanitizeSymbol(symbol),
            logoURL: CargoExtensionProtocol.sanitizePublicHTTPSURL(logoURL),
            kind: kind,
            supportsSearch: supportsSearch,
            supportsSurprise: supportsSurprise,
            facets: cleanFacets,
            sorts: cleanSorts
        )
    }

    fileprivate static func sanitizeSymbol(_ raw: String?) -> String? {
        guard let clean = CargoExtensionProtocol.sanitizeText(raw, maxLength: 64) else { return nil }
        return clean == "sparkles" ? "safari" : clean
    }
}

// MARK: - Unified destination summary and request

public struct CargoDestinationSummary: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let extensionID: String?
    public let destinationID: String?
    public let sourceLabel: String?
    public let name: String
    public let tagline: String?
    public let symbol: String
    public let logoURL: String?
    public let kind: CargoDestinationKind
    public let isBuiltIn: Bool
    public let isPinned: Bool
    public let supportsSearch: Bool
    public let supportsSurprise: Bool
    public let facets: [CargoDestinationFacet]
    public let sorts: [CargoDestinationSort]

    public init(
        id: String,
        extensionID: String? = nil,
        destinationID: String? = nil,
        sourceLabel: String? = nil,
        name: String,
        tagline: String? = nil,
        symbol: String = "tv.and.mediabox",
        logoURL: String? = nil,
        kind: CargoDestinationKind = .collection,
        isBuiltIn: Bool = false,
        isPinned: Bool = false,
        supportsSearch: Bool = false,
        supportsSurprise: Bool = false,
        facets: [CargoDestinationFacet] = [],
        sorts: [CargoDestinationSort] = []
    ) {
        self.id = id
        self.extensionID = extensionID
        self.destinationID = destinationID
        self.sourceLabel = sourceLabel
        self.name = name
        self.tagline = tagline
        self.symbol = symbol
        self.logoURL = logoURL
        self.kind = kind
        self.isBuiltIn = isBuiltIn
        self.isPinned = isPinned
        self.supportsSearch = supportsSearch
        self.supportsSurprise = supportsSurprise
        self.facets = facets
        self.sorts = sorts
    }

    public init(extensionID: String, extensionName: String, destination: CargoExtensionDestination) {
        self.init(
            id: "ext:\(extensionID):\(destination.id)",
            extensionID: extensionID,
            destinationID: destination.id,
            sourceLabel: extensionName,
            name: destination.name,
            tagline: destination.tagline,
            symbol: destination.symbol ?? destination.kind.defaultSymbol,
            logoURL: destination.logoURL,
            kind: destination.kind,
            isBuiltIn: false,
            isPinned: false,
            supportsSearch: destination.supportsSearch,
            supportsSurprise: destination.supportsSurprise,
            facets: destination.facets,
            sorts: destination.sorts
        )
    }
}

public struct CargoDestinationListResponse: Codable, Equatable, Sendable {
    public let destinations: [CargoDestinationSummary]

    public init(destinations: [CargoDestinationSummary]) {
        self.destinations = destinations
    }
}

public struct CargoDestinationPageRequest: Codable, Equatable, Sendable {
    public let destinationID: String?
    public let collectionID: String?
    public let facets: [String: String]
    public let sort: String?
    public let query: String
    public let cursor: String?

    public init(
        destinationID: String? = nil,
        collectionID: String? = nil,
        facets: [String: String] = [:],
        sort: String? = nil,
        query: String = "",
        cursor: String? = nil
    ) {
        self.destinationID = destinationID
        self.collectionID = collectionID
        self.facets = facets
        self.sort = sort
        self.query = query
        self.cursor = cursor
    }

    private enum CodingKeys: String, CodingKey {
        case destinationID, collectionID, facets, sort, query, cursor
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        destinationID = try c.decodeIfPresent(String.self, forKey: .destinationID)
        collectionID = try c.decodeIfPresent(String.self, forKey: .collectionID)
        facets = try c.decodeIfPresent([String: String].self, forKey: .facets) ?? [:]
        sort = try c.decodeIfPresent(String.self, forKey: .sort)
        query = try c.decodeIfPresent(String.self, forKey: .query) ?? ""
        cursor = try c.decodeIfPresent(String.self, forKey: .cursor)
    }

    public func sanitized() -> CargoDestinationPageRequest {
        var cleanFacets: [String: String] = [:]
        for (key, value) in facets {
            let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
            let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !k.isEmpty, k.count <= 64, !v.isEmpty, v.count <= 128 else { continue }
            cleanFacets[k] = v
            if cleanFacets.count == CargoExtensionProtocol.maxFacets { break }
        }
        return CargoDestinationPageRequest(
            destinationID: CargoExtensionProtocol.sanitizeText(destinationID, maxLength: 160),
            collectionID: CargoExtensionProtocol.sanitizeText(collectionID, maxLength: 128),
            facets: cleanFacets,
            sort: CargoExtensionProtocol.sanitizeText(sort, maxLength: 64),
            query: CargoExtensionProtocol.sanitizeText(query, maxLength: 200) ?? "",
            cursor: CargoExtensionProtocol.sanitizeText(cursor, maxLength: 256)
        )
    }
}

// MARK: - Structured page sections and primitives

public struct CargoDestinationBreadcrumb: Codable, Equatable, Identifiable, Sendable {
    public let collectionID: String?
    public let title: String

    public var id: String { collectionID ?? "__root__" }

    public init(collectionID: String? = nil, title: String) {
        self.collectionID = collectionID
        self.title = title
    }
}

public enum CargoDestinationShelfLayout: String, Codable, Equatable, Sendable {
    case poster
    case landscape
    case ranked
    case live
    case editorial
}

public enum CargoDestinationTargetKind: String, Codable, Equatable, Sendable {
    case video
    case title
    case collection
    case channel
}

public struct CargoDestinationTarget: Codable, Equatable, Sendable {
    public let kind: CargoDestinationTargetKind
    public let sourceID: String?
    public let extensionID: String?
    public let id: String
    public let collectionID: String?
    public let channelID: String?

    public init(
        kind: CargoDestinationTargetKind,
        sourceID: String? = nil,
        extensionID: String? = nil,
        id: String,
        collectionID: String? = nil,
        channelID: String? = nil
    ) {
        self.kind = kind
        self.sourceID = sourceID
        self.extensionID = extensionID
        self.id = id
        self.collectionID = collectionID
        self.channelID = channelID
    }
}

public struct CargoDestinationTile: Codable, Equatable, Identifiable, Sendable {
    public let title: String
    public let subtitle: String?
    public let symbol: String?
    public let imageURL: String?
    public let collectionID: String

    public var id: String { collectionID }

    public init(
        title: String,
        subtitle: String? = nil,
        symbol: String? = nil,
        imageURL: String? = nil,
        collectionID: String
    ) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.imageURL = imageURL
        self.collectionID = collectionID
    }

    public func sanitized() -> CargoDestinationTile? {
        let cleanCID = collectionID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanCID.isEmpty, cleanCID.count <= 128,
              let cleanTitle = CargoExtensionProtocol.sanitizeText(title, maxLength: 100) else {
            return nil
        }
        return CargoDestinationTile(
            title: cleanTitle,
            subtitle: CargoExtensionProtocol.sanitizeText(subtitle, maxLength: 140),
            symbol: CargoExtensionDestination.sanitizeSymbol(symbol),
            imageURL: CargoExtensionProtocol.sanitizePublicHTTPSURL(imageURL),
            collectionID: cleanCID
        )
    }
}

public struct CargoDestinationChannelItem: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let subtitle: String?
    public let thumbnailURL: String?
    public let sourceID: String?
    public let extensionID: String?

    public init(
        id: String,
        name: String,
        subtitle: String? = nil,
        thumbnailURL: String? = nil,
        sourceID: String? = nil,
        extensionID: String? = nil
    ) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.thumbnailURL = thumbnailURL
        self.sourceID = sourceID
        self.extensionID = extensionID
    }

    public func sanitized() -> CargoDestinationChannelItem? {
        let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CargoExtensionProtocol.isValidIdentifier(cleanID),
              let cleanName = CargoExtensionProtocol.sanitizeText(name, maxLength: 100) else {
            return nil
        }
        return CargoDestinationChannelItem(
            id: cleanID,
            name: cleanName,
            subtitle: CargoExtensionProtocol.sanitizeText(subtitle, maxLength: 160),
            thumbnailURL: CargoExtensionProtocol.sanitizePublicHTTPSURL(thumbnailURL),
            sourceID: sourceID.flatMap { CargoExtensionProtocol.isValidIdentifier($0) ? $0 : nil },
            extensionID: extensionID.flatMap { CargoExtensionProtocol.isValidIdentifier($0) ? $0 : nil }
        )
    }
}

public struct CargoDestinationItem: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let imageURL: String?
    public let badge: String?
    public let isLive: Bool
    public let isWatched: Bool
    public let hit: CargoIMDbLiteSearchHit?
    public let videoHit: CargoSearchHit?
    public let catalogItem: CargoExtensionCatalogItem?
    public let videoItem: CargoExtensionVideoItem?
    public let target: CargoDestinationTarget?

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        imageURL: String? = nil,
        badge: String? = nil,
        isLive: Bool = false,
        isWatched: Bool = false,
        hit: CargoIMDbLiteSearchHit? = nil,
        videoHit: CargoSearchHit? = nil,
        catalogItem: CargoExtensionCatalogItem? = nil,
        videoItem: CargoExtensionVideoItem? = nil,
        target: CargoDestinationTarget? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.imageURL = imageURL
        self.badge = badge
        self.isLive = isLive
        self.isWatched = isWatched
        self.hit = hit
        self.videoHit = videoHit
        self.catalogItem = catalogItem
        self.videoItem = videoItem
        self.target = target
    }

    public init(hit: CargoIMDbLiteSearchHit, badge: String? = nil, isWatched: Bool = false) {
        self.init(
            id: hit.rowKey,
            title: hit.title,
            subtitle: [hit.year.map(String.init), hit.episodeLabel, hit.newSeasonLabel].compactMap { $0 }.joined(separator: " · "),
            imageURL: CargoExtensionProtocol.sanitizePublicHTTPSURL(hit.stillURL ?? hit.posterURL),
            badge: badge,
            isLive: false,
            isWatched: isWatched,
            hit: hit
        )
    }

    public init(videoHit: CargoSearchHit, badge: String? = nil, isWatched: Bool = false) {
        let row = CargoYouTubeResultRow(hit: videoHit)
        self.init(
            id: videoHit.id,
            title: videoHit.title,
            subtitle: row?.detailLine,
            imageURL: CargoExtensionProtocol.sanitizePublicHTTPSURL(videoHit.artworkURL),
            badge: badge,
            isLive: videoHit.isLive == true,
            isWatched: isWatched,
            videoHit: videoHit
        )
    }

    public var row: CargoYouTubeResultRow? {
        videoHit.flatMap { CargoYouTubeResultRow(hit: $0) }
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, subtitle, imageURL, badge, isLive, isWatched
        case hit, videoHit, catalogItem, videoItem, target
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        imageURL = try c.decodeIfPresent(String.self, forKey: .imageURL)
        badge = try c.decodeIfPresent(String.self, forKey: .badge)
        isLive = try c.decodeIfPresent(Bool.self, forKey: .isLive) ?? false
        isWatched = try c.decodeIfPresent(Bool.self, forKey: .isWatched) ?? false
        hit = try c.decodeIfPresent(CargoIMDbLiteSearchHit.self, forKey: .hit)
        videoHit = try c.decodeIfPresent(CargoSearchHit.self, forKey: .videoHit)
        catalogItem = try c.decodeIfPresent(CargoExtensionCatalogItem.self, forKey: .catalogItem)
        videoItem = try c.decodeIfPresent(CargoExtensionVideoItem.self, forKey: .videoItem)
        target = try c.decodeIfPresent(CargoDestinationTarget.self, forKey: .target)
    }

    public func sanitized() -> CargoDestinationItem? {
        guard let cleanID = CargoExtensionProtocol.sanitizeText(id, maxLength: 200),
              let cleanTitle = CargoExtensionProtocol.sanitizeText(title, maxLength: 300) else {
            return nil
        }
        return CargoDestinationItem(
            id: cleanID,
            title: cleanTitle,
            subtitle: CargoExtensionProtocol.sanitizeText(subtitle, maxLength: 240),
            imageURL: CargoExtensionProtocol.sanitizePublicHTTPSURL(imageURL),
            badge: CargoExtensionProtocol.sanitizeText(badge, maxLength: 40),
            isLive: isLive,
            isWatched: isWatched,
            hit: hit,
            videoHit: videoHit,
            catalogItem: catalogItem,
            videoItem: videoItem?.sanitized(),
            target: target
        )
    }
}

public enum CargoDestinationSectionType: String, Codable, Equatable, Sendable {
    case hero
    case tiles
    case shelf
    case channels
    case grid
}

public struct CargoDestinationSection: Codable, Equatable, Identifiable, Sendable {
    public let type: CargoDestinationSectionType
    public let id: String
    public let title: String?
    public let subtitle: String?
    public let backdropURL: String?
    public let target: CargoDestinationTarget?
    public let heroItem: CargoDestinationItem?
    public let layout: CargoDestinationShelfLayout?
    public let seeAllCollectionID: String?
    public let tiles: [CargoDestinationTile]
    public let channels: [CargoDestinationChannelItem]
    public let items: [CargoDestinationItem]
    public let nextCursor: String?
    public let hasMore: Bool

    public init(
        type: CargoDestinationSectionType,
        id: String,
        title: String? = nil,
        subtitle: String? = nil,
        backdropURL: String? = nil,
        target: CargoDestinationTarget? = nil,
        heroItem: CargoDestinationItem? = nil,
        layout: CargoDestinationShelfLayout? = nil,
        seeAllCollectionID: String? = nil,
        tiles: [CargoDestinationTile] = [],
        channels: [CargoDestinationChannelItem] = [],
        items: [CargoDestinationItem] = [],
        nextCursor: String? = nil,
        hasMore: Bool = false
    ) {
        self.type = type
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.backdropURL = backdropURL
        self.target = target
        self.heroItem = heroItem
        self.layout = layout
        self.seeAllCollectionID = seeAllCollectionID
        self.tiles = tiles
        self.channels = channels
        self.items = items
        self.nextCursor = nextCursor
        self.hasMore = hasMore
    }

    private enum CodingKeys: String, CodingKey {
        case type, id, title, subtitle, backdropURL, target, heroItem
        case layout, seeAllCollectionID, tiles, channels, items, nextCursor, hasMore
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(CargoDestinationSectionType.self, forKey: .type)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        backdropURL = try c.decodeIfPresent(String.self, forKey: .backdropURL)
        target = try c.decodeIfPresent(CargoDestinationTarget.self, forKey: .target)
        heroItem = try c.decodeIfPresent(CargoDestinationItem.self, forKey: .heroItem)
        let rawLayout = try c.decodeIfPresent(String.self, forKey: .layout)
        layout = rawLayout.flatMap(CargoDestinationShelfLayout.init(rawValue:))
        seeAllCollectionID = try c.decodeIfPresent(String.self, forKey: .seeAllCollectionID)
        tiles = try c.decodeIfPresent([CargoDestinationTile].self, forKey: .tiles) ?? []
        channels = try c.decodeIfPresent([CargoDestinationChannelItem].self, forKey: .channels) ?? []
        items = try c.decodeIfPresent([CargoDestinationItem].self, forKey: .items) ?? []
        nextCursor = try c.decodeIfPresent(String.self, forKey: .nextCursor)
        hasMore = try c.decodeIfPresent(Bool.self, forKey: .hasMore) ?? false
    }

    public func sanitized() -> CargoDestinationSection? {
        let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty, cleanID.count <= 128 else { return nil }
        let cleanTiles = Array(tiles.compactMap { $0.sanitized() }.prefix(CargoExtensionProtocol.maxSectionItems))
        let cleanChannels = Array(channels.compactMap { $0.sanitized() }.prefix(CargoExtensionProtocol.maxSectionItems))
        let cleanItems = Array(items.compactMap { $0.sanitized() }.prefix(CargoExtensionProtocol.maxSectionItems))
        return CargoDestinationSection(
            type: type,
            id: cleanID,
            title: CargoExtensionProtocol.sanitizeText(title, maxLength: 160),
            subtitle: CargoExtensionProtocol.sanitizeText(subtitle, maxLength: 300),
            backdropURL: CargoExtensionProtocol.sanitizePublicHTTPSURL(backdropURL),
            target: target,
            heroItem: heroItem?.sanitized(),
            layout: layout,
            seeAllCollectionID: CargoExtensionProtocol.sanitizeText(seeAllCollectionID, maxLength: 128),
            tiles: cleanTiles,
            channels: cleanChannels,
            items: cleanItems,
            nextCursor: CargoExtensionProtocol.sanitizeText(nextCursor, maxLength: 256),
            hasMore: hasMore
        )
    }
}

public struct CargoDestinationPage: Codable, Equatable, Sendable {
    public var destination: CargoDestinationSummary?
    public let title: String
    public let subtitle: String?
    public let breadcrumbs: [CargoDestinationBreadcrumb]
    public let sections: [CargoDestinationSection]

    public init(
        destination: CargoDestinationSummary? = nil,
        title: String,
        subtitle: String? = nil,
        breadcrumbs: [CargoDestinationBreadcrumb] = [],
        sections: [CargoDestinationSection]
    ) {
        self.destination = destination
        self.title = title
        self.subtitle = subtitle
        self.breadcrumbs = breadcrumbs
        self.sections = sections
    }

    private enum CodingKeys: String, CodingKey {
        case destination, title, subtitle, breadcrumbs, sections
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        destination = try c.decodeIfPresent(CargoDestinationSummary.self, forKey: .destination)
        title = try c.decode(String.self, forKey: .title)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        breadcrumbs = try c.decodeIfPresent([CargoDestinationBreadcrumb].self, forKey: .breadcrumbs) ?? []
        sections = try c.decodeIfPresent([CargoDestinationSection].self, forKey: .sections) ?? []
    }

    public func sanitized() -> CargoDestinationPage {
        let cleanTitle = CargoExtensionProtocol.sanitizeText(title, maxLength: 160) ?? "Destination"
        let cleanSubtitle = CargoExtensionProtocol.sanitizeText(subtitle, maxLength: 240)
        var seenSections = Set<String>()
        var cleanSections: [CargoDestinationSection] = []
        for section in sections {
            guard let clean = section.sanitized(),
                  seenSections.insert(clean.id).inserted else { continue }
            cleanSections.append(clean)
            if cleanSections.count == CargoExtensionProtocol.maxSections { break }
        }
        return CargoDestinationPage(
            destination: destination,
            title: cleanTitle,
            subtitle: cleanSubtitle,
            breadcrumbs: Array(breadcrumbs.prefix(8)),
            sections: cleanSections
        )
    }

    /// Selects one item (preferring unwatched playable/title entries) for the Surprise action.
    public func surpriseItem(
        random: (Int) -> Int = { Int.random(in: 0..<max(1, $0)) }
    ) -> CargoDestinationItem? {
        var all: [CargoDestinationItem] = []
        var seen = Set<String>()
        for section in sections {
            if let hero = section.heroItem, hero.hit != nil || hero.videoHit != nil {
                if seen.insert(hero.id).inserted { all.append(hero) }
            }
            for item in section.items where item.hit != nil || item.videoHit != nil {
                if seen.insert(item.id).inserted { all.append(item) }
            }
        }
        guard !all.isEmpty else { return nil }
        let unwatched = all.filter { !$0.isWatched }
        let pool = unwatched.isEmpty ? all : unwatched
        let index = min(max(0, random(pool.count)), pool.count - 1)
        return pool[index]
    }
}

// MARK: - Snapshot & API helpers

extension CargoRemoteSnapshot {
    public var extensionDestinations: [CargoDestinationSummary] {
        Self.extensionDestinations(extensions ?? [])
    }

    public static func extensionDestinations(
        _ extensions: [CargoRemoteExtensionSummary]
    ) -> [CargoDestinationSummary] {
        extensions.filter { $0.enabled && $0.online }.flatMap { summary in
            summary.destinations.map {
                CargoDestinationSummary(
                    extensionID: summary.id,
                    extensionName: summary.name,
                    destination: $0
                )
            }
        }
    }
}

extension CargoRemoteAPIClient {
    public func discoverDestinations() async throws -> CargoDestinationListResponse {
        try await get("v1/discover/destinations")
    }

    public func discoverDestination(
        _ request: CargoDestinationPageRequest
    ) async throws -> CargoDestinationPage {
        guard let id = request.destinationID, !id.isEmpty else { throw ClientError.invalidRequest }
        return try await post("v1/discover/destination", body: request, timeout: 25)
    }

    public func extensionDestination(
        extensionID: String,
        destinationID: String,
        request: CargoDestinationPageRequest = CargoDestinationPageRequest()
    ) async throws -> CargoDestinationPage {
        guard CargoExtensionProtocol.isValidIdentifier(extensionID),
              CargoExtensionProtocol.isValidIdentifier(destinationID) else {
            throw ClientError.invalidRequest
        }
        return try await post(
            "v1/extensions/\(extensionID)/destinations/\(destinationID)",
            body: request,
            timeout: 25
        )
    }
}
