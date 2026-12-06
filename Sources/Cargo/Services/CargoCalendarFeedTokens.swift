import Foundation

/// The read-only token of the calendar feed (#108). Apple Calendar cannot send a bearer header, so the feed URL
/// carries this token in its query. It lives in the Keychain, apart from the resident API token, and opens only
/// `GET /v1/calendar.ics`. Rotate gives a new URL, revoke turns the feed off. The value is never logged.
@MainActor
final class CargoCalendarFeedTokens {
    private let keychain: KeychainStore
    private var cached: String?
    private var loaded = false

    init(keychain: KeychainStore) {
        self.keychain = keychain
    }

    /// The current token, or nil when the feed is off.
    var current: String? {
        if !loaded {
            cached = keychain.readCalendarFeedToken()
            loaded = true
        }
        return cached?.isEmpty == false ? cached : nil
    }

    /// The current token. Makes one when the feed is off.
    func ensure() throws -> String {
        if let current { return current }
        return try rotate()
    }

    /// A new token. The old URL stops working at once.
    @discardableResult
    func rotate() throws -> String {
        let token = try keychain.rotateCalendarFeedToken()
        cached = token
        loaded = true
        return token
    }

    /// Turns the feed off. Every URL stops working.
    func revoke() throws {
        try keychain.deleteCalendarFeedToken()
        cached = nil
        loaded = true
    }
}
