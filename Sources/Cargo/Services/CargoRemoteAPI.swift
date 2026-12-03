import struct CargoRemoteKit.CargoServicesConfig
import enum CargoRemoteKit.CargoLinkPhase
import struct CargoRemoteKit.CargoConnectionToastRule
import struct CargoRemoteKit.CargoTitleAvailability
import struct CargoRemoteKit.CargoAdvisorReport
import struct CargoRemoteKit.CargoAudienceID
import struct CargoRemoteKit.CargoPersonID
import struct CargoRemoteKit.CargoDiscoverQuery
import enum CargoRemoteKit.CargoDiscoverKind
import struct CargoRemoteKit.CargoDiscoverStreamer
import struct CargoRemoteKit.CargoAvailabilityRequest
import struct CargoRemoteKit.CargoMyService
import struct CargoRemoteKit.CargoServicesSetRequest
import struct CargoRemoteKit.CargoDiscoverStreamersRequest
import struct CargoRemoteKit.CargoIMDbLiteBookmarkRequest
import struct CargoRemoteKit.CargoListImportConfirmRequest
import struct CargoRemoteKit.CargoListImportExtractRequest
import struct CargoRemoteKit.CargoListImportResult
import struct CargoRemoteKit.CargoListImportReview
import struct CargoRemoteKit.CargoIMDbLiteCompany
import struct CargoRemoteKit.CargoIMDbLiteGenre
import struct CargoRemoteKit.CargoIMDbLiteRecentRequest
import struct CargoRemoteKit.CargoIMDbLitePeoplePage
import struct CargoRemoteKit.CargoIMDbLitePerson
import struct CargoRemoteKit.CargoIMDbLiteSearchPage
import struct CargoRemoteKit.CargoIMDbLiteSearchRequest
import struct CargoRemoteKit.CargoIMDbLiteSeason
import struct CargoRemoteKit.CargoIMDbLiteSeasonRequest
import struct CargoRemoteKit.CargoIMDbLiteTitle
import enum CargoRemoteKit.CargoRemotePlaybackMode
import enum CargoRemoteKit.CargoRemotePlaybackSubtitleSource
import struct CargoRemoteKit.CargoRemotePlaybackSession
import struct CargoRemoteKit.CargoRemotePlaybackSessionRequest
import struct CargoRemoteKit.CargoRemotePlaybackSessionRevocation
import struct CargoRemoteKit.CargoRemotePlaybackProgressUpdate
import struct CargoRemoteKit.CargoRemotePlaybackProgressUpdateResult
import struct CargoRemoteKit.CargoRemotePlayerCommand
import struct CargoRemoteKit.CargoRemotePlayerCommandRequest
import struct CargoRemoteKit.CargoRemotePlayerNextCommand
import enum CargoRemoteKit.CargoRemotePlayerAction
import struct CargoRemoteKit.CargoPendingScreenPairing
import struct CargoRemoteKit.CargoScreenPairingDecision
import struct CargoRemoteKit.CargoScreenPairingPoll
import struct CargoRemoteKit.CargoScreenPairingRequest
import struct CargoRemoteKit.CargoScreenPairingStatus
import struct CargoRemoteKit.CargoScreenPairingTicket
import enum CargoRemoteKit.CargoScreenPairingCode
import enum CargoRemoteKit.CargoScreenPairingState
import struct CargoRemoteKit.CargoRemotePlayerState
import Foundation
import os

struct CargoAPIRequest: Sendable {
    let method: String
    let uri: String
    let headers: [String: String]
    let body: Data
    /// The peer's IP address, set by the HTTP server. Rate limits use it.
    var remoteAddress: String? = nil

    var path: String {
        uri.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
            .first
            .map(String.init) ?? uri
    }

    func queryValue(named name: String) -> String? {
        URLComponents(string: "http://cargo.local\(uri)")?.queryItems?.first(where: { $0.name == name })?.value
    }
}

struct CargoAPIResponse: Sendable {
    let statusCode: Int
    let requestID: String
    let body: Data
    let contentType: String
    let headers: [String: String]
    let fileSlice: TheaterFileSlice?

    init(
        statusCode: Int,
        requestID: String,
        body: Data,
        contentType: String = "application/json; charset=utf-8",
        headers: [String: String] = [:],
        fileSlice: TheaterFileSlice? = nil
    ) {
        self.statusCode = statusCode
        self.requestID = requestID
        self.body = body
        self.contentType = contentType
        self.headers = headers
        self.fileSlice = fileSlice
    }
}

struct CargoAPIError: Codable, Equatable, Sendable {
    let code: String
    let message: String
}

struct CargoAPIEnvelope<Payload: Codable>: Codable {
    let ok: Bool
    let requestID: String
    let data: Payload?
    let error: CargoAPIError?

    static func success(_ payload: Payload, requestID: String) -> Self {
        Self(ok: true, requestID: requestID, data: payload, error: nil)
    }

    static func failure(_ error: CargoAPIError, requestID: String) -> Self {
        Self(ok: false, requestID: requestID, data: nil, error: error)
    }
}

struct CargoAPIHealth: Codable, Equatable, Sendable {
    let status: String
    let apiVersion: String
    let generatedAt: Date
    /// "0.8.0 (96, a1b2c3d)" — so a client can tell what it is talking to.
    var appVersion: String? = nil
}

struct CargoAPISearchRequest: Codable, Equatable, Sendable {
    let query: String
}

struct CargoIMDbLiteTitleRequest: Codable, Sendable {
    let key: String
}

struct CargoIMDbLiteTrendingRequest: Codable, Sendable {
    let page: Int
    var showWatched: Bool?
}
struct CargoIMDbLitePersonRequest: Codable, Sendable { let id: Int }
struct CargoIMDbLitePeopleRequest: Codable, Sendable {
    let query: String
    let page: Int
}

struct CargoRemoteEvent: Codable, Equatable, Sendable {
    let revision: UInt64
    let changed: Bool
    let snapshot: CargoRemoteSnapshot?
}

/// A monotonic change token shared by the resident API and its future
/// streaming transport. The current HTTP transport exposes it as a small,
/// pollable event feed.
@MainActor
final class CargoRemoteEventFeed {
    private(set) var revision: UInt64 = 0

    func publish() {
        revision &+= 1
    }

    func event(since: UInt64?, snapshot: CargoRemoteSnapshot) -> CargoRemoteEvent {
        let changed = since.map { $0 != revision } ?? true
        return CargoRemoteEvent(
            revision: revision,
            changed: changed,
            snapshot: changed ? snapshot : nil
        )
    }
}

struct CargoScreenInfo: Codable, Equatable, Sendable {
    let id: UUID
    let name: String
    let online: Bool
    let suspended: Bool
    let lastSeenAt: Date
    /// `automatic`, `device` or `none`.
    let wakeLink: String
    /// The Companion Apple TV that wakes the screen, or nil when none is linked.
    let appleTV: String?
}

struct CargoScreenWakeResult: Codable, Equatable, Sendable {
    let screenID: UUID
    let screenName: String
    let appleTV: String
    let message: String
}

enum CargoRemoteAPIError: Error, Equatable, Sendable {
    case unauthorized
    case badRequest(String)
    case notFound
    case commandTargetNotFound(String)
    case presencePeerNotFound(UUID)
    case playerTargetOffline(UUID)
    case playerTargetNotLinked(String)
    case playerQueueFull
    case pairingRateLimited
    case pairingFull
    case pairingNotFound
    case pairingCodeMismatch
    case commandFailed(String)
    case metadataUnavailable
    case titleNotFound
    case personNotFound
    case playbackUnavailable(String)
    case methodNotAllowed
    case requestTooLarge
    case internalFailure

    var response: (statusCode: Int, code: String, message: String) {
        switch self {
        case .unauthorized:
            (401, "unauthorized", "A bearer token is required.")
        case .badRequest(let message):
            (400, "bad_request", message)
        case .notFound:
            (404, "not_found", "The requested API route does not exist.")
        case .commandTargetNotFound(let target):
            (404, "command_target_not_found", "Cargo could not find \(target). Refresh and try again.")
        case .presencePeerNotFound(let id):
            (404, "presence_peer_not_found", "Cargo does not have a connected client with id \(id.uuidString.lowercased()).")
        case .playerTargetOffline(let id):
            (404, "player_target_offline", "Cargo has no connected screen with id \(id.uuidString.lowercased()). Pick a screen from cargoctl players.")
        case .playerTargetNotLinked(let name):
            (404, "player_target_offline", "\(name) is offline and no Apple TV is linked to wake it. Pair the Apple TV in Settings > Devices, then link it to this screen.")
        case .playerQueueFull:
            (409, "player_queue_full", "The screen has too many commands waiting. Try again in a moment.")
        case .pairingRateLimited:
            (429, "pairing_rate_limited", "Too many pairing requests. Wait a minute and try again.")
        case .pairingFull:
            (429, "pairing_full", "Too many pairing requests are open. Wait for them to expire or deny them.")
        case .pairingNotFound:
            (404, "pairing_not_found", "No open pairing request matches. It may have expired.")
        case .pairingCodeMismatch:
            (409, "pairing_code_mismatch", "The code does not match that pairing request.")
        case .commandFailed(let message):
            (409, "command_failed", message)
        case .metadataUnavailable:
            (503, "metadata_unavailable", "Title metadata is unavailable on the resident.")
        case .titleNotFound:
            (404, "title_not_found", "No title matches that IMDb or TMDB ID.")
        case .personNotFound:
            (404, "person_not_found", "No person matches that TMDB ID.")
        case .playbackUnavailable(let message):
            (503, "playback_unavailable", message)
        case .methodNotAllowed:
            (405, "method_not_allowed", "The HTTP method is not supported for this route.")
        case .requestTooLarge:
            (413, "request_too_large", "The request body is too large.")
        case .internalFailure:
            (500, "internal_error", "Cargo could not complete the request.")
        }
    }
}

