import CargoRemoteKit
import Foundation

// Chill Institute: token, search, handoff to Put.io.
// Stored state lives in CargoCoordinator.swift; this file holds the behaviour
// for one concern so the core file stays readable.
extension CargoCoordinator {
    func saveChillToken(_ token: String) throws {
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else {
            throw ChillAPIClient.ClientError.missingToken
        }

        try keychain.saveChillToken(trimmedToken)
        chillClient = ChillAPIClient(token: trimmedToken)
        chillStatus = "Token saved · testing…"
    }

    /// True when a token is saved but no check has passed yet, or the last
    /// check failed. A failed check (network down at launch, a Chill outage)
    /// must not leave a saved token unused until the next launch, so the next
    /// search or chart load tries again.
    var needsChillVerification: Bool {
        !isChillConnected && !(chillClient is UnconfiguredChillClient)
    }

    func verifyChillConnection() async {
        do {
            let profile = try await chillClient.fetchProfile()
            let displayName = profile.username.isEmpty ? profile.userID : profile.username
            chillStatus = "Connected as \(displayName)"
        } catch {
            if chillClient is UnconfiguredChillClient {
                chillStatus = "Not connected yet"
            } else {
                chillStatus = "Chill error · \(error.localizedDescription)"
            }
        }
    }

    func removeChillToken() throws {
        try keychain.deleteChillToken()
        chillClient = UnconfiguredChillClient()
        chillSearchQuery = ""
        chillSearchResults = []
        chillSearchStatus = "Search Chill for a release"
        chillStatus = "Not connected yet"
    }

    func searchChill(query: String) async {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        chillSearchQuery = trimmedQuery
        guard !trimmedQuery.isEmpty else {
            chillSearchResults = []
            chillSearchStatus = "Enter a title, show, or release"
            return
        }
        chillSearchStatus = "Searching Chill…"
        do {
            if isRemoteClientMode {
                let remote = try await remoteClientSession.search(query: trimmedQuery)
                chillSearchResults = remote.results.map(ChillSearchResult.init)
                chillSearchStatus = remote.status
            } else {
                chillSearchResults = try await chillReleases(matching: trimmedQuery)
                chillSearchStatus = "\(chillSearchResults.count) result\(chillSearchResults.count == 1 ? "" : "s")"
            }
        } catch {
            chillSearchResults = []
            chillSearchStatus = error.localizedDescription
        }
    }

    /// The stateless core of a Chill search, shared by this Mac's Discover
    /// page and by remote clients searching through the resident.
    func chillReleases(matching query: String) async throws -> [ChillSearchResult] {
        if needsChillVerification {
            await verifyChillConnection()
        }
        guard isChillConnected else {
            throw ChillAPIClient.ClientError.requestFailed("Connect Chill in Settings → Accounts and sources")
        }
        return try await chillClient.search(query: query)
            .sorted {
                if $0.seeders != $1.seeders { return $0.seeders > $1.seeders }
                return $0.title.localizedStandardCompare($1.title) == .orderedAscending
            }
    }

    func requestChillSearch(query: String, better: CargoBetterRelease? = nil) {
        chillSearchBetter = better
        chillSearchQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        chillSearchResults = []
        chillSearchStatus = chillSearchQuery.isEmpty ? "Enter a title, show, or release" : "Ready to search"
        NotificationCenter.default.post(name: Self.didRequestChillSearch, object: self)
    }

    @discardableResult
    func sendChillResult(_ result: ChillSearchResult) async throws -> Int? {
        if try await executeRemoteIfNeeded(.sendChillRelease(url: result.link, title: result.releaseTitle)) { return nil }
        return try await sendChillRelease(url: result.link, title: result.releaseTitle)
    }

    /// The sources of this Mac. One registry serves every command.
    var sources: CargoSources { CargoSources(coordinator: self) }

    /// Sends a release to Put.io. Returns the transfer ID that Chill reports, when it reports one.
    @discardableResult
    func sendChillRelease(url: String, title: String?) async throws -> Int? {
        let response = try await sendChillTransfer(url: url, title: title)
        return response.transfer.flatMap { Int(exactly: $0.id) }.flatMap { $0 > 0 ? $0 : nil }
    }

    func sendChillEpisode(imdbID: String, season: Int, episode: Int) async throws {
        try await sources.start(.chillEpisode(imdbID: imdbID, season: season, episode: episode), title: nil)
    }

    /// The `putio` downloader runs this for a `chillEpisode` reference.
    func sendChillEpisodeTransfer(imdbID: String, season: Int, episode: Int) async throws {
        guard let download = try await chillClient.episodeDownload(
            imdbID: imdbID,
            season: season,
            episode: episode
        ) else {
            throw ChillAPIClient.ClientError.requestFailed("Chill did not find a download for this episode.")
        }
        try await sendChillTransfer(url: download.link, title: download.title)
    }

    @discardableResult
    func sendChillTransfer(url: String, title: String?, refresh: Bool = true) async throws -> ChillTransferResponse {
        guard isConnected else {
            throw UnconfiguredPutIOClient.ClientError.notConfigured
        }
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty, URL(string: trimmedURL) != nil else {
            throw SettingsError.invalidTransferURL
        }
        let response = try await chillClient.addTransfer(url: trimmedURL)
        let name = title ?? response.transfer?.name ?? trimmedURL
        recordHistory(kind: .info, title: "Added via Chill", detail: name)
        if refresh { await refreshFromPutIO(force: false) }
        return response
    }
}
