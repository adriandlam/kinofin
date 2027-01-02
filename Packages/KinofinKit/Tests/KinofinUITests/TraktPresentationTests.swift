import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

@MainActor private func setUp(_ world: TraktTestServer, folder: URL) async -> LibraryModel {
    let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain(), service: "t"))
    for account in [testTraktHome, testTraktEdinburgh] { await store.add(account, token: "T-\(account.serverID)") }
    let library = makeLibrary(
        accounts: store, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), transport: FakeTransport(world.handle),
        cache: HomeCache(file: folder.appending(path: "home.json")),
        imageCache: DiskImageCache(directory: folder.appending(path: "images")), traktApp: testTraktApp)
    await library.loadAccounts()
    return library
}

private func seerrClient(_ transport: any HTTPTransport) -> SeerrClient {
    SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("K"), transport: transport)
}

@MainActor @Test func signInKeepsTheTokenAndFillsTheShelf() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    let library = await setUp(world, folder: folder)
    let trakt = library.trakt
    #expect(await trakt.signIn(authenticate: approveTraktSignIn) == nil)
    await library.matchTraktShelf()
    #expect(trakt.token?.username == "traktfan" && trakt.token?.accessToken == "A")
    #expect(await library.store.secret(for: "trakt")?.contains("\"accessToken\":\"A\"") == true)
    // Owned titles are found on whichever server holds them; the third is not in the library.
    let shelf = try #require(library.traktShelf)
    #expect(shelf.map(\.title.title) == ["The Long Voyage", "Harbour Lights", "Unseen Shore"])
    #expect(shelf[0].owned?.copies.map(\.serverID) == ["s2"] && shelf[1].owned?.copies.map(\.serverID) == ["s1"])
    #expect(shelf[2].owned == nil && shelf[2].seerr == nil)
    #expect(trakt.rating(try #require(shelf[1].owned)) == 9)
    #expect(trakt.onWatchlist(try #require(shelf[0].owned)) == true)
}

/// With Seerr, a title the library lacks carries Seerr's page; the shelf comes back from disk on the next launch.
@MainActor @Test func shelfIsCachedWithSeerr() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    let library = await setUp(world, folder: folder)
    let trakt = library.trakt
    await library.useSeerr(SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("K"), transport: FakeTransport { try world.handle($0) }))
    _ = await trakt.signIn(authenticate: approveTraktSignIn)
    await library.matchTraktShelf()
    #expect(library.traktShelf?.last?.seerr?.tmdbID == 3003 && library.traktShelf?.last?.seerr?.status == .requested)
    let again = await setUp(world, folder: folder)
    #expect(again.traktShelf == library.traktShelf)
    // Seerr is no longer connected: its marks aren't kept for another one.
    _ = await again.trakt.signIn(authenticate: approveTraktSignIn)
    await again.matchTraktShelf()
    #expect(again.traktShelf?.count == 3 && again.traktShelf?.last?.seerr == nil)
    #expect(again.cache.loadWatchlist() == again.traktShelf)
}

