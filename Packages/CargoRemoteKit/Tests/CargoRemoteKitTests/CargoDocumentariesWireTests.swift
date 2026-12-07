import XCTest
@testable import CargoRemoteKit

/// Verifies that the wire answers emitted by `Extensions/documentaries/cargo_ext_documentaries.py`
/// decode and validate cleanly through `CargoRemoteKit` models (#451).
final class CargoDocumentariesWireTests: XCTestCase {
    private var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    func testDocumentariesWireFixtureDecodesAndValidates() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "DocumentariesExtensionWire", withExtension: "json"))
        let raw = try Data(contentsOf: url)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: raw) as? [String: Any])

        func decodePart<T: Decodable>(_ key: String, as type: T.Type) throws -> T {
            let section = try XCTUnwrap(object[key], "fixture missing key \(key)")
            let sectionData = try JSONSerialization.data(withJSONObject: section)
            return try decoder.decode(T.self, from: sectionData)
        }

        let manifest = try XCTUnwrap(try decodePart("manifest", as: CargoExtensionManifest.self).validated())
        XCTAssertEqual(manifest.id, "app.cargo.documentaries")
        XCTAssertEqual(manifest.capabilities.destinations.map(\.id), ["arte", "nhk", "mediathek", "archive", "lectures", "pbs"])
        XCTAssertEqual(manifest.capabilities.videoSources.map(\.id), ["arte", "nhk", "mediathek", "archive", "lectures", "pbs"])
        XCTAssertEqual(manifest.capabilities.catalogs.map(\.id), ["nova", "frontline", "american_experience", "arte_docs"])
        XCTAssertEqual(manifest.capabilities.catalogs.first?.presentation, .episode)
        XCTAssertEqual(manifest.capabilities.catalogs.first?.group, "Documentaries")

        let destRoot = try decodePart("destinationRoot", as: CargoDestinationPage.self).sanitized()
        XCTAssertEqual(destRoot.title, "ARTE.tv")
        XCTAssertEqual(destRoot.sections.map(\.type), [.hero, .tiles, .shelf, .shelf, .shelf, .channels])

        let destCollection = try decodePart("destinationCollection", as: CargoDestinationPage.self).sanitized()
        XCTAssertEqual(destCollection.breadcrumbs.count, 2)
        XCTAssertEqual(destCollection.sections.first?.type, .grid)
        XCTAssertFalse(destCollection.sections.first?.items.isEmpty ?? true)

        let feed = try decodePart("videoFeed", as: CargoExtensionVideoFeedResponse.self).sanitized()
        XCTAssertEqual(feed.items.count, 3)

        let search = try decodePart("videoSearch", as: CargoExtensionVideoFeedResponse.self).sanitized()
        XCTAssertEqual(search.items.map(\.id), ["arte_quantum_01"])

        let channel = try decodePart("videoChannel", as: CargoExtensionVideoChannelResponse.self).sanitized()
        XCTAssertEqual(channel.channel?.name, "ARTE Science")

        let resolved = try XCTUnwrap(try decodePart("videoResolve", as: CargoExtensionVideoResolveResponse.self).sanitized())
        XCTAssertEqual(resolved.format, .hls)
        XCTAssertEqual(resolved.captions.count, 1)

        let catalog = try decodePart("anthologyCatalog", as: CargoExtensionCatalogResponse.self)
        XCTAssertEqual(catalog.items.count, 3)
        XCTAssertEqual(catalog.items.first?.episodeTitle, "Black Hole Apocalypse")
        XCTAssertEqual(catalog.items.first?.season, 45)
        XCTAssertEqual(catalog.items.first?.episode, 1)
    }
}
