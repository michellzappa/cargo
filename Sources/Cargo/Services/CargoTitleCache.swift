import CargoRemoteKit
import Foundation
import os

/// One saved answer. `isComplete` is false when a source that usually answers did not (ratings, enrichment).
struct CargoSavedAnswer<Value: Codable & Sendable>: Codable, Sendable {
    let fetchedAt: Date
    let isComplete: Bool
    let value: Value

    var age: TimeInterval { Date().timeIntervalSince(fetchedAt) }
}

/// Answers on disk, one JSON file per key in `~/Library/Caches/Cargo/<name>`. The work runs off the main actor.
actor CargoAnswerFiles<Value: Codable & Sendable> {
    private let directory: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let logger: Logger

    init(name: String) {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        directory = caches.appendingPathComponent("Cargo/\(name)", isDirectory: true)
        logger = Logger(subsystem: "app.cargo.Cargo", category: "title-cache")
    }

    private func fileURL(_ key: String) -> URL {
        let name = key.map { $0.isLetter || $0.isNumber ? $0 : "-" }
        return directory.appendingPathComponent("\(String(name)).json")
    }

    func answer(for key: String) -> CargoSavedAnswer<Value>? {
        guard let data = try? Data(contentsOf: fileURL(key)) else { return nil }
        return try? decoder.decode(CargoSavedAnswer<Value>.self, from: data)
    }

    func store(_ answer: CargoSavedAnswer<Value>, for keys: [String]) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try encoder.encode(answer)
            for key in keys { try data.write(to: fileURL(key), options: .atomic) }
        } catch {
            logger.error("Could not save \(keys.first ?? "", privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Deletes the answers that no read and no refresh wrote again for `age` seconds.
    func removeAnswers(olderThan age: TimeInterval) {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        for file in files where file.pathExtension == "json" {
            guard let saved = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  Date().timeIntervalSince(saved) > age else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }
}

/// Serves saved answers at once and refreshes an old one in the background. Requests for one key share one load.
@MainActor
final class CargoAnswerCache<Value: Codable & Sendable> {
    struct Loaded {
        let value: Value
        let isComplete: Bool
        /// Every key the answer goes by.
        let keys: [String]
    }

    /// Gets a new answer. It receives the saved one, to keep what a failed source cannot give now.
    typealias Load = @MainActor (_ saved: Value?) async throws -> Loaded

    /// An older answer may be wrong enough to wait for a new one.
    private static var longestStale: TimeInterval { 30 * 86_400 }
    private static var longestKept: TimeInterval { 60 * 86_400 }

    let files: CargoAnswerFiles<Value>
    private let lifetime: TimeInterval
    private let incompleteLifetime: TimeInterval
    private var inFlight: [String: Task<Value, Error>] = [:]

    init(name: String, lifetime: TimeInterval, incompleteLifetime: TimeInterval) {
        files = CargoAnswerFiles(name: name)
        self.lifetime = lifetime
        self.incompleteLifetime = incompleteLifetime
    }

    /// `mustBeFresh` waits for a new answer and throws when there is none.
    func value(for key: String, mustBeFresh: Bool = false, load: @escaping Load) async throws -> Value {
        let answer = await files.answer(for: key)
        guard let saved = answer, !mustBeFresh else {
            return try await refresh(key, saved: answer?.value, load: load).value
        }
        if saved.age >= 0, saved.age < (saved.isComplete ? lifetime : incompleteLifetime) { return saved.value }
        let task = refresh(key, saved: saved.value, load: load)
        guard saved.age > Self.longestStale else { return saved.value }
        return (try? await task.value) ?? saved.value
    }

    private func refresh(_ key: String, saved: Value?, load: @escaping Load) -> Task<Value, Error> {
        if let running = inFlight[key] { return running }
        let task = Task { @MainActor () throws -> Value in
            defer { inFlight[key] = nil }
            let loaded = try await load(saved)
            await files.store(
                CargoSavedAnswer(fetchedAt: Date(), isComplete: loaded.isComplete, value: loaded.value),
                for: Array(Set(loaded.keys + [key]))
            )
            return loaded.value
        }
        inFlight[key] = task
        return task
    }

    func removeUnused() async {
        await files.removeAnswers(olderThan: Self.longestKept)
    }
}

/// Title pages and seasons, saved on the resident. They hold source data only: the controller adds the Library
/// and ledger state each time it serves one.
@MainActor
final class CargoTitleCache {
    let titles = CargoAnswerCache<CargoIMDbLiteTitle>(name: "titles-v1", lifetime: 86_400, incompleteLifetime: 3_600)
    let seasons = CargoAnswerCache<CargoIMDbLiteSeason>(name: "seasons-v1", lifetime: 6 * 3_600, incompleteLifetime: 3_600)

    static func seasonKey(tmdbID: Int, season: Int) -> String { "tmdb:tv:\(tmdbID):season:\(season)" }
}

extension CargoIMDbLiteTitleKey {
    /// The text form, such as `tt0133093` or `tmdb:movie:603`.
    var text: String {
        switch self {
        case .imdb(let id): id
        case .tmdb(let type, let id): "tmdb:\(type.rawValue):\(id)"
        }
    }
}
