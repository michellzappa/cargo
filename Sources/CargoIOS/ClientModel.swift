import AppIntents
import CargoRemoteKit
import Foundation
import Observation
import os
import Security
import UIKit

@MainActor
@Observable
final class CargoClientModel {
    /// The platform this client reports to the resident. The Devices list
    /// uses it to tell an iPad from an iPhone.
    static var presencePlatform: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "iPadOS" : "iOS"
    }

    enum ConnectionState: Equatable {
        case disconnected
        case connecting
        case connected(String)
        case failed(String)

        var label: String {
            switch self {
            case .disconnected: "Not connected"
            case .connecting: "Connecting…"
            case .connected(let resident): "Connected to \(resident)"
            case .failed(let message): message
            }
        }
    }

    var snapshot: CargoRemoteSnapshot?
    /// The last Watchlist service report. The Watchlist reads its statuses.
    var watchlistServiceReport: CargoWatchlistServiceReport?
    var requestedLibraryItem: CargoRemoteLibraryItem?
    var requestedDiscoverGenre: CargoIMDbLiteGenre?
    /// A Browse source (person) another screen asks Discover to open.
    var requestedDiscoverSource: CargoDiscoverQuerySource?
    var connectionState: ConnectionState = .disconnected
    var residentAddress = ""
    var watchlistURL = ""
    var startTab: CargoNavigationDestination
    var lastError: String?
    var actionError: String?
    let undoQueue = CargoUndoQueue()
    /// The one connection toast. The root view feeds it `toastInput`.
    let connectionToasts = CargoConnectionToastController()
    /// Short message for a failed player command. It clears itself.
    var playerError: String?
    /// A failed Get in a release list (`CargoReleaseSendState.failureToast`). It clears itself.
    var releaseSendFailure: CargoToast?
    /// Shows "<screen> did not respond" when a player command expires.
    let commandNotices = CargoPlayerCommandNotices()
    /// A YouTube video that a `cargo://youtube/video/<id>` link asked to open. The root view shows its page.
    var requestedYouTubeVideoID: String?
    /// A screen that waits for this iPhone to approve it. Set by a scan or a link.
    var screenApproval: CargoPendingScreenPairing?
    /// True while the in-app scanner shows.
    var showScreenScanner = false
    /// A short result message for the pairing flow.
    var pairingNotice: String?
    /// An opened pairing link waits here until the person taps Pair (cargo#381).
    var pairingLinkConfirmation: CargoPairingLinkConfirmation?
    /// True while the remote sheet shows. The poll loop runs faster then.
    var remoteSheetOpen = false
    /// Set to start local playback from outside a title page, for Continue Here.
    var requestedLocalPlayback: CargoPlaybackRequest?
    /// An extension title action the root view shows in a sheet (ADR 0004).
    var extensionActionRequest: CargoExtensionActionRequest?
    /// The Library title of the open Fix Match sheet (#496).
    var fixMatchRequest: CargoFixMatchRequest?
    /// A fixed Default Screen from Settings. Nil means Automatic.
    private(set) var defaultScreenID: UUID?
    private(set) var defaultScreenName: String?
    private var lastTarget: CargoPlayTarget = .thisDevice
    private var sessionTarget: CargoPlayTarget?
    @ObservationIgnored private var playerSyncDates: [UUID: Date] = [:]
    @ObservationIgnored private var seekOverrides: [UUID: (seconds: Double, date: Date)] = [:]
    /// The play state shown right after a tap on Play or Pause, per screen.
    private var playOverrides: [UUID: CargoPlayPauseOverride] = [:]
    @ObservationIgnored private var fastPollUntil = Date.distantPast
    @ObservationIgnored private var shortcutSignature: Int?
    @ObservationIgnored private var playerErrorTask: Task<Void, Never>?
    @ObservationIgnored private var releaseSendFailureTask: Task<Void, Never>?

    private(set) var hasSavedToken = false
    private var api: CargoRemoteAPIClient?
    private struct PlaybackConnection {
        let api: CargoRemoteAPIClient
        let target: CargoPlaybackRequest
        var sequence: UInt64 = 0
    }

    @ObservationIgnored private var playbackConnections: [String: PlaybackConnection] = [:]
    private(set) var presence: CargoRemotePresence?
    private var eventRevision: UInt64?
    /// The run of the resident that `eventRevision` belongs to.
    private var eventEpoch: String?
    private var pollTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var restoreAttempted = false
    @ObservationIgnored private var isActive = true
    @ObservationIgnored private var connectionAttempt = UUID()
    @ObservationIgnored private var pollInFlight = false
    private let connectionLogger = Logger(subsystem: "app.cargo.CargoIOS", category: "connection")
    private let credentials = CargoIOSCredentials()
    /// The Share extension reads the address and token from here.
    private let sharedCredentials = CargoSharedCredentialStore()
    private let clientID: UUID
    private let defaultClientName = "Cargo iPhone"
    private let snapshotCacheURL: URL
    /// The screen role while the player is open (#65): command long-poll and
    /// state reports from CargoRemoteKit, the same as on Apple TV.
    @ObservationIgnored private var screen: CargoScreenChannel!
    @ObservationIgnored private var screenAPI: CargoRemoteAPIClient?
    @ObservationIgnored private var localScreenPlayer: CargoIOSScreenPlayer?
    @ObservationIgnored private var screenWithdrawTask: Task<Void, Never>?
    @ObservationIgnored private var isInBackground = false

    init() {
        residentAddress = UserDefaults.standard.string(forKey: "residentAddress") ?? ""
        watchlistURL = UserDefaults.standard.string(forKey: "watchlistURL") ?? ""
        let savedTab = UserDefaults.standard.string(forKey: "startTab")
        startTab = CargoNavigationDestination.fromStoredIdentifier(savedTab) ?? .defaultDestination
        clientID = UserDefaults.standard.string(forKey: "clientID").flatMap(UUID.init) ?? UUID()
        UserDefaults.standard.set(clientID.uuidString, forKey: "clientID")
        hasSavedToken = credentials.readToken() != nil
        defaultScreenID = UserDefaults.standard.string(forKey: "defaultScreenID").flatMap(UUID.init)
        defaultScreenName = UserDefaults.standard.string(forKey: "defaultScreenName")
        lastTarget = UserDefaults.standard.string(forKey: "lastPlayTarget")
            .flatMap(UUID.init).map(CargoPlayTarget.screen) ?? .thisDevice
        let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        snapshotCacheURL = applicationSupport.appendingPathComponent("CargoIOS/snapshot.json")
        snapshot = Self.readSnapshot(from: snapshotCacheURL)
        screen = CargoScreenChannel(clientID: clientID, platform: Self.presencePlatform)
        screen.host = self
    }

    /// True after the user chose Disconnect, until the next connect.
    private(set) var userDisconnected = false

    var isConnected: Bool {
        if case .connected = connectionState { return true }
        return false
    }

    /// What the connection toast rule reads. The connect screen owns the first
    /// connect: with no saved resident, no toast shows.
    var toastInput: CargoConnectionToastRule.Input {
        let phase: CargoLinkPhase
        switch connectionState {
        case .connecting: phase = .connecting
        case .connected: phase = .connected
        case .disconnected, .failed: phase = .down
        }
        return .init(
            phase: phase,
            residentName: presence?.residentName ?? UserDefaults.standard.string(forKey: "residentName"),
            hasSnapshot: snapshot != nil,
            isFirstConnect: !hasSavedResident || snapshot == nil,
            isUserDisconnected: userDisconnected
        )
    }

    var hasSavedResident: Bool {
        hasSavedToken && !residentAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func displayTitle(for rawName: String) -> String {
        CargoRemoteMediaTitle.clean(rawName)
    }

    func posterURL(for rawName: String) -> String? {
        let wanted = displayTitle(for: rawName)
        return snapshot?.library.compactMap { item -> String? in
            guard let poster = item.metadata?.posterURL else { return nil }
            let candidate = [item.title, item.year.map(String.init)].compactMap { $0 }.joined(separator: " ")
            return CargoTitleMatch.matches(candidate, wanted) ? poster : nil
        }.first
    }

    func libraryMatch(for name: String) -> CargoRemoteLibraryItem? {
        libraryMatch(displayName: displayTitle(for: name))
    }

    func libraryMatch(for transfer: CargoRemoteTransfer) -> CargoRemoteLibraryItem? {
        let reference = CargoTitleReference(releaseName: transfer.name, displayName: transfer.displayName)
        let matches = snapshot?.library.filter {
            $0.kind != .video && reference.matches(title: $0.title, year: $0.year, mediaType: $0.kind == .movie ? .movie : .tv)
        } ?? []
        return matches.count == 1 ? matches.first : nil
    }

    private func libraryMatch(displayName: String) -> CargoRemoteLibraryItem? {
        let wanted = CargoTitleMatch.normalize(displayName.components(separatedBy: " · ").first ?? displayName)
        guard !wanted.isEmpty else { return nil }
        let matches = snapshot?.library.filter { item in
            let title = item.year.map { "\(item.title) \($0)" } ?? item.title
            return CargoTitleMatch.normalize(title) == wanted || CargoTitleMatch.normalize(item.title) == wanted
        } ?? []
        return matches.count == 1 ? matches.first : nil
    }

    func setStartTab(_ tab: CargoNavigationDestination) {
        startTab = tab
        UserDefaults.standard.set(tab.rawValue, forKey: "startTab")
    }

    func setWatchlistURL(_ value: String) {
        watchlistURL = value.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(watchlistURL, forKey: "watchlistURL")
    }

    func refreshWatchlist() async {
        await execute(watchlistURL.isEmpty ? .refreshWatchlist : .refreshPersonalWatchlist(url: watchlistURL))
    }

    func updatePersonalWatchlist() async {
        await execute(.refreshPersonalWatchlist(url: watchlistURL))
    }

    func restoreConnection() async {
        guard !restoreAttempted, !userDisconnected else { return }
        restoreAttempted = true
        // A pairing made before the Share extension existed has no shared item yet.
        if sharedCredentials.read() == nil, let token = credentials.readToken(), !token.isEmpty {
            shareCredentialsWithExtension(address: residentAddress, token: token)
        }
        guard !residentAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              hasSavedToken else { return }
        await connect(address: residentAddress, token: "", clearSnapshot: false)
    }

    func retrySavedConnection() async {
        guard connectionState != .connecting else { return }
        userDisconnected = false
        if api != nil {
            await pollOnce()
            return
        }
        restoreAttempted = false
        await restoreConnection()
    }

    func connect(address: String, token: String, clientName: String = "", clearSnapshot: Bool = true) async {
        guard connectionState != .connecting else { return }
        let attempt = UUID()
        connectionAttempt = attempt
        userDisconnected = false
        let previousAPI = api
        api = nil
        presence = nil
        eventRevision = nil
        if clearSnapshot { snapshot = nil }
        connectionState = .connecting
        lastError = nil
        defer {
            if connectionAttempt == attempt, connectionState == .connecting {
                connectionState = .disconnected
            }
            startPolling()
        }

        var address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        var suppliedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if let pairing = CargoPairingLink(parsing: address) {
            address = pairing.serverURL
            suppliedToken = pairing.token
        }
        guard let baseURL = Self.baseURL(from: address) else {
            fail("Enter a valid http:// or https:// Cargo address.")
            return
        }
        let resolvedToken = suppliedToken.isEmpty ? credentials.readToken() : suppliedToken
        guard let resolvedToken, !resolvedToken.isEmpty else {
            fail("Paste the resident Cargo token or open a pairing link.")
            return
        }
        if let previousAPI, previousAPI.baseURL != baseURL {
            _ = try? await previousAPI.unregisterPresence(clientID: clientID)
            guard connectionAttempt == attempt, !Task.isCancelled else { return }
        }

        let remote = CargoRemoteAPIClient(baseURL: baseURL, token: resolvedToken, clientID: clientID)
        CargoResidentAddress.baseURL = baseURL
        do {
            let health = try await remote.health()
            guard connectionAttempt == attempt, !Task.isCancelled else { return }
            guard health.apiVersion == "v1" else {
                fail("This resident uses an unsupported Cargo API version.")
                return
            }
            let name = clientName.trimmingCharacters(in: .whitespacesAndNewlines)
            let registration = CargoRemotePresenceRegistration(
                id: clientID,
                name: name.isEmpty ? defaultClientName : name,
                platform: Self.presencePlatform
            )
            let remotePresence = try await remote.registerPresence(registration)
            let remoteSnapshot = try await remote.snapshot()
            guard connectionAttempt == attempt, !Task.isCancelled else { return }

            try credentials.saveToken(resolvedToken)
            api = remote
            presence = remotePresence
            updateSnapshot(remoteSnapshot)
            eventRevision = nil
            residentAddress = baseURL.absoluteString
            UserDefaults.standard.set(residentAddress, forKey: "residentAddress")
            hasSavedToken = true
            shareCredentialsWithExtension(address: residentAddress, token: resolvedToken)
            UserDefaults.standard.set(remotePresence.residentName, forKey: "residentName")
            markConnected()
        } catch {
            guard connectionAttempt == attempt else { return }
            if Task.isCancelled {
                connectionState = .disconnected
            } else {
                fail(error.localizedDescription)
            }
        }
    }

    private func shareCredentialsWithExtension(address: String, token: String) {
        guard !address.isEmpty else { return }
        sharedCredentials.save(CargoSharedCredentials(address: address, clientID: clientID, token: token))
    }

    func disconnectByUser() async {
        userDisconnected = true
        connectionAttempt = UUID()
        stopPolling()
        let previousAPI = api
        api = nil
        presence = nil
        eventRevision = nil
        connectionState = .disconnected
        lastError = nil
        await withdrawScreen()
        screen.disconnect()
        if let previousAPI {
            _ = try? await previousAPI.unregisterPresence(clientID: clientID)
        }
    }

    func refresh() async {
        guard let api else {
            if !userDisconnected { await retrySavedConnection() }
            return
        }
        do {
            async let remotePresence = api.presence()
            async let remoteSnapshot = api.snapshot()
            let (freshPresence, freshSnapshot) = try await (remotePresence, remoteSnapshot)
            guard self.api === api, !Task.isCancelled else { return }
            presence = freshPresence
            updateSnapshot(freshSnapshot)
            markConnected()
        } catch {
            guard self.api === api, !Task.isCancelled else { return }
            await failIfUnreachable(error, api: api, message: error.localizedDescription)
        }
    }

    func connectionMetrics() async throws -> CargoConnectionMetrics {
        guard let api else { throw WatchlistConnectionError.offline }
        let result = try await api.connectionMetrics()
        guard self.api === api else { throw WatchlistConnectionError.offline }
        return result
    }

    /// Re-reads who is connected. The Devices list calls it while it is visible.
    func refreshPresence() async {
        guard let api, isConnected else { return }
        guard let fresh = try? await api.presence(), self.api === api else { return }
        presence = fresh
    }

    /// The Devices list: the resident, connected devices and known screens.
    var deviceList: [CargoDeviceListItem] {
        guard let presence else { return [] }
        return CargoDeviceListItem.build(
            presence: presence,
            players: snapshot?.players ?? [],
            thisDeviceID: clientID
        )
    }

    func libraryTrashPlan(itemID: String) async -> CargoLibraryTrashPlan? {
        guard let api, isConnected else { return nil }
        do {
            let result = try await api.execute(.prepareLibraryTrash(id: itemID))
            guard let plan = result.libraryTrashPlan else {
                actionError = "The resident did not return a Trash confirmation."
                return nil
            }
            return plan
        } catch {
            actionError = error.localizedDescription
            return nil
        }
    }

    func execute(_ command: CargoRemoteCommand) async {
        guard let api else { return }
        do {
            updateSnapshot(try await api.execute(command))
            actionError = nil
        } catch {
            actionError = error.localizedDescription
        }
    }

    func executeWithUndo(_ action: CargoUndoAction, command: CargoRemoteCommand, message: String? = nil) {
        enqueueWithUndo(action, message: message) { await $0.execute(command) }
    }

    /// Prepares the plan after the undo delay, so the title hides at once.
    func trashLibraryItemWithUndo(itemID: String) {
        enqueueWithUndo(.libraryTrash(itemID)) { model in
            guard let plan = await model.libraryTrashPlan(itemID: itemID) else { return }
            await model.execute(.confirmLibraryTrash(planID: plan.id))
        }
    }

    private func enqueueWithUndo(
        _ action: CargoUndoAction, message: String? = nil, perform: @escaping @MainActor (CargoClientModel) async -> Void
    ) {
        guard let api, isConnected else {
            actionError = "Connect to Cargo and try again."
            return
        }
        undoQueue.enqueue(action, message: message) { [weak self] in
            guard let self else { return }
            guard self.api === api, self.isConnected else {
                self.actionError = "Action canceled because the Cargo connection changed."
                return
            }
            await perform(self)
        }
    }

    func fillMissingSubscriptionSchedules() async {
        guard let api, isConnected else { return }
        guard let result = try? await api.execute(.refreshSubscriptionSchedule(onlyIfMissing: true)),
              self.api === api, !Task.isCancelled else { return }
        updateSnapshot(result)
    }

    func startPlayback(_ target: CargoPlaybackRequest) async throws -> CargoRemotePlaybackSession {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        let session = try await api.createPlaybackSession(
            itemID: target.itemID, season: target.season, episode: target.episode, capabilities: .thisDevice,
            audioTrack: rememberedAudioTrack(for: target)
        )
        guard self.api === api, isConnected else {
            try? await api.revokePlaybackSession(id: session.id)
            throw WatchlistConnectionError.offline
        }
        playbackConnections[session.id] = PlaybackConnection(api: api, target: target)
        return session
    }

    private func rememberedAudioTrack(for target: CargoPlaybackRequest) -> Int? {
        CargoSessionAudio.rememberedTrack(
            for: CargoSubtitleChoiceMemory.key(itemID: target.itemID, season: target.season, episode: target.episode)
        )
    }

    /// Replaces a playback session the resident lost, most often after a
    /// restart (#195). The new session plays the same item. Nil: refused.
    func restartPlayback(_ old: CargoRemotePlaybackSession) async -> CargoRemotePlaybackSession? {
        guard let connection = playbackConnections[old.id] else { return nil }
        let api = self.api ?? connection.api
        let target = connection.target
        guard let session = try? await api.createPlaybackSession(
            itemID: target.itemID, season: target.season, episode: target.episode, capabilities: .thisDevice,
            audioTrack: rememberedAudioTrack(for: target)
        ) else { return nil }
        guard playbackConnections.removeValue(forKey: old.id) != nil else {
            // The player closed while the new session opened.
            try? await api.revokePlaybackSession(id: session.id)
            return nil
        }
        playbackConnections[session.id] = PlaybackConnection(api: api, target: target)
        // The resident lost the old session. A revoke is harmless if it kept it.
        Task { try? await connection.api.revokePlaybackSession(id: old.id) }
        return session
    }

    /// The resident name for player text. "your Mac" before the first answer.
    var residentDisplayName: String {
        presence?.residentName ?? UserDefaults.standard.string(forKey: "residentName") ?? "your Mac"
    }

    /// Sends a player failure to the resident log.
    func reportPlaybackError(_ report: CargoPlaybackErrorReport) {
        guard let connection = playbackConnections[report.playbackSessionID] ?? api.map({
            PlaybackConnection(api: $0, target: CargoPlaybackRequest(itemID: report.libraryItemID ?? ""))
        }) else { return }
        Task { try? await connection.api.reportPlaybackError(report) }
    }

    /// Sends the player's buffer, rate and stalls to the resident of the session.
    func reportPlaybackHealth(_ report: CargoPlaybackHealthReport) {
        guard let api = playbackConnections[report.playbackSessionID]?.api ?? api else { return }
        Task { try? await api.reportPlaybackHealth(report) }
    }

    /// The subtitle search of the open player (cargo#481), on the resident of the session.
    func subtitleSearchService(for session: CargoRemotePlaybackSession) -> CargoSubtitleSearchService {
        let target = CargoSubtitleTarget(playbackSessionID: session.id)
        return CargoSubtitleSearchService(
            search: { [weak self] language in
                guard let api = self?.playbackConnections[session.id]?.api ?? self?.api else {
                    throw CargoRemoteAPIClient.ClientError.invalidResponse
                }
                return try await api.searchSubtitles(target, language: language)
            },
            get: { [weak self] fileID, language in
                guard let api = self?.playbackConnections[session.id]?.api ?? self?.api else {
                    throw CargoRemoteAPIClient.ClientError.invalidResponse
                }
                return try await api.getSubtitle(target, fileID: fileID, language: language)
            }
        )
    }

    /// The subtitle search for what a screen plays (cargo#523). The remote does not know
    /// the screen's session, so it searches by the Library item, season and episode.
    func subtitleSearchService(forScreen player: CargoRemotePlayerState) -> CargoSubtitleSearchService {
        let target = CargoSubtitleTarget(libraryItemID: player.libraryItemID, season: player.season, episode: player.episode)
        return CargoSubtitleSearchService(
            search: { [weak self] language in
                guard let api = self?.api else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
                return try await api.searchSubtitles(target, language: language)
            },
            get: { [weak self] fileID, language in
                guard let api = self?.api else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
                return try await api.getSubtitle(target, fileID: fileID, language: language)
            }
        )
    }

    func libraryItemID(forPlayback session: CargoRemotePlaybackSession) -> String? {
        playbackConnections[session.id]?.target.itemID
    }

    func closePlayback(_ session: CargoRemotePlaybackSession) async {
        guard let connection = playbackConnections.removeValue(forKey: session.id) else { return }
        try? await connection.api.revokePlaybackSession(id: session.id)
    }

    func playbackPosition(itemID: String, season: Int? = nil, episode: Int? = nil) -> Double? {
        guard let position = snapshot?.playbackProgress.first(where: {
            $0.libraryItemID == itemID && $0.season == season && $0.episode == episode
        })?.positionSeconds,
              position > 0, position <= 86_400 else { return nil }
        return position
    }

    @discardableResult
    func savePlaybackPosition(_ session: CargoRemotePlaybackSession, position: Double, completed: Bool) async -> Bool {
        guard var connection = playbackConnections[session.id] else { return false }
        connection.sequence += 1
        playbackConnections[session.id] = connection
        let update = CargoRemotePlaybackProgressUpdate(
            playbackSessionID: session.id, sequence: connection.sequence, positionSeconds: position, completed: completed
        )
        guard let result = try? await connection.api.updatePlaybackProgress(update), result.accepted else { return false }
        if playbackConnections[session.id]?.sequence == connection.sequence, api === connection.api {
            snapshot?.playbackProgress.removeAll {
                $0.libraryItemID == connection.target.itemID
                    && $0.season == connection.target.season && $0.episode == connection.target.episode
            }
            if let progress = result.progress {
                snapshot?.playbackProgress.append(progress)
            }
        }
        return true
    }

    func seriesSubscribeAction(imdbID: String?, tmdbID: Int?, title: String, year: Int?) -> CargoTitleDetailAction? {
        guard isConnected else { return nil }
        let normalizedIMDbID = imdbID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hasIMDbID = normalizedIMDbID.map { $0.hasPrefix("tt") && $0.count > 2 } ?? false
        let hasTMDBID = tmdbID.map { $0 > 0 } ?? false
        guard hasIMDbID || hasTMDBID else { return nil }
        return .subscribeSeries(imdbID: hasIMDbID ? normalizedIMDbID : nil, tmdbID: hasTMDBID ? tmdbID : nil, title: title, year: year)
    }

    func seriesSubscription(imdbID: String?, tmdbID: Int?) -> CargoRemoteSubscription? {
        guard let ref = CargoTitleRef(mediaType: .tv, tmdbID: tmdbID, imdbID: imdbID) else { return nil }
        return snapshot?.subscriptions.series(matching: ref)
    }

    func toggleSeriesSubscription(imdbID: String?, tmdbID: Int?, title: String, year: Int?) async {
        if let existing = seriesSubscription(imdbID: imdbID, tmdbID: tmdbID) {
            await execute(.removeSubscription(id: existing.id))
        } else {
            await subscribeSeries(imdbID: imdbID, tmdbID: tmdbID, title: title, year: year)
        }
    }

    func subscribeSeries(imdbID: String?, tmdbID: Int?, title: String, year: Int?) async {
        await execute(.addSeriesSubscription(
            imdbID: imdbID,
            tmdbID: tmdbID,
            title: title,
            year: year,
            backfill: .newOnly
        ))
    }

    /// The year in review of the viewing diary (#405). The resident computes it: hours need the SSD copy.
    func yearInReview(year: Int) async throws -> CargoYearInReview {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        return try await api.yearInReview(year: year)
    }

    func imdbLiteTitle(key: String) async throws -> CargoIMDbLiteTitle {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        let details = try await api.imdbLiteTitle(key: key)
        guard Self.matchesIMDbLiteTitle(details, key: key) else {
            throw CargoRemoteAPIClient.ClientError.malformedResponse
        }
        return details
    }

    func imdbLiteSeason(tmdbID: Int, season: Int) async throws -> CargoIMDbLiteSeason {
        guard tmdbID > 0, season > 0 else { throw CargoRemoteAPIClient.ClientError.invalidRequest }
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        let result = try await api.imdbLiteSeason(tmdbID: tmdbID, season: season)
        guard result.tmdbID == tmdbID, result.seasonNumber == season else {
            throw CargoRemoteAPIClient.ClientError.malformedResponse
        }
        return result
    }

    func searchIMDbLite(_ request: CargoIMDbLiteSearchRequest) async throws -> CargoIMDbLiteSearchPage {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        return try await api.searchIMDbLite(request)
    }

    func discover(_ query: CargoDiscoverQuery) async throws -> CargoIMDbLiteSearchPage {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        return try await api.discover(query)
    }

    func discoverStreamers(kind: CargoDiscoverKind) async throws -> [CargoDiscoverStreamer] {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        return try await api.discoverStreamers(kind: kind)
    }

    func discoverKeywords(query: String) async throws -> [CargoDiscoverKeyword] {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        return try await api.discoverKeywords(query: query)
    }

    func discoverCollections(query: String) async throws -> [CargoDiscoverCollection] {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        return try await api.discoverCollections(query: query)
    }

    func discoverNetworks(query: String? = nil) async throws -> CargoDiscoverNetworksResponse {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        return try await api.discoverNetworks(query: query)
    }

    @discardableResult
    func discoverSavedViews(_ request: CargoSavedDiscoverViewRequest) async throws -> [CargoSavedDiscoverView] {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        let updated = try await api.discoverSavedViews(request)
        if request.action != .list { await refresh() }
        return updated
    }

    @discardableResult
    func discoverCustomNetworks(_ request: CargoCustomNetworkRequest) async throws -> [CargoTVNetwork] {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        let updated = try await api.discoverCustomNetworks(request)
        if request.action != .list { await refresh() }
        return updated
    }

    func discoverRecommendations(
        kind: CargoDiscoverKind, showWatched: Bool = false
    ) async throws -> CargoDiscoverRecommendationsResponse {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        return try await api.discoverRecommendations(kind: kind, showWatched: showWatched)
    }

    // MARK: Extensions (ADR 0004)

    /// The transport of the shared extension action sheet: the resident's extension routes.
    var extensionActionService: CargoExtensionActionService {
        CargoExtensionActionService(
            options: { [weak self] extensionID, actionID, title in
                guard let self, let api = self.api, self.isConnected else { throw WatchlistConnectionError.offline }
                return try await api.extensionActionOptions(extensionID: extensionID, actionID: actionID, title: title)
            },
            run: { [weak self] extensionID, actionID, request in
                guard let self, let api = self.api, self.isConnected else { throw WatchlistConnectionError.offline }
                let response = try await api.runExtensionAction(extensionID: extensionID, actionID: actionID, request: request)
                await self.refresh()
                return response
            }
        )
    }

    // MARK: Fix Match (#496)

    /// The transport of the shared Fix Match sheet: the resident's search route and the match commands.
    var fixMatchService: CargoFixMatchService {
        CargoFixMatchService(
            search: { [weak self] request in
                guard let self else { throw CancellationError() }
                return try await self.searchIMDbLite(request)
            },
            apply: { [weak self] itemID, hit in
                guard let self, let api = self.api, self.isConnected else { throw WatchlistConnectionError.offline }
                self.updateSnapshot(try await api.execute(.setLibraryMatch(
                    libraryItemID: itemID, tmdbID: hit.tmdbID, mediaType: hit.mediaType
                )))
            },
            reset: { [weak self] itemID in
                guard let self, let api = self.api, self.isConnected else { throw WatchlistConnectionError.offline }
                self.updateSnapshot(try await api.execute(.clearLibraryMatch(libraryItemID: itemID)))
            }
        )
    }

    /// Opens the Fix Match sheet for a Library movie or series.
    func presentFixMatch(libraryItemID: String) {
        guard let item = snapshot?.library.first(where: { $0.id == libraryItemID }), CargoFixMatch.applies(to: item) else {
            return
        }
        fixMatchRequest = CargoFixMatchRequest(item: item, matchedTitle: nil)
    }

    /// Opens the extension action sheet for a title.
    func presentExtensionAction(_ action: CargoTitleExtensionAction, title: CargoPersonalTitle) {
        guard let ref = title.ref else { return }
        extensionActionRequest = CargoExtensionActionRequest(
            action: action, ref: ref, titleName: title.title, year: title.year
        )
    }

    /// Retry, Cancel or Remove on one extension job, then a fresh snapshot.
    func performExternalJobAction(_ job: CargoRemoteExternalJob, _ action: CargoExtensionJobAction) async {
        guard let api, isConnected else {
            actionError = "Connect to Cargo and try again."
            return
        }
        do {
            _ = try await api.performExtensionJobAction(extensionID: job.extensionID, jobID: job.jobID, action: action)
            actionError = nil
            await refresh()
        } catch {
            actionError = error.localizedDescription
        }
    }

    func servicesConfig() async throws -> CargoServicesConfig {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        return try await api.servicesConfig()
    }

    func setServices(_ services: [CargoMyService]) async throws -> CargoServicesConfig {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        let config = try await api.setServices(services)
        watchlistServiceReport = nil
        return config
    }

    /// The IMDb trivia of a title, read by the resident. A failed read has no items and a reason.
    func titleTrivia(imdbID: String) async throws -> CargoTitleTrivia {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        return try await api.titleTrivia(imdbID: imdbID)
    }

    /// The IMDb movie connections of a title, read by the resident. A failed read has no groups and a reason.
    func titleConnections(imdbID: String) async throws -> CargoTitleConnections {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        return try await api.titleConnections(imdbID: imdbID)
    }

    func availability(key: String) async throws -> CargoTitleAvailability {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        return try await api.availability(key: key)
    }

    /// The media file names of one Library title. Only file names travel, never a path.
    func libraryFiles(libraryItemID: String) async throws -> CargoLibraryFiles {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        return try await api.libraryFiles(libraryItemID: libraryItemID)
    }

    /// Builds a fresh report and keeps it for the Watchlist filter and badges.
    @discardableResult
    func refreshWatchlistServices() async throws -> CargoWatchlistServiceReport {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        let report = try await api.watchlistServiceReport()
        watchlistServiceReport = report
        return report
    }

    func imdbLiteGenres() async throws -> [CargoIMDbLiteGenre] {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        return try await api.imdbLiteGenres()
    }

    func imdbLiteRecent(_ request: CargoIMDbLiteRecentRequest) async throws -> CargoIMDbLiteSearchPage {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        return try await api.imdbLiteRecent(request)
    }

    func searchIMDbLiteCompanies(query: String) async throws -> [CargoIMDbLiteCompany] {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        return try await api.searchIMDbLiteCompanies(query: query)
    }

    func imdbLitePerson(id: Int) async throws -> CargoIMDbLitePerson {
        guard id > 0 else { throw CargoRemoteAPIClient.ClientError.invalidRequest }
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        let person = try await api.imdbLitePerson(id: id)
        guard person.id == id, !person.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CargoRemoteAPIClient.ClientError.malformedResponse
        }
        return person
    }

    func imdbLiteTrending(page: Int = 1) async throws -> CargoIMDbLiteSearchPage {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        return try await api.imdbLiteTrending(page: page)
    }

    /// The resident has the YouTube key and tools. The Search scope, Get and Play now show only then.
    var isYouTubeReady: Bool { snapshot?.isYouTubeReady == true }
    var hasExtensionVideoSources: Bool { !(snapshot?.extensionVideoSources.isEmpty ?? true) }
    var hasVideoDiscover: Bool { snapshot?.hasVideoDiscover == true }

    /// Searches YouTube through the resident. A pasted YouTube link returns its one video.
    func searchYouTube(query: String) async throws -> [CargoYouTubeResultRow] {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        let result = try await api.searchYouTube(query: query)
        return CargoYouTubeResultRow.rows(from: result.hits)
    }

    /// The details of one video. `videos.list` only, cached on the resident for 24 hours.
    func youtubeVideo(videoID: String) async throws -> CargoYouTubeVideoDetail {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        return try await api.youtubeVideo(videoID: videoID)
    }

    /// A channel and one page of its uploads. No `search.list`.
    func youtubeChannel(_ channel: String, pageToken: String? = nil) async throws -> CargoYouTubeChannelPage {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        return try await api.youtubeChannel(channel, pageToken: pageToken)
    }

    /// The Discover rows of the YouTube scope. `refresh` asks the resident to read the feeds again.
    func youtubeDiscover(refresh: Bool) async throws -> CargoYouTubeDiscoverState {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        return try await api.youtubeDiscover(refresh: refresh)
    }

    /// Feedback on one Discover video. Not Interested and Fewer from This Channel hide the item at once and
    /// send after the undo delay. More Like This sends at once.
    func discoverFeedback(videoID: String, channelID: String?, action: CargoYouTubeFeedbackAction) {
        let hide: CargoUndoAction
        switch action {
        case .notInterested: hide = .discoverVideo(videoID)
        case .fewerFromChannel: hide = channelID.map { .discoverChannel($0) } ?? .discoverVideo(videoID)
        case .moreLikeThis:
            Task {
                do { try await api?.youtubeFeedback(videoID: videoID, action: action) } catch { actionError = error.localizedDescription }
            }
            return
        }
        enqueueWithUndo(hide) { model in
            do { try await model.api?.youtubeFeedback(videoID: videoID, action: action) } catch { model.actionError = error.localizedDescription }
        }
    }

    /// The Discover seeds: list, add, edit or remove.
    func youtubeSeeds(_ request: CargoYouTubeSeedRequest) async throws -> CargoYouTubeSeedList {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        return try await api.youtubeSeeds(request)
    }

    func discoverDestinations() async throws -> [CargoDestinationSummary] {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        return try await api.discoverDestinations().destinations
    }

    func discoverDestination(_ request: CargoDestinationPageRequest) async throws -> CargoDestinationPage {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        return try await api.discoverDestination(request)
    }

    func extensionVideoChannel(
        extensionID: String, sourceID: String, channelID: String, cursor: String? = nil
    ) async throws -> CargoExtensionVideoChannelResponse {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        return try await api.extensionVideoChannel(
            extensionID: extensionID,
            sourceID: sourceID,
            request: CargoExtensionVideoChannelRequest(channelID: channelID, cursor: cursor)
        )
    }

    /// Removes a seed after the undo delay. The list hides it at once.
    func removeSeedWithUndo(_ seed: CargoYouTubeSeed, completion: @escaping @MainActor (CargoYouTubeSeedList?) -> Void) {
        enqueueWithUndo(.discoverSeed(seed.id)) { model in
            let list = try? await model.youtubeSeeds(CargoYouTubeSeedRequest(action: .remove, id: seed.id))
            completion(list)
        }
    }

    /// The Library item of a downloaded video.
    func libraryVideo(videoID: String) -> CargoRemoteLibraryItem? {
        snapshot?.library.first { $0.kind == .video && $0.videoID == videoID }
    }

    /// Starts a YouTube download. The resident reports an error through the same alert as every command.
    func getYouTube(videoID: String) async {
        await execute(.youtubeGet(videoID: videoID))
    }

    /// Follows or unfollows a YouTube channel on the resident.
    func setYouTubeFollow(channelID: String, follow: Bool) async {
        await execute(follow ? .youtubeFollow(channel: channelID) : .youtubeUnfollow(channelID: channelID))
    }

    func searchIMDbLitePeople(query: String, page: Int = 1) async throws -> CargoIMDbLitePeoplePage {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        return try await api.searchIMDbLitePeople(query: query, page: page)
    }

    /// The Import from Link sheet reads and confirms through the paired resident.
    var listImportService: CargoListImportService {
        CargoListImportService(
            extract: { [weak self] request in
                guard let self, let api = self.api, self.isConnected else { throw WatchlistConnectionError.offline }
                return try await api.listImportExtract(request)
            },
            confirm: { [weak self] request in
                guard let self, let api = self.api, self.isConnected else { throw WatchlistConnectionError.offline }
                let result = try await api.listImportConfirm(request)
                await self.refresh()
                return result
            },
            progress: { [weak self] id in
                guard let self, let api = self.api else { return nil }
                return try await api.listImportProgress(id: id)
            },
            cancel: { [weak self] id in
                guard let self, let api = self.api else { return }
                try await api.listImportCancel(id: id)
            },
            follow: { [weak self] request in
                guard let self, let api = self.api, self.isConnected else { throw WatchlistConnectionError.offline }
                return try await api.followListSource(request)
            }
        )
    }

    func isIMDbLiteBookmarked(_ hit: CargoIMDbLiteSearchHit) -> Bool {
        snapshot?.imdbLiteBookmarks.contains(where: { $0.id == hit.id }) ?? false
    }

    func setIMDbLiteBookmark(_ hit: CargoIMDbLiteSearchHit, isSaved: Bool) async {
        guard let api, isConnected else {
            actionError = WatchlistConnectionError.offline.localizedDescription
            return
        }
        do {
            let request = CargoIMDbLiteBookmarkRequest(
                key: hit.id,
                title: isSaved ? hit : nil,
                isSaved: isSaved
            )
            updateSnapshot(try await api.setIMDbLiteBookmark(request))
            actionError = nil
        } catch {
            actionError = error.localizedDescription
        }
    }

    private static func matchesIMDbLiteTitle(_ details: CargoIMDbLiteTitle, key value: String) -> Bool {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !details.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              details.tmdbID > 0,
              details.mediaType == "movie" || details.mediaType == "tv" else { return false }
        if key.hasPrefix("tt") {
            let digits = key.dropFirst(2)
            return (1...30).contains(digits.count)
                && digits.utf8.allSatisfy { (48...57).contains($0) }
                && details.imdbID?.lowercased() == key
        }
        let parts = key.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0] == "tmdb",
              let tmdbID = Int(parts[2]), tmdbID > 0 else { return false }
        return (parts[1] == "movie" || parts[1] == "tv")
            && details.mediaType == parts[1]
            && details.tmdbID == tmdbID
    }

    /// The releases that fit, best first, and the number Chill returned before Cargo removed the rest.
    func releaseSearch(query: String) async throws -> (releases: [CargoRemoteSearchResult], found: Int) {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        let state = try await api.search(query: query)
        return (
            CargoReleaseRanking.ranked(state.results, hardwareProfile: snapshot?.hardwareQualityProfile),
            state.results.count
        )
    }

    func submitWatchlistRelease(_ release: CargoRemoteSearchResult, imdbID: String, requestID: UUID) async throws {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        let updated = try await api.execute(.sendWatchlistRelease(
            imdbID: imdbID, url: release.link, title: release.title, requestID: requestID
        ))
        updateSnapshot(updated)
    }

    /// Sends one Chill release to Put.io. It throws, so the release list shows the failure as a toast.
    func sendChillRelease(_ release: CargoRemoteSearchResult) async throws {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        updateSnapshot(try await api.execute(.sendChillRelease(url: release.link, title: release.title)))
    }

    /// Shows a failed Get as a toast in the release list, never an alert, and clears it after its delay.
    func showReleaseSendFailure(_ error: Error?) {
        releaseSendFailureTask?.cancel()
        guard let error else {
            releaseSendFailure = nil
            return
        }
        let toast = CargoReleaseSendState.failureToast(error.localizedDescription)
        releaseSendFailure = toast
        guard case .after(let seconds) = toast.dismissal else { return }
        releaseSendFailureTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.releaseSendFailure = nil
        }
    }

    func createTheaterLink(_ command: CargoRemoteCommand) async throws -> CargoRemoteTheaterLink {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        let response = try await api.execute(command)
        guard let link = response.createdTheaterLink else { throw CargoRemoteAPIClient.ClientError.malformedResponse }
        return link
    }

    private enum WatchlistConnectionError: LocalizedError {
        case offline

        var errorDescription: String? { "Connect to the Cargo resident and try again." }
    }

    func setActive(_ active: Bool) {
        isActive = active
        if active {
            startPolling(immediately: true)
        } else {
            stopPolling()
        }
    }

    private func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
    }

    private var pollInterval: Duration {
        if remoteSheetOpen { return .seconds(1) }
        // A running source job (a YouTube Get) moves its progress often. Read it every 2 seconds.
        if snapshot?.downloadJobs?.contains(where: \.isInProgress) == true { return .seconds(2) }
        if !activePlayers.isEmpty || Date() < fastPollUntil { return .seconds(3) }
        return .seconds(5)
    }

    /// Two loops. The events loop long-polls the resident (`wait`), so a change shows at once.
    /// An older resident ignores `wait`: the loop then pauses `pollInterval` between calls
    /// (`CargoEventLongPoll.pause`). The heartbeat loop keeps the presence lease alive.
    private func startPolling(immediately: Bool = false) {
        guard isActive, !userDisconnected, hasSavedResident, pollTask == nil else { return }
        pollTask = Task { [weak self] in
            if immediately { await self?.checkConnection() }
            while !Task.isCancelled {
                guard let self else { return }
                if self.api == nil {
                    try? await Task.sleep(for: self.pollInterval)
                    guard !Task.isCancelled else { return }
                    await self.checkConnection()
                    continue
                }
                let started = Date()
                let changed = await self.pollOnce(wait: CargoEventLongPoll.waitSeconds)
                let pause = CargoEventLongPoll.pause(
                    afterAnswerIn: Date().timeIntervalSince(started),
                    changed: changed,
                    fallback: TimeInterval(self.pollInterval.components.seconds)
                )
                if pause > 0 { try? await Task.sleep(for: .seconds(pause)) }
            }
        }
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(14))
                guard !Task.isCancelled, let self else { return }
                await self.heartbeat()
            }
        }
    }

    private func checkConnection() async {
        if api != nil {
            await pollOnce()
        } else {
            await retrySavedConnection()
        }
    }

    private func heartbeat() async {
        guard let api else { return }
        do {
            let currentPresence: CargoRemotePresence
            do {
                currentPresence = try await api.heartbeatPresence(clientID: clientID)
            } catch CargoRemoteAPIClient.ClientError.api(let error) where error.code == "presence_peer_not_found" {
                let registration = CargoRemotePresenceRegistration(id: clientID, name: defaultClientName, platform: Self.presencePlatform)
                currentPresence = try await api.registerPresence(registration)
                guard self.api === api, !Task.isCancelled else { return }
                eventRevision = nil
            }
            guard self.api === api, !Task.isCancelled else { return }
            presence = currentPresence
        } catch {
            guard self.api === api, !Task.isCancelled else { return }
            await failIfUnreachable(error, api: api, message: "Connection lost: \(error.localizedDescription)")
        }
    }

    /// Reads the event feed once and applies a change. Returns `true` for a change, `false` for none
    /// and `nil` when the call failed or did not run. `wait` holds the call at the resident.
    @discardableResult
    private func pollOnce(wait: Int? = nil) async -> Bool? {
        guard let api, !pollInFlight else { return nil }
        pollInFlight = true
        defer { pollInFlight = false }
        do {
            let event = try await api.events(
                since: eventRevision, wait: wait, epoch: snapshot == nil ? nil : eventEpoch
            )
            guard self.api === api, !Task.isCancelled else { return nil }
            eventRevision = event.revision
            eventEpoch = event.epoch
            if event.changed {
                if let eventSnapshot = event.snapshot {
                    updateSnapshot(eventSnapshot)
                } else if let live = event.live, let current = snapshot {
                    // The saved copy needs positions, not the live state of a player.
                    updateSnapshot(current.applying(live), savesCopy: live.playbackProgress != nil)
                } else {
                    let updated = try await api.snapshot()
                    guard self.api === api, !Task.isCancelled else { return nil }
                    updateSnapshot(updated)
                }
            }
            markConnected()
            return event.changed
        } catch {
            guard self.api === api, !Task.isCancelled else { return nil }
            await failIfUnreachable(error, api: api, message: "Connection lost: \(error.localizedDescription)")
            return nil
        }
    }

    /// One failed request is not an outage. Fail the link only after the
    /// resident fails its health checks. Otherwise keep the old data, and the
    /// next poll brings fresh data. A running player counts the same way: the
    /// health checks decide.
    private func failIfUnreachable(_ error: Error, api: CargoRemoteAPIClient, message: String) async {
        let outage = await api.confirmOutage(after: error)
        guard self.api === api, !Task.isCancelled else { return }
        if outage {
            fail(message)
        } else {
            markConnected()
        }
    }

    // MARK: Play target and remote

    /// Screens a controller can play on: online Apple TVs from the snapshot.
    /// Screens a controller can play on: online Apple TVs, then other
    /// iPhones whose player is open (`CargoScreenList`). Never this device.
    var onlineScreens: [CargoPlayScreen] {
        CargoScreenList.targets(snapshot?.players ?? [], excluding: clientID)
            .map { CargoPlayScreen(target: .screen($0.screenID), name: $0.screenName) }
    }

    /// The other screen that plays the title now, for its title page.
    func playingScreen(for state: CargoTitleState) -> CargoRemotePlayerState? {
        guard isConnected else { return nil }
        return CargoScreenList.playingScreen(for: state, among: snapshot?.players ?? [], excluding: clientID)
    }

    var playTargets: [CargoPlayScreen] {
        var list = [CargoPlayScreen(target: .thisDevice, name: deviceName)]
        list += onlineScreens
        if let id = defaultScreenID, !list.contains(where: { $0.target == .screen(id) }) {
            list.append(CargoPlayScreen(target: .screen(id), name: defaultScreenName ?? "Apple TV"))
        }
        return list
    }

    /// The Play menu order: the current target first.
    var orderedPlayTargets: [CargoPlayScreen] {
        let current = currentTarget
        return playTargets.filter { $0.target == current } + playTargets.filter { $0.target != current }
    }

    private var deviceName: String { "This \(UIDevice.current.model)" }

    var deviceSymbol: String { UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone" }

    /// Apple TVs whose Cargo app runs in front, in list order.
    var frontScreenIDs: [UUID] {
        (snapshot?.players ?? []).filter { $0.platform == "tvOS" && $0.inFront }.map(\.screenID)
    }

    var currentTarget: CargoPlayTarget {
        CargoPlayTargetRule.resolve(
            defaultScreenID: defaultScreenID,
            sessionTarget: sessionTarget,
            lastTarget: lastTarget,
            frontScreenIDs: frontScreenIDs,
            knownScreenIDs: playTargets.compactMap { if case .screen(let id) = $0.target { id } else { nil } }
        )
    }

    var remoteBarVisible: Bool { featuredPlayer != nil || frontTargetScreen != nil }

    /// The Apple TV that shows the remote bar: it is the current target and
    /// runs Cargo in front.
    var frontTargetScreen: CargoRemotePlayerState? {
        guard case .screen(let id) = currentTarget, frontScreenIDs.contains(id) else { return nil }
        return snapshot?.players.first { $0.screenID == id }
    }

    func name(of target: CargoPlayTarget) -> String {
        playTargets.first { $0.target == target }?.name ?? deviceName
    }

    func setDefaultScreen(_ screen: CargoPlayScreen?) {
        if case .screen(let id)? = screen?.target {
            defaultScreenID = id
            defaultScreenName = screen?.name
            UserDefaults.standard.set(id.uuidString, forKey: "defaultScreenID")
            UserDefaults.standard.set(screen?.name, forKey: "defaultScreenName")
        } else {
            defaultScreenID = nil
            defaultScreenName = nil
            UserDefaults.standard.removeObject(forKey: "defaultScreenID")
            UserDefaults.standard.removeObject(forKey: "defaultScreenName")
        }
        sessionTarget = nil
    }

    private func choose(_ target: CargoPlayTarget) {
        // A local play while an Apple TV runs in front is a one-off: the TV stays the target.
        if target == .thisDevice, defaultScreenID == nil, !frontScreenIDs.isEmpty { return }
        lastTarget = target
        sessionTarget = target
        switch target {
        case .thisDevice: UserDefaults.standard.removeObject(forKey: "lastPlayTarget")
        case .screen(let id): UserDefaults.standard.set(id.uuidString, forKey: "lastPlayTarget")
        }
    }

    /// Play on a target. This iPhone runs `local`. A screen gets a `play` command.
    func play(_ request: CargoPlaybackRequest, on target: CargoPlayTarget, local: (CargoPlaybackRequest) -> Void) {
        choose(target)
        switch target {
        case .thisDevice:
            local(request)
        case .screen(let id):
            let action = CargoRemotePlayerAction.play(
                libraryItemID: request.itemID, season: request.season, episode: request.episode,
                startAt: request.startPosition ?? 0
            )
            let screenName = name(of: target)
            Task { await sendPlayerCommand(action, to: id, name: screenName) }
        }
    }

    /// Screens that play or pause now. This iPhone's own player is not one:
    /// it never shows in its own mini player.
    var activePlayers: [CargoRemotePlayerState] {
        (snapshot?.players ?? [])
            .filter { $0.screenID != clientID && [.playing, .paused, .loading].contains($0.status) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    /// The player the mini player shows. The current target wins.
    var featuredPlayer: CargoRemotePlayerState? {
        let active = activePlayers
        if case .screen(let id) = currentTarget, let match = active.first(where: { $0.screenID == id }) {
            return match
        }
        return active.first
    }

    func posterURL(for player: CargoRemotePlayerState) -> String? {
        guard let id = player.libraryItemID else { return nil }
        return snapshot?.library.first { $0.id == id }?.metadata?.posterURL
    }

    func nowPlayingDestination(for player: CargoRemotePlayerState) -> CargoNowPlayingDestination? {
        player.pageDestination(in: snapshot?.library ?? [])
    }

    func titleDetail(for item: CargoRemoteLibraryItem) -> CargoTitleDetail {
        let metadata = item.metadata
        // The page shows the file name on its own line (#275). It never shows the folder path.
        let metadataLine = [
            item.kind == .show && item.seasonCount > 1 ? "\(item.seasonCount) seasons" : nil,
            ByteCountFormatter.string(fromByteCount: item.sizeBytes, countStyle: .file)
        ]
        .compactMap { $0 }
        .joined(separator: " · ")

        return CargoTitleDetail(
            id: "library-\(item.id)",
            title: item.title,
            subtitle: CargoLibraryRowPresentation.detail(item),
            posterURL: metadata?.posterURL,
            rating: metadata?.rating,
            ratingSource: metadata == nil ? nil : "TMDB",
            overview: metadata?.overview,
            metadataLine: metadataLine,
            action: nil,
            subscribeSeries: item.kind == .show && metadata?.mediaType == "tv"
                ? seriesSubscribeAction(
                    imdbID: metadata?.imdbID ?? (item.id.hasPrefix("tt") ? item.id : nil),
                    tmdbID: metadata?.tmdbID,
                    title: item.title,
                    year: item.year
                )
                : nil,
            episodes: item.kind == .show && metadata?.mediaType == "tv"
                ? item.episodes.keys.sorted().flatMap { season in
                    item.episodes[season, default: []].sorted().map { episode in
                        CargoTitleDetailEpisode(libraryItemID: item.id, season: season, episode: episode)
                    }
                }
                : [],
            imdbLiteKey: metadata.map { "tmdb:\($0.mediaType):\($0.tmdbID)" },
            libraryItemID: item.id
        )
    }

    /// Position now. It moves forward by local time while the screen plays.
    func position(of player: CargoRemotePlayerState, at date: Date = Date()) -> Double {
        var base = player.positionSeconds
        var from = playerSyncDates[player.screenID] ?? player.updatedAt
        if let override = seekOverrides[player.screenID], override.date >= from {
            base = override.seconds
            from = override.date
        }
        var playing = player.status == .playing
        if let tap = playOverrides[player.screenID] {
            (base, from, playing) = (tap.position, tap.date, tap.status == .playing)
        }
        var value = base
        if playing { value += max(0, date.timeIntervalSince(from)) }
        if let duration = player.durationSeconds { value = min(value, duration) }
        return max(0, value)
    }

    /// Sends one command. Returns true when the resident accepted it.
    @discardableResult
    func sendPlayerCommand(_ action: CargoRemotePlayerAction, to screenID: UUID, name: String) async -> Bool {
        guard let api, isConnected else {
            showPlayerError("Connect to Cargo and try again.")
            return false
        }
        do {
            let command = try await api.sendPlayerCommand(target: screenID, action: action, issuedByName: defaultClientName)
            playerError = nil
            if commandNotices.fetch == nil {
                commandNotices.fetch = { [weak self] in try? await self?.api?.playerCommandReceipts() }
            }
            commandNotices.watch(command)
            fastPollUntil = Date().addingTimeInterval(20)
            if case .seek(let seconds) = action {
                seekOverrides[screenID] = (seconds, Date())
                if let tap = playOverrides[screenID] {
                    playOverrides[screenID] = CargoPlayPauseOverride(status: tap.status, position: seconds, date: Date())
                }
            }
            try? await Task.sleep(for: .milliseconds(500))
            if let fresh = try? await api.snapshot() { updateSnapshot(fresh) }
            return true
        } catch CargoRemoteAPIClient.ClientError.api(let error) {
            showPlayerError(error.message)
        } catch {
            showPlayerError("\(name) did not respond")
        }
        return false
    }

    // MARK: Handoff

    /// Screens a playing title can move to, other than its own screen.
    func handoffTargets(from player: CargoRemotePlayerState) -> [CargoPlayScreen] {
        CargoHandoff.targets(from: player, among: snapshot?.players ?? [])
            .filter { $0.screenID != clientID }
            .map { CargoPlayScreen(target: .screen($0.screenID), name: $0.screenName) }
    }

    /// Continue Here: play on this iPhone at the position of the other screen,
    /// then stop that screen.
    func continueHere(_ player: CargoRemotePlayerState) {
        guard let itemID = player.libraryItemID, CargoHandoff.isTransferable(player.status) else { return }
        let position = CargoHandoff.startPosition(
            positionSeconds: self.position(of: player), durationSeconds: player.durationSeconds
        )
        choose(.thisDevice)
        Task {
            // Wait for the remote sheet to dismiss before the player covers the screen.
            try? await Task.sleep(for: .milliseconds(450))
            requestedLocalPlayback = CargoPlaybackRequest(
                itemID: itemID, season: player.season, episode: player.episode, startPosition: position
            )
            await sendPlayerCommand(.stop, to: player.screenID, name: player.screenName)
        }
    }

    /// Move what a screen plays to another screen at the same position. The
    /// source stops only after the target accepted the command.
    func move(_ player: CargoRemotePlayerState, to target: CargoPlayScreen) async {
        guard case .screen(let targetID) = target.target,
              let action = CargoHandoff.playAction(for: player, positionSeconds: position(of: player)) else { return }
        choose(target.target)
        guard await sendPlayerCommand(action, to: targetID, name: target.name) else { return }
        await sendPlayerCommand(.stop, to: player.screenID, name: player.screenName)
    }

    /// Send what plays on this iPhone to a screen. The caller closes the local player.
    func sendLocal(_ request: CargoPlaybackRequest, position: Double, durationSeconds: Double?, to target: CargoPlayScreen) async -> Bool {
        guard case .screen(let id) = target.target else { return false }
        choose(target.target)
        let start = CargoHandoff.startPosition(positionSeconds: position, durationSeconds: durationSeconds)
        return await sendPlayerCommand(
            .play(libraryItemID: request.itemID, season: request.season, episode: request.episode, startAt: start ?? 0),
            to: id, name: target.name
        )
    }

    func command(_ action: CargoRemotePlayerAction, to player: CargoRemotePlayerState) async {
        await sendPlayerCommand(action, to: player.screenID, name: player.screenName)
    }

    /// The play state a remote shows for a screen. A tap on Play or Pause shows at once.
    func status(of player: CargoRemotePlayerState) -> CargoRemotePlayerStatus {
        playOverrides[player.screenID]?.status ?? player.status
    }

    func togglePlayPause(_ player: CargoRemotePlayerState) async {
        let screenID = player.screenID
        let pauses = status(of: player) == .playing
        let tap = CargoPlayPauseOverride(status: pauses ? .paused : .playing, position: position(of: player), date: Date())
        playOverrides[screenID] = tap
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(CargoPlayPauseOverride.lifetime))
            if self?.playOverrides[screenID] == tap { self?.playOverrides[screenID] = nil }
        }
        let sent = await sendPlayerCommand(pauses ? .pause : .resume, to: screenID, name: player.screenName)
        if !sent, playOverrides[screenID] == tap { playOverrides[screenID] = nil }
    }

    private func showPlayerError(_ message: String) {
        playerError = message
        playerErrorTask?.cancel()
        playerErrorTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.playerError = nil
        }
    }

    private func fail(_ message: String) {
        if lastError != message {
            connectionLogger.error("Resident request failed: \(message, privacy: .private)")
        }
        connectionState = .failed(message)
        lastError = message
    }

    private func markConnected() {
        if !isConnected { connectionLogger.info("Resident connection restored") }
        connectionState = .connected(presence?.residentName ?? "Cargo")
        lastError = nil
        updateScreenRole()
    }

    // MARK: Screen role (#65)

    /// The open player calls this when it appears. While it stays open and
    /// the app runs in front, this iPhone is a screen: other devices list it
    /// and send it commands.
    func attachScreenPlayer(_ player: CargoIOSScreenPlayer) {
        screenWithdrawTask?.cancel()
        screenWithdrawTask = nil
        localScreenPlayer = player
        updateScreenRole()
        screen.report(force: true)
    }

    /// The player calls this when it closes. A new session (a recovery, a play
    /// or Next Episode command) attaches a new player at once, so the iPhone
    /// stops being a screen only when no player follows within a moment.
    func detachScreenPlayer(_ player: CargoIOSScreenPlayer) {
        guard localScreenPlayer === player else { return }
        localScreenPlayer = nil
        screen.stop()
        screenAPI = nil
        screenWithdrawTask?.cancel()
        screenWithdrawTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, let self, self.localScreenPlayer == nil else { return }
            await self.screen.withdraw()
        }
    }

    /// The root view calls this when the scene goes to or leaves the
    /// background. In the background the iPhone is no screen.
    func setInBackground(_ background: Bool) {
        guard background != isInBackground else { return }
        isInBackground = background
        if background {
            Task { await withdrawScreen() }
        } else {
            updateScreenRole()
        }
    }

    private func withdrawScreen() async {
        let pending = screenWithdrawTask != nil
        screenWithdrawTask?.cancel()
        screenWithdrawTask = nil
        guard pending || screenAPI != nil || screen.isRunning else { return }
        screenAPI = nil
        await screen.withdraw()
    }

    /// Starts the screen role when a player is open, the app runs in front and
    /// the resident answers. A new resident connection restarts it.
    private func updateScreenRole() {
        guard !isInBackground, localScreenPlayer != nil, let api, isConnected else { return }
        guard !(screen.isRunning && screenAPI === api) else { return }
        screenAPI = api
        screen.start(api: api)
    }

    private func updateSnapshot(_ value: CargoRemoteSnapshot, savesCopy: Bool = true) {
        let previous = Dictionary(snapshot?.players.map { ($0.screenID, $0) } ?? [], uniquingKeysWith: { _, new in new })
        let now = Date()
        for player in value.players where previous[player.screenID] != player {
            playerSyncDates[player.screenID] = now
        }
        for player in value.players where playOverrides[player.screenID]?.isDone(reported: player.status, now: now) == true {
            playOverrides[player.screenID] = nil
        }
        snapshot = value
        guard savesCopy else { return }
        refreshShortcutParameters(for: value)
        if let remoteURL = value.watchlistURL, !remoteURL.isEmpty, remoteURL != watchlistURL {
            watchlistURL = remoteURL
            UserDefaults.standard.set(remoteURL, forKey: "watchlistURL")
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            try FileManager.default.createDirectory(at: snapshotCacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(value).write(to: snapshotCacheURL, options: .atomic)
        } catch {
            // A cache failure must never make a successful resident request fail.
        }
    }

    /// Tells Siri which titles and screens exist, so a spoken title matches. It runs only when
    /// the Library or the screens change, not on each poll.
    private func refreshShortcutParameters(for value: CargoRemoteSnapshot) {
        var hasher = Hasher()
        for item in value.visibleLibrary { hasher.combine(item.id) }
        for player in value.players { hasher.combine(player.screenID) }
        let signature = hasher.finalize()
        guard signature != shortcutSignature else { return }
        shortcutSignature = signature
        CargoShortcuts.updateAppShortcutParameters()
    }

    private static func readSnapshot(from url: URL) -> CargoRemoteSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(CargoRemoteSnapshot.self, from: data)
    }

    private static func baseURL(from value: String) -> URL? {
        guard let url = URL(string: value),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host != nil else { return nil }
        return url
    }
}

