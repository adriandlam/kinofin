import Foundation
import KinofinModels
import os
@testable import KinofinKit
import KinofinTestSupport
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
    enum CodingKeys: String, CodingKey { case items = "Items", total = "TotalRecordCount" }
    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(items, forKey: .items)
        try c.encode(items.count, forKey: .total)
    }
}

private func playlist(_ id: String, _ name: String, server: String) -> BaseItem {
    var p = BaseItem(id: id, name: name, serverID: server, type: "Playlist")
    p.mediaType = "Video"
    return p
}

private func entry(_ id: String, _ name: String, entry: String) -> BaseItem {
    var m = BaseItem(id: id, name: name, serverID: "s1", type: "Movie")
    m.playlistItemID = entry
    return m
}

/// Each server's playlists, the entries of home's "Rainy Sundays", and any movie as the fixture's.
private func server() -> FakeTransport {
    FakeTransport { request in
        let host = request.url?.host() ?? ""
        let path = request.url?.path ?? ""
        let q = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        switch (host, path) {
        case (_, "/Items") where q.contains(URLQueryItem(name: "includeItemTypes", value: "Playlist")):
            let lists = host == "a.example.com"
                ? [playlist("p1", "Rainy Sundays", server: "s1")]
                : [playlist("p2", "Rainy Sundays", server: "s2"), playlist("p3", "Long Weekends", server: "s2")]
            return (200, try JellyfinJSON.encoder.encode(Page(items: lists)))
        case ("a.example.com", "/Playlists/p1/Items") where request.httpMethod == "GET":
            let items = [entry("m1", "The Long Voyage", entry: "e1"), entry("m2", "Quiet Harbour", entry: "e2"), entry("m1", "The Long Voyage", entry: "e3")]
            return (200, try JellyfinJSON.encoder.encode(Page(items: items)))
        case (_, "/Playlists/p2/Items") where request.httpMethod == "GET": return (200, try JellyfinJSON.encoder.encode(Page(items: [])))
        case (_, "/Playlists/p1/Items"), (_, "/Playlists/p2/Items"): return (204, Data())
        case (_, "/Playlists"): return (200, Data(#"{"Id":"p9"}"#.utf8))
        case (_, let p) where p.hasPrefix("/Items/m"): return (200, Fixture.data("item-movie.json"))
        default: return (404, Data())
        }
    }
}

@MainActor private func library(_ transport: any HTTPTransport, folder: URL) async -> LibraryModel {
    let store = AccountStore(
        file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain(), service: "t"))
    for account in [serverA, serverB] { await store.add(account, token: "T") }
    let library = makeLibrary(
        accounts: store, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), transport: transport,
        cache: HomeCache(file: folder.appending(path: "home.json")),
        imageCache: DiskImageCache(directory: folder.appending(path: "images")))
    await library.loadAccounts()
    return library
}

private func movie(on servers: [String]) -> MergedItem {
    MergedItem(id: "tmdb:1", copies: servers.map { ItemCopy(serverID: $0, item: BaseItem(id: "m-\($0)", name: "The Long Voyage", serverID: $0, type: "Movie")) })
}

/// Every server's playlists by name in the sidebar; a name two servers share says whose each is.
@MainActor @Test func playlistsFromEveryServer() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = await library(server(), folder: folder)
    await library.loadPlaylists()
    #expect(library.playlists.map(library.playlistTitle) == ["Long Weekends", "Rainy Sundays (home)", "Rainy Sundays (edinburgh)"])
    // Add to Playlist offers only the playlists on a server that has the title.
    #expect(library.playlists(for: movie(on: ["s1"])).map(\.playlistID) == ["p1"])
    #expect(library.playlists(for: movie(on: ["s1", "s2"])).count == 3)
}

/// A playlist's page: its titles in its order (one title twice is two entries), Remove from Playlist takes the one
/// clicked, and Play starts the first with the rest queued.
@MainActor @Test func playlistPage() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = server()
    let library = await library(transport, folder: folder)
    await library.loadPlaylists()
    let rainy = try #require(library.playlists.first { $0.item.id == "p1" })
    library.go(to: .playlist(LibraryModel.key(rainy)))
    let page = try #require(library.playlist(LibraryModel.key(rainy)))
    await page.load(servers: library.detailServers)
    #expect(page.entries.map(\.item.title) == ["The Long Voyage", "Quiet Harbour", "The Long Voyage"])

    await library.remove(page.entries[2], from: page)
    #expect(page.entries.map(\.id) == ["e1", "e2"])
    let removal = try #require(transport.requests.last)
    #expect(removal.httpMethod == "DELETE" && removal.url?.query()?.contains("entryIds=e3") == true)

    await library.playPlaylist(LibraryModel.key(rainy))
    #expect(library.queue?.map(\.title) == ["Quiet Harbour"])
}

