import Foundation

// Additive videoSources capability for cargo.ext.v1 (ADR 0004, #450).
// Resolved stream URLs and upstream request headers stay on the resident and are never exposed
// to remote clients or CLI callers.

// MARK: - Capability declaration

public struct CargoExtensionVideoSource: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let supportsSearch: Bool
    public let supportsChannels: Bool
    public let supportsStream: Bool
    public let supportsDownload: Bool
    public let supportsLive: Bool
    public let defaultMinDurationSeconds: Int?
    public let allowBackCatalog: Bool

    public init(
        id: String,
        name: String,
        supportsSearch: Bool = false,
        supportsChannels: Bool = false,
        supportsStream: Bool = false,
        supportsDownload: Bool = false,
        supportsLive: Bool = false,
        defaultMinDurationSeconds: Int? = nil,
        allowBackCatalog: Bool = false
    ) {
        self.id = id
        self.name = name
        self.supportsSearch = supportsSearch
        self.supportsChannels = supportsChannels
        self.supportsStream = supportsStream
        self.supportsDownload = supportsDownload
        self.supportsLive = supportsLive
        self.defaultMinDurationSeconds = defaultMinDurationSeconds.flatMap { $0 > 0 ? $0 : nil }
        self.allowBackCatalog = allowBackCatalog
    }

    private enum CodingKeys: String, CodingKey {
        case id, name
        case supportsSearch, supportsChannels, supportsStream, supportsDownload, supportsLive
        case defaultMinDurationSeconds, allowBackCatalog
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(String.self, forKey: .id),
            name: try c.decode(String.self, forKey: .name),
            supportsSearch: try c.decodeIfPresent(Bool.self, forKey: .supportsSearch) ?? false,
            supportsChannels: try c.decodeIfPresent(Bool.self, forKey: .supportsChannels) ?? false,
            supportsStream: try c.decodeIfPresent(Bool.self, forKey: .supportsStream) ?? false,
            supportsDownload: try c.decodeIfPresent(Bool.self, forKey: .supportsDownload) ?? false,
            supportsLive: try c.decodeIfPresent(Bool.self, forKey: .supportsLive) ?? false,
            defaultMinDurationSeconds: try c.decodeIfPresent(Int.self, forKey: .defaultMinDurationSeconds),
            allowBackCatalog: try c.decodeIfPresent(Bool.self, forKey: .allowBackCatalog) ?? false
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(supportsSearch, forKey: .supportsSearch)
        try c.encode(supportsChannels, forKey: .supportsChannels)
        try c.encode(supportsStream, forKey: .supportsStream)
        try c.encode(supportsDownload, forKey: .supportsDownload)
        try c.encode(supportsLive, forKey: .supportsLive)
        try c.encodeIfPresent(defaultMinDurationSeconds, forKey: .defaultMinDurationSeconds)
        try c.encode(allowBackCatalog, forKey: .allowBackCatalog)
    }
}

// MARK: - Feed, search, and channel DTOs

public enum CargoExtensionVideoSourceKind: String, Codable, Equatable, Sendable {
    case feed
    case search
    case channel
}

