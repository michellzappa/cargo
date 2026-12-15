import CargoRemoteKit
import Darwin
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// One title a page names, before it is matched to TMDB.
struct CargoExtractedTitle: Equatable, Sendable {
    var title: String
    var year: Int?
    var kind: CargoIMDbLiteMediaType?
    var blurb: String?
}

enum CargoListImportError: LocalizedError, Equatable {
    case invalidURL
    case blockedHost
    case notAPage(String)
    case tooLarge
    case httpStatus(Int)
    case fetchFailed(String)
    case modelUnavailable(String)
    case modelFailed(String)
    case noText

    var errorDescription: String? {
        switch self {
        case .invalidURL: "Enter a web address that starts with http or https."
        case .blockedHost: "Cargo only opens public web pages."
        case .notAPage(let type): "That link is not a web page (\(type))."
        case .tooLarge: "That page is too large to read."
        case .httpStatus(let code): "The site answered with HTTP \(code)."
        case .fetchFailed(let message): "Cargo could not load the page. \(message)"
        case .modelUnavailable(let reason): reason
        case .modelFailed(let message): "The on-device model could not read the page. \(message)"
        case .noText: "The page has no readable text."
        }
    }
}

// MARK: - Fetch

/// Loads an untrusted page: http(s) only, public hosts only, size and time caps,
/// every redirect checked.
enum CargoListFetcher {
    static let maxBytes = 2_000_000
    static let timeout: TimeInterval = 20

    static func validated(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 2048, let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else {
            throw CargoListImportError.invalidURL
        }
        guard isAllowedHost(host) else { throw CargoListImportError.blockedHost }
        return url
    }

    /// Rejects names and address literals that point inside a private network.
    static func isAllowedHost(_ rawHost: String) -> Bool {
        let host = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !host.isEmpty, !host.contains(":"), !host.contains("%") else { return false }
        let blockedSuffixes = [".local", ".localdomain", ".internal", ".lan", ".home.arpa", ".ts.net", ".localhost"]
        if host == "localhost" || blockedSuffixes.contains(where: host.hasSuffix) { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        if let last = labels.last, last.allSatisfy(\.isNumber) || last.hasPrefix("0x") {
            // An address literal. Accept only a plain dotted quad that is public.
            guard labels.count == 4, let octets = parseOctets(labels) else { return false }
            return !isPrivate(octets: octets)
        }
        return true
    }

    private static func parseOctets(_ labels: [Substring]) -> [UInt8]? {
        let values = labels.compactMap { UInt8($0) }
        return values.count == 4 ? values : nil
    }

    static func isPrivate(octets o: [UInt8]) -> Bool {
        switch (o[0], o[1]) {
        case (0, _), (10, _), (127, _), (169, 254), (192, 168): true
        case (172, 16...31), (100, 64...127), (192, 0), (198, 18...19): true
        case (224...255, _): true
        default: false
        }
    }

    /// True when every address the name resolves to is public.
    static func resolvesToPublicAddresses(_ host: String) -> Bool {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else { return false }
        defer { freeaddrinfo(list) }
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let entry = cursor {
            if let address = entry.pointee.ai_addr {
                if entry.pointee.ai_family == AF_INET {
                    let value = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
                    if !isPublic(addressBytes: withUnsafeBytes(of: value) { Array($0) }) { return false }
                } else if entry.pointee.ai_family == AF_INET6 {
                    let bytes = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                        withUnsafeBytes(of: $0.pointee.sin6_addr) { Array($0) }
                    }
                    if !isPublic(addressBytes: bytes) { return false }
                }
            }
            cursor = entry.pointee.ai_next
        }
        return true
    }

    /// True when raw address bytes (4 for IPv4, 16 for IPv6) are a public address.
    static func isPublic(addressBytes bytes: [UInt8]) -> Bool {
        if bytes.count == 4 { return !isPrivate(octets: bytes) }
        guard bytes.count == 16 else { return false }
        let isLoopbackOrUnspecified = bytes.dropLast().allSatisfy { $0 == 0 } && (bytes.last == 0 || bytes.last == 1)
        let isUniqueLocal = (bytes[0] & 0xfe) == 0xfc
        let isLinkLocal = bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80
        let mapped = bytes[0..<10].allSatisfy { $0 == 0 } && bytes[10] == 0xff && bytes[11] == 0xff
        if isLoopbackOrUnspecified || isUniqueLocal || isLinkLocal || bytes[0] == 0xff { return false }
        if mapped, isPrivate(octets: Array(bytes[12..<16])) { return false }
        return true
    }

