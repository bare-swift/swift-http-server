// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
// Copyright (c) 2026 The bare-swift Project Authors.

import AsyncSignal
import Net

/// Graceful shutdown for ``Server``.
///
/// After ``begin()``, the server stops accepting, closes connections that are waiting for
/// a request, lets requests already being served finish (their responses carry
/// `connection: close`), shuts down the read side of upgraded connections (see
/// ``Server/Upgraded``), and then ``Server/serve(_:config:options:handler:)`` returns once
/// every connection has finished.
///
/// One `Shutdown` may be shared by several `serve` calls, for example one per listener.
public final class Shutdown: Sendable {
    private let tracker = Tracker()

    public init() {}

    /// Whether ``begin()`` has been called.
    public var isDraining: Bool { tracker.isDraining }

    /// Starts draining. Calling it again does nothing.
    public func begin() { tracker.drain() }

    /// Begins draining on the first signal `signals` delivers.
    ///
    /// ```swift
    /// let shutdown = Shutdown()
    /// shutdown.begin(on: try Signals([.term, .int]))
    /// await Server.serve(listener, options: Options(shutdown: shutdown), handler: handle)
    /// ```
    @discardableResult
    public func begin(on signals: Signals) -> Task<Void, Never> {
        Task {
            guard (try? await signals.next()) != nil else { return }
            begin()
        }
    }

    var connections: Tracker { tracker }
}

/// The connections that are waiting: between requests (idle) or partway through a request
/// head. Shutdown and the timeouts close them from outside their tasks.
final class Tracker: Sendable {
    enum Phase: Sendable { case idle, head }

    private struct Entry {
        var stream: TCPStream
        var phase: Phase
        var since: ContinuousClock.Instant
    }

    private struct State {
        var draining = false
        var listeners: [TCPListener] = []
        var waiting: [Int: Entry] = [:]
        var upgraded: [Int: TCPStream] = [:]
        var nextID = 0
    }

    // A pthread lock, not Synchronization.Mutex: TSan cannot see Mutex on Linux.
    private let state = Lock(State())

    var isDraining: Bool { state.withLock { $0.draining } }

    func drain() {
        let (listeners, streams) = state.withLock { state -> ([TCPListener], [TCPStream]) in
            guard !state.draining else { return ([], []) }
            state.draining = true
            let streams = state.waiting.values.map(\.stream)
            state.waiting = [:]
            return (state.listeners, streams)
        }
        for listener in listeners { listener.close() }
        for stream in streams { stream.close() }
        // Upgraded connections are not closed: their handlers see end of stream and say
        // goodbye in their own protocol.
        for stream in state.withLock({ Array($0.upgraded.values) }) { try? stream.shutdown(.read) }
    }

    /// Records that a connection was upgraded and is now served by an upgrade handler. If
    /// draining already began, its read side is shut down at once.
    func enterUpgraded(_ id: Int, _ stream: TCPStream) {
        let draining = state.withLock { state in
            state.upgraded[id] = stream
            return state.draining
        }
        if draining { try? stream.shutdown(.read) }
    }

    /// Records that an upgrade handler returned.
    func leaveUpgraded(_ id: Int) {
        state.withLock { _ = $0.upgraded.removeValue(forKey: id) }
    }

    /// Closes `listener` on drain, or now if draining already began.
    func watch(_ listener: TCPListener) {
        let draining = state.withLock { state in
            if !state.draining { state.listeners.append(listener) }
            return state.draining
        }
        if draining { listener.close() }
    }

    func connectionID() -> Int {
        state.withLock { state in
            defer { state.nextID += 1 }
            return state.nextID
        }
    }

    /// Records that a connection is waiting in `phase`. Returns false if draining began or
    /// the connection was already expired; the connection should then close.
    func enter(_ id: Int, _ stream: TCPStream, _ phase: Phase) -> Bool {
        state.withLock { state in
            guard !state.draining else { return false }
            if let entry = state.waiting[id], entry.phase == phase { return true }
            state.waiting[id] = Entry(stream: stream, phase: phase, since: .now)
            return true
        }
    }

    /// Records that a connection stopped waiting. Returns false if it had been expired by
    /// a timeout or by drain in the meantime; its stream is closed or being closed.
    @discardableResult
    func leave(_ id: Int) -> Bool {
        state.withLock { $0.waiting.removeValue(forKey: id) != nil }
    }

    /// Removes and returns the connections idle longer than `timeout`.
    func expireIdle(olderThan timeout: Duration?) -> [TCPStream] {
        guard let timeout else { return [] }
        let now = ContinuousClock.now
        return state.withLock { state in
            var expired: [TCPStream] = []
            for (id, entry) in state.waiting where entry.phase == .idle && now - entry.since >= timeout {
                expired.append(entry.stream)
                state.waiting[id] = nil
            }
            return expired
        }
    }
}
