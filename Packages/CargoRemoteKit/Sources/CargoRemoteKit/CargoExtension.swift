import Foundation

// The cargo.ext.v1 protocol (docs/adr/0004-generalization-and-extensions.md). An extension is a
// local HTTP service beside the Mac resident. The resident speaks to it with the types below and
// serves clients only the sanitized summaries at the end of this file: never a URL or a token.

// MARK: - Protocol constants and validation

public enum CargoExtensionProtocol {
    public static let version = 1
    public static let headerName = "X-Cargo-Protocol"
    public static let maxResponseBytes = 2 * 1024 * 1024
    public static let defaultTimeoutSeconds: TimeInterval = 5
    public static let actionTimeoutSeconds: TimeInterval = 15
    public static let minPollIntervalSeconds = 5
    public static let maxPollIntervalSeconds = 300
    public static let maxCatalogs = 24
    public static let maxTitleActions = 16
    public static let maxBadges = 6
    public static let maxOptions = 200
    public static let maxJobs = 200

    private static let blockedOpenURLSchemes: Set<String> = [
        "javascript", "data", "file", "vbscript", "about", "blob"
    ]

    /// ASCII `[A-Za-z0-9._-]`, 1...128 chars, rejecting dot segments and `..` traversal.
    public static func isValidIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty, value.count <= 128,
              value != ".", value != "..", !value.contains("..") else {
            return false
        }
        return value.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 65 && scalar.value <= 90)
                || (scalar.value >= 97 && scalar.value <= 122)
                || (scalar.value >= 48 && scalar.value <= 57)
                || scalar == "." || scalar == "_" || scalar == "-"
        }
    }

    public static func sanitizeText(_ value: String?, maxLength: Int) -> String? {
        guard maxLength > 0, let raw = value else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed.count <= maxLength ? trimmed : String(trimmed.prefix(maxLength))
    }

    /// Accepts `https://`, `http://`, or app handoff URL schemes, blocking dangerous script/local schemes.
    public static func sanitizeOpenURL(_ value: String?) -> String? {
        guard let raw = value else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.count <= 2048,
              !trimmed.contains(where: \.isNewline),
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme.range(of: #"^[a-z][a-z0-9+.-]*$"#, options: .regularExpression) != nil,
              !blockedOpenURLSchemes.contains(scheme) else {
            return nil
        }
        if scheme == "http" || scheme == "https" {
            guard let host = url.host, !host.isEmpty,
                  url.user == nil, url.password == nil else {
                return nil
            }
        }
        return trimmed
    }

    static func resilientTitleKinds(from rawKinds: [String]) -> [CargoIMDbLiteMediaType] {
        var result: [CargoIMDbLiteMediaType] = []
        for raw in rawKinds {
            guard let kind = CargoIMDbLiteMediaType(rawValue: raw),
                  kind == .movie || kind == .tv,
                  !result.contains(kind) else { continue }
            result.append(kind)
        }
        return result
    }
}

/// Decodes one array element and keeps nil when it does not decode, so one bad entry from an
/// extension does not drop the whole list.
private struct CargoLossyElement<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? decoder.singleValueContainer().decode(Value.self)
    }
}

extension KeyedDecodingContainer {
    fileprivate func decodeLossyArray<Value: Decodable>(_ type: Value.Type, forKey key: Key) throws -> [Value] {
        (try decodeIfPresent([CargoLossyElement<Value>].self, forKey: key) ?? []).compactMap(\.value)
    }
}

// MARK: - Title identity bridge

public struct CargoExtensionTitleRef: Codable, Hashable, Sendable {
    public let mediaType: CargoIMDbLiteMediaType
    public let tmdbID: Int?
    public let imdbID: String?
    public let title: String?
    public let year: Int?
    public let season: Int?
    public let episode: Int?

