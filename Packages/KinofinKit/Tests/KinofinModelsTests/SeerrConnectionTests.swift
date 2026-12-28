import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Synchronization
import Testing

@MainActor @Suite struct SeerrConnectionTests {
    private func withStore(_ body: @MainActor (AccountStore, Preferences) async throws -> Void) async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let suite = "kinofin-seerr-\(UUID())"
        let defaults = try #require(testDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        try await body(store, Preferences(defaults: defaults))
    }

    @Test func checkSeparatesMissingConfigurationFromMissingCredentials() async throws {
        try await withStore { store, prefs in
            let transport = FakeTransport { _ in (200, Data()) }
            let empty = SeerrModel(accounts: store, transport: transport, prefs: prefs)
            #expect(await empty.checkSeerr() == .notConfigured)
            prefs.seerrAddress = URL(string: "https://seerr.example.com")!
            let missing = SeerrModel(accounts: store, transport: transport, prefs: prefs)
            #expect(await missing.checkSeerr() == .missingCredential)
            #expect(transport.requests.isEmpty)
        }
    }

    @Test func connectAndDisconnectEachUpdateTheLiveAndSavedAccount() async throws {
        try await withStore { store, prefs in
            let address = "https://seerr.example.com"
            let transport = FakeTransport { request in
                if request.url?.path == "/api/v1/auth/me", request.value(forHTTPHeaderField: "X-Api-Key") == "key" {
                    return (200, Data(#"{"id":9,"permissions":32}"#.utf8))
                }
                if request.url?.path == "/api/v1/request" { return (200, Data(#"{"results":[]}"#.utf8)) }
                if request.url?.path == "/api/v1/status" { return (200, Fixture.data("seerr-status.json")) }
                return (404, Data())
            }
            let model = SeerrModel(accounts: store, transport: transport, prefs: prefs)
            #expect(await model.connectSeerr(address: address, method: .key, name: "", password: "", key: "key") == nil)
            #expect(model.hasSeerr == true && model.baseURL == URL(string: address))
            #expect(await model.checkSeerr() == .checked(.connected))
            await model.loadRequests()
            let account = model.accountID
            #expect(model.userID == 9 && model.requests?.isEmpty == true)
            await model.disconnectSeerr()
            #expect(model.hasSeerr == false && model.baseURL == nil && model.userID == nil && model.requests == nil)
            #expect(model.accountID != account && prefs.seerrAddress == nil)
            #expect(await store.secret(for: SeerrModel.secretKey) == nil)
            #expect(await model.client() == nil && model.hasSeerr == false)
            #expect(await model.checkSeerr() == .notConfigured)
        }
    }

    /// Only Seerr's port gets through this firewall; it drops the rest without a word.
    private struct Firewall: HTTPTransport {
        let silent = SilentTransport()
        let seerr = FakeTransport { request in
            switch request.url?.path {
            case "/api/v1/status": (200, Fixture.data("seerr-status.json"))
            case "/api/v1/auth/me": (200, Data(#"{"id":9,"permissions":32}"#.utf8))
            default: (404, Data())
            }
        }
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            guard request.url?.port == 5055, request.url?.scheme == "http" else { return try await silent.send(request) }
            return try await seerr.send(request)
        }
    }

    /// An address typed without its port is found behind such a firewall while the others, asked beside it, are silent.
    @Test func aFirewallThatDropsTheRestDoesntHoldUpSeerrsPort() async throws {
        try await withStore { store, prefs in
            let firewall = Firewall()
            let model = SeerrModel(accounts: store, transport: firewall, prefs: prefs)
            let refusal = await model.connectSeerr(address: "192.168.1.20", method: .key, name: "", password: "", key: "key")
            #expect(refusal == nil)
            #expect(model.baseURL?.absoluteString == "http://192.168.1.20:5055")
            #expect(firewall.silent.waitedOut == 0, "a silent port was waited for until its time was up")
        }
    }

    /// On another network something else can have the address Seerr has at home. Over plain http it has to say that it is
    /// that Seerr before the key goes there.
    @Test func overHTTPSeerrSaysWhoItIsBeforeItGetsTheKey() async throws {
        try await withStore { store, prefs in
            let there = Mutex("home")
            let transport = FakeTransport { request in
                switch request.url?.path {
                case "/api/v1/status": return (200, Fixture.data("seerr-status.json"))
                case "/api/v1/settings/public": return (200, Data(#"{"vapidPublic":"\#(there.withLock { $0 })"}"#.utf8))
                default: return (200, Data(#"{"id":9,"permissions":32,"results":[]}"#.utf8))
                }
            }
            func keysSent() -> Int { transport.requests.count { $0.value(forHTTPHeaderField: "X-Api-Key") == "secret" } }
            let model = SeerrModel(accounts: store, transport: transport, prefs: prefs)
            #expect(await model.connectSeerr(address: "http://192.168.1.20:5055", method: .key, name: "", password: "", key: "secret") == nil)
            #expect(await model.checkSeerr() == .checked(.connected))

            there.withLock { $0 = "a stranger's" }
            model.askAgain()
            let sent = keysSent()
            #expect(await model.checkSeerr() != .checked(.connected))
            await model.loadRequests()
            #expect(model.requestsFailed && keysSent() == sent)

            // Nor does Connect send the key it has kept.
            #expect(await model.connectSeerr(address: "http://192.168.1.20:5055", method: .key, name: "", password: "", key: "") != nil)
            #expect(keysSent() == sent)

            there.withLock { $0 = "home" }
            #expect(await model.checkSeerr() == .checked(.connected))

            // Connected by a build that didn't keep which Seerr it is: learned once it has taken the key.
            prefs.seerrID = nil
            #expect(await model.checkSeerr() == .checked(.connected) && prefs.seerrID == "home")
        }
    }

    /// Cancel in the last step, while Seerr is asked who it is: nothing is connected.
    @Test func cancellingInTheLastStepConnectsNothing() async throws {
        try await withStore { store, prefs in
            let transport = GatedTransport(FakeTransport { request in
                request.url?.path == "/api/v1/status" ? (200, Fixture.data("seerr-status.json")) : (200, Data(#"{"id":9}"#.utf8))
            })
            transport.hold { $0.url?.path == "/api/v1/settings/public" }
            let model = SeerrModel(accounts: store, transport: transport, prefs: prefs)
            let connecting = Task {
                await model.connectSeerr(address: "http://192.168.1.20:5055", method: .key, name: "", password: "", key: "secret")
            }
            await transport.untilHeld()
            connecting.cancel()
            transport.open()
            #expect(await connecting.value != nil && prefs.seerrAddress == nil)
            #expect(await store.secret(for: SeerrModel.secretKey) == nil)
        }
    }

    /// Cancelled while Seerr's address was being looked for: the password is never sent, and nothing is replaced.
    @Test func cancellingWhileSeerrIsLookedForSendsNoPassword() async throws {
        try await withStore { store, prefs in
            let seerr = FakeTransport { _ in (200, Fixture.data("seerr-status.json")) }
            let transport = GatedTransport(seerr)
            transport.hold { $0.url?.path == "/api/v1/status" }
            let model = SeerrModel(accounts: store, transport: transport, prefs: prefs)
            let connecting = Task {
                await model.connectSeerr(address: "https://seerr.example.com", method: .jellyfin, name: "alex", password: "secret", key: "")
            }
            await transport.untilHeld()
            connecting.cancel()
            transport.open()
            #expect(await connecting.value != nil)
            #expect(!seerr.requests.contains { $0.url?.path.contains("/auth/") == true } && prefs.seerrAddress == nil)
        }
    }

    /// At home Seerr serves plain http on a port of its own. Which address is Seerr's is asked first; the password or key
    /// goes only there. Copied from the browser, it ends in the page that was open.
    @Test(arguments: ["192.168.1.20:5055", "192.168.1.20", "http://192.168.1.20:5055/discover/movies"])
    func aSeerrAtHomeIsFoundOverHTTP(typed: String) async throws {
        try await withStore { store, prefs in
            let transport = FakeTransport { request in
                guard let url = request.url, url.scheme == "http", url.port == 5055 else { throw JellyfinError.unreachable }
                return url.path() == "/api/v1/status" ? (200, Fixture.data("seerr-status.json")) : (200, Data(#"{"id":9}"#.utf8))
            }
            let model = SeerrModel(accounts: store, transport: transport, prefs: prefs)
            #expect(await model.connectSeerr(address: typed, method: .key, name: "", password: "", key: "secret") == nil)
            #expect(prefs.seerrAddress == URL(string: "http://192.168.1.20:5055"))
            let carried = transport.requests.filter { $0.value(forHTTPHeaderField: "X-Api-Key") == "secret" }.compactMap(\.url?.absoluteString)
            #expect(carried == ["http://192.168.1.20:5055/api/v1/auth/me"])
        }
    }

    /// The password goes to the address found: one over https that takes two seconds longer is still that one.
    @Test func aSlowHTTPSGoesBeforePlainHTTP() async throws {
        struct Slow: HTTPTransport {
            let seerr: FakeTransport
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                if request.url?.scheme == "https" { try await Task.sleep(for: .seconds(2)) }
                return try await seerr.send(request)
            }
        }
        try await withStore { store, prefs in
            let seerr = FakeTransport {
                let isStatus = $0.url?.path() == "/api/v1/status"
                return (200, isStatus ? Fixture.data("seerr-status.json") : Data(#"{"id":9}"#.utf8))
            }
            let model = SeerrModel(accounts: store, transport: Slow(seerr: seerr), prefs: prefs)
            let problem = await model.connectSeerr(
                address: "nas.local", method: .key, name: "", password: "", key: "secret")
            #expect(problem == nil)
            #expect(prefs.seerrAddress == URL(string: "https://nas.local"))
        }
    }

    /// The words don't send people to the page they are on, and say when http wasn't tried.
    @Test(arguments: [("192.168.1.20:5055", "usually 5055"), ("seerr.example.com", "start its address with http://")])
    func aSeerrThatDoesntAnswerSaysWhatToCheck(typed: String, words: String) async throws {
        try await withStore { store, prefs in
            let model = SeerrModel(accounts: store, transport: FakeTransport { _ in throw JellyfinError.unreachable }, prefs: prefs)
            let problem = await model.connectSeerr(address: typed, method: .key, name: "", password: "", key: "secret")
            #expect(problem?.contains(words) == true && problem?.contains("Settings") == false)
        }
    }

    /// One address and nothing there: the form says what is wrong with it, as the server form does, and blames no key.
    @Test func aWrongSeerrAddressSaysWhatIsWrongWithIt() async throws {
        try await withStore { store, prefs in
            func connect(_ transport: FakeTransport) async -> String? {
                await SeerrModel(accounts: store, transport: transport, prefs: prefs)
                    .connectSeerr(address: "https://seerr.example.com", method: .key, name: "", password: "", key: "secret")
            }
            func silent(_ why: Unreachable) -> FakeTransport { FakeTransport(why: { why }) { _ in throw JellyfinError.unreachable } }
            #expect(await connect(silent(.notFound))?.hasPrefix("Kinofin can’t find this address") == true)
            #expect(await connect(silent(.offline))?.hasPrefix("You’re offline") == true)
            #expect(await connect(FakeTransport { _ in (404, Data()) }) == "No Seerr at this address.")
            // Seerr's status page is for anybody: something in front of it wants a sign-in, which Kinofin can't give it yet.
            for status in [302, 401, 403, 407] {
                #expect(await connect(FakeTransport { _ in (status, Data()) }) == ServerAccessWords.seerrBehindProxy)
            }
            #expect(await connect(FakeTransport { _ in (503, Data()) }) == SeerrError.server(status: 503).message)
        }
    }

    /// A proxy that sends http on to https: the status question follows it, and the key goes to https only.
    @Test func aSeerrBehindAnHTTPSRedirectConnects() async throws {
        try await withStore { store, prefs in
            let transport = RedirectingSeerr()
            let model = SeerrModel(accounts: store, transport: transport, prefs: prefs)
            #expect(await model.connectSeerr(address: "http://seerr.example.com", method: .key, name: "", password: "", key: "secret") == nil)
            #expect(prefs.seerrAddress == URL(string: "https://seerr.example.com"))
            #expect(transport.keyed.value == ["https"])
        }
    }

    /// Not allowed on the local network, Seerr's form says so in the server form's words; allowed while Kinofin was
    /// looking into the silence, it connects without another tap.
    @Test func aRefusedLocalNetworkIsSaidAsTheServerFormSaysIt() async throws {
        try await withStore { store, prefs in
            let allowed = Locked(false), asking = Locked(false)
            let transport = FakeTransport(why: {
                if asking.value { allowed.value = true }
                return allowed.value ? nil : .localNetworkDenied
            }) { request in
                guard allowed.value, request.url?.scheme == "http" else { throw JellyfinError.unreachable }
                return request.url?.path() == "/api/v1/status" ? (200, Fixture.data("seerr-status.json")) : (200, Data(#"{"id":9}"#.utf8))
            }
            let model = SeerrModel(accounts: store, transport: transport, prefs: prefs)
            func connect() async -> String? {
                await model.connectSeerr(address: "192.168.1.20:5055", method: .key, name: "", password: "", key: "secret")
            }
            #expect(await connect() == FirstRunModel.localNetworkRefused)
            asking.value = true
            #expect(await connect() == nil && prefs.seerrAddress == URL(string: "http://192.168.1.20:5055"))
        }
    }

    /// A Seerr that doesn't answer, or answers with a failure of its own, reads Not Reachable in Settings.
    @Test func aSeerrThatCantBeReachedSaysNotReachable() async throws {
        try await withStore { store, prefs in
            prefs.seerrAddress = URL(string: "https://seerr.example.com")!
            await store.setSecret("key:key", for: SeerrModel.secretKey)
            let away = SeerrModel(accounts: store, transport: FakeTransport { _ in throw URLError(.cannotConnectToHost) }, prefs: prefs)
            #expect(await away.checkSeerr() == .checked(.notReachable))
            let failing = SeerrModel(accounts: store, transport: FakeTransport { _ in (503, Data()) }, prefs: prefs)
            #expect(await failing.checkSeerr() == .checked(.notReachable))
            #expect(ConnectionState.notReachable.title == "Not Reachable")
        }
    }

    @Test func checkReportsARejectedKeyAndExpiredSessionWithTheirOwnStatus() async throws {
        try await withStore { store, prefs in
            prefs.seerrAddress = URL(string: "https://seerr.example.com")!
            let model = SeerrModel(accounts: store, transport: FakeTransport { _ in (401, Data()) }, prefs: prefs)
            await store.setSecret("key:key", for: SeerrModel.secretKey)
            #expect(await model.checkSeerr() == .checked(.keyRefused))
            await store.setSecret("session:cookie", for: SeerrModel.secretKey)
            #expect(await model.checkSeerr() == .checked(.signedOut))
        }
    }

    @Test func emptyKeyReusesOnlyAnAPIKeyForThatAddress() async throws {
        try await withStore { store, prefs in
            let address = "https://seerr.example.com"
            prefs.seerrAddress = URL(string: address)!
            await store.setSecret("key:kept", for: SeerrModel.secretKey)
            let transport = FakeTransport { request in
                if request.url?.path == "/api/v1/status" { return (200, Fixture.data("seerr-status.json")) }
                #expect(request.value(forHTTPHeaderField: "X-Api-Key") == "kept")
                return (200, Data())
            }
            func asked() -> Int { transport.requests.count { $0.url?.path != "/api/v1/status" } }
            let model = SeerrModel(accounts: store, transport: transport, prefs: prefs)
            let refusal = "Seerr didn’t accept the API key."
            #expect(await model.connectSeerr(address: "https://other.example.com", method: .key, name: "", password: "", key: "") == refusal)
            #expect(asked() == 0)
            #expect(await model.connectSeerr(address: address, method: .key, name: "", password: "", key: "") == nil)
            #expect(asked() == 1)
            await store.setSecret("session:cookie", for: SeerrModel.secretKey)
            #expect(await model.connectSeerr(address: address, method: .key, name: "", password: "", key: "") == refusal)
            #expect(asked() == 1)
        }
    }

    /// Seerr's own account asks for an email: a refusal names it, not a username.
    @Test func aRefusedSeerrAccountSpeaksOfItsEmail() async throws {
        try await withStore { store, prefs in
            let model = SeerrModel(accounts: store, transport: FakeTransport { request in
                request.url?.path == "/api/v1/status" ? (200, Fixture.data("seerr-status.json")) : (401, Data())
            }, prefs: prefs)
            #expect(await model.connectSeerr(address: "https://seerr.example.com", method: .seerr, name: "a@b.c", password: "x", key: "")
                == "Seerr didn’t accept that email and password. Check them and try again.")
            #expect(await model.connectSeerr(address: "https://seerr.example.com", method: .jellyfin, name: "alex", password: "x", key: "")
                == SeerrError.signInRefused.message)
        }
    }
}

private struct RedirectingSeerr: HTTPTransport {
    /// The schemes the key went over.
    let keyed = Locked<[String]>([])
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        if request.value(forHTTPHeaderField: "X-Api-Key") == "secret" { keyed.value.append(url.scheme!) }
        guard url.scheme == "https" else {
            let target = url.absoluteString.replacingOccurrences(of: "http://", with: "https://")
            return (Data(), HTTPURLResponse(url: url, statusCode: 301, httpVersion: nil, headerFields: ["Location": target])!)
        }
        let body = url.path() == "/api/v1/status" ? Fixture.data("seerr-status.json") : Data(#"{"id":9}"#.utf8)
        return (body, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}
