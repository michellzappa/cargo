import XCTest
@testable import CargoRemoteKit

final class CargoDestinationTests: XCTestCase {
    func testManifestValidatesDestinationsAndCaps() throws {
        var facetsJSON: [String] = []
        for idx in 1...6 {
            let options = (1...30).map { #"{"id":"opt-\#($0)","label":"Option \#($0)"}"# }.joined(separator: ",")
            facetsJSON.append(#"{"id":"facet-\#(idx)","label":"Facet \#(idx)","options":[\#(options)]}"#)
        }
        let json = """
        {
          "protocolVersion": 1,
          "id": "documentaries",
          "name": "Documentaries",
          "version": "1.0.0",
          "capabilities": {
            "destinations": [
              {
                "id": "arte",
                "name": "ARTE.tv",
                "tagline": "European science, history, and cinema",
                "symbol": "tv.and.mediabox",
                "logoURL": "https://static-cdn.arte.tv/logo.png",
                "kind": "broadcaster",
                "supportsSearch": true,
                "supportsSurprise": true,
                "facets": [\(facetsJSON.joined(separator: ","))],
                "sorts": [
                  { "id": "featured", "label": "Featured" },
                  { "id": "newest", "label": "Newest" }
                ]
              },
              {
                "id": "arte",
                "name": "Duplicate should drop"
              },
              {
                "id": "bad/id",
                "name": "Bad ID"
              }
            ]
          }
        }
        """
        let decoded = try JSONDecoder().decode(CargoExtensionManifest.self, from: Data(json.utf8))
        let validated = try XCTUnwrap(decoded.validated())
        XCTAssertEqual(validated.capabilities.destinations.count, 1)
        let dest = validated.capabilities.destinations[0]
        XCTAssertEqual(dest.id, "arte")
        XCTAssertEqual(dest.kind, .broadcaster)
        XCTAssertTrue(dest.supportsSearch)
        XCTAssertTrue(dest.supportsSurprise)
        XCTAssertEqual(dest.facets.count, CargoExtensionProtocol.maxFacets)
        XCTAssertEqual(dest.facets[0].options.count, CargoExtensionProtocol.maxFacetOptions)
        XCTAssertEqual(dest.sorts.map(\.id), ["featured", "newest"])
    }

    func testManifestWithoutDestinationsRemainsBackwardCompatible() throws {
        let json = """
        {
          "protocolVersion": 1,
          "id": "legacy",
          "name": "Legacy",
          "version": "1.0.0",
          "capabilities": { "catalogs": [], "titleActions": [], "hooks": [] }
        }
        """
        let decoded = try JSONDecoder().decode(CargoExtensionManifest.self, from: Data(json.utf8))
        let validated = try XCTUnwrap(decoded.validated())
        XCTAssertTrue(validated.capabilities.destinations.isEmpty)

        let summary = CargoRemoteExtensionSummary(id: validated.id, name: validated.name, enabled: true, online: true)
        let encoded = String(decoding: try JSONEncoder().encode(summary), as: UTF8.self)
        XCTAssertFalse(encoded.contains("destinations"))
    }

    func testDestinationPageSanitizesURLsCapsAndSurprise() throws {
        var lotsOfItems: [CargoDestinationItem] = []
        for idx in 1...60 {
            lotsOfItems.append(CargoDestinationItem(
                id: "item-\(idx)",
                title: "Item \(idx)",
                imageURL: idx == 1 ? "http://127.0.0.1/bad.jpg" : "https://cdn.example.com/\(idx).jpg",
                isWatched: idx <= 58,
                videoHit: CargoSearchHit(
                    sourceID: "ext:doc:arte",
                    title: "Item \(idx)",
                    artworkURL: "https://cdn.example.com/\(idx).jpg",
                    ref: .extensionVideo(extensionID: "doc", sourceID: "arte", id: "v-\(idx)")
                )
            ))
        }
        let sections = (1...16).map { idx in
            CargoDestinationSection(
                type: idx == 1 ? .tiles : .grid,
                id: "sec-\(idx)",
                title: "Section \(idx)",
                backdropURL: idx == 2 ? "http://192.168.1.1/bg.jpg" : "https://cdn.example.com/bg.jpg",
                tiles: [CargoDestinationTile(
                    title: "Science",
                    symbol: "sparkles",
                    imageURL: "http://localhost/bad.png",
                    collectionID: "topic-science"
                )],
                items: lotsOfItems
            )
        }
        let page = CargoDestinationPage(title: "ARTE.tv", subtitle: "Docs", sections: sections).sanitized()
        XCTAssertEqual(page.sections.count, CargoExtensionProtocol.maxSections)
        XCTAssertEqual(page.sections[0].tiles.first?.symbol, "safari")
        XCTAssertNil(page.sections[0].tiles.first?.imageURL)
        XCTAssertNil(page.sections[1].backdropURL)
        XCTAssertEqual(page.sections[0].items.count, CargoExtensionProtocol.maxSectionItems)
        XCTAssertNil(page.sections[0].items[0].imageURL)

        let surprise = page.surpriseItem(random: { _ in 0 })
        XCTAssertNotNil(surprise)
    }

    func testSnapshotExtensionDestinationsRespectsEnabledOnline() {
        let dest = CargoExtensionDestination(id: "arte", name: "ARTE.tv", kind: .broadcaster, supportsSearch: true)
        let on = CargoRemoteExtensionSummary(id: "doc", name: "Docs", enabled: true, online: true, destinations: [dest])
        let off = CargoRemoteExtensionSummary(id: "off", name: "Off", enabled: false, online: true, destinations: [dest])
        let down = CargoRemoteExtensionSummary(id: "down", name: "Down", enabled: true, online: false, destinations: [dest])

        let list = CargoRemoteSnapshot.extensionDestinations([on, off, down])
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list[0].id, "ext:doc:arte")
        XCTAssertEqual(list[0].sourceLabel, "Docs")
    }
}
