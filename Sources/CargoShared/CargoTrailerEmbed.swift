import Foundation

enum CargoTrailerEmbed {
    static func playbackRequest(for source: URL, bundleID: String?) -> URLRequest? {
        guard let source = URLComponents(url: source, resolvingAgainstBaseURL: false),
              source.scheme?.lowercased() == "https",
              let host = source.host?.lowercased() else { return nil }
        let paths = source.path.split(separator: "/")
        let videoID: String?
        switch host {
        case "youtube.com", "www.youtube.com":
            if source.path == "/watch" {
                videoID = source.queryItems?.first(where: { $0.name == "v" })?.value
            } else if paths.count == 2, paths.first == "embed" {
                videoID = paths.last.map(String.init)
            } else {
                return nil
            }
        case "youtu.be":
            videoID = paths.count == 1 ? paths.first.map(String.init) : nil
        default:
            return nil
        }
        guard let videoID, !videoID.isEmpty,
              videoID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }),
              let playerURL = URL(string: "https://www.youtube.com/embed/\(videoID)?autoplay=1&playsinline=1") else {
            return nil
        }
        var request = URLRequest(url: playerURL)
        if let bundleID {
            request.setValue("https://\(bundleID.lowercased())", forHTTPHeaderField: "Referer")
        }
        return request
    }
}
