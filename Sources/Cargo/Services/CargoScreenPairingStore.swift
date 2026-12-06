import CargoRemoteKit
import Foundation

/// The resident's open screen-pairing requests. A screen creates a request
/// without a token, a paired device approves it, and the screen collects its
/// token once with the secret it received at creation.
@MainActor
final class CargoScreenPairingStore {
    static let didChange = Notification.Name("CargoScreenPairingStore.didChange")

    /// Requests a remote address may create per window.
    static let createLimit = 5
    static let createWindow: TimeInterval = 60
    /// Polls a remote address may make per window. A screen polls every 2 s.
    static let pollLimit = 90

    enum StoreError: Error, Equatable {
        case rateLimited
        case tooManyOpenRequests
    }

    enum DecisionError: Error, Equatable {
        case notFound
        case codeMismatch
    }

    struct Created: Equatable {
        let requestID: UUID
        let code: String
        let secret: String
        let expiresAt: Date
    }

    private struct Record {
        let id: UUID
        let screenName: String
        let platform: String?
        let code: String
        let secret: String
        let createdAt: Date
        let expiresAt: Date
        var state: CargoScreenPairingState
        var tokenDelivered = false
    }

    private var records: [UUID: Record] = [:]
    private var createLog: [String: [Date]] = [:]
    private var pollLog: [String: [Date]] = [:]
    private let now: () -> Date
    private let randomCode: () -> String
    private let randomSecret: () -> String

    init(
        now: @escaping () -> Date = { Date() },
        randomCode: @escaping () -> String = CargoScreenPairingStore.makeCode,
        randomSecret: @escaping () -> String = CargoScreenPairingStore.makeSecret
    ) {
        self.now = now
        self.randomCode = randomCode
        self.randomSecret = randomSecret
    }

    // MARK: Random values

    /// Six digits from the system CSPRNG.
    nonisolated static func makeCode() -> String {
        var generator = SystemRandomNumberGenerator()
        let value = Int.random(in: 0..<1_000_000, using: &generator)
        return String(format: "%06d", value)
    }

    /// 32 random bytes from the system CSPRNG, as URL-safe base64.
    nonisolated static func makeSecret() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    nonisolated static func sanitizedName(_ raw: String, fallback: String = "Apple TV") -> String {
        let cleaned = String(raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? fallback : String(cleaned.prefix(40))
    }

    nonisolated static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        guard left.count == right.count else { return false }
        var difference: UInt8 = 0
        for index in left.indices { difference |= left[index] ^ right[index] }
        return difference == 0
    }

    // MARK: Screen side (no token)

    func create(screenName: String, platform: String?, address: String?) throws -> Created {
        let date = now()
        prune(date)
        guard allow(&createLog, address: address, limit: Self.createLimit, date: date) else {
            throw StoreError.rateLimited
        }
        let open = records.values.filter { $0.state == .pending }.count
        guard open < CargoScreenPairingLimits.maxOpenRequests else { throw StoreError.tooManyOpenRequests }

        let taken = Set(records.values.filter { $0.state == .pending }.map(\.code))
        var code = randomCode()
        var attempts = 0
        while taken.contains(code), attempts < 20 {
            code = randomCode()
            attempts += 1
        }
        guard !taken.contains(code) else { throw StoreError.tooManyOpenRequests }

        let record = Record(
            id: UUID(),
            screenName: Self.sanitizedName(screenName),
            platform: platform.map { String($0.prefix(20)) },
            code: code,
            secret: randomSecret(),
            createdAt: date,
            expiresAt: date.addingTimeInterval(CargoScreenPairingLimits.lifetime),
            state: .pending
        )
        records[record.id] = record
        notifyChange()
        return Created(requestID: record.id, code: record.code, secret: record.secret, expiresAt: record.expiresAt)
    }

    /// The state of one request. A wrong secret or an unknown ID reads as
    /// `expired`, so a caller learns nothing. `approved` is returned once, to
    /// the screen that holds the secret; the caller then attaches the token.
    func poll(requestID: UUID, secret: String, address: String?) throws -> CargoScreenPairingState {
        let date = now()
        prune(date)
        guard allow(&pollLog, address: address, limit: Self.pollLimit, date: date) else {
            throw StoreError.rateLimited
        }
        guard var record = records[requestID], Self.constantTimeEquals(record.secret, secret) else {
            return .expired
        }
        switch record.state {
        case .pending:
            return .pending
        case .approved:
            guard !record.tokenDelivered else { return .expired }
            record.tokenDelivered = true
            records[requestID] = record
            return .approved
        case .denied:
            return .denied
        case .expired:
            return .expired
        }
    }

    /// The name and platform of a request, for the device token the resident
    /// issues when the screen collects its approval.
    func screen(for requestID: UUID) -> (name: String, platform: String?)? {
        records[requestID].map { ($0.screenName, $0.platform) }
    }

    // MARK: Approver side (bearer token)

    func pending() -> [CargoPendingScreenPairing] {
        prune(now())
        return records.values
            .filter { $0.state == .pending }
            .sorted { $0.createdAt < $1.createdAt }
            .map(Self.listed)
    }

    @discardableResult
    func approve(requestID: UUID?, code: String?) throws -> CargoPendingScreenPairing {
        try decide(requestID: requestID, code: code, to: .approved)
    }

    @discardableResult
    func deny(requestID: UUID?, code: String?) throws -> CargoPendingScreenPairing {
        try decide(requestID: requestID, code: code, to: .denied)
    }

    private func decide(requestID: UUID?, code: String?, to state: CargoScreenPairingState) throws -> CargoPendingScreenPairing {
        prune(now())
        let match: Record?
        if let requestID {
            match = records[requestID].flatMap { $0.state == .pending ? $0 : nil }
            if let match, let code, !Self.constantTimeEquals(match.code, code) { throw DecisionError.codeMismatch }
        } else if let code {
            match = records.values.first { $0.state == .pending && Self.constantTimeEquals($0.code, code) }
        } else {
            match = nil
        }
        guard var record = match else { throw DecisionError.notFound }
        record.state = state
        records[record.id] = record
        notifyChange()
        return Self.listed(record)
    }

    // MARK: Housekeeping

    private static func listed(_ record: Record) -> CargoPendingScreenPairing {
        CargoPendingScreenPairing(
            requestID: record.id,
            screenName: record.screenName,
            platform: record.platform,
            code: record.code,
            createdAt: record.createdAt,
            expiresAt: record.expiresAt
        )
    }

    private func prune(_ date: Date) {
        var changed = false
        for (id, var record) in records {
            if record.state == .pending, record.expiresAt <= date {
                record.state = .expired
                records[id] = record
                changed = true
            }
            // A finished request stays one more window so its screen can read the outcome.
            if record.expiresAt.addingTimeInterval(CargoScreenPairingLimits.lifetime) <= date {
                records[id] = nil
            }
        }
        if changed { notifyChange() }
    }

    private func allow(_ log: inout [String: [Date]], address: String?, limit: Int, date: Date) -> Bool {
        let key = address ?? "unknown"
        let window = Self.createWindow
        var hits = (log[key] ?? []).filter { date.timeIntervalSince($0) < window }
        guard hits.count < limit else {
            log[key] = hits
            return false
        }
        hits.append(date)
        log[key] = hits
        if log.count > 256 {
            log = log.filter { $0.value.contains { date.timeIntervalSince($0) < window } }
        }
        return true
    }

    private func notifyChange() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}
