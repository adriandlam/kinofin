import AppKit
import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

@testable import KinofinUI

private func account(_ server: String, _ user: String, scheme: String = "https") -> Account {
    Account(
        serverID: server, serverName: server.capitalized, baseURL: URL(string: "\(scheme)://\(server).example.com")!,
        userID: "\(user)-\(server)", userName: user, primaryImageTag: nil)
}

/// What the Mac keeps for the person using it, and what is open, go with one of their servers and with the person.
/// Search went on finding the films of a server signed out of, and ⌘K kept the last person's results.
@MainActor @Suite struct SignedOutServerTests {
    /// York is off.
    private let off = Locked<Set<String>>(["york"])
    private let servers: GatedTransport

    /// Each has a film and a playlist of its own, and nothing for Home.
    init() {
        servers = GatedTransport(FakeTransport { [off] request in
            let server = String(request.url!.host()!.prefix { $0 != "." }), city = server.capitalized
            let path = request.url!.path, query = request.url?.query() ?? ""
            if off.value.contains(server) { throw JellyfinError.unreachable }
            guard ["/Items", "/UserItems/Resume", "/Shows/NextUp", "/UserViews"].contains(path)
                || path.hasPrefix("/Playlists/")
            else { return (404, Data()) }
            let film = BaseItem(id: "film-\(server)", name: "\(city) by Night", serverID: server, type: .movie)
            let list = BaseItem(id: "list-\(server)", name: "\(city) Evenings", serverID: server, type: .playlist)
            let all = path.hasPrefix("/Playlists/") || path == "/Items" && query.contains("Movie") ? [film]
                : path == "/Items" && query.contains("Playlist") ? [list] : []
            let found = query.contains("searchTerm") && !query.contains("searchTerm=\(city)") ? [] : all
            return (200, Data("{\"Items\":".utf8) + json(found) + Data(",\"TotalRecordCount\":\(found.count)}".utf8))
        })
    }

    /// Alex is on Bristol and Leeds, Robin on Bristol.
    private func signedIn(_ folder: URL) async throws -> (AppModel, LibraryModel) {
        let defaults = try #require(testDefaults(suiteName: "signed-out-\(UUID())"))
        let app = makeApp(servers, folder: folder, prefs: Preferences(defaults: defaults))
        for account in [account("bristol", "Alex"), account("leeds", "Alex"), account("bristol", "Robin")] {
            await app.accounts.add(account, token: "T")
        }
        await app.start()
        let library = try #require(app.library)
        // As the window does when it opens.
        await library.sessionChanged()
        await library.load(library.grid(.movies))
        #expect(library.currentPerson == "Alex" && library.grid(.movies).all.count == 2)
        return (app, library)
    }
    private func finds(_ film: String, in model: LibrarySearchModel) async -> Bool {
        model.search.text = film
        await model.search.settled()
        return model.results?.top.contains { $0.title == film } == true
    }

    @Test func aServersFilmsGoWithIt() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (app, library) = try await signedIn(folder)
        #expect(await finds("Leeds by Night", in: library.librarySearch))
        await waitUntil { library.path == [.search] }
        library.open(try #require(library.grid(.movies).all.first { $0.title == "Leeds by Night" }))
        library.commandBar = CommandBarModel(library: library)
        let copy = PlayableCopy(
            serverID: "bristol", serverName: "Bristol", itemID: "film-bristol",
            source: MediaSource(id: "film-bristol", container: "mkv"))
        library.play(
            BaseItem(id: "film-bristol", name: "Bristol by Night", serverID: "bristol", type: .movie), copy: copy,
            from: .resume(nil))

        await app.signOut(account("leeds", "Alex"))
        #expect(library.path.isEmpty && library.search.text.isEmpty && library.commandBar == nil)
        #expect(library.playing != nil, "a film from the server that stays plays on")
        await library.load(library.grid(.movies))
        #expect(await !finds("Leeds by Night", in: library.librarySearch))
        #expect(await !finds("Leeds by Night", in: library.makeSearch()))
        #expect(await finds("Bristol by Night", in: library.librarySearch))

        // Signed in to it again, what is held stays: a server added takes nothing away.
        let held = library.grid(.movies)
        await app.accounts.add(account("leeds", "Alex"), token: "T")
        await library.session.reload()
        await library.sessionChanged()
        #expect(library.accounts.count == 2 && library.grid(.movies) === held)
    }

    private func window(_ app: AppModel) -> NSWindow {
        let size = CGSize(width: 1200, height: 700)
        return farWindow(RootView(app: app).frame(width: size.width, height: size.height), size: size)
    }

    /// The page on screen stays, and asks again for who is left: Discover stayed one grey row. The search field asked
    /// for the keys, as if ⌘F were pressed again.
    @Test func discoverFillsAgain() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (app, library) = try await signedIn(folder)
        await library.useSeerr(SeerrClient(
            baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("K"), transport: seerrServer))
        library.go(to: .explore)
        library.explore.mode = .discover
        let window = window(app)
        defer { window.orderOut(nil) }
        await waitUntil { library.discover.shelves != nil }
        app.focusSearch()
        await waitUntil { library.search.focused }
        window.makeFirstResponder(nil)
        await waitUntil { !library.search.focused }

