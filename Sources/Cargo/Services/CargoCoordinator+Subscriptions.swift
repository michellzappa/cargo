import Foundation
import CargoRemoteKit

/// Validation and storage errors for subscriptions and the episode ledger.
enum SubscriptionError: LocalizedError, Equatable, Sendable {
    case invalidIMDbID
    case invalidTMDBID
    case emptyTitle
    case invalidFeedURL
    case duplicateSubscription
    case subscriptionNotFound
    case invalidEpisodeNumber
    case invalidQualityProfile
    case notASeries
    case seriesPaused
    case missingTMDBKey

    var errorDescription: String? {
        switch self {
        case .invalidIMDbID:
            "Enter an IMDb ID such as tt11280740."
        case .invalidTMDBID:
            "Enter a positive TMDB ID."
        case .emptyTitle:
            "The name of a followed series or feed cannot be empty."
        case .invalidFeedURL:
            "Enter an HTTP or HTTPS feed URL."
        case .duplicateSubscription:
            "You already follow this series or feed."
        case .subscriptionNotFound:
            "Cargo could not find that followed series or feed."
        case .invalidEpisodeNumber:
            "Season and episode numbers must be positive."
        case .invalidQualityProfile:
            "Quality profile requires a resolution, a non-negative size cap, and a positive seeder pool."
        case .notASeries:
            "Only a followed series has seasons."
        case .seriesPaused:
            "Resume this series first. Cargo skips a paused series."
        case .missingTMDBKey:
            "Add a TMDB key in Settings, Library, so Cargo can read the episode list."
        }
    }
}

// Subscriptions and episode ledger storage.
// Stored state lives in CargoCoordinator.swift; this file holds the behaviour
// for one concern so the core file stays readable.
extension CargoCoordinator {
    private func seriesMetadataCacheKey(tmdbID: Int) -> String {
        // Stored ledger key, not rendered. The wire keeps the name subscription.
        "subscription:tmdb:\(tmdbID)" // cargo-lint:allow retired-term
    }

    /// Adds a series from a remote UI. Resolve one missing identity on the
    /// resident, then store a new-only subscription. Repeated requests for an
    /// already followed IMDb or TMDB identity are safe no-ops.
    func subscribeSeriesFromRemote(
        imdbID: String?,
        tmdbID: Int?,
        title: String,
        year: Int?,
        backfill: SubscriptionBackfillPolicy = .newOnly
    ) async throws {
        let requestedIMDbID = imdbID.map(EpisodeLedgerEntry.normalizeIMDbID)
        let requestedTMDBID = tmdbID.flatMap { $0 > 0 ? $0 : nil }

        if isSeriesSubscribed(imdbID: requestedIMDbID, tmdbID: requestedTMDBID) { return }

        let metadata: TMDBMetadata?
        if let requestedIMDbID, let requestedTMDBID {
            let cleanedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let subscription = try addSeriesSubscription(
                imdbID: requestedIMDbID,
                tmdbID: requestedTMDBID,
                title: cleanedTitle,
                year: year,
                backfill: backfill
            )
            let detail = backfill == .newOnly ? "New episodes only" : backfill.displayName
            recordHistory(kind: .info, title: "Followed \(subscription.title)", detail: detail)
            return
        } else if let requestedTMDBID {
            guard let key = keychain.readTMDBKey(), !key.isEmpty else {
                throw TMDBClient.ClientError.missingKey
            }
            metadata = try await TMDBClient(apiKey: key).tv(tmdbID: requestedTMDBID)
        } else if let requestedIMDbID {
            metadata = try await fetchDiscoverMetadata(
                title: title,
                year: year,
                type: .tv,
                imdbID: requestedIMDbID
            )
        } else {
            throw SubscriptionError.invalidIMDbID
        }

        guard let metadata, metadata.mediaType == .tv else { throw TMDBClient.ClientError.notFound }
        if let requestedIMDbID,
           let resolvedIMDb = metadata.imdbID.map(EpisodeLedgerEntry.normalizeIMDbID),
           resolvedIMDb != requestedIMDbID {
            throw TMDBClient.ClientError.notFound
        }
        let resolvedIMDbID = EpisodeLedgerEntry.normalizeIMDbID(metadata.imdbID ?? requestedIMDbID ?? "")
        let resolvedTMDBID = metadata.tmdbID > 0 ? metadata.tmdbID : requestedTMDBID
        guard let resolvedTMDBID else { throw SubscriptionError.invalidTMDBID }
        guard resolvedIMDbID.hasPrefix("tt"), resolvedIMDbID.count > 2 else {
            throw SubscriptionError.invalidIMDbID
        }
        if isSeriesSubscribed(imdbID: resolvedIMDbID, tmdbID: resolvedTMDBID) { return }

        let resolvedTitle = metadata.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? title
            : metadata.title
        let resolvedYear = metadata.year ?? year
        let subscription = try addSeriesSubscription(
            imdbID: resolvedIMDbID,
            tmdbID: resolvedTMDBID,
            title: resolvedTitle,
            year: resolvedYear,
            backfill: backfill
        )
        state.metadata[seriesMetadataCacheKey(tmdbID: resolvedTMDBID)] = metadata
        persistQuietly()
        let detail = backfill == .newOnly ? "New episodes only" : backfill.displayName
        recordHistory(kind: .info, title: "Followed \(subscription.title)", detail: detail)
    }

