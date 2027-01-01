import AppKit
import Foundation
import KinofinModels
import SwiftUI
@testable import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinUI

private let defaultSidebar: [SidebarItem] = [
    .home, .explore, .movies, .shows, .collections, .genres, .favorites, .playlists, .downloads,
]

@MainActor @Test func sidebarOrder() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    #expect(library.sidebarRows == defaultSidebar)
    await library.useSeerr(SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("K"),
        transport: FakeTransport { _ in (404, Data()) }))
    #expect(library.sidebarRows == defaultSidebar)
}

/// `defaultSidebar` is what a server without live TV gives.
@MainActor @Test func liveTVHasARowWhereAServerHasIt() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder, server: tvServer())
    let rows: [SidebarItem] = [
        .home, .explore, .movies, .shows, .liveTV, .collections, .genres, .favorites, .playlists, .downloads,
    ]
    #expect(library.sidebarRows == rows)
    #expect(SidebarItem.liveTV.key == LibraryLink.Kind.liveTV.rawValue && SidebarItem.liveTV.title == "Live TV")
}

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

private func item(_ id: String, _ name: String, _ type: String, server: String, tmdb: String? = nil) -> BaseItem {
    var m = BaseItem(id: id, name: name, serverID: server, type: ItemKind(rawValue: type))
    m.providerIDs = tmdb.map { ["Tmdb": $0] }
    return m
}

@MainActor private func library(_ transport: FakeTransport, folder: URL) async -> LibraryModel {
    let store = AccountStore(
        file: folder.appending(path: "accounts.json"),
        credentials: CredentialStore(keychain: FakeKeychain(), service: "t"))
    for account in [serverA, serverB] { await store.add(account, token: "T") }
    let library = makeLibrary(
        accounts: store, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), transport: transport,
        cache: HomeCache(file: folder.appending(path: "home.json")),
        imageCache: DiskImageCache(directory: folder.appending(path: "images")))
    await library.loadAccounts()
    return library
}

/// One collection on two servers is one tile; opening it lists both servers' members, merged.
@MainActor @Test func collectionsMerge() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = FakeTransport { request in
        let q = Dictionary(
            (URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
            uniquingKeysWith: { a, _ in a })
        let host = request.url?.host() == "a.example.com" ? "s1" : "s2"
        let items: [BaseItem]
        switch (q["includeItemTypes"], q["parentId"]) {
        case ("BoxSet", nil): items = [item("\(host)-bx", "Harbour Collection", "BoxSet", server: host)]
        case (_, "s1-bx"): items = [item("a1", "The First Tide", "Movie", server: "s1", tmdb: "1"), item("a2", "The Second Tide", "Movie", server: "s1", tmdb: "2")]
        case (_, "s2-bx"): items = [item("b2", "The Second Tide", "Movie", server: "s2", tmdb: "2"), item("b3", "The Third Tide", "Movie", server: "s2", tmdb: "3")]
        default: return (404, Data())
        }
        return (200, try JellyfinJSON.encoder.encode(Page(items: items, total: items.count)))
    }
    let library = await library(transport, folder: folder)
    let collections = library.grid(.collections)
    await library.load(collections)
    let box = try #require(library.items(in: collections).first)
    #expect(library.items(in: collections).count == 1 && box.copies.map(\.serverID).sorted() == ["s1", "s2"])
    let members = library.grid(.collection(box))
    await library.load(members)
    #expect(Set(library.items(in: members).map(\.title)) == ["The First Tide", "The Second Tide", "The Third Tide"])
    #expect(library.items(in: members).first { $0.title == "The Second Tide" }?.copies.count == 2)
}

