import CargoRemoteKit
import CryptoKit
import Foundation
import OSLog

// On-demand VOD HLS for files whose video is copied: H.264 into MPEG-TS, and
// HEVC into fragmented MP4 for a client that decodes HEVC (cargo#433).
//
// The resident reads the video keyframes once, from the container index
// (`CargoContainerIndex`) or, when the file has none it can use, from an
// ffprobe scan of every packet. The keyframes give the segment
// layout for `CargoHLSPlan`, so the stream has one finished playlist like
// the transcoded streams. Each segment is made with ffmpeg when the
// player asks for it. AVPlayer sees a finite stream with an exact duration
// and can seek.

/// The keyframe index of one file. It is cached on disk.
struct CargoVODIndex: Codable, Equatable, Sendable {
    let path: String
    let size: Int64
    let mtime: Double
    let packetCount: Int
    let keyframes: [CargoVODKeyframe]
}

/// Pure functions: segment grouping, cache keys, scan parsing, ffmpeg arguments.
enum CargoVODPlanner {
    static let targetSegmentSeconds = 6.0
    static let minimumSegmentSeconds = 2.0
    /// Constant added to every source timestamp in the TS output. It keeps
    /// all DTS values positive. The WebVTT `X-TIMESTAMP-MAP` uses it too.
    static let timestampOffsetSeconds = 1.0
    static var timestampOffsetPTS: Int64 { Int64(timestampOffsetSeconds * 90_000) }

    /// Group keyframes into segments of about `target` seconds.
    /// A segment ends at the keyframe nearest to `target` seconds after its
    /// start. No segment is shorter than `minimum`. A last segment shorter than `minimum` joins
    /// the one before it. Durations sum to `totalDuration`.
    static func segments(
        keyframes: [CargoVODKeyframe],
        totalDuration: Double,
        target: Double = targetSegmentSeconds,
        minimum: Double = minimumSegmentSeconds
    ) -> [CargoHLSPlan.Segment] {
        guard totalDuration > 0 else { return [] }
        // Keep keyframes that rise strictly and lie inside the file.
        var usable: [CargoVODKeyframe] = []
        for keyframe in keyframes where keyframe.pts >= 0 && keyframe.pts < totalDuration {
            if let last = usable.last {
                if keyframe.pts <= last.pts { continue }
                if let packet = keyframe.packet, let previous = last.packet, packet <= previous { continue }
            }
            usable.append(keyframe)
        }
        guard let first = usable.first else { return [] }

        // Cut at the keyframe nearest to `target` seconds after the segment start.
        var cuts: [CargoVODKeyframe] = [first]
        var previous: CargoVODKeyframe?
        var position = 1
        while position < usable.count {
            let keyframe = usable[position]
            let start = cuts[cuts.count - 1].pts
            let distance = keyframe.pts - start
            if distance >= target {
                if let earlier = previous,
                   earlier.pts - start >= minimum,
                   target - (earlier.pts - start) < distance - target {
                    cuts.append(earlier)
                    previous = nil
                    continue
                }
                cuts.append(keyframe)
                previous = nil
            } else {
                previous = keyframe
            }
            position += 1
        }
        if cuts.count > 1, totalDuration - cuts[cuts.count - 1].pts < minimum {
            cuts.removeLast()
        }

        var result: [CargoHLSPlan.Segment] = []
        for (i, cut) in cuts.enumerated() {
            let start = i == 0 ? 0 : cut.pts
            let isLast = i == cuts.count - 1
            let endPlaylist = isLast ? totalDuration : cuts[i + 1].pts
            var segment = CargoHLSPlan.Segment(
                start: start,
                length: endPlaylist - start,
                seekTime: cut.pts,
                mediaLength: endPlaylist - cut.pts,
                packetCount: nil
            )
            if !isLast {
                let next = cuts[i + 1]
                if let from = cut.packet, let to = next.packet {
                    segment.packetCount = to - from
                } else {
                    segment.blocks = CargoHLSPlan.BlockSpan(from: cut, to: next)
                }
            }
            result.append(segment)
        }
        return result
    }

    /// The source times where `segments` cuts a file that has these keyframes.
    static func cutTimes(_ keyframes: [CargoVODKeyframe]) -> [Double] {
        segments(keyframes: keyframes, totalDuration: .greatestFiniteMagnitude).map(\.seekTime)
    }