/// Routes API requests to the remote-control boundary. This type has no
/// knowledge of NIO or sockets, which keeps the API contract directly
/// testable without starting Cargo or opening a port.
@MainActor
final class CargoRemoteAPIRouter {
    private struct PlaybackWriter {
        let sessionID: String
        let expiresAt: Date
        var lastUpdate: CargoRemotePlaybackProgressUpdate?
        var lastResult: CargoRemotePlaybackProgressUpdateResult?
    }

    private let controller: CargoRemoteControlling
    private let token: String
    private let encoder: JSONEncoder
    private let decoder = JSONDecoder()
    private let eventFeed: CargoRemoteEventFeed
    private let presenceRegistry: CargoRemotePresenceRegistry
    private let playerRegistry: CargoRemotePlayerRegistry
    private let playbackSessions: CargoPlaybackSessionStore
    private let knownScreens: CargoKnownScreens
    private let screenPairings: CargoScreenPairingStore
    private let waker: CargoScreenWaking?
    private var wakeStartedAt: [UUID: Date] = [:]
    /// A screen that a wake already targeted is not woken again for this long.
    static let wakeCooldownSeconds: TimeInterval = 20
    private var playbackWriters: [String: PlaybackWriter] = [:]
    private let logger = Logger(subsystem: "app.cargo.Cargo", category: "remote-api")

    init(
        controller: CargoRemoteControlling,
        token: String,
        eventFeed: CargoRemoteEventFeed = CargoRemoteEventFeed(),
        presenceRegistry: CargoRemotePresenceRegistry = CargoRemotePresenceRegistry(),
        playerRegistry: CargoRemotePlayerRegistry? = nil,
        playbackSessions: CargoPlaybackSessionStore = CargoPlaybackSessionStore(),
        knownScreens: CargoKnownScreens = CargoKnownScreens(),
        screenPairings: CargoScreenPairingStore = CargoScreenPairingStore(),
        waker: CargoScreenWaking? = nil
    ) {
        self.knownScreens = knownScreens
        self.screenPairings = screenPairings
        self.waker = waker
        self.controller = controller
        self.token = token
        self.eventFeed = eventFeed
        self.presenceRegistry = presenceRegistry
        let players = playerRegistry ?? CargoRemotePlayerRegistry(presence: presenceRegistry)
        self.playerRegistry = players
        players.onChange = { [eventFeed] in eventFeed.publish() }
        players.keepsQueue = { [knownScreens] in knownScreens.contains($0) }
        self.playbackSessions = playbackSessions
        self.encoder = JSONEncoder()
        self.encoder.dateEncodingStrategy = .iso8601
        self.encoder.outputFormatting = [.sortedKeys]
        self.decoder.dateDecodingStrategy = .iso8601
    }

    /// The controller's snapshot plus the live player states of the registry.
    private func currentSnapshot(clientID: UUID?) -> CargoRemoteSnapshot {
        var snapshot = controller.snapshot(clientID: clientID)
        snapshot.players = playerRegistry.players()
        return snapshot
    }

    func handle(_ request: CargoAPIRequest) async -> CargoAPIResponse {
        let requestID = UUID().uuidString.lowercased()
        let response: CargoAPIResponse
        do {
            // Playback URLs use a short-lived capability in the query. `path`
            // strips that query before request logging.
            guard isAuthorized(request) || isPublicDiscovery(request) || isPublicPairing(request) || isPlaybackStreamRequest(request) else {
                throw CargoRemoteAPIError.unauthorized
            }
            response = try await route(request, requestID: requestID)
        } catch let error as CargoRemoteAPIError {
            response = failure(error, requestID: requestID)
        } catch {
            logger.error("request \(requestID, privacy: .public) failed with an unexpected error")
            response = failure(.internalFailure, requestID: requestID)
        }

        logger.info(
            "request \(requestID, privacy: .public) \(request.method, privacy: .public) \(request.path, privacy: .public) -> \(response.statusCode, privacy: .public)"
        )
        return response
    }

    private func route(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        let clientID = try clientID(from: request)
        switch (request.path) {
        case "/v1/discovery":
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            let resident = presenceRegistry.snapshot()
            return success(
                CargoRemoteDiscovery(
                    service: "Cargo",
                    apiVersion: "v1",
                    instanceID: presenceRegistry.residentID,
                    name: resident.residentName,
                    port: CargoHTTPServer.Configuration.defaultPort
                ),
                requestID: requestID
            )
        case "/v1/health":
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            return success(
                CargoAPIHealth(status: "ok", apiVersion: "v1", generatedAt: Date(), appVersion: CargoBuild.label),
                requestID: requestID
            )
        case "/v1/state":
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            return success(currentSnapshot(clientID: clientID), requestID: requestID)
        case "/v1/events":
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try events(request, requestID: requestID, clientID: clientID)
        case "/v1/presence":
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            return success(presenceRegistry.snapshot(), requestID: requestID)
        case "/v1/presence/register":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try registerPresence(request, requestID: requestID)
        case "/v1/presence/heartbeat":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try heartbeatPresence(request, requestID: requestID)
        case "/v1/presence/unregister":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try unregisterPresence(request, requestID: requestID)
        case "/v1/pairing/requests":
            switch request.method {
            case "POST": return try createPairing(request, requestID: requestID)
            case "GET": return success(screenPairings.pending(), requestID: requestID)
            default: throw CargoRemoteAPIError.methodNotAllowed
            }
        case "/v1/pairing/poll":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try pollPairing(request, requestID: requestID)
        case "/v1/pairing/approve", "/v1/pairing/deny":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try decidePairing(request, approve: request.path.hasSuffix("approve"), requestID: requestID)
        case "/v1/players":
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            return success(playerRegistry.players(), requestID: requestID)
        case "/v1/screens":
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            return success(screenInfos(), requestID: requestID)
        case "/v1/screens/wake":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try await postScreenWake(request, requestID: requestID)
        case "/v1/players/state":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try postPlayerState(request, requestID: requestID, clientID: clientID)
        case "/v1/players/commands":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try postPlayerCommand(request, requestID: requestID, clientID: clientID)
        case "/v1/players/commands/next":
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try await nextPlayerCommand(request, requestID: requestID, clientID: clientID)
        case "/v1/transfers":
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            return success(currentSnapshot(clientID: clientID).transfers, requestID: requestID)
        case "/v1/files":
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            return success(currentSnapshot(clientID: clientID).files, requestID: requestID)
        case "/v1/inbox":
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            return success(currentSnapshot(clientID: clientID).syncJobs, requestID: requestID)
        case "/v1/library":
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            return success(currentSnapshot(clientID: clientID).library, requestID: requestID)
        case "/v1/watchlist":
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            return success(currentSnapshot(clientID: clientID).watchlist, requestID: requestID)
        case "/v1/subscriptions":
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            return success(currentSnapshot(clientID: clientID).subscriptions, requestID: requestID)
        case "/v1/ledger":
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            return success(currentSnapshot(clientID: clientID).episodeLedger, requestID: requestID)
        case "/v1/theater":
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            return success(currentSnapshot(clientID: clientID).theaterShares, requestID: requestID)
        case "/v1/playback/sessions":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try await createPlaybackSession(request, requestID: requestID)
        case "/v1/playback/sessions/revoke":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try await revokePlaybackSession(request, requestID: requestID)
        case "/v1/playback/progress":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try await updatePlaybackProgress(request, requestID: requestID)
        case let path where path.hasPrefix("/v1/playback/stream/"):
            guard request.method == "GET" || request.method == "HEAD" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try await playbackStream(request, requestID: requestID)
        case "/v1/discover/search":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try await search(request, requestID: requestID)
        case "/v1/imdb-lite/title":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            guard request.body.count <= 1024 else { throw CargoRemoteAPIError.requestTooLarge }
            guard let payload = try? decoder.decode(CargoIMDbLiteTitleRequest.self, from: request.body),
                  let key = CargoIMDbLiteTitleKey(payload.key) else {
                throw CargoRemoteAPIError.badRequest("Use an IMDb ID or a typed TMDB key such as tmdb:tv:125935.")
            }
            return success(try await controller.imdbLiteTitle(for: key), requestID: requestID)
        case "/v1/imdb-lite/season":
            let payload = try imdbLiteRequest(CargoIMDbLiteSeasonRequest.self, from: request)
            guard payload.tmdbID > 0, payload.season > 0 else {
                throw CargoRemoteAPIError.badRequest("Provide a valid TMDB show ID and season number.")
            }
            return success(try await controller.imdbLiteSeason(tmdbID: payload.tmdbID, season: payload.season), requestID: requestID)
        case "/v1/imdb-lite/search":
            let payload = try imdbLiteRequest(CargoIMDbLiteSearchRequest.self, from: request)
            guard let search = payload.validated() else {
                throw CargoRemoteAPIError.badRequest("Provide one title query, company ID, or genre ID and a valid page.")
            }
            return success(try await controller.imdbLiteSearch(search, clientID: clientID), requestID: requestID)
        case "/v1/imdb-lite/genres":
            _ = try imdbLiteRequest([String: String].self, from: request)
            return success(try await controller.imdbLiteGenres(), requestID: requestID)
        case "/v1/imdb-lite/recent":
            let payload = try imdbLiteRequest(CargoIMDbLiteRecentRequest.self, from: request)
            guard payload.isValid else {
                throw CargoRemoteAPIError.badRequest("Choose Movies or TV and a valid page.")
            }
            return success(try await controller.imdbLiteRecent(payload, clientID: clientID), requestID: requestID)
        case "/v1/discover/query":
            let payload = try imdbLiteRequest(CargoDiscoverQuery.self, from: request)
            guard let query = payload.validated() else {
                throw CargoRemoteAPIError.badRequest("Choose Movies or TV, one source that fits it, and a valid page.")
            }
            return success(try await controller.discover(query, clientID: clientID), requestID: requestID)
        case "/v1/discover/streamers":
            let payload = try imdbLiteRequest(CargoDiscoverStreamersRequest.self, from: request)
            return success(try await controller.discoverStreamers(kind: payload.kind), requestID: requestID)
        case "/v1/services":
            _ = try imdbLiteRequest([String: String].self, from: request)
            return success(try await servicesProvider().servicesConfig(), requestID: requestID)
        case "/v1/services/set":
            let payload = try imdbLiteRequest(CargoServicesSetRequest.self, from: request, maxBytes: 16_384)
            guard payload.services.count <= CargoMyService.maxCount else {
                throw CargoRemoteAPIError.badRequest("Choose at most \(CargoMyService.maxCount) services.")
            }
            return success(try await servicesProvider().setServices(payload), requestID: requestID)
        case "/v1/availability":
            let payload = try imdbLiteRequest(CargoAvailabilityRequest.self, from: request)
            return success(try await servicesProvider().availability(key: payload.key), requestID: requestID)
        case "/v1/services/advisor":
            _ = try imdbLiteRequest([String: String].self, from: request)
            return success(try await servicesProvider().advisorReport(), requestID: requestID)
        case "/v1/imdb-lite/companies":
            let payload = try imdbLiteRequest(CargoAPISearchRequest.self, from: request)
            let query = payload.query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty, query.count <= 120 else {
                throw CargoRemoteAPIError.badRequest("Provide a company name.")
            }
            return success(try await controller.imdbLiteCompanies(query: query), requestID: requestID)
        case "/v1/imdb-lite/trending":
            let payload = try imdbLiteRequest(CargoIMDbLiteTrendingRequest.self, from: request)
            guard (1...500).contains(payload.page) else { throw CargoRemoteAPIError.badRequest("Choose a valid page.") }
            return success(try await controller.imdbLiteTrending(page: payload.page, showWatched: payload.showWatched == true, clientID: clientID), requestID: requestID)
        case "/v1/imdb-lite/person":
            let payload = try imdbLiteRequest(CargoIMDbLitePersonRequest.self, from: request)
            guard payload.id > 0 else { throw CargoRemoteAPIError.badRequest("Choose a valid person ID.") }
            return success(try await controller.imdbLitePerson(id: payload.id, clientID: clientID), requestID: requestID)
        case "/v1/imdb-lite/people":
            let payload = try imdbLiteRequest(CargoIMDbLitePeopleRequest.self, from: request)
            let query = payload.query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty, query.count <= 120, (1...500).contains(payload.page) else {
                throw CargoRemoteAPIError.badRequest("Provide a person name and a valid page.")
            }
            return success(try await controller.imdbLitePeople(query: query, page: payload.page), requestID: requestID)
        case "/v1/imdb-lite/bookmark":
            let payload = try imdbLiteRequest(CargoIMDbLiteBookmarkRequest.self, from: request, maxBytes: 16_384)
            return success(try controller.setIMDbLiteBookmark(payload, clientID: clientID), requestID: requestID)
        case "/v1/list-import/extract":
            let payload = try imdbLiteRequest(CargoListImportExtractRequest.self, from: request)
            return success(try await controller.listImportExtract(url: payload.url, clientID: clientID), requestID: requestID)
        case "/v1/list-import/confirm":
            let payload = try imdbLiteRequest(CargoListImportConfirmRequest.self, from: request, maxBytes: 32_768)
            return success(try controller.listImportConfirm(payload, clientID: clientID), requestID: requestID)
        case "/v1/commands":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try await command(request, requestID: requestID, clientID: clientID)
        default:
            throw CargoRemoteAPIError.notFound
        }
    }