    private func isSeriesSubscribed(imdbID: String?, tmdbID: Int?) -> Bool {
        state.subscriptions.contains { subscription in
            guard case .series(let existingIMDbID, let existingTMDBID, _, _) = subscription.kind else { return false }
            let imdbMatches = imdbID.map(EpisodeLedgerEntry.normalizeIMDbID) == EpisodeLedgerEntry.normalizeIMDbID(existingIMDbID)
            let tmdbMatches = tmdbID == existingTMDBID
            return imdbMatches || tmdbMatches
        }
    }

    /// Refreshes only TMDB schedule metadata for current series subscriptions.
    /// It does not inspect releases, touch the episode ledger, or queue transfers.
    func refreshSubscriptionSchedules(only subscriptionID: UUID? = nil, onlyIfMissing: Bool = false) async throws {
        let series = state.subscriptions.filter { subscriptionID == nil || $0.id == subscriptionID }.compactMap { subscription -> (imdbID: String, tmdbID: Int)? in
            guard case .series(let imdbID, let tmdbID, _, _) = subscription.kind else { return nil }
            return (imdbID, tmdbID)
        }
        guard !series.isEmpty else { return }
        guard let key = keychain.readTMDBKey(), !key.isEmpty else {
            throw TMDBClient.ClientError.missingKey
        }

        var firstError: Error?
        var refreshed = false
        let now = Date()
        subscriptionScheduleAttempts = subscriptionScheduleAttempts.filter { now.timeIntervalSince($0.value) < 900 }
        let client = TMDBClient(apiKey: key)
        var seen = Set<Int>()
        for identity in series where seen.insert(identity.tmdbID).inserted {
            let cacheKey = seriesMetadataCacheKey(tmdbID: identity.tmdbID)
            if onlyIfMissing {
                if subscriptionScheduleAttempts[identity.tmdbID] != nil { continue }
                if let cached = state.metadata[cacheKey], cached.posterURL != nil,
                   matchesSubscriptionMetadata(cached, tmdbID: identity.tmdbID, imdbID: identity.imdbID),
                   cached.nextEpisodeToAir?.seasonNumber == nil || cached.upcomingEpisodes != nil { continue }
            }
            subscriptionScheduleAttempts[identity.tmdbID] = Date()
            var metadata: TMDBMetadata
            do {
                metadata = try await client.tv(tmdbID: identity.tmdbID)
            } catch {
                if firstError == nil { firstError = error }
                continue
            }
            guard matchesSubscriptionMetadata(metadata, tmdbID: identity.tmdbID, imdbID: identity.imdbID) else { continue }
            metadata.upcomingEpisodes = await upcomingEpisodes(of: metadata, client: client)
            state.metadata[cacheKey] = metadata
            refreshed = true
            persistQuietly()
            scheduleChangeNotification()
        }
        if !refreshed { scheduleChangeNotification() }
        if let firstError { throw firstError }
    }

    /// The episodes of the season that holds the next episode, from that episode on. One TMDB season call. A failed
    /// call keeps only the next episode, so the calendar still shows it.
    private func upcomingEpisodes(of metadata: TMDBMetadata, client: TMDBClient) async -> [TMDBEpisodeSchedule]? {
        guard let next = metadata.nextEpisodeToAir, let season = next.seasonNumber else { return nil }
        guard let listing = try? await client.imdbLiteSeason(tmdbID: metadata.tmdbID, season: season) else { return [next] }
        let first = next.episodeNumber ?? 0
        let episodes = listing.episodes.filter { $0.episodeNumber >= first }.map {
            TMDBEpisodeSchedule(seasonNumber: $0.seasonNumber, episodeNumber: $0.episodeNumber, name: $0.title, airDate: $0.airDate)
        }
        return episodes.isEmpty ? [next] : episodes
    }

