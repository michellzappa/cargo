import Foundation
import LocalAuthentication
import Security

final class KeychainStore {
    private let service = "app.cargo.Cargo"
    private let account = "putio-access-token"
    private let chillAccount = "chill-user-token"
    private let youtubeAccount = "youtube-api-key"
    private let tmdbAccount = "tmdb-api-key"
    private let omdbAccount = "omdb-api-key"
    private let openSubtitlesAccount = "opensubtitles-password"
    private let remoteAPIAccount = "remote-api-token"
    private let localCLIAccount = "local-cli-token"
    private let remoteClientTokenAccount = "remote-client-token"
    private let remoteClientIDAccount = "remote-client-id"
    private let calendarFeedAccount = "calendar-feed-token"

    enum KeychainError: LocalizedError {
        case readFailure(OSStatus)
        case saveFailure(OSStatus)
        case deleteFailure(OSStatus)

        var errorDescription: String? {
            switch self {
            case .readFailure(let status):
                "Could not read the credential from Keychain without interaction (\(status)). Re-save it in Cargo Settings."
            case .saveFailure(let status):
                "Could not save the credential to Keychain (\(status))."
            case .deleteFailure(let status):
                "Could not remove the credential from Keychain (\(status))."
            }
        }
    }

    func readToken() -> String? { read(account: account) }
    func saveToken(_ token: String) throws { try save(token, account: account) }
    func deleteToken() throws { try delete(account: account) }

    func readChillToken() -> String? { read(account: chillAccount) }
    func saveChillToken(_ token: String) throws { try save(token, account: chillAccount) }
    func deleteChillToken() throws { try delete(account: chillAccount) }

    func readYouTubeKey() -> String? { read(account: youtubeAccount) }
    func saveYouTubeKey(_ key: String) throws { try save(key, account: youtubeAccount) }
    func deleteYouTubeKey() throws { try delete(account: youtubeAccount) }

    func readOpenSubtitlesPassword() -> String? { read(account: openSubtitlesAccount) }
    func saveOpenSubtitlesPassword(_ password: String) throws {
        if password.isEmpty { try delete(account: openSubtitlesAccount) } else { try save(password, account: openSubtitlesAccount) }
    }

    func readTMDBKey() -> String? { read(account: tmdbAccount) }
    func saveTMDBKey(_ key: String) throws {
        if key.isEmpty { try delete(account: tmdbAccount) } else { try save(key, account: tmdbAccount) }
    }

    func readOMDBKey() -> String? { read(account: omdbAccount) }
    func saveOMDBKey(_ key: String) throws {
        if key.isEmpty { try delete(account: omdbAccount) } else { try save(key, account: omdbAccount) }
    }


