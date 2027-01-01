import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Synchronization
import Testing

private func account(_ server: String = "s1") -> Account {
    Account(serverID: server, serverName: server == "s1" ? "Bristol" : "Edinburgh",
        baseURL: URL(string: "https://\(server).example.com")!, userID: "user-\(server)", userName: "alex", primaryImageTag: nil)
}

@MainActor private final class Page: SignInPage {
    var isOpen = true
    func close() { isOpen = false }
}

@MainActor private func model(
    _ store: AccountStore, transport: any HTTPTransport = FakeTransport { _ in (404, Data()) },
    sleep: @escaping @Sendable (Duration) async -> Void = { _ in await Task.yield() }
) -> SignedInAccounts {
    SignedInAccounts(
        accounts: store, identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), transport: transport,
        discover: nil, sleep: sleep)
}

@MainActor @Suite struct SignedInAccountsTests {
    @Test func launchPrefersHTTPSOverSavedHTTPAndHealthMovesBackHome() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        let lan = URL(string: "http://nas.local:8096")!
        let away = URL(string: "https://away.example.com")!
        var nas = account()
        nas.baseURL = lan
        nas.addresses = [lan]
        await store.add(nas, token: "secret")
        await store.addAddress(away, toServer: "s1")
        let answering = Locked([lan, away])
        let transport = FakeTransport { request in
            #expect(request.httpMethod == "GET" && request.timeoutInterval == 3)
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            let matches = answering.value.contains { request.url == $0.appending(path: "System/Info/Public") }
            return (200, try JSONEncoder().encode(PublicSystemInfo(id: matches ? "s1" : "other", serverName: "Home", version: "12")))
        }
        let state = model(store, transport: transport)
        await state.start()
        #expect(state.servers.first?.client.baseURL == away && state.servers.first?.client.token == "secret")
        #expect(await store.accounts().first?.baseURL == away)
        let health = ServerHealth(accounts: state)
        let home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), health: health)
        await home.replaceServers(state.servers)
        health.setForeground(true)
        defer { health.setForeground(false) }
        await health.check()
        #expect(transport.requests.count == 4)
        answering.value = [lan]
        await health.check()
        let saved = try #require(state.savedAccounts.first)
        #expect(state.servers.first?.client.baseURL == lan && health.down.isEmpty)
        #expect(SettingsServerPresentation(account: saved, connected: true).addresses.filter(\.inUse).map(\.url) == [lan])
    }

    /// A title that has played a while asks for its server: left where it answers, with nothing else asked, and looked
    /// for at its other addresses when it doesn't. Found at none, it gets no token until it is.
    @Test func aPlayingTitlesServerIsLookedForAtItsOtherAddress() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AccountStore(
            file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        let lan = URL(string: "http://nas.local:8096")!
        let away = URL(string: "https://away.example.com")!
        var nas = account()
        nas.baseURL = lan
        nas.addresses = [lan, away]
        await store.add(nas, token: "secret")
        let answering = Locked([lan])
        let transport = FakeTransport { request in
            guard answering.value.contains(where: { request.url == $0.appending(path: "System/Info/Public") })
            else { throw JellyfinError.unreachable }
            return (200, try JSONEncoder().encode(PublicSystemInfo(id: "s1", serverName: "Home", version: "12")))
        }
        let state = model(store, transport: transport)
        await state.start()
        let launch = transport.requests.count
        #expect(await state.servers(finding: nil).first?.client.baseURL == lan)
        #expect(transport.requests.count == launch)
        #expect(await state.servers(finding: "s1").first?.client.baseURL == lan)
        #expect(transport.requests.count == launch + 1)
        answering.value = [away]
        let found = await state.servers(finding: "s1").first?.client
        #expect(found?.baseURL == away && found?.token == "secret")
        answering.value = []
        #expect(await state.servers(finding: "s1").first?.client.token == nil)
        answering.value = [away]
        #expect(await state.servers(finding: "s1").first?.client.token == "secret")
    }

    /// A home server at one plain http address that was away: a title asking for it gets its sign-in back as soon as it
    /// answers. Skipped for having no other address, it waited for the next check, up to 30 seconds later.
    @Test func aTitlesServerWithOneAddressIsAskedAgain() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AccountStore(
            file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        var nas = account()
        nas.baseURL = URL(string: "http://nas.local:8096")!
        nas.addresses = [nas.baseURL]
        await store.add(nas, token: "secret")
        let answers = Locked(false)
        let transport = FakeTransport { _ in
            guard answers.value else { throw JellyfinError.unreachable }
            return (200, try JSONEncoder().encode(PublicSystemInfo(id: "s1", serverName: "Home", version: "12")))
        }
        let state = model(store, transport: transport)
        await state.start()
        let launch = transport.requests.count
        #expect(await state.servers(finding: "s1").first?.client.token == nil)
        #expect(transport.requests.count == launch + 1)
        answers.value = true
        #expect(await state.servers(finding: "s1").first?.client.token == "secret")
    }

    /// Add Address, in first run and in Settings on every device: kept only when it answers as the same server.
    @Test func anExtraAddressMustReachTheSameServer() async throws {
        let identity = ClientIdentity(deviceID: "phone", deviceName: "Phone")
        let transport = FakeTransport { request in
            // Only plain http answers: a typed address without a scheme falls back to it on a local name.
            guard request.url?.scheme == "http" else { throw JellyfinError.unreachable }
            return (200, try JSONEncoder().encode(PublicSystemInfo(id: "s1", serverName: "Home", version: "12.0.0")))
        }
        /// The address kept, or the words shown.
        func add(_ input: String, to server: String) async -> String {
            do { return try await FirstRunModel.address(input, reaching: server, identity: identity, transport: transport).absoluteString }
            catch let failure as FirstRunModel.AddressFailure { return failure.message }
            catch { return "cancelled" }
        }
        #expect(await add("192.168.1.20:8096", to: "s1") == "http://192.168.1.20:8096")
        #expect(await add("192.168.1.20:8096", to: "other") == "That address reaches a different server.")
        #expect(await add("", to: "s1") == JellyfinError.invalidAddress.message)
    }

    /// The first frame never waits for a server. Asked in the background, each gets its sign-in once it has said who it is;
    /// one that is slow (its name looked up, a router that drops the packets) holds up neither the app nor the others.
    @Test(arguments: [["http://nas.local:8096"], ["http://nas.local:8096", "https://away.example.com"]])
    func theAppOpensBeforeAnyServerAnswers(addresses: [String]) async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        var slow = account()
        slow.addresses = addresses.map { URL(string: $0)! }
        slow.baseURL = slow.addresses[0]
        var quick = account("s2")
        quick.baseURL = URL(string: "http://quick.local:8096")!
        quick.addresses = [quick.baseURL]
        await store.add(slow, token: "first")
        await store.add(quick, token: "second")
        let gate = GatedTransport(FakeTransport { request in
            let id = request.url?.host() == "quick.local" ? "s2" : "s1"
            return (200, try JSONEncoder().encode(PublicSystemInfo(id: id, serverName: "Home", version: "12")))
        })
        gate.hold { $0.url?.host() != "quick.local" }
        let state = model(store, transport: gate)
        await state.load()
        #expect(state.phase == .signedIn && state.servers.map(\.id) == ["s1", "s2"])
        #expect(state.servers.allSatisfy { $0.client.token == nil })

        // Home as it opens: what it saved, not the page that says no server can be reached.
        let health = ServerHealth(accounts: state)
        let home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), health: health)
        await home.replaceServers(state.servers)
        #expect(home.failingIDs == ["s1", "s2"] && home.unreachableIDs.isEmpty && !home.allServersDown && health.connecting)
        #expect(home.onlyDownloaded(nil) == nil && home.onlyDownloaded(true) == true, "a page was cut to its downloads before anybody was asked")

        // A link or a Siri request that starts the app waits here, and finds every server with its sign-in.
        let launch = Task { await state.start() }
        await waitUntil { state.servers.last?.client.token == "second" }
        await gate.untilHeld(addresses.count)
        #expect(state.servers.first?.client.token == nil && home.failingIDs == ["s1"])
        gate.open()
        await launch.value
        #expect(state.servers.map(\.client.token) == ["first", "second"] && home.failingIDs.isEmpty && !health.connecting)
    }

    /// A title opened or played as the app opens waits for its own server. One that is asleep held up every title for as
    /// long as it was asked, those it doesn't have too.
    @Test func aTitleWaitsForItsOwnServerAlone() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AccountStore(
            file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        for (id, host) in [("s1", "asleep"), ("s2", "awake")] {
            var server = account(id)
            server.baseURL = URL(string: "http://\(host).local:8096")!
            server.addresses = [server.baseURL]
            await store.add(server, token: host)
        }
        let gate = GatedTransport(
            FakeTransport { request in
                let id = request.url?.host() == "awake.local" ? "s2" : "s1"
                return (200, try JSONEncoder().encode(PublicSystemInfo(id: id, serverName: "Home", version: "12")))
            })
        gate.hold { $0.url?.host() == "asleep.local" }
        let naps = Locked(0)
        let state = model(store, transport: gate) {
            naps.value += 1
            try? await Task.sleep(for: $0)
        }
        let opened = ContinuousClock.now
        await state.start(for: ["s2"])
        #expect(state.servers.map(\.client.token) == [nil, "awake"] && state.pending == ["s1"])
        // On both: the other gets its moment once this one has answered, and no more: the next title doesn't wait.
        await state.start(for: ["s1", "s2"])
        #expect(ContinuousClock.now - opened >= PageBuilder.patience)
        let slept = naps.value
        await state.start(for: ["s1", "s2"])
        #expect(naps.value == slept && state.pending == ["s1"])
        // To play from the one that is asleep isn't settled by the other.
        var isOver = false
        let named = Task {
            await state.start(for: ["s1", "s2"], preferring: "s1")
            isOver = true
        }
        try await Task.sleep(for: .seconds(2))
        #expect(!isOver)
        // On that one alone: its sign-in is there once the wait is over. Nobody asks it twice.
        let own = Task {
            await state.start(for: ["s1"])
            return state.servers.map(\.client.token)
        }
        await gate.untilHeld(1)
        gate.open()
        #expect(await own.value == ["asleep", "awake"] && state.pending.isEmpty)
        await named.value
    }

    /// At home a router may not lead back to the server's https address: its http one has answered, and the other gets
    /// its moment. Play went on without that server, to a friend's far away, as the moment ended.
    @Test func aServerThatHasAnsweredIsWaitedFor() async throws {
        struct Home: HTTPTransport {
            let hasAnswered = Locked(false)
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                let url = request.url!
                if url.scheme == "https" { try await Task.sleep(for: .seconds(60)) }
                let info = PublicSystemInfo(id: "s2", serverName: "Home", version: "12")
                hasAnswered.value = true
                return (
                    try JSONEncoder().encode(info),
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                )
            }
        }
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AccountStore(
            file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        for (id, addresses) in [
            ("s1", ["https://friend.example.com"]), ("s2", ["http://home.local:8096", "https://home.example.com"]),
        ] {
            var server = account(id)
            server.addresses = addresses.map { URL(string: $0)! }
            server.baseURL = server.addresses[0]
            await store.add(server, token: id)
        }
        let home = Home()
        let state = model(store, transport: home) { nap in
            repeat { try? await Task.sleep(for: nap) } while !home.hasAnswered.value
        }
        await state.start(for: ["s1", "s2"])
        #expect(state.servers.map(\.client.token) == ["s1", "s2"] && state.pending.isEmpty)
    }

    /// A page opened while a server had yet to say who it is was made without its copy, and stood so for a minute.
    @Test func pagesMadeWithoutAServerAskAgainOnceItHasItsSignIn() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), fetch: { _ in [] })
        func film(_ server: String) -> BaseItem {
            var film = BaseItem(id: "\(server)-film", name: "Low Tide", serverID: server, type: .movie)
            film.productionYear = 2024
            return film
        }
        func servers(_ token: String?) -> [SignedInServer] {
            [("s1", "bristol"), ("s2", token)].map { id, token in
                let whole = film(id)
                return SignedInServer(
                    id: id, name: id,
                    client: JellyfinClient(
                        baseURL: URL(string: "https://\(id).example.com")!,
                        identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"), token: token, userID: "alex",
                        transport: FakeTransport { request in
                            guard request.value(forHTTPHeaderField: "Authorization")?.contains("Token=") == true
                            else { return (401, Data()) }
                            let one = String(decoding: try JSONEncoder().encode(whole), as: UTF8.self)
                            let isFilm = request.url?.path.hasSuffix("/\(id)-film") == true
                            return (200, Data((isFilm ? one : #"{"Items":[\#(one)],"TotalRecordCount":1}"#).utf8))
                        }))
            }
        }
        await home.replaceServers(servers(nil))
        let page = home.titlePages.page(MergedItem(serverID: "s1", item: film("s1")), home: nil)
        await page.load(servers: home.servers, down: [])
        #expect(page.loaded && page.answeringServers == ["s1"])
        let before = page.expiries
        await home.replaceServers(servers("edinburgh"))
        #expect(page.expiries == before + 1)
        await page.load(servers: home.servers, down: [])
        #expect(page.answeringServers == ["s1", "s2"])

        // Its sign-in was held back again while the app was away: this page has its copy.
        await home.replaceServers(servers(nil))
        await home.replaceServers(servers("edinburgh"))
        #expect(page.expiries == before + 1)
    }

    /// Without a network. Of one https address nothing is asked at launch: its certificate says who it is.
    @Test func withNoNetworkTheAppOpensAndSaysSoOnceTheServerWasAsked() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        var lan = account()
        lan.baseURL = URL(string: "http://192.168.1.20:8096")!
        lan.addresses = [lan.baseURL]
        await store.add(lan, token: "first")
        await store.add(account("s2"), token: "second")
        let transport = FakeTransport { _ in throw JellyfinError.unreachable }
        let state = model(store, transport: transport)
        await state.start()
        #expect(state.phase == .signedIn && state.servers.map(\.client.token) == [nil, "second"])
        #expect(transport.requests.map { $0.url?.host() } == ["192.168.1.20"])
        let health = ServerHealth(accounts: state)
        let home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), health: health)
        await home.replaceServers(Array(state.servers.prefix(1)))
        #expect(home.unreachableIDs == ["s1"] && home.allServersDown && !health.connecting && home.onlyDownloaded(nil) == true)
    }

    /// Try Again and a pull to refresh: a server that was away is asked who it is there and then, not at the next check.
    @Test func tryAgainAsksAServerThatWasAwayWhoItIs() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        var lan = account()
        lan.baseURL = URL(string: "http://192.168.1.20:8096")!
        lan.addresses = [lan.baseURL]
        await store.add(lan, token: "secret")
        let back = Locked(false)
        let transport = FakeTransport { _ in
            guard back.value else { throw JellyfinError.unreachable }
            return (200, try JSONEncoder().encode(PublicSystemInfo(id: "s1", serverName: "Home", version: "12")))
        }
        let state = model(store, transport: transport)
        await state.start()
        let health = ServerHealth(accounts: state)
        let home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), health: health, fetch: { _ in [] })
        await home.replaceServers(state.servers)
        health.setForeground(true)
        defer { health.setForeground(false) }
        #expect(home.allServersDown)
        back.value = true
        await home.refresh()
        #expect(state.servers.first?.client.token == "secret" && !home.allServersDown)
    }

    /// Opened on another network, whatever has the server's private address there is asked who it is and is sent nothing
    /// more, not even a request without the sign-in. Back home the server gets it again.
    @Test func aStrangersDeviceAtTheServersAddressNeverGetsTheSignIn() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        let lan = URL(string: "http://192.168.1.20:8096")!
        await store.add(Account(serverID: "s1", serverName: "Bristol", baseURL: lan, userID: "user-s1", userName: "alex", primaryImageTag: "face"),
            token: "secret")
        let there = Locked("a stranger's")
        let transport = FakeTransport { _ in
            (200, try JSONEncoder().encode(PublicSystemInfo(id: there.value, serverName: "Home", version: "12")))
        }
        let state = model(store, transport: transport)
        await state.start()
        let client = try #require(state.servers.first?.client)
        #expect(client.token == nil && state.unverified == ["s1"])
        let face = try #require(state.approvalPeople["s1"]?.picture)
        #expect(face.value(forHTTPHeaderField: "Authorization")?.contains("secret") == false)
        await #expect(throws: JellyfinError.unreachable) { try await client.item(id: "m1") }

        let health = ServerHealth(accounts: state)
        let home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), health: health, fetch: { _ in [] })
        await home.replaceServers(state.servers)
        health.setForeground(true)
        defer { health.setForeground(false) }
        there.value = "s1"
        await health.check()
        #expect(state.servers.first?.client.token == "secret" && home.failingIDs.isEmpty)
        // On the stranger's network again with the app still open: the next check takes it back.
        there.value = "a stranger's"
        await health.check()
        #expect(state.servers.first?.client.token == nil && home.failingIDs == ["s1"])
        #expect(transport.requests.allSatisfy { $0.url?.path() == "/System/Info/Public" && $0.value(forHTTPHeaderField: "Authorization") == nil })
    }

    /// The app was left and comes back, perhaps on another network: Home's refresh and the remote's sockets wait until
    /// what is at a plain http address has said who it is, asked once between them. At home nothing else changes.
    @Test(arguments: ["s1", "a stranger's"]) func theReturnWaitsForAServerOverHTTPToSayWhoItIs(there: String) async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        var lan = account()
        lan.baseURL = URL(string: "http://192.168.1.20:8096")!
        lan.addresses = [lan.baseURL]
        await store.add(lan, token: "first")
        await store.add(account("s2"), token: "second")
        let found = Locked("s1")
        let transport = FakeTransport { _ in
            (200, try JSONEncoder().encode(PublicSystemInfo(id: found.value, serverName: "Home", version: "12")))
        }
        let state = model(store, transport: transport)
        await state.start()
        let home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), health: ServerHealth(accounts: state))
        await home.replaceServers(state.servers)
        let sockets = FakeSockets()
        let remote = RemoteModel(servers: state.servers, open: sockets.open, sleep: { _ in try await Task.sleep(for: .seconds(60)) },
            defaults: testDefaults(suiteName: "return-\(UUID())")!)
        let (before, revision) = (transport.requests.count, state.serversRevision)

        found.value = there
        state.askAgain()
        async let refreshed: Void = home.refresh()
        async let connected: Void = remote.setActive(true)
        _ = await (refreshed, connected)
        await waitUntil { sockets.opened.count == (there == "s1" ? 2 : 1) }
        await remote.setActive(false)

        func paths(_ host: String?) -> [String?] { transport.requests.dropFirst(before).filter { $0.url?.host() == host }.map { $0.url?.path() } }
        // An https server's certificate says who it is.
        #expect(paths("s2.example.com").contains("/UserViews") && !paths("s2.example.com").contains("/System/Info/Public"))
        let atHome = paths(lan.baseURL.host())
        if there == "s1" {
            #expect(atHome.first == "/System/Info/Public" && atHome.filter { $0 == "/System/Info/Public" }.count == 1)
            #expect(atHome.contains("/UserViews") && atHome.contains("/Sessions"))
        } else {
            #expect(Set(atHome) == ["/System/Info/Public"] && sockets.opened.map { $0.request.url?.host() } == ["s2.example.com"])
            // Home again: the next refresh finds the server, with nothing to sign in to.
            found.value = "s1"
            await home.refresh()
            #expect(paths(lan.baseURL.host()).contains("/UserViews"))
        }
        #expect(state.serversRevision == revision && state.unverified.isEmpty)
    }

    /// Signed out in that same moment: the session is ended at the server, not at whatever has its address now.
    @Test(arguments: ["s1", "a stranger's"]) func signingOutOnTheReturnAsksWhoIsThereFirst(there: String) async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        var lan = account()
        lan.baseURL = URL(string: "http://192.168.1.20:8096")!
        lan.addresses = [lan.baseURL]
        await store.add(lan, token: "secret")
        let found = Locked("s1")
        let transport = FakeTransport { _ in
            (200, try JSONEncoder().encode(PublicSystemInfo(id: found.value, serverName: "Home", version: "12")))
        }
        let state = model(store, transport: transport)
        await state.start()
        found.value = there
        state.askAgain()
        await state.signOut(state.allAccounts)
        let asked = ["/System/Info/Public", "/System/Info/Public"], sent = there == "s1" ? asked + ["/Sessions/Logout"] : asked
        await waitUntil { transport.requests.count >= sent.count }
        #expect(transport.requests.map { $0.url?.path() } == sent)
    }

    /// Settings takes the address in use away: the one left is asked who it is before it gets the sign-in.
    @Test(arguments: ["s1", "a stranger's"]) func takingAwayTheAddressInUseAsksTheOther(there: String) async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        let lan = URL(string: "http://192.168.1.20:8096")!
        await store.add(account(), token: "secret")
        await store.addAddress(lan, toServer: "s1")
        let transport = FakeTransport { request in
            (200, try JSONEncoder().encode(PublicSystemInfo(id: request.url?.scheme == "https" ? "s1" : there, serverName: "Home", version: "12")))
        }
        let state = model(store, transport: transport)
        await state.start()
        #expect(state.servers.first?.client.baseURL == account().baseURL)
        await state.removeAddress(account().baseURL, fromServer: "s1")
        #expect(state.savedAccounts.first?.addresses == [lan])
        #expect(state.servers.first?.client.baseURL == lan && state.servers.first?.client.token == (there == "s1" ? "secret" : nil))
        await state.removeAddress(lan, fromServer: "s1")
        #expect(state.savedAccounts.first?.addresses == [lan])
    }

    /// The app left while its launch still asks: the health check's own wait ends there, the launch's gets its answer.
    @Test func leavingTheAppDoesNotCallOffTheLaunchsCheck() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        var lan = account()
        lan.baseURL = URL(string: "http://nas.local:8096")!
        lan.addresses = [lan.baseURL]
        await store.add(lan, token: "secret")
        let gate = GatedTransport(FakeTransport { _ in
            (200, try JSONEncoder().encode(PublicSystemInfo(id: "s1", serverName: "Home", version: "12")))
        })
        gate.hold { _ in true }
        let state = model(store, transport: gate)
        let launch = Task { await state.start() }
        await gate.untilHeld()
        let health = ServerHealth(accounts: state)
        let home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), health: health, fetch: { _ in [] })
        health.setForeground(true)
        await home.replaceServers(state.servers)
        await waitUntil { health.checking == ["s1"] }
        // Asked once between them.
        #expect(gate.held == 1)
        try await Task.sleep(for: .milliseconds(50))
        health.setForeground(false)
        gate.open()
        await launch.value
        #expect(state.servers.first?.client.token == "secret")
    }

    @Test func nobodySavedStartsFirstRunWithoutServers() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        let state = model(store)
        #expect(state.phase == .launching)
        await state.start()
        #expect(state.phase == .firstRun && state.servers.isEmpty)
    }

    @Test func aSavedSignInBuildsTheClientWithItsAddressTokenUserAndIdentity() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "accounts.json")
        let keychain = FakeKeychain()
        await AccountStore(file: file, credentials: CredentialStore(keychain: keychain)).add(account(), token: "token")
        let state = model(AccountStore(file: file, credentials: CredentialStore(keychain: keychain)))
        await state.start()
        #expect(state.phase == .signedIn && state.servers.count == 1)
        let server = try #require(state.servers.first)
        #expect(server.id == "s1" && server.name == "Bristol")
        #expect(server.client.baseURL == account().baseURL && server.client.token == "token")
        #expect(server.client.userID == "user-s1" && server.client.identity.deviceID == "phone")
    }

    @Test func anAccountWhoseTokenIsGoneIsLeftOut() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "accounts.json")
        try JSONEncoder().encode([account()]).write(to: file)
        let state = model(AccountStore(file: file, credentials: CredentialStore(keychain: FakeKeychain())))
        await state.start()
        #expect(state.phase == .firstRun && state.servers.isEmpty)
    }

    @Test func signingInThroughFirstRunSavesTheAccountAndPublishesItsServer() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        let transport = FakeTransport { request in
            switch request.url?.path {
            case "/System/Info/Public": (200, Fixture.data("public-info.json"))
            case "/Users/AuthenticateByName": (200, Fixture.data("auth.json"))
            default: (404, Data())
            }
        }
        let state = model(store, transport: transport)
        await state.start()
        let revision = state.serversRevision
        var finishes = 0
        let firstRun = state.makeFirstRun(from: .enterAddress, openSignInPage: { _ in Page() }, finish: { finishes += 1 })
        firstRun.address = "https://jellyfin.example.com"
        await firstRun.next()
        firstRun.username = "alex"
        await firstRun.next()
        firstRun.password = "secret"
        await firstRun.next()
        #expect(firstRun.step == .signedIn && state.phase == .firstRun)
        #expect(state.servers.count == 1 && finishes == 0)
        let server = try #require(state.servers.first)
        let saved = try #require(await store.accounts().first)
        #expect(firstRun.signedInAccount == saved)
        #expect(server.id == saved.serverID && server.client.userID == saved.userID)
        #expect(server.client.token == (await store.token(for: saved)))
        #expect(state.serversRevision > revision)
        #expect(transport.requests.contains { $0.url?.path == "/Users/AuthenticateByName" })
        firstRun.addAwayAddress()
        firstRun.address = "https://away.example.com"
        await firstRun.next()
        #expect(await store.accounts().first?.addresses.contains(URL(string: "https://away.example.com")!) == true)
        #expect(state.phase == .firstRun)
        await firstRun.next()
        #expect(state.phase == .signedIn && finishes == 1)
    }

    @Test func noDiscoveryGoesFromWelcomeToAnAddressAndBackToWelcome() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        let state = model(store)
        await state.start()
        let firstRun = state.makeFirstRun(from: .welcome, openSignInPage: { _ in Page() }, finish: {})
        await firstRun.next()
        #expect(firstRun.path == [.welcome, .enterAddress])
        firstRun.back()
        #expect(firstRun.step == .welcome && !firstRun.canGoBack)
        firstRun.go(to: .chooseServer)
        await firstRun.runDiscovery(rounds: 1)
        #expect(firstRun.step == .chooseServer && !firstRun.searching && firstRun.discovered.isEmpty)
    }

    @Test func addingAnotherServerWithoutDiscoveryClearsTheFieldsAndStartsAtAnAddress() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        let state = model(store)
        await state.start()
        let firstRun = state.makeFirstRun(from: .signedIn, openSignInPage: { _ in Page() }, finish: {})
        firstRun.address = "old.example.com"
        firstRun.username = "alex"
        firstRun.password = "secret"
        firstRun.error = "Try again"
        firstRun.addAnotherServer()
        #expect(firstRun.path == [.enterAddress] && !firstRun.canGoBack)
        #expect(firstRun.address.isEmpty && firstRun.username.isEmpty && firstRun.password.isEmpty)
        #expect(firstRun.error == nil && firstRun.selectedServer == nil && firstRun.addressState == .idle)
    }

    @Test(arguments: [true, false])
    func addingAServerFromSettingsRetriesOnTheSameStepAndKeepsTheSignedInPhase(keychainWrote: Bool) async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let keychain = FakeKeychain()
        let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: keychain))
        await store.add(account("s2"), token: "saved")
        keychain.addSucceeds = keychainWrote
        let attempts = Mutex(0)
        let transport = FakeTransport { request in
            switch request.url?.path {
            case "/System/Info/Public": return (200, Fixture.data("public-info.json"))
            case "/Users/AuthenticateByName":
                return attempts.withLock {
                    $0 += 1
                    return $0 == 1 ? (401, Data()) : (200, Fixture.data("auth.json"))
                }
            default: return (404, Data())
            }
        }
        let state = model(store, transport: transport)
        await state.start()
        #expect(state.phase == .signedIn)
        var finishes = 0
        let flow = state.makeFirstRun(from: .enterAddress, openSignInPage: { _ in Page() }, finish: { finishes += 1 })
        flow.address = "http://jellyfin.local:8096"
        await flow.next()
        flow.username = " "
        await flow.submitCredentials()
        #expect(flow.step == .username && !flow.canSubmitCredentials && attempts.withLock { $0 } == 0)
        flow.username = "alex"
        flow.password = "wrong"
        await flow.submitCredentials()
        #expect(flow.step == .username && flow.error == "The username or password is incorrect.")
        #expect(flow.password.isEmpty && flow.canSubmitCredentials)
        #expect(state.phase == .signedIn && state.servers.count == 1)
        await flow.submitCredentials()
        #expect(flow.step == .signedIn && flow.needsAwayAddress && finishes == 0)
        #expect(flow.error == (keychainWrote ? nil : FirstRunPresentation.signInNotSaved))
        #expect(state.phase == .signedIn && state.servers.count == 2)
    }

    @Test func aSecondPersonOnARenamedServerKeepsItsNameAndAddresses() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        var first = account("s1")
        first.addresses = [first.baseURL, URL(string: "https://away.example.com")!]
        await store.add(first, token: "first")
        await store.rename(server: "s1", to: "Home")
        let transport = FakeTransport { request in
            switch request.url?.path {
            case "/System/Info/Public": (200, Fixture.data("public-info.json"))
            case "/Users/AuthenticateByName": (200, Fixture.data("auth.json"))
            default: (404, Data())
            }
        }
        let state = model(store, transport: transport)
        await state.start()
        let firstRun = state.makeFirstRun(from: .enterAddress, openSignInPage: { _ in Page() }, finish: {})
        firstRun.address = "https://jellyfin.example.com"
        await firstRun.next()
        firstRun.username = "alex"
        await firstRun.next()
        firstRun.password = "secret"
        await firstRun.next()
        let second = try #require(await store.accounts().first { $0.id != first.id })
        #expect(second.serverName == "Home")
        #expect(second.addresses == [first.baseURL, URL(string: "https://away.example.com")!, URL(string: "https://jellyfin.example.com")!])
    }

    @Test func firstRunCancelsBackToTheAppOnlyOnceAServerIsSignedIn() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        let transport = FakeTransport { request in
            switch request.url?.path {
            case "/System/Info/Public": (200, Fixture.data("public-info.json"))
            case "/Users/AuthenticateByName": (200, Fixture.data("auth.json"))
            default: (404, Data())
            }
        }
        let state = model(store, transport: transport)
        await state.start()
        state.endFirstRun()
        #expect(state.phase == .firstRun)
        let firstRun = state.makeFirstRun(from: .enterAddress, openSignInPage: { _ in Page() }, finish: {})
        firstRun.address = "https://jellyfin.example.com"
        await firstRun.next()
        firstRun.username = "alex"
        await firstRun.next()
        firstRun.password = "secret"
        await firstRun.next()
        firstRun.addAnotherServer()
        #expect(state.phase == .firstRun && !firstRun.canGoBack)
        state.endFirstRun()
        #expect(state.phase == .signedIn)
    }

    /// The phone's flow: a lost poll is asked again, Back leaves no old code, and a cancelled request is no error.
    @Test func quickConnectKeepsPollingThroughADropAndForgetsItsCodeOnBack() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        let polls = Mutex(0)
        let transport = FakeTransport { request in
            switch request.url?.path {
            case "/System/Info/Public": return (200, Fixture.data("public-info.json"))
            case "/QuickConnect/Initiate": return (200, Fixture.data("quickconnect-initiate.json"))
            case "/Users/AuthenticateWithQuickConnect": return (200, Fixture.data("auth.json"))
            case "/QuickConnect/Connect":
                let n = polls.withLock { $0 += 1; return $0 }
                // The first poll drops; from the second flow on, every poll does, until Back.
                if n == 1 || n > 100 { throw JellyfinError.unreachable }
                return (200, Fixture.data(n >= 3 ? "quickconnect-state.json" : "quickconnect-initiate.json"))
            default: return (404, Data())
            }
        }
        let state = model(store, transport: transport)
        await state.start()
        let firstRun = state.makeFirstRun(from: .enterAddress, openSignInPage: { _ in Page() }, finish: {})
        firstRun.address = "https://jellyfin.example.com"
        await firstRun.next()
        await firstRun.startQuickConnect()
        #expect(firstRun.step == .signedIn && firstRun.error == nil && polls.withLock { $0 } == 3)

        let again = state.makeFirstRun(from: .enterAddress, openSignInPage: { _ in Page() }, finish: {})
        again.address = "https://jellyfin.example.com"
        await again.next()
        polls.withLock { $0 = 100 }
        let polling = Task { await again.startQuickConnect() }
        while again.quickConnectCode == nil { await Task.yield() }
        polling.cancel()
        again.back()
        await polling.value
        #expect(again.step == .username && again.quickConnectCode == nil && again.error == nil)
    }

    @Test func anAwayAddressTypedBareTriesHTTPAndAMistypedOneSaysSo() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        await store.add(account(), token: "token")
        let transport = FakeTransport { request in
            if request.url?.scheme == "https" { throw JellyfinError.unreachable }
            return request.url?.path == "/System/Info/Public" ? (200, Fixture.data("public-info.json")) : (404, Data())
        }
        let state = model(store, transport: transport)
        await state.start()
        let firstRun = state.makeFirstRun(from: .signedIn, openSignInPage: { _ in Page() }, finish: {})
        firstRun.addAwayAddress(for: account())
        firstRun.address = "http://"
        await firstRun.next()
        #expect(firstRun.addressState == .failed(JellyfinError.invalidAddress.message))
        firstRun.address = "nas.tailnet.ts.net:8096"
        await firstRun.next()
        #expect(firstRun.awayAdded)
        #expect(await store.accounts().first?.addresses.contains(URL(string: "http://nas.tailnet.ts.net:8096")!) == true)
    }

    /// What the Mac's library asks of it: Switch User keeps the servers in the order first signed in to, whoever is in
    /// use; the store read again after a change made beside it; and one person signed out leaves the others on that
    /// server.
    @Test func switchingPersonKeepsTheServersOrderAndOnePersonSignsOutAlone() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        let robin = Account(serverID: "s1", serverName: "Bristol", baseURL: URL(string: "https://s1.example.com")!,
            userID: "robin-s1", userName: "Robin", primaryImageTag: nil)
        let away = Account(serverID: "s2", serverName: "Edinburgh", baseURL: URL(string: "https://s2.example.com")!,
            userID: "robin-s2", userName: "Robin", primaryImageTag: nil)
        for person in [account("s1"), account("s2"), away, robin] { await store.add(person, token: "T-\(person.userID)") }
        let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "accounts-\(UUID().uuidString)")))
        let transport = FakeTransport { _ in (204, Data()) }
        let state = SignedInAccounts(accounts: store, identity: ClientIdentity(deviceID: "mac", deviceName: "Mac"),
            transport: transport, prefs: prefs, discover: nil, sleep: { _ in await Task.yield() })
        await state.reload()
        #expect(state.phase == .signedIn && state.currentPerson == "alex")
        #expect(state.savedAccounts.map(\.id) == ["s1/user-s1", "s2/user-s2"])

        // Robin came to the first server after the other: the servers still come in their own order.
        await state.switchUser(to: "robin")
        #expect(state.savedAccounts.map(\.id) == ["s1/robin-s1", "s2/robin-s2"] && state.servers.map(\.id) == ["s1", "s2"])
        #expect(state.currentPerson == "Robin" && state.people.map(\.name) == ["alex", "Robin"])

        await store.rename(server: "s2", to: "Coast")
        await state.reload()
        #expect(state.servers.map(\.name) == ["Bristol", "Coast"])

        await state.signOut([robin, away])
        #expect(state.allAccounts.map(\.id) == ["s1/user-s1", "s2/user-s2"] && state.phase == .signedIn)
        #expect(state.servers.first?.client.userID == "user-s1")
        await waitUntil { transport.requests.filter { $0.url?.path == "/Sessions/Logout" }.count == 2 }
        await state.signOut(state.allAccounts)
        #expect(state.servers.isEmpty && state.phase == .firstRun)
    }

    /// The sockets close as the servers change. Closed while its server ended the session, one took Jellyfin down with it.
    /// A server that says nothing holds nobody up for long, and one that was away already not at all: it has no socket.
    @Test(arguments: ["answers", "silent", "away"])
    func theServersGoOnceTheSignOutIsAnswered(server: String) async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AccountStore(
            file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        // At a plain http address a server counts as there once it has said who it is.
        let address = try #require(URL(string: server == "away" ? "http://nas.local:8096" : "https://s1.example.com"))
        let alex = Account(
            serverID: "s1", serverName: "Bristol", baseURL: address, userID: "alex", userName: "Alex",
            primaryImageTag: nil)
        await store.add(alex, token: "first")
        let transport = GatedTransport(
            FakeTransport { _ in
                guard server != "away" else { throw URLError(.cannotConnectToHost) }
                return (204, Data())
            })
        let defaults = try #require(testDefaults(suiteName: "accounts-\(UUID().uuidString)"))
        let state = SignedInAccounts(
            accounts: store, identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"), transport: transport,
            prefs: Preferences(defaults: defaults), discover: nil, sleep: { _ in })
        await state.start()
        #expect(state.savedAccounts.map(\.serverID) == ["s1"])
        transport.hold { _ in true }
        var answered = false
        let answer = Task {
            await transport.untilHeld()
            guard server != "silent" else { return }
            // Far off for the one that was away: whoever waits for it is still here then.
            try? await Task.sleep(for: server == "away" ? .seconds(10) : .milliseconds(50))
            answered = true
            transport.open()
        }
        await Waits.$pace.withValue(server == "silent" ? 0.01 : 30) { await state.signOut(state.allAccounts) }
        #expect(state.savedAccounts.isEmpty && answered == (server == "answers"))
        answer.cancel()
        await answer.value
        transport.open()
    }

    /// Signed out of the last server, nothing says who was here. A person's own searches go as they do, and the settings stay.
    @Test func theLastSignOutLeavesNoTraces() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        await store.add(account("s1"), token: "first")
        let defaults = try #require(testDefaults(suiteName: #function))
        defer { defaults.removePersistentDomain(forName: #function) }
        let state = SignedInAccounts(accounts: store, identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"),
            transport: FakeTransport { _ in (204, Data()) }, prefs: Preferences(defaults: defaults), discover: nil, sleep: { _ in })
        await state.start()
        let name = try #require(state.currentPerson)
        RecentSearches(defaults: defaults, person: name).add("lighthouse")
        Preferences(defaults: defaults).ownerName = name
        Preferences(defaults: defaults).rememberStreamRate(8_000_000, for: "s1")
        let kept = [Preferences.Key.currentPerson, .lastPlayback, .serversLastReached, .rememberedTargets, .lastRemoteDestination]
        for key in kept { defaults.set("Lighthouse", forKey: key.rawValue) }
        defaults.set(false, forKey: Preferences.Key.hideSpoilers.rawValue)
        await state.signOut(state.allAccounts)
        let left = defaults.persistentDomain(forName: #function) ?? [:]
        #expect(Array(left.keys) == [Preferences.Key.hideSpoilers.rawValue])
    }

    @Test func twoAccountsKeepTheStoresOrderAndSkipAnUnsignedAccountBetweenThem() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "accounts.json")
        try JSONEncoder().encode([account("s2"), account("unsigned"), account("s1")]).write(to: file)
        let store = AccountStore(file: file, credentials: CredentialStore(keychain: FakeKeychain()))
        await store.add(account("s2"), token: "second")
        await store.add(account("s1"), token: "first")
        let state = model(store)
        await state.start()
        #expect(state.servers.map(\.id) == ["s2", "s1"])
        #expect(state.servers.map(\.client.token) == ["second", "first"])
        #expect(state.phase == .signedIn)
    }
}
