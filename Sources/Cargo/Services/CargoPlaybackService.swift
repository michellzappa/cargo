import CargoRemoteKit
import Foundation

struct CargoRemotePlaybackTarget: Sendable {
    let libraryItemID: String
    let season: Int?
    let episode: Int?
    let title: String
    let fileURL: URL
    let scopeRoot: URL
    let didStartSecurityScope: Bool

    var progressID: String {
        guard let season, let episode else { return libraryItemID }
        return CargoRemotePlaybackProgress.episodeID(libraryItemID: libraryItemID, season: season, episode: episode)
    }
}

enum CargoPlaybackError: LocalizedError, Sendable {
    case libraryItemNotFound
    case episodeNotFound
    case episodeRequired
    case libraryUnavailable
    case fileUnavailable
    case unsupportedFormat(String)

    var errorDescription: String? {
        switch self {
        case .libraryItemNotFound:
            "Cargo could not find this item in the resident Library. Refresh and try again."
        case .episodeNotFound:
            "Cargo could not find this episode in the resident Library. Refresh and try again."
        case .episodeRequired:
            "Select a season and episode to play from a TV show."
        case .libraryUnavailable:
            "The resident Library drive is unavailable. Reconnect it and try again."
        case .fileUnavailable:
            "This movie file is missing or no longer available on the resident."
        case .unsupportedFormat(let detail):
            detail
        }
    }
}

@MainActor
protocol CargoRemotePlaybackProviding: AnyObject {
    func playbackTarget(itemID: String, season: Int?, episode: Int?) throws -> CargoRemotePlaybackTarget
    func persistPlaybackProgress(
        _ update: CargoRemotePlaybackProgressUpdate,
        for session: CargoPlaybackSessionRecord
    ) throws -> CargoRemotePlaybackProgressUpdateResult
}

/// Reads the intro markers of a Library title for `cargoctl markers`.
@MainActor
protocol CargoRemoteMarkersProviding: AnyObject {
    func markersReport(itemID: String, season: Int?, episode: Int?, fresh: Bool) async throws -> CargoMarkersReport
}

struct CargoPlaybackSessionRecord: Sendable {
    let id: String
    let libraryItemID: String
    let season: Int?
    let episode: Int?
    let progressID: String
    let engineToken: String
    let title: String
    let fileURL: URL
    let scopeRoot: URL
    let didStartSecurityScope: Bool
    let expiresAt: Date
    let probe: TheaterMediaProbe
    let mode: CargoRemotePlaybackMode
    let subtitleTracks: [TheaterSubtitleTrack]
    let hlsTimestampPTS: Int64?
    /// Set when Cargo transcodes with fixed-length segments. The playlist
    /// is then a finished timeline, so the player can scrub and seek.
    let hlsPlan: CargoHLSPlan?
    /// Set for a YouTube stream (Play now). The resident keeps the media URLs
    /// here and replaces them when YouTube answers HTTP 403. Such a session
    /// saves no position and no viewing event.
    var youtube: CargoYouTubeStream?
    /// External VTT caption URLs mapped by synthetic subtitle track ID for extension streams.
    var extensionCaptionURLs: [String: URL] = [:]
    /// What the client said it decodes. Nil for an older client.
    var capabilities: CargoPlaybackCapabilities? = nil
    /// The CODECS and VIDEO-RANGE of the master playlist (cargo#441). Nil
    /// for a direct or YouTube session.
    var hlsVariant: CargoHLSVariant? = nil
    /// True when the fragmented MP4 keeps the Dolby Vision record.
    var keepsDolbyVision = false

    /// How the resident serves this session, for `cargoctl playback check`,
    /// the stream list and the logs: `direct`, `vod-hls` (H.264 copied into
    /// MPEG-TS), `vod-hls-fmp4` (HEVC copied into fragmented MP4),
    /// `vod-hls-dovi` (HEVC with its Dolby Vision record copied into
    /// fragmented MP4), `hls` (H.264 copied, ffmpeg's playlist) or `transcode`.
    var streamMode: String {
        if mode == .direct { return "direct" }
        if let plan = hlsPlan, plan.isKeyframeLayout {
            guard plan.segmentFormat == .fmp4 else { return "vod-hls" }
            return keepsDolbyVision ? "vod-hls-dovi" : "vod-hls-fmp4"
        }
        return probe.canCopyVideoIntoHLS ? "hls" : "transcode"
    }

    /// True when the resident copies the video (no encode).
    var copiesVideo: Bool { streamMode != "transcode" && streamMode != "direct" }

    /// One line for the logs: mode, codecs and what the client decodes.
    var streamPlanText: String {
        let video = probe.videoCodec ?? "?"
        let tag = probe.videoCodecTag.map { " \($0)" } ?? ""
        let depth = probe.videoBitDepth.map { " \($0)-bit" } ?? ""
        let audio = "\(probe.audioCodec ?? "no audio") \(probe.audioChannels ?? 0)ch"
        let client: String
        if let capabilities {
            var names: [String] = []
            if capabilities.hevc { names.append("hevc") }
            if capabilities.hevcMain10 { names.append("main10") }
            if capabilities.dolbyDigital { names.append("dolby-digital") }
            if capabilities.dolbyVision { names.append("dolby-vision") }
            client = names.isEmpty ? "none" : names.joined(separator: "+")
        } else {
            client = "not sent"
        }
        return "\(streamMode) | \(probe.containerFormat) \(video)\(tag)\(depth) / \(audio) | client decodes \(client)"
    }
}

