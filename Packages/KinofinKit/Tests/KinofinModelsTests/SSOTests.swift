import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Synchronization
import Testing

private let disclaimer = #"<form action="https://jellyfin.example.com/sso/OID/start/pocketid"><button class="raised block emby-button">Sign in with Pocket ID</button></form>"#

private func routes(disclaimer: String?) -> [String: (Int, Data)] {
    var routes = standardRoutes
    routes["/Branding/Configuration"] = (200, try! JSONSerialization.data(withJSONObject: ["LoginDisclaimer": disclaimer ?? ""]))
    routes["/QuickConnect/Initiate"] = (200, Fixture.data("quickconnect-initiate.json"))
    routes["/QuickConnect/Connect"] = (200, Fixture.data("quickconnect-state.json"))
    return routes
}

/// A server that offers Sign In with Pocket ID. Its provider takes pushed requests, as Pocket ID, Keycloak and Authelia
/// do: the start's redirect carries a ticket, or here `query`, and no state. Its Quick Connect code counts as
/// authorized once `authorized` says so.
private func ssoServer(
    query: String = "request_uri=urn%3Ax1", authorized: @escaping @Sendable () -> Bool,
    changes: [String: (Int, Data)] = [:]
) -> FakeTransport {
    var r = routes(disclaimer: disclaimer)
    r["/sso/OID/start/pocketid"] = (302, Data())
    r["/Users/AuthenticateWithQuickConnect"] = (200, Fixture.data("auth.json"))
    let routed = r.merging(changes) { $1 }
    return FakeTransport(headers: ["Location": "https://id.example.com/authorize?client_id=j&\(query)"]) { request in
        if request.url?.path == "/QuickConnect/Connect", !authorized() {
            return (200, Fixture.data("quickconnect-initiate.json"))
        }
        return routed[request.url?.path ?? ""] ?? (404, Data())
    }
}

/// First run on a server's sign-in page.
@MainActor private func signInStep(_ app: FirstRunApp) async throws -> FirstRunModel {
    await app.start()
    let model = try #require(app.firstRun)
    model.go(to: .enterAddress)
    model.address = "jellyfin.example.com"
    await model.next()
    return model
}

/// SSO shows only on a server whose login page offers it and with the setting on; an OpenID provider needs no Quick
/// Connect. Its page is on the chosen server.
@MainActor @Test func ssoOfferedOnlyWhenUsable() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let saml = #"<a href="/sso/SAML/start/corp">Sign in with Corp</a>"#
    for (page, quick, shown) in [(disclaimer, true, true), (nil, true, false), (disclaimer, false, true), (saml, false, false)] {
        var r = routes(disclaimer: page)
        r["/QuickConnect/Enabled"] = (200, Data("\(quick)".utf8))
        let app = makeApp(server(r), folder: folder)
        await app.start()
        let model = try #require(app.firstRun)
        model.go(to: .enterAddress)
        model.address = "jellyfin.example.com"
        await model.next()
        #expect((model.sso != nil) == shown)
        if shown, page == disclaimer { #expect(model.ssoURL?.absoluteString == "https://jellyfin.example.com/sso/OID/start/pocketid") }
    }
}

/// An answer for another server is refused like any other sign-in, through the browser too.
@MainActor @Test func ssoTokenChecked() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let other = String(decoding: Fixture.data("auth.json"), as: UTF8.self)
        .replacingOccurrences(of: #""ServerId":"s1"}"#, with: #""ServerId":"s9"}"#)
    let changes = ["/Users/AuthenticateWithQuickConnect": (200, Data(other.utf8))]
    let app = makeApp(ssoServer(authorized: { true }, changes: changes), folder: folder)
    let model = try await signInStep(app)
    model.openSignInPage = { _ in FakeSignInPage() }
    await model.signInWithSSO()
    await model.startQuickConnect()
    #expect(model.viaSSO && model.quickConnectCode == "123456")
    #expect(model.step == .quickConnect && model.error != nil)
    #expect(await app.accounts.accounts().isEmpty)
}

