import CargoRemoteKit
import Foundation
import XCTest
@testable import Cargo

@MainActor
final class DestinationTests: XCTestCase {
    nonisolated private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private func decodeEnvelope<T: Codable & Sendable>(_ type: T.Type, from data: Data) throws -> T {
        let envelope = try DestinationTests.makeDecoder().decode(CargoAPIEnvelope<T>.self, from: data)
        return try XCTUnwrap(envelope.data)
    }

    private final class StubDestinationExtension: @unchecked Sendable {
        var capturedRequests: [CargoDestinationPageRequest] = []
        let manifestJSON: String

        init(manifestJSON: String) {
            self.manifestJSON = manifestJSON
        }

        func handle(_ request: CargoAPIRequest) -> CargoAPIResponse {
            switch request.path {
            case "/manifest":
                return json(200, manifestJSON)
            case "/destinations/arte":
                let decoded = (try? DestinationTests.makeDecoder().decode(CargoDestinationPageRequest.self, from: request.body))
                    ?? CargoDestinationPageRequest()
                capturedRequests.append(decoded)
                if decoded.collectionID == "science" {
                    return json(200, """
                    {
                      "title": "Science",
                      "subtitle": "ARTE Science",
                      "breadcrumbs": [
                        { "title": "ARTE.tv" },
                        { "collectionID": "science", "title": "Science" }
                      ],
                      "sections": [
                        {
                          "type": "grid",
                          "id": "science-grid",
                          "title": "Science Docs",
                          "layout": "landscape",
                          "items": [
                            {
                              "id": "arte-sci-1",
                              "title": "Quantum Horizon",
                              "videoItem": {
                                "id": "arte-v-watched",
                                "title": "Quantum Horizon",
                                "channelID": "sci",
                                "channelName": "ARTE Science",
                                "durationSeconds": 2400
                              },
                              "target": { "kind": "video", "sourceID": "arte", "id": "arte-v-watched" }
                            }
                          ],
                          "nextCursor": "p2",
                          "hasMore": true
                        }
                      ]
                    }
                    """)
                }
                return json(200, """
                {
                  "title": "ARTE.tv",
                  "subtitle": "European public documentary portal",
                  "sections": [
                    {
                      "type": "hero",
                      "id": "hero",
                      "title": "Featured Documentary",
                      "heroItem": {
                        "id": "hero-1",
                        "title": "Secrets of the Deep",
                        "videoItem": {
                          "id": "arte-hero-v1",
                          "title": "Secrets of the Deep",
                          "channelID": "sci",
                          "channelName": "ARTE Science",
                          "durationSeconds": 3100
                        }
                      }
                    },
                    {
                      "type": "tiles",
                      "id": "topics",
                      "title": "Topics",
                      "tiles": [
                        { "title": "Science", "subtitle": "Physics and space", "symbol": "atom", "collectionID": "science" }
                      ]
                    },
                    {
                      "type": "channels",
                      "id": "channels",
                      "title": "Streams",
                      "channels": [
                        { "id": "sci", "name": "ARTE Science", "sourceID": "arte", "extensionID": "docportal" }
                      ]
                    }
                  ]
                }
                """)
            case "/video/openfeed/feed":
                return json(200, """
                {
                  "items": [
                    {
                      "id": "zero-v1",
                      "title": "Open Astronomy Talk",
                      "channelID": "astro",
                      "channelName": "Observatory",
                      "durationSeconds": 1900,
                      "evergreen": true
                    }
                  ],
                  "hasMore": false
                }
                """)
            default:
                return json(404, #"{"error":{"code":"not_found","message":"Not found."}}"#)
            }
        }

        private func json(_ status: Int, _ body: String) -> CargoAPIResponse {
            CargoAPIResponse(statusCode: status, requestID: UUID().uuidString, body: Data(body.utf8))
        }
    }

    private final class MemoryTokenStore: CargoExtensionTokenStore {
        var tokens: [String: String] = [:]
        func readExtensionToken(id: String) -> String? { tokens[id] }
        func saveExtensionToken(_ token: String, id: String) throws { tokens[id] = token }
        func deleteExtensionToken(id: String) throws { tokens[id] = nil }
    }

    private func startStub(_ stub: StubDestinationExtension) throws -> (CargoHTTPServer, String) {
        let server = CargoHTTPServer(configuration: .init(host: "127.0.0.1", port: 0)) { request in
            stub.handle(request)
        }
        try server.start()
        let port = try XCTUnwrap(server.localAddress?.port)
        return (server, "http://127.0.0.1:\(port)")
    }

