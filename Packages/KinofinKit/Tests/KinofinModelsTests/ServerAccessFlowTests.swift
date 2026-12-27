import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit
@testable import KinofinModels

private let header = ServerHeader(name: "CF-Access-Client-Id", value: "9f2c-a-long-secret")

/// A small Jellyfin with a certificate no authority signed, and its login proxy in front when it `needs` a header.
/// `instead`: what answers in its place for now.
@MainActor private func jellyfin(
    _ identity: SecureStubServer.Identity = .one, needs header: ServerHeader? = nil,
    instead: @escaping @Sendable () -> SecureStubServer.Answer? = { nil }
) async throws -> SecureStubServer {
    try await SecureStubServer(identity, needs: header) { request in
        if let other = instead() { return other }
        let path = request.path.split(separator: "?").first.map(String.init) ?? ""
        guard let (_, body) = standardRoutes[path] else { return .status("404 Not Found") }
        return .status(
            "200 OK", headers: ["Content-Type": "application/json"], body: String(decoding: body, as: UTF8.self))
    }
}

@MainActor private struct Phone {
    let folder: URL
    let keychain: FakeKeychain
    let accounts: AccountStore
    let session: SignedInAccounts

    /// Kinofin as it starts: with the files and the Keychain of the last run, when they are given.
    init(
        folder: URL? = nil, keychain: FakeKeychain = FakeKeychain(),
        transport: any HTTPTransport = URLSessionTransport(timeout: 5)
    ) throws {
        self.folder = try folder ?? scratchFolder()
        self.keychain = keychain
        accounts = AccountStore(
            file: self.folder.appending(path: "accounts.json"),
            credentials: CredentialStore(keychain: keychain, service: "t"))
        session = SignedInAccounts(
            accounts: accounts, identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), transport: transport,
            prefs: Preferences(defaults: testDefaults(suiteName: "server-access-\(UUID().uuidString)")!), discover: nil,
            sleep: { _ in await Task.yield() })
    }

    func firstRun(typed: String) -> FirstRunModel {
        let model = session.makeFirstRun(from: .enterAddress, openSignInPage: { SystemSignInPage($0) }, finish: {})
        model.address = typed
        return model
    }

    var file: String { (try? String(contentsOf: folder.appending(path: "accounts.json"), encoding: .utf8)) ?? "" }

    /// Signed in to it before today: its one address, and nothing more to say about it.
    func add(_ url: URL, id: String = "s1", name: String = "Bristol") async {
        await accounts.add(
            Account(
                serverID: id, serverName: name, baseURL: url, userID: "u1", userName: "alex", primaryImageTag: nil),
            token: "T1")
    }

    /// The checks an app in front runs, without their wait for the next one.
    func checked() async -> ServerHealth {
        await session.start()
        let health = ServerHealth(accounts: session, sleep: { _ in try await Task.sleep(for: .seconds(600)) })
        health.replaceServers(session.servers)
        health.setForeground(true)
        await health.check()
        return health
    }

    func row(_ health: ServerHealth) throws -> SettingsServerPresentation {
        try #require(
            SettingsServerPresentation.rows(
                accounts: session.savedAccounts, disconnected: health.down, trouble: health.trouble
            ).first)
    }
}

/// What somebody who is asked who they are may see, and no more.
private func asksOnlyWho(_ requests: some Sequence<SecureStubServer.Request>) -> Bool {
    requests.allSatisfy {
        $0.path == "/System/Info/Public" && $0.value("Authorization")?.contains("Token") != true
            && $0.value(header.name) == nil
    }
}

@MainActor private func failure(_ model: FirstRunModel) -> String? {
    if case .failed(let words) = model.addressState { words } else { nil }
}

@MainActor private func signIn(_ model: FirstRunModel) async {
    model.username = "alex"
    await model.next()
    model.password = "secret"
    await model.next()
}

/// Signing in behind a login proxy, to a server with a certificate of its own: what is asked, in which order, and what is
/// kept of it.
@MainActor @Suite struct ServerAccessFlowTests {
    @Test func aServerBehindBothIsSignedInToAndRemembered() async throws {
        let server = try await jellyfin(needs: header)
        let phone = try Phone()
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        let model = phone.firstRun(typed: server.url.absoluteString)

        // The certificate first: nothing is sent before it is trusted.
        await model.next()
        #expect(
            failure(model) == ServerAccessWords.untrustedAddress && !model.needsHeaders && server.requests.isEmpty)
        var asked = try #require(model.question)
        #expect(asked.certificate.name == "one.example" && asked.url == server.url)
        // Cancel, and Continue asks again.
        model.question = nil
        await model.next()
        asked = try #require(model.question)
        await model.trust(asked)

        // Now the proxy answers. The form comes only here, and nothing was sent along before it.
        #expect(failure(model) == ServerAccessWords.mayNeedHeaders && model.needsHeaders && model.question == nil)
        #expect(!server.requests.isEmpty && server.requests.allSatisfy { $0.value(header.name) == nil })
        #expect(model.headerAddresses == [server.url])

        model.headers.rows[0].name = header.name
        #expect(!model.canContinue)
        model.headers.rows[0].value = "wrong"
        #expect(model.canContinue)
        await model.next()
        #expect(failure(model) == ServerAccessWords.headersRefused && model.needsHeaders)

        model.headers.rows[0].value = " \(header.value)\n"
        await model.next()
        #expect(model.step == .username && server.requests.last?.value(header.name) == header.value)
        // The proxy has let Kinofin in: the pages for the name and the password are what they are for everybody.
        #expect(!model.needsHeaders)
        await signIn(model)
        #expect(model.step == .signedIn && phone.session.servers.map(\.id) == ["s1"])

        // The value is in the Keychain and nowhere else; the certificate's fingerprint is no secret.
        #expect(phone.file.contains(SecureStubServer.Identity.one.fingerprint))
        #expect(!phone.file.contains(header.value) && !phone.file.contains(header.name))
        #expect(String(decoding: phone.keychain.items["t|headers s1"] ?? Data(), as: UTF8.self).contains(header.value))

