import Foundation

/// Where a title is on its way from a Chill release to the Library. Derived from
/// the snapshot only: the resident keeps no separate state for it.
public enum CargoTitleStage: Codable, Equatable, Sendable {
    /// Nothing is under way. The title may be missing or only on the Watchlist.
    case none
    /// The submission has no confirmation yet.
    case unconfirmed
    case sentToPutIO
    case downloading(progress: Double?)
    case copying(progress: Double?)
    case needsReview
    case failed(message: String?)
    case ready(libraryItemID: String)
    /// A job of a cargo.ext.v1 extension moves the title (ADR 0004). `label` is the job's stage label.
    case externalJob(label: String?, progress: Double?, state: CargoExtensionJobState)

    public var label: String? {
        switch self {
        case .none: nil
        case .unconfirmed: "Submission unconfirmed"
        case .sentToPutIO: "Sent to Put.io"
        case .downloading(let progress): progress.map { "Downloading \(Int(($0 * 100).rounded()))%" } ?? "Downloading"
        case .copying(let progress): progress.map { "Copying to SSD \(Int(($0 * 100).rounded()))%" } ?? "Copying to SSD"
        case .needsReview: "Needs review"
        case .failed: "Failed"
        case .ready: "Ready"
        case .externalJob(let label, let progress, let state):
            if let label, !label.isEmpty {
                label
            } else if state == .running, let progress {
                "\(state.label) \(Int((min(max(progress, 0), 1) * 100).rounded()))%"
            } else {
                state.label
            }
        }
    }

    /// An SF Symbol for the stage on a title page button.
    public var symbolName: String {
        switch self {
        case .needsReview: "exclamationmark.circle"
        case .copying: "externaldrive.fill"
        case .failed: "exclamationmark.triangle"
        case .ready: "play.fill"
        case .externalJob(_, _, let state): state.symbolName
        case .none, .unconfirmed, .sentToPutIO, .downloading: "arrow.down.circle"
        }
    }

    /// True while the resident still moves the title.
    public var isInProgress: Bool {
        switch self {
        case .unconfirmed, .sentToPutIO, .downloading, .copying, .needsReview: true
        case .externalJob(_, _, let state): state.isActive
        case .none, .failed, .ready: false
        }
    }
}

extension CargoRemoteSnapshot {
    /// The stage of one title. Order: Library, Inbox and copy jobs, Put.io transfers, Watchlist progress.
    public func stage(
        title: String, year: Int?, imdbID: String?, mediaType: CargoIMDbLiteMediaType, libraryItemID: String? = nil,
        tmdbID: Int? = nil
    ) -> CargoTitleStage {
        Self.stage(
            title: title, year: year, imdbID: imdbID, mediaType: mediaType, libraryItemID: libraryItemID,
            library: library, syncJobs: syncJobs, transfers: transfers, watchlist: watchlist,
            externalJobs: externalJobs ?? [], tmdbID: tmdbID
        )
    }

    /// The same rule on plain lists, so the resident can run it without a snapshot.
    public static func stage(
        title: String, year: Int?, imdbID: String?, mediaType: CargoIMDbLiteMediaType, libraryItemID: String? = nil,
        library: [CargoRemoteLibraryItem], syncJobs: [CargoRemoteSyncJob], transfers: [CargoRemoteTransfer],
        watchlist: [CargoRemoteWatchlistItem], externalJobs: [CargoRemoteExternalJob] = [], tmdbID: Int? = nil
    ) -> CargoTitleStage {
        CargoTitleStageLookup(
            library: library, syncJobs: syncJobs, transfers: transfers, watchlist: watchlist, externalJobs: externalJobs
        )
        .stage(
            title: title, year: year, imdbID: imdbID, mediaType: mediaType, libraryItemID: libraryItemID, tmdbID: tmdbID
        )
    }
}

extension CargoRemoteSnapshot {
    /// The state of a title for its page: the served state, with the transfer stage the snapshot finds by
    /// name when the served state has none. A title that only Discover knows has no served state, so its
    /// page still follows a release through Put.io and the copy, and shows Play when the file arrives.
    public func pageState(
        for ref: CargoTitleRef, title: String, year: Int?, libraryItemID: String? = nil
    ) -> CargoTitleState {
        var state = titleState(for: ref)
        if state.stage == .none {
            state.stage = stage(
                title: title, year: year, imdbID: ref.imdbID, mediaType: ref.mediaType, libraryItemID: libraryItemID,
                tmdbID: ref.tmdbID
            )
        }
        if state.libraryItemIDs.isEmpty, case .ready(let id) = state.stage { state.libraryItemIDs = [id] }
        return state
    }
}

/// The stage rule with every name split into words once. The resident asks it
/// for thousands of titles per snapshot, so each lookup only compares words.
struct CargoTitleStageLookup: Sendable {
    private let library: [(item: CargoRemoteLibraryItem, words: [String])]
    private let libraryIDs: Set<String>
    private let jobs: [(job: CargoRemoteSyncJob, words: [String])]
    private let transfers: [(transfer: CargoRemoteTransfer, words: [String])]
    private let watchlist: [String: CargoWatchlistProgress]
    private let externalJobs: [CargoRemoteExternalJob]

