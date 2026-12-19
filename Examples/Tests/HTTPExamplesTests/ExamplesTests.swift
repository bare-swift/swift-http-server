// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

import Bytes
import HTTP
import HTTPServer
import Net
import Testing

import HTTPExamples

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

/// U4: a client GET through swift-http1 against Serve, in the same test run.
@Suite struct FetchTests {
    @Test func fetchRoot() async throws {
        let (head, body) = try await withServer { address in
            try await Client.fetch(RequestHead(method: .get, uri: try URI("http://\(address)/")))
        }
        #expect(head.status == .ok)
        #expect(head.headers[.contentType] == "text/plain")
        #expect(body == Routes.hello)
    }

    @Test func fetchMissing() async throws {
        let (head, body) = try await withServer { address in
            try await Client.fetch(RequestHead(method: .get, uri: try URI("http://\(address)/missing")))
        }
        #expect(head.status == .notFound)
        #expect(body.isEmpty)
    }

    @Test func postEcho() async throws {
        let payload = Array(repeating: UInt8(ascii: "z"), count: 100_000)
        let (head, body) = try await withServer { address in
            var request = RequestHead(method: .post, uri: try URI("http://\(address)/echo"))
            request.headers.insert(HeaderValue(payload.count), for: .contentLength)
            return try await Client.fetch(request, body: payload)
        }
        #expect(head.status == .ok)
        #expect(body == payload)
    }

    @Test func postChunkedEcho() async throws {
        let payload = Array("chunked upload".utf8)
        let (head, body) = try await withServer { address in
            var request = RequestHead(method: .post, uri: try URI("http://\(address)/echo"))
            request.headers.insert(HeaderValue(static: "chunked"), for: .transferEncoding)
            return try await Client.fetch(request, body: payload)
        }
        #expect(head.status == .ok)
        #expect(body == payload)
    }
}

