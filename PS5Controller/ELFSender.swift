import Foundation
import Network

/// Delivers a payload to the PS5's ELF loader.
///
/// The loader sends the payload's log output back over the same connection, so this
/// doesn't hang up as soon as the bytes are queued: doing that can cut the transfer
/// short, or kill the payload the next time it prints. It keeps reading until the
/// PS5 closes the connection.
enum ELFSender {
    /// True once the whole payload has been handed over.
    nonisolated static func send(_ data: Data, to host: String, port: UInt16) async -> Bool {
        guard let port = NWEndpoint.Port(rawValue: port) else { return false }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        let queue = DispatchQueue(label: "ps5controller.upload")
        return await withCheckedContinuation { continuation in
            Delivery(connection, queue, continuation).start(data)
        }
    }
}

/// One transfer. Everything after `start` happens on `queue`.
private nonisolated final class Delivery: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private var continuation: CheckedContinuation<Bool, Never>?
    private var connected = false
    private var sent = false
    private var closedByPS5 = false

    init(_ connection: NWConnection, _ queue: DispatchQueue, _ continuation: CheckedContinuation<Bool, Never>) {
        self.connection = connection
        self.queue = queue
        self.continuation = continuation
    }

    func start(_ data: Data) {
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                self.connected = true
                self.drain()
                self.connection.send(content: data, contentContext: .finalMessage, isComplete: true,
                                     completion: .contentProcessed { error in self.finishedSending(error) })
            case .waiting, .failed:
                if !self.sent { self.give(up: true) }
            default:
                break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 8) { if !self.connected { self.give(up: true) } }
        queue.asyncAfter(deadline: .now() + 90) { if !self.sent { self.give(up: true) } }
        queue.asyncAfter(deadline: .now() + 600) { self.give(up: false) }       // tidy up eventually
    }

    private func finishedSending(_ error: NWError?) {
        guard error == nil else { return give(up: true) }
        sent = true
        if closedByPS5 {
            answer(true)
            connection.cancel()
        } else {
            // Still open: the payload is probably running and logging. Report success
            // shortly, and leave the connection up.
            queue.asyncAfter(deadline: .now() + 2) { self.answer(true) }
        }
    }

    /// Reads and discards whatever the PS5 sends back.
    private func drain() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, isComplete, error in
            if isComplete || error != nil {
                self.closedByPS5 = true
                if self.sent {
                    self.answer(true)
                    self.connection.cancel()
                }
            } else {
                self.drain()
            }
        }
    }

    private func give(up failed: Bool) {
        if failed { answer(false) }
        connection.stateUpdateHandler = nil
        connection.cancel()
    }

    private func answer(_ ok: Bool) {
        continuation?.resume(returning: ok)
        continuation = nil
    }
}
