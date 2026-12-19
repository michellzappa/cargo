import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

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
    public static let maxVideoSources = 16
    public static let maxDestinations = 12
    public static let maxSections = 12
    public static let maxFacets = 4
    public static let maxFacetOptions = 24
    public static let maxSectionItems = 40
    public static let maxTitleActions = 16
    public static let maxBadges = 6
    public static let maxOptions = 200
    public static let maxJobs = 200
    public static let maxVideoItems = 100
    public static let maxCaptions = 16
    public static let maxSkipSegments = 100
    public static let allowedStreamHeaderNames: Set<String> = ["user-agent", "referer"]

    private static let blockedOpenURLSchemes: Set<String> = [
        "javascript", "data", "file", "vbscript", "about", "blob"
    ]
    private static let blockedLocalHostSuffixes: [String] = [
        ".localhost", ".local", ".internal", ".home.arpa", ".lan"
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

    /// Accepts public `https://` URLs with no credentials, control characters, loopback, or private-network hosts.
    public static func sanitizePublicHTTPSURL(_ value: String?) -> String? {
        guard let raw = value else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.count <= 2048,
              trimmed.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F }),
              let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              components.user == nil,
              components.password == nil,
              let rawHost = components.host else {
            return nil
        }
        var host = rawHost.lowercased()
        while host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("["), host.hasSuffix("]"), host.count >= 2 {
            host = String(host.dropFirst().dropLast())
        }
        if let zone = host.firstIndex(of: "%") {
            host = String(host[..<zone])
        }
        guard !host.isEmpty,
              host != "localhost",
              !blockedLocalHostSuffixes.contains(where: { host.hasSuffix($0) }),
              !isPrivateOrSpecialIP(host) else {
            return nil
        }
        guard host.contains(".") else { return nil }
        if host.allSatisfy({ $0.isNumber || $0 == "x" || $0 == "X" }) { return nil }
        return trimmed
    }

    private static func isPrivateOrSpecialIP(_ host: String) -> Bool {
        var addr4 = in_addr()
        if host.withCString({ inet_pton(AF_INET, $0, &addr4) }) == 1 {
            return isPrivateOrSpecialIPv4(UInt32(bigEndian: addr4.s_addr))
        }
        var addr6 = in6_addr()
        if host.withCString({ inet_pton(AF_INET6, $0, &addr6) }) == 1 {
            let bytes = withUnsafeBytes(of: addr6) { Array($0) }
            guard bytes.count == 16 else { return true }
            let isAllZero = bytes.allSatisfy { $0 == 0 }
            let isLoopback = bytes.dropLast().allSatisfy { $0 == 0 } && bytes[15] == 1
            if isAllZero || isLoopback { return true }
            if bytes[0] == 0xFF { return true } // Multicast ff00::/8
            if (bytes[0] & 0xFE) == 0xFC { return true } // ULA fc00::/7
            if bytes[0] == 0xFE, (bytes[1] & 0xC0) == 0x80 { return true } // Link-local fe80::/10
            // IPv4-mapped (::ffff:0:0/96) or IPv4-compatible (::/96)
            let isPrefixZero = bytes[0..<10].allSatisfy { $0 == 0 }
            let isMapped = isPrefixZero && bytes[10] == 0xFF && bytes[11] == 0xFF
            let isCompatible = isPrefixZero && bytes[10] == 0 && bytes[11] == 0
            if isMapped || isCompatible {
                let embedded = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16)
                    | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
                return isPrivateOrSpecialIPv4(embedded)
            }
            return false
        }
        return false
    }

    /// Public helper for IPv4 integer checks shared with resident DNS resolution.
    public static func isPrivateOrSpecialIPv4(_ address: UInt32) -> Bool {
        let a = (address >> 24) & 0xFF
        let b = (address >> 16) & 0xFF
        let c = (address >> 8) & 0xFF
        if a == 0 { return true } // 0.0.0.0/8
        if a == 10 { return true } // 10.0.0.0/8
        if a == 100, (64...127).contains(b) { return true } // 100.64.0.0/10 CGNAT
        if a == 127 { return true } // 127.0.0.0/8 loopback
        if a == 169, b == 254 { return true } // 169.254.0.0/16 link-local
        if a == 172, (16...31).contains(b) { return true } // 172.16.0.0/12
        if a == 192, b == 0, c == 0 { return true } // 192.0.0.0/24 IETF protocol assignments
        if a == 192, b == 0, c == 2 { return true } // 192.0.2.0/24 TEST-NET-1
        if a == 192, b == 168 { return true } // 192.168.0.0/16
        if a == 198, (b == 18 || b == 19) { return true } // 198.18.0.0/15 benchmarking
        if a == 198, b == 51, c == 100 { return true } // 198.51.100.0/24 TEST-NET-2
        if a == 203, b == 0, c == 113 { return true } // 203.0.113.0/24 TEST-NET-3
        if a >= 224 { return true } // multicast + reserved
        return false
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

public enum CargoExtensionCatalogPresentation: String, Codable, Equatable, Sendable {
    case poster
    case episode
}

public struct CargoExtensionCatalog: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let kinds: [CargoIMDbLiteMediaType]
    public let group: String?
    public let presentation: CargoExtensionCatalogPresentation?

    public init(
        id: String,
        name: String,
        kinds: [CargoIMDbLiteMediaType],
        group: String? = nil,
        presentation: CargoExtensionCatalogPresentation? = nil
    ) {
        self.id = id
        self.name = name
        self.kinds = Self.normalizedKinds(kinds)
        self.group = group
        self.presentation = presentation
    }

    private static func normalizedKinds(_ kinds: [CargoIMDbLiteMediaType]) -> [CargoIMDbLiteMediaType] {
        var result: [CargoIMDbLiteMediaType] = []
        for kind in kinds where (kind == .movie || kind == .tv) && !result.contains(kind) {
            result.append(kind)
        }
        return result
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, kinds, group, presentation
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        let rawKinds = try c.decodeIfPresent([String].self, forKey: .kinds) ?? []
        kinds = CargoExtensionProtocol.resilientTitleKinds(from: rawKinds)
        group = try c.decodeIfPresent(String.self, forKey: .group)
        presentation = try c.decodeIfPresent(CargoExtensionCatalogPresentation.self, forKey: .presentation)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(kinds, forKey: .kinds)
        try c.encodeIfPresent(group, forKey: .group)
        try c.encodeIfPresent(presentation, forKey: .presentation)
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
    public let videoSources: [CargoExtensionVideoSource]
    public let destinations: [CargoExtensionDestination]
    public let titleActions: [CargoExtensionTitleAction]
    public let jobs: CargoExtensionJobsCapability?
    public let hooks: [CargoExtensionHookEvent]

    public init(
        catalogs: [CargoExtensionCatalog] = [],
        videoSources: [CargoExtensionVideoSource] = [],
        destinations: [CargoExtensionDestination] = [],
        titleActions: [CargoExtensionTitleAction] = [],
        jobs: CargoExtensionJobsCapability? = nil,
        hooks: [CargoExtensionHookEvent] = []
    ) {
        self.catalogs = catalogs
        self.videoSources = videoSources
        self.destinations = destinations
        self.titleActions = titleActions
        self.jobs = jobs
        var uniqueHooks: [CargoExtensionHookEvent] = []
        for hook in hooks where !uniqueHooks.contains(hook) {
            uniqueHooks.append(hook)
        }
        self.hooks = uniqueHooks
    }

    private enum CodingKeys: String, CodingKey {
        case catalogs, videoSources, destinations, titleActions, jobs, hooks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let catalogs = try c.decodeLossyArray(CargoExtensionCatalog.self, forKey: .catalogs)
        let videoSources = try c.decodeLossyArray(CargoExtensionVideoSource.self, forKey: .videoSources)
        let destinations = try c.decodeLossyArray(CargoExtensionDestination.self, forKey: .destinations)
        let titleActions = try c.decodeLossyArray(CargoExtensionTitleAction.self, forKey: .titleActions)
        let jobs = try c.decodeIfPresent(CargoExtensionJobsCapability.self, forKey: .jobs)
        let rawHooks = try c.decodeIfPresent([String].self, forKey: .hooks) ?? []
        let hooks = rawHooks.compactMap(CargoExtensionHookEvent.init(rawValue:))
        self.init(
            catalogs: catalogs, videoSources: videoSources, destinations: destinations,
            titleActions: titleActions, jobs: jobs, hooks: hooks
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(catalogs, forKey: .catalogs)
        if !videoSources.isEmpty { try c.encode(videoSources, forKey: .videoSources) }
        if !destinations.isEmpty { try c.encode(destinations, forKey: .destinations) }
        try c.encode(titleActions, forKey: .titleActions)
        try c.encodeIfPresent(jobs, forKey: .jobs)
        try c.encode(hooks, forKey: .hooks)
    }
}

public struct CargoExtensionManifest: Codable, Equatable, Identifiable, Sendable {
    public let protocolVersion: Int
    public let id: String
    public let name: String
    public let version: String
    public let description: String?
    public let capabilities: CargoExtensionCapabilities
    public let setup: CargoExtensionSetup?

    public init(
        protocolVersion: Int = CargoExtensionProtocol.version,
        id: String,
        name: String,
        version: String,
        description: String? = nil,
        capabilities: CargoExtensionCapabilities = CargoExtensionCapabilities(),
        setup: CargoExtensionSetup? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.id = id
        self.name = name
        self.version = version
        self.description = description
        self.capabilities = capabilities
        self.setup = setup
    }

    private enum CodingKeys: String, CodingKey {
        case protocolVersion, id, name, version, description, capabilities, setup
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
        setup = try c.decodeIfPresent(CargoExtensionSetup.self, forKey: .setup)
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
            validCatalogs.append(CargoExtensionCatalog(
                id: cid,
                name: cname,
                kinds: catalog.kinds,
                group: CargoExtensionProtocol.sanitizeText(catalog.group, maxLength: 60),
                presentation: catalog.presentation
            ))
            if validCatalogs.count == CargoExtensionProtocol.maxCatalogs { break }
        }

        var seenVideoIDs = Set<String>()
        var validVideoSources: [CargoExtensionVideoSource] = []
        for source in capabilities.videoSources {
            let sid = source.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard CargoExtensionProtocol.isValidIdentifier(sid),
                  !seenVideoIDs.contains(sid),
                  let sname = CargoExtensionProtocol.sanitizeText(source.name, maxLength: 80) else { continue }
            seenVideoIDs.insert(sid)
            validVideoSources.append(CargoExtensionVideoSource(
                id: sid,
                name: sname,
                supportsSearch: source.supportsSearch,
                supportsChannels: source.supportsChannels,
                supportsStream: source.supportsStream,
                supportsDownload: source.supportsDownload,
                supportsLive: source.supportsLive,
                defaultMinDurationSeconds: source.defaultMinDurationSeconds.flatMap { $0 > 0 ? $0 : nil },
                allowBackCatalog: source.allowBackCatalog
            ))
            if validVideoSources.count == CargoExtensionProtocol.maxVideoSources { break }
        }

        var seenDestinationIDs = Set<String>()
        var validDestinations: [CargoExtensionDestination] = []
        for destination in capabilities.destinations {
            guard let clean = destination.sanitized(),
                  seenDestinationIDs.insert(clean.id).inserted else { continue }
            validDestinations.append(clean)
            if validDestinations.count == CargoExtensionProtocol.maxDestinations { break }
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
                videoSources: validVideoSources,
                destinations: validDestinations,
                titleActions: validActions,
                jobs: validJobs,
                hooks: capabilities.hooks
            ),
            setup: setup?.validated()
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
    public let season: Int?
    public let episode: Int?
    public let episodeTitle: String?
    public let stillURL: String?
    public let runtimeMinutes: Int?
    public let airDate: String?

    public init(
        mediaType: CargoIMDbLiteMediaType,
        tmdbID: Int? = nil,
        imdbID: String? = nil,
        title: String,
        year: Int? = nil,
        subtitle: String? = nil,
        season: Int? = nil,
        episode: Int? = nil,
        episodeTitle: String? = nil,
        stillURL: String? = nil,
        runtimeMinutes: Int? = nil,
        airDate: String? = nil
    ) {
        self.mediaType = mediaType == .tv ? .tv : .movie
        self.tmdbID = tmdbID.flatMap { $0 > 0 ? $0 : nil }
        self.imdbID = CargoIMDbLiteKey.normalized(imdbID).flatMap { $0.hasPrefix("tt") ? $0 : nil }
        self.title = CargoExtensionProtocol.sanitizeText(title, maxLength: 300) ?? title
        self.year = year.flatMap { (1850...2200).contains($0) ? $0 : nil }
        self.subtitle = CargoExtensionProtocol.sanitizeText(subtitle, maxLength: 240)
        self.season = season.flatMap { $0 >= 0 ? $0 : nil }
        self.episode = episode.flatMap { $0 > 0 ? $0 : nil }
        self.episodeTitle = CargoExtensionProtocol.sanitizeText(episodeTitle, maxLength: 240)
        self.stillURL = CargoExtensionProtocol.sanitizePublicHTTPSURL(stillURL)
        self.runtimeMinutes = runtimeMinutes.flatMap { $0 > 0 ? $0 : nil }
        self.airDate = CargoExtensionProtocol.sanitizeText(airDate, maxLength: 32)
    }

    public var titleRef: CargoTitleRef? {
        CargoTitleRef(mediaType: mediaType, tmdbID: tmdbID, imdbID: imdbID, season: season, episode: episode)
    }

    private enum CodingKeys: String, CodingKey {
        case mediaType, tmdbID, imdbID, title, year, subtitle
        case season, episode, episodeTitle, stillURL, runtimeMinutes, airDate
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
            subtitle: try c.decodeIfPresent(String.self, forKey: .subtitle),
            season: try c.decodeIfPresent(Int.self, forKey: .season),
            episode: try c.decodeIfPresent(Int.self, forKey: .episode),
            episodeTitle: try c.decodeIfPresent(String.self, forKey: .episodeTitle),
            stillURL: try c.decodeIfPresent(String.self, forKey: .stillURL),
            runtimeMinutes: try c.decodeIfPresent(Int.self, forKey: .runtimeMinutes),
            airDate: try c.decodeIfPresent(String.self, forKey: .airDate)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(mediaType, forKey: .mediaType)
        try c.encodeIfPresent(tmdbID, forKey: .tmdbID)
        try c.encodeIfPresent(imdbID, forKey: .imdbID)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(year, forKey: .year)
        try c.encodeIfPresent(subtitle, forKey: .subtitle)
        try c.encodeIfPresent(season, forKey: .season)
        try c.encodeIfPresent(episode, forKey: .episode)
        try c.encodeIfPresent(episodeTitle, forKey: .episodeTitle)
        try c.encodeIfPresent(stillURL, forKey: .stillURL)
        try c.encodeIfPresent(runtimeMinutes, forKey: .runtimeMinutes)
        try c.encodeIfPresent(airDate, forKey: .airDate)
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
    public let videoSources: [CargoExtensionVideoSource]
    public let destinations: [CargoExtensionDestination]
    public let titleActions: [CargoExtensionTitleAction]
    public let supportsJobs: Bool
    public let hooks: [CargoExtensionHookEvent]
    /// Sanitized setup progress when the manifest declares `setup` (ADR 0005). Never carries values, secrets, or URLs.
    public let setupStatus: CargoExtensionSetupStatus?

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
        videoSources: [CargoExtensionVideoSource] = [],
        destinations: [CargoExtensionDestination] = [],
        titleActions: [CargoExtensionTitleAction] = [],
        supportsJobs: Bool = false,
        hooks: [CargoExtensionHookEvent] = [],
        setupStatus: CargoExtensionSetupStatus? = nil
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
        self.videoSources = videoSources
        self.destinations = destinations
        self.titleActions = titleActions
        self.supportsJobs = supportsJobs
        self.hooks = hooks
        self.setupStatus = setupStatus
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, version, description, enabled, online, lastCheckedAt, lastError
        case catalogs, videoSources, destinations, titleActions, supportsJobs, hooks, setupStatus
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        online = try c.decode(Bool.self, forKey: .online)
        lastCheckedAt = try c.decodeIfPresent(Date.self, forKey: .lastCheckedAt)
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
        catalogs = try c.decodeIfPresent([CargoExtensionCatalog].self, forKey: .catalogs) ?? []
        videoSources = try c.decodeIfPresent([CargoExtensionVideoSource].self, forKey: .videoSources) ?? []
        destinations = try c.decodeIfPresent([CargoExtensionDestination].self, forKey: .destinations) ?? []
        titleActions = try c.decodeIfPresent([CargoExtensionTitleAction].self, forKey: .titleActions) ?? []
        supportsJobs = try c.decodeIfPresent(Bool.self, forKey: .supportsJobs) ?? false
        hooks = try c.decodeIfPresent([CargoExtensionHookEvent].self, forKey: .hooks) ?? []
        setupStatus = try c.decodeIfPresent(CargoExtensionSetupStatus.self, forKey: .setupStatus)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(version, forKey: .version)
        try c.encodeIfPresent(description, forKey: .description)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(online, forKey: .online)
        try c.encodeIfPresent(lastCheckedAt, forKey: .lastCheckedAt)
        try c.encodeIfPresent(lastError, forKey: .lastError)
        try c.encode(catalogs, forKey: .catalogs)
        if !videoSources.isEmpty { try c.encode(videoSources, forKey: .videoSources) }
        if !destinations.isEmpty { try c.encode(destinations, forKey: .destinations) }
        try c.encode(titleActions, forKey: .titleActions)
        try c.encode(supportsJobs, forKey: .supportsJobs)
        try c.encode(hooks, forKey: .hooks)
        try c.encodeIfPresent(setupStatus, forKey: .setupStatus)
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

/// The rule for an Inbox item ID that comes from a client (`organizeInboxItem`, `skipInboxItem`).
/// An ID is a relative path inside `_Inbox`. The resident also checks it against its own listing and
/// resolves it inside the Inbox folder. This rule only drops a malformed ID early.
public enum CargoInboxItemID {
    /// False for an empty ID, an absolute or home path, a NUL character, and an empty, `.` or `..` component.
    public static func isWellFormed(_ id: String) -> Bool {
        guard !id.isEmpty, !id.hasPrefix("/"), !id.hasPrefix("~"), !id.contains("\0") else { return false }
        return id.split(separator: "/", omittingEmptySubsequences: false)
            .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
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
    /// Set when the file is a better release of a movie that the Library already holds. The row then offers
    /// Replace (`replaceInboxItem`). Nil for every other file, and from an older resident.
    public let replaces: CargoInboxReplacement?

    public init(
        id: String, name: String, title: String, jobID: UUID? = nil, canOrganize: Bool,
        replaces: CargoInboxReplacement? = nil
    ) {
        self.id = id
        self.name = name
        self.title = title
        self.jobID = jobID
        self.canOrganize = canOrganize
        self.replaces = replaces
    }
}

/// What an Inbox file replaces: the Library movie and a line for the row ("Replaces your 1080p file").
/// The wire holds no path.
public struct CargoInboxReplacement: Codable, Equatable, Sendable {
    public let libraryItemID: String
    public let line: String

    public init(libraryItemID: String, line: String) {
        self.libraryItemID = libraryItemID
        self.line = line
    }
}
