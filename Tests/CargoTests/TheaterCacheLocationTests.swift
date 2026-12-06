import Foundation
import XCTest
@testable import Cargo

/// The Theater cache lives on the library volume and never falls back to the internal disk.
final class TheaterCacheLocationTests: XCTestCase {
    private func makeLibrary() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoCacheTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    func testCacheRootIsHiddenFolderAtLibraryRoot() {
        let root = URL(fileURLWithPath: "/Volumes/SSD/Library", isDirectory: true)
        XCTAssertEqual(
            TheaterMediaEngine.cacheRoot(inLibrary: root).path,
            "/Volumes/SSD/Library/.cargo-cache/theater"
        )
    }

    func testCacheRootFollowsLibraryRootAndFailsWithoutIt() async throws {
        let engine = TheaterMediaEngine()
        let noRoot = await engine.currentCacheRoot()
        XCTAssertNil(noRoot)

        let library = try makeLibrary()
        await engine.setLibraryRoot(library)
        let mounted = await engine.currentCacheRoot()
        XCTAssertEqual(mounted?.path, TheaterMediaEngine.cacheRoot(inLibrary: library).path)

        // An unmounted volume: the library folder is gone. No fallback to the internal disk.
        let missing = library.appendingPathComponent("Unmounted", isDirectory: true)
        await engine.setLibraryRoot(missing)
        let unmounted = await engine.currentCacheRoot()
        XCTAssertNil(unmounted)
        let hls = await engine.hlsFileURL(token: "ABC", name: "playlist.m3u8")
        XCTAssertNil(hls)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
    }

    func testLibraryScanAndTheaterDiscoveryIgnoreTheCache() throws {
        let library = try makeLibrary()
        let cache = TheaterMediaEngine.cacheRoot(inLibrary: library)
            .appendingPathComponent("streams/abc", isDirectory: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data([0]).write(to: cache.appendingPathComponent("stream.mp4"))

        XCTAssertTrue(TheaterMediaEngine.discoverPlayableItems(at: library).isEmpty)
        XCTAssertThrowsError(try TheaterPathPolicy.authorize(
            cache.appendingPathComponent("stream.mp4"), allowedRoots: [library]
        ))
    }

    func testAllocatedSizeCountsFiles() throws {
        let folder = try makeLibrary()
        try Data(repeating: 1, count: 10_000).write(to: folder.appendingPathComponent("a.ts"))
        XCTAssertGreaterThanOrEqual(TheaterMediaEngine.allocatedSize(of: folder), 10_000)
        XCTAssertEqual(TheaterMediaEngine.allocatedSize(of: folder.appendingPathComponent("none")), 0)
    }
}
