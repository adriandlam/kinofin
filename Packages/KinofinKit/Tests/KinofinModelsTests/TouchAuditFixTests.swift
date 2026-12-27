import Foundation
import KinofinKit
@testable import KinofinModels
import KinofinTestSupport
import Testing

@MainActor @Suite struct TouchAuditFixTests {
    private func episode(_ number: Int) -> BaseItem {
        var item = BaseItem(id: "s4e\(number)", name: "Episode \(number)", serverID: "s", type: "Episode")
        item.seriesID = "show"; item.seriesName = "Harbour Lights"; item.parentIndexNumber = 4; item.indexNumber = number
        item.runTimeTicks = 2_800 * PlaybackClock.tick
        item.mediaSources = [MediaSource(id: item.id, container: "mp4", supportsDirectPlay: true, size: 2_100_000)]
        return item
    }
    private func downloads(_ defaults: UserDefaults = testDefaults(suiteName: "kinofin-tests-audit-\(UUID())")!) -> TouchDownloads {
        let store = DownloadStore(root: FileManager.default.temporaryDirectory.appending(path: "kinofin-downloads-audit-\(UUID())"),
            freeSpace: { 112_000_000_000 })
        return TouchDownloads(store: store, defaults: defaults, configuration: .ephemeral)
    }
    private func client(_ transport: FakeTransport) -> JellyfinClient {
        JellyfinClient(baseURL: URL(string: "https://home.invalid/jellyfin")!, identity: ClientIdentity(deviceID: "d", deviceName: "Phone"),
            token: "secret", userID: "u", transport: transport)
    }

    /// The Downloads tab asks for every row's details on every beat: read from disk once, again once they change.
    @Test func aDownloadsDetailsAreReadOnceUntilTheyChange() throws {
        let model = downloads()
        model.add(items: [episode(1)], serverID: "s")
        let download = try #require(model.downloads.first)
        #expect(model.item(download)?.name == "Episode 1")
        model.store.saveItem(BaseItem(id: "s4e1", name: "Written Elsewhere", serverID: "s", type: "Episode"), for: download.manifest)
        #expect(model.item(download)?.name == "Episode 1")
        model.saveChange(server: "s", itemID: "s4e1", .played(true), includesEpisodes: false, at: .now)
        #expect(model.item(download)?.userData?.played == true)
    }

    /// A kept show is listed before it has a download; signing out of its server takes its rules and downloads, and
    /// marks nothing declined, so signing in again downloads its episodes as before.
    @Test func signingOutForgetsTheServersKeptShowsWithoutDecliningThem() async throws {
        let defaults = testDefaults(suiteName: "kinofin-tests-audit-\(UUID())")!
        let model = downloads(defaults)
        let show = BaseItem(id: "show", name: "Harbour Lights", serverID: "s", type: "Series")
        let other = BaseItem(id: "other", name: "Field Notes", serverID: "t", type: "Series")
        await model.setKeep(5, show: show, serverID: "s")
        await model.setKeep(3, show: other, serverID: "t")
        #expect(model.keptShows.map(\.id) == ["s/show", "t/other"] && model.keptShows.map(\.count) == [5, 3])
        model.add(items: [episode(1)], serverID: "s", ruleID: "s/show")
        model.signedOut(serverID: "s")
        #expect(model.downloads.isEmpty && model.keptShows.map(\.id) == ["t/other"])
        #expect((defaults.stringArray(forKey: Preferences.Key.phoneKeepDeclined.rawValue) ?? []).isEmpty)
        #expect(defaults.dictionary(forKey: Preferences.Key.phoneKeepShows.rawValue) as? [String: Int] == ["t/other": 3])
    }

