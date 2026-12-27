import Foundation
import KinofinTestSupport
import Network
import Synchronization
import Testing

@testable import KinofinKit

private let base = URL(string: "https://jellyfin.example.com")!
private let identity = ClientIdentity(deviceID: "D1", deviceName: "Mac")

private func client(_ transport: FakeTransport, token: String? = nil) -> JellyfinClient {
    JellyfinClient(baseURL: base, identity: identity, token: token, transport: transport)
}

@Test func authorizationHeader() {
    #expect(
        identity.authorization(token: "T")
            == #"MediaBrowser Client="Kinofin", Device="Mac", DeviceId="D1", Version="\#(KinofinInfo.version)", Token="T""#)
    #expect(
        identity.authorization(token: nil)
            == #"MediaBrowser Client="Kinofin", Device="Mac", DeviceId="D1", Version="\#(KinofinInfo.version)""#)
}

@Test func everyRequestCarriesAuthorization() async throws {
    let transport = FakeTransport { _ in (200, Fixture.data("public-users.json")) }
    let users = try await client(transport).publicUsers()
    #expect(users.map(\.name) == ["alex", "sam"])
    #expect(users[0].primaryImageTag == "p1" && users[1].primaryImageTag == nil)
    let header = transport.requests[0].value(forHTTPHeaderField: "Authorization") ?? ""
    #expect(header.hasPrefix(#"MediaBrowser Client="Kinofin""#))
    #expect(transport.requests[0].url?.path == "/Users/Public")
}

/// Jellyfin calls HasPassword obsolete: a server that stops sending it still gets its sign-in list read.
@Test func publicUsersDecodeWithoutHasPassword() async throws {
    let transport = FakeTransport { _ in (200, Data(#"[{"Name":"alex","Id":"u1"}]"#.utf8)) }
    #expect(try await client(transport).publicUsers().map(\.name) == ["alex"])
}

@Test func publicInfoDecodes() async throws {
    let transport = FakeTransport { _ in (200, Fixture.data("public-info.json")) }
    let info = try await client(transport).publicInfo()
    #expect(info.serverName == "Example" && info.version == "12.4.0" && info.id == "s1")
    #expect(transport.requests[0].url?.path == "/System/Info/Public")
    #expect(try checkedServer(info) == info)
}

/// Proxies send http on to https. The first check, which carries no token, goes along, on the same host only; the
/// address to keep is the https one.
@Test func theFirstCheckFollowsARedirectToHTTPS() async throws {
    func found(redirect: String, token: String? = nil) async throws -> String {
        let transport = FakeTransport(headers: ["Location": redirect]) { request in
            request.url?.scheme == "https" ? (200, Fixture.data("public-info.json")) : (301, Data())
        }
        let typed = JellyfinClient(
            baseURL: URL(string: "http://media.example.com/jf")!, identity: identity, token: token, transport: transport
        )
        do { return try await typed.identified().url.absoluteString } catch let no as JellyfinClient.Refusal { throw no.error }
    }
    #expect(
        try await found(redirect: "https://media.example.com/jf/System/Info/Public") == "https://media.example.com/jf")
    #expect(
        try await found(redirect: "https://Media.example.com:8920/jf/System/Info/Public")
            == "https://media.example.com:8920/jf")
    for elsewhere in ["https://login.example.com/", "http://media.example.com:5000/", "/web/"] {
        await #expect(throws: JellyfinError.server(status: 301)) { try await found(redirect: elsewhere) }
    }
    // A token never follows one.
    await #expect(throws: JellyfinError.server(status: 301)) {
        try await found(redirect: "https://media.example.com/jf/System/Info/Public", token: "T1")
    }
}

/// What a connection of its own says about an address nothing answered at.
@Test func whyAnAddressDoesntAnswer() {
    func why(_ error: NWError, offline: Bool = false, denied: Bool = false) -> Unreachable? {
        URLSessionTransport.why(.waiting(error), offline: offline, denied: denied)
    }
    #expect(why(.posix(.ECONNREFUSED)) == .noAnswer && why(.posix(.EHOSTUNREACH)) == .noAnswer)
    #expect(why(.posix(.ENETDOWN), offline: true) == .offline)
    #expect(why(.dns(-65554)) == .notFound)
    // Jellyfin's plain port answers a TLS hello in http; a refused handshake says nothing of the kind.
    #expect(why(.tls(-9836)) == .plainHTTP && why(.tls(-9824)) == .noAnswer)
    // The local network refused: the path says so, a .local name's lookup does, or the network is down on a good path.
    #expect(why(.posix(.ENETDOWN), offline: true, denied: true) == .localNetworkDenied)
    #expect(why(.dns(-65570)) == .localNetworkDenied && why(.posix(.ENETDOWN)) == .localNetworkDenied)
    #expect(URLSessionTransport.why(.preparing, offline: false, denied: false) == nil)
    #expect(URLSessionTransport.why(.ready, offline: false, denied: false) == .noAnswer)
}

