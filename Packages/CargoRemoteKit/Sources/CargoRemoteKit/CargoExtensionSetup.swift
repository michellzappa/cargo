import Foundation

// MARK: - Extension Setup Steps (ADR 0005, cargo#563)

/// The kind of input a `cargo.ext.v1` extension setup field asks for.
public enum CargoExtensionSetupFieldKind: String, Codable, Equatable, Sendable {
    case secret
    case text
    case url
}

/// One input field inside an `enter` setup step of a `cargo.ext.v1` manifest.
public struct CargoExtensionSetupField: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let label: String
    public let kind: CargoExtensionSetupFieldKind
    public let required: Bool

    public init(
        id: String,
        label: String,
        kind: CargoExtensionSetupFieldKind = .secret,
        required: Bool = true
    ) {
        self.id = id
        self.label = label
        self.kind = kind
        self.required = required
    }

    private enum CodingKeys: String, CodingKey {
        case id, label, kind, required
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try c.decode(String.self, forKey: .label)
        kind = try c.decodeIfPresent(CargoExtensionSetupFieldKind.self, forKey: .kind) ?? .secret
        required = try c.decodeIfPresent(Bool.self, forKey: .required) ?? true
    }
}

/// The kind of step in a `cargo.ext.v1` extension setup flow, matching `CargoServiceStep.Kind`.
public enum CargoExtensionSetupStepKind: String, Codable, Equatable, Sendable {
    case get
    case enter
    case signIn
    case test

    public var defaultActionTitle: String {
        switch self {
        case .get: "Open\u{2026}"
        case .enter: "Save"
        case .signIn: "Sign In\u{2026}"
        case .test: "Test"
        }
    }

    public var serviceStepKind: CargoServiceStep.Kind {
        switch self {
        case .get: .get
        case .enter: .enter
        case .signIn: .signIn
        case .test: .test
        }
    }
}

/// One step in a `cargo.ext.v1` extension setup flow.
public struct CargoExtensionSetupStep: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let kind: CargoExtensionSetupStepKind
    public let title: String
    public let detail: String
    public let actionTitle: String
    public let url: String?
    public let fields: [CargoExtensionSetupField]

    public init(
        id: String,
        kind: CargoExtensionSetupStepKind,
        title: String,
        detail: String,
        actionTitle: String? = nil,
        url: String? = nil,
        fields: [CargoExtensionSetupField] = []
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.actionTitle = actionTitle ?? kind.defaultActionTitle
        self.url = url
        self.fields = fields
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, title, detail, actionTitle, url, fields
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(CargoExtensionSetupStepKind.self, forKey: .kind)
        title = try c.decode(String.self, forKey: .title)
        detail = try c.decodeIfPresent(String.self, forKey: .detail) ?? ""
        actionTitle = try c.decodeIfPresent(String.self, forKey: .actionTitle) ?? kind.defaultActionTitle
        url = try c.decodeIfPresent(String.self, forKey: .url)
        fields = try c.decodeIfPresent([CargoExtensionSetupField].self, forKey: .fields) ?? []
    }
}

/// Additive `setup` block on `CargoExtensionManifest` (ADR 0005).
public struct CargoExtensionSetup: Codable, Equatable, Sendable {
    public static let maxSteps = 8
    public static let maxFieldsPerStep = 6

    public let blurb: String?
    public let steps: [CargoExtensionSetupStep]

    public init(blurb: String? = nil, steps: [CargoExtensionSetupStep]) {
        self.blurb = blurb
        self.steps = steps
    }

    /// Validates and sanitizes the setup block. Returns nil when no valid step remains.
    public func validated() -> CargoExtensionSetup? {
        var seenStepIDs = Set<String>()
        var validSteps: [CargoExtensionSetupStep] = []

        for step in steps {
            let sid = step.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard CargoExtensionProtocol.isValidIdentifier(sid),
                  !seenStepIDs.contains(sid),
                  let title = CargoExtensionProtocol.sanitizeText(step.title, maxLength: 80) else { continue }
            let detail = CargoExtensionProtocol.sanitizeText(step.detail, maxLength: 240) ?? ""
            let action = CargoExtensionProtocol.sanitizeText(step.actionTitle, maxLength: 40)
                ?? step.kind.defaultActionTitle

            let validURL: String?
            let validFields: [CargoExtensionSetupField]

            switch step.kind {
            case .get, .signIn:
                guard let url = Self.validateHTTPSURL(step.url) else { continue }
                validURL = url
                validFields = []
            case .enter:
                validURL = nil
                var seenFieldIDs = Set<String>()
                var fields: [CargoExtensionSetupField] = []
                for field in step.fields {
                    let fid = field.id.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard CargoExtensionProtocol.isValidIdentifier(fid),
                          !seenFieldIDs.contains(fid),
                          let label = CargoExtensionProtocol.sanitizeText(field.label, maxLength: 60) else { continue }
                    seenFieldIDs.insert(fid)
                    fields.append(CargoExtensionSetupField(
                        id: fid, label: label, kind: field.kind, required: field.required
                    ))
                    if fields.count == Self.maxFieldsPerStep { break }
                }
                guard !fields.isEmpty else { continue }
                validFields = fields
            case .test:
                validURL = nil
                validFields = []
            }

            seenStepIDs.insert(sid)
            validSteps.append(CargoExtensionSetupStep(
                id: sid,
                kind: step.kind,
                title: title,
                detail: detail,
                actionTitle: action,
                url: validURL,
                fields: validFields
            ))
            if validSteps.count == Self.maxSteps { break }
        }

        guard !validSteps.isEmpty else { return nil }
        return CargoExtensionSetup(
            blurb: CargoExtensionProtocol.sanitizeText(blurb, maxLength: 200),
            steps: validSteps
        )
    }

