import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Synchronization
import Testing

/// What first run needs of an app: the saved accounts and the model both apps sign in through.
@MainActor struct FirstRunApp {
    let accounts: AccountStore
    let session: SignedInAccounts

    func start() async { await session.start() }

    /// First run from Welcome, which is what each app shows once it has started with nobody signed in.
    var firstRun: FirstRunModel? {
        guard session.phase == .firstRun else { return nil }
        return session.makeFirstRun(from: .welcome, openSignInPage: { SystemSignInPage($0) }, finish: {})
    }
}

@MainActor func makeApp(
    _ transport: any HTTPTransport, discovered: [DiscoveredServer] = [], folder: URL, keychain: FakeKeychain = FakeKeychain()
) -> FirstRunApp {
    let accounts = AccountStore(
        file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: keychain, service: "t"))
    return FirstRunApp(
        accounts: accounts,
        session: SignedInAccounts(
            accounts: accounts, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), transport: transport,
            prefs: Preferences(defaults: testDefaults(suiteName: "first-run-model-\(UUID().uuidString)")!),
            discover: { _, _ in discovered }, sleep: { _ in await Task.yield() }))
}

private let found = DiscoveredServer(id: "s1", name: "Example", address: URL(string: "http://192.168.1.20:8096")!)

/// First run on its address step with `typed` in the field.
@MainActor private func addressStep(
    _ transport: any HTTPTransport, typed: String, folder: URL
) async throws -> FirstRunModel {
    let app = makeApp(transport, folder: folder)
    await app.start()
    let model = try #require(app.firstRun)
    model.go(to: .enterAddress)
    model.address = typed
    return model
}

@MainActor @Test func continueNeedsAServer() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = makeApp(server(standardRoutes), discovered: [found], folder: folder)
    await app.start()
    let model = try #require(app.firstRun)
    await model.next()
    #expect(model.step == .chooseServer && !model.canContinue)
    await model.runDiscovery(rounds: 1)
    #expect(model.discovered == [found])
    model.selectedServer = found
    #expect(model.canContinue)
    await model.next()
    #expect(model.step == .username && model.serverInfo?.serverName == "Example")
    #expect(model.publicUsers.map(\.name) == ["alex", "sam"] && model.quickConnectAvailable)
}

@MainActor @Test func nothingFoundOpensAddress() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = makeApp(server(standardRoutes), folder: folder)
    await app.start()
    let model = try #require(app.firstRun)
    await model.next()
    await model.runDiscovery(rounds: 3)
    #expect(model.step == .enterAddress)
}

@MainActor @Test func addressFoundEnablesContinue() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = server(standardRoutes)
    let app = makeApp(transport, folder: folder)
    await app.start()
    let model = try #require(app.firstRun)
    model.go(to: .enterAddress)
    #expect(!model.canContinue)
    model.address = "jellyfin.example.com"
    #expect(model.canContinue)
    await model.next()
    #expect(model.addressState == .found(PublicSystemInfo(id: "s1", serverName: "Example", version: "12.4.0")))
    #expect(model.step == .username)
    #expect(transport.requests[0].url?.absoluteString.hasPrefix("https://jellyfin.example.com/System/Info/Public") == true)
}

@MainActor @Test func usernameThenPassword() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = makeApp(server(standardRoutes), folder: folder)
    await app.start()
    let model = try #require(app.firstRun)
    model.address = "jellyfin.example.com"
    model.go(to: .enterAddress)
    await model.next()
    model.username = "alex"
    await model.next()
    #expect(model.step == .password)
    model.back()
    #expect(model.step == .username && model.username == "alex")
}

/// What was typed for one server is never sent to the one chosen next. The Mac's sheet has both fields on one page.
@MainActor @Test func leavingSignInForgetsWhatWasTyped() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = makeApp(server(standardRoutes), folder: folder)
    await app.start()
    let model = try #require(app.firstRun)
    model.address = "jellyfin.example.com"
    model.go(to: .enterAddress)
    await model.next()
    (model.username, model.password) = ("alex", "secret")
    model.back()
    #expect(model.step == .enterAddress && model.username.isEmpty && model.password.isEmpty)
}

