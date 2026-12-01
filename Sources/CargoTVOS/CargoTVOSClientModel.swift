import CargoRemoteKit
import Foundation
import Observation
import Security
import TVServices
import UIKit

typealias CargoTVOSContinueWatchingItem = CargoContinueWatchingEntry

@MainActor
@Observable
final class CargoTVOSClientModel {
    var snapshot: CargoRemoteSnapshot?
    var pairingInput: String
    var residentAddress: String
    var residentName: String?
    var isConnecting = false
    var connectionError: String?
    var playbackError: String?
    var playbackSession: CargoRemotePlaybackSession?
    var playbackStartPosition: Double?
    var playerController: CargoTVOSPlayerController?
    var screenName: String
    /// Library item the Top Shelf asked to open. The Library tab consumes it.
    var pendingTitleID: String?
    let codePairing = CargoTVOSCodePairing()

    @ObservationIgnored private var isAppActive = true
    @ObservationIgnored private var commandTask: Task<Void, Never>?
    @ObservationIgnored private var stateTask: Task<Void, Never>?
    @ObservationIgnored private var statePostChain: Task<Void, Never>?
    @ObservationIgnored private var lastPostedSignature: String?
    @ObservationIgnored private var lastPostedAt = Date.distantPast
    @ObservationIgnored private var lastTickPosition: Double?
    @ObservationIgnored private var lastTickAt = Date()
    @ObservationIgnored private var commandError: (message: String, until: Date)?
    @ObservationIgnored private var lastCommandID: UUID?

    private var api: CargoRemoteAPIClient?
    private(set) var presence: CargoRemotePresence?
    private var pollTask: Task<Void, Never>?
    private var playbackConnections: [String: PlaybackConnection] = [:]
    private let clientID: UUID
    private let credentials = CargoTVOSCredentials()
    private let sharedCredentials = CargoSharedCredentialStore()
    private var pendingLink: CargoDeepLink?
    private var lastTopShelfSignature: String?

    private struct PlaybackConnection {
        let api: CargoRemoteAPIClient
        let itemID: String
        let season: Int?
        let episode: Int?
        var sequence: UInt64 = 0
    }

    init() {
        let address = UserDefaults.standard.string(forKey: "residentAddress") ?? ""
        residentAddress = address
        pairingInput = address
        clientID = UserDefaults.standard.string(forKey: "clientID").flatMap(UUID.init) ?? UUID()
        UserDefaults.standard.set(clientID.uuidString, forKey: "clientID")
        screenName = Self.storedScreenName()
        lastCommandID = UserDefaults.standard.string(forKey: "lastPlayerCommandID").flatMap(UUID.init)
        codePairing.onApproved = { [weak self] address, token in
            guard let self else { return nil }
            await self.connect(address: address, token: token)
            return self.isConnected ? nil : (self.connectionError ?? "Cargo could not connect.")
        }
    }

    private static func storedScreenName() -> String {
        let stored = UserDefaults.standard.string(forKey: "screenName")?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return stored.isEmpty ? UIDevice.current.name : stored
    }

    var isConnected: Bool { api != nil && snapshot != nil }

    var libraryItems: [CargoRemoteLibraryItem] {
        snapshot?.library.sorted {
            let left = $0.title.localizedStandardCompare($1.title)
            return left == .orderedSame ? ($0.year ?? 0) > ($1.year ?? 0) : left == .orderedAscending
        } ?? []
    }

    var continueWatching: [CargoTVOSContinueWatchingItem] { snapshot?.continueWatching ?? [] }

    func restoreConnection() async {
        guard api == nil else { return }
        migrateCredentialsToSharedGroup()
        let stored = sharedCredentials.read()
        let address = stored?.address ?? residentAddress
        guard !address.isEmpty, let token = stored?.token ?? credentials.readToken(), !token.isEmpty else { return }
        await connect(address: address, token: token)
    }

    func connectFromPairingInput() async {
        let value = pairingInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if let link = CargoPairingLink(parsing: value) {
            await connect(address: link.serverURL, token: link.token)
        } else {
            await connect(address: value, token: sharedCredentials.read()?.token ?? credentials.readToken() ?? "")
        }
    }