/// The row is there as soon as Trakt and the library have answered, and Seerr is asked for each title once, six at a
/// time. It waited for the pages of sixty, asked for at one moment, at each launch and twice as a title was added.
@MainActor @Test func theShelfDoesNotWaitForSeerr() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    let rows = (1...60).map { #"{"type":"movie","movie":{"title":"Film","ids":{"trakt":\#($0),"tmdb":\#($0)}}}"# }
    world.trakt.withLock { $0["/sync/watchlist"] = (200, "[" + rows.joined(separator: ",") + "]") }
    let seerr = FakeTransport { request in
        (200, Data(#"{"id":\#(request.url!.lastPathComponent),"title":"Film","mediaInfo":{"status":2}}"#.utf8))
    }
    let gate = GatedTransport(seerr)
    let library = await setUp(world, folder: folder)
    await library.useSeerr(seerrClient(gate))
    _ = await library.trakt.signIn(authenticate: approveTraktSignIn)
    func marks() -> Int? { library.traktShelf?.filter { $0.seerr?.status == .requested }.count }

    gate.hold { _ in true }
    let launch = Task { await library.matchTraktShelf() }
    await waitUntil { gate.held >= 6 }
    try await Task.sleep(for: .milliseconds(50))
    #expect(library.traktShelf?.count == 60 && marks() == 0 && gate.held == 6)
    gate.open()
    await launch.value
    #expect(marks() == 60 && seerr.requests.count == 60)

    // A title added is matched at once and again when Trakt has it, which ends the first.
    world.trakt.withLock { $0["/sync/watchlist"] = (201, #"{"added":{"movies":1}}"#) }
    let added = TraktTitle(kind: .movie, title: "Film 61", year: 2027, ids: TraktIDs(tmdb: 61))
    await library.setTraktWatchlist(added, true)
    gate.hold { _ in true }
    let first = Task { await library.matchTraktShelf() }
    await waitUntil { gate.held == 1 }
    #expect(library.traktShelf?.last?.title == added && marks() == 60)
    first.cancel()
    let second = Task { await library.matchTraktShelf() }
    try await Task.sleep(for: .milliseconds(50))
    gate.open()
    await second.value
    #expect(marks() == 61 && seerr.requests.count == 61)
    #expect(library.cache.loadWatchlist() == library.traktShelf)
}

/// A Mac is left open for weeks: Refresh and a wake have Seerr asked for each title anew.
@MainActor @Test func refreshAndAWakeAskSeerrForTheTitlesAnew() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    let (_, library) = try await traktHome(folder, world)
    let seerr = FakeTransport { try world.handle($0) }
    await library.useSeerr(seerrClient(seerr))
    func pages() -> Int { seerr.requests.filter { $0.url?.path.hasSuffix("/movie/3003") == true }.count }
    for _ in 0..<2 { await library.matchTraktShelf() }
    #expect(pages() == 1)
    await library.refreshPage()
    #expect(pages() == 2)
    await library.woke()
    await library.matchTraktShelf()
    #expect(pages() == 3)
}

/// Before Seerr has answered for it, a title no server has is Trakt's poster and opens its request page all the same,
/// as on the iPhone. It opened trakt.tv.
@MainActor @Test func aTitleOpensItsRequestPageBeforeSeerrHasAnswered() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = await setUp(TraktTestServer(), folder: folder)
    await library.useSeerr(seerrClient(SilentTransport()))
    let title = TraktTitle(kind: .movie, title: "Unseen Shore", year: 2027, ids: TraktIDs(tmdb: 3003))
    let window = farWindow(
        WatchlistTile(entry: WatchlistEntry(title: title)).environment(library).frame(width: 200, height: 320)
            // Were it still a link, the test would open a browser.
            .environment(\.openURL, OpenURLAction { _ in .discarded }),
        size: CGSize(width: 200, height: 320))
    defer { window.orderOut(nil) }
    try await gesture(until: !library.path.isEmpty) {
        for event in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try mouse(event, at: NSPoint(x: 100, y: 180), in: window))
        }
    }
    #expect(library.path == [.request(try #require(title.seerrTitle))])
}

/// At launch the match waits for a server that hasn't said who it is. With Show Folders on it went ahead without it, and
/// the shelf lost every title that server holds.
@MainActor @Test func theShelfWaitsForItsServerAtLaunch() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    var home = testTraktHome
    home.baseURL = URL(string: "http://a.example.com")!
    home.addresses = [home.baseURL]
    let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain(), service: "t"))
    await store.add(home, token: "T-s1")
    let gate = GatedTransport(FakeTransport { request in
        guard request.url?.path == "/System/Info/Public" else { return try world.handle(request) }
        return (200, try JSONEncoder().encode(PublicSystemInfo(id: "s1", serverName: "home", version: "12.0.0")))
    })
    gate.hold { $0.url?.path == "/System/Info/Public" }
    let library = makeLibrary(
        accounts: store, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), transport: gate,
        cache: HomeCache(file: folder.appending(path: "home.json")),
        imageCache: DiskImageCache(directory: folder.appending(path: "images")), traktApp: testTraktApp)
    let launch = Task { await library.loadAccounts() }
    await gate.untilHeld()
    #expect(await library.trakt.signIn(authenticate: approveTraktSignIn) == nil)
    library.grid(.shows).showsFolders = true
    let match = Task { await library.matchTraktShelf() }
    try await Task.sleep(for: .milliseconds(100))
    gate.open()
    await launch.value
    await match.value
    #expect(library.traktShelf?[1].owned?.copies.map(\.serverID) == ["s1"])
}

