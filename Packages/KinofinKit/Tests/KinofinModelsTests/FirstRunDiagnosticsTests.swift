import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit
@testable import KinofinModels

private let identity = ClientIdentity(deviceID: "D1", deviceName: "Mac")

@MainActor private func makeModel(
    from step: FirstRunModel.Step = .enterAddress, _ transport: any HTTPTransport,
    signedIn: @escaping @MainActor (Account, String) async -> Void = { _, _ in }
) -> FirstRunModel {
    FirstRunModel(
        start: step, identity: identity, transport: transport,
        prefs: Preferences(defaults: testDefaults(suiteName: "first-run-diagnostics-\(UUID().uuidString)")!),
        discover: nil,
        sleep: { _ in await Task.yield() }, signedIn: signedIn, finish: {}, openSignInPage: { SystemSignInPage($0) })
}

/// Answers `routes`, after `others` has had a look.
private func server(_ others: @escaping @Sendable (URLRequest) throws -> Int?) -> FakeTransport {
    FakeTransport { request in
        if let status = try others(request) { return (status, Data()) }
        return standardRoutes[request.url?.path ?? ""] ?? (404, Data())
    }
}

@MainActor private func type(_ address: String, in model: FirstRunModel) async {
    model.address = address
    await model.next()
}

/// The address typed without Jellyfin's Base URL: what is kept has it.
@MainActor @Suite struct FirstRunBasePathTests {
    /// `keepsTheRest`: a proxy in front sends every other path on, as nginx does with `$request_uri`.
    private func site(
        under base: String, _ routes: [String: (Int, Data)], keepsTheRest: Bool = false
    ) async throws -> SecureStubServer {
        try await .guarded { request in
            guard request.path.hasPrefix(base + "/") else {
                return .status("302 Found", headers: ["Location": base + (keepsTheRest ? request.path : "/web/")])
            }
            // A sign-in sent on arrives as a GET, which asks Jellyfin about somebody of that name.
            if request.method == "GET", request.path.hasSuffix("/AuthenticateByName") {
                return .status("401 Unauthorized")
            }
            let path = request.path.dropFirst(base.count).prefix { $0 != "?" }
            if path == "/web/" {
                return .status("200 OK", headers: ["Content-Type": "text/html"], body: "<html>")
            }
            guard let (_, body) = routes[String(path)] else { return .status("404 Not Found") }
            return .status(
                "200 OK", headers: ["Content-Type": "application/json"], body: String(decoding: body, as: UTF8.self))
        }
    }

    @Test(arguments: [false, true]) func theAccountIsSavedWithThePath(keepsTheRest: Bool) async throws {
        let server = try await site(under: "/jellyfin", standardRoutes, keepsTheRest: keepsTheRest)
        var saved: Account?
        let model = makeModel(URLSessionTransport(), signedIn: { account, _ in saved = account })
        await type("\(server.url)", in: model)
        #expect(model.step == .username && model.serverURL?.absoluteString == "\(server.url)/jellyfin")
        model.username = "alex"
        model.password = "secret"
        await model.submitCredentials()
        #expect(model.refusal == nil)
        #expect(model.step == .signedIn && saved?.baseURL.absoluteString == "\(server.url)/jellyfin")
    }

    /// Another site that ends in /web/ too: asked once, and the words are those of any other site.
    @Test func anotherSiteIsStillNoJellyfin() async throws {
        let server = try await site(under: "/blog", [:])
        let model = makeModel(URLSessionTransport())
        await type("\(server.url)", in: model)
        #expect(model.addressState == .failed(JellyfinError.notJellyfin.message) && !model.needsHeaders)
        #expect(server.requests.map(\.path) == ["/System/Info/Public", "/blog/web/", "/blog/System/Info/Public"])
    }

    /// A server found on this network can be told to name its address without the path.
    @Test func aFoundServerGetsItToo() async throws {
        let server = try await site(under: "/jellyfin", standardRoutes)
        let model = makeModel(from: .chooseServer, URLSessionTransport())
        model.selectedServer = DiscoveredServer(id: "s1", name: "Bristol", address: server.url)
        await model.next()
        #expect(model.step == .username && model.serverURL?.absoluteString == "\(server.url)/jellyfin")
    }

    /// The address for away from home gets its path the same way.
    @Test func theAwayAddressGetsItToo() async throws {
        let server = try await site(under: "/jellyfin", standardRoutes)
        let url = try await FirstRunModel.address(
            "\(server.url)", reaching: "s1", identity: identity, transport: URLSessionTransport())
        #expect(url.absoluteString == "\(server.url)/jellyfin")
    }
}

