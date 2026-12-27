import Foundation
@testable import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

@testable import KinofinUI

private func title(_ name: String, _ type: ItemKind = .movie, on server: String, episode number: Int? = nil) -> BaseItem {
    var item = BaseItem(id: "\(name)-\(server)", name: name, serverID: server, type: type)
    (item.productionYear, item.providerIDs) = (2021, ["Tmdb": name])
    if type == .series || type == .boxSet { return item }
    let width = server == "s1" ? 3840 : 1920
    item.mediaSources = [MediaSource(id: item.id, container: "mkv", supportsDirectPlay: true,
        mediaStreams: [MediaStream(type: .video, index: 0, width: width, height: width * 9 / 16)])]
    if let number { (item.seriesID, item.seriesName, item.parentIndexNumber, item.indexNumber) = ("show-\(server)", "show", 1, number) }
    return item
}
private let held: [BaseItem] = ["s1", "s2"].flatMap { server in
    [title("film", on: server), title("sequel", on: server), title("show", .series, on: server), title("set", .boxSet, on: server)]
        + [1, 2].map { (number: Int) in title("e\(number)", .episode, on: server, episode: number) }
}
/// On `servers`, as a list there has it.
private func listed(_ name: String, on servers: String...) -> MergedItem {
    MergedItem(id: name, copies: servers.map { server in ItemCopy(serverID: server, item: held.first { $0.id == "\(name)-\(server)" }!) })
}
private let edinburghs = GridKind.library(ItemCopy(serverID: "s2", item: BaseItem(id: "films", name: "Films", serverID: "s2", type: .collectionFolder)))

/// As on the iPhone (`OneServersLibraryTests`): everything is on both servers, Bristol's (s1) in 4K and Edinburgh's (s2) at
/// 1080p, and what is opened from Edinburgh's own library plays from Edinburgh while that can.
@MainActor @Suite struct OneServersLibraryMacTests {
    /// Signed in to both; one in `away` doesn't answer.
    private func library(_ folder: URL, away: Locked<Set<String>> = Locked([])) async throws -> LibraryModel {
        let transport = FakeTransport { request in
            let server = request.url?.host() == "bristol.example.com" ? "s1" : "s2", path = request.url?.path ?? "", query = request.url?.query() ?? ""
            if away.value.contains(server) { throw JellyfinError.unreachable }
            func list(_ items: [BaseItem]) throws -> (Int, Data) {
                (200, Data(#"{"Items":"#.utf8) + (try JellyfinJSON.encoder.encode(items)) + Data(#","TotalRecordCount":\#(items.count)}"#.utf8))
            }
            let here = held.filter { $0.serverID == server }
            if let item = here.first(where: { path == "/Items/\($0.id)" }) { return (200, try JellyfinJSON.encoder.encode(item)) }
            if path.hasSuffix("/Episodes") { return try list(here.filter { $0.type == .episode }) }
            if query.contains("parentId=set-\(server)") { return try list(here.filter { $0.type == .movie }) }
            return try list(here.filter { query.contains("searchTerm=\($0.name)") })
        }
        let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain(), service: "t"))
        for (id, name) in [("s1", "Bristol"), ("s2", "Edinburgh")] {
            await store.add(Account(serverID: id, serverName: name, baseURL: URL(string: "https://\(name.lowercased()).example.com")!, userID: "u", userName: "alex",
                primaryImageTag: nil), token: "t")
        }
        let library = makeLibrary(accounts: store, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), transport: transport,
            cache: HomeCache(file: folder.appending(path: "home.json")), imageCache: DiskImageCache(directory: folder.appending(path: "images")))
        library.display = { DisplayCapabilities(supportsHDR: true, maxHeight: 2160) }
        library.now = { [now = Date.now] in now }
        library.remembers = Preferences(defaults: try #require(testDefaults(suiteName: "one-servers-library-mac-\(UUID())")))
        await library.loadAccounts()
        return library
    }

    /// The page says it, and Play does it.
    @Test func aFilmPlaysFromThereWhileItCan() async throws {
        let away = Locked<Set<String>>([]), film = listed("film", on: "s2")
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try await library(folder, away: away)
        let page = library.detail(film)
        await page.load()
        func plays() async -> [String?] {
            library.playing = nil
            let shown = page.selected?.itemID
            await page.play()
            return [shown, library.playing?.item.id]
        }
        library.open(film)
        #expect(await plays() == ["film-s1", "film-s1"], "from Home, Movies and Search as Settings say")
        library.path = []
        library.show(edinburghs)
        library.open(film)
        #expect(await plays() == ["film-s2", "film-s2"])
        library.remembers?.defaults.set("s1", forKey: Preferences.Key.playFrom.rawValue)
        #expect(await plays() == ["film-s2", "film-s2"], "whatever they say")
        page.choose(page.copies.first { $0.serverID == "s1" })
        #expect(await plays() == ["film-s1", "film-s1"], "a copy picked under Play")
        page.choose(nil)
        away.value = ["s2"]
        await library.refreshHome()
        #expect(await plays() == ["film-s1", "film-s1"])
        library.playing = nil
    }

