import Foundation

/// The ID a screen sends to play a YouTube video through the resident. It
/// travels where a Library item ID travels: in the `play` player command and
/// in `CargoRemotePlaybackSessionRequest.libraryItemID`. A Library item ID is
/// never `youtube:` plus a video ID, so the two cannot clash. A screen that
/// plays a play ID needs no new command: the resident starts the stream when
/// the screen creates its playback session.
public enum CargoYouTubePlayID {
    public static let prefix = "youtube:"

    /// The play ID of a video.
    public static func id(forVideo videoID: String) -> String { prefix + videoID }

    /// The video ID inside a play ID. Nil for a Library item ID or a malformed video ID.
    public static func videoID(from playID: String) -> String? {
        guard playID.hasPrefix(prefix) else { return nil }
        let video = String(playID.dropFirst(prefix.count))
        return CargoYouTubeLink.isValidID(video) ? video : nil
    }

    /// True when the ID asks for a YouTube stream, valid or not.
    public static func isYouTube(_ playID: String) -> Bool { playID.hasPrefix(prefix) }
}

/// The ID a screen sends to play a stream resolved by an extension video source through the resident.
/// Form: `extvideo:<extensionID>:<sourceID>:<videoID>`. None of those identifiers may contain `:` or spaces.
public enum CargoExtensionVideoPlayID {
    public static let prefix = "extvideo:"

    public struct Target: Equatable, Hashable, Sendable {
        public let extensionID: String
        public let sourceID: String
        public let videoID: String

        public init(extensionID: String, sourceID: String, videoID: String) {
            self.extensionID = extensionID
            self.sourceID = sourceID
            self.videoID = videoID
        }
    }

    public static func id(extensionID: String, sourceID: String, videoID: String) -> String {
        "\(prefix)\(extensionID):\(sourceID):\(videoID)"
    }

    public static func target(from playID: String) -> Target? {
        guard playID.hasPrefix(prefix) else { return nil }
        let suffix = String(playID.dropFirst(prefix.count))
        let parts = suffix.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3,
              CargoExtensionProtocol.isValidIdentifier(parts[0]),
              CargoExtensionProtocol.isValidIdentifier(parts[1]),
              CargoExtensionProtocol.isValidIdentifier(parts[2]) else {
            return nil
        }
        return Target(extensionID: parts[0], sourceID: parts[1], videoID: parts[2])
    }

    public static func isExtensionVideo(_ playID: String) -> Bool {
        playID.hasPrefix(prefix)
    }

    public static func isAnyStreamPlayID(_ playID: String) -> Bool {
        CargoYouTubePlayID.isYouTube(playID) || isExtensionVideo(playID)
    }
}

/// The deep link that opens a YouTube video page in the iPhone app:
/// `cargo://youtube/video/<id>`. The Share extension builds it. The app routes it.
public enum CargoYouTubeDeepLink {
    public static let scheme = "cargo"
    public static let host = "youtube"

    /// The link for a valid video ID. Nil for a malformed ID.
    public static func url(forVideo videoID: String) -> URL? {
        guard CargoYouTubeLink.isValidID(videoID) else { return nil }
        return URL(string: "\(scheme)://\(host)/video/\(videoID)")
    }

    /// The video ID in a `cargo://youtube/video/<id>` link. Nil for any other link.
    public static func videoID(from url: URL) -> String? {
        guard url.scheme?.lowercased() == scheme, url.host?.lowercased() == host else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count == 2, parts[0] == "video", CargoYouTubeLink.isValidID(parts[1]) else { return nil }
        return parts[1]
    }
}

/// A title trailer that a screen plays through the resident, like Play now (#265). Apple TV has no web
/// view, so it cannot embed the YouTube player as the iPhone does. On every platform the title artwork
/// is the one trailer entry point: a button with a "Watch Trailer" capsule. No menu lists it, and it
/// never replaces Play or Get as the primary action.
public enum CargoTrailerPlay {
    /// The capsule text and symbol of the artwork button on every platform.
    public static let item = CargoTitleMenu.watchTrailer
    /// The accessibility label of the artwork button on every platform.
    public static let accessibilityLabel = "Play trailer"

    /// The play ID of a trailer link, or nil when the link is not a YouTube video link.
    public static func playID(forTrailer url: URL?) -> String? {
        guard let url, let videoID = CargoYouTubeLink.videoID(from: url.absoluteString) else { return nil }
        return CargoYouTubePlayID.id(forVideo: videoID)
    }

    /// The play ID a screen offers: only when the resident can stream YouTube (`isYouTubeReady`).
    public static func playID(forTrailer url: URL?, youTubeReady: Bool) -> String? {
        youTubeReady ? playID(forTrailer: url) : nil
    }
}