/// A sign-in window that stays open until closed, counting its pages.
@MainActor final class FakeSignInPage: SignInPage {
    var isOpen = true
    var opened: URL?
    func close() { isOpen = false }
}

/// Pocket ID signs in directly: its page opens in the sign-in window, Kinofin claims the server's token once the
/// person has signed in, saves the account and closes the window. No Quick Connect needed (owner, 2026-12-01).
@MainActor @Test func ssoSignsInDirectly() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var r = routes(disclaimer: disclaimer)
    r["/QuickConnect/Enabled"] = (200, Data("false".utf8))
    r["/sso/OID/start/pocketid"] = (302, Data())
    let claims = Mutex(0)
    let routed = r
    let transport = FakeTransport(headers: ["Location": "https://id.example.com/authorize?client_id=j&state=s123"]) { request in
        if request.url?.path == "/sso/OID/Auth/pocketid" {
            // Refused until the person has signed in: twice here.
            return claims.withLock { $0 += 1; return $0 } > 2 ? (200, Fixture.data("auth.json")) : (500, Data())
        }
        return routed[request.url?.path ?? ""] ?? (404, Data())
    }
    let app = makeApp(transport, folder: folder)
    await app.start()
    let model = try #require(app.firstRun)
    let page = FakeSignInPage()
    var spun = false
    model.openSignInPage = { url in page.opened = url; spun = model.signingInWithSSO; return page }
    model.go(to: .enterAddress)
    model.address = "jellyfin.example.com"
    await model.next()
    #expect(model.sso?.label == "Pocket ID")
    await model.signInWithSSO()
    // The spinner is in the button that was pressed.
    #expect(spun && !model.signingInWithSSO)
    #expect(page.opened?.host == "id.example.com" && !page.isOpen)
    #expect(model.step == .signedIn && model.error == nil)
    #expect(await app.accounts.accounts().count == 1)
}

/// Closing the window before signing in stops asking and leaves the step as it was.
@MainActor @Test func ssoClosedWindowStops() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var r = routes(disclaimer: disclaimer)
    r["/sso/OID/start/pocketid"] = (302, Data())
    r["/sso/OID/Auth/pocketid"] = (500, Data())
    let routed = r
    let transport = FakeTransport(headers: ["Location": "https://id.example.com/authorize?state=s123"]) { routed[$0.url?.path ?? ""] ?? (404, Data()) }
    let app = makeApp(transport, folder: folder)
    await app.start()
    let model = try #require(app.firstRun)
    let page = FakeSignInPage()
    page.isOpen = false
    model.openSignInPage = { _ in page }
    model.go(to: .enterAddress)
    model.address = "jellyfin.example.com"
    await model.next()
    await model.signInWithSSO()
    #expect(model.step == .username && model.error == nil)
}

/// Where only a browser can finish the sign-in, it goes on through Quick Connect by itself: the provider's page, then,
/// once the person closes that, the code's page in the same window, which closes when they authorize. The time limit
/// turns a page that never opens into a failure, where it would hang.
@MainActor @Test(.timeLimit(.minutes(1))) func ssoGoesOnThroughTheBrowser() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let authorized = Locked(false)
    let app = makeApp(ssoServer(authorized: { authorized.value }), folder: folder)
    let model = try await signInStep(app)
    var pages: [FakeSignInPage] = []
    model.openSignInPage = { url in
        let page = FakeSignInPage()
        page.opened = url
        pages.append(page)
        if pages.count == 1 { page.close() } else { authorized.value = true }
        return page
    }
    await model.signInWithSSO()
    #expect(model.step == .quickConnect && model.viaSSO && !model.signingIn)
    await model.startQuickConnect()
    #expect(
        pages.map(\.opened?.absoluteString) == [
            "https://jellyfin.example.com/sso/OID/start/pocketid",
            "https://jellyfin.example.com/web/#/quickconnect?code=123456",
        ])
    #expect(pages.allSatisfy { !$0.isOpen } && model.step == .signedIn)
    #expect(await app.accounts.accounts().count == 1)
}

