import AVFoundation
import CargoRemoteKit

/// The track IDs a screen reports and a remote command names: `sub-<index>`
/// and `aud-<index>` into the media selection group of the player item.
/// Apple TV and iPhone use the same IDs.
enum CargoScreenTracks {
    static let subtitlePrefix = "sub-"
    static let audioPrefix = "aud-"

    /// The name Cargo gave each subtitle in the playlist, such as "English SDH · Movie.en.srt",
    /// in the order of the group. AVFoundation's `displayName` is the language only.
    static func names(of group: AVMediaSelectionGroup) async -> [String] {
        var names: [String] = []
        for option in group.options {
            var name: String?
            for item in option.commonMetadata where item.commonKey == .commonKeyTitle {
                name = try? await item.load(.stringValue)
            }
            names.append(name.flatMap { $0.isEmpty ? nil : $0 } ?? option.displayName)
        }
        return names
    }

    static func subtitleTracks(in group: AVMediaSelectionGroup?, names: [String]) -> [CargoRemotePlaybackSubtitleTrack] {
        (group?.options ?? []).enumerated().map { index, option in
            CargoRemotePlaybackSubtitleTrack(
                id: "\(subtitlePrefix)\(index)",
                label: names.indices.contains(index) ? names[index] : option.displayName,
                language: language(of: option),
                source: .embedded
            )
        }
    }

    static func audioTracks(in group: AVMediaSelectionGroup?) -> [CargoRemotePlayerAudioTrack] {
        (group?.options ?? []).enumerated().map { index, option in
            CargoRemotePlayerAudioTrack(
                id: "\(audioPrefix)\(index)",
                label: option.displayName,
                language: language(of: option)
            )
        }
    }

    /// The option a subtitle track ID names, or nil.
    static func subtitleOption(_ trackID: String, in group: AVMediaSelectionGroup) -> AVMediaSelectionOption? {
        option(trackID, prefix: subtitlePrefix, in: group)
    }

    /// The option an audio track ID names, or nil.
    static func audioOption(_ trackID: String, in group: AVMediaSelectionGroup) -> AVMediaSelectionOption? {
        option(trackID, prefix: audioPrefix, in: group)
    }

    static func selectedSubtitleID(in group: AVMediaSelectionGroup?, item: AVPlayerItem?) -> String? {
        selectedID(in: group, item: item, prefix: subtitlePrefix)
    }

    static func selectedAudioID(in group: AVMediaSelectionGroup?, item: AVPlayerItem?) -> String? {
        selectedID(in: group, item: item, prefix: audioPrefix)
    }

    static func language(of option: AVMediaSelectionOption) -> String {
        option.extendedLanguageTag ?? option.locale?.identifier ?? ""
    }

    private static func option(_ trackID: String, prefix: String, in group: AVMediaSelectionGroup) -> AVMediaSelectionOption? {
        guard trackID.hasPrefix(prefix), let index = Int(trackID.dropFirst(prefix.count)),
              group.options.indices.contains(index) else { return nil }
        return group.options[index]
    }

    private static func selectedID(in group: AVMediaSelectionGroup?, item: AVPlayerItem?, prefix: String) -> String? {
        guard let group, let selected = item?.currentMediaSelection.selectedMediaOption(in: group),
              let index = group.options.firstIndex(of: selected) else { return nil }
        return "\(prefix)\(index)"
    }
}
