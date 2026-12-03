import CargoRemoteKit
import Foundation
import XCTest
@testable import Cargo

final class TheaterShareScopeTests: XCTestCase {
    private func makeTree() throws -> (base: URL, library: URL, outside: URL) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoTheaterScope-\(UUID().uuidString)", isDirectory: true)
        let library = base.appendingPathComponent("Library", isDirectory: true)
        let outside = base.appendingPathComponent("Outside", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("movie".utf8).write(to: library.appendingPathComponent("Inside.mp4"))
        try Data("secret".utf8).write(to: outside.appendingPathComponent("Secret.mp4"))
        return (base, library, outside)
    }

    func testPolicyAllowsOnlyPathsInsideTheRoot() throws {
        let tree = try makeTree()
        defer { try? FileManager.default.removeItem(at: tree.base) }
        let roots = [tree.library]

        XCTAssertNoThrow(try TheaterPathPolicy.authorize(tree.library.appendingPathComponent("Inside.mp4"), allowedRoots: roots))
        XCTAssertNoThrow(try TheaterPathPolicy.authorize(tree.library, allowedRoots: roots))
        XCTAssertThrowsError(try TheaterPathPolicy.authorize(tree.outside.appendingPathComponent("Secret.mp4"), allowedRoots: roots))
        XCTAssertThrowsError(try TheaterPathPolicy.authorize(URL(fileURLWithPath: "/etc/hosts"), allowedRoots: roots))
    }

    func testPolicyRefusesDotDotAndSiblingPrefix() throws {
        let tree = try makeTree()
        defer { try? FileManager.default.removeItem(at: tree.base) }
        let sibling = tree.base.appendingPathComponent("Library2", isDirectory: true)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: sibling.appendingPathComponent("A.mp4"))

