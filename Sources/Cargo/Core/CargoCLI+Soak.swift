import CargoRemoteKit
import Foundation

/// `cargoctl playback soak` (cargo#196). The soak plays as a screen: it opens a
/// session through `/v1/playback/sessions` and fetches the stream URLs with no
/// token, the way AVPlayer does. The rules (sample, schedule, summary) live in
/// `CargoPlaybackSoak` in CargoRemoteKit.
extension CargoCLI {
    private struct SoakTarget {
        let libraryItemID: String
        let title: String
        let season: Int?
        let episode: Int?
        let plannedMode: String?
    }

    /// `playback soak [<library-id> ...] [--capabilities appletv|iphone|legacy] [--paced <seconds>]
    /// [--season <n> --episode <n>] [--player]`.
    static func soak(_ arguments: [String]) async throws -> Any {
        var ids: [String] = []
        var client = CargoPlaybackSoak.Client.appletv
        var paced = CargoPlaybackSoak.defaultPacedSeconds
        var season: Int?
        var episode: Int?
        var player = false
        var rest = arguments[...]
        let usage = "Use cargoctl playback soak [<library-id> ...] [--capabilities appletv|iphone|legacy] [--paced <seconds>] [--season <n> --episode <n>] [--player]."
        while let argument = rest.popFirst() {
            switch argument {
            case "--capabilities":
                guard let value = rest.popFirst().flatMap(CargoPlaybackSoak.Client.init(rawValue:)) else {
                    throw Failure(message: usage)
                }
                client = value
            case "--paced":
                guard let value = rest.popFirst().flatMap(Double.init), (0...3600).contains(value) else {
                    throw Failure(message: "--paced takes 0 to 3600 seconds.")
                }
                paced = value
            case "--player":
                player = true
            case "--season", "--episode":
                guard let value = rest.popFirst().flatMap(Int.init) else { throw Failure(message: "\(argument) needs a number.") }
                if argument == "--season" { season = value } else { episode = value }
            default:
                guard !argument.hasPrefix("--") else { throw Failure(message: usage) }
                ids.append(argument)
            }
        }
        guard (season == nil) == (episode == nil), season == nil || ids.count == 1 else {
            throw Failure(message: "--season and --episode go together, with one library ID.")
        }
        if let playing = try await playingStreams(except: []).first {
            throw Failure(message: "\(playing) is playing. The soak runs only while no screen plays. Try again when it ends.")
        }

        let snapshot = try await typedSnapshot()
        var targets: [SoakTarget] = []
        var missing: [String] = []
        if ids.isEmpty {
            let candidates = await soakSample(library: snapshot.library, client: client)
            let picked = CargoPlaybackSoak.pick(candidates, modes: client.sampleModes)
            missing = client.sampleModes.filter { mode in !picked.contains { $0.mode == mode } }
            targets = picked.map {
                SoakTarget(libraryItemID: $0.libraryItemID, title: $0.title, season: nil, episode: nil, plannedMode: $0.mode)
            }
        } else {
            for id in ids {
                guard let item = snapshot.library.first(where: { $0.id == id }) else {
                    throw Failure(message: "No library title has the ID \(id). Use cargoctl library find <text>.")
                }
                var title = item.year.map { "\(item.title) (\($0))" } ?? item.title
                if let season, let episode { title += " · \(CargoEpisodeCode.text(season: season, episode: episode))" }
                targets.append(SoakTarget(libraryItemID: id, title: title, season: season, episode: episode, plannedMode: nil))
            }
        }

        let http = SoakHTTP()
        defer { http.close() }
        var items: [CargoPlaybackSoak.ItemResult] = []
        var stopped: String?
        for target in targets {
            if let playing = try await playingStreams(except: http.sessionIDs).first {
                stopped = "\(playing) started to play"
                break
            }
            let item = try await soakItem(target, client: client, paced: paced, player: player, http: http)
            items.append(item)
            if let reason = item.stopped, reason.hasSuffix("started to play") {
                stopped = reason
                break
            }
        }
        let report = CargoPlaybackSoak.Report(
            generatedAt: Date(), client: client, pacedSeconds: paced, items: items, missingModes: missing, stopped: stopped
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try JSONSerialization.jsonObject(with: encoder.encode(report))
    }

    /// Probes Library movies and videos, newest first, until every wanted mode
    /// has a title or `maxProbes` files are probed. The probe reads the file
    /// here: the resident does not take part.
    private static func soakSample(
        library: [CargoRemoteLibraryItem], client: CargoPlaybackSoak.Client
    ) async -> [CargoPlaybackSoak.Candidate] {
        guard let root = libraryRootURL() else { return [] }
        let ffmpeg = TheaterMediaEngine.ffmpegPath() != nil
        var candidates: [CargoPlaybackSoak.Candidate] = []
        var probes = 0
        let files = library
            .filter { $0.kind != .show && !URL(fileURLWithPath: $0.relativePath).pathExtension.isEmpty }
            .sorted { $0.addedAt > $1.addedAt }
        for item in files where probes < CargoPlaybackSoak.maxProbes {
            let url = root.appendingPathComponent(item.relativePath)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            probes += 1
            let probe = await TheaterMediaEngine.shared.probe(fileURL: url)
            let facts = probe.mediaFacts(pathExtension: url.pathExtension)
            guard let plan = CargoStreamPlan.decide(
                facts, capabilities: client.capabilities,
                hasSidecarSubtitles: !TheaterMediaEngine.discoverSidecarSubtitles(for: url).isEmpty,
                ffmpegAvailable: ffmpeg
            ) else {
                continue
            }
            let mode = CargoPlaybackSoak.modeName(plan.video)
            guard !candidates.contains(where: { $0.mode == mode }) else { continue }
            let title = item.year.map { "\(item.title) (\($0))" } ?? item.title
            candidates.append(.init(libraryItemID: item.id, title: title, mode: mode))
            if CargoPlaybackSoak.covers(candidates, modes: client.sampleModes) { break }
        }
        return candidates
    }

    /// Streams that are not one of this soak's sessions: "Apple TV: The Killer (2023)".
    /// A soak stream stays in the list for 15 s after its session ends.
    private static func playingStreams(except sessionIDs: Set<String>) async throws -> [String] {
        let diagnostics = try await residentData(path: "/v1/diagnostics/streams") as? [String: Any]
        let streams = diagnostics?["streams"] as? [[String: Any]] ?? []
        return streams.compactMap { stream in
            let info = stream["info"] as? [String: Any] ?? [:]
            guard !sessionIDs.contains(stream["id"] as? String ?? ""), info["isSoak"] as? Bool != true else { return nil }
            return "\(info["client"] as? String ?? "A screen"): \(info["title"] as? String ?? "a title")"
        }
    }

    /// The mode the resident uses for a session, from its stream list.
    private static func residentMode(sessionID: String) async -> String? {
        guard let diagnostics = try? await residentData(path: "/v1/diagnostics/streams") as? [String: Any],
              let streams = diagnostics["streams"] as? [[String: Any]],
              let stream = streams.first(where: { $0["id"] as? String == sessionID }),
              let plan = (stream["info"] as? [String: Any])?["plan"] as? String else { return nil }
        return CargoPlaybackSoak.modeName(fromPlan: plan)
    }

    private static func soakItem(
        _ target: SoakTarget, client: CargoPlaybackSoak.Client, paced: Double, player: Bool, http: SoakHTTP
    ) async throws -> CargoPlaybackSoak.ItemResult {
        var fetches: [CargoPlaybackSoak.Fetch] = []
        let make = { (mode: String?, duration: Double?, stopped: String?, fetches: [CargoPlaybackSoak.Fetch]) in
            CargoPlaybackSoak.ItemResult(
                libraryItemID: target.libraryItemID, title: target.title, plannedMode: target.plannedMode,
                mode: mode, durationSeconds: duration, fetches: fetches, stopped: stopped
            )
        }
        func result(mode: String?, duration: Double?, stopped: String?) -> CargoPlaybackSoak.ItemResult {
            make(mode, duration, stopped, fetches)
        }

        guard let token = KeychainStore().readLocalCLIToken(), !token.isEmpty else {
            throw Failure(message: "Could not read the CLI token from Keychain. Open Cargo once, then retry.")
        }
        let body = try encodedBody(CargoRemotePlaybackSessionRequest(
            libraryItemID: target.libraryItemID, season: target.season, episode: target.episode,
            capabilities: client.capabilities
        ))
        let open = await http.fetch(
            path: "/v1/playback/sessions", method: "POST", body: body,
            headers: ["Authorization": "Bearer \(token)", "Content-Type": "application/json", CargoPlaybackSoak.headerName: "1"],
            timeout: 300
        )
        fetches.append(open.fetch(phase: .open, resource: "sessions"))
        guard !open.fetch(phase: .open, resource: "").failed,
              let envelope = try? JSONSerialization.jsonObject(with: open.data) as? [String: Any],
              envelope["ok"] as? Bool == true, let data = envelope["data"],
              let session = try? decoded(CargoRemotePlaybackSession.self, from: data) else {
            let message = ((try? JSONSerialization.jsonObject(with: open.data)) as? [String: Any])
                .flatMap { $0["error"] as? [String: Any] }?["message"] as? String
            return result(mode: nil, duration: nil, stopped: message ?? "The resident did not open a session.")
        }
        http.noteSession(session.id)
        var item = await soakSession(session, fetches: fetches, paced: paced, http: http, make: make)
        // The same session, so the check has no effect on progress or history.
        if player, item.stopped == nil, let url = SoakHTTP.url(path: session.playbackURL) {
            item = CargoPlaybackSoak.ItemResult(
                libraryItemID: item.libraryItemID, title: item.title, plannedMode: item.plannedMode,
                mode: item.mode, durationSeconds: item.durationSeconds, fetches: item.fetches, stopped: nil,
                player: await CargoApplePlayerCheck.run(url: url)
            )
        }
        let revoke = try encodedBody(CargoRemotePlaybackSessionRevocation(id: session.id))
        _ = try? await residentData(path: "/v1/playback/sessions/revoke", method: "POST", body: revoke)
        return item
    }

    /// Fetches the playlists and the schedule of one open session.
    private static func soakSession(
        _ session: CargoRemotePlaybackSession, fetches opened: [CargoPlaybackSoak.Fetch], paced: Double, http: SoakHTTP,
        make: (String?, Double?, String?, [CargoPlaybackSoak.Fetch]) -> CargoPlaybackSoak.ItemResult
    ) async -> CargoPlaybackSoak.ItemResult {
        var fetches = opened
        func result(mode: String?, duration: Double?, stopped: String?) -> CargoPlaybackSoak.ItemResult {
            make(mode, duration, stopped, fetches)
        }
        // The playlists (HLS) or the first two bytes (direct), then the schedule.
        var steps: [CargoPlaybackSoak.Step]
        if session.mode == .hls {
            let master = await http.fetch(path: session.playbackURL)
            fetches.append(master.fetch(phase: .start, resource: "master.m3u8"))
            guard let variant = CargoPlaybackSoak.Playlist.parse(master.text).variants.first else {
                return result(mode: await residentMode(sessionID: session.id), duration: session.durationSeconds, stopped: "No variant playlist.")
            }
            let media = await http.fetch(path: variant)
            fetches.append(media.fetch(phase: .start, resource: CargoPlaybackSoak.resourceName(path: variant, range: nil)))
            let playlist = CargoPlaybackSoak.Playlist.parse(media.text)
            guard !playlist.segments.isEmpty else {
                return result(mode: await residentMode(sessionID: session.id), duration: session.durationSeconds, stopped: "The playlist has no segments.")
            }
            steps = CargoPlaybackSoak.hlsSteps(playlist, pacedSeconds: paced)
        } else {
            let first = await http.fetch(path: session.playbackURL, range: 0...1)
            fetches.append(first.fetch(phase: .start, resource: "bytes 0-1"))
            guard let size = first.totalBytes else {
                return result(mode: await residentMode(sessionID: session.id), duration: session.durationSeconds, stopped: "The file answer has no size.")
            }
            steps = Array(CargoPlaybackSoak.directSteps(
                path: session.playbackURL, fileSize: size, durationSeconds: session.durationSeconds, pacedSeconds: paced
            ).dropFirst())
        }
        let mode = await residentMode(sessionID: session.id)

        var phase: CargoPlaybackSoak.Phase = .start
        var phaseStart = Date()
        var lastCheck = Date()
        for step in steps {
            if step.phase != phase {
                phase = step.phase
                phaseStart = Date()
            }
            let wait = phaseStart.addingTimeInterval(step.at).timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            if Date().timeIntervalSince(lastCheck) >= 5 {
                lastCheck = Date()
                if let playing = try? await playingStreams(except: http.sessionIDs).first {
                    return result(mode: mode, duration: session.durationSeconds, stopped: "\(playing) started to play")
                }
            }
            let answer = await http.fetch(path: step.path, range: step.range)
            fetches.append(answer.fetch(phase: step.phase, resource: CargoPlaybackSoak.resourceName(path: step.path, range: step.range)))
        }
        return result(mode: mode, duration: session.durationSeconds, stopped: nil)
    }
}

/// One request at a time to the resident on this Mac, with the time to the
/// answer headers and to the last byte. Stream URLs go without a token, as
/// AVPlayer sends them.
private final class SoakHTTP: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    struct Answer {
        var status: Int?
        var data = Data()
        var contentRange: String?
        var firstByte: Double?
        var lastByte: Double?
        var error: String?

