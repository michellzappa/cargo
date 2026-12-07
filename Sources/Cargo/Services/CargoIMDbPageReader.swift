import CargoRemoteKit
import Foundation
import os
import WebKit

/// Reads an IMDb page in one hidden `WKWebView` with the default user agent, as Safari would.
///
/// A plain HTTP GET of an IMDb page gets a JavaScript challenge (HTTP 202, empty body). The challenge
/// page reloads itself into the real page. The reader polls until the page parses, or the time is up.
/// Trivia and connections share this one reader, so the resident loads one IMDb page at a time.
@MainActor
final class CargoIMDbPageReader {
    static let shared = CargoIMDbPageReader()

    static let timeout: TimeInterval = 25

    /// What a page script returns. A script fills the fields its parser needs.
    struct Page: Decodable {
        let ready: String
        let nextData: String?
        let text: [CargoTriviaPageText]
        let links: [CargoConnectionPageLink]

        private enum CodingKeys: String, CodingKey { case ready, nextData, text, links }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            ready = try container.decode(String.self, forKey: .ready)
            nextData = try container.decodeIfPresent(String.self, forKey: .nextData)
            text = try container.decodeIfPresent([CargoTriviaPageText].self, forKey: .text) ?? []
            links = try container.decodeIfPresent([CargoConnectionPageLink].self, forKey: .links) ?? []
        }
    }

    /// What a parser makes of a page: a value, or the reason there is none.
    struct Parsed<Value> {
        let value: Value?
        let reason: String
    }

    enum Outcome<Value> {
        case value(Value)
        case failed(String)
    }

    private var webView: WKWebView?
    private let navigation = NavigationWatcher()
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private init() {}

    /// Loads `url` and reads it with `script` until `parse` gives a value. Requests wait in order.
    /// `category` names the log category.
    func read<Value>(
        url source: String, imdbID: String, category: String, script: String,
        parse: (Page) -> Parsed<Value>
    ) async -> Outcome<Value> {
        let logger = Logger(subsystem: "app.cargo.Cargo", category: category)
        await acquire()
        defer { release() }
        guard let url = URL(string: source) else { return .failed("The IMDb link is not valid.") }
        let webView = webView ?? makeWebView()
        navigation.reset()
        webView.load(URLRequest(url: url, timeoutInterval: Self.timeout))
        let started = Date()
        var lastReason: String?
        // The challenge page reloads itself into the real page, so read until the page holds
        // the data, or the time is up.
        while Date().timeIntervalSince(started) < Self.timeout {
            try? await Task.sleep(for: .seconds(1))
            if let error = navigation.failure {
                webView.stopLoading()
                let reason = "IMDb did not load: \(error)"
                logger.error("\(imdbID, privacy: .public): \(reason, privacy: .public)")
                return .failed(reason)
            }
            guard navigation.finished, let page = await read(webView, script: script) else { continue }
            guard page.ready == "complete" else { continue }
            let parsed = parse(page)
            lastReason = parsed.reason
            if let value = parsed.value {
                logger.info("\(imdbID, privacy: .public): read")
                return .value(value)
            }
            // A page with page data and no result is a real answer. Give a challenge a few
            // more seconds to turn into the real page first.
            if page.nextData != nil, Date().timeIntervalSince(started) > 6 {
                logger.notice("\(imdbID, privacy: .public): \(parsed.reason, privacy: .public)")
                return .failed(parsed.reason)
            }
        }
        webView.stopLoading()
        let reason = lastReason ?? "IMDb did not answer in \(Int(Self.timeout)) seconds."
        let status = navigation.statusCode.map(String.init) ?? "none"
        logger.error("\(imdbID, privacy: .public): \(reason, privacy: .public) (HTTP \(status, privacy: .public))")
        return .failed(reason)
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

    // MARK: Web view

    private func read(_ webView: WKWebView, script: String) async -> Page? {
        guard let value = try? await webView.evaluateJavaScript(script),
              let json = value as? String else { return nil }
        return try? JSONDecoder().decode(Page.self, from: Data(json.utf8))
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

/// Follows the page loads of the IMDb web view. The challenge page and the real page are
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
