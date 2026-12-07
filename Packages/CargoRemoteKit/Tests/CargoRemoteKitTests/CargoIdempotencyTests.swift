import Foundation
import XCTest
@testable import CargoRemoteKit

@MainActor
final class CargoIdempotencyTests: XCTestCase {
    /// Counts how many times the fake Put.io call ran.
    private final class Counter: @unchecked Sendable {
        var calls = 0
        func next() -> Int { calls += 1; return calls }
    }

    private typealias Store = CargoIdempotencyStore<String, Int, Int>
    private let start = Date(timeIntervalSince1970: 1_000_000)

    private func store(ttl: TimeInterval = 86_400, capacity: Int = 512) -> Store {
        Store(ttl: ttl, capacity: capacity, record: { $0 })
    }

    func testSameKeyTwiceRunsTheOperationOnce() async throws {
        let store = store()
        let counter = Counter()
        let first = try await store.perform(scope: "a", key: "k", request: "add x", now: start) { counter.next() }
        let second = try await store.perform(scope: "a", key: "k", request: "add x", now: start.addingTimeInterval(60)) { counter.next() }
        guard case .fresh(1) = first else { return XCTFail("first call must run") }
        guard case .replayed(1) = second else { return XCTFail("second call must return the first result") }
        XCTAssertEqual(counter.calls, 1)
    }

    func testNoKeyBehaviourIsTheCallersOwn() async throws {
        // The router skips the store without a key. Two keys are two commands.
        let store = store()
        let counter = Counter()
        _ = try await store.perform(scope: "a", key: "k1", request: "add x", now: start) { counter.next() }
        _ = try await store.perform(scope: "a", key: "k2", request: "add x", now: start) { counter.next() }
        XCTAssertEqual(counter.calls, 2)
    }

    func testScopesDoNotShareKeys() async throws {
        let store = store()
        let counter = Counter()
        _ = try await store.perform(scope: "phone", key: "k", request: "add x", now: start) { counter.next() }
        _ = try await store.perform(scope: "tv", key: "k", request: "add x", now: start) { counter.next() }
        XCTAssertEqual(counter.calls, 2)
    }

    func testKeyOfAnotherCommandIsRefused() async throws {
        let store = store()
        _ = try await store.perform(scope: "a", key: "k", request: "add x", now: start) { 1 }
        do {
            _ = try await store.perform(scope: "a", key: "k", request: "add y", now: start) { 2 }
            XCTFail("must refuse")
        } catch {
            XCTAssertEqual(error as? CargoIdempotencyError, .keyReused)
        }
    }

    func testEntryEndsAfterTheTimeLimit() async throws {
        let store = store(ttl: 24 * 3600)
        let counter = Counter()
        _ = try await store.perform(scope: "a", key: "k", request: "add x", now: start) { counter.next() }
        _ = try await store.perform(scope: "a", key: "k", request: "add x", now: start.addingTimeInterval(24 * 3600 - 1)) { counter.next() }
        XCTAssertEqual(counter.calls, 1)
        _ = try await store.perform(scope: "a", key: "k", request: "add x", now: start.addingTimeInterval(24 * 3600 + 1)) { counter.next() }
        XCTAssertEqual(counter.calls, 2)
    }

    func testFailedOperationLeavesNoEntry() async throws {
        struct Boom: Error {}
        let store = store()
        let counter = Counter()
        do {
            _ = try await store.perform(scope: "a", key: "k", request: "add x", now: start) { throw Boom() }
            XCTFail("must throw")
        } catch is Boom {}
        XCTAssertEqual(store.count, 0)
        let retry = try await store.perform(scope: "a", key: "k", request: "add x", now: start) { counter.next() }
        guard case .fresh(1) = retry else { return XCTFail("a retry after a failure must run") }
    }

