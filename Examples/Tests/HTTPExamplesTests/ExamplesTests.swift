// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

import Bytes
import HTTP
import HTTPServer
import Net
import Testing

import HTTPClient
import HTTPExamples
import WebSocket

/// Starts `Server` on a free port, runs `body` against it, then stops it.
private func withServer<R>(_ body: (SocketAddress) async throws -> R) async throws -> R {
    let listener = try TCPListener.bind(.v4(.loopback, port: 0))
    let server = Task { await Server.serve(listener, handler: Routes.handle) }
    let address = try listener.localAddress
    do {
        let result = try await body(address)
        listener.close()
        _ = await server.value
        return result
    } catch {
        listener.close()
        _ = await server.value
        throw error
    }
}

/// Sends raw bytes, half-closes, and returns everything the server wrote.
private func exchange(_ request: String) async throws -> String {
    try await withServer { address in
        let stream = try await TCPStream.connect(to: address)
        defer { stream.close() }
        try await stream.write(Array(request.utf8))
        try stream.shutdown(.write)
        let reply = try await stream.readToEnd()
        return String(decoding: reply.array, as: UTF8.self)
    }
}

/// Sends `request` with swift-http-client and returns the head and the whole body.
private func fetch(_ request: RequestHead, body: [UInt8] = []) async throws -> (ResponseHead, [UInt8]) {
    var config = Config()
    config.httpStatusAsError = false
    config.acceptEncoding = nil
    let response = try await Agent(config: config).send(request, body: body.isEmpty ? .empty : .bytes(Bytes(body)))
    return (response.head, try await response.body.readAll().array)
}

/// U4: a client GET through swift-http-client against Serve, in the same test run.
@Suite struct FetchTests {
    @Test func fetchRoot() async throws {
        let (head, body) = try await withServer { address in
            try await fetch(RequestHead(method: .get, uri: try URI("http://\(address)/")))
        }
        #expect(head.status == .ok)
        #expect(head.headers[.contentType] == "text/plain")
        #expect(body == Routes.hello)
    }

    @Test func fetchMissing() async throws {
        let (head, body) = try await withServer { address in
            try await fetch(RequestHead(method: .get, uri: try URI("http://\(address)/missing")))
        }
        #expect(head.status == .notFound)
        #expect(body.isEmpty)
    }

    @Test func postEcho() async throws {
        let payload = Array(repeating: UInt8(ascii: "z"), count: 100_000)
        let (head, body) = try await withServer { address in
            var request = RequestHead(method: .post, uri: try URI("http://\(address)/echo"))
            request.headers.insert(HeaderValue(payload.count), for: .contentLength)
            return try await fetch(request, body: payload)
        }
        #expect(head.status == .ok)
        #expect(body == payload)
    }

    @Test func postChunkedEcho() async throws {
        let payload = Array("chunked upload".utf8)
        let (head, body) = try await withServer { address in
            var request = RequestHead(method: .post, uri: try URI("http://\(address)/echo"))
            request.headers.insert(HeaderValue(static: "chunked"), for: .transferEncoding)
            return try await fetch(request, body: payload)
        }
        #expect(head.status == .ok)
        #expect(body == payload)
    }
}


/// A minimal WebSocket client over a `TCPStream`, for the echo tests.
private struct WSClient {
    let stream: TCPStream
    var socket = WebSocket(role: .client)
    var input: [UInt8] = []

    /// Connects and completes the handshake; bytes after the response stay in `socket`.
    /// With `compression`, it offers permessage-deflate.
    static func connect(to address: SocketAddress, compression: DeflateConfig? = nil) async throws -> WSClient {
        let stream = try await TCPStream.connect(to: address)
        var request = try clientRequest("ws://localhost/")
        if let compression { request.headers.insert(try HeaderValue(compression.offer), for: .secWebsocketExtensions) }
        let handshake = try ClientHandshake(request: request)
        try await stream.write(handshake.request)
        var input: [UInt8] = []
        while true {
            let bytes = try await stream.read()
            guard !bytes.isEmpty else { throw WebSocketError.resetWithoutClosingHandshake }
            input += bytes.array
            if let (used, response) = try ClientHandshake.parseResponse(input[...]) {
                try handshake.verify(response)
                let deflate = try compression.flatMap { config throws(WebSocketError) in
                    try PerMessageDeflate.negotiateClient(response.headers, config: config)
                }
                return WSClient(
                    stream: stream, socket: WebSocket(partiallyRead: input[used...], role: .client, deflate: deflate))
            }
        }
    }