    private func servicesProvider() throws -> CargoRemoteServicesProviding {
        guard let provider = controller as? CargoRemoteServicesProviding else {
            throw CargoRemoteAPIError.metadataUnavailable
        }
        return provider
    }

    private func imdbLiteRequest<Body: Decodable>(
        _ type: Body.Type, from request: CargoAPIRequest, maxBytes: Int = 4096
    ) throws -> Body {
        guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
        guard request.body.count <= maxBytes else { throw CargoRemoteAPIError.requestTooLarge }
        guard let payload = try? decoder.decode(type, from: request.body) else {
            throw CargoRemoteAPIError.badRequest("Expected a valid IMDb Lite request.")
        }
        return payload
    }

    private func createPlaybackSession(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        guard request.body.count <= 4096,
              let payload = try? decoder.decode(CargoRemotePlaybackSessionRequest.self, from: request.body) else {
            throw CargoRemoteAPIError.badRequest("Expected a JSON Library item ID and optional season and episode.")
        }
        guard !payload.libraryItemID.isEmpty,
              (payload.season == nil) == (payload.episode == nil),
              payload.season.map({ (0...999).contains($0) }) ?? true,
              payload.episode.map({ (1...9999).contains($0) }) ?? true else {
            throw CargoRemoteAPIError.badRequest("Season and episode must be supplied together with a valid episode number.")
        }
        guard payload.audience?.isKnown ?? true else {
            throw CargoRemoteAPIError.badRequest("Choose me, partner or together.")
        }
        let audience = payload.audience ?? .me
        guard let provider = controller as? CargoRemotePlaybackProviding else {
            throw CargoRemoteAPIError.playbackUnavailable("The resident cannot start playback.")
        }

        do {
            let target = try provider.playbackTarget(
                itemID: payload.libraryItemID,
                season: payload.season,
                episode: payload.episode,
                audience: audience
            )
            let session = try await playbackSessions.create(from: target)
            let now = Date()
            playbackWriters = playbackWriters.filter { $0.value.expiresAt > now }
            playbackWriters[target.progressID] = PlaybackWriter(sessionID: session.id, expiresAt: session.expiresAt)
            return success(session, requestID: requestID)
        } catch let error as CargoPlaybackError {
            switch error {
            case .libraryItemNotFound:
                throw CargoRemoteAPIError.commandTargetNotFound("the selected Library item")
            case .episodeNotFound:
                throw CargoRemoteAPIError.commandTargetNotFound("the selected Library episode")
            case .episodeRequired:
                throw CargoRemoteAPIError.badRequest(error.localizedDescription)
            case .libraryUnavailable, .fileUnavailable, .unsupportedFormat(_):
                throw CargoRemoteAPIError.playbackUnavailable(error.localizedDescription)
            }
        }
    }

    private func revokePlaybackSession(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        guard request.body.count <= 4096,
              let payload = try? decoder.decode(CargoRemotePlaybackSessionRevocation.self, from: request.body) else {
            throw CargoRemoteAPIError.badRequest("Expected a playback session ID.")
        }
        if let key = playbackWriters.first(where: { $0.value.sessionID == payload.id })?.key {
            playbackWriters.removeValue(forKey: key)
        }
        await playbackSessions.revoke(id: payload.id)
        return success(payload, requestID: requestID)
    }

    private func updatePlaybackProgress(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        guard request.body.count <= 4096,
              let update = try? decoder.decode(CargoRemotePlaybackProgressUpdate.self, from: request.body),
              !update.playbackSessionID.isEmpty,
              update.playbackSessionID.count <= 128,
              update.sequence > 0,
              update.positionSeconds.isFinite,
              update.positionSeconds >= 0,
              update.positionSeconds <= 86_400 else {
            throw CargoRemoteAPIError.badRequest("Expected a playback session ID, positive sequence, and valid playback position.")
        }
        guard let provider = controller as? CargoRemotePlaybackProviding else {
            throw CargoRemoteAPIError.playbackUnavailable("The resident cannot save playback progress.")
        }
        let ignored = CargoRemotePlaybackProgressUpdateResult(accepted: false, progress: nil)
        guard let session = await playbackSessions.record(for: update.playbackSessionID),
              var writer = playbackWriters[session.progressID],
              writer.sessionID == session.id else {
            return success(ignored, requestID: requestID)
        }
        if update == writer.lastUpdate, let result = writer.lastResult {
            return success(result, requestID: requestID)
        }
        if let previous = writer.lastUpdate, previous.completed || previous.sequence >= update.sequence {
            return success(ignored, requestID: requestID)
        }
        let result = try provider.persistPlaybackProgress(update, for: session)
        if result.accepted {
            writer.lastUpdate = update
            writer.lastResult = result
            playbackWriters[session.progressID] = writer
        }
        return success(result, requestID: requestID)
    }