@MainActor @Test func watchlistChangesShowAtOnceAndUndoOnFailure() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    let library = await setUp(world, folder: folder)
    let trakt = library.trakt
    _ = await trakt.signIn(authenticate: approveTraktSignIn)
    await library.matchTraktShelf()
    let show = try #require(library.traktShelf?[1].owned)
    await library.setTraktWatchlist(show, false)
    await library.matchTraktShelf()
    #expect(trakt.onWatchlist(show) == false && library.traktShelf?.count == 2)
    #expect(library.cards.cards.last?.title == "Removed from Watchlist")
    world.traktDown.withLock { $0 = true }
    await library.setTraktWatchlist(show, true)
    #expect(trakt.onWatchlist(show) == false && library.traktShelf?.count == 2)
    #expect(library.cards.cards.last?.title == "Trakt Wasn’t Changed")
    await library.rateOnTrakt(show, 4)
    #expect(trakt.rating(show) == 9)
    world.traktDown.withLock { $0 = false }
    await library.rateOnTrakt(show, nil)
    #expect(trakt.rating(show) == nil)
}

/// A title no server has goes on the Watchlist and is rated from its request page, as on the iPhone: in its … menu and
/// in the command bar. Signed out of Trakt neither is there.
@MainActor @Test func aRequestPageListsAndRatesOnTrakt() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    let library = await setUp(world, folder: folder)
    await library.useSeerr(seerrClient(FakeTransport { _ in (404, Data()) }))
    let title = TraktTitle(kind: .movie, title: "Far Shore", year: 2027, ids: TraktIDs(tmdb: 6001))
    let page = library.seerr.page(try #require(title.seerrTitle))
    library.path = [.request(page.title)]
    /// The … menu, as a right click opens it.
    func menu() throws -> NSMenu {
        let rows = Color.clear.contentShape(.rect).contextMenu { RequestMoreRows(model: page) }.environment(library)
        let (host, window) = offscreen(rows, size: CGSize(width: 100, height: 100))
        host.layoutSubtreeIfNeeded()
        return try #require(host.menu(for: try mouse(.rightMouseDown, at: NSPoint(x: 50, y: 50), in: window)))
    }
    func bar(_ typed: String) -> [CommandAction] {
        let bar = CommandBarModel(library: library)
        bar.query = typed
        return bar.rows.compactMap { if case .action(let action) = $0 { action } else { nil } }
    }
    #expect(try menu().items.allSatisfy { !["Add to Watchlist", "Rate"].contains($0.title) })
    _ = await library.trakt.signIn(authenticate: approveTraktSignIn)
    await waitUntil { library.trakt.onWatchlist(title) == false }
    world.trakt.withLock { $0["/sync/watchlist"] = (201, #"{"added":{"movies":1}}"#) }

    let opened = try menu()
    #expect(opened.items.map(\.title).starts(with: ["Add to Watchlist", "Rate"]))
    opened.performActionForItem(at: 0)
    await waitUntil { library.cards.cards.last?.title == "Added to Watchlist" }
    #expect(try menu().items.first?.title == "Remove from Watchlist")
    let ratings = try #require(opened.items[1].submenu)
    ratings.performActionForItem(at: 0)
    await waitUntil { library.trakt.rating(title) == 10 }

    #expect(bar("watchlist").contains { $0.title == "Remove from Watchlist" })
    let rate = try #require(bar("rate").first { $0.title == "Rate" }?.list)
    try #require(rate.rows().first { $0.title == "Remove Rating" }).run()
    await waitUntil { library.trakt.rating(title) == nil }
}

@MainActor @Test func signOutRevokesAndForgets() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    let library = await setUp(world, folder: folder)
    let trakt = library.trakt
    _ = await trakt.signIn(authenticate: approveTraktSignIn)
    await library.matchTraktShelf()
    await trakt.signOut()
    #expect(!trakt.signedIn && library.traktShelf == nil && trakt.watchlist == nil)
    #expect(await library.store.secret(for: "trakt") == nil)
    #expect(HomeCache(file: folder.appending(path: "home.json")).loadWatchlist() == nil)
}

/// The Mac's Sign Out asks from one server's page: Trakt goes with the last one, and the question says so there.
@MainActor @Test func signOutSaysThatTraktGoesWithTheLastServer() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    let app = AppModel(
        accounts: AccountStore(
            file: folder.appending(path: "accounts.json"),
            credentials: CredentialStore(keychain: FakeKeychain(), service: "t")),
        identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), transport: FakeTransport { try world.handle($0) },
        homeCache: HomeCache(file: folder.appending(path: "home.json")),
        imageCache: DiskImageCache(directory: folder.appending(path: "images")), traktApp: testTraktApp,
        prefs: Preferences(defaults: try #require(testDefaults(suiteName: "trakt-sign-out-\(UUID())"))))
    await app.accounts.add(testTraktHome, token: "T1")
    await app.accounts.add(testTraktEdinburgh, token: "T2")
    await app.start()
    let trakt = try #require(app.library?.trakt)
    await trakt.follow("alex")
    #expect(await trakt.signIn(authenticate: approveTraktSignIn) == nil)
    func message() -> String { ServerDetailsSheet(app: app, account: testTraktHome).question.message }
    #expect(message() == ServerDetailsSheet.signOutMessage(serverName: "home"))
    await app.signOut(testTraktEdinburgh)
    #expect(message() == ServerDetailsSheet.signOutMessage(serverName: "home") + " This also signs out of Trakt.")
    await app.signOut(testTraktHome)
    #expect(!trakt.signedIn)
}

/// Integrations with Trakt signed in, and in a build without a Trakt app.
@MainActor @Test func integrationsPaneWithTrakt() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    for (name, app) in [("trakt", testTraktApp), ("trakt-none", nil)] as [(String, TraktApp?)] {
        let model = AppModel(
            accounts: AccountStore(file: folder.appending(path: "\(name).json"), credentials: CredentialStore(keychain: FakeKeychain(), service: "t")),
            identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), transport: FakeTransport { try world.handle($0) },
            homeCache: HomeCache(file: folder.appending(path: "\(name)-home.json")),
            imageCache: DiskImageCache(directory: folder.appending(path: "images")), traktApp: app)
        await model.accounts.add(testTraktHome, token: "T1")
        await model.start()
        let library = try #require(model.library)
        if app != nil { #expect(await library.trakt.signIn(authenticate: approveTraktSignIn) == nil) }
        let rep = try await renderWindow(
            IntegrationsPane(app: model).environment(library).frame(width: 680).preferredColorScheme(.dark).transaction { $0.animation = nil },
            size: CGSize(width: 680, height: 420), name: "settings-integrations-\(name)", appearance: .darkAqua)
        #expect(hasContent(rep))
    }
}

