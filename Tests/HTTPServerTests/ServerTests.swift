// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import AsyncSignal
import Bytes
import HTTP
import HTTP1
import HTTPDate
import Net
import Synchronization
import Testing

/// HTTPHello's routes plus `POST /echo`, as in the examples.
let hello = Array("Hello, world!\n".utf8)

@Sendable func routes(_ request: Server.Request) async -> Server.Response {
    switch (request.head.method, request.head.uri.path) {
    case (.get, "/"), (.head, "/"):
        return Server.Response(status: .ok, body: hello, contentType: HeaderValue(static: "text/plain"))
    case (.post, "/echo"):
        return Server.Response(status: .ok, body: request.body, contentType: HeaderValue(static: "application/octet-stream"))
    default:
        return Server.Response(status: .notFound)
    }
}

@testable import HTTPServer

/// Starts `Server` on a free port, runs `body` against it, then stops it.
private func withServer<R>(_ body: (SocketAddress) async throws -> R) async throws -> R {
    let listener = try TCPListener.bind(.v4(.loopback, port: 0))
    let server = Task { await Server.serve(listener, handler: routes) }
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

/// The behaviour of the examples this package grew from (RFC-0050 V1).
@Suite struct ServeTests {
    @Test func getRoot() async throws {
        let reply = try await exchange("GET / HTTP/1.1\r\nhost: x\r\nconnection: close\r\n\r\n")
        #expect(reply.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(reply.hasSuffix("\r\n\r\nHello, world!\n"))
    }

    @Test func keepAliveThenClose() async throws {
        let reply = try await exchange(
            "GET / HTTP/1.1\r\nhost: x\r\n\r\nGET /missing HTTP/1.1\r\nhost: x\r\n\r\nGET / HTTP/1.0\r\n\r\n")
        #expect(reply.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(reply.contains("HTTP/1.1 404 Not Found"))
        // An HTTP/1.0 request is answered as HTTP/1.0, and the connection closes after it.
        #expect(reply.contains("HTTP/1.0 200 OK"))
    }

    @Test func badRequest() async throws {
        let reply = try await exchange("GET / HTTP/9.9\r\n\r\n")
        #expect(reply.hasPrefix("HTTP/1.1 400 Bad Request"))
    }

    @Test func responsesCarryDate() async throws {
        let reply = try await exchange("GET / HTTP/1.1\r\nhost: x\r\nconnection: close\r\n\r\n")
        let line = try #require(reply.split(separator: "\r\n").first { $0.hasPrefix("date: ") })
        let date = try HTTPDate(String(line.dropFirst("date: ".count)))
        let now = HTTPDate.now().secondsSinceEpoch
        #expect(date.secondsSinceEpoch <= now && now - date.secondsSinceEpoch < 60)
    }

    @Test func headIsAnsweredWithoutBody() async throws {
        let reply = try await exchange("HEAD / HTTP/1.1\r\nhost: x\r\nconnection: close\r\n\r\n")
        #expect(reply.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(reply.contains("content-length: 14\r\n"))
        #expect(reply.hasSuffix("\r\n\r\n"))
    }

    @Test func chunkedRequestBodyThenNextRequest() async throws {
        // The case HTTPHello got wrong: the chunked body must not be read as a request.
        let reply = try await exchange(
            "POST /echo HTTP/1.1\r\nhost: x\r\ntransfer-encoding: chunked\r\n\r\n"
                + "7\r\nGET /x \r\n6\r\nHTTP/1\r\n0\r\n\r\n"
                + "GET / HTTP/1.1\r\nhost: x\r\nconnection: close\r\n\r\n")
        #expect(reply.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(reply.contains("content-length: 13\r\n"))
        #expect(reply.contains(" GMT\r\n\r\nGET /x HTTP/1"))
        #expect(reply.ranges(of: "HTTP/1.1 200 OK").count == 2)
        #expect(!reply.contains("404"))
    }

    @Test func expect100Continue() async throws {
        let reply = try await exchange(
            "POST /echo HTTP/1.1\r\nhost: x\r\nexpect: 100-continue\r\ncontent-length: 2\r\nconnection: close\r\n\r\nhi")
        #expect(reply.hasPrefix("HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\n"))
        #expect(reply.hasSuffix("\r\n\r\nhi"))
    }

    @Test func smugglingShapeIsRejected() async throws {
        let reply = try await exchange(
            "POST /echo HTTP/1.1\r\nhost: x\r\ncontent-length: 3\r\ntransfer-encoding: chunked\r\n\r\n0\r\n\r\n")
        #expect(reply.hasPrefix("HTTP/1.1 400 Bad Request"))
        #expect(reply.ranges(of: "HTTP/1.1").count == 1)
    }

    @Test func headTooLargeIs431() async throws {
        let reply = try await exchange("GET / HTTP/1.1\r\nhost: x\r\nx-big: \(String(repeating: "a", count: 70_000))\r\n\r\n")
        #expect(reply.hasPrefix("HTTP/1.1 431 Request Header Fields Too Large"))
    }
}

/// Graceful shutdown and the idle timeout (Phase 51, RFC-0050 V1 and V3).
@Suite struct ShutdownTests {
    @Test func idleConnectionIsClosedAfterTimeout() async throws {
        let listener = try TCPListener.bind(.v4(.loopback, port: 0))
        let server = Task { await Server.serve(listener, options: Options(idleTimeout: .milliseconds(100)), handler: routes) }
        let stream = try await TCPStream.connect(to: try listener.localAddress)
        defer { stream.close() }
        let clock = ContinuousClock()
        let start = clock.now
        // Nothing is sent; the server closes the connection, so the read sees end of stream.
        #expect(try await stream.read().isEmpty)
        #expect(clock.now - start < .seconds(5))
        listener.close()
        await server.value
    }

    @Test func shutdownClosesIdleConnectionsAndReturns() async throws {
        let shutdown = Shutdown()
        let listener = try TCPListener.bind(.v4(.loopback, port: 0))
        let address = try listener.localAddress
        let server = Task { await Server.serve(listener, options: Options(idleTimeout: nil, shutdown: shutdown), handler: routes) }

        // A keep-alive connection that has finished one request and is now idle.
        let stream = try await TCPStream.connect(to: address)
        defer { stream.close() }
        try await stream.write(Array("GET / HTTP/1.1\r\nhost: x\r\n\r\n".utf8))
        var reply: [UInt8] = []
        while !String(decoding: reply, as: UTF8.self).hasSuffix("Hello, world!\n") {
            reply += try await stream.read().array
        }

        shutdown.begin()
        await server.value  // returns: the listener and the idle connection were closed
        #expect(try await stream.read().isEmpty)
        await #expect(throws: NetError.self) { _ = try await TCPStream.connect(to: address) }
    }

    @Test func requestInFlightFinishesWithConnectionClose() async throws {
        let shutdown = Shutdown()
        let started = AsyncStream<Void>.makeStream()
        let listener = try TCPListener.bind(.v4(.loopback, port: 0))
        let address = try listener.localAddress
        let server = Task {
            await Server.serve(listener, options: Options(idleTimeout: nil, shutdown: shutdown)) { request in
                started.continuation.yield()
                try? await Task.sleep(for: .milliseconds(200))
                return await routes(request)
            }
        }
        let stream = try await TCPStream.connect(to: address)
        defer { stream.close() }
        try await stream.write(Array("GET / HTTP/1.1\r\nhost: x\r\n\r\n".utf8))
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()

        shutdown.begin()  // while the handler is still running
        let reply = String(decoding: try await stream.readToEnd().array, as: UTF8.self)
        #expect(reply.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(reply.lowercased().contains("connection: close\r\n"))
        #expect(reply.hasSuffix("Hello, world!\n"))
        await server.value
    }

    @Test func shutdownBeforeServeClosesTheListener() async throws {
        let shutdown = Shutdown()
        shutdown.begin()
        let listener = try TCPListener.bind(.v4(.loopback, port: 0))
        await Server.serve(listener, options: Options(shutdown: shutdown), handler: routes)
        #expect(shutdown.isDraining)
    }
}

/// Starts a server with `options`, runs `body`, then stops it.
private func withServer<R>(
    config: ServerConfig = ServerConfig(), options: Options, _ body: (SocketAddress) async throws -> R
) async throws -> R {
    let listener = try TCPListener.bind(.v4(.loopback, port: 0))
    let server = Task { await Server.serve(listener, config: config, options: options, handler: routes) }
    defer { server.cancel() }
    let address = try listener.localAddress
    let result: R
    do {
        result = try await body(address)
    } catch {
        listener.close()
        await server.value
        throw error
    }
    listener.close()
    await server.value
    return result
}

/// Sends `request` (and nothing else), then reads until the server closes.
private func send(_ request: [UInt8], to address: SocketAddress) async throws -> String {
    let stream = try await TCPStream.connect(to: address)
    defer { stream.close() }
    try await stream.write(request)
    return String(decoding: try await stream.readToEnd().array, as: UTF8.self)
}

/// The RFC-0050 D4 limits (V2) and pipelining (V4).
@Suite struct LimitTests {
    @Test func oversizedContentLengthIs413BeforeTheBody() async throws {
        let reply = try await withServer(options: Options(maxBodyBytes: 10)) { address in
            // Announces 11 bytes but sends none: the 413 must not wait for them.
            try await send(Array("POST /echo HTTP/1.1\r\nhost: x\r\ncontent-length: 11\r\n\r\n".utf8), to: address)
        }
        #expect(reply.hasPrefix("HTTP/1.1 413 Content Too Large\r\n") || reply.hasPrefix("HTTP/1.1 413 Payload Too Large\r\n"))
        #expect(reply.contains("connection: close"))
    }

    @Test func bodyAtTheLimitIsAccepted() async throws {
        let reply = try await withServer(options: Options(maxBodyBytes: 10)) { address in
            try await send(Array("POST /echo HTTP/1.1\r\nhost: x\r\ncontent-length: 10\r\nconnection: close\r\n\r\n0123456789".utf8), to: address)
        }
        #expect(reply.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(reply.hasSuffix("\r\n\r\n0123456789"))
    }

    /// A head of exactly `bytes` bytes, with `connection: close`.
    private func head(bytes: Int) -> [UInt8] {
        let start = "GET / HTTP/1.1\r\nhost: x\r\nconnection: close\r\nx-pad: "
        let end = "\r\n\r\n"
        let pad = bytes - start.utf8.count - end.utf8.count
        return Array((start + String(repeating: "a", count: pad) + end).utf8)
    }

    @Test func headAtTheByteLimitIsAccepted() async throws {
        let config = ServerConfig(maxHeadBytes: 256)
        let at = try await withServer(config: config, options: Options()) { address in
            try await send(head(bytes: 256), to: address)
        }
        #expect(at.hasPrefix("HTTP/1.1 200 OK\r\n"))
        let over = try await withServer(config: config, options: Options()) { address in
            try await send(head(bytes: 257), to: address)
        }
        #expect(over.hasPrefix("HTTP/1.1 431 "))
    }

    @Test func headersAtTheCountLimitAreAccepted() async throws {
        let config = ServerConfig(maxHeaders: 4)
        func request(headers: Int) -> [UInt8] {
            var text = "GET / HTTP/1.1\r\nhost: x\r\nconnection: close\r\n"
            for i in 0..<(headers - 2) { text += "x-\(i): y\r\n" }
            return Array((text + "\r\n").utf8)
        }
        let at = try await withServer(config: config, options: Options()) { address in
            try await send(request(headers: 4), to: address)
        }
        #expect(at.hasPrefix("HTTP/1.1 200 OK\r\n"))
        let over = try await withServer(config: config, options: Options()) { address in
            try await send(request(headers: 5), to: address)
        }
        #expect(over.hasPrefix("HTTP/1.1 431 "))
    }

    @Test func oversizedChunkedBodyIs413() async throws {
        let reply = try await withServer(options: Options(maxBodyBytes: 10)) { address in
            try await send(Array("POST /echo HTTP/1.1\r\nhost: x\r\ntransfer-encoding: chunked\r\n\r\n6\r\nabcdef\r\n6\r\nghijkl\r\n0\r\n\r\n".utf8), to: address)
        }
        #expect(reply.hasPrefix("HTTP/1.1 413 "))
        #expect(!reply.contains("200 OK"))
    }

    @Test func expectContinueOverTheLimitGets413Not100() async throws {
        let reply = try await withServer(options: Options(maxBodyBytes: 10)) { address in
            try await send(Array("POST /echo HTTP/1.1\r\nhost: x\r\nexpect: 100-continue\r\ncontent-length: 100\r\n\r\n".utf8), to: address)
        }
        #expect(reply.hasPrefix("HTTP/1.1 413 "))
        #expect(!reply.contains("100 Continue"))
    }

    @Test func slowHeadIs408() async throws {
        let options = Options(headTimeout: .milliseconds(200))
        let (reply, elapsed) = try await withServer(options: options) { address in
            let stream = try await TCPStream.connect(to: address)
            defer { stream.close() }
            let clock = ContinuousClock()
            let start = clock.now
            // One byte every 50 ms: never idle long, but the head never completes in time.
            let trickle = Task {
                for byte in "GET / HTTP/1.1\r\nhost: x\r\nx-slow: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa".utf8 {
                    guard (try? await stream.write([byte])) != nil else { return }
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
            defer { trickle.cancel() }
            let reply = String(decoding: try await stream.readToEnd().array, as: UTF8.self)
            return (reply, clock.now - start)
        }
        #expect(reply.hasPrefix("HTTP/1.1 408 Request Timeout\r\n"))
        #expect(elapsed < .seconds(2))
    }

    @Test func headJustInTimeIsServed() async throws {
        let options = Options(headTimeout: .seconds(2))
        let reply = try await withServer(options: options) { address in
            let stream = try await TCPStream.connect(to: address)
            defer { stream.close() }
            try await stream.write(Array("GET / HTTP/1.1\r\nhost: x\r\n".utf8))
            try await Task.sleep(for: .milliseconds(100))
            try await stream.write(Array("connection: close\r\n\r\n".utf8))
            return String(decoding: try await stream.readToEnd().array, as: UTF8.self)
        }
        #expect(reply.hasPrefix("HTTP/1.1 200 OK\r\n"))
    }

    @Test func pipelinedRequestsAreAnsweredInOrder() async throws {
        let reply = try await withServer(options: Options()) { address in
            try await send(Array((
                "GET /missing HTTP/1.1\r\nhost: x\r\n\r\n"
                    + "POST /echo HTTP/1.1\r\nhost: x\r\ncontent-length: 3\r\n\r\nabc"
                    + "GET / HTTP/1.1\r\nhost: x\r\nconnection: close\r\n\r\n").utf8), to: address)
        }
        let notFound = try #require(reply.firstRange(of: "HTTP/1.1 404 Not Found"))
        let echo = try #require(reply.firstRange(of: "\r\n\r\nabcHTTP/1.1 200 OK"))
        #expect(reply.hasPrefix("HTTP/1.1 404 Not Found"))
        #expect(notFound.upperBound < echo.lowerBound)
        #expect(reply.ranges(of: "HTTP/1.1 ").count == 3)
        #expect(reply.hasSuffix("Hello, world!\n"))
    }

    @Test func pipelinedRequestAfter413IsNotProcessed() async throws {
        let reply = try await withServer(options: Options(maxBodyBytes: 2)) { address in
            try await send(Array((
                "POST /echo HTTP/1.1\r\nhost: x\r\ncontent-length: 3\r\n\r\nabc"
                    + "GET / HTTP/1.1\r\nhost: x\r\n\r\n").utf8), to: address)
        }
        #expect(reply.hasPrefix("HTTP/1.1 413 "))
        #expect(reply.ranges(of: "HTTP/1.1 ").count == 1)
    }
}

/// Shutdown under load and on a signal (V3).
@Suite(.serialized) struct DrainTests {
    @Test func shutdownUnderLoadFinishesEveryRequest() async throws {
        let shutdown = Shutdown()
        let started = Atomic<Int>(0)
        let listener = try TCPListener.bind(.v4(.loopback, port: 0), backlog: 256)
        let address = try listener.localAddress
        let server = Task {
            await Server.serve(listener, options: Options(shutdown: shutdown)) { request in
                // Hold every request until shutdown has begun.
                started.add(1, ordering: .relaxed)
                while !shutdown.isDraining { try? await Task.sleep(for: .milliseconds(5)) }
                return await routes(request)
            }
        }
        let replies = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<64 {
                group.addTask {
                    let stream = try await TCPStream.connect(to: address)
                    defer { stream.close() }
                    try await stream.write(Array("GET / HTTP/1.1\r\nhost: x\r\n\r\n".utf8))
                    return String(decoding: try await stream.readToEnd().array, as: UTF8.self)
                }
            }
            // Begin only once all 64 requests are in the handler.
            for _ in 0..<2_000 where started.load(ordering: .relaxed) < 64 {
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(started.load(ordering: .relaxed) == 64)
            shutdown.begin()
            return try await group.reduce(into: []) { $0.append($1) }
        }
        await server.value
        #expect(replies.count == 64)
        for reply in replies {
            #expect(reply.hasPrefix("HTTP/1.1 200 OK\r\n"))
            #expect(reply.contains("connection: close\r\n"))
            #expect(reply.hasSuffix("Hello, world!\n"))
        }
    }

    @Test func beginOnSignalDrains() async throws {
        let shutdown = Shutdown()
        let signals = try Signals([.usr1])
        defer { signals.close() }
        shutdown.begin(on: signals)
        let listener = try TCPListener.bind(.v4(.loopback, port: 0))
        let server = Task { await Server.serve(listener, options: Options(shutdown: shutdown), handler: routes) }
        try await Task.sleep(for: .milliseconds(20))
        kill(getpid(), SIGUSR1)
        await server.value
        #expect(shutdown.isDraining)
    }
}
