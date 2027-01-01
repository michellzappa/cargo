import CargoRemoteKit
import Foundation

enum LibraryMediaKind: String, Equatable, Sendable {
    case movie
    case tvEpisode
    case review

    var displayName: String {
        switch self {
        case .movie: "Movie"
        case .tvEpisode: "TV episode"
        case .review: "Needs review"
        }
    }
}

struct LibrarySortPreview: Equatable, Sendable {
    let kind: LibraryMediaKind
    let relativePath: String?
    let explanation: String
}

enum LibraryOrganizer {
    private static let videoExtensions: Set<String> = [
        "avi", "m4v", "mkv", "mov", "mp4", "mpeg", "mpg", "ts", "webm", "wmv"
    ]

    static func isMediaFile(named fileName: String) -> Bool {
        let safeName = safeFilename(fileName)
        let fileExtension = URL(fileURLWithPath: safeName).pathExtension.lowercased()
        return videoExtensions.contains(fileExtension)
    }

    /// `shelf` replaces the built-in Movies or TV Shows folder. The layout inside
    /// stays the same. A shelf that does not take this kind of media is ignored.
    /// An episode goes into the folder in `existingShows` that holds the same series, when exactly one does.
    static func preview(
        for fileName: String, settings: CargoSettings, shelf: CargoShelf? = nil, existingShows: [LibraryItem] = []
    ) -> LibrarySortPreview {
        let safeName = safeFilename(fileName)
        let extensionName = URL(fileURLWithPath: safeName).pathExtension.lowercased()

        guard videoExtensions.contains(extensionName) else {
            return LibrarySortPreview(
                kind: .review,
                relativePath: nil,
                explanation: "Unsupported or ambiguous media filename."
            )
        }

        if let episode = episodeMarker(in: safeName) {
            let showName = normalizedShowTitle(episode.prefix)
            guard !showName.isEmpty else {
                return LibrarySortPreview(
                    kind: .review,
                    relativePath: nil,
                    explanation: "TV episode marker found, but the show title is unclear."
                )
            }

            let seasonName = String(format: "Season %02d", episode.season)
            let base = shelf.flatMap { $0.media.accepts(.show) ? $0.folderName : nil } ?? settings.tvShowsDirectoryName
            let folders = existingShows
                .filter { $0.kind == .show && ($0.relativePath as NSString).deletingLastPathComponent == base }
                .map { (name: ($0.relativePath as NSString).lastPathComponent, title: $0.title, year: $0.year) }
            let folderName = existingShowFolder(for: showName, in: folders) ?? showName
            let renamedFile = "\(folderName) - \(episode.marker)\(fileExtension(of: safeName))"
            let relativePath = [
                base,
                folderName,
                seasonName,
                renamedFile
            ].joined(separator: "/")
            return LibrarySortPreview(
                kind: .tvEpisode,
                relativePath: relativePath,
                explanation: "Filename contains \(episode.marker); release metadata will be removed."
            )
        }

        // An episode named without SxxEyy ("show-0103-720-web") has no year
        // either, so a name with neither stays in review instead of landing
        // in Movies.
        let stem = URL(fileURLWithPath: safeName).deletingPathExtension().lastPathComponent
        guard yearRange(in: removeReleaseMetadata(from: stem)) != nil else {
            return LibrarySortPreview(
                kind: .review,
                relativePath: nil,
                explanation: "No episode marker and no year. Rename it with SxxEyy or the year, then organize it."
            )
        }

        let renamedFile = cleanedMovieFilename(safeName)
        return LibrarySortPreview(
            kind: .movie,
            relativePath: "\(shelf.flatMap { $0.media.accepts(.movie) ? $0.folderName : nil } ?? settings.moviesDirectoryName)/\(renamedFile)",
            explanation: "Video file without a TV episode marker; release metadata will be removed."
        )
    }

    /// The one folder that holds the series `showName`: the same title, and the same year or no year on one
    /// side. Nil with no such folder, and with more than one, because two years can be a remake.
    static func existingShowFolder(
        for showName: String, in folders: [(name: String, title: String, year: Int?)]
    ) -> String? {
        let (title, year) = LibraryIndex.titleAndYear(from: showName)
        let wanted = CargoTitleMatch.normalize(title)
        guard !wanted.isEmpty else { return nil }
        let matches = folders.filter {
            CargoTitleMatch.normalize($0.title) == wanted && ($0.year == nil || year == nil || $0.year == year)
        }
        return matches.count == 1 ? matches[0].name : nil
    }

    /// The same episode or movie, whatever the release: `show:battle of fates|1|1`
    /// or `movie:arrival (2016)`. Nil for a name that goes to review.
    static func libraryKey(for fileName: String, settings: CargoSettings) -> String? {
        let safeName = safeFilename(fileName)
        let sort = preview(for: safeName, settings: settings)
        guard let relativePath = sort.relativePath else { return nil }
        let components = relativePath.split(separator: "/").map(String.init)
        switch sort.kind {
        case .tvEpisode:
            guard components.count >= 2, let (season, episode) = LibraryIndex.seasonEpisode(from: safeName) else { return nil }
            return libraryKey(show: components[1], season: season, episode: episode)
        case .movie:
            return libraryKey(movie: URL(fileURLWithPath: relativePath).deletingPathExtension().lastPathComponent)
        case .review:
            return nil
        }
    }

