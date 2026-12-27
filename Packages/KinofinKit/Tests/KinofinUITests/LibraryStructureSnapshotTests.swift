import AppKit
import KinofinKit
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

private struct Page: Encodable {
    let items: [BaseItem]
    enum CodingKeys: String, CodingKey { case items = "Items", total = "TotalRecordCount" }
    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(items, forKey: .items)
        try c.encode(items.count, forKey: .total)
    }
}

private func folder(_ id: String, _ name: String) -> BaseItem { BaseItem(id: id, name: name, serverID: "s1", type: "Folder") }

/// Home's server, plus a movie library kept in folders.
private let folderServer = FakeTransport { request in
    let q = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
    if request.url?.path == "/Items", q.contains(URLQueryItem(name: "recursive", value: "false")),
        q.contains(URLQueryItem(name: "parentId", value: "v1"))
    {
        return (200, json(Page(items: [folder("f1", "Documentaries"), folder("f2", "Kids"), folder("f3", "Noir")] + movies.prefix(4))))
    }
    if request.url?.path == "/Items", q.contains(URLQueryItem(name: "includeItemTypes", value: "Playlist")) {
        var lists = [BaseItem(id: "p1", name: "Rainy Sundays", serverID: "s1", type: "Playlist"), BaseItem(id: "p2", name: "Film Club", serverID: "s1", type: "Playlist")]
        for i in lists.indices { lists[i].mediaType = "Video" }
        return (200, json(Page(items: lists)))
    }
    if request.url?.path == "/Playlists/p1/Items" {
        var items = Array(movies.prefix(3)) + [episode("h4e7", show: "Harbour Lights", season: 4, number: 7, minutes: 50, watched: 29)]
        for i in items.indices { items[i].playlistItemID = "e\(i)" }
        return (200, json(Page(items: items)))
    }
    return try homeServer.handle(request)
}

/// View › Show Folders on Movies: the folders as tiles, first and in name order, a folder symbol where one has no
/// picture.
@MainActor @Test func moviesAsFoldersRenders() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder, server: folderServer)
    // Kept in a defaults of its own: the shared one outlives the test.
    let suite = "folders-\(UUID().uuidString)"
    library.remembers = Preferences(defaults: try #require(testDefaults(suiteName: suite)))
    library.go(to: .movies)
    library.toggleFolders()
    let grid = library.grid(.movies)
    let rep = try await renderWindow(
        LibraryView(app: app, library: library).frame(width: 1200, height: 700).transaction { $0.animation = nil },
        size: CGSize(width: 1200, height: 700), name: "movies-as-folders", appearance: .darkAqua,
        until: { _ in grid.loaded })
    #expect(hasContent(rep) && library.items(in: grid).prefix(3).map(\.title) == ["Documentaries", "Kids", "Noir"])
}

/// A playlist's page under Playlists in the sidebar: its name and count, Play and Shuffle, its titles as stills in order.
@MainActor @Test func playlistPageRenders() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder, server: folderServer)
    #expect(library.playlists.map(\.item.name) == ["Film Club", "Rainy Sundays"])
    let rainy = try #require(library.playlists.last)
    library.go(to: .playlist(LibraryModel.key(rainy)))
    let page = try #require(library.playlist(LibraryModel.key(rainy)))
    let rep = try await renderWindow(
        LibraryView(app: app, library: library).frame(width: 1200, height: 700).transaction { $0.animation = nil },
        size: CGSize(width: 1200, height: 700), name: "playlist", appearance: .darkAqua,
        until: { _ in page.loaded })
    #expect(hasContent(rep) && page.entries.count == 4)
}

/// A collection's page: its name, Play and Shuffle as a playlist's page has them, then its titles.
@MainActor @Test func collectionPageRenders() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, library) = try await signedIn(folder, server: folderServer)
    let box = MergedItem(serverID: "s1", item: BaseItem(id: "box1", name: "Lighthouse Films", serverID: "s1", type: "BoxSet"))
    library.open(box)
    let grid = library.grid(.collection(box))
    let rep = try await renderWindow(
        LibraryView(app: app, library: library).frame(width: 1200, height: 700).transaction { $0.animation = nil },
        size: CGSize(width: 1200, height: 700), name: "collection", appearance: .darkAqua,
        until: { _ in grid.loaded })
    #expect(hasContent(rep))
}
