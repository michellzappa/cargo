import Foundation
import os
import zlib
@preconcurrency import NIOCore
@preconcurrency import NIOHTTP1
@preconcurrency import NIOPosix

/// A small lifecycle wrapper around SwiftNIO's maintained HTTP/1 server
/// pipeline. HTTP framing and parsing remain NIO's responsibility.
final class CargoHTTPServer: @unchecked Sendable {
    struct Configuration: Sendable {
        let host: String
        let port: Int

        static let defaultPort = 39817
        static let localhost = Self(host: "127.0.0.1", port: defaultPort)
        static let localNetwork = Self(host: "0.0.0.0", port: defaultPort)
    }

    typealias Responder = @Sendable (CargoAPIRequest) async -> CargoAPIResponse

    private let configuration: Configuration
    private let responder: Responder
    private let streamMetrics: CargoStreamMetrics?
    private let group: MultiThreadedEventLoopGroup
    private var serverChannel: Channel?
    private var stopped = false

    init(
        configuration: Configuration = .localhost,
        streamMetrics: CargoStreamMetrics? = nil,
        responder: @escaping Responder
    ) {
        self.configuration = configuration
        self.streamMetrics = streamMetrics
        self.responder = responder
        // Two loops, so a slow answer on one connection cannot hold a media write on another.
        self.group = MultiThreadedEventLoopGroup(numberOfThreads: 2)
    }

    var localAddress: SocketAddress? {
        serverChannel?.localAddress
    }

    func start() throws {
        guard serverChannel == nil, !stopped else { return }

        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.backlog, value: 128)
            // A restart while a client is connected leaves its sockets in
            // TIME_WAIT; without this the port is unbindable for ~2 minutes.
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { [responder, streamMetrics] channel in
                channel.pipeline.configureHTTPServerPipeline(
                    withPipeliningAssistance: false,
                    withErrorHandling: true
                ).flatMapThrowing {
                    try channel.pipeline.syncOperations.addHandler(
                        CargoHTTPHandler(responder: responder, streamMetrics: streamMetrics)
                    )
                }
            }

        serverChannel = try bootstrap.bind(
            host: configuration.host,
            port: configuration.port
        ).wait()
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        if let serverChannel {
            try? serverChannel.close().wait()
            self.serverChannel = nil
        }
        try? group.syncShutdownGracefully()
    }

    deinit {
        stop()
    }
}