public struct CargoExtensionVideoItem: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let channelID: String?
    public let channelName: String?
    public let publishedAt: Date?
    public let durationSeconds: Int?
    public let thumbnailURL: String?
    public let description: String?
    public let viewCount: Int?
    public let isLive: Bool
    public let sourceKind: CargoExtensionVideoSourceKind?
    public let evergreen: Bool
    public let captionsLanguages: [String]
    public let externalURL: String?

    public init(
        id: String,
        title: String,
        channelID: String? = nil,
        channelName: String? = nil,
        publishedAt: Date? = nil,
        durationSeconds: Int? = nil,
        thumbnailURL: String? = nil,
        description: String? = nil,
        viewCount: Int? = nil,
        isLive: Bool = false,
        sourceKind: CargoExtensionVideoSourceKind? = nil,
        evergreen: Bool = false,
        captionsLanguages: [String] = [],
        externalURL: String? = nil
    ) {
        self.id = id
        self.title = title
        self.channelID = channelID
        self.channelName = channelName
        self.publishedAt = publishedAt
        self.durationSeconds = durationSeconds.flatMap { $0 > 0 ? $0 : nil }
        self.thumbnailURL = thumbnailURL
        self.description = description
        self.viewCount = viewCount.flatMap { $0 >= 0 ? $0 : nil }
        self.isLive = isLive
        self.sourceKind = sourceKind
        self.evergreen = evergreen
        self.captionsLanguages = captionsLanguages
        self.externalURL = externalURL
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, channelID, channelName, publishedAt, durationSeconds
        case thumbnailURL, description, viewCount, isLive, sourceKind, evergreen
        case captionsLanguages, externalURL
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        let title = try c.decode(String.self, forKey: .title)
        let channelID = try c.decodeIfPresent(String.self, forKey: .channelID)
        let channelName = try c.decodeIfPresent(String.self, forKey: .channelName)
        let publishedAt = try? c.decodeIfPresent(Date.self, forKey: .publishedAt)
        let durationSeconds = try c.decodeIfPresent(Int.self, forKey: .durationSeconds)
        let thumbnailURL = try c.decodeIfPresent(String.self, forKey: .thumbnailURL)
        let description = try c.decodeIfPresent(String.self, forKey: .description)
        let viewCount = try c.decodeIfPresent(Int.self, forKey: .viewCount)
        let isLive = try c.decodeIfPresent(Bool.self, forKey: .isLive) ?? false
        let sourceKind = try? c.decodeIfPresent(CargoExtensionVideoSourceKind.self, forKey: .sourceKind)
        let evergreen = try c.decodeIfPresent(Bool.self, forKey: .evergreen) ?? false
        let captionsLanguages = try c.decodeIfPresent([String].self, forKey: .captionsLanguages) ?? []
        let externalURL = try c.decodeIfPresent(String.self, forKey: .externalURL)
        self.init(
            id: id,
            title: title,
            channelID: channelID,
            channelName: channelName,
            publishedAt: publishedAt,
            durationSeconds: durationSeconds,
            thumbnailURL: thumbnailURL,
            description: description,
            viewCount: viewCount,
            isLive: isLive,
            sourceKind: sourceKind,
            evergreen: evergreen,
            captionsLanguages: captionsLanguages,
            externalURL: externalURL
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(channelID, forKey: .channelID)
        try c.encodeIfPresent(channelName, forKey: .channelName)
        try c.encodeIfPresent(publishedAt, forKey: .publishedAt)
        try c.encodeIfPresent(durationSeconds, forKey: .durationSeconds)
        try c.encodeIfPresent(thumbnailURL, forKey: .thumbnailURL)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encodeIfPresent(viewCount, forKey: .viewCount)
        if isLive { try c.encode(true, forKey: .isLive) }
        try c.encodeIfPresent(sourceKind, forKey: .sourceKind)
        if evergreen { try c.encode(true, forKey: .evergreen) }
        if !captionsLanguages.isEmpty { try c.encode(captionsLanguages, forKey: .captionsLanguages) }
        try c.encodeIfPresent(externalURL, forKey: .externalURL)
    }

    public func sanitized() -> CargoExtensionVideoItem? {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CargoExtensionProtocol.isValidIdentifier(trimmedID),
              let cleanTitle = CargoExtensionProtocol.sanitizeText(title, maxLength: 300) else {
            return nil
        }
        let cleanChannelID = channelID.flatMap { raw -> String? in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return CargoExtensionProtocol.isValidIdentifier(trimmed) ? trimmed : nil
        }
        var uniqueLanguages: [String] = []
        for raw in captionsLanguages {
            guard let clean = CargoExtensionProtocol.sanitizeText(raw, maxLength: 32)?.lowercased(),
                  !uniqueLanguages.contains(clean) else { continue }
            uniqueLanguages.append(clean)
            if uniqueLanguages.count == CargoExtensionProtocol.maxCaptions { break }
        }
        return CargoExtensionVideoItem(
            id: trimmedID,
            title: cleanTitle,
            channelID: cleanChannelID,
            channelName: CargoExtensionProtocol.sanitizeText(channelName, maxLength: 120),
            publishedAt: publishedAt,
            durationSeconds: durationSeconds,
            thumbnailURL: CargoExtensionProtocol.sanitizePublicHTTPSURL(thumbnailURL),
            description: CargoExtensionProtocol.sanitizeText(description, maxLength: 1000),
            viewCount: viewCount,
            isLive: isLive,
            sourceKind: sourceKind,
            evergreen: evergreen,
            captionsLanguages: uniqueLanguages,
            externalURL: CargoExtensionProtocol.sanitizePublicHTTPSURL(externalURL)
        )
    }

    public func searchHit(extensionID: String, sourceID: String) -> CargoSearchHit {
        CargoSearchHit(
            sourceID: "ext:\(extensionID):\(sourceID)",
            title: title,
            artworkURL: thumbnailURL,
            ref: .extensionVideo(extensionID: extensionID, sourceID: sourceID, id: id),
            channel: channelName,
            durationSeconds: durationSeconds,
            publishedAt: publishedAt.map { CargoDiscoverCandidate.isoText($0) },
            isLive: isLive ? true : nil
        )
    }

    public func resultRow(extensionID: String, sourceID: String, now: Date = Date()) -> CargoYouTubeResultRow? {
        CargoYouTubeResultRow(hit: searchHit(extensionID: extensionID, sourceID: sourceID), now: now)
    }
}

