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
        }
    }

    /// True while the resident still moves the title.
    public var isInProgress: Bool {
        switch self {
        case .unconfirmed, .sentToPutIO, .downloading, .copying, .needsReview: true
        case .none, .failed, .ready: false
        }
    }
}

extension CargoRemoteSnapshot {
    /// The stage of one title. Order: Library, Inbox and copy jobs, Put.io transfers, Watchlist progress.
    public func stage(
        title: String, year: Int?, imdbID: String?, mediaType: CargoIMDbLiteMediaType, libraryItemID: String? = nil
    ) -> CargoTitleStage {
        Self.stage(
            title: title, year: year, imdbID: imdbID, mediaType: mediaType, libraryItemID: libraryItemID,
            library: library, syncJobs: syncJobs, transfers: transfers, watchlist: watchlist
        )
    }

    /// The same rule on plain lists, so the resident can run it without a snapshot.
    public static func stage(
        title: String, year: Int?, imdbID: String?, mediaType: CargoIMDbLiteMediaType, libraryItemID: String? = nil,
        library: [CargoRemoteLibraryItem], syncJobs: [CargoRemoteSyncJob], transfers: [CargoRemoteTransfer],
        watchlist: [CargoRemoteWatchlistItem]
    ) -> CargoTitleStage {
        if let libraryItemID, library.contains(where: { $0.id == libraryItemID }) {
            return .ready(libraryItemID: libraryItemID)
        }
        if let item = library.first(where: { Self.libraryItem($0, isTitle: title, year: year, mediaType: mediaType) }) {
            return .ready(libraryItemID: item.id)
        }
        func matches(_ name: String, _ display: String?) -> Bool {
            CargoTitleStageMatcher.matches(releaseName: name, displayName: display, title: title, year: year)
        }
        let jobs = syncJobs.filter { matches($0.name, $0.displayName) }.sorted { $0.updatedAt > $1.updatedAt }
        if let job = jobs.first(where: { $0.status != .completed }) {
            switch job.status {
            case .queued: return .copying(progress: nil)
            case .downloading, .importing: return .copying(progress: job.progress)
            case .needsReview: return .needsReview
            case .failed: return .failed(message: job.errorMessage)
            case .completed: break
            }
        }
        let transfers = transfers.filter { matches($0.name, $0.displayName) }.sorted { $0.updatedAt > $1.updatedAt }
        if let transfer = transfers.first {
            switch transfer.status {
            case .waiting, .unknown: return .sentToPutIO
            case .downloading: return .downloading(progress: transfer.progress)
            case .seeding, .completed: return .copying(progress: nil)
            case .failed: return .failed(message: nil)
            case .cancelled: break
            }
        }
        if let imdbID, let progress = watchlist.first(where: { $0.id == imdbID })?.progress {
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

    private static func libraryItem(
        _ item: CargoRemoteLibraryItem, isTitle title: String, year: Int?, mediaType: CargoIMDbLiteMediaType
    ) -> Bool {
        guard CargoTitleStageMatcher.words(item.title) == CargoTitleStageMatcher.words(title) else { return false }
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
    static func words(_ value: String) -> [String] {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
    }

    static func matches(releaseName: String, displayName: String?, title: String, year: Int?) -> Bool {
        let cleaned = displayName ?? CargoRemoteMediaTitle.clean(releaseName)
        let head = cleaned.components(separatedBy: " · ")[0]
        let wanted = words(title)
        let have = words(head)
        guard !wanted.isEmpty, have.count >= wanted.count, Array(have.prefix(wanted.count)) == wanted else { return false }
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
