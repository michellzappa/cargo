import Foundation
import os

struct TheaterHTTPRequest: Sendable {
    let method: String
    let uri: String
    let headers: [String: String]
    let body: Data
    let remoteAddress: String

    var path: String {
        uri.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
            .first
            .map(String.init) ?? uri
    }

    func queryValue(named name: String) -> String? {
        URLComponents(string: "http://theater.local\(uri)")?
            .queryItems?
            .first(where: { $0.name == name })?
            .value
    }

    /// Extracts the real client address when fronted by Tailscale Funnel or a local reverse proxy.
    var clientAddress: String {
        if let forwarded = headers["x-forwarded-for"]?
            .split(separator: ",")
            .first
            .map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }),
           !forwarded.isEmpty {
            return forwarded
        }
        if let realIP = headers["x-real-ip"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !realIP.isEmpty {
            return realIP
        }
        return remoteAddress
    }
}

struct TheaterFileSlice: Sendable {
    let fileURL: URL
    let offset: Int64
    let length: Int64
    let totalSize: Int64
}

enum TheaterHTTPBody: Sendable {
    case empty
    case data(Data)
    case file(TheaterFileSlice)
}

struct TheaterHTTPResponse: Sendable {
    let statusCode: Int
    let contentType: String
    let headers: [String: String]
    let body: TheaterHTTPBody

    static func html(_ statusCode: Int, _ html: String) -> Self {
        Self(
            statusCode: statusCode,
            contentType: "text/html; charset=utf-8",
            headers: Self.baseSecurityHeaders,
            body: .data(Data(html.utf8))
        )
    }

    static func text(_ statusCode: Int, _ text: String, contentType: String = "text/plain; charset=utf-8") -> Self {
        Self(
            statusCode: statusCode,
            contentType: contentType,
            headers: Self.baseSecurityHeaders,
            body: .data(Data(text.utf8))
        )
    }

    static func json(_ statusCode: Int, _ data: Data) -> Self {
        Self(
            statusCode: statusCode,
            contentType: "application/json; charset=utf-8",
            headers: Self.baseSecurityHeaders,
            body: .data(data)
        )
    }

    static let baseSecurityHeaders: [String: String] = [
        "Cache-Control": "no-store",
        "Referrer-Policy": "no-referrer",
        "X-Content-Type-Options": "nosniff",
        "X-Robots-Tag": "noindex, nofollow, noarchive"
    ]
}

/// Abstracts share lookup and minimal tracking mutations so `TheaterRouter`
/// stays cleanly unit-testable without spinning up AppKit or a live coordinator.
@MainActor
protocol TheaterShareStore: AnyObject {
    func share(forToken token: String) -> TheaterShare?
    func resolveFileURL(for share: TheaterShare) -> URL?
    func recordViewerAccess(token: String, viewerHash: String, now: Date) -> TheaterAccessDecision
    func recordFullView(token: String, sessionID: String, itemIndex: Int, now: Date) -> Bool
    func recordDownload(token: String, now: Date)
}

enum TheaterAccessDecision: Equatable, Sendable {
    case allowed
    case viewerLimitReached
    case notFound
}

/// Parses HTTP `Range: bytes=start-end` headers for streaming video and resumable downloads.
enum TheaterByteRange {
    enum Result: Equatable, Sendable {
        case full(offset: Int64, length: Int64)
        case partial(offset: Int64, length: Int64)
        case unsatisfiable
    }

    static func parse(header: String?, fileSize: Int64) -> Result {
        guard let header = header?.trimmingCharacters(in: .whitespacesAndNewlines), !header.isEmpty else {
            return .full(offset: 0, length: fileSize)
        }
        guard fileSize > 0, header.lowercased().hasPrefix("bytes=") else {
            return .unsatisfiable
        }
        let spec = String(header.dropFirst("bytes=".count))
            .split(separator: ",", maxSplits: 1)
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        let parts = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return .unsatisfiable }

        let startStr = String(parts[0]).trimmingCharacters(in: .whitespaces)
        let endStr = String(parts[1]).trimmingCharacters(in: .whitespaces)

