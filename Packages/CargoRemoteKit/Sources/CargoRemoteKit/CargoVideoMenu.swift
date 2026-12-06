import Foundation

/// What the menu of a downloaded YouTube video needs to know. A video has no TMDB or IMDb identity,
/// so it has no `CargoTitleState`. The snapshot builds this value from the Library item.
public struct CargoVideoMenuState: Equatable, Sendable {
    public var libraryItemID: String
    /// A saved position exists for the file.
    public var canResume: Bool
    public var isKept: Bool
    /// The video is in Leaving Soon, so Keep Forever applies.
    public var canKeep: Bool
    /// The watched log has the video. Only a YouTube video (with a video ID) has a watched state.
    public var isWatched: Bool
    /// The video has a video ID, so Mark Watched applies. A local video has no watched state.
    public var canMarkWatched: Bool

    public init(
        libraryItemID: String, canResume: Bool = false, isKept: Bool = false, canKeep: Bool = false,
        isWatched: Bool = false, canMarkWatched: Bool = false
    ) {
        self.libraryItemID = libraryItemID
        self.canResume = canResume
        self.isKept = isKept
        self.canKeep = canKeep
        self.isWatched = isWatched
        self.canMarkWatched = canMarkWatched
    }
}

/// Where a YouTube search result stands. The result row reads it to show Get, its progress or In Library.
public enum CargoYouTubeGetState: Equatable, Sendable {
    case available
    case inProgress(CargoDownloadJob)
    case inLibrary(libraryItemID: String)

    public var canGet: Bool {
        if case .available = self { return true }
        return false
    }

    /// The button title and the text beside it. Get while the video can start.
    public var label: String {
        switch self {
        case .available: "Get"
        case .inProgress(let job):
            if job.state == .queued {
                "Queued"
            } else if let percent {
                "Getting \(percent)%"
            } else {
                "Getting"
            }
        case .inLibrary: "In Library"
        }
    }

    /// The share of a running download, 0 to 1. Nil while the job waits or the downloader gives no share.
    public var progress: Double? {
        guard case .inProgress(let job) = self, job.state == .running, let value = job.progress else { return nil }
        return min(max(value, 0), 1)
    }

    /// The whole percent of `progress`, for a label.
    public var percent: Int? { progress.map { Int(($0 * 100).rounded()) } }
}

extension CargoRemoteSnapshot {
    /// A video in the Library wins over a job. A failed or finished job leaves Get available.
    public func youtubeGetState(videoID: String) -> CargoYouTubeGetState {
        if let item = library.first(where: { $0.kind == .video && $0.videoID == videoID }) {
            return .inLibrary(libraryItemID: item.id)
        }
        if let job = (downloadJobs ?? []).first(where: { $0.id == CargoDownloadJob.youtubeJobID(videoID) && $0.isInProgress }) {
            return .inProgress(job)
        }
        return .available
    }
}

extension CargoTitleMenu {
    /// Play now on a YouTube search result. It plays through the same action a Library item uses,
    /// with the play ID `youtube:<videoID>`.
    public static let playNow = CargoTitleMenuItem(
        action: .play, title: "Play now", symbolName: "play.fill", isDestructive: false
    )

    /// The sections of a downloaded video: Play or Resume, then Mark Watched, Keep Forever and Trash. A video
    /// has no Open page, no Watchlist, no Not Interested, no Get and no Follow. Every platform renders this
    /// list and runs the actions in `supported`.
    ///
    /// - Mark Watched: only for a YouTube video. A watched video shows Mark Unwatched.
    /// - Keep Forever: only for a video in Leaving Soon, or one that is kept (then Allow Clean-up).
    public static func videoSections(
        for state: CargoVideoMenuState, supported: Set<CargoTitleAction> = Set(CargoTitleAction.allCases)
    ) -> [CargoTitleMenuSection] {
        func item(_ action: CargoTitleAction, _ title: String, _ symbol: String, destructive: Bool = false) -> CargoTitleMenuItem? {
            guard supported.contains(action) else { return nil }
            return CargoTitleMenuItem(action: action, title: title, symbolName: symbol, isDestructive: destructive)
        }
        let primary = [item(.play, state.canResume ? "Resume" : "Play", "play.fill")]
        var more: [CargoTitleMenuItem?] = []
        if state.canMarkWatched {
            more.append(item(.watched, state.isWatched ? "Mark Unwatched" : "Mark Watched",
                             state.isWatched ? "eye.slash" : "checkmark.circle"))
        }
        if state.isKept || state.canKeep {
            more.append(item(.keep, state.isKept ? "Allow Clean-up" : "Keep Forever", state.isKept ? "pin.slash" : "pin"))
        }
        more.append(item(.trash, "Trash", "trash", destructive: true))
        return [
            CargoTitleMenuSection(kind: .primary, title: nil, symbolName: nil, items: primary.compactMap { $0 }),
            CargoTitleMenuSection(kind: .more, title: nil, symbolName: nil, items: more.compactMap { $0 }),
        ].filter { !$0.items.isEmpty }
    }
}

extension CargoRemoteSnapshot {
    /// The menu state of a downloaded video, from the snapshot.
    public func videoMenuState(for item: CargoRemoteLibraryItem, now: Date = Date()) -> CargoVideoMenuState {
        CargoVideoMenuState(
            libraryItemID: item.id,
            canResume: playbackProgress.contains { $0.libraryItemID == item.id && $0.isResumable },
            isKept: item.personalTitle.map { personalCatalog.isKept($0) } ?? false,
            canKeep: libraryCleanup?.canKeep(forLibraryItem: item.id, now: now) ?? false,
            isWatched: item.videoID != nil && item.personalTitle.map { personalCatalog.isWatched($0) } == true,
            canMarkWatched: item.videoID != nil
        )
    }
}

extension CargoRemotePlaybackProgress {
    /// The position is past the first seconds and before the end.
    public var isResumable: Bool {
        guard positionSeconds > 5 else { return false }
        guard let durationSeconds, durationSeconds > 0 else { return true }
        return positionSeconds / durationSeconds < 0.95
    }
}
