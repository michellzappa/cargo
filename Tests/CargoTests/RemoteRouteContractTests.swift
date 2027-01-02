import CargoRemoteKit
import Foundation
import XCTest
@testable import Cargo

/// One table of every route of the resident API (#409). A route that the router gains must get a row.
///
/// The checks never run a handler. A wrong HTTP method answers 405 only after the token check, so a 405
/// proves that the token opened the route, and a 401 or 403 proves that it did not. Public routes are
/// the exception: their own method runs, and the test asserts only that the answer is not a refusal.
@MainActor
final class RemoteRouteContractTests: XCTestCase {
    // MARK: - The table

    enum Access {
        /// A device token, the shared token or the CLI token opens it.
        case token
        /// Open without a token for `GET`. Every other method needs a token.
        case publicRead
        /// Open without a token for `POST` (a screen has no token yet). Every other method needs a token.
        case publicPost
        /// A device token or the CLI token opens it. The shared token gets 403 (#358).
        case deviceOrCLI
        /// Open without a token for `GET` and `HEAD`. The name or session in the path is the capability.
        case capability
        /// Only the CLI token from a loopback address opens it. No paired client's token does.
        case localOnly
        /// Only the feed token in the query opens it. No bearer token does.
        case calendarFeed
    }

    struct Row {
        /// The path of the request. A prefix route uses a sample path below the prefix.
        let path: String
        let access: Access
        /// How the `switch` in `route(_:)` (or the `Self.local...Path` constant) names the route.
        /// A path literal stays as it is. A symbol is `symbol:<name>`. Nil: the route is not in the scan.
        let source: String?

        init(_ path: String, _ access: Access = .token, source: String? = "") {
            self.path = path
            self.access = access
            self.source = source == "" ? path : source
        }
    }