public struct CargoExtensionVideoFeedRequest: Codable, Equatable, Sendable {
    public let cursor: String?
    public let limit: Int

    public init(cursor: String? = nil, limit: Int = 40) {
        self.cursor = CargoExtensionProtocol.sanitizeText(cursor, maxLength: 256)
        self.limit = min(max(1, limit), CargoExtensionProtocol.maxVideoItems)
    }

    private enum CodingKeys: String, CodingKey {
        case cursor, limit
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            cursor: try c.decodeIfPresent(String.self, forKey: .cursor),
            limit: try c.decodeIfPresent(Int.self, forKey: .limit) ?? 40
        )
    }
}

public struct CargoExtensionVideoFeedResponse: Codable, Equatable, Sendable {
    public let items: [CargoExtensionVideoItem]
    public let nextCursor: String?
    public let hasMore: Bool
    public let cacheSeconds: Int?

    public init(
        items: [CargoExtensionVideoItem],
        nextCursor: String? = nil,
        hasMore: Bool = false,
        cacheSeconds: Int? = nil
    ) {
        self.items = Array(items.prefix(CargoExtensionProtocol.maxVideoItems))
        self.nextCursor = CargoExtensionProtocol.sanitizeText(nextCursor, maxLength: 256)
        self.hasMore = hasMore
        self.cacheSeconds = cacheSeconds.map { min(max($0, 0), 86_400) }
    }

    private enum CodingKeys: String, CodingKey {
        case items, nextCursor, hasMore, cacheSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedItems = try Self.decodeLossyItems(from: c, forKey: .items)
        let nextCursor = try c.decodeIfPresent(String.self, forKey: .nextCursor)
        let hasMore = try c.decodeIfPresent(Bool.self, forKey: .hasMore) ?? false
        let cacheSeconds = try c.decodeIfPresent(Int.self, forKey: .cacheSeconds)
        self.init(items: decodedItems, nextCursor: nextCursor, hasMore: hasMore, cacheSeconds: cacheSeconds)
    }

    public func sanitized() -> CargoExtensionVideoFeedResponse {
        var seen = Set<String>()
        var cleaned: [CargoExtensionVideoItem] = []
        for item in items {
            guard let clean = item.sanitized(), seen.insert(clean.id).inserted else { continue }
            cleaned.append(clean)
            if cleaned.count == CargoExtensionProtocol.maxVideoItems { break }
        }
        return CargoExtensionVideoFeedResponse(
            items: cleaned,
            nextCursor: nextCursor,
            hasMore: hasMore,
            cacheSeconds: cacheSeconds
        )
    }

    fileprivate static func decodeLossyItems<K: CodingKey>(
        from container: KeyedDecodingContainer<K>,
        forKey key: K
    ) throws -> [CargoExtensionVideoItem] {
        (try container.decodeIfPresent([CargoLossyVideoItem].self, forKey: key) ?? []).compactMap(\.value)
    }
}

public typealias CargoExtensionVideoSearchResponse = CargoExtensionVideoFeedResponse

public struct CargoExtensionVideoSearchRequest: Codable, Equatable, Sendable {
    public let query: String
    public let cursor: String?
    public let limit: Int

    public init(query: String, cursor: String? = nil, limit: Int = 25) {
        self.query = CargoExtensionProtocol.sanitizeText(query, maxLength: 200) ?? ""
        self.cursor = CargoExtensionProtocol.sanitizeText(cursor, maxLength: 256)
        self.limit = min(max(1, limit), CargoExtensionProtocol.maxVideoItems)
    }

    private enum CodingKeys: String, CodingKey {
        case query, cursor, limit
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            query: try c.decode(String.self, forKey: .query),
            cursor: try c.decodeIfPresent(String.self, forKey: .cursor),
            limit: try c.decodeIfPresent(Int.self, forKey: .limit) ?? 25
        )
    }
}

