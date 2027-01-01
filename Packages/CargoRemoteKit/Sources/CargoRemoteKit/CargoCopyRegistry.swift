import Foundation

// The copy registry (cargo#439 batch B). The shared words of every platform live here: the kind nouns,
// the metadata line of a title, the episode code, the empty states, the error copy and the disk lines.
// An app never writes these strings. It reads them from this file. Status words live in
// `CargoStatusRegistry.swift`, title action names in `CargoTitleMenu`, the runtime in
// `CargoTitleFacts.runtime(minutes:)`.

// MARK: - Kind nouns

extension CargoIMDbLiteMediaType {
    /// The noun for one title: "Movie" or "TV Show". `title` is the plural pill name ("Movies", "TV").
    public var noun: String {
        switch self {
        case .movie: "Movie"
        case .tv: "TV Show"
        case .all: "Title"
        }
    }
}

extension CargoRemoteLibraryKind {
    /// The noun for one Library item: "Movie", "TV Show" or "Video".
    public var noun: String {
        switch self {
        case .movie: CargoIMDbLiteMediaType.movie.noun
        case .show: CargoIMDbLiteMediaType.tv.noun
        case .video: "Video"
        }
    }
}

// MARK: - Metadata line

/// The one metadata line of a title on every list and page: kind, year, then the extras, joined
/// with " · ". "Movie · 2020 · TMDB 7.4 · Watched 3 Dec 2026".
public enum CargoTitleLine {
    public static let separator = " · "

