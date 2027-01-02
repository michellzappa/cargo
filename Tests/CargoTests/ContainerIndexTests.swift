import XCTest
@testable import Cargo

/// The container index must give what the ffprobe packet scan gives.
final class ContainerIndexTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// 30 s of H.264 with B-frames and a key frame every 2 s.
    private func video(_ name: String, codec: [String] = ["-c:v", "libx264", "-g", "48", "-bf", "2"]) throws -> URL {
        guard let ffmpeg = TheaterMediaEngine.ffmpegPath() else { throw XCTSkip("no ffmpeg") }
        let url = folder.appendingPathComponent(name)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = [
            "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=320x180:rate=24:duration=30",
            "-f", "lavfi", "-i", "sine=duration=30"
        ] + codec + ["-c:a", "aac", url.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw XCTSkip("ffmpeg cannot encode this") }
        return url
    }

    private func scan(_ url: URL) throws -> (keyframes: [CargoVODKeyframe], packetCount: Int) {
        guard let ffprobe = TheaterMediaEngine.ffprobePath() else { throw XCTSkip("no ffprobe") }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: ffprobe)
        process.arguments = [
            "-v", "error", "-select_streams", "v:0", "-show_entries", "packet=pts_time,flags",
            "-of", "csv=p=0", url.path
        ]
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return CargoVODPlanner.parseScan(String(decoding: data, as: UTF8.self))
    }

    func testMP4IndexMatchesTheScan() throws {
        let url = try video("a.mp4")
        let native = try XCTUnwrap(CargoContainerIndex.read(url, cuts: CargoVODPlanner.cutTimes))
        let scanned = try scan(url)
        XCTAssertEqual(native.packetCount, scanned.packetCount)
        XCTAssertEqual(native.keyframes.map(\.packet), scanned.keyframes.map(\.packet))
        for (a, b) in zip(native.keyframes, scanned.keyframes) { XCTAssertEqual(a.pts, b.pts, accuracy: 0.000_002) }
    }

    func testMatroskaSegmentsMatchTheScan() throws {
        let url = try video("a.mkv")
        let native = try XCTUnwrap(CargoContainerIndex.read(url, cuts: CargoVODPlanner.cutTimes))
        let scanned = try scan(url)
        let expected = CargoVODPlanner.segments(keyframes: scanned.keyframes, totalDuration: 30)
        let segments = CargoVODPlanner.segments(keyframes: native.keyframes, totalDuration: 30)
        XCTAssertGreaterThan(segments.count, 2)
        XCTAssertEqual(segments.map(\.seekTime), expected.map(\.seekTime))
        XCTAssertNil(segments.last?.blocks)
        for (segment, truth) in zip(segments.dropLast(), expected.dropLast()) {
            let span = try XCTUnwrap(segment.blocks)
            XCTAssertEqual(CargoContainerIndex.packetCount(in: url, from: span.from, to: span.to), truth.packetCount)
        }
    }

    /// A codec whose blocks the reader cannot check goes to ffprobe.
    func testOtherCodecsHaveNoMatroskaIndex() throws {
        let url = try video("b.mkv", codec: ["-c:v", "mpeg4"])
        XCTAssertNil(CargoContainerIndex.read(url, cuts: CargoVODPlanner.cutTimes))
    }

    func testBrokenFilesHaveNoIndex() throws {
        for name in ["a.mkv", "a.mp4"] {
            let url = folder.appendingPathComponent(name)
            try Data(repeating: 0, count: 10_000).write(to: url)
            XCTAssertNil(CargoContainerIndex.read(url, cuts: CargoVODPlanner.cutTimes))
        }
    }
}
