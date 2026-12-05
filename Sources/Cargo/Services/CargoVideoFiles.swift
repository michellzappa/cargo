import CargoRemoteKit
import Foundation

/// The file that sits beside each downloaded YouTube video: `<name>.cargo-video.json`.
/// `LibraryIndex` reads it for the title, channel and length of a `video` library item.
struct CargoVideoSidecar: Codable, Equatable, Sendable {
    static let suffix = ".cargo-video.json"
    /// The longest description Cargo keeps.
    static let descriptionLimit = 2_000

    var videoID: String
    var title: String
    var channel: String
    var channelID: String?
    /// ISO date of the upload, `2009-10-25`.
    var uploadDate: String?
    var durationSeconds: Int?
    var description: String?

    init(
        videoID: String, title: String, channel: String, channelID: String? = nil, uploadDate: String? = nil,
        durationSeconds: Int? = nil, description: String? = nil
    ) {
        self.videoID = videoID
        self.title = title
        self.channel = channel
        self.channelID = channelID
        self.uploadDate = uploadDate
        self.durationSeconds = durationSeconds
        self.description = description.map { String($0.prefix(Self.descriptionLimit)) }
    }

    /// The JSON bytes of the file. Keys are sorted, so the file stays stable.
    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    static func read(at url: URL) -> CargoVideoSidecar? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CargoVideoSidecar.self, from: data)
    }

    /// The sidecar that belongs to a video file: same folder, same name, `.cargo-video.json`.
    static func url(forVideoAt videoURL: URL) -> URL {
        videoURL.deletingLastPathComponent()
            .appendingPathComponent(videoURL.deletingPathExtension().lastPathComponent + suffix)
    }
}

/// Where a downloaded video goes and how its files are named. Pure, so tests call it.
enum CargoVideoNaming {
    /// The longest name part (channel folder or title), in characters. A file name has 255 bytes at most, and
    /// the name also carries ` [id]` and the `.cargo-video.json` suffix.
    static let partLimit = 100

    /// A folder or file name part that is safe on the library volume. It uses the organizer's name cleaning
    /// (slash and colon become a hyphen, indexer prefix removed), then drops control characters and a leading dot.
    static func cleanPart(_ text: String, fallback: String) -> String {
        var value = text
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        value = String(String.UnicodeScalarView(value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
        value = LibraryOrganizer.safeFilename(value)
        while value.hasPrefix(".") { value.removeFirst() }
        if value.count > partLimit { value = String(value.prefix(partLimit)) }
        value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty || value == "untitled-download" ? fallback : value
    }

    /// `<Title> [<videoID>]`, the name of the video file without its extension.
    static func stem(title: String, videoID: String) -> String {
        "\(cleanPart(title, fallback: "Video")) [\(videoID)]"
    }

    /// `YouTube/<Channel>/<Title> [<videoID>].mp4`, relative to the library root.
    static func relativePath(folder: String, channel: String, title: String, videoID: String) -> String {
        [folder, cleanPart(channel, fallback: "Unknown channel"), stem(title: title, videoID: videoID) + ".mp4"]
            .joined(separator: "/")
    }

    /// The video ID in a name such as `Title [dQw4w9WgXcQ]`, or nil.
    static func videoID(inStem stem: String) -> String? {
        guard stem.hasSuffix("]"), let open = stem.lastIndex(of: "[") else { return nil }
        let id = String(stem[stem.index(after: open)..<stem.index(before: stem.endIndex)])
        return CargoYouTubeLink.isValidID(id) ? id : nil
    }

    /// The title part of `Title [id]`. A stem without an ID comes back whole.
    static func title(inStem stem: String) -> String {
        guard videoID(inStem: stem) != nil, let open = stem.lastIndex(of: "[") else { return stem }
        let title = stem[..<open].trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? stem : title
    }

    /// The public thumbnail link of a video. The resident has no route for local artwork, so the apps load this one.
    static func thumbnailURL(videoID: String) -> String {
        "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg"
    }

    /// `20091025` to `2009-10-25`. Nil for anything else.
    static func isoDate(fromYtDlp text: String?) -> String? {
        guard let text, text.utf8.count == 8, text.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
        return "\(text.prefix(4))-\(text.dropFirst(4).prefix(2))-\(text.suffix(2))"
    }
}
