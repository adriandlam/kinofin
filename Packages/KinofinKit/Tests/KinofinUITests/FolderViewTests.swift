import Foundation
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

private func item(_ id: String, _ name: String, _ type: String, server: String, collection: String? = nil) -> BaseItem {
    var item = BaseItem(id: id, name: name, serverID: server, type: ItemKind(rawValue: type))
    item.collectionType = collection.map(CollectionKind.init(rawValue:))
    return item
}

/// Home's server has two movie libraries, one with a Kids folder; the other server has one, with its own Kids.
private let tree: [String: [BaseItem]] = [
    "s1/views": [item("v1", "Movies", "CollectionFolder", server: "s1", collection: "movies"),
                 item("v2", "4K", "CollectionFolder", server: "s1", collection: "movies"),
                 item("v3", "Shows", "CollectionFolder", server: "s1", collection: "tvshows")],
    "s2/views": [item("w1", "Movies", "CollectionFolder", server: "s2", collection: "movies")],
    "s1/v1": [item("a1", "Anchor Point", "Movie", server: "s1"), item("f1", "Kids", "Folder", server: "s1")],
    "s1/v2": [item("b1", "Breakwater", "Movie", server: "s1")],
    "s2/w1": [item("f9", "Kids", "Folder", server: "s2")],
    "s1/f1": [item("c1", "Cloud Harbour", "Movie", server: "s1")],
    "s2/f9": [item("d9", "Dune Sea", "Movie", server: "s2")],
]

@MainActor private func library(folder: URL, transport: FakeTransport) async -> LibraryModel {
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

/// A defaults of the test's own, gone when `forget` is called: Show Folders is kept in it.
private func ownPrefs() throws -> (prefs: Preferences, forget: () -> Void) {
    let suite = "folders-\(UUID().uuidString)"
    let defaults = try #require(testDefaults(suiteName: suite))
    return (Preferences(defaults: defaults), { defaults.removePersistentDomain(forName: suite) })
}

private func folders() -> FakeTransport {
    FakeTransport { request in
        let server = request.url?.host() == "a.example.com" ? "s1" : "s2"
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
        let types = query?.first { $0.name == "includeItemTypes" }?.value?.components(separatedBy: ",")
        let parent = query?.first { $0.name == "parentId" }?.value
        let key = request.url?.path == "/UserViews" ? "\(server)/views" : "\(server)/\(parent ?? "")"
        guard let all = tree[key] else { return (404, Data()) }
        let items = all.filter { types?.contains($0.type.rawValue) != false }
        return (200, try JellyfinJSON.encoder.encode(Page(items: items)))
    }
}

/// Movies as folders: each server's movie libraries one level down, the same folder on both servers one tile, the
/// folders first in name order and the titles after them in Movies' own; a folder opens its own page, which lists
/// what is in each server's copy of it.
@MainActor @Test func moviesByFolder() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (prefs, forget) = try ownPrefs()
    defer { forget() }
    let transport = folders()
    let library = await library(folder: folder, transport: transport)
    library.remembers = prefs
    library.go(to: .movies)
    library.toggleFolders()
    let root = library.grid(.movies)
    #expect(root.kind.title == "Movies" && root.showsFolders == true)
    await library.load(root)
    #expect(library.items(in: root).map(\.title) == ["Kids", "Anchor Point", "Breakwater"])
    let kids = try #require(library.items(in: root).first)
    #expect(kids.copies.map(\.serverID).sorted() == ["s1", "s2"])
    let asked = transport.requests.filter { $0.url?.path == "/Items" }
    #expect(asked.allSatisfy { $0.url?.query()?.contains("recursive=false") == true })

    library.open(kids)
    #expect(library.path == [.grid(.folder(kids))])
    let inside = library.grid(.folder(kids))
    #expect(inside.kind.title == "Kids")
    await library.load(inside)
    #expect(library.items(in: inside).map(\.title) == ["Cloud Harbour", "Dune Sea"])
}

/// View › Show Folders switches the library on screen between its titles and its folders, and is kept.
@MainActor @Test func showFoldersToggle() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = await library(folder: folder, transport: folders())
    let (prefs, forget) = try ownPrefs()
    defer { forget() }
    model.remembers = prefs
    #expect(!model.canShowFolders)
    model.go(to: .movies)
    #expect(model.canShowFolders && !model.showsFolders && model.grid(.movies).query.recursive)
    model.toggleFolders()
    // Kept by the library's kind: Movies' folders, and TV Shows still by title.
    #expect(model.showsFolders && !model.grid(.movies).query.recursive && prefs.folderViews == [.movies])
    #expect(model.grid(.shows).showsFolders == false && model.grid(.shows).query.recursive)
    let next = await library(folder: folder, transport: folders())
    next.remembers = prefs
    #expect(next.grid(.movies).showsFolders == true && next.grid(.shows).showsFolders == false)
    next.go(to: .shows)
    next.toggleFolders()
    #expect(prefs.folderViews == [.movies, .tvShows])
}

/// Offline, the folder view can't learn the servers' libraries: that is "can't reach", never an empty library, and
/// the folders already shown stay.
@MainActor @Test func foldersOfflineIsNotEmpty() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let online = folders()
    let offline = OSAllocatedUnfairLock(initialState: false)
    let transport = FakeTransport { request in
        if offline.withLock({ $0 }) { throw URLError(.notConnectedToInternet) }
        return try online.handle(request)
    }
    let (prefs, forget) = try ownPrefs()
    defer { forget() }
    prefs.folderViews = [.movies]
    let model = await library(folder: folder, transport: transport)
    model.remembers = prefs
    let root = model.grid(.movies)
    await model.load(root)
    #expect(model.items(in: root).map(\.title) == ["Kids", "Anchor Point", "Breakwater"])

    offline.withLock { $0 = true }
    await model.load(root, force: true)
    #expect(root.failed && model.items(in: root).map(\.title) == ["Kids", "Anchor Point", "Breakwater"])

    let fresh = await library(folder: folder.appending(path: "cold"), transport: transport)
    fresh.remembers = prefs
    let cold = fresh.grid(.movies)
    await fresh.load(cold)
    #expect(cold.failed && fresh.items(in: cold).isEmpty)
}
