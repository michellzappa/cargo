import CargoRemoteKit
import CryptoKit
import Foundation
import Security

/// The Mac uses the wire enum. Its words come from the status registry (`CargoStatusRegistry.swift`).
typealias TheaterShareStatus = CargoRemoteTheaterShareStatus

/// Configuration options when creating a new Theater share link.
struct TheaterCreateOptions: Codable, Equatable, Sendable {
    var expiresAfterDays: Int?
    var maxFullViews: Int?
    var maxUniqueViewers: Int?
    var allowDownload: Bool

    static let `default` = TheaterCreateOptions(
        expiresAfterDays: 30,
        maxFullViews: 10,
        maxUniqueViewers: 5,
        allowDownload: true
    )
}

/// One playable video entry inside a single-file or folder/series Theater share.
struct TheaterPlayableItem: Equatable, Identifiable, Sendable {
    let index: Int
    let title: String
    let season: Int?
    let episode: Int?
    let fileName: String
    let fileURL: URL
    let fileSizeBytes: Int64

    var id: Int { index }

    var episodeCode: String? {
        guard let season, let episode else { return nil }
        return CargoEpisodeCode.text(season: season, episode: episode)
    }
}

/// A private, expiring streaming link for a single local media file or a
/// folder/series of video files.
///
/// Tracking is deliberately minimal: Cargo keeps a completion count, a download
/// count, and salted one-way hashes of viewer addresses to cap misuse if a link
/// leaks. Raw IP addresses are never stored on disk.
struct TheaterShare: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    /// 20-character Crockford Base32 capability token (~100 bits of entropy).
    let token: String
    var title: String
    var subtitle: String?
    /// Absolute local path (single video file OR series/folder) on the resident Mac.
    /// Never exposed to remote clients or viewers.
    var filePath: String
    /// True when `filePath` points to a folder of video files (such as a TV series or season).
    var isCollection: Bool
    /// Optional security-scoped bookmark when sharing outside the library root.
    var fileBookmark: Data?
    /// Optional library item id for poster/metadata lookups.
    var libraryItemID: String?
    /// Optional TMDB metadata snippet shown in dark mode on the Theater page.
    var posterURL: String?
    var year: Int?
    var overview: String?
    var rating: Double?
    let createdAt: Date
    var expiresAt: Date?
    var maxFullViews: Int?
    var fullViews: Int
    /// Per-item full view counts for folder/series shares (keyed by item index string).
    var itemFullViews: [String: Int]
    /// Opaque per-playback session IDs already counted as a full view.
    var completedSessionIDs: [String]
    var allowDownload: Bool
    var downloads: Int
    /// Maximum number of distinct viewer addresses allowed before new viewers are blocked.
    var maxUniqueViewers: Int?
    /// Random per-share salt used when hashing viewer addresses. Never exported.
    let viewerSalt: String
    /// Salted, truncated SHA-256 hashes of distinct viewer addresses.
    var uniqueViewerHashes: [String]
    /// Number of requests blocked after hitting the unique viewer cap.
    var blockedViewerAttempts: Int
    var revokedAt: Date?
    var lastAccessedAt: Date?

    init(
        id: UUID = UUID(),
        token: String = TheaterToken.generate(),
        title: String,
        subtitle: String? = nil,
        filePath: String,
        isCollection: Bool = false,
        fileBookmark: Data? = nil,
        libraryItemID: String? = nil,
        posterURL: String? = nil,
        year: Int? = nil,
        overview: String? = nil,
        rating: Double? = nil,
        createdAt: Date = Date(),
        expiresAt: Date? = nil,
        maxFullViews: Int? = 10,
        fullViews: Int = 0,
        itemFullViews: [String: Int] = [:],
        completedSessionIDs: [String] = [],
        allowDownload: Bool = true,
        downloads: Int = 0,
        maxUniqueViewers: Int? = 5,
        viewerSalt: String = TheaterToken.generateHex(byteCount: 16),
        uniqueViewerHashes: [String] = [],
        blockedViewerAttempts: Int = 0,
        revokedAt: Date? = nil,
        lastAccessedAt: Date? = nil
    ) {
        self.id = id
        self.token = token
        self.title = title
        self.subtitle = subtitle
        self.filePath = filePath
        self.isCollection = isCollection
        self.fileBookmark = fileBookmark
        self.libraryItemID = libraryItemID
        self.posterURL = posterURL
        self.year = year
        self.overview = overview
        self.rating = rating
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.maxFullViews = maxFullViews
        self.fullViews = fullViews
        self.itemFullViews = itemFullViews
        self.completedSessionIDs = completedSessionIDs
        self.allowDownload = allowDownload
        self.downloads = downloads
        self.maxUniqueViewers = maxUniqueViewers
        self.viewerSalt = viewerSalt
        self.uniqueViewerHashes = uniqueViewerHashes
        self.blockedViewerAttempts = blockedViewerAttempts
        self.revokedAt = revokedAt
        self.lastAccessedAt = lastAccessedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, token, title, subtitle, filePath, isCollection, fileBookmark
        case libraryItemID, posterURL, year, overview, rating
        case createdAt, expiresAt, maxFullViews, fullViews, itemFullViews
        case completedSessionIDs, allowDownload, downloads
        case maxUniqueViewers, viewerSalt, uniqueViewerHashes, blockedViewerAttempts
        case revokedAt, lastAccessedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        token = try c.decode(String.self, forKey: .token)
        title = try c.decode(String.self, forKey: .title)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        filePath = try c.decode(String.self, forKey: .filePath)
        isCollection = try c.decodeIfPresent(Bool.self, forKey: .isCollection) ?? false
        fileBookmark = try c.decodeIfPresent(Data.self, forKey: .fileBookmark)
        libraryItemID = try c.decodeIfPresent(String.self, forKey: .libraryItemID)
        posterURL = try c.decodeIfPresent(String.self, forKey: .posterURL)
        year = try c.decodeIfPresent(Int.self, forKey: .year)
        overview = try c.decodeIfPresent(String.self, forKey: .overview)
        rating = try c.decodeIfPresent(Double.self, forKey: .rating)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        expiresAt = try c.decodeIfPresent(Date.self, forKey: .expiresAt)
        maxFullViews = try c.decodeIfPresent(Int.self, forKey: .maxFullViews)
        fullViews = try c.decodeIfPresent(Int.self, forKey: .fullViews) ?? 0
        itemFullViews = try c.decodeIfPresent([String: Int].self, forKey: .itemFullViews) ?? [:]
        completedSessionIDs = try c.decodeIfPresent([String].self, forKey: .completedSessionIDs) ?? []
        allowDownload = try c.decodeIfPresent(Bool.self, forKey: .allowDownload) ?? true
        downloads = try c.decodeIfPresent(Int.self, forKey: .downloads) ?? 0
        maxUniqueViewers = try c.decodeIfPresent(Int.self, forKey: .maxUniqueViewers)
        viewerSalt = try c.decode(String.self, forKey: .viewerSalt)
        uniqueViewerHashes = try c.decodeIfPresent([String].self, forKey: .uniqueViewerHashes) ?? []
        blockedViewerAttempts = try c.decodeIfPresent(Int.self, forKey: .blockedViewerAttempts) ?? 0
        revokedAt = try c.decodeIfPresent(Date.self, forKey: .revokedAt)
        lastAccessedAt = try c.decodeIfPresent(Date.self, forKey: .lastAccessedAt)
    }

    func status(at now: Date = Date(), fileExists: Bool = true) -> TheaterShareStatus {
        if revokedAt != nil { return .revoked }
        if let expiresAt, now >= expiresAt { return .expired }
        if let maxFullViews, maxFullViews > 0, fullViews >= maxFullViews { return .viewLimitReached }
        if !fileExists { return .fileMissing }
        return .active
    }

    var remainingViews: Int? {
        guard let maxFullViews, maxFullViews > 0 else { return nil }
        return max(0, maxFullViews - fullViews)
    }

    var fileName: String {
        URL(fileURLWithPath: filePath).lastPathComponent
    }
}

