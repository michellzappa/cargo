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
