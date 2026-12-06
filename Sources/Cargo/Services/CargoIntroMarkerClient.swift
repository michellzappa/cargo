import CargoRemoteKit
import Foundation

// Skip Intro markers on the resident (#334), the way Infuse does it. Cargo asks TheIntroDB.org and IntroDB.app
// when a playback session starts, keeps each answer 30 days per movie or episode, and asks again at the next
// play while a title has no markers. The rules of the requests and the answers live in `CargoIntroMarkers`.

/// What one title or episode is, for a marker lookup.
struct CargoMarkerQuery: Sendable, Equatable {
    var tmdbID: Int?
    var imdbID: String?
    var season: Int?
    var episode: Int?

    var cacheKey: String? {
        CargoIntroMarkers.cacheKey(tmdbID: tmdbID, imdbID: imdbID, season: season, episode: episode)
    }
}

/// Fetches and caches the answers of the two marker services. A failed request and an empty answer are not
/// cached, so the next play asks again.
actor CargoIntroMarkerClient {
    static let shared = CargoIntroMarkerClient()

    private var entries: [String: CargoMarkerCacheEntry] = [:]
    private var loaded = false
    private let fileURL: URL
    private let load: @Sendable (URL) async -> (Data, Int)?
    private let now: @Sendable () -> Date

    init(
        fileURL: URL = CargoIntroMarkerClient.defaultFileURL,
        load: @escaping @Sendable (URL) async -> (Data, Int)? = { url in
            var request = URLRequest(url: url, timeoutInterval: 4)
            request.setValue("Cargo", forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  let status = (response as? HTTPURLResponse)?.statusCode else { return nil }
            return (data, status)
        },
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.fileURL = fileURL
        self.load = load
        self.now = now
    }

    static var defaultFileURL: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("Cargo", isDirectory: true).appendingPathComponent("intro-markers.json")
    }

    struct Result: Sendable {
        var entry: CargoMarkerCacheEntry?
        var fromCache: Bool
    }

    /// The answers for one title or episode. `entry` is nil when the query has no usable ID or neither service answered.
    func lookup(_ query: CargoMarkerQuery, durationSeconds: Double?, bypassCache: Bool = false) async -> Result {
        guard let key = query.cacheKey else { return Result(entry: nil, fromCache: false) }
        loadIfNeeded()
        if !bypassCache, let held = entries[key], held.isFresh(now: now()), held.hasMarkers {
            return Result(entry: held, fromCache: true)
        }
        let tidbURL = CargoIntroMarkers.theIntroDBURL(
            tmdbID: query.tmdbID, imdbID: query.imdbID, season: query.season, episode: query.episode,
            durationSeconds: durationSeconds
        )
        let idbURL = CargoIntroMarkers.introDBURL(imdbID: query.imdbID, season: query.season, episode: query.episode)
        async let tidb = body(tidbURL)
        async let idb = body(idbURL)
        let entry = CargoMarkerCacheEntry(key: key, fetchedAt: now(), theIntroDB: await tidb, introDB: await idb)
        if entry.hasMarkers {
            entries[key] = entry
            save()
        }
        return Result(entry: entry, fromCache: false)
    }

    /// The answer text on 200, else nil (404 means no markers, anything else is a failure).
    private func body(_ url: URL?) async -> String? {
        guard let url, let (data, status) = await load(url), status == 200 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: fileURL),
              let saved = try? decoder.decode([String: CargoMarkerCacheEntry].self, from: data) else { return }
        entries = saved.filter { $0.value.isFresh(now: now()) }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? encoder.encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

/// Reads the chapter list of a file with ffprobe.
enum CargoChapterReader {
    static func chapters(of fileURL: URL) async -> [CargoIntroMarkers.Chapter] {
        guard let ffprobe = TheaterMediaEngine.ffprobePath() else { return [] }
        return await Task.detached(priority: .utility) {
            let process = Process()
            let stdout = Pipe()
            process.executableURL = URL(fileURLWithPath: ffprobe)
            process.arguments = ["-v", "quiet", "-print_format", "json", "-show_chapters", fileURL.path]
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return [] }
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return [] }
            return CargoIntroMarkers.chapters(fromFFProbe: data)
        }.value
    }
}

extension CargoCoordinator {
    /// The marker query of a library title or one of its episodes, from the TMDB match of the Library item.
    func markerQuery(itemID: String, season: Int?, episode: Int?) -> CargoMarkerQuery? {
        guard let metadata = state.metadata[itemID] else { return nil }
        return CargoMarkerQuery(tmdbID: metadata.tmdbID, imdbID: metadata.imdbID, season: season, episode: episode)
    }

    /// The markers of one file: embedded chapters win per kind, then TheIntroDB, then IntroDB. A segment that
    /// ends after the file is dropped.
    func introMarkers(for target: CargoRemotePlaybackTarget, durationSeconds: Double?) async -> [CargoSkipSegment] {
        await markersReport(for: target, durationSeconds: durationSeconds).served
    }

    /// The same lookup with every source shown (`cargoctl markers`). `fresh` skips the 30-day cache.
    func markersReport(for target: CargoRemotePlaybackTarget, durationSeconds: Double?, fresh: Bool = false) async -> CargoMarkersReport {
        var report = CargoMarkersReport(
            libraryItemID: target.libraryItemID, season: target.season, episode: target.episode,
            durationSeconds: durationSeconds
        )
        // Movies and episodes only. A downloaded YouTube video has its own chapters and SponsorBlock.
        guard state.libraryItems.first(where: { $0.id == target.libraryItemID })?.kind != .video else {
            report.note = "A downloaded video has no intro markers."
            return report
        }
        report.chapters = CargoIntroMarkers.chapterSegments(
            await CargoChapterReader.chapters(of: target.fileURL), duration: durationSeconds
        )
        if let query = markerQuery(itemID: target.libraryItemID, season: target.season, episode: target.episode) {
            report.tmdbID = query.tmdbID
            report.imdbID = query.imdbID
            report.cacheKey = query.cacheKey
            let result = await CargoIntroMarkerClient.shared.lookup(query, durationSeconds: durationSeconds, bypassCache: fresh)
            report.fromCache = result.fromCache
            if let entry = result.entry {
                report.theIntroDB = entry.theIntroDB.map { CargoIntroMarkers.parseTheIntroDB(Data($0.utf8), duration: durationSeconds) } ?? []
                report.introDB = entry.introDB.map { CargoIntroMarkers.parseIntroDB(Data($0.utf8), duration: durationSeconds) } ?? []
            }
            if report.cacheKey == nil { report.note = "This title has no TMDB or IMDb ID." }
        } else {
            report.note = "This title has no TMDB match, so the services cannot be asked."
        }
        report.served = CargoIntroMarkers.preferring(
            report.chapters, over: CargoIntroMarkers.preferring(report.theIntroDB, over: report.introDB)
        )
        return report
    }
}
