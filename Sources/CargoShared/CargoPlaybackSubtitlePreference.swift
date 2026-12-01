import Foundation

/// A platform-neutral subtitle preference that iOS and a future tvOS player can share.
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