/// What the log says each time somebody doesn't get to their server.
@MainActor @Suite struct FirstRunLogTests {
    /// The line for an address that fails, as `find` names what it met.
    private func line(_ typed: String, _ transport: any HTTPTransport, place: String = "First run") async throws
        -> String
    {
        do {
            _ = try await FirstRunModel.address(typed, reaching: "s1", identity: identity, transport: transport)
            return "found"
        } catch let failure as FirstRunModel.AddressFailure {
            return FirstRunModel.logLine(place, failure, typed: try? ServerAddress(userInput: typed).baseURL)
        }
    }

    @Test func whatAnsweredIsSaidByItsKind() async throws {
        func answers(_ status: Int, _ body: String = "") -> FakeTransport {
            FakeTransport { _ in (status, Data(body.utf8)) }
        }
        let host = "https://\(UUID().uuidString.lowercased()).example.com"
        #expect(
            try await line(host, answers(404)) == "First run: notJellyfin, https, port guessed, no path, status 404")
        #expect(
            try await line("http://nas:8096/s3cret", answers(200, "<html>"))
                == "First run: notJellyfin, http, port typed, path typed, status 200")
        #expect(
            try await line(host + ":8920", answers(503)) == "First run: server, https, port typed, no path, status 503")
        // Over https whatever refuses the first question stands in front of Jellyfin, or may.
        #expect(try await line(host, answers(403)) == "First run: loginPage, https, port guessed, no path, status 403")
        #expect(
            try await line("http://nas", answers(401))
                == "First run: unauthorized, http, port guessed, no path, status 401")
        // Its version came from the server, and isn't said.
        #expect(
            try await line(host, answers(200, String(decoding: Fixture.data("public-info-old.json"), as: UTF8.self)))
                == "First run: unsupportedVersion, https, port guessed, no path, status 200")
        #expect(
            try await line(
                host, answers(200, #"{"Id":"s2","ServerName":"Bristol","Version":"12.4.0"}"#),
                place: "Address away from home")
                == "Address away from home: differentServer, https, port guessed, no path")
        #expect(try await line("ftp://nas", answers(200)) == "First run: invalidAddress")
    }

    @Test(arguments: [
        (Unreachable.noAnswer, "noAnswer"), (.notFound, "notFound"), (.plainHTTP, "plainHTTP"), (.offline, "offline"),
        (.localNetworkDenied, "localNetworkDenied"),
    ])
    func silenceIsSaidByItsReason(why: Unreachable, kind: String) async throws {
        let silent = FakeTransport(why: { why }) { _ in throw JellyfinError.unreachable }
        #expect(
            try await line("https://media.example.com", silent) == "First run: \(kind), https, port guessed, no path")
        #expect(
            try await line("192.168.1.20", silent, place: "Add Server")
                == "Add Server: \(kind), http, https, port guessed, no path")
        #expect(try await line("192.168.1.20:8096", silent) == "First run: \(kind), http, https, port typed, no path")
    }

    @Test func aCertificateNobodyVouchesForIsSaid() async throws {
        let transport = FakeTransport { _ in throw JellyfinError.untrustedCertificate }
        #expect(
            try await line("https://media.example.com/a", transport)
                == "First run: untrustedCertificate, https, port guessed, path typed")
    }

    /// Each place, once through the app: the line is in the log a report reads, and nothing that was typed or answered is.
    @Test func everyPlaceIsInTheReport() async throws {
        let name = UUID().uuidString.lowercased()
        let typed = "https://\(name).example.com/s3cret-\(name)"
        // A status of its own finds each line among the other tests'.
        func refuses(_ path: String, _ status: Int) -> FakeTransport {
            server { $0.url?.path().hasSuffix(path) == true ? status : nil }
        }
        let start = makeModel(from: .welcome, refuses("/System/Info/Public", 461))
        await start.next()
        await type(typed, in: start)

        await type(typed, in: makeModel(refuses("/System/Info/Public", 462)))

        let away = makeModel(refuses("/System/Info/Public", 463))
        away.addAwayAddress(
            for: Account(
                serverID: "s1", serverName: name, baseURL: URL(string: "http://192.168.1.20")!, userID: "u1",
                userName: name,
                primaryImageTag: nil))
        await type(typed, in: away)

        let password = makeModel(refuses("/Users/AuthenticateByName", 464))
        await type("https://\(name).example.com", in: password)
        password.username = name
        password.password = name
        await password.submitCredentials()

        let code = makeModel(refuses("/QuickConnect/Initiate", 465))
        await type("https://\(name).example.com", in: code)
        await code.startQuickConnect()

        let log = DiagnosticsReport.recentErrors(limit: .max)
        for line in [
            "servers: First run: server, https, port guessed, path typed, status 461",
            "servers: Add Server: server, https, port guessed, path typed, status 462",
            "servers: Address away from home: server, https, port guessed, path typed, status 463",
            "servers: Sign-in: server, https, port guessed, no path, status 464",
            "servers: Quick Connect: server, https, port guessed, no path, status 465",
        ] {
            #expect(log.count { $0.hasSuffix(line) } == 1, "\(line)")
        }
        #expect(!log.contains { $0.contains(name) || $0.contains("s3cret") })
    }
}