/// Search can find a playlist the sidebar's list hasn't: made since, or that list's request failed. Its page opens all
/// the same, and its menu plays it.
@MainActor @Test func aPlaylistSearchFoundOpensAndPlays() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = await library(server(), folder: folder)
    let found = MergedItem(ItemCopy(serverID: "s1", item: playlist("p1", "Rainy Sundays", server: "s1")))
    #expect(library.playlists.isEmpty)
    library.open(found)
    #expect(library.path == [.playlist("s1/p1")] && library.playlist("s1/p1")?.playlist == found.copies[0])
    #expect(ItemMenuRule.entries(for: found, copies: [], hasTrailer: false, omit: []).first == [.play, .shuffle])
    await library.play(found)
    #expect(library.playing?.item.name == "The Long Voyage" && library.queue?.map(\.title) == ["Quiet Harbour", "The Long Voyage"])
    library.queue = nil
    await library.shuffle(found)
    #expect(library.queue?.count == 2)
}

/// Add to Playlist sends the copy on the playlist's server; New Playlist… makes one there with the title in it.
@MainActor @Test func addToPlaylist() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = server()
    let library = await library(transport, folder: folder)
    await library.loadPlaylists()
    // In home's already: not sent, and the card doesn't say it was added.
    let held = MergedItem(serverID: "s1", item: BaseItem(id: "m1", name: "The Long Voyage", serverID: "s1", type: "Movie"))
    let choices = ItemMenu.choices(.addToPlaylist, item: held, copies: [], library: library)
    #expect(choices.count > 1 && choices.first?.title == "New Playlist…")
    ItemMenu.choose(.removeFromPlaylist, library: library, item: held) {}
    #expect(library.titleMenuQuestion?.words == DestructiveWords.removeFromPlaylist("The Long Voyage"))
    await library.add(held, to: try #require(library.playlists(for: held).first))
    #expect(library.cards.cards.map(\.title) == ["Already in Rainy Sundays"] && !transport.requests.contains { $0.httpMethod == "POST" })
    let edinburgh = try #require(library.playlists(for: movie(on: ["s1", "s2"])).first { $0.playlistID == "p2" })
    await library.add(movie(on: ["s1", "s2"]), to: edinburgh)
    let added = try #require(transport.requests.last)
    #expect(added.httpMethod == "POST" && added.url?.host() == "b.example.com" && added.url?.query()?.contains("ids=m-s2") == true)
    #expect(library.cards.cards.last?.title == "Added to Rainy Sundays")

    await library.createPlaylist(named: "  Film Club ", with: movie(on: ["s2"]))
    let created = try #require(transport.requests.first { $0.url?.path == "/Playlists" })
    #expect(created.url?.host() == "b.example.com")
    let body = try #require(try JSONSerialization.jsonObject(with: created.httpBody ?? Data()) as? [String: Any])
    #expect(body["Name"] as? String == "Film Club" && body["Ids"] as? [String] == ["m-s2"])
    #expect(library.cards.cards.last?.title == "Added to Film Club")
}

/// Add to Playlist and New Playlist… say so on the click, the new playlist's row in the sidebar too: the card and the
/// row waited on the server, and the new row on every server's playlists after it. Refused, they go again.
@MainActor @Test func addToPlaylistShowsOnTheClick() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let gate = GatedTransport(server())
    let library = await library(gate, folder: folder)
    await library.loadPlaylists()
    let rainy = try #require(library.playlists(for: movie(on: ["s1"])).first)
    gate.hold { $0.httpMethod == "POST" }
    let add = Task { await library.add(movie(on: ["s1"]), to: rainy) }
    await gate.untilHeld()
    #expect(library.cards.cards.last?.title == "Added to Rainy Sundays", "the card waited on the server")
    gate.open()
    await add.value

    gate.hold { $0.httpMethod == "POST" }
    let make = Task { await library.createPlaylist(named: "Film Club", with: movie(on: ["s2"])) }
    await gate.untilHeld()
    #expect(library.playlists.map(\.item.name) == ["Film Club", "Long Weekends", "Rainy Sundays", "Rainy Sundays"])
    #expect(library.cards.cards.last?.title == "Added to Film Club")
    gate.open()
    await make.value
    #expect(library.playlists.allSatisfy { !$0.item.id.hasPrefix("new-") })
}

