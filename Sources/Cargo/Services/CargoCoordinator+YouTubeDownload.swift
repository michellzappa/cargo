import CargoRemoteKit
import Foundation

// The YouTube download queue (#245). One job runs at a time. A job writes into a hidden folder in the staging
// folder, and moves into the YouTube shelf only after yt-dlp ends with success. A failed job leaves nothing in
// the shelf and removes its staging files.
extension CargoCoordinator {
    enum YouTubeDownloadError: LocalizedError, Equatable {
        case invalidID
        case toolsMissing(String)
        case noShelf
        case alreadyInLibrary(String)
        case alreadyRunning

        var errorDescription: String? {
            switch self {
            case .invalidID: "That is not a YouTube video ID or link."
            case .toolsMissing(let command): "Cargo needs yt-dlp, deno and ffmpeg to download from YouTube. Run: \(command)"
            case .noShelf: "Cargo has no YouTube shelf. Add a shelf with the media type video in Settings."
            case .alreadyInLibrary(let title): "\(title) is already in the library."
            case .alreadyRunning: "This video is already in the download queue."
            }
        }
    }

    nonisolated static let youtubeInterruptedMessage = "Cargo quit during the download"
    nonisolated static let youtubeJobHistoryLimit = 50

    nonisolated static func youtubeJobID(_ videoID: String) -> String { CargoDownloadJob.youtubeJobID(videoID) }

    /// Queues one video for download. The job runs when the earlier jobs end.
    @discardableResult
    func getYouTubeVideo(id videoID: String, title: String? = nil) throws -> CargoDownloadJob {
        guard CargoYouTubeLink.isValidID(videoID) else { throw YouTubeDownloadError.invalidID }
        let missing = CargoYouTubeTools.quickStatus(keySet: true).missingTools
        guard missing.isEmpty else { throw YouTubeDownloadError.toolsMissing("brew install " + missing.joined(separator: " ")) }
        guard CargoShelf.youtubeDownloadShelf(in: state.settings.shelves) != nil else { throw YouTubeDownloadError.noShelf }
        guard libraryRootURL() != nil else { throw SettingsError.libraryRootMissing }
        if let held = state.libraryItems.first(where: { $0.videoID == videoID }) {
            throw YouTubeDownloadError.alreadyInLibrary(held.title)
        }
        let jobID = Self.youtubeJobID(videoID)
        if let existing = state.youtubeJobs.first(where: { $0.id == jobID }),
           existing.state == .queued || existing.state == .running {
            throw YouTubeDownloadError.alreadyRunning
        }
        let job = CargoDownloadJob(id: jobID, sourceID: "youtube", title: title ?? videoID, state: .queued, progress: 0)
        state.youtubeJobs.removeAll { $0.id == jobID }
        state.youtubeJobs.insert(job, at: 0)
        if state.youtubeJobs.count > Self.youtubeJobHistoryLimit {
            state.youtubeJobs = Array(state.youtubeJobs.prefix(Self.youtubeJobHistoryLimit))
        }
        persistQuietly()
        youtubeQueue.append(videoID)
        startYouTubeWorker()
        return job
    }

    /// The jobs of the YouTube downloader, newest first.
    var youtubeJobs: [CargoDownloadJob] { state.youtubeJobs }

    /// A job that was queued or running when Cargo quit cannot continue. It becomes failed, and its staging
    /// folder goes. This runs once at start. It reads the saved library path and never resolves the bookmark,
    /// so a volume that is not mounted yet does not stick.
    func failInterruptedYouTubeJobs() {
        var changed = false
        for index in state.youtubeJobs.indices where [.queued, .running].contains(state.youtubeJobs[index].state) {
            let job = state.youtubeJobs[index]
            state.youtubeJobs[index] = CargoDownloadJob(
                id: job.id, sourceID: job.sourceID, title: job.title, state: .failed, progress: nil,
                error: Self.youtubeInterruptedMessage
            )
            changed = true
        }
        guard changed else { return }
        if let path = state.settings.libraryRootPath {
            let staging = URL(fileURLWithPath: path, isDirectory: true)
                .appendingPathComponent(state.settings.stagingDirectoryName, isDirectory: true)
            let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? []
            for name in leftovers where name.hasPrefix(Self.youtubeStagingPrefix) {
                try? FileManager.default.removeItem(at: staging.appendingPathComponent(name))
            }
        }
        persistQuietly()
    }

    // MARK: - Worker

    /// A hidden folder name, so the inbox scan skips it.
    private nonisolated static let youtubeStagingPrefix = ".cargo-youtube-"

    private func startYouTubeWorker() {
        guard youtubeWorker == nil else { return }
        youtubeWorker = Task { [weak self] in
            while let self, !self.youtubeQueue.isEmpty {
                let videoID = self.youtubeQueue.removeFirst()
                await self.runYouTubeJob(videoID: videoID)
            }
            self?.youtubeWorker = nil
        }
    }

    private func replaceYouTubeJob(_ jobID: String, _ change: (CargoDownloadJob) -> CargoDownloadJob) {
        guard let index = state.youtubeJobs.firstIndex(where: { $0.id == jobID }) else { return }
        state.youtubeJobs[index] = change(state.youtubeJobs[index])
    }