public struct CargoExtensionVideoChannelRequest: Codable, Equatable, Sendable {
    public let channelID: String
    public let cursor: String?
    public let limit: Int

    public init(channelID: String, cursor: String? = nil, limit: Int = 40) {
        self.channelID = CargoExtensionProtocol.sanitizeText(channelID, maxLength: 128) ?? ""
        self.cursor = CargoExtensionProtocol.sanitizeText(cursor, maxLength: 256)
        self.limit = min(max(1, limit), CargoExtensionProtocol.maxVideoItems)
    }

    private enum CodingKeys: String, CodingKey {
        case channelID, cursor, limit
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            channelID: try c.decode(String.self, forKey: .channelID),
            cursor: try c.decodeIfPresent(String.self, forKey: .cursor),
            limit: try c.decodeIfPresent(Int.self, forKey: .limit) ?? 40
        )
    }
}

public struct CargoExtensionVideoChannel: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let description: String?
    public let thumbnailURL: String?
    public let externalURL: String?

    public init(
        id: String,
        name: String,
        description: String? = nil,
        thumbnailURL: String? = nil,
        externalURL: String? = nil
    ) {
        self.id = id
        self.name = name
        self.description = description
        self.thumbnailURL = thumbnailURL
        self.externalURL = externalURL
    }

    public func sanitized() -> CargoExtensionVideoChannel? {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CargoExtensionProtocol.isValidIdentifier(trimmedID),
              let cleanName = CargoExtensionProtocol.sanitizeText(name, maxLength: 120) else {
            return nil
        }
        return CargoExtensionVideoChannel(
            id: trimmedID,
            name: cleanName,
            description: CargoExtensionProtocol.sanitizeText(description, maxLength: 1000),
            thumbnailURL: CargoExtensionProtocol.sanitizePublicHTTPSURL(thumbnailURL),
            externalURL: CargoExtensionProtocol.sanitizePublicHTTPSURL(externalURL)
        )
    }
}

public struct CargoExtensionVideoChannelResponse: Codable, Equatable, Sendable {
    public let channel: CargoExtensionVideoChannel?
    public let items: [CargoExtensionVideoItem]
    public let nextCursor: String?
    public let hasMore: Bool
    public let cacheSeconds: Int?

    public init(
        channel: CargoExtensionVideoChannel? = nil,
        items: [CargoExtensionVideoItem],
        nextCursor: String? = nil,
        hasMore: Bool = false,
        cacheSeconds: Int? = nil
    ) {
        self.channel = channel
        self.items = Array(items.prefix(CargoExtensionProtocol.maxVideoItems))
        self.nextCursor = CargoExtensionProtocol.sanitizeText(nextCursor, maxLength: 256)
        self.hasMore = hasMore
        self.cacheSeconds = cacheSeconds.map { min(max($0, 0), 86_400) }
    }

    private enum CodingKeys: String, CodingKey {
        case channel, items, nextCursor, hasMore, cacheSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let channel = try? c.decodeIfPresent(CargoExtensionVideoChannel.self, forKey: .channel)
        let decodedItems = try CargoExtensionVideoFeedResponse.decodeLossyItems(from: c, forKey: .items)
        let nextCursor = try c.decodeIfPresent(String.self, forKey: .nextCursor)
        let hasMore = try c.decodeIfPresent(Bool.self, forKey: .hasMore) ?? false
        let cacheSeconds = try c.decodeIfPresent(Int.self, forKey: .cacheSeconds)
        self.init(channel: channel, items: decodedItems, nextCursor: nextCursor, hasMore: hasMore, cacheSeconds: cacheSeconds)
    }

    public func sanitized() -> CargoExtensionVideoChannelResponse {
        var seen = Set<String>()
        var cleaned: [CargoExtensionVideoItem] = []
        for item in items {
            guard let clean = item.sanitized(), seen.insert(clean.id).inserted else { continue }
            cleaned.append(clean)
            if cleaned.count == CargoExtensionProtocol.maxVideoItems { break }
        }
        return CargoExtensionVideoChannelResponse(
            channel: channel?.sanitized(),
            items: cleaned,
            nextCursor: nextCursor,
            hasMore: hasMore,
            cacheSeconds: cacheSeconds
        )
    }
}

private struct CargoLossyVideoItem: Decodable {
    let value: CargoExtensionVideoItem?

