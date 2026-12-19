# swift-http-server

A small, correct HTTP/1.1 server loop for Swift. It accepts connections with [swift-net](https://github.com/bare-swift/swift-net), reads requests with the [swift-http1](https://github.com/bare-swift/swift-http1) state machine, calls one handler per request, and writes the responses. It's Sendable and Foundation-free.

Part of the [bare-swift](https://github.com/bare-swift) ecosystem. The design is [RFC-0050](https://github.com/bare-swift/bare-swift/blob/main/rfcs/0050-http-server-package.md). It is not a port of a Rust crate, and it is not a framework: there is no routing and no middleware.

## Install

```swift
.package(url: "https://github.com/bare-swift/swift-http-server.git", from: "0.1.0")
```

```swift
.product(name: "HTTPServer", package: "swift-http-server")
```

## Usage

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

`serve` returns once shutdown has finished. The handler gets a `Server.Request` (head, whole body, remote address) and returns a `Server.Response`; `content-length` and `Date` are added for you.

## What it handles

- Keep-alive and pipelining (responses in request order), `Expect: 100-continue`, chunked and `Content-Length` bodies.
- A `Date` header on every response (swift-httpdate).
- Limits, all configurable on `Options` and swift-http1's `ServerConfig`:

| Limit | Default | When it trips |
|---|---|---|
| `ServerConfig.maxHeadBytes`, `maxHeaders` | 64 KiB, 128 | 431, then close |
| `Options.headTimeout` | 10 s | 408, then close |
| `Options.maxBodyBytes` | 1 MiB | 413, then close (before the body when `content-length` says so, and instead of `100 Continue`) |
| `Options.idleTimeout` | 30 s | close |

- Graceful shutdown (`Shutdown`, optionally on signals via swift-signal): stop accepting, close idle connections, let requests in flight finish with `connection: close`.

## Examples

[Examples/](Examples) has `Serve` (a few routes, drains on SIGTERM or Control-C), `Fetch` (a client on swift-http1's `Call`) and `ServeLoad` (an in-process load test). From `Examples/`: `swift run Serve`, then `swift run Fetch`.

## License

Apache 2.0 with LLVM exceptions. See [LICENSE](LICENSE).