    /// Bristol's film is on this Mac: it plays from its file there too. With Edinburgh's here as well, that file plays.
    @Test func aDownloadedFilmPlaysFromItsFile() async throws {
        let folder = try scratchFolder(), film = listed("film", on: "s2")
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try await library(folder)
        let page = library.detail(film)
        await page.load()
        library.show(edinburghs)
        library.open(film)
        for server in ["s1", "s2"] {
            let item = title("film", on: server), store = library.downloadStore
            let manifest = DownloadManifest(itemID: item.id, serverID: server, sourceID: item.id, container: "mkv", total: 1)
            try store.create(manifest)
            try Data([1]).write(to: store.partURL(manifest))
            try store.finish(manifest)
            store.saveItem(item, for: manifest)
            library.downloads = Downloader(store: store, configuration: StubServer.configuration, client: { _ in nil })
            #expect(page.selected?.itemID == item.id)
            await page.play()
            #expect(library.playing?.item.id == item.id && library.playingFile != nil)
            library.playing = nil
        }
    }

    /// The library's page, its folders and its collections, and a title opened there. Not one opened from that title's page,
    /// from Search over it, or by ⌘K, which has every server's copies.
    @Test func whatCountsAsOpenedThere() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try await library(folder)
        let film = LibraryModel.Route.item(listed("film", on: "s2")), like = LibraryModel.Route.item(listed("sequel", on: "s2"))
        let films = LibraryModel.Route.grid(edinburghs), set = LibraryModel.Route.grid(.collection(listed("set", on: "s2")))
        let within = LibraryModel.Route.grid(.folder(MergedItem(serverID: "s2", item: BaseItem(id: "f", name: "F", serverID: "s2", type: .folder))))
        let there: [[LibraryModel.Route]] = [[films], [films, film], [films, within, film], [films, set], [films, within, set, film]]
        let elsewhere: [[LibraryModel.Route]] = [
            [], [film], [set, film], [films, .item(listed("film", on: "s1", "s2"))], [films, film, like], [films, film, set, like], [films, .search, film],
        ]
        for path in there + elsewhere {
            library.path = path
            #expect(library.openedFrom == (there.contains(path) ? "s2" : nil), "\(path)")
        }
        library.path = []
    }

    /// Play in a tile's menu there, and a collection's own Play; the next episode and the next film stay on that server.
    @Test func whatPlaysThereAndWhatFollowsStays() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try await library(folder)
        library.show(edinburghs)
        func choose(_ entry: ItemMenuEntry, _ item: MergedItem) async -> String? {
            library.playing = nil
            ItemMenu.run(entry, item: item, copies: [], library: library, open: { _ in }, playFrom: library.openedFrom)
            await waitUntil { library.playing != nil }
            return library.playing?.item.id
        }
        func next(_ name: String) async throws -> String? {
            let request = try #require(library.playing)
            library.playNext(listed(name, on: request.copy.serverID).representative, after: request, fromStart: false, unattended: 0)
            await waitUntil { library.playing?.item.name == name }
            return library.playing?.item.id
        }
        // The pointer rested on its picture: both servers' copies of the next episode are in hand.
        await library.prefetch(listed("e2", on: "s2", "s1"), plays: true)
        #expect(await choose(.play, listed("show", on: "s2")) == "e1-s2")
        #expect(try await next("e2") == "e2-s2")
        #expect(await choose(.play, listed("set", on: "s2")) == "film-s2")
        #expect(try await next("sequel") == "sequel-s2")
        #expect(await choose(.shuffle, listed("show", on: "s2"))?.hasSuffix("-s2") == true)
        // Nothing of it is left over: not in an episode whose copy is picked by hand, nor on another page.
        let first = listed("e1", on: "s1", "s2")
        library.play(first.representative, copy: library.copies([("s1", first.representative)])[0], from: .resume(nil), items: first.copies, fresh: true)
        #expect(try await next("e2") == "e2-s1")
        library.path = []
        #expect(await choose(.play, listed("show", on: "s2")) == "e1-s1")
        library.playing = nil
    }
}