    mutating func send(_ message: Message) async throws {
        try socket.send(message)
        try await flush()
    }

    mutating func flush() async throws {
        var output: [UInt8] = []
        socket.write(into: &output)
        if !output.isEmpty { try await stream.write(output) }
    }

    /// The next message, or nil at end of stream.
    mutating func next() async throws -> Message? {
        while true {
            if let message = try socket.read() {
                try await flush()
                return message
            }
            try await flush()
            let bytes = try await stream.read()
            if bytes.isEmpty { return nil }
            socket.feed(bytes.array)
        }
    }
}

/// Examples/Echo (RFC-0051 D5).
@Suite struct EchoTests {
    private func withEcho<R>(shutdown: Shutdown? = nil, _ body: (SocketAddress) async throws -> R) async throws -> R {
        let listener = try TCPListener.bind(.v4(.loopback, port: 0))
        let server = Task { await Server.serve(listener, options: Options(shutdown: shutdown), handler: Echo.handle) }
        let address = try listener.localAddress
        defer { listener.close() }
        let result = try await body(address)
        listener.close()
        await server.value
        return result
    }

    @Test func echoesTextAndBinaryThenCloses() async throws {
        try await withEcho { address in
            var client = try await WSClient.connect(to: address)
            defer { client.stream.close() }
            try await client.send(.text("hello ✓"))
            #expect(try await client.next() == .text("hello ✓"))
            let big = (0..<200_000).map { UInt8(truncatingIfNeeded: $0) }
            try await client.send(.binary(big))
            #expect(try await client.next() == .binary(big))
            try await client.send(.ping(Array("p".utf8)))
            #expect(try await client.next() == .pong(Array("p".utf8)))

            try await client.send(.close(CloseFrame(code: .normal)))
            #expect(try await client.next() == .close(CloseFrame(code: .normal)))
            // The server closes the TCP connection first (RFC 6455 §7.1.1).
            #expect(try await client.next() == nil)
            #expect(throws: WebSocketError.connectionClosed) { try client.socket.receivedEOF() }
        }
    }

    @Test func compressedEcho() async throws {
        try await withEcho { address in
            var client = try await WSClient.connect(to: address, compression: DeflateConfig())
            defer { client.stream.close() }
            #expect(client.socket.negotiatedDeflate != nil)
            let text = String(repeating: "compress me ", count: 1_000)
            try await client.send(.text(text))
            #expect(try await client.next() == .text(text))
        }
    }

    @Test func plainRequestGets426() async throws {
        try await withEcho { address in
            let stream = try await TCPStream.connect(to: address)
            defer { stream.close() }
            try await stream.write(Array("GET / HTTP/1.1\r\nhost: x\r\nconnection: close\r\n\r\n".utf8))
            let reply = String(decoding: try await stream.readToEnd().array, as: UTF8.self)
            #expect(reply.hasPrefix("HTTP/1.1 426 Upgrade Required\r\n"))
        }
    }

    @Test func invalidUTF8IsClosedWith1007() async throws {
        try await withEcho { address in
            var client = try await WSClient.connect(to: address)
            defer { client.stream.close() }
            try await client.send(.frame(.message([0xC3, 0x28], opcode: .data(.text), isFinal: true)))
            #expect(try await client.next() == .close(CloseFrame(code: .invalid)))
        }
    }

    @Test func shutdownSendsGoingAway() async throws {
        let shutdown = Shutdown()
        try await withEcho(shutdown: shutdown) { address in
            var client = try await WSClient.connect(to: address)
            defer { client.stream.close() }
            try await client.send(.text("before"))
            #expect(try await client.next() == .text("before"))
            shutdown.begin()
            let message = try await client.next()
            #expect(message == .close(CloseFrame(code: .away, reason: "server shutting down")))
        }
    }
}
