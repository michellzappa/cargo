import Foundation

// The media file names of one Library title (#275). A Library title page shows the file name of a movie or a
// video, and the file name of each episode of a series. It never shows a path, and Discover lists never show a
// file name. The resident answers `POST /v1/library/files`. The pages only render the result.

/// One media file of a Library title. `fileName` is the last path component only, never a folder.
public struct CargoLibraryFile: Codable, Equatable, Sendable, Identifiable {
    /// Set for an episode file of a series. Nil for a movie or a video.
    public let season: Int?
    public let episode: Int?
    public let fileName: String
    public let sizeBytes: Int64?
    /// Resolution, codecs and range (#531), from the resident's file health probe. Nil for a video, for a file the
    /// probe has not read yet, and from an older resident.
    public let format: CargoMediaFormat?

    public var id: String {
        guard let season, let episode else { return fileName }
        return CargoLibraryFiles.episodeKey(season: season, episode: episode) + "|" + fileName
    }

    public init(
        season: Int? = nil, episode: Int? = nil, fileName: String, sizeBytes: Int64? = nil, format: CargoMediaFormat? = nil
    ) {
        self.season = season
        self.episode = episode
        self.fileName = fileName
        self.sizeBytes = sizeBytes
        self.format = format
    }
}

public struct CargoLibraryFilesRequest: Codable, Equatable, Sendable {
    public let libraryItemID: String

    public init(libraryItemID: String) {
        self.libraryItemID = libraryItemID
    }

    /// A Library ID is short text. The resident refuses anything else.
    public var isValid: Bool {
        !libraryItemID.isEmpty && libraryItemID.count <= 512
    }
}

/// The files of one Library title, in season and episode order.
public struct CargoLibraryFiles: Codable, Equatable, Sendable {
    public let libraryItemID: String
    public let files: [CargoLibraryFile]

    public init(libraryItemID: String, files: [CargoLibraryFile]) {
        self.libraryItemID = libraryItemID
        self.files = files.sorted { lhs, rhs in
            let left = (lhs.season ?? -1, lhs.episode ?? -1)
            let right = (rhs.season ?? -1, rhs.episode ?? -1)
            return left == right ? lhs.fileName < rhs.fileName : left < right
        }
    }

    /// The label a page puts before a file name.
    public static let label = "File"

    /// The line a title page shows for one file, such as `File: Heat (1995).mkv`.
    public static func line(_ fileName: String) -> String { "\(label): \(fileName)" }

    /// The key of one episode, such as `S01E02`.
    public static func episodeKey(season: Int, episode: Int) -> String {
        CargoFileHealth.episodeKey(season: season, episode: episode)
    }

    /// The last path component of a path. Nil for an empty path. A page never shows the folders.
    public static func fileName(ofPath path: String) -> String? {
        let name = (path as NSString).lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty || name == "/" ? nil : name
    }

    /// The file name of a movie or a local video, from the Library item. Nil for a series, whose files are per
    /// episode, and for a YouTube video, whose page shows no file name.
    public static func titleFileName(of item: CargoRemoteLibraryItem) -> String? {
        item.kind == .show || item.videoID != nil ? nil : fileName(ofPath: item.relativePath)
    }

    /// The file name of one episode. The first file wins when one episode has two files.
    public func fileName(season: Int, episode: Int) -> String? {
        files.first { $0.season == season && $0.episode == episode }?.fileName
    }

    /// The format line of one episode (#531): the same file as `fileName(season:episode:)`.
    public func formatLine(season: Int, episode: Int) -> String? {
        files.first { $0.season == season && $0.episode == episode }?.format?.line
    }

    /// Episode file names keyed by `episodeKey(season:episode:)`. The first file wins.
    public var episodeFileNames: [String: String] {
        var result: [String: String] = [:]
        for file in files {
            guard let season = file.season, let episode = file.episode else { continue }
            let key = Self.episodeKey(season: season, episode: episode)
            if result[key] == nil { result[key] = file.fileName }
        }
        return result
    }

    /// The format of a movie or a video: its first file. Nil when the resident sent no format.
    public var titleFormat: CargoMediaFormat? {
        files.first { $0.season == nil }?.format
    }

    /// The format line of a movie or a video: its first file. Nil when the resident sent no format.
    public var titleFormatLine: String? {
        titleFormat?.line
    }

    /// Episode format lines (`CargoMediaFormat.line`) keyed by `episodeKey(season:episode:)`. The first file of an
    /// episode wins, as in `episodeFileNames`, so the name and the format describe the same file.
    public var formatLines: [String: String] {
        var seen: Set<String> = []
        var result: [String: String] = [:]
        for file in files {
            guard let season = file.season, let episode = file.episode else { continue }
            let key = Self.episodeKey(season: season, episode: episode)
            guard seen.insert(key).inserted else { continue }
            if let line = file.format?.line { result[key] = line }
        }
        return result
    }
}

extension CargoRemoteAPIClient {
    /// The file names of one Library title. Only a file name travels, never a path.
    public func libraryFiles(libraryItemID: String) async throws -> CargoLibraryFiles {
        try await post("v1/library/files", body: CargoLibraryFilesRequest(libraryItemID: libraryItemID))
    }
}