    /// True when a connection's remote address text (as URLSessionTaskTransactionMetrics reports it)
    /// is a public address. Anything that does not parse counts as not public.
    static func isPublic(remoteAddress text: String) -> Bool {
        let literal = text.split(separator: "%", maxSplits: 1).first.map(String.init) ?? text
        var v4 = in_addr()
        if inet_pton(AF_INET, literal, &v4) == 1 {
            return isPublic(addressBytes: withUnsafeBytes(of: v4) { Array($0) })
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, literal, &v6) == 1 {
            return isPublic(addressBytes: withUnsafeBytes(of: v6) { Array($0) })
        }
        return false
    }

    /// DNS rebinding guard: the name is resolved once for the check and again to connect, so
    /// check the address each hop really connected to. A hop with no address (cache, proxy) fails closed.
    static func connectedOnlyToPublicAddresses(_ metrics: URLSessionTaskMetrics) -> Bool {
        let hops = metrics.transactionMetrics.filter { $0.resourceFetchType == .networkLoad }
        guard !hops.isEmpty else { return false }
        return hops.allSatisfy { $0.remoteAddress.map(isPublic(remoteAddress:)) ?? false }
    }

    private final class MetricsCollector: RedirectGuard, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: URLSessionTaskMetrics?
        var metrics: URLSessionTaskMetrics? { lock.withLock { stored } }
        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            lock.withLock { stored = metrics }
        }
    }

    private class RedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            guard let url = request.url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  let host = url.host, CargoListFetcher.isAllowedHost(host),
                  CargoListFetcher.resolvesToPublicAddresses(host) else {
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }
    }

    static func fetch(_ url: URL) async throws -> (url: URL, html: String) {
        guard let host = url.host, resolvesToPublicAddresses(host) else { throw CargoListImportError.blockedHost }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout * 2
        configuration.httpCookieStorage = nil
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.setValue("text/html,application/xhtml+xml,text/plain;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        do {
            let collector = MetricsCollector()
            let (bytes, response) = try await session.bytes(for: request, delegate: collector)
            guard let http = response as? HTTPURLResponse else { throw CargoListImportError.fetchFailed("") }
            if (300..<400).contains(http.statusCode) { throw CargoListImportError.blockedHost }
            guard (200..<300).contains(http.statusCode) else { throw CargoListImportError.httpStatus(http.statusCode) }
            let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            let textual = type.isEmpty || type.hasPrefix("text/") || type.contains("html") || type.contains("xml")
            guard textual else { throw CargoListImportError.notAPage(type.split(separator: ";").first.map(String.init) ?? type) }
            if http.expectedContentLength > Int64(maxBytes) { throw CargoListImportError.tooLarge }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxBytes { throw CargoListImportError.tooLarge }
            }
            // Metrics arrive when the task completes. Drop the body if any hop connected to a private address.
            for _ in 0..<20 where collector.metrics == nil { try await Task.sleep(nanoseconds: 50_000_000) }
            guard let metrics = collector.metrics, connectedOnlyToPublicAddresses(metrics) else { throw CargoListImportError.blockedHost }
            return (http.url ?? url, decode(data, charset: http.textEncodingName))
        } catch let error as CargoListImportError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw CargoListImportError.fetchFailed(error.localizedDescription)
        }
    }

    private static func decode(_ data: Data, charset: String?) -> String {
        if let charset {
            let encoding = CFStringConvertEncodingToNSStringEncoding(CFStringConvertIANACharSetNameToEncoding(charset as CFString))
            if encoding != UInt(kCFStringEncodingInvalidId), let text = String(data: data, encoding: String.Encoding(rawValue: encoding)) {
                return text
            }
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
    }
}

// MARK: - Parse

/// Pure helpers: page text, site name, JSON-LD, chunks, merging.
enum CargoListPage {
    static let maxTitles = 300
    static let maxTextCharacters = 60_000

    static func metaContent(_ html: String, keys: [String]) -> String? {
        for tag in matches(#"<meta\b[^>]*>"#, in: html) {
            let attributes = attributes(of: tag)
            let name = (attributes["property"] ?? attributes["name"] ?? attributes["itemprop"] ?? "").lowercased()
            if keys.contains(name), let content = attributes["content"].map(cleaned), !content.isEmpty { return content }
        }
        return nil
    }

