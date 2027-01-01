import CargoRemoteKit

import Foundation

/// Title matching shared by the macOS resident and iOS companion.
///
/// Matching compares whole words, never raw substrings. A raw `contains` let a
/// short title such as "Pi" match "Spider-Man" and "episode", so every such
/// transfer showed the same poster.
enum CargoTitleMatch {
    /// Lowercases, replaces punctuation with spaces, and collapses whitespace.
    static func normalize(_ value: String) -> String {
        normalized.value(for: value) { value in
            value
                .lowercased()
                .replacingOccurrences(of: "[^a-z0-9]+", with: " ", options: .regularExpression)
                .split(separator: " ")
                .joined(separator: " ")
        }
    }

    private static let normalized = CargoNameMemo<String>()

    /// True when one title equals the other or appears in it as a whole-word run.
    static func matches(_ lhs: String, _ rhs: String) -> Bool {
        contains(lhs, title: rhs) || contains(rhs, title: lhs)
    }

    /// True when `title` appears in `haystack` as a whole-word run.
    static func contains(_ haystack: String, title: String) -> Bool {
        let needle = normalize(title)
        guard !needle.isEmpty else { return false }
        return " \(normalize(haystack)) ".contains(" \(needle) ")
    }
}

/// Title identity from a release label when no catalog ID is available.
struct CargoTitleReference: Equatable, Sendable {
    let title: String
    let year: Int?
    let mediaType: CargoIMDbLiteMediaType?

    init(releaseName: String, displayName: String?) {
        let cleaned = displayName ?? CargoRemoteMediaTitle.clean(releaseName)
        let pieces = cleaned.components(separatedBy: " · ")
        var title = pieces[0]
        let episode = #"(?i)(?:^|\s|[.\-_])(?:s\d{1,2}(?:e\d{1,3})?|\d{1,2}x\d{1,3})(?:[^a-z0-9]|$)"#
        let marker = title.range(of: episode, options: .regularExpression)
        mediaType = marker != nil || pieces.dropFirst().contains(where: {
            $0.range(of: episode, options: .regularExpression) != nil
        }) ? .tv : nil
        if let marker { title = String(title[..<marker.lowerBound]) }
        if let yearRange = title.range(of: #"\s+\(?(?:19|20)\d{2}\)?\s*$"#, options: .regularExpression),
           let value = Int(title[yearRange].filter(\.isNumber)),
           value <= Calendar.current.component(.year, from: Date()) + 2 {
            year = value
            title = String(title[..<yearRange.lowerBound])
        } else {
            year = nil
        }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = trimmed.isEmpty ? cleaned : trimmed
    }

    init(title: String, year: Int?, mediaType: CargoIMDbLiteMediaType?) {
        self.title = title
        self.year = year
        self.mediaType = mediaType
    }

    var releaseQuery: String { year.map { "\(title) \($0)" } ?? title }

    var searchRequest: CargoIMDbLiteSearchRequest {
        .init(query: title, mediaType: mediaType ?? .all)
    }

    func matches(title: String, year: Int?, mediaType: CargoIMDbLiteMediaType) -> Bool {
        let name = Self.identityName(self.title)
        return !name.isEmpty && name == Self.identityName(title)
            && (self.year == nil || year == self.year)
            && (self.mediaType == nil || mediaType == self.mediaType)
    }

    private static func identityName(_ title: String) -> String {
        title.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                      locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .joined(separator: " ")
    }

    func uniqueHit(in page: CargoIMDbLiteSearchPage) -> CargoIMDbLiteSearchHit? {
        let matches = page.results.filter { self.matches(title: $0.title, year: $0.year, mediaType: $0.mediaType) }
        return matches.count == 1 ? matches.first : nil
    }
}
