import Foundation

/// What the player of a screen decodes. iPhone and Apple TV send it with the
/// playback session request (cargo#433). An older client sends nothing, and
/// the resident then keeps the rules it had before: only H.264 video is
/// copied, and AC3 or EAC3 in an MP4 goes through HLS.
public struct CargoPlaybackCapabilities: Codable, Equatable, Sendable {
    /// HEVC Main (8-bit) in hardware.
    public var hevc: Bool
    /// HEVC Main 10 (10-bit, HDR10). Counts only together with `hevc`.
    public var hevcMain10: Bool
    /// AC3 and EAC3 audio: decoded by the player or passed to the receiver.
    public var dolbyDigital: Bool

    public init(hevc: Bool = false, hevcMain10: Bool = false, dolbyDigital: Bool = false) {
        self.hevc = hevc
        self.hevcMain10 = hevcMain10
        self.dolbyDigital = dolbyDigital
    }

    /// A key that a newer client does not send reads as false.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hevc = try container.decodeIfPresent(Bool.self, forKey: .hevc) ?? false
        hevcMain10 = try container.decodeIfPresent(Bool.self, forKey: .hevcMain10) ?? false
        dolbyDigital = try container.decodeIfPresent(Bool.self, forKey: .dolbyDigital) ?? false
    }

    /// A current iPhone or Apple TV 4K. `cargoctl playback check` uses it, so the
    /// check shows the mode a screen gets.
    public static let appleDevice = CargoPlaybackCapabilities(hevc: true, hevcMain10: true, dolbyDigital: true)
}

/// The codec facts of one file that decide how the resident serves it.
/// The resident fills it from `ffprobe` (first video and first audio stream).
public struct CargoMediaFacts: Equatable, Sendable {
    /// Lowercased file extension, like `mkv` or `mp4`.
    public var container: String
    /// ffprobe `codec_name`, like `h264` or `hevc`. Nil when unknown.
    public var videoCodec: String?
    /// The sample entry tag in an MP4, like `hvc1` or `hev1`. Nil outside MP4.
    public var videoCodecTag: String?
    /// Bits per sample of the video. Nil when ffprobe does not say.
    public var videoBitDepth: Int?
    /// The Dolby Vision profile, when the stream has a Dolby Vision record.
    public var dolbyVisionProfile: Int?
    public var audioCodec: String?
    public var audioChannels: Int?

    public init(
        container: String,
        videoCodec: String? = nil,
        videoCodecTag: String? = nil,
        videoBitDepth: Int? = nil,
        dolbyVisionProfile: Int? = nil,
        audioCodec: String? = nil,
        audioChannels: Int? = nil
    ) {
        self.container = container.lowercased()
        self.videoCodec = videoCodec?.lowercased()
        self.videoCodecTag = videoCodecTag?.lowercased()
        self.videoBitDepth = videoBitDepth
        self.dolbyVisionProfile = dolbyVisionProfile
        self.audioCodec = audioCodec?.lowercased()
        self.audioChannels = audioChannels
    }
}

/// How the resident serves the video of one session.
public enum CargoStreamVideoPlan: String, Codable, Equatable, Sendable {
    /// The file as it is, with byte ranges.
    case direct
    /// H.264 copied into MPEG-TS HLS segments.
    case copyTS = "copy-ts"
    /// HEVC copied into fragmented MP4 HLS segments, tagged `hvc1`.
    /// AVPlayer does not play HEVC from MPEG-TS.
    case copyFMP4 = "copy-fmp4"
    /// Re-encoded to H.264.
    case transcode
}

/// How the resident serves the audio of one session. For `copyTS` and
/// `transcode` the resident path has its own rule, so the plan leaves it out.
public enum CargoStreamAudioPlan: String, Codable, Equatable, Sendable {
    case copy
    /// AAC stereo at 192 kbit/s.
    case aac
}

