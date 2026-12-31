# Changelog

All notable changes to this package are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the package uses [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Changed

- `Examples/Echo` negotiates permessage-deflate (swift-websocket 0.2.0), and the Autobahn CI job now runs cases 1–13, compression cases 12–13 included, in batches (`autobahn/run.sh`) to keep wstest's memory bounded. The library itself is unchanged.
- `Examples` requires swift-websocket 0.2.1, whose encoder keeps its window across messages, so Echo's compressed replies use context takeover (RFC-0053).
- `Examples/Fetch` and the example tests use swift-http-client's `Agent` instead of the one-shot example client, which is removed along with its connection helper (RFC-0056). Fetch now takes host names, follows redirects and decodes compressed bodies. `Examples` requires swift-net 0.4.

## [0.2.0] - 2026-12-20

### Added

- Protocol upgrades (RFC-0051 D5): a `Server.Response` with status `101` and an `upgrade` handler (`Response(switchingProtocols:upgrade:)`) hands the connection to the handler as a `Server.Upgraded` (stream, bytes already read, remote address, `isDraining`) once the response is written.
- Upgraded connections leave keep-alive and the idle timeout. On shutdown their read side is shut down, so the handler sees end of stream and can say goodbye; `serve` still waits for every connection.
- `Examples/Echo`: a WebSocket echo server on swift-websocket, checked in CI with the Autobahn fuzzingclient (cases 1–10; 12–13 need permessage-deflate, which is not supported).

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