    func testDestinationsRouterListDispatchEnrichAndZeroBoilerplate() async throws {
        let richManifest = """
        {
          "protocolVersion": 1,
          "id": "docportal",
          "name": "Doc Portal",
          "version": "1.0.0",
          "capabilities": {
            "videoSources": [
              { "id": "arte", "name": "ARTE", "supportsSearch": true, "supportsChannels": true, "supportsStream": true }
            ],
            "destinations": [
              {
                "id": "arte",
                "name": "ARTE.tv",
                "tagline": "Public documentaries",
                "symbol": "play.tv",
                "kind": "broadcaster",
                "supportsSearch": true,
                "supportsSurprise": true,
                "facets": [
                  {
                    "id": "topic",
                    "label": "Topic",
                    "options": [{ "id": "science", "label": "Science" }]
                  }
                ],
                "sorts": [{ "id": "featured", "label": "Featured" }]
              }
            ]
          }
        }
        """
        let zeroBoilerplateManifest = """
        {
          "protocolVersion": 1,
          "id": "zeroext",
          "name": "Zero Extension",
          "version": "1.0.0",
          "capabilities": {
            "videoSources": [
              { "id": "openfeed", "name": "Open Talks", "supportsSearch": false, "supportsStream": true }
            ]
          }
        }
        """

        let richStub = StubDestinationExtension(manifestJSON: richManifest)
        let zeroStub = StubDestinationExtension(manifestJSON: zeroBoilerplateManifest)
        let (richServer, richBase) = try startStub(richStub)
        let (zeroServer, zeroBase) = try startStub(zeroStub)
        defer {
            richServer.stop()
            zeroServer.stop()
        }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DestinationTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let coordinator = CargoCoordinator(store: CargoStore(stateURL: directory.appendingPathComponent("state.json")))
        coordinator.extensionRegistry = coordinator.makeExtensionRegistry(tokenStore: MemoryTokenStore())
        coordinator.state.myServices = [CargoMyService(providerID: 8, name: "Netflix")]
        coordinator.state.customTVNetworks = [CargoTVNetwork(id: 14, name: "PBS")]
        coordinator.state.savedDiscoverViews = [
            CargoSavedDiscoverView(id: "docs-view", name: "Space Docs", query: CargoDiscoverQuery(kind: .tv), pinnedOnHome: true)
        ]
        coordinator.state.personalCatalog.viewingHistory = [
            CargoViewingEvent(
                id: UUID(),
                title: CargoPersonalTitle(
                    mediaType: .all,
                    tmdbID: nil,
                    imdbID: nil,
                    title: "Quantum Horizon",
                    year: nil,
                    youtubeID: "arte-v-watched"
                ),
                episode: nil,
                watchedAt: Date(),
                source: .playback
            )
        ]

        _ = try await coordinator.extensionRegistry.register(urlString: richBase, token: nil, allowNonLoopback: false)
        _ = try await coordinator.extensionRegistry.register(urlString: zeroBase, token: nil, allowNonLoopback: false)

        let router = CargoRemoteAPIRouter(
            controller: CargoRemoteController(coordinator: coordinator),
            token: "shared-token",
            localCLIToken: "cli-token",
            networkScope: .localhost,
            pairedDevices: CargoPairedDevices(),
            presenceRegistry: CargoRemotePresenceRegistry(residentName: "Test Mac")
        )

        func call(method: String, path: String, body: String = "") async -> CargoAPIResponse {
            await router.handle(CargoAPIRequest(
                method: method,
                uri: path,
                headers: ["authorization": "Bearer shared-token"],
                body: Data(body.utf8),
                remoteAddress: "127.0.0.1"
            ))
        }

        // 1. GET /v1/discover/destinations lists declared, zero-boilerplate default, video, saved view, streamer, network.
        let listResponse = await call(method: "GET", path: "/v1/discover/destinations")
        XCTAssertEqual(listResponse.statusCode, 200)
        let list = try decodeEnvelope(CargoDestinationListResponse.self, from: listResponse.body)
        let ids = Set(list.destinations.map(\.id))
        XCTAssertTrue(ids.contains("ext:docportal:arte"))
        XCTAssertTrue(ids.contains("ext:zeroext:default"))
        XCTAssertTrue(ids.contains("video"))
        XCTAssertTrue(ids.contains("view:docs-view"))
        XCTAssertTrue(ids.contains("streamer:8"))
        XCTAssertTrue(ids.contains("network:14"))

        // 2. Direct /v1/extensions/{ext}/destinations/{dest} forwards query/facets/collectionID & enriches videoHit + watched.
        let extPageResponse = await call(
            method: "POST",
            path: "/v1/extensions/docportal/destinations/arte",
            body: #"{"collectionID":"science","facets":{"topic":"science"},"sort":"featured","query":"quantum"}"#
        )
        XCTAssertEqual(extPageResponse.statusCode, 200)
        let extPage = try decodeEnvelope(CargoDestinationPage.self, from: extPageResponse.body)
        XCTAssertEqual(extPage.destination?.id, "ext:docportal:arte")
        XCTAssertEqual(extPage.breadcrumbs.count, 2)
        let item = try XCTUnwrap(extPage.sections.first?.items.first)
        XCTAssertNotNil(item.videoHit)
        XCTAssertEqual(item.videoHit?.ref, .extensionVideo(extensionID: "docportal", sourceID: "arte", id: "arte-v-watched"))
        XCTAssertTrue(item.isWatched)
        XCTAssertEqual(richStub.capturedRequests.last?.collectionID, "science")
        XCTAssertEqual(richStub.capturedRequests.last?.facets["topic"], "science")
        XCTAssertEqual(richStub.capturedRequests.last?.query, "quantum")

        // 3. Dispatch ext:docportal:arte through /v1/discover/destination + verify Surprise prefers unwatched or returns hero.
        let unifiedExtResponse = await call(
            method: "POST",
            path: "/v1/discover/destination",
            body: #"{"destinationID":"ext:docportal:arte"}"#
        )
        XCTAssertEqual(unifiedExtResponse.statusCode, 200)
        let unifiedExt = try decodeEnvelope(CargoDestinationPage.self, from: unifiedExtResponse.body)
        XCTAssertEqual(unifiedExt.sections.map(\.type), [.hero, .tiles, .channels])
        XCTAssertEqual(unifiedExt.surpriseItem()?.id, "hero-1")

        // 4. Zero-boilerplate synthesis for zeroext:default root & drill-down vid:openfeed.
        let zeroRootResponse = await call(
            method: "POST",
            path: "/v1/discover/destination",
            body: #"{"destinationID":"ext:zeroext:default"}"#
        )
        XCTAssertEqual(zeroRootResponse.statusCode, 200)
        let zeroRoot = try decodeEnvelope(CargoDestinationPage.self, from: zeroRootResponse.body)
        XCTAssertEqual(zeroRoot.sections.first(where: { $0.type == .shelf })?.seeAllCollectionID, "vid:openfeed")
        XCTAssertEqual(zeroRoot.surpriseItem()?.videoHit?.title, "Open Astronomy Talk")

        let zeroDrillResponse = await call(
            method: "POST",
            path: "/v1/discover/destination",
            body: #"{"destinationID":"ext:zeroext:default","collectionID":"vid:openfeed"}"#
        )
        XCTAssertEqual(zeroDrillResponse.statusCode, 200)
        let zeroDrill = try decodeEnvelope(CargoDestinationPage.self, from: zeroDrillResponse.body)
        XCTAssertEqual(zeroDrill.sections.first?.type, .grid)
        XCTAssertEqual(zeroDrill.sections.first?.items.first?.title, "Open Astronomy Talk")

        // 5. Built-in video portal & unknown destination 404 + invalid identifier 400.
        let videoPortalResponse = await call(
            method: "POST",
            path: "/v1/discover/destination",
            body: #"{"destinationID":"video","collectionID":"src:zeroext:openfeed"}"#
        )
        XCTAssertEqual(videoPortalResponse.statusCode, 200)
        let videoPortal = try decodeEnvelope(CargoDestinationPage.self, from: videoPortalResponse.body)
        XCTAssertEqual(videoPortal.sections.first?.items.first?.title, "Open Astronomy Talk")

        let missingResponse = await call(
            method: "POST",
            path: "/v1/discover/destination",
            body: #"{"destinationID":"unknown:portal"}"#
        )
        XCTAssertEqual(missingResponse.statusCode, 404)

        let badExtIDResponse = await call(
            method: "POST",
            path: "/v1/extensions/docportal/destinations/..bad",
            body: "{}"
        )
        XCTAssertEqual(badExtIDResponse.statusCode, 400)
    }

    func testCLIParsesDestinationFlagsAndExtensionsSubcommand() throws {
        let parsed = try CargoCLI.parseDestinationFlags([
            "--collection", "science",
            "--facet", "topic=physics",
            "--facet", "duration=long",
            "--sort", "newest",
            "--query", "black holes",
            "--cursor", "p2",
            "--surprise",
            "--json"
        ], usage: "usage")
        XCTAssertEqual(parsed.collectionID, "science")
        XCTAssertEqual(parsed.facets, ["topic": "physics", "duration": "long"])
        XCTAssertEqual(parsed.sort, "newest")
        XCTAssertEqual(parsed.query, "black holes")
        XCTAssertEqual(parsed.cursor, "p2")
        XCTAssertTrue(parsed.surprise)

        let cmd = try CargoCLI.parseExtensionCommand([
            "destination", "docportal:arte", "--collection", "science", "--facet", "topic=space"
        ])
        XCTAssertEqual(cmd, .destination(
            extensionID: "docportal",
            destinationID: "arte",
            collectionID: "science",
            facets: ["topic": "space"],
            sort: nil,
            query: "",
            cursor: nil,
            surprise: false
        ))
    }
}
