import CargoRemoteKit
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

/// The body of `/v1/diagnostics/streams`. `cargoctl streams` prints it.
struct CargoStreamDiagnostics: Codable, Sendable {
    var generatedAt: Date
    /// The whole Mac, as `/v1/connection/metrics` reports it.
    var macCPUPercent: Double?
    /// Cargo's share of the same scale. Nil until two samples exist.
    var cpuShare: CargoCPUShare?
    var streams: [CargoStreamSnapshot]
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

/// A monotonic change token shared by the resident API and its future
/// streaming transport. The current HTTP transport exposes it as a small,
/// pollable event feed.
@MainActor
final class CargoRemoteEventFeed {
    enum Change: String {
        /// A list, a title, a setting or a status changed: clients need the whole snapshot.
        case content
        /// Only the position of a started title moved.
        case playback
        /// Only the live state of a screen changed.
        case players
    }

    /// Names this run of the resident: revisions start at 0 in each run.
    let epoch = UUID().uuidString
    private(set) var revision: UInt64 = 0
    /// The revision of the last change that needs a new snapshot.
    private(set) var contentRevision: UInt64 = 0
    private(set) var playbackRevision: UInt64 = 0
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var timers: [UUID: Task<Void, Never>] = [:]

    func publish(_ change: Change = .content) {
        revision &+= 1
        switch change {
        case .content: contentRevision = revision
        case .playback: playbackRevision = revision
        case .players: break
        }
        for id in Array(waiters.keys) { resumeWaiter(id) }
    }

    /// Returns when the revision differs from `after`, when `timeout` seconds pass, or when the
    /// calling task is cancelled. It returns at once when the revision already differs.
    func waitForChange(after: UInt64, timeout: TimeInterval) async {
        guard revision == after, timeout > 0 else { return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if Task.isCancelled || revision != after {
                    continuation.resume()
                    return
                }
                waiters[id] = continuation
                timers[id] = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                    self?.resumeWaiter(id)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.resumeWaiter(id) }
        }
    }

    /// Resumes one waiter once. A second call for the same ID does nothing.
    private func resumeWaiter(_ id: UUID) {
        timers.removeValue(forKey: id)?.cancel()
        waiters.removeValue(forKey: id)?.resume()
    }

    func event(since: UInt64?, snapshot: CargoRemoteSnapshot?) -> CargoRemoteEvent {
        let changed = since.map { $0 != revision } ?? true
        return CargoRemoteEvent(
            revision: revision,
            changed: changed,
            snapshot: changed ? snapshot : nil,
            epoch: epoch
        )
    }

    /// True when a client at `since` needs no more than a small update.
    func isLiveOnly(since: UInt64) -> Bool {
        since >= contentRevision && since < revision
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
    /// The Network setting is Off. Only the local CLI token gets an answer. This is not a failed sign-in.
    case remoteAccessOff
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
    /// Approve and deny need a device token or the CLI token (#358).
    case pairingNeedsDeviceToken
    case pairedDeviceNotFound
    case commandFailed(String)
    /// The idempotency key of a command belongs to another command (#411).
    case idempotencyKeyReused
    case metadataUnavailable
    case titleNotFound
    case personNotFound
    case playbackUnavailable(String)
    /// The resident does not know the session: it expired, or the resident
    /// restarted. A retry never works, so the player starts a new session.
    case playbackSessionGone
    case methodNotAllowed
    case requestTooLarge
    case internalFailure

    var response: (statusCode: Int, code: String, message: String) {
        switch self {
        case .unauthorized:
            (401, "unauthorized", "A bearer token is required.")
        case .remoteAccessOff:
            (403, "remote_access_off", "Remote access to this Cargo is off. Turn it on in Settings > Network and access on the Mac.")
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
        case .pairingNeedsDeviceToken:
            (
                403, "pairing_needs_device_token",
                "This device still uses the old shared token, so it cannot add screens. Pair it again with a new pairing link from Cargo on the Mac, or approve the screen on the Mac."
            )
        case .pairedDeviceNotFound:
            (404, "paired_device_not_found", "No paired device has that ID. Run cargoctl devices paired.")
        case .commandFailed(let message):
            (409, "command_failed", message)
        case .idempotencyKeyReused:
            (409, "idempotency_key_reused", "That idempotency key belongs to a different command. Use a new key for each command.")
        case .metadataUnavailable:
            (503, "metadata_unavailable", "Title metadata is unavailable on the resident.")
        case .titleNotFound:
            (404, "title_not_found", "No title matches that IMDb or TMDB ID.")
        case .personNotFound:
            (404, "person_not_found", "No person matches that TMDB ID.")
        case .playbackUnavailable(let message):
            (503, "playback_unavailable", message)
        case .playbackSessionGone:
            (
                CargoPlaybackRecovery.sessionGoneStatus, CargoPlaybackRecovery.sessionGoneCode,
                "This playback session has ended. The player starts a new one."
            )
        case .methodNotAllowed:
            (405, "method_not_allowed", "The HTTP method is not supported for this route.")
        case .requestTooLarge:
            (413, "request_too_large", "The request body is too large.")
        case .internalFailure:
            (500, "internal_error", "Cargo could not complete the request.")
        }
    }
}

/// Who signed a request. A paired device uses its own token. Old clients use
/// the shared resident token. `cargoctl` on this Mac uses the CLI token.
enum CargoAPICaller: Equatable, Sendable {
    case device(UUID)
    case sharedToken
    case localCLI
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
    /// The result of each keyed command for 24 hours (#411). One place for every command.
    private let commandMemory = CargoIdempotencyStore<CargoRemoteCommand, CargoRemoteSnapshot, CargoRemoteCommandResult>(
        record: { $0.commandResult ?? CargoRemoteCommandResult() }
    )
    /// The shared resident token. Old clients still use it until mz rotates it.
    private let token: String
    /// One token for each paired device. The store keeps only hashes.
    private let pairedDevices: CargoPairedDevices
    /// A second secret that only `cargoctl` on this Mac holds. Paired clients never get it.
    private let localCLIToken: String?
    /// The Network setting. With `.off` the router answers only the local CLI token.
    private let networkScope: CargoRemoteNetworkScope
    private var remoteAccessOn: Bool { networkScope.acceptsRemoteClients }
    static let localTheaterSharePath = "/v1/local/theater-share"
    /// The YouTube key and tool check. The key travels in the body, so this route is local-only too.
    static let localYouTubePath = "/v1/local/youtube"
    /// Resident settings and secrets for `cargoctl settings`. A secret travels in the body, so this route is local-only.
    static let localSettingsPath = "/v1/local/settings"
    /// The paired devices and Revoke for `cargoctl devices`. Only the CLI token opens them,
    /// so a paired device cannot list or cut another device.
    static let localDevicesPath = "/v1/local/devices"
    static let localDevicesRevokePath = "/v1/local/devices/revoke"
    /// The calendar feed URL and its token for `cargoctl calendar`. The token travels in the answer, so this route is local-only.
    static let localCalendarPath = "/v1/local/calendar"
    /// Add, remove and refresh cargo.ext.v1 extensions. A token travels in the body, and an extension URL
    /// is a resident decision, so this route is local-only.
    static let localExtensionsPath = "/v1/local/extensions"
    private let encoder: JSONEncoder
    private let decoder = JSONDecoder()
    private let eventFeed: CargoRemoteEventFeed
    private let presenceRegistry: CargoRemotePresenceRegistry
    private let playerRegistry: CargoRemotePlayerRegistry
    private let playbackSessions: CargoPlaybackSessionStore
    private let streamRoute: CargoPlaybackStreamRoute
    private let knownScreens: CargoKnownScreens
    private let screenPairings: CargoScreenPairingStore
    private let waker: CargoScreenWaking?
    private var wakeStartedAt: [UUID: Date] = [:]
    /// A screen that a wake already targeted is not woken again for this long.
    static let wakeCooldownSeconds: TimeInterval = 20
    private var playbackWriters: [String: PlaybackWriter] = [:]
    /// The last player failures, newest last. `cargoctl playback errors` reads them.
    private var recentPlaybackErrors: [CargoPlaybackErrorEntry] = []
    static let recentPlaybackErrorLimit = 50
    private let logger = Logger(subsystem: "app.cargo.Cargo", category: "remote-api")
    private let connectionSampler: CargoConnectionSampler
    private let streamMetrics: CargoStreamMetrics
    private let cpuSampler: CargoProcessCPUSampler
    private let buildThrottle: CargoBuildThrottle?
    private let healthLogger = Logger(subsystem: "app.cargo.Cargo", category: "playback-health")
    private let playbackHooks = CargoPlaybackHookEmitter()

    init(
        controller: CargoRemoteControlling,
        token: String,
        localCLIToken: String? = nil,
        networkScope: CargoRemoteNetworkScope = .localNetwork,
        pairedDevices: CargoPairedDevices = CargoPairedDevices(),
        eventFeed: CargoRemoteEventFeed = CargoRemoteEventFeed(),
        presenceRegistry: CargoRemotePresenceRegistry = CargoRemotePresenceRegistry(),
        playerRegistry: CargoRemotePlayerRegistry? = nil,
        playbackSessions: CargoPlaybackSessionStore = CargoPlaybackSessionStore(),
        knownScreens: CargoKnownScreens = CargoKnownScreens(),
        screenPairings: CargoScreenPairingStore = CargoScreenPairingStore(),
        waker: CargoScreenWaking? = nil,
        connectionSampler: CargoConnectionSampler = CargoConnectionSampler(),
        streamMetrics: CargoStreamMetrics = CargoStreamMetrics(),
        cpuSampler: CargoProcessCPUSampler = CargoProcessCPUSampler(),
        buildThrottle: CargoBuildThrottle? = nil
    ) {
        self.buildThrottle = buildThrottle
        self.streamMetrics = streamMetrics
        self.cpuSampler = cpuSampler
        self.knownScreens = knownScreens
        self.screenPairings = screenPairings
        self.waker = waker
        self.connectionSampler = connectionSampler
        self.controller = controller
        self.token = token
        self.pairedDevices = pairedDevices
        pairedDevices.onRevoke = { [playbackSessions] device in
            let logger = Logger(subsystem: "app.cargo.Cargo", category: "remote-api")
            Task {
                let ended = await playbackSessions.revoke(ownedBy: device)
                if ended > 0 {
                    logger.notice("ended \(ended, privacy: .public) playback session(s) of revoked device \(device.uuidString.lowercased(), privacy: .public)")
                }
            }
        }
        self.localCLIToken = localCLIToken
        self.networkScope = networkScope
        self.eventFeed = eventFeed
        self.presenceRegistry = presenceRegistry
        let players = playerRegistry ?? CargoRemotePlayerRegistry(presence: presenceRegistry)
        self.playerRegistry = players
        players.onChange = { [eventFeed] in eventFeed.publish(.players) }
        players.keepsQueue = { [knownScreens] in knownScreens.contains($0) }
        self.playbackSessions = playbackSessions
        self.streamRoute = CargoPlaybackStreamRoute(sessions: playbackSessions)
        self.encoder = JSONEncoder()
        self.encoder.dateEncodingStrategy = .iso8601
        self.encoder.outputFormatting = [.sortedKeys]
        self.decoder.dateDecodingStrategy = .iso8601
        playbackHooks.connectedScreens = { Set(players.players().map(\.screenID)) }
        playbackHooks.emit = { [weak controller] event in
            (controller as? CargoRemotePlaybackHookEmitting)?.emitPlaybackHook(
                event.kind.event, libraryItemID: event.subject.libraryItemID,
                season: event.subject.season, episode: event.subject.episode
            )
        }
    }