        if startStr.isEmpty {
            guard let suffix = Int64(endStr), suffix > 0 else { return .unsatisfiable }
            let length = min(suffix, fileSize)
            return .partial(offset: fileSize - length, length: length)
        }

        guard let start = Int64(startStr), start >= 0, start < fileSize else {
            return .unsatisfiable
        }

        let end: Int64
        if endStr.isEmpty {
            end = fileSize - 1
        } else {
            guard let parsedEnd = Int64(endStr), parsedEnd >= start else { return .unsatisfiable }
            end = min(parsedEnd, fileSize - 1)
        }
        return .partial(offset: start, length: end - start + 1)
    }
}

/// Routes all public Theater HTTP requests on the isolated Theater port.
/// Never touches Cargo's Control API or local credentials.
@MainActor
final class TheaterRouter {
    private let store: TheaterShareStore
    private let mediaEngine: TheaterMediaEngine
    private let clock: () -> Date
    private let logger = Logger(subsystem: "app.cargo.Cargo", category: "theater-http")

    init(
        store: TheaterShareStore,
        mediaEngine: TheaterMediaEngine = .shared,
        clock: @escaping () -> Date = Date.init
    ) {
        self.store = store
        self.mediaEngine = mediaEngine
        self.clock = clock
    }

    func handle(_ request: TheaterHTTPRequest) async -> TheaterHTTPResponse {
        let path = request.path

        if path == "/robots.txt" {
            return .text(200, "User-agent: *\nDisallow: /\n")
        }

        guard path.hasPrefix("/watch/") else {
            return .html(404, TheaterWebPlayer.renderStatusPage(
                title: "Not found",
                message: "This link does not exist."
            ))
        }

        let remainder = String(path.dropFirst("/watch/".count))
        let segments = remainder.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let token = segments.first, !token.isEmpty else {
            return .html(404, TheaterWebPlayer.renderStatusPage(
                title: "Not found",
                message: "This link does not exist."
            ))
        }

        guard let share = store.share(forToken: token) else {
            return .html(404, TheaterWebPlayer.renderStatusPage(
                title: "Screening not found",
                message: "This private link is invalid or has been removed."
            ))
        }

        let now = clock()
        let rootURL = store.resolveFileURL(for: share)
        let playableItems = rootURL.map { TheaterMediaEngine.discoverPlayableItems(at: $0) } ?? []
        let status = share.status(at: now, fileExists: !playableItems.isEmpty)

        let subPath = Array(segments.dropFirst())
        if subPath == ["beacon"] && request.method == "POST" {
            return handleBeacon(request: request, share: share, now: now)
        }

        switch status {
        case .active:
            break
        case .expired:
            return .html(410, TheaterWebPlayer.renderStatusPage(
                title: "Screening expired",
                message: "This private link has expired and is no longer available."
            ))
        case .viewLimitReached:
            return .html(410, TheaterWebPlayer.renderStatusPage(
                title: "View limit reached",
                message: "All allowed views for this private screening have been used."
            ))
        case .revoked:
            return .html(410, TheaterWebPlayer.renderStatusPage(
                title: "Screening ended",
                message: "The owner has ended this private screening."
            ))
        case .fileMissing:
            return .html(404, TheaterWebPlayer.renderStatusPage(
                title: "Media unavailable",
                message: "The shared file or folder is currently offline or unavailable."
            ))
        }

        // Minimal abuse protection: salted one-way hash of viewer address.
        let isPreviewFetch = subPath.isEmpty || subPath == ["og.png"] || subPath == ["artwork"]
        let isBot = isPreviewFetch && TheaterToken.isLinkPreviewBot(userAgent: request.headers["user-agent"])
        if !isBot {
            let viewerHash = TheaterToken.hashViewer(address: request.clientAddress, salt: share.viewerSalt)
            let decision = store.recordViewerAccess(token: share.token, viewerHash: viewerHash, now: now)
            if decision == .viewerLimitReached {
                logger.warning("viewer limit reached for token \(token.prefix(6), privacy: .public)")
                return .html(403, TheaterWebPlayer.renderStatusPage(
                    title: "Viewer limit reached",
                    message: "This private link has reached its maximum number of viewers."
                ))
            }
        }

        let requestedIndex = request.queryValue(named: "item").flatMap(Int.init) ?? 0
        guard playableItems.indices.contains(requestedIndex) else {
            return .html(404, TheaterWebPlayer.renderStatusPage(
                title: "Item not found",
                message: "The requested episode or file does not exist in this screening."
            ))
        }
        let activeItem = playableItems[requestedIndex]

        if subPath == ["og.png"] {
            guard request.method == "GET" || request.method == "HEAD" else {
                return .text(405, "Method not allowed")
            }
            return await handleOGImage(
                share: share,
                activeItem: activeItem,
                allItems: playableItems,
                headOnly: request.method == "HEAD"
            )
        }

        if subPath == ["artwork"] {
            guard request.method == "GET" || request.method == "HEAD" else {
                return .text(405, "Method not allowed")
            }
            return await handleArtwork(share: share, activeItem: activeItem, headOnly: request.method == "HEAD")
        }

        if subPath.isEmpty {
            guard request.method == "GET" || request.method == "HEAD" else {
                return .text(405, "Method not allowed")
            }
            return await handlePlayerPage(
                request: request,
                share: share,
                activeItem: activeItem,
                allItems: playableItems,
                headOnly: request.method == "HEAD"
            )
        }

        if subPath == ["stream"] {
            guard request.method == "GET" || request.method == "HEAD" else {
                return .text(405, "Method not allowed")
            }
            switch await mediaEngine.streamState(for: activeItem.fileURL) {
            case .original:
                return serveMediaFile(
                    fileURL: activeItem.fileURL,
                    request: request,
                    asAttachment: false,
                    downloadFilename: nil
                )
            case .ready(let copy):
                return serveMediaFile(
                    fileURL: copy,
                    request: request,
                    asAttachment: false,
                    downloadFilename: nil,
                    contentTypeOverride: "video/mp4"
                )
            case .preparing:
                var headers = TheaterHTTPResponse.baseSecurityHeaders
                headers["Retry-After"] = "5"
                return TheaterHTTPResponse(
                    statusCode: 503,
                    contentType: "text/plain; charset=utf-8",
                    headers: headers,
                    body: .data(Data("Stream is being prepared.".utf8))
                )
            case .failed:
                return .text(500, "Stream could not be prepared.")
            }
        }

        if subPath == ["download"] {
            guard request.method == "GET" || request.method == "HEAD" else {
                return .text(405, "Method not allowed")
            }
            guard share.allowDownload else {
                return .html(403, TheaterWebPlayer.renderStatusPage(
                    title: "Downloads disabled",
                    message: "Downloading is not enabled for this screening."
                ))
            }
            if request.method == "GET" && isInitialDownloadRequest(request) {
                store.recordDownload(token: share.token, now: now)
            }
            return serveMediaFile(
                fileURL: activeItem.fileURL,
                request: request,
                asAttachment: true,
                downloadFilename: activeItem.fileName
            )
        }

        // /watch/<token>/subtitles/<id>.vtt
        if subPath.count == 2, subPath[0] == "subtitles" {
            guard request.method == "GET" || request.method == "HEAD" else {
                return .text(405, "Method not allowed")
            }
            let rawID = subPath[1]
            let trackID = rawID.hasSuffix(".vtt") ? String(rawID.dropLast(4)) : rawID
            return await handleSubtitleVTT(
                token: share.token,
                itemIndex: activeItem.index,
                fileURL: activeItem.fileURL,
                trackID: trackID,
                headOnly: request.method == "HEAD"
            )
        }

        // /watch/<token>/subtitles/<id>/download
        if subPath.count == 3, subPath[0] == "subtitles", subPath[2] == "download" {
            guard request.method == "GET" || request.method == "HEAD" else {
                return .text(405, "Method not allowed")
            }
            guard share.allowDownload else {
                return .text(403, "Downloads disabled")
            }
            return await handleSubtitleDownload(
                fileURL: activeItem.fileURL,
                trackID: subPath[1],
                request: request
            )
        }

        return .html(404, TheaterWebPlayer.renderStatusPage(
            title: "Not found",
            message: "The requested resource does not exist."
        ))
    }