/// The library from the Home fixtures, signed in to Trakt.
@MainActor private func traktHome(_ folder: URL, _ world: TraktTestServer) async throws -> (AppModel, LibraryModel) {
    let transport = FakeTransport { request in
        request.url?.host()?.hasSuffix("trakt.tv") == true ? try world.handle(request) : try homeServer.handle(request)
    }
    let app = AppModel(
        accounts: AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain(), service: "t")),
        identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), transport: transport,
        homeCache: HomeCache(file: folder.appending(path: "home.json")),
        imageCache: DiskImageCache(directory: folder.appending(path: "images")), traktApp: testTraktApp)
    await app.accounts.add(
        Account(serverID: "s1", serverName: "home", baseURL: URL(string: "https://jellyfin.example.com")!, userID: "u1", userName: "alex", primaryImageTag: nil),
        token: "T1")
    await app.start()
    let library = try #require(app.library)
    await library.refreshHome()
    #expect(await library.trakt.signIn(authenticate: approveTraktSignIn) == nil)
    await library.matchTraktShelf()
    return (app, library)
}

@MainActor @Test func watchlistSidebarAndListsFollowTraktSignIn() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    world.trakt.withLock {
        $0["/users/me/lists"] = (200, #"[{"name":"Friday Films","ids":{"trakt":101},"item_count":2}]"#)
        $0["/users/me/lists/101/items/movie,show"] = (200, """
            [{"type":"movie","movie":{"title":"The Long Voyage","ids":{"trakt":1,"tmdb":1001}}},
             {"type":"movie","movie":{"title":"Unseen Shore","ids":{"trakt":3,"slug":"unseen-shore"}}}]
            """)
    }
    let (_, library) = try await traktHome(folder, world)
    #expect(library.sidebarRows(in: .personal) == [.watchlist, .favorites, .playlists])
    await library.trakt.refreshLists()
    let lists = try #require(library.trakt.lists)
    #expect(lists.map(\.name) == ["Friday Films"])
    let listID = try #require(lists.first?.id)
    await library.trakt.loadList(listID)
    let titles = try #require(library.trakt.listItems[listID])
    let entries = try #require(await library.traktEntries(titles))
    #expect(entries.map { $0.owned?.title } == ["The Long Voyage", nil])
    #expect(entries.last?.title.webURL.absoluteString == "https://trakt.tv/movies/unseen-shore")
    await library.trakt.signOut()
    #expect(library.sidebarRows(in: .personal) == [.favorites, .playlists])
}