        let traversal = URL(fileURLWithPath: tree.library.path + "/../Outside/Secret.mp4")
        XCTAssertThrowsError(try TheaterPathPolicy.authorize(traversal, allowedRoots: [tree.library]))
        XCTAssertThrowsError(try TheaterPathPolicy.authorize(sibling.appendingPathComponent("A.mp4"), allowedRoots: [tree.library]))
    }

    func testPolicyFollowsSymlinksOutOfTheRoot() throws {
        let tree = try makeTree()
        defer { try? FileManager.default.removeItem(at: tree.base) }
        let link = tree.library.appendingPathComponent("Link.mp4")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: tree.outside.appendingPathComponent("Secret.mp4"))
        let dirLink = tree.library.appendingPathComponent("OutDir")
        try FileManager.default.createSymbolicLink(at: dirLink, withDestinationURL: tree.outside)

        XCTAssertThrowsError(try TheaterPathPolicy.authorize(link, allowedRoots: [tree.library]))
        XCTAssertThrowsError(try TheaterPathPolicy.authorize(dirLink.appendingPathComponent("Secret.mp4"), allowedRoots: [tree.library]))
    }

    func testDiscoveryDropsFilesThatResolveOutsideTheShareRoot() throws {
        let tree = try makeTree()
        defer { try? FileManager.default.removeItem(at: tree.base) }
        try FileManager.default.createSymbolicLink(
            at: tree.library.appendingPathComponent("Link.mp4"),
            withDestinationURL: tree.outside.appendingPathComponent("Secret.mp4")
        )
        let names = TheaterMediaEngine.discoverPlayableItems(at: tree.library).map(\.fileName)
        XCTAssertEqual(names, ["Inside.mp4"])
    }

    @MainActor
    private func makeCoordinator(library: URL, in base: URL) -> CargoCoordinator {
        let coordinator = CargoCoordinator(
            store: CargoStore(stateURL: base.appendingPathComponent("state.json")),
            client: UnconfiguredPutIOClient(),
            chillClient: UnconfiguredChillClient()
        )
        coordinator.state.settings.libraryRootPath = library.path
        return coordinator
    }

    @MainActor
    func testScopedShareRefusesAFileOutsideTheLibrary() throws {
        let tree = try makeTree()
        defer { try? FileManager.default.removeItem(at: tree.base) }
        let coordinator = makeCoordinator(library: tree.library, in: tree.base)

        XCTAssertThrowsError(try coordinator.createTheaterShare(scopedFileURL: tree.outside.appendingPathComponent("Secret.mp4"))) {
            XCTAssertEqual(($0 as? TheaterError), .pathNotAllowed(tree.outside.appendingPathComponent("Secret.mp4").path))
        }
        XCTAssertTrue(coordinator.state.theaterShares.isEmpty)
        let share = try coordinator.createTheaterShare(scopedFileURL: tree.library.appendingPathComponent("Inside.mp4"))
        XCTAssertEqual(coordinator.state.theaterShares.count, 1)
        XCTAssertEqual(share.title, "Inside")
    }

    @MainActor
    func testCommandsRouteRejectsFilePathWith400AndCreatesNoShare() async throws {
        let tree = try makeTree()
        defer { try? FileManager.default.removeItem(at: tree.base) }
        let coordinator = makeCoordinator(library: tree.library, in: tree.base)
        let router = CargoRemoteAPIRouter(
            controller: CargoRemoteController(coordinator: coordinator),
            token: "paired", localCLIToken: "cli"
        )
        let body = try JSONEncoder().encode(CargoRemoteCommand.createTheaterShare(
            filePath: tree.outside.appendingPathComponent("Secret.mp4").path, libraryItemID: nil,
            season: nil, episode: nil, title: nil, expiresAfterDays: nil, maxFullViews: nil,
            maxUniqueViewers: nil, allowDownload: nil
        ))
        let response = await router.handle(CargoAPIRequest(
            method: "POST", uri: "/v1/commands", headers: ["authorization": "Bearer paired"], body: body
        ))
        XCTAssertEqual(response.statusCode, 400)
        XCTAssertTrue(String(decoding: response.body, as: UTF8.self).contains("libraryItemID"))
        XCTAssertTrue(coordinator.state.theaterShares.isEmpty)
    }

    @MainActor
    func testControllerRefusesFilePathEvenWithALibraryItemID() async throws {
        let tree = try makeTree()
        defer { try? FileManager.default.removeItem(at: tree.base) }
        let coordinator = makeCoordinator(library: tree.library, in: tree.base)
        let controller = CargoRemoteController(coordinator: coordinator)
        do {
            _ = try await controller.execute(.createTheaterShare(
                filePath: "/etc/hosts", libraryItemID: "movie:x", season: nil, episode: nil, title: nil,
                expiresAfterDays: nil, maxFullViews: nil, maxUniqueViewers: nil, allowDownload: nil
            ))
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? TheaterError, .filePathNotAllowedRemotely)
        }
        XCTAssertTrue(coordinator.state.theaterShares.isEmpty)
    }

    @MainActor
    func testLocalRouteNeedsTheCLITokenAndALoopbackPeer() async throws {
        let tree = try makeTree()
        defer { try? FileManager.default.removeItem(at: tree.base) }
        let coordinator = makeCoordinator(library: tree.library, in: tree.base)
        let router = CargoRemoteAPIRouter(
            controller: CargoRemoteController(coordinator: coordinator),
            token: "paired", localCLIToken: "cli"
        )
        let inside = tree.library.appendingPathComponent("Inside.mp4").path
        let body = try JSONEncoder().encode(CargoLocalTheaterShareRequest(filePath: inside))
        func post(_ token: String, from address: String?) async -> Int {
            await router.handle(CargoAPIRequest(
                method: "POST", uri: CargoRemoteAPIRouter.localTheaterSharePath,
                headers: ["authorization": "Bearer \(token)"], body: body, remoteAddress: address
            )).statusCode
        }
        let pairedToken = await post("paired", from: "127.0.0.1")
        XCTAssertEqual(pairedToken, 401)
        let remotePeer = await post("cli", from: "100.64.0.9")
        XCTAssertEqual(remotePeer, 401)
        let noAddress = await post("cli", from: nil)
        XCTAssertEqual(noAddress, 401)
        XCTAssertTrue(coordinator.state.theaterShares.isEmpty)

        let outsideBody = try JSONEncoder().encode(CargoLocalTheaterShareRequest(filePath: "/etc/hosts"))
        let refused = await router.handle(CargoAPIRequest(
            method: "POST", uri: CargoRemoteAPIRouter.localTheaterSharePath,
            headers: ["authorization": "Bearer cli"], body: outsideBody, remoteAddress: "127.0.0.1"
        ))
        XCTAssertEqual(refused.statusCode, 409)
        XCTAssertTrue(coordinator.state.theaterShares.isEmpty)
    }

    func testCLIBuildsALocalRequestOnlyForFilePaths() throws {
        let file = try CargoCLI.parseTheaterCommand(["share", "movie.mkv", "--title", "A"])
        let local = try XCTUnwrap(CargoCLI.localTheaterShareRequest(for: file))
        XCTAssertTrue(local.filePath.hasPrefix("/"))
        XCTAssertTrue(local.filePath.hasSuffix("/movie.mkv"))
        XCTAssertEqual(local.title, "A")

        let library = try CargoCLI.parseTheaterCommand(["share", "movie:Arrival"])
        XCTAssertNil(CargoCLI.localTheaterShareRequest(for: library))
    }
}