    private func matchesSubscriptionMetadata(_ metadata: TMDBMetadata, tmdbID: Int, imdbID: String) -> Bool {
        metadata.mediaType == .tv && metadata.tmdbID == tmdbID
            && (metadata.imdbID.map(EpisodeLedgerEntry.normalizeIMDbID).map {
                $0 == EpisodeLedgerEntry.normalizeIMDbID(imdbID)
            } ?? true)
    }

    func subscriptionMetadata(
        tmdbID: Int, imdbID: String, in state: CargoState, requiresPoster: Bool = false
    ) -> TMDBMetadata? {
        func matches(_ metadata: TMDBMetadata) -> Bool {
            matchesSubscriptionMetadata(metadata, tmdbID: tmdbID, imdbID: imdbID)
                && (!requiresPoster || metadata.posterURL != nil)
        }
        if let canonical = state.metadata[seriesMetadataCacheKey(tmdbID: tmdbID)], matches(canonical) {
            return canonical
        }
        return state.metadata.values.filter(matches).max { $0.fetchedAt < $1.fetchedAt }
    }

    private func subscriptionPoster(tmdbID: Int, imdbID: String, in state: CargoState) -> String? {
        if let poster = subscriptionMetadata(tmdbID: tmdbID, imdbID: imdbID, in: state, requiresPoster: true)?.posterURL {
            return poster.absoluteString
        }
        let id = EpisodeLedgerEntry.normalizeIMDbID(imdbID)
        return state.imdbLiteBookmarks.first {
            $0.title.mediaType == .tv && $0.title.tmdbID == tmdbID && $0.title.posterURL != nil
                && ($0.title.imdbID.map(EpisodeLedgerEntry.normalizeIMDbID).map { $0 == id } ?? true)
        }?.title.posterURL
    }