    // MARK: - Route handlers

    private func handlePlayerPage(
        request: TheaterHTTPRequest,
        share: TheaterShare,
        activeItem: TheaterPlayableItem,
        allItems: [TheaterPlayableItem],
        headOnly: Bool
    ) async -> TheaterHTTPResponse {
        let probe = await mediaEngine.probe(fileURL: activeItem.fileURL)
        let subtitles = await mediaEngine.subtitleTracks(for: activeItem.fileURL)
        let ffmpegAvailable = TheaterMediaEngine.ffmpegPath() != nil
        let streamState = await mediaEngine.streamState(for: activeItem.fileURL)
        if streamState == .preparing {
            return .html(503, TheaterWebPlayer.renderStatusPage(
                title: "Getting the movie ready",
                message: "Cargo is preparing a smooth copy for streaming. This page reloads on its own.",
                refreshSeconds: 5
            ))
        }
        let warning: String?
        if !probe.isDirectPlayCompatible && !ffmpegAvailable {
            warning = share.allowDownload
                ? "This \(probe.containerFormat.uppercased()) file may not play in all browsers because ffmpeg is not installed on the host Mac. You can download it below to watch in VLC."
                : "This \(probe.containerFormat.uppercased()) file may not play in all browsers because ffmpeg is not installed on the host Mac."
        } else {
            warning = nil
        }

        // Poster precedence: your TMDB match or the Library, then the file's own artwork (#395).
        var posterURL = share.posterURL
        if posterURL?.isEmpty != false {
            if await localArtwork(share: share, item: activeItem, probe: probe, makeFrame: false) != nil {
                posterURL = "/watch/\(share.token)/artwork?item=\(activeItem.index)"
            } else {
                // The video frame can take seconds. Make it now, so the next load shows it.
                let root = share.isCollection ? store.resolveFileURL(for: share) : nil
                let video = activeItem.fileURL
                let cover = probe.coverStreamIndex
                Task.detached(priority: .utility) {
                    _ = await TheaterLocalMetadata.artwork(video: video, collectionRoot: root, coverStreamIndex: cover, makeFrame: true)
                }
            }
        }

        let html = TheaterWebPlayer.renderPlayerPage(.init(
            token: share.token,
            publicOrigin: Self.publicOrigin(from: request),
            title: share.title,
            subtitle: share.subtitle,
            year: share.year,
            overview: share.overview,
            rating: share.rating,
            posterURL: posterURL,
            activeItem: activeItem,
            allItems: allItems,
            fileSizeBytes: probe.fileSizeBytes,
            durationSeconds: probe.durationSeconds,
            resolutionLabel: probe.resolutionLabel,
            directPlayWarning: warning,
            allowDownload: share.allowDownload,
            expiresAt: share.expiresAt,
            remainingViews: share.remainingViews,
            maxFullViews: share.maxFullViews,
            subtitles: subtitles
        ))

        if headOnly {
            return TheaterHTTPResponse(
                statusCode: 200,
                contentType: "text/html; charset=utf-8",
                headers: TheaterHTTPResponse.baseSecurityHeaders,
                body: .empty
            )
        }
        return .html(200, html)
    }