/// The new playlist's row, chosen before the server has made it, stays chosen once it has: it was Home the moment the
/// playlists were asked for again, as a playlist deleted elsewhere is.
@MainActor @Test func aNewPlaylistChosenEarlyStaysChosen() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let made = OSAllocatedUnfairLock(initialState: false)
    let inner = server()
    let gate = GatedTransport(FakeTransport { request in
        let q = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if request.httpMethod == "POST", request.url?.path == "/Playlists" { made.withLock { $0 = true } }
        if made.withLock({ $0 }), request.url?.host() == "b.example.com", request.url?.path == "/Items",
            q.contains(URLQueryItem(name: "includeItemTypes", value: "Playlist"))
        {
            let lists = [playlist("p2", "Rainy Sundays", server: "s2"), playlist("p3", "Long Weekends", server: "s2"), playlist("p9", "Film Club", server: "s2")]
            return (200, try JellyfinJSON.encoder.encode(Page(items: lists)))
        }
        return try inner.handle(request)
    })
    let library = await library(gate, folder: folder)
    await library.loadPlaylists()
    gate.hold { $0.httpMethod == "POST" }
    let make = Task { await library.createPlaylist(named: "Film Club", with: movie(on: ["s2"])) }
    await gate.untilHeld()
    let row = try #require(library.playlists.first { $0.item.name == "Film Club" })
    library.go(to: .playlist(LibraryModel.key(row)))
    gate.open()
    await make.value
    #expect(library.sidebar == .playlist("s2/p9"))
}

@Test func playlistSidebarKeysDistinguishTheIndexFromAShortcut() {
    #expect(SidebarItem.playlists.key == "playlists")
    #expect(SidebarItem.playlist("s1/p1").key == "playlist:s1/p1")
}

/// Add to Playlist sits with the title's state; Remove from Playlist only on a playlist's page.
@Test func playlistMenuEntries() {
    let movie = MergedItem(id: "m1", copies: [ItemCopy(serverID: "s1", item: BaseItem(id: "m1", name: "T", serverID: "s1", type: "Movie"))])
    let plain = ItemMenuRule.entries(for: movie, copies: [], hasTrailer: false, omit: [])
    #expect(plain[1] == [.markWatched, .addFavorite, .addToPlaylist])
    let listed = ItemMenuRule.entries(for: movie, copies: [], hasTrailer: false, omit: [], inPlaylist: true)
    #expect(listed[2] == [.removeFromPlaylist])
    let box = MergedItem(id: "b1", copies: [ItemCopy(serverID: "s1", item: BaseItem(id: "b1", name: "B", serverID: "s1", type: "BoxSet"))])
    #expect(!ItemMenuRule.entries(for: box, copies: [], hasTrailer: false, omit: []).joined().contains(.addToPlaylist))
}

/// New Playlist…'s Create makes it with the name typed, though the alert empties its field as it closes.
@MainActor @Test func newPlaylistKeepsTheTypedName() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = server()
    let library = await library(transport, folder: folder)
    library.newPlaylistFor = movie(on: ["s1"])
    #expect(library.confirmNewPlaylist(named: "  \n") == nil)
    #expect(library.newPlaylistFor != nil)
    let task = library.confirmNewPlaylist(named: "Road Trip")
    #expect(library.newPlaylistFor == nil)
    await task?.value
    let created = try #require(transport.requests.first { $0.url?.path == "/Playlists" })
    let body = try #require(try JSONSerialization.jsonObject(with: created.httpBody ?? Data()) as? [String: Any])
    #expect(body["Name"] as? String == "Road Trip" && created.url?.host() == "a.example.com")
}

/// A title added to a playlist whose page was opened before is in that page's Play, as it is from the sidebar.
@MainActor @Test func addedTitleIsInThePlaylistsPlay() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let added = OSAllocatedUnfairLock(initialState: false)
    let base = server()
    let transport = FakeTransport { request in
        if request.url?.path == "/Playlists/p1/Items", request.httpMethod == "POST" { added.withLock { $0 = true } }
        if request.url?.path == "/Playlists/p1/Items", request.httpMethod == "GET", added.withLock({ $0 }) {
            let items = [entry("m1", "The Long Voyage", entry: "e1"), entry("m4", "Harbour Lights", entry: "e4")]
            return (200, try JellyfinJSON.encoder.encode(Page(items: items)))
        }
        return try base.handle(request)
    }
    let library = await library(transport, folder: folder)
    await library.loadPlaylists()
    let rainy = try #require(library.playlists.first { $0.item.id == "p1" })
    let page = try #require(library.playlist(LibraryModel.key(rainy)))
    await page.load(servers: library.detailServers)
    await library.add(movie(on: ["s1"]), to: try #require(library.playlists(for: movie(on: ["s1"])).first))
    await library.playPlaylist(LibraryModel.key(rainy))
    #expect(library.queue?.map(\.title) == ["Harbour Lights"])
}

