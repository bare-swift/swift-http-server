# ``HTTPServer``

A small, correct HTTP/1.1 server loop on swift-net and swift-http1.

## Overview

`HTTPServer` accepts connections, reads requests with swift-http1's state machine, calls
one handler per request, and writes the responses. It adds what an origin server must do
(a `Date` header, keep-alive, pipelining) and what a server exposed to clients needs
(limits, timeouts, graceful shutdown). It is not a framework: there is no routing and no
middleware (RFC-0050).

```swift
import AsyncSignal
import HTTP
import HTTPServer
import Net

let listener = try TCPListener.bind(.v4(.loopback, port: 8080))
let shutdown = Shutdown()
shutdown.begin(on: try Signals([.term, .int]))

await Server.serve(listener, options: Options(shutdown: shutdown)) { request in
    Server.Response(status: .ok, body: Array("Hello, world!\n".utf8))
}
```

### Limits

| Limit | Default | When it trips |
|---|---|---|
| `ServerConfig.maxHeadBytes`, `maxHeaders` | 64 KiB, 128 | 431, then close |
| ``Options/headTimeout`` | 10 s | 408, then close |
| ``Options/maxBodyBytes`` | 1 MiB | 413, then close (before reading the body when `content-length` says so) |
| ``Options/idleTimeout`` | 30 s | close |

After an error response, the server shuts down its write side and discards input for up to
a second before closing, so the client reads the response rather than a reset.

### Graceful shutdown

``Shutdown/begin()`` stops accepting, closes connections that are waiting for a request,
and lets requests in progress finish with `connection: close`. Then
``Server/serve(_:config:options:handler:)`` returns.

### Protocol upgrades

Answer with ``Server/Response/init(switchingProtocols:upgrade:)`` and, once the `101`
response is written, the upgrade handler owns the connection as a ``Server/Upgraded``:
the stream, any bytes the client sent after the request head, and whether shutdown has
begun. This is how a WebSocket server is built on swift-websocket; see `Examples/Echo`.

## Topics

### Serving

- ``Server``
- ``Options``
- ``Shutdown``

### Upgrades

- ``Server/Upgraded``
- ``Server/UpgradeHandler``
