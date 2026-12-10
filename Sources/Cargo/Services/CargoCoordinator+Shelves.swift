import CargoRemoteKit
import Foundation

enum CargoShelfError: LocalizedError {
    case invalid(String)
    case unknownShelf
    case notAccepted(String)
    case alreadyThere
    case itemMissing
    case libraryUnavailable
    case destinationExists
    case sharedInTheater
    case shelfNotEmpty(String)
    case moveFailed

    var errorDescription: String? {
        switch self {
        case .invalid(let message): message
        case .unknownShelf: "This shelf does not exist."
        case .notAccepted(let name): "\(name) does not take this kind of media. Change its media setting first."
        case .alreadyThere: "This title is already on that shelf."
        case .itemMissing: "This title changed. Open Library and try again."
        case .libraryUnavailable: "The SSD library is unavailable."
        case .destinationExists: "A file or folder with this name already exists on the shelf. Cargo does not overwrite it."
        case .sharedInTheater: "A Theater link uses this title. Revoke the link first."
        case .shelfNotEmpty(let name): "\(name) still holds titles. Move them off the shelf first."
        case .moveFailed: "Cargo could not move the title."
        }
    }
}

/// Pure shelf logic. It has no actor isolation, so cargoctl and tests call it.
enum CargoShelfPlanner {
    /// Where a title would go. Pure, so the Mac can preview it from the
    /// dashboard state, and tests can call it. `shelfID` nil means the
    /// built-in Movies or TV Shows folder.
    static func movePlan(item: LibraryItem, shelfID: String?, settings: CargoSettings) throws -> CargoShelfMovePlan {
        let folder: String
        let shelfName: String?
        // A video has no built-in folder. It moves only to a video shelf.
        if item.kind == .video && shelfID == nil { throw CargoShelfError.invalid("A video moves only to a video shelf.") }
        // A video with no YouTube ID takes its path as its ID. A move would change
        // the ID and drop its resume position and watch state, so it stays put.
        if item.kind == .video && item.id.contains("/") { throw CargoShelfError.invalid("Only a downloaded video can move to another shelf.") }
        if let shelfID {
            guard let shelf = settings.shelves.first(where: { $0.id == shelfID }) else { throw CargoShelfError.unknownShelf }
            let kind: CargoRemoteLibraryKind = item.kind.twin()
            guard shelf.media.accepts(kind) else { throw CargoShelfError.notAccepted(shelf.name) }
            folder = shelf.folderName
            shelfName = shelf.name
        } else {
            folder = item.kind == .movie ? settings.moviesDirectoryName : settings.tvShowsDirectoryName
            shelfName = nil
        }
        guard let destination = CargoShelfMovePlan.destination(for: item.relativePath, folderName: folder) else {
            throw CargoShelfError.itemMissing
        }
        guard destination != item.relativePath else { throw CargoShelfError.alreadyThere }
        return CargoShelfMovePlan(
            libraryItemID: item.id, title: item.displayTitle, from: item.relativePath, to: destination,
            shelfName: shelfName ?? (item.kind == .movie ? "Movies" : "TV Shows")
        )
}
}

// Shelves: special-interest library folders beside Movies and TV Shows.
extension CargoCoordinator {
    var shelves: [CargoShelf] { dashboardState.settings.shelves }

    func shelfName(for id: String?) -> String? {
        id.flatMap { id in shelves.first { $0.id == id }?.name }
    }

    // MARK: - Settings

    private func reservedFolderNames(_ settings: CargoSettings) -> [String] {
        [settings.stagingDirectoryName, settings.moviesDirectoryName, settings.tvShowsDirectoryName]
    }

    /// Checks a shelf list against the built-in folders. Throws a plain message.
    static func validateShelves(_ shelves: [CargoShelf], settings: CargoSettings) throws {
        let reserved = [settings.stagingDirectoryName, settings.moviesDirectoryName, settings.tvShowsDirectoryName]
        if let message = CargoShelf.validationError(shelves, reserved: reserved) {
            throw CargoShelfError.invalid(message)
        }
    }