    private func playbackStream(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        guard let sessionID = request.queryValue(named: "session"),
              let record = await playbackSessions.record(for: sessionID) else {
            throw CargoRemoteAPIError.playbackUnavailable("This playback session has expired. Start the movie again from Library.")
        }
        let resource = String(request.path.dropFirst("/v1/playback/stream/".count))

        if resource == "master.m3u8" {
            guard record.mode == .hls else { throw CargoRemoteAPIError.notFound }
            return dataResponse(
                statusCode: 200,
                requestID: requestID,
                data: Data(masterPlaylist(for: record).utf8),
                contentType: "application/vnd.apple.mpegurl"
            )
        }

        if resource == "playlist.m3u8" {
            guard record.mode == .hls,
                  let playlist = await playbackSessions.hlsPlaylist(for: record.id) else {
                throw CargoRemoteAPIError.playbackUnavailable("The resident could not load the HLS playlist.")
            }
            return dataResponse(
                statusCode: 200,
                requestID: requestID,
                data: Data(playlist.utf8),
                contentType: "application/vnd.apple.mpegurl"
            )
        }

        if resource.hasPrefix("subtitles/"), resource.hasSuffix(".m3u8") {
            let trackID = String(resource.dropFirst("subtitles/".count).dropLast(".m3u8".count))
            guard let playlist = await playbackSessions.subtitlePlaylist(for: record.id, trackID: trackID) else {
                throw CargoRemoteAPIError.notFound
            }
            return dataResponse(statusCode: 200, requestID: requestID, data: Data(playlist.utf8), contentType: "application/vnd.apple.mpegurl")
        }

        if resource.hasPrefix("subtitles/"), resource.hasSuffix(".vtt") {
            let trackID = String(resource.dropFirst("subtitles/".count).dropLast(".vtt".count))
            guard let data = await playbackSessions.webVTTData(for: record.id, trackID: trackID) else {
                throw CargoRemoteAPIError.notFound
            }
            return dataResponse(statusCode: 200, requestID: requestID, data: data, contentType: "text/vtt; charset=utf-8")
        }

        if resource.hasPrefix("media."), record.mode == .direct,
           resource == "media.\(record.fileURL.pathExtension.lowercased())" {
            return try fileResponse(
                request,
                requestID: requestID,
                fileURL: record.fileURL,
                contentType: Self.mediaContentType(for: record.fileURL)
            )
        }

        guard record.mode == .hls,
              CargoHLSPlan.segmentIndex(fromName: resource) != nil,
              let fileURL = await playbackSessions.hlsFileURL(for: record.id, name: resource) else {
            throw CargoRemoteAPIError.notFound
        }
        return try fileResponse(request, requestID: requestID, fileURL: fileURL, contentType: "video/mp2t")
    }

