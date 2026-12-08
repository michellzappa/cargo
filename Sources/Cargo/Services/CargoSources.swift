import CargoRemoteKit
import Foundation

/// A service that finds hits. The resident registers each searcher in
/// `CargoSources`.
@MainActor
protocol CargoSearcher {
    var id: String { get }
    var displayName: String { get }
    func search(query: String) async throws -> [CargoSearchHit]
}

/// A service that fetches what a reference names.
@MainActor
protocol CargoDownloader {
    var id: String { get }
    var displayName: String { get }
    /// The reference kinds this downloader takes.
    var accepts: Set<CargoAcquisitionKind> { get }
    /// Starts a job. A downloader that hands off to another service returns nil.
    @discardableResult
    func start(_ ref: CargoAcquisitionRef, title: String?) async throws -> CargoDownloadJob?
}

enum CargoSourceError: LocalizedError, Equatable {
    case noDownloader(CargoAcquisitionKind)
    case noSearcher(String)

    var errorDescription: String? {
        switch self {
        case .noDownloader(let kind):
            "No download source takes this item (\(kind.rawValue))."
        case .noSearcher(let id):
            "No search source named \(id)."
        }
    }
}

/// The one list of sources. To add a source, add one entry to `init(coordinator:)`.
/// A registry built with other lists lets a test run the routing alone.
@MainActor
struct CargoSources {
    let searchers: [any CargoSearcher]
    let downloaders: [any CargoDownloader]

    init(searchers: [any CargoSearcher], downloaders: [any CargoDownloader]) {
        self.searchers = searchers
        self.downloaders = downloaders
    }

    /// The sources of this Mac: Chill and YouTube search, Put.io and YouTube downloads.
    init(coordinator: CargoCoordinator) {
        self.init(
            searchers: [ChillSearcher(coordinator: coordinator), YouTubeSearcher(client: coordinator.youtubeClient)],
            downloaders: [PutIODownloader(coordinator: coordinator), YouTubeDownloader(coordinator: coordinator)]
        )
    }

    func searcher(id: String) throws -> any CargoSearcher {
        guard let searcher = searchers.first(where: { $0.id == id }) else { throw CargoSourceError.noSearcher(id) }
        return searcher
    }

    /// The first downloader that accepts the reference. Throws when none does.
    func downloader(for ref: CargoAcquisitionRef) throws -> any CargoDownloader {
        guard let downloader = downloaders.first(where: { $0.accepts.contains(ref.kind) }) else {
            throw CargoSourceError.noDownloader(ref.kind)
        }
        return downloader
    }

    @discardableResult
    func start(_ ref: CargoAcquisitionRef, title: String?) async throws -> CargoDownloadJob? {
        try await downloader(for: ref).start(ref, title: title)
    }
}

/// `chill`: Chill Institute release search.
@MainActor
struct ChillSearcher: CargoSearcher {
    let coordinator: CargoCoordinator
    let id = "chill"
    let displayName = "Chill"

    func search(query: String) async throws -> [CargoSearchHit] {
        try await coordinator.chillReleases(matching: query).map {
            CargoSearchHit(sourceID: id, title: $0.title, ref: .release(url: $0.link))
        }
    }
}

/// `putio`: sends a release or a Chill episode to Put.io through Chill.
@MainActor
struct PutIODownloader: CargoDownloader {
    let coordinator: CargoCoordinator
    let id = "putio"
    let displayName = "Put.io"
    let accepts: Set<CargoAcquisitionKind> = [.release, .chillEpisode]

    func start(_ ref: CargoAcquisitionRef, title: String?) async throws -> CargoDownloadJob? {
        switch ref {
        case .release(let url):
            try await coordinator.sendChillTransfer(url: url, title: title)
        case .chillEpisode(let imdbID, let season, let episode):
            try await coordinator.sendChillEpisodeTransfer(imdbID: imdbID, season: season, episode: episode)
        case .youtubeVideo, .extensionVideo:
            throw CargoSourceError.noDownloader(ref.kind)
        }
        return nil
    }
}