    private func localArtwork(
        share: TheaterShare, item: TheaterPlayableItem, probe: TheaterMediaProbe, makeFrame: Bool
    ) async -> TheaterLocalMetadata.Artwork? {
        await TheaterLocalMetadata.artwork(
            video: item.fileURL,
            collectionRoot: share.isCollection ? store.resolveFileURL(for: share) : nil,
            coverStreamIndex: probe.coverStreamIndex,
            makeFrame: makeFrame
        )
    }

    /// `/watch/<token>/artwork`: the file's own picture for the poster, a sidecar image, an embedded
    /// cover or a video frame. Link-preview bots may fetch it without using a viewer slot.
    private func handleArtwork(
        share: TheaterShare, activeItem: TheaterPlayableItem, headOnly: Bool
    ) async -> TheaterHTTPResponse {
        let probe = await mediaEngine.probe(fileURL: activeItem.fileURL)
        guard let artwork = await localArtwork(share: share, item: activeItem, probe: probe, makeFrame: true) else {
            return .text(404, "No artwork")
        }
        var headers = TheaterHTTPResponse.baseSecurityHeaders
        headers["Cache-Control"] = "private, max-age=300"
        return TheaterHTTPResponse(
            statusCode: 200,
            contentType: artwork.contentType,
            headers: headers,
            body: headOnly ? .empty : .data(artwork.data)
        )
    }

