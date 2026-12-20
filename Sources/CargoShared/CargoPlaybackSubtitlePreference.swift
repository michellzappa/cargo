import Foundation

/// The exact subtitle a person picked for one title, by the name Cargo gave it. The
/// language preference cannot tell two English tracks apart.
enum CargoSubtitleChoiceMemory {
    static let storageKey = "cargo.playback.subtitleChoices"
    static let limit = 200

    static func key(itemID: String, season: Int?, episode: Int?) -> String {
        [itemID, season.map(String.init) ?? "", episode.map(String.init) ?? ""].joined(separator: "|")
    }

    static func name(for key: String, defaults: UserDefaults = .standard) -> String? {
        (defaults.dictionary(forKey: storageKey) as? [String: String])?[key]
    }

    /// Nil forgets the pick, so the language preference decides again.
    static func remember(_ name: String?, for key: String, defaults: UserDefaults = .standard) {
        var choices = (defaults.dictionary(forKey: storageKey) as? [String: String]) ?? [:]
        choices[key] = name
        while choices.count > limit, let other = choices.keys.first(where: { $0 != key }) {
            choices[other] = nil
        }
        defaults.set(choices, forKey: storageKey)
    }
}

/// The one subtitle rule of the iPhone and Apple TV players: which track a new player selects.
/// The players only apply the answer (`CargoPlayerCore.configureSubtitles`).
enum CargoSubtitlePick: Equatable {
    /// The system decides, with its own subtitle and caption settings.
    case automatic
    case off
    /// The track at this place in the subtitle group.
    case track(Int)

    /// One track of the subtitle group, in its order.
    struct Track: Equatable {
        let languageTag: String?
        let isForcedOnly: Bool
        /// The name Cargo gives the track (`CargoScreenTracks.names`).
        let name: String
    }

    /// In order: closed captions on in Accessibility, a saved Off, the exact pick for this
    /// title, the first full track of the saved language. Anything else is `automatic`.
    static func choose(
        tracks: [Track],
        preference: CargoPlaybackSubtitlePreference,
        exactName: String?,
        allowsOff: Bool,
        closedCaptionsOn: Bool
    ) -> CargoSubtitlePick {
        if closedCaptionsOn { return .automatic }
        if preference == .off { return allowsOff ? .off : .automatic }
        if let exactName, let index = tracks.firstIndex(where: { $0.name == exactName }) {
            return .track(index)
        }
        switch preference {
        case .system, .off:
            return .automatic
        case let .language(code):
            let inLanguage = tracks.indices.filter {
                CargoPlaybackSubtitlePreference.languageCode(from: tracks[$0].languageTag) == code
            }
            guard let index = inLanguage.first(where: { !tracks[$0].isForcedOnly }) ?? inLanguage.first else {
                return .automatic
            }
            return .track(index)
        }
    }

    /// The saved preference after a person picks a track, or Off for nil. A track with no
    /// language goes back to the system.
    static func preference(afterPicking track: Track?) -> CargoPlaybackSubtitlePreference {
        guard let track else { return .off }
        return CargoPlaybackSubtitlePreference.languageCode(from: track.languageTag)
            .map(CargoPlaybackSubtitlePreference.language) ?? .system
    }
}

/// The saved subtitle choice of the iPhone and Apple TV players: the system, Off, or a language.
///
/// The stored language is a primary BCP 47 language subtag, such as `en` or `fr`.
/// A language choice falls back to the system selection when the current title has
/// no option for that language.
enum CargoPlaybackSubtitlePreference: Equatable, Sendable {
    case system
    case off
    case language(String)

    static let storageKey = "cargo.playback.subtitlePreference"

    init(storageValue: String?) {
        guard let storageValue else {
            self = .system
            return
        }

        if storageValue == "system" {
            self = .system
        } else if storageValue == "off" {
            self = .off
        } else if storageValue.hasPrefix("language:") {
            let tag = String(storageValue.dropFirst("language:".count))
            if let languageCode = Self.languageCode(from: tag) {
                self = .language(languageCode)
            } else {
                self = .system
            }
        } else {
            self = .system
        }
    }

    var storageValue: String {
        switch self {
        case .system:
            return "system"
        case .off:
            return "off"
        case let .language(languageCode):
            return "language:\(languageCode)"
        }
    }

    /// Resolves an explicit language choice against the tracks for one title.
    /// `nil`, empty, and `und` language tags cannot satisfy a saved choice.
    func resolved(for availableLanguageTags: [String?]) -> CargoPlaybackSubtitlePreference {
        switch self {
        case .system, .off:
            return self
        case let .language(languageCode):
            let isAvailable = availableLanguageTags.contains {
                Self.languageCode(from: $0) == languageCode
            }
            return isAvailable ? self : .system
        }
    }

    /// Returns the primary language subtag from an IETF BCP 47 tag.
    static func languageCode(from tag: String?) -> String? {
        guard let tag,
              let subtag = tag.split(separator: "-", omittingEmptySubsequences: true).first
        else {
            return nil
        }

        let code = subtag.lowercased()
        guard code != "und",
              (2...8).contains(code.count),
              code.allSatisfy(\.isLetter)
        else {
            return nil
        }
        return code
    }
}
