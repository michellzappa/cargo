import Foundation
import XCTest
@testable import CargoRemoteKit

/// The fixtures hold the JSON the resident wrote before CargoRemoteKit became
/// the only home of the wire types. A phone or an Apple TV in the field reads
/// and writes this JSON, so the encoding of every command and of the snapshot
/// must not change.
final class CargoRemoteWireFormatTests: XCTestCase {
    private func fixture(_ name: String) throws -> String {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json"))
        return try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// One command per line: `"name": {json}`.
    private func commandFixtures() throws -> [(name: String, json: String)] {
        try fixture("RemoteWireCommands").split(separator: "\n").compactMap { line in
            guard line.hasPrefix("\"") else { return nil }
            let text = line.hasSuffix(",") ? String(line.dropLast()) : String(line)
            let split = try XCTUnwrap(text.range(of: "\": "))
            return (String(text[text.index(after: text.startIndex)..<split.lowerBound]), String(text[split.upperBound...]))
        }
    }

    func testEveryCommandKeepsItsWireFormat() throws {
        let fixtures = try commandFixtures()
        XCTAssertEqual(fixtures.count, 45)
        for (name, json) in fixtures {
            let command = try decoder.decode(CargoRemoteCommand.self, from: Data(json.utf8))
            let encoded = String(decoding: try encoder.encode(command), as: UTF8.self)
            XCTAssertEqual(encoded, json, "command \(name)")
        }
    }

    func testFixturesCoverEveryCommandType() throws {
        let types = try Set(commandFixtures().compactMap { fixture -> String? in
            let object = try JSONSerialization.jsonObject(with: Data(fixture.json.utf8)) as? [String: Any]
            return object?["type"] as? String
        })
        XCTAssertEqual(types.count, 37)
        XCTAssertTrue(types.isSuperset(of: ["saveShelf", "removeShelf", "moveToShelf", "createTheaterShare", "editPersonalCatalog"]))
    }

    func testCommandsBuiltInCodeEncodeToTheFixtures() throws {
        let id = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let cases: [(String, CargoRemoteCommand)] = [
            ("refresh", .refresh),
            ("moveToShelf", .moveToShelf(libraryItemID: "movie:a", shelfID: "docs")),
            ("moveToShelf_nil", .moveToShelf(libraryItemID: "movie:a", shelfID: nil)),
            ("removeShelf", .removeShelf(id: "docs")),
            ("setSubscriptionPaused", .setSubscriptionPaused(id: id, paused: true)),
            ("refreshSubscriptionSchedule_default", .refreshSubscriptionSchedule()),
            ("createTheaterShare_path", .createTheaterShare(
                filePath: "/Volumes/x/a.mkv", libraryItemID: nil, season: nil, episode: nil, title: nil,
                expiresAfterDays: nil, maxFullViews: nil, maxUniqueViewers: nil, allowDownload: nil
            )),
            ("createTheaterShare_min", .createTheaterShare(
                filePath: nil, libraryItemID: "movie:a", season: nil, episode: nil, title: nil,
                expiresAfterDays: nil, maxFullViews: nil, maxUniqueViewers: nil, allowDownload: nil
            ))
        ]
        let fixtures = Dictionary(uniqueKeysWithValues: try commandFixtures().map { ($0.name, $0.json) })
        for (name, command) in cases {
            XCTAssertEqual(String(decoding: try encoder.encode(command), as: UTF8.self), fixtures[name], name)
        }
    }

    func testSnapshotKeepsItsWireFormat() throws {
        let expected = try fixture("RemoteWireSnapshot")
        let snapshot = try decoder.decode(CargoRemoteSnapshot.self, from: Data(try fixture("RemoteWireSnapshotInput").utf8))
        XCTAssertEqual(String(decoding: try encoder.encode(snapshot), as: UTF8.self), expected)
        let again = try decoder.decode(CargoRemoteSnapshot.self, from: Data(expected.utf8))
        XCTAssertEqual(again, snapshot)
    }

    func testOlderResidentLibraryItemDecodesWithDefaults() throws {
        let snapshot = try decoder.decode(CargoRemoteSnapshot.self, from: Data(try fixture("RemoteWireSnapshotInput").utf8))
        let item = try XCTUnwrap(snapshot.library.first { $0.id == "movie:c" })
        XCTAssertEqual(item.seasonCount, 0)
        XCTAssertEqual(item.episodeCount, 0)
        XCTAssertEqual(item.episodes, [:])
        XCTAssertNil(item.shelfID)
    }

    func testSnapshotCarriesTransferProblemAndNoLocalPath() throws {
        let snapshot = try decoder.decode(CargoRemoteSnapshot.self, from: Data(try fixture("RemoteWireSnapshot").utf8))
        XCTAssertEqual(snapshot.transfers.first?.problem, "slow")
        let text = try fixture("RemoteWireSnapshot")
        XCTAssertFalse(text.contains("bookmark"))
        XCTAssertFalse(text.contains("/Users/"))
    }

    func testEventKeepsItsWireFormat() throws {
        let expected = try fixture("RemoteWireEvent")
        let event = try decoder.decode(CargoRemoteEvent.self, from: Data(expected.utf8))
        XCTAssertEqual(String(decoding: try encoder.encode(event), as: UTF8.self), expected)
    }
}
