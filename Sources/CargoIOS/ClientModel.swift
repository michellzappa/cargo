import CargoRemoteKit
import Foundation
import Observation
import Security

@MainActor
@Observable
final class CargoClientModel {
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
    var requestedLibraryItem: CargoRemoteLibraryItem?
    var requestedDiscoverGenre: CargoIMDbLiteGenre?
    var connectionState: ConnectionState = .disconnected
    var residentAddress = ""
    var watchlistURL = ""
    var startTab: CargoNavigationDestination
    var lastError: String?
    var actionError: String?
    let undoQueue = CargoUndoQueue()

    private(set) var hasSavedToken = false
    private var api: CargoRemoteAPIClient?
    private struct PlaybackConnection {
        let api: CargoRemoteAPIClient
        let target: CargoPlaybackRequest
        var sequence: UInt64 = 0
    }

    @ObservationIgnored private var playbackConnections: [String: PlaybackConnection] = [:]
    private var presence: CargoRemotePresence?
    private var eventRevision: UInt64?
    private var pollTask: Task<Void, Never>?
    private var restoreAttempted = false
    private let credentials = CargoIOSCredentials()
    private let clientID: UUID
    private let defaultClientName = "Cargo iPhone"
    private let snapshotCacheURL: URL

    init() {
        residentAddress = UserDefaults.standard.string(forKey: "residentAddress") ?? ""
        watchlistURL = UserDefaults.standard.string(forKey: "watchlistURL") ?? ""
        let savedTab = UserDefaults.standard.string(forKey: "startTab")
        startTab = CargoNavigationDestination.fromStoredIdentifier(savedTab) ?? .defaultDestination
        clientID = UserDefaults.standard.string(forKey: "clientID").flatMap(UUID.init) ?? UUID()
        UserDefaults.standard.set(clientID.uuidString, forKey: "clientID")
        hasSavedToken = credentials.readToken() != nil
        let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        snapshotCacheURL = applicationSupport.appendingPathComponent("CargoIOS/snapshot.json")
        snapshot = Self.readSnapshot(from: snapshotCacheURL)
    }

    var isConnected: Bool {
        if case .connected = connectionState { return true }
        return false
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
            reference.matches(title: $0.title, year: $0.year, mediaType: $0.kind == .movie ? .movie : .tv)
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
        guard !restoreAttempted else { return }
        restoreAttempted = true
        guard !residentAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              hasSavedToken else { return }
        await connect(address: residentAddress, token: "", clearSnapshot: false)
    }

    func retrySavedConnection() async {
        guard connectionState != .connecting else { return }
        restoreAttempted = false
        await restoreConnection()
    }

    func connect(address: String, token: String, clientName: String = "", clearSnapshot: Bool = true) async {
        await disconnect(clearSnapshot: clearSnapshot)
        connectionState = .connecting
        lastError = nil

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

        let remote = CargoRemoteAPIClient(baseURL: baseURL, token: resolvedToken, clientID: clientID)
        do {
            let health = try await remote.health()
            guard health.apiVersion == "v1" else {
                fail("This resident uses an unsupported Cargo API version.")
                return
            }
            let name = clientName.trimmingCharacters(in: .whitespacesAndNewlines)
            let registration = CargoRemotePresenceRegistration(
                id: clientID,
                name: name.isEmpty ? defaultClientName : name,
                platform: "iOS"
            )
            let remotePresence = try await remote.registerPresence(registration)
            let remoteSnapshot = try await remote.snapshot()

            api = remote
            presence = remotePresence
            updateSnapshot(remoteSnapshot)
            eventRevision = nil
            residentAddress = baseURL.absoluteString
            UserDefaults.standard.set(residentAddress, forKey: "residentAddress")
            try credentials.saveToken(resolvedToken)
            hasSavedToken = true
            connectionState = .connected(remotePresence.residentName)
            startPolling()
        } catch {
            fail(error.localizedDescription)
        }
    }

    func connect(pairingURL: URL) async {
        guard let link = CargoPairingLink(parsing: pairingURL) else { return }
        await connect(address: link.serverURL, token: link.token)
    }

    func disconnect(clearSnapshot: Bool = true) async {
        pollTask?.cancel()
        pollTask = nil
        if let api, presence != nil {
            _ = try? await api.unregisterPresence(clientID: clientID)
        }
        api = nil
        presence = nil
        eventRevision = nil
        connectionState = .disconnected
        if clearSnapshot { snapshot = nil }
    }