    func connect(pairingURL: URL) async {
        guard let link = CargoPairingLink(parsing: pairingURL) else { return }
        await connect(address: link.serverURL, token: link.token)
    }

    private func connect(address: String, token: String) async {
        guard !isConnecting else { return }
        isConnecting = true
        connectionError = nil
        defer { isConnecting = false }

        guard let baseURL = Self.baseURL(from: address) else {
            connectionError = "Enter a valid Cargo pairing link or resident address."
            return
        }
        guard !token.isEmpty else {
            connectionError = "Enter the Cargo pairing link from your resident Mac."
            return
        }

        let remote = CargoRemoteAPIClient(baseURL: baseURL, token: token, clientID: clientID)
        var registeredPresence = false
        do {
            let health = try await remote.health()
            guard health.apiVersion == "v1" else {
                connectionError = "This resident uses an unsupported Cargo API version."
                return
            }
            let remotePresence = try await remote.registerPresence(
                CargoRemotePresenceRegistration(id: clientID, name: screenName, platform: "tvOS")
            )
            registeredPresence = true
            let remoteSnapshot = try await remote.snapshot()
            try saveCredentials(address: baseURL.absoluteString, token: token)

            api = remote
            presence = remotePresence
            snapshot = remoteSnapshot
            residentAddress = baseURL.absoluteString
            residentName = remotePresence.residentName
            pairingInput = residentAddress
            UserDefaults.standard.set(residentAddress, forKey: "residentAddress")
            startPolling()
            startScreen()
            reloadTopShelfIfChanged()
            consumePendingLink()
        } catch {
            if registeredPresence { _ = try? await remote.unregisterPresence(clientID: clientID) }
            connectionError = error.localizedDescription
        }
    }

    func forgetResident() async {
        pollTask?.cancel()
        pollTask = nil
        stopScreen()
        playbackSession = nil
        playerController = nil
        if let api, presence != nil {
            _ = try? await api.unregisterPresence(clientID: clientID)
        }
        api = nil
        presence = nil
        snapshot = nil
        residentName = nil
        residentAddress = ""
        pairingInput = ""
        UserDefaults.standard.removeObject(forKey: "residentAddress")
        credentials.deleteToken()
        sharedCredentials.delete()
        TVTopShelfContentProvider.topShelfContentDidChange()
    }

    func refresh() async {
        guard let api else { return }
        do {
            let newPresence = try await api.presence()
            let newSnapshot = try await api.snapshot()
            presence = newPresence
            residentName = newPresence.residentName
            snapshot = newSnapshot
            connectionError = nil
            reloadTopShelfIfChanged()
        } catch {
            connectionError = error.localizedDescription
        }
    }

    /// Re-reads who is connected. The Devices list calls it while it is visible.
    func refreshPresence() async {
        guard let api, let fresh = try? await api.presence(), self.api === api else { return }
        presence = fresh
    }

    /// The Devices list: the resident, connected devices and known screens.
    var deviceList: [CargoDeviceListItem] {
        guard let presence else { return [] }
        return CargoDeviceListItem.build(
            presence: presence,
            players: snapshot?.players ?? [],
            thisDeviceID: clientID,
            thisDeviceTag: "This Apple TV"
        )
    }

    func imdbLiteSeason(tmdbID: Int, season: Int) async throws -> CargoIMDbLiteSeason {
        guard let api, isConnected else { throw CargoRemoteAPIClient.ClientError.invalidResponse }
        let result = try await api.imdbLiteSeason(tmdbID: tmdbID, season: season)
        guard result.tmdbID == tmdbID, result.seasonNumber == season else {
            throw CargoRemoteAPIClient.ClientError.malformedResponse
        }
        return result
    }

    func playbackPosition(itemID: String, season: Int? = nil, episode: Int? = nil) -> Double? {
        guard let position = snapshot?.playbackProgress.first(where: {
            $0.libraryItemID == itemID && $0.season == season && $0.episode == episode
        })?.positionSeconds,
              position > 0, position <= 86_400 else { return nil }
        return position
    }

