import CargoRemoteKit
import Foundation

/// The audio tracks the resident lists for an HLS session, and the track a person picked
/// for each title. A stream carries one track, so another one needs a new session. A player
/// with the whole file has no list and picks among its own tracks.
enum CargoSessionAudio {
    static let storageKey = "cargo.playback.audioChoices"
    static let limit = 200

    /// The track to ask the resident for. Nil: the first.
    static func rememberedTrack(for key: String, defaults: UserDefaults = .standard) -> Int? {
        (defaults.dictionary(forKey: storageKey) as? [String: Int])?[key]
    }

    static func remember(_ track: Int, for key: String, defaults: UserDefaults = .standard) {
        var choices = (defaults.dictionary(forKey: storageKey) as? [String: Int]) ?? [:]
        choices[key] = track
        while choices.count > limit, let other = choices.keys.first(where: { $0 != key }) {
            choices[other] = nil
        }
        defaults.set(choices, forKey: storageKey)
    }

    /// The listed tracks under the IDs a screen reports and a remote names. Nil without a list.
    static func playerTracks(of session: CargoRemotePlaybackSession) -> [CargoRemotePlayerAudioTrack]? {
        session.audioTracks?.map {
            CargoRemotePlayerAudioTrack(
                id: "\(CargoScreenTracks.audioPrefix)\($0.id)", label: $0.label, language: $0.language ?? ""
            )
        }
    }

    static func selectedID(of session: CargoRemotePlaybackSession) -> String? {
        session.audioTrack.map { "\(CargoScreenTracks.audioPrefix)\($0)" }
    }

    /// The listed track an ID names, or nil.
    static func track(_ trackID: String, in session: CargoRemotePlaybackSession) -> Int? {
        guard trackID.hasPrefix(CargoScreenTracks.audioPrefix),
              let track = Int(trackID.dropFirst(CargoScreenTracks.audioPrefix.count)),
              session.audioTracks?.contains(where: { $0.id == track }) == true else { return nil }
        return track
    }
}
