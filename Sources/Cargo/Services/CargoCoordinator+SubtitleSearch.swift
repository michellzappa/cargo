import CargoRemoteKit
import EasySubsKit
import Foundation

// Subtitle search from the player (cargo#481). The resident does every
// OpenSubtitles call with the account in Settings and the Keychain. A reply
// carries the file name only, never a folder, and never the account.
extension CargoCoordinator {
    /// The languages to search in: the subtitle setting first, then the rest of the list.
    var subtitleSearchLanguages: [CargoSubtitleLanguage] {
        let setting = state.settings.subtitleLanguage.lowercased()
        let all = SubtitleLanguage.common.map { CargoSubtitleLanguage(code: $0.code, name: $0.name) }
        return all.filter { $0.code == setting } + all.filter { $0.code != setting }
    }

    /// The requested language when it is on the list, else the setting. An unknown code fails.
    func subtitleSearchLanguage(_ requested: String?) throws -> String {
        let code = (requested ?? state.settings.subtitleLanguage).lowercased()
        guard SubtitleLanguage.common.contains(where: { $0.code == code }) else {
            throw CargoRemoteAPIError.badRequest(
                "Use a subtitle language code: \(SubtitleLanguage.common.map(\.code).joined(separator: ", "))."
            )
        }
        return code
    }

    /// Searches OpenSubtitles for one media file. No account or a failed call
    /// gives an empty list with a reason, not an error.
    func searchSubtitles(
        video: URL, title: String, language requested: String?, search: SubtitleSearchTitle? = nil
    ) async throws -> CargoSubtitleSearchResult {
        let language = try subtitleSearchLanguage(requested)
        func answer(_ results: [CargoSubtitleCandidate], reason: String? = nil) -> CargoSubtitleSearchResult {
            CargoSubtitleSearchResult(
                title: title, fileName: video.lastPathComponent, language: language,
                languages: subtitleSearchLanguages, results: results, reason: reason
            )
        }
        let credentials = openSubtitlesCredentials
        guard credentials.isComplete else {
            return answer([], reason: Self.noOpenSubtitlesAccount)
        }
        do {
            let found = try await subtitles.searchOpenSubtitles(
                for: video, language: language, credentials: credentials, title: search
            )
            let matches = found.map { candidate in
                CargoSubtitleCandidate(
                    fileID: candidate.fileID,
                    releaseName: candidate.releaseName,
                    language: candidate.language.isEmpty ? language : candidate.language,
                    match: candidate.matchedByHash ? .hash : .name,
                    downloads: candidate.downloadCount,
                    hearingImpaired: candidate.hearingImpaired
                )
            }
            let folder = video.deletingLastPathComponent()
            let results = CargoSubtitleSearch.triedLast(matches) { candidate in
                CargoSubtitleFiles.downloadName(
                    forMediaFile: video.lastPathComponent, language: language, releaseName: candidate.releaseName,
                    hearingImpaired: candidate.hearingImpaired, fileID: candidate.fileID
                ).map { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) } ?? false
            }
            for candidate in results { subtitleCandidates[candidate.fileID] = candidate }
            return answer(results, reason: results.isEmpty ? OpenSubtitlesError.noMatch.localizedDescription : nil)
        } catch {
            return answer([], reason: error.localizedDescription)
        }
    }

    /// Downloads one result and saves it next to the media file, the folder Fetch Subtitles
    /// writes to. Each release gets its own file name. Every screen gets it on the next play.
    func getSubtitle(video: URL, fileID: Int, language requested: String?) async throws -> CargoSubtitleGetResult {
        let language = try subtitleSearchLanguage(requested)
        let candidate = subtitleCandidates[fileID]
        guard let name = CargoSubtitleFiles.downloadName(
            forMediaFile: video.lastPathComponent, language: language, releaseName: candidate?.releaseName,
            hearingImpaired: candidate?.hearingImpaired ?? false, fileID: fileID
        ) else {
            throw CargoRemoteAPIError.badRequest("Cargo cannot name a subtitle for this file.")
        }
        let credentials = openSubtitlesCredentials
        guard credentials.isComplete else { throw CargoRemoteAPIError.commandFailed(Self.noOpenSubtitlesAccount) }
        do {
            let saved = try await subtitles.saveOpenSubtitle(
                fileID: fileID, sidecarName: name, beside: video, credentials: credentials
            )
            recordHistory(kind: .success, title: "Subtitle saved", detail: "\(name) · OpenSubtitles")
            scheduleFileHealthPass()
            return CargoSubtitleGetResult(fileName: name, language: language, replaced: saved.replaced)
        } catch {
            recordHistory(kind: .warning, title: "No subtitle", detail: "\(video.lastPathComponent): \(error.localizedDescription)")
            throw CargoRemoteAPIError.commandFailed(error.localizedDescription)
        }
    }

    /// Searches, then gets the best result (cargo#525): one tap, no list. The best
    /// result is the first one (`CargoSubtitleSearch.best(in:)`). No result fails with
    /// the reason of the search.
    func getBestSubtitle(
        video: URL, title: String, language requested: String?, search identity: SubtitleSearchTitle? = nil
    ) async throws -> CargoSubtitleBestResult {
        let search = try await searchSubtitles(video: video, title: title, language: requested, search: identity)
        guard let candidate = CargoSubtitleSearch.best(in: search.results) else {
            throw CargoRemoteAPIError.commandFailed(search.reason ?? CargoSubtitleSearch.noBestResult)
        }
        let saved = try await getSubtitle(video: video, fileID: candidate.fileID, language: search.language)
        return CargoSubtitleBestResult(saved: saved, candidate: candidate)
    }

    /// The TMDB ID and episode of a Library file, so a search cannot drift to another show.
    func subtitleSearchTitle(itemID: String, season: Int?, episode: Int?) -> SubtitleSearchTitle {
        SubtitleSearchTitle(tmdbID: state.metadata[itemID]?.tmdbID, season: season, episode: episode)
    }

    static let noOpenSubtitlesAccount = "Add an OpenSubtitles account in Cargo Settings > Accounts and sources on the Mac."
}