private final class CargoHTTPHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private static let maximumBodyBytes = 256 * 1024
    private static let chunkBytes = 4 * 1024 * 1024
    private static let logger = Logger(subsystem: "app.cargo.Cargo", category: "remote-stream")

    private let responder: CargoHTTPServer.Responder
    private let streamMetrics: CargoStreamMetrics?
    private var requestHead: HTTPRequestHead?
    private var requestBody = ByteBuffer()
    private var requestBodyBytes = 0
    private var responseStarted = false
    private var responderTask: Task<Void, Never>?

    init(responder: @escaping CargoHTTPServer.Responder, streamMetrics: CargoStreamMetrics?) {
        self.responder = responder
        self.streamMetrics = streamMetrics
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !responseStarted else { return }

        switch unwrapInboundIn(data) {
        case .head(let head):
            requestHead = head
            requestBody.clear()
            requestBodyBytes = 0
        case .body(var buffer):
            requestBodyBytes += buffer.readableBytes
            guard requestBodyBytes <= Self.maximumBodyBytes else {
                responseStarted = true
                writeError(
                    statusCode: 413,
                    message: "The request body is too large.",
                    context: context
                )
                return
            }
            requestBody.writeBuffer(&buffer)
        case .end:
            guard let requestHead else {
                responseStarted = true
                writeError(statusCode: 400, message: "Malformed HTTP request.", context: context)
                return
            }
            responseStarted = true
            let request = CargoAPIRequest(
                method: requestHead.method.rawValue,
                uri: requestHead.uri,
                headers: Self.headers(from: requestHead.headers),
                body: Data(requestBody.readBytes(length: requestBody.readableBytes) ?? []),
                remoteAddress: context.remoteAddress?.ipAddress
            )
            let responder = self.responder
            let writer = CargoHTTPResponseWriter(handler: self, context: context)
            // Long-poll routes wait inside the responder. The task is kept so
            // `channelInactive` can cancel it when the client disconnects.
            responderTask = Task {
                let response = await responder(request)
                guard !Task.isCancelled else { return }
                writer.write(response)
            }
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        responderTask?.cancel()
        responderTask = nil
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        context.close(promise: nil)
    }

    func handlerAdded(context: ChannelHandlerContext) {
        requestBody = context.channel.allocator.buffer(capacity: 0)
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        context.flush()
    }

    fileprivate func write(_ response: CargoAPIResponse, context: ChannelHandlerContext) {
        let isPlayback = requestHead?.uri.hasPrefix("/v1/playback/stream/") == true
        if isPlayback, response.statusCode >= 400 {
            streamMetrics?.recordFailure(status: response.statusCode)
        }
        var headers = HTTPHeaders()
        headers.add(name: "Content-Type", value: response.contentType)
        for (name, value) in response.headers {
            headers.replaceOrAdd(name: name, value: value)
        }

        // Gzip JSON payloads >= 1 KB when the client accepts gzip (e.g. /v1/snapshot over Tailscale).
        var responseBody = response.body
        let acceptsGzip = requestHead?.headers["Accept-Encoding"]
            .joined(separator: ",")
            .lowercased()
            .contains("gzip") == true
        if response.fileSlice == nil,
           acceptsGzip,
           responseBody.count >= 1024,
           response.contentType.lowercased().hasPrefix("application/json"),
           headers["Content-Encoding"].isEmpty,
           let compressed = Self.gzipCompress(responseBody),
           compressed.count < responseBody.count {
            responseBody = compressed
            headers.replaceOrAdd(name: "Content-Encoding", value: "gzip")
            headers.replaceOrAdd(name: "Vary", value: "Accept-Encoding")
            headers.replaceOrAdd(name: "Content-Length", value: String(responseBody.count))
        }

        if headers["Content-Length"].isEmpty {
            headers.add(name: "Content-Length", value: String(response.fileSlice?.length ?? Int64(responseBody.count)))
        }
        headers.replaceOrAdd(name: "Cache-Control", value: "no-store")
        headers.replaceOrAdd(name: "Connection", value: "close")
        headers.replaceOrAdd(name: "X-Request-ID", value: response.requestID)

        let head = HTTPResponseHead(
            version: .http1_1,
            status: status(for: response.statusCode),
            headers: headers
        )
        context.write(wrapOutboundOut(.head(head)), promise: nil)

        let writer = CargoHTTPResponseWriter(handler: self, context: context)
        if let slice = response.fileSlice {
            do {
                let handle = try NIOFileHandle(path: slice.fileURL.path)
                let start = Int(clamping: slice.offset)
                let end = Int(clamping: slice.offset + slice.length)
                let session = isPlayback ? Self.sessionID(in: requestHead?.uri) : nil
                let stream = isPlayback
                    ? streamMetrics?.beginTransfer(session: session, remote: context.remoteAddress?.ipAddress)
                    : nil
                // Each chunk reports its bytes when the kernel takes them, so
                // the rate follows the real delivery, not the request size.
                var offset = start
                repeat {
                    let next = min(offset + Self.chunkBytes, end)
                    let region = FileRegion(fileHandle: handle, readerIndex: offset, endIndex: next)
                    let promise: EventLoopPromise<Void>? = isPlayback
                        ? mediaWritePromise(
                            response: response, bytes: slice.length, chunkBytes: Int64(next - offset),
                            isLast: next >= end, stream: stream, context: context
                        )
                        : nil
                    context.write(wrapOutboundOut(.body(.fileRegion(region))), promise: promise)
                    offset = next
                } while offset < end
                context.writeAndFlush(wrapOutboundOut(.end(nil))).whenComplete { [writer] _ in
                    try? handle.close()
                    writer.close()
                }
            } catch {
                if isPlayback {
                    streamMetrics?.recordFailure()
                    Self.logger.error("stream \(response.requestID, privacy: .public) could not open the media file")
                }
                writer.close()
            }
        } else {
            if !responseBody.isEmpty {
                var buffer = context.channel.allocator.buffer(capacity: responseBody.count)
                buffer.writeBytes(responseBody)
                // Live YouTube segments and HLS playlists come from memory.
                // They count as stream bytes too, so a live stream has a rate.
                var promise: EventLoopPromise<Void>?
                if isPlayback, response.statusCode < 400 {
                    let stream = streamMetrics?.beginTransfer(
                        session: Self.sessionID(in: requestHead?.uri), remote: context.remoteAddress?.ipAddress
                    )
                    let bytes = Int64(responseBody.count)
                    promise = mediaWritePromise(
                        response: response, bytes: bytes, chunkBytes: bytes, isLast: true, stream: stream, context: context
                    )
                }
                context.write(wrapOutboundOut(.body(.byteBuffer(buffer))), promise: promise)
            }
            context.writeAndFlush(wrapOutboundOut(.end(nil))).whenComplete { [writer] _ in
                writer.close()
            }
        }
    }

    private func mediaWritePromise(
        response: CargoAPIResponse, bytes: Int64, chunkBytes: Int64, isLast: Bool,
        stream: String?, context: ChannelHandlerContext
    ) -> EventLoopPromise<Void> {
        let completion = context.eventLoop.makePromise(of: Void.self)
        let startedAt = ContinuousClock.now
        let requestID = response.requestID
        let metrics = streamMetrics
        completion.futureResult.whenComplete { result in
            if case .success = result, let stream {
                metrics?.recordBytes(chunkBytes, stream: stream)
            }
            // The last chunk ends the transfer. A failed chunk fails the last one too.
            guard isLast else { return }
            let duration = startedAt.duration(to: .now)
            let elapsedMS = duration / .milliseconds(1)
            switch result {
            case .success:
                metrics?.endTransfer(bytes: bytes, duration: duration, completed: true, stream: stream)
                Self.logger.info("stream \(requestID, privacy: .public) sent \(bytes, privacy: .public) bytes in \(elapsedMS, privacy: .public) ms")
            case .failure:
                metrics?.endTransfer(bytes: bytes, duration: duration, completed: false, stream: stream)
                Self.logger.info("stream \(requestID, privacy: .public) interrupted after \(elapsedMS, privacy: .public) ms")
            }
        }
        return completion
    }

    private static func sessionID(in uri: String?) -> String? {
        guard let uri else { return nil }
        return URLComponents(string: "http://cargo.local\(uri)")?.queryItems?.first { $0.name == "session" }?.value
    }

    private func writeError(
        statusCode: Int,
        message: String,
        context: ChannelHandlerContext
    ) {
        let body = Data(#"{"ok":false,"error":{"code":"bad_request","message":"\#(message)"}}"#.utf8)
        write(
            CargoAPIResponse(
                statusCode: statusCode,
                requestID: UUID().uuidString.lowercased(),
                body: body
            ),
            context: context
        )
    }

    private func status(for code: Int) -> HTTPResponseStatus {
        switch code {
        case 200: .ok
        case 206: .partialContent
        case 400: .badRequest
        case 401: .unauthorized
        case 404: .notFound
        case 405: .methodNotAllowed
        case 409: .conflict
        case 410: .gone
        case 413: .payloadTooLarge
        case 416: .rangeNotSatisfiable
        case 503: .serviceUnavailable
        // Every other code goes out as it is. A fixed fallback to 500 sent 202, 302, 403 and 429 as 500.
        case 100...599: HTTPResponseStatus(statusCode: code)
        default: .internalServerError
        }
    }

    private static func headers(from headers: HTTPHeaders) -> [String: String] {
        var result: [String: String] = [:]
        for header in headers {
            result[header.name.lowercased()] = header.value
        }
        return result
    }

    private static func gzipCompress(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            MAX_WBITS + 16,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else { return nil }
        defer { deflateEnd(&stream) }

        var output = Data(capacity: max(256, data.count / 3))
        let chunkSize = 16_384
        var chunk = [UInt8](repeating: 0, count: chunkSize)
        var status: Int32 = Z_OK
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(data.count)
            repeat {
                let written = chunk.withUnsafeMutableBytes { outBuffer -> Int in
                    guard let outBase = outBuffer.bindMemory(to: Bytef.self).baseAddress else { return 0 }
                    stream.next_out = outBase
                    stream.avail_out = uInt(chunkSize)
                    status = deflate(&stream, Z_FINISH)
                    return chunkSize - Int(stream.avail_out)
                }
                if written > 0 {
                    output.append(chunk, count: written)
                }
            } while status == Z_OK
        }
        return status == Z_STREAM_END ? output : nil
    }
}

private final class CargoHTTPResponseWriter: @unchecked Sendable {
    private weak var handler: CargoHTTPHandler?
    private let context: ChannelHandlerContext

    init(handler: CargoHTTPHandler, context: ChannelHandlerContext) {
        self.handler = handler
        self.context = context
    }

    func write(_ response: CargoAPIResponse) {
        context.eventLoop.execute { [self] in
            guard let handler = self.handler else { return }
            handler.write(response, context: self.context)
        }
    }

    func close() {
        context.close(promise: nil)
    }
}