    public init(
        mediaType: CargoIMDbLiteMediaType,
        tmdbID: Int? = nil,
        imdbID: String? = nil,
        title: String? = nil,
        year: Int? = nil,
        season: Int? = nil,
        episode: Int? = nil
    ) {
        self.mediaType = mediaType == .all ? .movie : mediaType
        self.tmdbID = tmdbID.flatMap { $0 > 0 ? $0 : nil }
        self.imdbID = CargoIMDbLiteKey.normalized(imdbID).flatMap { $0.hasPrefix("tt") ? $0 : nil }
        self.title = CargoExtensionProtocol.sanitizeText(title, maxLength: 300)
        self.year = year.flatMap { (1850...2200).contains($0) ? $0 : nil }
        self.season = season.flatMap { $0 > 0 ? $0 : nil }
        self.episode = episode.flatMap { $0 > 0 ? $0 : nil }
    }

    public init(ref: CargoTitleRef, title: String? = nil, year: Int? = nil) {
        self.init(
            mediaType: ref.mediaType,
            tmdbID: ref.tmdbID,
            imdbID: ref.imdbID,
            title: title,
            year: year,
            season: ref.season,
            episode: ref.episode
        )
    }

    public var titleRef: CargoTitleRef? {
        CargoTitleRef(
            mediaType: mediaType,
            tmdbID: tmdbID,
            imdbID: imdbID,
            season: season,
            episode: episode
        )
    }

    private enum CodingKeys: String, CodingKey {
        case mediaType, tmdbID, imdbID, title, year, season, episode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedType = try c.decode(CargoIMDbLiteMediaType.self, forKey: .mediaType)
        guard decodedType == .movie || decodedType == .tv else {
            throw DecodingError.dataCorruptedError(
                forKey: .mediaType,
                in: c,
                debugDescription: "Extension title mediaType must be movie or tv."
            )
        }
        self.init(
            mediaType: decodedType,
            tmdbID: try c.decodeIfPresent(Int.self, forKey: .tmdbID),
            imdbID: try c.decodeIfPresent(String.self, forKey: .imdbID),
            title: try c.decodeIfPresent(String.self, forKey: .title),
            year: try c.decodeIfPresent(Int.self, forKey: .year),
            season: try c.decodeIfPresent(Int.self, forKey: .season),
            episode: try c.decodeIfPresent(Int.self, forKey: .episode)
        )
    }
}

// MARK: - Manifest and capabilities

public struct CargoExtensionCatalog: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let kinds: [CargoIMDbLiteMediaType]

    public init(id: String, name: String, kinds: [CargoIMDbLiteMediaType]) {
        self.id = id
        self.name = name
        self.kinds = Self.normalizedKinds(kinds)
    }

    private static func normalizedKinds(_ kinds: [CargoIMDbLiteMediaType]) -> [CargoIMDbLiteMediaType] {
        var result: [CargoIMDbLiteMediaType] = []
        for kind in kinds where (kind == .movie || kind == .tv) && !result.contains(kind) {
            result.append(kind)
        }
        return result
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, kinds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        let rawKinds = try c.decodeIfPresent([String].self, forKey: .kinds) ?? []
        kinds = CargoExtensionProtocol.resilientTitleKinds(from: rawKinds)
    }
}

public enum CargoExtensionActionMode: String, Codable, Equatable, Sendable {
    case picker
    case immediate
}

public struct CargoExtensionTitleAction: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let label: String
    public let symbol: String?
    public let kinds: [CargoIMDbLiteMediaType]
    public let mode: CargoExtensionActionMode
    public let supportsSeasonScope: Bool
    public let supportsEpisodeScope: Bool

    public init(
        id: String,
        label: String,
        symbol: String? = nil,
        kinds: [CargoIMDbLiteMediaType],
        mode: CargoExtensionActionMode,
        supportsSeasonScope: Bool = false,
        supportsEpisodeScope: Bool = false
    ) {
        self.id = id
        self.label = label
        self.symbol = symbol
        var filteredKinds: [CargoIMDbLiteMediaType] = []
        for kind in kinds where (kind == .movie || kind == .tv) && !filteredKinds.contains(kind) {
            filteredKinds.append(kind)
        }
        self.kinds = filteredKinds
        self.mode = mode
        self.supportsSeasonScope = supportsSeasonScope
        self.supportsEpisodeScope = supportsEpisodeScope
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, symbol, kinds, mode, supportsSeasonScope, supportsEpisodeScope
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try c.decode(String.self, forKey: .label)
        symbol = try c.decodeIfPresent(String.self, forKey: .symbol)
        let rawKinds = try c.decodeIfPresent([String].self, forKey: .kinds) ?? []
        kinds = CargoExtensionProtocol.resilientTitleKinds(from: rawKinds)
        mode = try c.decode(CargoExtensionActionMode.self, forKey: .mode)
        supportsSeasonScope = try c.decodeIfPresent(Bool.self, forKey: .supportsSeasonScope) ?? false
        supportsEpisodeScope = try c.decodeIfPresent(Bool.self, forKey: .supportsEpisodeScope) ?? false
    }
}