    /// True when the first play of the file uses the key-frame index: Cargo
    /// copies its video into HLS for an older client (H.264) or for a current
    /// iPhone or Apple TV (H.264, HEVC and Dolby Vision). A native file with sidecar
    /// subtitles also goes through HLS. The caller says whether the
    /// file has sidecar subtitles (cargo#196).
    static func needsKeyframeIndex(
        pathExtension: String, probe: TheaterMediaProbe, hasSidecarSubtitles: Bool = false
    ) -> Bool {
        let facts = probe.mediaFacts(pathExtension: pathExtension)
        let clients: [CargoPlaybackCapabilities?] = [nil, .appleDevice]
        return clients.contains { capabilities in
            let video = CargoStreamPlan.decide(
                facts, capabilities: capabilities, hasSidecarSubtitles: hasSidecarSubtitles
            )?.video
            return video == .copyTS || video == .copyFMP4 || video == .copyDolbyVision
        }
    }

    /// The `-movflags` of a fragmented MP4 segment. Each run writes the same
    /// `ftyp` and `moov`, so one init segment serves every segment.
    /// - `frag_discont` with `negative_cts_offsets` keeps the source time in
    ///   `tfdt`: the first key frame of segment N starts at its source time
    ///   plus `timestampOffsetSeconds`, like the MPEG-TS segments.
    /// - `delay_moov` lets the muxer read the first AC3 or EAC3 frame first.
    /// - `skip_trailer` drops the `mfra` box at the end.
    static let fmp4MovFlags =
        "frag_keyframe+empty_moov+default_base_moof+delay_moov+skip_trailer+frag_discont+negative_cts_offsets"