    static let rows: [Row] = [
        Row("/v1/discovery", .publicRead),
        Row("/v1/health"),
        Row("/v1/connection/metrics"),
        Row("/v1/diagnostics/streams"),
        Row("/v1/diagnostics/keyframes"),
        Row("/v1/state"),
        Row("/v1/events"),
        Row("/v1/presence"),
        Row("/v1/presence/register"),
        Row("/v1/presence/heartbeat"),
        Row("/v1/presence/unregister"),
        Row("/v1/pairing/requests", .publicPost),
        Row("/v1/pairing/poll", .publicPost),
        Row("/v1/pairing/approve", .deviceOrCLI),
        Row("/v1/pairing/deny", .deviceOrCLI),
        Row("/v1/players"),
        Row("/v1/screens"),
        Row("/v1/screens/wake"),
        Row("/v1/screens/sleep"),
        Row("/v1/players/state"),
        Row("/v1/players/state/withdraw"),
        Row("/v1/players/commands"),
        Row("/v1/players/commands/next"),
        Row("/v1/transfers"),
        Row("/v1/files"),
        Row("/v1/inbox"),
        Row("/v1/inbox/scan"),
        Row("/v1/library"),
        Row("/v1/watchlist"),
        Row("/v1/subscriptions"),
        Row("/v1/ledger"),
        Row("/v1/theater"),
        Row("/v1/playback/sessions"),
        Row("/v1/playback/sessions/revoke"),
        Row("/v1/playback/progress"),
        Row("/v1/playback/errors"),
        Row("/v1/playback/sessions/history"),
        Row("/v1/playback/health"),
        Row("/v1/playback/check"),
        Row("/v1/playback/markers"),
        Row(CargoSeekPreviewRequest.path, source: "symbol:CargoSeekPreviewRequest"),
        Row(CargoSubtitleSearchRequest.path, source: "symbol:CargoSubtitleSearchRequest"),
        Row(CargoSubtitleGetRequest.path, source: "symbol:CargoSubtitleGetRequest"),
        Row(CargoSubtitleBestRequest.path, source: "symbol:CargoSubtitleBestRequest"),
        Row(CargoLocalVideoArt.apiPrefix + "abc.jpg", .capability, source: "symbol:CargoLocalVideoArt.apiPrefix"),
        Row("/v1/playback/stream/test-session/index.m3u8", .capability, source: "/v1/playback/stream/"),
        Row("/v1/discover/search"),
        Row("/v1/youtube/search"),
        Row("/v1/youtube/discover"),
        Row("/v1/youtube/seeds"),
        Row("/v1/youtube/feedback"),
        Row("/v1/youtube/video"),
        Row(CargoTitleTriviaRequest.path, source: "symbol:CargoTitleTriviaRequest"),
        Row(CargoTitleConnectionsRequest.path, source: "symbol:CargoTitleConnectionsRequest"),
        Row("/v1/youtube/channel"),
        Row("/v1/imdb-lite/title"),
        Row("/v1/imdb-lite/season"),
        Row("/v1/imdb-lite/search"),
        Row("/v1/imdb-lite/genres"),
        Row("/v1/imdb-lite/recent"),
        Row("/v1/discover/query"),
        Row("/v1/discover/streamers"),
        Row("/v1/discover/keywords"),
        Row("/v1/discover/collections"),
        Row("/v1/discover/networks"),
        Row("/v1/discover/views"),
        Row("/v1/discover/custom-networks"),
        Row("/v1/discover/recommendations"),
        Row("/v1/discover/destinations"),
        Row("/v1/discover/destination"),
        Row("/v1/services"),
        Row("/v1/services/set"),
        Row("/v1/availability"),
        Row("/v1/library/files"),
        Row("/v1/services/watchlist"),
        Row("/v1/tonight"),
        Row("/v1/digest"),
        Row("/v1/diary"),
        Row("/v1/diary/year"),
        Row("/v1/diary/export"),
        Row("/v1/imdb-lite/companies"),
        Row("/v1/imdb-lite/trending"),
        Row("/v1/imdb-lite/person"),
        Row("/v1/imdb-lite/people"),
        Row("/v1/imdb-lite/bookmark"),
        Row("/v1/list-import/extract"),
        Row("/v1/list-import/progress"),
        Row("/v1/list-import/cancel"),
        Row("/v1/list-import/confirm"),
        Row("/v1/list-sources"),
        Row("/v1/list-sources/follow"),
        Row("/v1/list-sources/unfollow"),
        Row("/v1/list-sources/pause"),
        Row("/v1/list-sources/check"),
        Row("/v1/quality/profile"),
        Row("/v1/quality/upgrades"),
        Row("/v1/extensions"),
        Row("/v1/extensions/jobs"),
        Row("/v1/extensions/demo/catalogs/main", source: "/v1/extensions/"),
        Row("/v1/commands"),
        Row(CargoRemoteAPIRouter.localTheaterSharePath, .localOnly),
        Row(CargoRemoteAPIRouter.localYouTubePath, .localOnly),
        Row(CargoRemoteAPIRouter.localSettingsPath, .localOnly),
        Row(CargoRemoteAPIRouter.localDevicesPath, .localOnly),
        Row(CargoRemoteAPIRouter.localDevicesRevokePath, .localOnly),
        Row(CargoRemoteAPIRouter.localExtensionsPath, .localOnly),
        Row(CargoRemoteAPIRouter.localCalendarPath, .localOnly),
        Row(CargoCalendarFeed.path, .calendarFeed, source: nil),
    ]

    /// The `switch` names these paths by a constant, not a literal.
    static let symbolValues: [String: String] = [
        "symbol:CargoSeekPreviewRequest": CargoSeekPreviewRequest.path,
        "symbol:CargoSubtitleSearchRequest": CargoSubtitleSearchRequest.path,
        "symbol:CargoSubtitleGetRequest": CargoSubtitleGetRequest.path,
        "symbol:CargoSubtitleBestRequest": CargoSubtitleBestRequest.path,
        "symbol:CargoTitleTriviaRequest": CargoTitleTriviaRequest.path,
        "symbol:CargoTitleConnectionsRequest": CargoTitleConnectionsRequest.path,
        "symbol:CargoLocalVideoArt.apiPrefix": CargoLocalVideoArt.apiPrefix,
    ]

    // MARK: - Setup

    private let sharedToken = "shared-resident-token"
    private let cliToken = "local-cli-token"
    private let remoteAddress = "10.0.0.9"
    private let loopback = "127.0.0.1"

    private struct World {
        let router: CargoRemoteAPIRouter
        let deviceToken: String
    }

