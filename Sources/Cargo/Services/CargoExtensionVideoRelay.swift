import CargoRemoteKit
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

enum CargoExtensionVideoRelayError: LocalizedError, Equatable, Sendable {
    case invalidURL
    case blockedAddress
    case redirectBlocked
    case unsupportedFormat
    case playlistUnavailable
    case toolMissing(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL, .blockedAddress:
            "The extension returned a stream address that Cargo does not allow."
        case .redirectBlocked:
            "The upstream stream redirected to another address. Cargo blocks stream redirects."
        case .unsupportedFormat:
            "Cargo cannot play this stream format."
        case .playlistUnavailable:
            "Cargo could not load the HLS stream playlist."
        case .toolMissing(let tool):
            "Play now needs \(tool) on the resident Mac. Install it with: brew install \(tool)"
        }
    }
}

private final class CargoRelayRedirectBlocker: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = CargoRelayRedirectBlocker()

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// Validates and proxies public HTTPS media streams resolved by cargo.ext.v1 video sources.
/// Keeps upstream URLs and headers on the resident, blocks private/loopback DNS answers, and refuses redirects.
enum CargoExtensionVideoRelay {
    static let defaultTimeoutSeconds: TimeInterval = 15
    static let maxPlaylistBytes = 4 * 1024 * 1024
    static let maxSegmentBytes = 32 * 1024 * 1024
    static let maxCaptionBytes = 4 * 1024 * 1024

    private static let relaySession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    /// Validates static URL constraints AND resolves DNS to ensure every address is public.
    static func validatePublicURL(
        _ raw: String,
        lookupAddresses: @escaping @Sendable (String) async -> [String] = systemLookupAddresses
    ) async throws -> URL {
        guard let clean = CargoExtensionProtocol.sanitizePublicHTTPSURL(raw),
              let url = URL(string: clean),
              let host = url.host else {
            throw CargoExtensionVideoRelayError.invalidURL
        }
        let addresses = await lookupAddresses(host)
        guard !addresses.isEmpty, addresses.allSatisfy(isPublicIPAddress) else {
            throw CargoExtensionVideoRelayError.blockedAddress
        }
        return url
    }