actor CargoPlaybackSessionStore {
    static let sessionLifetime: TimeInterval = 6 * 60 * 60
    typealias ExtensionVideoResolver = @Sendable (CargoExtensionVideoPlayID.Target) async throws -> (
        stream: CargoYouTubeStream,
        skipSegments: [CargoSkipSegment],
        subtitles: [TheaterSubtitleTrack],
        captionURLs: [String: URL]
    )

    private let mediaEngine: TheaterMediaEngine
    private let vodHLS: CargoVODHLS
    private let now: () -> Date
    private let youtubeResolver: @Sendable (String) async throws -> CargoYouTubeStream
    private let youtubeToolCheck: @Sendable () throws -> Void
    private let extensionVideoResolver: ExtensionVideoResolver
    /// The sponsor segments of a video (SponsorBlock). Empty when the setting is off.
    private let sponsorSegments: @Sendable (String, URL?) async -> [CargoSkipSegment]
    /// The intro, recap, credits and preview markers of a Library file (#334). Empty when none are known.
    private let introMarkers: @Sendable (CargoRemotePlaybackTarget, Double?) async -> [CargoSkipSegment]
    private let youtubeSegmentMaker: @Sendable (CargoYouTubeStream, Double, Double, URL) async -> CargoYouTubeSegmenter.Outcome
    private var sessions: [String: CargoPlaybackSessionRecord] = [:]
    /// The paired device that created each session. Sessions of the shared token and the CLI have none.
    private var owners: [String: UUID] = [:]
    /// YouTube segments in the making, by session ID and segment name.
    private var youtubeSegmentTasks: [String: Task<URL?, Never>] = [:]
    private let liveFetch: @Sendable (URL, [String: String]) async -> CargoYouTubeLiveResponse?
    /// The upstream URL of each live segment name, by session ID.
    private var liveSegments: [String: [String: URL]] = [:]

    init(
        mediaEngine: TheaterMediaEngine = .shared,
        vodHLS: CargoVODHLS = .shared,
        now: @escaping () -> Date = Date.init,
        youtubeResolver: @escaping @Sendable (String) async throws -> CargoYouTubeStream = { try await CargoYouTubeRunner.resolve(videoID: $0) },
        youtubeToolCheck: @escaping @Sendable () throws -> Void = { try CargoYouTubeRunner.requireTools() },
        extensionVideoResolver: @escaping ExtensionVideoResolver = { _ in
            throw CargoExtensionVideoRelayError.unsupportedFormat
        },
        sponsorSegments: @escaping @Sendable (String, URL?) async -> [CargoSkipSegment] = { _, _ in [] },
        introMarkers: @escaping @Sendable (CargoRemotePlaybackTarget, Double?) async -> [CargoSkipSegment] = { _, _ in [] },
        youtubeSegmentMaker: @escaping @Sendable (CargoYouTubeStream, Double, Double, URL) async -> CargoYouTubeSegmenter.Outcome = {
            await CargoYouTubeSegmenter.make(stream: $0, start: $1, length: $2, output: $3)
        },
        liveFetch: @escaping @Sendable (URL, [String: String]) async -> CargoYouTubeLiveResponse? = CargoYouTubeLive.liveFetch
    ) {
        self.liveFetch = liveFetch
        self.youtubeToolCheck = youtubeToolCheck
        self.extensionVideoResolver = extensionVideoResolver
        self.sponsorSegments = sponsorSegments
        self.introMarkers = introMarkers
        self.mediaEngine = mediaEngine
        self.vodHLS = vodHLS
        self.now = now
        self.youtubeResolver = youtubeResolver
        self.youtubeSegmentMaker = youtubeSegmentMaker
    }

    /// Starts a YouTube stream (Play now). The resident reads the video with
    /// yt-dlp. When YouTube offers its own HLS, the resident relays it: it
    /// rewrites YouTube's playlists and fetches each segment for the player,
    /// with no ffmpeg (cargo#495). Else, or when YouTube's playlist does not
    /// answer at the start, it serves a finished HLS playlist of fixed
    /// segments that ffmpeg makes on demand. The title and length come from yt-dlp.
    func createYouTube(videoID: String) async throws -> CargoRemotePlaybackSession {
        try youtubeToolCheck()
        var stream = try await youtubeResolver(videoID)
        if stream.isLive { return createLiveYouTube(stream: stream, videoID: videoID) }
        if stream.isRelay, await !relayAnswers(stream) {
            guard let segmented = stream.segmented() else {
                throw CargoYouTubeResolveError.unavailable("YouTube did not answer for this video.")
            }
            stream = segmented
        }
        if stream.isRelay { return await createRelayYouTube(stream: stream, videoID: videoID) }
        guard let plan = CargoHLSPlan(duration: stream.durationSeconds) else {
            throw CargoYouTubeResolveError.unavailable("YouTube gives no length for this video.")
        }
        let probe = TheaterMediaProbe(
            durationSeconds: stream.durationSeconds,
            fileSizeBytes: 0,
            containerFormat: "mp4",
            videoCodec: "h264",
            audioCodec: "aac",
            audioChannels: 2,
            width: stream.width,
            height: stream.height,
            embeddedSubtitles: []
        )
        let skipSegments = await sponsorSegments(videoID, nil)
        let target = CargoRemotePlaybackTarget(
            libraryItemID: CargoYouTubePlayID.id(forVideo: videoID),
            season: nil,
            episode: nil,
            title: stream.title,
            fileURL: URL(fileURLWithPath: "/dev/null"),
            scopeRoot: URL(fileURLWithPath: "/dev/null"),
            didStartSecurityScope: false
        )
        return makeSession(
            target: target,
            engineToken: TheaterToken.generate(),
            probe: probe,
            mode: .hls,
            tracks: [],
            hlsTimestampPTS: nil,
            hlsPlan: plan,
            youtube: stream,
            skipSegments: skipSegments
        )
    }

    /// Starts an extension video stream through the resident relay.
    func createExtensionVideo(target targetID: CargoExtensionVideoPlayID.Target) async throws -> CargoRemotePlaybackSession {
        let resolved = try await extensionVideoResolver(targetID)
        let stream = resolved.stream
        let duration: Double? = stream.isLive ? nil : (stream.durationSeconds > 0 ? stream.durationSeconds : nil)
        let probe = TheaterMediaProbe(
            durationSeconds: duration,
            fileSizeBytes: 0,
            containerFormat: stream.isHLSProxy ? "mp4" : "mp4",
            videoCodec: "h264",
            audioCodec: "aac",
            audioChannels: 2,
            width: stream.width,
            height: stream.height,
            embeddedSubtitles: []
        )
        let target = CargoRemotePlaybackTarget(
            libraryItemID: CargoExtensionVideoPlayID.id(
                extensionID: targetID.extensionID,
                sourceID: targetID.sourceID,
                videoID: targetID.videoID
            ),
            season: nil,
            episode: nil,
            title: stream.title,
            fileURL: URL(fileURLWithPath: "/dev/null"),
            scopeRoot: URL(fileURLWithPath: "/dev/null"),
            didStartSecurityScope: false
        )
        if stream.isHLSProxy {
            return makeSession(
                target: target,
                engineToken: TheaterToken.generate(),
                probe: probe,
                mode: .hls,
                tracks: resolved.subtitles,
                hlsTimestampPTS: nil,
                hlsPlan: nil,
                youtube: stream,
                extensionCaptionURLs: resolved.captionURLs,
                skipSegments: resolved.skipSegments
            )
        }
        guard let plan = CargoHLSPlan(duration: stream.durationSeconds) else {
            throw CargoExtensionVideoRelayError.unsupportedFormat
        }
        return makeSession(
            target: target,
            engineToken: TheaterToken.generate(),
            probe: probe,
            mode: .hls,
            tracks: resolved.subtitles,
            hlsTimestampPTS: resolved.subtitles.isEmpty ? nil : 0,
            hlsPlan: plan,
            youtube: stream,
            extensionCaptionURLs: resolved.captionURLs,
            skipSegments: resolved.skipSegments
        )
    }

    /// A live stream has no length and no plan. The session serves a master playlist and the resident
    /// proxies the two media playlists and every segment (`livePlaylist`, `liveSegment`). It keeps no
    /// position and no watched mark, because no playback writer exists for a YouTube play ID.
    private func createLiveYouTube(stream: CargoYouTubeStream, videoID: String) -> CargoRemotePlaybackSession {
        let probe = TheaterMediaProbe(
            durationSeconds: nil,
            fileSizeBytes: 0,
            containerFormat: "mp4",
            videoCodec: "h264",
            audioCodec: "aac",
            audioChannels: 2,
            width: stream.width,
            height: stream.height,
            embeddedSubtitles: []
        )
        let target = CargoRemotePlaybackTarget(
            libraryItemID: CargoYouTubePlayID.id(forVideo: videoID),
            season: nil,
            episode: nil,
            title: stream.title,
            fileURL: URL(fileURLWithPath: "/dev/null"),
            scopeRoot: URL(fileURLWithPath: "/dev/null"),
            didStartSecurityScope: false
        )
        return makeSession(
            target: target,
            engineToken: TheaterToken.generate(),
            probe: probe,
            mode: .hls,
            tracks: [],
            hlsTimestampPTS: nil,
            hlsPlan: nil,
            youtube: stream
        )
    }

    /// True when YouTube answers the video playlist of a relayed stream with a playlist.
    private func relayAnswers(_ stream: CargoYouTubeStream) async -> Bool {
        guard let response = await liveFetch(stream.videoURL, stream.headers),
              (200..<300).contains(response.status) else { return false }
        return response.data.starts(with: Data("#EXTM3U".utf8))
    }

    /// A relayed video has a length, so the player can seek, but no plan: the resident serves a master
    /// playlist and proxies YouTube's media playlists and segments, like a live stream.
    private func createRelayYouTube(stream: CargoYouTubeStream, videoID: String) async -> CargoRemotePlaybackSession {
        let probe = TheaterMediaProbe(
            durationSeconds: stream.durationSeconds,
            fileSizeBytes: 0,
            containerFormat: "mp4",
            videoCodec: "h264",
            audioCodec: "aac",
            audioChannels: 2,
            width: stream.width,
            height: stream.height,
            embeddedSubtitles: []
        )
        let skipSegments = await sponsorSegments(videoID, nil)
        let target = CargoRemotePlaybackTarget(
            libraryItemID: CargoYouTubePlayID.id(forVideo: videoID),
            season: nil,
            episode: nil,
            title: stream.title,
            fileURL: URL(fileURLWithPath: "/dev/null"),
            scopeRoot: URL(fileURLWithPath: "/dev/null"),
            didStartSecurityScope: false
        )
        return makeSession(
            target: target,
            engineToken: TheaterToken.generate(),
            probe: probe,
            mode: .hls,
            tracks: [],
            hlsTimestampPTS: nil,
            hlsPlan: nil,
            youtube: stream,
            skipSegments: skipSegments
        )
    }

    /// The master playlist of an HLS proxy session. Nil for any other session.
    func liveMasterPlaylist(for id: String) -> String? {
        guard let record = record(for: id), let stream = record.youtube, stream.isHLSProxy else { return nil }
        return CargoYouTubeLive.masterPlaylist(stream: stream, sessionID: id, subtitleTracks: record.subtitleTracks)
    }

    /// One media playlist of an HLS proxy session, with its segment lines pointed at the resident.
    func livePlaylist(for id: String, track: String) async -> String? {
        guard var stream = record(for: id)?.youtube, stream.isHLSProxy else { return nil }
        for attempt in 0..<2 {
            guard let url = track == CargoYouTubeLive.video ? stream.videoURL : stream.audioURL,
                  let response = await proxyFetch(url, stream: stream, maxBytes: CargoExtensionVideoRelay.maxPlaylistBytes) else {
                return nil
            }
            if response.status == 403, attempt == 0 {
                guard let fresh = await refreshStream(session: id, stale: stream) else { return nil }
                stream = fresh
                continue
            }
            guard (200..<300).contains(response.status),
                  let text = String(data: response.data, encoding: .utf8), text.hasPrefix("#EXTM3U"),
                  sessions[id] != nil else { return nil }
            let result = CargoYouTubeLive.rewrite(text, base: url, track: track, sessionID: id)
            if stream.isExtensionStream, !CargoExtensionVideoRelay.arePublicSegmentURLs(result.segments) {
                return nil
            }
            let segments = (liveSegments[id] ?? [:]).merging(result.segments) { _, new in new }
            // A finished playlist (a relayed video) keeps every name: the player may seek anywhere.
            liveSegments[id] = result.isComplete ? segments : CargoYouTubeLive.trimmed(segments)
            return result.text
        }
        return nil
    }

    /// One segment of an HLS proxy session. The resident fetches it at the request, with the same 403 rule.
    func liveSegment(for id: String, name: String) async -> (data: Data, contentType: String)? {
        guard var stream = record(for: id)?.youtube, stream.isHLSProxy,
              let track = CargoYouTubeLive.track(ofSegmentName: name) else { return nil }
        for attempt in 0..<2 {
            guard let url = liveSegments[id]?[name],
                  let response = await proxyFetch(url, stream: stream, maxBytes: CargoExtensionVideoRelay.maxSegmentBytes) else {
                return nil
            }
            if response.status == 403, attempt == 0 {
                guard let fresh = await refreshStream(session: id, stale: stream) else { return nil }
                stream = fresh
                // The new playlist holds the new URL of this segment.
                _ = await livePlaylist(for: id, track: track)
                continue
            }
            guard (200..<300).contains(response.status), !response.data.isEmpty else { return nil }
            return (response.data, CargoYouTubeLive.segmentContentType(name: name, upstream: response.contentType))
        }
        return nil
    }

    private func proxyFetch(_ url: URL, stream: CargoYouTubeStream, maxBytes: Int) async -> CargoYouTubeLiveResponse? {
        if stream.isExtensionStream {
            return await CargoExtensionVideoRelay.safeFetch(url, headers: stream.headers, maxBytes: maxBytes)
        }
        return await liveFetch(url, stream.headers)
    }

    /// Reads an expiring stream again and keeps the new URLs on the session.
    private func refreshStream(session id: String, stale: CargoYouTubeStream) async -> CargoYouTubeStream? {
        if let current = sessions[id]?.youtube, current != stale { return current }
        if stale.isExtensionStream {
            guard let target = CargoExtensionVideoPlayID.target(from: stale.videoID),
                  let resolved = try? await extensionVideoResolver(target),
                  sessions[id] != nil else { return nil }
            sessions[id]?.youtube = resolved.stream
            return resolved.stream
        }
        guard var fresh = try? await youtubeResolver(stale.videoID), fresh.isLive == stale.isLive, sessions[id] != nil else {
            return nil
        }
        // A segmenter session stays on the segmenter: its playlist is Cargo's own timeline.
        if !stale.isRelay, fresh.isRelay {
            guard let segmented = fresh.segmented() else { return nil }
            fresh = segmented
        }
        guard fresh.isRelay == stale.isRelay else { return nil }
        sessions[id]?.youtube = fresh
        return fresh
    }

    /// `capabilities` is what the client player decodes (cargo#433). Nil keeps
    /// the rules for older clients: only H.264 is copied. `audioTrack` picks another
    /// audio stream of the file for an HLS stream.
    func create(
        from target: CargoRemotePlaybackTarget,
        capabilities: CargoPlaybackCapabilities? = nil,
        audioTrack: Int? = nil
    ) async throws -> CargoRemotePlaybackSession {
        // A downloaded YouTube video carries its video ID in the sidecar. Other files have no segments.
        var skipSegments: [CargoSkipSegment] = []
        if let videoID = CargoVideoSidecar.read(at: CargoVideoSidecar.url(forVideoAt: target.fileURL))?.videoID {
            skipSegments = await sponsorSegments(videoID, target.fileURL)
        }
        var probe = await mediaEngine.probe(fileURL: target.fileURL)
        if skipSegments.isEmpty {
            skipSegments = await introMarkers(target, probe.durationSeconds)
        }
        let discoveredTracks = await mediaEngine.subtitleTracks(for: target.fileURL)
        let safeTracks = discoveredTracks.filter { track in
            guard track.source == .sidecar, let path = track.localPath else { return true }
            let sidecar = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
            let root = target.scopeRoot.resolvingSymlinksInPath().standardizedFileURL
            return sidecar.path.hasPrefix(root.path + "/")
        }

        // The pure rule lives in CargoStreamPlan (CargoRemoteKit). Theater's
        // browser-oriented WebM check is intentionally broader.
        let hasSidecarTracks = safeTracks.contains { $0.source == .sidecar }
        let ffmpegAvailable = TheaterMediaEngine.ffmpegPath() != nil
        var facts = probe.mediaFacts(pathExtension: target.fileURL.pathExtension)
        var plan = CargoStreamPlan.decide(
            facts,
            capabilities: capabilities,
            hasSidecarSubtitles: hasSidecarTracks,
            ffmpegAvailable: ffmpegAvailable
        )
        // A player with the whole file picks its own audio. An HLS stream carries one
        // track, so another one is chosen here and keeps the stream in HLS.
        if let chosen = plan, chosen.video != .direct, probe.selectingAudio(audioTrack) != probe {
            probe = probe.selectingAudio(audioTrack)
            facts = probe.mediaFacts(pathExtension: target.fileURL.pathExtension)
            plan = CargoStreamPlan.decide(
                facts,
                capabilities: capabilities,
                hasSidecarSubtitles: true,
                ffmpegAvailable: ffmpegAvailable
            )
        }
        guard let plan else {
            releaseScope(for: target)
            throw CargoPlaybackError.unsupportedFormat(
                "Cargo cannot play this \(probe.containerFormat.uppercased()) file on iPhone. Install FFmpeg on the resident Mac to remux or transcode it."
            )
        }

        let mode: CargoRemotePlaybackMode = plan.video == .direct ? .direct : .hls
        let availableTracks = mode == .direct
            ? safeTracks.filter { $0.source == .embedded }
            : safeTracks

        if mode == .hls {
            // HLS segments live on the library volume. Without it nothing could play.
            guard await mediaEngine.currentCacheRoot() != nil else {
                releaseScope(for: target)
                throw CargoPlaybackError.libraryUnavailable
            }
            let hlsToken = TheaterToken.generate()
            // Copied video: scan the key frames and serve a finished playlist.
            // A failed or slow scan falls back to ffmpeg's own playlist:
            // H.264 is copied there, HEVC is transcoded there.
            let format: CargoHLSPlan.SegmentFormat?
            switch plan.video {
            case .copyTS: format = CargoHLSPlan.SegmentFormat.mpegTS
            case .copyFMP4, .copyDolbyVision: format = CargoHLSPlan.SegmentFormat.fmp4
            case .direct, .transcode: format = nil
            }
            let keepsDolbyVision = plan.video == .copyDolbyVision
            let videoTag = CargoStreamPlan.fmp4VideoTag(facts, video: plan.video)
            if let format,
               let cacheRoot = await mediaEngine.currentCacheRoot(),
               let vod = await vodHLS.prepare(
                   token: hlsToken,
                   source: target.fileURL,
                   durationSeconds: probe.durationSeconds,
                   audioCodec: probe.audioCodec,
                   format: format,
                   copyAudio: format == .fmp4 ? plan.audio == .copy : nil,
                   videoTag: videoTag,
                   keepsDolbyVision: keepsDolbyVision,
                   audioStream: probe.audioStreamIndex,
                   cacheRoot: cacheRoot
               ) {
                let variant: CargoHLSVariant
                if format == .fmp4 {
                    variant = CargoHLSVariant.make(
                        facts,
                        video: .copyHEVC(tag: videoTag, dolbyVision: keepsDolbyVision),
                        audio: plan.audio == .copy ? .copy : .aacStereo
                    )
                } else {
                    variant = CargoHLSVariant.make(
                        facts,
                        video: .copyH264,
                        audio: CargoVODPlanner.canCopyAudio(codec: probe.audioCodec) ? .copy : .aacStereo
                    )
                }
                return makeSession(
                    target: target,
                    engineToken: hlsToken,
                    probe: probe,
                    mode: mode,
                    tracks: availableTracks,
                    hlsTimestampPTS: vod.timestampPTS,
                    hlsPlan: vod.plan,
                    skipSegments: skipSegments,
                    capabilities: capabilities,
                    hlsVariant: variant,
                    keepsDolbyVision: keepsDolbyVision
                )
            }
            guard await mediaEngine.ensureHLSSession(
                token: hlsToken, videoURL: target.fileURL, audioStream: probe.audioStreamIndex
            ) != nil else {
                releaseScope(for: target)
                throw CargoPlaybackError.unsupportedFormat(
                    "Cargo could not prepare this file for playback. Check the file codecs and FFmpeg on the resident."
                )
            }
            let timestampPTS = availableTracks.isEmpty ? nil : await mediaEngine.firstHLSPacketPTS(token: hlsToken)
            let sessionTracks = timestampPTS == nil ? [] : availableTracks
            // ffmpeg's own HLS path: the rules of `ensureHLSSession`.
            let variant = CargoHLSVariant.make(
                facts,
                video: probe.canCopyVideoIntoHLS ? .copyH264 : .transcodeH264(height: probe.height),
                audio: probe.canCopyAudioIntoHLS ? .copy : .aacStereo
            )
            return makeSession(
                target: target,
                engineToken: hlsToken,
                probe: probe,
                mode: mode,
                tracks: sessionTracks,
                hlsTimestampPTS: timestampPTS,
                skipSegments: skipSegments,
                capabilities: capabilities,
                hlsVariant: variant
            )
        }

        return makeSession(
            target: target,
            engineToken: TheaterToken.generate(),
            probe: probe,
            mode: mode,
            tracks: availableTracks,
            hlsTimestampPTS: nil,
            skipSegments: skipSegments,
            capabilities: capabilities
        )
    }

    func record(for id: String) -> CargoPlaybackSessionRecord? {
        pruneExpired()
        guard let record = sessions[id], record.expiresAt > now() else { return nil }
        return record
    }

    func revoke(id: String) async {
        owners[id] = nil
        guard let record = sessions.removeValue(forKey: id) else { return }
        await release(record)
    }

    /// Marks the paired device that created a session, so Revoke Device can end it.
    func setOwner(_ device: UUID, of id: String) {
        owners = owners.filter { sessions[$0.key] != nil }
        guard sessions[id] != nil else { return }
        owners[id] = device
    }

    /// Ends every session a paired device created. Its stream URLs answer 410
    /// at once, and the device cannot open a new session with a revoked token.
    @discardableResult
    func revoke(ownedBy device: UUID) async -> Int {
        let ids = owners.filter { $0.value == device }.map(\.key)
        for id in ids { await revoke(id: id) }
        return ids.count
    }

    func hlsFileURL(for id: String, name: String) async -> URL? {
        guard let record = record(for: id), record.mode == .hls else { return nil }
        if let plan = record.hlsPlan, plan.segmentFormat == .fmp4, name == CargoHLSPlan.initSegmentName {
            return await vodHLS.initSegmentURL(token: record.engineToken)
        }
        if let plan = record.hlsPlan, let index = plan.index(ofSegmentName: name) {
            guard index < plan.count else { return nil }
            if record.youtube != nil { return await youtubeSegmentURL(session: record.id, index: index) }
            if plan.isKeyframeLayout {
                return await vodHLS.segmentURL(token: record.engineToken, index: index)
            }
            return await mediaEngine.hlsSegmentURL(
                token: record.engineToken, index: index, videoURL: record.fileURL,
                audioStream: record.probe.audioStreamIndex
            )
        }
        return await mediaEngine.hlsFileURL(token: record.engineToken, name: name)
    }

    /// The playlist for the session. A planned stream gets the whole
    /// timeline as a finished playlist. Other streams get ffmpeg's playlist
    /// with its segment lines pointed at the resident API.
    func hlsPlaylist(for id: String) async -> String? {
        guard let record = record(for: id), record.mode == .hls else { return nil }
        let url = { (name: String) in "/v1/playback/stream/\(name)?session=\(record.id)" }
        if let plan = record.hlsPlan { return plan.playlist(url: url) }
        guard let playlistURL = await mediaEngine.hlsFileURL(token: record.engineToken, name: "playlist.m3u8"),
              let original = try? String(contentsOf: playlistURL, encoding: .utf8) else { return nil }
        return CargoHLSPlan.rewrite(original, url: url)
    }

    func subtitlePlaylist(for id: String, trackID: String) -> String? {
        guard let record = record(for: id), record.mode == .hls,
              record.subtitleTracks.contains(where: { $0.id == trackID }) else { return nil }
        let duration = max(1, Int(ceil(record.probe.durationSeconds ?? 7_200)))
        return [
            "#EXTM3U",
            "#EXT-X-VERSION:3",
            "#EXT-X-PLAYLIST-TYPE:VOD",
            "#EXT-X-TARGETDURATION:\(duration)",
            "#EXT-X-MEDIA-SEQUENCE:0",
            "#EXTINF:\(duration).0,",
            "/v1/playback/stream/subtitles/\(trackID).vtt?session=\(record.id)",
            "#EXT-X-ENDLIST",
            ""
        ].joined(separator: "\n")
    }

    func webVTTData(for id: String, trackID: String) async -> Data? {
        guard let record = record(for: id), record.mode == .hls else { return nil }
        if let captionURL = record.extensionCaptionURLs[trackID] {
            guard let response = await CargoExtensionVideoRelay.safeFetch(
                captionURL,
                headers: record.youtube?.headers ?? [:],
                maxBytes: CargoExtensionVideoRelay.maxCaptionBytes
            ), (200..<300).contains(response.status) else {
                return nil
            }
            if let timestamp = record.hlsTimestampPTS, let mapped = Self.addTimestampMap(to: response.data, pts: timestamp) {
                return mapped
            }
            return response.data
        }
        guard let timestamp = record.hlsTimestampPTS,
              let track = record.subtitleTracks.first(where: { $0.id == trackID }),
              let source = await mediaEngine.webVTTData(
                for: track,
                videoURL: record.fileURL,
                token: record.engineToken
              ) else { return nil }
        return Self.addTimestampMap(to: source, pts: timestamp)
    }

    /// The segment file of a YouTube session. ffmpeg makes it on demand. A
    /// request for a segment that is in the making waits for that run. When an
    /// input answers HTTP 403, the URLs expired: the resident reads the video
    /// again once, keeps the new URLs on the session and tries the segment once more.
    private func youtubeSegmentURL(session id: String, index: Int) async -> URL? {
        guard let record = record(for: id), let plan = record.hlsPlan,
              let cacheRoot = await mediaEngine.currentCacheRoot() else { return nil }
        let directory = cacheRoot
            .appendingPathComponent(record.engineToken, isDirectory: true)
            .appendingPathComponent("youtube", isDirectory: true)
        let name = CargoHLSPlan.segmentName(index)
        let file = directory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: file.path) { return file }
        let key = "\(id)/\(name)"
        if let running = youtubeSegmentTasks[key] { return await running.value }
        let start = plan.startTime(of: index)
        let length = plan.length(of: index)
        let task = Task<URL?, Never> { [weak self] in
            guard let self else { return nil }
            return await self.makeYouTubeSegment(session: id, file: file, start: start, length: length)
        }
        youtubeSegmentTasks[key] = task
        let result = await task.value
        youtubeSegmentTasks[key] = nil
        return result
    }

    private func makeYouTubeSegment(session id: String, file: URL, start: Double, length: Double) async -> URL? {
        guard var stream = sessions[id]?.youtube else { return nil }
        var outcome = await youtubeSegmentMaker(stream, start, length, file)
        if outcome == .forbidden {
            // Another segment may have refreshed the URLs while this one ran.
            guard let fresh = await refreshStream(session: id, stale: stream) else { return nil }
            stream = fresh
            outcome = await youtubeSegmentMaker(stream, start, length, file)
        }
        return outcome == .made ? file : nil
    }

    private func makeSession(
        target: CargoRemotePlaybackTarget,
        engineToken: String,
        probe: TheaterMediaProbe,
        mode: CargoRemotePlaybackMode,
        tracks: [TheaterSubtitleTrack],
        hlsTimestampPTS: Int64?,
        hlsPlan: CargoHLSPlan? = nil,
        youtube: CargoYouTubeStream? = nil,
        extensionCaptionURLs: [String: URL] = [:],
        skipSegments: [CargoSkipSegment] = [],
        capabilities: CargoPlaybackCapabilities? = nil,
        hlsVariant: CargoHLSVariant? = nil,
        keepsDolbyVision: Bool = false
    ) -> CargoRemotePlaybackSession {
        let id = TheaterToken.generate()
        let expiresAt = now().addingTimeInterval(Self.sessionLifetime)
        sessions[id] = CargoPlaybackSessionRecord(
            id: id,
            libraryItemID: target.libraryItemID,
            season: target.season,
            episode: target.episode,
            progressID: target.progressID,
            engineToken: engineToken,
            title: target.title,
            fileURL: target.fileURL,
            scopeRoot: target.scopeRoot,
            didStartSecurityScope: target.didStartSecurityScope,
            expiresAt: expiresAt,
            probe: probe,
            mode: mode,
            subtitleTracks: tracks,
            hlsTimestampPTS: hlsTimestampPTS,
            hlsPlan: hlsPlan ?? (mode == .hls && !probe.canCopyVideoIntoHLS ? CargoHLSPlan(duration: probe.durationSeconds) : nil),
            youtube: youtube,
            extensionCaptionURLs: extensionCaptionURLs,
            capabilities: capabilities,
            hlsVariant: hlsVariant,
            keepsDolbyVision: keepsDolbyVision
        )
        let resource = mode == .hls ? "master.m3u8" : "media.\(target.fileURL.pathExtension.lowercased())"
        let playbackURL = "/v1/playback/stream/\(resource)?session=\(id)"
        let remoteTracks = tracks.map { track in
            CargoRemotePlaybackSubtitleTrack(
                id: track.id,
                label: track.label,
                language: track.language,
                source: track.source == .embedded ? .embedded : .sidecar
            )
        }
        // Only an HLS stream of a file with more than one track offers a choice here.
        let audioTracks: [CargoRemoteAudioTrack]? = mode == .hls && probe.audioStreams.count > 1
            ? probe.audioStreams.enumerated().map { index, stream in
                CargoRemoteAudioTrack(
                    id: index,
                    label: CargoAudioTracks.label(
                        language: stream.language, title: stream.title,
                        codec: stream.codec, channels: stream.channels
                    ),
                    language: CargoLanguage.code(stream.language)
                )
            }
            : nil
        scheduleExpiry(id: id)
        return CargoRemotePlaybackSession(
            id: id,
            title: target.title,
            season: target.season,
            episode: target.episode,
            playbackURL: playbackURL,
            expiresAt: expiresAt,
            durationSeconds: probe.durationSeconds,
            mode: mode,
            containerFormat: probe.containerFormat,
            videoCodec: probe.videoCodec,
            audioCodec: probe.audioCodec,
            subtitleTracks: remoteTracks,
            skipSegments: skipSegments,
            isLive: youtube?.isLive == true ? true : nil,
            audioTracks: audioTracks,
            audioTrack: audioTracks == nil ? nil : probe.audioStreamIndex
        )
    }

    private func scheduleExpiry(id: String) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.sessionLifetime))
            guard !Task.isCancelled else { return }
            await self?.expire(id: id)
        }
    }

    private func expire(id: String) async {
        guard let record = sessions[id], record.expiresAt <= now() else { return }
        sessions.removeValue(forKey: id)
        await release(record)
    }

    private func pruneExpired() {
        let expired = sessions.values.filter { $0.expiresAt <= now() }
        for record in expired {
            sessions.removeValue(forKey: record.id)
            Task { await release(record) }
        }
    }

    private func release(_ record: CargoPlaybackSessionRecord) async {
        liveSegments.removeValue(forKey: record.id)
        for key in youtubeSegmentTasks.keys where key.hasPrefix(record.id + "/") {
            youtubeSegmentTasks.removeValue(forKey: key)?.cancel()
        }
        await vodHLS.release(token: record.engineToken)
        await mediaEngine.cleanupSession(token: record.engineToken)
        if record.didStartSecurityScope {
            record.scopeRoot.stopAccessingSecurityScopedResource()
        }
    }

    private func releaseScope(for target: CargoRemotePlaybackTarget) {
        if target.didStartSecurityScope {
            target.scopeRoot.stopAccessingSecurityScopedResource()
        }
    }

    private static func addTimestampMap(to data: Data, pts: Int64) -> Data? {
        guard var text = String(data: data, encoding: .utf8) else { return nil }
        text = text
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var lines = text.components(separatedBy: "\n")
        guard let headerIndex = lines.firstIndex(where: { $0.hasPrefix("WEBVTT") }) else { return nil }
        lines.removeAll(where: { $0.hasPrefix("X-TIMESTAMP-MAP=") })
        let refreshedHeader = lines.firstIndex(where: { $0.hasPrefix("WEBVTT") }) ?? headerIndex
        lines.insert("X-TIMESTAMP-MAP=LOCAL:00:00:00.000,MPEGTS:\(pts)", at: refreshedHeader + 1)
        return Data(lines.joined(separator: "\n").utf8)
    }
}

