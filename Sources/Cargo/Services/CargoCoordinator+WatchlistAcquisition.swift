import CargoRemoteKit
import Foundation

extension CargoState {
    func libraryItem(matching item: IMDbWatchlistItem) -> LibraryItem? {
        let titleMetadata = metadata[item.id]
        let kind: LibraryItem.Kind? = switch titleMetadata?.mediaType.rawValue ?? item.titleType {
        case "tv", "tvSeries", "tvMiniSeries": .show
        case "movie", "tvMovie", "video": .movie
        default: nil
        }
        // A downloaded video never matches a Watchlist title.
        let candidates = libraryItems.filter { $0.kind != .video && (kind == nil || $0.kind == kind) }
        if let match = candidates.first(where: { metadata[$0.id]?.imdbID == item.id }) { return match }
        if let titleMetadata, let match = candidates.first(where: {
            guard let entry = metadata[$0.id] else { return false }
            return entry.mediaType == titleMetadata.mediaType && entry.tmdbID == titleMetadata.tmdbID
        }) { return match }

        let title = CargoTitleMatch.normalize(item.title)
        guard !title.isEmpty else { return nil }
        let matches = candidates.filter { candidate in
            if let entry = metadata[candidate.id] {
                if let imdbID = entry.imdbID, imdbID != item.id { return false }
                if let titleMetadata, entry.tmdbID != titleMetadata.tmdbID { return false }
            }
            return CargoTitleMatch.normalize(candidate.title) == title
                && (item.year == nil || candidate.year == nil || item.year == candidate.year)
        }
        return Set(matches.map(\.id)).count == 1 ? matches.first : nil
    }

    func watchlistProgress(for item: IMDbWatchlistItem, libraryAvailable: Bool? = nil) -> CargoWatchlistProgress {
        let acquisition = watchlistAcquisitions.values.filter { $0.imdbID == item.id }
            .max { $0.requestedAt < $1.requestedAt }
        let transfer = acquisition?.transferID.flatMap { id in transfers.first { $0.id == id } }
        let linkedFiles = acquisition?.fileIDs ?? []
        let linkedMovieIsInLibrary = !linkedFiles.isEmpty && settings.libraryRootPath.map { root in
            let prefix = root.hasSuffix("/") ? root : root + "/"
            return localJobs.contains { job in
                guard job.status == .completed, linkedFiles.contains(job.remoteFileID),
                      let destination = job.destination, destination.hasPrefix(prefix) else { return false }
                let path = String(destination.dropFirst(prefix.count))
                return libraryItems.contains { $0.kind == .movie && $0.relativePath == path }
            }
        } == true
        if linkedMovieIsInLibrary || libraryItem(matching: item) != nil {
            return libraryAvailable == false ? .libraryOffline : .inLibrary
        }

        let jobs = localJobs.filter {
            $0.status != .completed && (linkedFiles.contains($0.remoteFileID) || item.matchesRelease($0.name))
        }
        if jobs.contains(where: { $0.status == .needsReview }) { return .inInbox }
        if jobs.contains(where: { [.queued, .downloading, .importing].contains($0.status) }) { return .syncing }
        if remoteMediaFiles.contains(where: { linkedFiles.contains($0.id) || item.matchesRelease($0.name) }) {
            return .available
        }
        if let transfer {
            switch transfer.status {
            case .waiting, .downloading, .unknown: return .transferring
            case .seeding, .completed:
                if transfer.fileID != nil && transfer.userFileExists != false { return .available }
            case .failed, .cancelled: return .failed
            }
        }
        if let acquisition {
            if acquisition.transferID == nil { return .submissionUncertain }
            if !acquisition.hasSeenTransfer { return .transferring }
        }
        if transfers.contains(where: { [.waiting, .downloading].contains($0.status) && item.matchesRelease($0.name) }) {
            return .transferring
        }
        if jobs.contains(where: { $0.status == .failed }) { return .failed }
        if libraryAvailable == false && (settings.libraryRootPath != nil || settings.libraryRootBookmark != nil) { return .libraryOffline }
        return .wanted
    }
}

private extension IMDbWatchlistItem {
    func matchesRelease(_ name: String) -> Bool {
        let title: String
        let releaseYear: Int?
        if let episode = LibraryOrganizer.parsedEpisode(from: name) {
            guard titleType != "movie", titleType != "tvMovie" else { return false }
            title = episode.showTitle
            releaseYear = episode.year
        } else {
            (title, releaseYear) = LibraryIndex.titleAndYear(from: LibraryOrganizer.displayTitle(for: name))
        }
        return CargoTitleMatch.normalize(title) == CargoTitleMatch.normalize(self.title)
            && (year == nil || releaseYear == nil || year == releaseYear)
    }
}

extension CargoCoordinator {
    func activePersonalWatchlist(for clientID: UUID?) -> CargoClientWatchlist? {
        guard let clientID, let watchlist = clientWatchlist(for: clientID), !watchlist.url.isEmpty else { return nil }
        return watchlist
    }

    func watchlistItems(for clientID: UUID?) -> [IMDbWatchlistItem] {
        activePersonalWatchlist(for: clientID)?.items ?? state.imdbWatchlistItems
    }