/// The decision for one file and one client.
public struct CargoStreamPlan: Equatable, Sendable {
    public var video: CargoStreamVideoPlan
    /// Set for `direct` and `copyFMP4`.
    public var audio: CargoStreamAudioPlan?

    public init(video: CargoStreamVideoPlan, audio: CargoStreamAudioPlan? = nil) {
        self.video = video
        self.audio = audio
    }

    /// Containers AVPlayer opens itself.
    public static let nativeContainers: Set<String> = ["mp4", "m4v", "mov"]

    /// Picks how the resident serves a file to a client.
    ///
    /// - `capabilities` nil is an older client: the rules from before cargo#433.
    /// - `hasSidecarSubtitles`: a sidecar `.srt` or `.vtt` needs HLS.
    /// - `ffmpegAvailable` false: only `direct` can work. The result is nil
    ///   when the file cannot play direct either.
    public static func decide(
        _ facts: CargoMediaFacts,
        capabilities: CargoPlaybackCapabilities?,
        hasSidecarSubtitles: Bool = false,
        ffmpegAvailable: Bool = true
    ) -> CargoStreamPlan? {
        let caps = capabilities ?? CargoPlaybackCapabilities()
        let directOK = playsDirectly(facts, capabilities: caps)
        if directOK && (!hasSidecarSubtitles || !ffmpegAvailable) {
            return CargoStreamPlan(video: .direct, audio: .copy)
        }
        guard ffmpegAvailable else { return nil }
        if facts.videoCodec == "h264" { return CargoStreamPlan(video: .copyTS) }
        if canCopyHEVC(facts, capabilities: caps) {
            return CargoStreamPlan(video: .copyFMP4, audio: fmp4Audio(facts, capabilities: caps))
        }
        return CargoStreamPlan(video: .transcode)
    }

    /// True when AVPlayer plays the file as it is.
    public static func playsDirectly(_ facts: CargoMediaFacts, capabilities: CargoPlaybackCapabilities) -> Bool {
        guard nativeContainers.contains(facts.container) else { return false }
        let videoOK: Bool
        switch facts.videoCodec {
        case nil, "h264": videoOK = true
        // AVPlayer plays HEVC from MP4 only with the `hvc1` tag.
        case "hevc": videoOK = facts.videoCodecTag == "hvc1" && canCopyHEVC(facts, capabilities: capabilities)
        default: videoOK = false
        }
        let audioOK: Bool
        switch facts.audioCodec {
        case nil, "aac", "mp3": audioOK = true
        case "ac3", "eac3": audioOK = capabilities.dolbyDigital
        default: audioOK = false
        }
        return videoOK && audioOK
    }

    /// True when the client decodes the HEVC video of the file as it is.
    /// Unknown bit depth counts as 10-bit. Dolby Vision profile 5 has no
    /// HDR10 or SDR base layer, so a copy tagged `hvc1` shows wrong colors.
    public static func canCopyHEVC(_ facts: CargoMediaFacts, capabilities: CargoPlaybackCapabilities) -> Bool {
        guard facts.videoCodec == "hevc", capabilities.hevc, facts.dolbyVisionProfile != 5 else { return false }
        if let depth = facts.videoBitDepth, depth <= 8 { return true }
        return capabilities.hevcMain10
    }

    /// The audio of a fragmented MP4 copy. AAC is copied when it is stereo or
    /// mono. AC3 and EAC3 are copied when the client takes Dolby Digital.
    /// Everything else becomes AAC stereo.
    static func fmp4Audio(_ facts: CargoMediaFacts, capabilities: CargoPlaybackCapabilities) -> CargoStreamAudioPlan {
        switch facts.audioCodec {
        case nil: return .copy
        case "aac": return (facts.audioChannels ?? 2) <= 2 ? .copy : .aac
        case "ac3", "eac3": return capabilities.dolbyDigital ? .copy : .aac
        default: return .aac
        }
    }
}
