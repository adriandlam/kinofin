import Foundation
@testable import KinofinKit
import KinofinModels
import KinofinTestSupport
import os
import Testing

@testable import KinofinUI

private let serverA = Account(
    serverID: "s1", serverName: "home", baseURL: URL(string: "https://a.example.com")!, userID: "u1",
    userName: "alex", primaryImageTag: nil)
private let serverB = Account(
    serverID: "s2", serverName: "edinburgh", baseURL: URL(string: "https://b.example.com")!, userID: "u9",
    userName: "alex", primaryImageTag: nil)

private struct Page: Encodable {
    let items: [BaseItem]
    let total: Int
    enum CodingKeys: String, CodingKey { case items = "Items", total = "TotalRecordCount" }
}

private func movie(_ tmdb: Int, _ name: String, server: String) -> BaseItem {
    var m = BaseItem(id: "\(server)-\(tmdb)", name: name, serverID: server, type: "Movie")
    m.providerIDs = ["Tmdb": String(tmdb)]
    return m
}

private func query(_ request: URLRequest) -> [String: String] {
    Dictionary(
        (URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
        uniquingKeysWith: { a, _ in a })
}

/// `/Items` answered from `lists` by host, paged as Jellyfin pages.
private func catalogue(_ lists: [String: [BaseItem]]) -> FakeTransport {
    FakeTransport { request in
        // A title marked watched from this Mac: the server takes it.
        if request.url?.path.hasPrefix("/UserPlayedItems/") == true { return (204, Data()) }
        guard request.url?.path == "/Items", let all = lists[request.url?.host() ?? ""] else { return (404, Data()) }
        let q = query(request)
        let start = Int(q["startIndex"] ?? "0")!, limit = Int(q["limit"] ?? "200")!
        let page = Array(all.dropFirst(start).prefix(limit))
        return (200, try JellyfinJSON.encoder.encode(Page(items: page, total: all.count)))
    }
}

@MainActor @Test func loadsAllPages() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let all = (0..<450).map { movie($0, "Title \($0)", server: "s1") }
    let transport = catalogue(["a.example.com": all])
    let library = await gridLibrary(transport, folder: folder, accounts: [serverA])
    let model = library.grid(.movies)
    await library.load(model)
    #expect(transport.requests.filter { $0.url?.path == "/Items" }.count == 3)
    #expect(library.items(in: model).count == 450)
    #expect(library.items(in: model).first?.title == "Title 0" && library.items(in: model).last?.title == "Title 449")
}

@MainActor @Test func availableOnFilters() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = catalogue([
        "a.example.com": [movie(1, "Both", server: "s1"), movie(2, "Only A", server: "s1")],
        "b.example.com": [movie(1, "Both", server: "s2")],
    ])
    let library = await gridLibrary(transport, folder: folder, accounts: [serverA, serverB])
    let model = library.grid(.movies)
    await library.load(model)
    #expect(library.items(in: model).map(\.title) == ["Both", "Only A"])
    model.choice.availableOn = "s2"
    #expect(library.items(in: model).map(\.title) == ["Both"])
    #expect(LibraryGridView.sortLabel(model.choice, kind: .movies, accounts: library.accounts) == "Date Added, edinburgh Only")
    model.choice.genre = "Drama"
    #expect(LibraryGridView.sortLabel(model.choice, kind: .movies, accounts: library.accounts) == "Date Added, Drama, edinburgh Only")
    model.choice.genre = nil
    model.choice.availableOn = "s1"
    #expect(library.items(in: model).map(\.title) == ["Both", "Only A"])
}

@MainActor @Test func sortAppliesToMerged() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    // The server's SortName order, which drops "The": kept as it came.
    let transport = catalogue([
        "a.example.com": [movie(1, "Arrival", server: "s1"), movie(2, "The Boat", server: "s1"), movie(3, "Cargo", server: "s1")],
        "b.example.com": [movie(4, "Badlands", server: "s2"), movie(3, "Cargo", server: "s2")],
    ])
    let library = await gridLibrary(transport, folder: folder, accounts: [serverA, serverB])
    let model = library.grid(.movies)
    model.choice.sort = .title
    model.choice.ascending = true
    await library.load(model)
    #expect(transport.requests.allSatisfy { query($0)["sortBy"] == "SortName" && query($0)["sortOrder"] == "Ascending" })
    #expect(library.items(in: model).map(\.title) == ["Arrival", "Badlands", "The Boat", "Cargo"])
    #expect(library.items(in: model).last?.copies.count == 2)
}