    /// Cache key from the path, size and modification time.
    static func cacheKey(path: String, size: Int64, mtime: Double) -> String {
        let text = "\(path)|\(size)|\(Int64((mtime * 1000).rounded()))"
        return SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Parse `ffprobe -show_entries packet=pts_time,flags -of csv=p=0` output.
    static func parseScan(_ text: String) -> (keyframes: [CargoVODKeyframe], packetCount: Int) {
        var keyframes: [CargoVODKeyframe] = []
        var packets = 0
        text.enumerateLines { line, _ in
            guard !line.isEmpty else { return }
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            let flags = fields.count > 1 ? fields[1] : ""
            if flags.contains("K"), !flags.contains("D"), let pts = Double(fields[0]) {
                keyframes.append(CargoVODKeyframe(pts: pts, packet: packets))
            }
            packets += 1
        }
        return (keyframes, packets)
    }

    /// Audio codecs that Apple devices play from MPEG-TS without a transcode.
    static func canCopyAudio(codec: String?) -> Bool {
        guard let codec else { return true }
        return ["aac", "ac3", "eac3", "mp3"].contains(codec.lowercased())
    }

    /// True for audio that the mp4 muxer cannot start without a first packet:
    /// it reads the `dac3` or `dec3` box from the first frame (cargo#491).
    static func needsFirstAudioPacket(codec: String?) -> Bool {
        guard let codec else { return false }
        return ["ac3", "eac3"].contains(codec.lowercased())
    }

    /// Tolerance for the audio edge, in seconds. A packet this close to the
    /// end of a segment may fall on either side of the cut.
    /// Up to this much of the first audio can drop: a segment that ends within
    /// the margin after the first packet runs without audio.
    static let lateAudioMargin = 0.1

    /// True when a fragmented MP4 segment ends before the first audio packet.
    /// Its run has no audio track, because the muxer cannot write the movie
    /// header of AC-3 or E-AC-3 audio without a packet (cargo#491).
    static func runsWithoutAudio(segment: CargoHLSPlan.Segment, firstAudioTime: Double?) -> Bool {
        guard let firstAudioTime else { return false }
        return segment.seekTime + segment.mediaLength <= firstAudioTime + lateAudioMargin
    }

    /// The first segment that runs with audio. Its run writes the init
    /// segment. Zero when the audio starts in segment 0 or the time is unknown.
    static func initSegmentIndex(segments: [CargoHLSPlan.Segment], firstAudioTime: Double?) -> Int {
        segments.firstIndex { !runsWithoutAudio(segment: $0, firstAudioTime: firstAudioTime) } ?? 0
    }

    /// Duration of one packet of copied audio. Zero when the audio is transcoded.
    static func audioFrameSeconds(codec: String?, copyAudio: Bool) -> Double {
        guard copyAudio, let codec else { return 0 }
        switch codec.lowercased() {
        case "ac3", "eac3": return 0.032
        case "aac": return 0.0213
        case "mp3": return 0.026
        default: return 0
        }
    }

    /// The ffmpeg arguments that make one segment.
    ///
    /// `CargoSegmentCut` (CargoRemoteKit) sets the edges: video starts on the
    /// keyframe and stops after `packetCount` packets, and copied audio is cut
    /// half a packet before each keyframe, so the end of one segment is the
    /// start of the next and no audio packet is lost or doubled (cargo#483).
    /// The video limit is a bit-stream filter, never `-frames:v`: that flag
    /// stops the output at the end of the last video frame and drops the audio
    /// packet that crosses the edge. `-output_ts_offset` keeps source
    /// timestamps plus `timestampOffsetSeconds`.
    static func ffmpegArguments(
        source: String,
        output: String,
        segment: CargoHLSPlan.Segment,
        copyAudio: Bool,
        audioFrame: Double = 0,
        format: CargoHLSPlan.SegmentFormat = .mpegTS,
        videoTag: String = "hvc1",
        keepsDolbyVision: Bool = false,
        withAudio: Bool = true,
        audioStream: Int = 0
    ) -> [String] {
        let cut = CargoSegmentCut(
            keyframe: segment.seekTime,
            nextKeyframe: segment.packetCount == nil ? nil : segment.seekTime + segment.mediaLength,
            mediaLength: segment.mediaLength,
            videoPackets: segment.packetCount,
            audioFrame: audioFrame
        )
        let seek = cut.seek
        // `-t` counts from `-ss`. The end edge is the start edge of the next segment.
        let length = cut.length
        var videoFilters: [String] = []
        var args = [
            "-hide_banner", "-loglevel", "error", "-y",
            "-ss", String(format: "%.6f", seek),
            "-i", source,
            "-t", String(format: "%.6f", length),
            // Video stays track 1 in every run, so a run with no audio writes
            // fragments that match the init segment of a run with audio.
            "-map", "0:v:0"
        ] + (withAudio ? ["-map", "0:a:\(audioStream)?"] : []) + [
            // An MKV with chapters makes the mp4 muxer write a text track that the video and audio
            // tracks reference (`tref`). AVPlayer rejects such an init segment (CoreMediaErrorDomain
            // -12862, The Bear S03E01). A segment run needs no chapters.
            "-map_chapters", "-1",
            "-c:v", "copy"
        ]
        switch format {
        case .mpegTS:
            // Force the Annex B conversion. The TS muxer adds it only when the
            // first packet does not look like Annex B, and an MP4 sample that
            // opens with a 1-byte NAL (length 00 00 00 01) looks like it. Then
            // the segment has raw length prefixes and no SPS/PPS, and AVPlayer
            // fails with CoreMediaErrorDomain -12971.
            videoFilters.append("h264_mp4toannexb")
        case .fmp4:
            // AVPlayer plays HEVC only with the hvc1 sample entry (dvh1 for
            // Dolby Vision profile 5). This also retags an hev1 or dvhe source.
            args += ["-tag:v", videoTag]
            // The mp4 muxer writes the Dolby Vision record (dvcC, dvvC) only
            // with -strict unofficial. Without it the copy is plain HEVC.
            if keepsDolbyVision {
                args += ["-strict", "unofficial"]
            }
        }
        if let limit = cut.videoLimitFilter {
            videoFilters.append(limit)
        }
        if !videoFilters.isEmpty {
            args += ["-bsf:v", videoFilters.joined(separator: ",")]
        }
        if !withAudio {
            args += ["-an"]
        } else if copyAudio {
            args += ["-c:a", "copy"]
        } else {
            args += ["-c:a", "aac", "-ac", "2", "-b:a", "192k"]
        }
        args += [
            "-copypriorss", "0",
            "-sn", "-dn",
            "-output_ts_offset", String(format: "%.6f", seek + timestampOffsetSeconds)
        ]
        switch format {
        case .mpegTS:
            args += ["-muxdelay", "0", "-muxpreload", "0", "-f", "mpegts"]
        case .fmp4:
            args += [
                "-video_track_timescale", "90000",
                "-use_editlist", "0",
                "-avoid_negative_ts", "disabled",
                "-fflags", "+bitexact",
                "-movflags", fmp4MovFlags,
                "-f", "mp4"
            ]
        }
        args.append(output)
        return args
    }
}

/// Splits the output of one fragmented MP4 run into the init segment
/// (`ftyp` and `moov`) and the media segment (every box from the first `moof`).
enum CargoFMP4 {
    /// The byte offset of the first top-level `moof`. Nil when the file has
    /// no `moov` before it or a box header is broken.
    static func firstFragmentOffset(in data: Data) -> Int? {
        var offset = 0
        var sawMovie = false
        let base = data.startIndex
        while offset + 8 <= data.count {
            let header = data[(base + offset)..<(base + offset + 8)]
            let size32 = header.prefix(4).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            let type = String(decoding: header.suffix(4), as: UTF8.self)
            var size = size32
            if size32 == 1 {
                guard offset + 16 <= data.count else { return nil }
                size = data[(base + offset + 8)..<(base + offset + 16)].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            } else if size32 == 0 {
                size = UInt64(data.count - offset)
            }
            if type == "moof" { return sawMovie ? offset : nil }
            if type == "moov" { sawMovie = true }
            guard size >= 8, size <= UInt64(data.count - offset) else { return nil }
            offset += Int(size)
        }
        return nil
    }