    /// A read-only schedule projection shared by the Mac and remote snapshot.
    /// It joins TMDB's next/last episode, the existing ledger, and the local
    /// library. A missing cache stays visible so the iPhone can explain how to
    /// refresh it while offline.
    func subscriptionSchedule(now: Date = Date()) -> [CargoRemoteKit.CargoRemoteSubscriptionSchedule] {
        return state.subscriptions.compactMap { subscription in
            guard case .series(let imdbID, let tmdbID, let title, let year) = subscription.kind else { return nil }
            let metadata = subscriptionMetadata(tmdbID: tmdbID, imdbID: imdbID, in: state)
            let poster = metadata?.posterURL?.absoluteString ?? subscriptionPoster(tmdbID: tmdbID, imdbID: imdbID, in: state)
            let episode = metadata?.nextEpisodeToAir ?? metadata?.lastEpisodeToAir
            return scheduleEntry(
                subscription: subscription, imdbID: imdbID, tmdbID: tmdbID, title: title, year: year,
                poster: poster, metadata: metadata, episode: episode, now: now
            )
        }
        .sorted { lhs, rhs in
            switch (lhs.airDate, rhs.airDate) {
            case let (left?, right?): left == right ? lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending : left < right
            case (_?, nil): true
            case (nil, _?): false
            case (nil, nil): lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
        }
    }

    /// Every announced episode of the followed series that airs today or later, one entry per episode, in air date
    /// order: the Following calendar. A series without a season list gives its next episode.
    func upcomingSubscriptionEpisodes(now: Date = Date()) -> [CargoRemoteKit.CargoRemoteSubscriptionSchedule] {
        state.subscriptions.flatMap { subscription -> [CargoRemoteKit.CargoRemoteSubscriptionSchedule] in
            guard case .series(let imdbID, let tmdbID, let title, let year) = subscription.kind,
                  let metadata = subscriptionMetadata(tmdbID: tmdbID, imdbID: imdbID, in: state) else { return [] }
            let poster = metadata.posterURL?.absoluteString ?? subscriptionPoster(tmdbID: tmdbID, imdbID: imdbID, in: state)
            let episodes = metadata.upcomingEpisodes ?? [metadata.nextEpisodeToAir].compactMap { $0 }
            return episodes.compactMap { episode in
                guard let airDate = episode.airDate, Self.isValidTMDBAirDate(airDate),
                      !Self.tmdbAirDateHasPassed(airDate, now: now) else { return nil }
                return scheduleEntry(
                    subscription: subscription, imdbID: imdbID, tmdbID: tmdbID, title: title, year: year,
                    poster: poster, metadata: metadata, episode: episode, now: now
                )
            }
        }
        .sorted { lhs, rhs in
            if lhs.airDate != rhs.airDate { return (lhs.airDate ?? "") < (rhs.airDate ?? "") }
            let order = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
            if order != .orderedSame { return order == .orderedAscending }
            return (lhs.season ?? 0, lhs.episode ?? 0) < (rhs.season ?? 0, rhs.episode ?? 0)
        }
    }

    /// One schedule entry: the episode, joined with the ledger and the Library.
    private func scheduleEntry(
        subscription: Subscription, imdbID: String, tmdbID: Int, title: String, year: Int?, poster: String?,
        metadata: TMDBMetadata?, episode: TMDBEpisodeSchedule?, now: Date
    ) -> CargoRemoteKit.CargoRemoteSubscriptionSchedule {
        let season = episode?.seasonNumber
        let number = episode?.episodeNumber
        let ledger = state.episodeLedger.first {
            EpisodeLedgerEntry.normalizeIMDbID($0.imdbID) == EpisodeLedgerEntry.normalizeIMDbID(imdbID)
                && $0.season == season
                && $0.episode == number
        }
        let inLibrary: Bool
        if let season, let number {
            let (_, libraryIDs) = showIdentities(for: EpisodeLedgerEntry.normalizeIMDbID(imdbID))
            inLibrary = state.libraryItems.contains {
                $0.kind == .show && libraryIDs.contains($0.id) && $0.episodes[season, default: []].contains(number)
            }
        } else {
            inLibrary = false
        }
        let hasAired = episode?.airDate.map { Self.tmdbAirDateHasPassed($0, now: now) } ?? false
        let showHasEnded = metadata?.nextEpisodeToAir == nil
            && (metadata?.showStatus?.localizedCaseInsensitiveContains("ended") == true
                || metadata?.showStatus?.localizedCaseInsensitiveContains("canceled") == true)
        let status: CargoRemoteKit.CargoRemoteScheduleStatus
        if inLibrary {
            status = .inLibrary
        } else if let ledger {
            switch ledger.state {
            case .sent, .onPutIO: status = .queued
            case .wanted, .searching, .noRelease: status = .waitingForRelease
            case .downloaded: status = .downloaded
            case .skipped: status = .skipped
            }
        } else if episode == nil {
            status = .unavailable
        } else if showHasEnded {
            status = .ended
        } else if episode?.airDate.map(Self.isValidTMDBAirDate) != true {
            status = .dateUnknown
        } else if hasAired {
            status = .waitingForRelease
        } else {
            status = .scheduled
        }

        return CargoRemoteKit.CargoRemoteSubscriptionSchedule(
            subscriptionID: subscription.id,
            imdbID: imdbID,
            tmdbID: tmdbID,
            title: title,
            year: year,
            posterURL: poster,
            showStatus: metadata?.showStatus,
            season: season,
            episode: number,
            episodeTitle: episode?.name,
            airDate: episode?.airDate,
            status: status,
            paused: subscription.paused,
            scheduleUpdatedAt: metadata?.fetchedAt
        )
    }

    var dashboardUpcomingEpisodes: [CargoRemoteKit.CargoRemoteSubscriptionSchedule]? {
        isRemoteClientMode ? remoteClientSession.snapshot?.upcomingEpisodes : upcomingSubscriptionEpisodes()
    }

    var dashboardSubscriptionSchedule: [CargoRemoteKit.CargoRemoteSubscriptionSchedule] {
        remoteClientSession.snapshot?.subscriptionSchedule ?? subscriptionSchedule()
    }

    func refreshSubscriptionSchedulesFromDashboard(onlyIfMissing: Bool = false) async throws {
        if try await executeRemoteIfNeeded(.refreshSubscriptionSchedule(onlyIfMissing: onlyIfMissing)) { return }
        try await refreshSubscriptionSchedules(onlyIfMissing: onlyIfMissing)
    }

    private static func tmdbAirDateHasPassed(_ value: String, now: Date) -> Bool {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .iso8601)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        guard isValidTMDBAirDate(value) else { return false }
        // TMDB air dates do not include airtime. Keep the episode scheduled for
        // the full air-date calendar day instead of treating midnight as air time.
        return value < formatter.string(from: now)
    }