/// What Kinofin found at the address, and what to do about it: the same words on every page that checks one.
@MainActor @Test func addressFailureText() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    func words(_ typed: String, _ transport: FakeTransport) async throws -> String? {
        let model = try await addressStep(transport, typed: typed, folder: folder)
        await model.next()
        guard model.step == .enterAddress, case .failed(let words) = model.addressState else { return nil }
        // Another address typed: the words were about the last one.
        model.address = "other.example.com"
        #expect(model.addressState == .idle)
        return words
    }
    func silent(_ why: Unreachable) -> FakeTransport {
        FakeTransport(why: { why }) { _ in throw JellyfinError.unreachable }
    }
    func answers(_ status: Int, _ body: String = "") -> FakeTransport {
        FakeTransport { _ in (status, Data(body.utf8)) }
    }

    #expect(
        try await words("jellyfin.example.com", silent(.offline))
            == "You’re offline. Connect to a network and try again.")
    #expect(
        try await words("192.168.1.20", silent(.localNetworkDenied))
            == "Kinofin isn’t allowed to use your local network. Turn it on in System Settings › Privacy & Security › Local Network."
    )
    #expect(
        try await words("jellyfin.example.com", silent(.notFound))
            == "Kinofin can’t find this address. Check the spelling, and that any VPN it needs is on.")
    #expect(
        try await words("192.168.1.20", silent(.noAnswer))
            == "The server didn’t answer. Check that it’s on, that you’re on its network or VPN, and that the port is right, usually 8096."
    )
    // Only https was tried, and http is never tried unasked over the internet: the words say how to ask for it.
    #expect(
        try await words("media.example.com", silent(.noAnswer))
            == "The server didn’t answer over https. Check that it’s on, and start its address with http:// if it has no certificate."
    )
    #expect(
        try await words("media.example.com:8096", silent(.plainHTTP))
            == "This server doesn’t use https. Start its address with http:// instead.")

    // Something is there.
    #expect(
        try await words("router.example.com", answers(200, "<html></html>")) == "No Jellyfin server at this address.")
    #expect(try await words("router.example.com", answers(404)) == "No Jellyfin server at this address.")
    #expect(
        try await words("jellyfin.example.com", answers(502))
            == "The server is there, but Jellyfin isn’t answering. Check that it’s running, then try again.")
    #expect(
        try await words("jellyfin.example.com", FakeTransport { _ in throw JellyfinError.untrustedCertificate })
            == """
            This server’s certificate isn’t trusted. Use its http:// address at home, or give it a trusted certificate.
            """)
}

/// iOS and macOS can refuse the local network before the person has answered their alert. The page says what to allow,
/// and asks again by itself once the app is in front with it allowed.
@MainActor @Test func allowingTheLocalNetworkGoesOn() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let allowed = Locked(false)
    let transport = FakeTransport(why: { allowed.value ? .noAnswer : .localNetworkDenied }) { request in
        guard allowed.value, request.url?.scheme == "http" else { throw JellyfinError.unreachable }
        return standardRoutes[request.url?.path ?? ""] ?? (404, Data())
    }
    let model = try await addressStep(transport, typed: "192.168.1.20:8096", folder: folder)
    await model.next()
    #expect(model.step == .enterAddress && model.needsLocalNetwork)
    // Don't Allow: in front again, and still refused.
    await model.recheck()
    #expect(model.step == .enterAddress && model.needsLocalNetwork)
    allowed.value = true
    await model.recheck()
    #expect(model.step == .username && model.serverURL?.absoluteString == "http://192.168.1.20:8096")
}

/// Allowed while the first check was still looking into the silence: it goes on without another tap.
@MainActor @Test func allowedDuringTheCheckGoesOn() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let allowed = Locked(false)
    let transport = FakeTransport(why: {
        allowed.value = true
        return nil
    }) { request in
        guard allowed.value else { throw JellyfinError.unreachable }
        return standardRoutes[request.url?.path ?? ""] ?? (404, Data())
    }
    let model = try await addressStep(transport, typed: "http://192.168.1.20:8096", folder: folder)
    await model.next()
    #expect(model.step == .username)
}

/// Only Jellyfin's port gets through this firewall; it drops the rest without a word.
private struct Firewall: HTTPTransport {
    let silent = SilentTransport()
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard request.url?.port == 8096 else { return try await silent.send(request) }
        return try await server(standardRoutes).send(request)
    }
}

/// An address typed without its port is found behind such a firewall while https, asked beside it, is still silent.
@MainActor @Test func aFirewallThatDropsHTTPSDoesntHoldUpJellyfinsPort() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let firewall = Firewall()
    let model = try await addressStep(firewall, typed: "192.168.1.20", folder: folder)
    await model.next()
    #expect(model.step == .username && model.serverURL?.absoluteString == "http://192.168.1.20:8096")
    #expect(firewall.silent.waitedOut == 0, "https was waited for until its time was up")
}

