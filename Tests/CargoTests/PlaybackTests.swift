import CargoRemoteKit
import AVFoundation
import Foundation
import XCTest
@testable import Cargo

final class PlaybackTests: XCTestCase {
    @MainActor
    func testRevokeDeviceEndsItsPlaybackSessions() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoRevokeSessionTests-\(UUID().uuidString)", isDirectory: true)
        let library = directory.appendingPathComponent("Library", isDirectory: true)
        let movies = library.appendingPathComponent("Movies", isDirectory: true)
        try FileManager.default.createDirectory(at: movies, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let contents = Data("movie playback fixture".utf8)
        try contents.write(to: movies.appendingPathComponent("Fixture (2020).mp4"))

        let coordinator = CargoCoordinator(
            store: CargoStore(stateURL: directory.appendingPathComponent("state.json")),
            client: UnconfiguredPutIOClient(),
            chillClient: UnconfiguredChillClient()
        )
        coordinator.state.settings.libraryRootPath = library.path
        coordinator.state.libraryItems = [
            LibraryItem(
                id: "movie:fixture", kind: .movie, title: "Fixture", year: 2020,
                relativePath: "Movies/Fixture (2020).mp4", sizeBytes: Int64(contents.count), addedAt: Date(), episodes: [:]
            )
        ]
        let devices = CargoPairedDevices()
        let tv = devices.issue(name: "Living Room", platform: "tvOS", method: .screenCode)
        let phone = devices.issue(name: "Air", platform: "iOS", method: .screenCode)
        let store = CargoPlaybackSessionStore(mediaEngine: TheaterMediaEngine(cacheRoot: directory.appendingPathComponent("cache")))
        let router = CargoRemoteAPIRouter(
            controller: CargoRemoteController(coordinator: coordinator),
            token: "test-token",
            pairedDevices: devices,
            playbackSessions: store
        )
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        func start(token: String) async throws -> CargoRemotePlaybackSession {
            let response = await router.handle(CargoAPIRequest(
                method: "POST", uri: "/v1/playback/sessions",
                headers: ["authorization": "Bearer \(token)"],
                body: try JSONEncoder().encode(CargoRemotePlaybackSessionRequest(libraryItemID: "movie:fixture"))
            ))
            XCTAssertEqual(response.statusCode, 200)
            return try XCTUnwrap(decoder.decode(CargoAPIEnvelope<CargoRemotePlaybackSession>.self, from: response.body).data)
        }

        let tvSession = try await start(token: tv.token)
        let phoneSession = try await start(token: phone.token)
        let sharedSession = try await start(token: "test-token")

        devices.revoke(id: tv.device.id)
        for _ in 0..<50 where await store.record(for: tvSession.id) != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let tvRecord = await store.record(for: tvSession.id)
        let phoneRecord = await store.record(for: phoneSession.id)
        let sharedRecord = await store.record(for: sharedSession.id)
        XCTAssertNil(tvRecord)
        XCTAssertNotNil(phoneRecord)
        XCTAssertNotNil(sharedRecord)
    }

