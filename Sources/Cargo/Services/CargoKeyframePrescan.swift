import CargoRemoteKit
import Foundation
import OSLog

// Scans the key frames of library files before anyone plays them.
//
// A file whose H.264 video Cargo copies into HLS (MKV and the like) needs a
// key-frame index for a seekable first play (`CargoVODHLS`). The index comes
// from the container (`CargoContainerIndex`). A file without a usable one needs
// a full ffprobe scan, which reads every byte, and the first play waits only
// `CargoVODHLS.scanBudget`. This pass fills the index cache in the background:
// after each library scan, newest titles first, one file at a time. It skips a
// file with a cached index and a file that does not need one. It waits while
// a stream plays, so the scan never competes with playback for the disk.

/// What `cargoctl status` shows under `keyframeScan`.
struct CargoKeyframePrescanProgress: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable {
        /// No file waits.
        case idle
        /// A file is in the scan.
        case scanning
        /// A stream plays. The pass continues when it stops.
        case waiting
        /// The Mac has no ffprobe.
        case unavailable
    }

    var phase: Phase
    /// Files that wait in this pass, the current file included.
    var remaining: Int
    /// Files that the pass scanned since Cargo started.
    var scanned: Int
    /// Files that already had an index.
    var cached: Int
    /// Files that need no index: direct play, or video that Cargo transcodes.
    var skipped: Int
    /// Files that ffprobe could not read.
    var failed: Int
    /// The library path of the file in the scan.
    var current: String?
    var lastPassFinishedAt: Date?
}

actor CargoKeyframePrescan {
    static let shared = CargoKeyframePrescan()

    /// One library file to look at.
    struct File: Sendable {
        /// Relative to the library root. The progress shows it.
        let path: String
        let url: URL
    }

    /// How long the pass waits before it looks at the streams again.
    static let waitWhileStreaming: Duration = .seconds(30)
    /// A scan for the pass has no budget of its own. This only ends a stuck scan.
    static let scanBudget: TimeInterval = 3 * 3600

    private struct Stamp: Equatable {
        let size: Int64
        let mtime: Double
        /// A sidecar subtitle turns a direct file into HLS, so a new one is a change.
        let hasSidecar: Bool
    }

    private let logger = Logger(subsystem: "app.cargo.Cargo", category: "vod-hls")
    private let vodHLS: CargoVODHLS
    private let mediaEngine: TheaterMediaEngine
    private var queue: [File] = []
    private var queuedPaths: Set<String> = []
    /// Files that are done in this run of Cargo: indexed, or need no index.
    private var settled: [String: Stamp] = [:]
    private var worker: Task<Void, Never>?
    private var root: URL?
    private var isBusy: @Sendable () -> Bool = { false }
    private var progressValue = CargoKeyframePrescanProgress(
        phase: .idle, remaining: 0, scanned: 0, cached: 0, skipped: 0, failed: 0
    )

    init(vodHLS: CargoVODHLS = .shared, mediaEngine: TheaterMediaEngine = .shared) {
        self.vodHLS = vodHLS
        self.mediaEngine = mediaEngine
    }

    /// The pass waits while this returns true. The app passes "a stream plays".
    func setBusyCheck(_ check: @escaping @Sendable () -> Bool) {
        isBusy = check
    }

    func progress() -> CargoKeyframePrescanProgress {
        var value = progressValue
        if TheaterMediaEngine.ffprobePath() == nil { value.phase = .unavailable }
        return value
    }

    /// Adds the files of one library scan, newest title first. They go before
    /// the files that already wait. A file in the queue or settled in this run
    /// is not added again.
    /// `root` is the library root, opened for each file.
    func enqueue(_ files: [File], root: URL) {
        guard TheaterMediaEngine.ffprobePath() != nil else { return }
        self.root = root
        let accessing = root.startAccessingSecurityScopedResource()
        defer { if accessing { root.stopAccessingSecurityScopedResource() } }
        var fresh: [File] = []
        for file in files where !queuedPaths.contains(file.url.path) {
            // A file with no size or date is gone. Leave it to the next scan.
            guard let stamp = Self.stamp(of: file.url) else { continue }
            if settled[file.url.path] == stamp { continue }
            fresh.append(file)
            queuedPaths.insert(file.url.path)
        }
        // A file that is new since the last scan was just organized. It goes
        // before the rest of the pass across the library.
        queue = fresh + queue
        progressValue.remaining = queue.count + (progressValue.current == nil ? 0 : 1)
        guard worker == nil, !queue.isEmpty else { return }
        worker = Task(priority: .background) { [weak self] in
            await self?.run()
        }
    }

    private func run() async {
        while !queue.isEmpty {
            while isBusy() {
                progressValue.phase = .waiting
                try? await Task.sleep(for: Self.waitWhileStreaming)
            }
            let file = queue.removeFirst()
            progressValue.phase = .scanning
            progressValue.current = file.path
            queuedPaths.remove(file.url.path)
            await process(file)
            progressValue.current = nil
            progressValue.remaining = queue.count
        }
        progressValue.phase = .idle
        progressValue.lastPassFinishedAt = Date()
        worker = nil
    }

    private func process(_ file: File) async {
        let accessing = root?.startAccessingSecurityScopedResource() ?? false
        defer { if accessing { root?.stopAccessingSecurityScopedResource() } }

        guard let stamp = Self.stamp(of: file.url), let ffprobe = TheaterMediaEngine.ffprobePath() else {
            progressValue.failed += 1
            return
        }
        if await vodHLS.hasCachedIndex(for: file.url) {
            settled[file.url.path] = stamp
            progressValue.cached += 1
            return
        }
        let probe = await mediaEngine.probe(fileURL: file.url)
        guard CargoVODPlanner.needsKeyframeIndex(
            pathExtension: file.url.pathExtension, probe: probe, hasSidecarSubtitles: stamp.hasSidecar
        ) else {
            settled[file.url.path] = stamp
            progressValue.skipped += 1
            return
        }
        let started = Date()
        switch await vodHLS.backgroundScan(for: file.url, ffprobe: ffprobe, shouldStop: isBusy) {
        case .indexed:
            settled[file.url.path] = stamp
            progressValue.scanned += 1
            logger.info("pre-scanned key frames of \(file.path, privacy: .public) in \(Date().timeIntervalSince(started), privacy: .public) s")
        case .stopped:
            // A stream started. Put the file back at the front; the pass waits, then scans it again.
            queue.insert(file, at: 0)
            queuedPaths.insert(file.url.path)
            logger.info("stopped the key-frame pre-scan of \(file.path, privacy: .public): a stream started")
        case .failed:
            // Settle a failed file too, so the next library scan does not try it
            // again. A changed file has a new stamp and gets a new try.
            settled[file.url.path] = stamp
            progressValue.failed += 1
            logger.error("key-frame pre-scan failed for \(file.path, privacy: .public)")
        }
    }

    private static func stamp(of url: URL) -> Stamp? {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        guard let size = values?.fileSize, let modified = values?.contentModificationDate else { return nil }
        // Only a container that can play direct depends on its sidecars.
        let hasSidecar = CargoStreamPlan.nativeContainers.contains(url.pathExtension.lowercased())
            && !TheaterMediaEngine.discoverSidecarSubtitles(for: url).isEmpty
        return Stamp(size: Int64(size), mtime: modified.timeIntervalSince1970, hasSidecar: hasSidecar)
    }
}
