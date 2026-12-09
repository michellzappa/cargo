import Foundation

// Seek previews (cargo#497): the frames that the Apple TV and iPhone scrubbers
// show while a person seeks. The resident makes one small H.264 rendition of a
// Library file, one key frame every `interval` seconds, in one MPEG-TS file.
// The master playlist names it with `#EXT-X-I-FRAME-STREAM-INF`, and
// `AVPlayerViewController` reads it with no player code. These are the pure
// rules: frame size, ffmpeg arguments, frame byte ranges and playlist text.

/// One frame of the preview file: its byte range in the MPEG-TS file.
public struct CargoSeekPreviewFrame: Codable, Equatable, Sendable {
    public let offset: Int
    public let length: Int

    public init(offset: Int, length: Int) {
        self.offset = offset
        self.length = length
    }
}

/// The index of one finished preview file. The resident keeps it next to the file.
public struct CargoSeekPreviewIndex: Codable, Equatable, Sendable {
    /// Seconds between two frames.
    public let interval: Double
    /// The length of the source, so the last frame lasts to the end.
    public let durationSeconds: Double
    public let width: Int
    public let height: Int
    public let frames: [CargoSeekPreviewFrame]

    public init(interval: Double, durationSeconds: Double, width: Int, height: Int, frames: [CargoSeekPreviewFrame]) {
        self.interval = interval
        self.durationSeconds = durationSeconds
        self.width = width
        self.height = height
        self.frames = frames
    }

    /// The peak bit rate of one frame over its interval, for `BANDWIDTH`.
    public var peakBandwidth: Int {
        let largest = frames.map(\.length).max() ?? 0
        return max(1, Int((Double(largest * 8) / max(interval, 1)).rounded(.up)))
    }

    /// The mean bit rate over the whole file, for `AVERAGE-BANDWIDTH`.
    public var averageBandwidth: Int {
        let total = frames.reduce(0) { $0 + $1.length }
        let seconds = max(durationSeconds, interval)
        return max(1, Int((Double(total * 8) / seconds).rounded(.up)))
    }
}

/// What `cargoctl previews make` answers for one file.
public enum CargoSeekPreviewState: String, Codable, Sendable {
    /// The previews exist. The next play shows them.
    case ready
    /// The file waits in the queue. The job runs when no stream plays.
    case queued
    /// The job makes this file now.
    case making
    /// No library folder, the volume is not mounted, or the Mac has no ffmpeg.
    case unavailable
}

/// The answer of `POST /v1/playback/previews` for one file.
public struct CargoSeekPreviewResult: Codable, Equatable, Sendable {
    public let state: CargoSeekPreviewState
    /// The library path of the file.
    public let path: String
    public let reason: String?

    public init(state: CargoSeekPreviewState, path: String, reason: String? = nil) {
        self.state = state
        self.path = path
        self.reason = reason
    }
}

/// The body of `POST /v1/playback/previews`: one movie or episode.
public struct CargoSeekPreviewRequest: Codable, Equatable, Sendable {
    public static let path = "/v1/playback/previews"

    public let libraryItemID: String
    public let season: Int?
    public let episode: Int?

    public init(libraryItemID: String, season: Int? = nil, episode: Int? = nil) {
        self.libraryItemID = libraryItemID
        self.season = season
        self.episode = episode
    }
}

/// What `cargoctl previews status` shows: the job and its queue.
public struct CargoSeekPreviewStatus: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable {
        /// No file waits.
        case idle
        /// A file is in the making.
        case making
        /// A stream plays. The job continues when every stream has ended.
        case waiting
        /// The Mac has no ffmpeg.
        case unavailable
    }

    public var phase: Phase
    /// The library paths that wait, in order.
    public var queued: [String]
    /// The library path of the file in the making.
    public var current: String?
    /// Files made since Cargo started.
    public var made: Int
    /// Files that ffmpeg could not read since Cargo started.
    public var failed: Int
    public var lastError: String?

    public init(
        phase: Phase, queued: [String] = [], current: String? = nil,
        made: Int = 0, failed: Int = 0, lastError: String? = nil
    ) {
        self.phase = phase
        self.queued = queued
        self.current = current
        self.made = made
        self.failed = failed
        self.lastError = lastError
    }
}

public enum CargoSeekPreviewPlan {
    /// Seconds between two preview frames.
    public static let interval = 10.0
    /// The width of a preview frame in pixels.
    public static let width = 320
    /// Main profile, level 3.0: what libx264 writes with the arguments below.
    public static let codec = "avc1.4d401e"
    /// The URI of the I-frame playlist, under the stream route.
    public static let playlistName = "previews.m3u8"
    /// The URI of the one MPEG-TS file that holds every frame.
    public static let mediaName = "previews.ts"

    /// The frame height for `width`: the source aspect, rounded to an even
    /// number. 16:9 when the probe gives no size.
    public static func height(sourceWidth: Int?, sourceHeight: Int?) -> Int {
        guard let sourceWidth, let sourceHeight, sourceWidth > 0, sourceHeight > 0 else { return 180 }
        let exact = Double(width) * Double(sourceHeight) / Double(sourceWidth)
        let even = Int((exact / 2).rounded()) * 2
        return min(max(even, 2), 2048)
    }

