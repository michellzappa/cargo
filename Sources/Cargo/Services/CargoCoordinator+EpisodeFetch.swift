import Foundation
import CargoRemoteKit

// The automatic episode fetch of followed series (cargo#407).
// The background cycle and Check now run it. The rules (which episode, when,
// which release, when to stop) live in CargoEpisodeFetch in CargoRemoteKit;
// this file reads TMDB and Chill and writes the episode ledger.
extension CargoCoordinator {
    /// Finds the aired episodes of the followed series that Cargo does not
    /// have, adds them to the ledger as `wanted`, and sends each due episode
    /// through Chill to Put.io once. A paused series is skipped. `force` reads
    /// the TMDB episode list again even when it was read in the last 6 hours.
    /// Returns how many episodes it sent.
    @discardableResult
    func fetchFollowedEpisodes(only subscriptionID: UUID? = nil, force: Bool = false, now: Date = Date()) async -> Int {
        guard !isRemoteClientMode, !episodeFetchRunning else { return 0 }
        episodeFetchRunning = true
        defer { episodeFetchRunning = false }

        let series = state.subscriptions.filter {
            !$0.paused && $0.imdbID != nil && (subscriptionID == nil || $0.id == subscriptionID)
        }
        guard !series.isEmpty else { return 0 }
        for subscription in series {
            await queueAiredEpisodes(for: subscription, force: force, now: now)
        }
        return await sendDueEpisodes(subscriptionIDs: Set(series.map(\.id)), now: now)
    }

    /// Check now: reads the schedule and the episode list again, then sends what is due.
    func checkSubscriptionsNow(id: UUID?) async throws {
        if let id, !state.subscriptions.contains(where: { $0.id == id }) {
            throw SubscriptionError.subscriptionNotFound
        }
        try? await refreshSubscriptionSchedules(only: id)
        await fetchFollowedEpisodes(only: id, force: true)
        markDownloadedEpisodes()
    }

    func checkSubscriptionsFromDashboard(id: UUID?) async throws {
        if try await executeRemoteIfNeeded(.checkSubscriptions(id: id)) { return }
        try await checkSubscriptionsNow(id: id)
    }

    /// Get season: queues each aired episode of the season that Cargo does not know,
    /// due now, then runs the fetch for that series. A `wanted` or `noRelease`
    /// entry of the season becomes due now too. The fetch rules do not change:
    /// one release per episode, never a season pack. Returns how many episodes it sent.
    @discardableResult
    func getSeasonNow(subscriptionID: UUID, season: Int, now: Date = Date()) async throws -> Int {
        guard let subscription = state.subscriptions.first(where: { $0.id == subscriptionID }) else {
            throw SubscriptionError.subscriptionNotFound
        }
        guard case .series(let imdbID, let tmdbID, _, _) = subscription.kind else { throw SubscriptionError.notASeries }
        guard season > 0 else { throw SubscriptionError.invalidEpisodeNumber }
        guard !subscription.paused else { throw SubscriptionError.seriesPaused }
        guard let key = keychain.readTMDBKey(), !key.isEmpty else { throw SubscriptionError.missingTMDBKey }

        let listing = try await TMDBClient(apiKey: key).imdbLiteSeason(tmdbID: tmdbID, season: season)
        let episodes = listing.episodes.map {
            CargoEpisodeFetch.Episode(season: $0.seasonNumber, episode: $0.episodeNumber, airDate: $0.airDate)
        }
        let missing = CargoEpisodeFetch.missingEpisodes(ofSeason: season, in: episodes, now: now) { season, episode in
            isEpisodeKnown(imdbID: imdbID, season: season, episode: episode)
        }
        for episode in missing {
            if let entry = claimEpisode(
                imdbID: imdbID, season: episode.season, episode: episode.episode,
                subscriptionID: subscription.id, state: .wanted,
                airedAt: CargoEpisodeFetch.airedAt(airDate: episode.airDate), now: now
            ) {
                updateLedgerEntry(id: entry.id, now: now) { $0.nextAttemptAt = now }
            }
        }
        // Entries that wait for a retry, or that gave up, are due now: the user asked for the season.
        let normalizedIMDbID = EpisodeLedgerEntry.normalizeIMDbID(imdbID)
        for entry in state.episodeLedger where entry.season == season
            && EpisodeLedgerEntry.normalizeIMDbID(entry.imdbID) == normalizedIMDbID
            && (entry.state == .wanted || entry.state == .noRelease) {
            updateLedgerEntry(id: entry.id, now: now) {
                $0.state = .wanted
                $0.nextAttemptAt = now
            }
        }
        persistQuietly()
        let sent = await fetchFollowedEpisodes(only: subscriptionID, force: false, now: now)
        markDownloadedEpisodes()
        return sent
    }

