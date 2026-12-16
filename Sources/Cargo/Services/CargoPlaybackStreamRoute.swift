import CargoRemoteKit
import Foundation
import os

/// The media requests of a playback session (`/v1/playback/stream/*`): playlists,
/// subtitles, segments and direct file ranges. This type is not on the main actor.
/// The HTTP server calls `respond(_:)` directly, so a busy main thread cannot delay
/// a byte of a playing stream (cargo#329). The session ID in the query is the
/// capability. The route needs no token and reads only the session store (an actor)
/// and the file system.
struct CargoPlaybackStreamRoute: Sendable {
    static let prefix = "/v1/playback/stream/"
    private static let logger = Logger(subsystem: "app.cargo.Cargo", category: "remote-api")

    let sessions: CargoPlaybackSessionStore
    /// The seek previews (cargo#497). An actor, never the main actor.
    var previews: CargoSeekPreviews = .shared

    /// True for a request that `respond(_:)` answers without the router.
    static func matches(_ request: CargoAPIRequest) -> Bool {
        (request.method == "GET" || request.method == "HEAD") && request.path.hasPrefix(prefix)
    }

    /// The whole answer for a media request, with the same refusal envelope and
    /// request log line as the router.
    func respond(_ request: CargoAPIRequest) async -> CargoAPIResponse {
        let startedAt = DispatchTime.now()
        let requestID = UUID().uuidString.lowercased()
        let response: CargoAPIResponse
        do {
            response = try await serve(request, requestID: requestID)
        } catch let error as CargoRemoteAPIError {
            response = Self.failure(error, requestID: requestID)
            let details = error.response
            Self.logger.notice(
                "request \(requestID, privacy: .public) refused: \(details.code, privacy: .public): \(details.message, privacy: .public)"
            )
        } catch {
            Self.logger.error("request \(requestID, privacy: .public) failed with an unexpected error")
            response = Self.failure(.internalFailure, requestID: requestID)
        }
        let elapsedMS = (DispatchTime.now().uptimeNanoseconds - startedAt.uptimeNanoseconds) / 1_000_000
        Self.logger.info(
            "request \(requestID, privacy: .public) \(request.method, privacy: .public) \(request.path, privacy: .public) -> \(response.statusCode, privacy: .public) in \(elapsedMS, privacy: .public) ms"
        )
        return response
    }