    private func makeWorld(controller: CargoRemoteControlling? = nil) -> World {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("RemoteRouteContractTests-\(UUID().uuidString)", isDirectory: true)
        let coordinator = CargoCoordinator(store: CargoStore(stateURL: directory.appendingPathComponent("state.json")))
        let devices = CargoPairedDevices()
        let phone = devices.issue(name: "Phone", platform: "iOS", method: .pairingLink)
        let router = CargoRemoteAPIRouter(
            controller: controller ?? CargoRemoteController(coordinator: coordinator),
            token: sharedToken,
            localCLIToken: cliToken,
            networkScope: .localNetwork,
            pairedDevices: devices,
            presenceRegistry: CargoRemotePresenceRegistry(residentName: "Test Mac")
        )
        return World(router: router, deviceToken: phone.token)
    }

    private func call(
        _ router: CargoRemoteAPIRouter, _ method: String, _ path: String, token: String?, address: String,
        body: Data = Data()
    ) async -> Int {
        var headers: [String: String] = [:]
        if let token { headers["authorization"] = "Bearer \(token)" }
        return await router.handle(CargoAPIRequest(
            method: method, uri: path, headers: headers, body: body, remoteAddress: address
        )).statusCode
    }

    // MARK: - The table covers the router

    /// Reads the router source and compares its routes with the table, both ways.
    func testTableMatchesTheRoutesInTheRouterSource() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(
            contentsOf: root.appendingPathComponent("Sources/Cargo/Services/CargoRemoteAPI.swift"), encoding: .utf8
        )
        var found = Set<String>()
        let literal = try NSRegularExpression(pattern: #""(/v1/[^"]*)""#)
        let symbolCase = try NSRegularExpression(pattern: #"^\s*case ([A-Za-z]+Request)\.path:"#)
        let prefixSymbol = try NSRegularExpression(pattern: #"^\s*case let path where path\.hasPrefix\(([A-Za-z.]+)\)"#)
        for line in source.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            let range = NSRange(line.startIndex..., in: line)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("case ") || trimmed.contains("static let local") {
                for match in literal.matches(in: line, range: range) {
                    found.insert(String(line[Range(match.range(at: 1), in: line)!]))
                }
            }
            if let match = symbolCase.firstMatch(in: line, range: range) {
                found.insert("symbol:" + String(line[Range(match.range(at: 1), in: line)!]))
            }
            if let match = prefixSymbol.firstMatch(in: line, range: range) {
                found.insert("symbol:" + String(line[Range(match.range(at: 1), in: line)!]))
            }
        }
        let tabled = Set(Self.rows.compactMap(\.source))
        XCTAssertEqual(
            found.subtracting(tabled).sorted(), [],
            "The router has routes that RemoteRouteContractTests.rows lacks. Add a row for each."
        )
        XCTAssertEqual(
            tabled.subtracting(found).sorted(), [],
            "RemoteRouteContractTests.rows has routes that the router no longer has. Remove the row."
        )
        XCTAssertGreaterThan(found.count, 80)
        for (symbol, value) in Self.symbolValues {
            XCTAssertTrue(value.hasPrefix("/v1/"), "\(symbol) is not a /v1 path")
        }
    }

    func testEveryRowHasAUniquePath() {
        let paths = Self.rows.map(\.path)
        XCTAssertEqual(paths.count, Set(paths).count)
    }

    // MARK: - Who opens which route

    func testNoTokenAndAWrongTokenNeverOpenAnyRoute() async {
        let world = makeWorld()
        for row in Self.rows {
            // DELETE is a method that no route serves, so only a refusal at the token check can answer 401.
            for token in [nil, "wrong-token"] as [String?] {
                let status = await call(world.router, "DELETE", row.path, token: token, address: remoteAddress)
                XCTAssertEqual(status, 401, "DELETE \(row.path) with token \(token ?? "none")")
            }
        }
    }

    func testTheRightTokenPassesTheTokenCheckOfEveryRoute() async {
        let world = makeWorld()
        for row in Self.rows {
            switch row.access {
            case .token, .publicRead, .publicPost, .deviceOrCLI, .capability:
                for (name, token, address) in [
                    ("device", world.deviceToken, remoteAddress),
                    ("shared", sharedToken, remoteAddress),
                    ("cli", cliToken, loopback),
                ] {
                    let status = await call(world.router, "DELETE", row.path, token: token, address: address)
                    XCTAssertEqual(status, 405, "DELETE \(row.path) with the \(name) token")
                }
            case .localOnly:
                let status = await call(world.router, "DELETE", row.path, token: cliToken, address: loopback)
                XCTAssertEqual(status, 405, "DELETE \(row.path) with the CLI token on loopback")
            case .calendarFeed:
                break
            }
        }
    }

    func testLocalRoutesRefuseEveryTokenButTheLoopbackCLIToken() async {
        let world = makeWorld()
        for row in Self.rows where row.access == .localOnly {
            for (name, token, address) in [
                ("device", world.deviceToken, remoteAddress),
                ("shared", sharedToken, remoteAddress),
                ("device on loopback", world.deviceToken, loopback),
                ("shared on loopback", sharedToken, loopback),
                ("cli from the network", cliToken, remoteAddress),
            ] {
                for method in ["GET", "POST"] {
                    let status = await call(world.router, method, row.path, token: token, address: address)
                    XCTAssertEqual(status, 401, "\(method) \(row.path) with the \(name) token")
                }
            }
        }
    }

    func testCalendarFeedIgnoresEveryBearerToken() async {
        let world = makeWorld()
        for (token, address) in [(world.deviceToken, remoteAddress), (sharedToken, remoteAddress), (cliToken, loopback)] {
            let status = await call(world.router, "GET", CargoCalendarFeed.path, token: token, address: address)
            XCTAssertEqual(status, 401)
        }
        // A token in the query that does not match the feed token does not open it.
        let wrongQuery = await call(
            world.router, "GET", CargoCalendarFeed.path + "?token=not-the-feed-token", token: nil, address: remoteAddress
        )
        XCTAssertEqual(wrongQuery, 401)
        // The feed token opens no other route.
        let other = await call(world.router, "GET", "/v1/state?token=not-the-feed-token", token: nil, address: remoteAddress)
        XCTAssertEqual(other, 401)
    }

    func testOnlyAPairedDeviceOrTheCLIMayDecideAPairing() async {
        let world = makeWorld()
        for path in ["/v1/pairing/approve", "/v1/pairing/deny"] {
            let shared = await call(world.router, "POST", path, token: sharedToken, address: remoteAddress)
            XCTAssertEqual(shared, 403, path)
            for (token, address) in [(world.deviceToken, remoteAddress), (cliToken, loopback)] {
                let status = await call(world.router, "POST", path, token: token, address: address)
                XCTAssertNotEqual(status, 401, path)
                XCTAssertNotEqual(status, 403, path)
            }
        }
    }

    // MARK: - The public routes

    func testPublicRoutesAnswerWithoutAToken() async {
        let world = makeWorld()
        let discovery = await call(world.router, "GET", "/v1/discovery", token: nil, address: remoteAddress)
        XCTAssertEqual(discovery, 200)
        // An empty body is a bad request, never a refusal. A screen has no token yet.
        for path in ["/v1/pairing/requests", "/v1/pairing/poll"] {
            let status = await call(world.router, "POST", path, token: nil, address: remoteAddress)
            XCTAssertEqual(status, 400, path)
        }
        // A pending list is not public.
        let pending = await call(world.router, "GET", "/v1/pairing/requests", token: nil, address: remoteAddress)
        XCTAssertEqual(pending, 401)
        // A stream or a thumbnail needs no token. The session or the name is the capability.
        for row in Self.rows where row.access == .capability {
            let status = await call(world.router, "GET", row.path, token: nil, address: remoteAddress)
            XCTAssertNotEqual(status, 401, row.path)
            XCTAssertNotEqual(status, 403, row.path)
            let write = await call(world.router, "POST", row.path, token: nil, address: remoteAddress)
            XCTAssertEqual(write, 401, row.path)
        }
    }

    func testEachRouteOffersOnlyItsMethod() async {
        let world = makeWorld()
        // The other of GET and POST answers 405 for a route that has one method.
        let getOnly = [
            "/v1/health", "/v1/state", "/v1/events", "/v1/presence", "/v1/players", "/v1/screens", "/v1/transfers",
            "/v1/files", "/v1/inbox", "/v1/library", "/v1/watchlist", "/v1/subscriptions", "/v1/ledger",
            "/v1/theater", "/v1/discover/destinations", "/v1/extensions", "/v1/extensions/jobs",
            "/v1/playback/sessions/history", "/v1/players/commands/next", "/v1/diagnostics/streams",
        ]
        for path in getOnly {
            let status = await call(world.router, "POST", path, token: world.deviceToken, address: remoteAddress)
            XCTAssertEqual(status, 405, "POST \(path)")
        }
        let postOnly = [
            "/v1/commands", "/v1/inbox/scan", "/v1/presence/register", "/v1/pairing/poll", "/v1/playback/sessions",
            "/v1/playback/check", "/v1/discover/search", "/v1/imdb-lite/title", "/v1/discover/query",
            "/v1/services/set", "/v1/library/files", "/v1/list-import/confirm", "/v1/youtube/search",
            CargoSubtitleBestRequest.path, "/v1/extensions/demo/catalogs/main",
        ]
        for path in postOnly {
            let status = await call(world.router, "GET", path, token: world.deviceToken, address: remoteAddress)
            XCTAssertEqual(status, 405, "GET \(path)")
        }
        let pathsInTable = Set(Self.rows.map(\.path))
        for path in getOnly + postOnly {
            XCTAssertTrue(pathsInTable.contains(path), "\(path) is not in the table")
        }
    }

    func testRightTokensGetARealAnswerFromTheHealthRoute() async {
        let world = makeWorld()
        for (token, address) in [(world.deviceToken, remoteAddress), (sharedToken, remoteAddress), (cliToken, loopback)] {
            let status = await call(world.router, "GET", "/v1/health", token: token, address: address)
            XCTAssertEqual(status, 200)
        }
    }

    // MARK: - Command retries

    private func commandBody(_ command: CargoRemoteCommand, key: String?) throws -> Data {
        try JSONEncoder().encode(CargoRemoteCommandRequest(command, idempotencyKey: key))
    }

    private func decodeSnapshot(_ response: CargoAPIResponse) throws -> CargoRemoteSnapshot {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let envelope = try decoder.decode(CargoAPIEnvelope<CargoRemoteSnapshot>.self, from: response.body)
        return try XCTUnwrap(envelope.data)
    }

    /// A repeated command with one idempotency key runs once. The second answer is the first result again.
    func testRepeatedKeyedCommandsRunOnce() async throws {
        let commands: [CargoRemoteCommand] = [
            .addTransfer(url: "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567"),
            .sendChillRelease(url: "https://chill.example/release/1", title: "Example Release"),
            .retryTransfer(id: 42),
        ]
        for command in commands {
            let counter = CountingController()
            let world = makeWorld(controller: counter)
            let body = try commandBody(command, key: "retry-key-1")
            var statuses: [Int] = []
            var replayed: [Bool?] = []
            for _ in 0..<3 {
                let response = await world.router.handle(CargoAPIRequest(
                    method: "POST", uri: "/v1/commands",
                    headers: ["authorization": "Bearer \(world.deviceToken)"], body: body, remoteAddress: remoteAddress
                ))
                statuses.append(response.statusCode)
                replayed.append(try decodeSnapshot(response).commandResult?.replayed)
            }
            XCTAssertEqual(statuses, [200, 200, 200], "\(command)")
            XCTAssertEqual(counter.executed.count, 1, "\(command) ran more than once")
            XCTAssertNotEqual(replayed[0], true, "The first answer is not a replay")
            XCTAssertEqual(replayed[1], true)
            XCTAssertEqual(replayed[2], true)
        }
    }

    func testACommandWithoutAKeyRunsEachTime() async throws {
        let counter = CountingController()
        let world = makeWorld(controller: counter)
        let body = try commandBody(.retryTransfer(id: 42), key: nil)
        for _ in 0..<2 {
            let status = await call(
                world.router, "POST", "/v1/commands", token: world.deviceToken, address: remoteAddress, body: body
            )
            XCTAssertEqual(status, 200)
        }
        XCTAssertEqual(counter.executed.count, 2)
    }

    func testAKeyForADifferentCommandIsRefused() async throws {
        let counter = CountingController()
        let world = makeWorld(controller: counter)
        let first = try commandBody(.retryTransfer(id: 42), key: "shared-key")
        let second = try commandBody(.retryTransfer(id: 43), key: "shared-key")
        let ok = await call(
            world.router, "POST", "/v1/commands", token: world.deviceToken, address: remoteAddress, body: first
        )
        let reused = await call(
            world.router, "POST", "/v1/commands", token: world.deviceToken, address: remoteAddress, body: second
        )
        XCTAssertEqual(ok, 200)
        XCTAssertEqual(reused, 409)
        XCTAssertEqual(counter.executed.count, 1)
    }

    func testAMalformedKeyIsRefusedBeforeTheCommandRuns() async throws {
        let counter = CountingController()
        let world = makeWorld(controller: counter)
        let body = try commandBody(.retryTransfer(id: 42), key: "not a valid key!")
        let status = await call(
            world.router, "POST", "/v1/commands", token: world.deviceToken, address: remoteAddress, body: body
        )
        XCTAssertEqual(status, 400)
        XCTAssertTrue(counter.executed.isEmpty)
    }
}

/// A controller that counts `execute` calls and answers each with the snapshot of a real, empty controller.
@MainActor
private final class CountingController: CargoRemoteControlling {
    private let inner: CargoRemoteController
    private(set) var executed: [CargoRemoteCommand] = []

