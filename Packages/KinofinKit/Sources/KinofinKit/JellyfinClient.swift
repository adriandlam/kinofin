import Foundation

/// One server, one user (or none yet). Every request carries the `Authorization` header.
public struct JellyfinClient: Sendable {
    public let baseURL: URL
    public let identity: ClientIdentity
    public let token: String?
    /// The signed-in user; browsing calls send it as `userId`.
    public let userID: String?
    let transport: any HTTPTransport
    /// Asked before the sign-in is sent: whether the server is still what sits at `baseURL`. Over https its certificate
    /// says so; over plain http another machine may have the address since the app was left
    /// (`SignedInAccounts.askAgain`). What sends the sign-in without this client asks it too (`FilmIndex`).
    package let isThere: @Sendable () async -> Bool
    /// The system lets its requests go over Wi-Fi or a cable alone, and over no hotspot. A VPN hides those from it.
    var onlyWiFi = false

    public init(
        baseURL: URL, identity: ClientIdentity, token: String? = nil, userID: String? = nil,
        transport: any HTTPTransport, isThere: @escaping @Sendable () async -> Bool = { true }
    ) {
        self.baseURL = baseURL
        self.identity = identity
        self.token = token
        self.userID = userID
        self.transport = transport
        self.isThere = isThere
    }

    /// The same server at another of its addresses, without the sign-in.
    package func at(_ address: URL) -> JellyfinClient {
        JellyfinClient(baseURL: address, identity: identity, transport: transport)
    }

    /// Who is at the address. Asked without the sign-in, so it may be asked of anything there (`isThere`), and its answer
    /// tells another machine from silence.
    public func publicInfo() async throws -> PublicSystemInfo {
        let (data, answer) = try await whoAnswers()
        return try Self.publicInfo(data, answer)
    }

    func whoAnswers() async throws -> (Data, HTTPURLResponse) {
        try await transport.askWho(at(baseURL).request("GET", "/System/Info/Public"))
    }

    /// That answer, read. A router's page, or another app: it is not a Jellyfin server.
    static func publicInfo(_ data: Data, _ answer: HTTPURLResponse) throws -> PublicSystemInfo {
        switch answer.statusCode {
        case 200..<300:
            guard !ServerAccess.isLoginPage(answer),
                let info = try? JellyfinJSON.decoder.decode(PublicSystemInfo.self, from: data)
            else { throw JellyfinError.notJellyfin }
            return info
        case 401: throw JellyfinError.unauthorized
        case 404: throw JellyfinError.notJellyfin
        default: throw JellyfinError.server(status: answer.statusCode)
        }
    }

    public func publicUsers() async throws -> [PublicUser] {
        try await send("GET", "/Users/Public")
    }

    public func authenticate(username: String, password: String) async throws -> Session {
        let result: AuthenticationResult = try await send(
            "POST", "/Users/AuthenticateByName", body: ["Username": username, "Pw": password])
        return result.session
    }

    public func quickConnectEnabled() async throws -> Bool {
        try await send("GET", "/QuickConnect/Enabled")
    }

    public func quickConnectInitiate() async throws -> QuickConnectCode {
        let result: QuickConnectResult = try await send("POST", "/QuickConnect/Initiate")
        return QuickConnectCode(secret: result.secret, code: result.code)
    }

    public func quickConnectApproved(secret: String) async throws -> Bool {
        let result: QuickConnectResult = try await send(
            "GET", "/QuickConnect/Connect", query: [URLQueryItem(name: "secret", value: secret)])
        return result.authenticated
    }

    public func quickConnectAuthorize(code: String) async throws -> Bool {
        try await send("POST", "/QuickConnect/Authorize", query: [URLQueryItem(name: "code", value: code)])
    }

    public func authenticate(quickConnectSecret: String) async throws -> Session {
        let result: AuthenticationResult = try await send(
            "POST", "/Users/AuthenticateWithQuickConnect", body: ["Secret": quickConnectSecret])
        return result.session
    }

    // MARK: Plumbing

    /// An ID from a server as one path segment: it can't climb the path or start a query.
    func segment(_ id: String) -> String { ImageRef.pathSegment(id) }