    func getSeasonFromDashboard(subscriptionID: UUID, season: Int) async throws {
        if try await executeRemoteIfNeeded(.getSeason(subscriptionID: subscriptionID, season: season)) { return }
        try await getSeasonNow(subscriptionID: subscriptionID, season: season)
    }

    /// Adds a `wanted` ledger entry for each aired episode the series wants and
    /// Cargo does not know. The ledger keeps the entry across restarts, so an
    /// episode is claimed once. Returns the new entries.
    @discardableResult
    func queueWantedEpisodes(
        _ episodes: [CargoEpisodeFetch.Episode], for subscription: Subscription, now: Date = Date()
    ) -> [EpisodeLedgerEntry] {
        guard let imdbID = subscription.imdbID else { return [] }
        let backfill: CargoRemoteSubscriptionBackfillPolicy = subscription.backfill.twin()
        let wanted = CargoEpisodeFetch.wantedEpisodes(
            episodes, backfill: backfill, followedAt: subscription.createdAt, now: now
        ) { season, episode in
            isEpisodeKnown(imdbID: imdbID, season: season, episode: episode)
        }
        return wanted.compactMap { episode in
            claimEpisode(
                imdbID: imdbID,
                season: episode.season,
                episode: episode.episode,
                subscriptionID: subscription.id,
                state: .wanted,
                airedAt: CargoEpisodeFetch.airedAt(airDate: episode.airDate),
                now: now
            )
        }
    }

    /// Sets `downloaded` on each sent episode that the Library now has, with one History line.
    func markDownloadedEpisodes(now: Date = Date()) {
        guard !isRemoteClientMode else { return }
        var changed = false
        for index in state.episodeLedger.indices {
            let entry = state.episodeLedger[index]
            guard entry.state == .sent || entry.state == .onPutIO,
                  isEpisodeHeld(imdbID: entry.imdbID, season: entry.season, episode: entry.episode, libraryOnly: true)
            else { continue }
            state.episodeLedger[index].state = .downloaded
            state.episodeLedger[index].updatedAt = now
            changed = true
            recordHistory(
                kind: .success,
                title: "Downloaded \(seriesTitle(for: entry)) \(entry.episodeCode)",
                detail: entry.releaseTitle ?? "",
                persisting: false
            )
        }
        if changed {
            persistQuietly()
            scheduleChangeNotification()
        }
    }

    // MARK: - Steps

