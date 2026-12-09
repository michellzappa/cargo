import CargoRemoteKit
import Foundation
import OSLog

// Seek previews (cargo#497): the frames the Apple TV and iPhone scrubbers show
// while a person seeks.
//
// For one Library file, ffmpeg makes a small I-frame-only H.264 rendition (one
// frame every 10 s, 320 px wide) in one MPEG-TS file, and the resident keeps
// the byte range of each frame. The stream route lists it in the master
// playlist with `#EXT-X-I-FRAME-STREAM-INF`; AVPlayerViewController does the
// rest. The rules (frame size, ffmpeg arguments, ranges, playlist text) are
// `CargoSeekPreviewPlan` in CargoRemoteKit.
//
// On demand only: the first play of a file queues it, and so does
// `cargoctl previews make`. The job never runs while a stream plays and stops
// when one starts, like `CargoKeyframePrescan`. The files live in
// `<libraryRoot>/.cargo-cache/seek-previews`, one folder per source file, keyed
// like the key-frame index (path, size, date). With no library root or an
// unmounted volume there are no previews. Cargo never falls back to the
// internal disk.

actor CargoSeekPreviews {
    static let shared = CargoSeekPreviews()

    /// How long the job waits before it looks at the streams again.
    static let waitWhileStreaming: Duration = .seconds(30)
    /// Ends a stuck ffmpeg run. A film takes well under a minute.
    static let makeBudget: TimeInterval = 30 * 60
    /// A folder that nobody played for this long goes at the next made file.
    static let keepDays: Double = 180
    static let indexName = "index.json"
    static let mediaName = "previews.ts"

    /// One file to make.
    private struct Job: Sendable {
        /// Relative to the library root. The status shows it.
        let path: String
        let url: URL
    }

    private enum Outcome: Sendable {
        case made
        case stopped
        case failed(String)
    }

    private let logger = Logger(subsystem: "app.cargo.Cargo", category: "seek-previews")
    private let fixedFolder: URL?
    private var libraryRoot: URL?
    private var lastUnavailableReason: String?
    private var isBusy: @Sendable () -> Bool = { false }
    private var queue: [Job] = []
    private var current: Job?
    private var worker: Task<Void, Never>?
    private var made = 0
    private var failed = 0
    private var lastError: String?
    private var isWaiting = false
    /// Finished indexes by cache key, so a master playlist reads the disk once.
    private var indexes: [String: CargoSeekPreviewIndex] = [:]

    init(folder: URL? = nil) {
        fixedFolder = folder
    }

    /// `<libraryRoot>/.cargo-cache/seek-previews`.
    nonisolated static func folder(inLibrary root: URL) -> URL {
        TheaterMediaEngine.libraryCacheFolder("seek-previews", inLibrary: root)
    }

    /// The path of a file relative to the library root, for the status and the logs.
    nonisolated static func libraryPath(of file: URL, root: URL) -> String {
        let rootPath = root.standardizedFileURL.path
        let filePath = file.standardizedFileURL.path
        guard filePath.hasPrefix(rootPath + "/") else { return file.lastPathComponent }
        return String(filePath.dropFirst(rootPath.count + 1))
    }

    /// The coordinator calls this when it resolves, changes or clears the library root.
    func setLibraryRoot(_ root: URL?) {
        guard root != libraryRoot else { return }
        libraryRoot = root
        lastUnavailableReason = nil
        indexes = [:]
    }

    /// The job waits while this returns true. The app passes "a stream plays".
    func setBusyCheck(_ check: @escaping @Sendable () -> Bool) {
        isBusy = check
    }

    func status() -> CargoSeekPreviewStatus {
        let phase: CargoSeekPreviewStatus.Phase
        if TheaterMediaEngine.ffmpegPath() == nil {
            phase = .unavailable
        } else if current != nil, !isWaiting {
            phase = .making
        } else if current != nil || !queue.isEmpty {
            phase = .waiting
        } else {
            phase = .idle
        }
        let waiting = (current.map { [$0.path] } ?? []) + queue.map(\.path)
        return CargoSeekPreviewStatus(
            phase: phase,
            queued: isWaiting ? waiting : queue.map(\.path),
            current: isWaiting ? nil : current?.path,
            made: made,
            failed: failed,
            lastError: lastError
        )
    }

    // MARK: - Serve

    /// The finished previews of a source file as it is now: the index and the
    /// MPEG-TS file. Nil when there are none, or the file changed since.
    func preview(for source: URL) -> (index: CargoSeekPreviewIndex, media: URL)? {
        guard let location = location(for: source) else { return nil }
        let media = location.folder.appendingPathComponent(Self.mediaName)
        if let index = indexes[location.key] {
            guard FileManager.default.fileExists(atPath: media.path) else {
                indexes[location.key] = nil
                return nil
            }
            return (index, media)
        }
        guard FileManager.default.fileExists(atPath: media.path),
              let data = try? Data(contentsOf: location.folder.appendingPathComponent(Self.indexName)),
              let index = try? JSONDecoder().decode(CargoSeekPreviewIndex.self, from: data),
              !index.frames.isEmpty else { return nil }
        indexes[location.key] = index
        return (index, media)
    }

    // MARK: - Queue

    /// Queues one file, unless its previews exist or it waits already. `path`
    /// is the library path the status shows. The job starts when no stream plays.
    func request(_ source: URL, path: String) -> CargoSeekPreviewResult {
        guard TheaterMediaEngine.ffmpegPath() != nil else {
            return CargoSeekPreviewResult(state: .unavailable, path: path, reason: "The Mac has no ffmpeg.")
        }
        guard location(for: source) != nil else {
            return CargoSeekPreviewResult(
                state: .unavailable, path: path,
                reason: lastUnavailableReason ?? "The media file is missing or the library volume is not mounted."
            )
        }
        if preview(for: source) != nil {
            return CargoSeekPreviewResult(state: .ready, path: path)
        }
        if current?.url == source {
            return CargoSeekPreviewResult(state: isWaiting ? .queued : .making, path: path)
        }
        if !queue.contains(where: { $0.url == source }) {
            queue.append(Job(path: path, url: source))
            logger.info("queued seek previews for \(path, privacy: .public)")
        }
        if worker == nil {
            worker = Task(priority: .background) { [weak self] in
                await self?.run()
            }
        }
        return CargoSeekPreviewResult(state: .queued, path: path)
    }

    private func run() async {
        while !queue.isEmpty {
            let job = queue.removeFirst()
            current = job
            while isBusy() {
                isWaiting = true
                try? await Task.sleep(for: Self.waitWhileStreaming)
            }
            isWaiting = false
            let started = Date()
            switch await make(job) {
            case .made:
                made += 1
                let seconds = String(format: "%.1f", Date().timeIntervalSince(started))
                logger.info("made seek previews for \(job.path, privacy: .public) in \(seconds, privacy: .public) s")
            case .stopped:
                // A stream started. The file goes back to the front; the job waits, then makes it again.
                queue.insert(job, at: 0)
                logger.info("stopped the seek previews of \(job.path, privacy: .public): a stream started")
            case .failed(let reason):
                failed += 1
                lastError = "\(job.path): \(reason)"
                logger.error("seek previews failed for \(job.path, privacy: .public): \(reason, privacy: .public)")
            }
            current = nil
        }
        worker = nil
    }

    // MARK: - Make

    private func make(_ job: Job) async -> Outcome {
        guard let ffmpeg = TheaterMediaEngine.ffmpegPath() else { return .failed("the Mac has no ffmpeg") }
        guard let location = location(for: job.url) else {
            return .failed(lastUnavailableReason ?? "the file is gone")
        }
        if preview(for: job.url) != nil { return .made }
        let probe = await TheaterMediaEngine.shared.probe(fileURL: job.url)
        guard let duration = probe.durationSeconds, duration > 0, probe.videoCodec != nil else {
            return .failed("ffprobe found no video or no length")
        }
        let height = CargoSeekPreviewPlan.height(sourceWidth: probe.width, sourceHeight: probe.height)
        let folder = location.folder
        let part = folder.appendingPathComponent(Self.mediaName + ".part")
        let arguments = CargoSeekPreviewPlan.ffmpegArguments(
            source: job.url.path,
            output: part.path,
            height: height,
            timestampOffsetSeconds: CargoVODPlanner.timestampOffsetSeconds
        )
        let shouldStop = isBusy
        let parent = folder.deletingLastPathComponent()
        let outcome = await Task.detached(priority: .utility) { () -> Outcome in
            let fileManager = FileManager.default
            try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            let run = Self.runFFmpeg(ffmpeg, arguments: arguments, shouldStop: shouldStop)
            if run.stopped {
                try? fileManager.removeItem(at: folder)
                return .stopped
            }
            guard run.status == 0, let data = try? Data(contentsOf: part),
                  let frames = CargoSeekPreviewPlan.frameRanges(in: data) else {
                try? fileManager.removeItem(at: folder)
                return .failed(run.status == 0 ? "ffmpeg wrote no readable frames" : "ffmpeg ended with status \(run.status)")
            }
            let index = CargoSeekPreviewIndex(
                interval: CargoSeekPreviewPlan.interval,
                durationSeconds: duration,
                width: CargoSeekPreviewPlan.width,
                height: height,
                frames: frames
            )
            let media = folder.appendingPathComponent(Self.mediaName)
            do {
                try? fileManager.removeItem(at: media)
                try fileManager.moveItem(at: part, to: media)
                try JSONEncoder().encode(index).write(to: folder.appendingPathComponent(Self.indexName), options: .atomic)
            } catch {
                try? fileManager.removeItem(at: folder)
                return .failed("could not write the cache: \(error.localizedDescription)")
            }
            Self.pruneOld(in: parent, keeping: folder)
            return .made
        }.value
        return outcome
    }

    /// Runs ffmpeg to the end. `shouldStop` runs twice a second; true ends
    /// ffmpeg, and the result says `stopped`.
    private nonisolated static func runFFmpeg(
        _ ffmpeg: String, arguments: [String], shouldStop: @escaping @Sendable () -> Bool
    ) -> (status: Int32, stopped: Bool) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return (-1, false)
        }
        let started = Date()
        var stopped = false
        while process.isRunning {
            if shouldStop() {
                stopped = true
                process.terminate()
                break
            }
            if Date().timeIntervalSince(started) > makeBudget {
                process.terminate()
                break
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        process.waitUntilExit()
        return (process.terminationStatus, stopped)
    }

    /// Removes the folders whose index is older than `keepDays`. A play reads
    /// the index but does not touch it, so an old folder of a title that still
    /// plays is made again after its next play.
    private nonisolated static func pruneOld(in parent: URL, keeping: URL) {
        let cutoff = Date().addingTimeInterval(-keepDays * 86_400)
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: parent, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? []
        for folder in folders where folder.lastPathComponent != keeping.lastPathComponent {
            let index = folder.appendingPathComponent(indexName)
            let date = (try? index.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let date, date < cutoff {
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }

    // MARK: - Location

    /// The cache folder now. Nil when no library root is set or its volume is not mounted.
    private func currentFolder() -> URL? {
        if let fixedFolder { return fixedFolder }
        guard let libraryRoot else {
            noteUnavailable("no library folder is set")
            return nil
        }
        guard TheaterMediaEngine.libraryFolderIsMounted(libraryRoot) else {
            noteUnavailable("the library folder \(libraryRoot.path) is not mounted")
            return nil
        }
        lastUnavailableReason = nil
        return Self.folder(inLibrary: libraryRoot)
    }

    /// Logs once for each new reason.
    private func noteUnavailable(_ reason: String) {
        guard reason != lastUnavailableReason else { return }
        lastUnavailableReason = reason
        logger.error("seek previews unavailable: \(reason, privacy: .public). No previews until the library volume is back.")
    }

    /// The folder of one source file, keyed by path, size and date like the key-frame index.
    private func location(for source: URL) -> (key: String, folder: URL)? {
        let values = try? source.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        guard let size = values?.fileSize, size > 0, let modified = values?.contentModificationDate,
              let root = currentFolder() else { return nil }
        let key = CargoVODPlanner.cacheKey(path: source.path, size: Int64(size), mtime: modified.timeIntervalSince1970)
        return (key, root.appendingPathComponent(key, isDirectory: true))
    }
}