/// Favorites asks for every favourite once; All, Movies and TV Shows are cut from them here, with no request.
@MainActor @Test func favoritesFilter() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    // Both servers hold both: one tile each.
    func favourite(_ id: String, _ name: String, _ type: String, tmdb: String) -> BaseItem {
        var item = item(id, name, type, server: "s1", tmdb: tmdb)
        item.userData = UserData(isFavorite: true)
        return item
    }
    let items = [favourite("m1", "The First Tide", "Movie", tmdb: "1"), favourite("t1", "Harbour Lights", "Series", tmdb: "2")]
    let transport = FakeTransport { request in
        if request.url?.path.hasPrefix("/UserFavoriteItems/") == true { return (204, Data()) }
        guard request.url?.path == "/Items" else { return (404, Data()) }
        return (200, try JellyfinJSON.encoder.encode(Page(items: items, total: items.count)))
    }
    let library = await library(transport, folder: folder)
    let favorites = library.grid(.favorites)
    #expect(favorites.query.types == ["Movie", "Series"] && favorites.query.filter == .favorites)
    await library.load(favorites)
    let asked = transport.requests.count
    #expect(favorites.loaded && library.items(in: favorites).count == 2)
    favorites.choice.favoriteFilter = .movies
    #expect(library.items(in: favorites).map(\.title) == ["The First Tide"])
    favorites.choice.favoriteFilter = .shows
    #expect(library.items(in: favorites).map(\.title) == ["Harbour Lights"])
    #expect(favorites.query.types == ["Movie", "Series"] && transport.requests.count == asked)
    // One no longer a favourite leaves the page at once.
    await library.titles.change(try #require(library.items(in: favorites).first), .favorite(false))
    #expect(library.items(in: favorites).isEmpty)
}

/// A click lights its row before its page is built: the page swaps a turn later, so the selection never waits on it
/// (owner, 2026-12-05: the highlight "moves just a little later than expected").
@MainActor @Test func aClickedRowLightsBeforeItsPageIsBuilt() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    let controller = NSHostingController(rootView: LibraryView(app: app, library: library).frame(width: 1200, height: 700))
    controller.sizingOptions = []
    let window = NSWindow(
        contentRect: NSRect(x: -10_000, y: -10_000, width: 1200, height: 700), styleMask: [.titled, .fullSizeContentView],
        backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentViewController = controller
    defer { window.close() }
    func outlines(_ view: NSView) -> [NSOutlineView] { (view as? NSOutlineView).map { [$0] } ?? view.subviews.flatMap(outlines) }
    var found: NSOutlineView?
    await waitUntil {
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        found = window.contentView.flatMap { outlines($0).first }
        return found != nil
    }
    let outline = try #require(found)
    // Home, Explore and the catalog section’s blank group row precede Movies.
    let row = 3
    try #require(row < outline.numberOfRows)
    outline.selectRowIndexes([row], byExtendingSelection: false)
    #expect(library.sidebar == .home, "the page was built in the click")
    await waitUntil { library.sidebar == .movies }
    #expect(library.sidebar == .movies && outline.selectedRow == row)
}

@MainActor @Test func sidebarFollowsTheSavedOrderAndKeepsHiddenRowsInPlace() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "hidden-\(UUID().uuidString)")))
    let person = try #require(library.currentPerson)
    prefs.sidebarOrder = ["requests", "traktLists", "collections", "shows", "explore"]
    prefs.setHiddenSidebarRows(["shows", "favorites"], for: person)
    library.remembers = prefs
    #expect(library.sidebarRows == [.home, .explore, .collections, .movies, .genres, .playlists, .downloads])
    library.moveSidebarRows(in: .catalog, from: [2], to: 0)
    prefs.setHiddenSidebarRows([], for: person)
    library.remembers = prefs
    #expect(library.sidebarRows == [.home, .explore, .genres, .shows, .collections, .movies, .favorites, .playlists, .downloads])
}

/// A row dragged within its section: the order is kept between launches, Home never moves, and ⌘n, the Go menu and
/// the command bar follow what's on screen.
@MainActor @Test func aDraggedRowStaysWhereItWasPut() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "order-\(UUID().uuidString)")))
    library.remembers = prefs
    #expect(library.sidebarRows == defaultSidebar)
    library.moveSidebarRows(in: .catalog, from: [3], to: 0)
    let moved: [SidebarItem] = [.home, .explore, .genres, .movies, .shows, .collections, .favorites, .playlists, .downloads]
    #expect(library.sidebarRows == moved)
    #expect(app.goTitles == moved.map(\.title))
    app.go(toRow: 2)
    await waitUntil { library.sidebar == .genres }
    #expect(library.sidebar == .genres)
    // A new launch reads it back.
    library.remembers = nil
    #expect(library.sidebarRows == defaultSidebar)
    library.remembers = prefs
    #expect(library.sidebarRows == moved)
}