    private func masterPlaylist(for record: CargoPlaybackSessionRecord) -> String {
        var lines = ["#EXTM3U", "#EXT-X-VERSION:3"]
        if !record.subtitleTracks.isEmpty {
            for track in record.subtitleTracks {
                let name = track.label
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"")
                let language = track.language.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
                lines.append(
                    "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"captions\",NAME=\"\(name)\",LANGUAGE=\"\(language)\",DEFAULT=NO,AUTOSELECT=YES,URI=\"/v1/playback/stream/subtitles/\(track.id).m3u8?session=\(record.id)\""
                )
            }
            lines.append("#EXT-X-STREAM-INF:BANDWIDTH=8000000,SUBTITLES=\"captions\"")
        } else {
            lines.append("#EXT-X-STREAM-INF:BANDWIDTH=8000000")
        }
        lines.append("/v1/playback/stream/playlist.m3u8?session=\(record.id)")
        return lines.joined(separator: "\n") + "\n"
    }

    private func fileResponse(
        _ request: CargoAPIRequest,
        requestID: String,
        fileURL: URL,
        contentType: String
    ) throws -> CargoAPIResponse {
        let size = Int64((try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        guard size > 0 else {
            throw CargoRemoteAPIError.playbackUnavailable("This media file is empty or unavailable.")
        }
        var headers = playbackHeaders
        headers["Accept-Ranges"] = "bytes"

        switch TheaterByteRange.parse(header: request.headers["range"], fileSize: size) {
        case .unsatisfiable:
            headers["Content-Range"] = "bytes */\(size)"
            return CargoAPIResponse(statusCode: 416, requestID: requestID, body: Data(), contentType: contentType, headers: headers)
        case .full(let offset, let length):
            headers["Content-Length"] = String(length)
            let slice = TheaterFileSlice(fileURL: fileURL, offset: offset, length: length, totalSize: size)
            return CargoAPIResponse(
                statusCode: 200,
                requestID: requestID,
                body: Data(),
                contentType: contentType,
                headers: headers,
                fileSlice: request.method == "HEAD" ? nil : slice
            )
        case .partial(let offset, let length):
            headers["Content-Range"] = "bytes \(offset)-\(offset + length - 1)/\(size)"
            headers["Content-Length"] = String(length)
            let slice = TheaterFileSlice(fileURL: fileURL, offset: offset, length: length, totalSize: size)
            return CargoAPIResponse(
                statusCode: 206,
                requestID: requestID,
                body: Data(),
                contentType: contentType,
                headers: headers,
                fileSlice: request.method == "HEAD" ? nil : slice
            )
        }
    }

    private func dataResponse(statusCode: Int, requestID: String, data: Data, contentType: String) -> CargoAPIResponse {
        var headers = playbackHeaders
        headers["Content-Length"] = String(data.count)
        return CargoAPIResponse(statusCode: statusCode, requestID: requestID, body: data, contentType: contentType, headers: headers)
    }

    private var playbackHeaders: [String: String] {
        [
            "Cache-Control": "no-store",
            "Referrer-Policy": "no-referrer",
            "X-Content-Type-Options": "nosniff",
            "X-Robots-Tag": "noindex, nofollow, noarchive"
        ]
    }

    private static func mediaContentType(for fileURL: URL) -> String {
        switch fileURL.pathExtension.lowercased() {
        case "m4v": "video/x-m4v"
        case "mov": "video/quicktime"
        case "mp4": "video/mp4"
        default: "application/octet-stream"
        }
    }

    private func search(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        guard request.body.count <= 64 * 1024 else {
            throw CargoRemoteAPIError.requestTooLarge
        }
        let payload: CargoAPISearchRequest
        do {
            payload = try decoder.decode(CargoAPISearchRequest.self, from: request.body)
        } catch {
            throw CargoRemoteAPIError.badRequest("Expected a JSON body with a query string.")
        }
        let query = payload.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            throw CargoRemoteAPIError.badRequest("The query cannot be empty.")
        }
        return success(try await controller.search(query: query), requestID: requestID)
    }

    private func events(_ request: CargoAPIRequest, requestID: String, clientID: UUID?) throws -> CargoAPIResponse {
        let since: UInt64?
        if let value = URLComponents(string: "http://cargo.local\(request.uri)")?.queryItems?.first(where: { $0.name == "since" })?.value {
            guard let parsed = UInt64(value) else {
                throw CargoRemoteAPIError.badRequest("The since value must be an unsigned integer.")
            }
            since = parsed
        } else {
            since = nil
        }
        return success(
            eventFeed.event(since: since, snapshot: currentSnapshot(clientID: clientID)),
            requestID: requestID
        )
    }

    private func command(_ request: CargoAPIRequest, requestID: String, clientID: UUID?) async throws -> CargoAPIResponse {
        guard request.body.count <= 64 * 1024 else {
            throw CargoRemoteAPIError.requestTooLarge
        }

        let command: CargoRemoteCommand
        do {
            command = try decoder.decode(CargoRemoteCommand.self, from: request.body)
        } catch {
            throw CargoRemoteAPIError.badRequest("Expected a JSON remote command.")
        }

        do {
            let snapshot = try await controller.execute(command, clientID: clientID)
            return success(snapshot, requestID: requestID)
        } catch let error as CargoRemoteControlError {
            switch error {
            case .targetNotFound(let target):
                throw CargoRemoteAPIError.commandTargetNotFound(target)
            }
        } catch let error as LocalizedError {
            throw CargoRemoteAPIError.commandFailed(error.errorDescription ?? "Cargo rejected the command.")
        }
    }

    // MARK: - Player channel

    private func postPlayerState(_ request: CargoAPIRequest, requestID: String, clientID: UUID?) throws -> CargoAPIResponse {
        let peer = try connectedPeer(clientID, what: "A screen")
        let state: CargoRemotePlayerState = try decodePresenceBody(
            request,
            message: "Expected a JSON player state."
        )
        guard state.positionSeconds.isFinite, state.positionSeconds >= 0, state.positionSeconds <= 86_400 * 2,
              state.durationSeconds.map({ $0.isFinite && $0 >= 0 }) ?? true,
              state.subtitleTracks.count <= 64, state.audioTracks.count <= 64,
              (state.title?.count ?? 0) <= 500, (state.errorMessage?.count ?? 0) <= 500,
              (state.libraryItemID?.count ?? 0) <= 256 else {
            throw CargoRemoteAPIError.badRequest("The player state has an invalid position, duration, text, or track list.")
        }
        return success(playerRegistry.update(state, peer: peer), requestID: requestID)
    }

    private func postPlayerCommand(_ request: CargoAPIRequest, requestID: String, clientID: UUID?) throws -> CargoAPIResponse {
        guard request.body.count <= 8 * 1024 else { throw CargoRemoteAPIError.requestTooLarge }
        let body: CargoRemotePlayerCommandRequest
        do {
            body = try decoder.decode(CargoRemotePlayerCommandRequest.self, from: request.body)
        } catch {
            throw CargoRemoteAPIError.badRequest("Expected a JSON player command with a target and an action.")
        }
        try validate(body.action)
        let peer = presenceRegistry.peer(id: body.target)
        let known = knownScreens.screen(id: body.target)
        let route = CargoKnownScreen.route(
            action: body.action,
            online: peer != nil,
            suspended: peer.map { playerRegistry.isSuspended($0.id, connectedAt: $0.connectedAt) } ?? false,
            known: known,
            devices: waker?.wakeDevices ?? []
        )
        var wakeTarget: CargoWakeTarget?
        switch route {
        case .reject(.offline):
            throw CargoRemoteAPIError.playerTargetOffline(body.target)
        case .reject(.notLinked):
            throw CargoRemoteAPIError.playerTargetNotLinked(known?.name ?? body.target.uuidString.lowercased())
        case .deliver:
            break
        case .deliverAndWake(let target):
            wakeTarget = target
        }
        let issuerName = body.issuedByName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = [issuerName, clientID.flatMap { presenceRegistry.peer(id: $0)?.name }, "cargoctl"]
            .compactMap { $0 }
            .first { !$0.isEmpty } ?? "cargoctl"
        let command = CargoRemotePlayerCommand(
            targetScreenID: body.target,
            issuedByClientID: clientID,
            issuedByName: String(name.prefix(120)),
            issuedAt: Date(),
            action: body.action
        )
        do {
            try playerRegistry.enqueue(command)
        } catch {
            throw CargoRemoteAPIError.playerQueueFull
        }
        if let wakeTarget, let known {
            startWake(known, target: wakeTarget, force: false)
        }
        return success(command, requestID: requestID)
    }

    // MARK: - Screens and wake

    private func startWake(_ screen: CargoKnownScreen, target: CargoWakeTarget, force: Bool) {
        guard let waker else { return }
        let now = Date()
        if !force, let started = wakeStartedAt[screen.id], now.timeIntervalSince(started) < Self.wakeCooldownSeconds {
            return
        }
        wakeStartedAt[screen.id] = now
        Task { @MainActor in _ = await waker.wake(target, screenName: screen.name) }
    }

    private func screenInfos(now: Date = Date()) -> [CargoScreenInfo] {
        let devices = waker?.wakeDevices ?? []
        return knownScreens.sorted().map { screen in
            let peer = presenceRegistry.peer(id: screen.id, now: now)
            let target = screen.wakeTarget(devices: devices)
            let mode: String
            switch screen.wakeLink {
            case .automatic: mode = "automatic"
            case .none: mode = "none"
            case .device: mode = "device"
            }
            return CargoScreenInfo(
                id: screen.id,
                name: screen.name,
                online: peer != nil,
                suspended: peer.map { playerRegistry.isSuspended($0.id, connectedAt: $0.connectedAt, now: now) } ?? false,
                lastSeenAt: peer?.lastSeenAt ?? screen.lastSeenAt,
                wakeLink: mode,
                appleTV: target?.deviceName
            )
        }
    }

    private func postScreenWake(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        struct Body: Decodable { let target: UUID }
        guard request.body.count <= 1024, let body = try? decoder.decode(Body.self, from: request.body) else {
            throw CargoRemoteAPIError.badRequest("Expected a JSON body with a target screen ID.")
        }
        guard let screen = knownScreens.screen(id: body.target) else {
            throw CargoRemoteAPIError.playerTargetOffline(body.target)
        }
        guard let waker, let target = screen.wakeTarget(devices: waker.wakeDevices) else {
            throw CargoRemoteAPIError.playerTargetNotLinked(screen.name)
        }
        wakeStartedAt[screen.id] = Date()
        let outcome = await waker.wake(target, screenName: screen.name)
        guard outcome.succeeded else { throw CargoRemoteAPIError.commandFailed(outcome.message) }
        return success(CargoScreenWakeResult(screenID: screen.id, screenName: screen.name, appleTV: target.deviceName, message: outcome.message), requestID: requestID)
    }

    private func nextPlayerCommand(_ request: CargoAPIRequest, requestID: String, clientID: UUID?) async throws -> CargoAPIResponse {
        let screen = try connectedPeer(clientID, what: "A screen")
        var after: UUID?
        if let raw = request.queryValue(named: "after"), !raw.isEmpty {
            guard let parsed = UUID(uuidString: raw) else {
                throw CargoRemoteAPIError.badRequest("The after value must be a command ID.")
            }
            after = parsed
        }
        var wait = 0
        if let raw = request.queryValue(named: "wait") {
            guard let parsed = Int(raw), parsed >= 0 else {
                throw CargoRemoteAPIError.badRequest("The wait value must be a number of seconds.")
            }
            wait = min(parsed, CargoRemotePlayerRegistry.maximumWaitSeconds)
        }
        let command = await playerRegistry.next(for: screen.id, after: after, wait: TimeInterval(wait))
        return success(CargoRemotePlayerNextCommand(command: command), requestID: requestID)
    }

    private func connectedPeer(_ clientID: UUID?, what: String) throws -> CargoRemotePeer {
        guard let clientID else {
            throw CargoRemoteAPIError.badRequest("\(what) must send the X-Cargo-Client-ID header.")
        }
        guard let peer = presenceRegistry.peer(id: clientID) else {
            throw CargoRemoteAPIError.presencePeerNotFound(clientID)
        }
        return peer
    }

    private func validate(_ action: CargoRemotePlayerAction) throws {
        let invalid = CargoRemoteAPIError.badRequest("The player command has an invalid value.")
        switch action {
        case .setAudience(let audience):
            guard audience.isKnown else { throw invalid }
        case .play(let id, let season, let episode, let startAt, let audience):
            guard !id.isEmpty, id.count <= 256, audience?.isKnown ?? true,
                  (season == nil) == (episode == nil),
                  (season ?? 1) > 0, (episode ?? 1) > 0,
                  startAt.map({ $0.isFinite && $0 >= 0 && $0 <= 86_400 * 2 }) ?? true else { throw invalid }
        case .seek(let seconds):
            guard seconds.isFinite, seconds >= 0, seconds <= 86_400 * 2 else { throw invalid }
        case .skip(let seconds):
            guard seconds.isFinite, abs(seconds) <= 86_400 else { throw invalid }
        case .setSubtitle(let id):
            guard (id?.count ?? 0) <= 256, id?.isEmpty != true else { throw invalid }
        case .setAudio(let id):
            guard !id.isEmpty, id.count <= 256 else { throw invalid }
        case .sleepTimer(let setting):
            if case .minutes(let value) = setting, !(1...600).contains(value) { throw invalid }
        case .pause, .resume, .nextEpisode, .stop:
            break
        }
    }

    private func registerPresence(_ request: CargoAPIRequest, requestID: String) throws -> CargoAPIResponse {
        let registration: CargoRemotePresenceRegistration = try decodePresenceBody(
            request,
            message: "Expected a JSON Cargo client registration."
        )
        let name = registration.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 120 else {
            throw CargoRemoteAPIError.badRequest("The Cargo client name must be between 1 and 120 characters.")
        }
        let presence = presenceRegistry.register(CargoRemotePresenceRegistration(
            id: registration.id,
            name: name,
            platform: registration.platform,
            owner: registration.owner?.isKnown == true ? registration.owner : nil
        ))
        if let peer = presence.clients.first(where: { $0.id == registration.id }) {
            knownScreens.record(peer)
        }
        return success(presence, requestID: requestID)
    }

    private func heartbeatPresence(_ request: CargoAPIRequest, requestID: String) throws -> CargoAPIResponse {
        let heartbeat: CargoRemotePresenceHeartbeat = try decodePresenceBody(
            request,
            message: "Expected a JSON Cargo client heartbeat."
        )
        guard let presence = presenceRegistry.heartbeat(heartbeat) else {
            throw CargoRemoteAPIError.presencePeerNotFound(heartbeat.id)
        }
        return success(presence, requestID: requestID)
    }

    private func unregisterPresence(_ request: CargoAPIRequest, requestID: String) throws -> CargoAPIResponse {
        let heartbeat: CargoRemotePresenceHeartbeat = try decodePresenceBody(
            request,
            message: "Expected a JSON Cargo client identity."
        )
        guard let presence = presenceRegistry.unregister(heartbeat) else {
            throw CargoRemoteAPIError.presencePeerNotFound(heartbeat.id)
        }
        return success(presence, requestID: requestID)
    }

    private func decodePresenceBody<Payload: Decodable>(
        _ request: CargoAPIRequest,
        message: String
    ) throws -> Payload {
        guard request.body.count <= 64 * 1024 else {
            throw CargoRemoteAPIError.requestTooLarge
        }
        do {
            return try decoder.decode(Payload.self, from: request.body)
        } catch {
            throw CargoRemoteAPIError.badRequest(message)
        }
    }

    private func isAuthorized(_ request: CargoAPIRequest) -> Bool {
        guard let authorization = request.headers["authorization"] else { return false }
        let parts = authorization.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return false }
        return constantTimeEquals(parts[1], token)
    }

    private func clientID(from request: CargoAPIRequest) throws -> UUID? {
        guard let rawValue = request.headers["x-cargo-client-id"] else { return nil }
        guard let id = UUID(uuidString: rawValue) else {
            throw CargoRemoteAPIError.badRequest("The X-Cargo-Client-ID header must contain a UUID.")
        }
        return id
    }

    private func isPublicDiscovery(_ request: CargoAPIRequest) -> Bool {
        request.path == "/v1/discovery" && request.method == "GET"
    }

    /// A screen has no token yet. These two routes are open and rate limited.
    private func isPublicPairing(_ request: CargoAPIRequest) -> Bool {
        request.method == "POST" && (request.path == "/v1/pairing/requests" || request.path == "/v1/pairing/poll")
    }

    private func createPairing(_ request: CargoAPIRequest, requestID: String) throws -> CargoAPIResponse {
        guard request.body.count <= 1024,
              let payload = try? decoder.decode(CargoScreenPairingRequest.self, from: request.body) else {
            throw CargoRemoteAPIError.badRequest("Expected a JSON screen name.")
        }
        do {
            let created = try screenPairings.create(
                screenName: payload.screenName,
                platform: payload.platform,
                address: request.remoteAddress
            )
            logger.info("pairing requested \(created.requestID.uuidString.lowercased(), privacy: .public)")
            let resident = presenceRegistry.snapshot()
            return success(
                CargoScreenPairingTicket(
                    requestID: created.requestID,
                    code: created.code,
                    secret: created.secret,
                    expiresAt: created.expiresAt,
                    residentID: presenceRegistry.residentID,
                    residentName: resident.residentName
                ),
                requestID: requestID
            )
        } catch CargoScreenPairingStore.StoreError.rateLimited {
            throw CargoRemoteAPIError.pairingRateLimited
        } catch CargoScreenPairingStore.StoreError.tooManyOpenRequests {
            throw CargoRemoteAPIError.pairingFull
        }
    }

    private func pollPairing(_ request: CargoAPIRequest, requestID: String) throws -> CargoAPIResponse {
        guard request.body.count <= 1024,
              let payload = try? decoder.decode(CargoScreenPairingPoll.self, from: request.body),
              payload.secret.utf8.count <= 128 else {
            throw CargoRemoteAPIError.badRequest("Expected a JSON request ID and secret.")
        }
        do {
            let state = try screenPairings.poll(
                requestID: payload.requestID,
                secret: payload.secret,
                address: request.remoteAddress
            )
            // The shared resident token goes only to the screen that holds the
            // secret, once, in this response body.
            return success(
                CargoScreenPairingStatus(state: state, token: state == .approved ? token : nil),
                requestID: requestID
            )
        } catch CargoScreenPairingStore.StoreError.rateLimited {
            throw CargoRemoteAPIError.pairingRateLimited
        }
    }

    private func decidePairing(_ request: CargoAPIRequest, approve: Bool, requestID: String) throws -> CargoAPIResponse {
        guard request.body.count <= 1024,
              let payload = try? decoder.decode(CargoScreenPairingDecision.self, from: request.body),
              payload.requestID != nil || payload.code != nil else {
            throw CargoRemoteAPIError.badRequest("Send a request ID or a 6-digit code.")
        }
        if let code = payload.code, !CargoScreenPairingCode.isValid(code) {
            throw CargoRemoteAPIError.badRequest("The code has 6 digits.")
        }
        do {
            let result = approve
                ? try screenPairings.approve(requestID: payload.requestID, code: payload.code)
                : try screenPairings.deny(requestID: payload.requestID, code: payload.code)
            logger.info("pairing \(approve ? "approved" : "denied", privacy: .public) \(result.requestID.uuidString.lowercased(), privacy: .public)")
            return success(result, requestID: requestID)
        } catch CargoScreenPairingStore.DecisionError.notFound {
            throw CargoRemoteAPIError.pairingNotFound
        } catch CargoScreenPairingStore.DecisionError.codeMismatch {
            throw CargoRemoteAPIError.pairingCodeMismatch
        }
    }

    private func isPlaybackStreamRequest(_ request: CargoAPIRequest) -> Bool {
        (request.method == "GET" || request.method == "HEAD")
            && request.path.hasPrefix("/v1/playback/stream/")
    }

    private func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        guard left.count == right.count else { return false }
        var difference: UInt8 = 0
        for index in left.indices {
            difference |= left[index] ^ right[index]
        }
        return difference == 0
    }

    private func success<Payload: Codable>(
        _ payload: Payload,
        requestID: String
    ) -> CargoAPIResponse {
        let envelope = CargoAPIEnvelope.success(payload, requestID: requestID)
        return response(statusCode: 200, envelope: envelope, requestID: requestID)
    }

    private func failure(_ error: CargoRemoteAPIError, requestID: String) -> CargoAPIResponse {
        let details = error.response
        let envelope = CargoAPIEnvelope<EmptyPayload>.failure(
            CargoAPIError(code: details.code, message: details.message),
            requestID: requestID
        )
        return response(statusCode: details.statusCode, envelope: envelope, requestID: requestID)
    }

    private func response<Payload: Codable>(
        statusCode: Int,
        envelope: CargoAPIEnvelope<Payload>,
        requestID: String
    ) -> CargoAPIResponse {
        let body = (try? encoder.encode(envelope)) ?? Data(
            #"{"ok":false,"requestID":"\#(requestID)","data":null,"error":{"code":"internal_error","message":"Cargo could not encode the response."}}"#.utf8
        )
        return CargoAPIResponse(statusCode: statusCode, requestID: requestID, body: body)
    }

    private struct EmptyPayload: Codable {}
}