    static func libraryKey(show displayTitle: String, season: Int, episode: Int) -> String {
        "show:\(displayTitle.lowercased())|\(season)|\(episode)"
    }

    static func libraryKey(movie displayTitle: String) -> String {
        "movie:\(displayTitle.lowercased())"
    }

    /// Parses a TV episode identity from a filename or transfer release name,
    /// whether or not it carries a video file extension.
    static func parsedEpisode(from name: String) -> (showTitle: String, year: Int?, season: Int, episode: Int)? {
        parsedEpisodes.value(for: name) { name in
            let safeName = safeFilename(name)
            guard let marker = episodeMarker(in: safeName),
                  let (season, episode) = LibraryIndex.seasonEpisode(from: safeName) else {
                return nil
            }
            let showDisplay = normalizedShowTitle(marker.prefix)
            guard !showDisplay.isEmpty else { return nil }
            let (title, year) = LibraryIndex.titleAndYear(from: showDisplay)
            guard !title.isEmpty else { return nil }
            return (showTitle: title, year: year, season: season, episode: episode)
        }
    }

    private static let parsedEpisodes =
        CargoNameMemo<(showTitle: String, year: Int?, season: Int, episode: Int)?>()

    /// The title shown in media lists. Release metadata such as `[BluRay]`,
    /// resolution, codec and release-group tags are implementation details,
    /// not the title the user is looking for.
    static func displayTitle(for fileName: String) -> String {
        displayTitles.value(for: fileName) { fileName in
            let safeName = safeFilename(fileName)
            if let episode = episodeMarker(in: safeName) {
                let showName = normalizedShowTitle(episode.prefix)
                if !showName.isEmpty { return "\(showName) · \(episode.marker)" }
            }
            return movieTitle(from: CargoRemoteMediaTitle.releaseStem(safeName))
        }
    }

    private static let displayTitles = CargoNameMemo<String>()

    /// What a release name says about its title: the normalized title, the year, and if it is an episode.
    struct ReleaseTitle: Sendable {
        let title: String
        let year: Int?
        let isEpisode: Bool
    }

    static func releaseTitle(of name: String) -> ReleaseTitle {
        if let episode = parsedEpisode(from: name) {
            return ReleaseTitle(
                title: CargoTitleMatch.normalize(episode.showTitle), year: episode.year, isEpisode: true
            )
        }
        return movieReleaseTitles.value(for: name) { name in
            let (title, year) = LibraryIndex.titleAndYear(from: displayTitle(for: name))
            return ReleaseTitle(title: CargoTitleMatch.normalize(title), year: year, isEpisode: false)
        }
    }

    private static let movieReleaseTitles = CargoNameMemo<ReleaseTitle>()

    static func posterURL(
        for fileName: String,
        library: [LibraryItem],
        metadata: [String: TMDBMetadata]
    ) -> URL? {
        PosterIndex(library: library, metadata: metadata).posterURL(for: fileName)
    }

    /// The poster rule with every title normalized once. The snapshot asks it
    /// for each transfer, file and copy job. A title matches when one name holds
    /// the other as a run of whole words, so a lookup compares only the titles
    /// that share a word with it. The index remembers every answer.
    struct PosterIndex {
        private struct Titles {
            private var entries: [(title: String, poster: URL?)] = []
            private var byFirstWord: [Substring: [Int]] = [:]
            private var byWord: [Substring: [Int]] = [:]

            init(_ titles: [(title: String, poster: URL?)]) {
                entries = titles
                for (index, entry) in titles.enumerated() {
                    let words = entry.title.split(separator: " ")
                    guard let first = words.first else { continue }
                    byFirstWord[first, default: []].append(index)
                    for word in Set(words) { byWord[word, default: []].append(index) }
                }
            }

            /// The first entry that matches, in the order of the list.
            func first(matching needle: String) -> (title: String, poster: URL?)? {
                let words = needle.split(separator: " ")
                guard let first = words.first else { return nil }
                let paddedNeedle = " \(needle) "
                var best: Int?
                // Titles that hold the needle, then titles that the needle holds.
                for index in byWord[first] ?? [] where " \(entries[index].title) ".contains(paddedNeedle) {
                    best = index
                    break
                }
                for word in Set(words) {
                    for index in byFirstWord[word] ?? [] {
                        if let best, index >= best { break }
                        if paddedNeedle.contains(" \(entries[index].title) ") {
                            best = index
                            break
                        }
                    }
                }
                return best.map { entries[$0] }
            }
        }

        private let library: Titles
        private let metadata: Titles
        private let found = CargoNameMemo<URL?>()

        init(library: [LibraryItem], metadata: [String: TMDBMetadata]) {
            self.library = Titles(library.map { (CargoTitleMatch.normalize($0.displayTitle), metadata[$0.id]?.posterURL) })
            self.metadata = Titles(metadata.values.map { (CargoTitleMatch.normalize($0.title), $0.posterURL) })
        }