public struct CargoExtensionJobsCapability: Codable, Equatable, Sendable {
    public let enabled: Bool
    public let pollIntervalSeconds: Int

    public init(enabled: Bool = false, pollIntervalSeconds: Int = 10) {
        self.enabled = enabled
        self.pollIntervalSeconds = min(
            max(pollIntervalSeconds, CargoExtensionProtocol.minPollIntervalSeconds),
            CargoExtensionProtocol.maxPollIntervalSeconds
        )
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, pollIntervalSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        let poll = try c.decodeIfPresent(Int.self, forKey: .pollIntervalSeconds) ?? 10
        self.init(enabled: enabled, pollIntervalSeconds: poll)
    }
}

public enum CargoExtensionHookEvent: String, Codable, CaseIterable, Equatable, Sendable {
    case libraryImported = "library.imported"
    case playbackStarted = "playback.started"
    case playbackPaused = "playback.paused"
    case playbackStopped = "playback.stopped"
    case playbackCompleted = "playback.completed"
    case watchlistAdded = "watchlist.added"
    case watchlistRemoved = "watchlist.removed"
}

public struct CargoExtensionCapabilities: Codable, Equatable, Sendable {
    public let catalogs: [CargoExtensionCatalog]
    public let titleActions: [CargoExtensionTitleAction]
    public let jobs: CargoExtensionJobsCapability?
    public let hooks: [CargoExtensionHookEvent]

    public init(
        catalogs: [CargoExtensionCatalog] = [],
        titleActions: [CargoExtensionTitleAction] = [],
        jobs: CargoExtensionJobsCapability? = nil,
        hooks: [CargoExtensionHookEvent] = []
    ) {
        self.catalogs = catalogs
        self.titleActions = titleActions
        self.jobs = jobs
        var uniqueHooks: [CargoExtensionHookEvent] = []
        for hook in hooks where !uniqueHooks.contains(hook) {
            uniqueHooks.append(hook)
        }
        self.hooks = uniqueHooks
    }

    private enum CodingKeys: String, CodingKey {
        case catalogs, titleActions, jobs, hooks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let catalogs = try c.decodeLossyArray(CargoExtensionCatalog.self, forKey: .catalogs)
        let titleActions = try c.decodeLossyArray(CargoExtensionTitleAction.self, forKey: .titleActions)
        let jobs = try c.decodeIfPresent(CargoExtensionJobsCapability.self, forKey: .jobs)
        let rawHooks = try c.decodeIfPresent([String].self, forKey: .hooks) ?? []
        let hooks = rawHooks.compactMap(CargoExtensionHookEvent.init(rawValue:))
        self.init(catalogs: catalogs, titleActions: titleActions, jobs: jobs, hooks: hooks)
    }
}

public struct CargoExtensionManifest: Codable, Equatable, Identifiable, Sendable {
    public let protocolVersion: Int
    public let id: String
    public let name: String
    public let version: String
    public let description: String?
    public let capabilities: CargoExtensionCapabilities

    public init(
        protocolVersion: Int = CargoExtensionProtocol.version,
        id: String,
        name: String,
        version: String,
        description: String? = nil,
        capabilities: CargoExtensionCapabilities = CargoExtensionCapabilities()
    ) {
        self.protocolVersion = protocolVersion
        self.id = id
        self.name = name
        self.version = version
        self.description = description
        self.capabilities = capabilities
    }

    private enum CodingKeys: String, CodingKey {
        case protocolVersion, id, name, version, description, capabilities
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        protocolVersion = try c.decode(Int.self, forKey: .protocolVersion)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        version = try c.decode(String.self, forKey: .version)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        capabilities = try c.decodeIfPresent(CargoExtensionCapabilities.self, forKey: .capabilities)
            ?? CargoExtensionCapabilities()
    }

