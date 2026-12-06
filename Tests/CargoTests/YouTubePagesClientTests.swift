import CargoRemoteKit
import Foundation
import XCTest
@testable import Cargo

/// The video page and channel page use `videos.list`, `channels.list` and `playlistItems.list` only.
@MainActor
final class YouTubePagesClientTests: XCTestCase {
    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: [URL] = []
        func add(_ url: URL) { lock.withLock { urls.append(url) } }
        var paths: [String] { lock.withLock { urls.map(\.path) } }
    }

    private nonisolated static let channelID = "UCuAXFkgsw1L7xaCfnd5JJOw"

    private func client(_ log: Log) -> YouTubeClient {
        YouTubeClient(keyProvider: { "SECRET-KEY" }, fetch: { url in
            log.add(url)
            let body: String
            if url.path.hasSuffix("/channels") {
                body = """
                {"items":[{"id":"\(Self.channelID)","snippet":{"title":"A channel","customUrl":"@achannel","thumbnails":{"medium":{"url":"https://yt3/a.jpg"}}},"statistics":{"subscriberCount":"4200"},"contentDetails":{"relatedPlaylists":{"uploads":"UUuAXFkgsw1L7xaCfnd5JJOw"}}}]}
                """
            } else if url.path.hasSuffix("/playlistItems") {
                body = """
                {"items":[{"contentDetails":{"videoId":"aaaaaaaaaaa"}},{"contentDetails":{"videoId":"bbbbbbbbbbb"}}],"nextPageToken":"NEXT"}
                """
            } else {
                body = """
                {"items":[
                  {"id":"aaaaaaaaaaa","snippet":{"title":"One","channelId":"\(Self.channelID)","channelTitle":"A channel","description":"Text","publishedAt":"2020-01-02T03:04:05Z","liveBroadcastContent":"none","thumbnails":{"medium":{"url":"https://i/m.jpg"},"standard":{"url":"https://i/s.jpg"}}},"contentDetails":{"duration":"PT3M"},"statistics":{"viewCount":"1500"}},
                  {"id":"bbbbbbbbbbb","snippet":{"title":"Live","channelTitle":"A channel","liveBroadcastContent":"live"},"contentDetails":{"duration":"PT0S"}}
                ]}
                """
            }
            return (Data(body.utf8), 200)
        })
    }

    func testVideoDetailReadsOneCallAndCaches() async throws {
        let log = Log()
        let youtube = client(log)
        let detail = try await youtube.videoDetail(videoID: "aaaaaaaaaaa")
        XCTAssertEqual(detail.channelID, Self.channelID)
        XCTAssertEqual(detail.viewCount, 1_500)
        XCTAssertEqual(detail.durationSeconds, 180)
        XCTAssertEqual(detail.description, "Text")
        XCTAssertEqual(detail.thumbnailURL, "https://i/s.jpg")
        _ = try await youtube.videoDetail(videoID: "aaaaaaaaaaa")
        XCTAssertEqual(log.paths, ["/youtube/v3/videos"])
    }

    func testChannelPageNeverSearchesAndKeepsLiveUploads() async throws {
        let log = Log()
        let youtube = client(log)
        let page = try await youtube.channelPage(channel: "@achannel", pageToken: nil)
        XCTAssertEqual(page.title, "A channel")
        XCTAssertEqual(page.handle, "@achannel")
        XCTAssertEqual(page.subscriberCount, 4_200)
        // A live upload stays, with a LIVE badge and Play now only (#303).
        XCTAssertEqual(page.uploads.map(\.title), ["One", "Live"])
        XCTAssertEqual(page.uploads.last?.isLive, true)
        XCTAssertEqual(page.nextPageToken, "NEXT")
        XCTAssertFalse(log.paths.contains { $0.hasSuffix("/search") })
        let again = try await youtube.channelPage(channel: "@achannel", pageToken: nil)
        XCTAssertEqual(again, page)
        XCTAssertEqual(log.paths, ["/youtube/v3/channels", "/youtube/v3/playlistItems", "/youtube/v3/videos"])
    }

    func testBadChannelNeverReachesTheAPI() async {
        let log = Log()
        do {
            _ = try await client(log).channelPage(channel: "not a channel", pageToken: nil)
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? YouTubeClient.ClientError, .badChannel)
        }
        XCTAssertTrue(log.paths.isEmpty)
    }
}
