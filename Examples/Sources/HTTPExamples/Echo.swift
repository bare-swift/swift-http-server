// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

import HTTP
import HTTPServer
import Net
import WebSocket

/// A WebSocket echo server: every text or binary message comes back unchanged.
///
/// The handshake is swift-websocket's `ServerHandshake`; the connection is taken over with
/// swift-http-server's upgrade hook, and ``session(_:config:)`` moves bytes between the
/// socket and the sans-IO `WebSocket`.
public enum Echo {
    /// Answers a WebSocket handshake on any path with `101` and an echo session; anything
    /// else gets `426 Upgrade Required` (or `400` for a broken handshake).
    @Sendable public static func handle(_ request: Server.Request) async -> Server.Response {
        guard request.head.headers[.upgrade] != nil else {
            var response = Server.Response(status: .upgradeRequired)
            response.head.headers.insert(HeaderValue(static: "websocket"), for: .upgrade)
            return response
        }
        do {
            // permessage-deflate if the client offers it (RFC 7692).
            let (head, deflate) = try ServerHandshake.response(for: request.head, compression: DeflateConfig())
            return Server.Response(switchingProtocols: head) { connection in
                await session(connection, deflate: deflate)
            }
        } catch {
            return Server.Response(status: .badRequest, body: Array("\(error)\n".utf8))
        }
    }

    /// Echoes messages until the close handshake ends, the client goes away, or shutdown
    /// begins (then it sends close code 1001). Messages are compressed if `deflate` is set.
    public static func session(
        _ connection: Server.Upgraded, config: WebSocketConfig = WebSocketConfig(), deflate: NegotiatedDeflate? = nil
    ) async {
        var socket = WebSocket(partiallyRead: connection.buffered, role: .server, config: config, deflate: deflate)
        var output: [UInt8] = []
        // Sends whatever the connection has queued: echoes, pongs, close frames.
        func flush() async throws(NetError) {
            output.removeAll(keepingCapacity: true)
            socket.write(into: &output)
            if !output.isEmpty { try await connection.stream.write(output) }
        }
        do throws(NetError) {
            while true {
                // Answer every complete message already fed.
                do {
                    while let message = try socket.read() {
                        switch message {
                        case .text, .binary: try socket.send(message)
                        default: break  // pings are answered by the connection itself
                        }
                    }
                } catch {
                    // The close handshake finished, or the peer broke the protocol: say why,
                    // send what is queued, and let the server close the socket.
                    if let code = closeCode(for: error) { try? socket.close(CloseFrame(code: code)) }
                    try await flush()
                    return
                }
                try await flush()

                let bytes = try await connection.stream.read(maxLength: 65_536)
                if bytes.isEmpty {
                    if connection.isDraining && socket.canWrite {
                        try? socket.close(CloseFrame(code: .away, reason: "server shutting down"))
                        try await flush()
                    }
                    return
                }
                socket.feed(bytes.array)
            }
        } catch {
            return  // the socket failed; nothing more can be sent
        }
    }

    /// The close code that explains `error` to the peer, or nil if no close frame is due.
    static func closeCode(for error: WebSocketError) -> CloseCode? {
        switch error {
        case .connectionClosed, .alreadyClosed, .sendAfterClosing: nil
        case .utf8: .invalid
        case .messageTooLong: .size
        case .compression: .invalid
        default: .protocol
        }
    }
}