    @MainActor
    func testTVPlaybackStreamsSelectedEpisodeAndKeepsPerEpisodeProgress() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoTVPlaybackTests-\(UUID().uuidString)", isDirectory: true)
        let library = directory.appendingPathComponent("Library", isDirectory: true)
        let showFolder = library.appendingPathComponent("TV Shows/Fixture", isDirectory: true)
        try FileManager.default.createDirectory(at: showFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let contents = Data("episode playback fixture".utf8)
        try contents.write(to: showFolder.appendingPathComponent("Fixture S00E01.mp4"))
        try contents.write(to: showFolder.appendingPathComponent("Fixture S01E01.mp4"))

        let stateURL = directory.appendingPathComponent("state.json")
        let coordinator = CargoCoordinator(
            store: CargoStore(stateURL: stateURL),
            client: UnconfiguredPutIOClient(),
            chillClient: UnconfiguredChillClient()
        )
        coordinator.state.settings.libraryRootPath = library.path
        coordinator.state.libraryItems = [
            LibraryItem(
                id: "show:fixture", kind: .show, title: "Fixture", year: nil,
                relativePath: "TV Shows/Fixture", sizeBytes: Int64(contents.count * 2),
                addedAt: Date(), episodes: [0: [1], 1: [1]]
            )
        ]
        let router = CargoRemoteAPIRouter(
            controller: CargoRemoteController(coordinator: coordinator),
            token: "test-token",
            playbackSessions: CargoPlaybackSessionStore(mediaEngine: TheaterMediaEngine(cacheRoot: directory.appendingPathComponent("cache")))
        )
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        func start(season: Int, episode: Int) async throws -> CargoRemotePlaybackSession {
            let request = CargoRemotePlaybackSessionRequest(
                libraryItemID: "show:fixture", season: season, episode: episode
            )
            let response = await router.handle(CargoAPIRequest(
                method: "POST", uri: "/v1/playback/sessions",
                headers: ["authorization": "Bearer test-token"],
                body: try JSONEncoder().encode(request)
            ))
            XCTAssertEqual(response.statusCode, 200)
            return try XCTUnwrap(
                decoder.decode(CargoAPIEnvelope<CargoRemotePlaybackSession>.self, from: response.body).data
            )
        }

        func report(_ session: CargoRemotePlaybackSession, sequence: UInt64, position: Double) async throws {
            let update = CargoRemotePlaybackProgressUpdate(
                playbackSessionID: session.id, sequence: sequence, positionSeconds: position
            )
            let response = await router.handle(CargoAPIRequest(
                method: "POST", uri: "/v1/playback/progress",
                headers: ["authorization": "Bearer test-token"],
                body: try JSONEncoder().encode(update)
            ))
            XCTAssertEqual(response.statusCode, 200)
            let result = try XCTUnwrap(
                decoder.decode(CargoAPIEnvelope<CargoRemotePlaybackProgressUpdateResult>.self, from: response.body).data
            )
            XCTAssertTrue(result.accepted)
        }

        let special = try await start(season: 0, episode: 1)
        XCTAssertEqual(special.season, 0)
        XCTAssertEqual(special.episode, 1)
        XCTAssertTrue(special.title.contains("S0 E1"))
        try await report(special, sequence: 1, position: 12.5)

        let regular = try await start(season: 1, episode: 1)
        try await report(regular, sequence: 1, position: 7.25)

        // A soak of the same episode does not take the position from the screen (cargo#196).
        let soak = await router.handle(CargoAPIRequest(
            method: "POST", uri: "/v1/playback/sessions",
            headers: ["authorization": "Bearer test-token", CargoPlaybackSoak.headerName.lowercased(): "1"],
            body: try JSONEncoder().encode(
                CargoRemotePlaybackSessionRequest(libraryItemID: "show:fixture", season: 1, episode: 1)
            )
        ))
        XCTAssertEqual(soak.statusCode, 200)
        try await report(regular, sequence: 2, position: 7.25)

        let specialID = CargoRemotePlaybackProgress.episodeID(
            libraryItemID: "show:fixture", season: 0, episode: 1
        )
        let regularID = CargoRemotePlaybackProgress.episodeID(
            libraryItemID: "show:fixture", season: 1, episode: 1
        )
        XCTAssertEqual(specialID, "show:fixture:S00E01")
        XCTAssertEqual(regularID, "show:fixture:S01E01")
        let saved = CargoStore(stateURL: stateURL).snapshot().playbackProgress
        XCTAssertEqual(saved[specialID]?.positionSeconds, 12.5)
        XCTAssertEqual(saved[regularID]?.positionSeconds, 7.25)
    }

    func testAConversionWithNoRequestsStopsAndGoesOnAtTheNextOne() async throws {
        guard let ffmpeg = TheaterMediaEngine.ffmpegPath() else {
            throw XCTSkip("FFmpeg is required for the conversion fixture.")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoIdleConversionTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        func run(_ arguments: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: ffmpeg)
            process.arguments = ["-hide_banner", "-loglevel", "error"] + arguments
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0)
        }