    init() {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CountingController-\(UUID().uuidString)", isDirectory: true)
        inner = CargoRemoteController(
            coordinator: CargoCoordinator(store: CargoStore(stateURL: directory.appendingPathComponent("state.json")))
        )
    }

    func execute(_ command: CargoRemoteCommand, clientID: UUID?) async throws -> CargoRemoteSnapshot {
        executed.append(command)
        return inner.snapshot(clientID: clientID)
    }

    func snapshot(clientID: UUID?) -> CargoRemoteSnapshot { inner.snapshot(clientID: clientID) }
    func search(query: String) async throws -> CargoRemoteSearchState { throw CargoRemoteAPIError.notFound }
    func imdbLiteTitle(for key: CargoIMDbLiteTitleKey) async throws -> CargoIMDbLiteTitle { throw CargoRemoteAPIError.notFound }
    func imdbLiteSeason(tmdbID: Int, season: Int) async throws -> CargoIMDbLiteSeason { throw CargoRemoteAPIError.notFound }
    func imdbLiteSearch(_ request: CargoIMDbLiteSearchRequest, clientID: UUID?) async throws -> CargoIMDbLiteSearchPage {
        throw CargoRemoteAPIError.notFound
    }
    func imdbLiteGenres() async throws -> [CargoIMDbLiteGenre] { throw CargoRemoteAPIError.notFound }
    func imdbLiteRecent(_ request: CargoIMDbLiteRecentRequest, clientID: UUID?) async throws -> CargoIMDbLiteSearchPage {
        throw CargoRemoteAPIError.notFound
    }
    func discover(_ query: CargoDiscoverQuery, clientID: UUID?) async throws -> CargoIMDbLiteSearchPage {
        throw CargoRemoteAPIError.notFound
    }
    func discoverStreamers(kind: CargoDiscoverKind) async throws -> [CargoDiscoverStreamer] { throw CargoRemoteAPIError.notFound }
    func imdbLiteCompanies(query: String) async throws -> [CargoIMDbLiteCompany] { throw CargoRemoteAPIError.notFound }
    func imdbLiteTrending(page: Int, showWatched: Bool, clientID: UUID?) async throws -> CargoIMDbLiteSearchPage {
        throw CargoRemoteAPIError.notFound
    }
    func imdbLitePerson(id: Int, clientID: UUID?) async throws -> CargoIMDbLitePerson { throw CargoRemoteAPIError.notFound }
    func imdbLitePeople(query: String, page: Int) async throws -> CargoIMDbLitePeoplePage { throw CargoRemoteAPIError.notFound }
    func setIMDbLiteBookmark(_ request: CargoIMDbLiteBookmarkRequest, clientID: UUID?) throws -> CargoRemoteSnapshot {
        throw CargoRemoteAPIError.notFound
    }
    func listImportExtract(_ request: CargoListImportExtractRequest, clientID: UUID?) async throws -> CargoListImportReview {
        throw CargoRemoteAPIError.notFound
    }
    func listImportProgress(id: String, clientID: UUID?) -> CargoListImportProgress? { nil }
    func listImportCancel(id: String, clientID: UUID?) {}
    func listImportConfirm(_ request: CargoListImportConfirmRequest, clientID: UUID?) throws -> CargoListImportResult {
        throw CargoRemoteAPIError.notFound
    }
}