        var text: String { String(decoding: data, as: UTF8.self) }

        /// The file size from `Content-Range: bytes 0-1/<size>`.
        var totalBytes: Int64? {
            contentRange?.split(separator: "/").last.flatMap { Int64($0) }
        }

        func fetch(phase: CargoPlaybackSoak.Phase, resource: String) -> CargoPlaybackSoak.Fetch {
            CargoPlaybackSoak.Fetch(
                phase: phase, resource: resource, status: status, bytes: Int64(data.count),
                firstByteSeconds: firstByte, lastByteSeconds: lastByte, error: error
            )
        }
    }

    private let lock = NSLock()
    private var opened: Set<String> = []
    private var answer = Answer()
    private var started = DispatchTime.now()
    private var continuation: CheckedContinuation<Answer, Never>?
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpMaximumConnectionsPerHost = 1
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    func fetch(
        path: String, method: String = "GET", body: Data? = nil, range: ClosedRange<Int64>? = nil,
        headers: [String: String] = [:], timeout: TimeInterval = 60
    ) async -> Answer {
        guard let url = Self.url(path: path) else {
            return Answer(error: "Bad path \(path)")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = timeout
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let range { request.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range") }
        return await withCheckedContinuation { continuation in
            lock.withLock {
                answer = Answer()
                started = .now()
                self.continuation = continuation
            }
            session.dataTask(with: request).resume()
        }
    }

    static func url(path: String) -> URL? {
        URL(string: "http://127.0.0.1:\(CargoHTTPServer.Configuration.defaultPort)\(path)")
    }

    func close() { session.finishTasksAndInvalidate() }

    /// The playback sessions this soak opened.
    var sessionIDs: Set<String> { lock.withLock { opened } }
    func noteSession(_ id: String) { lock.withLock { _ = opened.insert(id) } }

    private func elapsed() -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000_000
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        lock.withLock {
            answer.firstByte = elapsed()
            let http = response as? HTTPURLResponse
            answer.status = http?.statusCode
            answer.contentRange = http?.value(forHTTPHeaderField: "Content-Range")
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock { answer.data.append(data) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (finished, waiting) = lock.withLock { () -> (Answer, CheckedContinuation<Answer, Never>?) in
            answer.lastByte = elapsed()
            if let error { answer.error = error.localizedDescription }
            defer { continuation = nil }
            return (answer, continuation)
        }
        waiting?.resume(returning: finished)
    }
}