    init(from decoder: Decoder) throws {
        value = try? decoder.singleValueContainer().decode(CargoExtensionVideoItem.self)
    }
}

// MARK: - Stream resolution (resident-only; never exposed to clients)

public struct CargoExtensionVideoResolveRequest: Codable, Equatable, Sendable {
    public let id: String

    public init(id: String) {
        self.id = id
    }
}

public enum CargoExtensionVideoFormat: String, Codable, Equatable, Sendable {
    case hls
    case mp4
    case webm
}

public struct CargoExtensionVideoCaption: Codable, Equatable, Sendable {
    public let language: String
    public let label: String?
    public let url: String

    public init(language: String, label: String? = nil, url: String) {
        self.language = language
        self.label = label
        self.url = url
    }

    public func sanitized() -> CargoExtensionVideoCaption? {
        guard let cleanLang = CargoExtensionProtocol.sanitizeText(language, maxLength: 32),
              let cleanURL = CargoExtensionProtocol.sanitizePublicHTTPSURL(url) else {
            return nil
        }
        return CargoExtensionVideoCaption(
            language: cleanLang,
            label: CargoExtensionProtocol.sanitizeText(label, maxLength: 80),
            url: cleanURL
        )
    }
}

public struct CargoExtensionVideoSkipSegment: Codable, Equatable, Sendable {
    public let startSeconds: Double
    public let endSeconds: Double
    public let kind: String?

    public init(startSeconds: Double, endSeconds: Double, kind: String? = nil) {
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.kind = kind
    }

    public func sanitized() -> CargoExtensionVideoSkipSegment? {
        guard startSeconds.isFinite, endSeconds.isFinite,
              startSeconds >= 0, endSeconds > startSeconds else {
            return nil
        }
        return CargoExtensionVideoSkipSegment(
            startSeconds: startSeconds,
            endSeconds: endSeconds,
            kind: CargoExtensionProtocol.sanitizeText(kind, maxLength: 40)
        )
    }
}

public struct CargoExtensionVideoResolveResponse: Codable, Equatable, Sendable {
    public let videoURL: String
    public let audioURL: String?
    public let headers: [String: String]
    public let format: CargoExtensionVideoFormat
    public let isLive: Bool
    public let durationSeconds: Int?
    public let captions: [CargoExtensionVideoCaption]
    public let skipSegments: [CargoExtensionVideoSkipSegment]

    public init(
        videoURL: String,
        audioURL: String? = nil,
        headers: [String: String] = [:],
        format: CargoExtensionVideoFormat,
        isLive: Bool = false,
        durationSeconds: Int? = nil,
        captions: [CargoExtensionVideoCaption] = [],
        skipSegments: [CargoExtensionVideoSkipSegment] = []
    ) {
        self.videoURL = videoURL
        self.audioURL = audioURL
        self.headers = headers
        self.format = format
        self.isLive = isLive
        self.durationSeconds = durationSeconds.flatMap { $0 > 0 ? $0 : nil }
        self.captions = captions
        self.skipSegments = skipSegments
    }