/// Share Diagnostics comes up from the second time on, and goes with the words.
@MainActor @Suite struct FirstRunSecondFailureTests {
    private let silent = FakeTransport { _ in throw JellyfinError.unreachable }

    @Test func theSecondAddressThatFailsOffersTheReport() async throws {
        let model = makeModel(silent)
        await type("https://bristol.example.com", in: model)
        #expect(model.refusal != nil && !model.offersDiagnostics)
        // Whatever is typed next, and whatever is wrong with it.
        await type("bristol", in: model)
        #expect(model.refusal != nil && model.offersDiagnostics)
        #expect(FirstRunPresentation(model: model, servers: [], idiom: .phone).offersDiagnostics)
        // It goes with the words as the address changes, and while the next one is asked.
        model.address = "bristol.example"
        #expect(model.refusal == nil && !model.offersDiagnostics)
        await type("ftp://bristol", in: model)
        #expect(model.refusal == JellyfinError.invalidAddress.message && model.offersDiagnostics)
        // Back, and it isn't on the page before.
        let first = makeModel(from: .welcome, silent)
        await first.next()
        await type("https://bristol.example.com", in: first)
        await first.next()
        #expect(first.offersDiagnostics)
        first.back()
        #expect(first.step == .welcome && !first.offersDiagnostics)
    }

    /// A typing mistake, put right: nobody sees the button. Nor does what fails after it count as the second.
    @Test func whoGetsThroughNeverSeesIt() async throws {
        let model = makeModel(server { $0.url?.host() == "bath.example.com" ? nil : 404 })
        await type("https://baht.example.com", in: model)
        #expect(!model.offersDiagnostics)
        await type("https://bath.example.com", in: model)
        #expect(model.step == .username && !model.offersDiagnostics)
        model.back()
        await type("https://baht.example.com", in: model)
        #expect(model.refusal != nil && !model.offersDiagnostics)
    }

    /// iOS's question has words and a button of its own. Refused, it says nothing about the address: it doesn't count.
    @Test func theLocalNetworkRefusedKeepsItsOwnButton() async throws {
        let why = Locked<Unreachable?>(.localNetworkDenied)
        let model = makeModel(FakeTransport(why: { why.value }) { _ in throw JellyfinError.unreachable })
        await type("192.168.1.20", in: model)
        await model.recheck()
        #expect(model.needsLocalNetwork && !model.offersDiagnostics)
        // Allowed, and nothing is there: the first failure that is the address's. The next is the second, whatever was
        // refused in between.
        why.value = .noAnswer
        await model.recheck()
        #expect(model.refusal != nil && !model.offersDiagnostics)
        why.value = .localNetworkDenied
        await model.next()
        #expect(model.needsLocalNetwork && !model.offersDiagnostics)
        why.value = .noAnswer
        await model.recheck()
        #expect(model.refusal != nil && model.offersDiagnostics)
        why.value = .localNetworkDenied
        await model.next()
        #expect(model.needsLocalNetwork && !model.offersDiagnostics)
    }

    /// Back in the app, an address that couldn't be asked for want of a network is asked again by itself. That is no
    /// second try. Whoever does try again gets the button: a phone whose cellular data is off for Kinofin counts as offline.
    @Test func offlineAndAskedAgainIsOneFailure() async throws {
        let why = Locked<Unreachable?>(.offline)
        let model = makeModel(FakeTransport(why: { why.value }) { _ in throw JellyfinError.unreachable })
        await type("bristol.example.com", in: model)
        for _ in 0..<2 {
            await model.recheck()
            #expect(model.refusal == FirstRunModel.offline && !model.offersDiagnostics)
        }
        // A network again, and nothing is there: the first failure that is the address's.
        why.value = .noAnswer
        await model.recheck()
        #expect(model.refusal != nil && model.refusal != FirstRunModel.offline && !model.offersDiagnostics)
        why.value = .offline
        await model.next()
        #expect(model.refusal == FirstRunModel.offline && model.offersDiagnostics)
        await model.recheck()
        #expect(model.offersDiagnostics)
    }

