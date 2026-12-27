import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

private let bristol = DiscoveredServer(id: "s1", name: "Bristol", address: URL(string: "http://192.168.1.20:8096")!)
private let edinburgh = DiscoveredServer(
    id: "s2", name: "Edinburgh", address: URL(string: "https://jellyfin.example.com")!)

/// Kinofin on an iPhone. `network`: what the search comes to there, nil while iOS doesn't allow it.
@MainActor private struct Phone {
    let folder: URL
    let accounts: AccountStore
    let session: SignedInAccounts
    let network: Locked<[DiscoveredServer]?>

    init(_ network: [DiscoveredServer]?, _ transport: any HTTPTransport = server(standardRoutes)) throws {
        folder = try scratchFolder()
        self.network = Locked(network)
        accounts = AccountStore(
            file: folder.appending(path: "accounts.json"),
            credentials: CredentialStore(keychain: FakeKeychain(), service: "t"))
        session = SignedInAccounts(
            accounts: accounts, identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), transport: transport,
            prefs: Preferences(defaults: testDefaults(suiteName: "server-list-\(UUID().uuidString)")!),
            discover: { [network = self.network] _, _ in network.value }, sleep: { _ in await Task.yield() })
    }

    func firstRun(from step: FirstRunModel.Step = .welcome, newPerson: Bool = false) -> FirstRunModel {
        session.makeFirstRun(
            from: step, newPerson: newPerson, openSignInPage: { _ in FakeSignInPage() }, finish: {})
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

@MainActor private func shown(_ model: FirstRunModel) -> FirstRunPresentation {
    FirstRunPresentation(model: model, servers: [], idiom: .phone)
}

/// The list's page, with `answer` as what one round of the search comes to, and `heard` as who answers before it is over.
@MainActor private func looking(
    hearing heard: Locked<[DiscoveredServer]> = Locked([]),
    _ answer: @escaping @Sendable () async -> [DiscoveredServer]?
) -> FirstRunModel {
    FirstRunModel(
        start: .chooseServer, identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"),
        transport: server(standardRoutes),
        prefs: Preferences(defaults: testDefaults(suiteName: "server-list-\(UUID().uuidString)")!),
        discover: { _, tell in
            for server in heard.value { await tell(server) }
            return await answer()
        }, sleep: { _ in await Task.yield() }, signedIn: { _, _ in }, finish: {},
        openSignInPage: { _ in FakeSignInPage() })
}

@MainActor private func signIn(_ model: FirstRunModel) async {
    model.username = "alex"
    await model.next()
    model.password = "secret"
    await model.next()
}

/// The first step on iPhone and iPad, which is the Mac's: the servers found on this network.
@MainActor @Suite struct FirstRunServerListTests {
    @Test func oneTapOnAFoundServerGoesOnToSigningIn() async throws {
        let transport = GatedTransport(server(standardRoutes))
        let phone = try Phone([bristol, edinburgh], transport)
        defer { phone.remove() }
        let model = phone.firstRun()
        await model.next()
        #expect(model.path == [.welcome, .chooseServer] && model.canGoBack)
        #expect(shown(model).title == "Choose a Server" && shown(model).lede == nil && shown(model).found.isEmpty)

        await model.runDiscovery(rounds: 1)
        #expect(shown(model).found.map(\.name) == ["Bristol", "Edinburgh"])
        #expect(shown(model).found.map(\.address) == ["192.168.1.20:8096", "jellyfin.example.com"])
        #expect(shown(model).asked == nil)

        transport.hold { $0.url?.path == "/System/Info/Public" }
        model.selectedServer = model.discovered.first
        let tap = Task { await model.next() }
        await transport.untilHeld()
        // The spinner is in the row that was tapped.
        #expect(shown(model).asked == "s1")
        transport.open()
        await tap.value
        #expect(model.step == .username && model.serverURL == bristol.address && shown(model).asked == nil)
    }

    /// A row comes with its server's reply, a few milliseconds after the question, and the round goes on for the others.
    /// What the page said about the local network goes at the same time: Kinofin may ask.
    @Test func aServerIsListedAsItAnswers() async throws {
        let (network, heard, over) = (Locked<[DiscoveredServer]?>(nil), Locked<[DiscoveredServer]>([]), Locked(true))
        let model = looking(hearing: heard) {
            await waitUntil { over.value }
            return network.value
        }
        await model.runDiscovery(rounds: 2)
        try #require(model.needsLocalNetwork)

        (network.value, heard.value, over.value) = ([bristol, edinburgh], [bristol], false)
        let search = Task { await model.runDiscovery(rounds: 1) }
        await waitUntil { !model.discovered.isEmpty }
        #expect(model.discovered == [bristol] && model.refusal == nil && model.searching)
        over.value = true
        await search.value
        #expect(model.discovered == [bristol, edinburgh])
    }

    /// One reply says nothing about the others: until the round is over the rows from before stay as they are, and a
    /// server that is here already gets none.
    @Test func aReplyTakesNoRowAway() async throws {
        let moved = DiscoveredServer(id: "s1", name: "Bristol", address: URL(string: "http://10.0.0.5:8096")!)
        let leeds = DiscoveredServer(id: "s3", name: "Leeds", address: URL(string: "http://10.0.0.6:8096")!)
        let (network, heard) = (Locked([edinburgh, bristol]), Locked<[DiscoveredServer]>([]))
        let (asked, over) = (Locked(0), Locked(true))
        let model = looking(hearing: heard) {
            asked.value += 1
            await waitUntil { over.value }
            return network.value
        }
        model.excludedServerIDs = ["s3"]
        await model.runDiscovery(rounds: 1)
        try #require(model.discovered == [edinburgh, bristol])

        (network.value, heard.value, over.value) = ([leeds, moved], [leeds, moved], false)
        let search = Task { await model.runDiscovery(rounds: 1) }
        await waitUntil { asked.value == 2 }
        #expect(model.discovered == [edinburgh, bristol])
        over.value = true
        await search.value
        #expect(model.discovered == [moved])
    }

    /// Nobody caused this silence: no red words, no report, and the way back to the list stays open.
    @Test func nothingFoundOpensTheAddressStepOnce() async throws {
        let phone = try Phone([])
        defer { phone.remove() }
        let model = phone.firstRun()
        await model.next()
        await model.runDiscovery(rounds: 3)
        #expect(model.path == [.welcome, .chooseServer, .enterAddress])
        #expect(model.refusal == nil && !model.offersDiagnostics && model.address.isEmpty)
        model.back()
        await model.runDiscovery(rounds: 3)
        #expect(model.step == .chooseServer)
    }

    /// iOS refuses the first question while it asks about the local network, and the app is stopped in front of that.
    /// Not allowed, the page says where to allow it; allowed, in the alert or later in Settings, the list fills.
    @Test func refusedSaysWhereToAllowItAndAllowedFindsTheServer() async throws {
        let phone = try Phone(nil)
        defer { phone.remove() }
        let model = phone.firstRun()
        await model.next()
        await model.runDiscovery(rounds: 1)
        #expect(model.step == .chooseServer && model.refusal == nil)

        await model.runDiscovery(rounds: 2)
        let refused = shown(model)
        #expect(refused.step == .chooseServer && refused.error == FirstRunModel.localNetworkRefused)
        #expect(refused.needsLocalNetwork && refused.searchRefused && !refused.offersDiagnostics)

        phone.network.value = [bristol]
        await model.recheck()
        #expect(model.step == .chooseServer)
        await model.runDiscovery(rounds: 1)
        #expect(shown(model).error == nil && shown(model).found.map(\.name) == ["Bristol"])
    }

    /// Share Diagnostics comes with the second failure in a row. What the search comes to by itself is none.
    @Test func theSearchCountsAsNoFailure() async throws {
        let phone = try Phone([], FakeTransport { _ in throw JellyfinError.unreachable })
        defer { phone.remove() }
        let model = phone.firstRun(from: .chooseServer)
        model.go(to: .enterAddress)
        model.address = "192.168.1.20:8096"
        await model.next()
        #expect(model.refusal != nil && !model.offersDiagnostics)

        model.back()
        await model.runDiscovery(rounds: 1)
        #expect(model.step == .enterAddress && model.refusal == nil)
        model.back()
        phone.network.value = nil
        await model.runDiscovery(rounds: 4)
        #expect(model.needsLocalNetwork && !model.offersDiagnostics)

        // A server that was tapped and doesn't answer is one.
        phone.network.value = [bristol]
        await model.runDiscovery(rounds: 1)
        #expect(model.refusal == nil)
        model.selectedServer = bristol
        await model.next()
        #expect(model.step == .chooseServer && model.offersDiagnostics && !shown(model).searchRefused)
    }

    /// The app left, or the page: the question under way ends, and nothing more is asked until it is back. The spinner
    /// belongs to the search that is on then, so the one that ends leaves it alone.
    @Test func theSearchStopsWhenItIsLeft() async throws {
        let asked = Locked(0)
        let model = looking {
            asked.value += 1
            try? await Task.sleep(for: .seconds(600))
            return []
        }
        for round in 1...2 {
            let search = Task { await model.runDiscovery() }
            await waitUntil { asked.value == round }
            #expect(model.searching)
            search.cancel()
            await search.value
            #expect(asked.value == round && model.searching && model.step == .chooseServer)
        }
    }

    /// Not allowed, it goes on asking for when it is, but the page shows no spinner beside what to allow.
    @Test func refusedTheSearchGoesOnWithoutASpinner() async throws {
        let asked = Locked(0)
        let model = looking {
            asked.value += 1
            if asked.value > 2 { try? await Task.sleep(for: .seconds(600)) }
            return nil
        }
        let search = Task { await model.runDiscovery() }
        await waitUntil { asked.value == 3 }
        #expect(model.searching && shown(model).searchRefused && !shown(model).searching)
        search.cancel()
        await search.value
    }

    /// Signed in to a server, the list has it no more: neither after Add Another Server nor in Settings. For somebody
    /// else on one of them, the others are still to add.
    @Test func theListLeavesOutTheServersAlreadyHere() async throws {
        let sam = Data(#"{"User":{"Name":"sam","ServerId":"s1","Id":"u2"},"AccessToken":"T2","ServerId":"s1"}"#.utf8)
        let isSam = Locked(false)
        let phone = try Phone(
            [bristol, edinburgh],
            FakeTransport { request in
                let path = request.url?.path ?? ""
                if path == "/Users/AuthenticateByName", isSam.value { return (200, sam) }
                return standardRoutes[path] ?? (404, Data())
            })
        defer { phone.remove() }
        await phone.accounts.add(
            Account(
                serverID: "s2", serverName: "Edinburgh", baseURL: edinburgh.address, userID: "u1", userName: "alex",
                primaryImageTag: nil), token: "T1")
        await phone.session.start()
        let model = phone.firstRun(from: .chooseServer)
        await model.runDiscovery(rounds: 1)
        #expect(model.discovered == [bristol])
        model.selectedServer = bristol
        await model.next()
        await signIn(model)
        try #require(model.step == .signedIn)
        model.addAnotherServer()
        await model.runDiscovery(rounds: 1)
        #expect(model.discovered.isEmpty)

        isSam.value = true
        let added = phone.firstRun(from: .username, newPerson: true)
        added.signIn(to: try #require(phone.session.savedAccounts.first { $0.serverID == "s1" }))
        await added.checkServer()
        (added.username, added.password) = ("sam", "secret")
        await added.submitCredentials()
        try #require(added.step == .signedIn)
        added.addAnotherServer()
        await added.runDiscovery(rounds: 1)
        #expect(added.discovered == [edinburgh])
    }

    /// Back in the app on another network, the list is what is there now. A row kept the address it first came with for
    /// as long as the page stood open, and every tap on it failed. Rows keep their places, and new ones come last.
    @Test func backInTheAppTheListIsWhatIsThereNow() async throws {
        let moved = DiscoveredServer(id: "s1", name: "Bristol", address: URL(string: "http://10.0.0.5:8096")!)
        let leeds = DiscoveredServer(id: "s3", name: "Leeds", address: URL(string: "http://10.0.0.6:8096")!)
        let phone = try Phone([edinburgh, bristol])
        defer { phone.remove() }
        let model = phone.firstRun(from: .chooseServer)
        await model.runDiscovery(rounds: 1)
        // Selected on the Mac, a row goes along, or is selected no more.
        model.selectedServer = bristol
        phone.network.value = [leeds, moved, edinburgh]
        await model.runDiscovery(rounds: 1)
        #expect(model.discovered == [edinburgh, moved, leeds] && model.selectedServer == moved)
        phone.network.value = [leeds]
        await model.runDiscovery(rounds: 1)
        #expect(model.discovered == [leeds] && model.selectedServer == nil)
    }

    /// The rows stay up until the new search has found a server, or none twice: Wi-Fi can be back later than Kinofin.
    /// None changes while it is asked, or its certificate asked about.
    @Test func theRowsStayUntilTheNextSearchKnowsBetter() async throws {
        let transport = GatedTransport(server(standardRoutes))
        let phone = try Phone([bristol], transport)
        defer { phone.remove() }
        let model = phone.firstRun(from: .chooseServer)
        await model.runDiscovery(rounds: 1)
        phone.network.value = []
        await model.runDiscovery(rounds: 1)
        #expect(model.discovered == [bristol])

        transport.hold { $0.url?.path == "/System/Info/Public" }
        model.selectedServer = bristol
        let tap = Task { await model.next() }
        await transport.untilHeld()
        await model.runDiscovery(rounds: 2)
        #expect(model.discovered == [bristol] && shown(model).asked == "s1" && model.step == .chooseServer)
        transport.open()
        await tap.value
        #expect(model.step == .username && model.serverURL == bristol.address)

        model.back()
        // Nor while its certificate is asked about: a row that went took the question along.
        model.question = CertificateQuestion(
            url: bristol.address, certificate: ServerCertificate(name: "bristol", expires: nil, fingerprint: "aa"))
        await model.runDiscovery(rounds: 2)
        #expect(model.discovered == [bristol] && model.question != nil && model.step == .chooseServer)
        model.question = nil
        await model.runDiscovery(rounds: 2)
        #expect(model.discovered.isEmpty && model.selectedServer == nil && model.step == .enterAddress)
    }

    /// A server that is here already has no row, and its answer says nothing about the others: with Bristol first to
    /// answer, Edinburgh's row went, and the page moved on to an address by itself three seconds later.
    @Test func aServerAlreadyHereTakesNoRowAway() async throws {
        let network = Locked([bristol, edinburgh])
        let model = looking { network.value }
        model.excludedServerIDs = ["s1"]
        await model.runDiscovery(rounds: 1)
        try #require(model.discovered == [edinburgh])
        network.value = [bristol]
        await model.runDiscovery(rounds: 1)
        #expect(model.discovered == [edinburgh] && model.step == .chooseServer)
        // Not there a second time either, it is gone.
        await model.runDiscovery(rounds: 2)
        #expect(model.discovered.isEmpty && model.step == .enterAddress)
    }

    /// On a cable and on Wi-Fi a server answers from two addresses, whichever is first: its row keeps one while the
    /// page is open.
    @Test func aServerWithTwoAddressesKeepsOneOfThem() async throws {
        let wireless = DiscoveredServer(id: "s1", name: "Bristol", address: URL(string: "http://192.168.1.21:8096")!)
        let round = Locked(0)
        let model = looking {
            round.value += 1
            return round.value.isMultiple(of: 2) ? [wireless] : [bristol]
        }
        await model.runDiscovery(rounds: 2)
        #expect(round.value == 2 && model.discovered == [bristol])
    }

    /// Published as "192.168.1.20:8920", without "https://", by a server that speaks nothing else there. Typed, the
    /// same address worked.
    @Test func aFoundServerThatSpeaksOnlyHTTPSIsReached() async throws {
        let reply = Data(#"{"Address":"192.168.1.20:8920","Id":"s1","Name":"Bristol"}"#.utf8)
        let phone = try Phone(
            [try #require(ServerDiscovery.parse(reply, from: "192.168.1.20"))],
            FakeTransport { request in
                guard request.url?.scheme == "https" else { throw JellyfinError.unreachable }
                return standardRoutes[request.url?.path ?? ""] ?? (404, Data())
            })
        defer { phone.remove() }
        let model = phone.firstRun(from: .chooseServer)
        await model.runDiscovery(rounds: 1)
        model.selectedServer = model.discovered.first
        await model.next()
        #expect(model.step == .username && model.serverURL == URL(string: "https://192.168.1.20:8920"))
    }

    /// An address published without Jellyfin's port, as the instructions for its containers have it.
    @Test func aFoundServersPortIsGuessedAsATypedOnes() async throws {
        let phone = try Phone(
            [DiscoveredServer(id: "s1", name: "Bristol", address: URL(string: "http://192.168.1.20")!)],
            FakeTransport { request in
                guard request.url?.port == 8096 else { throw JellyfinError.unreachable }
                return standardRoutes[request.url?.path ?? ""] ?? (404, Data())
            })
        defer { phone.remove() }
        let model = phone.firstRun(from: .chooseServer)
        await model.runDiscovery(rounds: 1)
        model.selectedServer = model.discovered.first
        await model.next()
        #expect(model.step == .username && model.serverURL == bristol.address)
    }
}