    static func pageTitle(_ html: String) -> String? {
        if let title = metaContent(html, keys: ["og:title", "twitter:title"]) { return title }
        guard let tag = matches(#"<title\b[^>]*>.*?</title>"#, in: html).first else { return nil }
        let text = cleaned(stripTags(tag))
        return text.isEmpty ? nil : text
    }

    /// The site name the page gives, else the host without "www.".
    static func siteName(_ html: String, url: URL) -> String {
        if let name = metaContent(html, keys: ["og:site_name", "application-name"]) { return String(name.prefix(80)) }
        let host = (url.host ?? "").lowercased()
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    // JSON-LD

    static func jsonLDTitles(_ html: String) -> [CargoExtractedTitle] {
        var found: [CargoExtractedTitle] = []
        for tag in matches(#"<script\b[^>]*application/ld\+json[^>]*>.*?</script>"#, in: html) {
            guard let open = tag.firstIndex(of: ">"), let close = tag.range(of: "</script>", options: .backwards) else { continue }
            let body = tag[tag.index(after: open)..<close.lowerBound]
            guard let data = body.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) else { continue }
            collect(json, into: &found)
        }
        return found
    }

    private static func collect(_ node: Any, into found: inout [CargoExtractedTitle]) {
        if let array = node as? [Any] {
            for item in array { collect(item, into: &found) }
            return
        }
        guard let object = node as? [String: Any] else { return }
        let types: [String]
        if let one = object["@type"] as? String { types = [one] } else { types = (object["@type"] as? [String]) ?? [] }
        let kind: CargoIMDbLiteMediaType? = types.contains("Movie") ? .movie : types.contains("TVSeries") ? .tv : nil
        if let kind, let name = (object["name"] as? String).map(cleaned), !name.isEmpty {
            let date = (object["datePublished"] ?? object["dateCreated"]) as? String ?? (object["copyrightYear"] as? String)
            let year = date.flatMap { Int($0.prefix(4)) }.flatMap { (1880...2100).contains($0) ? $0 : nil }
            let blurb = (object["description"] as? String).map(cleaned).flatMap { $0.isEmpty ? nil : String($0.prefix(600)) }
            found.append(CargoExtractedTitle(title: name, year: year, kind: kind, blurb: blurb))
            return
        }
        for (key, value) in object where !key.hasPrefix("@") || key == "@graph" { collect(value, into: &found) }
    }

    // Text

    /// The lines a reader sees, without scripts, ads, overlays and page errors.
    /// See `CargoListPageText`.
    static func readableText(_ html: String) -> String {
        CargoListPageText.lines(html).joined(separator: "\n")
    }

    /// Drops extracted titles that are page internals, and blurbs that are.
    static func pageContentOnly(_ titles: [CargoExtractedTitle]) -> [CargoExtractedTitle] {
        titles.compactMap { item in
            let name = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !CargoListPageText.isPageInternal(name), name.count <= 150,
                  name.split(whereSeparator: { $0.isWhitespace }).count <= 15 else { return nil }
            var item = item
            item.title = name
            if let blurb = item.blurb, CargoListPageText.isPageInternal(blurb) { item.blurb = nil }
            return item
        }
    }

    /// Why a review may not show the list, or nil when the capture looks usable.
    /// A notice turns off the default selection in the review.
    static func captureNotice(
        fromDevice: Bool, asksToSignIn: Bool, titleCount: Int, matchCount: Int, unmatchedCount: Int
    ) -> String? {
        if titleCount < 3, asksToSignIn {
            return fromDevice
                // Describes the paywall of the site, which uses the word subscribe.
                ? "The page asks you to sign in or subscribe. Sign in to the site in Safari, open the list, and share it again." // cargo-lint:allow retired-term
                // Describes the paywall of the site, which uses the word subscription.
                : "The site showed Cargo a sign-in or subscription page, not the list. Open the list in Safari while you are signed in and share it to Cargo." // cargo-lint:allow retired-term
        }
        if titleCount == 0 {
            return fromDevice
                ? "Cargo found no movies or TV shows on this page."
                : "Cargo found no list on this page. The site may need you to sign in, or it builds the list in the browser. Open the list in Safari and share it to Cargo."
        }
        if matchCount == 0 {
            return "Cargo found no title on this page that matches a movie or TV show."
        }
        if unmatchedCount > 2 * matchCount, unmatchedCount >= 5 {
            return "Most lines on this page do not match a title, so Cargo ticked nothing. Check each match before you add it."
        }
        return nil
    }

    /// Splits at line breaks so each piece stays under `limit` characters.
    static func chunks(of text: String, limit: Int) -> [String] {
        var result: [String] = []
        var current = ""
        func flush() {
            if !current.isEmpty { result.append(current) }
            current = ""
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            var line = Substring(line)
            while line.count > limit {
                flush()
                result.append(String(line.prefix(limit)))
                line = line.dropFirst(limit)
            }
            if current.count + line.count + 1 > limit { flush() }
            current += current.isEmpty ? String(line) : "\n" + line
        }
        flush()
        return result
    }

    /// Joins chunk results in page order. A title seen twice keeps its first
    /// place and gains the year, kind and blurb that the other copy had.
    static func merge(_ lists: [[CargoExtractedTitle]], limit: Int = maxTitles) -> (titles: [CargoExtractedTitle], truncated: Bool) {
        var order: [String] = []
        var byKey: [String: CargoExtractedTitle] = [:]
        for item in lists.joined() {
            let name = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 300 else { continue }
            var item = item
            item.title = name
            item.blurb = item.blurb?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            let key = TMDBClient.normalize(name)
            guard !key.isEmpty else { continue }
            if var existing = byKey[key] {
                if let year = item.year, existing.year == nil || existing.year == year { existing.year = year }
                existing.kind = existing.kind ?? item.kind
                if (item.blurb?.count ?? 0) > (existing.blurb?.count ?? 0) { existing.blurb = item.blurb }
                byKey[key] = existing
            } else {
                order.append(key)
                byKey[key] = item
            }
        }
        let titles = order.compactMap { byKey[$0] }
        return (Array(titles.prefix(limit)), titles.count > limit)
    }

    // Small helpers

    private static func matches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
    }

