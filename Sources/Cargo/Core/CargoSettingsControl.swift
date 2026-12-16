import CargoRemoteKit
import EasySubsKit
import Foundation

/// The body of the local-only settings route. Only `cargoctl` on this Mac
/// calls it, with the local CLI token. A secret value travels in this body and
/// nowhere else. The reply never holds a secret.
struct CargoLocalSettingsRequest: Codable, Equatable, Sendable {
    enum Action: String, Codable, Sendable {
        case read, set, setSecret, clearSecret
    }

    var action: Action
    var key: String?
    var value: String?

    init(action: Action, key: String? = nil, value: String? = nil) {
        self.action = action
        self.key = key
        self.value = value
    }
}

/// What the settings route returns: each setting by name, and for each secret
/// only `set` or `not set`.
struct CargoLocalSettingsView: Codable, Sendable {
    var settings: [String: CargoSettingValue]
    var secrets: [String: String]
}

enum CargoSettingValue: Codable, Equatable, Sendable {
    case bool(Bool)
    case int(Int)
    case text(String)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else {
            self = .text(try container.decode(String.self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .text(let value): try container.encode(value)
        }
    }
}

struct CargoSettingError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
}

/// One resident setting that `cargoctl settings` reads and changes. The Settings
/// window and the CLI share the rules in this type.
enum CargoSettingKey: String, CaseIterable, Sendable {
    case libraryFolder = "library.folder"
    case inboxFolder = "library.inbox-folder"
    case refreshMinutes = "putio.refresh-minutes"
    case imdbWatchlistURL = "imdb.watchlist-url"
    case syncEnabled = "automation.sync"
    case extractEnabled = "automation.extract"
    case organizeEnabled = "automation.organize"
    case putIODeleteEnabled = "automation.putio-delete"
    case inboxCleanupEnabled = "automation.inbox-cleanup"
    case transferCleanEnabled = "automation.transfer-clean"
    case subtitlesEnabled = "automation.subtitles"
    case subtitleLanguage = "subtitles.language"
    case openSubtitlesUsername = "subtitles.opensubtitles-username"
    case cleanupEnabled = "cleanup.enabled"
    case cleanupWaitDays = "cleanup.wait-days"
    case notificationsEnabled = "notifications.enabled"
    case theaterEnabled = "theater.enabled"
    case theaterPort = "theater.port"
    case theaterBindAllInterfaces = "theater.bind-all-interfaces"
    case theaterFunnel = "theater.tailscale-funnel"
    case theaterPublicURL = "theater.public-url"
    case theaterDefaultDays = "theater.default-days"
    case theaterDefaultViews = "theater.default-views"
    case theaterDefaultViewers = "theater.default-viewers"
    case theaterDefaultDownload = "theater.default-download"

    /// What the setting takes, for `cargoctl settings keys`.
    var help: String {
        switch self {
        case .libraryFolder: "the library folder: an absolute path to an existing folder"
        case .inboxFolder: "the Inbox folder name inside the library folder"
        case .refreshMinutes: "minutes between Put.io and watchlist checks: \(CargoSettings.refreshIntervalChoices.map(String.init).joined(separator: ", "))"
        case .imdbWatchlistURL: "the public IMDb watchlist link (https, imdb.com, a watchlist path)"
        case .syncEnabled: "on|off: sync new completed Put.io media"
        case .extractEnabled: "on|off: ask Put.io to unpack archives"
        case .organizeEnabled: "on|off: organize and rename Inbox media"
        case .putIODeleteEnabled: "on|off: delete the Put.io file after a verified local copy"
        case .inboxCleanupEnabled: "on|off: remove Inbox sidecars and empty folders"
        case .transferCleanEnabled: "on|off: clear finished Put.io transfers after each cycle"
        case .subtitlesEnabled: "on|off: fetch subtitles after organizing"
        case .subtitleLanguage: "subtitle language code: \(SubtitleLanguage.common.map(\.code).joined(separator: ", "))"
        case .openSubtitlesUsername: "the OpenSubtitles user name. \"\" clears it."
        case .cleanupEnabled: "on|off: move watched titles to the Trash after the wait"
        case .cleanupWaitDays: "days a done title waits before clean-up: \(CargoCleanupSettings.waitDaysRange.lowerBound) to \(CargoCleanupSettings.waitDaysRange.upperBound)"
        case .notificationsEnabled: "on|off: send notifications"
        case .theaterEnabled: "on|off: run the Theater server"
        case .theaterPort: "the Theater port: \(Self.theaterPortRange.lowerBound) to \(Self.theaterPortRange.upperBound)"
        case .theaterBindAllInterfaces: "on|off: listen on all interfaces, not only loopback"
        case .theaterFunnel: "on|off: use Tailscale Funnel links when no public URL is set"
        case .theaterPublicURL: "a custom http(s) base URL for Theater links. \"\" clears it."
        case .theaterDefaultDays: "days until a new link expires. 0 means no expiry."
        case .theaterDefaultViews: "full views per new link. 0 means no limit."
        case .theaterDefaultViewers: "different viewers per new link. 0 means no limit."
        case .theaterDefaultDownload: "on|off: new links allow a download"
        }
    }

