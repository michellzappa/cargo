import Foundation

/// The real folder layout inside one shelf (#210), worked out from the relative paths of its library items.
/// The resident serves these paths in the snapshot, so a client needs no extra request and browsing never
/// touches a file. Music/Performing Arts/Akhnaten holds three act files: the shelf shows the folder
/// Performing Arts, that folder shows Akhnaten, and Akhnaten shows the three files.
public enum CargoShelfFolders {
    /// One subfolder at the current level.
    public struct Folder: Equatable, Hashable, Identifiable, Sendable {
        /// The path inside the shelf, such as `Performing Arts/Akhnaten (Met Opera, 2019)`.
        public let path: String
        /// The last path component.
        public let name: String
        /// The titles anywhere under this folder.
        public let titleCount: Int

        public var id: String { path }

        public init(path: String, name: String, titleCount: Int) {
            self.path = path
            self.name = name
            self.titleCount = titleCount
        }
    }

    /// What one level of a shelf shows: its subfolders, sorted by name the way Finder sorts them, and the
    /// titles that sit at this level, in the input order.
    public struct Listing<Item> {
        public let folders: [Folder]
        public let items: [Item]
    }

    /// The folders between the shelf folder and the title. The last path component is the title: the file
    /// of a movie or a video, the folder of a show. `Music/Performing Arts/Akhnaten/Act 1.mkv` gives
    /// `["Performing Arts", "Akhnaten"]`. `Documentaries/Planet Earth (2006)` (a show) gives `[]`.
    public static func folders(relativePath: String) -> [String] {
        let parts = relativePath.split(separator: "/").map(String.init)
        guard parts.count > 2 else { return [] }
        return Array(parts[1..<(parts.count - 1)])
    }

    /// The listing of one level. `path` is the folder inside the shelf, "" for the shelf root.
    ///
    /// A folder that holds exactly one title and no subfolder shows as that title, so a movie in its own
    /// folder (`Deep Dives/Heat (1995)/Heat (1995).mkv`) stays one tap away.
    public static func listing<Item>(
        _ items: [Item], at path: String, folders folderOf: (Item) -> [String]
    ) -> Listing<Item> {
        let current = path.split(separator: "/").map(String.init)
        var direct: [(index: Int, item: Item)] = []
        var order: [String] = []
        var grouped: [String: [(index: Int, item: Item, depth: Int)]] = [:]
        for (index, item) in items.enumerated() {
            let parts = folderOf(item)
            guard parts.count >= current.count, Array(parts.prefix(current.count)) == current else { continue }
            guard parts.count > current.count else {
                direct.append((index, item))
                continue
            }
            let name = parts[current.count]
            if grouped[name] == nil { order.append(name) }
            grouped[name, default: []].append((index, item, parts.count - current.count))
        }
        var folders: [Folder] = []
        for name in order {
            let members = grouped[name] ?? []
            if members.count == 1, members[0].depth == 1 {
                direct.append((members[0].index, members[0].item))
                continue
            }
            folders.append(Folder(path: (current + [name]).joined(separator: "/"), name: name, titleCount: members.count))
        }
        folders.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        // The titles keep the caller's order, also a title that a one-title folder gave back.
        direct.sort { $0.index < $1.index }
        return Listing(folders: folders, items: direct.map(\.item))
    }

    /// True when a shelf browses its folders. The YouTube shelf keeps one section per channel, because Cargo
    /// writes its folders (one per channel) and a channel is not a place to open.
    public static func browses(_ shelf: CargoShelf) -> Bool {
        shelf.id != CargoShelf.youtubeID
    }

    /// "Performing Arts › Akhnaten" for a heading, or nil at the shelf root.
    public static func trail(_ path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        return parts.isEmpty ? nil : parts.joined(separator: " › ")
    }

    /// The path one level up, "" at the top.
    public static func parent(of path: String) -> String {
        let parts = path.split(separator: "/").map(String.init)
        return parts.dropLast().joined(separator: "/")
    }
}

extension CargoRemoteLibraryItem {
    /// The folders between the shelf folder and this title. See `CargoShelfFolders.folders(relativePath:)`.
    public var shelfFolders: [String] { CargoShelfFolders.folders(relativePath: relativePath) }
}
