import Foundation

// The status registry (cargo#439). Every status word and every badge tone of a list row lives here.
// An app never writes a status word and never picks a badge colour: it reads a `CargoStatusLabel`
// and maps its `tone` to a colour in one place (Mac `StatusBadgeView`, iPhone and Apple TV
// `CargoStatusTone.color`).

/// The meaning of a badge colour. Each app maps a tone to a colour once.
public enum CargoStatusTone: String, CaseIterable, Equatable, Hashable, Sendable {
    /// Nothing happens or nothing needs the person.
    case neutral
    /// Work runs now.
    case info
    /// The work is done.
    case success
    /// Something needs a look, but nothing broke.
    case warning
    /// Something failed.
    case failure
    /// The person needs to act.
    case highlight
}

/// One status word and its tone. Build one only in CargoRemoteKit.
public struct CargoStatusLabel: Equatable, Hashable, Sendable {
    public let text: String
    public let tone: CargoStatusTone

    init(_ text: String, _ tone: CargoStatusTone) {
        self.text = text
        self.tone = tone
    }
}

/// The journey of a file: send, Put.io, download to the Mac, Inbox, Library. One word per step.
public enum CargoPipelineStep: Equatable, Hashable, Sendable {
    /// On the Watchlist. Nothing is sent.
    case wanted
    /// Cargo sent a release, but Put.io did not confirm it yet.
    case unconfirmed
    /// In a queue: Put.io or the Mac has not started.
    case waiting
    /// Put.io fetches the file.
    case transferring(percent: Int?)
    /// Put.io has the file and still seeds it.
    case seeding
    /// Put.io has the file. The Mac did not start the download.
    case available
    /// The Mac downloads the file.
    case downloading(percent: Int?)
    /// The file waits in the Inbox to be organized.
    case inInbox
    /// The title is in the Library.
    case inLibrary
    /// A transfer or a download job finished. A title says In Library instead.
    case completed
    case failed
    case cancelled
    /// The Library volume is not mounted.
    case libraryOffline
    case unknown

    /// Every step, with no percent. Tests and docs read it.
    public static let allSteps: [CargoPipelineStep] = [
        .wanted, .unconfirmed, .waiting, .transferring(percent: nil), .seeding, .available,
        .downloading(percent: nil), .inInbox, .inLibrary, .completed, .failed, .cancelled, .libraryOffline, .unknown
    ]

    public var label: CargoStatusLabel {
        switch self {
        case .wanted: CargoStatusLabel("Wanted", .neutral)
        case .unconfirmed: CargoStatusLabel("Unconfirmed", .warning)
        case .waiting: CargoStatusLabel("Waiting", .neutral)
        case .transferring(let percent): CargoStatusLabel(Self.text("Transferring", percent), .info)
        case .seeding: CargoStatusLabel("Seeding", .info)
        case .available: CargoStatusLabel("Available", .info)
        case .downloading(let percent): CargoStatusLabel(Self.text("Downloading", percent), .info)
        case .inInbox: CargoStatusLabel("In Inbox", .highlight)
        case .inLibrary: CargoStatusLabel("In Library", .success)
        case .completed: CargoStatusLabel("Completed", .success)
        case .failed: CargoStatusLabel("Failed", .failure)
        case .cancelled: CargoStatusLabel("Cancelled", .neutral)
        case .libraryOffline: CargoStatusLabel("Library Offline", .warning)
        case .unknown: CargoStatusLabel("Unknown", .neutral)
        }
    }

    /// The order along the journey, for a sort by status. Steps off the journey sort last.
    public var journeyOrder: Int {
        switch self {
        case .wanted: 0
        case .unconfirmed: 1
        case .waiting: 2
        case .transferring: 3
        case .seeding: 4
        case .available: 5
        case .downloading: 6
        case .inInbox: 7
        case .inLibrary, .completed: 8
        case .failed, .cancelled, .libraryOffline, .unknown: 9
        }
    }

    /// The step with its percent removed. Two steps that differ only in progress are the same step.
    public var withoutPercent: CargoPipelineStep {
        switch self {
        case .transferring: .transferring(percent: nil)
        case .downloading: .downloading(percent: nil)
        default: self
        }
    }

    /// The whole percent of a share from 0 to 1. Nil for nil.
    public static func percent(_ progress: Double?) -> Int? {
        progress.map { Int((min(max($0, 0), 1) * 100).rounded()) }
    }

    private static func text(_ word: String, _ percent: Int?) -> String {
        percent.map { "\(word) \($0)%" } ?? word
    }
}

// MARK: - Words outside the pipeline