/// Small transport client for a future remote UI or companion app. It speaks
/// the same envelope and command contract as CargoRemoteAPIRouter.
final class CargoRemoteAPIClient: @unchecked Sendable {
    enum ClientError: LocalizedError {
        case invalidResponse
        case api(CargoAPIError)
        case malformedResponse

        var errorDescription: String? {
            switch self {
            case .invalidResponse:
                "Cargo returned an invalid HTTP response."
            case .api(let error):
                "Cargo API error \(error.code): \(error.message)"
            case .malformedResponse:
                "Cargo returned malformed API data."
            }
        }
    }

    let baseURL: URL
    private let token: String
    private let clientID: UUID?
    private let session: URLSession
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(baseURL: URL, token: String, clientID: UUID? = nil, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.token = token
        self.clientID = clientID
        self.session = session
        self.encoder = JSONEncoder()
        self.decoder = JSONDecoder()
        self.decoder.dateDecodingStrategy = .iso8601
    }

    static func discover(at baseURL: URL, session: URLSession = .shared) async throws -> CargoRemoteDiscovery {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/discovery"))
        request.httpMethod = "GET"
        // A relayed (DERP) tailnet peer can take a couple of seconds to answer;
        // offline peers fail fast on their own, so the ceiling costs nothing.
        request.timeoutInterval = 3
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode < 300 else {
            throw ClientError.invalidResponse
        }
        let decoder = JSONDecoder()
        let envelope = try decoder.decode(CargoAPIEnvelope<CargoRemoteDiscovery>.self, from: data)
        guard envelope.ok, let discovery = envelope.data, discovery.service == "Cargo" else {
            throw ClientError.malformedResponse
        }
        return discovery
    }

    func health() async throws -> CargoAPIHealth {
        try await get("/v1/health")
    }

    func snapshot() async throws -> CargoRemoteSnapshot {
        try await get("/v1/state")
    }

    func events(since: UInt64? = nil) async throws -> CargoRemoteEvent {
        var components = URLComponents(url: baseURL.appendingPathComponent("v1/events"), resolvingAgainstBaseURL: false)
        if let since {
            components?.queryItems = [URLQueryItem(name: "since", value: String(since))]
        }
        guard let url = components?.url else { throw ClientError.invalidResponse }
        return try await request(url: url)
    }

    func presence() async throws -> CargoRemotePresence {
        try await get("/v1/presence")
    }

    func registerPresence(_ registration: CargoRemotePresenceRegistration) async throws -> CargoRemotePresence {
        try await post("/v1/presence/register", body: registration)
    }

    func heartbeatPresence(clientID: UUID) async throws -> CargoRemotePresence {
        try await post(
            "/v1/presence/heartbeat",
            body: CargoRemotePresenceHeartbeat(id: clientID)
        )
    }

    func unregisterPresence(clientID: UUID) async throws -> CargoRemotePresence {
        try await post(
            "/v1/presence/unregister",
            body: CargoRemotePresenceHeartbeat(id: clientID)
        )
    }

    func search(query: String) async throws -> CargoRemoteSearchState {
        try await post("v1/discover/search", body: CargoAPISearchRequest(query: query))
    }

    func imdbLiteTitle(key: String) async throws -> CargoIMDbLiteTitle {
        try await post("v1/imdb-lite/title", body: CargoIMDbLiteTitleRequest(key: key))
    }

    func imdbLiteSeason(tmdbID: Int, season: Int) async throws -> CargoIMDbLiteSeason {
        try await post("v1/imdb-lite/season", body: CargoIMDbLiteSeasonRequest(tmdbID: tmdbID, season: season))
    }

    func imdbLiteSearch(_ request: CargoIMDbLiteSearchRequest) async throws -> CargoIMDbLiteSearchPage {
        try await post("v1/imdb-lite/search", body: request)
    }

    func imdbLiteGenres() async throws -> [CargoIMDbLiteGenre] {
        try await post("v1/imdb-lite/genres", body: [String: String]())
    }

    func discover(_ query: CargoDiscoverQuery) async throws -> CargoIMDbLiteSearchPage {
        try await post("v1/discover/query", body: query)
    }

    func discoverStreamers(kind: CargoDiscoverKind) async throws -> [CargoDiscoverStreamer] {
        try await post("v1/discover/streamers", body: CargoDiscoverStreamersRequest(kind: kind))
    }

    func servicesConfig() async throws -> CargoServicesConfig {
        try await post("v1/services", body: [String: String]())
    }

    func setServices(_ services: [CargoMyService]) async throws -> CargoServicesConfig {
        try await post("v1/services/set", body: CargoServicesSetRequest(services: services))
    }

    func availability(key: String) async throws -> CargoTitleAvailability {
        try await post("v1/availability", body: CargoAvailabilityRequest(key: key))
    }

    func advisorReport() async throws -> CargoAdvisorReport {
        try await post("v1/services/advisor", body: [String: String]())
    }

    func imdbLiteRecent(_ request: CargoIMDbLiteRecentRequest) async throws -> CargoIMDbLiteSearchPage {
        try await post("v1/imdb-lite/recent", body: request)
    }

