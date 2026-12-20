// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

import HTTP
import Net
import Synchronization
import Testing

@testable import HTTPServer

private let upgradeRequest = "GET /echo HTTP/1.1\r\nhost: x\r\nconnection: upgrade\r\nupgrade: echo\r\n\r\n"

/// A `101` answer whose handler echoes every byte until end of stream. On end of stream
/// during a drain it writes `bye` first.
@Sendable private func echoUpgrade(_ request: Server.Request) async -> Server.Response {
    var head = ResponseHead(status: .switchingProtocols)
    head.headers.insert(HeaderValue(static: "upgrade"), for: .connection)
    head.headers.insert(HeaderValue(static: "echo"), for: .upgrade)
    return Server.Response(switchingProtocols: head) { connection in
        do throws(NetError) {
            if !connection.buffered.isEmpty { try await connection.stream.write(connection.buffered) }
            while true {
                let bytes = try await connection.stream.read()
                if bytes.isEmpty {
                    if connection.isDraining { try await connection.stream.write(Array("bye".utf8)) }
                    return
                }
                try await connection.stream.write(bytes)
            }
        } catch {}
    }
}

private final class Flag: Sendable {
    let value = Atomic(false)
}

/// Reads until the text read so far contains `marker`, and returns all of it.
private func read(_ stream: TCPStream, until marker: String) async throws -> String {
    var text = ""
    while !text.contains(marker) {
        let bytes = try await stream.read()
        if bytes.isEmpty { break }
        text += String(decoding: bytes.array, as: UTF8.self)
    }
    return text
}

/// The RFC-0051 D5 upgrade hook.
@Suite struct UpgradeTests {
    private func start(
        options: Options = Options(), handler: @escaping Server.Handler = echoUpgrade
    ) throws -> (TCPListener, SocketAddress, Task<Void, Never>) {
        let listener = try TCPListener.bind(.v4(.loopback, port: 0))
        let server = Task { await Server.serve(listener, options: options, handler: handler) }
        return (listener, try listener.localAddress, server)
    }

    @Test func handlerTakesOverWithBufferedBytes() async throws {
        let (listener, address, server) = try start()
        let stream = try await TCPStream.connect(to: address)
        defer { stream.close() }
        // The first bytes of the new protocol arrive in the same write as the head.
        try await stream.write(Array((upgradeRequest + "early").utf8))
        let first = try await read(stream, until: "early")
        #expect(first.hasPrefix("HTTP/1.1 101 Switching Protocols\r\n"))
        #expect(first.lowercased().contains("connection: upgrade\r\n"))
        #expect(!first.lowercased().contains("content-length"))
        #expect(!first.lowercased().contains("transfer-encoding"))
        #expect(first.hasSuffix("\r\n\r\nearly"))

        try await stream.write(Array("GET / HTTP/1.1\r\n\r\n".utf8))  // not HTTP any more
        #expect(try await read(stream, until: "\r\n\r\n") == "GET / HTTP/1.1\r\n\r\n")
        try stream.shutdown(.write)
        #expect(try await stream.readToEnd().isEmpty)  // the server closes after the handler
        listener.close()
        await server.value
    }

    @Test func upgradeIsIgnoredWithoutStatus101() async throws {
        let called = Flag()
        let (listener, address, server) = try start { _ in
            var response = Server.Response(status: .ok, body: Array("plain".utf8))
            response.upgrade = { _ in called.value.store(true, ordering: .relaxed) }
            return response
        }
        let stream = try await TCPStream.connect(to: address)
        defer { stream.close() }
        try await stream.write(Array("GET / HTTP/1.1\r\nhost: x\r\n\r\nGET / HTTP/1.1\r\nhost: x\r\nconnection: close\r\n\r\n".utf8))
        let reply = String(decoding: try await stream.readToEnd().array, as: UTF8.self)
        #expect(reply.split(separator: "HTTP/1.1 200 OK").count == 2)  // still keep-alive
        let wasCalled = called.value.load(ordering: .relaxed)
        #expect(!wasCalled)
        listener.close()
        await server.value
    }

    @Test func idleTimeoutDoesNotCloseUpgradedConnections() async throws {
        let (listener, address, server) = try start(options: Options(idleTimeout: .milliseconds(50)))
        let stream = try await TCPStream.connect(to: address)
        defer { stream.close() }
        try await stream.write(Array(upgradeRequest.utf8))
        _ = try await read(stream, until: "\r\n\r\n")
        try await Task.sleep(for: .milliseconds(300))  // several idle timeouts
        try await stream.write(Array("still here".utf8))
        #expect(try await read(stream, until: "here") == "still here")
        try stream.shutdown(.write)
        _ = try await stream.readToEnd()
        listener.close()
        await server.value
    }

    @Test func shutdownEndsTheReadSoTheHandlerCanSayGoodbye() async throws {
        let shutdown = Shutdown()
        let (_, address, server) = try start(options: Options(idleTimeout: nil, shutdown: shutdown))
        let stream = try await TCPStream.connect(to: address)
        defer { stream.close() }
        try await stream.write(Array(upgradeRequest.utf8))
        _ = try await read(stream, until: "\r\n\r\n")
        try await stream.write(Array("ping".utf8))
        #expect(try await read(stream, until: "ping") == "ping")

        shutdown.begin()
        let rest = String(decoding: try await stream.readToEnd().array, as: UTF8.self)
        #expect(rest == "bye")
        await server.value  // returns once the upgrade handler has
    }

    @Test func upgradeDuringDrainKeepsItsConnectionHeaderAndEndsAtOnce() async throws {
        let shutdown = Shutdown()
        let started = AsyncStream<Void>.makeStream()
        let (_, address, server) = try start(options: Options(idleTimeout: nil, shutdown: shutdown)) { request in
            started.continuation.yield()
            try? await Task.sleep(for: .milliseconds(200))
            return await echoUpgrade(request)
        }
        let stream = try await TCPStream.connect(to: address)
        defer { stream.close() }
        try await stream.write(Array(upgradeRequest.utf8))
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()

        shutdown.begin()  // while the handler decides
        let reply = String(decoding: try await stream.readToEnd().array, as: UTF8.self)
        #expect(reply.hasPrefix("HTTP/1.1 101 Switching Protocols\r\n"))
        #expect(reply.lowercased().contains("connection: upgrade\r\n"))
        #expect(reply.hasSuffix("\r\n\r\nbye"))
        await server.value
    }
}