    func startPlayback(
        itemID: String,
        season: Int? = nil,
        episode: Int? = nil,
        startAt: Double? = nil,
        issuedBy: String? = nil
    ) async {
        guard let api, isConnected else {
            playbackError = "Connect Cargo to play from your Library."
            return
        }
        do {
            let session = try await api.createPlaybackSession(itemID: itemID, season: season, episode: episode)
            guard self.api === api, isConnected else {
                try? await api.revokePlaybackSession(id: session.id)
                return
            }
            playbackConnections[session.id] = PlaybackConnection(api: api, itemID: itemID, season: season, episode: episode)
            let position = startAt ?? playbackPosition(itemID: itemID, season: season, episode: episode)
            playbackStartPosition = (position ?? 0) > 0 ? position : nil
            let controller = CargoTVOSPlayerController(session: session, itemID: itemID)
            if let issuedBy, !issuedBy.isEmpty { controller.showBanner("Playing from \(issuedBy)") }
            playerController = controller
            playbackSession = session
            playbackError = nil
            reportPlayerState(force: true)
        } catch {
            playbackError = error.localizedDescription
            commandError = (error.localizedDescription, Date().addingTimeInterval(6))
            reportPlayerState(force: true, itemID: itemID, season: season, episode: episode)
        }
    }

    @discardableResult
    func savePlaybackPosition(
        _ session: CargoRemotePlaybackSession,
        position: Double,
        completed: Bool
    ) async -> Bool {
        guard var connection = playbackConnections[session.id] else { return false }
        connection.sequence += 1
        playbackConnections[session.id] = connection
        let update = CargoRemotePlaybackProgressUpdate(
            playbackSessionID: session.id,
            sequence: connection.sequence,
            positionSeconds: position,
            completed: completed
        )
        guard let result = try? await connection.api.updatePlaybackProgress(update), result.accepted else { return false }
        if playbackConnections[session.id]?.sequence == connection.sequence, api === connection.api,
           var current = snapshot {
            current.playbackProgress.removeAll {
                $0.libraryItemID == connection.itemID && $0.season == connection.season && $0.episode == connection.episode
            }
            if let progress = result.progress { current.playbackProgress.append(progress) }
            snapshot = current
        }
        return true
    }

    func closePlayback(_ session: CargoRemotePlaybackSession) async {
        guard let connection = playbackConnections.removeValue(forKey: session.id) else { return }
        if playbackSession?.id == session.id {
            playbackSession = nil
            playbackStartPosition = nil
        }
        if playerController?.session.id == session.id {
            playerController = nil
            reportPlayerState(force: true)
        }
        try? await connection.api.revokePlaybackSession(id: session.id)
        TVTopShelfContentProvider.topShelfContentDidChange()
    }

    func stopPlayback() {
        playbackSession = nil
        playbackStartPosition = nil
        playerController = nil
        reportPlayerState(force: true)
        TVTopShelfContentProvider.topShelfContentDidChange()
    }

    func stopPlayback(sessionID: String) {
        guard playbackSession?.id == sessionID else { return }
        stopPlayback()
    }

    // MARK: Screen name

    func setScreenName(_ value: String) async {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? UIDevice.current.name : trimmed
        guard name != screenName else { return }
        screenName = name
        UserDefaults.standard.set(name, forKey: "screenName")
        guard let api else { return }
        if let updated = try? await api.registerPresence(
            CargoRemotePresenceRegistration(id: clientID, name: name, platform: "tvOS")
        ) {
            presence = updated
        }
        reportPlayerState(force: true)
    }

    // MARK: Screen role

    func setAppActive(_ active: Bool) {
        isAppActive = active
        if active { startScreen() } else { stopScreen() }
    }