    private func queueAiredEpisodes(for subscription: Subscription, force: Bool, now: Date) async {
        guard case .series(let imdbID, let tmdbID, _, _) = subscription.kind else { return }
        if !force, let last = episodeListReadAt[subscription.id],
           now.timeIntervalSince(last) < CargoEpisodeFetch.episodeListInterval {
            return
        }
        guard let key = keychain.readTMDBKey(), !key.isEmpty else {
            noteSubscriptionCheck(subscription.id, error: "Add a TMDB key in Settings, Library, so Cargo can read the episode list.", now: now)
            return
        }
        let metadata = subscriptionMetadata(tmdbID: tmdbID, imdbID: imdbID, in: state)
        let backfill: CargoRemoteSubscriptionBackfillPolicy = subscription.backfill.twin()
        let seasons = CargoEpisodeFetch.seasonsToRead(
            lastSeason: metadata?.lastEpisodeToAir?.seasonNumber,
            nextSeason: metadata?.nextEpisodeToAir?.seasonNumber,
            backfill: backfill
        )
        guard !seasons.isEmpty else { return }
        episodeListReadAt[subscription.id] = now

        let client = TMDBClient(apiKey: key)
        var episodes: [CargoEpisodeFetch.Episode] = []
        for season in seasons {
            do {
                let listing = try await client.imdbLiteSeason(tmdbID: tmdbID, season: season)
                episodes += listing.episodes.map {
                    CargoEpisodeFetch.Episode(season: $0.seasonNumber, episode: $0.episodeNumber, airDate: $0.airDate)
                }
            } catch {
                noteSubscriptionCheck(subscription.id, error: "TMDB: \(error.localizedDescription)", now: now)
                return
            }
        }
        queueWantedEpisodes(episodes, for: subscription, now: now)
    }

    private func sendDueEpisodes(subscriptionIDs: Set<UUID>, now: Date) async -> Int {
        let due = state.episodeLedger.filter { entry in
            guard entry.state == .wanted, let id = entry.subscriptionID, subscriptionIDs.contains(id) else { return false }
            return CargoEpisodeFetch.isDue(nextAttemptAt: entry.nextAttemptAt, airedAt: entry.airedAt, now: now)
        }
        .sorted { ($0.airedAt ?? .distantPast) < ($1.airedAt ?? .distantPast) }
        guard !due.isEmpty else { return 0 }

        if needsChillVerification { await verifyChillConnection() }
        let blocker: String? = if !isChillConnected {
            "Connect Chill in Settings, Accounts and sources, so Cargo can find episodes."
        } else if !isConnected {
            "Connect Put.io in Settings, so Cargo can send episodes."
        } else {
            nil
        }
        if let blocker {
            for id in Set(due.compactMap(\.subscriptionID)) { noteSubscriptionCheck(id, error: blocker, now: now) }
            return 0
        }

        var requests = 0
        var lastRequest: Date?
        var sent = 0
        var errors: [UUID: String] = [:]
        var checked = Set<UUID>()
        for entry in due {
            // A search and a send take two requests.
            guard requests + 2 <= CargoEpisodeFetch.chillRequestsPerRun else { break }
            guard let subscriptionID = entry.subscriptionID,
                  let subscription = state.subscriptions.first(where: { $0.id == subscriptionID }),
                  !subscription.paused else { continue }

            // A Get by hand, a job or another release may hold the episode by now.
            if isEpisodeHeld(imdbID: entry.imdbID, season: entry.season, episode: entry.episode, libraryOnly: false) {
                let inLibrary = isEpisodeHeld(imdbID: entry.imdbID, season: entry.season, episode: entry.episode, libraryOnly: true)
                updateLedgerEntry(id: entry.id, now: now) { $0.state = inLibrary ? .downloaded : .sent }
                continue
            }

            await waitForChillSpacing(after: lastRequest)
            lastRequest = Date()
            requests += 1
            let results: [ChillSearchResult]
            do {
                let query = CargoReleaseRanking.query(title: subscription.title, season: entry.season, episode: entry.episode)
                results = try await chillClient.search(query: query)
            } catch {
                errors[subscriptionID] = "Chill: \(error.localizedDescription)"
                continue
            }
            checked.insert(subscriptionID)

            let profile = CargoRemoteQualityProfile(subscription.effectiveQuality(default: state.settings.qualityProfile))
            // The index is the ID, so the pick maps back to the release with its full link.
            let candidates = results.enumerated().map { offset, result in
                CargoRemoteSearchResult(
                    id: String(offset), title: result.title, indexer: result.indexer, link: result.link,
                    imdbID: result.imdbID, peers: result.peers, seeders: result.seeders, size: result.size,
                    source: result.source, uploadedAt: result.uploadedAt,
                    releaseInfo: result.releaseInfo.map(CargoRemoteReleaseInfo.init)
                )
            }
            guard let picked = CargoEpisodeFetch.pick(
                candidates, season: entry.season, episode: entry.episode, imdbID: subscription.imdbID,
                profile: profile, hardwareProfile: state.settings.hardwareQualityProfile
            ), let index = Int(picked.id), results.indices.contains(index) else {
                noteNoRelease(entry, title: subscription.title, now: now)
                continue
            }
            let release = results[index]

            await waitForChillSpacing(after: lastRequest)
            lastRequest = Date()
            requests += 1
            do {
                let response = try await chillClient.addTransfer(url: release.link)
                let transferID = response.transfer.flatMap { Int(exactly: $0.id) }
                updateLedgerEntry(id: entry.id, now: now) {
                    $0.state = .sent
                    $0.releaseTitle = release.releaseTitle
                    $0.putIOTransferID = transferID
                    $0.attempts += 1
                    $0.nextAttemptAt = nil
                }
                recordHistory(
                    kind: .info,
                    title: "Sent \(subscription.title) \(entry.episodeCode)",
                    detail: release.releaseTitle,
                    persisting: false
                )
                sent += 1
            } catch {
                errors[subscriptionID] = "Chill: \(error.localizedDescription)"
            }
        }

        for id in checked.union(errors.keys) {
            noteSubscriptionCheck(id, error: errors[id], now: now, persisting: false)
        }
        persistQuietly()
        scheduleChangeNotification()
        if sent > 0 { await refreshFromPutIO(force: false) }
        return sent
    }