/// Refused and then trying again is a person who allowed it meanwhile, even at a port that then says nothing.
@Test(
    arguments: [
        ([nil, .localNetworkDenied], .localNetworkDenied), ([nil, .localNetworkDenied, nil], nil),
        ([nil, .localNetworkDenied, .noAnswer], nil), ([nil, .notFound], .notFound), ([nil], .noAnswer),
    ] as [([Unreachable?], Unreachable?)])
func allowedWhileTheConnectionWaited(states: [Unreachable?], verdict: Unreachable?) async {
    let (stream, report) = AsyncStream<Unreachable?>.makeStream()
    for state in states { report.yield(state) }
    report.finish()
    #expect(await URLSessionTransport.verdict(stream) == verdict)
}

@Test func oldServerRefused() async throws {
    let transport = FakeTransport { _ in (200, Fixture.data("public-info-old.json")) }
    let info = try await client(transport).publicInfo()
    #expect(throws: JellyfinError.unsupportedVersion(ServerVersion(10, 9, 11))) { try checkedServer(info) }
}

@Test(arguments: ["10.10.0", "10.10.7", "10.11.0", "10.11.11", "12.0.0"])
func supportedServerAccepted(version: String) throws {
    let info = PublicSystemInfo(id: "s1", serverName: "Example", version: version)
    #expect(try checkedServer(info) == info)
}

@Test func nonJellyfinRefused() async {
    let transport = FakeTransport { _ in (200, Data("<html><body>Router</body></html>".utf8)) }
    await #expect(throws: JellyfinError.notJellyfin) { try await client(transport).publicInfo() }
}

@Test func passwordSignIn() async throws {
    let transport = FakeTransport { _ in (200, Fixture.data("auth.json")) }
    let session = try await client(transport).authenticate(username: "alex", password: "pw")
    #expect(session == Session(serverID: "s1", userID: "u1", userName: "alex", token: "T1", primaryImageTag: "p1"))
    let request = transport.requests[0]
    #expect(request.httpMethod == "POST" && request.url?.path == "/Users/AuthenticateByName")
    let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: String]
    #expect(body == ["Username": "alex", "Pw": "pw"])
    #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
}

@Test func quickConnectFlow() async throws {
    let polls = Mutex(0)
    let transport = FakeTransport { request in
        switch request.url?.path {
        case "/QuickConnect/Enabled": return (200, Data("true".utf8))
        case "/QuickConnect/Initiate": return (200, Fixture.data("quickconnect-initiate.json"))
        case "/QuickConnect/Connect":
            let n = polls.withLock { $0 += 1; return $0 }
            return (200, Fixture.data(n == 1 ? "quickconnect-initiate.json" : "quickconnect-state.json"))
        case "/Users/AuthenticateWithQuickConnect": return (200, Fixture.data("auth.json"))
        default: return (404, Data())
        }
    }
    let c = client(transport)
    #expect(try await c.quickConnectEnabled())
    let code = try await c.quickConnectInitiate()
    #expect(code == QuickConnectCode(secret: "S", code: "123456"))
    #expect(transport.requests[1].httpMethod == "POST")
    #expect(try await c.quickConnectApproved(secret: "S") == false)
    #expect(try await c.quickConnectApproved(secret: "S") == true)
    #expect(transport.requests[2].url?.query == "secret=S")
    let session = try await c.authenticate(quickConnectSecret: "S")
    #expect(session.token == "T1")
    let last = transport.requests.last!
    #expect(last.url?.path == "/Users/AuthenticateWithQuickConnect" && last.httpMethod == "POST")
    let body = try JSONSerialization.jsonObject(with: last.httpBody ?? Data()) as? [String: String]
    #expect(body == ["Secret": "S"])
}

@Test func unauthorizedMaps() async {
    let transport = FakeTransport { _ in (401, Data()) }
    await #expect(throws: JellyfinError.unauthorized) { try await client(transport, token: "T").publicUsers() }
    await #expect(throws: JellyfinError.unauthorized) {
        try await client(transport).authenticate(username: "alex", password: "nope")
    }
}

@Test func serverErrorMaps() async {
    let transport = FakeTransport { _ in (500, Data()) }
    await #expect(throws: JellyfinError.server(status: 500)) { try await client(transport).publicUsers() }
}