    func value(in settings: CargoSettings) -> CargoSettingValue {
        switch self {
        case .libraryFolder: .text(settings.libraryRootPath ?? "")
        case .inboxFolder: .text(settings.stagingDirectoryName)
        case .refreshMinutes: .int(settings.refreshIntervalMinutes)
        case .imdbWatchlistURL: .text(settings.imdbWatchlistURL)
        case .subtitleLanguage: .text(settings.subtitleLanguage)
        case .openSubtitlesUsername: .text(settings.openSubtitlesUsername)
        case .cleanupWaitDays: .int(settings.libraryCleanup.waitDays)
        case .theaterPort: .int(settings.theaterPort)
        case .theaterPublicURL: .text(settings.theaterPublicBaseURL)
        case .theaterDefaultDays: .int(settings.theaterDefaultExpiryDays)
        case .theaterDefaultViews: .int(settings.theaterDefaultMaxViews)
        case .theaterDefaultViewers: .int(settings.theaterDefaultMaxUniqueViewers)
        default: .bool(boolKeyPath.map { settings[keyPath: $0] } ?? false)
        }
    }

    private var boolKeyPath: WritableKeyPath<CargoSettings, Bool>? {
        switch self {
        case .syncEnabled: \.automaticSyncEnabled
        case .extractEnabled: \.automaticExtractEnabled
        case .organizeEnabled: \.automaticOrganizationEnabled
        case .putIODeleteEnabled: \.automaticRemoteCleanupEnabled
        case .inboxCleanupEnabled: \.automaticInboxCleanupEnabled
        case .transferCleanEnabled: \.automaticTransferCleanEnabled
        case .subtitlesEnabled: \.automaticSubtitlesEnabled
        case .cleanupEnabled: \.libraryCleanup.enabled
        case .notificationsEnabled: \.notificationsEnabled
        case .theaterEnabled: \.theaterEnabled
        case .theaterBindAllInterfaces: \.theaterBindAllInterfaces
        case .theaterFunnel: \.theaterUseTailscaleFunnel
        case .theaterDefaultDownload: \.theaterDefaultAllowDownload
        default: nil
        }
    }

    /// A checked change. The library folder, the Inbox folder and the watchlist
    /// link go through their own coordinator calls, which hold more rules.
    enum Change {
        case settings((inout CargoSettings) -> Void)
        case libraryFolder(URL)
        case inboxFolder(String)
        case imdbWatchlistURL(String)
    }