/// Coming back to the app repeats nothing else: an address with no server behind it can take half a minute to fail.
@MainActor @Test func onlyAMissingNetworkIsCheckedAgain() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = FakeTransport { _ in throw JellyfinError.unreachable }
    let model = try await addressStep(transport, typed: "192.168.1.20:8096", folder: folder)
    await model.recheck()
    #expect(transport.requests.isEmpty)
    await model.next()
    let asked = transport.requests.count
    await model.recheck()
    #expect(asked == 2 && transport.requests.count == asked)
}

/// An address that failed on one page says nothing on the next.
@MainActor @Test func aFailedAddressStaysOnItsPage() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = try await addressStep(
        FakeTransport { _ in throw JellyfinError.unreachable }, typed: "nas", folder: folder)
    for leave in [{ model.go(to: .chooseServer) }, { model.back() }] {
        if model.step == .chooseServer { model.go(to: .enterAddress) }
        await model.next()
        #expect(model.addressState != .idle)
        leave()
        #expect(model.addressState == .idle)
    }
}

/// The page that answers on a home server's web port can be its box's own, with a certificate for something else:
/// Jellyfin's port is still asked, and it is the address that answered that is kept.
@MainActor @Test func jellyfinsPortIsTriedPastACertificate() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = FakeTransport { request in
        if request.url?.scheme == "https" { throw JellyfinError.untrustedCertificate }
        guard request.url?.port == 8096 else { return (200, Data("<html></html>".utf8)) }
        return standardRoutes[request.url?.path ?? ""] ?? (404, Data())
    }
    let model = try await addressStep(transport, typed: "192.168.1.20", folder: folder)
    await model.next()
    #expect(model.step == .username && model.serverURL?.absoluteString == "http://192.168.1.20:8096")
}

/// "http://" typed for a server whose proxy sends it on to https: the https address is the one kept.
@MainActor @Test func aRedirectToHTTPSIsKept() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = FakeTransport(headers: ["Location": "https://jellyfin.example.com/System/Info/Public"]) { request in
        request.url?.scheme == "http" ? (301, Data()) : standardRoutes[request.url?.path ?? ""] ?? (404, Data())
    }
    let model = try await addressStep(transport, typed: "http://jellyfin.example.com", folder: folder)
    await model.next()
    #expect(model.step == .username && model.serverURL?.absoluteString == "https://jellyfin.example.com")
}

/// macOS refuses the search while its Local Network alert is up. Those rounds find nothing out, so the page stays, says
/// what to allow, and lists the server once Kinofin may ask.
@MainActor @Test func aRefusedSearchIsNotAnEmptyOne() async throws {
    let refused = Locked(true)
    let model = FirstRunModel(
        start: .chooseServer, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"),
        transport: server(standardRoutes),
        prefs: Preferences(defaults: testDefaults(suiteName: "refused-search-\(UUID().uuidString)")!),
        discover: { _, _ in refused.value ? nil : [found] }, sleep: { _ in await Task.yield() },
        signedIn: { _, _ in }, finish: {}, openSignInPage: { _ in FakeSignInPage() })
    await model.runDiscovery(rounds: 1)
    #expect(model.step == .chooseServer && model.addressState == .idle)
    await model.runDiscovery(rounds: 2)
    #expect(model.step == .chooseServer && model.needsLocalNetwork)
    refused.value = false
    await model.runDiscovery(rounds: 1)
    #expect(model.discovered == [found] && model.addressState == .idle)
}

/// A server in Docker can report its container's address. When that doesn't answer, the address its reply came from is
/// asked, and kept only if the same server is there.
@MainActor @Test func aFoundServerIsAskedWhereItsReplyCameFrom() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = FakeTransport { request in
        if request.url?.host() == "172.17.0.2" { throw JellyfinError.unreachable }
        return standardRoutes[request.url?.path ?? ""] ?? (404, Data())
    }
    for (id, state) in [("s1", FirstRunModel.Step.username), ("s2", .chooseServer)] {
        let app = makeApp(transport, folder: folder)
        await app.start()
        let model = try #require(app.firstRun)
        model.go(to: .chooseServer)
        model.selectedServer = DiscoveredServer(
            id: id, name: "Example", address: URL(string: "http://172.17.0.2:8096")!, fallback: found.address)
        await model.next()
        #expect(model.step == state && model.serverURL == (id == "s1" ? found.address : nil))
    }
}