    private func startScreen() {
        stopScreen()
        guard isAppActive, let api, isConnected else { return }
        commandTask = Task { @MainActor [weak self] in
            var failures = 0
            let backoff: [Double] = [1, 2, 5, 10]
            while !Task.isCancelled {
                guard let self else { return }
                do {
                    let command = try await api.nextPlayerCommand(after: self.lastCommandID, wait: 25)
                    failures = 0
                    if let command {
                        self.lastCommandID = command.id
                        UserDefaults.standard.set(command.id.uuidString, forKey: "lastPlayerCommandID")
                        if command.expiresAt > Date() { await self.run(command) }
                    }
                } catch {
                    if Task.isCancelled { return }
                    try? await Task.sleep(for: .seconds(backoff[min(failures, backoff.count - 1)]))
                    failures += 1
                }
            }
        }
        stateTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                self?.reportPlayerState(force: false)
            }
        }
        reportPlayerState(force: true)
    }

    private func stopScreen() {
        commandTask?.cancel()
        commandTask = nil
        stateTask?.cancel()
        stateTask = nil
    }

    private func run(_ command: CargoRemotePlayerCommand) async {
        let controller = playerController
        switch command.action {
        case let .play(itemID, season, episode, startAt):
            await startPlayback(
                itemID: itemID, season: season, episode: episode,
                startAt: startAt, issuedBy: command.issuedByName
            )
            return
        case .pause:
            controller?.pause()
        case .resume:
            controller?.resume()
        case let .seek(seconds):
            await controller?.seek(to: seconds)
        case let .skip(seconds):
            await controller?.skip(by: seconds)
        case let .setSubtitle(trackID):
            controller?.selectSubtitle(trackID: trackID)
        case let .setAudio(trackID):
            controller?.selectAudio(trackID: trackID)
        case .nextEpisode:
            await playNextEpisode()
            return
        case .stop:
            stopPlayback()
            return
        }
        reportPlayerState(force: true)
    }

    private func playNextEpisode() async {
        guard let controller = playerController,
              let season = controller.session.season, let episode = controller.session.episode,
              let item = snapshot?.library.first(where: { $0.id == controller.itemID }) else {
            commandError = ("No next episode.", Date().addingTimeInterval(6))
            reportPlayerState(force: true)
            return
        }
        var next: (Int, Int)?
        if let following = item.episodes[season]?.sorted().first(where: { $0 > episode }) {
            next = (season, following)
        } else if let nextSeason = item.episodes.keys.sorted().first(where: { $0 > season }),
                  let first = item.episodes[nextSeason]?.min() {
            next = (nextSeason, first)
        }
        guard let next else {
            commandError = ("No next episode.", Date().addingTimeInterval(6))
            reportPlayerState(force: true)
            return
        }
        await startPlayback(itemID: item.id, season: next.0, episode: next.1, startAt: 0)
    }

    // MARK: Player state

    private func reportPlayerState(force: Bool, itemID: String? = nil, season: Int? = nil, episode: Int? = nil) {
        guard let api, isConnected else { return }
        if let commandError, commandError.until < Date() { self.commandError = nil }
        let now = Date()
        let state: CargoRemotePlayerState
        if let controller = playerController {
            let position = controller.positionSeconds
            if let last = lastTickPosition {
                let expected = controller.status == .playing ? now.timeIntervalSince(lastTickAt) : 0
                if abs(position - last - expected) > 2.5 { lastPostedSignature = nil }
            }
            lastTickPosition = position
            lastTickAt = now
            state = CargoRemotePlayerState(
                screenID: clientID,
                screenName: screenName,
                platform: "tvOS",
                status: controller.status,
                libraryItemID: controller.itemID,
                title: controller.session.title,
                season: controller.session.season,
                episode: controller.session.episode,
                positionSeconds: position,
                durationSeconds: controller.durationSeconds,
                subtitleTrackID: controller.selectedSubtitleID,
                audioTrackID: controller.selectedAudioID,
                subtitleTracks: controller.subtitleTracks,
                audioTracks: controller.audioTracks,
                errorMessage: commandError?.message ?? controller.failure,
                updatedAt: now
            )
        } else {
            lastTickPosition = nil
            state = CargoRemotePlayerState(
                screenID: clientID,
                screenName: screenName,
                platform: "tvOS",
                status: commandError == nil ? .idle : .failed,
                libraryItemID: itemID,
                season: season,
                episode: episode,
                errorMessage: commandError?.message,
                updatedAt: now
            )
        }
        let signature = [
            state.status.rawValue, state.libraryItemID ?? "", "\(state.season ?? -1)", "\(state.episode ?? -1)",
            state.subtitleTrackID ?? "-", state.audioTrackID ?? "-", "\(state.subtitleTracks.count)",
            "\(state.audioTracks.count)", state.errorMessage ?? ""
        ].joined(separator: "|")
        let heartbeat = state.status == .playing && now.timeIntervalSince(lastPostedAt) >= 5
        guard force || signature != lastPostedSignature || heartbeat else { return }
        lastPostedSignature = signature
        lastPostedAt = now
        let previous = statePostChain
        statePostChain = Task {
            await previous?.value
            _ = try? await api.postPlayerState(state)
        }
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self, let api = self.api else { return }
                do {
                    self.presence = try await api.heartbeatPresence(clientID: self.clientID)
                    self.snapshot = try await api.snapshot()
                    self.connectionError = nil
                    self.reloadTopShelfIfChanged()
                } catch {
                    self.connectionError = error.localizedDescription
                }
            }
        }
    }

    // MARK: Deep links and Top Shelf

    /// Routes a `cargo://` URL: pairing links connect, Top Shelf links open or play a title.
    func handle(url: URL) async {
        if let link = CargoDeepLink(parsing: url) {
            pendingLink = link
            consumePendingLink()
        } else {
            await connect(pairingURL: url)
        }
    }

    private func consumePendingLink() {
        guard let link = pendingLink, isConnected else { return }
        pendingLink = nil
        switch link {
        case let .title(id):
            guard snapshot?.library.contains(where: { $0.id == id }) == true else { return }
            pendingTitleID = id
        case let .play(id, season, episode):
            guard snapshot?.library.contains(where: { $0.id == id }) == true else {
                playbackError = "This title is no longer in your Library."
                return
            }
            Task { await startPlayback(itemID: id, season: season, episode: episode) }
        }
    }

    /// Asks tvOS to reload the Top Shelf when the Library count or any progress changes.
    private func reloadTopShelfIfChanged() {
        guard let snapshot else { return }
        let progress = snapshot.playbackProgress
            .map { "\($0.id):\(Int($0.positionSeconds))" }.sorted().joined(separator: ",")
        let signature = "\(snapshot.library.count)|\(progress)"
        guard signature != lastTopShelfSignature else { return }
        let first = lastTopShelfSignature == nil
        lastTopShelfSignature = signature
        if !first { TVTopShelfContentProvider.topShelfContentDidChange() }
    }

    // MARK: Credentials

    private func saveCredentials(address: String, token: String) throws {
        let shared = CargoSharedCredentials(address: address, clientID: clientID, token: token)
        if sharedCredentials.save(shared) {
            credentials.deleteToken()
        } else {
            // No shared group (unsigned build): keep the private item so the app still reconnects.
            try credentials.saveToken(token)
        }
    }

    /// Copies a token from the old private item to the shared group. Keeps the old item as a fallback.
    private func migrateCredentialsToSharedGroup() {
        guard sharedCredentials.read() == nil, !residentAddress.isEmpty,
              let token = credentials.readToken(), !token.isEmpty else { return }
        sharedCredentials.save(CargoSharedCredentials(address: residentAddress, clientID: clientID, token: token))
    }

    private static func baseURL(from value: String) -> URL? {
        guard var components = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              components.host != nil else { return nil }
        components.path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard components.path.isEmpty else { return nil }
        components.query = nil
        components.fragment = nil
        return components.url
    }
}

private struct CargoTVOSCredentials {
    private let service = "app.cargo.CargoTVOS"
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
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item.merge(attributes) { _, new in new }
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw CredentialsError.saveFailed }
        } else if status != errSecSuccess {
            throw CredentialsError.saveFailed
        }
    }

    func deleteToken() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    private enum CredentialsError: LocalizedError {
        case saveFailed
        var errorDescription: String? { "Cargo could not save the resident token securely." }
    }
}
