import CargoRemoteKit
import Foundation

// SponsorBlock on the resident (#308). The resident asks the hash-prefix endpoint, keeps the answer per video,
// and serves the segments with the video: in the playback session (Play now and library playback), and in a
// sidecar beside a downloaded video. The rules of the request and the answer live in `CargoSponsorBlock`.

/// The file beside a downloaded video: `<name>.sponsorblock.json`. Downloads keep the full file. This file only
/// lists the segments, so a later play needs no network.
struct CargoSponsorSidecar: Codable, Equatable, Sendable {
    static let suffix = ".sponsorblock.json"

    var videoID: String
    var fetchedAt: Date
    var segments: [CargoSkipSegment]

    static func url(forVideoAt videoURL: URL) -> URL {
        videoURL.deletingLastPathComponent()
            .appendingPathComponent(videoURL.deletingPathExtension().lastPathComponent + suffix)
    }

    static func read(at url: URL, videoID: String) -> CargoSponsorSidecar? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let sidecar = try? decoder.decode(CargoSponsorSidecar.self, from: data), sidecar.videoID == videoID else { return nil }
        return sidecar
    }

    func write(to url: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(self) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

/// Fetches and caches the segments of a video. A failed request is not cached, so the next play tries again.
actor CargoSponsorBlockClient {
    static let shared = CargoSponsorBlockClient()
    static let cacheLifetime: TimeInterval = 24 * 60 * 60

    private var cache: [String: (date: Date, segments: [CargoSkipSegment])] = [:]
    private let load: @Sendable (URL) async -> (Data, Int)?
    private let now: @Sendable () -> Date

    init(
        load: @escaping @Sendable (URL) async -> (Data, Int)? = { url in
            var request = URLRequest(url: url, timeoutInterval: 5)
            request.setValue("Cargo", forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  let status = (response as? HTTPURLResponse)?.statusCode else { return nil }
            return (data, status)
        },
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.load = load
        self.now = now
    }

    /// The segments, or nil when the service did not answer. A video with none gives an empty list.
    func segments(videoID: String) async -> [CargoSkipSegment]? {
        if let held = cache[videoID], now().timeIntervalSince(held.date) < Self.cacheLifetime { return held.segments }
        guard CargoYouTubeLink.isValidID(videoID), let url = CargoSponsorBlock.requestURL(videoID: videoID),
              let (data, status) = await load(url) else { return nil }
        let segments: [CargoSkipSegment]
        switch status {
        case 200: segments = CargoSponsorBlock.segments(from: data, videoID: videoID)
        case 404: segments = []
        default: return nil
        }
        cache[videoID] = (now(), segments)
        return segments
    }
}

extension CargoCoordinator {
    /// The segments that a player skips for one video. Empty while the setting is off. For a downloaded video
    /// the sidecar answers first, and a fetch writes the sidecar.
    func sponsorSegments(videoID: String, videoFile: URL?) async -> [CargoSkipSegment] {
        guard state.settings.youtubeSkipSponsors else { return [] }
        let sidecarURL = videoFile.map { CargoSponsorSidecar.url(forVideoAt: $0) }
        if let sidecarURL, let held = CargoSponsorSidecar.read(at: sidecarURL, videoID: videoID),
           Date().timeIntervalSince(held.fetchedAt) < CargoSponsorBlockClient.cacheLifetime * 30 {
            return held.segments
        }
        guard let segments = await CargoSponsorBlockClient.shared.segments(videoID: videoID) else { return [] }
        if let sidecarURL {
            CargoSponsorSidecar(videoID: videoID, fetchedAt: Date(), segments: segments).write(to: sidecarURL)
        }
        return segments
    }
}
