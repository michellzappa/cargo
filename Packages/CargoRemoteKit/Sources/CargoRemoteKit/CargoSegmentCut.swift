import Foundation

/// Where one HLS segment with copied video starts and stops in the source
/// file (cargo#483). Pure: `CargoVODPlanner.ffmpegArguments` turns it into
/// `-ss`, `-t` and the video packet limit.
///
/// The video runs from the segment's key frame up to the next key frame.
/// Copied audio packets cross that edge, so the audio edge lies half an audio
/// packet before each key frame: a packet whose start lies before the edge
/// goes to the earlier segment, every other packet to the later one. The end
/// edge of a segment is the start edge of the next one, so no audio packet is
/// lost or doubled at a join.
///
/// - Each edge sits on a half millisecond. Matroska keeps whole milliseconds,
///   so no packet starts exactly on an edge, and ffmpeg's rounding to the
///   stream time base puts a packet on the same side in both segments.
/// - The video stops after `videoPacketLimit` packets through the `noise`
///   bit-stream filter, not through `-frames:v`. `-frames:v` makes ffmpeg
///   stop the output in its sync queue at the end of the last video frame,
///   which drops every audio packet that ends after the next key frame. About
///   every second join then lost one audio packet (21 ms of AAC, 32 ms of AC-3).
public struct CargoSegmentCut: Equatable, Sendable {
    /// The input seek (`-ss`), in seconds of the source.
    public let seek: Double
    /// The output length (`-t`), counted from `seek`.
    public let length: Double
    /// The number of video packets from the key frame to the next key frame.
    /// Nil for the last segment, which runs to the end of the file.
    public let videoPacketLimit: Int?

    /// - Parameters:
    ///   - keyframe: the time of the segment's key frame.
    ///   - nextKeyframe: the time of the next segment's key frame. Nil for the last segment.
    ///   - mediaLength: seconds from `keyframe` to the end of the segment.
    ///   - videoPackets: packets from `keyframe` to `nextKeyframe`, in file order.
    ///   - audioFrame: the length of one copied audio packet. Zero when the audio is encoded.
    public init(keyframe: Double, nextKeyframe: Double?, mediaLength: Double, videoPackets: Int?, audioFrame: Double) {
        let start = Self.edge(before: keyframe, audioFrame: audioFrame)
        seek = start
        if let nextKeyframe {
            length = Self.edge(before: nextKeyframe, audioFrame: audioFrame) - start
        } else {
            // The last segment keeps every audio packet up to the end of the file.
            length = keyframe + mediaLength - start + audioFrame
        }
        videoPacketLimit = nextKeyframe == nil ? nil : videoPackets
    }

    /// The audio edge before a key frame: half an audio packet earlier, down to
    /// the half millisecond. Never before zero. With encoded audio
    /// (`audioFrame` 0) it is the key frame itself, so the decoder trims the
    /// audio to the video.
    public static func edge(before keyframe: Double, audioFrame: Double) -> Double {
        guard audioFrame > 0 else { return max(0, keyframe) }
        let target = keyframe - audioFrame / 2
        guard target > 0.0005 else { return 0 }
        // Whole microseconds first, so binary fractions do not move the floor.
        let micros = (target * 1_000_000).rounded()
        let halfMillis = (micros - 500) / 1000
        return (halfMillis.rounded(.down) * 1000 + 500) / 1_000_000
    }

    /// True when the run can hold a copied audio packet that starts at
    /// `audioStart` or later: the end edge lies after it.
    public func reaches(audioStart: Double) -> Bool {
        seek + length > audioStart
    }

    /// The first run that holds an audio packet when the audio starts at
    /// `audioStart` (cargo#491). Nil when no run reaches it.
    ///
    /// The mp4 muxer cannot write the `moov` of copied AC-3 or E-AC-3 before
    /// it has an audio packet: the `dac3` and `dec3` boxes come from the first
    /// frame. So the fragmented MP4 init segment comes from this run, and
    /// every run before it copies the video only.
    public static func firstRun(reaching audioStart: Double, in cuts: [CargoSegmentCut]) -> Int? {
        cuts.firstIndex { $0.reaches(audioStart: audioStart) }
    }

    /// The bit-stream filter that drops every video packet after the limit.
    /// It has no comma, so it can follow another filter in one `-bsf:v` list.
    public var videoLimitFilter: String? {
        videoPacketLimit.map { "noise=drop=trunc(n/\($0))" }
    }
}
