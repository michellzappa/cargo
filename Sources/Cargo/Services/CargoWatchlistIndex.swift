import CargoRemoteKit
import Foundation

/// The Library match and the progress of Watchlist titles. The index groups the Library, the copy jobs, the
/// Put.io files and the transfers by title once, so a list of titles does not read every file name for each
/// title. Each group is built on first use. Build a new index for a new state.
final class CargoWatchlistIndex {
    private struct TMDBKey: Hashable {
        let mediaType: TMDBMetadata.MediaType
        let id: Int
    }

    private let state: CargoState

    init(_ state: CargoState) {
        self.state = state
    }

    // MARK: Library

    /// A downloaded video never matches a Watchlist title.
    private lazy var candidates = state.libraryItems.filter { $0.kind != .video }

    private lazy var candidatesByIMDbID: [String: [Int]] = group(candidates) { state.metadata[$0.id]?.imdbID }

    private lazy var candidatesByTMDBID: [TMDBKey: [Int]] = group(candidates) { item in
        state.metadata[item.id].map { TMDBKey(mediaType: $0.mediaType, id: $0.tmdbID) }
    }

    private lazy var candidatesByTitle: [String: [Int]] = group(candidates) { CargoTitleMatch.normalize($0.title) }

    func libraryItem(matching item: IMDbWatchlistItem) -> LibraryItem? {
        let titleMetadata = state.metadata[item.id]
        let kind: LibraryItem.Kind? = switch titleMetadata?.mediaType.rawValue ?? item.titleType {
        case "tv", "tvSeries", "tvMiniSeries": .show
        case "movie", "tvMovie", "video": .movie
        default: nil
        }
        func items(_ indexes: [Int]?) -> [LibraryItem] {
            (indexes ?? []).map { candidates[$0] }.filter { kind == nil || $0.kind == kind }
        }
        if let match = items(candidatesByIMDbID[item.id]).first { return match }
        if let titleMetadata, let match = items(
            candidatesByTMDBID[TMDBKey(mediaType: titleMetadata.mediaType, id: titleMetadata.tmdbID)]
        ).first { return match }

        let title = CargoTitleMatch.normalize(item.title)
        guard !title.isEmpty else { return nil }
        let matches = items(candidatesByTitle[title]).filter { candidate in
            if let entry = state.metadata[candidate.id] {
                if let imdbID = entry.imdbID, imdbID != item.id { return false }
                if let titleMetadata, entry.tmdbID != titleMetadata.tmdbID { return false }
            }
            return item.year == nil || candidate.year == nil || item.year == candidate.year
        }
        return Set(matches.map(\.id)).count == 1 ? matches.first : nil
    }

    // MARK: Progress

    private lazy var acquisitions = Dictionary(grouping: state.watchlistAcquisitions.values, by: \.imdbID)
    private lazy var openJobs = state.localJobs.filter { $0.status != .completed }
    private lazy var openJobsByTitle = group(openJobs) { LibraryOrganizer.releaseTitle(of: $0.name).title }
    private lazy var filesByTitle = group(state.remoteMediaFiles) { LibraryOrganizer.releaseTitle(of: $0.name).title }
    private lazy var activeTransfers = state.transfers.filter { [.waiting, .downloading].contains($0.status) }
    private lazy var activeTransfersByTitle = group(activeTransfers) { LibraryOrganizer.releaseTitle(of: $0.name).title }

    func progress(for item: IMDbWatchlistItem, libraryAvailable: Bool? = nil) -> CargoWatchlistProgress {
        let acquisition = acquisitions[item.id]?.max { $0.requestedAt < $1.requestedAt }
        let transfer = acquisition?.transferID.flatMap { id in state.transfers.first { $0.id == id } }
        let linkedFiles = acquisition?.fileIDs ?? []
        let linkedMovieIsInLibrary = !linkedFiles.isEmpty && state.settings.libraryRootPath.map { root in
            let prefix = root.hasSuffix("/") ? root : root + "/"
            return state.localJobs.contains { job in
                guard job.status == .completed, linkedFiles.contains(job.remoteFileID),
                      let destination = job.destination, destination.hasPrefix(prefix) else { return false }
                let path = String(destination.dropFirst(prefix.count))
                return state.libraryItems.contains { $0.kind == .movie && $0.relativePath == path }
            }
        } == true
        if linkedMovieIsInLibrary || libraryItem(matching: item) != nil {
            return libraryAvailable == false ? .libraryOffline : .inLibrary
        }

        let title = CargoTitleMatch.normalize(item.title)
        var jobs = (openJobsByTitle[title] ?? []).map { openJobs[$0] }.filter { item.matchesRelease($0.name) }
        if !linkedFiles.isEmpty { jobs += openJobs.filter { linkedFiles.contains($0.remoteFileID) } }
        if jobs.contains(where: { $0.status == .needsReview }) { return .inInbox }
        if jobs.contains(where: { [.queued, .downloading, .importing].contains($0.status) }) { return .syncing }
        if (filesByTitle[title] ?? []).contains(where: { item.matchesRelease(state.remoteMediaFiles[$0].name) })
            || (!linkedFiles.isEmpty && state.remoteMediaFiles.contains { linkedFiles.contains($0.id) }) {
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
        if (activeTransfersByTitle[title] ?? []).contains(where: { item.matchesRelease(activeTransfers[$0].name) }) {
            return .transferring
        }
        if jobs.contains(where: { $0.status == .failed }) { return .failed }
        if libraryAvailable == false && (state.settings.libraryRootPath != nil || state.settings.libraryRootBookmark != nil) {
            return .libraryOffline
        }
        return .wanted
    }

    /// The positions of the elements under each key, in list order.
    private func group<Element, Key: Hashable>(_ elements: [Element], by key: (Element) -> Key?) -> [Key: [Int]] {
        var result: [Key: [Int]] = [:]
        for (index, element) in elements.enumerated() {
            if let key = key(element) { result[key, default: []].append(index) }
        }
        return result
    }
}

private extension IMDbWatchlistItem {
    func matchesRelease(_ name: String) -> Bool {
        let release = LibraryOrganizer.releaseTitle(of: name)
        if release.isEpisode, titleType == "movie" || titleType == "tvMovie" { return false }
        return release.title == CargoTitleMatch.normalize(title)
            && (year == nil || release.year == nil || year == release.year)
    }
}