    /// One more search found no release: wait 6 h, 12 h, 24 h, then a day. Seven
    /// days after the episode aired, Cargo stops and writes one History warning.
    private func noteNoRelease(_ entry: EpisodeLedgerEntry, title: String, now: Date) {
        if CargoEpisodeFetch.shouldGiveUp(airedAt: entry.airedAt, now: now) {
            updateLedgerEntry(id: entry.id, now: now) {
                $0.attempts += 1
                $0.state = .noRelease
                $0.nextAttemptAt = nil
            }
            recordHistory(
                kind: .warning,
                title: "No release for \(title) \(entry.episodeCode)",
                detail: "Cargo looked for 7 days and stopped. Use Get to find one by hand.",
                persisting: false
            )
        } else {
            updateLedgerEntry(id: entry.id, now: now) {
                $0.attempts += 1
                $0.nextAttemptAt = now.addingTimeInterval(CargoEpisodeFetch.retryWait(attempts: $0.attempts))
            }
        }
    }

    private func updateLedgerEntry(id: String, now: Date, _ change: (inout EpisodeLedgerEntry) -> Void) {
        guard let index = state.episodeLedger.firstIndex(where: { $0.id == id }) else { return }
        change(&state.episodeLedger[index])
        state.episodeLedger[index].updatedAt = now
    }

    /// Records the last check of a followed series. A nil error clears the last one.
    private func noteSubscriptionCheck(_ id: UUID, error: String?, now: Date, persisting: Bool = true) {
        guard let index = state.subscriptions.firstIndex(where: { $0.id == id }) else { return }
        state.subscriptions[index].lastCheckedAt = now
        state.subscriptions[index].lastError = error
        if persisting {
            persistQuietly()
            scheduleChangeNotification()
        }
    }

    private func waitForChillSpacing(after last: Date?) async {
        guard let last else { return }
        let wait = CargoEpisodeFetch.chillRequestSpacing - Date().timeIntervalSince(last)
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
    }

    private func seriesTitle(for entry: EpisodeLedgerEntry) -> String {
        if let id = entry.subscriptionID, let subscription = state.subscriptions.first(where: { $0.id == id }) {
            return subscription.title
        }
        return state.subscriptions.first {
            $0.imdbID.map(EpisodeLedgerEntry.normalizeIMDbID) == entry.imdbID
        }?.title ?? entry.imdbID
    }
}
