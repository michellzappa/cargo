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
    public let url: String

    public init(url: String) { self.url = url }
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

    public static let defaultSelectionConfidence = 0.6

    /// The review ticks a match when it is sure and the title is new to Cargo.
    public var isSelectedByDefault: Bool {
        confidence >= Self.defaultSelectionConfidence && !inLibrary && !onWatchlist && !isWatched
    }

    /// Titles the user cannot add: watched wins over the watchlist.
    public var canAdd: Bool { !isWatched }

    public var flagText: String? {
        if isWatched { return "Watched" }
        if inLibrary { return "In library" }
        if onWatchlist { return "On watchlist" }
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

    public init(
        sourceURL: String, sourceName: String, pageTitle: String?, method: Method,
        matches: [CargoListImportMatch], unmatched: [CargoListImportUnmatched], truncated: Bool
    ) {
        self.sourceURL = sourceURL
        self.sourceName = sourceName
        self.pageTitle = pageTitle
        self.method = method
        self.matches = matches
        self.unmatched = unmatched
        self.truncated = truncated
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
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 2048, let parsed = URL(string: trimmed),
              ["http", "https"].contains(parsed.scheme?.lowercased()), parsed.host != nil else {
            throw ClientError.invalidRequest
        }
        return try await post("v1/list-import/extract", body: CargoListImportExtractRequest(url: trimmed), timeout: 300)
    }

    public func listImportConfirm(_ request: CargoListImportConfirmRequest) async throws -> CargoListImportResult {
        guard !request.keys.isEmpty, request.keys.count <= 300, !request.sourceURL.isEmpty else {
            throw ClientError.invalidRequest
        }
        return try await post("v1/list-import/confirm", body: request)
    }
}