        await app.signOut(account("leeds", "Alex"))
        await waitUntil { library.discover.shelves != nil }
        #expect(library.sidebar == .explore && library.discover.shelves?.isEmpty == false)
        #expect(!library.search.focused)
    }

    /// The playlists come after Home: until then their page said there were none, and a playlist's own was blank.
    @Test(arguments: [SidebarItem.playlists, .playlist("bristol/list-bristol")])
    func playlistsWaitForTheirServer(page: SidebarItem) async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (app, library) = try await signedIn(folder)
        await library.loadPlaylists()
        #expect(library.playlists.map(\.item.name) == ["Bristol Evenings", "Leeds Evenings"])
        library.go(to: page)
        let window = window(app)
        defer { window.orderOut(nil) }
        func waits() -> Bool {
            descendants(of: window.contentView ?? NSView()).contains { $0 is NSProgressIndicator }
        }
        try await Task.sleep(for: .milliseconds(600))
        #expect(!waits())

        servers.hold { $0.url?.query()?.contains("Playlist") == true }
        let out = Task { await app.signOut(account("leeds", "Alex")) }
        await servers.untilHeld()
        #expect(library.playlists.isEmpty)
        await waitUntil { waits() }
        servers.open()
        await out.value
        await waitUntil { !waits() }
        #expect(library.sidebar == page && library.playlists.map(\.item.name) == ["Bristol Evenings"])
    }

    /// Nobody is left who answers. Over http York says who it is before anything else is asked of it, so nothing was,
    /// and the page waited for good. A playlist of the last person's makes way for Home.
    @Test(arguments: [SidebarItem.playlists, .playlist("bristol/list-bristol")])
    func playlistsSayThatNobodyAnswers(page: SidebarItem) async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (app, library) = try await signedIn(folder)
        await app.accounts.add(account("york", "Sam", scheme: "http"), token: "T")
        await library.session.reload()
        await library.sessionChanged()
        await library.loadPlaylists()
        library.go(to: page)
        #expect(library.playlists.count == 2 && library.sidebar == page)
        await library.switchUser(to: "Sam")
        #expect(library.currentPerson == "Sam" && library.playlistsFailed)
        #expect(library.sidebar == (page == .playlists ? .playlists : .home))
    }

    /// And a server that comes back brings them back. Opened while Leeds was away, a grid went on without its film, and
    /// its playlist's page said it can't be reached, until they were opened again.
    @Test(arguments: [SidebarItem.favorites, .playlist("leeds/list-leeds")])
    func anOpenListAsksAgainOnceItsServerIsBack(page: SidebarItem) async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (app, library) = try await signedIn(folder)
        await library.loadPlaylists()
        let favorites = library.grid(.favorites)
        let evenings = try #require(library.playlist("leeds/list-leeds"))
        try #require(!favorites.loaded && !evenings.loaded)
        off.value.insert("leeds")
        await library.refreshHome()
        try #require(library.failingIDs == ["leeds"])
        library.go(to: page)
        let window = window(app)
        defer { window.orderOut(nil) }
        await waitUntil { page == .favorites ? favorites.loaded : evenings.failed }
        #expect(page != .favorites || favorites.partial && favorites.all.map(\.title) == ["Bristol by Night"])

        off.value.remove("leeds")
        await library.refreshHome()
        await waitUntil { page == .favorites ? favorites.all.count == 2 && !favorites.partial : evenings.loaded }
        #expect(library.sidebar == page && !evenings.failed)
    }

    /// What Search found lacks a server that was away until that one is back.
    @Test func searchAsksAgainOnceAServerIsBack() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (app, library) = try await signedIn(folder)
        let search = library.librarySearch
        off.value.insert("leeds")
        await library.refreshHome()
        // The film is held here. The playlist only Leeds can find.
        #expect(await finds("Leeds by Night", in: search) && search.results?.playlists.isEmpty == true)
        let window = window(app)
        defer { window.orderOut(nil) }
        // Once more while the window, slow beside the other tests' own, isn't up yet to see it.
        for _ in 0..<10 where search.results?.playlists.isEmpty == true {
            off.value.insert("leeds")
            await library.refreshHome()
            try await Task.sleep(for: .milliseconds(300))
            off.value.remove("leeds")
            await library.refreshHome()
            try await Task.sleep(for: .milliseconds(600))
        }
        #expect(search.results?.playlists.map(\.title) == ["Leeds Evenings"])
    }

    @Test func theCommandBarClosesWithThePerson() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (_, library) = try await signedIn(folder)
        let bar = CommandBarModel(library: library)
        library.commandBar = bar
        #expect(await finds("Leeds by Night", in: library.librarySearch))
        bar.query = "Leeds by Night"
        await library.switchUser(to: "Robin")
        #expect(library.currentPerson == "Robin" && library.commandBar == nil && library.path.isEmpty)
    }
}
