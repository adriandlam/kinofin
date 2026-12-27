import Foundation
import KinofinKit

/// A server's socket the test speaks for: `push` is a message from the server, `sent` what the app said, `drop` the
/// server going away.
public final class FakeSocket: WebSocket, @unchecked Sendable {
    public let request: URLRequest
    private let lock = NSLock()
    private var inbox: [String] = []
    private var waiting: CheckedContinuation<String?, Never>?
    private var closed = false
    private var said: [String] = []
    private var answer: String?

    public init(request: URLRequest) { self.request = request }

    public var sent: [String] { lock.withLock { said } }
    public var isClosed: Bool { lock.withLock { closed } }
    /// What the server says back to everything sent: a KeepAlive's reply.
    public var reply: String? {
        get { lock.withLock { answer } }
        set { lock.withLock { answer = newValue } }
    }

    public func push(_ text: String) {
        let waiter: CheckedContinuation<String?, Never>? = lock.withLock {
            guard !closed else { return nil }
            if let waiting {
                self.waiting = nil
                return waiting
            }
            inbox.append(text)
            return nil
        }
        waiter?.resume(returning: text)
    }

    public func drop() { cancel() }

    public func send(_ text: String) async throws {
        let reply = try lock.withLock {
            if closed { throw URLError(.networkConnectionLost) }
            said.append(text)
            return answer
        }
        if let reply { push(reply) }
    }

    public func receive() async throws -> String {
        let text: String? = await withCheckedContinuation { continuation in
            let answer: String?? = lock.withLock {
                if !inbox.isEmpty { return .some(inbox.removeFirst()) }
                if closed { return .some(nil) }
                waiting = continuation
                return nil
            }
            if let answer { continuation.resume(returning: answer) }
        }
        guard let text else { throw URLError(.networkConnectionLost) }
        return text
    }

    public func cancel() {
        let waiter: CheckedContinuation<String?, Never>? = lock.withLock {
            closed = true
            defer { waiting = nil }
            return waiting
        }
        waiter?.resume(returning: nil)
    }
}

/// Opens a `FakeSocket` for each connect, and keeps them in order.
public final class FakeSockets: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [FakeSocket] = []
    /// Each new socket, as it opens: a script for the server's side.
    private let onOpen: @Sendable (FakeSocket, Int) -> Void

    public init(onOpen: @escaping @Sendable (FakeSocket, Int) -> Void = { _, _ in }) { self.onOpen = onOpen }

    public var opened: [FakeSocket] { lock.withLock { all } }

    public var open: SocketOpener {
        { [self] request in
            let socket = FakeSocket(request: request)
            let count = lock.withLock {
                all.append(socket)
                return all.count
            }
            onOpen(socket, count)
            return socket
        }
    }
}