/// All, Unwatched and Favorites are cut from the list the grid already holds: a change asks no server, and the
/// number beside the title goes straight from one count to the next (owner, 2026-12-02: "first goes <number> then 0
/// then <number>", with "Nothing Unwatched" showing in between).
@MainActor @Test func theFilterAsksNoServer() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var seen = movie(1, "Arrival", server: "s1")
    seen.userData = UserData(played: true)
    var loved = movie(2, "The Boat", server: "s1")
    loved.userData = UserData(isFavorite: true)
    let transport = catalogue(["a.example.com": [seen, loved, movie(3, "Cargo", server: "s1")], "b.example.com": []])
    let library = await gridLibrary(transport, folder: folder, accounts: [serverA, serverB])
    let model = library.grid(.movies)
    await library.load(model)
    #expect(transport.requests.allSatisfy { query($0)["filters"] == nil && query($0)["includeItemTypes"] == "Movie" })
    #expect(model.loaded && library.items(in: model).count == 3)
    let asked = transport.requests.count
    model.choice.filter = .unwatched
    #expect(library.items(in: model).map(\.title) == ["The Boat", "Cargo"])
    model.choice.filter = .favorites
    #expect(library.items(in: model).map(\.title) == ["The Boat"])
    model.choice.filter = .all
    #expect(library.items(in: model).count == 3)
    await library.load(model)
    #expect(transport.requests.count == asked)
    // What the filter's next click will show is known before the click, for its posters to be fetched.
    #expect(Set(LibraryGridView.otherFirstScreens(model, in: library.everything(in: model)).map(\.title)) == ["The Boat", "Cargo"])
    // Nor for a page without the filter, where nothing shows them.
    #expect(LibraryGridView.otherFirstScreens(library.grid(.collections), in: library.everything(in: model)).isEmpty)
    // A title marked from this Mac joins or leaves the cut at once.
    model.choice.filter = .unwatched
    await library.titles.change(library.items(in: model)[0], .played(true))
    #expect(library.items(in: model).map(\.title) == ["Cargo"])
}

/// A list on screen is replaced only by one every server has had its say in. The first server to answer a new sort
/// with nothing of the kind (a server of movies, asked for shows) emptied the grid and its count until the other
/// answered.
@MainActor @Test func aNewSortKeepsTheListUntilEveryServerAnswers() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let lists = ["a.example.com": [movie(1, "Arrival", server: "s1"), movie(2, "The Boat", server: "s1")], "b.example.com": [BaseItem]()]
    let transport = GatedTransport(catalogue(lists))
    let store = AccountStore(
        file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain(), service: "t"))
    for account in [serverA, serverB] { await store.add(account, token: "T") }
    let library = makeLibrary(
        accounts: store, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), transport: transport,
        cache: HomeCache(file: folder.appending(path: "home.json")),
        imageCache: DiskImageCache(directory: folder.appending(path: "images")))
    await library.loadAccounts()
    let model = library.grid(.movies)
    await library.load(model)
    #expect(library.items(in: model).count == 2 && model.loaded)

    transport.hold { $0.url?.host() == "a.example.com" }
    model.choice.sort = .title
    let reload = Task { await library.load(model) }
    // The empty server has answered; the other is still held.
    await transport.untilHeld()
    for _ in 0..<50 { await Task.yield() }
    #expect(transport.held == 1)
    #expect(library.items(in: model).count == 2, "\(library.items(in: model).count)")
    transport.open()
    await reload.value
    #expect(library.items(in: model).count == 2)
}

/// A grid left while it loads keeps loading: what it had so far was kept as the whole list for as long as the window
/// lived.
@MainActor @Test func aGridLeftMidLoadStillLoadsAll() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let all = (0..<450).map { movie($0, "Title \($0)", server: "s1") }
    let transport = GatedTransport(catalogue(["a.example.com": all]))
    let store = AccountStore(
        file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain(), service: "t"))
    await store.add(serverA, token: "T")
    let library = makeLibrary(
        accounts: store, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), transport: transport,
        cache: HomeCache(file: folder.appending(path: "home.json")),
        imageCache: DiskImageCache(directory: folder.appending(path: "images")))
    await library.loadAccounts()
    let model = library.grid(.movies)
    transport.hold { _ in true }
    // The page's own task, cancelled when the page goes.
    let page = Task { await library.load(model) }
    await transport.untilHeld()
    page.cancel()
    transport.open()
    await page.value
    await library.load(model)
    #expect(library.items(in: model).count == 450 && model.loaded)
}

/// A server's TotalRecordCount is only a hint: Int.max must not overflow, and empty pages end the paging.
@MainActor @Test func hugeTotalIsBounded() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = FakeTransport { request in
        guard request.url?.path == "/Items" else { return (404, Data()) }
        let first = query(request)["startIndex"] == "0"
        let items = first ? [movie(1, "Arrival", server: "s1")] : []
        return (200, try JellyfinJSON.encoder.encode(Page(items: items, total: Int.max)))
    }
    let library = await gridLibrary(transport, folder: folder, accounts: [serverA])
    let model = library.grid(.movies)
    await library.load(model)
    #expect(library.items(in: model).map(\.title) == ["Arrival"])
    #expect(transport.requests.count <= 8)
}