extension CargoStatusLabel {
    // Title marks.
    public static let watched = CargoStatusLabel("Watched", .success)
    public static let notInterested = CargoStatusLabel("Not Interested", .neutral)
    /// The one phrase for a title on the Watchlist.
    public static let onWatchlist = CargoStatusLabel("On Watchlist", .info)
    /// A followed series.
    public static let following = CargoStatusLabel("Following", .info)

    // Library rows.
    public static let complete = CargoStatusLabel("Complete", .success)
    public static let incomplete = CargoStatusLabel("Incomplete", .warning)
    /// A Library title with no TMDB match. The Library tab of these titles is Unmatched too.
    public static let unmatched = CargoStatusLabel("Unmatched", .neutral)
    public static let notLookedUp = CargoStatusLabel("Not Looked Up", .neutral)
    public static let residentLibrary = CargoStatusLabel("Resident Library", .neutral)
    /// A viewing history entry whose file left the Library.
    public static let unavailable = CargoStatusLabel("Unavailable", .neutral)

    // Put.io files and the Inbox.
    public static let deleted = CargoStatusLabel("Deleted", .neutral)
    public static let archive = CargoStatusLabel("Archive", .warning)
    public static let extracting = CargoStatusLabel("Extracting", .info)
    /// A file Cargo cannot find any more.
    public static let fileMissing = CargoStatusLabel("File Missing", .failure)
    /// An Inbox file the organizer cannot place. The person picks the destination.
    public static let needsReview = CargoStatusLabel("Needs Review", .warning)

    // Extension jobs.
    public static let running = CargoStatusLabel("Running", .info)
    public static let needsAttention = CargoStatusLabel("Needs Attention", .highlight)

    // Activity history.
    public static let ok = CargoStatusLabel("OK", .success)
    public static let warning = CargoStatusLabel("Warning", .warning)

    // Following and Theater links.
    public static let active = CargoStatusLabel("Active", .success)
    public static let paused = CargoStatusLabel("Paused", .neutral)
    public static let error = CargoStatusLabel("Error", .failure)
    public static let scheduled = CargoStatusLabel("Scheduled", .info)
    public static let waitingForRelease = CargoStatusLabel("Waiting for Release", .warning)
    public static let skipped = CargoStatusLabel("Skipped", .neutral)
    public static let dateNotAnnounced = CargoStatusLabel("Date Not Announced", .neutral)
    public static let ended = CargoStatusLabel("Ended", .neutral)
    public static let scheduleUnavailable = CargoStatusLabel("Schedule Unavailable", .neutral)
    public static let upcoming = CargoStatusLabel("Upcoming", .neutral)
    public static let missing = CargoStatusLabel("Missing", .neutral)
    public static let expired = CargoStatusLabel("Expired", .neutral)
    public static let viewsUsed = CargoStatusLabel("Views Used", .warning)
    public static let revoked = CargoStatusLabel("Revoked", .failure)

    // The episode ledger of a followed series.
    public static let searching = CargoStatusLabel("Searching", .info)
    public static let sentToPutIO = CargoStatusLabel("Sent to Put.io", .info)
    /// Put.io holds the file. The Watchlist tab of these titles is On Put.io too.
    public static let onPutIO = CargoStatusLabel("On Put.io", .info)
    public static let noRelease = CargoStatusLabel("No release", .warning)

    // The library trash queue.
    public static let trashWaitingForShares = CargoStatusLabel("Trash Pending · Theater Shares", .warning)
    public static let trashLibraryUnavailable = CargoStatusLabel("Trash Pending · Library Unavailable", .warning)
    public static let trashBlocked = CargoStatusLabel("Trash Blocked · Item Changed", .warning)
    public static let trashFailed = CargoStatusLabel("Couldn\u{2019}t Move to Trash", .failure)

    /// A YouTube live stream.
    public static let live = CargoStatusLabel(CargoYouTubeResultRow.liveBadgeText, .highlight)

    /// Every fixed word outside the pipeline. Tests read it.
    public static let fixed: [CargoStatusLabel] = [
        .watched, .notInterested, .onWatchlist, .complete, .incomplete, .unmatched, .notLookedUp, .residentLibrary,
        .unavailable, .deleted, .archive, .extracting, .fileMissing, .needsReview, .ok, .warning, .active, .paused,
        .error, .scheduled, .waitingForRelease, .skipped, .dateNotAnnounced, .ended, .scheduleUnavailable,
        .upcoming, .missing, .expired, .viewsUsed, .revoked, .live, .running, .needsAttention, .following,
        .searching, .sentToPutIO, .onPutIO, .noRelease, .trashWaitingForShares, .trashLibraryUnavailable,
        .trashBlocked, .trashFailed, .notSetUp, .connected, .cantReach
    ]

