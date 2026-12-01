import CargoRemoteKit
import Foundation
import Observation
import Security

struct CargoTVOSContinueWatchingItem: Identifiable {
    let libraryItem: CargoRemoteLibraryItem
    let progress: CargoRemotePlaybackProgress

    var id: String { progress.id }
    var season: Int? { progress.season }
    var episode: Int? { progress.episode }
}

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

    private var api: CargoRemoteAPIClient?
    private var presence: CargoRemotePresence?
    private var pollTask: Task<Void, Never>?
    private var playbackConnections: [String: PlaybackConnection] = [:]
    private let clientID: UUID
    private let credentials = CargoTVOSCredentials()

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
    }

    var isConnected: Bool { api != nil && snapshot != nil }

    var libraryItems: [CargoRemoteLibraryItem] {
        snapshot?.library.sorted {
            let left = $0.title.localizedStandardCompare($1.title)
            return left == .orderedSame ? ($0.year ?? 0) > ($1.year ?? 0) : left == .orderedAscending
        } ?? []
    }

    var continueWatching: [CargoTVOSContinueWatchingItem] {
        guard let snapshot else { return [] }
        let libraryByID = Dictionary(uniqueKeysWithValues: snapshot.library.map { ($0.id, $0) })
        return snapshot.playbackProgress
            .filter { $0.positionSeconds > 0 && $0.positionSeconds <= 86_400 }
            .compactMap { progress in
                guard let item = libraryByID[progress.libraryItemID] else { return nil }
                if let duration = progress.durationSeconds, duration > 0,
                   progress.positionSeconds >= duration - 30 { return nil }
                return CargoTVOSContinueWatchingItem(libraryItem: item, progress: progress)
            }
            .sorted { $0.progress.updatedAt > $1.progress.updatedAt }
    }

    func restoreConnection() async {
        guard api == nil, !residentAddress.isEmpty,
              let token = credentials.readToken(), !token.isEmpty else { return }
        await connect(address: residentAddress, token: token)
    }

    func connectFromPairingInput() async {
        let value = pairingInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if let link = CargoPairingLink(parsing: value) {
            await connect(address: link.serverURL, token: link.token)
        } else {
            await connect(address: value, token: credentials.readToken() ?? "")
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
                CargoRemotePresenceRegistration(id: clientID, name: "Cargo Apple TV", platform: "tvOS")
            )
            registeredPresence = true
            let remoteSnapshot = try await remote.snapshot()
            try credentials.saveToken(token)

            api = remote
            presence = remotePresence
            snapshot = remoteSnapshot
            residentAddress = baseURL.absoluteString
            residentName = remotePresence.residentName
            pairingInput = residentAddress
            UserDefaults.standard.set(residentAddress, forKey: "residentAddress")
            startPolling()
        } catch {
            if registeredPresence { _ = try? await remote.unregisterPresence(clientID: clientID) }
            connectionError = error.localizedDescription
        }
    }

    func forgetResident() async {
        pollTask?.cancel()
        pollTask = nil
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
        } catch {
            connectionError = error.localizedDescription
        }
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

    func startPlayback(itemID: String, season: Int? = nil, episode: Int? = nil) async {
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
            playbackStartPosition = playbackPosition(itemID: itemID, season: season, episode: episode)
            playbackSession = session
            playbackError = nil
        } catch {
            playbackError = error.localizedDescription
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
        try? await connection.api.revokePlaybackSession(id: session.id)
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
                } catch {
                    self.connectionError = error.localizedDescription
                }
            }
        }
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
