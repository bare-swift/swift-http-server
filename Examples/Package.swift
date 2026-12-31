// swift-tools-version: 6.4
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

// A server, a WebSocket echo server and a client built from swift-http-server, swift-http-client and swift-net. They are
// examples, not published products.

import PackageDescription

let package = Package(
    name: "HTTPServerExamples",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(path: ".."),
        .package(url: "https://github.com/bare-swift/swift-http1.git", from: "0.1.0"),
        .package(url: "https://github.com/bare-swift/swift-http.git", from: "0.1.0"),
        .package(url: "https://github.com/bare-swift/swift-net.git", from: "0.4.0"),
        .package(url: "https://github.com/bare-swift/swift-http-client.git", from: "0.1.0"),
        .package(url: "https://github.com/bare-swift/swift-bytes.git", from: "1.0.0"),
        .package(url: "https://github.com/bare-swift/swift-httpdate.git", from: "0.1.0"),
        .package(url: "https://github.com/bare-swift/swift-signal.git", from: "0.1.0"),
        .package(url: "https://github.com/bare-swift/swift-websocket.git", from: "0.2.1")
    ],
    targets: [
        .target(
            name: "HTTPExamples",
            dependencies: [
                .product(name: "HTTPServer", package: "swift-http-server"),
                .product(name: "HTTP1", package: "swift-http1"),
                .product(name: "HTTP", package: "swift-http"),
                .product(name: "Net", package: "swift-net"),
                .product(name: "Bytes", package: "swift-bytes"),
                .product(name: "HTTPDate", package: "swift-httpdate"),
                .product(name: "WebSocket", package: "swift-websocket")
            ]
        ),
        .executableTarget(
            name: "Serve",
            dependencies: [
                "HTTPExamples",
                .product(name: "HTTPServer", package: "swift-http-server"),
                .product(name: "Net", package: "swift-net"),
                .product(name: "AsyncSignal", package: "swift-signal")
            ]
        ),
        .executableTarget(
            name: "Fetch",
            dependencies: [
                .product(name: "HTTPClient", package: "swift-http-client"),
                .product(name: "HTTP", package: "swift-http")
            ]
        ),
        .executableTarget(
            name: "Echo",
            dependencies: [
                "HTTPExamples",
                .product(name: "HTTPServer", package: "swift-http-server"),
                .product(name: "Net", package: "swift-net"),
                .product(name: "AsyncSignal", package: "swift-signal")
            ]
        ),
        .executableTarget(
            name: "ServeLoad",
            dependencies: [
                "HTTPExamples",
                .product(name: "HTTPServer", package: "swift-http-server"),
                .product(name: "Net", package: "swift-net"),
                .product(name: "Bytes", package: "swift-bytes")
            ]
        ),
        .testTarget(
            name: "HTTPExamplesTests",
            dependencies: [
                "HTTPExamples",
                .product(name: "HTTPServer", package: "swift-http-server"),
                .product(name: "HTTP", package: "swift-http"),
                .product(name: "Net", package: "swift-net"),
                .product(name: "Bytes", package: "swift-bytes"),
                .product(name: "WebSocket", package: "swift-websocket"),
                .product(name: "HTTPClient", package: "swift-http-client")
            ]
        )
    ]
)
