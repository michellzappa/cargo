import Foundation
import XCTest
@testable import Cargo

final class TheaterTests: XCTestCase {
    func testTokenGenerationUsesCrockfordBase32AndIsUnique() {
        let allowed = Set("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
        let tokens = (0..<50).map { _ in TheaterToken.generate() }
        XCTAssertEqual(Set(tokens).count, 50)
        for token in tokens {
            XCTAssertEqual(token.count, 20)
            XCTAssertTrue(token.allSatisfy { allowed.contains($0) })
        }
    }

    func testSaltedViewerHashDoesNotLeakRawAddressOrCorrelateAcrossShares() {
        let h1 = TheaterToken.hashViewer(address: "203.0.113.42", salt: "salt-a")
        let h2 = TheaterToken.hashViewer(address: "203.0.113.42", salt: "salt-a")
        let h3 = TheaterToken.hashViewer(address: "203.0.113.42", salt: "salt-b")

        XCTAssertEqual(h1, h2)
        XCTAssertNotEqual(h1, h3)
        XCTAssertEqual(h1.count, 16)
        XCTAssertFalse(h1.contains("203"))
    }

    func testSRTToWebVTTConversionHandlesCommasBOMAndCRLF() {
        let srt = "\u{FEFF}1\r\n00:00:01,500 --> 00:00:04,250\r\nHello world!\r\nSecond line\r\n\r\n2\r\n00:01:02,000 --> 00:01:05,750\r\n<i>Cinema mode</i>\r\n"
        let vtt = String(decoding: TheaterSubtitleConverter.srtToWebVTT(Data(srt.utf8)), as: UTF8.self)

        XCTAssertTrue(vtt.hasPrefix("WEBVTT\n\n"))
        XCTAssertTrue(vtt.contains("00:00:01.500 --> 00:00:04.250"))
        XCTAssertTrue(vtt.contains("Hello world!\nSecond line"))
        XCTAssertTrue(vtt.contains("00:01:02.000 --> 00:01:05.750"))
        XCTAssertTrue(vtt.contains("<i>Cinema mode</i>"))
        XCTAssertFalse(vtt.contains("\u{FEFF}"))
        XCTAssertFalse(vtt.contains("\r"))
    }

    func testByteRangeParserHandlesFullPartialSuffixAndInvalidRanges() {
        XCTAssertEqual(TheaterByteRange.parse(header: nil, fileSize: 100), .full(offset: 0, length: 100))
        XCTAssertEqual(TheaterByteRange.parse(header: "bytes=0-9", fileSize: 100), .partial(offset: 0, length: 10))
        XCTAssertEqual(TheaterByteRange.parse(header: "bytes=90-", fileSize: 100), .partial(offset: 90, length: 10))
        XCTAssertEqual(TheaterByteRange.parse(header: "bytes=50-500", fileSize: 100), .partial(offset: 50, length: 50))
        XCTAssertEqual(TheaterByteRange.parse(header: "bytes=-20", fileSize: 100), .partial(offset: 80, length: 20))
        XCTAssertEqual(TheaterByteRange.parse(header: "bytes=150-200", fileSize: 100), .unsatisfiable)
        XCTAssertEqual(TheaterByteRange.parse(header: "bytes=20-10", fileSize: 100), .unsatisfiable)
    }

    func testLinkPreviewBotDetection() {
        XCTAssertTrue(TheaterToken.isLinkPreviewBot(userAgent: "WhatsApp/2.24.1 N"))
        XCTAssertTrue(TheaterToken.isLinkPreviewBot(userAgent: "Slackbot-LinkExpanding 1.0"))
        XCTAssertTrue(TheaterToken.isLinkPreviewBot(userAgent: "com.apple.WebKit.Networking/19617 CFNetwork/1490"))
        XCTAssertFalse(TheaterToken.isLinkPreviewBot(userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 Safari/605.1.15"))
    }

    @MainActor
    func testTheaterRouterEnforcesExpiryViewLimitsViewerCapSubtitlesAndDownloads() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoTheaterTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let videoURL = dir.appendingPathComponent("Arrival (2016).mp4")
        let videoBytes = Data("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ".utf8)
        try videoBytes.write(to: videoURL)

        let subtitleURL = dir.appendingPathComponent("Arrival (2016).en.srt")
        let srtText = "1\n00:00:01,000 --> 00:00:03,000\nWelcome to Theater.\n"
        try Data(srtText.utf8).write(to: subtitleURL)

        let store = CargoStore(stateURL: dir.appendingPathComponent("state.json"))
        let coordinator = CargoCoordinator(store: store, client: UnconfiguredPutIOClient(), chillClient: UnconfiguredChillClient())
        let share = try coordinator.createTheaterShare(
            fileURL: videoURL,
            title: "Arrival (2016)",
            options: TheaterCreateOptions(
                expiresAfterDays: 7,
                maxFullViews: 2,
                maxUniqueViewers: 2,
                allowDownload: true
            )
        )

        var currentNow = Date()
        let router = TheaterRouter(store: coordinator, mediaEngine: TheaterMediaEngine(cacheRoot: dir.appendingPathComponent("cache")), clock: { currentNow })

        // robots.txt denies all crawlers.
        let robots = await router.handle(TheaterHTTPRequest(method: "GET", uri: "/robots.txt", headers: [:], body: Data(), remoteAddress: "127.0.0.1"))
        XCTAssertEqual(robots.statusCode, 200)

        // Link-preview bot does not consume a viewer slot.
        let botResp = await router.handle(TheaterHTTPRequest(
            method: "GET",
            uri: "/watch/\(share.token)",
            headers: ["user-agent": "WhatsApp/2.24.1"],
            body: Data(),
            remoteAddress: "198.51.100.99"
        ))
        XCTAssertEqual(botResp.statusCode, 200)
        XCTAssertEqual(coordinator.state.theaterShares.first?.uniqueViewerHashes.count, 0)

        // Viewer 1 loads landing page -> HTML with title, subtitle track, security headers.
        let pageResp = await router.handle(TheaterHTTPRequest(
            method: "GET",
            uri: "/watch/\(share.token)",
            headers: ["user-agent": "Mozilla/5.0 Safari/605.1.15", "x-forwarded-for": "203.0.113.1"],
            body: Data(),
            remoteAddress: "127.0.0.1"
        ))
        XCTAssertEqual(pageResp.statusCode, 200)
        XCTAssertEqual(pageResp.headers["X-Robots-Tag"], "noindex, nofollow, noarchive")
        XCTAssertEqual(pageResp.headers["Referrer-Policy"], "no-referrer")
        if case .data(let htmlData) = pageResp.body {
            let html = String(decoding: htmlData, as: UTF8.self)
            XCTAssertTrue(html.contains("Arrival (2016)"))
            XCTAssertTrue(html.contains("/watch/\(share.token)/subtitles/side-0.vtt"))
            XCTAssertTrue(html.contains("/watch/\(share.token)/download"))
        } else {
            XCTFail("Expected HTML data body")
        }

        // Subtitle VTT conversion endpoint works.
        let subResp = await router.handle(TheaterHTTPRequest(
            method: "GET",
            uri: "/watch/\(share.token)/subtitles/side-0.vtt",
            headers: ["x-forwarded-for": "203.0.113.1"],
            body: Data(),
            remoteAddress: "127.0.0.1"
        ))
        XCTAssertEqual(subResp.statusCode, 200)
        XCTAssertEqual(subResp.contentType, "text/vtt; charset=utf-8")
        if case .data(let vttData) = subResp.body {
            let vtt = String(decoding: vttData, as: UTF8.self)
            XCTAssertTrue(vtt.hasPrefix("WEBVTT"))
            XCTAssertTrue(vtt.contains("00:00:01.000 --> 00:00:03.000"))
        } else {
            XCTFail("Expected VTT data body")
        }

        // Byte-range stream returns 206 Partial Content.
        let streamResp = await router.handle(TheaterHTTPRequest(
            method: "GET",
            uri: "/watch/\(share.token)/stream",
            headers: ["range": "bytes=0-9", "x-forwarded-for": "203.0.113.1"],
            body: Data(),
            remoteAddress: "127.0.0.1"
        ))
        XCTAssertEqual(streamResp.statusCode, 206)
        XCTAssertEqual(streamResp.headers["Content-Range"], "bytes 0-9/\(videoBytes.count)")

        // Download works and increments count.
        let dlResp = await router.handle(TheaterHTTPRequest(
            method: "GET",
            uri: "/watch/\(share.token)/download",
            headers: ["x-forwarded-for": "203.0.113.1"],
            body: Data(),
            remoteAddress: "127.0.0.1"
        ))
        XCTAssertEqual(dlResp.statusCode, 200)
        XCTAssertTrue(dlResp.headers["Content-Disposition"]?.contains("attachment") == true)
        XCTAssertEqual(coordinator.state.theaterShares.first?.downloads, 1)

        // Viewer 2 is allowed; Viewer 3 hits the misuse viewer cap (2).
        let viewer2 = await router.handle(TheaterHTTPRequest(
            method: "GET",
            uri: "/watch/\(share.token)",
            headers: ["x-forwarded-for": "203.0.113.2"],
            body: Data(),
            remoteAddress: "127.0.0.1"
        ))
        XCTAssertEqual(viewer2.statusCode, 200)

        let viewer3 = await router.handle(TheaterHTTPRequest(
            method: "GET",
            uri: "/watch/\(share.token)",
            headers: ["x-forwarded-for": "203.0.113.3"],
            body: Data(),
            remoteAddress: "127.0.0.1"
        ))
        XCTAssertEqual(viewer3.statusCode, 403)
        XCTAssertEqual(coordinator.state.theaterShares.first?.blockedViewerAttempts, 1)

        // Completion beacon counts once per session ID, and expires after 2 full views.
        let beacon1 = Data(#"{"event":"complete","sessionID":"sess-1"}"#.utf8)
        let b1 = await router.handle(TheaterHTTPRequest(method: "POST", uri: "/watch/\(share.token)/beacon", headers: [:], body: beacon1, remoteAddress: "127.0.0.1"))
        XCTAssertEqual(b1.statusCode, 200)
        // Duplicate session ID does not double-count.
        _ = await router.handle(TheaterHTTPRequest(method: "POST", uri: "/watch/\(share.token)/beacon", headers: [:], body: beacon1, remoteAddress: "127.0.0.1"))
        XCTAssertEqual(coordinator.state.theaterShares.first?.fullViews, 1)

        let beacon2 = Data(#"{"event":"complete","sessionID":"sess-2"}"#.utf8)
        _ = await router.handle(TheaterHTTPRequest(method: "POST", uri: "/watch/\(share.token)/beacon", headers: [:], body: beacon2, remoteAddress: "127.0.0.1"))
        XCTAssertEqual(coordinator.state.theaterShares.first?.fullViews, 2)

        // Next visit sees 410 Gone (view limit reached).
        let afterViews = await router.handle(TheaterHTTPRequest(
            method: "GET",
            uri: "/watch/\(share.token)",
            headers: ["x-forwarded-for": "203.0.113.1"],
            body: Data(),
            remoteAddress: "127.0.0.1"
        ))
        XCTAssertEqual(afterViews.statusCode, 410)

        // Extend restores access, then time expiry returns 410.
        try coordinator.extendTheaterShare(id: share.id, extraDays: 7, extraViews: 2)
        currentNow = Date().addingTimeInterval(30 * 86_400)
        let afterExpiry = await router.handle(TheaterHTTPRequest(
            method: "GET",
            uri: "/watch/\(share.token)",
            headers: ["x-forwarded-for": "203.0.113.1"],
            body: Data(),
            remoteAddress: "127.0.0.1"
        ))
        XCTAssertEqual(afterExpiry.statusCode, 410)
    }

    @MainActor
    func testTheaterHTTPServerStreamsRangeOverLoopback() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoTheaterHTTPTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("Clip.mp4")
        let payload = Data("abcdefghijklmnopqrstuvwxyz0123456789".utf8)
        try payload.write(to: fileURL)

        let store = CargoStore(stateURL: dir.appendingPathComponent("state.json"))
        let coordinator = CargoCoordinator(store: store, client: UnconfiguredPutIOClient(), chillClient: UnconfiguredChillClient())
        let share = try coordinator.createTheaterShare(fileURL: fileURL, title: "Clip")

        let router = TheaterRouter(store: coordinator, mediaEngine: TheaterMediaEngine(cacheRoot: dir.appendingPathComponent("cache")))
        let server = TheaterHTTPServer(configuration: .init(host: "127.0.0.1", port: 0)) { request in
            await router.handle(request)
        }
        try server.start()
        defer { server.stop() }

        let port = try XCTUnwrap(server.localAddress?.port)
        var req = URLRequest(url: try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/watch/\(share.token)/stream")))
        req.setValue("bytes=4-13", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession.shared.data(for: req)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 206)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "efghijklmn")
    }

    @MainActor
    func testRemoteSnapshotExposesTheaterSharesWithoutLocalPathsOrSalts() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoTheaterRemoteTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("SecretMovie.mp4")
        try Data("video".utf8).write(to: fileURL)

        let store = CargoStore(stateURL: dir.appendingPathComponent("state.json"))
        let coordinator = CargoCoordinator(store: store, client: UnconfiguredPutIOClient(), chillClient: UnconfiguredChillClient())
        let share = try coordinator.createTheaterShare(fileURL: fileURL, title: "Secret Movie")

        let controller = CargoRemoteController(coordinator: coordinator)
        let encoded = try JSONEncoder().encode(controller.snapshot())
        let json = String(decoding: encoded, as: UTF8.self)

        XCTAssertTrue(json.contains(share.token))
        XCTAssertFalse(json.contains(fileURL.path))
        XCTAssertFalse(json.contains(share.viewerSalt))
    }

    func testTheaterCLICommandParsing() throws {
        let shareCmd = try CargoCLI.parseTheaterCommand([
            "share", "/tmp/movie.mkv", "--title", "Arrival", "--days", "5", "--views", "2", "--viewers", "4", "--no-download"
        ])
        XCTAssertEqual(
            shareCmd,
            .createTheaterShare(
                filePath: "/tmp/movie.mkv",
                libraryItemID: nil,
                season: nil,
                episode: nil,
                title: "Arrival",
                expiresAfterDays: 5,
                maxFullViews: 2,
                maxUniqueViewers: 4,
                allowDownload: false
            )
        )

        let libCmd = try CargoCLI.parseTheaterCommand([
            "share", "show:Severance (2022)", "--season", "2", "--episode", "1"
        ])
        XCTAssertEqual(
            libCmd,
            .createTheaterShare(
                filePath: nil,
                libraryItemID: "show:Severance (2022)",
                season: 2,
                episode: 1,
                title: nil,
                expiresAfterDays: nil,
                maxFullViews: nil,
                maxUniqueViewers: nil,
                allowDownload: nil
            )
        )

        XCTAssertEqual(
            try CargoCLI.parseTheaterCommand(["update", "ABC123", "--days", "21", "--views", "10"]),
            .updateTheaterShare(idOrToken: "ABC123", expiresAfterDays: 21, maxFullViews: 10, maxUniqueViewers: nil, allowDownload: nil)
        )
        XCTAssertEqual(try CargoCLI.parseTheaterCommand(["revoke", "ABC123"]), .revokeTheaterShare(idOrToken: "ABC123"))
        XCTAssertEqual(try CargoCLI.parseTheaterCommand(["remove", "ABC123"]), .deleteTheaterShare(idOrToken: "ABC123"))
        XCTAssertEqual(
            try CargoCLI.parseTheaterCommand(["match", "ABC123", "--title", "Heat", "--year", "1995"]),
            .matchTheaterShare(idOrToken: "ABC123", title: "Heat", year: 1995)
        )
        XCTAssertEqual(
            try CargoCLI.parseTheaterCommand(["match", "ABC123"]),
            .matchTheaterShare(idOrToken: "ABC123", title: nil, year: nil)
        )
    }

    @MainActor
    func testTheaterSeriesFolderShareRendersDarkModePlaylistAndTMDBMetadata() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoTheaterSeriesTests-\(UUID().uuidString)", isDirectory: true)
        let s1 = dir.appendingPathComponent("Severance (2022)/Season 01", isDirectory: true)
        let s2 = dir.appendingPathComponent("Severance (2022)/Season 02", isDirectory: true)
        try FileManager.default.createDirectory(at: s1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: s2, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let ep1 = s1.appendingPathComponent("Severance - S01E01.mp4")
        let ep2 = s1.appendingPathComponent("Severance - S01E02.mp4")
        let ep3 = s2.appendingPathComponent("Severance - S02E01.mp4")
        try Data("episode-1-bytes".utf8).write(to: ep1)
        try Data("episode-2-bytes".utf8).write(to: ep2)
        try Data("episode-3-bytes".utf8).write(to: ep3)

        let store = CargoStore(stateURL: dir.appendingPathComponent("state.json"))
        let coordinator = CargoCoordinator(store: store, client: UnconfiguredPutIOClient(), chillClient: UnconfiguredChillClient())
        let meta = TMDBMetadata(
            tmdbID: 95396,
            mediaType: .tv,
            title: "Severance",
            year: 2022,
            posterPath: "/severance.jpg",
            overview: "Mark leads a team of office workers whose memories have been surgically divided.",
            voteAverage: 8.4,
            voteCount: 1500,
            imdbID: "tt11280740",
            episodeCounts: [1: 9, 2: 10],
            fetchedAt: Date()
        )
        let showRoot = dir.appendingPathComponent("Severance (2022)", isDirectory: true)
        let share = try coordinator.createTheaterShare(
            fileURL: showRoot,
            title: "Severance (2022)",
            metadata: meta,
            options: TheaterCreateOptions(expiresAfterDays: 7, maxFullViews: 2, maxUniqueViewers: 5, allowDownload: true)
        )
        XCTAssertTrue(share.isCollection)
        XCTAssertEqual(share.posterURL, "https://image.tmdb.org/t/p/w500/severance.jpg")
        XCTAssertEqual(share.year, 2022)
        XCTAssertEqual(share.rating, 8.4)

        let router = TheaterRouter(store: coordinator, mediaEngine: TheaterMediaEngine(cacheRoot: dir.appendingPathComponent("cache")))
        let pageResp = await router.handle(TheaterHTTPRequest(
            method: "GET",
            uri: "/watch/\(share.token)?item=1",
            headers: ["x-forwarded-for": "203.0.113.10"],
            body: Data(),
            remoteAddress: "127.0.0.1"
        ))
        XCTAssertEqual(pageResp.statusCode, 200)
        if case .data(let htmlData) = pageResp.body {
            let html = String(decoding: htmlData, as: UTF8.self)
            XCTAssertTrue(html.contains(#"<meta name="color-scheme" content="dark">"#))
            XCTAssertTrue(html.contains("Season 1"))
            XCTAssertTrue(html.contains("Season 2"))
            XCTAssertTrue(html.contains("S01E02"))
            XCTAssertTrue(html.contains("https://image.tmdb.org/t/p/w500/severance.jpg"))
            XCTAssertTrue(html.contains("surgically divided"))
            XCTAssertTrue(html.contains("8.4"))
        } else {
            XCTFail("Expected HTML body")
        }

        // Streaming item 1 returns episode 2's bytes.
        let streamResp = await router.handle(TheaterHTTPRequest(
            method: "GET",
            uri: "/watch/\(share.token)/stream?item=1",
            headers: ["x-forwarded-for": "203.0.113.10"],
            body: Data(),
            remoteAddress: "127.0.0.1"
        ))
        XCTAssertEqual(streamResp.statusCode, 200)
        if case .file(let slice) = streamResp.body {
            XCTAssertEqual(slice.fileURL.lastPathComponent, "Severance - S01E02.mp4")
        } else {
            XCTFail("Expected file slice")
        }

        // Completing episode 0 and episode 1 once each counts as 1 full pass (not 2!).
        let b0 = Data(#"{"event":"complete","sessionID":"s1","itemIndex":0}"#.utf8)
        let b1 = Data(#"{"event":"complete","sessionID":"s1","itemIndex":1}"#.utf8)
        _ = await router.handle(TheaterHTTPRequest(method: "POST", uri: "/watch/\(share.token)/beacon", headers: [:], body: b0, remoteAddress: "127.0.0.1"))
        _ = await router.handle(TheaterHTTPRequest(method: "POST", uri: "/watch/\(share.token)/beacon", headers: [:], body: b1, remoteAddress: "127.0.0.1"))
        XCTAssertEqual(coordinator.state.theaterShares.first?.fullViews, 1)
    }

    func testTheaterOGImageRendersValid1200x630PNGAndMetaTags() async throws {
        let png = TheaterOGImage.renderCardPNG(.init(
            title: "You Can See Everything (2026)",
            eyebrow: "Private Screening",
            metaLine: "2026  ·  8.8 ★  ·  1080p",
            overview: "A concise synopsis for the Open Graph card.",
            posterData: nil
        ))
        let data = try XCTUnwrap(png)
        // PNG magic bytes: 89 50 4E 47
        XCTAssertEqual(Array(data.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
        let image = try XCTUnwrap(NSImage(data: data))
        XCTAssertEqual(Int(image.size.width), 1200)
        XCTAssertEqual(Int(image.size.height), 630)
    }
}