    /// Trusting a certificate is a step forward: the login page behind it is the first thing to fail. Being asked about it
    /// is none either, not even after a typing mistake put right.
    @Test func aCertificateTrustedIsNoFailure() async throws {
        let url = URL(string: "https://york-\(UUID().uuidString.lowercased()).example.com")!
        let certificate = ServerCertificate(name: "york", expires: nil, fingerprint: "aa")
        let model = makeModel(
            FakeTransport { request in
                guard request.url?.host() == url.host() else { return (404, Data()) }
                guard ServerAccess.passing(at: url) != nil else { throw JellyfinError.untrustedCertificate }
                return (403, Data())
            })
        ServerAccess.note(.certificate(certificate), at: url)
        await type("https://yrok.example.com", in: model)
        #expect(model.refusal != nil && !model.offersDiagnostics)
        await type(url.absoluteString, in: model)
        #expect(model.question != nil && !model.offersDiagnostics)
        await model.trust(try #require(model.question))
        #expect(model.needsHeaders && !model.offersDiagnostics)
        // Headers that aren't taken are.
        model.headers.rows[0].name = "CF-Access-Client-Id"
        model.headers.rows[0].value = "wrong"
        await model.next()
        #expect(model.refusal == ServerAccessWords.headersRefused && model.offersDiagnostics)
    }

    /// Turned down, it leaves its red words. Whoever meets it again is stuck there, and gets the button.
    @Test func aCertificateTurnedDownTwiceOffersIt() async throws {
        let url = URL(string: "https://york-\(UUID().uuidString.lowercased()).example.com")!
        ServerAccess.note(.certificate(ServerCertificate(name: "york", expires: nil, fingerprint: "aa")), at: url)
        let model = makeModel(FakeTransport { _ in throw JellyfinError.untrustedCertificate })
        model.address = url.absoluteString
        for time in 1...2 {
            await model.next()
            #expect(model.question != nil)
            model.question = nil
            #expect(model.refusal == ServerAccessWords.untrustedAddress && model.offersDiagnostics == (time == 2))
        }
    }

    /// Jellyfin says no more than 403 for an account that is locked, or not allowed from here. A wrong password is the
    /// person's to put right, and doesn't count.
    @Test func theSecondSignInRefusedOffersIt() async throws {
        let answer = Locked(401)
        let keychainRefused = "Kinofin couldn’t save it."
        var flow: FirstRunModel?
        let model = makeModel(
            server { $0.url?.path == "/Users/AuthenticateByName" && answer.value != 200 ? answer.value : nil },
            signedIn: { _, _ in flow?.error = keychainRefused })
        flow = model
        defer { flow = nil }
        await type("https://bath.example.com", in: model)
        model.username = "alex"
        func signIn(_ status: Int) async {
            answer.value = status
            model.password = "secret"
            await model.submitCredentials()
        }
        for _ in 0..<3 {
            await signIn(401)
            #expect(model.error == "The username or password is incorrect." && !model.offersDiagnostics)
        }
        await signIn(403)
        #expect(model.error != nil && !model.offersDiagnostics)
        await signIn(401)
        #expect(model.error != nil && !model.offersDiagnostics)
        await signIn(503)
        #expect(model.error != nil && model.offersDiagnostics)
        model.password = "another"
        #expect(model.error == nil && !model.offersDiagnostics)
        // Signed in, though not for good: that is nothing to send a report for.
        await signIn(200)
        #expect(model.step == .signedIn && model.refusal == keychainRefused && !model.offersDiagnostics)
    }

    @Test func quickConnectRefusedTwiceOffersIt() async throws {
        let model = makeModel(server { $0.url?.path == "/QuickConnect/Initiate" ? 401 : nil })
        await type("https://bath.example.com", in: model)
        await model.startQuickConnect()
        #expect(model.step == .quickConnect && model.error != nil && !model.offersDiagnostics)
        model.back()
        await model.startQuickConnect()
        #expect(model.error != nil && model.offersDiagnostics)
    }
}
