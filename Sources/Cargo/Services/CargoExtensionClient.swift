import CargoRemoteKit
import Foundation
import os

enum CargoExtensionClientError: LocalizedError, Equatable, Sendable {
    case invalidBaseURL(String)
    case nonLoopbackNotAllowed(String)
    case invalidIdentifier(String)
    case invalidManifest(String)
    case redirectBlocked
    case responseTooLarge
    case httpError(statusCode: Int, code: String?, message: String)
    case malformedResponse(String)
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL(let detail):
            "The extension URL is not valid: \(detail)"
        case .nonLoopbackNotAllowed(let host):
            "\(host) is not on this Mac. Add the extension again with --allow-remote to connect to it."
        case .invalidIdentifier(let id):
            "\(id) is not a valid extension identifier."
        case .invalidManifest(let reason):
            "The extension sent a manifest that Cargo cannot use: \(reason)"
        case .redirectBlocked:
            "The extension sent an HTTP redirect. Cargo does not follow redirects from extensions."
        case .responseTooLarge:
            "The extension answer is larger than 2 MB."
        case .httpError(let statusCode, _, let message):
            "The extension answered HTTP \(statusCode): \(message)"
        case .malformedResponse(let detail):
            "The extension sent JSON that Cargo cannot read: \(detail)"
        case .transport(let detail):
            "Cargo could not reach the extension: \(detail)"
        }
    }

    /// The text that paired clients see in the snapshot. It never names a host or a URL.
    var publicDescription: String {
        switch self {
        case .invalidBaseURL, .nonLoopbackNotAllowed:
            "The extension address is not allowed."
        case .transport:
            "Cargo could not reach the extension."
        case .invalidIdentifier, .invalidManifest, .redirectBlocked, .responseTooLarge, .malformedResponse, .httpError:
            errorDescription ?? "The extension failed."
        }
    }
}

/// Refuses every redirect, so a request never leaves the registered extension.
private final class CargoExtensionRedirectBlocker: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = CargoExtensionRedirectBlocker()

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// Speaks cargo.ext.v1 (ADR 0004) to one extension at a time. It holds no state: the registry
/// passes the base URL and the token on each call. Every request has `X-Cargo-Protocol: 1`,
/// a bearer token when one is set, no redirects, a 2 MB answer cap and a 5 s timeout (15 s for
/// title actions). Hooks retry 3 times on a network error, HTTP 429 or HTTP 5xx.
final class CargoExtensionClient: Sendable {
    private static let logger = Logger(subsystem: "app.cargo.Cargo", category: "extensions")

    private let session: URLSession
    private let maxResponseBytes: Int
    private let hookRetryDelays: [Duration]