    /// The ffmpeg arguments that make the preview file.
    ///
    /// - `-skip_frame nokey` decodes only the key frames of the source, so a
    ///   film takes seconds, not a full decode. `fps` then keeps one frame per
    ///   `interval`: the last key frame at or before each time.
    /// - `-g 1` makes every frame a key frame, so each frame is an I-frame.
    /// - `-output_ts_offset` adds the same constant as the VOD segments
    ///   (`timestampOffsetSeconds`), so frame N has the source time N x interval
    ///   on the same clock as the main stream.
    public static func ffmpegArguments(
        source: String, output: String, height: Int, timestampOffsetSeconds: Double
    ) -> [String] {
        [
            "-hide_banner", "-loglevel", "error", "-nostdin", "-y",
            "-skip_frame", "nokey",
            "-i", source,
            "-map", "0:v:0", "-an", "-sn", "-dn",
            "-vf", "fps=1/\(Int(interval)),scale=\(width):\(height),format=yuv420p",
            "-c:v", "libx264", "-preset", "veryfast", "-crf", "28",
            "-profile:v", "main", "-level:v", "3.0",
            "-g", "1", "-keyint_min", "1", "-sc_threshold", "0", "-bf", "0",
            "-output_ts_offset", String(format: "%.6f", timestampOffsetSeconds),
            "-muxdelay", "0", "-muxpreload", "0",
            "-f", "mpegts", output
        ]
    }

    /// The byte range of each frame in an MPEG-TS file with one video stream.
    ///
    /// A frame starts at its first packet after the packets of the frame
    /// before. ffmpeg writes SDT, PAT and PMT before each frame (the frames
    /// are seconds apart), so each range carries its own program tables and
    /// the ranges cover the whole file. Nil when the data is not whole
    /// 188-byte packets, a packet has no sync byte, or no frame starts.
    public static func frameRanges(in data: Data) -> [CargoSeekPreviewFrame]? {
        let packetSize = 188
        guard !data.isEmpty, data.count % packetSize == 0 else { return nil }
        let bytes = [UInt8](data)
        var videoPID: Int?
        var starts: [Int] = []
        var rangeStart = 0
        var previousWasVideo = false
        var offset = 0
        while offset < bytes.count {
            guard bytes[offset] == 0x47 else { return nil }
            let pid = (Int(bytes[offset + 1] & 0x1F) << 8) | Int(bytes[offset + 2])
            let unitStart = bytes[offset + 1] & 0x40 != 0
            if videoPID == nil, unitStart, Self.startsVideoPES(bytes, packet: offset) {
                videoPID = pid
            }
            let isVideo = pid == videoPID
            if !isVideo, previousWasVideo {
                // The tables after one frame open the range of the next.
                rangeStart = offset
            }
            if isVideo, unitStart {
                starts.append(previousWasVideo ? offset : rangeStart)
            }
            previousWasVideo = isVideo
            offset += packetSize
        }
        guard !starts.isEmpty else { return nil }
        return starts.enumerated().map { index, start in
            let end = index + 1 < starts.count ? starts[index + 1] : bytes.count
            return CargoSeekPreviewFrame(offset: start, length: end - start)
        }
    }

    /// True when the payload of the packet opens a PES packet of a video stream (stream ID 0xE0 to 0xEF).
    private static func startsVideoPES(_ bytes: [UInt8], packet: Int) -> Bool {
        let control = (bytes[packet + 3] >> 4) & 0x3
        var payload = packet + 4
        if control == 0x2 || control == 0 { return false }
        if control == 0x3 { payload += 1 + Int(bytes[packet + 4]) }
        guard payload + 4 <= packet + 188 else { return false }
        return bytes[payload] == 0 && bytes[payload + 1] == 0 && bytes[payload + 2] == 1
            && (0xE0...0xEF).contains(bytes[payload + 3])
    }

    /// The I-frame playlist. Each frame lasts `interval` seconds, the last
    /// one to the end of the source. `mediaURI` is the URI of the MPEG-TS file.
    public static func playlist(_ index: CargoSeekPreviewIndex, mediaURI: String) -> String {
        var lines = [
            "#EXTM3U",
            "#EXT-X-VERSION:4",
            "#EXT-X-TARGETDURATION:\(targetDuration(index))",
            "#EXT-X-MEDIA-SEQUENCE:0",
            "#EXT-X-PLAYLIST-TYPE:VOD",
            "#EXT-X-I-FRAMES-ONLY"
        ]
        for (position, frame) in index.frames.enumerated() {
            lines.append("#EXTINF:\(String(format: "%.3f", frameDuration(index, at: position))),")
            lines.append("#EXT-X-BYTERANGE:\(frame.length)@\(frame.offset)")
            lines.append(mediaURI)
        }
        lines.append("#EXT-X-ENDLIST")
        return lines.joined(separator: "\n") + "\n"
    }

    /// The seconds frame `position` lasts. The last frame lasts to the end of
    /// the source, at least a tenth of a second.
    public static func frameDuration(_ index: CargoSeekPreviewIndex, at position: Int) -> Double {
        guard position == index.frames.count - 1 else { return index.interval }
        let rest = index.durationSeconds - Double(position) * index.interval
        return max(rest, 0.1)
    }

    static func targetDuration(_ index: CargoSeekPreviewIndex) -> Int {
        let longest = (0..<index.frames.count).map { frameDuration(index, at: $0) }.max() ?? index.interval
        return max(1, Int(longest.rounded(.up)))
    }

    /// The master playlist line that names the I-frame playlist.
    public static func streamInfLine(_ index: CargoSeekPreviewIndex, uri: String) -> String {
        "#EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=\(index.peakBandwidth),AVERAGE-BANDWIDTH=\(index.averageBandwidth),"
            + "RESOLUTION=\(index.width)x\(index.height),CODECS=\"\(codec)\",URI=\"\(uri)\""
    }
}
