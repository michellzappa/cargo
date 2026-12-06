import Foundation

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