    /// Writes the media part of `run` to `media`, and the init part to
    /// `initSegment` when that file is not there yet and `writesInit` is true.
    /// Returns false when the run is not a fragmented MP4.
    static func split(run: URL, media: URL, initSegment: URL, writesInit: Bool = true) -> Bool {
        guard let data = try? Data(contentsOf: run, options: .alwaysMapped),
              let offset = firstFragmentOffset(in: data) else { return false }
        do {
            if writesInit, !FileManager.default.fileExists(atPath: initSegment.path) {
                try data.prefix(offset).write(to: initSegment, options: .atomic)
            }
            try data.dropFirst(offset).write(to: media, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}

extension TheaterMediaProbe {
    /// The codec facts `CargoStreamPlan` decides on.
    func mediaFacts(pathExtension: String) -> CargoMediaFacts {
        CargoMediaFacts(
            container: pathExtension,
            videoCodec: videoCodec,
            videoCodecTag: videoCodecTag,
            videoBitDepth: videoBitDepth,
            dolbyVisionProfile: dolbyVisionProfile,
            audioCodec: audioCodec,
            audioChannels: audioChannels,
            videoProfile: videoProfile,
            videoLevel: videoLevel,
            videoTransfer: videoTransfer,
            dolbyVisionLevel: dolbyVisionLevel,
            dolbyVisionCompatibility: dolbyVisionCompatibility,
            audioProfile: audioProfile,
            fieldCoded: fieldCoded
        )
    }
}

/// Runs the scan and the on-demand segment jobs.
actor CargoVODHLS {
    static let shared = CargoVODHLS()

    struct Prepared: Sendable {
        let plan: CargoHLSPlan
        let timestampPTS: Int64
    }

    private struct Session {
        let directory: URL
        let source: URL
        let segments: [CargoHLSPlan.Segment]
        let format: CargoHLSPlan.SegmentFormat
        /// The fragmented MP4 sample entry: `hvc1`, or `dvh1` for Dolby Vision profile 5.
        let videoTag: String
        /// True when the fragmented MP4 keeps the Dolby Vision record.
        let keepsDolbyVision: Bool
        let copyAudio: Bool
        let audioFrame: Double
        /// Source time of the first audio packet when it comes after segment 0
        /// and the audio is AC-3 or E-AC-3 in a fragmented MP4. Nil otherwise.
        let firstAudioTime: Double?
        let audioStream: Int
        /// The segment whose run writes `init.mp4`.
        let initIndex: Int
        let ffmpeg: String
        var lastTouched: Date
        var lastDemand: Int
        var running: [Int: Process] = [:]
        var queued: [Int] = []
        var waiters: [Int: [CheckedContinuation<Bool, Never>]] = [:]
    }

    static let maxJobsPerSession = 2
    static let prefetchCount = 2
    static let idleLimit: TimeInterval = 30 * 60
    /// How long session creation waits for a scan before it falls back.
    static let scanBudget: TimeInterval = 40
    /// How long the first-audio probe may run. A timeout counts as "unknown".
    static let audioProbeBudget: TimeInterval = 10

    private let logger = Logger(subsystem: "app.cargo.Cargo", category: "vod-hls")
    /// A fixed index folder (tests). Nil in the app: the index follows the library root.
    private let fixedIndexDirectory: URL?
    private var libraryRoot: URL?
    private var lastUnavailableReason: String?
    private var sessions: [String: Session] = [:]
    private var scans: [String: Task<CargoVODIndex?, Never>] = [:]

    init(indexDirectory: URL? = nil) {
        self.fixedIndexDirectory = indexDirectory
    }

    // MARK: - Index location

    /// `<libraryRoot>/.cargo-cache/vod-index`: one key-frame index for each library video.
    nonisolated static func indexDirectory(inLibrary root: URL) -> URL {
        TheaterMediaEngine.libraryCacheFolder("vod-index", inLibrary: root)
    }

    /// The folder on the internal disk that older builds used.
    nonisolated static var legacyIndexDirectory: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Cargo/vod-index", isDirectory: true)
    }

    /// Deletes the old index folder on the internal disk. The indexes rebuild on the library volume.
    /// Returns the bytes freed, or nil when the folder was not there.
    nonisolated static func removeLegacyIndex() -> Int64? {
        TheaterMediaEngine.removeFolder(legacyIndexDirectory)
    }

    /// The coordinator calls this when it resolves, changes or clears the library root.
    func setLibraryRoot(_ root: URL?) {
        guard root != libraryRoot else { return }
        libraryRoot = root
        lastUnavailableReason = nil
    }

    /// The index folder now. Nil when no library root is set or its volume is not mounted.
    /// Playback then runs without an index, as it does for a file that cannot be scanned.
    /// Cargo never falls back to the internal disk.
    private func currentIndexDirectory() -> URL? {
        if let fixedIndexDirectory { return fixedIndexDirectory }
        guard let libraryRoot else {
            noteIndexUnavailable("no library folder is set")
            return nil
        }
        guard TheaterMediaEngine.libraryFolderIsMounted(libraryRoot) else {
            noteIndexUnavailable("the library folder \(libraryRoot.path) is not mounted")
            return nil
        }
        lastUnavailableReason = nil
        return Self.indexDirectory(inLibrary: libraryRoot)
    }

    /// Logs once for each new reason, so a scan pass does not flood the log.
    private func noteIndexUnavailable(_ reason: String) {
        guard reason != lastUnavailableReason else { return }
        lastUnavailableReason = reason
        logger.error("key-frame index unavailable: \(reason, privacy: .public). Playback runs without an index until the library volume is back.")
    }

    // MARK: - Session

    func owns(token: String) -> Bool { sessions[token] != nil }

    /// Build the plan and make segment 0 (and the init segment of a
    /// fragmented MP4 stream). `copyAudio` nil uses the MPEG-TS rule
    /// (`canCopyAudio`). Returns `nil` when the caller must use the EVENT
    /// HLS path.
    func prepare(
        token: String,
        source: URL,
        durationSeconds: Double?,
        audioCodec: String?,
        format: CargoHLSPlan.SegmentFormat = .mpegTS,
        copyAudio: Bool? = nil,
        videoTag: String = "hvc1",
        keepsDolbyVision: Bool = false,
        audioStream: Int = 0,
        cacheRoot: URL
    ) async -> Prepared? {
        pruneIdle()
        guard let ffmpeg = TheaterMediaEngine.ffmpegPath(),
              let ffprobe = TheaterMediaEngine.ffprobePath(),
              let duration = durationSeconds, duration > 0,
              let index = await index(for: source, ffprobe: ffprobe, budget: Self.scanBudget) else { return nil }

        let segments = CargoVODPlanner.segments(
            keyframes: index.keyframes,
            totalDuration: duration
        )
        guard let plan = CargoHLSPlan(duration: duration, keyframeSegments: segments, segmentFormat: format) else { return nil }

        let directory = cacheRoot
            .appendingPathComponent(token, isDirectory: true)
            .appendingPathComponent("hls-0", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        let copiesAudio = copyAudio ?? CargoVODPlanner.canCopyAudio(codec: audioCodec)
        // AC-3 and E-AC-3 audio that starts after segment 0: the mp4 muxer cannot
        // write the init segment of a run with no audio packet (cargo#491).
        var firstAudioTime: Double?
        if format == .fmp4, copiesAudio, CargoVODPlanner.needsFirstAudioPacket(codec: audioCodec),
           let time = await Self.firstAudioTime(
               source: source, ffprobe: ffprobe, budget: Self.audioProbeBudget, stream: audioStream
           ),
           CargoVODPlanner.runsWithoutAudio(segment: segments[0], firstAudioTime: time) {
            firstAudioTime = time
        }
        let initIndex = CargoVODPlanner.initSegmentIndex(segments: segments, firstAudioTime: firstAudioTime)
        sessions[token] = Session(
            directory: directory,
            source: source,
            segments: segments,
            format: format,
            videoTag: videoTag,
            keepsDolbyVision: keepsDolbyVision,
            copyAudio: copiesAudio,
            audioFrame: CargoVODPlanner.audioFrameSeconds(codec: audioCodec, copyAudio: copiesAudio),
            firstAudioTime: firstAudioTime,
            audioStream: audioStream,
            initIndex: initIndex,
            ffmpeg: ffmpeg,
            lastTouched: Date(),
            lastDemand: 0
        )
        // The init segment comes from the first run with audio.
        if initIndex > 0, await segmentURL(token: token, index: initIndex) == nil {
            release(token: token)
            return nil
        }
        guard await segmentURL(token: token, index: 0) != nil,
              format == .mpegTS || FileManager.default.fileExists(
                atPath: directory.appendingPathComponent(CargoHLSPlan.initSegmentName).path
              ) else {
            release(token: token)
            return nil
        }
        logger.info("VOD HLS ready: \(segments.count, privacy: .public) \(format.rawValue, privacy: .public) segments")
        return Prepared(plan: plan, timestampPTS: CargoVODPlanner.timestampOffsetPTS)
    }

    func release(token: String) {
        guard let session = sessions.removeValue(forKey: token) else { return }
        for process in session.running.values where process.isRunning { process.terminate() }
        for list in session.waiters.values { for waiter in list { waiter.resume(returning: false) } }
    }

    func releaseAll() {
        for token in Array(sessions.keys) { release(token: token) }
    }

    // MARK: - Files

    /// The init segment of a fragmented MP4 session. The first run with audio writes it.
    func initSegmentURL(token: String) async -> URL? {
        guard let session = sessions[token], session.format == .fmp4 else { return nil }
        let url = session.directory.appendingPathComponent(CargoHLSPlan.initSegmentName)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        _ = await segmentURL(token: token, index: session.initIndex)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The segment file. Makes the segment when it is missing.
    func segmentURL(token: String, index: Int) async -> URL? {
        guard var session = sessions[token], index >= 0, index < session.segments.count else { return nil }
        session.lastTouched = Date()
        sessions[token] = session
        let url = session.directory.appendingPathComponent(CargoHLSPlan.segmentName(index, format: session.format))
        let alreadyThere = FileManager.default.fileExists(atPath: url.path)
        noteDemand(token: token, index: index, startPrefetch: alreadyThere)
        if alreadyThere { return url }
        let ok = await produce(token: token, index: index)
        return ok && FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func noteDemand(token: String, index: Int, startPrefetch: Bool) {
        guard var session = sessions[token] else { return }
        let previous = session.lastDemand
        session.lastDemand = index
        // A seek away from the play position drops the queued prefetches.
        if index < previous || index > previous + Self.prefetchCount + 1 {
            session.queued.removeAll()
        }
        sessions[token] = session
        for next in (index + 1)...(index + Self.prefetchCount) where next < session.segments.count {
            enqueue(token: token, index: next, front: false, pump: startPrefetch)
        }
    }

    private func isDone(_ session: Session, _ index: Int) -> Bool {
        let name = CargoHLSPlan.segmentName(index, format: session.format)
        return FileManager.default.fileExists(atPath: session.directory.appendingPathComponent(name).path)
    }

    private func enqueue(token: String, index: Int, front: Bool, pump shouldPump: Bool) {
        guard var session = sessions[token],
              !isDone(session, index),
              session.running[index] == nil,
              !session.queued.contains(index) else { return }
        if front { session.queued.insert(index, at: 0) } else { session.queued.append(index) }
        sessions[token] = session
        if shouldPump { pump(token: token) }
    }

    /// Wait for segment `index`. Returns `false` when the job fails.
    private func produce(token: String, index: Int) async -> Bool {
        guard let session = sessions[token] else { return false }
        if isDone(session, index) { return true }
        return await withCheckedContinuation { continuation in
            guard var current = sessions[token] else {
                continuation.resume(returning: false)
                return
            }
            current.waiters[index, default: []].append(continuation)
            // A demanded segment goes ahead of the prefetches.
            if let position = current.queued.firstIndex(of: index) {
                current.queued.remove(at: position)
            }
            if current.running[index] == nil { current.queued.insert(index, at: 0) }
            sessions[token] = current
            pump(token: token)
        }
    }

    private func pump(token: String) {
        while let session = sessions[token],
              session.running.count < Self.maxJobsPerSession,
              let index = session.queued.first {
            var updated = session
            updated.queued.removeFirst()
            if isDone(updated, index) {
                sessions[token] = updated
                finish(token: token, index: index, success: true)
                continue
            }
            let segment = updated.segments[index]
            let process = Process()
            process.executableURL = URL(fileURLWithPath: updated.ffmpeg)
            let format = updated.format
            let name = CargoHLSPlan.segmentName(index, format: format)
            let finalURL = updated.directory.appendingPathComponent(name)
            let tempURL = updated.directory.appendingPathComponent(name + ".part")
            let initURL = updated.directory.appendingPathComponent(CargoHLSPlan.initSegmentName)
            let withAudio = !CargoVODPlanner.runsWithoutAudio(segment: segment, firstAudioTime: updated.firstAudioTime)
            let source = updated.source
            let arguments: @Sendable (CargoHLSPlan.Segment) -> [String] = { [session = updated] segment in
                CargoVODPlanner.ffmpegArguments(
                    source: source.path,
                    output: tempURL.path,
                    segment: segment,
                    copyAudio: session.copyAudio,
                    audioFrame: session.audioFrame,
                    format: format,
                    videoTag: session.videoTag,
                    keepsDolbyVision: session.keepsDolbyVision,
                    withAudio: withAudio,
                    audioStream: session.audioStream
                )
            }
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { [weak self] finished in
                var ok = finished.terminationStatus == 0
                    && ((try? FileManager.default.attributesOfItem(atPath: tempURL.path)[.size] as? Int) ?? 0) > 0
                if ok, format == .fmp4 {
                    // One run gives ftyp+moov+moof+mdat: keep the moov once as the init segment.
                    try? FileManager.default.removeItem(at: finalURL)
                    ok = CargoFMP4.split(run: tempURL, media: finalURL, initSegment: initURL, writesInit: withAudio)
                    try? FileManager.default.removeItem(at: tempURL)
                } else if ok {
                    try? FileManager.default.removeItem(at: finalURL)
                    try? FileManager.default.moveItem(at: tempURL, to: finalURL)
                } else {
                    try? FileManager.default.removeItem(at: tempURL)
                }
                Task { await self?.finish(token: token, index: index, success: ok) }
            }
            // The job holds its slot from here, also while its packets are counted.
            updated.running[index] = process
            sessions[token] = updated
            guard let span = segment.blocks else {
                process.arguments = arguments(segment)
                launch(process, token: token, index: index)
                continue
            }
            Task.detached(priority: .userInitiated) { [weak self] in
                var counted = segment
                counted.packetCount = CargoContainerIndex.packetCount(in: source, from: span.from, to: span.to)
                await self?.launch(counted.packetCount == nil ? nil : arguments(counted), token: token, index: index)
            }
        }
    }

    /// Starts a job whose packets are now counted. The session may be gone.
    private func launch(_ arguments: [String]?, token: String, index: Int) {
        guard let process = sessions[token]?.running[index] else { return }
        guard let arguments else {
            logger.error("VOD segment \(index, privacy: .public): the Matroska blocks do not match the Cues")
            finish(token: token, index: index, success: false)
            return
        }
        process.arguments = arguments
        launch(process, token: token, index: index)
    }

    private func launch(_ process: Process, token: String, index: Int) {
        do {
            try process.run()
        } catch {
            logger.error("VOD ffmpeg failed to start: \(error.localizedDescription, privacy: .public)")
            finish(token: token, index: index, success: false)
        }
    }

    private func finish(token: String, index: Int, success: Bool) {
        guard var session = sessions[token] else { return }
        session.running.removeValue(forKey: index)
        let waiters = session.waiters.removeValue(forKey: index) ?? []
        sessions[token] = session
        for waiter in waiters { waiter.resume(returning: success) }
        pump(token: token)
    }

    private func pruneIdle() {
        let cutoff = Date().addingTimeInterval(-Self.idleLimit)
        for (token, session) in sessions where session.lastTouched < cutoff {
            release(token: token)
        }
    }

    /// Source time of the first audio packet, or nil when ffprobe cannot read it.
    /// The probe runs off the actor and ends its ffprobe after `budget` seconds.
    nonisolated static func firstAudioTime(
        source: URL, ffprobe: String, budget: TimeInterval, stream: Int = 0
    ) async -> Double? {
        await Task.detached(priority: .utility) {
            probeFirstAudioTime(source: source, ffprobe: ffprobe, budget: budget, stream: stream)
        }.value
    }

    private nonisolated static func probeFirstAudioTime(
        source: URL, ffprobe: String, budget: TimeInterval, stream: Int
    ) -> Double? {
        let process = Process()
        let stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: ffprobe)
        process.arguments = [
            "-v", "error",
            "-select_streams", "a:\(stream)",
            "-read_intervals", "%+#1",
            "-show_entries", "packet=pts_time",
            "-of", "csv=p=0",
            source.path
        ]
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let running = process
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + budget) {
                if running.isRunning { running.terminate() }
            }
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0, let text = String(data: data, encoding: .utf8) else { return nil }
            return text.split(separator: "\n").lazy.compactMap { Double($0.split(separator: ",")[0]) }.first
        } catch {
            return nil
        }
    }

    // MARK: - Keyframe index

    /// Load the cached index or scan the file. Waits at most `budget` seconds.
    /// A scan that outlasts the budget keeps running and fills the cache.
    func index(for source: URL, ffprobe: String, budget: TimeInterval) async -> CargoVODIndex? {
        guard let location = cacheLocation(for: source) else { return nil }
        let (key, cacheURL, size, mtime) = (location.key, location.url, location.size, location.mtime)
        let path = source.path

        if let data = try? Data(contentsOf: cacheURL),
           let cached = try? JSONDecoder().decode(CargoVODIndex.self, from: data),
           cached.path == path, cached.size == Int64(size), !cached.keyframes.isEmpty {
            return cached
        }

        let task: Task<CargoVODIndex?, Never>
        if let running = scans[key] {
            task = running
        } else {
            let directory = cacheURL.deletingLastPathComponent()
            task = Task.detached(priority: .utility) {
                let started = Date()
                guard let scanned = Self.scan(source: source, ffprobe: ffprobe, size: Int64(size), mtime: mtime),
                      !scanned.keyframes.isEmpty else { return nil }
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                if let data = try? JSONEncoder().encode(scanned) {
                    try? data.write(to: cacheURL, options: .atomic)
                }
                Self.pruneOldIndexes(in: directory)
                Logger(subsystem: "app.cargo.Cargo", category: "vod-hls")
                    .info("keyframe scan took \(Date().timeIntervalSince(started), privacy: .public) s")
                return scanned
            }
            scans[key] = task
            Task { [weak self] in
                _ = await task.value
                await self?.scanFinished(key: key)
            }
        }
        return await withTaskGroup(of: CargoVODIndex?.self) { group in
            group.addTask { await task.value }
            group.addTask {
                try? await Task.sleep(for: .seconds(budget))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private func scanFinished(key: String) { scans.removeValue(forKey: key) }

    /// A background scan for the pre-scan. It does not join or share the
    /// scans that playback starts, so stopping it never takes an index from a
    /// player. `shouldStop` is checked twice a second; when it returns true,
    /// ffprobe ends and the result is `.stopped`.
    enum BackgroundScan: Sendable { case indexed, stopped, failed }

    func backgroundScan(
        for source: URL, ffprobe: String, shouldStop: @escaping @Sendable () -> Bool
    ) async -> BackgroundScan {
        guard let location = cacheLocation(for: source) else { return .failed }
        let (cacheURL, size, mtime) = (location.url, location.size, location.mtime)
        let directory = cacheURL.deletingLastPathComponent()
        return await Task.detached(priority: .utility) { () -> BackgroundScan in
            let stopped = Watchdog()
            let scanned = Self.scan(source: source, ffprobe: ffprobe, size: Int64(size), mtime: mtime) {
                guard shouldStop() else { return false }
                stopped.finish()
                return true
            }
            if stopped.isDone { return .stopped }
            guard let scanned, !scanned.keyframes.isEmpty else { return .failed }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(scanned) {
                try? data.write(to: cacheURL, options: .atomic)
            }
            return .indexed
        }.value
    }

    /// True when the index cache holds a file for the source as it is now.
    /// The pre-scan uses it to skip a file. It does not read the file.
    func hasCachedIndex(for source: URL) -> Bool {
        guard let location = cacheLocation(for: source) else { return false }
        return FileManager.default.fileExists(atPath: location.url.path)
    }

    private func cacheLocation(for source: URL) -> (key: String, url: URL, size: Int, mtime: Double)? {
        let values = try? source.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        guard let size = values?.fileSize, let modified = values?.contentModificationDate,
              let indexDirectory = currentIndexDirectory() else { return nil }
        let mtime = modified.timeIntervalSince1970
        let key = CargoVODPlanner.cacheKey(path: source.path, size: Int64(size), mtime: mtime)
        return (key, indexDirectory.appendingPathComponent("\(key).json"), size, mtime)
    }

    /// The keyframes of the container index. When the file has none that this
    /// reads, ffprobe reads every video packet (no decode).
    /// `shouldStop`, when given, runs twice a second on a helper thread while
    /// ffprobe reads. True ends ffprobe, and the scan returns nil.
    nonisolated static func scan(
        source: URL, ffprobe: String, size: Int64, mtime: Double, shouldStop: (() -> Bool)? = nil
    ) -> CargoVODIndex? {
        if let native = CargoContainerIndex.read(source, cuts: CargoVODPlanner.cutTimes) {
            return CargoVODIndex(
                path: source.path, size: size, mtime: mtime,
                packetCount: native.packetCount, keyframes: native.keyframes
            )
        }
        let process = Process()
        let stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: ffprobe)
        process.arguments = [
            "-v", "error",
            "-select_streams", "v:0",
            "-show_entries", "packet=pts_time,flags",
            "-of", "csv=p=0",
            source.path
        ]
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let watchdog = shouldStop.map { Self.watch(pid: process.processIdentifier, shouldStop: $0) }
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            watchdog?.finish()
            guard process.terminationStatus == 0, let text = String(data: data, encoding: .utf8) else { return nil }
            let parsed = CargoVODPlanner.parseScan(text)
            return CargoVODIndex(
                path: source.path,
                size: size,
                mtime: mtime,
                packetCount: parsed.packetCount,
                keyframes: parsed.keyframes
            )
        } catch {
            return nil
        }
    }

    /// Ends a process by pid when `shouldStop` returns true. `finish()` stops the watch.
    private final class Watchdog: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        var isDone: Bool { lock.withLock { done } }
        func finish() { lock.withLock { done = true } }
    }

    private nonisolated static func watch(pid: Int32, shouldStop: @escaping () -> Bool) -> Watchdog {
        let watchdog = Watchdog()
        nonisolated(unsafe) let check = shouldStop
        let thread = Thread {
            while !watchdog.isDone {
                if check() {
                    kill(pid, SIGTERM)
                    return
                }
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
        thread.start()
        return watchdog
    }

    private nonisolated static func pruneOldIndexes(in directory: URL) {
        let cutoff = Date().addingTimeInterval(-180 * 24 * 3600)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        for file in files where file.pathExtension == "json" {
            if let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
               date < cutoff {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }
}