    private static func attributes(of tag: String) -> [String: String] {
        guard let regex = try? NSRegularExpression(pattern: #"([a-zA-Z:_-]+)\s*=\s*(?:"([^"]*)"|'([^']*)')"#) else { return [:] }
        var result: [String: String] = [:]
        for match in regex.matches(in: tag, range: NSRange(tag.startIndex..., in: tag)) {
            guard let nameRange = Range(match.range(at: 1), in: tag) else { continue }
            let valueRange = Range(match.range(at: 2), in: tag) ?? Range(match.range(at: 3), in: tag)
            if let valueRange { result[tag[nameRange].lowercased()] = String(tag[valueRange]) }
        }
        return result
    }

    private static func stripTags(_ text: String) -> String {
        text.replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression)
    }

    private static func cleaned(_ text: String) -> String {
        decodeEntities(text).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let named = ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&apos;": "'", "&#39;": "'", "&nbsp;": " ",
                     "&ndash;": "-", "&mdash;": "-", "&rsquo;": "'", "&lsquo;": "'", "&ldquo;": "\"", "&rdquo;": "\"", "&hellip;": "..."]
        var result = text
        for (entity, value) in named { result = result.replacingOccurrences(of: entity, with: value) }
        guard let regex = try? NSRegularExpression(pattern: "&#(x[0-9a-fA-F]+|[0-9]+);") else { return result }
        let source = result
        var output = ""
        var last = source.startIndex
        for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
            guard let whole = Range(match.range, in: source), let body = Range(match.range(at: 1), in: source) else { continue }
            output += source[last..<whole.lowerBound]
            let digits = source[body]
            let code = digits.hasPrefix("x") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
            output += code.flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? ""
            last = whole.upperBound
        }
        output += source[last...]
        return output
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

// MARK: - Extraction

protocol CargoListTitleExtracting: Sendable {
    func titles(in chunk: String, pageTitle: String?) async throws -> [CargoExtractedTitle]
}

enum CargoListExtraction {
    struct Output: Equatable {
        let titles: [CargoExtractedTitle]
        let method: CargoListImportReview.Method
        let truncated: Bool
        /// True when the model failed on some parts of the page and read the rest.
        var incomplete = false
        /// True when the page text asks the reader to sign in or subscribe.
        var asksToSignIn = false
    }

