import CargoRemoteKit
import Foundation

enum CargoIMDbLitePageKey: Hashable, Sendable {
    case search(CargoIMDbLiteSearchRequest)
    case trending(Int)
    case recent(CargoIMDbLiteRecentRequest)
    /// A Discover query without the hide flags. The resident applies those after it adds library status.
    case discover(CargoDiscoverQuery)
}

struct CargoIMDbLiteProviderPageKey: Hashable, Sendable {
    let apiKey: String
    let page: CargoIMDbLitePageKey
    let contextKey: String

    init(apiKey: String, page: CargoIMDbLitePageKey, contextKey: String = "") {
        self.apiKey = apiKey
        self.page = page
        self.contextKey = contextKey
    }
}

/// Holds provider data only. The resident adds live library and watchlist status after lookup.
actor CargoIMDbLiteCache<Key: Hashable & Sendable, Value: Sendable> {
    private struct Entry {
        let value: Value
        let fetchedAt: Date
    }

    private let capacity: Int
    private let lifetime: TimeInterval
    private let fallbackLifetime: TimeInterval
    private var entries: [Key: Entry] = [:]
    private var inFlight: [Key: Task<Value, Error>] = [:]

    init(capacity: Int, lifetime: TimeInterval, fallbackLifetime: TimeInterval) {
        self.capacity = capacity
        self.lifetime = lifetime
        self.fallbackLifetime = fallbackLifetime
    }

    func value(
        for key: Key, load: @escaping @Sendable () async throws -> Value
    ) async throws -> (Value, cachedAt: Date?) {
        let cached = entries[key]
        if let cached, Date().timeIntervalSince(cached.fetchedAt) < lifetime {
            return (cached.value, nil)
        }

        do {
            if let request = inFlight[key] {
                return (try await request.value, nil)
            }

            let request = Task { try await load() }
            inFlight[key] = request
            defer { inFlight[key] = nil }
            let value = try await request.value
            if entries[key] == nil, entries.count >= capacity,
               let oldest = entries.min(by: { $0.value.fetchedAt < $1.value.fetchedAt }) {
                entries.removeValue(forKey: oldest.key)
            }
            entries[key] = Entry(value: value, fetchedAt: Date())
            return (value, nil)
        } catch {
            if let cached, Date().timeIntervalSince(cached.fetchedAt) < fallbackLifetime {
                return (cached.value, cached.fetchedAt)
            }
            throw error
        }
    }
}