    /// The seeders of a release row: "12 seeders", or No Seeders.
    public static func seeders(_ count: Int64) -> CargoStatusLabel {
        count > 0 ? CargoStatusLabel("\(count) seeders", .success) : CargoStatusLabel("No Seeders", .neutral)
    }

    /// A followed series or feed: Paused, Error after a failed check, else Active.
    public static func following(paused: Bool, lastError: String?) -> CargoStatusLabel {
        if paused { return .paused }
        if lastError?.isEmpty == false { return .error }
        return .active
    }

    /// A Library row note from a kit rule (Leaving Soon, file health): the text comes from that rule.
    static func libraryNote(_ text: String) -> CargoStatusLabel { CargoStatusLabel(text, .warning) }
}

// MARK: - Sources

extension CargoRemoteTransferStatus {
    /// A Put.io transfer. Put.io fetching the file is Transferring.
    public var step: CargoPipelineStep {
        switch self {
        case .waiting: .waiting
        case .downloading: .transferring(percent: nil)
        case .seeding: .seeding
        case .completed: .completed
        case .failed: .failed
        case .cancelled: .cancelled
        case .unknown: .unknown
        }
    }

    public var badge: CargoStatusLabel { step.label }
}

extension CargoRemoteLocalSyncStatus {
    /// A download from Put.io to the Mac. A finished job row says Completed.
    public var step: CargoPipelineStep {
        switch self {
        case .queued: .waiting
        case .downloading, .importing: .downloading(percent: nil)
        case .completed: .completed
        case .needsReview: .inInbox
        case .failed: .failed
        }
    }

    public var badge: CargoStatusLabel { step.label }
}

extension CargoDownloadJobState {
    /// A download source job (YouTube). The same words as a Put.io download to the Mac.
    public func step(progress: Double?) -> CargoPipelineStep {
        switch self {
        case .queued: .waiting
        case .running: .downloading(percent: CargoPipelineStep.percent(progress))
        case .done: .completed
        case .failed: .failed
        }
    }
}

extension CargoDownloadJob {
    public var step: CargoPipelineStep { state.step(progress: state == .running ? progress : nil) }
    /// The badge of a Transfers row. The row shows the percent as a bar, so the badge has no percent.
    public var badge: CargoStatusLabel { state.step(progress: nil).label }
}

extension CargoWatchlistProgress {
    public var step: CargoPipelineStep {
        switch self {
        case .wanted: .wanted
        case .submissionUncertain: .unconfirmed
        case .transferring: .transferring(percent: nil)
        case .available: .available
        case .syncing: .downloading(percent: nil)
        case .inInbox: .inInbox
        case .inLibrary: .inLibrary
        case .libraryOffline: .libraryOffline
        case .failed: .failed
        }
    }

    public var badge: CargoStatusLabel { step.label }

    /// The badge of a Watchlist row. Nil for a title in the Library: the Library mark shows it.
    public var rowBadge: CargoStatusLabel? { self == .inLibrary ? nil : badge }

    /// Every case, in journey order. A count or a sort walks this list.
    public static let journey: [CargoWatchlistProgress] = [
        .wanted, .submissionUncertain, .transferring, .available, .syncing, .inInbox, .inLibrary, .failed, .libraryOffline
    ]

    /// True while Put.io or the Mac holds the file and the Inbox does not have it yet: the On Put.io tab.
    public var isOnPutIO: Bool {
        switch self {
        case .transferring, .available, .syncing: true
        default: false
        }
    }

    /// True while Put.io or the Mac holds the file and the Library does not have it yet.
    public var isOnItsWay: Bool {
        switch self {
        case .transferring, .available, .syncing, .inInbox: true
        case .wanted, .submissionUncertain, .inLibrary, .libraryOffline, .failed: false
        }
    }
}

extension CargoTitleStage {
    /// Nil when nothing is under way, and for an extension job, which is not a pipeline step.
    public var step: CargoPipelineStep? {
        switch self {
        case .none, .externalJob: nil
        case .unconfirmed: .unconfirmed
        case .sentToPutIO: .transferring(percent: nil)
        case .downloading(let progress): .transferring(percent: CargoPipelineStep.percent(progress))
        case .copying(let progress): .downloading(percent: CargoPipelineStep.percent(progress))
        case .needsReview: .inInbox
        case .failed: .failed
        case .ready: .inLibrary
        }
    }

    /// The badge of the stage. An extension job shows its own stage label, else the job state word.
    public var badge: CargoStatusLabel? {
        if case .externalJob(let label, let progress, let state) = self {
            return state.badge(stageLabel: label, progress: progress)
        }
        return step?.label
    }
}