    private func handleOGImage(
        share: TheaterShare,
        activeItem: TheaterPlayableItem,
        allItems: [TheaterPlayableItem],
        headOnly: Bool
    ) async -> TheaterHTTPResponse {
        let probe = await mediaEngine.probe(fileURL: activeItem.fileURL)
        var metaParts: [String] = []
        if let year = share.year { metaParts.append(String(year)) }
        if let rating = share.rating, rating > 0 { metaParts.append(String(format: "%.1f ★", rating)) }
        if let res = probe.resolutionLabel { metaParts.append(res) }
        if let duration = probe.durationSeconds, duration > 0 {
            let total = Int(duration.rounded())
            let h = total / 3600
            let m = (total % 3600) / 60
            metaParts.append(h > 0 ? "\(h)h \(m)m" : "\(max(1, m))m")
        }
        let eyebrow = allItems.count > 1
            ? "Private Screening · \(allItems.count) Files"
            : "Private Screening"

        // The preview card uses the TMDB or Library poster, else the file's own artwork.
        var localPoster: Data?
        if share.posterURL?.isEmpty != false {
            localPoster = await localArtwork(share: share, item: activeItem, probe: probe, makeFrame: true)?.data
        }
        guard let png = await TheaterOGImage.renderPNG(
            title: share.title,
            eyebrow: eyebrow,
            metaLine: metaParts.joined(separator: "  ·  "),
            overview: share.overview,
            posterURLString: share.posterURL,
            posterData: localPoster
        ) else {
            return .text(500, "Could not render preview image.")
        }

        var headers = TheaterHTTPResponse.baseSecurityHeaders
        headers["Cache-Control"] = "private, max-age=300"
        return TheaterHTTPResponse(
            statusCode: 200,
            contentType: "image/png",
            headers: headers,
            body: headOnly ? .empty : .data(png)
        )
    }

    private static func publicOrigin(from request: TheaterHTTPRequest) -> String? {
        let host = (request.headers["x-forwarded-host"] ?? request.headers["host"])?
            .split(separator: ",")
            .first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let host, !host.isEmpty else { return nil }
        let forwardedProto = request.headers["x-forwarded-proto"]?
            .split(separator: ",")
            .first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let scheme: String
        if let forwardedProto, ["http", "https"].contains(forwardedProto) {
            scheme = forwardedProto
        } else if host.hasSuffix(".ts.net") && !host.contains(":") {
            scheme = "https"
        } else {
            scheme = "http"
        }
        return "\(scheme)://\(host)"
    }

    private func handleSubtitleVTT(
        token: String,
        itemIndex: Int,
        fileURL: URL,
        trackID: String,
        headOnly: Bool
    ) async -> TheaterHTTPResponse {
        let tracks = await mediaEngine.subtitleTracks(for: fileURL)
        guard let track = tracks.first(where: { $0.id == trackID }),
              let vtt = await mediaEngine.webVTTData(for: track, videoURL: fileURL, token: token, itemIndex: itemIndex) else {
            return .text(404, "Subtitle track not found.")
        }
        return TheaterHTTPResponse(
            statusCode: 200,
            contentType: "text/vtt; charset=utf-8",
            headers: TheaterHTTPResponse.baseSecurityHeaders,
            body: headOnly ? .empty : .data(vtt)
        )
    }

