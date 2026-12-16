import Foundation

/// The setup pattern for a service that needs a key or a sign-in (cargo#206).
/// A service is a list of steps. Each step has one field or one action and unlocks the next.
/// This type holds the rules and the words. The Mac Settings page draws them and runs the actions.
public struct CargoServiceField: Equatable, Sendable, Identifiable {
    public let id: String
    public let label: String
    /// A secret shows as dots and is never shown again after it is saved.
    public let isSecret: Bool

    public init(id: String, label: String, isSecret: Bool = true) {
        self.id = id
        self.label = label
        self.isSecret = isSecret
    }
}

public struct CargoServiceStep: Equatable, Sendable, Identifiable {
    /// Three kinds of step, then a test. Get opens the provider page. Enter takes the fields.
    /// Sign in starts a browser round trip. Test runs one real call and shows the result.
    public enum Kind: Equatable, Sendable { case get, enter, signIn, test }

    public let id: String
    public let kind: Kind
    public let title: String
    public let detail: String
    public let fields: [CargoServiceField]
    public let actionTitle: String

    public init(id: String, kind: Kind, title: String, detail: String, fields: [CargoServiceField] = [], actionTitle: String) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.fields = fields
        self.actionTitle = actionTitle
    }
}

/// Where a step stands. A step is done when an earlier count says so, current when it is the next
/// one, and locked until the step before it is done.
public enum CargoServiceStepState: Equatable, Sendable { case done, current, locked }

public struct CargoServiceSetup: Equatable, Sendable {
    public let id: String
    public let name: String
    public let blurb: String
    public let steps: [CargoServiceStep]

    public init(id: String, name: String, blurb: String, steps: [CargoServiceStep]) {
        self.id = id
        self.name = name
        self.blurb = blurb
        self.steps = steps
    }

    /// `completed` is the number of steps from the top that are done. It never counts past the end.
    public func state(ofStep index: Int, completed: Int) -> CargoServiceStepState {
        let done = min(max(completed, 0), steps.count)
        if index < done { return .done }
        return index == done ? .current : .locked
    }

    /// The word on the card header. Every step done is Connected. A failed test is Can't Reach.
    /// No step done is Not Set Up. Anything between needs the person.
    public func status(completed: Int, testFailed: Bool) -> CargoStatusLabel {
        let done = min(max(completed, 0), steps.count)
        if done >= steps.count { return .connected }
        if testFailed { return .cantReach }
        return done == 0 ? .notSetUp : .needsAttention
    }
}

extension CargoStatusLabel {
    public static let notSetUp = CargoStatusLabel("Not Set Up", .neutral)
    public static let connected = CargoStatusLabel("Connected", .success)
    public static let cantReach = CargoStatusLabel("Can\u{2019}t Reach", .failure)
}

extension CargoServiceSetup {
    /// Chill: one token from the Chill account page, then a check of the account.
    public static let chill = CargoServiceSetup(
        id: "chill",
        name: "Chill",
        blurb: "Chill searches releases and hands the selected link to Put.io.",
        steps: [
            CargoServiceStep(
                id: "get-token",
                kind: .get,
                title: "Get a token",
                detail: "Open your Chill account page and copy the token.",
                actionTitle: "Open Chill\u{2026}"
            ),
            CargoServiceStep(
                id: "enter-token",
                kind: .enter,
                title: "Paste the token",
                detail: "Paste it here and save.",
                fields: [CargoServiceField(id: "token", label: "Token")],
                actionTitle: "Save"
            ),
            CargoServiceStep(
                id: "test",
                kind: .test,
                title: "Test",
                detail: "Reads your Chill account.",
                actionTitle: "Test"
            )
        ]
    )
}

extension CargoServiceSetup {
    /// Steps done for a service with a key and a test (Get, Enter, Test): none without a saved
    /// credential, two with one, all three once the test passed.
    public static func keyedCompleted(hasCredential: Bool, testPassed: Bool) -> Int {
        guard hasCredential else { return 0 }
        return testPassed ? 3 : 2
    }