    private enum CodingKeys: String, CodingKey {
        case videoURL, audioURL, headers, format, isLive, durationSeconds, captions, skipSegments
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            videoURL: try c.decode(String.self, forKey: .videoURL),
            audioURL: try c.decodeIfPresent(String.self, forKey: .audioURL),
            headers: try c.decodeIfPresent([String: String].self, forKey: .headers) ?? [:],
            format: try c.decode(CargoExtensionVideoFormat.self, forKey: .format),
            isLive: try c.decodeIfPresent(Bool.self, forKey: .isLive) ?? false,
            durationSeconds: try c.decodeIfPresent(Int.self, forKey: .durationSeconds),
            captions: try c.decodeIfPresent([CargoExtensionVideoCaption].self, forKey: .captions) ?? [],
            skipSegments: try c.decodeIfPresent([CargoExtensionVideoSkipSegment].self, forKey: .skipSegments) ?? []
        )
    }

    /// Rejects insecure or non-public stream URLs and drops headers outside the User-Agent/Referer allowlist.
    public func sanitized() -> CargoExtensionVideoResolveResponse? {
        guard let cleanVideoURL = CargoExtensionProtocol.sanitizePublicHTTPSURL(videoURL) else {
            return nil
        }
        var cleanAudioURL: String?
        if let rawAudio = audioURL?.trimmingCharacters(in: .whitespacesAndNewlines), !rawAudio.isEmpty {
            guard let validatedAudio = CargoExtensionProtocol.sanitizePublicHTTPSURL(rawAudio) else {
                return nil
            }
            cleanAudioURL = validatedAudio
        }
        var cleanHeaders: [String: String] = [:]
        for (key, value) in headers {
            let canonical = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard CargoExtensionProtocol.allowedStreamHeaderNames.contains(canonical) else { continue }
            guard let cleanValue = Self.sanitizeHeaderValue(value) else { continue }
            let outputKey = canonical == "user-agent" ? "User-Agent" : "Referer"
            cleanHeaders[outputKey] = cleanValue
        }
        let cleanCaptions = Array(captions.compactMap { $0.sanitized() }.prefix(CargoExtensionProtocol.maxCaptions))
        let cleanSegments = Array(skipSegments.compactMap { $0.sanitized() }.prefix(CargoExtensionProtocol.maxSkipSegments))
        return CargoExtensionVideoResolveResponse(
            videoURL: cleanVideoURL,
            audioURL: cleanAudioURL,
            headers: cleanHeaders,
            format: format,
            isLive: isLive,
            durationSeconds: durationSeconds,
            captions: cleanCaptions,
            skipSegments: cleanSegments
        )
    }

    private static func sanitizeHeaderValue(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.count <= 512,
              trimmed.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F }) else {
            return nil
        }
        return trimmed
    }
}

// MARK: - Client summary and API helpers

public struct CargoRemoteVideoSourceSummary: Codable, Equatable, Identifiable, Sendable {
    public let extensionID: String
    public let extensionName: String
    public let source: CargoExtensionVideoSource

    public var id: String { "\(extensionID):\(source.id)" }

    public init(extensionID: String, extensionName: String, source: CargoExtensionVideoSource) {
        self.extensionID = extensionID
        self.extensionName = extensionName
        self.source = source
    }
}

extension CargoRemoteSnapshot {
    /// Enabled online video sources declared by registered extensions.
    public var extensionVideoSources: [CargoRemoteVideoSourceSummary] {
        Self.extensionVideoSources(extensions ?? [])
    }

    /// True when either YouTube or at least one extension video source is ready.
    public var hasVideoDiscover: Bool {
        isYouTubeReady || !extensionVideoSources.isEmpty
    }

    public static func extensionVideoSources(
        _ extensions: [CargoRemoteExtensionSummary]
    ) -> [CargoRemoteVideoSourceSummary] {
        extensions.filter { $0.enabled && $0.online }.flatMap { summary in
            summary.videoSources.map {
                CargoRemoteVideoSourceSummary(
                    extensionID: summary.id,
                    extensionName: summary.name,
                    source: $0
                )
            }
        }
    }
}

extension CargoRemoteAPIClient {
    public func extensionVideoFeed(
        extensionID: String,
        sourceID: String,
        request: CargoExtensionVideoFeedRequest = CargoExtensionVideoFeedRequest()
    ) async throws -> CargoExtensionVideoFeedResponse {
        guard CargoExtensionProtocol.isValidIdentifier(extensionID),
              CargoExtensionProtocol.isValidIdentifier(sourceID) else { throw ClientError.invalidRequest }
        return try await post("v1/extensions/\(extensionID)/video/\(sourceID)/feed", body: request, timeout: 20)
    }

    public func extensionVideoSearch(
        extensionID: String,
        sourceID: String,
        request: CargoExtensionVideoSearchRequest
    ) async throws -> CargoExtensionVideoFeedResponse {
        guard CargoExtensionProtocol.isValidIdentifier(extensionID),
              CargoExtensionProtocol.isValidIdentifier(sourceID),
              !request.query.isEmpty else { throw ClientError.invalidRequest }
        return try await post("v1/extensions/\(extensionID)/video/\(sourceID)/search", body: request, timeout: 20)
    }

    public func extensionVideoChannel(
        extensionID: String,
        sourceID: String,
        request: CargoExtensionVideoChannelRequest
    ) async throws -> CargoExtensionVideoChannelResponse {
        guard CargoExtensionProtocol.isValidIdentifier(extensionID),
              CargoExtensionProtocol.isValidIdentifier(sourceID),
              !request.channelID.isEmpty else { throw ClientError.invalidRequest }
        return try await post("v1/extensions/\(extensionID)/video/\(sourceID)/channel", body: request, timeout: 20)
    }
}