    func saveShelves(_ shelves: [CargoShelf]) throws {
        let cleaned = shelves.map { shelf -> CargoShelf in
            var copy = shelf
            copy.name = shelf.name.trimmingCharacters(in: .whitespacesAndNewlines)
            copy.folderName = shelf.folderName.trimmingCharacters(in: .whitespacesAndNewlines)
            copy.genreIDs = Array(Set(shelf.genreIDs.filter { $0 > 0 })).sorted()
            let symbol = shelf.symbol?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            copy.symbol = symbol.isEmpty ? nil : symbol
            return copy
        }
        try Self.validateShelves(cleaned, settings: state.settings)
        guard cleaned != state.settings.shelves else { return }
        state.settings.shelves = cleaned
        try persist()
        Task { await scanLibrary() }
    }

    /// Adds a shelf, or replaces the one with the same ID.
    func saveShelf(_ shelf: CargoShelf) throws {
        var list = state.settings.shelves
        var next = shelf
        if next.id.isEmpty {
            next = CargoShelf(id: CargoShelf.makeID(from: shelf.name, existing: list.map(\.id)), name: shelf.name,
                              folderName: shelf.folderName, media: shelf.media, genreIDs: shelf.genreIDs,
                              symbol: shelf.symbol, showInHome: shelf.showInHome, keepTitles: shelf.keepTitles,
                              sort: shelf.sort)
        }
        if let index = list.firstIndex(where: { $0.id == next.id }) {
            list[index] = next
        } else {
            list.append(next)
        }
        try saveShelves(list)
    }

    /// Removes a shelf. The folder and its files stay on the SSD. A shelf that
    /// still holds library titles stays, so no title drops out of the library.
    func removeShelf(id: String) throws {
        guard let shelf = state.settings.shelves.first(where: { $0.id == id }) else { throw CargoShelfError.unknownShelf }
        guard !state.libraryItems.contains(where: { $0.shelfID == id }) else {
            throw CargoShelfError.shelfNotEmpty(shelf.name)
        }
        try saveShelves(state.settings.shelves.filter { $0.id != id })
    }

    // MARK: - Routing a new file

    /// The shelf for a file that is about to be organized, or nil for the
    /// built-in folder. A title already in the library stays on its shelf.
    /// Else the TMDB match decides. No TMDB key, no match or a network failure
    /// means the built-in folder.
    func shelfForNewFile(named fileName: String) async -> CargoShelf? {
        // The YouTube shelf takes only the YouTube downloader's files, never a Put.io file.
        let shelves = state.settings.shelves.filter { $0.media != .video }
        guard !shelves.isEmpty else { return nil }
        let preview = LibraryOrganizer.preview(for: fileName, settings: state.settings)
        let kind: LibraryItem.Kind
        let title: String
        let year: Int?
        switch preview.kind {
        case .tvEpisode:
            guard let parsed = LibraryOrganizer.parsedEpisode(from: fileName) else { return nil }
            (kind, title, year) = (.show, parsed.showTitle, parsed.year)
        case .movie:
            guard let path = preview.relativePath else { return nil }
            let parts = LibraryIndex.titleAndYear(from: URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent)
            (kind, title, year) = (.movie, parts.0, parts.1)
        case .review:
            return nil
        }
        let wanted = CargoTitleMatch.normalize(title)
        guard !wanted.isEmpty else { return nil }
        if let existing = state.libraryItems.first(where: {
            $0.kind == kind && CargoTitleMatch.normalize($0.title) == wanted && ($0.year == nil || year == nil || $0.year == year)
        }) {
            return shelves.first { $0.id == existing.shelfID }
        }
        guard let key = keychain.readTMDBKey(), !key.isEmpty else { return nil }
        do {
            let client = TMDBClient(apiKey: key)
            let match = try await client.search(title: title, year: year, type: kind == .movie ? .movie : .tv)
            let remoteKind: CargoRemoteLibraryKind = kind == .movie ? .movie : .show
            let genres = match.genreIDs ?? []
            let found = CargoShelf.matches(kind: remoteKind, genreIDs: genres, shelves: shelves)
            // Several shelves fit (a concert film and a music documentary both carry Music and Documentary):
            // a performance goes to Music, a story to the other shelf. The file name decides first, then TMDB keywords.
            var isPerformance = false
            if CargoShelf.needsPerformanceTest(found) {
                isPerformance = CargoShelf.isPerformance([fileName, match.title])
                if !isPerformance, let keywords = try? await client.keywordNames(tmdbID: match.tmdbID, type: match.mediaType) {
                    isPerformance = CargoShelf.isPerformance(keywords)
                }
            }
            let shelf = CargoShelf.route(kind: remoteKind, genreIDs: genres, shelves: shelves, isPerformance: isPerformance)
            if let shelf, CargoShelf.needsPerformanceTest(found) {
                recordHistory(kind: .info, title: "Sent to \(shelf.name)",
                              detail: "\(match.title): \(isPerformance ? "a performance" : "not a performance"), so \(shelf.name).")
            }
            return shelf
        } catch TMDBClient.ClientError.notFound {
            return nil
        } catch {
            recordHistory(kind: .warning, title: "Shelf lookup failed", detail: "\(fileName): \(error.localizedDescription). Cargo used the default folder.")
            return nil
        }
    }