    /// Kind first, then the year, then each extra that is not empty.
    public static func metadata(noun: String?, year: Int?, extras: [String?] = []) -> String {
        let yearText = year.flatMap { $0 > 0 ? String($0) : nil }
        return ([noun, yearText] + extras)
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: separator)
    }

    /// The line of a Discover or search hit: kind, year, TMDB rating, episode label, new season, watched date.
    public static func hit(_ hit: CargoIMDbLiteSearchHit, state: CargoTitleState? = nil) -> String {
        metadata(
            noun: hit.mediaType.noun, year: hit.year,
            extras: [hit.rankLabel, rating(hit.tmdbRating), hit.episodeLabel, hit.newSeasonLabel, watched(state)]
        )
    }

    /// "TMDB 7.4". Nil for no rating.
    public static func rating(_ value: Double?) -> String? {
        guard let value, value > 0 else { return nil }
        return String(format: "TMDB %.1f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    /// "Watched" or "Watched 3 Dec 2026". Nil when the title is not watched.
    public static func watched(_ state: CargoTitleState?) -> String? {
        guard let state, state.isWatched else { return nil }
        return watched(at: state.watchedAt)
    }

    /// "Watched" or "Watched 3 Dec 2026".
    public static func watched(at date: Date?) -> String {
        "Watched" + (date.map { " " + self.date($0) } ?? "")
    }

    /// The one date format of a list line: the medium date style of the device locale.
    public static func date(_ date: Date) -> String {
        dateFormatter.string(from: date)
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()
}

// MARK: - Episode code

/// The one episode code in UI text: "S2 E4". File names and keys keep `S02E04`: never use this
/// for a name that a release, a file or a stored key holds.
public enum CargoEpisodeCode {
    /// "S2 E4".
    public static func text(season: Int, episode: Int) -> String {
        "\(self.season(season)) \(self.episode(episode))"
    }

    /// "S2".
    public static func season(_ season: Int) -> String { "S\(max(0, season))" }

    /// "E4".
    public static func episode(_ episode: Int) -> String { "E\(max(0, episode))" }

    /// "Season 2", or "Specials" for season 0.
    public static func seasonName(_ season: Int) -> String {
        season == 0 ? "Specials" : "Season \(season)"
    }

    /// "The Bear · S2 E4", or the plain title without an episode.
    public static func title(_ title: String, season: Int?, episode: Int?) -> String {
        guard let season, let episode else { return title }
        return "\(title)\(CargoTitleLine.separator)\(text(season: season, episode: episode))"
    }
}

// MARK: - Empty states

/// One empty list: a title, an optional detail and an SF Symbol name.
public struct CargoEmptyState: Equatable, Sendable {
    public let title: String
    public let detail: String?
    public let symbol: String

    init(_ title: String, _ detail: String?, _ symbol: String) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
    }
}

/// Every list that can be empty. `CargoEmptyState.make(_:_:)` gives its text.
public enum CargoEmptyList: String, CaseIterable, Sendable {
    case library
    case watchlist
    case transfers
    case following
    /// The Following calendar: no followed series has an announced episode.
    case followingCalendar
    case theater
    case inbox
    case history
    case diary
    case watched
    case notInterested
    case activity
    case search
    case discover
    case releases
    case putioFolder
    case devices
    case jobs
    case streamingServices
    /// One season of a series page. `CargoEmptyContext.season` names it.
    case seasonEpisodes
    /// A series page before the person picks a season.
    case noSeason
    /// The credits of a person. A filter or a search makes it "No matching credits".
    case credits
    /// The year in review of the viewing history. `year`, `isLoading` and `failure` change it.
    case yearReview
    /// A Library title that the Library no longer has (Apple TV).
    case titleNotInLibrary
    /// A subtitle search in the player with no result. `failure` carries the resident's reason.
    case subtitleResults
    /// The Mac widget: no screen plays (#125).
    case nowPlaying
}

/// What changes the text of an empty list. Every field is optional, so a list passes only what it knows.
public struct CargoEmptyContext: Equatable, Sendable {
    /// A filter or a scope hides rows. The text says that nothing matches.
    public var isFiltered: Bool
    /// The Mac shows the data of another Mac (remote mode), or the client is an iPhone or an Apple TV.
    public var isRemote: Bool
    /// The name of the resident Mac. Nil means "your Mac".
    public var residentName: String?
    /// False when the local Mac has no Library folder.
    public var hasLibraryRoot: Bool
    /// The Inbox folder of the local Mac.
    public var inboxFolder: String?
    /// The search text.
    public var query: String?
    /// The Theater list shows active links only.
    public var activeOnly: Bool
    /// The surface can share a file or a folder in Theater (Mac local mode).
    public var canShareFiles: Bool
    /// The season of a series page.
    public var season: Int?
    /// The year of the year in review.
    public var year: Int?
    /// The list still loads.
    public var isLoading: Bool
    /// The load failed with this message.
    public var failure: String?

    public init(
        isFiltered: Bool = false, isRemote: Bool = false, residentName: String? = nil, hasLibraryRoot: Bool = true,
        inboxFolder: String? = nil, query: String? = nil, activeOnly: Bool = false, canShareFiles: Bool = false,
        season: Int? = nil, year: Int? = nil, isLoading: Bool = false, failure: String? = nil
    ) {
        self.isFiltered = isFiltered
        self.isRemote = isRemote
        self.residentName = residentName
        self.hasLibraryRoot = hasLibraryRoot
        self.inboxFolder = inboxFolder
        self.query = query
        self.activeOnly = activeOnly
        self.canShareFiles = canShareFiles
        self.season = season
        self.year = year
        self.isLoading = isLoading
        self.failure = failure
    }

    var mac: String { residentName.flatMap { $0.isEmpty ? nil : $0 } ?? CargoErrorCopy.yourMac }
}

extension CargoEmptyState {
    static let noMatch = "No titles match this filter."
    static let logWatch = "Mark a title or episode as watched to log it here."

    /// A release list with no rows. `found` is the number of releases Chill returned, before Cargo removed the
    /// ones that do not fit, so the text never says that Chill has nothing when it has something.
    public static func releases(query: String?, found: Int, better: CargoBetterRelease?) -> CargoEmptyState {
        let symbol = "magnifyingglass"
        guard found > 0 else {
            return CargoEmptyState("No releases found", query.map { "Chill has nothing for \($0)." }, symbol)
        }
        let count = found == 1 ? "1 release" : "\(found) releases"
        if better != nil {
            return CargoEmptyState("Nothing beats your file", "Chill has \(count), none better than yours.", symbol)
        }
        return CargoEmptyState(
            "No release fits", "Chill has \(count), but none matches this title and your quality settings.", symbol
        )
    }

    /// The catalog: one entry per list, in sentence case on every platform.
    public static func make(_ list: CargoEmptyList, _ context: CargoEmptyContext = CargoEmptyContext()) -> CargoEmptyState {
        switch list {
        case .library:
            if context.isFiltered { return CargoEmptyState("No matching titles", noMatch, "film.stack") }
            if !context.isRemote && !context.hasLibraryRoot {
                return CargoEmptyState("No Library folder", "Choose your Library folder in Settings → Library.", "film.stack")
            }
            return CargoEmptyState(
                "Nothing in the Library yet",
                context.isRemote
                    ? "Add movies and TV shows to the Cargo Library on \(context.mac)."
                    : "Organized media shows here as Movies and TV Shows.",
                "film.stack"
            )
        case .watchlist:
            if context.isFiltered { return CargoEmptyState("No matching titles", noMatch, "bookmark") }
            return CargoEmptyState(
                "Nothing on your Watchlist", "Choose Add to Watchlist in the menu of a title.", "bookmark"
            )
        case .transfers:
            return CargoEmptyState("No transfers", "Transfers you add show here.", "arrow.down.circle")
        case .following:
            return CargoEmptyState(
                "Not following anything yet",
                "Follow a series and Cargo gets each new episode when it airs. Upcoming episodes show here.",
                "calendar"
            )
        case .followingCalendar:
            return CargoEmptyState(
                "No episodes scheduled", "New episodes of the series you follow show here on the day they air.", "calendar"
            )
        case .theater:
            if context.activeOnly {
                return CargoEmptyState("No active links", "Active Theater links show here.", "popcorn")
            }
            return CargoEmptyState(
                "No Theater links yet",
                context.canShareFiles
                    ? "Choose Share in Theater in the menu of a Library title, or click Share File or Folder."
                    : "Choose Share in Theater in the menu of a Library title.",
                "popcorn"
            )
        case .inbox:
            let detail = context.isRemote || context.inboxFolder == nil
                ? "Downloads and organization happen on \(context.mac)."
                : "Synced files land in \(context.inboxFolder ?? "") and show here."
            return CargoEmptyState("Nothing waiting in the Inbox", detail, "tray")
        case .history:
            return CargoEmptyState("No viewing history", logWatch, "clock")
        case .diary:
            return CargoEmptyState("No diary entries", logWatch, "book")
        case .watched:
            return CargoEmptyState("Nothing watched yet", "Mark a title watched to list it here.", "checkmark.circle")
        case .notInterested:
            return CargoEmptyState(
                "No titles marked", "Titles you mark Not Interested stay out of Discover. Undo one here.", "eye.slash"
            )
        case .activity:
            return CargoEmptyState("No activity yet", nil, "clock")
        case .search:
            let query = context.query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return CargoEmptyState(
                query.isEmpty ? "Search for a title" : "No results for \u{201C}\(query)\u{201D}", nil, "magnifyingglass"
            )
        case .discover:
            return CargoEmptyState("No titles found", nil, "film")
        case .releases:
            return releases(query: context.query, found: 0, better: nil)
        case .putioFolder:
            return CargoEmptyState("No files in this folder", nil, "folder")
        case .devices:
            return CargoEmptyState("No devices", "Connect to \(context.mac) to see its devices.", "network")
        case .jobs:
            return CargoEmptyState("No jobs", "Jobs of your extensions show here.", "puzzlepiece.extension")
        case .streamingServices:
            return CargoEmptyState("No streaming services", nil, "play.tv")
        case .seasonEpisodes:
            let title = context.season.map { "No episodes listed for \(CargoEpisodeCode.seasonName($0))." }
            return CargoEmptyState(title ?? "No episodes listed", nil, "tv")
        case .noSeason:
            return CargoEmptyState("Select a season to view episodes.", nil, "tv")
        case .credits:
            if context.isFiltered { return CargoEmptyState("No matching credits", nil, "magnifyingglass") }
            return CargoEmptyState("No credits found", context.query, "film.stack")
        case .yearReview:
            if let failure = context.failure { return CargoEmptyState("No review", failure, "exclamationmark.triangle") }
            if context.isLoading { return CargoEmptyState("Loading the review", nil, "chart.bar") }
            return CargoEmptyState(context.year.map { "No watches in \(String($0))" } ?? "No watches", nil, "chart.bar")
        case .titleNotInLibrary:
            return CargoEmptyState("Title not in the Library", nil, "film")
        case .subtitleResults:
            return CargoEmptyState("No subtitles found", context.failure, "captions.bubble")
        case .nowPlaying:
            return CargoEmptyState("Nothing playing", nil, "play.rectangle")
        }
    }

    /// "Loading Season 2…".
    public static func loadingSeason(_ season: Int) -> String {
        "Loading \(CargoEpisodeCode.seasonName(season))\u{2026}"
    }
}

// MARK: - Errors

/// The one wording for a resident that does not answer and for a list that did not load.
public enum CargoErrorCopy {
    /// The retry button of a load error on every platform. A failed transfer or job keeps its own
    /// action name (Retry), because it runs the work again.
    public static let retry = "Try Again"
    /// The resident name when the client does not know it.
    public static let yourMac = "your Mac"
    /// What the person can do when the resident does not answer.
    public static let wakeHint = "Check that the Mac is awake and Cargo is open."

    /// "Can’t reach Studio".
    public static func cantReach(_ name: String?) -> String {
        "Can\u{2019}t reach \(name.flatMap { $0.isEmpty ? nil : $0 } ?? yourMac)"
    }

    /// "Can’t reach Studio. Check that the Mac is awake and Cargo is open."
    public static func cantReachWithHint(_ name: String?) -> String {
        "\(cantReach(name)). \(wakeHint)"
    }

    /// "Couldn’t load titles".
    public static func couldntLoad(_ thing: String) -> String {
        "Couldn\u{2019}t load \(thing)"
    }

    /// "Couldn’t load more".
    public static let couldntLoadMore = couldntLoad("more")

    /// A Chill search that failed. `reason` gives the line below it.
    public static let chillSearchFailed = "Couldn\u{2019}t search Chill"

    /// The line below an error title. A network error says what to check on the Mac. Every other error
    /// carries its own sentence, for example the answer of Chill.
    public static func reason(_ error: Error, residentName: String?) -> String {
        error is URLError ? cantReachWithHint(residentName) : error.localizedDescription
    }

    /// A search that cannot run, because the resident does not answer.
    public static let searchUnavailable = "Search is not available"
    /// A YouTube search that failed.
    public static let youtubeSearchFailed = "YouTube search failed"
    /// A player that could not start.
    public static let cantStartPlayback = "Can\u{2019}t start playback"
    /// Siri or Shortcuts runs before the iPhone has a Mac.
    public static let noPairedMac = "Cargo has no Mac yet. Open Cargo to pair one."
    /// The saved pairing exists but the Keychain does not give the token, for example a locked iPhone.
    public static let pairingLocked = "Cargo can\u{2019}t read its pairing. Unlock your iPhone and try again."

    /// "Couldn’t find Severance".
    public static func couldntFind(_ thing: String) -> String {
        "Couldn\u{2019}t find \(thing)"
    }
}

// MARK: - Disk lines

/// The one wording of a disk: Put.io and the Library volume use the same lines.
public enum CargoDiskText {
    /// "1.2 TB".
    public static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    /// "104 GB" or "1.4 TB", for a line that must stay short.
    public static func shortBytes(_ value: Int64) -> String {
        let tb = Double(value) / 1_000_000_000_000
        if tb >= 1 { return String(format: tb < 10 ? "%.1f TB" : "%.0f TB", locale: Locale(identifier: "en_US_POSIX"), tb) }
        let gb = Double(value) / 1_000_000_000
        if gb >= 1 { return String(format: gb < 10 ? "%.1f GB" : "%.0f GB", locale: Locale(identifier: "en_US_POSIX"), gb) }
        return bytes(value)
    }

    /// "400 GB free of 2 TB".
    public static func freeLine(free: Int64, total: Int64) -> String {
        "\(bytes(free)) free of \(bytes(total))"
    }

    /// "1.6 TB used of 2 TB".
    public static func usedLine(used: Int64, total: Int64) -> String {
        "\(bytes(used)) used of \(bytes(total))"
    }

    /// "400 GB free", short.
    public static func freeShort(_ free: Int64) -> String {
        "\(shortBytes(free)) free"
    }
}

extension CargoRemoteDiskUsage {
    /// "400 GB free of 2 TB".
    public var freeLine: String { CargoDiskText.freeLine(free: availableBytes, total: totalBytes) }
    /// "1.6 TB used of 2 TB".
    public var usedLine: String { CargoDiskText.usedLine(used: usedBytes, total: totalBytes) }
    /// "400 GB free", short.
    public var freeShort: String { CargoDiskText.freeShort(availableBytes) }
}

/// The words of the Put.io Files, Inbox, History and search rows (cargo#439). The apps never write them.
public enum CargoRowText {
    public static let folder = "Folder"
    public static let notTracked = "Not tracked by Cargo"
    public static let destinationUnavailable = "Destination unavailable"
    public static let reviewManually = "Review manually"

    public static let library = "Library"
    public static let watchlist = "Watchlist"

    /// "→ Movies/Dune (2021)". Never an absolute path: the path relative to the library root, else the last
    /// two components.
    public static func destination(_ path: String, libraryRoot: String? = nil) -> String {
        var text = path
        if let root = libraryRoot, !root.isEmpty {
            let prefix = root.hasSuffix("/") ? root : root + "/"
            if text.hasPrefix(prefix) { text = String(text.dropFirst(prefix.count)) }
        }
        if text.hasPrefix("/") || text.hasPrefix("~") {
            text = text.split(separator: "/").suffix(2).joined(separator: "/")
        }
        return "→ \(text)"
    }

    /// "Review manually · No year in the name", or "Review manually" when no reason is known.
    public static func reviewManually(reason: String?) -> String {
        guard let reason, !reason.isEmpty else { return reviewManually }
        return reviewManually + CargoTitleLine.separator + reason
    }
}

// MARK: - Title page rows

/// The rows of a title page that open their own page (cargo#485): Trivia, Connections and Production
/// Companies. Mac, iPhone and Apple TV show them in this order, after the credits and before More Like
/// This. A row with no items does not show.
public enum CargoTitleSubpage: String, CaseIterable, Identifiable, Hashable, Sendable {
    case trivia
    case connections
    case companies

    public var id: String { rawValue }

    /// The row name and the heading of the page it opens.
    public var title: String {
        switch self {
        case .trivia: "Trivia"
        case .connections: "Connections"
        case .companies: "Production Companies"
        }
    }

    /// The SF Symbol of the row.
    public var symbol: String {
        switch self {
        case .trivia: "lightbulb"
        case .connections: "link"
        case .companies: "building.2"
        }
    }

    /// The row text with its count, such as "Trivia · 42". Nil when there are no items: the row does not show.
    public func rowTitle(count: Int) -> String? {
        guard count > 0 else { return nil }
        return title + CargoTitleLine.separator + String(count)
    }

    /// The VoiceOver label of the row, such as "Trivia, 42 items".
    public func accessibilityLabel(count: Int) -> String {
        "\(title), \(count) \(count == 1 ? "item" : "items")"
    }

    /// The source line under the page. Production Companies come from TMDB and show none.
    public var sourceLine: String? {
        switch self {
        case .trivia, .connections: "From IMDb"
        case .companies: nil
        }
    }

    /// The label of a hidden spoiler on the Trivia page.
    public static let showSpoiler = "Show Spoiler"

    /// The labels of the control that shows or hides every spoiler of the Trivia page.
    public static let showAllSpoilers = "Show All Spoilers"
    public static let hideSpoilers = "Hide Spoilers"
}