@MainActor @Test func cancellingAnAddressCheckLeavesNoError() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = GatedTransport(FakeTransport { _ in throw JellyfinError.unreachable })
    transport.hold { $0.url?.path == "/System/Info/Public" }
    let app = makeApp(transport, folder: folder)
    await app.start()
    let model = try #require(app.firstRun)
    model.go(to: .enterAddress)
    model.address = "https://jellyfin.example.com"
    let check = Task { await model.next() }
    await transport.untilHeld()
    #expect(model.addressState == .checking)
    check.cancel()
    model.back()
    transport.open()
    await check.value
    #expect(model.step == .welcome && model.addressState == .idle && model.error == nil)
}

@MainActor @Test func oldServerText() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = makeApp(server(["/System/Info/Public": (200, Fixture.data("public-info-old.json"))]), folder: folder)
    await app.start()
    let model = try #require(app.firstRun)
    model.go(to: .enterAddress)
    model.address = "jellyfin.example.com"
    await model.next()
    #expect(model.addressState == .failed("Kinofin needs Jellyfin 10.10 or later. This server runs 10.9.11."))
}

@MainActor @Test func quickConnectHiddenWhenDisabled() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var routes = standardRoutes
    routes["/QuickConnect/Enabled"] = (200, Data("false".utf8))
    let app = makeApp(server(routes), folder: folder)
    await app.start()
    let model = try #require(app.firstRun)
    model.go(to: .enterAddress)
    model.address = "jellyfin.example.com"
    await model.next()
    #expect(model.step == .username && !model.quickConnectAvailable)
}

/// Two taps opened the page twice: one Back took the code away, and the second page waited with none.
@MainActor @Test func aDoubleTapOpensOnePage() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let app = makeApp(server(standardRoutes), folder: folder)
    await app.start()
    let model = try #require(app.firstRun)
    model.go(to: .enterAddress)
    model.address = "jellyfin.example.com"
    await model.next()
    model.go(to: .quickConnect)
    model.go(to: .quickConnect)
    model.back()
    #expect(model.step == .username)
}

@MainActor @Test func backClearsQuickConnectCodeAndIgnoresLateSignIn() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var routes = standardRoutes
    routes["/QuickConnect/Initiate"] = (200, Fixture.data("quickconnect-initiate.json"))
    routes["/QuickConnect/Connect"] = (200, Fixture.data("quickconnect-state.json"))
    routes["/Users/AuthenticateWithQuickConnect"] = (200, Fixture.data("auth.json"))
    let transport = GatedTransport(server(routes))
    transport.hold { $0.url?.path == "/Users/AuthenticateWithQuickConnect" }
    let app = makeApp(transport, folder: folder)
    await app.start()
    let model = try #require(app.firstRun)
    model.go(to: .enterAddress)
    model.address = "jellyfin.example.com"
    await model.next()
    let polling = Task { await model.startQuickConnect() }
    await transport.untilHeld()
    #expect(model.quickConnectCode == "123456")
    model.back()
    #expect(model.quickConnectCode == nil)
    transport.open()
    await polling.value
    #expect(model.step == .username && model.quickConnectCode == nil && model.error == nil)
    #expect(await app.accounts.accounts().isEmpty)
}

@MainActor @Test func wrongPassword() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var routes = standardRoutes
    routes["/Users/AuthenticateByName"] = (401, Data())
    let app = makeApp(server(routes), folder: folder)
    await app.start()
    let model = try #require(app.firstRun)
    model.go(to: .enterAddress)
    model.address = "jellyfin.example.com"
    await model.next()
    model.username = "alex"
    await model.next()
    model.password = "nope"
    await model.next()
    #expect(model.error == "The username or password is incorrect.")
    #expect(model.password.isEmpty && model.step == .password)
}

/// Jellyfin answers 403 for an account that is disabled, kept at home or outside its hours: the account is the reason,
/// and somebody else has to change it. A space pasted after the name is not part of it.
@MainActor @Test func aRefusedAccountSaysWhoToAsk() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var routes = standardRoutes
    routes["/Users/AuthenticateByName"] = (403, Data())
    let transport = server(routes)
    let model = try await addressStep(transport, typed: "jellyfin.example.com", folder: folder)
    await model.next()
    model.username = "alex "
    model.password = "pw"
    await model.submitCredentials()
    #expect(
        model.error
            == "This account can’t sign in right now. It may be locked, or not allowed from here. Ask the person who runs the server."
    )
    let sent = try JSONDecoder().decode([String: String].self, from: transport.requests.last?.httpBody ?? Data())
    #expect(sent["Username"] == "alex")
    // A field writes back what it holds: the reason stays until somebody types.
    let (name, password) = (model.username, model.password)
    (model.username, model.password) = (name, password)
    #expect(model.error != nil)
    model.password = "pw2"
    #expect(model.error == nil)
}