    /// The bearer token of one cargo.ext.v1 extension. Only the Keychain holds it: never
    /// state.json, a snapshot or a log.
    func readExtensionToken(id: String) -> String? { read(account: Self.extensionTokenAccount(id)) }
    func saveExtensionToken(_ token: String, id: String) throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try delete(account: Self.extensionTokenAccount(id))
        } else {
            try save(trimmed, account: Self.extensionTokenAccount(id))
        }
    }
    func deleteExtensionToken(id: String) throws { try delete(account: Self.extensionTokenAccount(id)) }
    static func extensionTokenAccount(_ id: String) -> String { "extension-token-\(id)" }

    func readRemoteAPIToken() -> String? { read(account: remoteAPIAccount) }

    func readLocalCLIToken() -> String? { read(account: localCLIAccount) }

    /// A second secret for `cargoctl` on this Mac. Paired clients never get it,
    /// so the resident can allow local-only operations to the CLI alone.
    func ensureLocalCLIToken() throws -> String {
        let existing = readResult(account: localCLIAccount)
        if existing.status == errSecSuccess, let token = existing.value, !token.isEmpty {
            return token
        }
        guard existing.status == errSecItemNotFound else {
            throw KeychainError.readFailure(existing.status)
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let token = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        try save(token, account: localCLIAccount)
        return token
    }

    /// The read-only token of the calendar feed. It opens `GET /v1/calendar.ics` and nothing else.
    func readCalendarFeedToken() -> String? { read(account: calendarFeedAccount) }

    func rotateCalendarFeedToken() throws -> String {
        let token = Self.randomToken()
        try save(token, account: calendarFeedAccount)
        return token
    }

    func deleteCalendarFeedToken() throws { try delete(account: calendarFeedAccount) }

    /// 32 random bytes, base64url without padding, so the token is safe in a URL.
    static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    func readRemoteClientToken() -> String? { read(account: remoteClientTokenAccount) }
    func saveRemoteClientToken(_ token: String) throws { try save(token, account: remoteClientTokenAccount) }
    func deleteRemoteClientToken() throws { try delete(account: remoteClientTokenAccount) }

    func ensureRemoteClientID() throws -> UUID {
        let existing = readResult(account: remoteClientIDAccount)
        if existing.status == errSecSuccess,
           let value = existing.value,
           let id = UUID(uuidString: value) {
            return id
        }

        // Client presence is not a startup-critical credential. If the
        // existing item is protected by a Keychain ACL, never fall through to
        // SecItemAdd/SecItemUpdate here: that turns a harmless read failure
        // into a password dialog during every launch. A fresh in-memory ID is
        // sufficient for this process; an explicit settings save can repair
        // the persisted item later.
        guard existing.status == errSecItemNotFound else {
            return UUID()
        }

        let id = UUID()
        try save(id.uuidString.lowercased(), account: remoteClientIDAccount)
        return id
    }

    func ensureRemoteAPIToken() throws -> String {
        let existing = readResult(account: remoteAPIAccount)
        if existing.status == errSecSuccess, let token = existing.value, !token.isEmpty {
            return token
        }
        guard existing.status == errSecItemNotFound else {
            throw KeychainError.readFailure(existing.status)
        }
        return try rotateRemoteAPIToken()
    }

    /// Replaces the resident API credential. The new value is returned so a
    /// deliberate user action can copy it to a remote client without ever
    /// persisting it in Cargo's JSON state or logging it.
    func rotateRemoteAPIToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let token = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        try save(token, account: remoteAPIAccount)
        return token
    }

    private static var isRunningUnderTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    private func read(account: String) -> String? {
        readResult(account: account).value
    }

    private func readResult(account: String) -> (status: OSStatus, value: String?) {
        // Unsigned test hosts running on a Mac with live Cargo Keychain items
        // would block on a legacy login-keychain ACL dialog.
        if Self.isRunningUnderTests {
            return (errSecInteractionNotAllowed, nil)
        }
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]
        // Never interrupt application startup with a Keychain dialog.
        // Explicit saves from Settings may still authenticate normally.
        let context = LAContext()
        context.interactionNotAllowed = true
        query[kSecUseAuthenticationContext] = context

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return (status, nil)
        }
        return (status, String(data: data, encoding: .utf8))
    }

    private func save(_ token: String, account: String) throws {
        if Self.isRunningUnderTests { return }
        let data = Data(token.utf8)
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]
        let attributes: [CFString: Any] = [kSecValueData: data]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var item = query
            item[kSecValueData] = data
            let addStatus = SecItemAdd(item as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainError.saveFailure(addStatus)
            }
        } else if updateStatus != errSecSuccess {
            throw KeychainError.saveFailure(updateStatus)
        }
    }

    private func delete(account: String) throws {
        if Self.isRunningUnderTests { return }
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.deleteFailure(status)
        }
    }
}

/// Where the extension registry keeps tokens. `KeychainStore` in the app, a memory store in tests.
protocol CargoExtensionTokenStore: AnyObject {
    func readExtensionToken(id: String) -> String?
    func saveExtensionToken(_ token: String, id: String) throws
    func deleteExtensionToken(id: String) throws
}

extension KeychainStore: CargoExtensionTokenStore {}
