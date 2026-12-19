import CargoRemoteKit
import Foundation

extension CargoRemoteController {
    /// Fetches the page, pulls out the titles, matches them to TMDB and returns a
    /// review. It changes nothing in Cargo's state. A page the iPhone captured in
    /// Safari (`pageHTML`) replaces the fetch. With a `progressID`, each milestone
    /// goes to the progress store, and a cancel there stops the read.
    func listImportExtract(_ request: CargoListImportExtractRequest, clientID: UUID?) async throws -> CargoListImportReview {
        let rawURL = request.url
        let provider = try imdbLiteProvider()
        let store = coordinator.listImportProgressStore
        let progressKey = request.progressID.map { CargoListImportProgressStore.key(id: $0, clientID: clientID) }
        if let progressKey { store.begin(progressKey) }
        defer { if let progressKey { store.end(progressKey) } }
        let report: @Sendable (CargoListImportProgress) async throws -> Void = { progress in
            guard let progressKey else { return }
            try await store.update(progressKey, progress)
        }

        let captured = request.pageHTML.map(CargoListImportExtractRequest.trimmedPage).flatMap { $0.isEmpty ? nil : $0 }
        let page: (url: URL, html: String)
        let output: CargoListExtraction.Output
        let pageTitle: String?
        do {
            let url = try CargoListFetcher.validated(rawURL)
            if let captured {
                page = (url, captured)
            } else {
                try await report(CargoListImportProgress(stage: .loading))
                page = try await CargoListFetcher.fetch(url)
            }
            pageTitle = CargoListPage.pageTitle(page.html)
            output = try await CargoListExtraction.run(html: page.html, pageTitle: pageTitle, progress: report)
        } catch let error as CargoListImportError {
            throw CargoRemoteAPIError.commandFailed(error.localizedDescription)
        } catch is CancellationError {
            throw CargoRemoteAPIError.commandFailed("The read was stopped.")
        }

        var matched: [Int: (hit: CargoIMDbLiteSearchHit, confidence: Double)] = [:]
        let titles = output.titles
        for batchStart in stride(from: 0, to: titles.count, by: 6) {
            try Task.checkCancellation()
            do {
                try await report(CargoListImportProgress(stage: .matching, completed: batchStart, total: titles.count))
            } catch {
                throw CargoRemoteAPIError.commandFailed("The read was stopped.")
            }
            let batch = Array(titles.enumerated())[batchStart..<min(batchStart + 6, titles.count)]
            await withTaskGroup(of: (Int, (hit: CargoIMDbLiteSearchHit, confidence: Double)?).self) { group in
                for (index, item) in batch {
                    group.addTask { (index, try? await provider.listMatch(title: item.title, year: item.year, kind: item.kind)) }
                }
                for await (index, result) in group { if let result { matched[index] = result } }
            }
        }

        // Two lines can name one title. Keep the sure match.
        var chosen: [String: Int] = [:]
        for index in matched.keys.sorted() {
            guard let hit = matched[index]?.hit else { continue }
            if let other = chosen[hit.id], (matched[other]?.confidence ?? 0) >= (matched[index]?.confidence ?? 0) {
                matched[index] = nil
            } else {
                if let other = chosen[hit.id] { matched[other] = nil }
                chosen[hit.id] = index
            }
        }

        let indexes = matched.keys.sorted()
        let statuses = imdbLiteLibraryStatus(indexes.compactMap { matched[$0]?.hit }, clientID: clientID)
        let state = coordinator.state
        var matches: [CargoListImportMatch] = []
        for (position, index) in indexes.enumerated() {
            guard let confidence = matched[index]?.confidence else { continue }
            let hit = statuses[position]
            let extracted = titles[index]
            matches.append(CargoListImportMatch(
                extractedTitle: extracted.title, extractedYear: extracted.year, blurb: extracted.blurb, hit: hit,
                confidence: confidence, inLibrary: hit.libraryItemID != nil,
                onWatchlist: hit.isWatchlisted || state.imdbLiteBookmarks.contains { $0.id == hit.id },
                isWatched: state.personalCatalog.isWatched(hit.personalTitle)
            ))
        }
        let unmatched = titles.indices.filter { matched[$0] == nil }.map {
            CargoListImportUnmatched(title: titles[$0].title, year: titles[$0].year, blurb: titles[$0].blurb)
        }
        let notice = CargoListPage.captureNotice(
            fromDevice: captured != nil, asksToSignIn: output.asksToSignIn, titleCount: titles.count,
            matchCount: matches.count, unmatchedCount: unmatched.count
        )
        let review = CargoListImportReview(
            sourceURL: page.url.absoluteString, sourceName: CargoListPage.siteName(page.html, url: page.url),
            pageTitle: pageTitle, method: output.method, matches: matches, unmatched: unmatched, truncated: output.truncated,
            notice: notice, incomplete: output.incomplete ? true : nil
        )
        coordinator.listImportReviews.store(review, requestedURL: rawURL.trimmingCharacters(in: .whitespacesAndNewlines))
        return review
    }

