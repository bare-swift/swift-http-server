// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

/// How connections are served, besides the protocol limits in swift-http1's `ServerConfig`.
public struct Options: Sendable {
    /// How long a keep-alive connection may wait for its next request before it is closed
    /// without a response. `nil` waits forever. The default is 30 seconds.
    public var idleTimeout: Duration?

    /// How long a client may take to send a request head, counted from its first byte.
    /// When it runs out, the server answers 408 and closes the connection. `nil` waits
    /// forever. The default is 10 seconds.
    public var headTimeout: Duration?

    /// The largest request body accepted. A larger `content-length` is answered with 413
    /// before the body is read; a chunked body is answered with 413 once it passes the
    /// limit. The connection then closes. The default is 1 MiB.
    public var maxBodyBytes: Int

    /// Graceful shutdown, if any.
    public var shutdown: Shutdown?

    public init(
        idleTimeout: Duration? = .seconds(30),
        headTimeout: Duration? = .seconds(10),
        maxBodyBytes: Int = 1 << 20,
        shutdown: Shutdown? = nil
    ) {
        self.idleTimeout = idleTimeout
        self.headTimeout = headTimeout
        self.maxBodyBytes = maxBodyBytes
        self.shutdown = shutdown
    }
}
