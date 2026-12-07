import Foundation

/// The video a session's HLS segments carry, for the master playlist.
public enum CargoHLSVideoOutput: Equatable, Sendable {
    /// H.264 copied into MPEG-TS (`vod-hls`, `hls`).
    case copyH264
    /// HEVC copied into fragmented MP4 with this sample entry tag.
    /// `dolbyVision` is true when the Dolby Vision record goes with it.
    case copyHEVC(tag: String, dolbyVision: Bool)
    /// Re-encoded to H.264 High, at the source size.
    case transcodeH264(height: Int?)
}

/// The audio a session's HLS segments carry, for the master playlist.
public enum CargoHLSAudioOutput: Equatable, Sendable {
    /// The source audio as it is.
    case copy
    /// AAC-LC stereo at 192 kbit/s.
    case aacStereo
}

/// The `CODECS`, `SUPPLEMENTAL-CODECS` and `VIDEO-RANGE` attributes of the
/// one variant of a master playlist (cargo#441). With them AVPlayer picks the
/// decoder and the dynamic range before it loads a segment.
public struct CargoHLSVariant: Equatable, Sendable {
    /// RFC 6381 codec names, video first. Empty when one of the codecs has
    /// no known name: a wrong `CODECS` stops playback, a missing one does not.
    public var codecs: [String]
    /// The Dolby Vision codec and brand of a profile 8 stream, like
    /// `dvh1.08.06/db1p`. Its base layer is in `codecs`.
    public var supplementalCodecs: String?
    /// `SDR`, `PQ` or `HLG`.
    public var videoRange: String

    public init(codecs: [String], supplementalCodecs: String? = nil, videoRange: String) {
        self.codecs = codecs
        self.supplementalCodecs = supplementalCodecs
        self.videoRange = videoRange
    }

    /// The attributes to add to `#EXT-X-STREAM-INF`, each with a leading comma.
    public var streamInfAttributes: String {
        var text = ""
        if !codecs.isEmpty { text += ",CODECS=\"\(codecs.joined(separator: ","))\"" }
        if let supplementalCodecs { text += ",SUPPLEMENTAL-CODECS=\"\(supplementalCodecs)\"" }
        text += ",VIDEO-RANGE=\(videoRange)"
        return text
    }

    /// The variant of a stream made from `facts`.
    public static func make(_ facts: CargoMediaFacts, video: CargoHLSVideoOutput, audio: CargoHLSAudioOutput) -> CargoHLSVariant {
        var videoCodec: String?
        var supplemental: String?
        var range = videoRange(transfer: facts.videoTransfer)
        switch video {
        case .copyH264:
            videoCodec = h264Codec(profile: facts.videoProfile, level: facts.videoLevel)
        case .copyHEVC(let tag, let keepsDolbyVision):
            let dolby = keepsDolbyVision ? dolbyVision(facts) : nil
            if let dolby {
                range = dolby.videoRange
                if let brand = dolby.brand {
                    // Profile 8: the base layer is the codec, Dolby Vision the supplement.
                    videoCodec = hevcCodec(tag: tag, profile: facts.videoProfile, level: facts.videoLevel)
                    supplemental = "\(dolby.codec)/\(brand)"
                } else {
                    videoCodec = dolby.codec
                }
            } else {
                videoCodec = hevcCodec(tag: tag, profile: facts.videoProfile, level: facts.videoLevel)
            }
        case .transcodeH264(let height):
            // ffmpeg keeps the source color tags, so the range stays the source range.
            videoCodec = h264TranscodeCodec(height: height)
        }

        var codecs: [String] = []
        var known = videoCodec != nil
        if let videoCodec { codecs.append(videoCodec) }
        if facts.audioCodec != nil {
            let audioCodec: String?
            switch audio {
            case .copy: audioCodec = Self.audioCodec(codec: facts.audioCodec, profile: facts.audioProfile)
            case .aacStereo: audioCodec = "mp4a.40.2"
            }
            if let audioCodec { codecs.append(audioCodec) } else { known = false }
        }
        return CargoHLSVariant(codecs: known ? codecs : [], supplementalCodecs: supplemental, videoRange: range)
    }

    // MARK: - Codec names

    /// The Dolby Vision codec name, brand and range of a stream Cargo can copy
    /// with its record. Nil for any other stream: profile 7, an unknown level,
    /// or a profile 8 base layer that is not HDR10, SDR or HLG.
    public static func dolbyVision(_ facts: CargoMediaFacts) -> (codec: String, brand: String?, videoRange: String)? {
        guard facts.videoCodec == "hevc", let profile = facts.dolbyVisionProfile,
              let level = facts.dolbyVisionLevel, (1...13).contains(level) else { return nil }
        let codec = String(format: "dvh1.%02d.%02d", profile, level)
        switch (profile, facts.dolbyVisionCompatibility ?? 0) {
        case (5, _): return (codec, nil, "PQ")
        case (8, 1): return (codec, "db1p", "PQ")
        case (8, 2): return (codec, "db2g", "SDR")
        case (8, 4): return (codec, "db4h", "HLG")
        default: return nil
        }
    }

    /// `SDR`, `PQ` or `HLG` from the ffprobe `color_transfer`.
    static func videoRange(transfer: String?) -> String {
        switch transfer {
        case "smpte2084": return "PQ"
        case "arib-std-b67": return "HLG"
        default: return "SDR"
        }
    }

    /// `avc1.PPCCLL` from the ffprobe profile name and level. Nil when either is unknown.
    static func h264Codec(profile: String?, level: Int?) -> String? {
        let profiles: [String: String] = [
            "constrained baseline": "42E0",
            "baseline": "4200",
            "main": "4D40",
            "extended": "5800",
            "high": "6400",
            "high 10": "6E00",
            "high 4:2:2": "7A00",
            "high 4:4:4 predictive": "F400"
        ]
        guard let profile, let code = profiles[profile.lowercased()],
              let level, (9...62).contains(level) else { return nil }
        return "avc1.\(code)\(String(format: "%02X", level))"
    }

    /// The H.264 High stream that the transcode writes. ffmpeg picks the level
    /// from the frame size and rate, so the name gives the highest level for
    /// the size: 3.1 to 720p, 4.2 to 1080p, 5.2 above.
    static func h264TranscodeCodec(height: Int?) -> String {
        guard let height else { return "avc1.640034" }
        if height <= 720 { return "avc1.64001F" }
        if height <= 1080 { return "avc1.64002A" }
        return "avc1.640034"
    }

    /// `hvc1.P.C.LNNN.B0` from the ffprobe profile name and level (Main tier).
    /// Nil when either is unknown or the profile is not Main or Main 10.
    static func hevcCodec(tag: String, profile: String?, level: Int?) -> String? {
        let codes: [String: String] = ["main": "1.6", "main 10": "2.4"]
        guard let profile, let code = codes[profile.lowercased()],
              let level, level > 0 else { return nil }
        return "\(tag).\(code).L\(level).B0"
    }

    /// The name of copied audio. Nil for a codec without a name here.
    static func audioCodec(codec: String?, profile: String?) -> String? {
        switch codec {
        case "aac":
            switch profile?.lowercased() {
            case "he-aac": return "mp4a.40.5"
            case "he-aacv2": return "mp4a.40.29"
            default: return "mp4a.40.2"
            }
        case "ac3": return "ac-3"
        case "eac3": return "ec-3"
        case "mp3": return "mp4a.40.34"
        default: return nil
        }
    }
}
