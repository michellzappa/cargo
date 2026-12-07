import Foundation

/// What a command started, when the work goes on after the reply (#411). Every field is optional.
/// Old residents send none of it, so a newer client reads a missing `commandResult` as "unknown".
public struct CargoRemoteCommandResult: Codable, Equatable, Sendable {
    /// The Put.io transfer ID that the command added.
    public var transferID: Int?
    /// The ID of the job that the command queued: a download job (YouTube) or a sync job.
    public var jobID: String?
    /// True when the resident did not run the command again. It found the idempotency key
    /// in its memory and answered with the first result.
    public var replayed: Bool?

    public init(transferID: Int? = nil, jobID: String? = nil, replayed: Bool? = nil) {
        self.transferID = transferID
        self.jobID = jobID
        self.replayed = replayed
    }

    /// True when the command started nothing that has an ID.
    public var isEmpty: Bool { transferID == nil && jobID == nil && replayed == nil }
}

/// The body of `POST /v1/commands`: a command with an optional idempotency key.
/// The key sits beside `type` in the same JSON object, so a resident that does not know it
/// decodes the body as a plain `CargoRemoteCommand` and ignores the key.
public struct CargoRemoteCommandRequest: Codable, Equatable, Sendable {
    public var command: CargoRemoteCommand
    public var idempotencyKey: String?

    public init(_ command: CargoRemoteCommand, idempotencyKey: String? = nil) {
        self.command = command
        self.idempotencyKey = idempotencyKey
    }

    private enum CodingKeys: String, CodingKey {
        case idempotencyKey
    }

    public init(from decoder: Decoder) throws {
        command = try CargoRemoteCommand(from: decoder)
        idempotencyKey = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(String.self, forKey: .idempotencyKey)
    }

    public func encode(to encoder: Encoder) throws {
        try command.encode(to: encoder)
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encodeIfPresent(idempotencyKey, forKey: .idempotencyKey)
    }

    /// A key is 1 to 128 characters: ASCII letters, digits, `-`, `_`, `.` and `:`.
    public static func isValidKey(_ key: String) -> Bool {
        guard (1...128).contains(key.utf8.count) else { return false }
        return key.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
                || byte == 0x2D || byte == 0x5F || byte == 0x2E || byte == 0x3A
        }
    }
}

extension CargoRemoteCommand {
    /// The commands that start new work and are not safe to send twice: they add a transfer or
    /// send a release. A client sends an idempotency key with these (#411).
    public var needsIdempotencyKey: Bool {
        switch self {
        case .addTransfer, .sendChillRelease, .sendChillResult, .sendWatchlistRelease: true
        default: false
        }
    }

    /// A key that the command carries by itself. `sendWatchlistRelease` has its own request ID,
    /// so a retry of that request always sends the same key.
    public var intrinsicIdempotencyKey: String? {
        if case .sendWatchlistRelease(_, _, _, let requestID) = self { return requestID.uuidString.lowercased() }
        return nil
    }
}

/// The client side of a retry. A command whose outcome is unknown (a timeout, a lost
/// connection) keeps its key for a short time. The same command sent again within that time
/// reuses the key, so the resident runs it once. A command that finished, or that the resident
/// refused, forgets its key, so a new command with the same text runs again.
public final class CargoRetryKeys: @unchecked Sendable {
    private struct Pending {
        let command: CargoRemoteCommand
        let key: String
        let createdAt: Date
    }

    public static let defaultLifetime: TimeInterval = 10 * 60
    public static let defaultCapacity = 16

    private let lifetime: TimeInterval
    private let capacity: Int
    private let lock = NSLock()
    private var pending: [Pending] = []

    public init(lifetime: TimeInterval = CargoRetryKeys.defaultLifetime, capacity: Int = CargoRetryKeys.defaultCapacity) {
        self.lifetime = lifetime
        self.capacity = max(1, capacity)
    }

