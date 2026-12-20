// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

import Net

extension Server {
    /// Takes over a connection after a `101 Switching Protocols` response.
    public typealias UpgradeHandler = @Sendable (Upgraded) async -> Void

    /// A connection handed to an ``UpgradeHandler`` after `101 Switching Protocols`.
    ///
    /// The connection no longer speaks HTTP: it has left keep-alive and the idle timeout,
    /// and the server closes the stream when the handler returns.
    ///
    /// When shutdown begins, the server shuts down the read side of every upgraded
    /// connection, so a pending read returns end of stream. A handler that sees end of
    /// stream while ``isDraining`` is true should say goodbye in its own protocol (a
    /// WebSocket close frame, for example) and return.
    /// ``Server/serve(_:config:options:handler:)`` returns only after every upgrade
    /// handler has returned.
    public struct Upgraded: Sendable {
        /// The connection's stream. The handler may read and write it; the server closes it.
        public let stream: TCPStream
        /// Bytes the client sent after the request head, which the server read before the
        /// upgrade. They belong to the new protocol; process them before reading `stream`.
        public let buffered: [UInt8]
        /// The address of the client.
        public let remoteAddress: SocketAddress

        let tracker: Tracker

        /// Whether shutdown has begun.
        public var isDraining: Bool { tracker.isDraining }
    }
}
