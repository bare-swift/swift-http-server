// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

import HTTP
import Net

extension Server {
    /// A request whose body has been read in full.
    public struct Request: Sendable {
        /// The request line and headers.
        public var head: RequestHead
        /// The whole body, at most ``Options/maxBodyBytes`` long. Empty if there was none.
        public var body: [UInt8]
        /// The address of the client.
        public var remoteAddress: SocketAddress

        public init(head: RequestHead, body: [UInt8] = [], remoteAddress: SocketAddress) {
            self.head = head
            self.body = body
            self.remoteAddress = remoteAddress
        }
    }

    /// A response to send.
    ///
    /// The server adds a `Date` header if there is none. Set `content-length` yourself, or
    /// leave it out and the response is sent with chunked transfer coding.
    ///
    /// To switch protocols, answer with status `101` and an ``upgrade`` handler: after the
    /// response head is written, the handler takes over the connection. See
    /// ``init(switchingProtocols:upgrade:)``.
    public struct Response: Sendable {
        /// The status line and headers.
        public var head: ResponseHead
        /// The whole body.
        public var body: [UInt8]
        /// Takes over the connection after the response, if the status is `101 Switching
        /// Protocols`. Ignored for any other status.
        public var upgrade: UpgradeHandler?

        public init(head: ResponseHead, body: [UInt8] = []) {
            self.head = head
            self.body = body
        }

        /// A `101 Switching Protocols` response whose `upgrade` handler takes over the
        /// connection once `head` is written.
        ///
        /// ```swift
        /// let head = try ServerHandshake.response(for: request.head)  // swift-websocket
        /// return Server.Response(switchingProtocols: head) { connection in
        ///     // speak WebSocket on connection.stream
        /// }
        /// ```
        ///
        /// `head` should have status `101`; with any other status the handler never runs.
        public init(switchingProtocols head: ResponseHead, upgrade: @escaping UpgradeHandler) {
            self.head = head
            self.body = []
            self.upgrade = upgrade
        }

        /// A response with `status`, `body` and a matching `content-length`.
        public init(status: StatusCode, body: [UInt8] = [], contentType: HeaderValue? = nil) {
            var head = ResponseHead(status: status)
            if let contentType { head.headers.insert(contentType, for: .contentType) }
            head.headers.insert(HeaderValue(body.count), for: .contentLength)
            self.init(head: head, body: body)
        }
    }
}