    func testRepeatWhileFirstRunsWaitsForIt() async throws {
        let store = store()
        let counter = Counter()
        let now = start
        let first = Task { @MainActor in
            try await store.perform(scope: "a", key: "k", request: "add x", now: now) {
                try await Task.sleep(nanoseconds: 50_000_000)
                return counter.next()
            }
        }
        await Task.yield()
        let second = Task { @MainActor in
            try await store.perform(scope: "a", key: "k", request: "add x", now: now) { counter.next() }
        }
        _ = try await first.value
        _ = try await second.value
        XCTAssertEqual(counter.calls, 1)
    }

    func testStoreIsBounded() async throws {
        let store = store(capacity: 3)
        for index in 0..<10 {
            _ = try await store.perform(
                scope: "a", key: "k\(index)", request: "r", now: start.addingTimeInterval(Double(index))
            ) { index }
        }
        XCTAssertEqual(store.count, 3)
        // The oldest keys are gone and the newest stay.
        let counter = Counter()
        _ = try await store.perform(scope: "a", key: "k9", request: "r", now: start.addingTimeInterval(20)) { counter.next() }
        XCTAssertEqual(counter.calls, 0)
    }

    // MARK: Wire format

    func testKeyRules() {
        XCTAssertTrue(CargoRemoteCommandRequest.isValidKey("7f6c1c1e-0000-4000-8000-000000000001"))
        XCTAssertTrue(CargoRemoteCommandRequest.isValidKey("a:b_c.d-1"))
        XCTAssertFalse(CargoRemoteCommandRequest.isValidKey(""))
        XCTAssertFalse(CargoRemoteCommandRequest.isValidKey(String(repeating: "a", count: 129)))
        XCTAssertFalse(CargoRemoteCommandRequest.isValidKey("a b"))
        XCTAssertFalse(CargoRemoteCommandRequest.isValidKey("a\u{00E9}"))
    }

    func testRetryKeysReuseAKeyUntilTheCommandFinishes() {
        let keys = CargoRetryKeys(lifetime: 600, capacity: 4)
        let command = CargoRemoteCommand.addTransfer(url: "magnet:?xt=urn:btih:abc")
        let first = keys.key(for: command, now: start)
        XCTAssertNotNil(first)
        XCTAssertEqual(keys.key(for: command, now: start.addingTimeInterval(30)), first)
        XCTAssertNotEqual(keys.key(for: .addTransfer(url: "magnet:?xt=urn:btih:def"), now: start), first)
        XCTAssertNotEqual(keys.key(for: command, now: start.addingTimeInterval(601)), first)
        keys.finish(command)
        XCTAssertNotEqual(keys.key(for: command, now: start.addingTimeInterval(700)), first)
        XCTAssertNil(keys.key(for: .refresh))
        XCTAssertNil(keys.key(for: .cancelTransfer(id: 3)))
    }

    func testWatchlistReleaseUsesItsRequestIDAsKey() {
        let id = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let command = CargoRemoteCommand.sendWatchlistRelease(imdbID: "tt1", url: "magnet:?xt=1", title: "T", requestID: id)
        XCTAssertEqual(CargoRetryKeys().key(for: command), "11111111-1111-1111-1111-111111111111")
    }

    func testCommandRequestFixturesKeepTheirWireFormat() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "RemoteWireCommandRequests", withExtension: "json"))
        let table = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for (name, value) in table {
            let json = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
            let request = try JSONDecoder().decode(CargoRemoteCommandRequest.self, from: json)
            XCTAssertEqual(try encoder.encode(request), json, name)
            // An old resident decodes the same body as a plain command and ignores the key.
            _ = try JSONDecoder().decode(CargoRemoteCommand.self, from: json)
        }
        XCTAssertEqual(table.count, 4)
        let keyless = try JSONDecoder().decode(CargoRemoteCommandRequest.self, from: Data(#"{"type":"addTransfer","url":"u"}"#.utf8))
        XCTAssertNil(keyless.idempotencyKey)
    }

    func testOldResidentSnapshotHasNoCommandResult() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "RemoteWireSnapshotInput", withExtension: "json"))
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        object.removeValue(forKey: "commandResult")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let snapshot = try decoder.decode(CargoRemoteSnapshot.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(snapshot.commandResult)
    }
}