    init(
        library: [CargoRemoteLibraryItem], syncJobs: [CargoRemoteSyncJob], transfers: [CargoRemoteTransfer],
        watchlist: [CargoRemoteWatchlistItem], externalJobs: [CargoRemoteExternalJob] = []
    ) {
        // Active jobs come first, so a title with an old failed job and a new running job shows the running one.
        self.externalJobs = externalJobs.sorted { $0.state.isActive && !$1.state.isActive }
        self.library = library.map { ($0, CargoTitleStageMatcher.words($0.title)) }
        libraryIDs = Set(library.map(\.id))
        jobs = syncJobs.sorted { $0.updatedAt > $1.updatedAt }
            .map { ($0, CargoTitleStageMatcher.releaseWords(releaseName: $0.name, displayName: $0.displayName)) }
        self.transfers = transfers.sorted { $0.updatedAt > $1.updatedAt }
            .map { ($0, CargoTitleStageMatcher.releaseWords(releaseName: $0.name, displayName: $0.displayName)) }
        var progress: [String: CargoWatchlistProgress] = [:]
        for item in watchlist where progress[item.id] == nil { progress[item.id] = item.progress }
        self.watchlist = progress
    }

    func stage(
        title: String, year: Int?, imdbID: String?, mediaType: CargoIMDbLiteMediaType, libraryItemID: String? = nil,
        tmdbID: Int? = nil
    ) -> CargoTitleStage {
        if let libraryItemID, libraryIDs.contains(libraryItemID) {
            return .ready(libraryItemID: libraryItemID)
        }
        let wanted = CargoTitleStageMatcher.words(title)
        if let match = library.first(where: { entry in
            entry.words == wanted && Self.libraryItem(entry.item, year: year, mediaType: mediaType)
        }) {
            return .ready(libraryItemID: match.item.id)
        }
        func matches(_ have: [String]) -> Bool {
            CargoTitleStageMatcher.matches(have: have, wanted: wanted, year: year)
        }
        let jobs = jobs.filter { matches($0.words) }.map(\.job)
        if let job = jobs.first(where: { $0.status != .completed }) {
            switch job.status {
            case .queued: return .copying(progress: nil)
            case .downloading, .importing: return .copying(progress: job.progress)
            case .needsReview: return .needsReview
            case .failed: return .failed(message: job.errorMessage)
            case .completed: break
            }
        }
        // ADR 0004: after the Library and the Inbox, a job of an extension. A completed job waits for the
        // Library, so it does not show.
        if let job = externalJobs.first(where: {
            $0.state != .completed
                && $0.isAbout(tmdbID: tmdbID, imdbID: imdbID, mediaType: mediaType, words: wanted, year: year)
        }) {
            return .externalJob(label: job.stageLabel, progress: job.progress, state: job.state)
        }
        if let transfer = transfers.first(where: { matches($0.words) })?.transfer {
            switch transfer.status {
            case .waiting, .unknown: return .sentToPutIO
            case .downloading: return .downloading(progress: transfer.progress)
            case .seeding, .completed: return .copying(progress: nil)
            case .failed: return .failed(message: nil)
            case .cancelled: break
            }
        }
        if let imdbID, let progress = watchlist[imdbID] {
            switch progress {
            case .submissionUncertain: return .unconfirmed
            case .transferring: return .sentToPutIO
            case .available, .syncing: return .copying(progress: nil)
            case .inInbox: return .needsReview
            case .failed: return .failed(message: nil)
            case .libraryOffline: return .failed(message: "Library offline")
            case .wanted, .inLibrary: break
            }
        }
        return .none
    }

    private static func libraryItem(_ item: CargoRemoteLibraryItem, year: Int?, mediaType: CargoIMDbLiteMediaType) -> Bool {
        if let year, let itemYear = item.year, year != itemYear { return false }
        switch mediaType {
        case .movie: return item.kind == .movie
        case .tv: return item.kind == .show
        default: return true
        }
    }
}

/// Whole-word title matching for release names. The release may add a year or a season marker, nothing else.
enum CargoTitleStageMatcher {
    private static let posix = Locale(identifier: "en_US_POSIX")

    static func words(_ value: String) -> [String] {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: posix)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
    }

    /// The words of a release's title part: the display name, or the cleaned release name, before " · ".
    static func releaseWords(releaseName: String, displayName: String?) -> [String] {
        let cleaned = displayName ?? CargoRemoteMediaTitle.clean(releaseName)
        return words(cleaned.components(separatedBy: " · ")[0])
    }

    static func matches(releaseName: String, displayName: String?, title: String, year: Int?) -> Bool {
        matches(have: releaseWords(releaseName: releaseName, displayName: displayName), wanted: words(title), year: year)
    }

    static func matches(have: [String], wanted: [String], year: Int?) -> Bool {
        guard !wanted.isEmpty, have.count >= wanted.count, have[0] == wanted[0],
              Array(have.prefix(wanted.count)) == wanted else { return false }
        for word in have.dropFirst(wanted.count) {
            if word.range(of: #"^(19|20)\d{2}$"#, options: .regularExpression) != nil {
                if let year, String(year) != word { return false }
            } else if word.range(of: #"^(s\d{1,2}(e\d{1,3})?|\d{1,2}x\d{1,3})$"#, options: .regularExpression) == nil {
                return false
            }
        }
        return true
    }
}