        // A looped clip is long enough that the conversion still runs when the limit passes.
        let clip = directory.appendingPathComponent("Clip.mkv")
        let movie = directory.appendingPathComponent("Long.mkv")
        try run(["-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=24:duration=4", "-c:v", "mpeg4", clip.path])
        try run(["-stream_loop", "149", "-i", clip.path, "-c", "copy", movie.path])

        let engine = TheaterMediaEngine(cacheRoot: directory.appendingPathComponent("cache"), idleLimit: .seconds(1))
        let output = await engine.ensureHLSSession(token: "idle", videoURL: movie)
        XCTAssertNotNil(output)
        try await Task.sleep(for: .seconds(2))
        let idle = await engine.conversionState(token: "idle")
        XCTAssertEqual(idle, .suspended)

        _ = await engine.hlsFileURL(token: "idle", name: "playlist.m3u8")
        let asked = await engine.conversionState(token: "idle")
        XCTAssertEqual(asked, .running)

        await engine.cleanupSession(token: "idle")
        let ended = await engine.conversionState(token: "idle")
        XCTAssertEqual(ended, .none)
    }

    @MainActor
    func testNativeHLSAdvertisesAPlayableSubtitleRendition() async throws {
        guard let ffmpeg = TheaterMediaEngine.ffmpegPath() else {
            throw XCTSkip("FFmpeg is required for the native HLS fixture.")
        }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoPlaybackHLSTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let movie = directory.appendingPathComponent("Fixture.mkv")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = [
            "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc2=size=160x90:rate=24:duration=2",
            "-c:v", "libx264", movie.path
        ]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        try "1\n00:00:00,250 --> 00:00:01,750\nTest caption\n".write(
            to: directory.appendingPathComponent("Fixture.en.srt"), atomically: true, encoding: .utf8
        )

        let coordinator = CargoCoordinator(
            store: CargoStore(stateURL: directory.appendingPathComponent("state.json")),
            client: UnconfiguredPutIOClient(),
            chillClient: UnconfiguredChillClient()
        )
        coordinator.state.settings.libraryRootPath = directory.path
        coordinator.state.libraryItems = [
            LibraryItem(id: "fixture", kind: .movie, title: "Fixture", year: nil,
                        relativePath: movie.lastPathComponent, sizeBytes: 1, addedAt: Date(), episodes: [:])
        ]
        let router = CargoRemoteAPIRouter(
            controller: CargoRemoteController(coordinator: coordinator),
            token: "test-token",
            playbackSessions: CargoPlaybackSessionStore(mediaEngine: TheaterMediaEngine(cacheRoot: directory.appendingPathComponent("cache")))
        )

        func get(_ uri: String) async -> CargoAPIResponse {
            await router.handle(CargoAPIRequest(method: "GET", uri: uri, headers: [:], body: Data()))
        }

        func playlistEntry(in playlist: String) throws -> String {
            let entry = playlist.split(whereSeparator: \.isNewline).first { $0.hasPrefix("/v1/playback/stream/") }
            return String(try XCTUnwrap(entry))
        }

        let creation = await router.handle(CargoAPIRequest(
            method: "POST", uri: "/v1/playback/sessions", headers: ["authorization": "Bearer test-token"],
            body: Data(#"{"libraryItemID":"fixture"}"#.utf8)
        ))
        XCTAssertEqual(creation.statusCode, 200)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let playback = try XCTUnwrap(decoder.decode(CargoAPIEnvelope<CargoRemotePlaybackSession>.self, from: creation.body).data)
        XCTAssertEqual(playback.mode.rawValue, "hls")
        XCTAssertEqual(playback.subtitleTracks.count, 1)

        let master = await get(playback.playbackURL)
        XCTAssertEqual(master.statusCode, 200)
        let masterPlaylist = String(decoding: master.body, as: UTF8.self)
        let video = await get(try playlistEntry(in: masterPlaylist))
        let videoSegment = await get(try playlistEntry(in: String(decoding: video.body, as: UTF8.self)))
        XCTAssertEqual(videoSegment.statusCode, 200)
        XCTAssertNotNil(videoSegment.fileSlice)

        let rendition = try XCTUnwrap(masterPlaylist.components(separatedBy: "URI=\"").dropFirst().first)
        let subtitlePlaylistURL = try XCTUnwrap(rendition.split(separator: "\"").first.map(String.init))
        XCTAssertTrue(subtitlePlaylistURL.contains(".m3u8?"))
        let subtitlePlaylist = await get(subtitlePlaylistURL)
        XCTAssertEqual(subtitlePlaylist.statusCode, 200)
        let subtitle = await get(try playlistEntry(in: String(decoding: subtitlePlaylist.body, as: UTF8.self)))
        XCTAssertEqual(subtitle.statusCode, 200)
        let cues = String(decoding: subtitle.body, as: UTF8.self)
        XCTAssertTrue(cues.contains("X-TIMESTAMP-MAP="))
        XCTAssertTrue(cues.contains("Test caption"))

        let server = CargoHTTPServer(configuration: .init(host: "127.0.0.1", port: 0)) { request in
            await router.handle(request)
        }
        try server.start()
        defer { server.stop() }
        let port = try XCTUnwrap(server.localAddress?.port)
        let streamURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)\(playback.playbackURL)"))
        let asset = AVURLAsset(url: streamURL)
        let isPlayable = try await asset.load(.isPlayable)
        XCTAssertTrue(isPlayable)
        let subtitles = try await asset.loadMediaSelectionGroup(for: .legible)
        XCTAssertEqual(subtitles?.options.count, 1)

        let revocation = await router.handle(CargoAPIRequest(
            method: "POST", uri: "/v1/playback/sessions/revoke", headers: ["authorization": "Bearer test-token"],
            body: try JSONEncoder().encode(["id": playback.id])
        ))
        XCTAssertEqual(revocation.statusCode, 200)
    }

    @MainActor
    func testPrivatePlaybackStreamsRangesAndRevokesAccess() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CargoPlaybackTests-\(UUID().uuidString)", isDirectory: true)
        let library = directory.appendingPathComponent("Library", isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let contents = Data("abcdefghijklmnopqrstuvwxyz".utf8)
        try contents.write(to: library.appendingPathComponent("Fixture.mp4"))
        let outside = directory.appendingPathComponent("Outside.mp4")
        try contents.write(to: outside)
        try FileManager.default.createSymbolicLink(at: library.appendingPathComponent("Escape.mp4"), withDestinationURL: outside)
        let stateURL = directory.appendingPathComponent("state.json")
        let coordinator = CargoCoordinator(
            store: CargoStore(stateURL: stateURL),
            client: UnconfiguredPutIOClient(),
            chillClient: UnconfiguredChillClient()
        )
        coordinator.state.settings.libraryRootPath = library.path
        coordinator.state.libraryItems = [
            LibraryItem(id: "fixture", kind: .movie, title: "Fixture", year: nil,
                        relativePath: "Fixture.mp4", sizeBytes: Int64(contents.count), addedAt: Date(), episodes: [:]),
            LibraryItem(id: "escape", kind: .movie, title: "Escape", year: nil,
                        relativePath: "Escape.mp4", sizeBytes: Int64(contents.count), addedAt: Date(), episodes: [:])
        ]
        let router = CargoRemoteAPIRouter(
            controller: CargoRemoteController(coordinator: coordinator),
            token: "test-token",
            playbackSessions: CargoPlaybackSessionStore(mediaEngine: TheaterMediaEngine(cacheRoot: directory.appendingPathComponent("cache")))
        )
        let metrics = CargoStreamMetrics()
        let server = CargoHTTPServer(configuration: .init(host: "127.0.0.1", port: 0), streamMetrics: metrics) { request in
            await router.handle(request)
        }
        try server.start()
        defer { server.stop() }

        let port = try XCTUnwrap(server.localAddress?.port)
        let baseURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)"))

        func request(
            _ path: String, method: String = "GET", json: [String: String]? = nil,
            authorized: Bool = false, range: String? = nil
        ) async throws -> (Data, HTTPURLResponse) {
            var request = URLRequest(url: try XCTUnwrap(URL(string: path, relativeTo: baseURL)?.absoluteURL))
            request.httpMethod = method
            if authorized { request.setValue("Bearer test-token", forHTTPHeaderField: "Authorization") }
            if let range { request.setValue(range, forHTTPHeaderField: "Range") }
            if let json {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONEncoder().encode(json)
            }
            let (body, response) = try await URLSession.shared.data(for: request)
            return (body, try XCTUnwrap(response as? HTTPURLResponse))
        }

        let sessions = "/v1/playback/sessions"
        let (_, unauthorized) = try await request(sessions, method: "POST", json: ["libraryItemID": "fixture"])
        XCTAssertEqual(unauthorized.statusCode, 401)
        let (_, rejected) = try await request(sessions, method: "POST", json: ["libraryItemID": "escape"], authorized: true)
        XCTAssertFalse((200..<300).contains(rejected.statusCode))

        let (body, created) = try await request(sessions, method: "POST", json: ["libraryItemID": "fixture"], authorized: true)
        XCTAssertTrue((200..<300).contains(created.statusCode))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let session = try XCTUnwrap(decoder.decode(CargoAPIEnvelope<CargoRemotePlaybackSession>.self, from: body).data)
        XCTAssertTrue(coordinator.state.theaterShares.isEmpty)
        XCTAssertTrue(session.playbackURL.hasPrefix("/v1/playback/stream/"))

        func report(_ sequence: UInt64, position: Double, completed: Bool = false, sessionID: String = "") async throws -> CargoRemotePlaybackProgressUpdateResult {
            let update = CargoRemotePlaybackProgressUpdate(
                playbackSessionID: sessionID.isEmpty ? session.id : sessionID,
                sequence: sequence,
                positionSeconds: position,
                completed: completed
            )
            let response = await router.handle(CargoAPIRequest(
                method: "POST",
                uri: "/v1/playback/progress",
                headers: ["authorization": "Bearer test-token"],
                body: try JSONEncoder().encode(update)
            ))
            XCTAssertEqual(response.statusCode, 200)
            return try XCTUnwrap(decoder.decode(CargoAPIEnvelope<CargoRemotePlaybackProgressUpdateResult>.self, from: response.body).data)
        }

        let saved = try await report(2, position: 12.5)
        XCTAssertTrue(saved.accepted)
        XCTAssertEqual(saved.progress?.libraryItemID, "fixture")
        XCTAssertEqual(saved.progress?.positionSeconds, 12.5)
        let repeated = try await report(2, position: 12.5)
        XCTAssertEqual(repeated, saved)
        let delayed = try await report(1, position: 8)
        XCTAssertFalse(delayed.accepted)
        XCTAssertEqual(CargoStore(stateURL: stateURL).snapshot().playbackProgress["fixture"]?.positionSeconds, 12.5)
        let snapshotResponse = await router.handle(CargoAPIRequest(
            method: "GET", uri: "/v1/state", headers: ["authorization": "Bearer test-token"], body: Data()
        ))
        let snapshot = try XCTUnwrap(decoder.decode(CargoAPIEnvelope<CargoRemoteSnapshot>.self, from: snapshotResponse.body).data)
        XCTAssertEqual(snapshot.playbackProgress.first?.libraryItemID, "fixture")

        // A newer session supersedes writes still in flight from an older play.
        let newerBody = try JSONEncoder().encode(CargoRemotePlaybackSessionRequest(libraryItemID: "fixture"))
        let newerResponse = await router.handle(CargoAPIRequest(
            method: "POST", uri: "/v1/playback/sessions", headers: ["authorization": "Bearer test-token"], body: newerBody
        ))
        let newerSession = try XCTUnwrap(decoder.decode(CargoAPIEnvelope<CargoRemotePlaybackSession>.self, from: newerResponse.body).data)
        let stale = try await report(3, position: 24, sessionID: session.id)
        XCTAssertFalse(stale.accepted)
        XCTAssertEqual(coordinator.state.playbackProgress["fixture"]?.positionSeconds, 12.5)

        let completedUpdate = CargoRemotePlaybackProgressUpdate(
            playbackSessionID: newerSession.id, sequence: 1, positionSeconds: 30, completed: true
        )
        let completedResponse = await router.handle(CargoAPIRequest(
            method: "POST", uri: "/v1/playback/progress", headers: ["authorization": "Bearer test-token"],
            body: try JSONEncoder().encode(completedUpdate)
        ))
        let completed = try XCTUnwrap(decoder.decode(CargoAPIEnvelope<CargoRemotePlaybackProgressUpdateResult>.self, from: completedResponse.body).data)
        XCTAssertTrue(completed.accepted)
        XCTAssertNil(completed.progress)
        XCTAssertNil(CargoStore(stateURL: stateURL).snapshot().playbackProgress["fixture"])
        XCTAssertTrue(coordinator.state.history.isEmpty, "Playback progress must not invent a watch event.")

        let (headerBody, head) = try await request(session.playbackURL, method: "HEAD")
        XCTAssertEqual(head.statusCode, 200)
        XCTAssertEqual(head.value(forHTTPHeaderField: "Content-Length"), String(contents.count))
        XCTAssertTrue(headerBody.isEmpty)

        let (rangeBody, partial) = try await request(session.playbackURL, range: "bytes=4-9")
        XCTAssertEqual(partial.statusCode, 206)
        XCTAssertEqual(partial.value(forHTTPHeaderField: "Content-Range"), "bytes 4-9/26")
        XCTAssertEqual(rangeBody, Data("efghij".utf8))

        let (_, revoked) = try await request(sessions + "/revoke", method: "POST", json: ["id": session.id], authorized: true)
        XCTAssertTrue((200..<300).contains(revoked.statusCode))
        let (_, newerRevoked) = try await request(sessions + "/revoke", method: "POST", json: ["id": newerSession.id], authorized: true)
        XCTAssertTrue((200..<300).contains(newerRevoked.statusCode))
        let (expiredBody, expired) = try await request(session.playbackURL)
        // A revoked or unknown session is gone for good: 410, never a retryable 503.
        XCTAssertEqual(expired.statusCode, 410)
        XCTAssertTrue(String(decoding: expiredBody, as: UTF8.self).contains("playback_session_gone"))

        let stream = metrics.snapshot()
        XCTAssertEqual(stream.activeTransfers, 0)
        XCTAssertEqual(stream.completedTransfers, 1)
        XCTAssertEqual(stream.interruptedTransfers, 0)
        XCTAssertEqual(stream.failedRequests, 1)
        XCTAssertEqual(stream.lastDelivery?.bytes, Int64(rangeBody.count))
        XCTAssertEqual(stream.lastFailureStatus, expired.statusCode)
    }

    /// ffmpeg's null output must keep the source time base. With the default
    /// 1/frame rate, frames of a copied HEVC fMP4 segment round to the same
    /// time and the check reported a playable file as broken (cargo#196).
    func testDecodeCheckKeepsTheSourceTimeBase() {
        let arguments = CargoPlaybackSessionStore.decodeArguments(path: "/x/check_00000.mp4", limitSeconds: nil)
        XCTAssertEqual(arguments, [
            "-hide_banner", "-nostdin", "-v", "error", "-i", "/x/check_00000.mp4",
            "-enc_time_base", "demux", "-f", "null", "-"
        ])
        let limited = CargoPlaybackSessionStore.decodeArguments(path: "/x/a.mp4", limitSeconds: 20)
        XCTAssertEqual(Array(limited[6...7]), ["-t", "20.0"])
    }
}
