import AppKit
import Foundation
import KinofinModels
import SwiftUI
@testable import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinUI

/// `homeServer`, with a genre, a collection, a playlist and what its Movies library holds: the first three movies.
private let arrangedServer = FakeTransport { request in
    let query = Dictionary((URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") },
        uniquingKeysWith: { a, _ in a })
    func page(_ items: [BaseItem]) -> (Int, Data) {
        (200, Data("{\"Items\":\(String(decoding: json(items), as: UTF8.self)),\"TotalRecordCount\":\(items.count)}".utf8))
    }
    func named(_ id: String, _ name: String, _ type: ItemKind) -> BaseItem { BaseItem(id: id, name: name, serverID: "s1", type: type) }
    let types = query["includeItemTypes"] ?? ""
    switch (request.url?.path, query["parentId"]) {
    case ("/Genres", let parent): return page([named("g1", "Drama", "Genre")] + (parent == "v2" ? [] : [named("g2", "Romance", "Genre")]))
    case ("/Items", "v1"): return page(Array(movies.prefix(3)) + (types.contains("Playlist") ? [named("list", "Rainy Evening", .playlist)] : []))
    case ("/Items", "box"): return page(Array(movies.suffix(2)))
    case ("/Items", nil) where types == "BoxSet": return page([named("box", "The Harbour Collection", .boxSet)])
    case ("/Items", nil) where types == "Playlist": return page([named("list", "Rainy Evening", .playlist)])
    case ("/Items", nil) where query["genres"] == "Drama": return page([movies[1], movies[8]])
    default: return try homeServer.handle(request)
    }
}

private let moviesLibrary = LibraryID(server: "s1", item: "v1")

@MainActor private func arranged(_ folder: URL) async throws -> (AppModel, LibraryModel) {
    let (app, library) = try await signedIn(folder, server: arrangedServer)
    library.remembers = Preferences(defaults: try #require(testDefaults(suiteName: "home-rows-\(UUID().uuidString)")))
    return (app, library)
}

@MainActor private func hide(_ id: LibraryID, in library: LibraryModel) async {
    library.browse.setLibrary(id, shown: false)
    await library.browse.loadVisibility(servers: library.detailServers, skipping: [])
}

/// A library switched off in Settings › Libraries leaves every list; Continue Watching keeps what was started, and a
/// Trakt title in it isn't said to be missing.
@MainActor @Test func aHiddenLibraryLeavesTheMac() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await arranged(folder)
    let gone = Set(movies.prefix(3).map(\.name))
    func shows(_ items: [MergedItem]?) -> Bool { (items ?? []).contains { gone.contains($0.title) } }
    await library.load(library.grid(.movies))
    await library.loadPlaylists()
    await library.loadExplore()
    #expect(shows(library.homeContents.home?.recentMovies) && shows(library.items(in: library.grid(.movies))) && library.playlists.count == 1)

    await hide(moviesLibrary, in: library)
    let contents = library.homeContents
    #expect(!shows(contents.home?.hero) && contents.home?.hero.count == 5)
    #expect(!shows(contents.home?.recentMovies) && contents.home?.recentMovies.isEmpty == false)
    #expect(shows(contents.home?.continueWatching))
    #expect(!shows(library.items(in: library.grid(.movies))) && !shows(library.everything(in: library.grid(.movies))))
    #expect(library.playlists.isEmpty)
    let explore = library.explore.shown(library.visibility, genres: library.browse.visibleGenres)
    #expect(explore.genres?.map(\.name) == ["Drama"] && !shows(explore.decades.flatMap(\.items)))
    library.search.text = "paper"
    await library.search.settled()
    #expect(!shows(library.librarySearch.results?.top))
    #expect(await app.findTitles(named: "Paper Lanterns").allSatisfy { !gone.contains($0.name) })
    let titles = [TraktTitle(kind: .movie, title: movies[0].name, year: 2026, ids: TraktIDs(tmdb: 1001))]
    #expect(library.shown([WatchlistEntry(title: titles[0], owned: MergedItem(serverID: "s1", item: movies[0]))]).isEmpty)

    library.browse.setLibrary(moviesLibrary, shown: true)
    #expect(shows(library.items(in: library.grid(.movies))) && library.playlists.count == 1)
}

/// Home's rows as arranged in Settings: one first, one hidden, one of each kind added, each with See All.
@MainActor @Test func homeShowsTheRowsAsArranged() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await arranged(folder)
    let genre = HomePin(.genre("Drama"), title: "Drama")
    let box = HomePin(.collection(.init(server: "s1", item: "box")), title: "The Harbour Collection")
    let films = HomePin(.library(moviesLibrary), title: "Movies")
    library.browse.values.home = HomeRows(entries: [
        .init(row: .builtIn(.shows)), .init(row: .pin(genre)), .init(row: .pin(box)), .init(row: .builtIn(.upNext), enabled: false),
        .init(row: .pin(films)),
    ])
    #expect(library.homeContents.rows.map(\.row.title) == ["Recently Added Shows", "Recently Added Movies"])
    await library.loadAddedRows(library.addedRowsLoad)
    #expect(library.homeContents.rows.map(\.row.title)
        == ["Recently Added Shows", "Drama", "The Harbour Collection", "Movies", "Recently Added Movies"])
    // Home showing again asks nothing.
    let asked = arrangedServer.requests.count
    await library.loadAddedRows(library.addedRowsLoad)
    #expect(arrangedServer.requests.count == asked)

    library.showAll(of: genre)
    #expect(library.path == [.grid(.genre("Drama"))])
    library.path = []
    library.showAll(of: films)
    if case .grid(let kind)? = library.path.last {
        await library.load(library.grid(kind))
        #expect(kind.title == "Movies" && library.items(in: library.grid(kind)).count == 3)
    } else { Issue.record("no page") }
    library.path = []

    // A capture lays the hero out once, by the height the first row had: a tall one here, so every row is in the picture.
    library.homeShelfHeight = 1500
    let rep = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 2000).transaction { $0.animation = nil }, size: CGSize(width: 1440, height: 2000),
        name: "home-arranged", appearance: .darkAqua)
    #expect(hasContent(rep))
    // The hero leaves the first row, whichever it is, what it needs.
    #expect(library.homeShelfHeight > 200 && library.homeShelfHeight < 400)
    library.browse.values.home = HomeRows(entries: HomeRows.defaults.map { .init(row: $0.row, enabled: false) })
    #expect(library.homeContents.rows.isEmpty && !library.homeContents.isEmpty)
    let bare = try await renderWindow(
        RootView(app: app).frame(width: 1440, height: 900).transaction { $0.animation = nil }, size: CGSize(width: 1440, height: 900),
        name: "home-no-rows", appearance: .darkAqua)
    #expect(hasContent(bare) && library.homeShelfHeight == 0)
}

