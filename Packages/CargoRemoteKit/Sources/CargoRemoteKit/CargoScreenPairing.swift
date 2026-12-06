import Foundation

// MARK: - Screen pairing contract
//
// An unpaired screen (Apple TV) asks the resident for a pairing request. A
// paired phone or the resident's Mac approves it. The screen then collects
// its token with a poll that carries a secret only the screen holds. The token
// never appears in a QR code or a URL.

/// The Bonjour service a resident advertises on the local network.
public enum CargoBonjour {
    public static let serviceType = "_cargo._tcp"
    /// TXT keys. They hold no secrets.
    public static let idKey = "id"
    public static let nameKey = "name"
    public static let apiKey = "api"
}

public enum CargoScreenPairingLimits {
    /// A request lives this long, in seconds.
    public static let lifetime: TimeInterval = 300
    /// The resident keeps at most this many open requests.
    public static let maxOpenRequests = 8
    public static let codeLength = 6
}

/// The body of `POST /v1/pairing/requests` (no authentication).
public struct CargoScreenPairingRequest: Codable, Equatable, Sendable {
    public let screenName: String
    public let platform: String?

    public init(screenName: String, platform: String? = nil) {
        self.screenName = screenName
        self.platform = platform
    }
}

/// The answer to a new request. `secret` is returned once and only to the screen.
public struct CargoScreenPairingTicket: Codable, Equatable, Sendable {
    public let requestID: UUID
    public let code: String
    public let secret: String
    public let expiresAt: Date
    public let residentID: UUID
    public let residentName: String

    public init(requestID: UUID, code: String, secret: String, expiresAt: Date, residentID: UUID, residentName: String) {
        self.requestID = requestID
        self.code = code
        self.secret = secret
        self.expiresAt = expiresAt
        self.residentID = residentID
        self.residentName = residentName
    }

    /// The link the QR code carries. It holds no secret and no token.
    public var approveLink: CargoApproveScreenLink {
        CargoApproveScreenLink(residentID: residentID, requestID: requestID, code: code)
    }
}

/// The body of `POST /v1/pairing/poll` (no authentication, secret-bound).
public struct CargoScreenPairingPoll: Codable, Equatable, Sendable {
    public let requestID: UUID
    public let secret: String

    public init(requestID: UUID, secret: String) {
        self.requestID = requestID
        self.secret = secret
    }
}

public enum CargoScreenPairingState: String, Codable, Equatable, Sendable {
    case pending
    case approved
    case denied
    case expired
}

/// The poll result. `token` is the screen's own device token, set once, on the
/// first poll after approval. The resident keeps only its hash.
public struct CargoScreenPairingStatus: Codable, Equatable, Sendable {
    public let state: CargoScreenPairingState
    public let token: String?

    public init(state: CargoScreenPairingState, token: String? = nil) {
        self.state = state
        self.token = token
    }
}

/// One open request, as the resident lists it for an approver. It carries no secret.
public struct CargoPendingScreenPairing: Codable, Equatable, Identifiable, Sendable {
    public let requestID: UUID
    public let screenName: String
    public let platform: String?
    public let code: String
    public let createdAt: Date
    public let expiresAt: Date

    public var id: UUID { requestID }

    public init(requestID: UUID, screenName: String, platform: String?, code: String, createdAt: Date, expiresAt: Date) {
        self.requestID = requestID
        self.screenName = screenName
        self.platform = platform
        self.code = code
        self.createdAt = createdAt
        self.expiresAt = expiresAt
    }
}

/// The body of `POST /v1/pairing/approve` and `/v1/pairing/deny` (bearer token).
/// Send the request ID, the code, or both. When both are present, both must match.
public struct CargoScreenPairingDecision: Codable, Equatable, Sendable {
    public let requestID: UUID?
    public let code: String?

    public init(requestID: UUID? = nil, code: String? = nil) {
        self.requestID = requestID
        self.code = code
    }
}

public enum CargoScreenPairingCode {
    /// True for exactly six ASCII digits.
    public static func isValid(_ value: String) -> Bool {
        value.utf8.count == CargoScreenPairingLimits.codeLength && value.utf8.allSatisfy { (48...57).contains($0) }
    }

    /// Drops spaces and dashes from what a person typed ("123 456").
    public static func normalized(_ value: String) -> String {
        value.filter { $0.isASCII && $0.isNumber }
    }
}

/// `cargo://approve-screen?resident=<instanceID>&request=<id>&code=<code>`.
/// The QR code on a screen carries this link.
public struct CargoApproveScreenLink: Equatable, Sendable {
    public let residentID: UUID
    public let requestID: UUID
    public let code: String

    public init(residentID: UUID, requestID: UUID, code: String) {
        self.residentID = residentID
        self.requestID = requestID
        self.code = code
    }

    public init?(parsing string: String) {
        guard let url = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        self.init(parsing: url)
    }

    public init?(parsing url: URL) {
        guard url.scheme?.lowercased() == "cargo", url.host?.lowercased() == "approve-screen",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let resident = items.first(where: { $0.name == "resident" })?.value.flatMap(UUID.init(uuidString:)),
              let request = items.first(where: { $0.name == "request" })?.value.flatMap(UUID.init(uuidString:)),
              let code = items.first(where: { $0.name == "code" })?.value,
              CargoScreenPairingCode.isValid(code) else { return nil }
        self.residentID = resident
        self.requestID = request
        self.code = code
    }

    public var urlString: String {
        var components = URLComponents()
        components.scheme = "cargo"
        components.host = "approve-screen"
        components.queryItems = [
            URLQueryItem(name: "resident", value: residentID.uuidString.lowercased()),
            URLQueryItem(name: "request", value: requestID.uuidString.lowercased()),
            URLQueryItem(name: "code", value: code)
        ]
        return components.string ?? "cargo://approve-screen"
    }
}

// MARK: - Client calls

extension CargoRemoteAPIClient {
    /// A screen asks a resident for a pairing request. No token is needed.
    public static func createScreenPairing(
        at baseURL: URL,
        screenName: String,
        platform: String? = nil,
        session: URLSession = .shared
    ) async throws -> CargoScreenPairingTicket {
        try await publicPost(
            baseURL, "v1/pairing/requests",
            body: CargoScreenPairingRequest(screenName: screenName, platform: platform),
            session: session
        )
    }

    /// A screen asks for the outcome of its request. The secret binds the call.
    public static func pollScreenPairing(
        at baseURL: URL,
        requestID: UUID,
        secret: String,
        session: URLSession = .shared
    ) async throws -> CargoScreenPairingStatus {
        try await publicPost(
            baseURL, "v1/pairing/poll",
            body: CargoScreenPairingPoll(requestID: requestID, secret: secret),
            session: session
        )
    }

    public func pendingScreenPairings() async throws -> [CargoPendingScreenPairing] {
        try await get("v1/pairing/requests")
    }

    public func approveScreenPairing(requestID: UUID? = nil, code: String? = nil) async throws -> CargoPendingScreenPairing {
        try await post("v1/pairing/approve", body: CargoScreenPairingDecision(requestID: requestID, code: code))
    }

    public func denyScreenPairing(requestID: UUID? = nil, code: String? = nil) async throws -> CargoPendingScreenPairing {
        try await post("v1/pairing/deny", body: CargoScreenPairingDecision(requestID: requestID, code: code))
    }
}
