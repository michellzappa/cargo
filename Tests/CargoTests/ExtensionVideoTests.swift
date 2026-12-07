import CargoRemoteKit
import Foundation
import XCTest
@testable import Cargo

@MainActor
final class ExtensionVideoTests: XCTestCase {
    nonisolated private static let manifestJSON = #"""
    {
      "protocolVersion": 1,
      "id": "documentaries",
      "name": "Documentaries",
      "version": "1.0.0",
      "capabilities": {
        "catalogs": [
          {
            "id": "pbs-nova",
            "name": "PBS NOVA",
            "kinds": ["tv"],
            "group": "Documentaries",
            "presentation": "episode"
          }
        ],
        "videoSources": [
          {
            "id": "arte",
            "name": "ARTE.tv Documentaries",
            "supportsSearch": true,
            "supportsChannels": true,
            "supportsStream": true,
            "supportsDownload": false,
            "supportsLive": true,
            "defaultMinDurationSeconds": 1200,
            "allowBackCatalog": true
          },
          {
            "id": "feed-only",
            "name": "Feed Only",
            "supportsSearch": false,
            "supportsChannels": false,
            "supportsStream": false
          }
        ],
        "titleActions": [],
        "hooks": []
      }
    }
    """#

    private final class StubExtension: @unchecked Sendable {
        var resolvePayload = """
        {
          "videoURL": "https://cdn.example.com/hls/master.m3u8",
          "headers": {
            "User-Agent": "Cargo/1.0",
            "Referer": "https://www.example.com/",
            "Authorization": "Bearer secret-drop-me"
          },
          "format": "hls",
          "isLive": false,
          "durationSeconds": 1800,
          "captions": [
            { "language": "en", "label": "English", "url": "https://cdn.example.com/en.vtt" }
          ],
          "skipSegments": [
            { "startSeconds": 0, "endSeconds": 12, "kind": "intro" }
          ]
        }
        """

        func handle(_ request: CargoAPIRequest) -> CargoAPIResponse {
            switch request.path {
            case "/manifest":
                return json(200, ExtensionVideoTests.manifestJSON)
            case "/video/arte/feed":
                return json(200, """
                {
                  "items": [
                    {
                      "id": "arte-105579",
                      "title": "Quantum Reality",
                      "channelID": "science",
                      "channelName": "ARTE Science",
                      "publishedAt": "2020-05-01T12:00:00Z",
                      "durationSeconds": 1800,
                      "thumbnailURL": "https://static-cdn.example.com/thumb.jpg",
                      "evergreen": true,
                      "captionsLanguages": ["en", "fr"]
                    }
                  ],
                  "nextCursor": "p2",
                  "hasMore": true,
                  "cacheSeconds": 3600
                }
                """)
            case "/video/arte/search":
                return json(200, """
                {
                  "items": [
                    {
                      "id": "arte-search-1",
                      "title": "Quantum Search Match",
                      "channelID": "science",
                      "channelName": "ARTE Science",
                      "durationSeconds": 1500
                    }
                  ],
                  "hasMore": false
                }
                """)
            case "/video/arte/channel":
                return json(200, """
                {
                  "channel": {
                    "id": "science",
                    "name": "ARTE Science",
                    "description": "Science documentaries"
                  },
                  "items": [
                    {
                      "id": "arte-ch-1",
                      "title": "Deep Sea Mysteries",
                      "channelID": "science",
                      "channelName": "ARTE Science",
                      "durationSeconds": 2400
                    }
                  ],
                  "hasMore": false
                }
                """)
            case "/video/arte/resolve":
                return json(200, resolvePayload)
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

    private func startStub(_ stub: StubExtension) throws -> (CargoHTTPServer, String) {
        let server = CargoHTTPServer(configuration: .init(host: "127.0.0.1", port: 0)) { request in
            stub.handle(request)
        }
        try server.start()
        let port = try XCTUnwrap(server.localAddress?.port)
        return (server, "http://127.0.0.1:\(port)")
    }

    private func makeRegistry() -> CargoExtensionRegistry {
        var saved: [CargoRegisteredExtension] = []
        return CargoExtensionRegistry(
            tokenStore: MemoryTokenStore(),
            readRegistered: { saved },
            saveRegistered: { saved = $0 }
        )
    }

    func testRegistryVideoSourcesFeedSearchChannelAndResolve() async throws {
        let stub = StubExtension()
        let (server, base) = try startStub(stub)
        defer { server.stop() }
        let registry = makeRegistry()

        let summary = try await registry.register(urlString: base, token: nil, allowNonLoopback: false)
        XCTAssertEqual(summary.videoSources.map(\.id), ["arte", "feed-only"])
        XCTAssertEqual(registry.enabledVideoSources().count, 2)

        let feed = try await registry.fetchVideoFeed(
            extensionID: "documentaries", sourceID: "arte", request: CargoExtensionVideoFeedRequest()
        )
        XCTAssertEqual(feed.items.map(\.id), ["arte-105579"])
        XCTAssertEqual(feed.nextCursor, "p2")
        XCTAssertTrue(feed.hasMore)

        let search = try await registry.searchVideo(
            extensionID: "documentaries", sourceID: "arte", request: CargoExtensionVideoSearchRequest(query: "quantum")
        )
        XCTAssertEqual(search.items.map(\.id), ["arte-search-1"])

        let channel = try await registry.fetchVideoChannel(
            extensionID: "documentaries", sourceID: "arte", request: CargoExtensionVideoChannelRequest(channelID: "science")
        )
        XCTAssertEqual(channel.channel?.name, "ARTE Science")
        XCTAssertEqual(channel.items.map(\.id), ["arte-ch-1"])

        let resolved = try await registry.resolveVideo(extensionID: "documentaries", sourceID: "arte", videoID: "arte-105579")
        XCTAssertEqual(resolved.response.headers, ["User-Agent": "Cargo/1.0", "Referer": "https://www.example.com/"])

        do {
            _ = try await registry.searchVideo(
                extensionID: "documentaries", sourceID: "feed-only", request: CargoExtensionVideoSearchRequest(query: "x")
            )
            XCTFail("Unsupported search must throw.")
        } catch {
            XCTAssertEqual(error as? CargoExtensionRegistryError, .capabilityUnsupported("Feed Only does not support search."))
        }

        do {
            _ = try await registry.fetchVideoFeed(
                extensionID: "documentaries", sourceID: "missing", request: CargoExtensionVideoFeedRequest()
            )
            XCTFail("Missing video source must throw.")
        } catch {
            XCTAssertEqual(error as? CargoExtensionRegistryError, .videoSourceNotFound("missing"))
        }

        stub.resolvePayload = #"{"videoURL":"https://127.0.0.1/private.m3u8","format":"hls"}"#
        do {
            _ = try await registry.resolveVideo(extensionID: "documentaries", sourceID: "arte", videoID: "arte-105579")
            XCTFail("Private resolved URL must be rejected.")
        } catch {
            XCTAssertTrue(error is CargoExtensionClientError)
        }
    }

    func testRelayValidatesDNSAndSelectsHighestHLSVariant() async throws {
        do {
            _ = try await CargoExtensionVideoRelay.validatePublicURL(
                "https://rebind.example.com/video.m3u8",
                lookupAddresses: { _ in ["127.0.0.1"] }
            )
            XCTFail("Loopback DNS result must be blocked.")
        } catch {
            XCTAssertEqual(error as? CargoExtensionVideoRelayError, .blockedAddress)
        }

        let target = CargoExtensionVideoPlayID.Target(extensionID: "documentaries", sourceID: "arte", videoID: "a1")
        let resolved = CargoExtensionVideoResolveResponse(
            videoURL: "https://cdn.example.com/hls/master.m3u8",
            headers: ["User-Agent": "Cargo/1.0", "Authorization": "Bearer secret"],
            format: .hls,
            isLive: false,
            durationSeconds: 1800,
            captions: [CargoExtensionVideoCaption(language: "en", label: "English", url: "https://cdn.example.com/en.vtt")],
            skipSegments: [CargoExtensionVideoSkipSegment(startSeconds: 0, endSeconds: 15, kind: "intro")]
        )
        let masterPlaylist = """
        #EXTM3U
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="English",URI="audio/index.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=800000,AUDIO="aud"
        low/index.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=3500000,AUDIO="aud"
        high/index.m3u8
        """
        let prepared = try await CargoExtensionVideoRelay.prepareStream(
            target: target,
            resolved: resolved,
            title: "Quantum Reality",
            lookupAddresses: { _ in ["93.184.216.34"] },
            fetcher: { _, _, _ in
                CargoYouTubeLiveResponse(data: Data(masterPlaylist.utf8), status: 200, contentType: "application/vnd.apple.mpegurl")
            },
            ffmpegAvailable: { false }
        )
        XCTAssertTrue(prepared.stream.isExtensionStream)
        XCTAssertTrue(prepared.stream.useHLSProxy)
        XCTAssertTrue(prepared.stream.isHLSProxy)
        XCTAssertFalse(prepared.stream.isLive)
        XCTAssertEqual(prepared.stream.videoURL.absoluteString, "https://cdn.example.com/hls/high/index.m3u8")
        XCTAssertEqual(prepared.stream.audioURL?.absoluteString, "https://cdn.example.com/hls/audio/index.m3u8")
        XCTAssertEqual(prepared.stream.headers, ["User-Agent": "Cargo/1.0"])
        XCTAssertEqual(prepared.subtitles.count, 1)
        XCTAssertEqual(prepared.skipSegments.first?.category, "intro")
    }

    func testRemoteAPINeverExposesResolveRouteAndAllowsExtensionVideoFeedback() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExtensionVideoAPITest-\(UUID().uuidString)", isDirectory: true)
        let coordinator = CargoCoordinator(store: CargoStore(stateURL: directory.appendingPathComponent("state.json")))
        let router = CargoRemoteAPIRouter(
            controller: CargoRemoteController(coordinator: coordinator),
            token: "shared-token",
            localCLIToken: "cli-token",
            networkScope: .localhost,
            pairedDevices: CargoPairedDevices(),
            presenceRegistry: CargoRemotePresenceRegistry(residentName: "Test Mac")
        )

        func call(_ path: String, body: String) async -> CargoAPIResponse {
            await router.handle(CargoAPIRequest(
                method: "POST",
                uri: path,
                headers: ["authorization": "Bearer cli-token"],
                body: Data(body.utf8),
                remoteAddress: "127.0.0.1"
            ))
        }

        let resolveResponse = await call("/v1/extensions/doc/video/arte/resolve", body: #"{"id":"a1"}"#)
        XCTAssertEqual(resolveResponse.statusCode, 404)

        let feedResponse = await call("/v1/extensions/doc/video/arte/feed", body: "{}")
        XCTAssertEqual(feedResponse.statusCode, 404)
        XCTAssertTrue(String(decoding: feedResponse.body, as: UTF8.self).contains("the extension doc"))

        let feedbackResponse = await call("/v1/youtube/feedback", body: #"{"videoID":"extvideo:doc:arte:a1","action":"notInterested"}"#)
        XCTAssertEqual(feedbackResponse.statusCode, 200)
    }

    func testDiscoverServiceMergesExtensionCandidatesWithoutYouTubeKey() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let service = YouTubeDiscoverService(client: YouTubeClient(keyProvider: { nil }))
        service.inputs.now = { now }
        service.inputs.random = { _ in 0 }
        service.inputs.extensionVideoCandidates = {
            [
                CargoDiscoverCandidate(
                    videoID: "arte-1",
                    title: "Quantum Film",
                    channelID: "science",
                    channelTitle: "ARTE Science",
                    publishedAt: now.addingTimeInterval(-365 * 4 * 86_400),
                    durationSeconds: 3200,
                    viewCount: 10_000,
                    thumbnailURL: nil,
                    isLive: false,
                    source: .extensionSource,
                    fetchedAt: now,
                    extensionID: "doc",
                    videoSourceID: "arte",
                    videoSourceName: "ARTE.tv",
                    evergreen: true,
                    allowBackCatalog: true,
                    minDurationSeconds: 1200
                ),
                CargoDiscoverCandidate(
                    videoID: "nhk-live",
                    title: "NHK World Live",
                    channelID: "nhk",
                    channelTitle: "NHK World",
                    publishedAt: now,
                    durationSeconds: nil,
                    viewCount: nil,
                    thumbnailURL: nil,
                    isLive: true,
                    source: .extensionSource,
                    fetchedAt: now,
                    extensionID: "doc",
                    videoSourceID: "nhk",
                    videoSourceName: "NHK World"
                )
            ]
        }

        let state = await service.state(refresh: true)
        XCTAssertNil(state.note)
        XCTAssertEqual(state.rows.map(\.id), ["for-you", "live-now", "ext-doc-arte"])

        try await service.feedback(videoID: "extvideo:doc:arte:arte-1", action: .notInterested)
        let afterHide = await service.state(refresh: false)
        XCTAssertFalse(afterHide.rows.contains { $0.items.contains { $0.videoID == "arte-1" } })

        let seeds = try await service.addSeed(
            text: "history documentary",
            weight: .boost,
            until: nil,
            minDurationSeconds: 1200,
            allowBackCatalog: true
        )
        XCTAssertEqual(seeds.seeds.first?.minDurationSeconds, 1200)
        XCTAssertEqual(seeds.seeds.first?.allowBackCatalog, true)
    }

    func testCLIAndMCPExtensionVideoAndSeedCommands() throws {
        XCTAssertEqual(
            try CargoCLI.parseExtensionCommand(["video-feed", "doc:arte", "--cursor", "p2", "--limit", "15"]),
            .videoFeed(extensionID: "doc", sourceID: "arte", cursor: "p2", limit: 15)
        )
        XCTAssertEqual(
            try CargoCLI.parseExtensionCommand(["video-feed", "doc", "arte"]),
            .videoFeed(extensionID: "doc", sourceID: "arte", cursor: nil, limit: nil)
        )
        XCTAssertEqual(
            try CargoCLI.parseExtensionCommand(["video-search", "doc:arte", "quantum", "world"]),
            .videoSearch(extensionID: "doc", sourceID: "arte", query: "quantum world", cursor: nil, limit: nil)
        )
        XCTAssertEqual(
            try CargoCLI.parseExtensionCommand(["video-channel", "doc:arte", "science"]),
            .videoChannel(extensionID: "doc", sourceID: "arte", channelID: "science", cursor: nil, limit: nil)
        )

        XCTAssertEqual(
            try CargoMCP.cliArguments(
                forTool: "cargo_extensions",
                input: ["action": "video_search", "target": "doc:arte", "query": "quantum", "cursor": "c2"]
            ),
            ["extensions", "video-search", "doc:arte", "quantum", "--cursor", "c2"]
        )
        XCTAssertEqual(
            try CargoMCP.cliArguments(
                forTool: "cargo_youtube_seed_add",
                input: ["seed": "physics", "min_duration_seconds": 1200, "allow_back_catalog": true]
            ),
            ["youtube", "seed", "add", "physics", "--min-duration", "1200", "--back-catalog"]
        )
    }
}