/// A mark made while a refresh is on its way survives it: the list the refresh brings was asked for before the
/// mark, and assigned whole it took the mark back off.
@MainActor @Test func aWatchedMarkSurvivesARefreshInFlight() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = GatedTransport(catalogue(["a.example.com": [movie(1, "Arrival", server: "s1"), movie(2, "The Boat", server: "s1")]]))
    let store = AccountStore(
        file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain(), service: "t"))
    await store.add(serverA, token: "T")
    let library = makeLibrary(
        accounts: store, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), transport: transport,
        cache: HomeCache(file: folder.appending(path: "home.json")),
        imageCache: DiskImageCache(directory: folder.appending(path: "images")))
    await library.loadAccounts()
    let model = library.grid(.movies)
    await library.load(model)
    let then = Date()
    library.now = { then.addingTimeInterval(GridRules.freshFor + 1) }
    transport.hold { _ in true }
    let refresh = Task { await library.load(model) }
    await waitUntil { transport.held > 0 }
    let mark = Task { await library.titles.change(library.items(in: model)[0], .played(true)) }
    await waitUntil { library.items(in: model)[0].isPlayed }
    transport.open()
    await refresh.value
    #expect(library.items(in: model)[0].isPlayed, "the refresh took the mark back off")
    #expect(await mark.value == .sent && library.items(in: model)[0].isPlayed)
}

/// A genre's page opens on the titles of it the Movies and TV Shows lists already hold, at once, and the servers'
/// list replaces them only when it is whole: it opened on grey tiles while every page of the genre was asked for,
/// and the first page alone would have shrunk it.
@MainActor @Test func aGenrePageShowsTheHeldTitlesAtOnce() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    func title(_ n: Int, _ type: String, _ genre: String) -> BaseItem {
        var item = BaseItem(id: "s1-\(n)", name: "Title \(n)", serverID: "s1", type: ItemKind(rawValue: type))
        item.providerIDs = ["Tmdb": String(n)]
        item.genres = [genre]
        return item
    }
    let all = (0..<450).map { title($0, "Movie", "Crime") } + (450..<500).map { title($0, "Movie", "Drama") }
        + (500..<503).map { title($0, "Series", "Crime") }
    let server = FakeTransport { request in
        guard request.url?.path == "/Items" else { return (404, Data()) }
        let q = query(request)
        let types = (q["includeItemTypes"] ?? "").split(separator: ",").map(String.init)
        let list = all.filter { item in types.contains(item.type.rawValue) && (q["genres"].map { item.genres?.contains($0) == true } ?? true) }
        let start = Int(q["startIndex"] ?? "0")!, limit = Int(q["limit"] ?? "200")!
        return (200, try JellyfinJSON.encoder.encode(Page(items: Array(list.dropFirst(start).prefix(limit)), total: list.count)))
    }
    let transport = GatedTransport(server)
    let store = AccountStore(
        file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain(), service: "t"))
    await store.add(serverA, token: "T")
    let library = makeLibrary(
        accounts: store, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), transport: transport,
        cache: HomeCache(file: folder.appending(path: "home.json")),
        imageCache: DiskImageCache(directory: folder.appending(path: "images")))
    await library.loadAccounts()
    for kind in [GridKind.movies, .shows] { await library.load(library.grid(kind)) }
    // The genre's first page answers; the rest wait.
    transport.hold { query($0)["genres"] != nil && query($0)["startIndex"] != "0" }
    let genre = library.grid(.genre("Crime"))
    let load = Task { await library.load(genre) }
    await waitUntil { transport.held > 0 }
    for _ in 0..<50 { await Task.yield() }
    // The count beside the title is left blank until the list is whole: the page shows it only once loaded.
    #expect(library.items(in: genre).count == 453 && !genre.loaded, "\(library.items(in: genre).count)")
    transport.open()
    await load.value
    #expect(library.items(in: genre).count == 453 && genre.loaded)
}

@MainActor private func gridLibrary(_ transport: any HTTPTransport, folder: URL, accounts: [Account]) async -> LibraryModel {
    let store = AccountStore(
        file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain(), service: "t"))
    for account in accounts { await store.add(account, token: "T") }
    let library = makeLibrary(
        accounts: store, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), transport: transport,
        cache: HomeCache(file: folder.appending(path: "home.json")),
        imageCache: DiskImageCache(directory: folder.appending(path: "images")))
    await library.loadAccounts()
    return library
}