    /// The longest a cached controller snapshot serves while the content
    /// revision stays the same. Some snapshot fields (extension jobs, the
    /// library disk) change without a coordinator notification.
    static let snapshotCacheSeconds: TimeInterval = 10
    private var snapshotCache: [UUID?: (revision: UInt64, at: Date, snapshot: CargoRemoteSnapshot)] = [:]

    /// The controller's snapshot plus the live player states of the registry.
    /// The controller snapshot runs on the main actor and is expensive on a big
    /// library, so one per client serves until the content changes or the cache
    /// ages out. A player report or a playback position does not rebuild it.
    private func currentSnapshot(clientID: UUID?, now: Date = Date()) -> CargoRemoteSnapshot {
        var snapshot: CargoRemoteSnapshot
        if let cached = snapshotCache[clientID], cached.revision == eventFeed.contentRevision,
           now.timeIntervalSince(cached.at) < Self.snapshotCacheSeconds, now >= cached.at {
            snapshot = cached.snapshot
            controller.refreshLiveFields(of: &snapshot)
        } else {
            snapshot = controller.snapshot(clientID: clientID)
            snapshotCache[clientID] = (eventFeed.contentRevision, now, snapshot)
        }
        snapshot.players = playerRegistry.players()
        return snapshot
    }

    func handle(_ request: CargoAPIRequest) async -> CargoAPIResponse {
        let startedAt = DispatchTime.now()
        let requestID = UUID().uuidString.lowercased()
        let response: CargoAPIResponse
        do {
            // Fail closed: with remote access off, nothing but the local CLI token gets an answer.
            if CargoRemoteAccessPolicy.verdict(
                remoteAccessOn: remoteAccessOn,
                isLocalCLI: isLocalCLIAuthorized(request),
                isLocalPlaybackStream: isPlaybackStreamRequest(request)
            ) == .refuseRemoteAccessOff {
                throw CargoRemoteAPIError.remoteAccessOff
            }
            if request.path == Self.localTheaterSharePath {
                // A paired client's token never opens this route.
                guard isLocalCLIAuthorized(request) else { throw CargoRemoteAPIError.unauthorized }
                response = try await localTheaterShare(request, requestID: requestID)
            } else if request.path == Self.localYouTubePath {
                // A paired client's token never opens this route. It carries the API key.
                guard isLocalCLIAuthorized(request) else { throw CargoRemoteAPIError.unauthorized }
                response = try await localYouTube(request, requestID: requestID)
            } else if request.path == Self.localSettingsPath {
                // A paired client's token never opens this route. It carries secrets in.
                guard isLocalCLIAuthorized(request) else { throw CargoRemoteAPIError.unauthorized }
                response = try await localSettings(request, requestID: requestID)
            } else if request.path == Self.localDevicesPath || request.path == Self.localDevicesRevokePath {
                // A paired client's token never opens this route.
                guard isLocalCLIAuthorized(request) else { throw CargoRemoteAPIError.unauthorized }
                response = try localDevices(request, requestID: requestID)
            } else if request.path == Self.localExtensionsPath {
                // A paired client's token never opens this route. It carries extension tokens in.
                guard isLocalCLIAuthorized(request) else { throw CargoRemoteAPIError.unauthorized }
                response = try await localExtensions(request, requestID: requestID)
                snapshotCache.removeAll()
            } else if request.path == Self.localCalendarPath {
                // A paired client's token never opens this route. Its answer can hold the feed token.
                guard isLocalCLIAuthorized(request) else { throw CargoRemoteAPIError.unauthorized }
                response = try await localCalendar(request, requestID: requestID)
            } else if request.path == CargoCalendarFeed.path {
                // Apple Calendar cannot send a header. Only the feed token in the query opens this route, and the
                // feed token opens no other route. `path` strips the query before request logging.
                guard let feed = controller as? CargoCalendarFeedControl,
                      isCalendarFeedAuthorized(request, token: feed.calendarFeedToken) else {
                    throw CargoRemoteAPIError.unauthorized
                }
                guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
                response = CargoAPIResponse(
                    statusCode: 200, requestID: requestID, body: Data(feed.calendarFeedBody(now: Date()).utf8),
                    contentType: "text/calendar; charset=utf-8", headers: ["Cache-Control": "no-store"]
                )
            } else {
                // Playback URLs use a short-lived capability in the query. `path`
                // strips that query before request logging.
                let caller = self.caller(of: request)
                guard caller != nil || isPublicDiscovery(request) || isPublicPairing(request) || isPlaybackStreamRequest(request)
                        || isLocalVideoArtRequest(request) else {
                    throw CargoRemoteAPIError.unauthorized
                }
                if let caller { noteUse(by: caller, request: request) }
                response = try await route(request, requestID: requestID)
                // A command answers before every change it starts has published.
                if request.path == "/v1/commands" || request.path == "/v1/inbox/scan"
                    || request.path.hasPrefix("/v1/extensions/") {
                    snapshotCache.removeAll()
                }
            }
        } catch let error as CargoRemoteAPIError {
            response = failure(error, requestID: requestID)
            if error == .unauthorized {
                // The log line holds the peer and the route, never the token or the query.
                pairedDevices.recordAuthFailure(address: request.remoteAddress, path: request.path)
                logger.notice(
                    "request \(requestID, privacy: .public) failed sign-in #\(self.pairedDevices.authFailures.count, privacy: .public) from \(request.remoteAddress ?? "unknown", privacy: .public) on \(CargoAuthFailureLog.cleanRoute(request.path), privacy: .public)"
                )
            } else {
                let details = error.response
                logger.notice(
                    "request \(requestID, privacy: .public) refused: \(details.code, privacy: .public): \(details.message, privacy: .public)"
                )
            }
        } catch {
            logger.error("request \(requestID, privacy: .public) failed with an unexpected error")
            response = failure(.internalFailure, requestID: requestID)
        }

        let elapsedMS = (DispatchTime.now().uptimeNanoseconds - startedAt.uptimeNanoseconds) / 1_000_000
        logger.info(
            "request \(requestID, privacy: .public) \(request.method, privacy: .public) \(request.path, privacy: .public) -> \(response.statusCode, privacy: .public) in \(elapsedMS, privacy: .public) ms"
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
        case "/v1/connection/metrics":
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            let metrics = connectionSampler.sample()
            logger.info("host metrics: CPU \(metrics.cpuPercent ?? -1, privacy: .public) percent, upload \(metrics.uploadBitsPerSecond ?? -1, privacy: .public) bit/s")
            return success(metrics, requestID: requestID)
        case "/v1/diagnostics/streams":
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            return success(
                CargoStreamDiagnostics(
                    generatedAt: Date(),
                    macCPUPercent: connectionSampler.sample().cpuPercent,
                    cpuShare: cpuSampler.sample(),
                    streams: streamMetrics.streams()
                ),
                requestID: requestID
            )
        case "/v1/diagnostics/keyframes":
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            let progress = await CargoKeyframePrescan.shared.progress()
            return success(progress, requestID: requestID)
        case "/v1/state":
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            return success(currentSnapshot(clientID: clientID), requestID: requestID)
        case "/v1/events":
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try await events(request, requestID: requestID, clientID: clientID)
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
            guard Self.mayDecidePairing(caller(of: request)) else { throw CargoRemoteAPIError.pairingNeedsDeviceToken }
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
        case "/v1/screens/sleep":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try await postScreenSleep(request, requestID: requestID)
        case "/v1/players/state":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try postPlayerState(request, requestID: requestID, clientID: clientID)
        case "/v1/players/state/withdraw":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            let peer = try connectedPeer(clientID, what: "A screen")
            playbackHooks.screenWithdrawn(peer.id)
            return success(CargoRemotePlayerWithdrawal(removed: playerRegistry.remove(screenID: peer.id)), requestID: requestID)
        case "/v1/players/commands":
            switch request.method {
            case "POST": return try await postPlayerCommand(request, requestID: requestID, clientID: clientID)
            case "GET": return success(playerRegistry.commandReceipts(), requestID: requestID)
            default: throw CargoRemoteAPIError.methodNotAllowed
            }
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
        case "/v1/inbox/scan":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            guard request.body.count <= 1024 else { throw CargoRemoteAPIError.requestTooLarge }
            guard let provider = controller as? CargoRemoteInboxProviding else { throw CargoRemoteAPIError.notFound }
            return success(await provider.scanInbox(), requestID: requestID)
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
        case "/v1/playback/errors":
            switch request.method {
            case "POST": return try await logPlaybackError(request, requestID: requestID, clientID: clientID)
            case "GET": return success(Array(recentPlaybackErrors.reversed()), requestID: requestID)
            default: throw CargoRemoteAPIError.methodNotAllowed
            }
        case "/v1/playback/sessions/history":
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            return success(streamMetrics.sessionHistory(), requestID: requestID)
        case "/v1/playback/health":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try recordPlaybackHealth(request, requestID: requestID)
        case "/v1/playback/check":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try await checkPlayback(request, requestID: requestID)
        case "/v1/playback/markers":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try await playbackMarkers(request, requestID: requestID)
        case CargoSeekPreviewRequest.path:
            switch request.method {
            case "GET": return success(await CargoSeekPreviews.shared.status(), requestID: requestID)
            case "POST": return try await makeSeekPreviews(request, requestID: requestID)
            default: throw CargoRemoteAPIError.methodNotAllowed
            }
        case CargoSubtitleSearchRequest.path:
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try await searchSubtitles(request, requestID: requestID)
        case CargoSubtitleGetRequest.path:
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try await getSubtitle(request, requestID: requestID)
        case CargoSubtitleBestRequest.path:
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try await bestSubtitle(request, requestID: requestID)
        case let path where path.hasPrefix(CargoLocalVideoArt.apiPrefix):
            guard request.method == "GET" || request.method == "HEAD" else { throw CargoRemoteAPIError.methodNotAllowed }
            let name = String(path.dropFirst(CargoLocalVideoArt.apiPrefix.count))
            guard let url = CargoLocalVideoArt.shared.fileURL(forThumbnailName: name),
                  let data = try? Data(contentsOf: url) else { throw CargoRemoteAPIError.notFound }
            return CargoAPIResponse(
                statusCode: 200, requestID: requestID, body: request.method == "HEAD" ? Data() : data,
                contentType: "image/jpeg", headers: ["Cache-Control": "private, max-age=604800"]
            )
        case let path where path.hasPrefix("/v1/playback/stream/"):
            guard request.method == "GET" || request.method == "HEAD" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try await streamRoute.serve(request, requestID: requestID)
        case "/v1/discover/search":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try await search(request, requestID: requestID)
        case "/v1/youtube/search":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try await youtubeSearch(request, requestID: requestID)
        case "/v1/youtube/discover":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try await youtubeDiscover(request, requestID: requestID)
        case "/v1/youtube/seeds":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try await youtubeSeeds(request, requestID: requestID)
        case "/v1/youtube/feedback":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try await youtubeFeedback(request, requestID: requestID)
        case "/v1/youtube/video":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try await youtubeVideo(request, requestID: requestID)
        case CargoTitleTriviaRequest.path:
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try await titleTrivia(request, requestID: requestID)
        case CargoTitleConnectionsRequest.path:
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try await titleConnections(request, requestID: requestID)
        case "/v1/youtube/channel":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try await youtubeChannel(request, requestID: requestID)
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
        case "/v1/discover/keywords":
            let payload = try imdbLiteRequest(CargoDiscoverLookupRequest.self, from: request)
            return success(try await discoverExtraProvider().discoverKeywords(query: payload.query), requestID: requestID)
        case "/v1/discover/collections":
            let payload = try imdbLiteRequest(CargoDiscoverLookupRequest.self, from: request)
            return success(try await discoverExtraProvider().discoverCollections(query: payload.query), requestID: requestID)
        case "/v1/discover/networks":
            let payload = try imdbLiteRequest(CargoDiscoverNetworksRequest.self, from: request)
            return success(try await discoverExtraProvider().discoverNetworks(query: payload.query), requestID: requestID)
        case "/v1/discover/views":
            let payload = try imdbLiteRequest(CargoSavedDiscoverViewRequest.self, from: request, maxBytes: 16_384)
            let result = try await discoverExtraProvider().discoverSavedViews(payload)
            if payload.action != .list { eventFeed.publish() }
            return success(result, requestID: requestID)
        case "/v1/discover/custom-networks":
            let payload = try imdbLiteRequest(CargoCustomNetworkRequest.self, from: request)
            let result = try await discoverExtraProvider().discoverCustomNetworks(payload)
            if payload.action != .list { eventFeed.publish() }
            return success(result, requestID: requestID)
        case "/v1/discover/recommendations":
            let payload = try imdbLiteRequest(CargoDiscoverRecommendationsRequest.self, from: request)
            return success(
                try await discoverExtraProvider().discoverRecommendations(
                    kind: payload.kind, showWatched: payload.showWatched, clientID: clientID
                ),
                requestID: requestID
            )
        case "/v1/discover/destinations":
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            return success(try destinationsProvider().discoverDestinations(), requestID: requestID)
        case "/v1/discover/destination":
            let payload = try imdbLiteRequest(CargoDestinationPageRequest.self, from: request, maxBytes: 4096)
            let clean = payload.sanitized()
            guard let id = clean.destinationID, !id.isEmpty else {
                throw CargoRemoteAPIError.badRequest("Give a destinationID.")
            }
            return success(
                try await destinationsProvider().discoverDestination(clean, clientID: clientID),
                requestID: requestID
            )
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
        case "/v1/library/files":
            let payload = try imdbLiteRequest(CargoLibraryFilesRequest.self, from: request, maxBytes: 1024)
            guard payload.isValid else { throw CargoRemoteAPIError.badRequest("Provide a Library item ID.") }
            guard let provider = controller as? CargoRemoteLibraryFilesProviding else { throw CargoRemoteAPIError.notFound }
            guard let files = provider.libraryFiles(itemID: payload.libraryItemID) else { throw CargoRemoteAPIError.notFound }
            return success(files, requestID: requestID)
        case "/v1/services/watchlist":
            _ = try imdbLiteRequest([String: String].self, from: request)
            return success(try await servicesProvider().watchlistServiceReport(), requestID: requestID)
        case "/v1/tonight":
            let payload = try imdbLiteRequest(CargoTonightRequest.self, from: request)
            guard CargoTonight.minutes.contains(payload.minutes),
                  CargoTonight.limits.contains(payload.limit ?? CargoTonight.defaultLimit) else {
                throw CargoRemoteAPIError.badRequest(
                    "Give minutes from \(CargoTonight.minutes.lowerBound) to \(CargoTonight.minutes.upperBound), and a limit from 1 to \(CargoTonight.limits.upperBound)."
                )
            }
            return success(try agentProvider().tonight(payload, now: Date()), requestID: requestID)
        case "/v1/digest":
            let payload = try imdbLiteRequest(CargoDigestRequest.self, from: request)
            guard CargoDigestBuilder.days.contains(payload.days) else {
                throw CargoRemoteAPIError.badRequest("Give days from 1 to \(CargoDigestBuilder.days.upperBound).")
            }
            return success(try await agentProvider().digest(days: payload.days, now: Date()), requestID: requestID)
        case "/v1/diary":
            let payload = try imdbLiteRequest(CargoDiaryRequest.self, from: request)
            guard payload.year.map(CargoViewingDiary.years.contains) ?? true,
                  payload.limit.map(CargoViewingDiary.limits.contains) ?? true else {
                throw CargoRemoteAPIError.badRequest(
                    "Give a year from \(CargoViewingDiary.years.lowerBound) and a limit from 1 to \(CargoViewingDiary.limits.upperBound)."
                )
            }
            return success(try agentProvider().diary(payload), requestID: requestID)
        case "/v1/diary/year":
            let payload = try imdbLiteRequest(CargoYearInReviewRequest.self, from: request)
            guard CargoViewingDiary.years.contains(payload.year) else {
                throw CargoRemoteAPIError.badRequest("Give a year such as 2026.")
            }
            return success(try agentProvider().yearInReview(year: payload.year), requestID: requestID)
        case "/v1/diary/export":
            let payload = try imdbLiteRequest(CargoDiaryExportRequest.self, from: request)
            guard payload.year.map(CargoViewingDiary.years.contains) ?? true else {
                throw CargoRemoteAPIError.badRequest("Give a year such as 2026.")
            }
            return success(try agentProvider().diaryExport(payload), requestID: requestID)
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
            // A page captured in Safari rides along, so this route takes up to the server body limit.
            let payload = try imdbLiteRequest(CargoListImportExtractRequest.self, from: request, maxBytes: 255_000)
            if let id = payload.progressID, !CargoListImportProgressRequest(id: id).isValid {
                throw CargoRemoteAPIError.badRequest("Choose a valid progress ID.")
            }
            return success(try await controller.listImportExtract(payload, clientID: clientID), requestID: requestID)
        case "/v1/list-import/progress", "/v1/list-import/cancel":
            let payload = try imdbLiteRequest(CargoListImportProgressRequest.self, from: request, maxBytes: 1024)
            guard payload.isValid else { throw CargoRemoteAPIError.badRequest("Choose a valid progress ID.") }
            if request.path == "/v1/list-import/cancel" {
                controller.listImportCancel(id: payload.id, clientID: clientID)
                return success(CargoListImportProgressResponse(progress: nil), requestID: requestID)
            }
            return success(
                CargoListImportProgressResponse(progress: controller.listImportProgress(id: payload.id, clientID: clientID)),
                requestID: requestID
            )
        case "/v1/list-import/confirm":
            let payload = try imdbLiteRequest(CargoListImportConfirmRequest.self, from: request, maxBytes: 32_768)
            return success(try controller.listImportConfirm(payload, clientID: clientID), requestID: requestID)
        case "/v1/list-sources":
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            return success(controller.followedListSources(), requestID: requestID)
        case "/v1/list-sources/follow":
            let payload = try imdbLiteRequest(CargoFollowedListFollowRequest.self, from: request, maxBytes: 8_192)
            return success(try controller.followListSource(payload), requestID: requestID)
        case "/v1/list-sources/unfollow":
            let payload = try imdbLiteRequest(CargoFollowedListUnfollowRequest.self, from: request, maxBytes: 1_024)
            return success(try controller.unfollowListSource(payload), requestID: requestID)
        case "/v1/list-sources/pause":
            let payload = try imdbLiteRequest(CargoFollowedListPauseRequest.self, from: request, maxBytes: 1_024)
            return success(try controller.setListSourcePaused(payload), requestID: requestID)
        case "/v1/list-sources/check":
            let payload = try imdbLiteRequest(CargoFollowedListCheckRequest.self, from: request, maxBytes: 1_024)
            return success(try await controller.checkFollowedListSources(payload), requestID: requestID)
        case "/v1/quality/profile":
            if request.method == "GET" {
                return success(controller.hardwareQualityProfile(), requestID: requestID)
            }
            let payload = try imdbLiteRequest(CargoHardwareQualityProfile.self, from: request, maxBytes: 8_192)
            return success(try controller.setHardwareQualityProfile(payload), requestID: requestID)
        case "/v1/quality/upgrades":
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            return success(controller.qualityUpgradeCandidates(), requestID: requestID)
        case "/v1/extensions":
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            return success(try extensionsProvider().listExtensions(), requestID: requestID)
        case "/v1/extensions/jobs":
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            return success(try extensionsProvider().extensionJobs(), requestID: requestID)
        case let path where path.hasPrefix("/v1/extensions/"):
            return try await extensionSubroute(request, requestID: requestID, clientID: clientID)
        case "/v1/commands":
            guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
            return try await command(request, requestID: requestID, clientID: clientID)
        default:
            throw CargoRemoteAPIError.notFound
        }
    }

