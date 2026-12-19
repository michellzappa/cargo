import Foundation

/// Where a watchlist title came from. Stored on the bookmark as plain JSON.
public struct CargoListProvenance: Codable, Equatable, Identifiable, Sendable {
    /// Stable: the normalized source URL and the typed title key.
    public let id: String
    public let sourceURL: String
    public let sourceName: String
    public let importedAt: Date
    public let blurb: String?

    public init(id: String, sourceURL: String, sourceName: String, importedAt: Date, blurb: String?) {
        self.id = id
        self.sourceURL = sourceURL
        self.sourceName = sourceName
        self.importedAt = importedAt
        self.blurb = blurb
    }

    public var url: URL? {
        guard let url = URL(string: sourceURL), ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
        return url
    }

    /// For example "From The New York Times, 3 Dec 2026".
    public var line: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "d MMM yyyy"
        return "From \(sourceName), \(formatter.string(from: importedAt))"
    }

    public static func stableID(sourceURL: String, titleKey: String) -> String {
        "list:\(sourceURL)#\(titleKey)"
    }
}

extension CargoIMDbLiteBookmark {
    /// A copy that carries provenance.
    public func withProvenance(_ provenance: CargoListProvenance?) -> Self {
        .init(title: title, savedAt: savedAt, provenance: provenance)
    }
}

extension Sequence where Element == CargoIMDbLiteBookmark {
    /// The provenance of a saved title, found by typed TMDB key such as `tmdb:movie:603`.
    public func provenance(forKey key: String) -> CargoListProvenance? {
        first { $0.id == key }?.provenance
    }
}

extension CargoRemoteSnapshot {
    public func provenance(forKey key: String) -> CargoListProvenance? {
        imdbLiteBookmarks.provenance(forKey: key)
    }
}

public struct CargoListImportExtractRequest: Codable, Equatable, Sendable {
    /// The largest page capture a client sends, in UTF-8 bytes. The resident HTTP
    /// server takes 256 KB per request, and JSON escapes add to the size.
    public static let maxPageHTMLBytes = 150_000

    /// The capture cut to `maxPageHTMLBytes`.
    public static func trimmedPage(_ html: String) -> String {
        guard html.utf8.count > maxPageHTMLBytes else { return html }
        return String(decoding: html.utf8.prefix(maxPageHTMLBytes), as: UTF8.self)
    }

    public let url: String
    /// The page as the person saw it, captured by the iPhone Share extension in
    /// Safari. When it is present, the resident reads it and does not load the URL.
    public let pageHTML: String?
    /// A client-made ID. The client asks `/v1/list-import/progress` with it while
    /// the resident reads, and `/v1/list-import/cancel` stops the read.
    public let progressID: String?

    public init(url: String, pageHTML: String? = nil, progressID: String? = nil) {
        self.url = url
        self.pageHTML = pageHTML
        self.progressID = progressID
    }
}

/// How far the resident is with one read. The client polls it while it waits.
public struct CargoListImportProgress: Codable, Equatable, Sendable {
    public enum Stage: String, Codable, Sendable {
        /// The resident loads the page from the web.
        case loading
        /// The resident finds the titles in the page, part by part.
        case reading
        /// The resident matches the titles to TMDB.
        case matching
    }

    public let stage: Stage
    public let completed: Int
    public let total: Int

    public init(stage: Stage, completed: Int = 0, total: Int = 0) {
        self.stage = stage
        self.completed = max(0, min(completed, total))
        self.total = max(0, total)
    }

    /// 0 to 1, or nil when the stage has no count.
    public var fraction: Double? {
        total > 0 ? Double(completed) / Double(total) : nil
    }

    public var text: String {
        switch stage {
        case .loading:
            return "Loading the page."
        case .reading:
            return total > 1 ? "Finding titles: part \(min(completed + 1, total)) of \(total)." : "Finding titles."
        case .matching:
            return total > 0 ? "Matching titles: \(completed) of \(total)." : "Matching titles."
        }
    }
}

public struct CargoListImportProgressRequest: Codable, Equatable, Sendable {
    public let id: String

    public init(id: String) { self.id = id }

    /// A progress ID is short and plain, such as a UUID string.
    public var isValid: Bool {
        !id.isEmpty && id.count <= 64 && id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
    }
}

public struct CargoListImportProgressResponse: Codable, Equatable, Sendable {
    /// Nil when the resident has no read with this ID: not started yet, or ended.
    public let progress: CargoListImportProgress?

    public init(progress: CargoListImportProgress?) { self.progress = progress }
}

/// One title the page named, matched to TMDB.
public struct CargoListImportMatch: Codable, Equatable, Identifiable, Sendable {
    /// The typed TMDB key of the match, such as `tmdb:movie:603`.
    public var id: String { hit.id }
    public let extractedTitle: String
    public let extractedYear: Int?
    public let blurb: String?
    public let hit: CargoIMDbLiteSearchHit
    /// 0 to 1. How well the TMDB title and year agree with the page.
    public let confidence: Double
    public let inLibrary: Bool
    public let onWatchlist: Bool
    public let isWatched: Bool

    public init(
        extractedTitle: String, extractedYear: Int?, blurb: String?, hit: CargoIMDbLiteSearchHit,
        confidence: Double, inLibrary: Bool, onWatchlist: Bool, isWatched: Bool
    ) {
        self.extractedTitle = extractedTitle
        self.extractedYear = extractedYear
        self.blurb = blurb
        self.hit = hit
        self.confidence = confidence
        self.inLibrary = inLibrary
        self.onWatchlist = onWatchlist
        self.isWatched = isWatched
    }