    /// One person signing out takes what they keep and downloaded, and leaves everybody else's as it was: also on
    /// another server, whose shows became the current person's.
    @Test func onePersonsSignOutLeavesWhatTheOthersKeep() async throws {
        let defaults = testDefaults(suiteName: "kinofin-tests-audit-\(UUID())")!
        let model = downloads(defaults)
        func signedIn(_ server: String, as user: String) -> SignedInServer {
            SignedInServer(id: server, name: server, client: JellyfinClient(baseURL: URL(string: "https://\(server).example.com")!,
                identity: ClientIdentity(deviceID: "d", deviceName: "Phone"), token: nil, userID: user, transport: FakeTransport { _ in (404, Data()) }))
        }
        func show(_ server: String) -> BaseItem { BaseItem(id: "show", name: "Harbour Lights", serverID: server, type: "Series") }
        for (user, server) in [("sam", "s"), ("sam", "t"), ("alex", "s")] {
            model.servers = [signedIn(server, as: user)]
            await model.setKeep(3, show: show(server), serverID: server)
        }
        func kept() -> [String] { model.store.rules().map { "\($0.ownerUserID ?? "nobody"): \($0.id)" } }
        #expect(kept() == ["sam: s/show", "sam: t/show", "alex: s/show"])
        model.signedOut(serverID: "s", userID: "alex")
        #expect(kept() == ["sam: s/show", "sam: t/show"])
        #expect(Set(Preferences(defaults: defaults).keepShowCounts.keys) == ["sam/s/show", "sam/t/show"])
        // The whole server, with Alex in use: everybody's there, and only there.
        model.signedOut(serverID: "s")
        #expect(kept() == ["sam: t/show"] && Array(Preferences(defaults: defaults).keepShowCounts.keys) == ["sam/t/show"])
    }

    /// Launch, a sign-in and the foreground each update at once: the calls that land while one runs make one more pass.
    @Test func overlappingUpdatesMakeOneMorePass() async throws {
        // Down for the moment, so the second pass has something left to ask for.
        let transport = FakeTransport { _ in (502, Data()) }
        let model = downloads()
        model.add(items: [episode(1)], serverID: "s")
        let servers = [SignedInServer(id: "s", name: "Bristol", client: client(transport))]
        async let a: Void = model.update(servers: servers)
        async let b: Void = model.update(servers: servers)
        async let c: Void = model.update(servers: servers)
        _ = await (a, b, c)
        #expect(transport.requests.filter { $0.url?.path.contains("MediaSegments") == true }.count == 2)
    }