    private static func getStep(_ title: String, _ detail: String, _ action: String) -> CargoServiceStep {
        CargoServiceStep(id: "get", kind: .get, title: title, detail: detail, actionTitle: action)
    }

    private static func testStep(_ detail: String) -> CargoServiceStep {
        CargoServiceStep(id: "test", kind: .test, title: "Test", detail: detail, actionTitle: "Test")
    }

    /// Put.io: one browser sign in, then a check of the account.
    public static let putIO = CargoServiceSetup(
        id: "putio",
        name: "Put.io",
        blurb: "Put.io fetches the files. Cargo moves them to your library.",
        steps: [
            CargoServiceStep(
                id: "sign-in",
                kind: .signIn,
                title: "Sign in",
                detail: "Allow Cargo in your browser. Cargo keeps the token in the Keychain.",
                actionTitle: "Sign In\u{2026}"
            ),
            testStep("Reads your Put.io account.")
        ]
    )

    /// YouTube: your own Data API key from Google Cloud, then one video lookup.
    public static let youtube = CargoServiceSetup(
        id: "youtube",
        name: "YouTube",
        blurb: "Search, channel pages, Discover and downloads use your own YouTube Data API key.",
        steps: [
            getStep("Get a key", "Create a YouTube Data API v3 key in Google Cloud.", "Open Google Cloud\u{2026}"),
            CargoServiceStep(
                id: "enter-key",
                kind: .enter,
                title: "Paste the key",
                detail: "Paste it here and save.",
                fields: [CargoServiceField(id: "key", label: "API key")],
                actionTitle: "Save"
            ),
            testStep("Looks up one video. This costs 1 quota unit.")
        ]
    )

    /// OpenSubtitles: an API consumer key, then the account sign in.
    public static let openSubtitles = CargoServiceSetup(
        id: "opensubtitles",
        name: "OpenSubtitles",
        blurb: "Cargo asks OpenSubtitles for a subtitle when Put.io has none.",
        steps: [
            getStep("Get a key", "Make a free account and create an API consumer.", "Open OpenSubtitles\u{2026}"),
            CargoServiceStep(
                id: "enter-account",
                kind: .enter,
                title: "Enter the account",
                detail: "Paste the consumer key. Add your username and password.",
                fields: [
                    CargoServiceField(id: "key", label: "API key"),
                    CargoServiceField(id: "username", label: "Username", isSecret: false),
                    CargoServiceField(id: "password", label: "Password")
                ],
                actionTitle: "Save"
            ),
            testStep("Signs in to OpenSubtitles.")
        ]
    )

    /// TMDB: the v3 API key, then one request.
    public static let tmdb = CargoServiceSetup(
        id: "tmdb",
        name: "TMDB",
        blurb: "Posters, years and episode counts for the Library, Watchlist and Discover.",
        steps: [
            getStep("Get a key", "Make a free TMDB account and request an API key.", "Open TMDB\u{2026}"),
            CargoServiceStep(
                id: "enter-key",
                kind: .enter,
                title: "Paste the key",
                detail: "Use the v3 API key (32 characters), not the read access token.",
                fields: [CargoServiceField(id: "key", label: "API key")],
                actionTitle: "Save"
            ),
            testStep("Reads the genre list.")
        ]
    )

    /// OMDb: an optional key for IMDb, Rotten Tomatoes and Metacritic scores.
    public static let omdb = CargoServiceSetup(
        id: "omdb",
        name: "OMDb (optional)",
        blurb: "Adds IMDb, Rotten Tomatoes and Metacritic scores to title pages.",
        steps: [
            getStep("Get a key", "Request a free key. OMDb sends it by email.", "Open OMDb\u{2026}"),
            CargoServiceStep(
                id: "enter-key",
                kind: .enter,
                title: "Paste the key",
                detail: "Paste it here and save.",
                fields: [CargoServiceField(id: "key", label: "API key")],
                actionTitle: "Save"
            ),
            testStep("Looks up one title.")
        ]
    )

    /// Every setup, in the order Accounts and sources lists them.
    public static let all: [CargoServiceSetup] = [.putIO, .chill, .youtube, .openSubtitles, .tmdb, .omdb]
}