// MARK: - Screen pairing

extension CargoClientModel {
    /// A link opened in Cargo: a screen approval or a resident pairing link.
    func handle(url: URL) async {
        if let videoID = CargoYouTubeDeepLink.videoID(from: url) {
            requestedYouTubeVideoID = videoID
        } else if let link = CargoApproveScreenLink(parsing: url) {
            await prepareApproval(link)
        } else if let link = CargoPairingLink(parsing: url) {
            askToPair(link)
        }
    }

    /// An opened link never changes the resident without a tap. The question
    /// names the link's host, and the current resident when one is paired.
    private func askToPair(_ link: CargoPairingLink) {
        let paired = hasSavedResident
        guard let confirmation = CargoPairingLinkConfirmation(
            link: link,
            device: UIDevice.current.model,
            currentAddress: paired ? residentAddress : nil,
            currentName: paired ? (presence?.residentName ?? UserDefaults.standard.string(forKey: "residentName")) : nil
        ) else {
            actionError = "This pairing link has no valid Mac address."
            return
        }
        pairingLinkConfirmation = confirmation
    }

    func confirmPairingLink(_ confirmation: CargoPairingLinkConfirmation) async {
        pairingLinkConfirmation = nil
        await connect(address: confirmation.link.serverURL, token: confirmation.link.token)
    }

