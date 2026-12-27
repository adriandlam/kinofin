// Adapted from Loupe, the maintainer's own earlier app.
import Foundation
import KinofinKit

/// Answers each request with the handler's (status, body) and keeps every request for the test to read.
public final class FakeTransport: HTTPTransport, @unchecked Sendable {
    private let handler: @Sendable (URLRequest) throws -> (Int, Data)
    private let lock = NSLock()
    private var sent: [URLRequest] = []
    private var slow: [URLRequest] = []

    /// Headers every answer carries (a Set-Cookie, say).
    private let headers: [String: String]?
    private let why: @Sendable () -> Unreachable?

    /// `why`: the reason given for an address whose handler threw `.unreachable`.
    public init(
        headers: [String: String]? = nil, why: @escaping @Sendable () -> Unreachable? = { .noAnswer },
        _ handler: @escaping @Sendable (URLRequest) throws -> (Int, Data)
    ) {
        self.headers = headers
        self.why = why
        self.handler = handler
    }

    public func whyUnreachable(_ url: URL) async -> Unreachable? { why() }

    /// The handler's answer, unrecorded: for a transport that serves this one's routes and adds its own.
    public func handle(_ request: URLRequest) throws -> (Int, Data) { try handler(request) }

    public var requests: [URLRequest] {
        lock.withLock { sent }
    }

    /// Those of `requests` the server may take a minute over.
    public var patient: [URLRequest] {
        lock.withLock { slow }
    }

    public func sendPatiently(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { slow.append(request) }
        return try await send(request)
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { sent.append(request) }
        let (status, data) = try handler(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        return (data, response)
    }
}