    // MARK: - Extensions (cargo.ext.v1)

    private func extensionsProvider() throws -> CargoRemoteExtensionsProviding {
        guard let provider = controller as? CargoRemoteExtensionsProviding else { throw CargoRemoteAPIError.notFound }
        return provider
    }

    private func extensionBody<Body: Decodable>(_ type: Body.Type, from request: CargoAPIRequest, maxBytes: Int) throws -> Body {
        guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
        guard request.body.count <= maxBytes else { throw CargoRemoteAPIError.requestTooLarge }
        guard let payload = try? decoder.decode(type, from: request.body) else {
            throw CargoRemoteAPIError.badRequest("Expected a valid extension request.")
        }
        return payload
    }

    /// `POST /v1/extensions/{extID}/catalogs/{catalogID}`, `.../destinations/{destID}`,
    /// `.../actions/{actionID}/options`, `.../actions/{actionID}/run` and `.../jobs/{jobID}/action`.
    /// Each ID must pass `CargoExtensionProtocol.isValidIdentifier`, so no segment can escape the extension.
    private func extensionSubroute(
        _ request: CargoAPIRequest, requestID: String, clientID: UUID?
    ) async throws -> CargoAPIResponse {
        let suffix = String(request.path.dropFirst("/v1/extensions/".count))
        let segments = suffix.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard segments.count == 3 || segments.count == 4 else { throw CargoRemoteAPIError.notFound }
        guard segments.allSatisfy({ !$0.isEmpty }),
              CargoExtensionProtocol.isValidIdentifier(segments[0]),
              CargoExtensionProtocol.isValidIdentifier(segments[2]) else {
            throw CargoRemoteAPIError.badRequest("The extension route has an ID that is not valid.")
        }
        let extensionID = segments[0]
        let targetID = segments[2]
        let provider = try extensionsProvider()
        switch (segments[1], segments.count == 4 ? segments[3] : nil) {
        case ("catalogs", nil):
            let payload = try extensionBody(CargoExtensionCatalogRequest.self, from: request, maxBytes: 4096)
            guard payload.kind == .movie || payload.kind == .tv, payload.page >= 1, (1...100).contains(payload.limit) else {
                throw CargoRemoteAPIError.badRequest("A catalog request needs kind movie or tv, page 1 or more and limit 1 to 100.")
            }
            return success(
                try await provider.extensionCatalog(extensionID: extensionID, catalogID: targetID, request: payload),
                requestID: requestID
            )
        case ("actions", "options"):
            let payload = try extensionBody(CargoExtensionOptionsRequest.self, from: request, maxBytes: 8192)
            return success(
                try await provider.extensionActionOptions(extensionID: extensionID, actionID: targetID, title: payload.title),
                requestID: requestID
            )
        case ("actions", "run"):
            let payload = try extensionBody(CargoExtensionRunRequest.self, from: request, maxBytes: 8192)
            let result = try await provider.runExtensionAction(extensionID: extensionID, actionID: targetID, request: payload)
            eventFeed.publish()
            return success(result, requestID: requestID)
        case ("jobs", "action"):
            let payload = try extensionBody(CargoExtensionJobActionRequest.self, from: request, maxBytes: 1024)
            let result = try await provider.performExtensionJobAction(
                extensionID: extensionID, jobID: targetID, action: payload.action
            )
            eventFeed.publish()
            return success(result, requestID: requestID)
        case ("video", "feed"):
            let videoProvider = try extensionVideoProvider()
            let payload = try extensionBody(CargoExtensionVideoFeedRequest.self, from: request, maxBytes: 4096)
            return success(
                try await videoProvider.extensionVideoFeed(extensionID: extensionID, sourceID: targetID, request: payload),
                requestID: requestID
            )
        case ("video", "search"):
            let videoProvider = try extensionVideoProvider()
            let payload = try extensionBody(CargoExtensionVideoSearchRequest.self, from: request, maxBytes: 4096)
            guard !payload.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CargoRemoteAPIError.badRequest("Enter a search query first.")
            }
            return success(
                try await videoProvider.searchExtensionVideo(extensionID: extensionID, sourceID: targetID, request: payload),
                requestID: requestID
            )
        case ("video", "channel"):
            let videoProvider = try extensionVideoProvider()
            let payload = try extensionBody(CargoExtensionVideoChannelRequest.self, from: request, maxBytes: 4096)
            guard CargoExtensionProtocol.isValidIdentifier(payload.channelID) else {
                throw CargoRemoteAPIError.badRequest("Give a valid channelID.")
            }
            return success(
                try await videoProvider.extensionVideoChannel(extensionID: extensionID, sourceID: targetID, request: payload),
                requestID: requestID
            )
        case ("destinations", nil):
            let provider = try destinationsProvider()
            let payload = try extensionBody(CargoDestinationPageRequest.self, from: request, maxBytes: 4096)
            return success(
                try await provider.extensionDestination(
                    extensionID: extensionID, destinationID: targetID, request: payload.sanitized(), clientID: clientID
                ),
                requestID: requestID
            )
        default:
            throw CargoRemoteAPIError.notFound
        }
    }