    private static func isValidTMDBAirDate(_ value: String) -> Bool {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .iso8601)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: value) != nil
    }

    @discardableResult
    func addSeriesSubscription(
        imdbID: String,
        tmdbID: Int,
        title: String,
        year: Int? = nil,
        quality: QualityProfile? = nil,
        backfill: SubscriptionBackfillPolicy = .newOnly,
        now: Date = Date()
    ) throws -> Subscription {
        let normalizedIMDbID = EpisodeLedgerEntry.normalizeIMDbID(imdbID)
        guard normalizedIMDbID.hasPrefix("tt"), normalizedIMDbID.count > 2 else {
            throw SubscriptionError.invalidIMDbID
        }
        guard tmdbID > 0 else {
            throw SubscriptionError.invalidTMDBID
        }
        let cleanedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedTitle.isEmpty else {
            throw SubscriptionError.emptyTitle
        }
        if let quality {
            try Self.validateQualityProfile(quality)
        }
        if state.subscriptions.contains(where: {
            $0.imdbID.map(EpisodeLedgerEntry.normalizeIMDbID) == normalizedIMDbID || $0.tmdbID == tmdbID
        }) {
            throw SubscriptionError.duplicateSubscription
        }

        let subscription = Subscription(
            id: UUID(),
            kind: .series(imdbID: normalizedIMDbID, tmdbID: tmdbID, title: cleanedTitle, year: year),
            quality: quality,
            backfill: backfill,
            paused: false,
            createdAt: now
        )
        state.subscriptions.append(subscription)
        try persist()
        Task { @MainActor [weak self] in
            try? await self?.refreshSubscriptionSchedules(only: subscription.id)
        }
        return subscription
    }

    @discardableResult
    func addFeedSubscription(
        url: String,
        title: String,
        keywords: [String] = [],
        unwantedKeywords: [String] = [],
        quality: QualityProfile? = nil,
        backfill: SubscriptionBackfillPolicy = .newOnly,
        now: Date = Date()
    ) throws -> Subscription {
        let cleanedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = URL(string: cleanedURL),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              parsed.host?.isEmpty == false else {
            throw SubscriptionError.invalidFeedURL
        }
        let cleanedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedTitle.isEmpty else {
            throw SubscriptionError.emptyTitle
        }
        if let quality {
            try Self.validateQualityProfile(quality)
        }
        if state.subscriptions.contains(where: {
            $0.feedURL?.trimmingCharacters(in: .whitespacesAndNewlines) == cleanedURL
        }) {
            throw SubscriptionError.duplicateSubscription
        }

        let cleanKeywords = keywords
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let cleanUnwanted = unwantedKeywords
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let subscription = Subscription(
            id: UUID(),
            kind: .feed(url: cleanedURL, title: cleanedTitle, keywords: cleanKeywords, unwantedKeywords: cleanUnwanted),
            quality: quality,
            backfill: backfill,
            paused: false,
            createdAt: now
        )
        state.subscriptions.append(subscription)
        try persist()
        return subscription
    }

    func removeSubscription(id: UUID) throws {
        guard let index = state.subscriptions.firstIndex(where: { $0.id == id }) else {
            throw SubscriptionError.subscriptionNotFound
        }
        state.subscriptions.remove(at: index)
        try persist()
    }

    @discardableResult
    func setSubscriptionPaused(id: UUID, paused: Bool) throws -> Subscription {
        guard let index = state.subscriptions.firstIndex(where: { $0.id == id }) else {
            throw SubscriptionError.subscriptionNotFound
        }
        state.subscriptions[index].paused = paused
        try persist()
        return state.subscriptions[index]
    }

    /// Sets the quality profile of one followed series. A nil profile clears it, so the series uses the global profile.
    @discardableResult
    func setSubscriptionQuality(id: UUID, profile: QualityProfile?) throws -> Subscription {
        guard let index = state.subscriptions.firstIndex(where: { $0.id == id }) else {
            throw SubscriptionError.subscriptionNotFound
        }
        if let profile {
            try Self.validateQualityProfile(profile)
        }
        state.subscriptions[index].quality = profile
        try persist()
        return state.subscriptions[index]
    }

    func updateQualityProfile(_ profile: QualityProfile) throws {
        try Self.validateQualityProfile(profile)
        state.settings.qualityProfile = profile
        try persist()
    }

    private static func validateQualityProfile(_ profile: QualityProfile) throws {
        guard !profile.preferredResolution.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              profile.maxSizeBytes >= 0,
              profile.topSeedersPoolSize >= 1 else {
            throw SubscriptionError.invalidQualityProfile
        }
    }

    // MARK: - Episode ledger and deduplication

    /// Returns the ledger entry for an episode, if one exists.
    func episodeLedgerEntry(imdbID: String, season: Int, episode: Int) -> EpisodeLedgerEntry? {
        let key = EpisodeLedgerEntry.key(imdbID: imdbID, season: season, episode: episode)
        return state.episodeLedger.first { $0.id == key }
    }

    /// Returns true if Cargo already knows about this episode from any of the
    /// four sources: the episode ledger, the library index, active local jobs,
    /// or live Put.io transfers.
    ///
    /// Reuses `knownMediaIndex(includeTransfers:)` from the background cycle's
    /// duplicate-release check so library, job and transfer matching stay in
    /// one place.
    func isEpisodeKnown(imdbID: String, season: Int, episode: Int) -> Bool {
        let normalizedIMDbID = EpisodeLedgerEntry.normalizeIMDbID(imdbID)
        guard !normalizedIMDbID.isEmpty, season > 0, episode > 0 else { return false }

        // 1. Episode ledger.
        if episodeLedgerEntry(imdbID: normalizedIMDbID, season: season, episode: episode) != nil {
            return true
        }
        // 2-4. Library index, active local jobs, and live Put.io transfers.
        return isEpisodeHeld(imdbID: normalizedIMDbID, season: season, episode: episode, libraryOnly: false)
    }

    /// True when the Library has the episode, or, unless `libraryOnly`, an
    /// active local job or a live Put.io transfer holds it. The ledger does not count.
    func isEpisodeHeld(imdbID: String, season: Int, episode: Int, libraryOnly: Bool) -> Bool {
        let normalizedIMDbID = EpisodeLedgerEntry.normalizeIMDbID(imdbID)
        guard !normalizedIMDbID.isEmpty, season > 0, episode > 0 else { return false }

        let (candidates, matchedLibraryIDs) = showIdentities(for: normalizedIMDbID)

        // Direct library match when TMDB/IMDb metadata links a library item to this IMDb ID.
        if !matchedLibraryIDs.isEmpty,
           state.libraryItems.contains(where: {
               $0.kind == .show && matchedLibraryIDs.contains($0.id) && ($0.episodes[season]?.contains(episode) == true)
           }) {
            return true
        }

        guard !candidates.isEmpty else { return false }

        // Library index, and unless libraryOnly, active local jobs and live Put.io transfers, via the shared duplicate index.
        var index: KnownMediaIndex
        if libraryOnly {
            index = KnownMediaIndex()
            for item in state.libraryItems { index.insertLibraryItem(item) }
        } else {
            index = knownMediaIndex(includeTransfers: true)
        }
        for candidate in candidates {
            if index.holder(
                forEpisodeOfShow: candidate.title,
                year: candidate.year,
                season: season,
                episode: episode
            ) != nil {
                return true
            }
        }
        return false
    }

    /// Claims an episode in the shared ledger for a subscription source.
    ///
    /// Returns nil when any source (ledger, library, local job, or Put.io
    /// transfer) already knows about the episode, so two sources never start a
    /// duplicate fetch.
    @discardableResult
    func claimEpisode(
        imdbID: String,
        season: Int,
        episode: Int,
        subscriptionID: UUID?,
        state ledgerState: EpisodeLedgerState = .wanted,
        releaseTitle: String? = nil,
        putIOTransferID: Int? = nil,
        airedAt: Date? = nil,
        now: Date = Date()
    ) -> EpisodeLedgerEntry? {
        guard !isEpisodeKnown(imdbID: imdbID, season: season, episode: episode) else {
            return nil
        }
        let entry = EpisodeLedgerEntry(
            imdbID: imdbID,
            season: season,
            episode: episode,
            state: ledgerState,
            subscriptionID: subscriptionID,
            releaseTitle: releaseTitle,
            putIOTransferID: putIOTransferID,
            airedAt: airedAt,
            updatedAt: now,
            attempts: 0,
            nextAttemptAt: nil
        )
        self.state.episodeLedger.append(entry)
        persistQuietly()
        return entry
    }

    /// Creates or updates a ledger entry for an episode and persists state.
    @discardableResult
    func setEpisodeLedgerState(
        imdbID: String,
        season: Int,
        episode: Int,
        state ledgerState: EpisodeLedgerState,
        subscriptionID: UUID? = nil,
        releaseTitle: String? = nil,
        putIOTransferID: Int? = nil,
        airedAt: Date? = nil,
        attempts: Int? = nil,
        nextAttemptAt: Date? = nil,
        now: Date = Date()
    ) throws -> EpisodeLedgerEntry {
        let normalizedIMDbID = EpisodeLedgerEntry.normalizeIMDbID(imdbID)
        guard normalizedIMDbID.hasPrefix("tt"), normalizedIMDbID.count > 2 else {
            throw SubscriptionError.invalidIMDbID
        }
        guard season > 0, episode > 0 else {
            throw SubscriptionError.invalidEpisodeNumber
        }

        let key = EpisodeLedgerEntry.key(imdbID: normalizedIMDbID, season: season, episode: episode)
        if let index = self.state.episodeLedger.firstIndex(where: { $0.id == key }) {
            self.state.episodeLedger[index].state = ledgerState
            if let subscriptionID { self.state.episodeLedger[index].subscriptionID = subscriptionID }
            if let releaseTitle { self.state.episodeLedger[index].releaseTitle = releaseTitle }
            if let putIOTransferID { self.state.episodeLedger[index].putIOTransferID = putIOTransferID }
            if let airedAt { self.state.episodeLedger[index].airedAt = airedAt }
            if let attempts { self.state.episodeLedger[index].attempts = attempts }
            if let nextAttemptAt { self.state.episodeLedger[index].nextAttemptAt = nextAttemptAt }
            self.state.episodeLedger[index].updatedAt = now
            try persist()
            return self.state.episodeLedger[index]
        }

        let entry = EpisodeLedgerEntry(
            imdbID: normalizedIMDbID,
            season: season,
            episode: episode,
            state: ledgerState,
            subscriptionID: subscriptionID,
            releaseTitle: releaseTitle,
            putIOTransferID: putIOTransferID,
            airedAt: airedAt,
            updatedAt: now,
            attempts: attempts ?? 0,
            nextAttemptAt: nextAttemptAt
        )
        self.state.episodeLedger.append(entry)
        try persist()
        return entry
    }

    /// Resolves known `(title, year)` pairs and linked library IDs for an IMDb
    /// ID using only local state (subscriptions, cached TMDB metadata, library
    /// items, and watchlist).
    private func showIdentities(for normalizedIMDbID: String) -> (candidates: [(title: String, year: Int?)], libraryIDs: Set<String>) {
        var candidates: [(title: String, year: Int?)] = []
        var matchedTMDBIDs = Set<Int>()
        var matchedLibraryIDs = Set<String>()

        func appendCandidate(title: String, year: Int?) {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let normalized = CargoTitleMatch.normalize(trimmed)
            guard !normalized.isEmpty else { return }
            if !candidates.contains(where: { CargoTitleMatch.normalize($0.title) == normalized && $0.year == year }) {
                candidates.append((title: trimmed, year: year))
            }
        }

        for subscription in state.subscriptions {
            if case .series(let subIMDb, let tmdbID, let title, let year) = subscription.kind,
               EpisodeLedgerEntry.normalizeIMDbID(subIMDb) == normalizedIMDbID {
                matchedTMDBIDs.insert(tmdbID)
                appendCandidate(title: title, year: year)
            }
        }

        for (key, meta) in state.metadata {
            let keyMatches = EpisodeLedgerEntry.normalizeIMDbID(key) == normalizedIMDbID
            let imdbMatches = meta.imdbID.map(EpisodeLedgerEntry.normalizeIMDbID) == normalizedIMDbID
            let tmdbMatches = matchedTMDBIDs.contains(meta.tmdbID)
            guard keyMatches || imdbMatches || tmdbMatches else { continue }
            matchedTMDBIDs.insert(meta.tmdbID)
            appendCandidate(title: meta.title, year: meta.year)
            if key.hasPrefix("show:") {
                matchedLibraryIDs.insert(key)
            }
        }

        // Second pass catches library items whose metadata matched via a tmdbID learned above.
        if !matchedTMDBIDs.isEmpty {
            for (key, meta) in state.metadata where key.hasPrefix("show:") && matchedTMDBIDs.contains(meta.tmdbID) {
                matchedLibraryIDs.insert(key)
                appendCandidate(title: meta.title, year: meta.year)
            }
        }

        for item in state.libraryItems where item.kind == .show && matchedLibraryIDs.contains(item.id) {
            appendCandidate(title: item.title, year: item.year)
        }

        for item in state.imdbWatchlistItems where EpisodeLedgerEntry.normalizeIMDbID(item.id) == normalizedIMDbID {
            appendCandidate(title: item.title, year: item.year)
        }

        return (candidates, matchedLibraryIDs)
    }
}