    private func setYouTubeProgress(_ jobID: String, _ fraction: Double) {
        replaceYouTubeJob(jobID) { job in
            guard job.state == .running else { return job }
            return CargoDownloadJob(
                id: job.id, sourceID: job.sourceID, title: job.title, state: .running, progress: fraction
            )
        }
    }

    private func failYouTubeJob(_ jobID: String, _ failure: YouTubeFailure) {
        var title = jobID
        replaceYouTubeJob(jobID) { job in
            title = job.title
            return CargoDownloadJob(
                id: job.id, sourceID: job.sourceID, title: job.title, state: .failed, progress: nil, error: failure.message
            )
        }
        persistQuietly()
        recordHistory(kind: .failure, title: "YouTube download failed", detail: "\(title): \(failure.message)")
        if failure.needsUpgrade, state.settings.notificationsEnabled {
            onYouTubeNotice?("YouTube download failed", "\(title): yt-dlp may be out of date. Run brew upgrade yt-dlp.")
        }
    }

    private func runYouTubeJob(videoID: String) async {
        let jobID = Self.youtubeJobID(videoID)
        func directory(of path: String) -> String { URL(fileURLWithPath: path).deletingLastPathComponent().path }
        guard let ytDlp = CargoYouTubeTools.path(of: "yt-dlp"),
              let ffmpeg = CargoYouTubeTools.path(of: "ffmpeg"),
              let deno = CargoYouTubeTools.path(of: "deno") else {
            failYouTubeJob(jobID, YouTubeFailure(
                message: "Cargo cannot find yt-dlp, deno and ffmpeg. Run: brew install yt-dlp deno ffmpeg", needsUpgrade: false
            ))
            return
        }
        guard let root = libraryRootURL(), let shelf = CargoShelf.youtubeDownloadShelf(in: state.settings.shelves) else {
            failYouTubeJob(jobID, YouTubeFailure(
                message: "Cargo has no library folder or no YouTube shelf.", needsUpgrade: false
            ))
            return
        }
        let accessing = root.startAccessingSecurityScopedResource()
        defer { if accessing { root.stopAccessingSecurityScopedResource() } }
        let staging = root.appendingPathComponent(state.settings.stagingDirectoryName, isDirectory: true)
            .appendingPathComponent(Self.youtubeStagingPrefix + videoID, isDirectory: true)
        replaceYouTubeJob(jobID) { job in
            CargoDownloadJob(id: job.id, sourceID: job.sourceID, title: job.title, state: .running, progress: 0)
        }
        let environment = YouTubeDownloadRules.environment(
            denoDirectory: directory(of: deno), ffmpegDirectory: directory(of: ffmpeg)
        )
        do {
            let infoRun = try await YouTubeProcess.run(
                executable: ytDlp, arguments: YouTubeDownloadRules.infoArguments(videoID: videoID),
                environment: environment, keepOutput: true
            )
            guard infoRun.status == 0 else { throw YouTubeDownloadRules.failure(errorOutput: infoRun.errorOutput) }
            guard let info = try? YouTubeVideoInfo.decode(infoRun.output), info.id == videoID else {
                throw YouTubeFailure(message: "yt-dlp returned video data that Cargo cannot read. \(YouTubeDownloadRules.upgradeHint)", needsUpgrade: true)
            }
            if let refusal = YouTubeDownloadRules.refusal(for: info) {
                throw YouTubeFailure(message: refusal, needsUpgrade: false)
            }
            replaceYouTubeJob(jobID) { job in
                CargoDownloadJob(id: job.id, sourceID: job.sourceID, title: info.title, state: .running, progress: job.progress)
            }
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            let tracker = YouTubeProgressTracker { [weak self] fraction in
                Task { @MainActor in self?.setYouTubeProgress(jobID, fraction) }
            }
            let run = try await YouTubeProcess.run(
                executable: ytDlp,
                arguments: YouTubeDownloadRules.downloadArguments(
                    videoID: videoID, directory: staging, ffmpegDirectory: directory(of: ffmpeg),
                    captionLanguages: YouTubeDownloadRules.captionLanguages(fromSetting: state.settings.subtitleLanguage)
                ),
                environment: environment,
                onLine: { tracker.feed($0) }
            )
            guard run.status == 0 else { throw YouTubeDownloadRules.failure(errorOutput: run.errorOutput) }
            let placed = try YouTubeShelfWriter.place(info: info, staging: staging, root: root, folder: shelf.folderName)
            // The sponsor segments go in a sidecar. The video file stays whole (#308).
            _ = await sponsorSegments(videoID: videoID, videoFile: placed)
            try? FileManager.default.removeItem(at: staging)
            replaceYouTubeJob(jobID) { job in
                CargoDownloadJob(id: job.id, sourceID: job.sourceID, title: job.title, state: .done, progress: 1)
            }
            persistQuietly()
            recordHistory(kind: .success, title: "YouTube video downloaded", detail: "\(info.title) · \(info.channelName)")
            await scanLibrary()
        } catch let failure as YouTubeFailure {
            try? FileManager.default.removeItem(at: staging)
            failYouTubeJob(jobID, failure)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            failYouTubeJob(jobID, YouTubeFailure(message: error.localizedDescription, needsUpgrade: false))
        }
    }
}