    /// The last milestone of a read in progress, or nil when no read has this ID.
    func listImportProgress(id: String, clientID: UUID?) -> CargoListImportProgress? {
        coordinator.listImportProgressStore.progress(CargoListImportProgressStore.key(id: id, clientID: clientID))
    }

    /// Asks a read in progress to stop at its next milestone.
    func listImportCancel(id: String, clientID: UUID?) {
        coordinator.listImportProgressStore.cancel(CargoListImportProgressStore.key(id: id, clientID: clientID))
    }

    /// Adds the chosen titles from a stored review to Cargo's own watchlist, with provenance.
    func listImportConfirm(_ request: CargoListImportConfirmRequest, clientID: UUID?) throws -> CargoListImportResult {
        guard let review = coordinator.listImportReviews.review(for: request.sourceURL) else {
            throw CargoRemoteAPIError.badRequest("This review expired. Import the link again.")
        }
        var seen = Set<String>()
        let keys = request.keys.filter { seen.insert($0).inserted }
        let byKey = Dictionary(review.matches.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard !keys.isEmpty, keys.count <= CargoListPage.maxTitles, keys.allSatisfy({ byKey[$0] != nil }) else {
            throw CargoRemoteAPIError.badRequest("Choose titles from the review.")
        }

        let now = Date()
        var nextState = coordinator.state
        var added = 0, alreadySaved = 0, skippedWatched = 0
        for key in keys {
            guard let match = byKey[key], let title = Self.bookmarkTitle(match.hit) else { continue }
            // Watched wins over the watchlist.
            if nextState.personalCatalog.isWatched(title.personalTitle) {
                skippedWatched += 1
                continue
            }
            let provenance = CargoListProvenance(
                id: CargoListProvenance.stableID(sourceURL: review.sourceURL, titleKey: key),
                sourceURL: review.sourceURL, sourceName: review.sourceName, importedAt: now,
                blurb: match.blurb.map { String($0.prefix(600)) }
            )
            if let index = nextState.imdbLiteBookmarks.firstIndex(where: { $0.id == key }) {
                alreadySaved += 1
                if nextState.imdbLiteBookmarks[index].provenance == nil {
                    nextState.imdbLiteBookmarks[index] = nextState.imdbLiteBookmarks[index].withProvenance(provenance)
                }
            } else {
                nextState.imdbLiteBookmarks.insert(CargoIMDbLiteBookmark(title: title, savedAt: now, provenance: provenance), at: 0)
                // The same rules as a save from a title page.
                nextState.personalCatalog.noteSaved(title.personalTitle, now: now)
                added += 1
            }
        }
        if let sourceIndex = nextState.followedListSources.firstIndex(where: { $0.url == review.sourceURL }) {
            nextState.followedListSources[sourceIndex] = nextState.followedListSources[sourceIndex].markingReviewed(keys: keys)
        }
        if nextState.imdbLiteBookmarks != coordinator.state.imdbLiteBookmarks
            || nextState.followedListSources != coordinator.state.followedListSources {
            nextState.lastUpdated = now
            do {
                try coordinator.store.replace(with: nextState)
            } catch {
                throw CargoRemoteAPIError.commandFailed("Cargo could not save the watchlist. Try again.")
            }
            coordinator.state = nextState
        }
        return CargoListImportResult(added: added, alreadySaved: alreadySaved, skippedWatched: skippedWatched)
    }

    // MARK: - Followed list sources (cargo#114)

    func followedListSources() -> [CargoFollowedListSource] {
        coordinator.state.followedListSources
    }

    func followListSource(_ request: CargoFollowedListFollowRequest) throws -> CargoFollowedListSource {
        let trimmed = request.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = URL(string: trimmed),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              parsed.host?.isEmpty == false else {
            throw CargoRemoteAPIError.badRequest("Provide a valid http or https list URL.")
        }
        let normalized = parsed.absoluteString
        let fallbackName = parsed.host ?? normalized
        let cleanName = request.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = Date()
        var nextState = coordinator.state
        let result: CargoFollowedListSource
        if let index = nextState.followedListSources.firstIndex(where: { $0.url == normalized }) {
            var existing = nextState.followedListSources[index]
            if let cleanName, !cleanName.isEmpty { existing.name = cleanName }
            if let interval = request.interval { existing.interval = interval }
            existing.paused = false
            nextState.followedListSources[index] = existing
            result = existing
        } else {
            let created = CargoFollowedListSource(
                url: normalized,
                name: (cleanName?.isEmpty == false ? cleanName! : fallbackName),
                interval: request.interval ?? .weekly,
                createdAt: now
            )
            nextState.followedListSources.insert(created, at: 0)
            result = created
        }
        nextState.lastUpdated = now
        do {
            try coordinator.store.replace(with: nextState)
        } catch {
            throw CargoRemoteAPIError.commandFailed("Cargo could not save the followed list source.")
        }
        coordinator.state = nextState
        return result
    }

    func unfollowListSource(_ request: CargoFollowedListUnfollowRequest) throws -> CargoFollowedListUnfollowResponse {
        var nextState = coordinator.state
        let before = nextState.followedListSources.count
        nextState.followedListSources.removeAll { $0.id == request.id }
        let removed = nextState.followedListSources.count != before
        if removed {
            nextState.lastUpdated = Date()
            do {
                try coordinator.store.replace(with: nextState)
            } catch {
                throw CargoRemoteAPIError.commandFailed("Cargo could not remove the followed list source.")
            }
            coordinator.state = nextState
        }
        return CargoFollowedListUnfollowResponse(removed: removed)
    }

    func setListSourcePaused(_ request: CargoFollowedListPauseRequest) throws -> CargoFollowedListSource {
        var nextState = coordinator.state
        guard let index = nextState.followedListSources.firstIndex(where: { $0.id == request.id }) else {
            throw CargoRemoteAPIError.notFound
        }
        nextState.followedListSources[index].paused = request.paused
        let updated = nextState.followedListSources[index]
        nextState.lastUpdated = Date()
        do {
            try coordinator.store.replace(with: nextState)
        } catch {
            throw CargoRemoteAPIError.commandFailed("Cargo could not update the followed list source.")
        }
        coordinator.state = nextState
        return updated
    }

    func checkFollowedListSources(_ request: CargoFollowedListCheckRequest) async throws -> [CargoFollowedListSource] {
        let now = Date()
        let targets: [CargoFollowedListSource]
        if let id = request.id {
            guard let source = coordinator.state.followedListSources.first(where: { $0.id == id }) else {
                throw CargoRemoteAPIError.notFound
            }
            targets = (request.force || source.isDue(now: now)) ? [source] : []
        } else {
            targets = coordinator.state.followedListSources.filter { request.force ? !$0.paused : $0.isDue(now: now) }
        }

        for target in targets {
            let checkTime = Date()
            do {
                let review = try await listImportExtract(CargoListImportExtractRequest(url: target.url), clientID: nil)
                var nextState = coordinator.state
                guard let index = nextState.followedListSources.firstIndex(where: { $0.id == target.id }) else { continue }
                let (updated, newMatches) = nextState.followedListSources[index].recordingCheck(review: review, now: checkTime)
                nextState.followedListSources[index] = updated
                nextState.lastUpdated = checkTime
                try coordinator.store.replace(with: nextState)
                coordinator.state = nextState
                if !newMatches.isEmpty {
                    let filtered = CargoListImportReview(
                        sourceURL: review.sourceURL,
                        sourceName: review.sourceName,
                        pageTitle: review.pageTitle,
                        method: review.method,
                        matches: newMatches,
                        unmatched: [],
                        truncated: review.truncated
                    )
                    coordinator.listImportReviews.store(filtered, requestedURL: target.url)
                }
            } catch {
                var nextState = coordinator.state
                guard let index = nextState.followedListSources.firstIndex(where: { $0.id == target.id }) else { continue }
                nextState.followedListSources[index] = nextState.followedListSources[index].recordingFailure(
                    error.localizedDescription, now: checkTime
                )
                nextState.lastUpdated = checkTime
                try? coordinator.store.replace(with: nextState)
                coordinator.state = nextState
            }
        }
        return coordinator.state.followedListSources
    }

    // MARK: - Hardware quality profile (cargo#103)

    func hardwareQualityProfile() -> CargoHardwareQualityProfile {
        coordinator.state.settings.hardwareQualityProfile
    }

    func setHardwareQualityProfile(_ profile: CargoHardwareQualityProfile) throws -> CargoHardwareQualityProfile {
        let validResolutions = ["2160p", "1080p", "720p"]
        guard validResolutions.contains(profile.preferredResolution.lowercased()) else {
            throw CargoRemoteAPIError.badRequest("preferredResolution must be 2160p, 1080p, or 720p.")
        }
        if let cap = profile.maxMegabytesPerMinute, (!cap.isFinite || cap <= 0) {
            throw CargoRemoteAPIError.badRequest("maxMegabytesPerMinute must be positive.")
        }
        var clean = profile
        clean.preferredResolution = profile.preferredResolution.lowercased()
        clean.bannedReleaseGroups = profile.bannedReleaseGroups
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var nextState = coordinator.state
        nextState.settings.hardwareQualityProfile = clean
        nextState.lastUpdated = Date()
        do {
            try coordinator.store.replace(with: nextState)
        } catch {
            throw CargoRemoteAPIError.commandFailed("Cargo could not save the hardware quality profile.")
        }
        coordinator.state = nextState
        return clean
    }

    func qualityUpgradeCandidates() -> [CargoQualityUpgradeCandidate] {
        let profile = coordinator.state.settings.hardwareQualityProfile
        let ideal = CargoQualityScorer.idealScore(for: profile)
        let targetHeight = CargoQualityScorer.targetHeight(for: profile.preferredResolution)
        let now = Date()
        let heldItemIDs = Set(
            coordinator.state.theaterShares
                .filter { $0.revokedAt == nil && ($0.expiresAt == nil || $0.expiresAt! > now) }
                .compactMap(\.libraryItemID)
        )
        let root = coordinator.libraryRootURL()
        return coordinator.state.libraryItems.compactMap { item -> CargoQualityUpgradeCandidate? in
            guard item.kind == .movie, let root,
                  let format = coordinator.mediaFormat(of: root.appendingPathComponent(item.relativePath), root: root)
            else { return nil }
            let signal = CargoReleaseQualitySignal(format: format, sizeBytes: item.sizeBytes)
            let held = heldItemIDs.contains(item.id)
            guard CargoQualityScorer.isBelowCutoff(signal, profile: profile, hasActiveTheaterShare: held) else {
                return nil
            }
            return CargoQualityUpgradeCandidate(
                id: item.id,
                title: item.title,
                year: item.year,
                currentScore: CargoQualityScorer.score(signal, profile: profile),
                idealScore: ideal,
                currentHeight: signal.resolutionHeight,
                targetHeight: targetHeight,
                currentDynamicRange: format.dynamicRange?.rawValue
            )
        }
        .sorted { $0.currentScore != $1.currentScore ? $0.currentScore < $1.currentScore : $0.title < $1.title }
    }
}