// MARK: - UI entry points

// The dashboard calls these. In remote client mode they run on the resident;
// otherwise they change local state like the storage functions above.
extension CargoCoordinator {
    /// The series subscription for an IMDb ID in what the dashboard shows.
    func dashboardSeriesSubscription(imdbID: String?) -> Subscription? {
        guard let imdbID else { return nil }
        let normalized = EpisodeLedgerEntry.normalizeIMDbID(imdbID)
        return dashboardState.subscriptions.first {
            $0.imdbID.map(EpisodeLedgerEntry.normalizeIMDbID) == normalized
        }
    }

    /// The series subscription that follows a title. It matches through `CargoTitleRef`, the rule behind
    /// the Follow or Unfollow name in `CargoTitleMenu`, so the menu name and the tap agree.
    func dashboardSeriesSubscription(matching ref: CargoRemoteKit.CargoTitleRef) -> Subscription? {
        dashboardState.subscriptions.first {
            CargoRemoteKit.CargoTitleRef(mediaType: .tv, tmdbID: $0.tmdbID, imdbID: $0.imdbID)?.matches(ref.title) == true
        }
    }

    /// Poster for a series subscription, from the library or Discover metadata cache.
    func posterURL(for subscription: Subscription) -> URL? {
        guard let imdbID = subscription.imdbID, let tmdbID = subscription.tmdbID else { return nil }
        if let remotePoster = remoteClientSession.snapshot?.subscriptionSchedule
            .first(where: { $0.subscriptionID == subscription.id })?.posterURL {
            return URL(string: remotePoster)
        }
        return subscriptionPoster(tmdbID: tmdbID, imdbID: imdbID, in: dashboardState).flatMap(URL.init(string:))
    }

