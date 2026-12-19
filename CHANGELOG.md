# Changelog

All notable changes to this package are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the package uses [Semantic Versioning](https://semver.org/).

## [0.1.1] - 2026-12-19

### Fixed

- A request with more headers than `ServerConfig.maxHeaders` is answered with 431, as documented, instead of 400.

## [0.1.0] - 2026-12-19

### Added

- `Server.serve(_:config:options:handler:)`: accepts connections and serves HTTP/1.1 with keep-alive, pipelining, `Expect: 100-continue` and a `Date` header (RFC-0050).
- `Server.Request` and `Server.Response`, with whole bodies.
- `Options`: `idleTimeout` (30 s), `headTimeout` (10 s, answered with 408), `maxBodyBytes` (1 MiB, answered with 413) and `shutdown`.
- `Shutdown`: graceful shutdown, by hand or on signals (`begin(on:)`, swift-signal).
- Error responses (400, 408, 413, 431) close with a lingering close, so clients read the response instead of a reset.
- `Examples/`: `Serve`, `Fetch` and `ServeLoad`, moved from swift-http1.