    public func validated() -> CargoExtensionManifest? {
        guard protocolVersion == CargoExtensionProtocol.version else { return nil }
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CargoExtensionProtocol.isValidIdentifier(trimmedID),
              let validName = CargoExtensionProtocol.sanitizeText(name, maxLength: 80),
              let validVersion = CargoExtensionProtocol.sanitizeText(version, maxLength: 40) else {
            return nil
        }
        let validDescription = CargoExtensionProtocol.sanitizeText(description, maxLength: 300)

        var seenCatalogIDs = Set<String>()
        var validCatalogs: [CargoExtensionCatalog] = []
        for catalog in capabilities.catalogs {
            let cid = catalog.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard CargoExtensionProtocol.isValidIdentifier(cid),
                  !seenCatalogIDs.contains(cid),
                  let cname = CargoExtensionProtocol.sanitizeText(catalog.name, maxLength: 80),
                  !catalog.kinds.isEmpty else { continue }
            seenCatalogIDs.insert(cid)
            validCatalogs.append(CargoExtensionCatalog(id: cid, name: cname, kinds: catalog.kinds))
            if validCatalogs.count == CargoExtensionProtocol.maxCatalogs { break }
        }

        var seenActionIDs = Set<String>()
        var validActions: [CargoExtensionTitleAction] = []
        for action in capabilities.titleActions {
            let aid = action.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard CargoExtensionProtocol.isValidIdentifier(aid),
                  !seenActionIDs.contains(aid),
                  let label = CargoExtensionProtocol.sanitizeText(action.label, maxLength: 60),
                  !action.kinds.isEmpty else { continue }
            seenActionIDs.insert(aid)
            let symbol = CargoExtensionProtocol.sanitizeText(action.symbol, maxLength: 64)
            validActions.append(CargoExtensionTitleAction(
                id: aid,
                label: label,
                symbol: symbol,
                kinds: action.kinds,
                mode: action.mode,
                supportsSeasonScope: action.supportsSeasonScope,
                supportsEpisodeScope: action.supportsEpisodeScope
            ))
            if validActions.count == CargoExtensionProtocol.maxTitleActions { break }
        }

        let validJobs = capabilities.jobs.map {
            CargoExtensionJobsCapability(enabled: $0.enabled, pollIntervalSeconds: $0.pollIntervalSeconds)
        }

        return CargoExtensionManifest(
            protocolVersion: protocolVersion,
            id: trimmedID,
            name: validName,
            version: validVersion,
            description: validDescription,
            capabilities: CargoExtensionCapabilities(
                catalogs: validCatalogs,
                titleActions: validActions,
                jobs: validJobs,
                hooks: capabilities.hooks
            )
        )
    }
}

// MARK: - Catalogs

public struct CargoExtensionCatalogRequest: Codable, Equatable, Sendable {
    public let kind: CargoIMDbLiteMediaType
    public let page: Int
    public let limit: Int

    public init(kind: CargoIMDbLiteMediaType, page: Int = 1, limit: Int = 40) {
        self.kind = kind == .tv ? .tv : .movie
        self.page = max(1, page)
        self.limit = min(max(1, limit), 100)
    }
}

public struct CargoExtensionCatalogItem: Codable, Equatable, Sendable {
    public let mediaType: CargoIMDbLiteMediaType
    public let tmdbID: Int?
    public let imdbID: String?
    public let title: String
    public let year: Int?
    public let subtitle: String?

    public init(
        mediaType: CargoIMDbLiteMediaType,
        tmdbID: Int? = nil,
        imdbID: String? = nil,
        title: String,
        year: Int? = nil,
        subtitle: String? = nil
    ) {
        self.mediaType = mediaType == .tv ? .tv : .movie
        self.tmdbID = tmdbID.flatMap { $0 > 0 ? $0 : nil }
        self.imdbID = CargoIMDbLiteKey.normalized(imdbID).flatMap { $0.hasPrefix("tt") ? $0 : nil }
        self.title = CargoExtensionProtocol.sanitizeText(title, maxLength: 300) ?? title
        self.year = year.flatMap { (1850...2200).contains($0) ? $0 : nil }
        self.subtitle = CargoExtensionProtocol.sanitizeText(subtitle, maxLength: 240)
    }

