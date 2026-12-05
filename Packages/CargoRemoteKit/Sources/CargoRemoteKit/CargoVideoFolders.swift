import Foundation

/// Videos on a shelf, grouped by the folder they sit in. For a downloaded YouTube video the folder is the
/// channel. For a local video (a yoga class on the Practice shelf) it is the folder that holds the file.
public enum CargoVideoFolders {
    /// Groups items by folder name, folders sorted by name the way Finder sorts them. Items keep their order
    /// inside a folder. One folder, or none, gives one group with no name, so a flat shelf shows no headers.
    public static func group<Item>(_ items: [Item], folder: (Item) -> String?) -> [(name: String?, items: [Item])] {
        var order: [String] = []
        var byFolder: [String: [Item]] = [:]
        for item in items {
            let name = folder(item) ?? ""
            if byFolder[name] == nil { order.append(name) }
            byFolder[name, default: []].append(item)
        }
        guard order.count > 1 else { return items.isEmpty ? [] : [(nil, items)] }
        return order
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { (name: $0.isEmpty ? nil : $0, items: byFolder[$0] ?? []) }
    }
}

/// Where the resident's API answers, so a relative artwork path (`/v1/library/thumbnails/...`) from the
/// snapshot becomes a full URL. Each client sets it when it connects.
public enum CargoResidentAddress {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stored: URL?

    public static var baseURL: URL? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    /// A full URL for an artwork string: absolute strings stay, a path resolves against the resident.
    public static func resolve(_ string: String?) -> URL? {
        guard let string, !string.isEmpty else { return nil }
        if string.hasPrefix("/") {
            guard let base = baseURL else { return nil }
            return URL(string: string, relativeTo: base)?.absoluteURL
        }
        return URL(string: string)
    }
}
