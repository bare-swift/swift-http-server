// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

import HTTP
import HTTP1
import Net

/// An HTTP/1.1 server loop: swift-net moves the bytes, swift-http1 decides what they mean.
///
/// Each connection runs in its own task and serves requests one after another until either
/// side asks to close, a limit trips, or shutdown begins.
public enum Server {
    /// Answers one request. The body has been read in full.
    public typealias Handler = @Sendable (Request) async -> Response

    /// Accepts connections until the listener is closed or `options.shutdown` begins, then
    /// returns once every connection has finished.
    public static func serve(
        _ listener: TCPListener,
        config: ServerConfig = ServerConfig(),
        options: Options = Options(),
        handler: @escaping Handler
    ) async {
        let tracker = options.shutdown?.connections ?? Tracker()
        tracker.watch(listener)

        // One sweeper per server enforces the idle timeout, so a request costs two lock
        // operations rather than a timer per read (gate 50–51 retrospective, item 4).
        let sweeper: Task<Void, Never>? = options.idleTimeout.map { timeout in
            let interval = min(timeout / 4, .seconds(1))
            return Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: interval)
                    for stream in tracker.expireIdle(olderThan: options.idleTimeout) { stream.close() }
                }
            }
        }
        defer { sweeper?.cancel() }

        await withDiscardingTaskGroup { group in
            while true {
                guard let (stream, remote) = try? await listener.accept() else { return }
                group.addTask {
                    var connection = Connection(stream, id: tracker.connectionID())
                    let context = Context(
                        config: config, options: options, tracker: tracker, handler: handler, remote: remote)
                    try? await context.handle(&connection)
                    tracker.leave(connection.id)
                    stream.close()
                }
            }
        }
    }

    static func errorResponse(_ code: UInt16) -> [UInt8] {
        let status = try! StatusCode(code)
        return Array(
            "HTTP/1.1 \(code) \(status.canonicalReason ?? "Error")\r\ncontent-length: 0\r\nconnection: close\r\n\r\n".utf8)
    }
}

/// Everything one connection needs.
struct Context: Sendable {
    let config: ServerConfig
    let options: Options
    let tracker: Tracker
    let handler: Server.Handler
    let remote: SocketAddress

    /// Serves requests on one connection until it must close.
    func handle(_ connection: inout Connection) async throws(NetError) {
        try connection.stream.setNoDelay(true)
        while true {
            guard try await serveOne(&connection) else { return }
        }
    }

    /// Fills `connection` while it waits in `phase`. Returns false if it should close: the
    /// peer closed it, a timeout expired it, or shutdown began.
    func waitForBytes(_ connection: inout Connection, _ phase: Tracker.Phase) async throws(NetError) -> Bool {
        guard tracker.enter(connection.id, connection.stream, phase) else { return false }
        let filled: Bool
        do {
            filled = try await connection.fill()
        } catch .closed {
            return false  // closed by shutdown or a timeout
        }
        // Leave the waiting set before serving; if a timeout or shutdown took the
        // connection meanwhile, it is already closed.
        guard tracker.leave(connection.id) else { return false }
        return filled
    }