    public var titleRef: CargoTitleRef? {
        CargoTitleRef(mediaType: mediaType, tmdbID: tmdbID, imdbID: imdbID)
    }

    private enum CodingKeys: String, CodingKey {
        case mediaType, tmdbID, imdbID, title, year, subtitle
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let mediaType = try c.decode(CargoIMDbLiteMediaType.self, forKey: .mediaType)
        guard mediaType == .movie || mediaType == .tv else {
            throw DecodingError.dataCorruptedError(
                forKey: .mediaType, in: c, debugDescription: "Catalog item mediaType must be movie or tv."
            )
        }
        self.init(
            mediaType: mediaType,
            tmdbID: try c.decodeIfPresent(Int.self, forKey: .tmdbID),
            imdbID: try c.decodeIfPresent(String.self, forKey: .imdbID),
            title: try c.decode(String.self, forKey: .title),
            year: try c.decodeIfPresent(Int.self, forKey: .year),
            subtitle: try c.decodeIfPresent(String.self, forKey: .subtitle)
        )
    }
}

public struct CargoExtensionCatalogResponse: Codable, Equatable, Sendable {
    public let items: [CargoExtensionCatalogItem]
    public let hasMore: Bool
    public let cacheSeconds: Int?

    public init(items: [CargoExtensionCatalogItem], hasMore: Bool = false, cacheSeconds: Int? = nil) {
        self.items = Array(items.prefix(200))
        self.hasMore = hasMore
        self.cacheSeconds = cacheSeconds.map { min(max($0, 0), 86_400) }
    }

    private enum CodingKeys: String, CodingKey {
        case items, hasMore, cacheSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let items = try c.decodeLossyArray(CargoExtensionCatalogItem.self, forKey: .items)
        let hasMore = try c.decodeIfPresent(Bool.self, forKey: .hasMore) ?? false
        let cacheSeconds = try c.decodeIfPresent(Int.self, forKey: .cacheSeconds)
        self.init(items: items, hasMore: hasMore, cacheSeconds: cacheSeconds)
    }
}

// MARK: - Title actions

public struct CargoExtensionOptionsRequest: Codable, Equatable, Sendable {
    public let title: CargoExtensionTitleRef

    public init(title: CargoExtensionTitleRef) {
        self.title = title
    }
}

public struct CargoExtensionActionOption: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let badges: [String]
    public let recommended: Bool

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        badges: [String] = [],
        recommended: Bool = false
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.badges = badges
        self.recommended = recommended
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, subtitle, badges, recommended
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        badges = try c.decodeIfPresent([String].self, forKey: .badges) ?? []
        recommended = try c.decodeIfPresent(Bool.self, forKey: .recommended) ?? false
    }

    public func sanitized() -> CargoExtensionActionOption? {
        guard let cleanID = CargoExtensionProtocol.sanitizeText(id, maxLength: 256),
              let cleanTitle = CargoExtensionProtocol.sanitizeText(title, maxLength: 200) else {
            return nil
        }
        let cleanSubtitle = CargoExtensionProtocol.sanitizeText(subtitle, maxLength: 240)
        let cleanBadges = Array(
            badges.compactMap { CargoExtensionProtocol.sanitizeText($0, maxLength: 32) }
                .prefix(CargoExtensionProtocol.maxBadges)
        )
        return CargoExtensionActionOption(
            id: cleanID,
            title: cleanTitle,
            subtitle: cleanSubtitle,
            badges: cleanBadges,
            recommended: recommended
        )
    }
}

public struct CargoExtensionOptionsResponse: Codable, Equatable, Sendable {
    public let options: [CargoExtensionActionOption]
    public let emptyMessage: String?

    public init(options: [CargoExtensionActionOption], emptyMessage: String? = nil) {
        self.options = options
        self.emptyMessage = emptyMessage
    }

    private enum CodingKeys: String, CodingKey {
        case options, emptyMessage
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        options = try c.decodeLossyArray(CargoExtensionActionOption.self, forKey: .options)
        emptyMessage = try c.decodeIfPresent(String.self, forKey: .emptyMessage)
    }