/// Movies opens at once on the next launch with the list the last one saved, its count with it, and is asked again
/// once behind it: replaced when the servers' list is whole, the count going from one number straight to the next.
@MainActor @Test func aSavedGridShowsAtOnceOnTheNextLaunch() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let before = (0..<3).map { movie($0, "Title \($0)", server: "s1") }
    let first = await gridLibrary(catalogue(["a.example.com": before]), folder: folder, accounts: [serverA])
    await first.load(first.grid(.movies))
    await first.grid(.movies).saved()
    let server = catalogue(["a.example.com": before + [movie(9, "Title 9", server: "s1")]])
    let gate = GatedTransport(server)
    let next = await gridLibrary(gate, folder: folder, accounts: [serverA])
    let grid = next.grid(.movies)
    gate.hold { _ in true }
    let load = Task { await next.load(grid) }
    await waitUntil { gate.held > 0 }
    #expect(next.items(in: grid).map(\.title) == ["Title 0", "Title 1", "Title 2"] && grid.loaded)
    gate.open()
    await load.value
    #expect(next.items(in: grid).count == 4)
    // Asked again once; then it is fresh.
    let asked = server.requests.count
    await next.load(grid)
    #expect(server.requests.count == asked)
}

/// A list saved for other people, or in another order, is not shown: the next launch asks the servers instead.
@MainActor @Test func aSavedGridIsOnlyForItsPeopleAndOrder() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = catalogue(["a.example.com": [movie(1, "Arrival", server: "s1")], "b.example.com": [movie(2, "Badlands", server: "s2")]])
    let first = await gridLibrary(transport, folder: folder, accounts: [serverA])
    await first.load(first.grid(.movies))
    await first.grid(.movies).saved()
    /// What a launch shows before any server answers: the list saved, if it is this launch's.
    func atLaunch(_ accounts: [Account], sort: SortField = .dateAdded) async -> [MergedItem] {
        let gate = GatedTransport(transport)
        let library = await gridLibrary(gate, folder: folder, accounts: accounts)
        let grid = library.grid(.movies)
        grid.choice.sort = sort
        gate.hold { _ in true }
        let load = Task { await library.load(grid) }
        await waitUntil { gate.held > 0 }
        let shown = grid.all
        // Left there: a load that landed would save its own list over the first launch's.
        grid.invalidate(forget: false)
        gate.open()
        await load.value
        return shown
    }
    #expect(await atLaunch([serverA]).count == 1)
    #expect(await atLaunch([serverA, serverB]).isEmpty)
    #expect(await atLaunch([serverA], sort: .title).isEmpty)
}

/// A server that fails its first page leaves the list held as it was, and nothing is saved: its titles went from the
/// grid a moment after showing, and from the next launch's too.
@MainActor @Test func aGridKeepsItsListWhenAServerFailsItsFirstPage() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let down = OSAllocatedUnfairLock(initialState: false)
    let online = catalogue(["a.example.com": [movie(1, "Arrival", server: "s1")], "b.example.com": [movie(2, "Badlands", server: "s2")]])
    let transport = FakeTransport { request in
        if down.withLock({ $0 }), request.url?.host() == "b.example.com" { throw URLError(.timedOut) }
        return try online.handle(request)
    }
    let library = await gridLibrary(transport, folder: folder, accounts: [serverA, serverB])
    let grid = library.grid(.movies)
    await library.load(grid)
    await grid.saved()
    down.withLock { $0 = true }
    let then = Date()
    library.now = { then.addingTimeInterval(GridRules.freshFor + 1) }
    await library.load(grid)
    #expect(library.items(in: grid).count == 2)
    await grid.saved()
    let next = await gridLibrary(transport, folder: folder, accounts: [serverA, serverB])
    await next.load(next.grid(.movies))
    #expect(next.items(in: next.grid(.movies)).count == 2)
}

/// A genre's page with one server down still lands, with its count: the titles the other sent, and the down one's as the
/// held lists had them. The titles cut from those lists stayed up with no count, on every visit.
@MainActor @Test func aGenrePageWithAServerDownGetsItsCount() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    func crime(_ tmdb: Int, _ name: String, server: String) -> BaseItem {
        var item = movie(tmdb, name, server: server)
        item.genres = ["Crime"]
        return item
    }
    let online = catalogue(["a.example.com": [crime(1, "Arrival", server: "s1")], "b.example.com": [crime(2, "Badlands", server: "s2")]])
    let transport = FakeTransport { request in
        if request.url?.host() == "b.example.com", query(request)["genres"] != nil { throw URLError(.timedOut) }
        return try online.handle(request)
    }
    let library = await gridLibrary(transport, folder: folder, accounts: [serverA, serverB])
    await library.load(library.grid(.movies))
    let genre = library.grid(.genre("Crime"))
    await library.load(genre)
    #expect(genre.loaded && genre.partial && library.items(in: genre).map(\.title) == ["Arrival", "Badlands"])
}
