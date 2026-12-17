import CargoRemoteKit
import Foundation

/// Resident routes for the subtitle search of the players, `cargoctl subtitles`
/// and `cargo_subtitles` (cargo#481): `/v1/subtitles/search`, `/v1/subtitles/get`
/// and `/v1/subtitles/best` (cargo#525).
@MainActor
protocol CargoSubtitleSearching: AnyObject {
    func searchSubtitles(itemID: String, season: Int?, episode: Int?, language: String?) async throws -> CargoSubtitleSearchResult
    func getSubtitle(itemID: String, season: Int?, episode: Int?, fileID: Int, language: String?) async throws -> CargoSubtitleGetResult
    func bestSubtitle(itemID: String, season: Int?, episode: Int?, language: String?) async throws -> CargoSubtitleBestResult
}

extension CargoRemoteController: CargoSubtitleSearching {
    func searchSubtitles(itemID: String, season: Int?, episode: Int?, language: String?) async throws -> CargoSubtitleSearchResult {
        let target = try subtitleTarget(itemID: itemID, season: season, episode: episode)
        defer { endScope(of: target) }
        return try await coordinator.searchSubtitles(
            video: target.fileURL, title: target.title, language: language,
            search: coordinator.subtitleSearchTitle(itemID: target.libraryItemID, season: target.season, episode: target.episode)
        )
    }

    func getSubtitle(itemID: String, season: Int?, episode: Int?, fileID: Int, language: String?) async throws -> CargoSubtitleGetResult {
        let target = try subtitleTarget(itemID: itemID, season: season, episode: episode)
        defer { endScope(of: target) }
        return try await coordinator.getSubtitle(video: target.fileURL, fileID: fileID, language: language)
    }

    func bestSubtitle(itemID: String, season: Int?, episode: Int?, language: String?) async throws -> CargoSubtitleBestResult {
        let target = try subtitleTarget(itemID: itemID, season: season, episode: episode)
        defer { endScope(of: target) }
        return try await coordinator.getBestSubtitle(
            video: target.fileURL, title: target.title, language: language,
            search: coordinator.subtitleSearchTitle(itemID: target.libraryItemID, season: target.season, episode: target.episode)
        )
    }

    /// The media file with the playback rules: in the Library folder, not a folder itself.
    private func subtitleTarget(itemID: String, season: Int?, episode: Int?) throws -> CargoRemotePlaybackTarget {
        do {
            return try playbackTarget(itemID: itemID, season: season, episode: episode)
        } catch let error as CargoPlaybackError {
            throw CargoRemoteAPIError.badRequest(error.localizedDescription)
        }
    }

    private func endScope(of target: CargoRemotePlaybackTarget) {
        if target.didStartSecurityScope { target.scopeRoot.stopAccessingSecurityScopedResource() }
    }
}