/// Cryptographically random token and salted viewer-address hashing helpers.
enum TheaterToken {
    /// Crockford Base32 alphabet (omits I, L, O, U for readability).
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    static func generate(length: Int = 20) -> String {
        var bytes = [UInt8](repeating: 0, count: length)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            for index in bytes.indices {
                bytes[index] = UInt8.random(in: 0...255)
            }
        }
        return String(bytes.map { alphabet[Int($0) & 31] })
    }

    static func generateHex(byteCount: Int = 16) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            for index in bytes.indices {
                bytes[index] = UInt8.random(in: 0...255)
            }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Returns a 16-character hex digest scoped to one share's salt.
    /// Raw addresses are never stored and cannot be correlated across shares.
    static func hashViewer(address: String, salt: String) -> String {
        let normalized = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let digest = SHA256.hash(data: Data("\(salt):\(normalized)".utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Known link-preview crawlers (iMessage, WhatsApp, Slack, Discord, Telegram, etc.)
    /// that fetch a URL when shared in chat. Skipping these avoids wasting viewer slots.
    static func isLinkPreviewBot(userAgent: String?) -> Bool {
        guard let ua = userAgent?.lowercased(), !ua.isEmpty else { return false }
        let markers = [
            "whatsapp",
            "slackbot",
            "discordbot",
            "telegrambot",
            "twitterbot",
            "facebookexternalhit",
            "facebot",
            "linkedinbot",
            "skypeuripreview",
            "applebot",
            "embedly",
            "curl/",
            "wget/"
        ]
        if markers.contains(where: { ua.contains($0) }) { return true }
        // Apple's iMessage / LinkPresentation crawler uses CFNetwork without Safari.
        if ua.contains("cfnetwork") && !ua.contains("safari") { return true }
        return false
    }
}

struct TheaterSubtitleTrack: Codable, Equatable, Identifiable, Sendable {
    enum Source: String, Codable, Equatable, Sendable {
        case sidecar
        case embedded
    }

    let id: String
    let label: String
    let language: String
    let source: Source
    /// Local path for sidecar files (never sent to viewers).
    let localPath: String?
    /// Stream index inside the video container for embedded text tracks.
    let streamIndex: Int?
    let originalExtension: String
    /// What tells this track from another of the same language: the file name, or "in video".
    /// The players show it. Theater viewers never get it.
    var detail: String? = nil
    var isHearingImpaired: Bool? = nil
}

/// One audio stream of a file, in file order.
struct TheaterAudioStream: Equatable, Sendable {
    let codec: String?
    let channels: Int?
    /// ffprobe `profile`, like `LC` or `HE-AAC`.
    let profile: String?
    let language: String?
    let title: String?
}

struct TheaterMediaProbe: Equatable, Sendable {
    let durationSeconds: Double?
    let fileSizeBytes: Int64
    let containerFormat: String
    let videoCodec: String?
    /// The facts of the audio stream `audioStreamIndex` names.
    var audioCodec: String?
    var audioChannels: Int?
    let width: Int?
    let height: Int?
    let embeddedSubtitles: [TheaterSubtitleTrack]
    /// Title, description and year from the container tags.
    var containerTags = TheaterContainerTags()
    /// The stream index of an attached cover picture, if the container has one.
    var coverStreamIndex: Int?
    /// The MP4 sample entry tag of the video (`hvc1`, `hev1`, `avc1`). Nil when the container has none.
    var videoCodecTag: String?
    /// Bits per sample of the video (8, 10, 12). Nil when ffprobe does not say.
    var videoBitDepth: Int?
    /// The Dolby Vision profile of the video, when it has a Dolby Vision record.
    var dolbyVisionProfile: Int?
    /// ffprobe `profile` and `level` of the video, for the HLS `CODECS` (cargo#441).
    var videoProfile: String?
    var videoLevel: Int?
    /// ffprobe `color_transfer` of the video (`smpte2084` is PQ, `arib-std-b67` is HLG).
    var videoTransfer: String?
    /// `dv_level` and `dv_bl_signal_compatibility_id` of the Dolby Vision record.
    var dolbyVisionLevel: Int?
    var dolbyVisionCompatibility: Int?
    /// ffprobe `profile` of the audio, like `LC` or `HE-AAC`.
    var audioProfile: String?
    var audioStreams: [TheaterAudioStream] = []
    /// Interlaced video with each field stored as its own picture (`CargoMediaFacts.isFieldCoded`).
    var fieldCoded = false
    /// The audio stream a session streams, as its place among the audio streams.
    var audioStreamIndex = 0

    /// The same file with another audio stream as the one that plays. An unknown place keeps the first.
    func selectingAudio(_ index: Int?) -> TheaterMediaProbe {
        guard let index, index != audioStreamIndex, audioStreams.indices.contains(index) else { return self }
        var probe = self
        probe.audioStreamIndex = index
        probe.audioCodec = audioStreams[index].codec
        probe.audioChannels = audioStreams[index].channels
        probe.audioProfile = audioStreams[index].profile
        return probe
    }

    /// Whether modern desktop and mobile browsers can play this file directly via HTTP Range.
    var isDirectPlayCompatible: Bool {
        let ext = containerFormat.lowercased()
        if ext == "mp4" || ext == "m4v" || ext == "mov" {
            let videoOK = videoCodec == nil || videoCodec == "h264"
            let audioOK = audioCodec == nil || audioCodec == "aac" || audioCodec == "mp3"
            return videoOK && audioOK
        }
        if ext == "webm" {
            let videoOK = videoCodec == nil || ["vp8", "vp9", "av1"].contains(videoCodec!)
            let audioOK = audioCodec == nil || ["opus", "vorbis"].contains(audioCodec!)
            return videoOK && audioOK
        }
        return false
    }

    /// Whether video can be stream-copied (`-c:v copy`) into HLS MPEG-TS without re-encoding.
    var canCopyVideoIntoHLS: Bool {
        videoCodec == "h264" && !fieldCoded
    }

    /// The filter of a transcode of field-coded video: one frame per field, so
    /// 50 fields a second stay 50 pictures a second.
    var deinterlaceArguments: [String] {
        fieldCoded ? ["-vf", "yadif=1"] : []
    }

    /// Whether audio can be stream-copied into HLS without re-encoding.
    var canCopyAudioIntoHLS: Bool {
        audioCodec == "aac" && (audioChannels ?? 2) <= 2
    }

    /// The shared rule (`CargoMediaFormat`), so the web Theater and the title pages agree.
    var resolutionLabel: String? {
        CargoMediaFormat.resolutionLabel(width: width, height: height)
    }
}

struct TheaterExposureStatus: Equatable, Sendable {
    enum Mode: Equatable, Sendable {
        case customDomain
        case tailscaleFunnel
        case localOnly
    }

    let mode: Mode
    let baseURL: String
    let funnelActive: Bool
    let tailscaleDNSName: String?
    let detail: String
}

enum TheaterError: LocalizedError, Equatable, Sendable {
    case fileNotFound(String)
    case emptyFolder(String)
    case shareNotFound(String)
    case invalidBaseURL
    case invalidPort
    case episodeNotFound(String)
    case funnelUnavailable(String)
    case pathNotAllowed(String)
    case filePathNotAllowedRemotely
    case tmdbKeyMissing
    case tmdbNoMatch(String)

    var errorDescription: String? {
        switch self {
        case .fileNotFound(let path):
            "Cargo could not find \(path)."
        case .emptyFolder(let path):
            "Cargo found no video files inside \(path)."
        case .shareNotFound(let id):
            "Cargo could not find Theater share \(id)."
        case .invalidBaseURL:
            "Enter a valid http:// or https:// public URL."
        case .invalidPort:
            "Theater port must be between 1024 and 65535."
        case .episodeNotFound(let label):
            "Cargo could not find episode \(label) on disk."
        case .funnelUnavailable(let message):
            "Tailscale Funnel failed: \(message)"
        case .pathNotAllowed(let path):
            "Cargo shares only files inside the library folder. \(path) is outside it."
        case .filePathNotAllowedRemotely:
            "A paired client can share only a library item. Send a libraryItemID, not a filePath."
        case .tmdbKeyMissing:
            "Add a TMDB key in Settings to match a Theater link on TMDB."
        case .tmdbNoMatch(let title):
            "TMDB has no match for \(title). Try the match again with another title."
        }
    }
}