/// Add User and Sign In Again open on Sign In at once, with no address page behind it. The server is asked meanwhile
/// who it is: nothing typed goes to another machine at its address, and Sign In asks again once it is back.
@MainActor @Test func signInOnAServerAlreadyHereOpensThereAtOnce() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let moved = Locked(true)
    let transport = FakeTransport { request in
        if moved.value, request.url?.path == "/System/Info/Public" {
            return (200, Data(#"{"Id":"s9","ServerName":"Someone Else","Version":"12.4.0"}"#.utf8))
        }
        return standardRoutes[request.url?.path ?? ""] ?? (404, Data())
    }
    let gate = GatedTransport(transport)
    let app = makeApp(gate, folder: folder)
    let known = Account(serverID: "s1", serverName: "Example", baseURL: found.address, userID: "u1", userName: "alex", primaryImageTag: nil)
    let model = app.session.makeFirstRun(from: .username, openSignInPage: { SystemSignInPage($0) }, finish: {})
    model.signIn(to: known, as: "alex")
    #expect(model.path == [.username] && !model.canGoBack && model.username == "alex" && model.serverLabel == "192.168.1.20:8096")

    gate.hold { _ in true }
    let asking = Task { await model.checkServer() }
    await gate.untilHeld()
    #expect(model.addressState == .checking && !model.canSubmitCredentials)
    gate.open()
    await asking.value
    #expect(model.path == [.username] && model.refusal == "That address reaches a different server.")
    model.password = "pw"
    await model.submitCredentials()
    #expect(!transport.requests.contains { $0.url?.path == "/Users/AuthenticateByName" } && model.step == .username)

    moved.value = false
    await model.submitCredentials()
    #expect(model.step == .signedIn && model.publicUsers.map(\.name) == ["alex", "sam"] && model.quickConnectAvailable)
}

/// Jellyfin forgets a code after ten minutes, and a proxy can fail one poll: the page shows the next code and goes on.
@MainActor @Test func anExpiredCodeIsReplaced() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let asked = Locked(0)
    let polls = Locked(0)
    let transport = FakeTransport { request in
        switch request.url?.path {
        case "/QuickConnect/Initiate":
            asked.value += 1
            let code =
                asked.value == 1
                ? #"{"Secret":"S1","Code":"123456","Authenticated":false}"#
                : #"{"Secret":"S2","Code":"654321","Authenticated":false}"#
            return (200, Data(code.utf8))
        case "/QuickConnect/Connect":
            polls.value += 1
            if polls.value == 1 { return (502, Data()) }
            guard request.url?.query() == "secret=S2" else { return (404, Data()) }
            return (200, Fixture.data("quickconnect-state.json"))
        case "/Users/AuthenticateWithQuickConnect": return (200, Fixture.data("auth.json"))
        default: return standardRoutes[request.url?.path ?? ""] ?? (404, Data())
        }
    }
    let model = try await addressStep(transport, typed: "jellyfin.example.com", folder: folder)
    await model.next()
    await model.startQuickConnect()
    #expect(model.quickConnectCode == "654321" && model.error == nil && model.step == .signedIn)
}

/// A server whose sign-in answer names another server's ID would overwrite that server's saved account.
@MainActor @Test func signInClaimingAnotherServerIsRefused() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var routes = standardRoutes
    let auth = String(decoding: Fixture.data("auth.json"), as: UTF8.self).replacingOccurrences(of: "\"s1\"", with: "\"s9\"")
    routes["/Users/AuthenticateByName"] = (200, Data(auth.utf8))
    let app = makeApp(server(routes), folder: folder)
    await app.start()
    let model = try #require(app.firstRun)
    model.go(to: .enterAddress)
    model.address = "jellyfin.example.com"
    await model.next()
    model.username = "alex"
    await model.next()
    model.password = "pw"
    await model.next()
    #expect(model.step == .password && model.error == "This server’s sign-in didn’t match the server you chose.")
    #expect(await app.accounts.accounts().isEmpty)
}