// MARK: - Playback check

/// One player failure the resident received, for `cargoctl playback errors`.
struct CargoPlaybackErrorEntry: Codable, Sendable {
    let receivedAt: Date
    let screen: String
    /// The file and stream mode, or "session not found".
    let source: String
    let libraryItemID: String?
    let report: CargoPlaybackErrorReport
}

/// The result of `/v1/playback/check`: how Cargo would stream one library
/// item and whether its first media piece decodes.
struct CargoPlaybackCheck: Codable, Sendable {
    let libraryItemID: String
    let season: Int?
    let episode: Int?
    let title: String?
    let file: String?
    let container: String?
    let videoCodec: String?
    let audioCodec: String?
    let audioChannels: Int?
    let width: Int?
    let height: Int?
    /// direct, vod-hls (copied H.264 with a keyframe plan), vod-hls-fmp4
    /// (copied HEVC in fragmented MP4), vod-hls-dovi (copied Dolby Vision in
    /// fragmented MP4), hls or transcode.
    let mode: String?
    /// The piece the check decoded: the file start or the first segment.
    let sample: String?
    let playable: Bool
    /// ffmpeg's decode errors, or why Cargo could not open the item.
    let problems: [String]
    var recentErrors: [CargoPlaybackErrorEntry] = []
    /// "0 English · Surround 7.1", one per audio track of an HLS stream. `audioCodec` is the streamed one.
    var audioTracks: [String]? = nil

