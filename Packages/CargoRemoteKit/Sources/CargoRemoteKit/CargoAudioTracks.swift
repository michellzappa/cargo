import Foundation

// The audio tracks of a stream. A Cargo HLS stream carries one audio track, so the resident lists the
// tracks of the file and a player opens a new session for another one. These rules are pure.

/// One audio track of the file a session plays.
public struct CargoRemoteAudioTrack: Codable, Equatable, Identifiable, Sendable {
    /// The place among the audio streams of the file, from 0. A session request names it.
    public let id: Int
    public let label: String
    public let language: String?

    public init(id: Int, label: String, language: String? = nil) {
        self.id = id
        self.label = label
        self.language = language
    }
}

public enum CargoAudioTracks {
    /// The words of the audio menu.
    public static let menuTitle = "Audio"
    public static let symbol = "waveform"
    public static let switching = "Switching audio…"

    /// "English · Surround 7.1", "English · Dolby Digital 2.0", or what is known of the two.
    public static func label(language: String?, title: String?, codec: String?, channels: Int?) -> String {
        let name = CargoLanguage.code(language).map(CargoLanguage.displayName)
        var detail = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        if detail?.isEmpty != false || detail?.lowercased() == name?.lowercased() {
            detail = codec.map { codec in
                [CargoMediaFormat.audioCodecName(codec), CargoMediaFormat.channelLayout(channels)]
                    .compactMap { $0 }.joined(separator: " ")
            }
        }
        let parts = [name, detail].compactMap { $0 }
        return parts.isEmpty ? "Unknown audio" : parts.joined(separator: CargoSubtitleFiles.nameSeparator)
    }
}