/// The server's own page can claim the sign-in first: the browser is signed in and Kinofin isn't. Closing the window
/// then goes on to the code, instead of leaving the person where they started with nothing said.
@MainActor @Test(.timeLimit(.minutes(1))) func ssoClaimedByTheServersPageGoesOnToTheCode() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let authorized = Locked(false)
    let app = makeApp(
        ssoServer(
            query: "state=s123", authorized: { authorized.value },
            changes: [
                "/sso/OID/Auth/pocketid": (500, Data()),
                "/sso/OID/redirect/pocketid": (400, Data(#""Invalid or expired state""#.utf8)),
            ]), folder: folder)
    let model = try await signInStep(app)
    var opened: [String] = []
    model.openSignInPage = { url in
        opened.append(url.absoluteString)
        let page = FakeSignInPage()
        if opened.count == 1 { page.close() } else { authorized.value = true }
        return page
    }
    await model.signInWithSSO()
    #expect(model.step == .quickConnect && model.error == nil)
    await model.startQuickConnect()
    #expect(
        opened == [
            "https://id.example.com/authorize?client_id=j&state=s123",
            "https://jellyfin.example.com/web/#/quickconnect?code=123456",
        ])
    #expect(model.step == .signedIn)
}

/// A server that can't do it: the page the person is on says what would help, and no window opens.
@MainActor @Test(
    arguments: [
        (
            302,
            "Kinofin can’t use this sign-in while Quick Connect is turned off on the server. "
                + "Use a username and password, or ask the person who runs the server to turn it on."
        ),
        (
            400,
            "The server couldn’t start this sign-in. "
                + "If you entered its home address, go back and enter the one you use away from home."
        ),
    ])
func ssoSaysWhatWouldHelp(status: Int, message: String) async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let changes = ["/QuickConnect/Enabled": (200, Data("false".utf8)), "/sso/OID/start/pocketid": (status, Data())]
    let model = try await signInStep(makeApp(ssoServer(authorized: { false }, changes: changes), folder: folder))
    model.openSignInPage = { _ in
        Issue.record("no window should open")
        return FakeSignInPage()
    }
    await model.signInWithSSO()
    #expect(model.step == .username && model.error == message && !model.signingIn)
}

/// The second page turned down: Authorize in Browser opens the code again in the sign-in window, whose browser is
/// signed in (on iOS, Safari isn't).
@MainActor @Test func ssoAuthorizesInTheSameWindow() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let authorized = Locked(false)
    let model = try await signInStep(makeApp(ssoServer(authorized: { authorized.value }), folder: folder))
    var opened: [URL] = []
    model.openSignInPage = { url in
        opened.append(url)
        let page = FakeSignInPage()
        if opened.count < 3 { page.close() } else { authorized.value = true }
        return page
    }
    await model.signInWithSSO()
    let waiting = Task { await model.startQuickConnect() }
    await waitUntil { opened.count == 2 }
    model.authorizeInBrowser()
    #expect(opened.count == 3 && opened[2] == model.quickConnectURL)
    await waiting.value
    #expect(model.step == .signedIn)
}

/// Back closes the window and forgets the page it still had to open: Quick Connect on its own opens none.
@MainActor @Test func leavingSSOClosesItsWindowForGood() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let authorized = Locked(false)
    let model = try await signInStep(makeApp(ssoServer(authorized: { authorized.value }), folder: folder))
    var pages: [FakeSignInPage] = []
    model.openSignInPage = { _ in
        pages.append(FakeSignInPage())
        return pages[pages.count - 1]
    }
    await model.signInWithSSO()
    let waiting = Task { await model.startQuickConnect() }
    await waitUntil { pages.count == 1 }
    model.back()
    await waiting.value
    #expect(!pages[0].isOpen && !model.viaSSO && model.step == .username)
    let plain = Task { await model.startQuickConnect() }
    await waitUntil { model.quickConnectCode != nil }
    for _ in 0..<20 { await Task.yield() }
    #expect(pages.count == 1)
    authorized.value = true
    await plain.value
}