    public func sanitized() -> CargoExtensionOptionsResponse {
        var seen = Set<String>()
        var cleaned: [CargoExtensionActionOption] = []
        for option in options {
            guard let item = option.sanitized(), seen.insert(item.id).inserted else { continue }
            cleaned.append(item)
            if cleaned.count == CargoExtensionProtocol.maxOptions { break }
        }
        return CargoExtensionOptionsResponse(
            options: cleaned,
            emptyMessage: CargoExtensionProtocol.sanitizeText(emptyMessage, maxLength: 240)
        )
    }
}

public struct CargoExtensionRunRequest: Codable, Equatable, Sendable {
    public let requestID: UUID
    public let title: CargoExtensionTitleRef
    public let optionID: String?

    public init(requestID: UUID = UUID(), title: CargoExtensionTitleRef, optionID: String? = nil) {
        self.requestID = requestID
        self.title = title
        self.optionID = CargoExtensionProtocol.sanitizeText(optionID, maxLength: 256)
    }
}

public enum CargoExtensionRunOutcome: String, Codable, Equatable, Sendable {
    case accepted
    case completed
    case alreadyAvailable
    case unavailable
    case failed
}

public struct CargoExtensionRunResponse: Codable, Equatable, Sendable {
    public let outcome: CargoExtensionRunOutcome
    public let message: String?
    public let jobID: String?
    public let openURL: String?

    public init(
        outcome: CargoExtensionRunOutcome,
        message: String? = nil,
        jobID: String? = nil,
        openURL: String? = nil
    ) {
        self.outcome = outcome
        self.message = message
        self.jobID = jobID
        self.openURL = openURL
    }

    public func sanitized() -> CargoExtensionRunResponse {
        let validJobID: String? = jobID
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { CargoExtensionProtocol.isValidIdentifier($0) ? $0 : nil }
        return CargoExtensionRunResponse(
            outcome: outcome,
            message: CargoExtensionProtocol.sanitizeText(message, maxLength: 300),
            jobID: validJobID,
            openURL: CargoExtensionProtocol.sanitizeOpenURL(openURL)
        )
    }
}

// MARK: - Jobs

public enum CargoExtensionJobState: String, Codable, Equatable, Sendable {
    case queued
    case running
    case waiting
    case attention
    case completed
    case failed

    public var isActive: Bool {
        switch self {
        case .queued, .running, .waiting, .attention:
            true
        case .completed, .failed:
            false
        }
    }
}

public enum CargoExtensionJobAction: String, Codable, Equatable, Sendable {
    case retry
    case cancel
    case remove
}

public struct CargoExtensionJob: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let state: CargoExtensionJobState
    public let progress: Double?
    public let stageLabel: String?
    public let titleRef: CargoExtensionTitleRef?
    public let actions: [CargoExtensionJobAction]
    public let updatedAt: Date?
    public let errorMessage: String?

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        state: CargoExtensionJobState,
        progress: Double? = nil,
        stageLabel: String? = nil,
        titleRef: CargoExtensionTitleRef? = nil,
        actions: [CargoExtensionJobAction] = [],
        updatedAt: Date? = nil,
        errorMessage: String? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.state = state
        self.progress = progress
        self.stageLabel = stageLabel
        self.titleRef = titleRef
        self.actions = actions
        self.updatedAt = updatedAt
        self.errorMessage = errorMessage
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, subtitle, state, progress, stageLabel, titleRef, actions, updatedAt, errorMessage
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        state = try c.decode(CargoExtensionJobState.self, forKey: .state)
        progress = try c.decodeIfPresent(Double.self, forKey: .progress)
        stageLabel = try c.decodeIfPresent(String.self, forKey: .stageLabel)
        // A bad title reference or date drops only that field, not the job.
        titleRef = try? c.decodeIfPresent(CargoExtensionTitleRef.self, forKey: .titleRef)
        let rawActions = try c.decodeIfPresent([String].self, forKey: .actions) ?? []
        var uniqueActions: [CargoExtensionJobAction] = []
        for raw in rawActions {
            if let parsed = CargoExtensionJobAction(rawValue: raw), !uniqueActions.contains(parsed) {
                uniqueActions.append(parsed)
            }
        }
        actions = uniqueActions
        updatedAt = try? c.decodeIfPresent(Date.self, forKey: .updatedAt)
        errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
    }

    public func sanitized() -> CargoExtensionJob? {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CargoExtensionProtocol.isValidIdentifier(trimmedID),
              let cleanTitle = CargoExtensionProtocol.sanitizeText(title, maxLength: 200) else {
            return nil
        }
        let clampedProgress: Double? = progress.flatMap { value in
            value.isFinite ? min(max(value, 0), 1) : nil
        }
        var uniqueActions: [CargoExtensionJobAction] = []
        for action in actions where !uniqueActions.contains(action) {
            uniqueActions.append(action)
        }
        return CargoExtensionJob(
            id: trimmedID,
            title: cleanTitle,
            subtitle: CargoExtensionProtocol.sanitizeText(subtitle, maxLength: 240),
            state: state,
            progress: clampedProgress,
            stageLabel: CargoExtensionProtocol.sanitizeText(stageLabel, maxLength: 80),
            titleRef: titleRef,
            actions: uniqueActions,
            updatedAt: updatedAt,
            errorMessage: CargoExtensionProtocol.sanitizeText(errorMessage, maxLength: 300)
        )
    }
}