    /// Checks that the link names this iPhone's resident and a request that is still open.
    func prepareApproval(_ link: CargoApproveScreenLink) async {
        guard let api, isConnected else {
            actionError = "Pair this iPhone with your Mac first. Then scan the code again."
            return
        }
        do {
            let discovery = try await CargoRemoteAPIClient.discover(at: api.baseURL)
            guard discovery.instanceID == link.residentID else {
                actionError = "This code is for a different Mac. This iPhone is paired with \(discovery.name)."
                return
            }
            let pending = try await api.pendingScreenPairings()
            guard let item = pending.first(where: { $0.requestID == link.requestID && $0.code == link.code }) else {
                actionError = "This code expired. Ask the TV for a new one."
                return
            }
            screenApproval = item
        } catch {
            actionError = error.localizedDescription
        }
    }

    func approveScreen(_ item: CargoPendingScreenPairing) async {
        screenApproval = nil
        guard let api else { return }
        do {
            _ = try await api.approveScreenPairing(requestID: item.requestID, code: item.code)
            pairingNotice = "\(item.screenName) is now a screen."
            await refresh()
        } catch {
            actionError = error.localizedDescription
        }
    }

    func denyScreen(_ item: CargoPendingScreenPairing) async {
        screenApproval = nil
        guard let api else { return }
        do {
            _ = try await api.denyScreenPairing(requestID: item.requestID, code: item.code)
            pairingNotice = "\(item.screenName) was turned away."
        } catch {
            actionError = error.localizedDescription
        }
    }
}