extension CargoExtensionJobState {
    /// The badge of an extension job state.
    public var badge: CargoStatusLabel {
        switch self {
        case .queued, .waiting: CargoPipelineStep.waiting.label
        case .running: .running
        case .attention: .needsAttention
        case .completed: CargoPipelineStep.completed.label
        case .failed: CargoPipelineStep.failed.label
        }
    }

    /// The extension's own stage label with the state tone, else the state word with the percent of a running job.
    public func badge(stageLabel: String?, progress: Double?) -> CargoStatusLabel {
        if let stageLabel, !stageLabel.isEmpty { return CargoStatusLabel(stageLabel, badge.tone) }
        guard self == .running, let percent = CargoPipelineStep.percent(progress) else { return badge }
        return CargoStatusLabel("\(badge.text) \(percent)%", badge.tone)
    }
}

extension CargoYouTubeGetState {
    /// Nil while the video can start: the row shows Get.
    public var step: CargoPipelineStep? {
        switch self {
        case .available: nil
        case .inProgress(let job): job.step
        case .inLibrary: .inLibrary
        }
    }

    public var badge: CargoStatusLabel? { step?.label }
}

extension CargoRemoteTheaterShareStatus {
    public var badge: CargoStatusLabel {
        switch self {
        case .active: .active
        case .expired: .expired
        case .viewLimitReached: .viewsUsed
        case .revoked: .revoked
        case .fileMissing: .fileMissing
        }
    }
}

extension CargoRemoteScheduleStatus {
    public var badge: CargoStatusLabel {
        switch self {
        case .scheduled: .scheduled
        case .waitingForRelease: .waitingForRelease
        case .queued: CargoPipelineStep.transferring(percent: nil).label
        case .downloaded: CargoPipelineStep.completed.label
        case .inLibrary: CargoPipelineStep.inLibrary.label
        case .skipped: .skipped
        case .dateUnknown: .dateNotAnnounced
        case .ended: .ended
        case .unavailable: .scheduleUnavailable
        }
    }
}

extension CargoRemoteSubscriptionSchedule {
    /// A paused series says Paused whatever its episode does.
    public var badge: CargoStatusLabel { paused ? .paused : status.badge }
}

extension CargoRemoteSubscription {
    /// Paused, Error after a failed check, else Active.
    public var badge: CargoStatusLabel { .following(paused: paused, lastError: lastError) }
}

/// Where one episode of a series page stands. Mac and iPhone read it.
public enum CargoEpisodeStatus: Equatable, Sendable {
    case inLibrary, upcoming, skipped, missing

    public init(episode: CargoIMDbLiteEpisode, isOwnedInLibrary: Bool) {
        if episode.libraryItemID != nil || isOwnedInLibrary {
            self = .inLibrary
        } else if !episode.isAired {
            self = .upcoming
        } else if episode.ledgerState == "skipped" {
            self = .skipped
        } else {
            self = .missing
        }
    }

    public var badge: CargoStatusLabel {
        switch self {
        case .inLibrary: CargoPipelineStep.inLibrary.label
        case .upcoming: .upcoming
        case .skipped: .skipped
        case .missing: .missing
        }
    }
}

extension CargoLibraryTrashRequest.Status {
    public var badge: CargoStatusLabel {
        switch self {
        case .waitingForShares: .trashWaitingForShares
        case .libraryUnavailable: .trashLibraryUnavailable
        case .targetChanged: .trashBlocked
        case .failed: .trashFailed
        }
    }
}

extension CargoRemoteEpisodeLedgerState {
    /// The column word of an episode in the ledger of a followed series. A fetched episode is Completed,
    /// like a finished download job.
    public var badge: CargoStatusLabel {
        switch self {
        case .wanted: CargoPipelineStep.wanted.label
        case .searching: .searching
        case .sent: .sentToPutIO
        case .onPutIO: .onPutIO
        case .downloaded: CargoPipelineStep.completed.label
        case .skipped: .skipped
        case .noRelease: .noRelease
        }
    }
}

extension CargoCleanupReport {
    /// The Leaving Soon badge of a list row. Nil outside the window.
    public func badgeLabel(forLibraryItem id: String, now: Date = Date()) -> CargoStatusLabel? {
        badge(forLibraryItem: id, now: now).map(CargoStatusLabel.libraryNote)
    }
}

extension CargoFileHealthReport {
    /// The file health badge of a list row. Nil when the title has no finding.
    public func badgeLabel(forLibraryItem id: String, excluding kind: CargoHealthKind? = nil) -> CargoStatusLabel? {
        badge(forLibraryItem: id, excluding: kind).map(CargoStatusLabel.libraryNote)
    }
}