    func watchlistProgress(for item: IMDbWatchlistItem) -> CargoWatchlistProgress {
        let hasLibrary = state.settings.libraryRootPath != nil || state.settings.libraryRootBookmark != nil
        return state.watchlistProgress(for: item, libraryAvailable: watchlistLibraryAvailable ?? (hasLibrary ? false : nil))
    }

    func dashboardWatchlistProgress(for item: IMDbWatchlistItem, state: CargoState) -> CargoWatchlistProgress {
        guard let snapshot = remoteClientSession.snapshot else { return watchlistProgress(for: item) }
        return snapshot.watchlist.first { $0.id == item.id }?.progress ?? state.watchlistProgress(for: item)
    }

    func sendWatchlistRelease(for item: IMDbWatchlistItem, url: String, title: String, requestID: UUID) async throws {
        if let previous = state.watchlistAcquisitions[requestID] {
            guard previous.imdbID == item.id, previous.releaseTitle == title else { throw WatchlistAcquisitionError.requestConflict }
            guard previous.transferID != nil else { throw WatchlistAcquisitionError.uncertain }
            return
        }
        guard isConnected else { throw UnconfiguredPutIOClient.ClientError.notConfigured }
        guard let link = URL(string: url), ["magnet", "http", "https"].contains(link.scheme?.lowercased() ?? ""),
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw SettingsError.invalidTransferURL }

        switch watchlistProgress(for: item) {
        case .wanted, .failed: break
        case .submissionUncertain: throw WatchlistAcquisitionError.uncertain
        case .libraryOffline: throw WatchlistAcquisitionError.libraryOffline
        default: throw WatchlistAcquisitionError.alreadyTracked
        }

        state.watchlistAcquisitions[requestID] = CargoWatchlistAcquisition(
            imdbID: item.id, releaseTitle: title, requestedAt: Date()
        )
        do {
            try persist()
        } catch {
            state.watchlistAcquisitions.removeValue(forKey: requestID)
            throw error
        }

        do {
            let response = try await sendChillTransfer(url: url, title: title, refresh: false)
            if let transferID = response.transfer.flatMap({ Int(exactly: $0.id) }), transferID > 0 {
                state.watchlistAcquisitions[requestID]?.transferID = transferID
                try persist()
            }
        } catch let error as ChillAPIClient.ClientError where error.rejectedTransfer {
            state.watchlistAcquisitions.removeValue(forKey: requestID)
            try persist()
            throw error
        } catch is UnconfiguredChillClient.ClientError {
            state.watchlistAcquisitions.removeValue(forKey: requestID)
            try persist()
            throw UnconfiguredChillClient.ClientError.notConfigured
        } catch {
            // Chill may have accepted the release before the response was lost.
            // Check the existing transfer list before allowing another submission.
            await refreshFromPutIO(force: false)
            guard state.watchlistAcquisitions[requestID]?.transferID != nil else { throw WatchlistAcquisitionError.uncertain }
            return
        }
        await refreshFromPutIO(force: false)
        guard state.watchlistAcquisitions[requestID]?.transferID != nil else { throw WatchlistAcquisitionError.uncertain }
    }

    func reconcileWatchlistAcquisitions() {
        let transfers = state.transfers
        let folders = Dictionary(state.remoteFolders.map { ($0.id, $0.parentID) }, uniquingKeysWith: { first, _ in first })
        let media = state.remoteMediaFiles
        for (requestID, var acquisition) in state.watchlistAcquisitions {
            let transfer: RemoteTransfer?
            if let id = acquisition.transferID {
                transfer = transfers.first { $0.id == id }
            } else {
                let matches = transfers.filter {
                    ($0.createdAt ?? .distantPast) >= acquisition.requestedAt.addingTimeInterval(-2)
                        && CargoTitleMatch.normalize($0.name) == CargoTitleMatch.normalize(acquisition.releaseTitle)
                }
                transfer = matches.count == 1 ? matches.first : nil
            }
            guard let transfer else { continue }
            acquisition.transferID = transfer.id
            acquisition.hasSeenTransfer = true
            if let root = transfer.fileID {
                acquisition.fileIDs.insert(root)
                for file in media {
                    var parent = file.parentID
                    var visited: Set<Int> = []
                    while parent > 0 && visited.insert(parent).inserted {
                        if parent == root {
                            acquisition.fileIDs.insert(file.id)
                            break
                        }
                        parent = folders[parent] ?? 0
                    }
                }
            }
            state.watchlistAcquisitions[requestID] = acquisition
        }
    }
}

private extension ChillAPIClient.ClientError {
    var rejectedTransfer: Bool {
        switch self {
        case .missingToken: true
        case .api(let statusCode, _): [400, 401, 403, 404, 422].contains(statusCode)
        default: false
        }
    }
}

private enum WatchlistAcquisitionError: LocalizedError {
    case requestConflict, uncertain, alreadyTracked, libraryOffline

    var errorDescription: String? {
        switch self {
        case .requestConflict: "This submission ID is already in use."
        case .uncertain: "Put.io has not confirmed this submission. Check Transfers before trying again."
        case .alreadyTracked: "Cargo already has this title in progress or in the library."
        case .libraryOffline: "Cargo cannot check the library. Reconnect the SSD before sending this release."
        }
    }
}