/// The sidebar's list takes a row's drag, and after a move a click on a row is still that row's.
@MainActor @Test func theSidebarListTakesDrags() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    library.remembers = Preferences(defaults: try #require(testDefaults(suiteName: "drag-\(UUID().uuidString)")))
    library.moveSidebarRows(in: .catalog, from: [3], to: 0)
    let controller = NSHostingController(rootView: LibraryView(app: app, library: library).frame(width: 1200, height: 700))
    controller.sizingOptions = []
    let window = NSWindow(
        contentRect: NSRect(x: -10_000, y: -10_000, width: 1200, height: 700), styleMask: [.titled, .fullSizeContentView],
        backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentViewController = controller
    defer { window.close() }
    func outlines(_ view: NSView) -> [NSOutlineView] { (view as? NSOutlineView).map { [$0] } ?? view.subviews.flatMap(outlines) }
    var found: NSOutlineView?
    await waitUntil {
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        found = window.contentView.flatMap { outlines($0).first }
        return found != nil
    }
    let outline = try #require(found)
    // A row of a section drags; Home doesn't.
    func drags(_ row: Int) -> Bool {
        outline.item(atRow: row).flatMap { outline.dataSource?.outlineView?(outline, pasteboardWriterForItem: $0) } != nil
    }
    #expect(drags(3) && !drags(0) && !drags(1))
    // Genres is now first in the catalog section.
    outline.selectRowIndexes([3], byExtendingSelection: false)
    await waitUntil { library.sidebar == .genres }
    #expect(library.sidebar == .genres)
}

/// ⌘3 and ⌘K's Go To light their row before the page is built, as a click does: the page swaps a turn later, and
/// the sidebar already shows the row when it does.
@MainActor @Test func aRowChosenByKeyLightsBeforeItsPageIsBuilt() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder)
    // Ordered in, so its display cycle runs as a window on screen does: the row lights only when the sidebar draws.
    let window = farWindow(LibraryView(app: app, library: library), size: CGSize(width: 1200, height: 700))
    defer { window.orderOut(nil) }
    func outlines(_ view: NSView) -> [NSOutlineView] { (view as? NSOutlineView).map { [$0] } ?? view.subviews.flatMap(outlines) }
    var found: NSOutlineView?
    await waitUntil {
        window.contentView?.superview?.layoutSubtreeIfNeeded()
        found = window.contentView.flatMap { outlines($0).first }
        return found != nil
    }
    let outline = try #require(found)
    let movies = 3
    // The row lit as the page swaps: onChange runs on the main thread, in the swap's willSet.
    // The page under it stays up until then too: popped on the key, it was built on the key.
    final class Lit: @unchecked Sendable { var rows: [Int] = []; var paths: [Int] = [] }
    let lit = Lit()
    nonisolated(unsafe) let (seen, model) = (outline, library)
    func watch() {
        withObservationTracking { _ = library.sidebar } onChange: {
            lit.rows.append(seen.selectedRow)
            lit.paths.append(MainActor.assumeIsolated { model.path.count })
        }
    }
    library.open(try #require(library.home?.recentShows.first))
    await waitUntil { library.path.count == 1 }
    try await Task.sleep(for: .milliseconds(100))
    watch()
    app.go(toRow: 2)
    #expect(library.sidebar == .home && library.chosen == .movies, "the page was built in the key press")
    await waitUntil { library.sidebar == .movies }
    #expect(lit.rows == [movies], "the row lit only with its page")
    #expect(lit.paths == [1], "the page under it was popped on the key")
    #expect(library.chosen == nil)

    watch()
    let bar = CommandBarModel(library: library)
    bar.run(.goTo(.home, shortcut: "⌘1"), play: false) {}
    #expect(library.sidebar == .movies && library.chosen == .home)
    await waitUntil { library.sidebar == .home }
    #expect(lit.rows == [movies, 0])
}

/// A filter, a season tab or Explore's switch takes the click at once and its page follows a turn later: the
/// segment and the underline never wait on the grid or the row they rebuild.
@MainActor @Test func aControlTakesItsChoiceBeforeThePageRebuilds() async {
    var model = ItemFilter.all
    var shown: ItemFilter?
    let filter = echoed(Binding(get: { model }, set: { model = $0 }), shown: Binding(get: { shown }, set: { shown = $0 }))
    filter.wrappedValue = .unwatched
    #expect(filter.wrappedValue == .unwatched && model == .all, "the grid was cut in the click")
    // A second click before the first lands: the last one wins.
    filter.wrappedValue = .favorites
    await waitUntil { model == .favorites }
    #expect(shown == nil && filter.wrappedValue == .favorites)
}