    /// Serves one request. Returns whether the connection can be reused.
    func serveOne(_ connection: inout Connection) async throws(NetError) -> Bool {
        var output: [UInt8] = []

        // 0. Between requests, the connection is idle.
        if connection.pending.isEmpty {
            guard try await waitForBytes(&connection, .idle) else { return false }
        }

        // 1. The request head, which must arrive within the head timeout. Most heads arrive
        // in one read and need no timer; only a partial head waits with a deadline.
        var reply = Reply(config: config)
        var head: RequestHead
        // A head that is not complete yet registers as waiting, so shutdown can close it.
        var registered = false
        let deadline = options.headTimeout.map { ContinuousClock.now + $0 }
        while true {
            do {
                let (used, request) = try reply.tryRequest(connection.pending[...])
                if let request {
                    connection.consume(used)
                    head = request
                    break
                }
            } catch {
                if registered { guard tracker.leave(connection.id) else { return false } }
                return try await reject(error == .headTooLarge || error == .tooManyHeaders ? 431 : 400, &connection)
            }
            if !registered {
                guard tracker.enter(connection.id, connection.stream, .head) else { return false }
                registered = true
            }
            let filled: Bool
            do {
                filled = try await connection.fill(until: deadline)
            } catch .timedOut {
                guard tracker.leave(connection.id) else { return false }
                return try await reject(408, &connection)
            } catch .closed {
                return false  // closed by shutdown
            }
            guard filled else { return false }
        }
        if registered { guard tracker.leave(connection.id) else { return false } }

        // 2. The body, if any, after `100 Continue` if the client asked for it.
        if let length = Self.contentLength(head), length > options.maxBodyBytes {
            return try await reject(413, &connection)
        }
        var body: [UInt8] = []
        let provide: Reply<ReplyState.ProvideResponse>
        do {
            guard let next = reply.proceed() else { return false }
            switch consume next {
            case .send100(let send100):
                var recv = try send100.accept(into: &output)
                try await connection.write(output)
                output.removeAll(keepingCapacity: true)
                switch try await readBody(&recv, &connection, into: &body) {
                case .complete: provide = recv.proceed()
                case .closed: return false
                case .tooLarge:
                    return try await reject(413, &connection)
                }
            case .recvBody(var recv):
                switch try await readBody(&recv, &connection, into: &body) {
                case .complete: provide = recv.proceed()
                case .closed: return false
                case .tooLarge:
                    return try await reject(413, &connection)
                }
            case .provideResponse(let p):
                provide = p
            }
        } catch let error as NetError {
            throw error
        } catch {
            return try await reject(400, &connection)
        }

        // 3. The response.
        var response = await handler(Server.Request(head: head, body: body, remoteAddress: remote))
        // RFC 9110 §6.6.1: an origin server with a clock must send Date.
        if response.head.headers[.date] == nil {
            response.head.headers.insert(connection.dateHeader(), for: .date)
        }
        let upgrade = response.head.status.code == 101 ? response.upgrade : nil
        // While draining, tell the client this connection ends after this response. An
        // upgrade keeps its `connection: upgrade`; its handler learns of the drain instead.
        let draining = tracker.isDraining
        if draining && upgrade == nil {
            response.head.headers.insert(HeaderValue(static: "close"), for: .connection)
        }
        do {
            var send = try provide.provide(response.head)
            while !send.isFinished { _ = try send.write(into: &output) }
            let cleanup: Reply<ReplyState.Cleanup>
            switch send.proceed() {
            case .sendBody(var sendBody):
                var input = response.body[...]
                while !input.isEmpty {
                    let (used, _) = try sendBody.write(input, into: &output)
                    input = input.dropFirst(used)
                }
                _ = try sendBody.write([], into: &output)
                cleanup = sendBody.proceed()
            case .cleanup(let c):
                cleanup = c
            }
            try await connection.write(output)
            if let upgrade {
                // 3a. The connection now belongs to the upgrade handler.
                tracker.enterUpgraded(connection.id, connection.stream)
                let upgraded = Server.Upgraded(
                    stream: connection.stream, buffered: connection.pending, remoteAddress: remote,
                    tracker: tracker)
                connection.consume(connection.pending.count)
                await upgrade(upgraded)
                tracker.leaveUpgraded(connection.id)
                return false
            }
            return !cleanup.mustCloseConnection && !draining
        } catch {
            try await connection.write(Server.errorResponse(500))
            return false
        }
    }

    /// Sends an error response and closes the connection gracefully: after the response,
    /// the write side is shut down and unread input is discarded for up to a second, so
    /// the client reads the response instead of a reset (a "lingering close"). Returns false.
    func reject(_ code: UInt16, _ connection: inout Connection) async throws(NetError) -> Bool {
        try await connection.write(Server.errorResponse(code))
        try? connection.stream.shutdown(.write)
        let stream = connection.stream
        _ = try? await withTimeout(.seconds(1)) { () throws(NetError) in
            var discarded = 0
            while discarded < 1 << 20 {
                let bytes = try await stream.read()
                if bytes.isEmpty { return }
                discarded += bytes.count
            }
        }
        return false
    }

    enum BodyResult { case complete, closed, tooLarge }

    /// Reads the whole request body, up to `maxBodyBytes`.
    func readBody(
        _ recv: inout Reply<ReplyState.RecvBody>,
        _ connection: inout Connection,
        into body: inout [UInt8]
    ) async throws(HTTP1Error) -> BodyResult {
        while !recv.isEnded {
            let (used, produced) = try recv.read(connection.pending[...], into: &body)
            connection.consume(used)
            if body.count > options.maxBodyBytes { return .tooLarge }
            if used == 0 && produced == 0 {
                guard (try? await connection.fill()) == true else { return .closed }
            }
        }
        return .complete
    }

    /// The request's `content-length`, if it has exactly one valid value.
    static func contentLength(_ head: RequestHead) -> Int? {
        guard let value = head.headers[.contentLength], let text = try? value.string() else { return nil }
        return Int(text)
    }
}