/// A playlist whose server doesn't answer says so, rather than showing placeholders for ever; Try Again fills it.
@MainActor @Test func playlistPageOffline() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let offline = OSAllocatedUnfairLock(initialState: false)
    let base = server()
    let transport = FakeTransport { request in
        if offline.withLock({ $0 }) { throw URLError(.notConnectedToInternet) }
        return try base.handle(request)
    }
    let library = await library(transport, folder: folder)
    await library.loadPlaylists()
    let rainy = try #require(library.playlists.first { $0.item.id == "p1" })
    let page = try #require(library.playlist(LibraryModel.key(rainy)))
    offline.withLock { $0 = true }
    await page.load(servers: library.detailServers)
    #expect(page.failed && !page.loaded)
    await library.playPlaylist(LibraryModel.key(rainy))
    #expect(library.cards.cards.last?.title == "Couldn’t Play Rainy Sundays")
    offline.withLock { $0 = false }
    await page.load(servers: library.detailServers)
    #expect(!page.failed && page.entries.count == 3)
}

/// A playlist's page in ⌘K: Play and Shuffle under its name.
@MainActor @Test func aPlaylistsPageIsInTheBar() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = await library(server(), folder: folder)
    await library.loadPlaylists()
    let rainy = try #require(library.playlists.first { $0.item.id == "p1" })
    library.go(to: .playlist(LibraryModel.key(rainy)))
    let bar = CommandBarModel(library: library)
    #expect(bar.sections.first?.title == "Rainy Sundays (home)")
    #expect(bar.here.shown.map(\.title) == ["Play", "Shuffle", "Rename…", "Delete Playlist…"])
    // Its page open, its name finds the page's own two, not the same again for anywhere.
    bar.query = "rainy"
    #expect(!bar.rows.contains { $0.id.hasSuffix(LibraryModel.key(rainy)) })
    // Anywhere else, typed: each playlist's Play and Shuffle, as its sidebar row's menu has them.
    library.go(to: .home)
    bar.query = "rainy"
    let found = bar.rows.compactMap { if case .action(let a) = $0 { "\(a.title) \(a.detail ?? "")" } else { nil } }
    #expect(found.prefix(2) == ["Play Playlist Rainy Sundays (home)", "Shuffle Playlist Rainy Sundays (home)"])
}

/// Rename… and Delete Playlist… send it to the playlist's server, and the sidebar and an open page follow. A server that
/// refuses, as it does for somebody else's playlist, leaves both as they were and says so.
@MainActor @Test func renameAndDeleteAPlaylist() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let others = server()
    let refuses = OSAllocatedUnfairLock(initialState: true)
    // p1 as its server has it, until it's deleted.
    let held = OSAllocatedUnfairLock<BaseItem?>(initialState: playlist("p1", "Rainy Sundays", server: "s1"))
    let transport = FakeTransport { request in
        let path = request.url?.path ?? ""
        if request.url?.host() == "a.example.com", request.url?.query()?.contains("Playlist") == true {
            return (200, try JellyfinJSON.encoder.encode(Page(items: held.withLock { $0.map { [$0] } ?? [] })))
        }
        let renames = path == "/Playlists/p1" && request.httpMethod == "POST"
        guard renames || path == "/Items/p1" && request.httpMethod == "DELETE" else { return try others.handle(request) }
        if refuses.withLock({ $0 }) { return (403, Data()) }
        held.withLock { $0 = renames ? playlist("p1", "Slow Sundays", server: "s1") : nil }
        return (204, Data())
    }
    let library = await library(transport, folder: folder)
    await library.loadPlaylists()
    let rainy = try #require(library.playlists.first { $0.item.id == "p1" })
    library.go(to: .playlist(LibraryModel.key(rainy)))
    func name() -> String? { library.playlists.first { $0.item.id == "p1" }?.item.name }

    await library.renamePlaylist(rainy, to: "Slow Sundays")
    await library.deletePlaylist(rainy)
    #expect(name() == "Rainy Sundays" && library.sidebar == .playlist("s1/p1"))
    #expect(library.cards.cards.map(\.title) == ["Couldn’t Rename Rainy Sundays", "Couldn’t Delete Rainy Sundays"])

    refuses.withLock { $0 = false }
    await library.renamePlaylist(rainy, to: "Slow Sundays")
    #expect(name() == "Slow Sundays" && library.sidebar == .playlist("s1/p1"))
    let renamed = try #require(library.playlists.first { $0.item.id == "p1" })
    library.askToDelete(renamed)
    #expect(library.titleMenuQuestion?.words.title.contains("Slow Sundays") == true && name() != nil)
    // Opened from the Playlists page, its page closes too.
    library.go(to: .playlists)
    library.path = [.playlist("s1/p1")]
    await library.deletePlaylist(renamed)
    #expect(name() == nil && library.path.isEmpty && library.sidebar == .playlists)
}