    static func failed(_ request: CargoRemotePlaybackSessionRequest, reason: String) -> CargoPlaybackCheck {
        CargoPlaybackCheck(
            libraryItemID: request.libraryItemID, season: request.season, episode: request.episode, title: nil,
            file: nil, container: nil, videoCodec: nil, audioCodec: nil, audioChannels: nil, width: nil, height: nil,
            mode: nil, sample: nil, playable: false, problems: [reason]
        )
    }

    func with(recentErrors: [CargoPlaybackErrorEntry]) -> CargoPlaybackCheck {
        var copy = self
        copy.recentErrors = recentErrors
        return copy
    }
}

extension CargoPlaybackSessionStore {
    /// Decodes the first media piece of an open session with ffmpeg.
    func check(sessionID: String) async -> CargoPlaybackCheck {
        guard let record = record(for: sessionID) else {
            return CargoPlaybackCheck.failed(
                CargoRemotePlaybackSessionRequest(libraryItemID: ""), reason: "The playback session closed before the check."
            )
        }
        let probe = record.probe
        let mode = record.streamMode
        var sampleURL: URL?
        var sampleName = "file start (20 s)"
        var limitSeconds: Double? = 20
        var joinedSample: URL?
        if record.mode == .direct {
            sampleURL = record.fileURL
        } else if let plan = record.hlsPlan, plan.segmentFormat == .fmp4 {
            // A fragmented MP4 segment decodes only after its init segment.
            sampleName = "segment \(plan.name(ofSegment: 0)) with \(CargoHLSPlan.initSegmentName)"
            limitSeconds = nil
            if let initURL = await hlsFileURL(for: sessionID, name: CargoHLSPlan.initSegmentName),
               let segmentURL = await hlsFileURL(for: sessionID, name: plan.name(ofSegment: 0)),
               let initData = try? Data(contentsOf: initURL),
               let segmentData = try? Data(contentsOf: segmentURL) {
                let joined = segmentURL.deletingLastPathComponent().appendingPathComponent("check_00000.mp4")
                if (try? (initData + segmentData).write(to: joined, options: .atomic)) != nil {
                    joinedSample = joined
                    sampleURL = joined
                }
            }
        } else {
            let name: String?
            if let plan = record.hlsPlan {
                name = plan.name(ofSegment: 0)
            } else {
                name = await hlsPlaylist(for: sessionID)?
                    .split(separator: "\n")
                    .first { $0.hasPrefix("/v1/playback/stream/") }
                    .flatMap { $0.split(separator: "?").first }
                    .map { String($0.split(separator: "/").last ?? "") }
            }
            if let name {
                sampleName = "segment \(name)"
                limitSeconds = nil
                sampleURL = await hlsFileURL(for: sessionID, name: name)
            }
        }
        var problems: [String] = []
        if let sampleURL {
            problems = await Self.decodeProblems(url: sampleURL, limitSeconds: limitSeconds)
        } else {
            problems = ["Cargo could not make the first media piece."]
        }
        if let joinedSample { try? FileManager.default.removeItem(at: joinedSample) }
        return CargoPlaybackCheck(
            libraryItemID: record.libraryItemID, season: record.season, episode: record.episode, title: record.title,
            file: record.fileURL.lastPathComponent, container: probe.containerFormat, videoCodec: probe.videoCodec,
            audioCodec: probe.audioCodec, audioChannels: probe.audioChannels, width: probe.width, height: probe.height,
            mode: mode, sample: sampleName, playable: problems.isEmpty, problems: problems
        )
    }

