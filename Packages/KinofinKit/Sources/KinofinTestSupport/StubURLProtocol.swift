import Foundation

/// A server behind a real `URLSession`, for code that needs one (the downloader writes as bytes arrive). Each stub has
/// its own host under example.com, so tests running side by side never answer each other's requests.
public final class StubServer: @unchecked Sendable {
    public struct Reply: Sendable {
        public var status: Int
        public var headers: [String: String]
        public var body: Data
        /// The body goes out in pieces this size, `pause` apart, so a test can act while it arrives.
        public var chunk: Int
        public var pause: Duration
        /// Fails the request instead (no answer, a dropped Wi-Fi); with a body, once that has gone out.
        public var error: URLError?
        /// While true, the body stops after its first piece: the test acts mid-download, then lets it go on.
        public var hold: Locked<Bool>?

        public init(
            status: Int = 200, headers: [String: String] = [:], body: Data = Data(), chunk: Int = 64 * 1024,
            pause: Duration = .zero, error: URLError? = nil, hold: Locked<Bool>? = nil
        ) {
            self.hold = hold
            self.status = status
            self.headers = headers
            self.body = body
            self.chunk = chunk
            self.pause = pause
            self.error = error
        }
    }

    public let host: String
    public var baseURL: URL { URL(string: "https://\(host)")! }
    private let lock = NSLock()
    private var handler: @Sendable (URLRequest) -> Reply
    private var received: [URLRequest] = []

    public init(_ name: String = "jellyfin", handler: @escaping @Sendable (URLRequest) -> Reply) {
        host = "\(name)-\(UUID().uuidString.prefix(8).lowercased()).example.com"
        self.handler = handler
        StubURLProtocol.register(self)
    }

    public var requests: [URLRequest] { lock.withLock { received } }

    public func answer(_ handler: @escaping @Sendable (URLRequest) -> Reply) { lock.withLock { self.handler = handler } }

    func reply(to request: URLRequest) -> Reply {
        lock.withLock {
            received.append(request)
            return handler
        }(request)
    }

    /// A file served the way Jellyfin serves one: ranges, and `If-Range` against its Last-Modified.
    public static func file(
        _ data: Data, lastModified: String, chunk: Int = 64 * 1024, pause: Duration = .zero, hold: Locked<Bool>? = nil
    ) -> @Sendable (URLRequest) -> Reply
    {
        { request in
            let headers = ["Last-Modified": lastModified, "Accept-Ranges": "bytes"]
            let ifRange = request.value(forHTTPHeaderField: "If-Range")
            guard let range = request.value(forHTTPHeaderField: "Range"), ifRange == nil || ifRange == lastModified,
                let start = Int(range.dropFirst("bytes=".count).prefix { $0.isNumber })
            else {
                return Reply(
                    headers: headers.merging(["Content-Length": "\(data.count)"]) { a, _ in a }, body: data,
                    chunk: chunk, pause: pause, hold: hold)
            }
            guard start < data.count else { return Reply(status: 416, headers: headers) }
            let rest = data[start...]
            return Reply(
                status: 206,
                headers: headers.merging([
                    "Content-Range": "bytes \(start)-\(data.count - 1)/\(data.count)", "Content-Length": "\(rest.count)",
                ]) { a, _ in a }, body: Data(rest), chunk: chunk, pause: pause, hold: hold)
        }
    }

    /// A session configuration whose requests reach the stubs.
    public static var configuration: URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [StubURLProtocol.self]
        return c
    }
}

public final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) private static var servers: [String: StubServer] = [:]
    private static let lock = NSLock()
    private let stopped = Locked(false)

    static func register(_ server: StubServer) { lock.withLock { servers[server.host] = server } }

    override public class func canInit(with request: URLRequest) -> Bool {
        lock.withLock { servers[request.url?.host ?? ""] != nil }
    }

    override public class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override public func startLoading() {
        let request = self.request
        guard let server = Self.lock.withLock({ Self.servers[request.url?.host ?? ""] }) else { return }
        let reply = server.reply(to: request)
        // URLProtocol opts out of Sendable; the task only reads this one's lock-guarded flag.
        let box = Unchecked(value: self)
        Task.detached { [client] in
            let me = box.value
            if let error = reply.error, reply.body.isEmpty {
                client?.urlProtocol(me, didFailWithError: error)
                return
            }
            if (300..<400).contains(reply.status), let location = reply.headers["Location"],
                let target = URL(string: location, relativeTo: request.url)
            {
                let response = HTTPURLResponse(
                    url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
                var next = request
                next.url = target.absoluteURL
                client?.urlProtocol(me, wasRedirectedTo: next, redirectResponse: response)
                client?.urlProtocolDidFinishLoading(me)
                return
            }
            let response = HTTPURLResponse(
                url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
            client?.urlProtocol(me, didReceive: response, cacheStoragePolicy: .notAllowed)
            var offset = 0
            while offset < reply.body.count {
                if me.stopped.value { return }
                let end = min(offset + reply.chunk, reply.body.count)
                client?.urlProtocol(me, didLoad: reply.body.subdata(in: offset..<end))
                offset = end
                if reply.pause > .zero { try? await Task.sleep(for: reply.pause) }
                while reply.hold?.value == true, !me.stopped.value { try? await Task.sleep(for: .milliseconds(5)) }
            }
            if me.stopped.value { return }
            if let error = reply.error {
                client?.urlProtocol(me, didFailWithError: error)
            } else {
                client?.urlProtocolDidFinishLoading(me)
            }
        }
    }

    override public func stopLoading() { stopped.value = true }
}

private struct Unchecked<T>: @unchecked Sendable { let value: T }

/// A value tests share with a stub's handler.
public final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    public init(_ value: Value) { stored = value }
    public var value: Value {
        get { lock.withLock { stored } }
        // One change at a time: two servers answering at once each counted their question, and one of the two was lost.
        _modify {
            lock.lock()
            defer { lock.unlock() }
            yield &stored
        }
    }
}