    /// Parses and checks a raw value. It throws on any value it does not accept.
    func change(from raw: String) throws -> Change {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count <= 2048, !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw CargoSettingError(message: "\(rawValue) takes one line of at most 2048 characters.")
        }
        if let keyPath = boolKeyPath {
            let value = try Self.bool(text, key: rawValue)
            return .settings { $0[keyPath: keyPath] = value }
        }
        switch self {
        case .libraryFolder:
            return .libraryFolder(try Self.libraryFolder(text))
        case .inboxFolder:
            guard !text.isEmpty, !text.contains("/"), text != ".", text != ".." else {
                throw CargoSettingError(message: "library.inbox-folder takes one folder name, with no slash.")
            }
            return .inboxFolder(text)
        case .imdbWatchlistURL:
            return .imdbWatchlistURL(text)
        case .refreshMinutes:
            guard let minutes = Int(text), CargoSettings.refreshIntervalChoices.contains(minutes) else {
                throw CargoSettingError(message: "putio.refresh-minutes takes \(CargoSettings.refreshIntervalChoices.map(String.init).joined(separator: ", ")).")
            }
            return .settings { $0.refreshIntervalMinutes = minutes }
        case .subtitleLanguage:
            let code = text.lowercased()
            guard SubtitleLanguage.common.contains(where: { $0.code == code }) else {
                throw CargoSettingError(message: "subtitles.language takes \(SubtitleLanguage.common.map(\.code).joined(separator: ", ")).")
            }
            return .settings { $0.subtitleLanguage = code }
        case .openSubtitlesUsername:
            guard text.count <= 100 else { throw CargoSettingError(message: "The user name is too long.") }
            return .settings { $0.openSubtitlesUsername = text }
        case .cleanupWaitDays:
            guard let days = Int(text), CargoCleanupSettings.waitDaysRange.contains(days) else {
                let range = CargoCleanupSettings.waitDaysRange
                throw CargoSettingError(message: "cleanup.wait-days takes a number from \(range.lowerBound) to \(range.upperBound).")
            }
            return .settings { $0.libraryCleanup.waitDays = days }
        case .theaterPort:
            let port = try Self.theaterPort(text)
            return .settings { $0.theaterPort = port }
        case .theaterPublicURL:
            let url = try Self.theaterPublicURL(text)
            return .settings { $0.theaterPublicBaseURL = url }
        case .theaterDefaultDays, .theaterDefaultViews, .theaterDefaultViewers:
            guard let count = Int(text), (0...100_000).contains(count) else {
                throw CargoSettingError(message: "\(rawValue) takes a whole number from 0 to 100000. 0 means no limit.")
            }
            switch self {
            case .theaterDefaultDays: return .settings { $0.theaterDefaultExpiryDays = count }
            case .theaterDefaultViews: return .settings { $0.theaterDefaultMaxViews = count }
            default: return .settings { $0.theaterDefaultMaxUniqueViewers = count }
            }
        default:
            throw CargoSettingError(message: "Cargo cannot change \(rawValue).")
        }
    }

    // MARK: - Rules shared with the Settings window

    static let theaterPortRange = 1024...65535

    static func theaterPort(_ text: String) throws -> Int {
        guard let port = Int(text.trimmingCharacters(in: .whitespaces)), theaterPortRange.contains(port) else {
            throw TheaterError.invalidPort
        }
        return port
    }

    /// The normalized public base URL, or "" to clear it.
    static func theaterPublicURL(_ text: String) throws -> String {
        let trimmed = TheaterFunnelService.normalizedBaseURL(text)
        guard !trimmed.isEmpty else { return "" }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              url.host != nil else {
            throw TheaterError.invalidBaseURL
        }
        return trimmed
    }

    static func bool(_ text: String, key: String) throws -> Bool {
        switch text.lowercased() {
        case "on", "true", "yes", "1": return true
        case "off", "false", "no", "0": return false
        default: throw CargoSettingError(message: "\(key) takes on or off.")
        }
    }

    static func libraryFolder(_ text: String) throws -> URL {
        let path = (text as NSString).expandingTildeInPath
        guard path.hasPrefix("/") else {
            throw CargoSettingError(message: "library.folder takes an absolute path.")
        }
        let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CargoSettingError(message: "No folder exists at \(url.path).")
        }
        return url
    }
}

/// A credential that `cargoctl settings secret` sets or clears. Cargo shows only
/// whether each one is set. The value never leaves the resident.
enum CargoSecretName: String, CaseIterable, Sendable {
    case putIOToken = "putio-token"
    case chillToken = "chill-token"
    case tmdbKey = "tmdb-key"
    case omdbKey = "omdb-key"
    case youtubeKey = "youtube-key"
    case openSubtitlesKey = "opensubtitles-key"
    case openSubtitlesPassword = "opensubtitles-password"

    var help: String {
        switch self {
        case .putIOToken: "the Put.io OAuth token. Settings > Accounts and sources > Connect also sets it."
        case .chillToken: "the Chill CLI token"
        case .tmdbKey: "the TMDB v3 API key"
        case .omdbKey: "the OMDb API key"
        case .youtubeKey: "the YouTube Data API key"
        case .openSubtitlesKey: "the OpenSubtitles API consumer key"
        case .openSubtitlesPassword: "the OpenSubtitles password"
        }
    }

    /// Checks a new secret. A password may hold spaces. A token or key may not.
    func validated(_ raw: String) throws -> String {
        let value = self == .openSubtitlesPassword ? raw.trimmingCharacters(in: .newlines) : raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw CargoSettingError(message: "The \(rawValue) is empty.") }
        guard value.count <= 4096 else { throw CargoSettingError(message: "The \(rawValue) is too long.") }
        let forbidden = self == .openSubtitlesPassword ? CharacterSet.controlCharacters : CharacterSet.controlCharacters.union(.whitespaces)
        guard !value.unicodeScalars.contains(where: { forbidden.contains($0) }) else {
            throw CargoSettingError(message: "The \(rawValue) holds characters Cargo does not accept.")
        }
        return value
    }
}