    func request(
        _ method: String, _ path: String, query: [URLQueryItem] = [], body: (any Encodable & Sendable)? = nil
    ) throws -> URLRequest {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        components.percentEncodedPath = ServerAddress.appendingPath(path, to: components.percentEncodedPath)
        if !query.isEmpty { components.percentEncodedQueryItems = ServerAddress.encoded(query) }
        guard let url = components.url else { throw JellyfinError.invalidAddress }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(identity.authorization(token: token), forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        return request
    }

    /// Sends and checks the status: 401 → `.unauthorized`, any other non-2xx → `.server(status:)`.
    /// `timeout`: how long this request may go without data, for one the server works on before answering.
    /// `once`: for what must not be done twice. Throws `NotSent` in place of `.unreachable` when it never arrived.
    func exchange(
        _ method: String, _ path: String, query: [URLQueryItem] = [], body: (any Encodable & Sendable)? = nil,
        timeout: TimeInterval? = nil, once: Bool = false
    ) async throws -> Data {
        let away: any Error = once ? NotSent() : JellyfinError.unreachable
        var request = try request(method, path, query: query, body: body)
        if let timeout { request.timeoutInterval = timeout }
        if onlyWiFi {
            request.allowsCellularAccess = false
            request.allowsExpensiveNetworkAccess = false
            request.allowsConstrainedNetworkAccess = false
        }
        guard await isThere() else { throw away }
        let (data, response) =
            if once {
                try await transport.sendOnce(request)
            } else {
                try await timeout == nil ? transport.send(request) : transport.sendPatiently(request)
            }
        // A login proxy refuses in Jellyfin's words: what Jellyfin answers for anybody says whose no this is. A proxy's is
        // noted, and nothing more goes there (`ServerAccess.holdsBack`): a film's reports did, every ten seconds.
        if ServerAccess.isLoginPage(response), !ServerAccess.headers(at: baseURL).isEmpty,
            !ServerAccess.refusesHeaders(at: baseURL)
        {
            _ = try? await publicInfo()
        }
        switch response.statusCode {
        // Hotel Wi-Fi's sign-in page, or a proxy's: nothing reached the server, as `DownloadResponse` reads one too. Only the
        // question of what is at an address takes a page as its answer (`publicInfo`).
        case 200 where response.mimeType?.lowercased() == "text/html": throw away
        case 200..<300: return data
        case 401: throw JellyfinError.unauthorized
        default: throw JellyfinError.server(status: response.statusCode)
        }
    }

    /// `work` for as long as the server is there. Without an answer for `quiet`, it is asked for its public info, which
    /// costs even a busy one nothing: one that is off doesn't answer that either, and holds a screen ten seconds, not
    /// the minute.
    func whileReachable(
        quiet: Duration = .seconds(4), _ work: @escaping @Sendable () async throws -> Data
    ) async throws -> Data {
        try await withThrowingTaskGroup(of: Data?.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(for: quiet)
                var check = try request("GET", "/System/Info/Public")
                // Time for a weak connection busy with the answer itself.
                check.timeoutInterval = 6
                guard await isThere() else { throw JellyfinError.unreachable }
                _ = try await transport.send(check)
                return nil
            }
            defer { group.cancelAll() }
            while let answer = try await group.next() { if let answer { return answer } }
            throw JellyfinError.unreachable
        }
    }

    /// `patient`: a minute rather than ten seconds, for what a busy server can take longer over: a page of a large
    /// library, an actor's titles, a long show's episodes, Next Up and the newest after a restart.
    func send<T: Decodable>(
        _ method: String, _ path: String, query: [URLQueryItem] = [], body: (any Encodable & Sendable)? = nil,
        patient: Bool = false
    ) async throws -> T {
        let data = patient
            ? try await whileReachable { try await exchange(method, path, query: query, body: body, timeout: 60) }
            : try await exchange(method, path, query: query, body: body)
        do {
            return try JellyfinJSON.decoder.decode(T.self, from: data)
        } catch {
            throw JellyfinError.decoding
        }
    }
}

/// Refuses a server below `ServerVersion.floor`, and one whose version is not a version.
public func checkedServer(_ info: PublicSystemInfo) throws -> PublicSystemInfo {
    guard let version = ServerVersion(parsing: info.version) else { throw JellyfinError.notJellyfin }
    if version < .floor { throw JellyfinError.unsupportedVersion(version) }
    return info
}

enum JellyfinJSON {
    /// Jellyfin writes seven fractional digits ("2026-11-30T21:04:11.1234567Z"); ISO 8601 parsing takes three.
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            guard let date = parseDate(text) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: text))
            }
            return date
        }
        return d
    }()

    /// Writes dates the way `decoder` reads them, for files the app keeps (the Home cache).
    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            // Formatting cuts off what is past the millisecond, and a date read as .002 is held as a little less: half of
            // them came back a millisecond early, and Home as saved wasn't what its servers said again.
            let date = date + 0.0005
            try c.encode(date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true)))
        }
        return e
    }()

    static func parseDate(_ text: String) -> Date? {
        var t = text
        if !t.hasSuffix("Z"), !t.contains("+"), t.count > 10 { t += "Z" }
        if let dot = t.firstIndex(of: "."), let end = t[dot...].firstIndex(where: { !$0.isNumber && $0 != "." }) {
            let digits = t[t.index(after: dot)..<end]
            t.replaceSubrange(t.index(after: dot)..<end, with: String((digits + "000").prefix(3)))
        }
        let withFraction = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return (try? withFraction.parse(t)) ?? (try? Date.ISO8601FormatStyle().parse(t))
    }
}