/// A server picked from this network is saved with its LAN address; Signed In offers the one for away from home,
/// checked to be the same server, kept beside the first, with no second sign-in.
@MainActor @Test func awayAddressAfterLocalSignIn() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let lan = DiscoveredServer(id: "s1", name: "Example", address: URL(string: "http://192.168.1.20:8096")!)
    let transport = FakeTransport { request in
        if request.url?.host() == "away.example.ts.net", request.url?.scheme == "https" {
            throw JellyfinError.unreachable
        }
        return standardRoutes[request.url?.path ?? ""] ?? (404, Data())
    }
    let app = makeApp(transport, discovered: [lan], folder: folder)
    await app.start()
    let model = try #require(app.firstRun)
    model.go(to: .chooseServer)
    await model.runDiscovery(rounds: 1)
    model.selectedServer = lan
    await model.next()
    model.username = "alex"
    await model.next()
    model.password = "pw"
    await model.next()
    #expect(model.step == .signedIn && model.needsAwayAddress)
    // A stack puts Signed In on top of the pages that led to it, and never goes back to its first page in between.
    let pages: [FirstRunModel.Step] = [.welcome, .chooseServer, .username, .password, .signedIn]
    #expect(model.path == [.signedIn] && model.shownPath == pages)
    model.addAwayAddress()
    #expect(model.step == .awayAddress && model.address.isEmpty && model.shownPath == pages + [.awayAddress])
    model.address = "ftp://away.example.ts.net"
    await model.next()
    #expect(model.addressState == .failed(JellyfinError.invalidAddress.message))
    model.address = "https://away.example.ts.net"
    await model.next()
    #expect(model.step == .awayAddress)
    model.address = "away.example.ts.net"
    await model.next()
    #expect(model.step == .signedIn && !model.needsAwayAddress && model.shownPath == pages)
    let addresses = await app.accounts.accounts().first?.addresses.map(\.absoluteString)
    #expect(addresses == ["http://192.168.1.20:8096", "http://away.example.ts.net:8096"])
    let attempts = transport.requests.filter { $0.url?.host() == "away.example.ts.net" }
    // The last is the accounts read again with the address kept: every address a server has is asked which answers.
    #expect(attempts.compactMap { $0.url?.scheme }.prefix(1) == ["https"] && attempts.last?.url?.port == 8096)
    #expect(attempts.count { $0.url?.scheme == "https" } == 2 && attempts.count { $0.url?.port == 8096 } == 2)
    #expect(transport.requests.filter { $0.url?.path == "/Users/AuthenticateByName" }.count == 1)
}

@MainActor @Test func awayAddressMustBeTheSameServer() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let lan = DiscoveredServer(id: "s1", name: "Example", address: URL(string: "http://192.168.1.20:8096")!)
    let other = String(decoding: Fixture.data("public-info.json"), as: UTF8.self).replacingOccurrences(of: "\"s1\"", with: "\"s2\"")
    let transport = FakeTransport { request in
        if request.url?.host() == "other.example.com" { return (200, Data(other.utf8)) }
        return standardRoutes[request.url?.path ?? ""] ?? (404, Data())
    }
    let app = makeApp(transport, discovered: [lan], folder: folder)
    await app.start()
    let model = try #require(app.firstRun)
    model.go(to: .chooseServer)
    await model.runDiscovery(rounds: 1)
    model.selectedServer = lan
    await model.next()
    model.username = "alex"
    await model.next()
    model.password = "pw"
    await model.next()
    model.addAwayAddress()
    model.address = "other.example.com"
    await model.next()
    #expect(model.step == .awayAddress && model.addressState == .failed("That address reaches a different server."))
}

/// "192.168.1.20:8096" typed with no scheme: https doesn't connect, so http is tried before saying no server is there.
@MainActor @Test func addressWithoutSchemeTriesHTTP() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = FakeTransport { request in
        if request.url?.scheme == "https" { throw JellyfinError.unreachable }
        return standardRoutes[request.url?.path ?? ""] ?? (404, Data())
    }
    let app = makeApp(transport, folder: folder)
    await app.start()
    let model = try #require(app.firstRun)
    model.go(to: .enterAddress)
    model.address = "192.168.1.20:8096"
    await model.next()
    #expect(model.step == .username && model.serverURL?.absoluteString == "http://192.168.1.20:8096")
    // A scheme typed is a scheme meant.
    model.back()
    model.address = "https://192.168.1.20:8096"
    await model.next()
    #expect(model.step == .enterAddress)
}

