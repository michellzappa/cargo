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