    private static func failure(_ error: CargoRemoteAPIError, requestID: String) -> CargoAPIResponse {
        struct EmptyPayload: Codable, Sendable {}
        let details = error.response
        let envelope = CargoAPIEnvelope<EmptyPayload>.failure(
            CargoAPIError(code: details.code, message: details.message),
            requestID: requestID
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let body = (try? encoder.encode(envelope)) ?? Data(
            #"{"ok":false,"requestID":"\#(requestID)","data":null,"error":{"code":"internal_error","message":"Cargo could not encode the response."}}"#.utf8
        )
        return CargoAPIResponse(statusCode: details.statusCode, requestID: requestID, body: body)
    }

    func serve(_ request: CargoAPIRequest, requestID: String) async throws -> CargoAPIResponse {
        guard let sessionID = request.queryValue(named: "session"),
              let record = await sessions.record(for: sessionID) else {
            throw CargoRemoteAPIError.playbackSessionGone
        }
        let resource = String(request.path.dropFirst(Self.prefix.count))

        if record.youtube?.isHLSProxy == true {
            return try await liveStream(resource: resource, record: record, requestID: requestID)
        }

        if resource == "master.m3u8" {
            guard record.mode == .hls else { throw CargoRemoteAPIError.notFound }
            let preview = record.youtube == nil ? await previews.preview(for: record.fileURL) : nil
            return dataResponse(
                statusCode: 200,
                requestID: requestID,
                data: Data(masterPlaylist(for: record, previews: preview?.index).utf8),
                contentType: "application/vnd.apple.mpegurl"
            )
        }

        // The I-frame playlist of the seek previews and the one file that holds the frames.
        if resource == CargoSeekPreviewPlan.playlistName || resource == CargoSeekPreviewPlan.mediaName {
            guard record.mode == .hls, record.youtube == nil,
                  let preview = await previews.preview(for: record.fileURL) else {
                throw CargoRemoteAPIError.notFound
            }
            if resource == CargoSeekPreviewPlan.mediaName {
                return try fileResponse(request, requestID: requestID, fileURL: preview.media, contentType: "video/mp2t")
            }
            let text = CargoSeekPreviewPlan.playlist(
                preview.index, mediaURI: Self.prefix + CargoSeekPreviewPlan.mediaName + "?session=\(record.id)"
            )
            return dataResponse(statusCode: 200, requestID: requestID, data: Data(text.utf8), contentType: "application/vnd.apple.mpegurl")
        }

        if resource == "playlist.m3u8" {
            guard record.mode == .hls,
                  let playlist = await sessions.hlsPlaylist(for: record.id) else {
                throw CargoRemoteAPIError.playbackUnavailable("The resident could not load the HLS playlist.")
            }
            return dataResponse(
                statusCode: 200,
                requestID: requestID,
                data: Data(playlist.utf8),
                contentType: "application/vnd.apple.mpegurl"
            )
        }

        if resource.hasPrefix("subtitles/"), resource.hasSuffix(".m3u8") {
            let trackID = String(resource.dropFirst("subtitles/".count).dropLast(".m3u8".count))
            guard let playlist = await sessions.subtitlePlaylist(for: record.id, trackID: trackID) else {
                throw CargoRemoteAPIError.notFound
            }
            return dataResponse(statusCode: 200, requestID: requestID, data: Data(playlist.utf8), contentType: "application/vnd.apple.mpegurl")
        }

        if resource.hasPrefix("subtitles/"), resource.hasSuffix(".vtt") {
            let trackID = String(resource.dropFirst("subtitles/".count).dropLast(".vtt".count))
            guard let data = await sessions.webVTTData(for: record.id, trackID: trackID) else {
                throw CargoRemoteAPIError.notFound
            }
            return dataResponse(statusCode: 200, requestID: requestID, data: data, contentType: "text/vtt; charset=utf-8")
        }

        if resource.hasPrefix("media."), record.mode == .direct,
           resource == "media.\(record.fileURL.pathExtension.lowercased())" {
            return try fileResponse(
                request,
                requestID: requestID,
                fileURL: record.fileURL,
                contentType: Self.mediaContentType(for: record.fileURL)
            )
        }

        guard record.mode == .hls,
              CargoHLSPlan.isMediaName(resource),
              let fileURL = await sessions.hlsFileURL(for: record.id, name: resource) else {
            throw CargoRemoteAPIError.notFound
        }
        // Fragmented MP4 (init.mp4, .m4s) for copied HEVC, MPEG-TS otherwise.
        let contentType = resource.hasSuffix(".ts") ? "video/mp2t" : "video/mp4"
        return try fileResponse(request, requestID: requestID, fileURL: fileURL, contentType: contentType)
    }

    /// The media requests of an HLS proxy session (live YouTube or extension HLS): master playlist,
    /// media playlists, captions, and each segment fetched on demand by the resident.
    private func liveStream(
        resource: String, record: CargoPlaybackSessionRecord, requestID: String
    ) async throws -> CargoAPIResponse {
        let playlistType = "application/vnd.apple.mpegurl"
        if resource == "master.m3u8" {
            guard let text = await sessions.liveMasterPlaylist(for: record.id) else { throw CargoRemoteAPIError.notFound }
            return dataResponse(statusCode: 200, requestID: requestID, data: Data(text.utf8), contentType: playlistType)
        }
        if resource.hasPrefix("subtitles/"), resource.hasSuffix(".m3u8") {
            let trackID = String(resource.dropFirst("subtitles/".count).dropLast(".m3u8".count))
            guard let playlist = await sessions.subtitlePlaylist(for: record.id, trackID: trackID) else {
                throw CargoRemoteAPIError.notFound
            }
            return dataResponse(statusCode: 200, requestID: requestID, data: Data(playlist.utf8), contentType: playlistType)
        }
        if resource.hasPrefix("subtitles/"), resource.hasSuffix(".vtt") {
            let trackID = String(resource.dropFirst("subtitles/".count).dropLast(".vtt".count))
            guard let data = await sessions.webVTTData(for: record.id, trackID: trackID) else {
                throw CargoRemoteAPIError.notFound
            }
            return dataResponse(statusCode: 200, requestID: requestID, data: data, contentType: "text/vtt; charset=utf-8")
        }
        if let track = CargoYouTubeLive.track(ofPlaylistName: resource) {
            guard let text = await sessions.livePlaylist(for: record.id, track: track) else {
                let message = record.youtube?.isExtensionStream == true
                    ? "The resident could not load the HLS stream playlist."
                    : "The resident could not load the live playlist from YouTube."
                throw CargoRemoteAPIError.playbackUnavailable(message)
            }
            return dataResponse(statusCode: 200, requestID: requestID, data: Data(text.utf8), contentType: playlistType)
        }
        guard CargoYouTubeLive.track(ofSegmentName: resource) != nil else { throw CargoRemoteAPIError.notFound }
        guard let segment = await sessions.liveSegment(for: record.id, name: resource) else {
            throw CargoRemoteAPIError.notFound
        }
        return dataResponse(statusCode: 200, requestID: requestID, data: segment.data, contentType: segment.contentType)
    }

    /// The one variant names its codecs and dynamic range (cargo#441), so
    /// AVPlayer picks the decoder and the HDR or Dolby Vision path before it
    /// loads a segment. When the file has seek previews, an I-frame stream
    /// names them (cargo#497), so the system scrubber shows frames.
    private func masterPlaylist(for record: CargoPlaybackSessionRecord, previews: CargoSeekPreviewIndex?) -> String {
        // An I-frame playlist needs version 4.
        var lines = ["#EXTM3U", previews == nil ? "#EXT-X-VERSION:3" : "#EXT-X-VERSION:4"]
        let variant = record.hlsVariant?.streamInfAttributes ?? ""
        if !record.subtitleTracks.isEmpty {
            // AVFoundation shows the language only, so the players read this name for their own list.
            let names = CargoSubtitleFiles.uniqueNames(record.subtitleTracks.map { track in
                [track.label, track.detail].compactMap { $0 }.joined(separator: CargoSubtitleFiles.nameSeparator)
            })
            for (track, name) in zip(record.subtitleTracks, names) {
                // This is how a system menu can say "English SDH".
                let characteristics = track.isHearingImpaired == true
                    ? ",CHARACTERISTICS=\"public.accessibility.transcribes-spoken-dialog,public.accessibility.describes-music-and-sound\""
                    : ""
                let language = track.language.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
                lines.append(
                    "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"captions\",NAME=\"\(name)\",LANGUAGE=\"\(language)\",DEFAULT=NO,AUTOSELECT=YES\(characteristics),URI=\"/v1/playback/stream/subtitles/\(track.id).m3u8?session=\(record.id)\""
                )
            }
            lines.append("#EXT-X-STREAM-INF:BANDWIDTH=8000000\(variant),SUBTITLES=\"captions\"")
        } else {
            lines.append("#EXT-X-STREAM-INF:BANDWIDTH=8000000\(variant)")
        }
        lines.append("/v1/playback/stream/playlist.m3u8?session=\(record.id)")
        if let previews {
            lines.append(CargoSeekPreviewPlan.streamInfLine(
                previews, uri: Self.prefix + CargoSeekPreviewPlan.playlistName + "?session=\(record.id)"
            ))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private func fileResponse(
        _ request: CargoAPIRequest,
        requestID: String,
        fileURL: URL,
        contentType: String
    ) throws -> CargoAPIResponse {
        let size = Int64((try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        guard size > 0 else {
            throw CargoRemoteAPIError.playbackUnavailable("This media file is empty or unavailable.")
        }
        var headers = playbackHeaders
        headers["Accept-Ranges"] = "bytes"

        switch TheaterByteRange.parse(header: request.headers["range"], fileSize: size) {
        case .unsatisfiable:
            headers["Content-Range"] = "bytes */\(size)"
            return CargoAPIResponse(statusCode: 416, requestID: requestID, body: Data(), contentType: contentType, headers: headers)
        case .full(let offset, let length):
            headers["Content-Length"] = String(length)
            let slice = TheaterFileSlice(fileURL: fileURL, offset: offset, length: length, totalSize: size)
            return CargoAPIResponse(
                statusCode: 200,
                requestID: requestID,
                body: Data(),
                contentType: contentType,
                headers: headers,
                fileSlice: request.method == "HEAD" ? nil : slice
            )
        case .partial(let offset, let length):
            headers["Content-Range"] = "bytes \(offset)-\(offset + length - 1)/\(size)"
            headers["Content-Length"] = String(length)
            let slice = TheaterFileSlice(fileURL: fileURL, offset: offset, length: length, totalSize: size)
            return CargoAPIResponse(
                statusCode: 206,
                requestID: requestID,
                body: Data(),
                contentType: contentType,
                headers: headers,
                fileSlice: request.method == "HEAD" ? nil : slice
            )
        }
    }

    private func dataResponse(statusCode: Int, requestID: String, data: Data, contentType: String) -> CargoAPIResponse {
        var headers = playbackHeaders
        headers["Content-Length"] = String(data.count)
        return CargoAPIResponse(statusCode: statusCode, requestID: requestID, body: data, contentType: contentType, headers: headers)
    }

    private var playbackHeaders: [String: String] {
        [
            "Cache-Control": "no-store",
            "Referrer-Policy": "no-referrer",
            "X-Content-Type-Options": "nosniff",
            "X-Robots-Tag": "noindex, nofollow, noarchive"
        ]
    }

    private static func mediaContentType(for fileURL: URL) -> String {
        switch fileURL.pathExtension.lowercased() {
        case "m4v": "video/x-m4v"
        case "mov": "video/quicktime"
        case "mp4": "video/mp4"
        default: "application/octet-stream"
        }
    }
}