    func refresh() async {
        guard let api else { return }
        do {
            async let remotePresence = api.presence()
            async let remoteSnapshot = api.snapshot()
            presence = try await remotePresence
            updateSnapshot(try await remoteSnapshot)
            connectionState = .connected(presence?.residentName ?? "Cargo")
            lastError = nil
        } catch {
            fail(error.localizedDescription)
        }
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

    func executeWithUndo(_ action: CargoUndoAction, command: CargoRemoteCommand) {
        guard let api, isConnected else {
            actionError = "Connect to Cargo and try again."
            return
        }
        undoQueue.enqueue(action) { [weak self] in
            guard let self else { return }
            guard self.api === api, self.isConnected else {
                self.actionError = "Action canceled because the Cargo connection changed."
                return
            }
            await self.execute(command)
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
        let session = try await api.createPlaybackSession(itemID: target.itemID, season: target.season, episode: target.episode)
        guard self.api === api, isConnected else {
            try? await api.revokePlaybackSession(id: session.id)
            throw WatchlistConnectionError.offline
        }
        playbackConnections[session.id] = PlaybackConnection(api: api, target: target)
        return session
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
        let normalizedIMDbID = imdbID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return snapshot?.subscriptions.first { subscription in
            guard case .series(let currentIMDbID, let currentTMDBID, _, _) = subscription.kind else { return false }
            let imdbMatches = normalizedIMDbID?.hasPrefix("tt") == true
                && currentIMDbID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedIMDbID
            let tmdbMatches = (tmdbID ?? 0) > 0 && currentTMDBID == tmdbID
            return imdbMatches || tmdbMatches
        }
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

    func searchIMDbLitePeople(query: String, page: Int = 1) async throws -> CargoIMDbLitePeoplePage {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        return try await api.searchIMDbLitePeople(query: query, page: page)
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

    func releaseSearch(query: String) async throws -> CargoRemoteSearchState {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        return try await api.search(query: query)
    }

    func submitWatchlistRelease(_ release: CargoRemoteSearchResult, imdbID: String, requestID: UUID) async throws {
        guard let api, isConnected else { throw WatchlistConnectionError.offline }
        let updated = try await api.execute(.sendWatchlistRelease(
            imdbID: imdbID, url: release.link, title: release.title, requestID: requestID
        ))
        updateSnapshot(updated)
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
        if active {
            if api != nil {
                startPolling()
                Task { await pollOnce() }
            } else if hasSavedResident {
                Task { await retrySavedConnection() }
            }
        } else {
            pollTask?.cancel()
            pollTask = nil
        }
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, let self else { return }
                await self.pollOnce()
            }
        }
    }

    private func pollOnce() async {
        guard let api else { return }
        do {
            let currentPresence: CargoRemotePresence
            do {
                currentPresence = try await api.heartbeatPresence(clientID: clientID)
            } catch CargoRemoteAPIClient.ClientError.api(let error) where error.code == "presence_peer_not_found" {
                let registration = CargoRemotePresenceRegistration(id: clientID, name: defaultClientName, platform: "iOS")
                currentPresence = try await api.registerPresence(registration)
                guard self.api === api, !Task.isCancelled else { return }
                eventRevision = nil
            }
            guard self.api === api, !Task.isCancelled else { return }
            let event = try await api.events(since: eventRevision)
            guard self.api === api, !Task.isCancelled else { return }
            eventRevision = event.revision
            if event.changed {
                if let eventSnapshot = event.snapshot {
                    updateSnapshot(eventSnapshot)
                } else {
                    let updated = try await api.snapshot()
                    guard self.api === api, !Task.isCancelled else { return }
                    updateSnapshot(updated)
                }
            }
            presence = currentPresence
            connectionState = .connected(currentPresence.residentName)
            lastError = nil
        } catch {
            guard self.api === api, !Task.isCancelled else { return }
            fail("Connection lost: \(error.localizedDescription)")
        }
    }

    private func fail(_ message: String) {
        connectionState = .failed(message)
        lastError = message
    }

    private func updateSnapshot(_ value: CargoRemoteSnapshot) {
        snapshot = value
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

private struct CargoIOSCredentials {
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