    /// Maps this manifest setup block to `CargoServiceSetup` so the Mac can render it with `CargoServiceCardView`.
    public func toServiceSetup(id: String, name: String, fallbackBlurb: String = "") -> CargoServiceSetup {
        CargoServiceSetup(
            id: id,
            name: name,
            blurb: blurb ?? fallbackBlurb,
            steps: steps.map { step in
                CargoServiceStep(
                    id: step.id,
                    kind: step.kind.serviceStepKind,
                    title: step.title,
                    detail: step.detail,
                    fields: step.fields.map { field in
                        CargoServiceField(
                            id: field.id,
                            label: field.label,
                            isSecret: field.kind == .secret
                        )
                    },
                    actionTitle: step.actionTitle
                )
            }
        )
    }

    private static func validateHTTPSURL(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 500,
              let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil else {
            return nil
        }
        return trimmed
    }
}

/// Sanitized setup progress for client snapshots: never carries field values, secrets, or URLs.
public struct CargoExtensionSetupStatus: Codable, Equatable, Sendable {
    public let completedSteps: Int
    public let totalSteps: Int
    public let testFailed: Bool

    public init(completedSteps: Int, totalSteps: Int, testFailed: Bool = false) {
        self.totalSteps = max(totalSteps, 0)
        self.completedSteps = min(max(completedSteps, 0), self.totalSteps)
        self.testFailed = testFailed
    }

    public var label: CargoStatusLabel {
        if totalSteps == 0 || completedSteps >= totalSteps { return .connected }
        if testFailed { return .cantReach }
        return completedSteps == 0 ? .notSetUp : .needsAttention
    }
}

/// Wire reply of `GET /v1/setup/status` and `POST /v1/setup/configure` on a `cargo.ext.v1` extension.
/// `fieldValues` carries non-secret values only (never secrets) and stays on the resident Mac.
public struct CargoExtensionSetupStatusResponse: Codable, Equatable, Sendable {
    public let completedSteps: Int
    public let testFailed: Bool
    public let fieldValues: [String: String]

    public init(completedSteps: Int, testFailed: Bool = false, fieldValues: [String: String] = [:]) {
        self.completedSteps = max(completedSteps, 0)
        self.testFailed = testFailed
        self.fieldValues = fieldValues
    }

    private enum CodingKeys: String, CodingKey {
        case completedSteps, testFailed, fieldValues
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        completedSteps = max(try c.decodeIfPresent(Int.self, forKey: .completedSteps) ?? 0, 0)
        testFailed = try c.decodeIfPresent(Bool.self, forKey: .testFailed) ?? false
        fieldValues = try c.decodeIfPresent([String: String].self, forKey: .fieldValues) ?? [:]
    }
}

/// Wire request of `POST /v1/setup/configure` on a `cargo.ext.v1` extension.
public struct CargoExtensionSetupConfigureRequest: Codable, Equatable, Sendable {
    public let stepId: String
    public let values: [String: String]

    public init(stepId: String, values: [String: String]) {
        self.stepId = stepId
        self.values = values
    }
}

/// Wire reply of `POST /v1/setup/test` on a `cargo.ext.v1` extension.
public struct CargoExtensionSetupTestResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let message: String?
    public let completedSteps: Int

    public init(ok: Bool, message: String? = nil, completedSteps: Int) {
        self.ok = ok
        self.message = message
        self.completedSteps = max(completedSteps, 0)
    }

    private enum CodingKeys: String, CodingKey {
        case ok, message, completedSteps
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decode(Bool.self, forKey: .ok)
        message = CargoExtensionProtocol.sanitizeText(try c.decodeIfPresent(String.self, forKey: .message), maxLength: 240)
        completedSteps = max(try c.decodeIfPresent(Int.self, forKey: .completedSteps) ?? 0, 0)
    }
}