    @discardableResult
    func organizeLocalJobRouted(jobID: UUID) async throws -> URL? {
        if try await executeRemoteIfNeeded(.organizeLocalJob(id: jobID)) { return nil }
        var shelf: CargoShelf?
        if let name = state.localJobs.first(where: { $0.id == jobID })?.name {
            shelf = await shelfForNewFile(named: name)
        }
        return try organizeLocalJob(jobID: jobID, shelf: shelf)
    }

    @discardableResult
    func organizeInboxFileRouted(at sourceURL: URL) async throws -> URL {
        let shelf = await shelfForNewFile(named: sourceURL.lastPathComponent)
        return try organizeInboxFile(at: sourceURL, shelf: shelf)
    }

    // MARK: - Move to shelf

    /// Moves one library title to a shelf's folder. It never overwrites and
    /// never touches a title a Theater link uses. Files named after a movie or
    /// a video (subtitles, the video sidecar) move with it.
    func moveLibraryItemToShelf(itemID: String, shelfID: String?) async throws {
        if try await executeRemoteIfNeeded(.moveToShelf(libraryItemID: itemID, shelfID: shelfID)) { return }
        try moveLocalLibraryItem(itemID: itemID, shelfID: shelfID)
        await scanLibrary()
    }

    func moveLocalLibraryItem(itemID: String, shelfID: String?) throws {
        guard let index = state.libraryItems.firstIndex(where: { $0.id == itemID }) else { throw CargoShelfError.itemMissing }
        let item = state.libraryItems[index]
        let plan = try CargoShelfPlanner.movePlan(item: item, shelfID: shelfID, settings: state.settings)
        guard let configuredRoot = libraryRootURL() else { throw CargoShelfError.libraryUnavailable }
        let accessing = configuredRoot.startAccessingSecurityScopedResource()
        defer { if accessing { configuredRoot.stopAccessingSecurityScopedResource() } }
        let root = configuredRoot.resolvingSymlinksInPath().standardizedFileURL
        let fileManager = FileManager.default
        let source = root.appendingPathComponent(plan.from).standardizedFileURL
        let destination = root.appendingPathComponent(plan.to).standardizedFileURL
        guard source.pathComponents.starts(with: root.pathComponents),
              destination.pathComponents.starts(with: root.pathComponents),
              fileManager.fileExists(atPath: source.path) else { throw CargoShelfError.itemMissing }
        guard !fileManager.fileExists(atPath: destination.path) else { throw CargoShelfError.destinationExists }
        guard protectingShares(for: source, now: Date()).isEmpty else { throw CargoShelfError.sharedInTheater }

        // Files named after the movie or video travel with it: subtitles and the `.cargo-video.json` sidecar.
        var moves = [(source, destination)]
        if item.kind == .movie || item.kind == .video {
            let stem = source.deletingPathExtension().lastPathComponent
            let siblings = (try? fileManager.contentsOfDirectory(at: source.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? []
            for sibling in siblings where sibling != source
                && sibling.lastPathComponent.hasPrefix(stem + ".")
                && !LibraryOrganizer.isMediaFile(named: sibling.lastPathComponent) {
                let target = destination.deletingLastPathComponent().appendingPathComponent(sibling.lastPathComponent)
                guard !fileManager.fileExists(atPath: target.path) else { throw CargoShelfError.destinationExists }
                moves.append((sibling, target))
            }
        }
        do {
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            for (from, to) in moves { try fileManager.moveItem(at: from, to: to) }
        } catch {
            throw CargoShelfError.moveFailed
        }
        state.libraryItems[index].relativePath = plan.to
        state.libraryItems[index].shelfID = shelfID
        recordHistory(kind: .success, title: "Moved to \(plan.shelfName ?? "shelf")", detail: "\(plan.from) → \(plan.to)")
    }
}