    private func handleSubtitleDownload(
        fileURL: URL,
        trackID: String,
        request: TheaterHTTPRequest
    ) async -> TheaterHTTPResponse {
        let tracks = await mediaEngine.subtitleTracks(for: fileURL)
        guard let track = tracks.first(where: { $0.id == trackID && $0.source == .sidecar }),
              let localPath = track.localPath else {
            return .text(404, "Subtitle file not found.")
        }
        let subURL = URL(fileURLWithPath: localPath)
        return serveMediaFile(
            fileURL: subURL,
            request: request,
            asAttachment: true,
            downloadFilename: subURL.lastPathComponent,
            contentTypeOverride: "text/plain; charset=utf-8"
        )
    }

    private func handleBeacon(
        request: TheaterHTTPRequest,
        share: TheaterShare,
        now: Date
    ) -> TheaterHTTPResponse {
        guard share.revokedAt == nil else {
            return .json(410, Data(#"{"ok":false}"#.utf8))
        }
        struct BeaconPayload: Decodable {
            let event: String
            let sessionID: String
            let itemIndex: Int?
        }
        guard let payload = try? JSONDecoder().decode(BeaconPayload.self, from: request.body),
              payload.event == "complete",
              !payload.sessionID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .json(400, Data(#"{"ok":false}"#.utf8))
        }
        let counted = store.recordFullView(
            token: share.token,
            sessionID: payload.sessionID,
            itemIndex: payload.itemIndex ?? 0,
            now: now
        )
        let body = Data(#"{"ok":true,"counted":\#(counted ? "true" : "false")}"#.utf8)
        return .json(200, body)
    }

    // MARK: - File serving with Range support

    private func serveMediaFile(
        fileURL: URL,
        request: TheaterHTTPRequest,
        asAttachment: Bool,
        downloadFilename: String?,
        contentTypeOverride: String? = nil
    ) -> TheaterHTTPResponse {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let sizeNumber = attrs[.size] as? NSNumber else {
            return .text(404, "File not found.")
        }
        let totalSize = sizeNumber.int64Value
        let contentType = contentTypeOverride ?? Self.mimeType(for: fileURL)

        var headers = TheaterHTTPResponse.baseSecurityHeaders
        headers["Accept-Ranges"] = "bytes"
        if asAttachment, let downloadFilename {
            let safe = downloadFilename.replacingOccurrences(of: "\"", with: "")
            headers["Content-Disposition"] = "attachment; filename=\"\(safe)\""
        }

        let range = TheaterByteRange.parse(header: request.headers["range"], fileSize: totalSize)
        switch range {
        case .unsatisfiable:
            headers["Content-Range"] = "bytes */\(totalSize)"
            return TheaterHTTPResponse(
                statusCode: 416,
                contentType: "text/plain; charset=utf-8",
                headers: headers,
                body: .empty
            )
        case .full(let offset, let length):
            headers["Content-Length"] = String(length)
            return TheaterHTTPResponse(
                statusCode: 200,
                contentType: contentType,
                headers: headers,
                body: request.method == "HEAD"
                    ? .empty
                    : .file(TheaterFileSlice(fileURL: fileURL, offset: offset, length: length, totalSize: totalSize))
            )
        case .partial(let offset, let length):
            let end = offset + length - 1
            headers["Content-Length"] = String(length)
            headers["Content-Range"] = "bytes \(offset)-\(end)/\(totalSize)"
            return TheaterHTTPResponse(
                statusCode: 206,
                contentType: contentType,
                headers: headers,
                body: request.method == "HEAD"
                    ? .empty
                    : .file(TheaterFileSlice(fileURL: fileURL, offset: offset, length: length, totalSize: totalSize))
            )
        }
    }

    private func isInitialDownloadRequest(_ request: TheaterHTTPRequest) -> Bool {
        guard let range = request.headers["range"]?.lowercased() else { return true }
        return range.hasPrefix("bytes=0-")
    }

    static func mimeType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "mp4", "m4v": "video/mp4"
        case "mov": "video/quicktime"
        case "webm": "video/webm"
        case "mkv": "video/x-matroska"
        case "ts": "video/mp2t"
        case "m3u8": "application/vnd.apple.mpegurl"
        case "vtt": "text/vtt; charset=utf-8"
        case "srt": "application/x-subrip; charset=utf-8"
        case "avi": "video/x-msvideo"
        default: "application/octet-stream"
        }
    }
}