struct CargoIOSCredentials {
    private let service = "app.cargo.CargoIOS"
    private let account = "resident-token"

    func readToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func saveToken(_ token: String) throws {
        let data = Data(token.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw CredentialsError.saveFailed }
        } else if status != errSecSuccess {
            throw CredentialsError.saveFailed
        }
    }

    private enum CredentialsError: LocalizedError {
        case saveFailed

        var errorDescription: String? { "Cargo could not save the resident token." }
    }
}

struct CargoPlayScreen: Identifiable, Equatable {
    let target: CargoPlayTarget
    let name: String

    var id: CargoPlayTarget { target }
}

// MARK: - Screen host

extension CargoClientModel: CargoScreenHost {
    var screenPlayer: (any CargoScreenPlayer)? { localScreenPlayer }
    var screenName: String { defaultClientName }
    var screenIsInFront: Bool { !isInBackground }

    /// A play or Next Episode command opens the title in the open player.
    /// `startAt` nil resumes at the saved position.
    func screenPlay(itemID: String, season: Int?, episode: Int?, startAt: Double?, issuedBy: String) async {
        let request = CargoPlaybackRequest(
            itemID: itemID, season: season, episode: episode,
            startPosition: startAt ?? playbackPosition(itemID: itemID, season: season, episode: episode)
        )
        guard let player = localScreenPlayer, await player.play(request) else {
            screen.reportError("Cargo could not open the title on this iPhone.")
            screen.report(force: true, pending: (itemID, season, episode))
            return
        }
        // The new player view reports its state when it attaches.
    }

    func screenStop() {
        localScreenPlayer?.close()
    }

    func screenResidentAnswered(_ api: CargoRemoteAPIClient) {
        guard self.api === api, case .failed = connectionState else { return }
        markConnected()
    }

    func screenReregister(_ api: CargoRemoteAPIClient) async -> Bool {
        guard self.api === api else { return false }
        let registration = CargoRemotePresenceRegistration(id: clientID, name: defaultClientName, platform: Self.presencePlatform)
        guard let fresh = try? await api.registerPresence(registration), self.api === api else { return false }
        presence = fresh
        eventRevision = nil
        screen.report(force: true)
        return true
    }

    /// The iPhone player runs its own sleep timer.
    func screenTick() {}
}