        // Kinofin quit and opened again: it knows both before it asks anything.
        ServerAccess.setHeaders([], at: server.url)
        ServerAccess.trust(nil, at: server.url)
        let again = try Phone(folder: phone.folder, keychain: phone.keychain)
        #expect(ServerAccess.trusted(at: server.url) == SecureStubServer.Identity.one.fingerprint)
        await again.session.start()
        let client = try #require(again.session.servers.first?.client)
        #expect(client.token != nil)
        #expect(try await client.publicInfo().id == "s1" && server.requests.last?.value(header.name) == header.value)
    }

    /// The request that ends the session still has to pass the proxy; then nothing is left of either.
    @Test func signingOutForgetsBoth() async throws {
        let server = try await jellyfin(needs: header)
        let phone = try Phone()
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        ServerAccess.trust(SecureStubServer.Identity.one.fingerprint, at: server.url)
        ServerAccess.setHeaders([header], at: server.url)
        let model = phone.firstRun(typed: server.url.absoluteString)
        await model.next()
        await signIn(model)
        #expect(phone.keychain.items["t|headers s1"] != nil)

        await phone.session.signOut(phone.session.savedAccounts)
        await waitUntil { !ServerAccess.isGuarded(server.url) }
        #expect(!ServerAccess.isGuarded(server.url) && phone.keychain.items.isEmpty)
        let last = try #require(server.requests.last { $0.path == "/Sessions/Logout" })
        #expect(last.value(header.name) == header.value)
    }

    /// The Mac's Details holds the account it was opened with, and headers typed there came after.
    @Test func signingOutWithAnAccountFromBeforeForgetsTheHeadersToo() async throws {
        let url = URL(string: "https://before.example.com")!
        let phone = try Phone(transport: server(standardRoutes))
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        await phone.add(url)
        await phone.session.start()
        let before = phone.session.savedAccounts
        #expect(await phone.session.setHeaders([header], server: "s1") == nil)
        #expect(phone.keychain.items.count == 2)
        await phone.session.signOut(before)
        #expect(phone.keychain.items.isEmpty)
        await waitUntil { !ServerAccess.isGuarded(url) }
    }

    /// An account's key is two names a server gives itself: none may be the key of another server's headers.
    @Test func noServerCanNameItselfIntoAnothersHeaders() async throws {
        let phone = try Phone()
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        let url = URL(string: "https://named.example.com")!
        await phone.add(url)
        _ = await phone.accounts.setHeaders([header], forServer: "s1")
        defer { ServerAccess.setHeaders([], at: url) }
        let held = phone.keychain.items
        await phone.accounts.add(
            Account(
                serverID: "headers", serverName: "Leeds", baseURL: URL(string: "https://leeds.example.com")!,
                userID: "s1", userName: "alex", primaryImageTag: nil), token: "T2")
        #expect(held.count == 2 && held.allSatisfy { phone.keychain.items[$0.key] == $0.value })
    }

    /// Trust said to a certificate that was the Wi-Fi's. Whoever shows it hasn't said who they are and gets no sign-in, not
    /// from a film opened before either, and it isn't kept.
    @Test func aCertificateTrustedByHandSaysNothingAboutWhoIsThere() async throws {
        let network = Locked(false)
        let server = try await jellyfin(instead: {
            guard network.value else { return nil }
            return .status("200 OK", headers: ["Content-Type": "text/html"], body: "<html>Room number?</html>")
        })
        ServerAccess.trust(SecureStubServer.Identity.one.fingerprint, at: server.url)
        let phone = try Phone()
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        await phone.add(server.url)
        let health = await phone.checked()
        defer { health.setForeground(false) }
        // The film's: its reports go through this client, its pieces through the relay.
        let client = try #require(phone.session.servers.first?.client)
        let relay = try #require(client.makeRelay())
        let piece = try #require(await relay.route()).appending(path: "Videos/i1/stream")
        #expect(client.token == "T1")

        network.value = true
        server.stop()
        try await server.start(.two)
        await health.check()
        #expect(phone.session.servers.first?.client.token == nil)
        let before = server.requests.count
        await phone.session.trust(try #require(phone.session.question(server: "s1")), server: "s1")
        #expect(phone.session.servers.first?.client.token == nil && phone.session.unverified == ["s1"])
        await #expect(throws: JellyfinError.unreachable) { try await client.publicUsers() }
        await #expect(throws: URLError.self) { try await URLSession.shared.data(from: piece) }
        #expect(server.requests.count > before && asksOnlyWho(server.requests.dropFirst(before)))
        // No proxy is there either, and none is spoken of.
        #expect(try phone.row(health).status == .notReachable)
        #expect(!phone.file.contains(SecureStubServer.Identity.two.fingerprint))

        // Signed in to that Wi-Fi: the server shows the certificate it always had, and nobody is asked about it.
        network.value = false
        server.stop()
        try await server.start(.one)
        await health.check()
        #expect(try phone.row(health).status == .connected && phone.session.servers.first?.client.token == "T1")
        _ = try await client.publicUsers()
        await relay.stop()
    }

    /// The server's own, renewed, and trusted while Jellyfin is still starting: kept once Jellyfin has answered with it,
    /// and nobody is asked twice.
    @Test func aRenewedCertificateIsKeptOnceTheServerHasAnswered() async throws {
        let starting = Locked(false)
        let server = try await jellyfin(instead: { starting.value ? .status("503 Service Unavailable") : nil })
        ServerAccess.trust(SecureStubServer.Identity.one.fingerprint, at: server.url)
        let phone = try Phone()
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        await phone.add(server.url)
        let health = await phone.checked()
        defer { health.setForeground(false) }
        let client = try #require(phone.session.servers.first?.client)

        starting.value = true
        server.stop()
        try await server.start(.two)
        await health.check()
        await phone.session.trust(try #require(phone.session.question(server: "s1")), server: "s1")
        #expect(try phone.row(health).status == .notReachable)
        #expect(!phone.file.contains(SecureStubServer.Identity.two.fingerprint))
        starting.value = false
        await health.check()
        #expect(try phone.row(health).status == .connected)
        #expect(phone.file.contains(SecureStubServer.Identity.two.fingerprint))
        #expect(!phone.file.contains(SecureStubServer.Identity.one.fingerprint))
        // What was open goes on.
        _ = try await client.publicUsers()
        #expect(server.requests.last?.value("Authorization")?.contains("Token=\"T1\"") == true)
    }

    /// Trust pressed on a sheet while the server was answering with the certificate it had: that answer says nothing for
    /// the other one.
    @Test func anAnswerFromBeforeTheTrialKeepsNothing() async throws {
        let url = URL(string: "https://meanwhile.example.com")!
        let phone = try Phone(
            transport: FakeTransport { _ in
                ServerAccess.tryOut("cd34", at: url)
                return standardRoutes["/System/Info/Public"]!
            })
        defer {
            ServerAccess.tryOut(nil, at: url)
            try? FileManager.default.removeItem(at: phone.folder)
        }
        await phone.add(url)
        await phone.session.start()
        #expect(await phone.session.checkAddress(server: "s1"))
        #expect(!phone.file.contains("cd34") && ServerAccess.trusted(at: url) == nil)
    }

    /// The server has a certificate by now that everybody trusts. The old one, whose key somebody may have, is trusted
    /// no more, at the next start either.
    @Test func aCertificateNobodyNeedsAnyMoreIsForgotten() async throws {
        let url = URL(string: "https://renewed.example.com")!
        let phone = try Phone(transport: server(standardRoutes))
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        ServerAccess.trust("ab12", at: url)
        defer { ServerAccess.trust(nil, at: url) }
        await phone.add(url)
        await phone.session.start()
        #expect(phone.file.contains("ab12"))
        // As a connection leaves it on which the system trusts what is shown (`ServerAccess.answer`).
        ServerAccess.trust(nil, at: url)
        #expect(await phone.session.checkAddress(server: "s1"))
        _ = try Phone(folder: phone.folder, keychain: phone.keychain)
        #expect(ServerAccess.trusted(at: url) == nil)
    }

    /// One address, and two ways there: at home the server shows the certificate it made for itself, away a proxy shows
    /// one that everybody trusts, with Jellyfin behind it or its own login page. Back home the first is asked about
    /// again. A stranger's there still says no more than that the server is out of reach.
    @Test(arguments: [false, true]) func backHomeItsOwnCertificateIsAskedAboutAgain(loginPage: Bool) async throws {
        let url = URL(string: "https://both-\(loginPage).example.com")!
        let own = ServerCertificate(name: "nas", expires: nil, fingerprint: "ab12")
        let shown = Locked<ServerCertificate?>(own)
        let transport = FakeTransport { request in
            guard let certificate = shown.value else {
                // As a connection leaves it on which the system trusts what is shown (`ServerAccess.answer`).
                ServerAccess.trust(nil, at: url)
                return loginPage ? (302, Data()) : standardRoutes[request.url?.path() ?? ""] ?? (404, Data())
            }
            guard ServerAccess.passing(at: url) == certificate.fingerprint else {
                ServerAccess.note(.certificate(certificate), at: url)
                throw JellyfinError.untrustedCertificate
            }
            return standardRoutes[request.url?.path() ?? ""] ?? (404, Data())
        }
        ServerAccess.trust(own.fingerprint, at: url)
        defer { ServerAccess.trust(nil, at: url) }
        let phone = try Phone(transport: transport)
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        await phone.add(url)
        let health = await phone.checked()
        defer { health.setForeground(false) }
        /// What the row and Sign In say of it, and whether they ask.
        func said() async throws -> (row: ConnectionState, asks: Bool) {
            await health.check()
            let sheet = phone.session.makeFirstRun(
                from: .username, openSignInPage: { SystemSignInPage($0) }, finish: {})
            sheet.signIn(to: phone.session.savedAccounts[0])
            await sheet.checkServer()
            let question = phone.session.question(server: "s1")
            #expect(sheet.question == question && (question == nil || question?.certificate == shown.value))
            return (try phone.row(health).status, question != nil)
        }
        #expect(try await said() == (.connected, false))

        shown.value = nil
        #expect(try await said() == (loginPage ? .notReachable : .connected, false))
        shown.value = own
        #expect(try await said() == (.untrustedCertificate, true))
        shown.value = ServerCertificate(name: "hotel", expires: nil, fingerprint: "cd34")
        #expect(try await said() == (.notReachable, false))

        shown.value = own
        await health.check()
        await phone.session.trust(try #require(phone.session.question(server: "s1")), server: "s1")
        #expect(try await said() == (.connected, false))
        _ = try Phone(folder: phone.folder, keychain: phone.keychain)
        #expect(ServerAccess.trusted(at: url) == own.fingerprint)
    }

    /// The sheet closed before anybody signed in: a certificate trusted and a header typed on it are gone with it.
    @Test func nothingStaysOfAServerNobodySignsInTo() async throws {
        let server = try await jellyfin(needs: header)
        let phone = try Phone()
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        var model: FirstRunModel? = phone.firstRun(typed: server.url.absoluteString)
        await model?.next()
        await model?.trust(try #require(model?.question))
        model?.headers.rows[0].name = header.name
        model?.headers.rows[0].value = header.value
        await model?.next()
        #expect(model?.step == .username && ServerAccess.isGuarded(server.url))
        model = nil
        #expect(!ServerAccess.isGuarded(server.url))
        // Opened again, it starts over: the certificate is asked about once more.
        let again = phone.firstRun(typed: server.url.absoluteString)
        await again.next()
        #expect(again.question != nil && !again.needsHeaders)
    }

    /// A typing mistake never sends the secret to a stranger: another address starts without it, and the form goes until
    /// something there asks for it too.
    @Test func anotherAddressIsAskedWithoutTheHeaders() async throws {
        let server = try await jellyfin(needs: header)
        let stranger = try await jellyfin(.two, needs: header)
        ServerAccess.trust(SecureStubServer.Identity.one.fingerprint, at: server.url)
        ServerAccess.trust(SecureStubServer.Identity.two.fingerprint, at: stranger.url)
        let phone = try Phone()
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        let model = phone.firstRun(typed: stranger.url.absoluteString)
        await model.next()
        model.headers.rows[0].name = header.name
        model.headers.rows[0].value = header.value

        model.address = server.url.absoluteString
        #expect(!model.needsHeaders && ServerAccess.headers(at: stranger.url).isEmpty)
        await model.next()
        #expect(model.needsHeaders && server.requests.allSatisfy { $0.value(header.name) == nil })
        // What was typed is still there, for one more Continue.
        await model.next()
        #expect(model.step == .username)
        #expect(stranger.requests.allSatisfy { $0.value(header.name) == nil })
    }

    /// Another address of a server that is here already. Its headers are the server's, so the form has them, without
    /// saying what they are, and one Continue sends them.
    @Test func anAwayAddressStartsWithTheServersHeaders() async throws {
        let home = try await jellyfin(needs: header)
        let away = try await jellyfin(.two, needs: header)
        ServerAccess.trust(SecureStubServer.Identity.one.fingerprint, at: home.url)
        ServerAccess.setHeaders([header], at: home.url)
        let phone = try Phone()
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        let first = phone.firstRun(typed: home.url.absoluteString)
        await first.next()
        await signIn(first)

        let model = phone.session.makeFirstRun(from: .signedIn, openSignInPage: { SystemSignInPage($0) }, finish: {})
        model.addAwayAddress(for: try #require(phone.session.savedAccounts.first))
        model.address = away.url.absoluteString
        await model.next()
        await model.trust(try #require(model.question))
        #expect(model.needsHeaders && away.requests.allSatisfy { $0.value(header.name) == nil })
        #expect(model.headers.rows.map(\.name) == [header.name] && model.headers.rows.map(\.value) == [""])
        #expect(model.headers.rows[0].placeholder == "Saved" && model.headerAddresses == [home.url, away.url])
        await model.next()
        #expect(model.awayAdded && phone.session.savedAccounts.first?.addresses == [home.url, away.url])
        #expect(ServerAccess.trusted(at: away.url) == SecureStubServer.Identity.two.fingerprint)

        // Taken away again, that address keeps neither; the server's own stay.
        await phone.session.removeAddress(away.url, fromServer: "s1")
        #expect(!ServerAccess.isGuarded(away.url) && ServerAccess.headers(at: home.url) == [header])
        #expect(!phone.file.contains(SecureStubServer.Identity.two.fingerprint))
    }

    /// Authelia sends whoever brings nothing to its sign-in page, and says 407 to a wrong name or password.
    @Test func aWrongPasswordAtTheProxyIsSaid() async throws {
        let right = ServerHeader(name: "Proxy-Authorization", value: "Basic YWxleDpyaWdodA==")
        let server = try await SecureStubServer { request in
            switch request.value(right.name) {
            case right.value:
                .status(
                    "200 OK", headers: ["Content-Type": "application/json"],
                    body: String(decoding: standardRoutes["/System/Info/Public"]!.1, as: UTF8.self))
            case nil: .status("302 Found", headers: ["Location": "https://login.example/"])
            default: .status("407 Proxy Authentication Required", headers: ["Proxy-Authenticate": "Basic"])
            }
        }
        ServerAccess.trust(SecureStubServer.Identity.one.fingerprint, at: server.url)
        let phone = try Phone()
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        let model = phone.firstRun(typed: server.url.absoluteString)
        await model.next()
        #expect(model.needsHeaders && failure(model) == ServerAccessWords.mayNeedHeaders)
        model.headers.rows[0].name = right.name
        model.headers.rows[0].value = "Basic d3Jvbmc="
        await model.next()
        #expect(model.needsHeaders && failure(model) == ServerAccessWords.headersRefused)
        model.headers.rows[0].value = right.value
        await model.next()
        #expect(model.step == .username)
    }

    /// An answer that isn't Jellyfin's, over plain http or from a proxy that says to come back later: no form.
    @Test func theFormComesOnlyWhereItHelps() async throws {
        func model(_ typed: String, _ status: Int) async throws -> FirstRunModel {
            let phone = try Phone(transport: FakeTransport { _ in (status, Data()) })
            defer { try? FileManager.default.removeItem(at: phone.folder) }
            let model = phone.firstRun(typed: typed)
            await model.next()
            return model
        }
        for status in [302, 401, 403, 407] {
            let blocked = try await model("https://bristol.example.net", status)
            #expect(blocked.needsHeaders && failure(blocked) == ServerAccessWords.mayNeedHeaders)
            let plain = try await model("http://bristol.example.net", status)
            #expect(!plain.needsHeaders && failure(plain) == JellyfinError.notJellyfin.message)
        }
        #expect(try await !model("https://bristol.example.net", 502).needsHeaders)
        #expect(try await !model("https://bristol.example.net", 429).needsHeaders)
    }

    /// A mistyped address, or the path left out: another site's 404, one that has moved, or a page, as where Jellyfin
    /// sends the question on to its own. That gets today's sentence. With the form open, right headers aren't called
    /// refused either: the proxy took them.
    @Test(arguments: [404, 301, 200]) func aWrongAddressBringsNoForm(status: Int) async throws {
        let isBlocked = Locked(false)
        let transport = FakeTransport(headers: ["Content-Type": "text/html"]) { _ in
            (isBlocked.value ? 302 : status, Data())
        }
        let phone = try Phone(transport: transport)
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        let model = phone.firstRun(typed: "https://mistyped-\(status).example.net")
        await model.next()
        #expect(!model.needsHeaders && failure(model) == "No Jellyfin server at this address.")
        isBlocked.value = true
        await model.next()
        #expect(model.needsHeaders && failure(model) == ServerAccessWords.mayNeedHeaders)
        isBlocked.value = false
        model.headers.rows[0].name = header.name
        model.headers.rows[0].value = header.value
        await model.next()
        #expect(model.needsHeaders && failure(model) == "No Jellyfin server at this address.")
    }

    /// The list of servers found has no address to put the form under: it comes up on the address page, with the one the
    /// server named. The certificate trusted on the list isn't asked about again there.
    @Test func aFoundServerBehindBothIsSignedInTo() async throws {
        let server = try await jellyfin(needs: header)
        let phone = try Phone()
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        let model = phone.session.makeFirstRun(
            from: .chooseServer, openSignInPage: { SystemSignInPage($0) }, finish: {})
        let bristol = DiscoveredServer(id: "s1", name: "Bristol", address: server.url)
        model.selectedServer = bristol
        await model.next()
        #expect(model.step == .chooseServer && failure(model) == ServerAccessWords.untrustedAddress)
        await model.trust(try #require(model.question))
        #expect(model.path == [.chooseServer, .enterAddress] && model.address == server.url.absoluteString)
        #expect(failure(model) == ServerAccessWords.mayNeedHeaders && model.needsHeaders)
        #expect(model.headerAddresses == [server.url])

        // Back on the list, nothing is left of it, and the same server is asked from the start.
        model.back()
        #expect(model.refusal == nil && !model.needsHeaders)
        model.selectedServer = bristol
        await model.next()
        await model.trust(try #require(model.question))
        (model.headers.rows[0].name, model.headers.rows[0].value) = (header.name, header.value)
        await model.next()
        #expect(model.step == .username && model.serverURL == server.url)
        await signIn(model)
        #expect(model.step == .signedIn && phone.session.savedAccounts.first?.headers == [header])
    }

    /// Welcome's only button was grey, with nothing on the page to say why.
    @Test func aHeaderHalfTypedHoldsBackItsOwnPageOnly() async throws {
        let phone = try Phone(transport: FakeTransport { _ in (302, Data()) })
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        let model = phone.session.makeFirstRun(from: .welcome, openSignInPage: { SystemSignInPage($0) }, finish: {})
        await model.next()
        model.address = "https://half.example.net"
        await model.next()
        model.headers.rows[0].name = header.name
        #expect(model.step == .enterAddress && model.needsHeaders && !model.canContinue)
        model.back()
        #expect(model.step == .welcome && model.canContinue)
        await model.next()
        #expect(model.needsHeaders && model.headers.rows[0].name == header.name)
    }

    /// Only a home address typed: what a box shows at 443 may be its own page. A Jellyfin that is there and only busy
    /// says more than its certificate, and another page at port 80 says less.
    @Test func aBoxsCertificateIsAskedAboutOnlyWhereItMayBeJellyfins() async throws {
        let shown = ServerCertificate(name: "nas", expires: nil, fingerprint: "d2bb")
        func model(jellyfin: Int?) async throws -> FirstRunModel {
            let transport = FakeTransport { request in
                if request.url?.scheme == "https" {
                    ServerAccess.note(.certificate(shown), at: request.url)
                    throw JellyfinError.untrustedCertificate
                }
                guard request.url?.port == 8096 else { return (404, Data()) }
                guard let jellyfin else { throw JellyfinError.unreachable }
                return (jellyfin, Data())
            }
            let phone = try Phone(transport: transport)
            defer { try? FileManager.default.removeItem(at: phone.folder) }
            let model = phone.firstRun(typed: "192.168.77.5")
            await model.next()
            return model
        }
        let busy = try await model(jellyfin: 503)
        #expect(
            busy.question == nil
                && failure(busy)
                    == "The server is there, but Jellyfin isn’t answering. Check that it’s running, then try again."
        )
        let silent = try await model(jellyfin: nil)
        #expect(silent.question?.url.absoluteString == "https://192.168.77.5")
    }

    /// Jellyfin's Require HTTPS sends its plain port on to 8920. The certificate shown there is the one to ask about.
    @Test func anAddressSentOnToHTTPSAsksAboutTheCertificateThere() async throws {
        let secure = URL(string: "https://192.168.77.6:8920")!
        let shown = ServerCertificate(name: "jellyfin", expires: nil, fingerprint: "d2bb")
        let transport = FakeTransport(headers: ["Location": "\(secure)/System/Info/Public"]) { request in
            guard request.url?.scheme == "https" else { return (302, Data()) }
            guard request.url?.port == 8920 else { throw JellyfinError.unreachable }
            guard ServerAccess.passing(at: secure) == shown.fingerprint else {
                ServerAccess.note(.certificate(shown), at: secure)
                throw JellyfinError.untrustedCertificate
            }
            return standardRoutes[request.url?.path() ?? ""] ?? (404, Data())
        }
        let phone = try Phone(transport: transport)
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        let model = phone.firstRun(typed: "192.168.77.6")
        await model.next()
        let question = try #require(model.question)
        #expect(question.url == secure && !question.again)
        await model.trust(question)
        #expect(model.step == .username && model.serverURL == secure)
    }
}

/// After signing in: what the server's row says when the proxy or the certificate changed, and what helps.
@MainActor @Suite struct ServerTroubleTests {
    /// Signed in, with the checks an app in front runs.
    private func signedIn(
        to server: SecureStubServer, checksAfter wait: Duration = .milliseconds(10)
    ) async throws -> (phone: Phone, health: ServerHealth) {
        ServerAccess.trust(SecureStubServer.Identity.one.fingerprint, at: server.url)
        ServerAccess.setHeaders([header], at: server.url)
        let phone = try Phone()
        let model = phone.firstRun(typed: server.url.absoluteString)
        await model.next()
        await signIn(model)
        // Its quiet check of the servers that are down, every 30 seconds, comes at once here.
        let health = ServerHealth(accounts: phone.session, sleep: { _ in try await Task.sleep(for: wait) })
        health.replaceServers(phone.session.servers)
        health.setForeground(true)
        await health.check()
        return (phone, health)
    }

    private func row(_ phone: Phone, _ health: ServerHealth) throws -> SettingsServerPresentation {
        try #require(
            SettingsServerPresentation.rows(
                accounts: phone.session.savedAccounts, disconnected: health.down, trouble: health.trouble
            ).first)
    }

    @Test func aChangedCertificateIsRefusedUntilItIsReviewed() async throws {
        let server = try await jellyfin(needs: header)
        let (phone, health) = try await signedIn(to: server)
        defer {
            health.setForeground(false)
            try? FileManager.default.removeItem(at: phone.folder)
        }
        #expect(try row(phone, health).status == .connected)
        #expect(try row(phone, health).headers == 1)

        let before = server.requests.count
        server.stop()
        try await server.start(.two)
        await health.check()
        #expect(server.requests.count == before)
        let question = try #require(phone.session.question(server: "s1"))
        #expect(question.again && question.certificate.name == "two.example")
        #expect(health.down == ["s1"] && health.trouble == ["s1": .certificate(question.certificate)])
        #expect(try row(phone, health).status == .untrustedCertificate)
        let home = HomeModel(cache: HomeCache(file: phone.folder.appending(path: "home.json")), health: health)
        await home.replaceServers(phone.session.servers)
        let (page, name) = (home.blankPage(), phone.session.servers[0].name)
        #expect(page == .blocked(id: "s1", name: name, .untrustedCertificate))
        #expect(
            page.detail(device: "iPhone")
                == "Something else may be answering for \(name). If this Wi-Fi wants you to sign in, do that first.")
        #expect(home.blocked(in: "Can’t reach \(name)") == "s1" && home.action(for: "s1") == "Review Certificate…")
        // Add User asks the same: it was fine before.
        let sheet = phone.session.makeFirstRun(
            from: .username, newPerson: true, openSignInPage: { SystemSignInPage($0) }, finish: {})
        sheet.signIn(to: phone.session.savedAccounts[0])
        await sheet.checkServer()
        #expect(sheet.question == question)

        await phone.session.trust(question, server: "s1")
        await health.check()
        #expect(try row(phone, health).status == .connected && health.trouble.isEmpty)
        #expect(phone.file.contains(SecureStubServer.Identity.two.fingerprint))
        #expect(!phone.file.contains(SecureStubServer.Identity.one.fingerprint))
    }

    /// Both changed at once. The certificate is only tried out until the server answers, and meanwhile the row still leads
    /// to the headers.
    @Test func aNewCertificateAndNewHeadersCanBothBePutRight() async throws {
        let refusing = Locked(false)
        let server = try await jellyfin(
            needs: header, instead: { refusing.value ? .status("401 Unauthorized") : nil })
        let (phone, health) = try await signedIn(to: server)
        defer {
            health.setForeground(false)
            try? FileManager.default.removeItem(at: phone.folder)
        }
        refusing.value = true
        server.stop()
        try await server.start(.two)
        await health.check()
        await phone.session.trust(try #require(phone.session.question(server: "s1")), server: "s1")
        await health.check()
        #expect(try row(phone, health).status == .blocked)
        #expect(!phone.file.contains(SecureStubServer.Identity.two.fingerprint))

        refusing.value = false
        #expect(await phone.session.setHeaders([header], server: "s1") == nil)
        await health.check()
        #expect(try row(phone, health).status == .connected)
        #expect(phone.file.contains(SecureStubServer.Identity.two.fingerprint))
    }

    @Test func refusedHeadersAreSaidAndCanBeEdited() async throws {
        let server = try await jellyfin(needs: header)
        let (phone, health) = try await signedIn(to: server)
        defer {
            health.setForeground(false)
            try? FileManager.default.removeItem(at: phone.folder)
        }

        let wrong = await phone.session.setHeaders([ServerHeader(name: header.name, value: "old")], server: "s1")
        #expect(wrong == ServerAccessWords.headersRefused)
        await health.check()
        #expect(health.trouble == ["s1": .loginPage] && health.down == ["s1"])
        #expect(try row(phone, health).status == .blocked)
        #expect(try row(phone, health).status.action == "Edit Headers…")
        // Some proxies lock out whoever keeps sending the wrong ones: nothing asks again by itself.
        #expect(try await server.isLeftAlone(for: .milliseconds(10)))

        #expect(await phone.session.setHeaders([header], server: "s1") == nil)
        await health.check()
        #expect(try row(phone, health).status == .connected)
        // None left: the proxy blocks, but that was asked for.
        #expect(await phone.session.setHeaders([], server: "s1") == nil)
        #expect(phone.keychain.items["t|headers s1"] == nil)
    }

    @Test func aKeychainThatRefusesTheHeadersIsSaid() async throws {
        let server = try await jellyfin(needs: header)
        let (phone, health) = try await signedIn(to: server)
        defer {
            health.setForeground(false)
            try? FileManager.default.removeItem(at: phone.folder)
        }
        phone.keychain.addSucceeds = false
        #expect(await phone.session.setHeaders([header], server: "s1") == ServerAccessWords.headersNotSaved)
        // They work until Kinofin quits.
        #expect(ServerAccess.headers(at: server.url) == [header])
        #expect(try await phone.session.servers[0].client.publicInfo().id == "s1")
    }

    /// A login proxy may say 401, which from Jellyfin means that the sign-in has ended. Home, the pages and the button in
    /// Try Again's place all say what it is.
    @Test func aProxysRefusalIsNoEndedSignIn() async throws {
        let refusing = Locked(false)
        let server = try await SecureStubServer { request in
            if refusing.value { return .status("401 Unauthorized") }
            let path = request.path.split(separator: "?").first.map(String.init) ?? ""
            let body = standardRoutes[path]?.1 ?? Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8)
            return .status(
                "200 OK", headers: ["Content-Type": "application/json"], body: String(decoding: body, as: UTF8.self))
        }
        let (phone, health) = try await signedIn(to: server)
        defer {
            health.setForeground(false)
            try? FileManager.default.removeItem(at: phone.folder)
        }
        let home = HomeModel(cache: HomeCache(file: phone.folder.appending(path: "home.json")), health: health)
        await home.replaceServers(phone.session.servers)
        #expect(home.failingIDs.isEmpty)

        refusing.value = true
        await home.refresh(unlessFresh: false)
        let name = phone.session.servers[0].name
        #expect(home.signedOutIDs.isEmpty && home.unreachableIDs == ["s1"])
        #expect(home.blankPage() == .blocked(id: "s1", name: name, .blocked))
        #expect(home.blocked(in: "Can’t reach \(name)") == "s1" && home.action(for: "s1") == "Edit Headers…")
        #expect(home.blocked(in: "Seerr isn’t reachable.") == nil)
        #expect(await home.whyItCantPlay(on: ["s1"]) == "Can’t reach \(name). See Settings › Servers.")
    }

    /// Two such servers: the button is for the one its line names.
    @Test func aLineLeadsToItsOwnServer() async throws {
        let phone = try Phone(transport: FakeTransport { _ in (302, Data()) })
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        let urls = ["bristol", "leeds"].map { URL(string: "https://two-\($0).example.com")! }
        defer { for url in urls { ServerAccess.setHeaders([], at: url) } }
        for url in urls { ServerAccess.setHeaders([header], at: url) }
        await phone.add(urls[0])
        await phone.add(urls[1], id: "s2", name: "Leeds")
        let health = await phone.checked()
        defer { health.setForeground(false) }
        let home = HomeModel(cache: HomeCache(file: phone.folder.appending(path: "home.json")), health: health)
        await home.replaceServers(phone.session.servers)
        #expect(home.blocked(in: "Can’t reach Bristol") == "s1")
        #expect(home.blocked(in: "Can’t reach Leeds, so some titles may be missing.") == "s2")
    }

    /// A 403 for everything is Jellyfin's word on the account, out of its hours or away from its home network, or a login
    /// proxy's: what it answers for anybody tells the two apart. Neither is asked again before the next quiet check.
    @Test(arguments: [false, true]) func aRefusalOfEverythingIsTheAccountsOrTheProxys(proxy: Bool) async throws {
        let refusing = Locked(false)
        let server = try await SecureStubServer { request in
            let path = request.path.split(separator: "?").first.map(String.init) ?? ""
            if refusing.value, proxy || path != "/System/Info/Public" { return .status("403 Forbidden") }
            let body = standardRoutes[path]?.1 ?? Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8)
            return .status(
                "200 OK", headers: ["Content-Type": "application/json"], body: String(decoding: body, as: UTF8.self))
        }
        let (phone, health) = try await signedIn(to: server, checksAfter: .seconds(600))
        defer {
            health.setForeground(false)
            try? FileManager.default.removeItem(at: phone.folder)
        }
        let home = HomeModel(cache: HomeCache(file: phone.folder.appending(path: "home.json")), health: health)
        await home.replaceServers(phone.session.servers)

        refusing.value = true
        await home.refresh(unlessFresh: false)
        let name = phone.session.servers[0].name
        #expect(home.blankPage() == (proxy ? .blocked(id: "s1", name: name, .blocked) : .refused([name])))
        #expect(home.signedOutIDs.isEmpty && home.refusedIDs == (proxy ? [] : ["s1"]))
        // Again, as its quiet check has it: still no more than once.
        await home.refresh(unlessFresh: false)
        await health.check()
        #expect(try await server.isLeftAlone())
    }
}

/// Most servers need neither, and nothing about them may change.
@MainActor @Suite struct OrdinaryServerTests {
    @Test func anOrdinaryServerIsSignedInToAndKeptAsBefore() async throws {
        let transport = server(standardRoutes)
        let phone = try Phone(transport: transport)
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        let url = URL(string: "https://ordinary.example.com")!
        let model = phone.firstRun(typed: url.absoluteString)
        await model.next()
        await signIn(model)
        #expect(model.step == .signedIn && !model.needsHeaders && model.question == nil)
        // Three of the five go out together, in any order.
        #expect(
            transport.requests.compactMap { $0.url?.path() }.sorted() == [
                "/Branding/Configuration", "/QuickConnect/Enabled", "/System/Info/Public", "/Users/AuthenticateByName",
                "/Users/Public",
            ])

        // Its file has nothing new in it, and the Keychain holds the token and nothing else.
        #expect(!phone.file.contains("certificates") && !phone.file.contains("hasHeaders"))
        #expect(Array(phone.keychain.items.keys) == ["t|s1/u1"])
        // Every start reads one item for it, as before.
        let reads = phone.keychain.operations.filter { $0 == "read" }.count
        let again = try Phone(folder: phone.folder, keychain: phone.keychain, transport: transport)
        await again.session.load()
        #expect(phone.keychain.operations.filter { $0 == "read" }.count == reads + 1)

        // No relay and no delegate, and a request leaves as it was made.
        let client = try #require(again.session.servers.first?.client)
        #expect(!ServerAccess.isGuarded(url) && client.makeRelay() == nil)
        let session = PlaybackSession(
            prefs: Preferences(defaults: try #require(testDefaults(suiteName: "route-\(UUID())"))), sleep: { _ in })
        #expect(await session.route(to: client) == client.baseURL && session.relays.isEmpty)
        let request = URLRequest(url: url)
        #expect(ServerAccess.prepared(request) == request && ServerAccess.trustDelegate(for: request) == nil)
    }

    /// A hotel's Wi-Fi answers every https address with its own certificate and sign-in page. The server is out of
    /// reach, no more: nothing says that its certificate changed or leads to trusting the hotel's.
    @Test func onAHotelsNetworkItIsOnlyOutOfReach() async throws {
        let hotel = try await SecureStubServer(.two) { _ in
            .status("200 OK", headers: ["Content-Type": "text/html"], body: "<html>Room number?</html>")
        }
        let phone = try Phone()
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        await phone.add(hotel.url)
        let health = await phone.checked()
        defer { health.setForeground(false) }
        #expect(health.down == ["s1"] && health.trouble.isEmpty && phone.session.question(server: "s1") == nil)
        #expect(try phone.row(health).status == .notReachable)
        let home = HomeModel(cache: HomeCache(file: phone.folder.appending(path: "home.json")), health: health)
        await home.replaceServers(phone.session.servers)
        #expect(home.blankPage() == .unreachable(["Bristol"]) && home.blocked(in: "Can’t reach Bristol") == nil)

        // Sign In… and Add User there: no question either.
        let sheet = phone.session.makeFirstRun(
            from: .username, newPerson: true, openSignInPage: { SystemSignInPage($0) }, finish: {})
        sheet.signIn(to: phone.session.savedAccounts[0])
        await sheet.checkServer()
        #expect(sheet.question == nil && !sheet.needsHeaders)
        #expect(
            failure(sheet)
                == "Something else may be answering for Bristol. If this Wi-Fi wants you to sign in, do that first.")
        #expect(hotel.requests.isEmpty)
    }

    /// Added once more from there, it is asked about like any new address. Whoever says Trust reads that this isn't
    /// Jellyfin, and the sign-in the app has for that address stays here, with a request or with a picture.
    @Test func aCertificateOnlyTriedOutGetsNoSignIn() async throws {
        let hotel = try await SecureStubServer(.two) { _ in
            .status("200 OK", headers: ["Content-Type": "text/html"], body: "<html>Room number?</html>")
        }
        let phone = try Phone()
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        await phone.add(hotel.url)
        await phone.session.start()
        let client = try #require(phone.session.servers.first?.client)
        #expect(client.token == "T1")

        var model: FirstRunModel? = phone.firstRun(typed: hotel.url.absoluteString)
        await model?.next()
        let question = try #require(model?.question)
        await model?.trust(question)
        #expect(model.flatMap(failure) == "No Jellyfin server at this address." && model?.needsHeaders == false)
        await #expect(throws: JellyfinError.unreachable) { try await client.publicUsers() }
        var picture = URLRequest(url: hotel.url.appending(path: "Users/u1/Images/Primary"))
        picture.setValue(client.identity.authorization(token: client.token), forHTTPHeaderField: "Authorization")
        await #expect(throws: JellyfinError.unreachable) { try await URLSessionTransport().send(picture) }
        // For what is in use there nothing else has changed: a download doesn't start over, and films play as before.
        #expect(!ServerAccess.isGuarded(hotel.url) && client.makeRelay() == nil)
        #expect(!hotel.requests.isEmpty && asksOnlyWho(hotel.requests))
        model = nil
        #expect(ServerAccess.trustDelegate(for: URLRequest(url: hotel.url)) == nil)
    }

    /// Its certificate ran out. Sign In and Add User say what it is, as before, and nobody is asked to trust it.
    @Test func aCertificateThatRanOutIsNotTheWiFis() async throws {
        let ranOut = ServerCertificate(name: "bristol", expires: .now - 86_400, fingerprint: "d2bb")
        let phone = try Phone(
            transport: FakeTransport { request in
                ServerAccess.note(.certificate(ranOut), at: request.url)
                throw JellyfinError.untrustedCertificate
            })
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        await phone.add(URL(string: "https://ran-out.example.com")!)
        await phone.session.start()
        let sheet = phone.session.makeFirstRun(
            from: .username, newPerson: true, openSignInPage: { SystemSignInPage($0) }, finish: {})
        sheet.signIn(to: phone.session.savedAccounts[0])
        await sheet.checkServer()
        #expect(sheet.question == nil && phone.session.question(server: "s1") == nil)
        #expect(failure(sheet) == ServerAccessWords.untrustedAddress)
    }

    /// Its proxy turns a country or a VPN away, or shows its own page while Jellyfin is updated. There is no login page
    /// to get past, and no header would help.
    @Test(arguments: [302, 403, 200]) func anotherAnswerInItsPlaceIsNoLoginProxys(status: Int) async throws {
        let transport = FakeTransport(headers: ["Content-Type": "text/html"]) { _ in (status, Data()) }
        let phone = try Phone(transport: transport)
        defer { try? FileManager.default.removeItem(at: phone.folder) }
        await phone.add(URL(string: "https://ordinary-\(status).example.com")!)
        let health = await phone.checked()
        defer { health.setForeground(false) }
        #expect(health.down == ["s1"] && health.trouble.isEmpty)
        #expect(try phone.row(health).status == .notReachable)
    }
}

@Suite struct HeaderFormTests {
    private let cloudflare = [
        ServerHeader(name: "CF-Access-Client-Id", value: "12ab.access"),
        ServerHeader(name: "CF-Access-Client-Secret", value: "34cd"),
    ]

    @Test func aPastedLineFillsBothFields() {
        var form = HeaderForm()
        form.rows[0].name = "CF-Access-Client-Id: 12ab.access"
        #expect(form.headers == [ServerHeader(name: "CF-Access-Client-Id", value: "12ab.access")])
        // Cloudflare's two lines at once, as a field of one line gets them.
        for breaks in ["\n", "\r\n", " "] {
            form = HeaderForm()
            form.rows[0].name = "CF-Access-Client-Id: 12ab.access" + breaks + "CF-Access-Client-Secret: 34cd"
            #expect(
                form.headers == [
                    ServerHeader(name: "CF-Access-Client-Id", value: "12ab.access"),
                    ServerHeader(name: "CF-Access-Client-Secret", value: "34cd"),
                ])
        }
        // A value with a space in it is one value.
        form = HeaderForm()
        form.rows[0].name = "Proxy-Authorization: Basic YWxleDpwYXNz"
        #expect(form.headers == [ServerHeader(name: "Proxy-Authorization", value: "Basic YWxleDpwYXNz")])
        // In the other field, and for a name that is there already.
        for name in ["", "cf-access-client-id "] {
            form = HeaderForm()
            form.rows[0].name = name
            let row = form.rows[0].id
            let lines = "CF-Access-Client-Id: 12ab.access CF-Access-Client-Secret: 34cd"
            form[row].value = lines
            // Another row to the views, or the Mac's field went on showing all that was pasted. On its way out it sends
            // that once more.
            #expect(form.headers == cloudflare && !form.rows.contains { $0.id == row })
            form[row].value = lines
            #expect(form.headers == cloudflare)
            // The same lines pasted again.
            for i in 0..<2 {
                form.rows[i].value = lines
                #expect(form.headers == cloudflare)
                form.rows[i].name = lines
                #expect(form.headers == cloudflare)
            }
        }
        // One line in each field: the second is no value of the first.
        form = HeaderForm()
        form.rows[0].name = "CF-Access-Client-Id: 12ab.access"
        form.rows[0].value = "CF-Access-Client-Secret: 34cd"
        #expect(form.headers == cloudflare)
        // Behind, before or over what is there.
        form = HeaderForm()
        form.rows[0].name = "CF-Access-Client-Id: 12ab.access"
        form.rows[0].value += "CF-Access-Client-Secret: 34cd"
        #expect(form.headers == cloudflare)
        let lines = "CF-Access-Client-Id: 12ab.access CF-Access-Client-Secret: 34cd"
        for old in ["CF-Access-Client", "CF-Access-Client-Id"] {
            for text in [old + lines, lines + old, lines] {
                form = HeaderForm()
                form.rows[0].name = old
                form.rows[0].name = text
                #expect(form.headers.first == cloudflare[0] && form.headers.count == 2, "\(text)")
            }
        }
        for text in ["old" + lines, lines + "old", lines] {
            form = HeaderForm()
            form.rows[0].name = "CF-Access-Client-Id: old"
            form.rows[0].value = text
            #expect(form.headers == cloudflare, "\(text)")
        }
        // Typed by hand, all of it stays where the cursor is. No name has a colon, but a value may.
        form = HeaderForm()
        let typed = form.rows[0].id
        for letter in "X-Proxy:" { form.rows[0].name.append(letter) }
        for letter in "user: pass" { form.rows[0].value.append(letter) }
        #expect(form.headers == [ServerHeader(name: "X-Proxy", value: "user: pass")])
        #expect(form.rows.map(\.id) == [typed])
    }

    /// The token has ended, and Cloudflare gives two lines again. Beside the new ID the old secret was still sent.
    @Test func newLinesReplaceWhatIsSaved() {
        let old = cloudflare.map { ServerHeader(name: $0.name, value: "old") }
        let other = ServerHeader(name: "X-Proxy", value: "kept")
        let lines = "CF-Access-Client-Id: 12ab.access CF-Access-Client-Secret: 34cd"
        for row in 0..<2 {
            var form = HeaderForm(saved: old + [other])
            form.rows[row].name = lines
            #expect(form.headers.filter { $0 != other } == cloudflare && form.headers.contains(other))
            form = HeaderForm(saved: old + [other])
            form.rows[row].name += lines
            #expect(form.headers.filter { $0 != other } == cloudflare && form.headers.contains(other))
            form = HeaderForm(saved: old + [other])
            form.rows[row].value = lines
            #expect(form.headers.filter { $0 != other } == cloudflare && form.headers.contains(other))
        }
        // Into a row that is another header's: that one stays.
        for field in [\HeaderForm.Row.name, \.value] {
            var form = HeaderForm(saved: [other])
            form.rows[0][keyPath: field] += lines
            #expect(form.headers == [other] + cloudflare)
        }
        // One line alone: the other header stays as it is saved.
        var form = HeaderForm(saved: old)
        form.rows[0].value = "CF-Access-Client-Secret: 34cd"
        #expect(form.headers == [old[0], cloudflare[1]])
    }

    /// What is saved is there to keep or replace, and never to read.
    @Test func aSavedValueStaysUnlessAnotherIsTyped() {
        var form = HeaderForm(saved: [ServerHeader(name: "X-Proxy", value: "old")])
        #expect(form.rows[0].value.isEmpty && form.rows[0].placeholder == "Saved" && form.isReady)
        #expect(form.headers == [ServerHeader(name: "X-Proxy", value: "old")])
        form.rows[0].value = "new"
        #expect(form.headers == [ServerHeader(name: "X-Proxy", value: "new")])
        form.remove(form.rows[0].id)
        #expect(form.headers.isEmpty && form.isReady)
        var dumped = ""
        dump(HeaderForm(saved: [ServerHeader(name: "X-Proxy", value: "9f2c")]), to: &dumped)
        #expect(
            !dumped.contains("9f2c")
                && !"\(HeaderForm(saved: [ServerHeader(name: "X-Proxy", value: "9f2c")]))".contains("9f2c"))
    }

    @Test func whatCantBeSentIsSaidWhileItIsTyped() {
        var form = HeaderForm()
        #expect(form.isReady && form.problem == nil && form.headers.isEmpty)
        form.rows[0].name = "authorization"
        #expect(form.problem == .authorization && !form.isReady)
        form.rows[0].name = "Host"
        #expect(form.problem == .unusable)
        // A field still empty is no mistake, but nothing to send either.
        form.rows[0].name = "X-Proxy"
        #expect(form.problem == nil && !form.isReady)
        form.rows[0].value = "a"
        #expect(form.isReady)
        form.add()
        #expect(form.isReady && form.headers.count == 1)
    }
}

@Suite struct ServerAccessWordsTests {
    private let expires = Date(timeIntervalSince1970: 4_102_444_800)

    @Test func theQuestionSaysWhoseCertificateItIs() {
        let url = URL(string: "https://jellyfin.local:8920")!
        let certificate = ServerCertificate(name: "jellyfin.local", expires: expires, fingerprint: "d2bb01")
        let first = CertificateQuestion(url: url, certificate: certificate)
        let words = first.message
        #expect(
            words.hasPrefix("Kinofin can’t tell whether “jellyfin.local” is really your server. That’s usual with a"))
        #expect(
            words.contains("For jellyfin.local, valid until \(expires.formatted(date: .abbreviated, time: .omitted))"))
        #expect(words.hasSuffix("SHA-256 D2 BB 01"))
        let again = CertificateQuestion(url: url, certificate: certificate, again: true)
        #expect(again.message.hasPrefix("The certificate of “jellyfin.local” changed or ran out."))
        let old = CertificateQuestion(
            url: url, certificate: ServerCertificate(name: "", expires: .distantPast, fingerprint: "00"))
        #expect(
            old.message.contains("as its certificate ran out.")
                && old.message.contains("For jellyfin.local, valid until"))
        // Away from home it isn't usual, and what is known about it is less.
        let away = CertificateQuestion(url: URL(string: "https://jellyfin.example.com")!, certificate: certificate)
        #expect(
            away.message.hasPrefix(
                "Kinofin can’t tell whether “jellyfin.example.com” is really your server. Something else may be"))
        #expect(!away.message.contains("made at home"))
    }

    @Test func theFormSaysWhereTheHeadersGo() {
        let home = URL(string: "https://home.example.com")!
        let away = URL(string: "https://away.example.com:8443")!
        #expect(
            ServerAccessWords.about([home])
                == "Whoever set up the login proxy can give you these. They’re sent to home.example.com only.")
        #expect(
            ServerAccessWords.about([home, away]).hasSuffix(
                "They’re sent to home.example.com and away.example.com:8443 only."))
    }

    @Test func diagnosticsSayThatAServerNeedsMoreAndNeverWhat() {
        let url = URL(string: "https://leeds-\(UUID().uuidString.lowercased()).example.com")!
        #expect(DiagnosticsReport.access(to: url).isEmpty)
        ServerAccess.setHeaders([header], at: url)
        ServerAccess.trust("d2bb", at: url)
        let text = DiagnosticsReport.text(
            app: "", system: "", servers: ["12.4.0"], access: [DiagnosticsReport.access(to: url)], play: nil, errors: []
        )
        #expect(text.contains("Server 1: Jellyfin 12.4.0, reachable, own certificate, custom headers"))
        #expect(!text.contains(header.name) && !text.contains(header.value) && !text.contains("d2bb"))
    }
}
