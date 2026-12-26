import Foundation

// The format of one media file (#531): resolution, video codec, dynamic range and audio. The file health probe
// reads it once per file and the resident sends it with the Library files. Every title page and the web Theater
// show it through this one rule.

/// The dynamic range of a video stream.
public enum CargoDynamicRange: String, Codable, Equatable, Sendable {
    case sdr, hdr10, hlg, dolbyVision

    /// Reads a value from ffprobe facts: a Dolby Vision record wins, then the transfer function.
    public static func from(colorTransfer: String?, hasDolbyVision: Bool) -> CargoDynamicRange {
        if hasDolbyVision { return .dolbyVision }
        switch colorTransfer?.lowercased() {
        case "smpte2084": return .hdr10
        case "arib-std-b67": return .hlg
        default: return .sdr
        }
    }
}

/// What a media file holds. Every field is optional: a probe fills what it can read.
public struct CargoMediaFormat: Codable, Equatable, Sendable {
    public var width: Int?
    public var height: Int?
    /// The ffprobe codec name, such as `h264`, `hevc` or `av1`.
    public var videoCodec: String?
    public var bitDepth: Int?
    public var dynamicRange: CargoDynamicRange?
    public var dolbyVisionProfile: Int?
    /// The ffprobe codec name, such as `aac`, `ac3`, `eac3`, `truehd` or `dts`.
    public var audioCodec: String?
    public var audioChannels: Int?

    public init(
        width: Int? = nil, height: Int? = nil, videoCodec: String? = nil, bitDepth: Int? = nil,
        dynamicRange: CargoDynamicRange? = nil, dolbyVisionProfile: Int? = nil,
        audioCodec: String? = nil, audioChannels: Int? = nil
    ) {
        self.width = width
        self.height = height
        self.videoCodec = videoCodec
        self.bitDepth = bitDepth
        self.dynamicRange = dynamicRange
        self.dolbyVisionProfile = dolbyVisionProfile
        self.audioCodec = audioCodec
        self.audioChannels = audioChannels
    }

    private enum CodingKeys: String, CodingKey {
        case width, height, videoCodec, bitDepth, dynamicRange, dolbyVisionProfile, audioCodec, audioChannels
    }

    /// An unknown `dynamicRange` decodes as nil, so a newer resident never breaks an older client.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        width = try container.decodeIfPresent(Int.self, forKey: .width)
        height = try container.decodeIfPresent(Int.self, forKey: .height)
        videoCodec = try container.decodeIfPresent(String.self, forKey: .videoCodec)
        bitDepth = try container.decodeIfPresent(Int.self, forKey: .bitDepth)
        dynamicRange = (try? container.decodeIfPresent(String.self, forKey: .dynamicRange)).flatMap {
            $0.flatMap(CargoDynamicRange.init(rawValue:))
        }
        dolbyVisionProfile = try container.decodeIfPresent(Int.self, forKey: .dolbyVisionProfile)
        audioCodec = try container.decodeIfPresent(String.self, forKey: .audioCodec)
        audioChannels = try container.decodeIfPresent(Int.self, forKey: .audioChannels)
    }

    /// The resolution class of a frame size. Width counts too, so a 3840x1600 scope film is 4K, not 1080p.
    public static func resolutionLabel(width: Int?, height: Int?) -> String? {
        guard width != nil || height != nil else { return nil }
        let w = width ?? 0
        let h = height ?? 0
        if w >= 3200 || h >= 2000 { return "4K" }
        if w >= 1800 || h >= 1000 { return "1080p" }
        if w >= 1200 || h >= 700 { return "720p" }
        guard let height else { return nil }
        return "\(height)p"
    }

    /// The display name of a video codec.
    public static func videoCodecName(_ codec: String) -> String {
        switch codec.lowercased() {
        case "h264": return "H.264"
        case "hevc", "h265": return "HEVC"
        case "av1": return "AV1"
        case "vp9": return "VP9"
        default: return codec.uppercased()
        }
    }

    /// The display name of an audio codec.
    public static func audioCodecName(_ codec: String) -> String {
        switch codec.lowercased() {
        case "aac": return "AAC"
        case "ac3": return "Dolby Digital"
        case "eac3": return "Dolby Digital Plus"
        case "truehd": return "TrueHD"
        case "dts": return "DTS"
        default: return codec.uppercased()
        }
    }

    /// The channel layout of a channel count: "2.0", "5.1" for 6, "7.1" for 8. Nil when it is not known.
    public static func channelLayout(_ channels: Int?) -> String? {
        guard let channels, channels > 0 else { return nil }
        switch channels {
        case 6: return "5.1"
        case 8: return "7.1"
        default: return "\(channels).0"
        }
    }

    /// The name of a dynamic range. Nil for SDR: a page names only HDR.
    public static func rangeName(_ range: CargoDynamicRange?) -> String? {
        switch range {
        case .dolbyVision: return "Dolby Vision"
        case .hdr10: return "HDR10"
        case .hlg: return "HLG"
        case .sdr, nil: return nil
        }
    }

    public var resolutionLabel: String? { Self.resolutionLabel(width: width, height: height) }

    /// The format parts as individual badges, such as `["4K", "HEVC", "Dolby Vision", "Dolby Digital Plus 5.1"]`.
    public var badges: [String] {
        var parts: [String] = []
        if let resolutionLabel { parts.append(resolutionLabel) }
        if let videoCodec, !videoCodec.isEmpty { parts.append(Self.videoCodecName(videoCodec)) }
        if let range = Self.rangeName(dynamicRange) { parts.append(range) }
        if let audioCodec, !audioCodec.isEmpty {
            let name = Self.audioCodecName(audioCodec)
            parts.append(Self.channelLayout(audioChannels).map { "\(name) \($0)" } ?? name)
        }
        return parts
    }

    /// The line a title page shows, such as "4K · HEVC · Dolby Vision · Dolby Digital Plus 5.1".
    /// Nil when no part is known.
    public var line: String? {
        let parts = badges
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
