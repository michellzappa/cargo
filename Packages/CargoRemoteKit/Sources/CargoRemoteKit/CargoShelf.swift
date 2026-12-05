import Foundation

/// Which media a shelf takes.
public enum CargoShelfMedia: String, Codable, CaseIterable, Equatable, Sendable {
    case movies, tv, both
    /// Downloaded online videos (the YouTube shelf). It takes no movie and no TV show.
    case video

    public var displayName: String {
        switch self {
        case .movies: "Movies"
        case .tv: "TV Shows"
        case .both: "Movies and TV Shows"
        case .video: "Videos"
        }
    }

    public func accepts(_ kind: CargoRemoteLibraryKind) -> Bool {
        switch (self, kind) {
        case (.both, .movie), (.both, .show), (.movies, .movie), (.tv, .show), (.video, .video): true
        default: false
        }
    }
}

/// A special-interest library folder beside the built-in Movies and TV Shows
/// folders. The `id` never changes. The name and the folder can.
/// `folderName` is a single folder name under the library root, never a path.
public struct CargoShelf: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var name: String
    public var folderName: String
    public var media: CargoShelfMedia
    /// TMDB genre IDs. A new file whose TMDB match carries any of them goes to this shelf.
    public var genreIDs: [Int]
    /// The SF Symbol for the shelf in Library on every app. Nil means the
    /// generic shelf symbol. Older state files and clients have no value.
    public var symbol: String?

    public init(
        id: String, name: String, folderName: String, media: CargoShelfMedia = .both,
        genreIDs: [Int] = [], symbol: String? = nil
    ) {
        self.id = id
        self.name = name
        self.folderName = folderName
        self.media = media
        self.genreIDs = genreIDs
        self.symbol = symbol
    }

    /// The symbol to draw: the chosen one, else the generic shelf symbol.
    public var displaySymbol: String {
        guard let symbol, !symbol.trimmingCharacters(in: .whitespaces).isEmpty else { return Self.genericSymbol }
        return symbol
    }

    public static let genericSymbol = "rectangle.stack"
    /// The symbols of the built-in Movies and TV Shows folders.
    public static let moviesSymbol = "film"
    public static let tvSymbol = "tv"

    /// The symbols the Mac Settings pop-up offers. `cargoctl shelves set --symbol` takes any SF Symbol name.
    public static let symbolChoices: [(symbol: String, label: String)] = [
        ("rectangle.stack", "Shelf"),
        ("globe.europe.africa", "Globe"),
        ("music.note", "Music"),
        ("music.mic", "Concert"),
        ("theatermasks", "Stage"),
        ("figure.yoga", "Yoga"),
        ("figure.mind.and.body", "Practice"),
        ("square.stack.3d.up", "Deep Dive"),
        ("books.vertical", "Books"),
        ("graduationcap", "Lecture"),
        ("paintpalette", "Art"),
        ("sparkles", "Sparkles"),
        ("moon.stars", "Night"),
        ("leaf", "Nature"),
        ("figure.and.child.holdinghands", "Kids"),
        ("gamecontroller", "Games"),
        ("star", "Star"),
        ("heart", "Favourite")
    ]

    public static let documentaryGenreID = 99

    public static let documentaries = CargoShelf(
        id: "documentaries", name: "Documentaries", folderName: "Documentaries",
        media: .both, genreIDs: [documentaryGenreID], symbol: "globe.europe.africa"
    )

    /// The folder of downloaded YouTube videos. Only the YouTube downloader writes to it.
    /// It has no genre IDs, so TMDB routing never picks it.
    public static let youtubeID = "youtube"

    public static let youtube = CargoShelf(
        id: youtubeID, name: "YouTube", folderName: "YouTube", media: .video, genreIDs: [], symbol: "play.rectangle"
    )

    public static let defaults = [documentaries, youtube]

    /// The shelf a YouTube download goes to: the YouTube shelf, else the first video shelf.
    /// A person can have other video shelves (Practice), so "the first video shelf" alone is wrong.
    public static func youtubeDownloadShelf(in shelves: [CargoShelf]) -> CargoShelf? {
        shelves.first { $0.id == youtubeID } ?? shelves.first { $0.media == .video }
    }

    /// The one-time migration. A state file from before the YouTube shelf gets it appended, unless the person
    /// has a shelf with that ID or that folder. `alreadyDone` is true after the first run, so a person who
    /// deletes the shelf does not get it back. Returns the new list and whether the migration has run.
    public static func addingYouTubeShelf(
        to shelves: [CargoShelf], reservedFolders: [String], alreadyDone: Bool
    ) -> (shelves: [CargoShelf], done: Bool) {
        guard !alreadyDone else { return (shelves, true) }
        let taken = Set((reservedFolders + shelves.map(\.folderName)).map { $0.lowercased() })
        let present = shelves.contains { $0.id == youtubeID }
        guard !present, !taken.contains(youtube.folderName.lowercased()) else { return (shelves, true) }
        return (shelves + [youtube], true)
    }

    public static let musicGenreID = 10402

    /// The shelves that take this kind of media and carry one of the title's
    /// TMDB genres, in list order.
    public static func matches(
        kind: CargoRemoteLibraryKind, genreIDs: [Int], shelves: [CargoShelf]
    ) -> [CargoShelf] {
        let wanted = Set(genreIDs)
        guard !wanted.isEmpty else { return [] }
        return shelves.filter { $0.media.accepts(kind) && !wanted.isDisjoint(with: $0.genreIDs) }
    }

    /// True when more than one shelf matches and one of them takes Music.
    /// Only then does the performance test change the result.
    public static func needsPerformanceTest(_ matches: [CargoShelf]) -> Bool {
        matches.count > 1 && matches.contains { $0.genreIDs.contains(musicGenreID) }
    }

    /// The shelf for a new title. Nil means the built-in folder.
    /// One match wins. With several (TMDB tags a concert film and a music
    /// documentary both Music and Documentary), a performance goes to the
    /// first shelf that takes Music and a story goes to the first other shelf.
    public static func route(
        kind: CargoRemoteLibraryKind, genreIDs: [Int], shelves: [CargoShelf], isPerformance: Bool = false
    ) -> CargoShelf? {
        let found = matches(kind: kind, genreIDs: genreIDs, shelves: shelves)
        guard needsPerformanceTest(found) else { return found.first }
        let isMusic: (CargoShelf) -> Bool = { $0.genreIDs.contains(musicGenreID) }
        if isPerformance { return found.first(where: isMusic) }
        return found.first { !isMusic($0) } ?? found.first
    }

    /// Words that mark a filmed performance (a concert, an opera, a ballet,
    /// a filmed stage show) in a title, a release name or a TMDB keyword.
    private static let performancePattern =
        #"\b(concerts?|live (at|from|in)|unplugged|operas?|ballets?|live performance|filmed (theat(er|re)|stage)|stage performance|tiny desk|coachella|glastonbury|lollapalooza)\b"#

    /// True when any text carries a performance word. Dots and underscores
    /// in release names count as spaces.
    public static func isPerformance(_ texts: [String]) -> Bool {
        texts.contains { text in
            let plain = text.replacingOccurrences(of: "[._]+", with: " ", options: .regularExpression)
            return plain.range(of: performancePattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
    }

    /// Why a shelf list is not valid, or nil. `reserved` holds the built-in
    /// folder names (staging, Movies, TV Shows). Folder names are compared
    /// without case, as the SSD volume does.
    public static func validationError(_ shelves: [CargoShelf], reserved: [String]) -> String? {
        var folders = Set(reserved.map { $0.lowercased() })
        var ids = Set<String>()
        for shelf in shelves {
            let name = shelf.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let folder = shelf.folderName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return "A shelf needs a name." }
            guard !shelf.id.isEmpty, ids.insert(shelf.id).inserted else { return "Shelf IDs must be unique." }
            guard !folder.isEmpty, !folder.contains("/"), !folder.contains(":"), !folder.hasPrefix("."),
                  folder != "..", folder == shelf.folderName else {
                return "\(name): use one plain folder name, with no slash."
            }
            guard folders.insert(folder.lowercased()).inserted else {
                return "\(name): the folder \(folder) is already in use."
            }
        }
        return nil
    }

    /// A stable ID from a name: lowercase letters and digits, joined by
    /// hyphens, made unique against `existing`.
    public static func makeID(from name: String, existing: [String]) -> String {
        let slug = name.lowercased()
            .folding(options: .diacriticInsensitive, locale: nil)
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let base = slug.isEmpty ? "shelf" : slug
        var candidate = base
        var number = 2
        while existing.contains(candidate) || ["movies", "tv"].contains(candidate) {
            candidate = "\(base)-\(number)"
            number += 1
        }
        return candidate
    }
}

/// What a move to a shelf does, worked out before anything moves.
public struct CargoShelfMovePlan: Codable, Equatable, Sendable {
    public let libraryItemID: String
    public let title: String
    public let from: String
    public let to: String
    public let shelfName: String?

    public init(libraryItemID: String, title: String, from: String, to: String, shelfName: String?) {
        self.libraryItemID = libraryItemID
        self.title = title
        self.from = from
        self.to = to
        self.shelfName = shelfName
    }

    /// New relative path for an item: the first path component (its current
    /// folder) becomes `folderName`. Nil when the path has no folder part.
    public static func destination(for relativePath: String, folderName: String) -> String? {
        var parts = relativePath.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }
        parts[0] = folderName
        return parts.joined(separator: "/")
    }
}
