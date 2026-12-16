import CargoRemoteKit
import Foundation

// YouTube: the Data API key and the tool check.
// The key lives only in the Keychain. It never goes to state.json, logs or the snapshot.
extension CargoCoordinator {
    func saveYouTubeKey(_ key: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw YouTubeKeyError.empty }
        try keychain.saveYouTubeKey(trimmed)
        forgetServiceCheck(CargoServiceSetup.youtube.id)
        youtubeKeySet = true
    }

    func removeYouTubeKey() throws {
        try keychain.deleteYouTubeKey()
        forgetServiceCheck(CargoServiceSetup.youtube.id)
        youtubeKeySet = false
    }

    /// The setup without versions. The snapshot uses it.
    func youtubeQuickStatus() -> CargoYouTubeStatus {
        CargoYouTubeTools.quickStatus(keySet: youtubeKeySet)
    }

    /// The setup with the yt-dlp version.
    func youtubeStatus() async -> CargoYouTubeStatus {
        await CargoYouTubeTools.fullStatus(keySet: youtubeKeySet)
    }

    /// Searches YouTube and enabled searchable extension video sources.
    func youtubeSearch(query: String) async throws -> CargoYouTubeSearchState {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if CargoYouTubeLink.videoID(from: trimmed) != nil {
            let hits = try await sources.searcher(id: "youtube").search(query: trimmed)
            return CargoYouTubeSearchState(query: trimmed, hits: hits)
        }
        let searchableSources = extensionRegistry.enabledVideoSources().filter { $0.source.supportsSearch }
        var hits: [CargoSearchHit] = []
        var youtubeError: Error?
        if youtubeQuickStatus().isReady || searchableSources.isEmpty {
            do {
                hits = try await sources.searcher(id: "youtube").search(query: trimmed)
            } catch {
                youtubeError = error
            }
        }
        if !trimmed.isEmpty, !searchableSources.isEmpty {
            hits += await Self.searchExtensionVideoSources(
                registry: extensionRegistry,
                sources: searchableSources,
                query: trimmed
            )
        }
        if hits.isEmpty, let youtubeError { throw youtubeError }
        return CargoYouTubeSearchState(query: trimmed, hits: hits)
    }

    private nonisolated static func searchExtensionVideoSources(
        registry: CargoExtensionRegistry,
        sources: [CargoRemoteVideoSourceSummary],
        query: String
    ) async -> [CargoSearchHit] {
        await withTaskGroup(of: [CargoSearchHit].self) { group in
            for summary in sources {
                group.addTask {
                    let req = CargoExtensionVideoSearchRequest(query: query, limit: 25)
                    guard let response = try? await registry.searchVideo(
                        extensionID: summary.extensionID,
                        sourceID: summary.source.id,
                        request: req
                    ) else {
                        return []
                    }
                    return response.items.map { $0.searchHit(extensionID: summary.extensionID, sourceID: summary.source.id) }
                }
            }
            var collected: [CargoSearchHit] = []
            for await extHits in group {
                collected += extHits
            }
            return collected
        }
    }

    /// The details of one video, from the cache or `videos.list` (1 unit).
    func youtubeVideoDetail(videoID: String) async throws -> CargoYouTubeVideoDetail {
        let detail = try await youtubeClient.videoDetail(videoID: videoID)
        youtubeDiscover.noteOpened(videoID: videoID, channelID: detail.channelID, channelTitle: detail.channelTitle)
        return detail
    }

    /// One channel and one page of its uploads. No `search.list`.
    func youtubeChannelPage(channel: String, pageToken: String?) async throws -> CargoYouTubeChannelPage {
        try await youtubeClient.channelPage(channel: channel, pageToken: pageToken)
    }

    enum YouTubeKeyError: LocalizedError {
        case empty

        var errorDescription: String? {
            "The YouTube API key is empty."
        }
    }
}
