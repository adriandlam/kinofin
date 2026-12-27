import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

private func client(_ transport: FakeTransport) -> JellyfinClient {
    JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: nil, userID: nil, transport: transport)
}

/// Starting hands back the provider's page to open and the state the server will trade for a token, read from the
/// redirect rather than followed. A cookie from a proxy in front changes nothing.
@Test func singleSignOnStartReadsTheRedirect() async throws {
    let transport = FakeTransport(headers: [
        "Location": "https://id.example.com/authorize?client_id=j&state=s123&scope=openid",
        "Set-Cookie": "route=a1SsO9; path=/; domain=russo.example.com",
    ]) { $0.url?.path == "/sso/OID/p/pocketid" ? (302, Data()) : (404, Data()) }
    // The login page's own address: the plugin tells the provider to come back to the older one for /p/.
    let start = try #require(try await client(transport).startSingleSignOn(path: "/sso/OID/p/pocketid"))
    #expect(start.state == "s123" && start.page.host == "id.example.com")
}

/// Nothing for an app to claim, and only a browser can go through with it: the server handed the request to the
/// provider (Pocket ID, Keycloak, Authelia), tied the sign-in to the browser with a cookie, or answered with a page of
/// its own.
@Test(arguments: [
    (302, "https://id.example.com/authorize?client_id=j&request_uri=urn%3Aietf%3Aparams%3Aoauth%3Arequest_uri%3Ax1", ""),
    (302, "https://id.example.com/authorize?state=s123", "__Host-sso-state-1=x; path=/; secure; httponly"),
    (302, "https://id.example.com/authorize?state=s123", "route=a1; expires=Wed, 09 Jun 2027 10:18:14 GMT, jf_sso_state=x; path=/"),
    (200, "", ""),
])
func aSignInOnlyABrowserCanFinish(status: Int, location: String, cookie: String) async throws {
    let transport = FakeTransport(headers: ["Location": location, "Set-Cookie": cookie]) { _ in (status, Data()) }
    #expect(try await client(transport).startSingleSignOn(path: "/sso/OID/start/pocketid") == nil)
}

/// The provider turned the server down (it doesn't know this address, say): an error, not a sign-in for the browser.
@Test func aRefusedStartIsAnError() async {
    let transport = FakeTransport { _ in (400, Data("Error preparing login: invalid_request".utf8)) }
    let jellyfin = client(transport)
    await #expect(throws: JellyfinError.server(status: 400)) {
        try await jellyfin.startSingleSignOn(path: "/sso/OID/start/pocketid")
    }
}

/// After the window closed without a session: the plugin's return address, asked about the state alone, says whether
/// the server let go of the sign-in (its own page claimed it) or is still waiting for the person. Its answers, word for
/// word.
@Test(arguments: [
    ("\"Invalid or expired state\"", true), ("Error logging in: Missing authorization code. - ", false), (nil, false),
])
func aSpentSignInIsRecognized(answer: String?, spent: Bool) async {
    let transport = FakeTransport { _ in
        guard let answer else { throw JellyfinError.unreachable }
        return (400, Data(answer.utf8))
    }
    #expect(await client(transport).singleSignOnIsSpent(provider: "pocketid", state: "s123") == spent)
    #expect(
        transport.requests.map { $0.url?.absoluteString } == [
            "https://jellyfin.example.com/sso/OID/redirect/pocketid?state=s123"
        ])
}

/// Until the person has signed in the server refuses the state; then it trades it once for this Mac's own token.
@Test func singleSignOnClaimWaitsThenSignsIn() async throws {
    // The first ask comes before the person signed in, the second after.
    let asks = NSLock()
    nonisolated(unsafe) var count = 0
    let transport = FakeTransport { request in
        guard request.url?.path == "/sso/OID/Auth/pocketid" else { return (404, Data()) }
        let n = asks.withLock { count += 1; return count }
        return n > 1 ? (200, Fixture.data("auth.json")) : (500, Data())
    }
    let jellyfin = client(transport)
    #expect(try await jellyfin.claimSingleSignOn(provider: "pocketid", state: "s123") == nil)
    let session = try #require(try await jellyfin.claimSingleSignOn(provider: "pocketid", state: "s123"))
    #expect(session.token == "T1")
    let body = try JSONSerialization.jsonObject(with: transport.requests[1].httpBody ?? Data()) as? [String: String]
    #expect(body?["Data"] == "s123" && body?["DeviceID"] == "D" && body?["AppName"] == "Kinofin")
}

/// A check lost while the person is in their authenticator app, or answered by something in between, means not yet: the
/// sign-in page must stay open.
@Test(arguments: [JellyfinError.unreachable, .unauthorized, .server(status: 502), .decoding])
func aLostClaimIsNotYet(failure: JellyfinError) async throws {
    let transport = FakeTransport { _ in
        switch failure {
        case .unauthorized: (401, Data())
        case .server(let status): (status, Data())
        case .decoding: (200, Data("<html></html>".utf8))
        default: throw failure
        }
    }
    #expect(try await client(transport).claimSingleSignOn(provider: "pocketid", state: "s123") == nil)
}