    /// The arguments of the decode check: `ffmpeg -v error -i <path> -f null -`.
    /// `-enc_time_base demux` keeps the source time base for the null output.
    /// Without it ffmpeg rounds each frame time to 1/frame rate. A copied HEVC
    /// segment in fragmented MP4 has frame lengths of 3690 and 3780 ticks at
    /// 90 kHz (the Matroska 1 ms grid), so two frames round to the same time and
    /// the null muxer prints "non monotonically increasing dts" for frames that
    /// decode without an error. The check then said playable false (cargo#196).
    static func decodeArguments(path: String, limitSeconds: Double?) -> [String] {
        var arguments = ["-hide_banner", "-nostdin", "-v", "error", "-i", path]
        if let limitSeconds { arguments += ["-t", String(limitSeconds)] }
        arguments += ["-enc_time_base", "demux", "-f", "null", "-"]
        return arguments
    }

    /// Runs the decode check and returns ffmpeg's error lines.
    private static func decodeProblems(url: URL, limitSeconds: Double?) async -> [String] {
        guard let ffmpeg = TheaterMediaEngine.ffmpegPath() else { return ["FFmpeg is not installed on the resident."] }
        let arguments = decodeArguments(path: url.path, limitSeconds: limitSeconds)
        return await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: ffmpeg)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardError = pipe
            process.standardOutput = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                return ["Cargo could not run ffmpeg: \(error.localizedDescription)"]
            }
            // Read before the wait, so a full pipe never blocks ffmpeg.
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            var lines = String(decoding: data, as: UTF8.self)
                .split(separator: "\n").map(String.init).filter { !$0.isEmpty }
            if process.terminationStatus != 0 && lines.isEmpty {
                lines = ["ffmpeg exited with status \(process.terminationStatus)."]
            }
            return Array(lines.prefix(20))
        }.value
    }
}
