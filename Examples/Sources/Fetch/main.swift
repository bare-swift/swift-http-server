// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

// swift run Fetch [uri]      (default http://127.0.0.1:8080/)

import HTTPClient

let target = CommandLine.arguments.dropFirst().first ?? "http://127.0.0.1:8080/"
var config = Config()
config.httpStatusAsError = false
let response = try await Agent(config: config).get(target)
let head = response.head
print(head.version, head.status.code, head.status.canonicalReason ?? "")
for (name, value) in head.headers { print("\(name.rawValue): \(value.description)") }
print()
print(try await response.body.readString(), terminator: "")
