import CargoRemoteKit
import Foundation
import XCTest
@testable import Cargo

/// The resident side of cargo.ext.v1 (#396): client bounds, registry lifecycle, privacy, hooks,
/// the library import diff, and the CLI and MCP arguments.
@MainActor
final class ExtensionTests: XCTestCase {
    nonisolated private static let manifestJSON = #"""
    {"protocolVersion":1,"id":"org.example.archive","name":"Internet Archive","version":"1.0.0",
     "capabilities":{"catalogs":[{"id":"classic-scifi","name":"Classic Sci-Fi","kinds":["movie"]}],
     "titleActions":[{"id":"import","label":"Sources","kinds":["movie","tv"],"mode":"picker","supportsSeasonScope":true}],
     "jobs":{"enabled":true,"pollIntervalSeconds":10},"hooks":["library.imported","watchlist.added"]}}
    """#
    nonisolated private static let jobsJSON = #"""
    {"jobs":[{"id":"job_42","title":"Arrival (2016)","state":"running","progress":0.5,"actions":["cancel"]}]}
    """#
    nonisolated private static let token = "test-extension-token"

    // MARK: - Stub extension

    private final class StubExtension: @unchecked Sendable {
        private let lock = NSLock()
        private var _requests: [CargoAPIRequest] = []
        private var hookFailuresLeft: Int
        var respond: @Sendable (CargoAPIRequest) -> CargoAPIResponse?

        init(hookFailures: Int = 0, respond: @escaping @Sendable (CargoAPIRequest) -> CargoAPIResponse? = { _ in nil }) {
            hookFailuresLeft = hookFailures
            self.respond = respond
        }

        var requests: [CargoAPIRequest] { lock.withLock { _requests } }

        func handle(_ request: CargoAPIRequest) -> CargoAPIResponse {
            let failHook: Bool = lock.withLock {
                _requests.append(request)
                guard request.path == "/hooks", hookFailuresLeft > 0 else { return false }
                hookFailuresLeft -= 1
                return true
            }
            if failHook { return Self.json(503, #"{"error":{"code":"busy","message":"Try later."}}"#) }
            if let custom = respond(request) { return custom }
            switch request.path {
            case "/manifest": return Self.json(200, ExtensionTests.manifestJSON)
            case "/jobs": return Self.json(200, ExtensionTests.jobsJSON)
            case "/hooks": return Self.json(202, "{}")
            case "/actions/import/options":
                return Self.json(200, #"{"options":[{"id":"opt-1","title":"Arrival 1080p"}]}"#)
            case "/actions/import/run":
                return Self.json(200, #"{"outcome":"accepted","jobID":"job_43","message":"Import started."}"#)
            case "/jobs/job_42/action": return Self.json(200, #"{"ok":true}"#)
            default: return Self.json(404, #"{"error":{"code":"not_found","message":"No such route."}}"#)
            }
        }

        static func json(_ status: Int, _ body: String, headers: [String: String] = [:]) -> CargoAPIResponse {
            CargoAPIResponse(statusCode: status, requestID: UUID().uuidString, body: Data(body.utf8), headers: headers)
        }
    }

    private final class MemoryTokenStore: CargoExtensionTokenStore {
        var tokens: [String: String] = [:]
        func readExtensionToken(id: String) -> String? { tokens[id] }
        func saveExtensionToken(_ token: String, id: String) throws {
            tokens[id] = token.isEmpty ? nil : token
        }
        func deleteExtensionToken(id: String) throws { tokens[id] = nil }
    }

    private func startStub(_ stub: StubExtension) throws -> (CargoHTTPServer, String) {
        let server = CargoHTTPServer(configuration: .init(host: "127.0.0.1", port: 0)) { request in
            stub.handle(request)
        }
        try server.start()
        let port = try XCTUnwrap(server.localAddress?.port)
        return (server, "http://127.0.0.1:\(port)")
    }

    private func makeRegistry(
        client: CargoExtensionClient = CargoExtensionClient(hookRetryDelays: [.milliseconds(1), .milliseconds(1), .milliseconds(1)])
    ) -> (CargoExtensionRegistry, MemoryTokenStore, () -> [CargoRegisteredExtension]) {
        var saved: [CargoRegisteredExtension] = []
        let store = MemoryTokenStore()
        let registry = CargoExtensionRegistry(
            client: client, tokenStore: store,
            readRegistered: { saved }, saveRegistered: { saved = $0 }
        )
        return (registry, store, { saved })
    }

    // MARK: - Address rules

    func testBaseURLRulesKeepExtensionsOnThisMac() throws {
        XCTAssertEqual(
            try CargoExtensionClient.validatedBaseURL("http://127.0.0.1:41200/", allowNonLoopback: false).absoluteString,
            "http://127.0.0.1:41200"
        )
        XCTAssertNoThrow(try CargoExtensionClient.validatedBaseURL("http://localhost:41200", allowNonLoopback: false))
        XCTAssertNoThrow(try CargoExtensionClient.validatedBaseURL("http://[::1]:41200", allowNonLoopback: false))
        XCTAssertThrowsError(try CargoExtensionClient.validatedBaseURL("http://192.168.1.5:41200", allowNonLoopback: false)) {
            XCTAssertEqual($0 as? CargoExtensionClientError, .nonLoopbackNotAllowed("192.168.1.5"))
        }
        XCTAssertNoThrow(try CargoExtensionClient.validatedBaseURL("http://192.168.1.5:41200", allowNonLoopback: true))
        XCTAssertThrowsError(try CargoExtensionClient.validatedBaseURL("file:///etc/passwd", allowNonLoopback: true))
        XCTAssertThrowsError(try CargoExtensionClient.validatedBaseURL("http://user:pw@127.0.0.1:1", allowNonLoopback: false))
        XCTAssertThrowsError(try CargoExtensionClient.validatedBaseURL("http://127.0.0.1:1/?a=b", allowNonLoopback: false))
        XCTAssertFalse(CargoExtensionClient.isLoopbackHost("127.0.0.1.example.com"))
        XCTAssertFalse(CargoExtensionClient.isLoopbackHost("128.0.0.1"))
    }

    // MARK: - Client bounds

    func testClientSendsTheProtocolHeaderAndTheBearerToken() async throws {
        let stub = StubExtension()
        let (server, base) = try startStub(stub)
        defer { server.stop() }
        let manifest = try await CargoExtensionClient().fetchManifest(baseURL: try XCTUnwrap(URL(string: base)), token: Self.token)
        XCTAssertEqual(manifest.id, "org.example.archive")
        let request = try XCTUnwrap(stub.requests.first)
        XCTAssertEqual(request.headers["x-cargo-protocol"], "1")
        XCTAssertEqual(request.headers["authorization"], "Bearer \(Self.token)")
    }

    func testClientRefusesRedirects() async throws {
        let stub = StubExtension { request in
            request.path == "/manifest"
                ? StubExtension.json(302, "{}", headers: ["Location": "http://127.0.0.1:1/manifest"]) : nil
        }
        let (server, base) = try startStub(stub)
        defer { server.stop() }
        do {
            _ = try await CargoExtensionClient().fetchManifest(baseURL: try XCTUnwrap(URL(string: base)), token: nil)
            XCTFail("A redirect must fail.")
        } catch {
            XCTAssertEqual(error as? CargoExtensionClientError, .redirectBlocked)
        }
        XCTAssertEqual(stub.requests.count, 1)
    }

    func testClientStopsAnAnswerOverTheCap() async throws {
        let big = #"{"jobs":[],"pad":""# + String(repeating: "x", count: 8000) + #""}"#
        let stub = StubExtension { request in request.path == "/jobs" ? StubExtension.json(200, big) : nil }
        let (server, base) = try startStub(stub)
        defer { server.stop() }
        do {
            _ = try await CargoExtensionClient(maxResponseBytes: 1024).fetchJobs(baseURL: try XCTUnwrap(URL(string: base)), token: nil)
            XCTFail("An answer over the cap must fail.")
        } catch {
            XCTAssertEqual(error as? CargoExtensionClientError, .responseTooLarge)
        }
    }

    func testHookRetriesATransientFailureThreeTimesAtMost() async throws {
        let payload = CargoExtensionHookPayload(event: .watchlistAdded, title: CargoExtensionTitleRef(mediaType: .movie, tmdbID: 329865))
        let delays: [Duration] = [.milliseconds(1), .milliseconds(1), .milliseconds(1)]

        let recovers = StubExtension(hookFailures: 2)
        let (server, base) = try startStub(recovers)
        defer { server.stop() }
        let delivered = await CargoExtensionClient(hookRetryDelays: delays)
            .deliverHook(baseURL: try XCTUnwrap(URL(string: base)), token: nil, payload: payload)
        XCTAssertTrue(delivered)
        XCTAssertEqual(recovers.requests.filter { $0.path == "/hooks" }.count, 3)

        let broken = StubExtension(hookFailures: 10)
        let (brokenServer, brokenBase) = try startStub(broken)
        defer { brokenServer.stop() }
        let failed = await CargoExtensionClient(hookRetryDelays: delays)
            .deliverHook(baseURL: try XCTUnwrap(URL(string: brokenBase)), token: nil, payload: payload)
        XCTAssertFalse(failed)
        XCTAssertEqual(broken.requests.filter { $0.path == "/hooks" }.count, 4)

        let refused = StubExtension { request in
            request.path == "/hooks" ? StubExtension.json(400, #"{"error":{"code":"bad","message":"No."}}"#) : nil
        }
        let (refusedServer, refusedBase) = try startStub(refused)
        defer { refusedServer.stop() }
        let notRetried = await CargoExtensionClient(hookRetryDelays: delays)
            .deliverHook(baseURL: try XCTUnwrap(URL(string: refusedBase)), token: nil, payload: payload)
        XCTAssertFalse(notRetried)
        XCTAssertEqual(refused.requests.filter { $0.path == "/hooks" }.count, 1)
    }

    // MARK: - Registry

    func testRegistryLifecycleKeepsTheTokenOutOfStateAndSummaries() async throws {
        let stub = StubExtension()
        let (server, base) = try startStub(stub)
        defer { server.stop() }
        let (registry, tokens, saved) = makeRegistry()

        let summary = try await registry.register(urlString: base, token: " \(Self.token) ", allowNonLoopback: false)
        XCTAssertEqual(summary.id, "org.example.archive")
        XCTAssertTrue(summary.online)
        XCTAssertTrue(summary.supportsJobs)
        XCTAssertEqual(tokens.tokens["org.example.archive"], Self.token)
        XCTAssertEqual(saved().map(\.id), ["org.example.archive"])
        XCTAssertEqual(saved().first?.hasToken, true)

        // state.json holds the URL and no token. Clients get neither.
        let state = String(decoding: try JSONEncoder().encode(saved()), as: UTF8.self)
        XCTAssertFalse(state.contains(Self.token))
        let wire = String(decoding: try JSONEncoder().encode(registry.summaries()), as: UTF8.self)
            + String(decoding: try JSONEncoder().encode(registry.externalJobs()), as: UTF8.self)
        XCTAssertFalse(wire.contains(Self.token))
        XCTAssertFalse(wire.contains("127.0.0.1"))

        XCTAssertEqual(registry.externalJobs().map(\.id), ["org.example.archive:job_42"])

        let removed = try registry.remove(id: "org.example.archive")
        XCTAssertEqual(removed.id, "org.example.archive")
        XCTAssertTrue(saved().isEmpty)
        XCTAssertNil(tokens.tokens["org.example.archive"])
        XCTAssertTrue(registry.summaries().isEmpty)
        XCTAssertTrue(registry.externalJobs().isEmpty)
    }

    func testRegistrySavesNothingWhenTheManifestFails() async throws {
        let stub = StubExtension { request in
            request.path == "/manifest" ? StubExtension.json(200, #"{"protocolVersion":2,"id":"x","name":"X","version":"1"}"#) : nil
        }
        let (server, base) = try startStub(stub)
        defer { server.stop() }
        let (registry, tokens, saved) = makeRegistry()
        do {
            _ = try await registry.register(urlString: base, token: Self.token, allowNonLoopback: false)
            XCTFail("A manifest for another protocol must fail.")
        } catch {}
        XCTAssertTrue(saved().isEmpty)
        XCTAssertTrue(tokens.tokens.isEmpty)
    }

    func testRegistryRunsActionsAndJobActionsThroughTheManifest() async throws {
        let stub = StubExtension()
        let (server, base) = try startStub(stub)
        defer { server.stop() }
        let (registry, _, _) = makeRegistry()
        _ = try await registry.register(urlString: base, token: nil, allowNonLoopback: false)

        let movie = CargoExtensionTitleRef(mediaType: .movie, tmdbID: 329865, title: "Arrival", year: 2016)
        let options = try await registry.fetchActionOptions(extensionID: "org.example.archive", actionID: "import", title: movie)
        XCTAssertEqual(options.options.map(\.id), ["opt-1"])

        let run = try await registry.runAction(
            extensionID: "org.example.archive", actionID: "import",
            request: CargoExtensionRunRequest(requestID: UUID(), title: movie, optionID: "opt-1")
        )
        XCTAssertEqual(run.jobID, "job_43")

        // A picker action needs an option, and the action must take the scope.
        do {
            _ = try await registry.runAction(
                extensionID: "org.example.archive", actionID: "import",
                request: CargoExtensionRunRequest(requestID: UUID(), title: movie, optionID: nil)
            )
            XCTFail("A picker action without an option must fail.")
        } catch {}
        let episode = CargoExtensionTitleRef(mediaType: .tv, tmdbID: 1396, season: 1, episode: 2)
        XCTAssertThrowsError(try CargoExtensionRegistry.validatedAction(
            actionID: "import", title: episode,
            in: try XCTUnwrap(try JSONDecoder().decode(CargoExtensionManifest.self, from: Data(Self.manifestJSON.utf8)).validated())
        ))

        let result = try await registry.performJobAction(extensionID: "org.example.archive", jobID: "job_42", action: .cancel)
        XCTAssertTrue(result.ok)

        do {
            _ = try await registry.fetchCatalog(
                extensionID: "org.example.archive", catalogID: "missing",
                request: CargoExtensionCatalogRequest(kind: .movie)
            )
            XCTFail("An unknown catalog must fail.")
        } catch {
            XCTAssertEqual(error as? CargoExtensionRegistryError, .catalogNotFound("missing"))
        }
    }

    func testRegistrySetupSendsOnlyDeclaredFieldsAndKeepsNoSecret() async throws {
        let manifest = #"""
        {"protocolVersion":1,"id":"org.example.setup","name":"Setup Demo","version":"1.0.0","capabilities":{},
         "setup":{"steps":[
           {"id":"enter-key","kind":"enter","title":"Paste the key","fields":[
             {"id":"username","label":"Username","kind":"text","required":true},
             {"id":"apiKey","label":"API key","kind":"secret","required":true}]},
           {"id":"test","kind":"test","title":"Test"}]}}
        """#
        let stub = StubExtension(respond: { request in
            switch request.path {
            case "/manifest": return StubExtension.json(200, manifest)
            case "/setup/status": return StubExtension.json(200, #"{"completedSteps":0}"#)
            case "/setup/configure":
                return StubExtension.json(200, #"{"completedSteps":1,"fieldValues":{"username":"mz00"}}"#)
            case "/setup/test": return StubExtension.json(200, #"{"ok":false,"message":"Key refused.","completedSteps":1}"#)
            default: return nil
            }
        })
        let (server, base) = try startStub(stub)
        defer { server.stop() }
        let (registry, _, _) = makeRegistry()
        _ = try await registry.register(urlString: base, token: nil, allowNonLoopback: false)
        let id = "org.example.setup"

        // A required field must be filled, a step must be an enter step, and a field that the step does not declare never leaves.
        do {
            try await registry.configureSetup(extensionID: id, stepID: "enter-key", values: ["username": "mz00"])
            XCTFail("A missing required field must fail.")
        } catch {
            XCTAssertEqual(error as? CargoExtensionRegistryError, .invalidRequest("Enter API key."))
        }
        do {
            try await registry.configureSetup(extensionID: id, stepID: "test", values: [:])
            XCTFail("A test step takes no values.")
        } catch {
            XCTAssertTrue(error is CargoExtensionRegistryError)
        }
        try await registry.configureSetup(
            extensionID: id, stepID: "enter-key", values: ["username": "mz00", "apiKey": "k-123", "extra": "x"]
        )
        let sent = try XCTUnwrap(stub.requests.last { $0.path == "/setup/configure" })
        let body = String(decoding: sent.body, as: UTF8.self)
        XCTAssertTrue(body.contains("apiKey") && !body.contains("extra"))

        var card = try XCTUnwrap(registry.setupCard(for: id))
        XCTAssertEqual(card.completedSteps, 1)
        XCTAssertEqual(card.fieldValues, ["username": "mz00"])
        XCTAssertFalse(String(describing: card).contains("k-123"))

        let reply = try await registry.testSetup(extensionID: id)
        XCTAssertFalse(reply.ok)
        card = try XCTUnwrap(registry.setupCard(for: id))
        XCTAssertTrue(card.testFailed)
        XCTAssertEqual(card.resultLine, "Key refused.")
    }

    func testRegistryMarksAnExtensionOfflineAndKeepsItsJobs() async throws {
        let stub = StubExtension()
        let (server, base) = try startStub(stub)
        let (registry, _, _) = makeRegistry()
        _ = try await registry.register(urlString: base, token: nil, allowNonLoopback: false)
        server.stop()

        _ = try await registry.refresh(id: "org.example.archive")
        let summary = try XCTUnwrap(registry.summaries().first)
        XCTAssertFalse(summary.online)
        XCTAssertEqual(summary.lastError, "Cargo could not reach the extension.")
        XCTAssertEqual(registry.externalJobs().count, 1)
    }

    func testRegistryDeliversHooksOnlyToExtensionsThatDeclareThem() async throws {
        let stub = StubExtension()
        let (server, base) = try startStub(stub)
        defer { server.stop() }
        let (registry, _, _) = makeRegistry()
        _ = try await registry.register(urlString: base, token: Self.token, allowNonLoopback: false)

        let title = CargoExtensionTitleRef(mediaType: .movie, tmdbID: 329865)
        let added = await registry.deliverHook(event: .watchlistAdded, title: title)
        XCTAssertEqual(added, ["org.example.archive": true])
        let completed = await registry.deliverHook(event: .playbackCompleted, title: title)
        XCTAssertEqual(completed, [:])
        let hook = try XCTUnwrap(stub.requests.last { $0.path == "/hooks" })
        XCTAssertEqual(hook.headers["authorization"], "Bearer \(Self.token)")
        let payload = try JSONDecoder.iso8601.decode(CargoExtensionHookPayload.self, from: hook.body)
        XCTAssertEqual(payload.event, .watchlistAdded)
    }

    // MARK: - Library import diff

    func testLibraryImportEventsListNewTitlesAndNewEpisodes() {
        func item(_ id: String, _ kind: Cargo.LibraryItem.Kind, episodes: [Int: [Int]] = [:]) -> Cargo.LibraryItem {
            Cargo.LibraryItem(
                id: id, kind: kind, title: id, year: 2020, relativePath: id, sizeBytes: 1,
                addedAt: Date(timeIntervalSince1970: 0), episodes: episodes
            )
        }
        let before: [Cargo.LibraryItem] = [item("movie:A (2020)", .movie), item("show:B (2020)", .show, episodes: [1: [1, 2]])]
        let after: [Cargo.LibraryItem] = Array(before.dropLast()) + [
            item("show:B (2020)", .show, episodes: [1: [1, 2, 3], 2: [1]]),
            item("movie:C (2020)", .movie),
            item("video:D", .video)
        ]
        let events = CargoCoordinator.libraryImportEvents(previous: before, current: after)
        XCTAssertEqual(events.map { $0.item.id }, ["show:B (2020)", "show:B (2020)", "movie:C (2020)"])
        XCTAssertEqual(events.compactMap { $0.episode }, [
            CargoExtensionHookEpisode(season: 1, episode: 3), CargoExtensionHookEpisode(season: 2, episode: 1)
        ])

        // A first scan and a mass appearance send nothing.
        XCTAssertTrue(CargoCoordinator.libraryImportEvents(previous: [], current: after).isEmpty)
        let many = (0..<30).map { item("movie:M\($0) (2020)", .movie) }
        XCTAssertTrue(CargoCoordinator.libraryImportEvents(previous: before, current: before + many).isEmpty)
    }

    // MARK: - CLI and MCP

    func testCLIParsesExtensionCommands() throws {
        XCTAssertEqual(try CargoCLI.parseExtensionCommand([]), .list)
        XCTAssertEqual(try CargoCLI.parseExtensionCommand(["list"]), .list)
        XCTAssertEqual(try CargoCLI.parseExtensionCommand(["setup-save", "demo", "enter-key"]), .setupSave(id: "demo", stepID: "enter-key"))
        XCTAssertEqual(try CargoCLI.parseExtensionCommand(["setup-test", "demo"]), .setupTest(id: "demo"))
        XCTAssertThrowsError(try CargoCLI.parseExtensionCommand(["setup-save", "demo"]))
        XCTAssertEqual(
            try CargoCLI.parseExtensionCommand(["add", "http://127.0.0.1:41200", "--token"]),
            .add(url: "http://127.0.0.1:41200", readsToken: true, allowNonLoopback: false)
        )
        XCTAssertEqual(
            try CargoCLI.parseExtensionCommand(["add", "--allow-remote", "http://host.ts.net:41200"]),
            .add(url: "http://host.ts.net:41200", readsToken: false, allowNonLoopback: true)
        )
        // A token never comes from an argument.
        XCTAssertThrowsError(try CargoCLI.parseExtensionCommand(["add", "http://127.0.0.1:1", "secret"]))
        XCTAssertThrowsError(try CargoCLI.parseExtensionCommand(["add", "http://127.0.0.1:1", "--token=secret"]))
        XCTAssertEqual(try CargoCLI.parseExtensionCommand(["remove", "org.example.archive"]), .remove(id: "org.example.archive"))
        XCTAssertThrowsError(try CargoCLI.parseExtensionCommand(["remove", "../x"]))
        XCTAssertEqual(try CargoCLI.parseExtensionCommand(["refresh"]), .refresh(id: nil))
        XCTAssertEqual(try CargoCLI.parseExtensionCommand(["jobs"]), .jobs)
        XCTAssertEqual(
            try CargoCLI.parseExtensionCommand(["job", "org.example.archive:job_42", "retry"]),
            .jobAction(extensionID: "org.example.archive", jobID: "job_42", action: .retry)
        )
        XCTAssertThrowsError(try CargoCLI.parseExtensionCommand(["job", "org.example.archive:job_42", "delete"]))
        XCTAssertThrowsError(try CargoCLI.parseExtensionCommand(["job", "job_42", "retry"]))
    }

    /// The verbs that drive the reference extension end to end (#397): catalog, options and run.
    func testCLIParsesCatalogOptionsAndRun() throws {
        XCTAssertEqual(
            try CargoCLI.parseExtensionCommand(["catalog", "app.cargo.watch-folder:folder"]),
            .catalog(extensionID: "app.cargo.watch-folder", catalogID: "folder", kind: .movie, page: 1)
        )
        XCTAssertEqual(
            try CargoCLI.parseExtensionCommand(["catalog", "app.cargo.watch-folder:folder", "tv", "--page", "2"]),
            .catalog(extensionID: "app.cargo.watch-folder", catalogID: "folder", kind: .tv, page: 2)
        )
        XCTAssertThrowsError(try CargoCLI.parseExtensionCommand(["catalog", "folder"]))
        XCTAssertThrowsError(try CargoCLI.parseExtensionCommand(["catalog", "a:folder", "--page", "0"]))

        let title = CargoExtensionTitleRef(
            mediaType: .movie, tmdbID: 10331, imdbID: "tt0063350", title: "Night of the Living Dead", year: 1968
        )
        XCTAssertEqual(
            try CargoCLI.parseExtensionCommand([
                "options", "app.cargo.watch-folder:import", "movie", "--tmdb", "10331", "--imdb", "tt0063350",
                "--title", "Night of the Living Dead", "--year", "1968"
            ]),
            .options(extensionID: "app.cargo.watch-folder", actionID: "import", title: title)
        )
        XCTAssertEqual(
            try CargoCLI.parseExtensionCommand([
                "run", "app.cargo.watch-folder:import", "movie", "--tmdb", "10331", "--imdb", "tt0063350",
                "--title", "Night of the Living Dead", "--year", "1968", "--option", "f0123456789abcdef"
            ]),
            .run(extensionID: "app.cargo.watch-folder", actionID: "import", title: title, optionID: "f0123456789abcdef")
        )
        // A title needs an ID or a name, and options takes no --option.
        XCTAssertThrowsError(try CargoCLI.parseExtensionCommand(["options", "a:import", "movie", "--year", "1968"]))
        XCTAssertThrowsError(try CargoCLI.parseExtensionCommand(["options", "a:import", "movie", "--title", "X", "--option", "o"]))
        XCTAssertThrowsError(try CargoCLI.parseExtensionCommand(["run", "a:import", "person", "--title", "X"]))
        XCTAssertThrowsError(try CargoCLI.parseExtensionCommand(["run", "a:import", "movie", "--imdb", "nm0001"]))
        XCTAssertThrowsError(try CargoCLI.parseExtensionCommand(["run", "a:import", "movie", "--tmdb"]))
    }

    func testMCPToolsCannotSetATokenOrRemoveAnExtension() throws {
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_extensions", input: [:]), ["extensions", "list"])
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_extensions", input: ["action": "add", "url": "http://127.0.0.1:41200", "token": "x"]),
            ["extensions", "add", "http://127.0.0.1:41200"]
        )
        XCTAssertThrowsError(try CargoMCP.cliArguments(forTool: "cargo_extensions", input: ["action": "remove", "id": "a"]))
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_jobs", input: ["action": "cancel", "job": "org.example.archive:job_42"]),
            ["extensions", "job", "org.example.archive:job_42", "cancel"]
        )
        XCTAssertEqual(try CargoMCP.cliArguments(forTool: "cargo_jobs", input: [:]), ["extensions", "jobs"])
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_extensions", input: ["action": "catalog", "target": "a:folder", "page": 2]),
            ["extensions", "catalog", "a:folder", "movie", "--page", "2"]
        )
        XCTAssertEqual(
            try CargoMCP.cliArguments(forTool: "cargo_extensions", input: [
                "action": "run", "target": "a:import", "kind": "movie", "tmdb_id": 10331, "title": "Night", "option": "f1"
            ]),
            ["extensions", "run", "a:import", "movie", "--tmdb", "10331", "--title", "Night", "--option", "f1"]
        )
        XCTAssertThrowsError(try CargoMCP.cliArguments(forTool: "cargo_extensions", input: ["action": "options", "target": "a:import"]))
    }
}

private extension JSONDecoder {
    static var iso8601: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