/// The settings route on the resident. Only `cargoctl` on this Mac reaches it.
@MainActor
protocol CargoLocalSettingsControl: AnyObject {
    func localSettings(_ request: CargoLocalSettingsRequest) async throws -> CargoLocalSettingsView
}

extension CargoRemoteController: CargoLocalSettingsControl {
    func localSettings(_ request: CargoLocalSettingsRequest) async throws -> CargoLocalSettingsView {
        switch request.action {
        case .read:
            break
        case .set:
            guard let key = request.key.flatMap(CargoSettingKey.init(rawValue:)) else {
                throw CargoSettingError(message: "Unknown setting. Run cargoctl settings keys.")
            }
            switch try key.change(from: request.value ?? "") {
            case .settings(let mutate):
                try coordinator.updateSettings(mutate)
                if key == .theaterPublicURL || key == .theaterFunnel {
                    await coordinator.refreshTheaterExposureStatus()
                }
            case .libraryFolder(let url):
                try coordinator.saveLibraryRoot(url)
                await coordinator.scanLibrary()
            case .inboxFolder(let name):
                let settings = coordinator.state.settings
                try coordinator.saveDirectorySettings(
                    staging: name, movies: settings.moviesDirectoryName, tvShows: settings.tvShowsDirectoryName
                )
            case .imdbWatchlistURL(let url):
                try coordinator.saveIMDbWatchlistURL(url)
            }
        case .setSecret:
            guard let name = request.key.flatMap(CargoSecretName.init(rawValue:)) else {
                throw CargoSettingError(message: "Unknown secret. Run cargoctl settings keys.")
            }
            let value = try name.validated(request.value ?? "")
            switch name {
            case .putIOToken:
                try coordinator.savePutIOToken(value)
                Task { await coordinator.refreshFromPutIO(force: true) }
            case .chillToken:
                try coordinator.saveChillToken(value)
                Task { await coordinator.verifyChillConnection() }
            case .tmdbKey:
                try coordinator.saveTMDBKey(value)
                Task { await coordinator.enrichMetadata() }
            case .omdbKey:
                try coordinator.saveOMDBKey(value)
            case .youtubeKey:
                try coordinator.saveYouTubeKey(value)
            case .openSubtitlesKey:
                try coordinator.updateSettings { $0.openSubtitlesAPIKey = value }
            case .openSubtitlesPassword:
                try coordinator.saveOpenSubtitlesPassword(value)
            }
        case .clearSecret:
            guard let name = request.key.flatMap(CargoSecretName.init(rawValue:)) else {
                throw CargoSettingError(message: "Unknown secret. Run cargoctl settings keys.")
            }
            switch name {
            case .putIOToken: try coordinator.removePutIOToken()
            case .chillToken: try coordinator.removeChillToken()
            case .tmdbKey: try coordinator.saveTMDBKey("")
            case .omdbKey: try coordinator.saveOMDBKey("")
            case .youtubeKey: try coordinator.removeYouTubeKey()
            case .openSubtitlesKey: try coordinator.updateSettings { $0.openSubtitlesAPIKey = "" }
            case .openSubtitlesPassword: try coordinator.saveOpenSubtitlesPassword("")
            }
        }
        return settingsView()
    }

    private func settingsView() -> CargoLocalSettingsView {
        let settings = coordinator.state.settings
        let keychain = coordinator.keychain
        func state(_ value: String?) -> String { (value ?? "").isEmpty ? "not set" : "set" }
        let secrets: [CargoSecretName: String] = [
            .putIOToken: state(keychain.readToken()),
            .chillToken: state(keychain.readChillToken()),
            .tmdbKey: state(keychain.readTMDBKey()),
            .omdbKey: state(keychain.readOMDBKey()),
            .youtubeKey: state(keychain.readYouTubeKey()),
            .openSubtitlesKey: state(settings.openSubtitlesAPIKey),
            .openSubtitlesPassword: state(keychain.readOpenSubtitlesPassword())
        ]
        return CargoLocalSettingsView(
            settings: Dictionary(uniqueKeysWithValues: CargoSettingKey.allCases.map { ($0.rawValue, $0.value(in: settings)) }),
            secrets: Dictionary(uniqueKeysWithValues: secrets.map { ($0.key.rawValue, $0.value) })
        )
    }
}