        func posterURL(for fileName: String) -> URL? {
            posterURL(forTitle: LibraryOrganizer.displayTitle(for: fileName))
        }

        func posterURL(forTitle wanted: String) -> URL? {
            found.value(for: wanted) { wanted in
                let needle = CargoTitleMatch.normalize(wanted)
                if let poster = library.first(matching: needle)?.poster { return poster }
                return metadata.first(matching: needle)?.poster
            }
        }
    }

    private static let episodeMarkerPattern = try! NSRegularExpression(
        pattern: #"(?i)s(\d{1,2})e\d{1,3}(?:[-.]e?\d{1,3})?(?=[^0-9]|$)"#
    )

    private static func episodeMarker(in fileName: String) -> (season: Int, marker: String, prefix: String)? {
        guard let match = episodeMarkerPattern.firstMatch(
                  in: fileName,
                  range: NSRange(fileName.startIndex..., in: fileName)
              ),
              let seasonRange = Range(match.range(at: 1), in: fileName),
              let markerRange = Range(match.range, in: fileName),
              let season = Int(fileName[seasonRange]) else {
            return nil
        }

        return (
            season: season,
            marker: String(fileName[markerRange]).uppercased(),
            prefix: String(fileName[..<markerRange.lowerBound])
        )
    }

    private static func normalizedShowTitle(_ value: String) -> String {
        let cleaned = removeReleaseMetadata(from: value)
        guard let year = yearRange(in: cleaned) else {
            return normalizedTitle(cleaned)
        }
        let title = normalizedTitle(String(cleaned[..<year.lowerBound]))
        return "\(title) (\(cleaned[year]))"
    }

    private static func cleanedMovieFilename(_ fileName: String) -> String {
        let stem = URL(fileURLWithPath: fileName).deletingPathExtension().lastPathComponent
        return movieTitle(from: stem) + fileExtension(of: fileName)
    }

    private static func movieTitle(from stem: String) -> String {
        let cleaned = removeReleaseMetadata(from: stem)
        if let year = yearRange(in: cleaned) {
            let title = normalizedTitle(String(cleaned[..<year.lowerBound]))
            return "\(title) (\(cleaned[year]))"
        }
        let title = normalizedTitle(cleaned)
        return title.isEmpty ? normalizedTitle(stem) : title
    }

    private static func normalizedTitle(_ value: String) -> String {
        value
            .replacingOccurrences(of: ".", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "(", with: " ")
            .replacingOccurrences(of: ")", with: " ")
            .replacingOccurrences(of: "[", with: " ")
            .replacingOccurrences(of: "]", with: " ")
            .split(whereSeparator: { $0 == " " || $0 == "\t" })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: .punctuationCharacters)
    }

    private static func removeReleaseMetadata(from value: String) -> String {
        var cleaned = value
        let junkParentheses = #"(?i)\([^)]*(?:\d{3,4}p|4k|bluray|brrip|bdrip|webrip|web[- ]dl|x26[45]|h\.?26[45]|aac|eac3|dts|proper|repack|yts|timesuck)[^)]*\)"#
        cleaned = cleaned.replacingOccurrences(of: junkParentheses, with: " ", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: #"\[[^\]]*\]"#, with: " ", options: .regularExpression)

        let releaseMarker = #"(?i)(?:^|[ ._-])(?:2160p|1080p|720p|480p|4k|8k|bluray|blu-ray|bdrip|brrip|webrip|web[- ]dl|webdl|h\.?264|h\.?265|x264|x265|hevc|avc|aac|eac3|ac3|dts|hdr|remux|proper|repack|yts|eztv|ethel|timesuck)(?:$|[ ._\[-])"#
        if let range = cleaned.range(of: releaseMarker, options: .regularExpression) {
            cleaned = String(cleaned[..<range.lowerBound])
        }
        return cleaned
    }

    private static let releaseYearPattern = try! NSRegularExpression(pattern: #"(?<!\d)(?:19|20)\d{2}(?!\d)"#)

    private static func yearRange(in value: String) -> Range<String.Index>? {
        let nextYear = Calendar(identifier: .gregorian).component(.year, from: Date()) + 1
        for match in releaseYearPattern.matches(in: value, range: NSRange(value.startIndex..., in: value)).reversed() {
            guard let range = Range(match.range, in: value), let year = Int(value[range]), year <= nextYear,
                  !normalizedTitle(String(value[..<range.lowerBound])).isEmpty else { continue }
            return range
        }
        return nil
    }

    private static func fileExtension(of fileName: String) -> String {
        let fileExtension = URL(fileURLWithPath: fileName).pathExtension
        return fileExtension.isEmpty ? "" : ".\(fileExtension.lowercased())"
    }

    static func safeFilename(_ value: String) -> String {
        let lastPathComponent = URL(fileURLWithPath: value).lastPathComponent
        let cleaned = lastPathComponent
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let unbranded = CargoRemoteMediaTitle.removingIndexerPrefix(from: cleaned)
        return unbranded.isEmpty ? "untitled-download" : unbranded
    }
}