/// Another row coming first changes no row's height, and the hero still makes room for that one.
@MainActor @Test func theHeroMakesRoomForWhicheverRowIsFirst() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await arranged(folder)
    let window = farWindow(LibraryView(app: app, library: library).transaction { $0.animation = nil }, size: CGSize(width: 1200, height: 900))
    defer { window.orderOut(nil) }
    await waitUntil { window.contentView?.layoutSubtreeIfNeeded(); return library.homeShelfHeight > 0 }
    let stills = library.homeShelfHeight
    library.browse.values.home[enabled: .builtIn(.upNext)] = false
    await waitUntil { window.contentView?.layoutSubtreeIfNeeded(); return library.homeShelfHeight != stills }
    #expect(library.homeShelfHeight > stills, "\(stills) \(library.homeShelfHeight)")
}

/// Settings › Home and › Libraries, with rows added and libraries to hide.
@MainActor @Test func homePanesRender() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await arranged(folder)
    library.browse.values.home = HomeRows(entries: HomeRows.defaults
        + [.init(row: .pin(HomePin(.genre("Drama"), title: "Drama"))), .init(row: .pin(HomePin(.library(moviesLibrary), title: "Movies")), enabled: false)])
    await library.browse.loadLibraries(servers: library.detailServers, skipping: [])
    for (name, pane) in [("home", AnyView(HomePane(app: app))), ("libraries", AnyView(LibrariesPane(app: app)))] {
        let rep = try await renderWindow(
            pane.frame(width: 680).preferredColorScheme(.dark).transaction { $0.animation = nil }, size: CGSize(width: 680, height: 620),
            name: "settings-\(name)", appearance: .darkAqua)
        #expect(hasContent(rep), "\(name)")
    }
}

/// The pointer on Settings › Home's list: a row dragged down goes there, and a click on its checkbox is the checkbox's.
@MainActor @Test func homesRowsAreDraggedIntoOrder() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await arranged(folder)
    let window = farWindow(HomePane(app: app).frame(width: 680), size: CGSize(width: 680, height: 620))
    defer { window.orderOut(nil) }
    var found: (NSTableView, RowReorderView)?
    await waitUntil {
        guard let root = window.contentView?.superview else { return false }
        root.layoutSubtreeIfNeeded()
        let views = descendants(of: root)
        if let table = views.lazy.compactMap({ $0 as? NSTableView }).first, let drag = views.lazy.compactMap({ $0 as? RowReorderView }).first {
            found = (table, drag)
        }
        return found?.0.numberOfRows == 3
    }
    let (table, view) = try #require(found)
    try await Task.sleep(for: .milliseconds(100))
    func point(_ row: Int, x: CGFloat = 200, _ dy: CGFloat = 0) -> NSPoint {
        let rect = table.rect(ofRow: row)
        return table.convert(NSPoint(x: rect.minX + x, y: rect.midY + dy), to: nil)
    }
    func send(_ type: NSEvent.EventType, _ at: NSPoint) throws -> Bool { view.reorder.passes(try mouse(type, at: at, in: window)) }
    #expect(try send(.leftMouseDown, point(0, x: 14)) && send(.leftMouseUp, point(0, x: 14)), "the checkbox belongs to the list")
    #expect(try !send(.leftMouseDown, point(0)) && !send(.leftMouseDragged, point(1)) && !send(.leftMouseDragged, point(2, -4)))
    try await Task.sleep(for: .milliseconds(400))
    let frame = try #require(window.contentView?.superview)
    let held = try #require(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
    frame.cacheDisplay(in: frame.bounds, to: held)
    _ = try write(held, "settings-home-held")
    #expect(try !send(.leftMouseUp, point(2, 4)))
    let moved: [HomeRow] = [.builtIn(.movies), .builtIn(.shows), .builtIn(.upNext)]
    await waitUntil { library.browse.values.home.listed(watchlist: false).map(\.row) == moved }
    #expect(library.browse.values.home.listed(watchlist: false).map(\.row) == moved)
    #expect(library.homeContents.rows.map(\.row) == moved)
}
