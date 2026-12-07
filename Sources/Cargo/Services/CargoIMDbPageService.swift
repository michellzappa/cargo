import CargoRemoteKit
import Foundation
import os

/// One kind of IMDb page answer, such as trivia or connections: the page, how to read it, and where
/// the cache lives. `CargoIMDbPageService` runs it.
struct CargoIMDbPageKind<Answer: CargoIMDbPageAnswer> {
    /// The log category, and the cache folder name under `~/Library/Caches/Cargo`.
    let name: String
    /// The script that reads the page. It returns JSON for `CargoIMDbPageReader.Page`.
    let script: String
    /// A CSS selector for one item of the page. The reader counts them while it clicks see-more buttons.
    let itemSelector: String
    /// Raise it when a parser change makes cached answers wrong: the cache folder name carries it,
    /// so older answers are read again.
    let cacheVersion: Int
    let sourceURL: (String) -> String
    /// The answer for a page, or the reason there is none. `imdbID` is the title of the page.
    let parse: (CargoIMDbPageReader.Page, _ imdbID: String, _ source: String) -> CargoIMDbPageReader.Parsed<Answer>
    /// The answer of a failed read: no content and a reason.
    let failure: (_ imdbID: String, _ source: String, _ reason: String) -> Answer
}

/// Reads one kind of IMDb page per title, and caches the answer on disk per IMDb ID: 7 days for a read
/// with content, 1 hour for a failure. Concurrent requests for the same title share one load.
/// A failure never throws: the answer has no content and a reason, and the reason goes to the log.
@MainActor
final class CargoIMDbPageService<Answer: CargoIMDbPageAnswer> {
    private let kind: CargoIMDbPageKind<Answer>
    private var inFlight: [String: Task<Answer, Never>] = [:]
    private let directory: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let logger: Logger

    init(kind: CargoIMDbPageKind<Answer>) {
        self.kind = kind
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        directory = caches.appendingPathComponent("Cargo/\(kind.name)-v\(kind.cacheVersion)", isDirectory: true)
        logger = Logger(subsystem: "app.cargo.Cargo", category: kind.name)
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
    }

    /// The answer for a title. `refresh` skips the cache.
    func answer(imdbID: String, refresh: Bool = false) async -> Answer {
        if !refresh, let cached = cached(imdbID: imdbID) { return cached }
        if let running = inFlight[imdbID] { return await running.value }
        // The service lives as long as the resident, so the task holds it strongly.
        let task = Task { @MainActor () -> Answer in
            let kind = self.kind
            let source = kind.sourceURL(imdbID)
            let outcome = await CargoIMDbPageReader.shared.read(
                url: source, imdbID: imdbID, category: kind.name, script: kind.script,
                itemSelector: kind.itemSelector
            ) { page in kind.parse(page, imdbID, source) }
            let result: Answer
            switch outcome {
            case .value(let answer): result = answer
            case .failed(let reason): result = kind.failure(imdbID, source, reason)
            }
            self.store(result)
            self.inFlight[imdbID] = nil
            return result
        }
        inFlight[imdbID] = task
        return await task.value
    }

    // MARK: Cache

    private func fileURL(imdbID: String) -> URL {
        directory.appendingPathComponent("\(imdbID).json")
    }

    private func cached(imdbID: String) -> Answer? {
        guard let data = try? Data(contentsOf: fileURL(imdbID: imdbID)),
              let saved = try? decoder.decode(Answer.self, from: data) else { return nil }
        let lifetime = saved.reason == nil ? CargoIMDbPageCache.hitLifetime : CargoIMDbPageCache.failureLifetime
        return Date().timeIntervalSince(saved.fetchedAt) < lifetime ? saved : nil
    }

    private func store(_ answer: Answer) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try encoder.encode(answer).write(to: fileURL(imdbID: answer.imdbID), options: .atomic)
        } catch {
            logger.error("Could not cache \(answer.imdbID, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }
}