public struct CargoExtensionJobsResponse: Codable, Equatable, Sendable {
    public let jobs: [CargoExtensionJob]

    public init(jobs: [CargoExtensionJob]) {
        self.jobs = jobs
    }

    private enum CodingKeys: String, CodingKey {
        case jobs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        jobs = try c.decodeLossyArray(CargoExtensionJob.self, forKey: .jobs)
    }

    public func sanitized() -> CargoExtensionJobsResponse {
        var seen = Set<String>()
        var cleaned: [CargoExtensionJob] = []
        for job in jobs {
            guard let item = job.sanitized(), seen.insert(item.id).inserted else { continue }
            cleaned.append(item)
            if cleaned.count == CargoExtensionProtocol.maxJobs { break }
        }
        return CargoExtensionJobsResponse(jobs: cleaned)
    }
}

public struct CargoExtensionJobActionRequest: Codable, Equatable, Sendable {
    public let action: CargoExtensionJobAction

    public init(action: CargoExtensionJobAction) {
        self.action = action
    }
}

public struct CargoExtensionJobActionResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let message: String?

    public init(ok: Bool, message: String? = nil) {
        self.ok = ok
        self.message = CargoExtensionProtocol.sanitizeText(message, maxLength: 300)
    }
}

// MARK: - Hooks and errors

public struct CargoExtensionHookEpisode: Codable, Equatable, Sendable {
    public let season: Int
    public let episode: Int

    public init(season: Int, episode: Int) {
        self.season = season
        self.episode = episode
    }
}

public struct CargoExtensionHookPayload: Codable, Equatable, Sendable {
    public let eventID: UUID
    public let event: CargoExtensionHookEvent
    public let occurredAt: Date
    public let title: CargoExtensionTitleRef?
    public let episode: CargoExtensionHookEpisode?
    public let libraryItemID: String?

    public init(
        eventID: UUID = UUID(),
        event: CargoExtensionHookEvent,
        occurredAt: Date = Date(),
        title: CargoExtensionTitleRef? = nil,
        episode: CargoExtensionHookEpisode? = nil,
        libraryItemID: String? = nil
    ) {
        self.eventID = eventID
        self.event = event
        self.occurredAt = occurredAt
        self.title = title
        self.episode = episode
        self.libraryItemID = CargoExtensionProtocol.sanitizeText(libraryItemID, maxLength: 256)
    }
}

public struct CargoExtensionErrorDetail: Codable, Equatable, Sendable {
    public let code: String
    public let message: String
    /// True when the same request can work later. Optional in the protocol.
    public let retryable: Bool?

    public init(code: String, message: String, retryable: Bool? = nil) {
        self.code = code
        self.message = message
        self.retryable = retryable
    }
}

public struct CargoExtensionErrorEnvelope: Decodable, Equatable, Sendable {
    public let error: CargoExtensionErrorDetail

    public init(error: CargoExtensionErrorDetail) {
        self.error = error
    }

