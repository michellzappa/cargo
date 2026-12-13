import Foundation

/// The numbers and the file filter of the daily subtitle retry (#527). A new episode often
/// has no subtitle when Cargo organizes it, and one appears on OpenSubtitles later.
enum CargoSubtitleRetryPlan {
    /// A file is retried while it was added at most this long ago.
    static let window: TimeInterval = 14 * 86_400
    /// The most files of one run.
    static let cap = 10
    /// The least time between two runs.
    static let interval: TimeInterval = 24 * 3_600

    struct Candidate: Sendable {
        let video: URL
        let added: Date
        let hasSubtitle: Bool
    }

    /// The files of one run: recent, with no subtitle, newest first.
    static func pick(_ candidates: [Candidate], now: Date) -> [URL] {
        candidates
            .filter { !$0.hasSubtitle && now.timeIntervalSince($0.added) <= window }
            .sorted { $0.added > $1.added }
            .prefix(cap)
            .map(\.video)
    }

    /// What the filter needs to know about one file. A file with no date never counts as recent.
    static func candidate(for video: URL) -> Candidate {
        let values = try? video.resourceValues(forKeys: [.addedToDirectoryDateKey, .creationDateKey])
        return Candidate(
            video: video,
            added: values?.addedToDirectoryDate ?? values?.creationDate ?? .distantPast,
            hasSubtitle: SubtitleService.hasSubtitle(video)
        )
    }
}

extension CargoCoordinator {
    /// Searches OpenSubtitles again for recent movie and episode files with no subtitle.
    /// Put.io is not asked: Cargo deletes the remote copy after the download.
    func retryMissingSubtitles() async {
        // The password comes from the Keychain, so it is read last and most cycles never read it.
        let now = Date()
        if let last = lastSubtitleRetryAt, now.timeIntervalSince(last) < CargoSubtitleRetryPlan.interval { return }
        guard state.settings.automaticSubtitlesEnabled,
              watchlistLibraryAvailable == true,
              let root = libraryRootURL(),
              openSubtitlesCredentials.isComplete else { return }
        lastSubtitleRetryAt = now

        let items = state.libraryItems.filter { $0.kind != .video }
        let accessing = root.startAccessingSecurityScopedResource()
        defer { if accessing { root.stopAccessingSecurityScopedResource() } }
        let videos = await Task.detached(priority: .utility) {
            let candidates = items
                .flatMap { CargoCoordinator.videoFiles(of: $0, root: root) }
                .map { CargoSubtitleRetryPlan.candidate(for: $0) }
            return CargoSubtitleRetryPlan.pick(candidates, now: now)
        }.value
        for video in videos {
            await attachSubtitle(to: video, remoteFileID: nil)
        }
    }
}
