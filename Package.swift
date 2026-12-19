// swift-tools-version: 6.4
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

import PackageDescription

let package = Package(
    name: "swift-http-server",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "HTTPServer", targets: ["HTTPServer"])
    ],
    dependencies: [
        .package(url: "https://github.com/bare-swift/swift-http1.git", from: "0.1.0"),
        .package(url: "https://github.com/bare-swift/swift-http.git", from: "0.1.0"),
        .package(url: "https://github.com/bare-swift/swift-net.git", from: "0.3.0"),
        .package(url: "https://github.com/bare-swift/swift-bytes.git", from: "1.0.0"),
        .package(url: "https://github.com/bare-swift/swift-httpdate.git", from: "0.1.0"),
        .package(url: "https://github.com/bare-swift/swift-signal.git", from: "0.1.0"),
        .package(url: "https://github.com/swiftlang/swift-docc-plugin.git", from: "1.4.0")
    ],
    targets: [
        .target(
            name: "HTTPServer",
            dependencies: [
                .product(name: "HTTP1", package: "swift-http1"),
                .product(name: "HTTP", package: "swift-http"),
                .product(name: "Net", package: "swift-net"),
                .product(name: "Bytes", package: "swift-bytes"),
                .product(name: "HTTPDate", package: "swift-httpdate"),
                .product(name: "AsyncSignal", package: "swift-signal")
            ]
        ),
        .testTarget(
            name: "HTTPServerTests",
            dependencies: [
                "HTTPServer",
                .product(name: "HTTP", package: "swift-http"),
                .product(name: "HTTP1", package: "swift-http1"),
                .product(name: "Net", package: "swift-net"),
                .product(name: "Bytes", package: "swift-bytes"),
                .product(name: "HTTPDate", package: "swift-httpdate"),
                .product(name: "AsyncSignal", package: "swift-signal")
            ]
        )
    ]
)
