// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

import HTTP
import HTTPServer

/// HTTPHello's routes, plus `POST /echo`, which returns the request body.
public enum Routes {
    public static let hello = Array("Hello, world!\n".utf8)

    @Sendable public static func handle(_ request: Server.Request) async -> Server.Response {
        switch (request.head.method, request.head.uri.path) {
        case (.get, "/"), (.head, "/"):
            return Server.Response(status: .ok, body: hello, contentType: HeaderValue(static: "text/plain"))
        case (.post, "/echo"):
            return Server.Response(status: .ok, body: request.body, contentType: HeaderValue(static: "application/octet-stream"))
        default:
            return Server.Response(status: .notFound)
        }
    }
}