    func subscribeSeries(imdbID: String, tmdbID: Int, title: String, year: Int?) async throws {
        let command = CargoRemoteCommand.addSeriesSubscription(imdbID: imdbID, tmdbID: tmdbID, title: title, year: year, backfill: nil)
        if try await executeRemoteIfNeeded(command) { return }
        try addSeriesSubscription(imdbID: imdbID, tmdbID: tmdbID, title: title, year: year)
        recordHistory(kind: .info, title: "Followed \(title)", detail: "New episodes only")
    }

    /// Follows the series of a Discover hit with the default backfill, new episodes only (#27). A hit may carry
    /// only the TMDB ID, so the resident resolves the IMDb ID, as for a paired client.
    func followSeries(hit: CargoIMDbLiteSearchHit) async throws {
        let command = CargoRemoteCommand.addSeriesSubscription(
            imdbID: hit.imdbID, tmdbID: hit.tmdbID, title: hit.title, year: hit.year, backfill: nil
        )
        if try await executeRemoteIfNeeded(command) { return }
        try await subscribeSeriesFromRemote(imdbID: hit.imdbID, tmdbID: hit.tmdbID, title: hit.title, year: hit.year)
    }

    /// Looks the series up on TMDB, then subscribes. TMDB gives the IDs a subscription needs.
    func subscribeSeries(metadata: TMDBMetadata) async throws {
        guard let imdbID = metadata.imdbID, !imdbID.isEmpty else {
            throw SubscriptionError.invalidIMDbID
        }
        try await subscribeSeries(imdbID: imdbID, tmdbID: metadata.tmdbID, title: metadata.title, year: metadata.year)
    }

