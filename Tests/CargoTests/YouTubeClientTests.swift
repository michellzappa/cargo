import CargoRemoteKit
import Foundation
import XCTest
@testable import Cargo

@MainActor
final class YouTubeClientTests: XCTestCase {
    /// Answers each request from a script and records the URLs.
    private final class Script: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: [URL] = []
        private var current = Date(timeIntervalSince1970: 1_796_000_000)
        let respond: @Sendable (URL) -> (String, Int)

        init(_ respond: @escaping @Sendable (URL) -> (String, Int)) { self.respond = respond }

        var requests: [URL] { lock.withLock { urls } }
        var date: Date {
            get { lock.withLock { current } }
            set { lock.withLock { current = newValue } }
        }

        func fetch(_ url: URL) -> (Data, Int) {
            lock.withLock { urls.append(url) }
            let (body, status) = respond(url)
            return (Data(body.utf8), status)
        }
    }

    private nonisolated static let searchBody = """
    {"items":[
      {"id":{"videoId":"aaaaaaaaaaa"},"snippet":{"title":"Rock &amp; Roll","channelTitle":"Chan A","publishedAt":"2020-01-02T03:04:05Z","liveBroadcastContent":"none","thumbnails":{"medium":{"url":"https://i.ytimg.com/a.jpg"}}}},
      {"id":{"videoId":"bbbbbbbbbbb"},"snippet":{"title":"Live now","channelTitle":"Chan B","publishedAt":"2020-01-02T03:04:05Z","liveBroadcastContent":"live"}},
      {"id":{"videoId":"ccccccccccc"},"snippet":{"title":"Soon","channelTitle":"Chan C","publishedAt":"2020-01-02T03:04:05Z","liveBroadcastContent":"upcoming"}}
    ]}
    """
    private nonisolated static let videosBody = """
    {"items":[{"id":"aaaaaaaaaaa","contentDetails":{"duration":"PT1H2M3S","definition":"hd"}}]}
    """
    private nonisolated static let linkBody = """
    {"items":[{"id":"dQw4w9WgXcQ","snippet":{"title":"Linked","channelTitle":"Chan L","publishedAt":"2009-10-25T06:57:33Z","liveBroadcastContent":"none"},"contentDetails":{"duration":"PT3M32S"}}]}
    """

    private func makeClient(_ script: Script, key: String? = "SECRET-KEY") -> YouTubeClient {
        YouTubeClient(
            keyProvider: { key },
            fetch: { url in script.fetch(url) },
            now: { script.date }
        )
    }

    private func okScript() -> Script {
        Script { url in
            if url.path.hasSuffix("/search") { return (Self.searchBody, 200) }
            if url.path.hasSuffix("/videos"), url.query?.contains("snippet") == true { return (Self.linkBody, 200) }
            return (Self.videosBody, 200)
        }
    }

    func testSearchKeepsLiveDropsUpcomingAndAddsDuration() async throws {
        let script = okScript()
        let hits = try await makeClient(script).search(query: "rock")
        XCTAssertEqual(hits.count, 2)
        XCTAssertEqual(hits[1].ref, .youtubeVideo(id: "bbbbbbbbbbb"))
        XCTAssertEqual(hits[1].isLive, true)
        XCTAssertNil(hits[1].durationSeconds)
        XCTAssertNil(hits[0].isLive)
        let hit = try XCTUnwrap(hits.first)
        XCTAssertEqual(hit.sourceID, "youtube")
        XCTAssertEqual(hit.title, "Rock & Roll")
        XCTAssertEqual(hit.channel, "Chan A")
        XCTAssertEqual(hit.durationSeconds, 3_723)
        XCTAssertEqual(hit.publishedAt, "2020-01-02T03:04:05Z")
        XCTAssertEqual(hit.artworkURL, "https://i.ytimg.com/a.jpg")
        XCTAssertEqual(hit.ref, .youtubeVideo(id: "aaaaaaaaaaa"))
        XCTAssertEqual(script.requests.count, 2)
        let search = script.requests[0].absoluteString
        XCTAssertTrue(search.contains("part=snippet"))
        XCTAssertTrue(search.contains("type=video"))
        XCTAssertTrue(search.contains("maxResults=25"))
        XCTAssertTrue(script.requests[1].absoluteString.contains("id=aaaaaaaaaaa"))
    }

    func testRepeatQueryWithinADayMakesNoApiCall() async throws {
        let script = okScript()
        let client = makeClient(script)
        _ = try await client.search(query: "Rock  Roll")
        let before = script.requests.count
        let again = try await client.search(query: "  rock roll ")
        XCTAssertEqual(again.count, 2)
        XCTAssertEqual(script.requests.count, before)
    }

    func testLinkMakesOneVideosCallAndNoSearch() async throws {
        let script = okScript()
        let hits = try await makeClient(script).search(query: "https://youtu.be/dQw4w9WgXcQ")
        XCTAssertEqual(script.requests.count, 1)
        XCTAssertTrue(script.requests[0].path.hasSuffix("/videos"))
        XCTAssertEqual(hits.first?.title, "Linked")
        XCTAssertEqual(hits.first?.durationSeconds, 212)
        XCTAssertEqual(hits.first?.ref, .youtubeVideo(id: "dQw4w9WgXcQ"))
    }

    func testQuotaExceededBlocksUntilMidnightPacific() async throws {
        let script = Script { _ in
            ("""
            {"error":{"code":403,"message":"quota","errors":[{"reason":"quotaExceeded"}]}}
            """, 403)
        }
        let client = makeClient(script)
        do {
            _ = try await client.search(query: "one")
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "YouTube search quota used up for today")
        }
        XCTAssertEqual(script.requests.count, 1)
        XCTAssertEqual(client.quotaBlockedUntil, CargoYouTubeQuota.nextReset(after: script.date))
        // A different query makes no call while the block holds.
        do {
            _ = try await client.search(query: "two")
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error.localizedDescription, "YouTube search quota used up for today")
        }
        XCTAssertEqual(script.requests.count, 1)
        // After the reset time the client calls the API again.
        script.date = CargoYouTubeQuota.nextReset(after: script.date).addingTimeInterval(1)
        _ = try? await client.search(query: "three")
        XCTAssertEqual(script.requests.count, 2)
    }

    func testMissingKeyFailsBeforeAnyCall() async {
        let script = okScript()
        do {
            _ = try await makeClient(script, key: nil).search(query: "rock")
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? YouTubeClient.ClientError, .noKey)
        }
        XCTAssertTrue(script.requests.isEmpty)
    }

    func testErrorTextNeverHoldsTheKey() async {
        let script = Script { _ in (#"{"error":{"code":400,"message":"API key not valid."}}"#, 400) }
        do {
            _ = try await makeClient(script).search(query: "rock")
            XCTFail("expected an error")
        } catch {
            XCTAssertFalse(error.localizedDescription.contains("SECRET-KEY"))
        }
    }

    func testRegistryHasTheYouTubeSearcher() throws {
        let client = makeClient(okScript())
        let sources = CargoSources(searchers: [YouTubeSearcher(client: client)], downloaders: [])
        XCTAssertEqual(try sources.searcher(id: "youtube").displayName, "YouTube")
    }
}
