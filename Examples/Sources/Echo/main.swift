// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

// swift run Echo [port] [address]
//   A WebSocket echo server on ws://127.0.0.1:9001/ (the address the Autobahn
//   fuzzingclient is pointed at in CI). Pass 0.0.0.0 as the address to accept
//   connections from a container.
//
// SIGTERM or Control-C sends close code 1001 to every client and exits.

import AsyncSignal
import HTTPExamples
import HTTPServer
import Net

let arguments = CommandLine.arguments.dropFirst()
let port = arguments.first.flatMap { UInt16($0) } ?? 9001
let host = arguments.dropFirst().first.flatMap { IPv4Address($0) } ?? .loopback
let listener = try TCPListener.bind(.v4(host, port: port))
let shutdown = Shutdown()
let signals = try Signals([.term, .int])
Task {
    guard let signal = try? await signals.next() else { return }
    print("received \(signal), draining")
    shutdown.begin()
}
print("listening on ws://\(try listener.localAddress)/")
await Server.serve(listener, options: Options(idleTimeout: .seconds(60), shutdown: shutdown), handler: Echo.handle)
signals.close()
print("stopped")