    func subscribeFeed(url: String, title: String, keywords: [String], unwantedKeywords: [String]) async throws {
        let command = CargoRemoteCommand.addFeedSubscription(
            url: url, title: title, keywords: keywords, unwantedKeywords: unwantedKeywords, backfill: nil
        )
        if try await executeRemoteIfNeeded(command) { return }
        try addFeedSubscription(url: url, title: title, keywords: keywords, unwantedKeywords: unwantedKeywords)
        recordHistory(kind: .info, title: "Followed feed \(title)", detail: "New items only")
    }

    func setSubscriptionPausedFromDashboard(id: UUID, paused: Bool) async throws {
        if try await executeRemoteIfNeeded(.setSubscriptionPaused(id: id, paused: paused)) { return }
        try setSubscriptionPaused(id: id, paused: paused)
    }

    func setSubscriptionQualityFromDashboard(id: UUID, profile: QualityProfile?) async throws {
        if try await executeRemoteIfNeeded(.setSubscriptionQuality(id: id, profile: profile.map(CargoRemoteQualityProfile.init))) { return }
        try setSubscriptionQuality(id: id, profile: profile)
    }

    func unsubscribe(id: UUID) async throws {
        if try await executeRemoteIfNeeded(.removeSubscription(id: id)) { return }
        let title = state.subscriptions.first(where: { $0.id == id })?.title
        try removeSubscription(id: id)
        if let title { recordHistory(kind: .info, title: "Unfollowed \(title)", detail: "") }
    }
}
