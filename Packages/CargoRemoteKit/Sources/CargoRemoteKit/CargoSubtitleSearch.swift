import Foundation

// Subtitle search from the player (cargo#481). A player, `cargoctl subtitles` and
// `cargo_subtitles` search OpenSubtitles through the resident for one Library file,
// then get one result. The resident saves it next to the media file as a sidecar
// (`<name>.<language>.srt`), the folder Fetch Subtitles writes to. The resident does
// every OpenSubtitles call: no client sees the account.

/// The file a subtitle search is for: a running playback session, or a Library item
/// with its season and episode. A session wins when both are set.
public struct CargoSubtitleTarget: Codable, Equatable, Sendable {
    public var playbackSessionID: String?
    public var libraryItemID: String?
    public var season: Int?
    public var episode: Int?

    public init(playbackSessionID: String? = nil, libraryItemID: String? = nil, season: Int? = nil, episode: Int? = nil) {
        self.playbackSessionID = playbackSessionID
        self.libraryItemID = libraryItemID
        self.season = season
        self.episode = episode
    }

    /// True when the target names one file: a session ID, or a Library ID with season
    /// and episode both set or both nil, in range.
    public var isValid: Bool {
        if let playbackSessionID {
            return !playbackSessionID.isEmpty && playbackSessionID.count <= 128
        }
        guard let libraryItemID, !libraryItemID.isEmpty, libraryItemID.count <= 256 else { return false }
        guard (season == nil) == (episode == nil) else { return false }
        return (season.map { (0...999).contains($0) } ?? true) && (episode.map { (1...9999).contains($0) } ?? true)
    }
}

/// The body of `POST /v1/subtitles/search`.
public struct CargoSubtitleSearchRequest: Codable, Equatable, Sendable {
    public var target: CargoSubtitleTarget
    /// An OpenSubtitles language code such as `en` or `pt-br`. Nil: the Cargo subtitle setting.
    public var language: String?

    public init(target: CargoSubtitleTarget, language: String? = nil) {
        self.target = target
        self.language = language
    }

    public static let path = "/v1/subtitles/search"
}

/// One language a person can search in.
public struct CargoSubtitleLanguage: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let code: String
    public let name: String
    public var id: String { code }

    public init(code: String, name: String) {
        self.code = code
        self.name = name
    }
}

/// How OpenSubtitles found a result.
public enum CargoSubtitleMatch: String, Codable, Equatable, Sendable {
    /// The file hash matched: the timing fits this exact file.
    case hash
    /// The file name matched: the timing can be off.
    case name
}

/// One subtitle to choose from.
public struct CargoSubtitleCandidate: Codable, Equatable, Sendable, Identifiable {
    public let fileID: Int
    public let releaseName: String
    public let language: String
    public let match: CargoSubtitleMatch
    public let downloads: Int
    public let hearingImpaired: Bool
    /// True when this download is already beside the video: the person tried it.
    public var tried: Bool?
    public var id: Int { fileID }

    public init(fileID: Int, releaseName: String, language: String, match: CargoSubtitleMatch, downloads: Int, hearingImpaired: Bool) {
        self.fileID = fileID
        self.releaseName = releaseName
        self.language = language
        self.match = match
        self.downloads = downloads
        self.hearingImpaired = hearingImpaired
    }
}

/// The answer of a subtitle search. No results: `reason` says why when the resident knows.
public struct CargoSubtitleSearchResult: Codable, Equatable, Sendable {
    /// The title, with the episode code for an episode.
    public let title: String
    /// The last path component of the media file. Never a folder.
    public let fileName: String
    /// The language of this search.
    public let language: String
    /// The languages to choose from. The Cargo subtitle setting comes first.
    public let languages: [CargoSubtitleLanguage]
    public let results: [CargoSubtitleCandidate]
    public let reason: String?

    public init(
        title: String, fileName: String, language: String, languages: [CargoSubtitleLanguage],
        results: [CargoSubtitleCandidate], reason: String? = nil
    ) {
        self.title = title
        self.fileName = fileName
        self.language = language
        self.languages = languages
        self.results = results
        self.reason = reason
    }
}

/// The body of `POST /v1/subtitles/get`.
public struct CargoSubtitleGetRequest: Codable, Equatable, Sendable {
    public var target: CargoSubtitleTarget
    /// The OpenSubtitles file ID of a search result.
    public var fileID: Int
    /// The language of the result. It names the sidecar file. Nil: the Cargo subtitle setting.
    public var language: String?

    public init(target: CargoSubtitleTarget, fileID: Int, language: String? = nil) {
        self.target = target
        self.fileID = fileID
        self.language = language
    }

    public var isValid: Bool { target.isValid && fileID > 0 }

    public static let path = "/v1/subtitles/get"
}

/// The answer of a subtitle get: the sidecar the resident saved.
public struct CargoSubtitleGetResult: Codable, Equatable, Sendable {
    /// The last path component of the sidecar, such as `Movie (2020).en.srt`.
    public let fileName: String
    public let language: String
    /// True when a sidecar of the same name was there and the new file replaced it.
    public let replaced: Bool

    public init(fileName: String, language: String, replaced: Bool) {
        self.fileName = fileName
        self.language = language
        self.replaced = replaced
    }
}

/// The body of `POST /v1/subtitles/best` (cargo#525): search, then get the best
/// result, in one call. The player needs one tap and no list.
public struct CargoSubtitleBestRequest: Codable, Equatable, Sendable {
    public var target: CargoSubtitleTarget
    /// An OpenSubtitles language code. Nil: the Cargo subtitle setting.
    public var language: String?

    public init(target: CargoSubtitleTarget, language: String? = nil) {
        self.target = target
        self.language = language
    }

    public var isValid: Bool { target.isValid }