    /// JSON-LD first. The model reads the page text only when the page has too little structure.
    /// `progress` gets each milestone. It throws to stop the read.
    static func run(
        html: String, pageTitle: String?,
        makeExtractor: () throws -> any CargoListTitleExtracting = CargoListModel.makeExtractor,
        progress: @Sendable (CargoListImportProgress) async throws -> Void = { _ in }
    ) async throws -> Output {
        let lines = CargoListPageText.lines(html)
        let asksToSignIn = CargoListPageText.asksToSignIn(CargoListPageText.lines(html, keepInternal: true))
        let structured = CargoListPage.pageContentOnly(CargoListPage.jsonLDTitles(html))
        let merged = CargoListPage.merge([structured])
        if merged.titles.count >= 3 {
            return Output(titles: merged.titles, method: .structured, truncated: merged.truncated, asksToSignIn: asksToSignIn)
        }

        let extractor: any CargoListTitleExtracting
        do { extractor = try makeExtractor() } catch {
            if !merged.titles.isEmpty {
                return Output(titles: merged.titles, method: .structured, truncated: false, asksToSignIn: asksToSignIn)
            }
            throw error
        }
        var text = lines.joined(separator: "\n")
        guard !text.isEmpty else {
            // No readable text: the review explains it with a notice.
            let method: CargoListImportReview.Method = merged.titles.isEmpty ? .model : .structured
            return Output(titles: merged.titles, method: method, truncated: false, asksToSignIn: asksToSignIn)
        }
        var truncated = false
        if text.count > CargoListPage.maxTextCharacters {
            text = String(text.prefix(CargoListPage.maxTextCharacters))
            truncated = true
        }
        var lists: [[CargoExtractedTitle]] = [merged.titles]
        let chunks = CargoListPage.chunks(of: text, limit: CargoListModel.chunkCharacters)
        var failures = 0
        var firstFailure: Error?
        for (index, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            try await progress(CargoListImportProgress(stage: .reading, completed: index, total: chunks.count))
            do {
                lists.append(CargoListPage.pageContentOnly(try await extractor.titles(in: chunk, pageTitle: pageTitle)))
            } catch let error as CargoListImportError {
                // One part the model cannot read does not lose the rest of the page.
                failures += 1
                firstFailure = firstFailure ?? error
            }
        }
        if failures == chunks.count, let firstFailure { throw firstFailure }
        let result = CargoListPage.merge(lists)
        return Output(
            titles: result.titles, method: .model, truncated: truncated || result.truncated,
            incomplete: failures > 0, asksToSignIn: asksToSignIn
        )
    }
}

enum CargoListModel {
    /// Apple's on-device model has a small context window. Keep each chunk well inside it.
    static let chunkCharacters = 2500

    static func makeExtractor() throws -> any CargoListTitleExtracting {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return CargoAppleListExtractor()
            case .unavailable(let reason):
                switch reason {
                case .appleIntelligenceNotEnabled:
                    throw CargoListImportError.modelUnavailable("Turn on Apple Intelligence in System Settings to read a page.")
                case .deviceNotEligible:
                    throw CargoListImportError.modelUnavailable("This Mac cannot run Apple Intelligence, so Cargo cannot read a page.")
                case .modelNotReady:
                    throw CargoListImportError.modelUnavailable("The Apple Intelligence model is still downloading. Try again soon.")
                @unknown default:
                    throw CargoListImportError.modelUnavailable("The Apple Intelligence model is not available.")
                }
            }
        }
        #endif
        throw CargoListImportError.modelUnavailable("Reading a page needs macOS 26 or later with Apple Intelligence turned on.")
    }
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
@Generable
struct CargoListModelTitle {
    @Guide(description: "The film or TV show title only. No year, director or quote marks.")
    var title: String
    @Guide(description: "The four digit release year if the text states it. Use 0 if it does not.")
    var year: Int
    @Guide(description: "movie, tv, or unknown.", .anyOf(["movie", "tv", "unknown"]))
    var kind: String
    @Guide(description: "The short reason or description the text gives for this title. Empty if the text gives none.")
    var blurb: String
}

@available(macOS 26.0, *)
@Generable
struct CargoListModelResult {
    @Guide(description: "Every movie or TV show the text lists or recommends, in order. Never invent a title.")
    var titles: [CargoListModelTitle]
}

@available(macOS 26.0, *)
struct CargoAppleListExtractor: CargoListTitleExtracting {
    private static let instructions = """
        You read text from a web page that lists or recommends movies and TV shows. \
        Return every movie and TV show the text names as an entry of the list. \
        Use the exact title. Do not invent titles. \
        Ignore navigation, ads, comments, article headlines, people and companies.
        """

    func titles(in chunk: String, pageTitle: String?) async throws -> [CargoExtractedTitle] {
        try await titles(in: chunk, pageTitle: pageTitle, depth: 0)
    }