/// A Trakt list added to Home is a row of it, titles no server has included, until Trakt is signed out of.
@MainActor @Test func aTraktListIsARowOfHome() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    world.trakt.withLock {
        $0["/users/me/lists"] = (200, #"[{"name":"Friday Films","ids":{"trakt":101},"item_count":2}]"#)
        $0["/users/me/lists/101/items/movie,show"] = (200, """
            [{"type":"movie","movie":{"title":"The Long Voyage","ids":{"trakt":1,"tmdb":1001}}},
             {"type":"movie","movie":{"title":"Unseen Shore","ids":{"trakt":3,"slug":"unseen-shore","tmdb":3003}}}]
            """)
    }
    let (_, library) = try await traktHome(folder, world)
    let seerr = FakeTransport { try world.handle($0) }
    await library.useSeerr(seerrClient(seerr))
    library.remembers = Preferences(defaults: try #require(testDefaults(suiteName: "trakt-row-\(UUID().uuidString)")))
    await library.trakt.refreshLists()
    let pin = try #require(library.trakt.listPins.first)
    library.browse.values.home = HomeRows(entries: [.init(row: .pin(pin))])
    #expect(library.homeContents.rows.first?.row == .builtIn(.upNext))
    await library.loadAddedLists(library.addedListsLoad)
    let row = try #require(library.homeContents.rows.first)
    guard case .trakt(let entries)? = row.titles else { Issue.record("no row"); return }
    #expect(row.row.title == "Friday Films" && entries.map { $0.owned?.title } == ["The Long Voyage", nil])
    // Seerr is asked about the one no server has, and again on the list's own page after a Refresh.
    #expect(library.seerr.known["movie/3003"]?.status == .requested && seerr.requests.count == 1)
    library.seerr.askTitlesAgain()
    let (view, window) = offscreen(
        TraktListPage(list: try #require(library.trakt.lists?.first)).environment(library)
            .environment(\.images, library.images),
        size: CGSize(width: 640, height: 480))
    await waitUntil {
        view.layoutSubtreeIfNeeded()
        return seerr.requests.count == 2
    }
    window.contentView = nil
    // Its library hidden: matched all the same, or it would read as a title no server has; the row leaves it out.
    library.browse.setLibrary(LibraryID(server: "s1", item: "v1"), shown: false)
    let matched = try #require(await library.traktEntries(entries.map(\.title)))
    #expect(matched.map { $0.owned?.title } == ["The Long Voyage", nil])
    #expect(library.shown(matched).map(\.title.title) == ["Unseen Shore"])
    library.browse.setLibrary(LibraryID(server: "s1", item: "v1"), shown: true)
    library.showAll(of: pin)
    #expect(library.path == [.traktList(try #require(library.trakt.lists?.first))])
    await library.trakt.signOut()
    #expect(library.homeContents.rows.first?.row == .builtIn(.upNext))
}

/// A film swapped for another on trakt.tv leaves the list's name and count as they were: its row is asked for whenever the
/// Watchlist is, and once more when Trakt didn't give it.
@MainActor @Test func aTraktListOfHomeIsAskedForWithTheWatchlist() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    func holds(_ title: String, _ id: Int, status: Int = 200) {
        world.trakt.withLock {
            $0["/users/me/lists/101/items/movie,show"] = (
                status, #"[{"type":"movie","movie":{"title":"\#(title)","ids":{"trakt":\#(id),"slug":"film-\#(id)"}}}]"#
            )
        }
    }
    let lists = #"[{"name":"Friday Films","ids":{"trakt":101},"item_count":1}]"#
    world.trakt.withLock { $0["/users/me/lists"] = (200, lists) }
    holds("Unseen Shore", 3)
    let (_, library) = try await traktHome(folder, world)
    library.remembers = Preferences(defaults: try #require(testDefaults(suiteName: "trakt-again-\(UUID().uuidString)")))
    await library.trakt.refreshLists()
    library.browse.values.home = HomeRows(entries: [.init(row: .pin(try #require(library.trakt.listPins.first)))])
    func row() async -> [String]? {
        await library.loadAddedLists(library.addedListsLoad)
        guard case .trakt(let entries)? = library.homeContents.rows.first?.titles else { return nil }
        return entries.map(\.title.title)
    }
    #expect(await row() == ["Unseen Shore"])
    holds("Low Tide", 4)
    #expect(await row() == ["Unseen Shore"], "asked for once, until the Watchlist is")
    holds("Low Tide", 4, status: 503)
    await library.trakt.refresh()
    #expect(await row() == ["Unseen Shore"])
    holds("Low Tide", 4)
    #expect(await row() == ["Low Tide"])
}

/// Connected to another Seerr in Settings: a tile went on with the mark of the one before, and its page with that one's
/// request numbers.
@MainActor @Test func anotherSeerrStartsWithoutTheMarksOfTheOneBefore() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    let (app, library) = try await traktHome(folder, world)
    await library.useSeerr(seerrClient(FakeTransport { try world.handle($0) }))
    await library.matchTraktShelf()
    #expect(library.traktShelf?.last?.seerr?.status == .requested)
    let (view, window) = offscreen(RootView(app: app), size: CGSize(width: 1200, height: 800))
    defer { window.contentView = nil }
    view.layoutSubtreeIfNeeded()
    let (other, silent) = (URL(string: "https://requests.example.com")!, FakeTransport { _ in (503, Data()) })
    await library.useSeerr(SeerrClient(baseURL: other, credential: .apiKey("K"), transport: silent))
    await waitUntil {
        view.layoutSubtreeIfNeeded()
        return library.traktShelf?.last?.seerr == nil
    }
    #expect(library.traktShelf?.count == 3)
}

/// Home with the Trakt Watchlist after Next Up: two titles the server has, one it doesn't (Trakt's tile, no Seerr).
@MainActor @Test func homeShowsTheWatchlist() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await traktHome(folder, TraktTestServer())
    let shelf = try #require(library.traktShelf)
    #expect(shelf.map { $0.owned?.title } == ["The Long Voyage", "Harbour Lights", nil])
    // The shelf as Home lays it out, its posters fetched first so they draw.
    await library.images.prefetch(shelf.compactMap { $0.owned?.representative.image(.primary, maxWidth: 296) })
    let rep = try await renderWindow(
        WatchlistShelf(entries: shelf).environment(library).padding(.vertical, 24).frame(width: 900).background(Palette.window)
            .transaction { $0.animation = nil },
        name: "home-trakt-shelf", appearance: .darkAqua)
    #expect(hasContent(rep))
}

/// The page's facts: Trakt's score as trakt.tv writes it, on the star's hover, and the person's own rating once they've given one.
@MainActor @Test func traktFacts() {
    let score = TraktScore(rating: 8.14, votes: 12_345)
    #expect(score.percent == "81%")
    let star = AudienceStar(score: 7.3, help: "Community rating from TMDB", trakt: score)!
    #expect(StarScoreFact(star: star).star.hover == "Community rating from TMDB\nTrakt rating 81%, from 12,345 people")
    #expect(TraktMineFact(rating: 8).help == "Your Trakt rating: 4 of 5 stars, Great")
    #expect(TraktRating.word(10) == "Totally Ninja!" && TraktRating.word(1) == "Weak Sauce :(")
}

/// A movie's page with Trakt's score and the person's rating beside the other facts, and Rate on Trakt's choice kept.
@MainActor @Test func moviePageShowsTraktRatings() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    world.trakt.withLock {
        $0["/search/tmdb/1001"] = (200, #"[{"type":"movie","movie":{"title":"The Long Voyage","ids":{"trakt":1,"tmdb":1001},"rating":8.14,"votes":12345}}]"#)
        $0["/movies/1/ratings"] = (200, #"{"trakt":{"rating":8.14,"votes":12345},"rotten_tomatoes":{"rating":85}}"#)
    }
    let (app, library) = try await traktHome(folder, world)
    let movie = try #require(library.home?.recentMovies.first { $0.title == "The Long Voyage" })
    await library.trakt.rate(movie, 8)
    await library.trakt.loadScores(movie)
    #expect(library.traktFacts(movie) == MetadataRow.TraktFacts(score: TraktScore(rating: 8.14, votes: 12345), mine: 8))
    // No copy has a Tomatometer: Trakt's, on the page and Home's hero alike, and by TMDB id on a Request page.
    #expect(library.criticsScore(movie)?.percent == 85)
    let unowned = TraktTitle(kind: .movie, title: "The Long Voyage", year: 2026, ids: TraktIDs(tmdb: 1001))
    #expect(library.trakt.scores(unowned)?.critics == 85 && library.trakt.rating(unowned) == 8)
    #expect(await library.seerr.traktScores?(unowned)?.critics == 85)
    await library.detail(movie).load()
    library.open(movie)
    let rep = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900), size: CGSize(width: 1440, height: 900), name: "movie-trakt",
        appearance: .darkAqua)
    #expect(hasContent(rep))
    await library.trakt.signOut()
    #expect(library.traktFacts(movie) == nil && library.trakt.scores(movie) == nil && library.criticsScore(movie) == nil)
    #expect(library.trakt.rating(unowned) == nil)
}

/// A refresh Trakt refuses (400, invalid_grant) signs out the whole way: no watchlist of the signed-out person stays.
@MainActor @Test func aRefusedRefreshForgetsTheWatchlist() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    let library = await setUp(world, folder: folder)
    let trakt = library.trakt
    _ = await trakt.signIn(authenticate: approveTraktSignIn)
    await library.matchTraktShelf()
    #expect(library.traktShelf?.isEmpty == false)
    trakt.now = { Date(timeIntervalSince1970: 4_001_208_000) }
    world.trakt.withLock { $0["/oauth/token"] = (400, #"{"error":"invalid_grant"}"#) }
    await trakt.refresh()
    #expect(!trakt.signedIn && library.traktShelf == nil && trakt.watchlist == nil)
    #expect(HomeCache(file: folder.appending(path: "home.json")).loadWatchlist() == nil)
}

/// Relaunched with the shelf on disk: its titles are on the watchlist before Trakt answers, so the menus say Remove.
@MainActor @Test func theCachedShelfIsTheWatchlistUntilTraktAnswers() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    let library = await setUp(world, folder: folder)
    _ = await library.trakt.signIn(authenticate: approveTraktSignIn)
    await library.matchTraktShelf()
    let owned = try #require(library.traktShelf?[0].owned)
    let relaunched = makeLibrary(accounts: library.store, identity: library.identity,
        transport: FakeTransport { _ in throw JellyfinError.unreachable }, cache: library.cache,
        imageCache: DiskImageCache(directory: folder.appending(path: "images")), traktApp: testTraktApp)
    await relaunched.loadAccounts()
    await relaunched.trakt.load()
    #expect(relaunched.onTraktWatchlist(owned) == true)
}

/// Signed out of one of two servers while Trakt doesn't answer, so nothing matches its list again: what only that server
/// had stood on the shelf as in the library, and opened on nothing.
@MainActor @Test func aServerSignedOutOfTakesItsTitlesOffTheKeptShelf() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    let before = await setUp(world, folder: folder)
    _ = await before.trakt.signIn(authenticate: approveTraktSignIn)
    await before.matchTraktShelf()
    world.traktDown.withLock { $0 = true }
    let library = await setUp(world, folder: folder)
    func owned() -> [[String]?]? { library.traktShelf?.map { $0.owned?.copies.map(\.serverID) } }
    #expect(owned() == [["s2"], ["s1"], nil])
    await library.store.remove(testTraktEdinburgh)
    await library.session.reload()
    await library.sessionChanged()
    await library.matchTraktShelf()
    #expect(owned() == [nil, ["s1"], nil])
    #expect(library.cache.loadWatchlist()?.map { $0.owned?.copies.map(\.serverID) } == [nil, ["s1"], nil])
}

/// Signed in, nothing on disk and Trakt not answering: the shelf isn't a loading skeleton for good.
@MainActor @Test func anUnansweredWatchlistDoesNotLoadForever() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    world.trakt.withLock { $0["/sync/watchlist"] = (502, "") }
    let library = await setUp(world, folder: folder)
    let trakt = library.trakt
    _ = await trakt.signIn(authenticate: approveTraktSignIn)
    await library.matchTraktShelf()
    #expect(trakt.signedIn && library.traktShelf != nil)
}
