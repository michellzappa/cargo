import Foundation
@preconcurrency import NIOCore
@preconcurrency import NIOHTTP1
@preconcurrency import NIOPosix

/// Isolated HTTP/1 server dedicated to Cargo Theater public screening links.
///
/// Separate from `CargoHTTPServer` (port 39817) so exposing Theater through
/// Tailscale Funnel or a reverse proxy never exposes Cargo's Control API.
/// Streams large media files with zero-copy `FileRegion` (`sendfile`) and full
/// HTTP byte-range support without buffering media in memory.
final class TheaterHTTPServer: @unchecked Sendable {
    struct Configuration: Equatable, Sendable {
        let host: String
        let port: Int

        static let defaultPort = 39818
        static let localhost = Self(host: "127.0.0.1", port: defaultPort)
    }

    typealias Responder = @Sendable (TheaterHTTPRequest) async -> TheaterHTTPResponse

    private let configuration: Configuration
    private let responder: Responder
    private let group: MultiThreadedEventLoopGroup
    private var serverChannel: Channel?
    private var stopped = false

    init(configuration: Configuration = .localhost, responder: @escaping Responder) {
        self.configuration = configuration
        self.responder = responder
        self.group = MultiThreadedEventLoopGroup(numberOfThreads: 2)
    }

    var localAddress: SocketAddress? {
        serverChannel?.localAddress
    }

    func start() throws {
        guard serverChannel == nil, !stopped else { return }

        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.backlog, value: 128)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { [responder] channel in
                channel.pipeline.configureHTTPServerPipeline(
                    withPipeliningAssistance: false,
                    withErrorHandling: true
                ).flatMapThrowing {
                    try channel.pipeline.syncOperations.addHandler(
                        TheaterHTTPHandler(responder: responder)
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

private final class TheaterHTTPHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private static let maximumBodyBytes = 16 * 1024

    private let responder: TheaterHTTPServer.Responder
    private var requestHead: HTTPRequestHead?
    private var requestBody = ByteBuffer()
    private var requestBodyBytes = 0
    private var responseStarted = false

    init(responder: @escaping TheaterHTTPServer.Responder) {
        self.responder = responder
    }

    func handlerAdded(context: ChannelHandlerContext) {
        requestBody = context.channel.allocator.buffer(capacity: 0)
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
                write(.text(413, "Request too large"), context: context)
                return
            }
            requestBody.writeBuffer(&buffer)
        case .end:
            guard let requestHead else {
                responseStarted = true
                write(.text(400, "Malformed HTTP request"), context: context)
                return
            }
            responseStarted = true
            let remoteIP = context.channel.remoteAddress?.ipAddress ?? "unknown"
            let request = TheaterHTTPRequest(
                method: requestHead.method.rawValue,
                uri: requestHead.uri,
                headers: Self.headers(from: requestHead.headers),
                body: Data(requestBody.readBytes(length: requestBody.readableBytes) ?? []),
                remoteAddress: remoteIP
            )
            let responder = self.responder
            let writer = TheaterHTTPResponseWriter(handler: self, context: context)
            Task {
                let response = await responder(request)
                writer.write(response)
            }
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        context.close(promise: nil)
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        context.flush()
    }

    fileprivate func write(_ response: TheaterHTTPResponse, context: ChannelHandlerContext) {
        var headers = HTTPHeaders()
        headers.add(name: "Content-Type", value: response.contentType)
        for (name, value) in response.headers where name.lowercased() != "content-type" {
            headers.replaceOrAdd(name: name, value: value)
        }
        headers.replaceOrAdd(name: "Connection", value: "close")

        let writer = TheaterHTTPResponseWriter(handler: self, context: context)

        switch response.body {
        case .empty:
            if headers["Content-Length"].isEmpty {
                headers.add(name: "Content-Length", value: "0")
            }
            let head = HTTPResponseHead(version: .http1_1, status: status(for: response.statusCode), headers: headers)
            context.write(wrapOutboundOut(.head(head)), promise: nil)
            context.writeAndFlush(wrapOutboundOut(.end(nil))).whenComplete { [writer] _ in
                writer.close()
            }

        case .data(let data):
            headers.replaceOrAdd(name: "Content-Length", value: String(data.count))
            let head = HTTPResponseHead(version: .http1_1, status: status(for: response.statusCode), headers: headers)
            context.write(wrapOutboundOut(.head(head)), promise: nil)
            if !data.isEmpty {
                var buffer = context.channel.allocator.buffer(capacity: data.count)
                buffer.writeBytes(data)
                context.write(wrapOutboundOut(.body(.byteBuffer(buffer))), promise: nil)
            }
            context.writeAndFlush(wrapOutboundOut(.end(nil))).whenComplete { [writer] _ in
                writer.close()
            }

        case .file(let slice):
            do {
                let handle = try NIOFileHandle(path: slice.fileURL.path)
                let start = Int(clamping: slice.offset)
                let end = Int(clamping: slice.offset + slice.length)
                let region = FileRegion(fileHandle: handle, readerIndex: start, endIndex: end)

                headers.replaceOrAdd(name: "Content-Length", value: String(slice.length))
                let head = HTTPResponseHead(version: .http1_1, status: status(for: response.statusCode), headers: headers)
                context.write(wrapOutboundOut(.head(head)), promise: nil)
                if slice.length > 0 {
                    context.write(wrapOutboundOut(.body(.fileRegion(region))), promise: nil)
                }
                context.writeAndFlush(wrapOutboundOut(.end(nil))).whenComplete { [writer] _ in
                    try? handle.close()
                    writer.close()
                }
            } catch {
                write(.text(404, "Could not open media file."), context: context)
            }
        }
    }

    private func status(for code: Int) -> HTTPResponseStatus {
        switch code {
        case 200: .ok
        case 206: .partialContent
        case 400: .badRequest
        case 403: .forbidden
        case 404: .notFound
        case 405: .methodNotAllowed
        case 410: .gone
        case 413: .payloadTooLarge
        case 416: .rangeNotSatisfiable
        case 503: .serviceUnavailable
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
}

private final class TheaterHTTPResponseWriter: @unchecked Sendable {
    private weak var handler: TheaterHTTPHandler?
    private let context: ChannelHandlerContext

    init(handler: TheaterHTTPHandler, context: ChannelHandlerContext) {
        self.handler = handler
        self.context = context
    }

    func write(_ response: TheaterHTTPResponse) {
        context.eventLoop.execute { [self] in
            guard let handler = self.handler else { return }
            handler.write(response, context: self.context)
        }
    }

    func close() {
        context.close(promise: nil)
    }
}