    private enum CodingKeys: String, CodingKey {
        case error, code, message
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let nested = try? c.decode(CargoExtensionErrorDetail.self, forKey: .error) {
            error = nested
            return
        }
        let message = try c.decode(String.self, forKey: .message)
        let code = try c.decodeIfPresent(String.self, forKey: .code) ?? "extension_error"
        error = CargoExtensionErrorDetail(code: code, message: message)
    }
}

// MARK: - Resident snapshot and management DTOs

/// Sanitized extension summary served to clients and CLI; excludes local URLs and tokens.
public struct CargoRemoteExtensionSummary: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let version: String?
    public let description: String?
    public let enabled: Bool
    public let online: Bool
    public let lastCheckedAt: Date?
    public let lastError: String?
    public let catalogs: [CargoExtensionCatalog]
    public let titleActions: [CargoExtensionTitleAction]
    public let supportsJobs: Bool
    public let hooks: [CargoExtensionHookEvent]

    public init(
        id: String,
        name: String,
        version: String? = nil,
        description: String? = nil,
        enabled: Bool,
        online: Bool,
        lastCheckedAt: Date? = nil,
        lastError: String? = nil,
        catalogs: [CargoExtensionCatalog] = [],
        titleActions: [CargoExtensionTitleAction] = [],
        supportsJobs: Bool = false,
        hooks: [CargoExtensionHookEvent] = []
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.description = description
        self.enabled = enabled
        self.online = online
        self.lastCheckedAt = lastCheckedAt
        self.lastError = lastError
        self.catalogs = catalogs
        self.titleActions = titleActions
        self.supportsJobs = supportsJobs
        self.hooks = hooks
    }
}

public struct CargoRemoteExternalJob: Codable, Equatable, Identifiable, Sendable {
    public let extensionID: String
    public let extensionName: String
    public let jobID: String
    public let title: String
    public let subtitle: String?
    public let state: CargoExtensionJobState
    public let progress: Double?
    public let stageLabel: String?
    public let titleRef: CargoExtensionTitleRef?
    public let actions: [CargoExtensionJobAction]
    public let updatedAt: Date?
    public let errorMessage: String?

    public var id: String { "\(extensionID):\(jobID)" }

    public init(
        extensionID: String,
        extensionName: String,
        job: CargoExtensionJob
    ) {
        self.extensionID = extensionID
        self.extensionName = extensionName
        self.jobID = job.id
        self.title = job.title
        self.subtitle = job.subtitle
        self.state = job.state
        self.progress = job.progress
        self.stageLabel = job.stageLabel
        self.titleRef = job.titleRef
        self.actions = job.actions
        self.updatedAt = job.updatedAt
        self.errorMessage = job.errorMessage
    }

    public init(
        extensionID: String,
        extensionName: String,
        jobID: String,
        title: String,
        subtitle: String? = nil,
        state: CargoExtensionJobState,
        progress: Double? = nil,
        stageLabel: String? = nil,
        titleRef: CargoExtensionTitleRef? = nil,
        actions: [CargoExtensionJobAction] = [],
        updatedAt: Date? = nil,
        errorMessage: String? = nil
    ) {
        self.extensionID = extensionID
        self.extensionName = extensionName
        self.jobID = jobID
        self.title = title
        self.subtitle = subtitle
        self.state = state
        self.progress = progress
        self.stageLabel = stageLabel
        self.titleRef = titleRef
        self.actions = actions
        self.updatedAt = updatedAt
        self.errorMessage = errorMessage
    }

    private enum CodingKeys: String, CodingKey {
        case extensionID, extensionName, jobID, title, subtitle, state
        case progress, stageLabel, titleRef, actions, updatedAt, errorMessage
    }
}

/// One video file in the resident's `_Inbox`. `id` is the path inside the Inbox folder, such as
/// `Show/Show.S01E02.mkv`. It never holds an absolute path. `jobID` is the waiting job that
/// `organizeLocalJob` and `skipInboxJob` take, when Cargo tracks the file.
public struct CargoRemoteInboxItem: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let title: String
    public let jobID: UUID?
    /// True when Cargo can name the file and organize it without a review.
    public let canOrganize: Bool

    public init(id: String, name: String, title: String, jobID: UUID? = nil, canOrganize: Bool) {
        self.id = id
        self.name = name
        self.title = title
        self.jobID = jobID
        self.canOrganize = canOrganize
    }
}
