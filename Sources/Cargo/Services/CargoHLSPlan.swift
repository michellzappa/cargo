import Foundation

/// The segment layout of an on-the-fly HLS stream that Cargo transcodes.
///
/// ffmpeg writes a growing "event" playlist. AVPlayer treats that as a live
/// stream, so the system player hides the scrub bar and cannot seek past
/// what ffmpeg has written. When Cargo transcodes, it forces a key frame
/// every `segmentSeconds`. Every segment then has a known length, so the
/// resident can publish the whole timeline at once as a finished (VOD)
/// playlist and make the segments on demand.
///
/// A copied stream (H.264 in MKV) has no forced key frames. There the plan
/// comes from a scan of the source key frames (`CargoVODHLS`), so segments
/// have different lengths. The playlist, names and request checks are the
/// same for both layouts.
///
/// Copied HEVC uses fragmented MP4 segments (`.m4s`) with one init segment
/// (`init.mp4`, `EXT-X-MAP`), because AVPlayer does not play HEVC from
/// MPEG-TS (cargo#433). Everything else uses MPEG-TS (`.ts`).
struct CargoHLSPlan: Equatable, Sendable {
    enum SegmentFormat: String, Equatable, Sendable {
        case mpegTS
        case fmp4
    }

    /// The init segment of a fragmented MP4 stream.
    static let initSegmentName = "init.mp4"

    static let segmentSeconds = 4
    /// A tail shorter than this joins the segment before it.
    private static let minimumTail = 1.0

    struct BlockSpan: Equatable, Sendable {
        let from: CargoVODKeyframe
        let to: CargoVODKeyframe
    }

    /// One segment of a key frame layout.
    struct Segment: Equatable, Sendable {
        /// Playlist time of the segment start. Segment 0 starts at 0.
        let start: Double
        /// Playlist length (the `EXTINF` value).
        let length: Double
        /// Source time of the first key frame of the segment.
        let seekTime: Double
        /// Length of the media in the segment, in source seconds.
        let mediaLength: Double
        /// Number of video packets in the segment. `nil` for the last one, and
        /// until `blocks` is counted.
        var packetCount: Int?
        /// The two Matroska key frames around the segment, whose packets are
        /// counted when ffmpeg makes it. `nil` when `packetCount` is known.
        var blocks: BlockSpan? = nil
    }

    let duration: Double
    /// Set for copied video. `nil` means fixed segments of `segmentSeconds`.
    let keyframeSegments: [Segment]?
    let segmentFormat: SegmentFormat

    init?(duration: Double?) {
        guard let duration, duration.isFinite, duration > 0 else { return nil }
        self.duration = duration
        self.keyframeSegments = nil
        self.segmentFormat = .mpegTS
    }

    init?(duration: Double, keyframeSegments: [Segment], segmentFormat: SegmentFormat = .mpegTS) {
        guard duration.isFinite, duration > 0, !keyframeSegments.isEmpty else { return nil }
        self.duration = duration
        self.keyframeSegments = keyframeSegments
        self.segmentFormat = segmentFormat
    }

    var segmentSeconds: Int { Self.segmentSeconds }

    var isKeyframeLayout: Bool { keyframeSegments != nil }

    var count: Int {
        if let keyframeSegments { return keyframeSegments.count }
        let full = Int(duration) / segmentSeconds
        let tail = duration - Double(full * segmentSeconds)
        if full == 0 { return 1 }
        return tail >= Self.minimumTail ? full + 1 : full
    }

    func startTime(of index: Int) -> Double {
        if let keyframeSegments { return keyframeSegments[index].start }
        return Double(index * segmentSeconds)
    }

    func length(of index: Int) -> Double {
        if let keyframeSegments { return keyframeSegments[index].length }
        return index == count - 1 ? duration - startTime(of: index) : Double(segmentSeconds)
    }

    static func segmentName(_ index: Int, format: SegmentFormat = .mpegTS) -> String {
        String(format: format == .fmp4 ? "seg_%05d.m4s" : "seg_%05d.ts", index)
    }

    static func segmentIndex(fromName name: String, format: SegmentFormat = .mpegTS) -> Int? {
        let pattern = format == .fmp4 ? #"^seg_[0-9]{5}\.m4s$"# : #"^seg_[0-9]{5}\.ts$"#
        guard name.range(of: pattern, options: .regularExpression) != nil else { return nil }
        return Int(name.dropFirst(4).prefix(5))
    }

    /// The name of segment `index` in this plan's format.
    func name(ofSegment index: Int) -> String {
        Self.segmentName(index, format: segmentFormat)
    }

    /// The segment index of a name in this plan's format. Nil for any other name.
    func index(ofSegmentName name: String) -> Int? {
        Self.segmentIndex(fromName: name, format: segmentFormat)
    }

    /// True for a media request name: an MPEG-TS or fragmented MP4 segment, or the init segment.
    static func isMediaName(_ name: String) -> Bool {
        name == initSegmentName
            || segmentIndex(fromName: name, format: .mpegTS) != nil
            || segmentIndex(fromName: name, format: .fmp4) != nil
    }

    private var targetDuration: Int {
        Int(ceil((0..<count).map(length(of:)).max() ?? Double(segmentSeconds)))
    }

    /// A finished playlist with every segment. `url` maps a segment name to
    /// the address the client requests.
    func playlist(url: (String) -> String) -> String {
        var lines = [
            "#EXTM3U",
            // EXT-X-MAP outside an I-frame playlist needs version 6 or later.
            segmentFormat == .fmp4 ? "#EXT-X-VERSION:7" : "#EXT-X-VERSION:3",
            "#EXT-X-PLAYLIST-TYPE:VOD",
            "#EXT-X-INDEPENDENT-SEGMENTS",
            "#EXT-X-TARGETDURATION:\(targetDuration)",
            "#EXT-X-MEDIA-SEQUENCE:0"
        ]
        if segmentFormat == .fmp4 {
            lines.append("#EXT-X-MAP:URI=\"\(url(Self.initSegmentName))\"")
        }
        for index in 0..<count {
            lines.append(String(format: "#EXTINF:%.3f,", length(of: index)))
            lines.append(url(name(ofSegment: index)))
        }
        lines.append("#EXT-X-ENDLIST")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Points the segment lines of ffmpeg's own playlist at the resident API.
    /// Used when the plan does not apply (copied video has keyframe-sized
    /// segments, or the duration is unknown).
    static func rewrite(_ original: String, url: (String) -> String) -> String {
        original.components(separatedBy: .newlines).map { line -> String in
            let name = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard segmentIndex(fromName: name) != nil else { return line }
            return url(name)
        }.joined(separator: "\n")
    }
}