    private func destinationsProvider() throws -> CargoRemoteDestinationsProviding {
        guard let provider = controller as? CargoRemoteDestinationsProviding else { throw CargoRemoteAPIError.notFound }
        return provider
    }

    private func extensionVideoProvider() throws -> CargoRemoteExtensionVideoProviding {
        guard let provider = controller as? CargoRemoteExtensionVideoProviding else { throw CargoRemoteAPIError.notFound }
        return provider
    }

    private func localExtensions(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        let payload = try extensionBody(CargoLocalExtensionsRequest.self, from: request, maxBytes: 16 * 1024)
        let summaries = try await extensionsProvider().manageExtensions(payload)
        eventFeed.publish()
        return success(summaries, requestID: requestID)
    }

    private func agentProvider() throws -> CargoRemoteAgentProviding {
        guard let provider = controller as? CargoRemoteAgentProviding else { throw CargoRemoteAPIError.notFound }
        return provider
    }

    private func servicesProvider() throws -> CargoRemoteServicesProviding {
        guard let provider = controller as? CargoRemoteServicesProviding else {
            throw CargoRemoteAPIError.metadataUnavailable
        }
        return provider
    }

    private func discoverExtraProvider() throws -> CargoDiscoverExtraProviding {
        guard let provider = controller as? CargoDiscoverExtraProviding else {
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
        if CargoYouTubePlayID.isYouTube(payload.libraryItemID) {
            return try await createYouTubePlaybackSession(payload, request: request, requestID: requestID)
        }
        if CargoExtensionVideoPlayID.isExtensionVideo(payload.libraryItemID) {
            return try await createExtensionVideoPlaybackSession(payload, request: request, requestID: requestID)
        }
        guard !payload.libraryItemID.isEmpty,
              (payload.season == nil) == (payload.episode == nil),
              payload.season.map({ (0...999).contains($0) }) ?? true,
              payload.episode.map({ (1...9999).contains($0) }) ?? true else {
            throw CargoRemoteAPIError.badRequest("Season and episode must be supplied together with a valid episode number.")
        }
        guard let provider = controller as? CargoRemotePlaybackProviding else {
            throw CargoRemoteAPIError.playbackUnavailable("The resident cannot start playback.")
        }

        do {
            let target = try provider.playbackTarget(
                itemID: payload.libraryItemID,
                season: payload.season,
                episode: payload.episode
            )
            let session = try await playbackSessions.create(
                from: target, capabilities: payload.capabilities, audioTrack: payload.audioTrack
            )
            await registerStream(session: session, request: request, clientID: try clientID(from: request))
            await noteOwner(of: session, request: request)
            // A soak session is a test, not a viewer: it queues no previews and takes no
            // saved position from the screen that holds it (cargo#196).
            if !Self.isSoak(request) {
                await queueSeekPreviews(sessionID: session.id)
                let now = Date()
                playbackWriters = playbackWriters.filter { $0.value.expiresAt > now }
                playbackWriters[target.progressID] = PlaybackWriter(sessionID: session.id, expiresAt: session.expiresAt)
            }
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

    /// Starts a YouTube stream on the resident (Play now). The session saves no
    /// position: no playback writer is registered, so progress updates are ignored.
    private func createYouTubePlaybackSession(
        _ payload: CargoRemotePlaybackSessionRequest, request: CargoAPIRequest, requestID: String
    ) async throws -> CargoAPIResponse {
        guard let videoID = CargoYouTubePlayID.videoID(from: payload.libraryItemID),
              payload.season == nil, payload.episode == nil else {
            throw CargoRemoteAPIError.badRequest("Expected youtube: and an 11-character video ID, with no season or episode.")
        }
        do {
            let session = try await playbackSessions.createYouTube(videoID: videoID)
            await registerStream(session: session, request: request, clientID: try clientID(from: request))
            await noteOwner(of: session, request: request)
            return success(session, requestID: requestID)
        } catch let error as CargoYouTubeResolveError {
            throw CargoRemoteAPIError.playbackUnavailable(error.localizedDescription)
        }
    }

    /// Checks a `play` command for a YouTube video before the resident queues it,
    /// so the sender sees a missing tool at once and not on the screen.
    private func validateYouTubePlay(_ itemID: String) throws {
        guard CargoYouTubePlayID.videoID(from: itemID) != nil else {
            throw CargoRemoteAPIError.badRequest("Expected youtube: and an 11-character video ID.")
        }
        do {
            try CargoYouTubeRunner.requireTools()
        } catch {
            throw CargoRemoteAPIError.playbackUnavailable(error.localizedDescription)
        }
    }

    private func createExtensionVideoPlaybackSession(
        _ payload: CargoRemotePlaybackSessionRequest, request: CargoAPIRequest, requestID: String
    ) async throws -> CargoAPIResponse {
        guard let target = CargoExtensionVideoPlayID.target(from: payload.libraryItemID),
              payload.season == nil, payload.episode == nil else {
            throw CargoRemoteAPIError.badRequest("Expected extvideo:<extensionID>:<sourceID>:<videoID>, with no season or episode.")
        }
        do {
            let session = try await playbackSessions.createExtensionVideo(target: target)
            await registerStream(session: session, request: request, clientID: try clientID(from: request))
            await noteOwner(of: session, request: request)
            return success(session, requestID: requestID)
        } catch let error as LocalizedError {
            throw CargoRemoteAPIError.playbackUnavailable(error.errorDescription ?? "Cargo could not play this stream.")
        }
    }

    private func validateExtensionVideoPlay(_ itemID: String) throws {
        guard let target = CargoExtensionVideoPlayID.target(from: itemID) else {
            throw CargoRemoteAPIError.badRequest("Expected extvideo:<extensionID>:<sourceID>:<videoID>.")
        }
        if let videoProvider = controller as? CargoRemoteExtensionVideoProviding {
            try videoProvider.validateExtensionVideoPlay(target: target)
        }
    }

    /// Records the paired device that opened a session, so Revoke Device ends it (#359).
    private func noteOwner(of session: CargoRemotePlaybackSession, request: CargoAPIRequest) async {
        guard case .device(let device) = caller(of: request) else { return }
        await playbackSessions.setOwner(device, of: session.id)
    }

    /// Tells the stream metrics which title, screen and quality a session has.
    /// The media requests carry only the session ID, so this is the one place
    /// that knows the screen. A request without a client ID uses its address.
    private func registerStream(session: CargoRemotePlaybackSession, request: CargoAPIRequest, clientID: UUID?) async {
        guard let record = await playbackSessions.record(for: session.id) else { return }
        let client = clientID.flatMap { presenceRegistry.peer(id: $0)?.name } ?? request.remoteAddress ?? "Unknown client"
        let probe = record.probe
        let bitrate = probe.durationSeconds.flatMap { $0 > 0 ? Double(probe.fileSizeBytes) * 8 / $0 : nil }
        let mode: CargoStreamMode = record.mode == .direct ? .direct
            : record.youtube?.isRelay == true ? .youtubeRelay
            : (record.youtube?.isHLSProxy == true || (record.copiesVideo && record.youtube == nil) ? .remux : .transcode)
        let plan = record.youtube == nil ? record.streamPlanText
            : record.youtube?.isRelay == true ? CargoStreamMode.youtubeRelay.rawValue : nil
        streamMetrics.register(
            session: session.id,
            info: CargoStreamInfo(
                title: record.title,
                client: client,
                mode: mode,
                sourceWidth: probe.width,
                sourceHeight: probe.height,
                videoCodec: probe.videoCodec,
                sourceBitsPerSecond: bitrate,
                plan: plan,
                isSoak: Self.isSoak(request) ? true : nil
            )
        )
        if let plan {
            healthLogger.info("stream opened: \(client, privacy: .public) \(record.title, privacy: .public) | \(plan, privacy: .public)")
        }
        // One playback.started per session. A YouTube video has no Library title.
        if record.youtube == nil, let clientID {
            playbackHooks.sessionOpened(
                screen: clientID,
                subject: CargoPlaybackHookSubject(
                    libraryItemID: record.libraryItemID, season: record.season, episode: record.episode
                )
            )
        }
    }

    /// Writes a screen's player failure to the resident log, with the file
    /// and the stream mode of its playback session. `cargoctl logs` shows it.
    private func logPlaybackError(_ request: CargoAPIRequest, requestID: String, clientID: UUID?) async throws -> CargoAPIResponse {
        let report: CargoPlaybackErrorReport = try decodePresenceBody(request, message: "Expected a JSON playback error report.")
        guard report.playbackSessionID.count <= 128, report.message.count <= 500, report.title.count <= 500,
              report.underlying.count <= 8, report.errorLog.count <= 16,
              (report.underlying + report.errorLog).allSatisfy({ $0.count <= 1000 }) else {
            throw CargoRemoteAPIError.badRequest("The playback error report is too long.")
        }
        let screen = clientID.flatMap { presenceRegistry.peer(id: $0)?.name } ?? request.remoteAddress ?? "unknown screen"
        let record = await playbackSessions.record(for: report.playbackSessionID)
        let source = record.map { record in
            let probe = record.probe
            let stream = record.streamMode
            return "\(record.fileURL.lastPathComponent) [\(stream), \(probe.containerFormat) \(probe.videoCodec ?? "?")/\(probe.audioCodec ?? "?") \(probe.audioChannels ?? 0)ch]"
        } ?? "session not found"
        let episode = report.season.map { "S\($0)E\(report.episode ?? 0)" } ?? ""
        let code = report.errorDomain.map { "\($0) \(report.errorCode ?? 0)" } ?? "no error code"
        logger.error(
            "playback error on \(screen, privacy: .public) (\(report.platform, privacy: .public)): \(report.title, privacy: .public) \(episode, privacy: .public) at \(report.positionSeconds ?? -1, privacy: .public) s: \(code, privacy: .public): \(report.message, privacy: .public) | source \(source, privacy: .public)"
        )
        for line in report.underlying {
            logger.error("playback error underlying: \(line, privacy: .public)")
        }
        for line in report.errorLog {
            logger.error("playback error log: \(line, privacy: .public)")
        }
        streamMetrics.recordError(session: report.playbackSessionID, message: "\(code): \(report.message)")
        recentPlaybackErrors.append(CargoPlaybackErrorEntry(
            receivedAt: Date(), screen: screen, source: source, libraryItemID: record?.libraryItemID ?? report.libraryItemID,
            report: report
        ))
        if recentPlaybackErrors.count > Self.recentPlaybackErrorLimit {
            recentPlaybackErrors.removeFirst(recentPlaybackErrors.count - Self.recentPlaybackErrorLimit)
        }
        return success(report, requestID: requestID)
    }

    /// Stores a player's buffer, rate and stalls on its stream, and logs a
    /// stall with what the resident saw at that moment: Mac load, Cargo's send
    /// rate and the time since its last byte. `cargoctl logs` shows it.
    private func recordPlaybackHealth(_ request: CargoAPIRequest, requestID: String) throws -> CargoAPIResponse {
        let report: CargoPlaybackHealthReport = try decodePresenceBody(request, message: "Expected a JSON playback health report.")
        guard report.playbackSessionID.count <= 128, report.platform.count <= 64 else {
            throw CargoRemoteAPIError.badRequest("The playback health report is too long.")
        }
        let stream = streamMetrics.recordPlayer(report)
        let metrics = connectionSampler.sample()
        let context = CargoStallContext(
            loadAverage: metrics.loadAverage,
            cores: metrics.cores,
            secondsSinceLastByte: stream?.secondsSinceLastByte,
            sendBitsPerSecond: stream?.rateBitsPerSecond,
            sourceBitsPerSecond: stream?.info.sourceBitsPerSecond,
            buildsThrottled: buildThrottle?.throttledCount ?? 0
        )
        // The stream mode (direct, vod-hls, vod-hls-fmp4, vod-hls-dovi, hls, transcode, youtube-relay) goes with every line.
        let title = stream.map { stream in
            let mode = stream.info.plan?.split(separator: " ").first.map(String.init) ?? stream.info.mode.rawValue
            return "\(stream.info.client) \(stream.info.title) [\(mode)]"
        } ?? "unknown stream"
        let player = CargoStallContext.playerText(report)
        switch report.event {
        case .stallStart:
            healthLogger.error("stall started: \(title, privacy: .public) | player \(player, privacy: .public) | resident \(context.text, privacy: .public) | likely \(context.likelyCause, privacy: .public)")
        case .stallEnd:
            healthLogger.info("stall ended after \(report.stallSeconds ?? -1, privacy: .public) s: \(title, privacy: .public) | player \(player, privacy: .public) | resident \(context.text, privacy: .public)")
        case .sample:
            if let buffered = report.bufferedSeconds, buffered < CargoStallContext.lowBufferSeconds {
                healthLogger.info("buffer low: \(title, privacy: .public) | player \(player, privacy: .public) | resident \(context.text, privacy: .public)")
            }
        }
        return success(report, requestID: requestID)
    }

    /// Opens a real playback session for one library item, makes its first
    /// media piece the way a screen would get it, decodes that piece with
    /// ffmpeg, and closes the session. It answers "would this play?" without a screen.
    private func checkPlayback(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        guard request.body.count <= 4096,
              let payload = try? decoder.decode(CargoRemotePlaybackSessionRequest.self, from: request.body),
              (payload.season == nil) == (payload.episode == nil) else {
            throw CargoRemoteAPIError.badRequest("Expected a JSON Library item ID and optional season and episode.")
        }
        guard let provider = controller as? CargoRemotePlaybackProviding else {
            throw CargoRemoteAPIError.playbackUnavailable("The resident cannot start playback.")
        }
        let session: CargoRemotePlaybackSession
        do {
            let target = try provider.playbackTarget(
                itemID: payload.libraryItemID, season: payload.season, episode: payload.episode
            )
            session = try await playbackSessions.create(
                from: target, capabilities: payload.capabilities, audioTrack: payload.audioTrack
            )
        } catch let error as CargoPlaybackError {
            return success(CargoPlaybackCheck.failed(payload, reason: error.localizedDescription), requestID: requestID)
        }
        var check = await playbackSessions.check(sessionID: session.id)
        check.audioTracks = session.audioTracks?.map { "\($0.id) \($0.label)" }
        await playbackSessions.revoke(id: session.id)
        let errors = recentPlaybackErrors.filter { $0.libraryItemID == payload.libraryItemID }.suffix(5)
        return success(check.with(recentErrors: Array(errors.reversed())), requestID: requestID)
    }

    /// The Library file of a subtitle request: the item of a running session, or the item it names.
    private func subtitleFile(_ target: CargoSubtitleTarget) async throws -> (itemID: String, season: Int?, episode: Int?) {
        guard target.isValid else {
            throw CargoRemoteAPIError.badRequest("Name a playback session, or a Library item ID with an optional season and episode.")
        }
        if let sessionID = target.playbackSessionID {
            guard let record = await playbackSessions.record(for: sessionID) else {
                throw CargoRemoteAPIError.badRequest("The playback session ended. Open the title again.")
            }
            return (record.libraryItemID, record.season, record.episode)
        }
        return (target.libraryItemID ?? "", target.season, target.episode)
    }

    private func searchSubtitles(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        guard request.body.count <= 2048,
              let payload = try? decoder.decode(CargoSubtitleSearchRequest.self, from: request.body) else {
            throw CargoRemoteAPIError.badRequest("Expected a JSON subtitle target and an optional language.")
        }
        guard let provider = controller as? CargoSubtitleSearching else { throw CargoRemoteAPIError.notFound }
        let file = try await subtitleFile(payload.target)
        let result = try await provider.searchSubtitles(
            itemID: file.itemID, season: file.season, episode: file.episode, language: payload.language
        )
        return success(result, requestID: requestID)
    }

    private func getSubtitle(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        guard request.body.count <= 2048,
              let payload = try? decoder.decode(CargoSubtitleGetRequest.self, from: request.body),
              payload.fileID > 0 else {
            throw CargoRemoteAPIError.badRequest("Expected a JSON subtitle target, a file ID and an optional language.")
        }
        guard let provider = controller as? CargoSubtitleSearching else { throw CargoRemoteAPIError.notFound }
        let file = try await subtitleFile(payload.target)
        let result = try await provider.getSubtitle(
            itemID: file.itemID, season: file.season, episode: file.episode, fileID: payload.fileID, language: payload.language
        )
        logger.notice("subtitle saved: \(result.fileName, privacy: .public)")
        return success(result, requestID: requestID)
    }

    /// Searches and gets the best result in one call (cargo#525).
    private func bestSubtitle(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        guard request.body.count <= 2048,
              let payload = try? decoder.decode(CargoSubtitleBestRequest.self, from: request.body) else {
            throw CargoRemoteAPIError.badRequest("Expected a JSON subtitle target and an optional language.")
        }
        guard let provider = controller as? CargoSubtitleSearching else { throw CargoRemoteAPIError.notFound }
        let file = try await subtitleFile(payload.target)
        let result = try await provider.bestSubtitle(
            itemID: file.itemID, season: file.season, episode: file.episode, language: payload.language
        )
        logger.notice("subtitle saved: \(result.saved.fileName, privacy: .public)")
        return success(result, requestID: requestID)
    }

    private static func isSoak(_ request: CargoAPIRequest) -> Bool {
        request.headers[CargoPlaybackSoak.headerName.lowercased()] == "1"
    }

    /// The first play of a file queues its seek previews (cargo#497). Only a
    /// Library file that plays through HLS: direct play has no master playlist.
    /// The job waits until every stream has ended.
    private func queueSeekPreviews(sessionID: String) async {
        guard let record = await playbackSessions.record(for: sessionID),
              record.mode == .hls, record.youtube == nil else { return }
        let path = CargoSeekPreviews.libraryPath(of: record.fileURL, root: record.scopeRoot)
        _ = await CargoSeekPreviews.shared.request(record.fileURL, path: path)
    }

    /// `cargoctl previews make`: queue the seek previews of one movie or episode now.
    private func makeSeekPreviews(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        guard request.body.count <= 4096,
              let payload = try? decoder.decode(CargoSeekPreviewRequest.self, from: request.body),
              !payload.libraryItemID.isEmpty,
              (payload.season == nil) == (payload.episode == nil) else {
            throw CargoRemoteAPIError.badRequest("Expected a JSON Library item ID and optional season and episode.")
        }
        guard let provider = controller as? CargoRemotePlaybackProviding else {
            throw CargoRemoteAPIError.playbackUnavailable("The resident cannot play Library files.")
        }
        let target: CargoRemotePlaybackTarget
        do {
            target = try provider.playbackTarget(itemID: payload.libraryItemID, season: payload.season, episode: payload.episode)
        } catch let error as CargoPlaybackError {
            throw CargoRemoteAPIError.badRequest(error.localizedDescription)
        }
        defer { if target.didStartSecurityScope { target.scopeRoot.stopAccessingSecurityScopedResource() } }
        let path = CargoSeekPreviews.libraryPath(of: target.fileURL, root: target.scopeRoot)
        return success(await CargoSeekPreviews.shared.request(target.fileURL, path: path), requestID: requestID)
    }

    private func playbackMarkers(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        guard request.body.count <= 4096,
              let payload = try? decoder.decode(CargoMarkersRequest.self, from: request.body),
              (payload.season == nil) == (payload.episode == nil) else {
            throw CargoRemoteAPIError.badRequest("Expected a JSON Library item ID and optional season and episode.")
        }
        guard let provider = controller as? CargoRemoteMarkersProviding else {
            throw CargoRemoteAPIError.playbackUnavailable("The resident cannot read markers.")
        }
        do {
            let report = try await provider.markersReport(
                itemID: payload.libraryItemID, season: payload.season, episode: payload.episode, fresh: payload.fresh ?? false
            )
            return success(report, requestID: requestID)
        } catch let error as CargoPlaybackError {
            throw CargoRemoteAPIError.badRequest(error.localizedDescription)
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
        do {
            let state = try await controller.search(query: query)
            logger.info("request \(requestID, privacy: .public) Chill returned \(state.results.count, privacy: .public) releases")
            return success(state, requestID: requestID)
        } catch let error as LocalizedError {
            // Without this, the client reads "Cargo could not complete the request." for every Chill failure.
            throw CargoRemoteAPIError.commandFailed(error.errorDescription ?? "Cargo could not search Chill.")
        }
    }

    private func events(_ request: CargoAPIRequest, requestID: String, clientID: UUID?) async throws -> CargoAPIResponse {
        let items = URLComponents(string: "http://cargo.local\(request.uri)")?.queryItems
        // A client sends the epoch while it holds a snapshot. Another epoch is from before a restart of the
        // resident, so its revision means nothing here.
        let epoch = items?.first(where: { $0.name == "epoch" })?.value
        let since: UInt64?
        if let value = items?.first(where: { $0.name == "since" })?.value {
            guard let parsed = UInt64(value) else {
                throw CargoRemoteAPIError.badRequest("The since value must be an unsigned integer.")
            }
            since = epoch == nil || epoch == eventFeed.epoch ? parsed : nil
        } else {
            since = nil
        }
        var wait = 0
        if let value = items?.first(where: { $0.name == "wait" })?.value {
            guard let parsed = Int(value), parsed >= 0 else {
                throw CargoRemoteAPIError.badRequest("The wait value must be a whole number of seconds.")
            }
            wait = min(parsed, CargoEventLongPoll.waitSeconds)
        }
        // A long poll holds only a request that has nothing new. No `wait` answers at once.
        if let since, wait > 0, since == eventFeed.revision {
            await eventFeed.waitForChange(after: since, timeout: TimeInterval(wait))
        }
        if let since, epoch != nil, eventFeed.isLiveOnly(since: since) {
            let playback = eventFeed.playbackRevision > since ? controller.playbackUpdate() : nil
            return success(CargoRemoteEvent(
                revision: eventFeed.revision, changed: true, snapshot: nil, epoch: eventFeed.epoch,
                live: CargoRemoteLiveUpdate(
                    players: playerRegistry.players(), playbackProgress: playback?.progress, lastUpdated: playback?.lastUpdated
                )
            ), requestID: requestID)
        }
        // An unchanged revision carries no snapshot, so do not build one.
        let snapshot = since == eventFeed.revision ? nil : currentSnapshot(clientID: clientID)
        return success(eventFeed.event(since: since, snapshot: snapshot), requestID: requestID)
    }

    private func command(_ request: CargoAPIRequest, requestID: String, clientID: UUID?) async throws -> CargoAPIResponse {
        guard request.body.count <= 64 * 1024 else {
            throw CargoRemoteAPIError.requestTooLarge
        }

        let command: CargoRemoteCommand
        let idempotencyKey: String?
        do {
            let envelope = try decoder.decode(CargoRemoteCommandRequest.self, from: request.body)
            command = envelope.command
            idempotencyKey = envelope.idempotencyKey
        } catch {
            throw CargoRemoteAPIError.badRequest("Expected a JSON remote command.")
        }

        // A paired client shares library items only. A file path is a local CLI operation.
        if case .createTheaterShare(let filePath, _, _, _, _, _, _, _, _) = command, filePath != nil {
            throw CargoRemoteAPIError.badRequest(TheaterError.filePathNotAllowedRemotely.errorDescription ?? "A paired client cannot share a file path.")
        }

        if let idempotencyKey, !CargoRemoteCommandRequest.isValidKey(idempotencyKey) {
            throw CargoRemoteAPIError.badRequest("The idempotency key must have 1 to 128 letters, digits, - _ . or :.")
        }

        do {
            guard let idempotencyKey else {
                return success(try await controller.execute(command, clientID: clientID), requestID: requestID)
            }
            let controller = self.controller
            let reply = try await commandMemory.perform(
                scope: clientID?.uuidString ?? "local", key: idempotencyKey, request: command
            ) {
                try await controller.execute(command, clientID: clientID)
            }
            switch reply {
            case .fresh(let snapshot):
                return success(snapshot, requestID: requestID)
            case .replayed(var first):
                // Nothing ran again. Answer with the state now and the first result.
                first.replayed = true
                var snapshot = controller.snapshot(clientID: clientID)
                snapshot.players = playerRegistry.players()
                snapshot.commandResult = first
                return success(snapshot, requestID: requestID)
            }
        } catch CargoIdempotencyError.keyReused {
            throw CargoRemoteAPIError.idempotencyKeyReused
        } catch CargoIdempotencyError.storeFull {
            throw CargoRemoteAPIError.commandFailed("Cargo is busy with too many commands. Try again in a moment.")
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
        let previous = playerRegistry.players().first { $0.screenID == peer.id }?.errorMessage
        if let message = state.errorMessage, message != previous {
            logger.error(
                "player error on \(peer.name, privacy: .public): \(state.title ?? state.libraryItemID ?? "no title", privacy: .public): \(message, privacy: .public)"
            )
        }
        playbackHooks.observe(screen: peer.id, status: state.status, libraryItemID: state.libraryItemID)
        return success(playerRegistry.update(state, peer: peer), requestID: requestID)
    }

    private func postPlayerCommand(_ request: CargoAPIRequest, requestID: String, clientID: UUID?) async throws -> CargoAPIResponse {
        guard request.body.count <= 8 * 1024 else { throw CargoRemoteAPIError.requestTooLarge }
        let body: CargoRemotePlayerCommandRequest
        do {
            body = try decoder.decode(CargoRemotePlayerCommandRequest.self, from: request.body)
        } catch {
            throw CargoRemoteAPIError.badRequest("Expected a JSON player command with a target and an action.")
        }
        try validate(body.action)
        if case .play(let itemID, _, _, _) = body.action {
            if CargoYouTubePlayID.isYouTube(itemID) {
                try validateYouTubePlay(itemID)
            } else if CargoExtensionVideoPlayID.isExtensionVideo(itemID) {
                try validateExtensionVideoPlay(itemID)
            }
        }
        let peer = presenceRegistry.peer(id: body.target)
        let known = knownScreens.screen(id: body.target)
        // The volume of an Apple TV is the TV's own: the resident presses the button.
        if case .volume(let step) = body.action, let known {
            guard let waker, let target = known.wakeTarget(devices: waker.wakeDevices) else {
                throw CargoRemoteAPIError.playerTargetNotLinked(known.name)
            }
            let outcome = await waker.pressVolume(up: step > 0, target: target)
            guard outcome.succeeded else { throw CargoRemoteAPIError.commandFailed(outcome.message) }
            return success(CargoRemotePlayerCommand(
                targetScreenID: body.target, issuedByClientID: clientID,
                issuedByName: body.issuedByName ?? "cargoctl", issuedAt: Date(), action: body.action
            ), requestID: requestID)
        }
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
            try playerRegistry.enqueue(command, screenName: peer?.name ?? known?.name)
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
        let (screen, waker, target) = try linkedScreen(request)
        wakeStartedAt[screen.id] = Date()
        let outcome = await waker.wake(target, screenName: screen.name)
        return try screenAnswer(outcome, screen: screen, target: target, requestID: requestID)
    }

    private func postScreenSleep(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        let (screen, waker, target) = try linkedScreen(request)
        // A play command after this must wake the TV at once.
        wakeStartedAt[screen.id] = nil
        let outcome = await waker.sleep(target, screenName: screen.name)
        return try screenAnswer(outcome, screen: screen, target: target, requestID: requestID)
    }

    /// The screen in the request body and the Apple TV that is linked to it.
    private func linkedScreen(_ request: CargoAPIRequest) throws -> (CargoKnownScreen, any CargoScreenWaking, CargoWakeTarget) {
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
        return (screen, waker, target)
    }

    private func screenAnswer(
        _ outcome: CargoWakeOutcome, screen: CargoKnownScreen, target: CargoWakeTarget, requestID: String
    ) throws -> CargoAPIResponse {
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
        case .play(let id, let season, let episode, let startAt):
            guard !id.isEmpty, id.count <= 256,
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
        case .useSubtitle(let language):
            guard language.count <= 32,
                  CargoPlaybackSubtitlePreference.languageCode(from: language) != nil else { throw invalid }
        case .volume(let step):
            guard step == 1 || step == -1 else { throw invalid }
        case .pause, .resume, .nextEpisode, .stop, .mute:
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
            platform: registration.platform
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

    private func bearerToken(_ request: CargoAPIRequest) -> String? {
        guard let authorization = request.headers["authorization"] else { return nil }
        let parts = authorization.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2, parts[0].lowercased() == "bearer", !parts[1].isEmpty, parts[1].utf8.count <= 512 else { return nil }
        return parts[1]
    }

    /// Who signed the request, or nil. The CLI token wins, then a device
    /// token, then the shared token. Every comparison runs in constant time.
    func caller(of request: CargoAPIRequest) -> CargoAPICaller? {
        guard let presented = bearerToken(request) else { return nil }
        if isLocalCLIAuthorized(request) { return .localCLI }
        if let device = pairedDevices.device(forToken: presented) { return .device(device.id) }
        if !token.isEmpty, constantTimeEquals(presented, token) { return .sharedToken }
        return nil
    }

    /// Who may approve or deny a screen: a paired device with its own token, or
    /// `cargoctl` on this Mac. The shared token may not (#358). A holder of a
    /// leaked shared token could otherwise approve its own request and get a
    /// device token that outlives a rotation.
    nonisolated static func mayDecidePairing(_ caller: CargoAPICaller?) -> Bool {
        switch caller {
        case .device, .localCLI: true
        case .sharedToken, nil: false
        }
    }

    /// Records last seen for a device, and which clients still use the shared token.
    private func noteUse(by caller: CargoAPICaller, request: CargoAPIRequest) {
        let clientID = try? self.clientID(from: request)
        let peer = clientID.flatMap { presenceRegistry.peer(id: $0) }
        switch caller {
        case .device(let id):
            pairedDevices.noteDeviceUse(id: id, clientID: clientID, name: peer?.name, platform: peer?.platform)
        case .sharedToken:
            pairedDevices.noteSharedTokenUse(
                clientID: clientID, address: request.remoteAddress, name: peer?.name, platform: peer?.platform
            )
        case .localCLI:
            break
        }
    }

    private func localDevices(_ request: CargoAPIRequest, requestID: String) throws -> CargoAPIResponse {
        if request.path == Self.localDevicesPath {
            guard request.method == "GET" else { throw CargoRemoteAPIError.methodNotAllowed }
            return success(pairedDevices.report(networkScope: networkScope), requestID: requestID)
        }
        guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
        guard request.body.count <= 1024,
              let payload = try? decoder.decode(CargoRevokeDeviceRequest.self, from: request.body) else {
            throw CargoRemoteAPIError.badRequest("Expected a JSON device ID.")
        }
        guard let revoked = pairedDevices.revoke(id: payload.id) else { throw CargoRemoteAPIError.pairedDeviceNotFound }
        logger.notice("paired device revoked \(revoked.id.uuidString.lowercased(), privacy: .public)")
        return success(CargoPairedDevices.summary(revoked), requestID: requestID)
    }

    /// The local CLI route needs the CLI token and a loopback peer.
    private func isLocalCLIAuthorized(_ request: CargoAPIRequest) -> Bool {
        guard let localCLIToken, !localCLIToken.isEmpty,
              let address = request.remoteAddress, address == "127.0.0.1" || address == "::1",
              let authorization = request.headers["authorization"] else { return false }
        let parts = authorization.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return false }
        return constantTimeEquals(parts[1], localCLIToken)
    }

    private func localTheaterShare(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
        guard request.body.count <= 16 * 1024,
              let payload = try? decoder.decode(CargoLocalTheaterShareRequest.self, from: request.body),
              !payload.filePath.isEmpty else {
            throw CargoRemoteAPIError.badRequest("Expected a JSON file path.")
        }
        guard let sharing = controller as? CargoLocalTheaterSharing else { throw CargoRemoteAPIError.notFound }
        do {
            return success(try await sharing.createLocalTheaterShare(payload), requestID: requestID)
        } catch let error as LocalizedError {
            throw CargoRemoteAPIError.commandFailed(error.errorDescription ?? "Cargo rejected the share.")
        }
    }

    private func youtubeSearch(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        guard request.body.count <= 4 * 1024,
              let payload = try? decoder.decode(CargoAPISearchRequest.self, from: request.body) else {
            throw CargoRemoteAPIError.badRequest("Expected a JSON body with a query string.")
        }
        let query = payload.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { throw CargoRemoteAPIError.badRequest("The query cannot be empty.") }
        guard let searcher = controller as? CargoYouTubeSearching else { throw CargoRemoteAPIError.notFound }
        do {
            return success(try await searcher.youtubeSearch(query: query), requestID: requestID)
        } catch let error as LocalizedError {
            throw CargoRemoteAPIError.commandFailed(error.errorDescription ?? "Cargo could not search YouTube.")
        }
    }

    private func youtubeDiscover(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        guard request.body.count <= 1024,
              let payload = try? decoder.decode(CargoYouTubeDiscoverRequest.self, from: request.body),
              (payload.row ?? "").count <= 80 else {
            throw CargoRemoteAPIError.badRequest("Expected a JSON body with an optional row ID and refresh flag.")
        }
        guard let discover = controller as? CargoYouTubeDiscovering else { throw CargoRemoteAPIError.notFound }
        return success(await discover.youtubeDiscover(payload), requestID: requestID)
    }

    private func youtubeSeeds(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        guard request.body.count <= 2 * 1024,
              let payload = try? decoder.decode(CargoYouTubeSeedRequest.self, from: request.body),
              (payload.text ?? "").count <= 300, (payload.id ?? "").count <= 80 else {
            throw CargoRemoteAPIError.badRequest("Expected a JSON seed request: list, add, edit or remove.")
        }
        guard let discover = controller as? CargoYouTubeDiscovering else { throw CargoRemoteAPIError.notFound }
        do {
            return success(try await discover.youtubeSeeds(payload), requestID: requestID)
        } catch let error as LocalizedError {
            throw CargoRemoteAPIError.commandFailed(error.errorDescription ?? "Cargo could not change the seeds.")
        }
    }

    private func youtubeFeedback(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        guard request.body.count <= 1024,
              let payload = try? decoder.decode(CargoYouTubeFeedbackRequest.self, from: request.body),
              CargoYouTubeLink.isValidID(payload.videoID) || CargoExtensionVideoPlayID.target(from: payload.videoID) != nil else {
            throw CargoRemoteAPIError.badRequest("Expected a JSON body with a valid videoID and an action.")
        }
        guard let discover = controller as? CargoYouTubeDiscovering else { throw CargoRemoteAPIError.notFound }
        do {
            return success(try await discover.youtubeFeedback(payload), requestID: requestID)
        } catch let error as LocalizedError {
            throw CargoRemoteAPIError.commandFailed(error.errorDescription ?? "Cargo could not save the feedback.")
        }
    }

    private func youtubeVideo(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        guard request.body.count <= 1024,
              let payload = try? decoder.decode(CargoYouTubeVideoRequest.self, from: request.body),
              CargoYouTubeLink.isValidID(payload.videoID) else {
            throw CargoRemoteAPIError.badRequest("Expected a JSON body with an 11-character videoID.")
        }
        guard let pages = controller as? CargoYouTubePaging else { throw CargoRemoteAPIError.notFound }
        do {
            return success(try await pages.youtubeVideo(videoID: payload.videoID), requestID: requestID)
        } catch let error as LocalizedError {
            throw CargoRemoteAPIError.commandFailed(error.errorDescription ?? "Cargo could not read the YouTube video.")
        }
    }

    private func titleTrivia(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        guard request.body.count <= 1024,
              let payload = try? decoder.decode(CargoTitleTriviaRequest.self, from: request.body),
              let imdbID = payload.validIMDbID else {
            throw CargoRemoteAPIError.badRequest("Expected a JSON body with an IMDb ID such as tt0111161.")
        }
        guard let provider = controller as? CargoTitleTriviaProviding else { throw CargoRemoteAPIError.notFound }
        return success(await provider.titleTrivia(imdbID: imdbID, refresh: payload.refresh == true), requestID: requestID)
    }

    private func titleConnections(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        guard request.body.count <= 1024,
              let payload = try? decoder.decode(CargoTitleConnectionsRequest.self, from: request.body),
              let imdbID = payload.validIMDbID else {
            throw CargoRemoteAPIError.badRequest("Expected a JSON body with an IMDb ID such as tt0111161.")
        }
        guard let provider = controller as? CargoTitleConnectionsProviding else { throw CargoRemoteAPIError.notFound }
        return success(await provider.titleConnections(imdbID: imdbID, refresh: payload.refresh == true), requestID: requestID)
    }

    private func youtubeChannel(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        guard request.body.count <= 2 * 1024,
              let payload = try? decoder.decode(CargoYouTubeChannelRequest.self, from: request.body),
              let ref = CargoYouTubeChannelRef(payload.channel),
              (payload.pageToken ?? "").count <= 200 else {
            throw CargoRemoteAPIError.badRequest("Expected a JSON body with a channel ID or @handle.")
        }
        guard let pages = controller as? CargoYouTubePaging else { throw CargoRemoteAPIError.notFound }
        do {
            return success(try await pages.youtubeChannel(channel: ref.text, pageToken: payload.pageToken), requestID: requestID)
        } catch let error as LocalizedError {
            throw CargoRemoteAPIError.commandFailed(error.errorDescription ?? "Cargo could not read the YouTube channel.")
        }
    }

    private func localYouTube(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
        guard request.body.count <= 4 * 1024,
              let payload = try? decoder.decode(CargoLocalYouTubeRequest.self, from: request.body) else {
            throw CargoRemoteAPIError.badRequest("Expected a JSON action: status, setKey or clearKey.")
        }
        if payload.action == .setKey, (payload.key ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw CargoRemoteAPIError.badRequest("Provide the API key.")
        }
        guard let setup = controller as? CargoLocalYouTubeSetup else { throw CargoRemoteAPIError.notFound }
        do {
            return success(try await setup.youtubeSetup(payload), requestID: requestID)
        } catch let error as LocalizedError {
            throw CargoRemoteAPIError.commandFailed(error.errorDescription ?? "Cargo could not change the YouTube key.")
        }
    }

    /// The calendar feed token must match. A missing token, or a feed that is off, refuses the request.
    private func isCalendarFeedAuthorized(_ request: CargoAPIRequest, token: String?) -> Bool {
        guard let token, !token.isEmpty, let given = request.queryValue(named: "token"), !given.isEmpty else { return false }
        return constantTimeEquals(given, token)
    }

    private func localCalendar(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
        guard request.body.count <= 1024,
              let payload = try? decoder.decode(CargoLocalCalendarRequest.self, from: request.body) else {
            throw CargoRemoteAPIError.badRequest("Expected a JSON action: status, url, rotate, revoke or check.")
        }
        guard let control = controller as? CargoCalendarFeedControl else { throw CargoRemoteAPIError.notFound }
        do {
            return success(try await control.localCalendar(payload), requestID: requestID)
        } catch let error as LocalizedError {
            throw CargoRemoteAPIError.commandFailed(error.errorDescription ?? "Cargo could not change the calendar feed.")
        }
    }

    private func localSettings(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        guard request.method == "POST" else { throw CargoRemoteAPIError.methodNotAllowed }
        guard request.body.count <= 8 * 1024,
              let payload = try? decoder.decode(CargoLocalSettingsRequest.self, from: request.body) else {
            throw CargoRemoteAPIError.badRequest("Expected a JSON action: read, set, setSecret or clearSecret.")
        }
        guard let control = controller as? CargoLocalSettingsControl else { throw CargoRemoteAPIError.notFound }
        do {
            return success(try await control.localSettings(payload), requestID: requestID)
        } catch let error as LocalizedError {
            throw CargoRemoteAPIError.commandFailed(error.errorDescription ?? "Cargo could not change the setting.")
        }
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
            // A new device token goes only to the screen that holds the secret,
            // once, in this response body. The resident keeps only its hash.
            var deviceToken: String?
            if state == .approved {
                let screen = screenPairings.screen(for: payload.requestID)
                let issued = pairedDevices.issue(
                    name: screen?.name ?? "Apple TV",
                    platform: screen?.platform,
                    method: .screenCode
                )
                deviceToken = issued.token
                logger.info("paired device added \(issued.device.id.uuidString.lowercased(), privacy: .public)")
            }
            return success(
                CargoScreenPairingStatus(state: state, token: deviceToken),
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

    /// A local video thumbnail. Its name is an HMAC only the resident can make, so it needs no token.
    private func isLocalVideoArtRequest(_ request: CargoAPIRequest) -> Bool {
        (request.method == "GET" || request.method == "HEAD") && request.path.hasPrefix(CargoLocalVideoArt.apiPrefix)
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

    private func success<Payload: Codable & Sendable>(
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

    private func response<Payload: Codable & Sendable>(
        statusCode: Int,
        envelope: CargoAPIEnvelope<Payload>,
        requestID: String
    ) -> CargoAPIResponse {
        let body = (try? encoder.encode(envelope)) ?? Data(
            #"{"ok":false,"requestID":"\#(requestID)","data":null,"error":{"code":"internal_error","message":"Cargo could not encode the response."}}"#.utf8
        )
        return CargoAPIResponse(statusCode: statusCode, requestID: requestID, body: body)
    }

    private struct EmptyPayload: Codable, Sendable {}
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
    private var eventsTask: Task<Void, Never>?
    private var eventRevision: UInt64?
    /// The run of the resident that `eventRevision` belongs to.
    private var eventEpoch: String?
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
        eventsTask?.cancel()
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
            if await client.confirmOutage(after: error) {
                status = error.localizedDescription
                link = .down
            } else {
                link = .connected
            }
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

    func listImportExtract(_ request: CargoListImportExtractRequest) async throws -> CargoListImportReview {
        guard let client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
        return try await client.listImportExtract(request)
    }

    func listImportProgress(id: String) async throws -> CargoListImportProgress? {
        guard let client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
        return try await client.listImportProgress(id: id)
    }

    func listImportCancel(id: String) async throws {
        guard let client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
        try await client.listImportCancel(id: id)
    }

    func listImportConfirm(_ request: CargoListImportConfirmRequest) async throws -> CargoListImportResult {
        guard let client else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
        return try await client.listImportConfirm(request)
    }

    func disconnect() async {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        eventsTask?.cancel()
        eventsTask = nil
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

    /// Two loops. The heartbeat keeps the presence lease alive every 15 s. The events loop long-polls
    /// the resident (`wait`), so a change shows at once. An older resident ignores `wait`: the loop
    /// then pauses the old 15 s between calls (`CargoEventLongPoll.pause`).
    private func startHeartbeat() {
        heartbeatTask?.cancel()
        eventsTask?.cancel()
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
                    self.status = "Connected to \(self.presence?.residentName ?? "Cargo")"
                    self.link = .connected
                } catch {
                    await self.noteFailure(error, client: client)
                }
                self.notifyChange()
            }
        }
        eventsTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, let client = self.client else { return }
                let started = Date()
                var changed: Bool?
                do {
                    let event = try await client.events(
                        since: self.eventRevision, wait: CargoEventLongPoll.waitSeconds,
                        epoch: self.snapshot == nil ? nil : self.eventEpoch
                    )
                    guard !Task.isCancelled, self.client === client else { return }
                    self.eventRevision = event.revision
                    self.eventEpoch = event.epoch
                    if event.changed {
                        if let eventSnapshot = event.snapshot {
                            self.snapshot = eventSnapshot
                        } else if let live = event.live, let current = self.snapshot {
                            self.snapshot = current.applying(live)
                        } else {
                            self.snapshot = try await client.snapshot()
                        }
                    }
                    changed = event.changed
                    self.status = "Connected to \(self.presence?.residentName ?? "Cargo")"
                    self.link = .connected
                } catch {
                    await self.noteFailure(error, client: client)
                }
                self.notifyChange()
                let pause = CargoEventLongPoll.pause(
                    afterAnswerIn: Date().timeIntervalSince(started), changed: changed, fallback: 15
                )
                if pause > 0 { try? await Task.sleep(for: .seconds(pause)) }
            }
        }
    }

    /// One failed request is not an outage: confirm with health checks.
    private func noteFailure(_ error: Error, client: CargoRemoteAPIClient) async {
        let outage = await client.confirmOutage(after: error)
        guard !Task.isCancelled, self.client === client else { return }
        if outage {
            status = "Connection lost: \(error.localizedDescription)"
            link = .down
        } else {
            link = .connected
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