    private func titles(in chunk: String, pageTitle: String?, depth: Int) async throws -> [CargoExtractedTitle] {
        let session = LanguageModelSession(instructions: Self.instructions)
        let heading = pageTitle.map { "Page title: \($0)\n\n" } ?? ""
        do {
            let response = try await session.respond(
                to: "\(heading)Text:\n\(chunk)", generating: CargoListModelResult.self,
                options: GenerationOptions(samplingMode: .greedy)
            )
            return response.content.titles.map { item in
                CargoExtractedTitle(
                    title: item.title, year: (1880...2100).contains(item.year) ? item.year : nil,
                    kind: item.kind == "movie" ? .movie : item.kind == "tv" ? .tv : nil,
                    blurb: item.blurb
                )
            }
        } catch let error as LanguageModelSession.GenerationError {
            switch error {
            case .exceededContextWindowSize where depth < 3 && chunk.count > 200:
                let middle = chunk.index(chunk.startIndex, offsetBy: chunk.count / 2)
                let split = chunk[..<middle].lastIndex(of: "\n") ?? middle
                let first = try await titles(in: String(chunk[..<split]), pageTitle: pageTitle, depth: depth + 1)
                let second = try await titles(in: String(chunk[split...]), pageTitle: pageTitle, depth: depth + 1)
                return first + second
            case .guardrailViolation, .unsupportedLanguageOrLocale, .refusal:
                return []
            default:
                throw CargoListImportError.modelFailed(error.localizedDescription)
            }
        }
    }
}
#endif

// MARK: - Progress

/// The milestones of the reads in progress, so a client can show them while it
/// waits, and the cancel requests for them. A key holds the client ID, so one
/// client cannot read or stop the read of another.
@MainActor
final class CargoListImportProgressStore {
    private struct Entry {
        var progress: CargoListImportProgress
        var cancelled: Bool
        var updatedAt: Date
    }

    private var entries: [String: Entry] = [:]
    private let lifetime: TimeInterval = 15 * 60

    static func key(id: String, clientID: UUID?) -> String {
        "\(clientID?.uuidString ?? "local")|\(id)"
    }

    func begin(_ key: String, now: Date = Date()) {
        prune(now: now)
        // A cancel can arrive before the read starts. Keep it.
        let cancelled = entries[key]?.cancelled ?? false
        entries[key] = Entry(progress: CargoListImportProgress(stage: .loading), cancelled: cancelled, updatedAt: now)
    }

    /// Records a milestone. Throws `CancellationError` when the client asked to stop.
    func update(_ key: String, _ progress: CargoListImportProgress, now: Date = Date()) throws {
        guard var entry = entries[key] else { return }
        if entry.cancelled { throw CancellationError() }
        entry.progress = progress
        entry.updatedAt = now
        entries[key] = entry
    }

    func progress(_ key: String) -> CargoListImportProgress? {
        guard let entry = entries[key], !entry.cancelled else { return nil }
        return entry.progress
    }

    func cancel(_ key: String, now: Date = Date()) {
        prune(now: now)
        if entries[key] != nil {
            entries[key]?.cancelled = true
        } else if entries.count < 64 {
            entries[key] = Entry(progress: CargoListImportProgress(stage: .loading), cancelled: true, updatedAt: now)
        }
    }

    func end(_ key: String) {
        entries[key] = nil
    }

    private func prune(now: Date) {
        entries = entries.filter { now.timeIntervalSince($0.value.updatedAt) <= lifetime }
    }
}

// MARK: - Review cache

/// Keeps the last reviews so a confirm names only the keys. Reviews expire.
/// A review is found by the address the page ended at or the one the user typed.
@MainActor
final class CargoListImportReviewCache {
    private var entries: [(review: CargoListImportReview, addresses: Set<String>, storedAt: Date)] = []
    private let lifetime: TimeInterval
    private let capacity = 8

    init(lifetime: TimeInterval = 30 * 60) { self.lifetime = lifetime }

    func store(_ review: CargoListImportReview, requestedURL: String? = nil, now: Date = Date()) {
        let addresses = Set([review.sourceURL] + [requestedURL].compactMap { $0 })
        entries.removeAll { !$0.addresses.isDisjoint(with: addresses) }
        entries.append((review, addresses, now))
        if entries.count > capacity { entries.removeFirst(entries.count - capacity) }
    }

    func review(for address: String, now: Date = Date()) -> CargoListImportReview? {
        entries.removeAll { now.timeIntervalSince($0.storedAt) > lifetime }
        return entries.first { $0.addresses.contains(address) }?.review
    }
}
