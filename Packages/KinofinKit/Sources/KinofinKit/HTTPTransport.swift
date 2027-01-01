// Adapted from Loupe, the maintainer's own earlier app.
import Foundation
import Network
import Synchronization

public protocol HTTPTransport: Sendable {
    /// `URLSessionTransport` reports connection failures as `JellyfinError`.
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
    /// `send`, for what the server may work on for a minute: nothing else waits behind it.
    func sendPatiently(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
    /// `sendPatiently`, for what must not be done twice. Throws `NotSent` when it surely never left.
    func sendOnce(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
    /// `send`, for an answer whose beginning may say all that is wanted: `whole` gets its first 8 KB and its size, then
    /// 16, 32 and so on, and what it makes of the two is the answer, with the rest left where it is.
    func send(_ request: URLRequest, whole: @Sendable (Data, Int64) -> Data?) async throws -> (Data, HTTPURLResponse)
    /// Why nothing answered at an address, for the page where it was typed. nil when it can be reached after all: the
    /// person has just allowed the local network, so it is worth asking again.
    func whyUnreachable(_ url: URL) async -> Unreachable?
}

extension HTTPTransport {
    public func sendPatiently(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { try await send(request) }
    public func sendOnce(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await sendPatiently(request)
    }
    public func send(
        _ request: URLRequest, whole: @Sendable (Data, Int64) -> Data?
    ) async throws -> (Data, HTTPURLResponse) { try await send(request) }
    public func whyUnreachable(_ url: URL) async -> Unreachable? { .noAnswer }
}

/// No server has seen the request (`HTTPTransport.sendOnce`), so sending it again does nothing twice.
package struct NotSent: Error {
    package init() {}
}

/// What `JellyfinError.unreachable` leaves out.
public enum Unreachable: Sendable {
    case offline, localNetworkDenied, notFound, noAnswer
    /// Something answers there in plain http, not https.
    case plainHTTP
}

public enum HTTPStatus {
    public static func isTemporary(_ status: Int) -> Bool { status == 408 || status == 429 || status >= 500 }
}

extension URLSessionConfiguration {
    package func disableCacheAndCookies() {
        urlCache = nil
        httpCookieStorage = nil
        httpShouldSetCookies = false
    }
}

extension ServerAddress {
    /// Joins an already-encoded path starting with `/` to an address or its path prefix.
    static func appendingPath(_ path: String, to base: String) -> String {
        (base.hasSuffix("/") ? String(base.dropLast()) : base) + path
    }

    /// Every character but letters, digits and -._~ encoded. Left to itself `URLComponents` keeps : ' , ! ? ( ) / and +:
    /// Seerr answers 400 to those, and a server reads the + as a space.
    static func encoded(_ query: [URLQueryItem]) -> [URLQueryItem] {
        let plain = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        func encode(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: plain) ?? "" }
        return query.map { URLQueryItem(name: encode($0.name), value: $0.value.map(encode)) }
    }
}

/// A response read in chunks so a speed test can use the bytes received before its deadline.
public protocol BitrateTestTransport: HTTPTransport {
    func bitrateTestChunks(_ request: URLRequest) -> AsyncThrowingStream<Int, any Error>
}

public enum RedirectPolicy {
    /// Scheme, host (any case) and port. A socket counts as the page it is upgraded from.
    package static func origin(_ url: URL) -> String? {
        guard let host = url.host()?.lowercased(), let scheme = url.scheme?.lowercased() else { return nil }
        let own = ["wss": "https", "ws": "http"][scheme] ?? scheme
        return "\(own)://\(host):\(url.port ?? (own == "https" ? 443 : 80))"
    }

    /// The same of what shows a certificate, which only https does.
    static func origin(_ space: URLProtectionSpace) -> String { "https://\(space.host.lowercased()):\(space.port)" }

    /// A redirect is followed only within the same origin, so a token never leaves its server.
    public static func allows(from original: URL, to target: URL) -> Bool {
        origin(original).map { $0 == origin(target) } ?? false
    }

    /// Where a proxy sends plain http on to https, on the same host; nil for any other answer. For a server's first
    /// question only, which carries no token, key or password.
    static func secure(_ base: URL, answer: HTTPURLResponse) -> URL? {
        guard base.scheme == "http", let target = answer.value(forHTTPHeaderField: "Location").flatMap(URL.init(string:)),
            target.scheme?.lowercased() == "https", target.host()?.lowercased() == base.host()?.lowercased(),
            var address = URLComponents(url: base, resolvingAgainstBaseURL: false)
        else { return nil }
        address.scheme = "https"
        address.port = target.port
        return address.url
    }

    /// The path Jellyfin is under, when that was left out or mistyped: with a Base URL set, it sends every other path on
    /// to its own page, `<base>/web/`, or to its API's when it runs without the web app, and `answer` is that page. nil
    /// for any other answer, and for the path asked.
    /// `ends`: what follows the path where `answer` came from.
    static func base(
        _ asked: URL, answer: HTTPURLResponse,
        before ends: [String] = ["/web/", "/web/index.html", "/api-docs/swagger/index.html"]
    ) -> URL? {
        guard let page = answer.url, allows(from: asked, to: page),
            let end = ends.first(where: { page.path().hasSuffix($0) })
        else { return nil }
        // The rest stays as typed. A proxy may double the slash there, and no address is kept with one at its end.
        var path = page.path().dropLast(end.count)
        while path.last == "/" { path.removeLast() }
        guard path != asked.path() else { return nil }
        return URL(string: String(asked.absoluteString.dropLast(asked.path().count)) + path)
    }

    package static func follow(_ task: URLSessionTask, to request: URLRequest) -> URLRequest? {
        guard let from = task.originalRequest?.url, let to = request.url, allows(from: from, to: to) else { return nil }
        return request
    }
}

extension JellyfinClient {
    /// Why there is no server Kinofin can use, and where that was: the first question may have been sent on, and then a
    /// certificate or a login page is that address's, not the one asked first.
    package struct Refusal: Error {
        package let url: URL
        package let error: JellyfinError
        fileprivate let answer: HTTPURLResponse?
        /// nil when nothing answered.
        package var status: Int? { answer?.statusCode }
    }

    /// The server at this address, checked, and the address to keep for it. This first question carries no token, so it
    /// alone may go along when it is sent on, and only on the same host: from http to https, and once to the path
    /// Jellyfin is under. Everything else stays under `RedirectPolicy`. Throws `Refusal`.
    public func identified() async throws -> (url: URL, info: PublicSystemInfo) {
        do {
            return try await asked()
        } catch let refusal as Refusal where token == nil {
            guard let answer = refusal.answer else { throw refusal }
            if (300..<400).contains(answer.statusCode), let url = RedirectPolicy.secure(baseURL, answer: answer) {
                return try await at(url).identified()
            }
            guard let url = RedirectPolicy.base(baseURL, answer: answer) else { throw refusal }
            do {
                return try await at(url).asked()
            } catch let there as Refusal where ![.notJellyfin, .unreachable].contains(there.error) {
                throw there
            } catch {
                // No Jellyfin there either: what is said is what was found at the address typed.
                throw refusal
            }
        }
    }

    private func asked() async throws -> (url: URL, info: PublicSystemInfo) {
        var answer: HTTPURLResponse?
        do {
            let (data, said) = try await whoAnswers()
            answer = said
            let info = try checkedServer(try Self.publicInfo(data, said))
            // A proxy may have sent the question on to Jellyfin's path and kept the rest. That path is the address: a
            // sign-in sent on the same way arrives as a GET, and the right password came back as a wrong one.
            let base = token == nil ? RedirectPolicy.base(baseURL, answer: said, before: ["/System/Info/Public"]) : nil
            return (base ?? baseURL, info)
        } catch {
            throw Refusal(url: baseURL, error: error as? JellyfinError ?? .unreachable, answer: answer)
        }
    }
}

/// How far away a server is, as its answers tell.
package enum ServerDistance {
    private static let answers = Mutex<[String: [Duration]]>([:])

    package static func note(_ took: Duration, from url: URL?) {
        guard let origin = url.flatMap(RedirectPolicy.origin) else { return }
        answers.withLock { $0[origin] = ($0[origin] ?? []).suffix(7) + [took] }
    }

    /// How long the quickest of its last eight took: one that was hard to give, or came over a new connection, says
    /// nothing of the way. nil before the first.
    package static func quickestAnswer(from url: URL) -> Duration? {
        RedirectPolicy.origin(url).flatMap { origin in answers.withLock { $0[origin]?.min() } }
    }
}

public final class URLSessionTransport: BitrateTestTransport {
    private let session: URLSession
    /// Connections of its own: an iPhone opens four to a server, and four slow pages on them kept a title, Play and the
    /// question whether the server is there waiting for one until they timed out.
    private let patient: URLSession
    /// The two for each certificate the person trusted, by its fingerprint and the address: a session goes on taking one
    /// it took once (measured), so none of these is used for anything else, nor after the trust has been taken back.
    private let trusting = Mutex<[String: (URLSession, URLSession)]>([:])

    /// 10 s: a server that is asleep or behind a dropped VPN must not hold a screen longer than that.
    public convenience init(timeout: TimeInterval = 10) {
        self.init(configuration: Self.makeConfiguration(timeout: timeout))
    }

    init(configuration: URLSessionConfiguration) { (session, patient) = Self.sessions(configuration) }

    private static func sessions(_ configuration: URLSessionConfiguration) -> (URLSession, URLSession) {
        (URLSession(configuration: configuration, delegate: RedirectGuard(), delegateQueue: nil),
            URLSession(configuration: configuration, delegate: RedirectGuard(), delegateQueue: nil))
    }

    public static func makeConfiguration(timeout: TimeInterval) -> URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.disableCacheAndCookies()
        c.timeoutIntervalForRequest = timeout
        return c
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await send(request, patiently: false)
    }

    public func sendPatiently(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await send(request, patiently: true)
    }

    public func sendOnce(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let watch = SentWatch()
        do {
            return try await send(request, patiently: true, watch: watch)
        } catch JellyfinError.unreachable where !watch.wasSent {
            throw NotSent()
        }
    }

    public func send(
        _ request: URLRequest, whole: @Sendable (Data, Int64) -> Data?
    ) async throws -> (Data, HTTPURLResponse) {
        guard !ServerAccess.holdsBack(request) else { throw JellyfinError.unreachable }
        let trust = ServerAccess.trustDelegate(for: request)
        do {
            let (bytes, response) = try await sessions(for: request.url, taking: trust?.fingerprint).0.bytes(
                for: ServerAccess.prepared(request), delegate: trust)
            guard let http = response as? HTTPURLResponse else { throw JellyfinError.decoding }
            var data = Data(), next = 8192
            for try await byte in bytes {
                data.append(byte)
                guard data.count == next else { continue }
                next *= 2
                if let all = whole(data, response.expectedContentLength) {
                    bytes.task.cancel()
                    return (all, http)
                }
            }
            return (data, http)
        } catch let error as URLError {
            throw Self.error(for: error)
        }
    }

    private func sessions(for url: URL?, taking trusted: String?) -> (URLSession, URLSession) {
        guard let trusted, let origin = url.flatMap(RedirectPolicy.origin) else { return (session, patient) }
        return trusting.withLock { known in
            let pair = known[trusted + origin] ?? Self.sessions(session.configuration)
            known[trusted + origin] = pair
            return pair
        }
    }

    private func send(
        _ request: URLRequest, patiently: Bool, watch: SentWatch? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        // Here for the pictures: they have the sign-in and ask nobody first (`JellyfinClient.isThere`).
        guard !ServerAccess.holdsBack(request) else { throw JellyfinError.unreachable }
        let trust = ServerAccess.trustDelegate(for: request)
        let (session, patient) = sessions(for: request.url, taking: trust?.fingerprint)
        watch?.trust.withLock { $0 = trust }
        let asked = ContinuousClock.now
        do {
            let (data, response) = try await (patiently ? patient : session).data(
                for: ServerAccess.prepared(request), delegate: watch ?? trust)
            guard let http = response as? HTTPURLResponse else { throw JellyfinError.decoding }
            ServerDistance.note(ContinuousClock.now - asked, from: request.url)
            return (data, http)
        } catch let error as URLError {
            let said = Self.error(for: error)
            if said == .untrustedCertificate, let refused = error.failureURLPeerTrust.flatMap(ServerCertificate.init) {
                if ServerAccess.endTrial(refused, at: request.url) {
                    return try await send(request, patiently: patiently, watch: watch)
                }
                ServerAccess.note(.certificate(refused), at: request.url)
            }
            throw said
        } catch let error as NSError where error.domain == kCFErrorDomainCFNetwork as String
            && error.code == CFNetworkErrors.cfStreamErrorHTTPSProxyFailureUnexpectedResponseToCONNECTMethod.rawValue {
            // Over https the system takes a 407 for a tunnel that failed, and hands over no answer (measured). It is a login
            // proxy's, such as Authelia's to a wrong password.
            guard let answer = request.url.flatMap({ HTTPURLResponse(url: $0, statusCode: 407, httpVersion: nil, headerFields: nil) })
            else { throw JellyfinError.unreachable }
            return (Data(), answer)
        }
    }

    /// Only a connection of its own says that the local network was refused (TN3179), and it goes through by itself once
    /// the person allows it. Two seconds, as the alert may still be up or only just answered.
    public func whyUnreachable(_ url: URL) async -> Unreachable? {
        let connection = NWConnection(to: .url(url), using: url.scheme == "https" ? .tls : .tcp)
        let (states, report) = AsyncStream<Unreachable?>.makeStream()
        connection.stateUpdateHandler = { [weak connection] state in
            let path = connection?.currentPath
            let denied = path?.unsatisfiedReason == .localNetworkDenied
            report.yield(Self.why(state, offline: path?.status == .unsatisfied, denied: denied))
        }
        connection.start(queue: .global())
        let limit = Task {
            try? await Task.sleep(for: .seconds(2))
            report.finish()
        }
        defer {
            limit.cancel()
            connection.cancel()
        }
        return await Self.verdict(states)
    }

    /// What its states add up to when time is up. Refused and then trying again means the person allowed it.
    static func verdict(_ states: AsyncStream<Unreachable?>) async -> Unreachable? {
        var denied = false
        for await why in states {
            switch why {
            case .localNetworkDenied: denied = true
            case _ where denied: return nil
            case let why?: return why
            case nil: break
            }
        }
        return denied ? .localNetworkDenied : .noAnswer
    }

    /// What a state of that connection says; nil while it is still trying.
    static func why(_ state: NWConnection.State, offline: Bool, denied: Bool) -> Unreachable? {
        let error: NWError
        switch state {
        case .waiting(let reported), .failed(let reported): error = reported
        // Something is there, but the request before got nothing from it.
        case .ready: return .noAnswer
        default: return nil
        }
        if denied { return .localNetworkDenied }
        return switch error {
        // kDNSServiceErr_PolicyDenied: the lookup of a .local name was refused.
        case .dns(-65570): .localNetworkDenied
        case _ where offline: .offline
        // "Network is down" on a network that is up is the same refusal, as an iPhone reported it (Swiftfin issue 1426).
        case .posix(.ENETDOWN): .localNetworkDenied
        case .dns: .notFound
        // errSSLPeerProtocolVersion: a TLS hello was answered in plain http, as Jellyfin's own port answers one.
        case .tls(-9836): .plainHTTP
        default: .noAnswer
        }
    }

    public func bitrateTestChunks(_ request: URLRequest) -> AsyncThrowingStream<Int, any Error> {
        AsyncThrowingStream { continuation in
            let delegate = BitrateTestDelegate(continuation)
            let download = URLSession(configuration: session.configuration, delegate: delegate, delegateQueue: nil)
            continuation.onTermination = { _ in download.invalidateAndCancel() }
            let task = download.dataTask(with: ServerAccess.prepared(request))
            task.delegate = ServerAccess.trustDelegate(for: request)
            task.resume()
        }
    }

    /// A certificate the Mac does not trust gets its own message, as does a failed TLS handshake whose Secure
    /// Transport code is about the server's certificate. Everything else means the server wasn't reached.
    static func error(for error: URLError) -> JellyfinError {
        let untrusted: [URLError.Code] = [
            .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
            .serverCertificateNotYetValid,
        ]
        // errSSLXCertChainInvalid, BadCert, UnknownRootCert, NoRootCert, CertExpired, CertNotYetValid and
        // HostNameMismatch.
        let trustCodes = [-9807, -9808, -9812, -9813, -9814, -9815, -9843]
        if untrusted.contains(error.code) { return .untrustedCertificate }
        if error.code == .secureConnectionFailed,
            let code = error.errorUserInfo["_kCFStreamErrorCodeKey"] as? Int, trustCodes.contains(code)
        {
            return .untrustedCertificate
        }
        return .unreachable
    }
}

/// Whether a request left. The error alone doesn't say: a server that is off and one that is only slow both time out.
private final class SentWatch: NSObject, URLSessionTaskDelegate {
    /// What would have been the task's delegate, as it has only one.
    let trust = Mutex<TrustedCertificate?>(nil)
    private let sent = Mutex(false)
    var wasSent: Bool { sent.withLock { $0 } }

    /// Until the measurements say otherwise.
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) { sent.withLock { $0 = true } }

    /// These come before the error does (measured).
    func urlSession(
        _ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics
    ) {
        let left = metrics.transactionMetrics.contains { $0.requestStartDate != nil }
        sent.withLock { $0 = left }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard let trust = trust.withLock({ $0 }) else { return completionHandler(.performDefaultHandling, nil) }
        trust.urlSession(session, task: task, didReceive: challenge, completionHandler: completionHandler)
    }
}

private class RedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(RedirectPolicy.follow(task, to: request))
    }
}

private final class BitrateTestDelegate: RedirectGuard, URLSessionDataDelegate, @unchecked Sendable {
    let chunks: AsyncThrowingStream<Int, any Error>.Continuation

    init(_ chunks: AsyncThrowingStream<Int, any Error>.Continuation) { self.chunks = chunks }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return .cancel }
        return .allow
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        chunks.yield(data.count)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        chunks.finish(throwing: error)
    }
}