    init(
        session: URLSession? = nil,
        maxResponseBytes: Int = CargoExtensionProtocol.maxResponseBytes,
        hookRetryDelays: [Duration] = [.milliseconds(250), .milliseconds(750), .seconds(2)]
    ) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpCookieStorage = nil
            configuration.httpShouldSetCookies = false
            configuration.urlCache = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            // An extension on this Mac or on the tailnet never needs a system proxy.
            configuration.connectionProxyDictionary = [:]
            self.session = URLSession(configuration: configuration)
        }
        self.maxResponseBytes = max(1024, maxResponseBytes)
        self.hookRetryDelays = hookRetryDelays
    }

    // MARK: - Address rules

    static func isLoopbackHost(_ rawHost: String) -> Bool {
        var host = rawHost.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("["), host.hasSuffix("]"), host.count >= 2 {
            host = String(host.dropFirst().dropLast())
        }
        if host == "localhost" || host == "::1" || host == "0:0:0:0:0:0:0:1" {
            return true
        }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4
            && UInt8(octets[0]) == 127
            && octets.dropFirst().allSatisfy { UInt8($0) != nil }
    }

    /// An `http` or `https` URL with a host, no credentials, no query and no fragment. A host that
    /// is not this Mac needs `allowNonLoopback`, which the person sets on purpose.
    static func validatedBaseURL(_ raw: String, allowNonLoopback: Bool) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 2048,
              var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw CargoExtensionClientError.invalidBaseURL("Use an http:// or https:// URL.")
        }
        guard components.user == nil, components.password == nil else {
            throw CargoExtensionClientError.invalidBaseURL("Remove the user name and password from the URL.")
        }
        guard components.query == nil, components.fragment == nil else {
            throw CargoExtensionClientError.invalidBaseURL("Remove the query and the fragment from the URL.")
        }
        guard let host = components.host, !host.isEmpty else {
            throw CargoExtensionClientError.invalidBaseURL("The URL has no host.")
        }
        if !allowNonLoopback, !isLoopbackHost(host) {
            throw CargoExtensionClientError.nonLoopbackNotAllowed(host)
        }
        while components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        guard let url = components.url else {
            throw CargoExtensionClientError.invalidBaseURL("Cargo could not read the URL.")
        }
        return url
    }

    // MARK: - Endpoints

    func fetchManifest(baseURL: URL, token: String?) async throws -> CargoExtensionManifest {
        let decoded: CargoExtensionManifest = try await send(
            baseURL: baseURL, path: ["manifest"], method: "GET", token: token, body: nil,
            timeout: CargoExtensionProtocol.defaultTimeoutSeconds
        )
        guard let manifest = decoded.validated() else {
            throw CargoExtensionClientError.invalidManifest(
                "it needs protocolVersion \(CargoExtensionProtocol.version), a valid id, a name and a version."
            )
        }
        return manifest
    }

    func fetchCatalog(
        baseURL: URL, token: String?, catalogID: String, request: CargoExtensionCatalogRequest
    ) async throws -> CargoExtensionCatalogResponse {
        guard CargoExtensionProtocol.isValidIdentifier(catalogID) else {
            throw CargoExtensionClientError.invalidIdentifier(catalogID)
        }
        return try await send(
            baseURL: baseURL, path: ["catalogs", catalogID], method: "POST", token: token,
            body: try Self.encoder().encode(request), timeout: CargoExtensionProtocol.defaultTimeoutSeconds
        )
    }

    func fetchVideoFeed(
        baseURL: URL, token: String?, sourceID: String, request: CargoExtensionVideoFeedRequest
    ) async throws -> CargoExtensionVideoFeedResponse {
        guard CargoExtensionProtocol.isValidIdentifier(sourceID) else {
            throw CargoExtensionClientError.invalidIdentifier(sourceID)
        }
        let response: CargoExtensionVideoFeedResponse = try await send(
            baseURL: baseURL, path: ["video", sourceID, "feed"], method: "POST", token: token,
            body: try Self.encoder().encode(request), timeout: CargoExtensionProtocol.defaultTimeoutSeconds
        )
        return response.sanitized()
    }

    func searchVideo(
        baseURL: URL, token: String?, sourceID: String, request: CargoExtensionVideoSearchRequest
    ) async throws -> CargoExtensionVideoFeedResponse {
        guard CargoExtensionProtocol.isValidIdentifier(sourceID) else {
            throw CargoExtensionClientError.invalidIdentifier(sourceID)
        }
        let response: CargoExtensionVideoFeedResponse = try await send(
            baseURL: baseURL, path: ["video", sourceID, "search"], method: "POST", token: token,
            body: try Self.encoder().encode(request), timeout: CargoExtensionProtocol.defaultTimeoutSeconds
        )
        return response.sanitized()
    }

    func fetchVideoChannel(
        baseURL: URL, token: String?, sourceID: String, request: CargoExtensionVideoChannelRequest
    ) async throws -> CargoExtensionVideoChannelResponse {
        guard CargoExtensionProtocol.isValidIdentifier(sourceID) else {
            throw CargoExtensionClientError.invalidIdentifier(sourceID)
        }
        let response: CargoExtensionVideoChannelResponse = try await send(
            baseURL: baseURL, path: ["video", sourceID, "channel"], method: "POST", token: token,
            body: try Self.encoder().encode(request), timeout: CargoExtensionProtocol.defaultTimeoutSeconds
        )
        return response.sanitized()
    }

    func fetchDestination(
        baseURL: URL, token: String?, destinationID: String, request: CargoDestinationPageRequest
    ) async throws -> CargoDestinationPage {
        guard CargoExtensionProtocol.isValidIdentifier(destinationID) else {
            throw CargoExtensionClientError.invalidIdentifier(destinationID)
        }
        let response: CargoDestinationPage = try await send(
            baseURL: baseURL, path: ["destinations", destinationID], method: "POST", token: token,
            body: try Self.encoder().encode(request.sanitized()), timeout: CargoExtensionProtocol.actionTimeoutSeconds
        )
        return response.sanitized()
    }

    func resolveVideo(
        baseURL: URL, token: String?, sourceID: String, videoID: String
    ) async throws -> CargoExtensionVideoResolveResponse {
        guard CargoExtensionProtocol.isValidIdentifier(sourceID) else {
            throw CargoExtensionClientError.invalidIdentifier(sourceID)
        }
        guard CargoExtensionProtocol.isValidIdentifier(videoID) else {
            throw CargoExtensionClientError.invalidIdentifier(videoID)
        }
        let raw: CargoExtensionVideoResolveResponse = try await send(
            baseURL: baseURL, path: ["video", sourceID, "resolve"], method: "POST", token: token,
            body: try Self.encoder().encode(CargoExtensionVideoResolveRequest(id: videoID)),
            timeout: CargoExtensionProtocol.actionTimeoutSeconds
        )
        guard let sanitized = raw.sanitized() else {
            throw CargoExtensionClientError.malformedResponse("The extension returned a stream URL that Cargo does not allow.")
        }
        return sanitized
    }

    func fetchActionOptions(
        baseURL: URL, token: String?, actionID: String, request: CargoExtensionOptionsRequest
    ) async throws -> CargoExtensionOptionsResponse {
        guard CargoExtensionProtocol.isValidIdentifier(actionID) else {
            throw CargoExtensionClientError.invalidIdentifier(actionID)
        }
        let response: CargoExtensionOptionsResponse = try await send(
            baseURL: baseURL, path: ["actions", actionID, "options"], method: "POST", token: token,
            body: try Self.encoder().encode(request), timeout: CargoExtensionProtocol.actionTimeoutSeconds
        )
        return response.sanitized()
    }

    func runAction(
        baseURL: URL, token: String?, actionID: String, request: CargoExtensionRunRequest
    ) async throws -> CargoExtensionRunResponse {
        guard CargoExtensionProtocol.isValidIdentifier(actionID) else {
            throw CargoExtensionClientError.invalidIdentifier(actionID)
        }
        let response: CargoExtensionRunResponse = try await send(
            baseURL: baseURL, path: ["actions", actionID, "run"], method: "POST", token: token,
            body: try Self.encoder().encode(request), timeout: CargoExtensionProtocol.actionTimeoutSeconds
        )
        return response.sanitized()
    }

    func fetchJobs(baseURL: URL, token: String?) async throws -> [CargoExtensionJob] {
        let response: CargoExtensionJobsResponse = try await send(
            baseURL: baseURL, path: ["jobs"], method: "GET", token: token, body: nil,
            timeout: CargoExtensionProtocol.defaultTimeoutSeconds
        )
        return response.sanitized().jobs
    }

    func fetchSetupStatus(baseURL: URL, token: String?) async throws -> CargoExtensionSetupStatusResponse {
        try await send(
            baseURL: baseURL, path: ["setup", "status"], method: "GET", token: token, body: nil,
            timeout: CargoExtensionProtocol.defaultTimeoutSeconds
        )
    }

    func configureSetup(
        baseURL: URL, token: String?, request: CargoExtensionSetupConfigureRequest
    ) async throws -> CargoExtensionSetupStatusResponse {
        guard CargoExtensionProtocol.isValidIdentifier(request.stepId) else {
            throw CargoExtensionClientError.invalidIdentifier(request.stepId)
        }
        return try await send(
            baseURL: baseURL, path: ["setup", "configure"], method: "POST", token: token,
            body: try Self.encoder().encode(request), timeout: CargoExtensionProtocol.actionTimeoutSeconds
        )
    }

    func testSetup(baseURL: URL, token: String?) async throws -> CargoExtensionSetupTestResponse {
        try await send(
            baseURL: baseURL, path: ["setup", "test"], method: "POST", token: token,
            body: Data("{}".utf8), timeout: CargoExtensionProtocol.actionTimeoutSeconds
        )
    }

    func performJobAction(
        baseURL: URL, token: String?, jobID: String, action: CargoExtensionJobAction
    ) async throws -> CargoExtensionJobActionResponse {
        guard CargoExtensionProtocol.isValidIdentifier(jobID) else {
            throw CargoExtensionClientError.invalidIdentifier(jobID)
        }
        let response: CargoExtensionJobActionResponse = try await send(
            baseURL: baseURL, path: ["jobs", jobID, "action"], method: "POST", token: token,
            body: try Self.encoder().encode(CargoExtensionJobActionRequest(action: action)),
            timeout: CargoExtensionProtocol.defaultTimeoutSeconds
        )
        // The memberwise init trims and caps the message.
        return CargoExtensionJobActionResponse(ok: response.ok, message: response.message)
    }

    /// Fire and forget: true when the extension took the event. It retries a network error,
    /// HTTP 429 and HTTP 5xx after each delay in `hookRetryDelays`, and never reads the answer body.
    @discardableResult
    func deliverHook(baseURL: URL, token: String?, payload: CargoExtensionHookPayload) async -> Bool {
        let request: URLRequest
        do {
            request = try Self.request(
                baseURL: baseURL, path: ["hooks"], method: "POST", token: token,
                body: try Self.encoder().encode(payload), timeout: CargoExtensionProtocol.defaultTimeoutSeconds
            )
        } catch {
            return false
        }
        for attempt in 0...hookRetryDelays.count {
            if Task.isCancelled { return false }
            var retryable = true
            do {
                let (bytes, response) = try await session.bytes(for: request, delegate: CargoExtensionRedirectBlocker.shared)
                bytes.task.cancel()
                if let http = response as? HTTPURLResponse {
                    if (200..<300).contains(http.statusCode) { return true }
                    retryable = http.statusCode == 429 || (500..<600).contains(http.statusCode)
                    if !retryable || attempt == hookRetryDelays.count {
                        Self.logger.warning(
                            "hook \(payload.event.rawValue, privacy: .public) refused with HTTP \(http.statusCode, privacy: .public)"
                        )
                    }
                }
            } catch is CancellationError {
                return false
            } catch {
                if attempt == hookRetryDelays.count {
                    Self.logger.warning(
                        "hook \(payload.event.rawValue, privacy: .public) failed: \(error.localizedDescription, privacy: .public)"
                    )
                }
            }
            guard retryable, attempt < hookRetryDelays.count else { return false }
            try? await Task.sleep(for: hookRetryDelays[attempt])
        }
        return false
    }

    // MARK: - Transport

    private static func request(
        baseURL: URL, path: [String], method: String, token: String?, body: Data?, timeout: TimeInterval
    ) throws -> URLRequest {
        var url = baseURL
        for segment in path {
            guard CargoExtensionProtocol.isValidIdentifier(segment) else {
                throw CargoExtensionClientError.invalidIdentifier(segment)
            }
            url.appendPathComponent(segment, isDirectory: false)
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("\(CargoExtensionProtocol.version)", forHTTPHeaderField: CargoExtensionProtocol.headerName)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token = token?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        return request
    }

    private func send<Response: Decodable>(
        baseURL: URL, path: [String], method: String, token: String?, body: Data?, timeout: TimeInterval
    ) async throws -> Response {
        let request = try Self.request(
            baseURL: baseURL, path: path, method: method, token: token, body: body, timeout: timeout
        )
        let data: Data
        let http: HTTPURLResponse
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: CargoExtensionRedirectBlocker.shared)
            guard let httpResponse = response as? HTTPURLResponse else {
                bytes.task.cancel()
                throw CargoExtensionClientError.malformedResponse("The answer is not HTTP.")
            }
            http = httpResponse
            if (300..<400).contains(http.statusCode) {
                bytes.task.cancel()
                throw CargoExtensionClientError.redirectBlocked
            }
            if http.expectedContentLength > Int64(maxResponseBytes) {
                bytes.task.cancel()
                throw CargoExtensionClientError.responseTooLarge
            }
            // Read with the cap, so an endless answer stops at 2 MB.
            var buffer = Data()
            for try await byte in bytes {
                buffer.append(byte)
                if buffer.count > maxResponseBytes {
                    bytes.task.cancel()
                    throw CargoExtensionClientError.responseTooLarge
                }
            }
            data = buffer
        } catch let error as CargoExtensionClientError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw CargoExtensionClientError.transport(error.localizedDescription)
        }

        let decoder = Self.decoder()
        guard (200..<300).contains(http.statusCode) else {
            if let envelope = try? decoder.decode(CargoExtensionErrorEnvelope.self, from: data) {
                throw CargoExtensionClientError.httpError(
                    statusCode: http.statusCode,
                    code: CargoExtensionProtocol.sanitizeText(envelope.error.code, maxLength: 64),
                    message: CargoExtensionProtocol.sanitizeText(envelope.error.message, maxLength: 300)
                        ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
                )
            }
            throw CargoExtensionClientError.httpError(
                statusCode: http.statusCode, code: nil,
                message: HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            )
        }
        do {
            return try decoder.decode(Response.self, from: data)
        } catch {
            throw CargoExtensionClientError.malformedResponse(error.localizedDescription)
        }
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
