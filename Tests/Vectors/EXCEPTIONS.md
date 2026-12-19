# Test-parity exceptions

Per [RFC-0002](https://github.com/bare-swift/bare-swift/blob/main/rfcs/0002-test-parity-policy.md), this file records how the tests differ from upstream.

## No upstream

This package has no source crate (RFC-0050), so there are no upstream tests to port. The protocol itself is tested in swift-http1, which ports ureq-proto 0.7.2's tests.

The tests here are behavioural, over real loopback sockets, and cover RFC-0050's acceptance criteria:

- **Serving** (`ServeTests`): routes, keep-alive, chunked bodies, `Expect: 100-continue`, HEAD, a `Date` on every response, 400, a smuggling-shaped request rejected, and 431.
- **Limits** (`LimitTests`): 413 before the body for a large `content-length`, at the limit accepted, a head exactly at `maxHeadBytes` and `maxHeaders` accepted and one over answered with 431, chunked over the limit, 413 instead of `100 Continue`, 408 for a slow head, a head just in time, pipelined requests in order, and nothing processed after a 413.
- **Timeouts and shutdown** (`ShutdownTests`, `DrainTests`): idle close, idle connections closed on drain, a listener closed when shutdown starts before `serve`, a request in flight finishing with `connection: close`, shutdown under load finishing every started request, and shutdown on a signal.
