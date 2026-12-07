import CargoRemoteKit
import Foundation
import XCTest
@testable import Cargo

final class ListImportTests: XCTestCase {
    private let jsonLD = """
    <html><head>
    <meta property="og:site_name" content="The New York Times">
    <meta property="og:title" content="What to Watch &amp; Stream">
    <script type="application/ld+json">
    {"@context":"https://schema.org","@type":"ItemList","itemListElement":[
      {"@type":"ListItem","position":1,"item":{"@type":"Movie","name":"Perfect Days","datePublished":"2023-12-22","description":"Tokyo toilet cleaner."}},
      {"@type":"ListItem","position":2,"item":{"@type":"TVSeries","name":"Shogun","datePublished":"2024-02-27"}},
      {"@type":"ListItem","position":3,"item":{"@type":"Movie","name":"Anatomy of a Fall"}}]}
    </script></head><body><p>Hello</p></body></html>
    """

    func testJSONLDItemListYieldsTitlesYearsAndKinds() {
        let titles = CargoListPage.jsonLDTitles(jsonLD)
        XCTAssertEqual(titles.map(\.title), ["Perfect Days", "Shogun", "Anatomy of a Fall"])
        XCTAssertEqual(titles.map(\.year), [2023, 2024, nil])
        XCTAssertEqual(titles.map(\.kind), [.movie, .tv, .movie])
        XCTAssertEqual(titles.first?.blurb, "Tokyo toilet cleaner.")
    }

    func testJSONLDGraphAndTypeArrays() {
        let html = """
        <script type="application/ld+json">{"@graph":[{"@type":["Movie","CreativeWork"],"name":"Aftersun","datePublished":"2022"},{"@type":"Article","name":"Not a title"}]}</script>
        """
        XCTAssertEqual(CargoListPage.jsonLDTitles(html).map(\.title), ["Aftersun"])
    }

    func testSiteNameAndPageTitle() throws {
        let url = try XCTUnwrap(URL(string: "https://www.example.com/list"))
        XCTAssertEqual(CargoListPage.siteName(jsonLD, url: url), "The New York Times")
        XCTAssertEqual(CargoListPage.pageTitle(jsonLD), "What to Watch & Stream")
        XCTAssertEqual(CargoListPage.siteName("<html></html>", url: url), "example.com")
    }

    func testReadableTextDropsScriptsAndKeepsLines() {
        let html = "<html><script>var x=1;</script><nav>Menu</nav><h1>Best of 2026</h1><ul><li>Anora &amp; more</li><li>Sing Sing (2024)</li></ul></html>"
        XCTAssertEqual(CargoListPage.readableText(html), "Best of 2026\nAnora & more\nSing Sing (2024)")
    }

    /// A signed-out list page: an ad slot with an identifier, a script error box,
    /// a hidden sign-in overlay, noscript text, and the list inside `<main>`.
    private let pageWithInternals = """
    <html><head><title>Watching</title><script>window.onerror = function () {}</script></head><body>
    <div id="dfp-ad-top" class="ad top-ad"><p>Advertisement</p><p>div-gpt-ad-1234-0</p></div>
    <p>ad_slot_mid_1</p>
    <noscript>Please enable JavaScript in your browser settings.</noscript>
    <div class="css-1x2y error-box"><p>TypeError: undefined is not an object (evaluating 'e.data')</p></div>
    <div hidden><p>Log in to see your list</p></div>
    <div style="display: none"><p>Hidden promo</p></div>
    <main>
      <h1>What to Watch</h1>
      <p>Skip Advertisement</p>
      <section aria-label="list"><ol>
        <li><h2>Perfect Days</h2><p>A Tokyo toilet cleaner finds joy.</p></li>
        <li><h2>9-1-1</h2></li>
        <li><h2>WALL-E</h2></li>
      </ol></section>
      <div data-ad-slot="x"><p>Sponsored pick</p></div>
    </main>
    <footer>About us</footer>
    </body></html>
    """

    func testPageTextKeepsOnlyMainContent() {
        XCTAssertEqual(
            CargoListPageText.lines(pageWithInternals),
            ["What to Watch", "Perfect Days", "A Tokyo toilet cleaner finds joy.", "9-1-1", "WALL-E"]
        )
    }

