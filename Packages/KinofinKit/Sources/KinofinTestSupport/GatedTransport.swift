import Foundation
import KinofinKit

/// Passes requests on to another transport, holding the ones `holds` picks until `open()`: for what a model does
/// while one answer is still on its way.
public final class GatedTransport: HTTPTransport, @unchecked Sendable {
    private let inner: any HTTPTransport
    private let lock = NSLock()
    private var holds: (@Sendable (URLRequest) -> Bool)?
    private var waiting: [(url: URL?, go: CheckedContinuation<Void, Never>)] = []

    public init(_ inner: any HTTPTransport) {
        self.inner = inner
    }

    /// From now on, requests `holds` picks wait.
    public func hold(_ holds: @escaping @Sendable (URLRequest) -> Bool) {
        lock.withLock { self.holds = holds }
    }

    /// Lets everything held go, and holds nothing more.
    public func open() {
        let resume = lock.withLock {
            holds = nil
            defer { waiting = [] }
            return waiting
        }
        resume.forEach { $0.go.resume() }
    }

    /// How many requests are waiting.
    public var held: Int { lock.withLock { waiting.count } }

    /// Returns once `count` requests are waiting, or after `limit`. A second was too short: on a busy machine the whole
    /// suite running at once can keep a request from starting for longer.
    public func untilHeld(_ count: Int = 1, within limit: Duration = .seconds(20)) async {
        let end = ContinuousClock.now + limit
        while held < count, ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(5)) }
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        // On a busy machine a request can be held until its client asks whether the server is there: it is, only slow.
        // Another server, or one held at that very question, is asked for real.
        if let url = request.url, Self.asksWho(url), lock.withLock({
            waiting.contains { $0.url?.host() == url.host() && !Self.asksWho($0.url) }
        }) {
            return (
                try JSONEncoder().encode(PublicSystemInfo(id: "", serverName: "", version: "12")),
                HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            )
        }
        await withCheckedContinuation { continuation in
            let wait = lock.withLock {
                let wait = holds?(request) ?? false
                if wait { waiting.append((request.url, continuation)) }
                return wait
            }
            if !wait { continuation.resume() }
        }
        return try await inner.send(request)
    }

    private static func asksWho(_ url: URL?) -> Bool { url?.path.hasSuffix("/System/Info/Public") == true }
}