    @Test func signOutSaysItSignsOutEveryoneThere() {
        let account = Account(serverID: "s1", serverName: "Bristol", baseURL: URL(string: "https://s1.example.com")!, userID: "u1",
            userName: "alex", primaryImageTag: nil)
        let row = SettingsServerPresentation(account: account, connected: true)
        #expect(row.signOutMessage(people: 1, hasDownloads: false, device: "iPhone") == nil)
        #expect(row.signOutMessage(people: 1, hasDownloads: true, device: "iPhone") == "Downloads from Bristol on this iPhone will be deleted.")
        #expect(row.signOutMessage(people: 3, hasDownloads: true, device: "iPad")
            == "This signs out everyone signed in to Bristol. Downloads from Bristol on this iPad will be deleted.")
        let also = "This also signs out of Trakt."
        #expect(row.signOutMessage(people: 1, hasDownloads: false, device: "iPad", also: also) == also)
    }

    // MARK: Sign-in

    private func accounts(_ store: AccountStore, transport: FakeTransport = FakeTransport { _ in (404, Data()) }) -> SignedInAccounts {
        SignedInAccounts(accounts: store, identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), transport: transport,
            discover: nil, sleep: { _ in await Task.yield() })
    }

    /// A saved sign-in that couldn't be read: the welcome says why it's back, once.
    @Test func aLostSignInIsSaidOnTheWelcome() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "accounts.json")
        let keychain = FakeKeychain()
        await AccountStore(file: file, credentials: CredentialStore(keychain: keychain)).add(Account(serverID: "s1", serverName: "Bristol",
            baseURL: URL(string: "https://s1.example.com")!, userID: "u1", userName: "alex", primaryImageTag: nil), token: "token")
        keychain.readFailure = .unreadable(-25293)
        let state = accounts(AccountStore(file: file, credentials: CredentialStore(keychain: keychain)))
        await state.start()
        #expect(state.phase == .firstRun)
        let welcome = state.makeFirstRun(from: .welcome, openSignInPage: { _ in AuditPage() }, finish: {})
        #expect(welcome.error == FirstRunPresentation.lostSignIn)
        await welcome.next()
        #expect(welcome.error == nil)
        #expect(state.makeFirstRun(from: .welcome, openSignInPage: { _ in AuditPage() }, finish: {}).error == nil)
    }

    /// Signed in, but the Keychain wouldn't keep it: Signed In says so.
    @Test func aSignInTheKeychainRefusedIsSaid() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let keychain = FakeKeychain()
        keychain.addSucceeds = false
        let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: keychain))
        let transport = FakeTransport { request in
            switch request.url?.path {
            case "/System/Info/Public": (200, Fixture.data("public-info.json"))
            case "/Users/AuthenticateByName": (200, Fixture.data("auth.json"))
            default: (404, Data())
            }
        }
        let state = accounts(store, transport: transport)
        await state.start()
        let firstRun = state.makeFirstRun(from: .enterAddress, openSignInPage: { _ in AuditPage() }, finish: {})
        firstRun.address = "https://jellyfin.example.com"
        await firstRun.next()
        firstRun.username = "alex"
        await firstRun.next()
        firstRun.password = "secret"
        await firstRun.next()
        #expect(firstRun.step == .signedIn && firstRun.error == FirstRunPresentation.signInNotSaved)
        #expect(state.servers.count == 1)
    }

    // MARK: Remote

    /// A Play replaced by a newer one, or a Stop, isn't a server that didn't answer.
    @Test func aCancelledPlayIsNoProblem() async {
        let servers = [SignedInServer(id: "s", name: "Bristol", client: client(FakeTransport { _ in (500, Data()) }))]
        let playback = TouchPlayback()
        let task = Task { await playback.receive(RemotePlay(itemIDs: ["movie"]), from: "s", servers: servers, display: .init(supportsHDR: false, maxHeight: 1080)) }
        task.cancel()
        await task.value
        #expect(playback.problem == nil)
        await playback.receive(RemotePlay(itemIDs: ["movie"]), from: "s", servers: servers, display: .init(supportsHDR: false, maxHeight: 1080))
        #expect(playback.problem?.contains("didn’t answer") == true)
    }

    // MARK: Trakt

    private func trakt(_ transport: any HTTPTransport) -> TraktModel {
        let token = TraktToken(accessToken: "a", refreshToken: "r", expiresAt: .distantFuture, username: "audit")
        let secret = String(data: try! JSONEncoder().encode(token), encoding: .utf8)!
        return TraktModel(app: TraktApp(clientID: "app", redirectURI: "kinofin://trakt"), secret: { secret }, setSecret: { _ in },
            transport: transport, servers: { [] }, defaults: testDefaults(suiteName: "audit-trakt-\(UUID())")!,
            queueFolder: FileManager.default.temporaryDirectory.appending(path: "audit-trakt-\(UUID())"))
    }

    /// A refused change puts back only its own title: one made meanwhile that Trakt took stays.
    @Test func aRefusedTraktChangeUndoesOnlyItself() async {
        // TMDB 1 is refused; everything else is taken.
        let refused: @Sendable (URLRequest) -> Bool = { request in request.httpBody.map { String(decoding: $0, as: UTF8.self).contains("\"tmdb\":1") } ?? false }
        let inner = FakeTransport { request in
            request.httpMethod == "POST"
                ? (refused(request) ? 500 : 201, Data(#"{"added":{"movies":1}}"#.utf8)) : (200, Data("[]".utf8))
        }
        let gate = GatedTransport(inner)
        let model = trakt(gate)
        await model.load()
        await model.refresh()
        #expect(model.watchlist == [] && model.ratings.isEmpty)
        let first = TraktTitle(kind: .movie, title: "Dune", year: 2021, ids: TraktIDs(tmdb: 1))
        let second = TraktTitle(kind: .movie, title: "Arrival", year: 2016, ids: TraktIDs(tmdb: 2))
        gate.hold(refused)
        let failing = Task { await model.setWatchlist(first, true) }
        await gate.untilHeld()
        #expect(await model.setWatchlist(second, true) == nil)
        let rating = Task { await model.rate(first, 7) }
        await gate.untilHeld(2)
        #expect(await model.rate(second, 9) == nil)
        gate.open()
        #expect(await failing.value == .refused)
        #expect(await rating.value == .refused)
        #expect(model.watchlist?.map(\.title) == ["Arrival"])
        #expect(model.ratings.map(\.rating) == [9])
    }
}

@MainActor private final class AuditPage: SignInPage {
    var isOpen = true
    func close() { isOpen = false }
}
