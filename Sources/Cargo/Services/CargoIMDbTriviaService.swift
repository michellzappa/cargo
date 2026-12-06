import CargoRemoteKit
import Foundation
import os
import WebKit

private let triviaLogger = Logger(subsystem: "app.cargo.Cargo", category: "imdb-trivia")

/// Reads the trivia of a title from its IMDb trivia page.
///
/// A plain HTTP GET of the page gets a JavaScript challenge (HTTP 202, empty body), so the resident
/// loads the page in one hidden `WKWebView` with the default user agent, as Safari would. It reads the
/// `__NEXT_DATA__` JSON (else the rendered trivia text) and gives it to `CargoIMDbTriviaParser`.
///
/// - One page load at a time. Requests wait in order.
/// - Concurrent requests for the same title share one load.
/// - The answer is cached on disk per IMDb ID: 7 days for a read with items, 1 hour for a failure.
/// - A failure never throws: the answer has no items and a reason, and the reason goes to the log.
@MainActor
final class CargoIMDbTriviaService {
    static let shared = CargoIMDbTriviaService()

    static let timeout: TimeInterval = 25
    static let hitLifetime: TimeInterval = 7 * 24 * 3600
    static let failureLifetime: TimeInterval = 3600

    private var webView: WKWebView?
    private let navigation = NavigationWatcher()
    private var inFlight: [String: Task<CargoTitleTrivia, Never>] = [:]
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private let directory: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        directory = caches.appendingPathComponent("Cargo/imdb-trivia", isDirectory: true)
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
    }

    /// The trivia of a title. `refresh` skips the cache.
    func trivia(imdbID: String, refresh: Bool = false) async -> CargoTitleTrivia {
        if !refresh, let cached = cached(imdbID: imdbID) { return cached }
        if let running = inFlight[imdbID] { return await running.value }
        let task = Task { @MainActor [weak self] () -> CargoTitleTrivia in
            guard let self else { return Self.failure(imdbID: imdbID, reason: "Cargo stopped the read.") }
            await acquire()
            defer { release() }
            let result = await load(imdbID: imdbID)
            store(result)
            inFlight[imdbID] = nil
            return result
        }
        inFlight[imdbID] = task
        return await task.value
    }

    // MARK: Cache

    private func fileURL(imdbID: String) -> URL {
        directory.appendingPathComponent("\(imdbID).json")
    }

    private func cached(imdbID: String) -> CargoTitleTrivia? {
        guard let data = try? Data(contentsOf: fileURL(imdbID: imdbID)),
              let saved = try? decoder.decode(CargoTitleTrivia.self, from: data) else { return nil }
        let lifetime = saved.reason == nil ? Self.hitLifetime : Self.failureLifetime
        return Date().timeIntervalSince(saved.fetchedAt) < lifetime ? saved : nil
    }

    private func store(_ trivia: CargoTitleTrivia) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try encoder.encode(trivia).write(to: fileURL(imdbID: trivia.imdbID), options: .atomic)
        } catch {
            triviaLogger.error("Could not cache trivia for \(trivia.imdbID, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Queue

    private func acquire() async {
        if busy {
            await withCheckedContinuation { waiters.append($0) }
        } else {
            busy = true
        }
    }

    private func release() {
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().resume()
        }
    }

    // MARK: Load

    private static func failure(imdbID: String, reason: String) -> CargoTitleTrivia {
        CargoTitleTrivia(
            imdbID: imdbID, items: [], fetchedAt: Date(), sourceURL: CargoTitleTrivia.sourceURL(imdbID: imdbID), reason: reason
        )
    }

    /// What the page script returns.
    private struct PageRead: Decodable {
        let ready: String
        let nextData: String?
        let text: [CargoTriviaPageText]
    }

    /// Reads `__NEXT_DATA__` and the rendered trivia texts with their section headings.
    private static let readScript = """
    (() => {
      const data = document.getElementById('__NEXT_DATA__');
      const text = [];
      document.querySelectorAll('.ipc-html-content-inner-div').forEach((element) => {
        const section = element.closest('section');
        const heading = section ? section.querySelector('h3, .ipc-title__text') : null;
        text.push({ text: element.innerText || '', section: heading ? (heading.innerText || '') : null });
      });
      return JSON.stringify({ ready: document.readyState, nextData: data ? data.textContent : null, text });
    })()
    """

    private func load(imdbID: String) async -> CargoTitleTrivia {
        let source = CargoTitleTrivia.sourceURL(imdbID: imdbID)
        guard let url = URL(string: source) else { return Self.failure(imdbID: imdbID, reason: "The IMDb link is not valid.") }
        let webView = webView ?? makeWebView()
        navigation.reset()
        webView.load(URLRequest(url: url, timeoutInterval: Self.timeout))
        let started = Date()
        var lastRead: PageRead?
        // The challenge page reloads itself into the real page, so read until the page holds
        // trivia or page data, or the time is up.
        while Date().timeIntervalSince(started) < Self.timeout {
            try? await Task.sleep(for: .seconds(1))
            if let error = navigation.failure {
                webView.stopLoading()
                let reason = "IMDb did not load: \(error)"
                triviaLogger.error("Trivia \(imdbID, privacy: .public): \(reason, privacy: .public)")
                return Self.failure(imdbID: imdbID, reason: reason)
            }
            guard navigation.finished, let read = await read(webView) else { continue }
            lastRead = read
            guard read.ready == "complete" else { continue }
            let result = CargoIMDbTriviaParser.parse(nextData: read.nextData, pageText: read.text)
            if !result.items.isEmpty {
                triviaLogger.info("Trivia \(imdbID, privacy: .public): \(result.items.count) items")
                return CargoTitleTrivia(imdbID: imdbID, items: result.items, fetchedAt: Date(), sourceURL: source)
            }
            // A page with page data and no items is a real answer. Give a challenge a few
            // more seconds to turn into the real page first.
            if read.nextData != nil, Date().timeIntervalSince(started) > 6 {
                let reason = result.reason ?? "IMDb lists no trivia for this title."
                triviaLogger.notice("Trivia \(imdbID, privacy: .public): \(reason, privacy: .public)")
                return Self.failure(imdbID: imdbID, reason: reason)
            }
        }
        webView.stopLoading()
        let reason: String
        if let lastRead {
            reason = CargoIMDbTriviaParser.parse(nextData: lastRead.nextData, pageText: lastRead.text).reason
                ?? "IMDb did not answer in \(Int(Self.timeout)) seconds."
        } else {
            reason = "IMDb did not answer in \(Int(Self.timeout)) seconds."
        }
        triviaLogger.error("Trivia \(imdbID, privacy: .public): \(reason, privacy: .public) (HTTP \(self.navigation.statusCode.map(String.init) ?? "none", privacy: .public))")
        return Self.failure(imdbID: imdbID, reason: reason)
    }

    private func read(_ webView: WKWebView) async -> PageRead? {
        guard let value = try? await webView.evaluateJavaScript(Self.readScript),
              let json = value as? String else { return nil }
        return try? JSONDecoder().decode(PageRead.self, from: Data(json.utf8))
    }

    private func makeWebView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        // The default store keeps the challenge cookie, so later loads pass at once.
        configuration.websiteDataStore = .default()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 900), configuration: configuration)
        view.navigationDelegate = navigation
        webView = view
        return view
    }
}

/// Follows the page loads of the trivia web view. The challenge page and the real page are
/// separate navigations, so `finished` turns true after the first and stays true.
@MainActor
private final class NavigationWatcher: NSObject, WKNavigationDelegate {
    private(set) var finished = false
    private(set) var failure: String?
    private(set) var statusCode: Int?

    func reset() {
        finished = false
        failure = nil
        statusCode = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finished = true
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        record(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        record(error)
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse
    ) async -> WKNavigationResponsePolicy {
        if navigationResponse.isForMainFrame, let http = navigationResponse.response as? HTTPURLResponse {
            statusCode = http.statusCode
        }
        return .allow
    }

    private func record(_ error: Error) {
        let nsError = error as NSError
        // A new load or a challenge reload cancels the old navigation. That is not a failure.
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return }
        if nsError.domain == "WebKitErrorDomain", nsError.code == 102 { return }
        failure = nsError.localizedDescription
    }
}
