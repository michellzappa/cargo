import CargoRemoteKit
import Foundation

// YouTube: the Data API key and the tool check.
// The key lives only in the Keychain. It never goes to state.json, logs or the snapshot.
extension CargoCoordinator {
    func saveYouTubeKey(_ key: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw YouTubeKeyError.empty }
        try keychain.saveYouTubeKey(trimmed)
        youtubeKeySet = true
    }

    func removeYouTubeKey() throws {
        try keychain.deleteYouTubeKey()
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

    /// Searches YouTube through the `youtube` searcher in the registry.
    func youtubeSearch(query: String) async throws -> CargoYouTubeSearchState {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let hits = try await sources.searcher(id: "youtube").search(query: trimmed)
        return CargoYouTubeSearchState(query: trimmed, hits: hits)
    }

    enum YouTubeKeyError: LocalizedError {
        case empty

        var errorDescription: String? {
            "The YouTube API key is empty."
        }
    }
}