    /// The lowest confidence the review ticks. A title read from structured page
    /// data counts as sure with an exact name. A title the model read from page
    /// text needs the name and the year to agree.
    public static func defaultSelectionConfidence(for method: CargoListImportReview.Method) -> Double {
        switch method {
        case .structured: 0.85
        case .model: 0.9
        }
    }

    /// The review ticks a match when it is sure and the title is new to Cargo.
    public func isSelectedByDefault(method: CargoListImportReview.Method) -> Bool {
        confidence >= Self.defaultSelectionConfidence(for: method) && !inLibrary && !onWatchlist && !isWatched
    }

    /// Titles the user cannot add: watched wins over the watchlist.
    public var canAdd: Bool { !isWatched }

    public var flagText: String? {
        if isWatched { return CargoStatusLabel.watched.text }
        if inLibrary { return CargoPipelineStep.inLibrary.label.text }
        if onWatchlist { return CargoStatusLabel.onWatchlist.text }
        return nil
    }
}

public struct CargoListImportUnmatched: Codable, Equatable, Identifiable, Sendable {
    public var id: String { [title, year.map(String.init)].compactMap { $0 }.joined(separator: " ") }
    public let title: String
    public let year: Int?
    public let blurb: String?

    public init(title: String, year: Int?, blurb: String?) {
        self.title = title
        self.year = year
        self.blurb = blurb
    }
}

public struct CargoListImportReview: Codable, Equatable, Sendable {
    public enum Method: String, Codable, Sendable { case structured, model }

    /// The page address after redirects. Send it back to confirm.
    public let sourceURL: String
    public let sourceName: String
    public let pageTitle: String?
    public let method: Method
    public let matches: [CargoListImportMatch]
    public let unmatched: [CargoListImportUnmatched]
    /// True when the page was longer than Cargo reads or listed more titles than it keeps.
    public let truncated: Bool
    /// Why the review may not show the list, such as a sign-in page or a page
    /// with no list. When it is set, the review ticks nothing.
    public let notice: String?
    /// True when part of the page could not be read. The read is complete, but the list may miss titles.
    public let incomplete: Bool?

    public init(
        sourceURL: String, sourceName: String, pageTitle: String?, method: Method,
        matches: [CargoListImportMatch], unmatched: [CargoListImportUnmatched], truncated: Bool,
        notice: String? = nil, incomplete: Bool? = nil
    ) {
        self.sourceURL = sourceURL
        self.sourceName = sourceName
        self.pageTitle = pageTitle
        self.method = method
        self.matches = matches
        self.unmatched = unmatched
        self.truncated = truncated
        self.notice = notice
        self.incomplete = incomplete
    }

    /// The keys the review ticks when it opens. Nothing when the capture has no usable list.
    public var defaultSelection: Set<String> {
        guard notice == nil else { return [] }
        return Set(matches.filter { $0.isSelectedByDefault(method: method) }.map(\.id))
    }

    /// True when the read finished but the list may miss titles.
    public var isPartial: Bool { truncated || incomplete == true }

    /// One line for a partial list, or nil when Cargo read the whole page.
    public var partialText: String? {
        if incomplete == true { return "Partial list: Cargo could not read part of the page." }
        if truncated { return "Partial list: the page is longer than Cargo reads." }
        return nil
    }
}

public struct CargoListImportConfirmRequest: Codable, Equatable, Sendable {
    public let sourceURL: String
    /// Typed TMDB keys from the review.
    public let keys: [String]

    public init(sourceURL: String, keys: [String]) {
        self.sourceURL = sourceURL
        self.keys = keys
    }
}

public struct CargoListImportResult: Codable, Equatable, Sendable {
    public let added: Int
    public let alreadySaved: Int
    public let skippedWatched: Int

    public init(added: Int, alreadySaved: Int, skippedWatched: Int) {
        self.added = added
        self.alreadySaved = alreadySaved
        self.skippedWatched = skippedWatched
    }
}

extension CargoRemoteAPIClient {
    public func listImportExtract(url: String) async throws -> CargoListImportReview {
        try await listImportExtract(CargoListImportExtractRequest(url: url))
    }

    public func listImportExtract(_ request: CargoListImportExtractRequest) async throws -> CargoListImportReview {
        let trimmed = request.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 2048, let parsed = URL(string: trimmed),
              ["http", "https"].contains(parsed.scheme?.lowercased()), parsed.host != nil else {
            throw ClientError.invalidRequest
        }
        let page = request.pageHTML.map(CargoListImportExtractRequest.trimmedPage)
        let body = CargoListImportExtractRequest(url: trimmed, pageHTML: page, progressID: request.progressID)
        return try await post("v1/list-import/extract", body: body, timeout: 300)
    }

    /// How far the resident is with a read. Nil when it has no read with this ID.
    public func listImportProgress(id: String) async throws -> CargoListImportProgress? {
        let response: CargoListImportProgressResponse = try await post(
            "v1/list-import/progress", body: CargoListImportProgressRequest(id: id), timeout: 10
        )
        return response.progress
    }

    /// Stops a read. The extract call then fails as cancelled.
    public func listImportCancel(id: String) async throws {
        let _: CargoListImportProgressResponse = try await post(
            "v1/list-import/cancel", body: CargoListImportProgressRequest(id: id), timeout: 10
        )
    }

    public func listImportConfirm(_ request: CargoListImportConfirmRequest) async throws -> CargoListImportResult {
        guard !request.keys.isEmpty, request.keys.count <= 300, !request.sourceURL.isEmpty else {
            throw ClientError.invalidRequest
        }
        return try await post("v1/list-import/confirm", body: request)
    }

    public func followListSource(_ request: CargoFollowedListFollowRequest) async throws -> CargoFollowedListSource {
        try await post("v1/list-sources/follow", body: request)
    }
}