    func testPageTextWithoutMainDropsAdsErrorsAndHiddenElements() {
        let html = pageWithInternals.replacingOccurrences(of: "<main>", with: "<div>").replacingOccurrences(of: "</main>", with: "</div>")
        XCTAssertEqual(
            CargoListPageText.lines(html),
            ["What to Watch", "Perfect Days", "A Tokyo toilet cleaner finds joy.", "9-1-1", "WALL-E"]
        )
    }

    func testPageInternalsAreRecognized() {
        for line in ["Advertisement", "SKIP ADVERTISEMENT", "div-gpt-ad-1234-0", "ad_slot_top", "dfp-ad-top",
                     "TypeError: undefined is not an object", "Please enable JavaScript to continue.",
                     "Something went wrong. Please try again.", "{\"slot\":\"top\"}", "a1b2c3d4e5f6a7b8", "  "] {
            XCTAssertTrue(CargoListPageText.isPageInternal(line), line)
        }
        for line in ["Perfect Days", "9-1-1", "WALL-E", "Se7en", "Blade Runner 2049", "Close", "M3GAN", "Spider-Man 2",
                     "Anora & more", "The 400 Blows"] {
            XCTAssertFalse(CargoListPageText.isPageInternal(line), line)
        }
    }

    func testInternalElementAttributes() {
        XCTAssertTrue(CargoListPageText.isInternalElement(#" class="ad-container""#))
        XCTAssertTrue(CargoListPageText.isInternalElement(#" id="cookie-banner""#))
        XCTAssertTrue(CargoListPageText.isInternalElement(#" aria-hidden="true""#))
        XCTAssertTrue(CargoListPageText.isInternalElement(#" role="dialog""#))
        XCTAssertTrue(CargoListPageText.isInternalElement(" hidden"))
        XCTAssertTrue(CargoListPageText.isInternalElement(#" style="visibility : hidden""#.replacingOccurrences(of: " : ", with: ":")))
        XCTAssertFalse(CargoListPageText.isInternalElement(#" class="add-to-list headline""#))
        XCTAssertFalse(CargoListPageText.isInternalElement(#" class="shadow loaded""#))
        XCTAssertFalse(CargoListPageText.isInternalElement(""))
    }

    func testSignInPageIsRecognized() {
        let wall = "<main><h1>Log in to continue</h1><p>Create a free account or subscribe to read your list.</p></main>"
        XCTAssertTrue(CargoListPageText.asksToSignIn(CargoListPageText.lines(wall, keepInternal: true)))
        XCTAssertFalse(CargoListPageText.asksToSignIn(CargoListPageText.lines(jsonLD, keepInternal: true)))
    }

    private struct JunkExtractor: CargoListTitleExtracting {
        func titles(in chunk: String, pageTitle: String?) async throws -> [CargoExtractedTitle] {
            [
                CargoExtractedTitle(title: "Perfect Days", year: 2023, kind: .movie, blurb: "TypeError: e is undefined"),
                CargoExtractedTitle(title: "div-gpt-ad-1234-0", year: nil, kind: nil, blurb: nil),
                CargoExtractedTitle(title: "Advertisement", year: nil, kind: nil, blurb: nil),
                CargoExtractedTitle(title: "Anora", year: 2024, kind: .movie, blurb: "A dancer marries.")
            ]
        }
    }

    func testModelTitlesThatArePageInternalsAreDropped() async throws {
        let output = try await CargoListExtraction.run(html: "<main><p>Perfect Days</p><p>Anora</p><p>Sing Sing</p></main>", pageTitle: nil) {
            JunkExtractor()
        }
        XCTAssertEqual(output.titles.map(\.title), ["Perfect Days", "Anora"])
        XCTAssertNil(output.titles[0].blurb)
        XCTAssertEqual(output.titles[1].blurb, "A dancer marries.")
        XCTAssertFalse(output.incomplete)
    }

    private struct FlakyExtractor: CargoListTitleExtracting {
        func titles(in chunk: String, pageTitle: String?) async throws -> [CargoExtractedTitle] {
            if chunk.contains("Fail") { throw CargoListImportError.modelFailed("Busy.") }
            return chunk.split(separator: "\n").map { CargoExtractedTitle(title: String($0), year: nil, kind: nil, blurb: nil) }
        }
    }

    func testAPartTheModelCannotReadGivesAnIncompleteList() async throws {
        let lines = (1...200).map { $0 == 190 ? "<p>Fail here</p>" : "<p>Film number \($0)</p>" }.joined()
        let output = try await CargoListExtraction.run(html: "<body>\(lines)</body>", pageTitle: nil) { FlakyExtractor() }
        XCTAssertTrue(output.incomplete)
        XCTAssertTrue(output.titles.contains { $0.title == "Film number 1" })
        do {
            _ = try await CargoListExtraction.run(html: "<p>Fail</p>", pageTitle: nil) { FlakyExtractor() }
            XCTFail("Expected an error when no part could be read.")
        } catch {
            XCTAssertEqual(error as? CargoListImportError, .modelFailed("Busy."))
        }
    }

    private final class Milestones: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [CargoListImportProgress] = []
        func add(_ value: CargoListImportProgress) { lock.lock(); values.append(value); lock.unlock() }
        var all: [CargoListImportProgress] { lock.lock(); defer { lock.unlock() }; return values }
    }

    func testReadingReportsEachPartAndStopsWhenAsked() async throws {
        let lines = (1...400).map { "<li>* Title \($0)</li>" }.joined()
        let html = "<html><body><ul>\(lines)</ul></body></html>"
        let milestones = Milestones()
        _ = try await CargoListExtraction.run(html: html, pageTitle: nil, makeExtractor: { StubExtractor() }) { progress in
            milestones.add(progress)
        }
        let reported = milestones.all
        XCTAssertGreaterThan(reported.count, 1)
        XCTAssertTrue(reported.allSatisfy { $0.stage == .reading && $0.total == reported.count })
        XCTAssertEqual(reported.map(\.completed), Array(0..<reported.count))

        do {
            _ = try await CargoListExtraction.run(html: html, pageTitle: nil, makeExtractor: { StubExtractor() }) { _ in
                throw CancellationError()
            }
            XCTFail("Expected the read to stop.")
        } catch is CancellationError {}
    }

    @MainActor
    func testProgressStoreScopesByClientAndCancels() {
        let store = CargoListImportProgressStore()
        let mine = CargoListImportProgressStore.key(id: "read-1", clientID: UUID())
        let other = CargoListImportProgressStore.key(id: "read-1", clientID: UUID())
        store.begin(mine)
        XCTAssertEqual(store.progress(mine)?.stage, .loading)
        XCTAssertNil(store.progress(other))
        XCTAssertNoThrow(try store.update(mine, CargoListImportProgress(stage: .matching, completed: 3, total: 9)))
        XCTAssertEqual(store.progress(mine)?.completed, 3)
        store.cancel(mine)
        XCTAssertNil(store.progress(mine))
        XCTAssertThrowsError(try store.update(mine, CargoListImportProgress(stage: .matching, completed: 4, total: 9)))
        store.end(mine)
        XCTAssertNil(store.progress(mine))
        // A cancel that arrives first stops the read at its first milestone.
        store.cancel(other)
        store.begin(other)
        XCTAssertThrowsError(try store.update(other, CargoListImportProgress(stage: .reading, completed: 0, total: 2)))
    }

    func testCaptureNoticeExplainsAnUnusableCapture() {
        let signIn = CargoListPage.captureNotice(fromDevice: false, asksToSignIn: true, titleCount: 1, matchCount: 1, unmatchedCount: 0)
        XCTAssertEqual(signIn?.contains("sign-in"), true)
        XCTAssertEqual(signIn?.contains("Safari"), true)
        let deviceSignIn = CargoListPage.captureNotice(fromDevice: true, asksToSignIn: true, titleCount: 0, matchCount: 0, unmatchedCount: 0)
        XCTAssertEqual(deviceSignIn?.contains("Sign in to the site in Safari"), true)
        XCTAssertNotNil(CargoListPage.captureNotice(fromDevice: false, asksToSignIn: false, titleCount: 0, matchCount: 0, unmatchedCount: 0))
        XCTAssertNotNil(CargoListPage.captureNotice(fromDevice: true, asksToSignIn: false, titleCount: 4, matchCount: 0, unmatchedCount: 4))
        // The NYT case of #203: five matches and 42 lines that match nothing.
        XCTAssertNotNil(CargoListPage.captureNotice(fromDevice: false, asksToSignIn: false, titleCount: 47, matchCount: 5, unmatchedCount: 42))
        XCTAssertNil(CargoListPage.captureNotice(fromDevice: true, asksToSignIn: true, titleCount: 12, matchCount: 10, unmatchedCount: 2))
        XCTAssertNil(CargoListPage.captureNotice(fromDevice: false, asksToSignIn: false, titleCount: 3, matchCount: 3, unmatchedCount: 0))
    }

    func testChunksKeepLinesWhole() {
        let text = (1...10).map { "Line number \($0)" }.joined(separator: "\n")
        let chunks = CargoListPage.chunks(of: text, limit: 40)
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertTrue(chunks.allSatisfy { $0.count <= 40 })
        XCTAssertEqual(chunks.joined(separator: "\n"), text)
        let long = String(repeating: "x", count: 95)
        XCTAssertEqual(CargoListPage.chunks(of: long, limit: 40).map(\.count), [40, 40, 15])
    }

    func testMergeDeduplicatesAndEnrichesInPageOrder() {
        let merged = CargoListPage.merge([
            [CargoExtractedTitle(title: "Anora", year: nil, kind: nil, blurb: nil),
             CargoExtractedTitle(title: "Sing Sing", year: 2024, kind: .movie, blurb: "Short.")],
            [CargoExtractedTitle(title: "ANORA", year: 2024, kind: .movie, blurb: "A dancer marries a Russian oligarch's son."),
             CargoExtractedTitle(title: "  ", year: nil, kind: nil, blurb: nil)]
        ])
        XCTAssertEqual(merged.titles.map(\.title), ["Anora", "Sing Sing"])
        XCTAssertEqual(merged.titles[0].year, 2024)
        XCTAssertEqual(merged.titles[0].kind, .movie)
        XCTAssertEqual(merged.titles[0].blurb, "A dancer marries a Russian oligarch's son.")
        XCTAssertFalse(merged.truncated)
        let capped = CargoListPage.merge([(0..<5).map { CargoExtractedTitle(title: "T\($0)", year: nil, kind: nil, blurb: nil) }], limit: 3)
        XCTAssertEqual(capped.titles.count, 3)
        XCTAssertTrue(capped.truncated)
    }

    func testFetcherAcceptsOnlyPublicHttpURLs() {
        XCTAssertNoThrow(try CargoListFetcher.validated("https://www.nytimes.com/list"))
        for bad in ["ftp://example.com", "file:///etc/passwd", "http://localhost/x", "http://127.0.0.1/",
                    "http://192.168.1.5/", "http://10.0.0.1/", "http://169.254.169.254/", "http://[::1]/",
                    "http://mz-mini.local/", "http://box.tailb7e9cf.ts.net/", "http://user:pw@example.com/",
                    "http://2130706433/", "notaurl", "http://intranet/"] {
            XCTAssertThrowsError(try CargoListFetcher.validated(bad), bad)
        }
        XCTAssertTrue(CargoListFetcher.isPublic(remoteAddress: "8.8.8.8"))
        XCTAssertTrue(CargoListFetcher.isPublic(remoteAddress: "2606:4700:4700::1111"))
        for bad in ["127.0.0.1", "10.0.0.5", "192.168.1.9", "169.254.1.1", "::1", "::", "fe80::1%en0",
                    "fd00::1", "::ffff:127.0.0.1", "::ffff:192.168.0.1", "ff02::1", "not an address", ""] {
            XCTAssertFalse(CargoListFetcher.isPublic(remoteAddress: bad), bad)
        }
        XCTAssertTrue(CargoListFetcher.isAllowedHost("8.8.8.8"))
        XCTAssertFalse(CargoListFetcher.isAllowedHost("172.20.0.1"))
    }

    func testStructuredPageSkipsTheModel() async throws {
        let output = try await CargoListExtraction.run(html: jsonLD, pageTitle: nil) {
            XCTFail("The model must not run for a structured page.")
            throw CargoListImportError.modelUnavailable("unused")
        }
        XCTAssertEqual(output.method, .structured)
        XCTAssertEqual(output.titles.count, 3)
    }

    private struct StubExtractor: CargoListTitleExtracting {
        func titles(in chunk: String, pageTitle: String?) async throws -> [CargoExtractedTitle] {
            chunk.split(separator: "\n").compactMap { line in
                line.hasPrefix("* ") ? CargoExtractedTitle(title: String(line.dropFirst(2)), year: nil, kind: nil, blurb: nil) : nil
            }
        }
    }

    func testPlainPageGoesThroughTheModelInChunksAndMerges() async throws {
        let lines = (1...400).map { "<li>* Title \($0 % 250)</li>" }.joined()
        let output = try await CargoListExtraction.run(html: "<html><body><ul>\(lines)</ul></body></html>", pageTitle: nil) { StubExtractor() }
        XCTAssertEqual(output.method, .model)
        XCTAssertEqual(output.titles.count, 250)
        XCTAssertEqual(output.titles.first?.title, "Title 1")
    }

    func testUnavailableModelGivesAClearError() async {
        do {
            _ = try await CargoListExtraction.run(html: "<p>* Anora</p>", pageTitle: nil) {
                throw CargoListImportError.modelUnavailable("Turn on Apple Intelligence.")
            }
            XCTFail("Expected an error.")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Turn on Apple Intelligence.")
        }
    }

    func testMatchConfidenceUsesTitleAndYear() throws {
        func result(_ title: String, _ date: String?) throws -> TMDBClient.Result {
            var object: [String: Any] = ["id": 1, "title": title]
            if let date { object["release_date"] = date }
            return try JSONDecoder().decode(TMDBClient.Result.self, from: JSONSerialization.data(withJSONObject: object))
        }
        XCTAssertEqual(TMDBClient.listMatchConfidence(for: try result("Mad Max: Fury Road", "2015-05-13"), title: "Mad Max Fury Road", year: 2015), 1, accuracy: 0.001)
        XCTAssertEqual(TMDBClient.listMatchConfidence(for: try result("Anora", "2024-10-18"), title: "Anora", year: nil), 0.85, accuracy: 0.001)
        XCTAssertEqual(TMDBClient.listMatchConfidence(for: try result("Anora", "2024-10-18"), title: "Anora", year: 1999), 0.5, accuracy: 0.001)
        XCTAssertEqual(TMDBClient.listMatchConfidence(for: try result("Anora", "2024-10-18"), title: "Anora", year: 2023), 0.9, accuracy: 0.001)
        XCTAssertEqual(TMDBClient.listMatchConfidence(for: try result("Something Else", "2024-10-18"), title: "Anora", year: 2024), 0)
    }

    func testProvenanceLineAndStableID() throws {
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-03T12:00:00Z"))
        let provenance = CargoListProvenance(
            id: CargoListProvenance.stableID(sourceURL: "https://nyt.example/list", titleKey: "tmdb:movie:1"),
            sourceURL: "https://nyt.example/list", sourceName: "The New York Times", importedAt: date, blurb: nil
        )
        XCTAssertEqual(provenance.line, "From The New York Times, 3 Dec 2026")
        XCTAssertEqual(provenance.id, "list:https://nyt.example/list#tmdb:movie:1")
        XCTAssertNotNil(provenance.url)
    }

    func testBookmarkProvenanceRoundTripsAndOldJSONDecodes() throws {
        let hit = CargoIMDbLiteSearchHit(
            tmdbID: 1, imdbID: nil, mediaType: .movie, title: "Anora", year: 2024, overview: nil, posterURL: nil,
            tmdbRating: nil, libraryItemID: nil, isWatchlisted: false
        )
        let provenance = CargoListProvenance(id: "a", sourceURL: "https://x.example/", sourceName: "X", importedAt: Date(timeIntervalSince1970: 0), blurb: "Good.")
        let encoder = JSONEncoder()
        let bookmark = CargoIMDbLiteBookmark(title: hit, savedAt: Date(timeIntervalSince1970: 5), provenance: provenance)
        let data = try encoder.encode(bookmark)
        XCTAssertEqual(try JSONDecoder().decode(CargoIMDbLiteBookmark.self, from: data), bookmark)
        let old = try encoder.encode(CargoIMDbLiteBookmark(title: hit, savedAt: Date(timeIntervalSince1970: 5)))
        XCTAssertNil(try JSONDecoder().decode(CargoIMDbLiteBookmark.self, from: old).provenance)
        XCTAssertEqual([bookmark].provenance(forKey: "tmdb:movie:1"), provenance)
    }

    @MainActor
    func testReviewCacheFindsByEitherAddressAndExpires() {
        let cache = CargoListImportReviewCache(lifetime: 60)
        let review = CargoListImportReview(
            sourceURL: "https://a.example/final", sourceName: "A", pageTitle: nil, method: .structured,
            matches: [], unmatched: [], truncated: false
        )
        let start = Date()
        cache.store(review, requestedURL: "https://a.example/typed", now: start)
        XCTAssertNotNil(cache.review(for: "https://a.example/final", now: start))
        XCTAssertNotNil(cache.review(for: "https://a.example/typed", now: start))
        XCTAssertNil(cache.review(for: "https://a.example/typed", now: start.addingTimeInterval(61)))
    }
}
