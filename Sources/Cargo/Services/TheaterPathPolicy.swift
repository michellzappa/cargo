import Foundation

/// Decides which local files a Theater share may cover. A path is real only
/// after symlinks and `..` are resolved, so every check runs on the resolved path.
enum TheaterPathPolicy {
    /// The path with symlinks and `..` resolved. A path that does not exist still gets
    /// its existing parents resolved.
    static func resolved(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
    }

    /// True when `url` is `root` or sits below it. Compares whole path components,
    /// so `/lib2` is not inside `/lib`.
    static func isInside(_ url: URL, root: URL) -> Bool {
        let path = resolved(url).pathComponents
        let rootPath = resolved(root).pathComponents
        guard !rootPath.isEmpty, path.count >= rootPath.count else { return false }
        return Array(path.prefix(rootPath.count)) == rootPath
    }

    /// Returns the resolved URL when `url` sits inside one of `roots`. Throws otherwise.
    static func authorize(_ url: URL, allowedRoots: [URL]) throws -> URL {
        let real = resolved(url)
        guard allowedRoots.contains(where: { isInside(real, root: $0) }),
              // Cargo's own cache folder in the library is never shared.
              !real.pathComponents.contains(TheaterMediaEngine.libraryCacheFolderName) else {
            throw TheaterError.pathNotAllowed(url.path)
        }
        return real
    }
}