    func imdbLiteCompanies(query: String) async throws -> [CargoIMDbLiteCompany] {
        try await post("v1/imdb-lite/companies", body: CargoAPISearchRequest(query: query))
    }

    func imdbLiteTrending(page: Int) async throws -> CargoIMDbLiteSearchPage {
        try await post("v1/imdb-lite/trending", body: CargoIMDbLiteTrendingRequest(page: page, showWatched: nil))
    }

    func imdbLitePerson(id: Int) async throws -> CargoIMDbLitePerson {
        try await post("v1/imdb-lite/person", body: CargoIMDbLitePersonRequest(id: id))
    }

    func imdbLitePeople(query: String, page: Int) async throws -> CargoIMDbLitePeoplePage {
        try await post("v1/imdb-lite/people", body: CargoIMDbLitePeopleRequest(query: query, page: page))
    }

    func setIMDbLiteBookmark(_ request: CargoIMDbLiteBookmarkRequest) async throws -> CargoRemoteSnapshot {
        try await post("v1/imdb-lite/bookmark", body: request)
    }

    func listImportExtract(url: String) async throws -> CargoListImportReview {
        try await post("v1/list-import/extract", body: CargoListImportExtractRequest(url: url), timeout: 300)
    }

    func listImportConfirm(_ request: CargoListImportConfirmRequest) async throws -> CargoListImportResult {
        try await post("v1/list-import/confirm", body: request)
    }

    func createPlaybackSession(
        itemID: String,
        season: Int? = nil,
        episode: Int? = nil,
        audience: CargoAudienceID? = nil
    ) async throws -> CargoRemotePlaybackSession {
        var playback: CargoRemotePlaybackSession = try await post(
            "v1/playback/sessions",
            body: CargoRemotePlaybackSessionRequest(libraryItemID: itemID, season: season, episode: episode, audience: audience)
        )

        // The resident returns only a relative playback route. Resolve it on
        // the paired host so a malformed response cannot redirect AVPlayer.
        guard let components = URLComponents(string: playback.playbackURL),
              components.scheme == nil,
              components.host == nil,
              components.path.hasPrefix("/v1/playback/stream/"),
              let queryItems = components.queryItems,
              queryItems.count == 1,
              queryItems[0].name == "session",
              queryItems[0].value == playback.id,
              let resolvedURL = URL(string: playback.playbackURL, relativeTo: baseURL)?.absoluteURL,
              resolvedURL.scheme?.lowercased() == baseURL.scheme?.lowercased(),
              resolvedURL.host?.lowercased() == baseURL.host?.lowercased(),
              resolvedURL.port == baseURL.port else {
            throw ClientError.malformedResponse
        }
        playback.playbackURL = resolvedURL.absoluteString
        return playback
    }

    func revokePlaybackSession(id: String) async throws {
        let payload = CargoRemotePlaybackSessionRevocation(id: id)
        let _: CargoRemotePlaybackSessionRevocation = try await post("v1/playback/sessions/revoke", body: payload)
    }

    func updatePlaybackProgress(_ update: CargoRemotePlaybackProgressUpdate) async throws -> CargoRemotePlaybackProgressUpdateResult {
        try await post("v1/playback/progress", body: update)
    }

    /// A controller sends one command to one screen.
    func sendPlayerCommand(
        target: UUID, action: CargoRemotePlayerAction, issuedByName: String? = nil
    ) async throws -> CargoRemotePlayerCommand {
        try await post(
            "v1/players/commands",
            body: CargoRemotePlayerCommandRequest(target: target, action: action, issuedByName: issuedByName)
        )
    }

    func execute(_ command: CargoRemoteCommand) async throws -> CargoRemoteSnapshot {
        let body = try encoder.encode(command)
        return try await request(
            url: baseURL.appendingPathComponent("v1/commands"),
            method: "POST",
            body: body
        )
    }

    private func get<Payload: Codable>(_ path: String) async throws -> Payload {
        try await request(url: baseURL.appendingPathComponent(path))
    }

    private func post<Body: Encodable, Payload: Codable>(
        _ path: String, body: Body, timeout: TimeInterval? = nil
    ) async throws -> Payload {
        try await request(
            url: baseURL.appendingPathComponent(path),
            method: "POST",
            body: encoder.encode(body),
            timeout: timeout
        )
    }

    private func request<Payload: Codable>(
        url: URL,
        method: String = "GET",
        body: Data? = nil,
        timeout: TimeInterval? = nil
    ) async throws -> Payload {
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let timeout { request.timeoutInterval = timeout }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let clientID {
            request.setValue(clientID.uuidString, forHTTPHeaderField: "X-Cargo-Client-ID")
        }
        if body != nil {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ClientError.invalidResponse
        }

        let envelope: CargoAPIEnvelope<Payload>
        do {
            envelope = try decoder.decode(CargoAPIEnvelope<Payload>.self, from: data)
        } catch {
            throw ClientError.malformedResponse
        }
        guard http.statusCode < 300, envelope.ok, let payload = envelope.data else {
            throw ClientError.api(
                envelope.error ?? CargoAPIError(code: "invalid_response", message: "Cargo returned an unsuccessful response.")
            )
        }
        return payload
    }
}

/// One copy-pasteable string that carries everything a client needs:
/// `cargo://pair?url=http://host:39817&token=…`. The resident produces it, the
/// client accepts it pasted into the address field or opened as a link.
struct CargoPairingLink: Equatable, Sendable {
    let serverURL: String
    let token: String

    init(serverURL: String, token: String) {
        self.serverURL = serverURL
        self.token = token
    }

    init?(parsing string: String) {
        guard let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        self.init(parsing: url)
    }

    init?(parsing url: URL) {
        guard url.scheme?.lowercased() == "cargo", url.host?.lowercased() == "pair",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let serverURL = items.first(where: { $0.name == "url" })?.value, !serverURL.isEmpty,
              let token = items.first(where: { $0.name == "token" })?.value, !token.isEmpty else {
            return nil
        }
        self.serverURL = serverURL
        self.token = token
    }

    var urlString: String {
        var components = URLComponents()
        components.scheme = "cargo"
        components.host = "pair"
        components.queryItems = [
            URLQueryItem(name: "url", value: serverURL),
            URLQueryItem(name: "token", value: token)
        ]
        // `+` is a valid query character to URLComponents but many decoders
        // read it as a space; encode it so the token survives every paste.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.string ?? "cargo://pair"
    }
}

struct CargoTailscaleServer: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let address: String
    let platform: String

    var displayName: String { "\(name) · \(address)" }
}

enum CargoTailscaleDiscoveryError: LocalizedError, Equatable {
    case notInstalled
    case unavailable
    case invalidStatus
    case commandFailed
    /// The CLI exited 0 but printed a message instead of JSON (the App Store
    /// binary does this when it mistakes itself for the GUI).
    case cliMessage(String)

    var errorDescription: String? {
        switch self {
        case .notInstalled:
            "Tailscale is not installed on this Mac."
        case .unavailable:
            "Tailscale is not connected or its peer list is unavailable."
        case .invalidStatus:
            "Tailscale returned an unrecognized peer list."
        case .commandFailed:
            "Cargo could not read the Tailscale peer list."
        case .cliMessage(let message):
            "Tailscale: \(message)"
        }
    }
}

/// Finds Cargo peers through Tailscale's local CLI, then verifies each peer by
/// asking for Cargo's low-information discovery response. MagicDNS names are
/// preferred, with the peer's 100.x address as a fallback.
@MainActor
final class CargoTailscaleDiscovery {
    private struct Peer: Sendable {
        let name: String
        let normalizedName: String
        let platform: String
        let online: Bool?
        let addresses: [String]
    }

    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func findServers() async throws -> [CargoTailscaleServer] {
        let data = try await Self.runStatus()
        let parsed = try Self.parsePeers(data)
        if let backendState = parsed.backendState, backendState != "Running" {
            throw CargoTailscaleDiscoveryError.cliMessage("not connected (\(backendState)). Open Tailscale and sign in.")
        }
        let candidates = parsed.peers.compactMap { peer -> (String, Peer)? in
            guard peer.online != false,
                  !parsed.selfNames.contains(peer.normalizedName) else { return nil }
            return (peer.name, peer)
        }

        return await withTaskGroup(of: CargoTailscaleServer?.self) { group in
            for (host, node) in candidates {
                group.addTask { [session] in
                    let hosts = [host] + node.addresses.filter { $0 != host }
                    for candidate in hosts {
                        guard let url = URL(string: "http://\(candidate):\(CargoHTTPServer.Configuration.defaultPort)") else { continue }
                        guard let discovery = try? await CargoRemoteAPIClient.discover(at: url, session: session) else { continue }
                        return CargoTailscaleServer(
                            id: discovery.instanceID,
                            name: discovery.name,
                            address: "http://\(candidate):\(discovery.port)",
                            platform: node.platform
                        )
                    }
                    return nil
                }
            }

            var seen = Set<UUID>()
            var servers: [CargoTailscaleServer] = []
            for await server in group {
                guard let server, seen.insert(server.id).inserted else { continue }
                servers.append(server)
            }
            return servers.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    /// This Mac's own MagicDNS name (without the trailing dot), or nil when
    /// Tailscale is missing or not running. Used to build the pairing link.
    static func selfDNSName() async -> String? {
        guard let data = try? await runStatus(),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["BackendState"] as? String) == "Running",
              let name = (root["Self"] as? [String: Any])?["DNSName"] as? String else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return trimmed.isEmpty ? nil : trimmed
    }

    nonisolated static func parseStatus(_ data: Data) throws -> [(name: String, address: String, platform: String)] {
        try parsePeers(data).peers.compactMap { peer in
            guard let address = peer.addresses.first else { return nil }
            return (name: peer.name, address: address, platform: peer.platform)
        }
    }

    private nonisolated static func parsePeers(_ data: Data) throws -> (selfNames: Set<String>, peers: [Peer], backendState: String?) {
        let root: [String: Any]
        do {
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw CargoTailscaleDiscoveryError.invalidStatus
            }
            root = object
        } catch let error as CargoTailscaleDiscoveryError {
            throw error
        } catch {
            // Not JSON at all: surface whatever the CLI actually said.
            if let text = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                throw CargoTailscaleDiscoveryError.cliMessage(String(text.prefix(200)))
            }
            throw CargoTailscaleDiscoveryError.invalidStatus
        }