    static func isPublicIPAddress(_ rawAddress: String) -> Bool {
        var address = rawAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if let zone = address.firstIndex(of: "%") {
            address = String(address[..<zone])
        }
        var addr4 = in_addr()
        if address.withCString({ inet_pton(AF_INET, $0, &addr4) }) == 1 {
            return !CargoExtensionProtocol.isPrivateOrSpecialIPv4(UInt32(bigEndian: addr4.s_addr))
        }
        var addr6 = in6_addr()
        if address.withCString({ inet_pton(AF_INET6, $0, &addr6) }) == 1 {
            let bytes = withUnsafeBytes(of: addr6) { Array($0) }
            guard bytes.count == 16 else { return false }
            let isAllZero = bytes.allSatisfy { $0 == 0 }
            let isLoopback = bytes.dropLast().allSatisfy { $0 == 0 } && bytes[15] == 1
            if isAllZero || isLoopback { return false }
            if bytes[0] == 0xFF { return false } // Multicast ff00::/8
            if (bytes[0] & 0xFE) == 0xFC { return false } // ULA fc00::/7
            if bytes[0] == 0xFE, (bytes[1] & 0xC0) == 0x80 { return false } // Link-local fe80::/10
            let isPrefixZero = bytes[0..<10].allSatisfy { $0 == 0 }
            let isMapped = isPrefixZero && bytes[10] == 0xFF && bytes[11] == 0xFF
            let isCompatible = isPrefixZero && bytes[10] == 0 && bytes[11] == 0
            if isMapped || isCompatible {
                let embedded = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16)
                    | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
                return !CargoExtensionProtocol.isPrivateOrSpecialIPv4(embedded)
            }
            return true
        }
        return false
    }

    static let systemLookupAddresses: @Sendable (String) async -> [String] = { host in
        await Task.detached(priority: .utility) { () -> [String] in
            var hints = addrinfo()
            hints.ai_family = AF_UNSPEC
            hints.ai_socktype = SOCK_STREAM
            var result: UnsafeMutablePointer<addrinfo>?
            let status = getaddrinfo(host, nil, &hints, &result)
            guard status == 0, let head = result else { return [] }
            defer { freeaddrinfo(head) }

            var addresses: [String] = []
            var cursor: UnsafeMutablePointer<addrinfo>? = head
            while let ptr = cursor {
                defer { cursor = ptr.pointee.ai_next }
                guard let addr = ptr.pointee.ai_addr else { continue }
                var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let rc = getnameinfo(
                    addr,
                    ptr.pointee.ai_addrlen,
                    &buffer,
                    socklen_t(buffer.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                guard rc == 0 else { continue }
                let text = buffer.withUnsafeBufferPointer { ptr -> String in
                    let bytes = ptr.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
                    return String(decoding: bytes, as: UTF8.self)
                }
                if !text.isEmpty, !addresses.contains(text) {
                    addresses.append(text)
                }
            }
            return addresses
        }.value
    }

    static func allowlistedHeaders(_ raw: [String: String]) -> [String: String] {
        var clean: [String: String] = [:]
        for (key, value) in raw {
            let lower = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard CargoExtensionProtocol.allowedStreamHeaderNames.contains(lower) else { continue }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  trimmed.count <= 512,
                  trimmed.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F }) else {
                continue
            }
            let outputKey = lower == "user-agent" ? "User-Agent" : "Referer"
            clean[outputKey] = trimmed
        }
        return clean
    }

    /// Redirect-blocking public HTTPS fetch for HLS playlists, segments, and captions.
    static func safeFetch(
        _ url: URL,
        headers: [String: String],
        maxBytes: Int = maxSegmentBytes,
        lookupAddresses: @escaping @Sendable (String) async -> [String] = systemLookupAddresses
    ) async -> CargoYouTubeLiveResponse? {
        guard (try? await validatePublicURL(url.absoluteString, lookupAddresses: lookupAddresses)) != nil else {
            return nil
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = defaultTimeoutSeconds
        request.cachePolicy = .reloadIgnoringLocalCacheData
        for (key, value) in allowlistedHeaders(headers) {
            request.setValue(value, forHTTPHeaderField: key)
        }
        do {
            let (bytes, response) = try await relaySession.bytes(for: request, delegate: CargoRelayRedirectBlocker.shared)
            guard let http = response as? HTTPURLResponse else {
                bytes.task.cancel()
                return nil
            }
            if (300..<400).contains(http.statusCode) {
                bytes.task.cancel()
                return nil
            }
            if http.expectedContentLength > Int64(maxBytes) {
                bytes.task.cancel()
                return nil
            }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxBytes {
                    bytes.task.cancel()
                    return nil
                }
            }
            return CargoYouTubeLiveResponse(
                data: data,
                status: http.statusCode,
                contentType: http.value(forHTTPHeaderField: "Content-Type")
            )
        } catch {
            return nil
        }
    }

    /// Confirms an MP4/WebM URL is public and does not emit HTTP redirects before handing it to ffmpeg.
    static func preflightNoRedirect(
        _ url: URL,
        headers: [String: String],
        lookupAddresses: @escaping @Sendable (String) async -> [String] = systemLookupAddresses
    ) async throws {
        let verified = try await validatePublicURL(url.absoluteString, lookupAddresses: lookupAddresses)
        var request = URLRequest(url: verified)
        request.httpMethod = "HEAD"
        request.timeoutInterval = defaultTimeoutSeconds
        request.cachePolicy = .reloadIgnoringLocalCacheData
        for (key, value) in allowlistedHeaders(headers) {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if let (_, response) = try? await relaySession.data(for: request, delegate: CargoRelayRedirectBlocker.shared),
           let http = response as? HTTPURLResponse {
            if (300..<400).contains(http.statusCode) {
                throw CargoExtensionVideoRelayError.redirectBlocked
            }
            if http.statusCode != 405 {
                return
            }
        }
        var rangeRequest = URLRequest(url: verified)
        rangeRequest.httpMethod = "GET"
        rangeRequest.timeoutInterval = defaultTimeoutSeconds
        rangeRequest.cachePolicy = .reloadIgnoringLocalCacheData
        rangeRequest.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        for (key, value) in allowlistedHeaders(headers) {
            rangeRequest.setValue(value, forHTTPHeaderField: key)
        }
        let (bytes, response) = try await relaySession.bytes(for: rangeRequest, delegate: CargoRelayRedirectBlocker.shared)
        bytes.task.cancel()
        if let http = response as? HTTPURLResponse, (300..<400).contains(http.statusCode) {
            throw CargoExtensionVideoRelayError.redirectBlocked
        }
    }

    /// Resolves a verified `CargoExtensionVideoResolveResponse` into an internal playback stream + markers.
    static func prepareStream(
        target: CargoExtensionVideoPlayID.Target,
        resolved: CargoExtensionVideoResolveResponse,
        title: String? = nil,
        lookupAddresses: @escaping @Sendable (String) async -> [String] = systemLookupAddresses,
        fetcher: @escaping @Sendable (URL, [String: String], Int) async -> CargoYouTubeLiveResponse? = { url, headers, limit in
            await safeFetch(url, headers: headers, maxBytes: limit)
        },
        ffmpegAvailable: @Sendable () -> Bool = { TheaterMediaEngine.ffmpegPath() != nil }
    ) async throws -> (stream: CargoYouTubeStream, skipSegments: [CargoSkipSegment], subtitles: [TheaterSubtitleTrack], captionURLs: [String: URL]) {
        guard let sanitized = resolved.sanitized() else {
            throw CargoExtensionVideoRelayError.blockedAddress
        }
        let cleanHeaders = allowlistedHeaders(sanitized.headers)
        let primaryURL = try await validatePublicURL(sanitized.videoURL, lookupAddresses: lookupAddresses)
        let secondaryAudioURL: URL? = if let rawAudio = sanitized.audioURL {
            try await validatePublicURL(rawAudio, lookupAddresses: lookupAddresses)
        } else {
            nil
        }

        var validatedCaptions: [TheaterSubtitleTrack] = []
        var captionURLs: [String: URL] = [:]
        for (index, caption) in sanitized.captions.enumerated() {
            guard let capURL = try? await validatePublicURL(caption.url, lookupAddresses: lookupAddresses) else { continue }
            let trackID = "extcap-\(index)"
            let label = caption.label ?? caption.language.uppercased()
            let track = TheaterSubtitleTrack(
                id: trackID,
                label: label,
                language: caption.language,
                source: .sidecar,
                localPath: nil,
                streamIndex: nil,
                originalExtension: "vtt"
            )
            validatedCaptions.append(track)
            captionURLs[trackID] = capURL
        }

        let skipSegments = sanitized.skipSegments.map {
            CargoSkipSegment(start: $0.startSeconds, end: $0.endSeconds, category: $0.kind ?? "intro", source: "extension")
        }

        let displayTitle = title.flatMap { CargoExtensionProtocol.sanitizeText($0, maxLength: 240) } ?? target.videoID

        switch sanitized.format {
        case .hls:
            guard let response = await fetcher(primaryURL, cleanHeaders, maxPlaylistBytes),
                  (200..<300).contains(response.status),
                  let text = String(data: response.data, encoding: .utf8),
                  text.hasPrefix("#EXTM3U") else {
                throw CargoExtensionVideoRelayError.playlistUnavailable
            }
            let selection = selectHLSVariants(from: text, base: primaryURL)
            let chosenVideoURL = try await validatePublicURL(selection.videoURL.absoluteString, lookupAddresses: lookupAddresses)
            let chosenAudioURL: URL? = if let audio = selection.audioURL ?? secondaryAudioURL {
                try await validatePublicURL(audio.absoluteString, lookupAddresses: lookupAddresses)
            } else {
                nil
            }
            let stream = CargoYouTubeStream(
                videoID: CargoExtensionVideoPlayID.id(
                    extensionID: target.extensionID,
                    sourceID: target.sourceID,
                    videoID: target.videoID
                ),
                title: displayTitle,
                durationSeconds: Double(sanitized.durationSeconds ?? 0),
                videoURL: chosenVideoURL,
                audioURL: chosenAudioURL,
                headers: cleanHeaders,
                width: nil,
                height: nil,
                isLive: sanitized.isLive,
                bitsPerSecond: selection.bandwidth,
                audioIsAAC: true,
                isExtensionStream: true,
                useHLSProxy: true
            )
            return (stream, skipSegments, validatedCaptions, captionURLs)

        case .mp4, .webm:
            guard ffmpegAvailable() else {
                throw CargoExtensionVideoRelayError.toolMissing("ffmpeg")
            }
            try await preflightNoRedirect(primaryURL, headers: cleanHeaders, lookupAddresses: lookupAddresses)
            if let secondaryAudioURL {
                try await preflightNoRedirect(secondaryAudioURL, headers: cleanHeaders, lookupAddresses: lookupAddresses)
            }
            let duration = Double(sanitized.durationSeconds ?? 0)
            guard duration > 0 else {
                throw CargoExtensionVideoRelayError.unsupportedFormat
            }
            let stream = CargoYouTubeStream(
                videoID: CargoExtensionVideoPlayID.id(
                    extensionID: target.extensionID,
                    sourceID: target.sourceID,
                    videoID: target.videoID
                ),
                title: displayTitle,
                durationSeconds: duration,
                videoURL: primaryURL,
                audioURL: secondaryAudioURL,
                headers: cleanHeaders,
                width: nil,
                height: nil,
                isLive: false,
                bitsPerSecond: nil,
                audioIsAAC: sanitized.format == .mp4,
                isExtensionStream: true,
                useHLSProxy: false
            )
            return (stream, skipSegments, validatedCaptions, captionURLs)
        }
    }

    static func arePublicSegmentURLs(_ segments: [String: URL]) -> Bool {
        segments.values.allSatisfy { CargoExtensionProtocol.sanitizePublicHTTPSURL($0.absoluteString) != nil }
    }

    private struct HLSSelection {
        let videoURL: URL
        let audioURL: URL?
        let bandwidth: Int?
    }

    private static func selectHLSVariants(from playlist: String, base: URL) -> HLSSelection {
        let lines = playlist.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var audioByGroup: [String: URL] = [:]
        var variants: [(bandwidth: Int, audioGroup: String?, url: URL)] = []

        var pendingBandwidth: Int?
        var pendingAudioGroup: String?
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if line.hasPrefix("#EXT-X-MEDIA:") && line.contains("TYPE=AUDIO") {
                if let group = attribute("GROUP-ID", in: line),
                   let uri = attribute("URI", in: line),
                   let resolved = URL(string: uri, relativeTo: base)?.absoluteURL,
                   audioByGroup[group] == nil {
                    audioByGroup[group] = resolved
                }
            } else if line.hasPrefix("#EXT-X-STREAM-INF:") {
                pendingBandwidth = attribute("BANDWIDTH", in: line).flatMap(Int.init) ?? 0
                pendingAudioGroup = attribute("AUDIO", in: line)
            } else if !line.hasPrefix("#"), let bandwidth = pendingBandwidth {
                if let resolved = URL(string: line, relativeTo: base)?.absoluteURL {
                    variants.append((bandwidth: bandwidth, audioGroup: pendingAudioGroup, url: resolved))
                }
                pendingBandwidth = nil
                pendingAudioGroup = nil
            }
        }
        guard let best = variants.max(by: { $0.bandwidth < $1.bandwidth }) else {
            return HLSSelection(videoURL: base, audioURL: nil, bandwidth: nil)
        }
        let audioURL = best.audioGroup.flatMap { audioByGroup[$0] }
        return HLSSelection(
            videoURL: best.url,
            audioURL: audioURL,
            bandwidth: best.bandwidth > 0 ? best.bandwidth : nil
        )
    }

    private static func attribute(_ name: String, in line: String) -> String? {
        if let range = line.range(of: "\(name)=\"[^\"]*\"", options: .regularExpression) {
            let prefixCount = name.count + 2
            return String(line[range].dropFirst(prefixCount).dropLast())
        }
        if let range = line.range(of: "\(name)=[^,\\s]+", options: .regularExpression) {
            let prefixCount = name.count + 1
            return String(line[range].dropFirst(prefixCount))
        }
        return nil
    }
}
