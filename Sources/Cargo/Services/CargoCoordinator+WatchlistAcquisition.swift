import CargoRemoteKit
import Foundation

extension CargoState {
    /// For one title. A list of titles builds one `CargoWatchlistIndex`.
    func libraryItem(matching item: IMDbWatchlistItem) -> LibraryItem? {
        CargoWatchlistIndex(self).libraryItem(matching: item)
    }

    func watchlistProgress(for item: IMDbWatchlistItem, libraryAvailable: Bool? = nil) -> CargoWatchlistProgress {
        CargoWatchlistIndex(self).progress(for: item, libraryAvailable: libraryAvailable)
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

    func watchlistProgress(for item: IMDbWatchlistItem, in index: CargoWatchlistIndex? = nil) -> CargoWatchlistProgress {
        let hasLibrary = state.settings.libraryRootPath != nil || state.settings.libraryRootBookmark != nil
        return (index ?? CargoWatchlistIndex(state)).progress(
            for: item, libraryAvailable: watchlistLibraryAvailable ?? (hasLibrary ? false : nil)
        )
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