        func normalized(_ value: String?) -> String? {
            guard let value else { return nil }
            let whitespaceTrimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmed = whitespaceTrimmed.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return trimmed.isEmpty ? nil : trimmed.lowercased()
        }

        func name(from node: [String: Any]) -> String? {
            guard let value = (node["DNSName"] as? String) ?? (node["HostName"] as? String) else {
                return nil
            }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        let selfNode = root["Self"] as? [String: Any]
        let selfNames = Set([
            normalized(selfNode?["DNSName"] as? String),
            normalized(selfNode?["HostName"] as? String)
        ].compactMap { $0 })

        let rawPeerValues: [Any]
        switch root["Peer"] {
        case nil, is NSNull:
            rawPeerValues = []
        case let rawPeers as [String: Any]:
            rawPeerValues = Array(rawPeers.values)
        case let rawPeers as [Any]:
            rawPeerValues = rawPeers
        default:
            throw CargoTailscaleDiscoveryError.invalidStatus
        }
        let peers = rawPeerValues.compactMap { raw -> Peer? in
            guard let node = raw as? [String: Any], let name = name(from: node) else { return nil }
            let addresses = (node["TailscaleIPs"] as? [Any] ?? []).compactMap { $0 as? String }
            return Peer(
                name: name,
                normalizedName: normalized(name) ?? name.lowercased(),
                platform: node["OS"] as? String ?? "Tailscale peer",
                online: node["Online"] as? Bool,
                addresses: addresses
            )
        }
        return (selfNames: selfNames, peers: peers, backendState: root["BackendState"] as? String)
    }

    private static func runStatus() async throws -> Data {
        guard let executable = executablePath() else {
            throw CargoTailscaleDiscoveryError.notInstalled
        }

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                let output = Pipe()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = ["status", "--json"]
                // The App Store Tailscale binary is both the GUI and the CLI and
                // decides which one it is by whether SHLVL is set. A Dock-launched
                // Cargo has no SHLVL, so without this the child tries to start the
                // GUI, prints "The Tailscale GUI failed to start" and exits 0.
                var environment = ProcessInfo.processInfo.environment
                if environment["SHLVL"] == nil { environment["SHLVL"] = "1" }
                process.environment = environment
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                    let data = output.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    guard process.terminationStatus == 0 else {
                        continuation.resume(throwing: CargoTailscaleDiscoveryError.unavailable)
                        return
                    }
                    continuation.resume(returning: data)
                } catch {
                    continuation.resume(throwing: CargoTailscaleDiscoveryError.commandFailed)
                }
            }
        }
    }

    private static func executablePath() -> String? {
        let candidates = [
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
            "/opt/homebrew/bin/tailscale",
            "/usr/local/bin/tailscale"
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

/// A client-mode session used by the same Cargo app when it connects to a
/// resident Cargo. The session owns presence registration and heartbeats; the
/// eventual remote dashboard can consume `snapshot` and `presence` directly.
@MainActor
final class CargoRemoteClientSession {
    static let didChange = Notification.Name("CargoRemoteClientSession.didChange")

    let clientID: UUID
    let defaultClientName: String
    private let keychain: KeychainStore
    private(set) var client: CargoRemoteAPIClient?
    private(set) var presence: CargoRemotePresence?
    private(set) var snapshot: CargoRemoteSnapshot?
    private(set) var status = "Not connected"
    /// Whether the resident answers. The session stays set while the link is down.
    private(set) var link: CargoLinkPhase = .connected
    private var heartbeatTask: Task<Void, Never>?
    private var eventRevision: UInt64?
    private lazy var registration = CargoRemotePresenceRegistration(id: clientID, name: defaultClientName, platform: "macOS")

    var isConnected: Bool { client != nil && presence != nil }

    /// What the connection toast reads. Idle without a session: the Settings
    /// page shows the first connect and its errors.
    var toastInput: CargoConnectionToastRule.Input {
        .init(phase: link, residentName: presence?.residentName, hasSnapshot: snapshot != nil, isFirstConnect: !isConnected)
    }

    func retry() async {
        guard link != .connecting else { return }
        link = .connecting
        notifyChange()
        await refresh()
    }

    init(keychain: KeychainStore = KeychainStore()) {
        self.keychain = keychain
        self.clientID = (try? keychain.ensureRemoteClientID()) ?? UUID()
        self.defaultClientName = Host.current().localizedName ?? "Cargo"
    }

    deinit {
        heartbeatTask?.cancel()
    }

    func connect(baseURLString: String, token: String, clientName: String? = nil) async {
        await disconnect()

        guard let baseURL = Self.baseURL(from: baseURLString) else {
            status = "Enter a valid http:// or https:// Cargo address"
            notifyChange()
            return
        }

        let resolvedToken = token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? keychain.readRemoteClientToken()
            : token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let resolvedToken, !resolvedToken.isEmpty else {
            status = "Paste the resident Cargo token"
            notifyChange()
            return
        }

        do {
            try keychain.saveRemoteClientToken(resolvedToken)
            let remoteClient = CargoRemoteAPIClient(baseURL: baseURL, token: resolvedToken, clientID: clientID)
            _ = try await remoteClient.health()
            let resolvedName = clientName?.trimmingCharacters(in: .whitespacesAndNewlines)
            registration = CargoRemotePresenceRegistration(
                id: clientID,
                name: resolvedName.flatMap { $0.isEmpty ? nil : $0 } ?? defaultClientName,
                platform: "macOS"
            )
            let remotePresence = try await remoteClient.registerPresence(registration)
            let remoteSnapshot = try await remoteClient.snapshot()
            client = remoteClient
            presence = remotePresence
            snapshot = remoteSnapshot
            eventRevision = nil
            status = "Connected to \(remotePresence.residentName)"
            link = .connected
            notifyChange()
            startHeartbeat()
        } catch {
            client = nil
            presence = nil
            snapshot = nil
            status = error.localizedDescription
            notifyChange()
        }
    }

    func refresh() async {
        guard let client else { return }
        do {
            async let remotePresence = client.presence()
            async let remoteSnapshot = client.snapshot()
            presence = try await remotePresence
            snapshot = try await remoteSnapshot
            status = "Connected to \(presence?.residentName ?? "Cargo")"
            link = .connected
        } catch {
            status = error.localizedDescription
            link = .down
        }
        notifyChange()
    }

    func search(query: String) async throws -> CargoRemoteSearchState {
        guard let client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
        return try await client.search(query: query)
    }

    func execute(_ command: CargoRemoteCommand) async throws -> CargoRemoteSnapshot {
        guard let client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
        let remoteSnapshot = try await client.execute(command)
        snapshot = remoteSnapshot
        notifyChange()
        return remoteSnapshot
    }

    func setIMDbLiteBookmark(_ request: CargoIMDbLiteBookmarkRequest) async throws -> CargoRemoteSnapshot {
        guard let client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
        let remoteSnapshot = try await client.setIMDbLiteBookmark(request)
        snapshot = remoteSnapshot
        notifyChange()
        return remoteSnapshot
    }

    func listImportExtract(url: String) async throws -> CargoListImportReview {
        guard let client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
        return try await client.listImportExtract(url: url)
    }

    func listImportConfirm(_ request: CargoListImportConfirmRequest) async throws -> CargoListImportResult {
        guard let client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
        return try await client.listImportConfirm(request)
    }

    func disconnect() async {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        if let client, presence != nil {
            _ = try? await client.unregisterPresence(clientID: clientID)
        }
        client = nil
        presence = nil
        snapshot = nil
        eventRevision = nil
        status = "Not connected"
        notifyChange()
    }

    private func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, let self, let client = self.client else { return }
                do {
                    do {
                        self.presence = try await client.heartbeatPresence(clientID: self.clientID)
                    } catch CargoRemoteAPIClient.ClientError.api(let error) where error.code == "presence_peer_not_found" {
                        // The resident restarted and lost its in-memory registry;
                        // re-register rather than staying "lost" until re-paired.
                        self.presence = try await client.registerPresence(self.registration)
                        self.eventRevision = nil
                    }
                    let event = try await client.events(since: self.eventRevision)
                    self.eventRevision = event.revision
                    if event.changed {
                        if let eventSnapshot = event.snapshot {
                            self.snapshot = eventSnapshot
                        } else {
                            self.snapshot = try await client.snapshot()
                        }
                    }
                    self.status = "Connected to \(self.presence?.residentName ?? "Cargo")"
                    self.link = .connected
                } catch {
                    self.status = "Connection lost: \(error.localizedDescription)"
                    self.link = .down
                }
                self.notifyChange()
            }
        }
    }

    private func notifyChange() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    private static func baseURL(from value: String) -> URL? {
        var normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }
        if !normalized.contains("://") { normalized = "http://\(normalized)" }
        guard let url = URL(string: normalized),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              url.host != nil else { return nil }
        return url
    }
}
