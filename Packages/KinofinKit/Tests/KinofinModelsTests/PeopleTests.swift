import Foundation
@testable import KinofinKit
@testable import KinofinModels
import KinofinTestSupport
import Testing

/// "alex@s1": alex, signed in to server s1.
private func account(_ signIn: String) -> Account {
    let parts = signIn.split(separator: "@").map(String.init)
    let names = ["s1": "Bristol", "s2": "Edinburgh"]
    return Account(serverID: parts[1], serverName: names[parts[1]] ?? parts[1], baseURL: URL(string: "https://\(parts[1]).example.com")!,
        userID: "\(parts[0])-\(parts[1])", userName: parts[0], primaryImageTag: nil)
}

@MainActor private final class Page: SignInPage {
    var isOpen = true
    func close() { isOpen = false }
}

/// Any number of servers ("s1.example.com" is s1), each signing in whoever asks.
private func servers(away: Locked<Set<String>> = Locked([])) -> FakeTransport {
    FakeTransport { request in
        let server = String(request.url?.host()?.prefix { $0 != "." } ?? "")
        if away.value.contains(server) { throw JellyfinError.unreachable }
        switch request.url?.path {
        case "/System/Info/Public":
            return (200, try JSONEncoder().encode(PublicSystemInfo(id: server, serverName: account("x@\(server)").serverName, version: "12.4.0")))
        case "/Users/AuthenticateByName":
            let name = try JSONDecoder().decode([String: String].self, from: request.httpBody ?? Data())["Username"] ?? ""
            return (200, Data(#"{"User":{"Name":"\#(name)","ServerId":"\#(server)","Id":"\#(name)-\#(server)"},"AccessToken":"T-\#(name)-\#(server)","ServerId":"\#(server)"}"#.utf8))
        case let path? where path.hasPrefix("/UserPlayedItems/"): return (200, try JSONEncoder().encode(UserData(played: true)))
        default: return (404, Data())
        }
    }
}

/// Who is using Kinofin: a person, whatever they are called on each of their servers, and only their servers.
@MainActor @Suite struct PeopleTests {
    let folder: URL
    let keychain = FakeKeychain()
    let prefs: Preferences
    var file: URL { folder.appending(path: "accounts.json") }
    var store: AccountStore { AccountStore(file: file, credentials: CredentialStore(keychain: keychain)) }

    init() throws {
        folder = try scratchFolder()
        prefs = Preferences(defaults: try #require(testDefaults(suiteName: "people-\(UUID().uuidString)")))
    }

    private func open(_ store: AccountStore, transport: any HTTPTransport = servers()) async -> SignedInAccounts {
        let state = SignedInAccounts(accounts: store, identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"),
            transport: transport, prefs: prefs, discover: nil, sleep: { _ in await Task.yield() })
        await state.start()
        return state
    }

    private func open(_ signIns: [String], transport: any HTTPTransport = servers()) async -> SignedInAccounts {
        let store = store
        for signIn in signIns { await store.add(account(signIn), token: "T-\(signIn)") }
        return await open(store, transport: transport)
    }

    /// accounts.json as builds up to 23 wrote it: nothing says whose a sign-in is.
    private func openOld(_ signIns: [String]) async throws -> SignedInAccounts {
        let credentials = CredentialStore(keychain: keychain)
        for signIn in signIns { _ = await credentials.save("T-\(signIn)", for: account(signIn).id) }
        let new = try JSONSerialization.jsonObject(with: JSONEncoder().encode(signIns.map(account))) as? [[String: Any]]
        let old = new?.map { $0.filter { $0.key != "person" } }
        try JSONSerialization.data(withJSONObject: try #require(old)).write(to: file)
        return await open(store)
    }

    /// What Signed In says beside who it is.
    @discardableResult
    private func signIn(_ signIn: String, _ state: SignedInAccounts, adding: Bool = false) async -> String? {
        let flow = state.makeFirstRun(from: .enterAddress, newPerson: adding, openSignInPage: { _ in Page() }, finish: {})
        let account = account(signIn)
        flow.address = account.baseURL.absoluteString
        await flow.next()
        flow.username = account.userName
        await flow.submitCredentials()
        #expect(flow.step == .signedIn)
        return flow.error
    }

    /// "alex: s1 s2", each person Switch User lists with the servers they have, the one in use marked.
    private func rows(_ state: SignedInAccounts) -> [String] {
        state.people.map { person in
            let servers = state.allAccounts.filter { $0.belongs(to: person.name) }.map(\.serverID)
            return "\(person.name)\(person.current ? "*" : ""): \(servers.joined(separator: " "))"
        }
    }

    /// Sam on a server Alex is on too, and Alex alone on another: chosen, Sam had Alex's films there, and what Sam
    /// watched was saved as Alex's.
    @Test func aPersonHasOnlyTheirOwnServers() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let transport = servers()
        let state = await open(["alex@s1", "alex@s2", "sam@s1"], transport: transport)
        #expect(rows(state) == ["alex*: s1 s2", "sam: s1"] && state.servers.map(\.id) == ["s1", "s2"])

        let revision = state.serversRevision
        await state.switchUser(to: "sam")
        #expect(state.servers.map(\.client.userID) == ["sam-s1"] && state.savedAccounts.map(\.id) == ["s1/sam-s1"])
        #expect(state.approvalPeople.mapValues(\.name) == ["s1": "sam"])
        #expect(state.currentPerson == "sam" && rows(state) == ["alex: s1 s2", "sam*: s1"] && state.serversRevision > revision)
        // A link to a title on Alex's other server says what to do.
        #expect(state.elsewhere("s2") == "This title is on Edinburgh, where sam isn’t signed in. Switch to alex to open it.")
        #expect(state.elsewhere("s1") == nil && state.elsewhere("unknown") == nil)
        // Chosen again, nothing starts over.
        await state.switchUser(to: "Sam")
        #expect(state.serversRevision == revision + 1 && state.switches == 1)

        // The app opened again is still Sam's; Alex is back as they were, and was never signed out.
        let again = await open(store, transport: transport)
        #expect(again.servers.map(\.client.userID) == ["sam-s1"])
        await again.switchUser(to: "Alex")
        #expect(again.servers.map(\.client.userID) == ["alex-s1", "alex-s2"] && again.servers.map(\.client.token) == ["T-alex@s1", "T-alex@s2"])
        #expect(!transport.requests.contains { $0.url?.path == "/Sessions/Logout" })
    }

    /// A server can answer after Switch User, and what it was asked for was the last person's, on a server both use
    /// too: Alex's season came to Sam's downloads.
    @Test func whatIsOnItsWayStaysThePersonsWhoAskedForIt() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = await open(["alex@s1", "alex@s2", "sam@s1"])
        let asked = state.servers
        func theirs() -> [Bool] { ["s1", "s2"].map { state.servers.hasSamePerson(as: asked, on: $0) } }
        #expect(theirs() == [true, true])
        await state.switchUser(to: "sam")
        #expect(theirs() == [false, false])
        await state.switchUser(to: "alex")
        #expect(theirs() == [true, true])
        // Where a tile's Download and a season's come through, in the iPhone's views, which these tests don't build.
        let line = try lines(in: "../../Sources/KinofinTouch", skipping: nil) {
            $0.contains("guard servers.hasSamePerson(as: asked, on: serverID) else")
        }
        #expect(line.count == 1)
    }

    /// Many people have another name on each server: they are one person, with both servers in one library.
    @Test func anotherNameOnAnotherServerIsTheSamePerson() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = await open([String]())
        await signIn("alex@s1", state)
        await signIn("asmith@s2", state)
        #expect(state.servers.map(\.client.userID) == ["alex-s1", "asmith-s2"] && rows(state) == ["alex*: s1 s2"])
        #expect(state.people.map(\.servers) == ["Bristol and Edinburgh"])

        // Somebody else on both, and Alex signing in there again as asmith: still Alex's.
        await signIn("robin@s1", state, adding: true)
        await signIn("rob@s2", state)
        #expect(rows(state) == ["alex: s1 s2", "robin*: s1 s2"] && state.servers.map(\.client.userID) == ["robin-s1", "rob-s2"])
        await signIn("asmith@s2", state)
        #expect(rows(state) == ["alex*: s1 s2", "robin: s1 s2"] && state.servers.map(\.client.userID) == ["alex-s1", "asmith-s2"])
    }

    /// Read from an accounts.json that doesn't say, once: nobody loses a server that was in their Home, and two people
    /// on one server are two people.
    @Test(arguments: [
        (["alex@s1", "asmith@s2"], ["alex*: s1 s2"]),
        (["alex@s1", "alex@s2", "sam@s1"], ["alex*: s1 s2", "sam: s1"]),
        (["alex@s1", "Alex@s2", "sam@s2", "Sam@s3"], ["alex*: s1 s2", "sam: s2 s3"]),
        (["alex@s1", "sam@s1", "sam@s2"], ["alex*: s1", "sam: s1 s2"]),
        // asmith is never on a server alex is on: alex, on all three.
        (["alex@s1", "asmith@s2", "asmith@s3"], ["alex*: s1 s2 s3"]),
        // Of two on a server alex isn't on, the one in use there is alex.
        (["alex@s1", "asmith@s2", "robin@s2"], ["alex*: s1 s2", "robin: s2"]),
        // In use on both, sam is somebody else all the same: asmith is still alex.
        (["alex@s1", "sam@s1", "sam@s2", "asmith@s2"], ["alex*: s1 s2", "sam: s1 s2"]),
    ] as [([String], [String])])
    func anOldFileKeepsEveryServerWithItsPerson(signIns: [String], people: [String]) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = try await openOld(signIns)
        #expect(rows(state) == people && people[0].hasSuffix(": " + state.servers.map(\.id).joined(separator: " ")))
        // Settled in the file: whoever is chosen later changes nothing about it.
        prefs.defaults.set(["s2": "robin-s2"], forKey: Preferences.Key.activeUsers.rawValue)
        #expect(rows(await open(store)) == people)
    }

    /// Build 23 with Robin in use on the second server: Robin is who the first person's Home had there.
    @Test func anOldFileGoesByWhoWasInUse() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        prefs.defaults.set(["s2": "robin-s2"], forKey: Preferences.Key.activeUsers.rawValue)
        prefs.currentPerson = "robin"
        let state = try await openOld(["alex@s1", "asmith@s2", "robin@s2"])
        #expect(state.servers.map(\.client.userID) == ["alex-s1", "robin-s2"])
        #expect(rows(state) == ["alex*: s1 s2", "asmith: s2"])
    }

    @Test func threePeopleEachHaveTheirOwnServers() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = await open(["alex@s1", "sam@s1", "robin@s1", "alex@s2", "robin@s3"])
        for (person, ids) in [("sam", ["s1"]), ("robin", ["s1", "s3"]), ("alex", ["s1", "s2"])] {
            await state.switchUser(to: person)
            #expect(state.servers.map(\.id) == ids && state.servers.allSatisfy { $0.client.userID == "\(person)-\($0.id)" })
        }
        // A name nobody has here changes nothing.
        await state.switchUser(to: "jo")
        #expect(state.currentPerson == "alex")
    }

    /// Whoever signs in is who the app is used as next: Sam's server, added while Alex is in use, is Sam's.
    @Test func aServerAddedAsSomebodyElseHereIsTheirs() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = await open(["alex@s1", "sam@s1"])
        await signIn("Sam@s2", state)
        #expect(rows(state) == ["alex: s1", "sam*: s1 s2"] && state.servers.map(\.client.userID) == ["sam-s1", "Sam-s2"])
    }

    /// Add User is always somebody else, by their own name: also with a sign-in Alex's Home was using, which is how two
    /// people on two servers become two. Then another server of theirs, whatever their name there.
    @Test func addUserIsAlwaysAPersonOfTheirOwn() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = try await openOld(["alex@s1", "robin@s2"])
        #expect(rows(state) == ["alex*: s1 s2"])
        let flow = state.makeFirstRun(from: .enterAddress, newPerson: true, openSignInPage: { _ in Page() }, finish: {})
        for signIn in ["robin@s2", "rob@s3"] {
            flow.address = account(signIn).baseURL.absoluteString
            await flow.next()
            flow.username = account(signIn).userName
            await flow.submitCredentials()
            #expect(flow.step == .signedIn && flow.error == nil && state.currentPerson == "robin")
            flow.addAnotherServer()
        }
        #expect(rows(state) == ["alex: s1", "robin*: s2 s3"])
    }

    /// Add User ends as Alex, whose sign-in the provider's page still had: nobody was added, and Sam no longer finds that
    /// out by himself. Not said of somebody new, nor where it brought a server, also to somebody who is here.
    @Test func addUserSaysThatNobodyWasAdded() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = await open(["alex@s1", "sam@s1"])
        #expect(await signIn("alex@s1", state, adding: true) == "alex was already signed in, so no user was added.")
        #expect(rows(state) == ["alex*: s1", "sam: s1"])
        #expect(await signIn("sam@s2", state, adding: true) == nil)
        #expect(await signIn("robin@s1", state, adding: true) == nil)
        #expect(await signIn("robin@s2", state) == nil)
        #expect(rows(state) == ["alex: s1", "sam: s1 s2", "robin*: s1 s2"])
    }

    /// The browser can still be signed in to Trakt as somebody else who uses Kinofin here, or who did: theirs was the account
    /// on offer, and what the next person watched went into their history.
    @Test func traktOpensInAPrivateWindow() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        // The pages that open it are the iPhone's and the Mac's own.
        for app in ["KinofinTouch", "KinofinUI"] {
            let opened = try lines(in: "../../Sources/\(app)", skipping: nil) { $0.contains("BrowserSession:") }
            #expect(opened.count == 1 && opened.allSatisfy { $0.contains("BrowserSession: .ephemeral") })
        }
    }

    /// The person using Kinofin signs in as somebody else on a server where they have another name: two people there
    /// now, and each has one sign-in on it.
    @Test func aPersonHasOneSignInOnAServer() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = await open([String]())
        await signIn("alex@s1", state)
        await signIn("asmith@s2", state)
        await signIn("alex@s2", state)
        #expect(rows(state) == ["alex*: s1 s2", "asmith: s2"] && state.servers.map(\.client.userID) == ["alex-s1", "alex-s2"])
    }

    /// Signing the current person out: the app is used as somebody who is still signed in, never as nobody.
    @Test func whoIsLeftUsesTheAppOnceTheCurrentPersonSignsOut() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = await open(["alex@s1", "alex@s2", "sam@s1"])
        await state.switchUser(to: "sam")
        await state.signOut(state.allAccounts.filter { $0.belongs(to: "sam") })
        #expect(state.phase == .signedIn && state.servers.map(\.id) == ["s1", "s2"] && rows(state) == ["alex*: s1 s2"])
        await state.signOut(state.allAccounts)
        #expect(state.phase == .firstRun && state.currentPerson == nil && state.people.isEmpty)
    }

    /// What somebody had beside Jellyfin goes with their last server, and what everybody shares with the last person.
    @Test func whoIsGoneIsToldOnceTheyAreOnNoServer() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = await open(["alex@s1", "alex@s2", "sam@s1"])
        var told: [String] = []
        state.onSignOut = { gone, nobodyLeft in told.append("\(gone.sorted()) \(nobodyLeft)") }
        await state.signOut(state.allAccounts.filter { $0.id == "s2/alex-s2" })
        await state.signOut(state.allAccounts.filter { $0.belongs(to: "alex") })
        await state.signOut(state.allAccounts)
        #expect(told == ["[] false", "[\"alex\"] false", "[\"sam\"] true"])
    }

    /// A new iPhone set up from a backup has the accounts and none of the sign-ins. Somebody whose sign-in is lost is on no
    /// list and can't sign out: they don't keep Seerr connected for the next person.
    @Test func aLostSignInIsNobodyLeft() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = store
        await store.add(account("sam@s1"), token: "T")
        keychain.deleteAll(service: CredentialStore.defaultService)
        await store.add(account("alex@s1"), token: "T")
        let state = await open(store)
        var told: [String] = []
        state.onSignOut = { gone, nobodyLeft in told.append("\(gone.sorted()) \(nobodyLeft)") }
        await state.signOut(state.allAccounts)
        #expect(told == ["[\"alex\"] true"])
    }

    private func settings(_ state: SignedInAccounts) -> SettingsModel {
        let defaults = testDefaults(suiteName: "people-settings-\(UUID().uuidString)")!
        return SettingsModel(accounts: state, remote: RemoteModel(servers: [], open: FakeSockets().open, defaults: defaults), defaults: defaults)
    }

    /// Home's face, Settings' first row and Switch User's tick are one person, also where their first server has them
    /// under another name.
    @Test func theFaceIsThePersonSwitchUserTicks() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = await open(["robin@s1", "alex@s2"])
        await state.switchUser(to: "alex")
        await signIn("asmith@s1", state)
        let settings = settings(state), shown = settings.presentation(version: "1.0")
        #expect(state.servers.first?.client.userID == "asmith-s1" && shown.person.name == "alex")
        #expect(shown.person == settings.people.first(where: \.current)?.face && shown.servers == "Bristol and Edinburgh")
        #expect(settings.serverRows.map(\.name) == ["Bristol", "Edinburgh"])
    }

    /// Switch User's Sign Out takes one person off each of their servers, with their downloads, and nobody else.
    @Test func onePersonSignsOut() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let transport = servers()
        let state = await open(["alex@s1", "sam@s1", "sam@s2"], transport: transport)
        let settings = settings(state)
        let downloads = TouchDownloads(store: DownloadStore(root: folder.appending(path: "downloads"), freeSpace: { 1_000_000_000_000 }),
            defaults: testDefaults(suiteName: "people-downloads-\(UUID().uuidString)")!, configuration: .ephemeral)
        let sam = try #require(settings.people.last)
        #expect(settings.signOutWords(sam, downloads: downloads, device: "iPhone").message == "This signs sam out of Bristol and Edinburgh.")
        downloads.freeze(["alex", "sam"].map { name in
            var manifest = DownloadManifest(itemID: name, serverID: "s1", sourceID: name, container: "mkv", total: 10)
            manifest.ownerUserID = "\(name)-s1"
            return Download(manifest: manifest, bytes: 10, state: .done)
        })
        #expect(settings.signOutWords(sam, downloads: downloads, device: "iPhone").message
            == "This signs sam out of Bristol and Edinburgh. sam’s downloads on this iPhone will be deleted.")

        await settings.signOut(sam, downloads: downloads)
        #expect(rows(state) == ["alex*: s1"] && state.servers.map(\.id) == ["s1"] && downloads.downloads.map(\.id) == ["s1/alex"])
        #expect(settings.lastSignOuts == 0)
        await waitUntil { transport.requests.filter { $0.url?.path == "/Sessions/Logout" }.count == 2 }

        // The last one out: Settings closes and slides away as it was, not with a person who has no name.
        let alex = settings.people
        await settings.signOut(alex[0], downloads: downloads)
        #expect(state.phase == .firstRun && state.people.isEmpty && settings.lastSignOuts == 1)
        #expect(settings.people == alex && settings.presentation(version: "1.0").person.name == "alex" && settings.serverRows.map(\.id) == ["s1"])
        await signIn("robin@s2", state)
        #expect(settings.people.map(\.name) == ["robin"] && settings.serverRows.map(\.id) == ["s2"])
    }

    /// Sign Out's question says that Trakt and Seerr go too when they do, and only then: with a person's last server their
    /// Trakt, with the last person Seerr.
    @Test func signOutSaysWhenTraktAndSeerrGoToo() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = await open(["alex@s1", "alex@s2", "sam@s1", "robin@s1"])
        let saved = Locked<String?>(nil)
        let trakt = TraktModel(
            app: testTraktApp, secret: { saved.value }, setSecret: { saved.value = $0 },
            transport: FakeTransport(TraktTestServer().handle), servers: { [] }, defaults: prefs.defaults,
            queueFolder: folder)
        for person in ["sam", "alex"] {
            await trakt.follow(person)
            #expect(await trakt.signIn(authenticate: approveTraktSignIn) == nil)
        }
        prefs.seerrAddress = URL(string: "https://seerr.example.com")
        let seerr = SeerrModel(accounts: store, transport: servers(), prefs: prefs)
        // As both apps have it.
        state.onSignOut = { gone, nobodyLeft in
            for person in gone { await trakt.signOut(person) }
            if nobodyLeft { await seerr.disconnectSeerr() }
        }
        let settings = settings(state)
        /// The question's last sentence, and what was signed out of then.
        func signOut(_ name: String, from server: String? = nil) async throws -> [String] {
            let theirs = state.allAccounts.filter { $0.belongs(to: name) && (server == nil || $0.serverID == server) }
            let also = state.alsoSignedOut(with: theirs, trakt: trakt, seerr: seerr)
            if server == nil {
                let person = try #require(settings.people.first { $0.name == name })
                let asked = settings.signOutWords(person, downloads: nil, device: "iPhone", trakt: trakt, seerr: seerr)
                #expect(asked == .signOut(name, of: person.servers, also: also))
            }
            let before = ["Trakt": trakt.isSignedIn(name), "Seerr": seerr.seerrAddress != nil]
            await state.signOut(theirs)
            let after = ["Trakt": trakt.isSignedIn(name), "Seerr": seerr.seerrAddress != nil]
            return [also ?? ""] + before.filter { $0.value && after[$0.key] == false }.keys.sorted()
        }
        #expect(try await signOut("alex", from: "s2") == [""])
        #expect(try await signOut("robin") == [""])
        #expect(try await signOut("sam") == ["This also signs out of Trakt.", "Trakt"])
        #expect(try await signOut("alex") == ["This also signs out of Trakt and Seerr.", "Seerr", "Trakt"])

        // The last person, who never had Trakt.
        prefs.seerrAddress = URL(string: "https://seerr.example.com")
        await signIn("jo@s1", state)
        let connected = SeerrModel(accounts: store, transport: servers(), prefs: prefs)
        let everybody = state.allAccounts
        #expect(
            state.alsoSignedOut(with: everybody, trakt: trakt, seerr: connected) == "This also signs out of Seerr.")
        #expect(state.alsoSignedOut(with: everybody, trakt: trakt, seerr: seerr) == nil)
    }

    /// Alex marks a film watched with both servers away, and Sam is chosen: the mark is never Sam's. It stays with
    /// Alex's account, and goes out once Alex uses Kinofin again and the servers answer.
    @Test func aMarkWaitsForThePersonWhoMadeIt() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let away = Locked<Set<String>>([])
        let transport = servers(away: away)
        let state = await open(["alex@s1", "alex@s2", "sam@s1"], transport: transport)
        let asked = Locked(0)
        let home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), fetch: {
            asked.value += 1
            return $0.map { .init(serverID: $0.id, outcome: .home(.init())) }
        })
        await home.replaceServers(state.servers)
        let film = MergedItem(id: "film", copies: ["s1", "s2"].map { ItemCopy(serverID: $0, item: BaseItem(id: "film", name: "Low Tide", serverID: $0, type: "Movie")) })
        away.value = ["s1", "s2"]
        #expect(await home.markWatched(film, true) && home.pendingTitleChanges().count == 2)
        // The refresh a mark brings tries both again, still as Alex: on a busy Mac one was on its way as the servers came back.
        await waitUntil { asked.value > 0 }
        await home.settled()

        await state.switchUser(to: "sam")
        // Sam is in use before the servers answer: until then a send of Alex's may still be on its way, as Alex.
        await home.replaceServers(state.servers)
        away.value = []
        let before = transport.requests.count
        await home.refresh()
        #expect(home.pendingTitleChanges().isEmpty && !transport.requests.dropFirst(before).contains { $0.httpMethod == "POST" })

        await state.switchUser(to: "alex")
        await home.replaceServers(state.servers)
        #expect(home.pendingTitleChanges().count == 2)
        await home.refresh()
        let sent = transport.requests.dropFirst(before).filter { $0.httpMethod == "POST" }
        #expect(sent.count == 2 && sent.allSatisfy { $0.value(forHTTPHeaderField: "Authorization")?.contains("T-alex@") == true })
        #expect(home.pendingTitleChanges().isEmpty)
    }

    /// When a server last answered outlives a switch to somebody who isn't on it.
    @Test func aSwitchKeepsWhenAServerLastAnswered() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = await open(["alex@s1", "alex@s2", "sam@s1"])
        let health = ServerHealth(accounts: state)
        health.replaceServers(state.servers)
        health.recordHome(checked: ["s1", "s2"], failed: [])
        await state.switchUser(to: "sam")
        health.replaceServers(state.servers)
        #expect(Set(health.lastReached.keys) == ["s1", "s2"])
        await state.switchUser(to: "alex")
        health.replaceServers(state.servers)
        await state.signOut(state.allAccounts.filter { $0.serverID == "s2" })
        health.replaceServers(state.servers)
        #expect(Set(health.lastReached.keys) == ["s1"])
    }

    /// A server nobody in use is on isn't asked at launch: chosen, its person's Home says it is on its way, not away,
    /// and what sends a request waits until it has been asked.
    @Test func aServerJustInUseIsOnItsWayUntilItIsAsked() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let away = Locked<Set<String>>([])
        let store = store
        var home = account("alex@s1")
        home.baseURL = URL(string: "http://s1.example.com")!
        home.addresses = [home.baseURL]
        await store.add(home, token: "T-alex")
        await store.add(account("sam@s2"), token: "T-sam")
        prefs.currentPerson = "sam"
        let state = await open(store, transport: servers(away: away))
        #expect(state.servers.map(\.id) == ["s2"] && state.pending.isEmpty)
        await state.switchUser(to: "alex")
        #expect(state.pending == ["s1"] && state.servers.first?.client.token == nil)
        await state.start()
        #expect(state.pending.isEmpty && state.servers.first?.client.token == "T-alex")

        // On another network with Sam in use, whatever is at Alex's address says again who it is before it gets the
        // sign-in.
        await state.switchUser(to: "sam")
        state.askAgain()
        away.value = ["s1"]
        await state.switchUser(to: "alex")
        #expect(await state.servers.first?.client.isThere() == false)
    }
}