    /// The key to send with `command`, or nil for a command that needs none.
    public func key(for command: CargoRemoteCommand, now: Date = Date()) -> String? {
        guard command.needsIdempotencyKey else { return nil }
        if let own = command.intrinsicIdempotencyKey { return own }
        lock.lock()
        defer { lock.unlock() }
        pending.removeAll { now.timeIntervalSince($0.createdAt) >= lifetime }
        if let existing = pending.first(where: { $0.command == command }) { return existing.key }
        let key = UUID().uuidString.lowercased()
        pending.append(Pending(command: command, key: key, createdAt: now))
        if pending.count > capacity { pending.removeFirst(pending.count - capacity) }
        return key
    }

    /// Forgets the key of `command`. Call it when the command finished or the resident refused it.
    public func finish(_ command: CargoRemoteCommand) {
        lock.lock()
        defer { lock.unlock() }
        pending.removeAll { $0.command == command }
    }
}

public enum CargoIdempotencyError: Error, Equatable, Sendable {
    /// The key belongs to a different command.
    case keyReused
    /// The store holds `capacity` commands that still run.
    case storeFull
}

/// What `CargoIdempotencyStore.perform` did.
public enum CargoIdempotencyReply<Output: Sendable, Record: Sendable>: Sendable {
    /// This call ran the operation.
    case fresh(Output)
    /// The store already had this key. The operation did not run again.
    case replayed(Record)
}

/// The resident's memory of command results, by idempotency key (#411).
///
/// One place for every command. `perform` runs the operation once per key and scope. A repeat
/// of the same key and command inside `ttl` returns the first result and starts nothing. A
/// repeat that arrives while the first still runs waits for it. A failed operation leaves no
/// entry, so a retry runs it again. The store is bounded: it drops an entry after `ttl` and,
/// at `capacity`, the oldest finished entry.
@MainActor
public final class CargoIdempotencyStore<Request: Equatable & Sendable, Output: Sendable, Record: Sendable> {
    private struct EntryKey: Hashable {
        let scope: String
        let key: String
    }

    private enum State {
        case running(Task<Output, Error>)
        case done(Record)
    }

    private struct Entry {
        let request: Request
        var state: State
        var storedAt: Date
    }

    private let ttl: TimeInterval
    private let capacity: Int
    private let record: @Sendable (Output) -> Record
    private var entries: [EntryKey: Entry] = [:]

    /// `record` keeps the part of an output worth remembering. The store holds that part for `ttl`.
    public init(
        ttl: TimeInterval = 24 * 60 * 60,
        capacity: Int = 512,
        record: @escaping @Sendable (Output) -> Record
    ) {
        self.ttl = ttl
        self.capacity = max(1, capacity)
        self.record = record
    }

    /// The number of entries held, finished or running.
    public var count: Int { entries.count }

    public func perform(
        scope: String,
        key: String,
        request: Request,
        now: Date = Date(),
        operation: @escaping @MainActor () async throws -> Output
    ) async throws -> CargoIdempotencyReply<Output, Record> {
        prune(now: now)
        let id = EntryKey(scope: scope, key: key)
        if let entry = entries[id] {
            guard entry.request == request else { throw CargoIdempotencyError.keyReused }
            switch entry.state {
            case .done(let stored):
                return .replayed(stored)
            case .running(let task):
                return .replayed(record(try await task.value))
            }
        }
        if entries.count >= capacity {
            guard let oldest = entries
                .filter({ if case .done = $0.value.state { true } else { false } })
                .min(by: { $0.value.storedAt < $1.value.storedAt })?.key else {
                throw CargoIdempotencyError.storeFull
            }
            entries.removeValue(forKey: oldest)
        }
        // The operation runs in its own task, so a caller that gives up does not cancel it.
        let task = Task { @MainActor in try await operation() }
        entries[id] = Entry(request: request, state: .running(task), storedAt: now)
        do {
            let output = try await task.value
            entries[id] = Entry(request: request, state: .done(record(output)), storedAt: now)
            return .fresh(output)
        } catch {
            entries.removeValue(forKey: id)
            throw error
        }
    }

    /// Drops the finished entries older than `ttl`.
    public func prune(now: Date = Date()) {
        entries = entries.filter { _, entry in
            if case .running = entry.state { return true }
            return now.timeIntervalSince(entry.storedAt) < ttl
        }
    }
}
