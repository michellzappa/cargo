import Foundation

/// Subtitle files that sit beside a video in `_Inbox`. They move and take the new name
/// of the video when Cargo organizes it (ADR 0004, "_Inbox handoff contract").
///
/// A sidecar is `<video stem>.srt`, `<video stem>.vtt`, or `<video stem>.<tags>.srt|vtt`
/// where `<tags>` is one or two short labels such as `en`, `pt-BR` or `en.forced`.
enum InboxSidecars {
    static let extensions: Set<String> = ["srt", "vtt"]
    /// One label: letters, digits and hyphens, at most 12 characters (`pt-BR`, `forced`, `sdh`).
    private static let maximumLabelLength = 12
    private static let maximumLabels = 2

    /// The sidecar suffix after the video stem, such as `.en.srt`. Nil when `fileName` is not a
    /// subtitle sidecar of a video whose stem is `videoStem`. The stem match ignores case.
    static func suffix(of fileName: String, videoStem: String) -> String? {
        let prefix = videoStem + "."
        guard fileName.count > prefix.count,
              fileName.lowercased().hasPrefix(prefix.lowercased()) else { return nil }
        let rest = String(fileName.dropFirst(prefix.count))
        var labels = rest.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard let last = labels.popLast(), extensions.contains(last.lowercased()) else { return nil }
        guard labels.count <= maximumLabels else { return nil }
        for label in labels {
            guard !label.isEmpty, label.count <= maximumLabelLength,
                  label.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { return nil }
        }
        return "." + rest
    }

    /// The sidecars among `siblings` (file names in the video's folder), each with its suffix.
    /// A name that also belongs to another video of the same folder with a longer stem
    /// (`Show S01E01.mkv` and `Show S01E01 Extended.mkv`) goes to the longer stem only.
    static func sidecars(
        among siblings: [String], videoStem: String, otherVideoStems: [String] = []
    ) -> [(fileName: String, suffix: String)] {
        siblings.compactMap { name -> (fileName: String, suffix: String)? in
            guard let found = Self.suffix(of: name, videoStem: videoStem) else { return nil }
            let claimedByLonger = otherVideoStems.contains { other in
                other.count > videoStem.count && Self.suffix(of: name, videoStem: other) != nil
            }
            if claimedByLonger { return nil }
            return (fileName: name, suffix: found)
        }
        .sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
    }

    /// The file name a sidecar takes beside the organized video.
    static func destinationName(suffix: String, videoDestinationName: String) -> String {
        let stem = (videoDestinationName as NSString).deletingPathExtension
        return stem + suffix
    }

    /// Moves the sidecars of `video` (still at its old place) beside `destination`. Returns the
    /// new URLs. Call it after the video moved, with the old URL: the old folder still holds
    /// the sidecars. A sidecar that cannot move, or whose target exists, stays where it is.
    @discardableResult
    static func move(
        sidecarsOf video: URL, to destination: URL, fileManager: FileManager = .default
    ) -> [URL] {
        let folder = video.deletingLastPathComponent()
        let stem = video.deletingPathExtension().lastPathComponent
        let siblings = (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []
        let otherStems = siblings
            .filter { $0 != video.lastPathComponent && LibraryOrganizer.isMediaFile(named: $0) }
            .map { ($0 as NSString).deletingPathExtension }
        var moved: [URL] = []
        for sidecar in sidecars(among: siblings, videoStem: stem, otherVideoStems: otherStems) {
            let source = folder.appendingPathComponent(sidecar.fileName)
            let target = destination.deletingLastPathComponent().appendingPathComponent(
                destinationName(suffix: sidecar.suffix, videoDestinationName: destination.lastPathComponent)
            )
            guard !fileManager.fileExists(atPath: target.path),
                  (try? fileManager.moveItem(at: source, to: target)) != nil else { continue }
            moved.append(target)
        }
        return moved
    }
}