    public static let path = "/v1/subtitles/best"
}

/// The answer of a best-subtitle call: the sidecar the resident saved, and the
/// search result it took.
public struct CargoSubtitleBestResult: Codable, Equatable, Sendable {
    public let saved: CargoSubtitleGetResult
    public let candidate: CargoSubtitleCandidate

    public init(saved: CargoSubtitleGetResult, candidate: CargoSubtitleCandidate) {
        self.saved = saved
        self.candidate = candidate
    }
}

/// The rules every surface shares: the sidecar name, and the words of the menus,
/// the result rows and the states. The apps only render them.
public enum CargoSubtitleSearch {
    /// The menu item of the iPhone remote, which only searches: the screen has the tracks.
    public static let menuTitle = "Search Subtitles\u{2026}"
    /// The item of the players: every subtitle of the title, then the downloads.
    public static let allTitle = "All Subtitles\u{2026}"
    /// The last item of the Apple TV Subtitles menu, and the last row of its result sheet.
    public static let downloadItem = "Download\u{2026}"
    public static let otherLanguage = "Other Language\u{2026}"
    /// Not a captions symbol: the system Subtitles button has that one.
    public static let symbol = "text.badge.plus"
    /// The title of the sheet, and the headers of its two parts.
    public static let sheetTitle = "Subtitles"
    public static let availableTitle = "On this title"
    public static let downloadTitle = "Download"
    public static let offTitle = "Off"
    public static let languageTitle = "Language"
    public static let searching = "Searching OpenSubtitles\u{2026}"
    public static let saving = "Getting the subtitle\u{2026}"
    /// The player state while the new session opens with the new subtitle.
    public static let adding = "Adding subtitles\u{2026}"
    public static let cancel = "Cancel"
    /// The error line when the search has no result and gives no reason.
    public static let noBestResult = "No subtitle found for this file."

    /// The best match of a search: the first result. The resident orders the list
    /// (file hash matches first, then name matches, each by downloads), so the
    /// order is the rule.
    public static func best(in results: [CargoSubtitleCandidate]) -> CargoSubtitleCandidate? {
        results.first
    }

    /// Marks each result whose download is already beside the video, and puts those
    /// last, so the first result is one the person has not seen.
    public static func triedLast(
        _ results: [CargoSubtitleCandidate], isSaved: (CargoSubtitleCandidate) -> Bool
    ) -> [CargoSubtitleCandidate] {
        var fresh: [CargoSubtitleCandidate] = []
        var tried: [CargoSubtitleCandidate] = []
        for var candidate in results {
            if isSaved(candidate) {
                candidate.tried = true
                tried.append(candidate)
            } else {
                fresh.append(candidate)
            }
        }
        return fresh + tried
    }

    /// True for a Library file. A YouTube stream (Play now) and an extension video have no
    /// file in the Library, so the players hide the search for them.
    public static func canSearch(libraryItemID: String) -> Bool {
        !libraryItemID.isEmpty
            && !CargoYouTubePlayID.isYouTube(libraryItemID)
            && !CargoExtensionVideoPlayID.isExtensionVideo(libraryItemID)
    }

    /// "Exact file match" (the file hash) or "Name match".
    public static func matchLabel(_ match: CargoSubtitleMatch) -> String {
        switch match {
        case .hash: "Exact file match"
        case .name: "Name match"
        }
    }

    /// The title of the Apple TV result sheet: "Download English Subtitles".
    public static func downloadDialogTitle(languageName: String?) -> String {
        guard let languageName, !languageName.isEmpty else { return "Download Subtitles" }
        return "Download \(languageName) Subtitles"
    }

    /// One row of the Apple TV result sheet, which holds one line. The exact match
    /// comes first in the text, so a long release name cannot cut it off.
    public static func resultLabel(_ candidate: CargoSubtitleCandidate) -> String {
        var marks: [String] = []
        if candidate.tried == true {
            marks.append(triedLabel)
        } else if candidate.match == .hash {
            marks.append("Exact match")
        }
        // One release often has a hearing impaired version under the same name.
        if candidate.hearingImpaired { marks.append("SDH") }
        return marks.isEmpty ? candidate.releaseName : "\(marks.joined(separator: ", ")): \(candidate.releaseName)"
    }

    public static let triedLabel = "Tried"

    /// The detail line of a result row: "Exact file match · 1,234 downloads · Hearing impaired".
    /// A tried result starts with "Tried".
    public static func detailLine(_ candidate: CargoSubtitleCandidate, locale: Locale = Locale(identifier: "en_US")) -> String {
        var parts = candidate.tried == true ? [triedLabel] : []
        parts.append(matchLabel(candidate.match))
        let count = candidate.downloads.formatted(.number.locale(locale))
        parts.append(candidate.downloads == 1 ? "1 download" : "\(count) downloads")
        if candidate.hearingImpaired { parts.append("Hearing impaired") }
        return parts.joined(separator: CargoTitleLine.separator)
    }

    /// The banner after a get: "English subtitles added".
    public static func addedBanner(languageName: String?) -> String {
        guard let languageName, !languageName.isEmpty else { return "Subtitles added" }
        return "\(languageName) subtitles added"
    }

    /// The sidecar name for a media file: `<name without extension>.<language>.srt`.
    /// Nil when the language code is not a plain code (letters and one hyphen), so a
    /// code can never name another folder.
    public static func sidecarName(forMediaFile mediaFileName: String, language: String) -> String? {
        let code = language.lowercased()
        let parts = code.split(separator: "-", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count),
              parts.allSatisfy({ (2...3).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isLetter } }) else {
            return nil
        }
        let stem = (mediaFileName as NSString).deletingPathExtension
        guard !stem.isEmpty, !stem.contains("/") else { return nil }
        return "\(stem).\(code).srt"
    }
}
