import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

private func title(_ name: String, _ type: ItemKind = .movie, on server: String, episode number: Int? = nil) -> BaseItem {
    var item = BaseItem(id: "\(name)-\(server)", name: name, serverID: server, type: type)
    let width = server == "bristol" ? 3840 : 1920
    (item.productionYear, item.providerIDs) = (2021, ["Tmdb": name])
    item.mediaSources = [MediaSource(id: item.id, container: "mp4", supportsDirectPlay: true,
        mediaStreams: [MediaStream(type: .video, index: 0, codec: "h264", width: width, height: width * 9 / 16)], bitrate: 8_000_000)]
    if let number { (item.seriesID, item.parentIndexNumber, item.indexNumber) = ("show-\(server)", 1, number) }
    return item
}
private let films: [BaseItem] = ["bristol", "edinburgh"].flatMap { server in ["film", "sequel"].map { title($0, on: server) } }
private let episodes: [BaseItem] = ["bristol", "edinburgh"].flatMap { server in [1, 2].map { (number: Int) in title("e\(number)", .episode, on: server, episode: number) } }

/// Everything here is on both servers, Bristol's in 4K and Edinburgh's at 1080p. Opened from Edinburgh's own library it
/// plays from Edinburgh while that can: it played from Bristol, the best picture, on a page that was Edinburgh's.
@MainActor @Suite struct OneServersLibraryTests {
    private let display = DisplayCapabilities(supportsHDR: false, maxHeight: 2160)
    private let playback = TouchPlayback()
    private let prefs: Preferences
    private let servers: [SignedInServer]

    init() throws {
        prefs = Preferences(defaults: try #require(testDefaults(suiteName: "one-servers-library-\(UUID())")))
        let transport = FakeTransport { request in
            let server = request.url?.host()?.split(separator: ".").first.map(String.init) ?? "", path = request.url?.path ?? ""
            func list(_ items: [BaseItem]) throws -> (Int, Data) {
                (200, Data(#"{"Items":"#.utf8) + (try JSONEncoder().encode(items)) + Data(#","TotalRecordCount":\#(items.count)}"#.utf8))
            }
            if let item = (films + episodes).first(where: { $0.serverID == server && path == "/Items/\($0.id)" }) {
                return (200, try JSONEncoder().encode(item))
            }
            let query = request.url?.query() ?? "", here = films.filter { $0.serverID == server }
            if path == "/Items" { return try list(query.contains("parentId=set-edinburgh") ? here : here.filter { query.contains("searchTerm=\($0.name)") }) }
            if path == "/Shows/show-\(server)/Episodes" { return try list(episodes.filter { $0.serverID == server }) }
            return (404, Data())
        }
        servers = ["bristol", "edinburgh"].map { id in
            SignedInServer(id: id, name: id.capitalized, client: JellyfinClient(baseURL: URL(string: "https://\(id).example.com")!,
                identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "t", userID: "u", transport: transport))
        }
    }

    private func play(_ item: MergedItem, explicit: PlayableCopy? = nil, down: Set<String> = [], from library: String? = "edinburgh") async -> String? {
        await playback.play(item, explicit: explicit, start: .resume(nil), servers: servers, down: down, display: display, prefs: prefs, playFrom: library)
        return playback.player?.item.id
    }

    @Test func aFilmPlaysFromThereWhileItCan() async throws {
        // As the library has it, with Edinburgh's copy alone; its page finds Bristol's.
        let film = MergedItem(serverID: "edinburgh", item: title("film", on: "edinburgh")), page = TitlePageModel(film)
        await page.load(servers: servers, down: [])
        /// What the page says would play, and what then does.
        func plays(down: Set<String> = [], from library: String? = "edinburgh") async -> [String?] {
            let shown = playback.copy(for: page, servers: servers, down: down, speeds: [:], display: display, prefs: prefs, playFrom: library)
            return [shown?.itemID, await play(film, explicit: page.selected, down: down, from: library)]
        }
        #expect(await plays(from: nil) == ["film-bristol", "film-bristol"], "from Home, Movies and Search as Settings say")
        #expect(await plays() == ["film-edinburgh", "film-edinburgh"])
        prefs.defaults.set("bristol", forKey: Preferences.Key.playFrom.rawValue)
        #expect(await plays() == ["film-edinburgh", "film-edinburgh"], "whatever they say")
        #expect(await plays(down: ["edinburgh"]) == ["film-bristol", "film-bristol"])
        page.selected = page.copies(names: servers.names).first { $0.serverID == "bristol" }
        #expect(await plays() == ["film-bristol", "film-bristol"], "a copy picked under Play")
        await playback.close()
    }

    /// Bristol's film is on this iPhone: opened from Edinburgh's library, or played from its tile there, it plays from its
    /// file. It streamed from Edinburgh, over cellular too, on a page that says Downloaded. With Edinburgh's here as well,
    /// that file plays.
    @Test func aDownloadedFilmPlaysFromItsFile() async throws {
        let tile = MergedItem(serverID: "edinburgh", item: title("film", on: "edinburgh")), page = TitlePageModel(tile)
        await page.load(servers: servers, down: [])
        for (here, plays) in [(["bristol"], "film-bristol"), (["bristol", "edinburgh"], "film-edinburgh")] {
            playback.downloads = try downloaded(here.map { title("film", on: $0) })
            #expect(playback.copy(for: page, servers: servers, down: [], speeds: [:], display: display, prefs: prefs, playFrom: "edinburgh")?.itemID == plays)
            for film in [page.merged, tile] {
                #expect(await play(film) == plays && playback.player?.localManifest != nil)
            }
        }
        await playback.close()
    }

    /// Of a season with one episode here, that one plays from its file and the others from the library's server.
    @Test func aDownloadedEpisodeIsNotStreamedInItsTurn() async throws {
        playback.downloads = try downloaded(episodes.filter { $0.id == "e2-bristol" })
        #expect(await play(MergedItem(id: "e1", copies: episodes.filter { $0.indexNumber == 1 }.map { ItemCopy(serverID: $0.serverID, item: $0) })) == "e1-edinburgh")
        playback.player?.playEpisode?(title("e2", .episode, on: "edinburgh", episode: 2), false, 0)
        await waitUntil { playback.player?.item.indexNumber == 2 }
        #expect(playback.player?.item.id == "e2-bristol" && playback.player?.localManifest != nil)
        await playback.close()
    }

    /// Bristol is off, and an episode of its show is on this iPhone. Asked for the show and then for the episode, it
    /// held Play up for ten seconds and three more. `says`: it fails at once, and isn't asked twice either.
    /// `alone`: no other server says that it doesn't have the show, which passed for a word from Bristol.
    @Test(arguments: [(false, true), (true, true), (false, false)])
    func aDownloadedShowPlaysWithoutItsServer(says: Bool, alone: Bool) async throws {
        playback.downloads = try downloaded(episodes.filter { $0.id == "e2-bristol" })
        let (off, gone) = (SilentTransport(for: .seconds(30)), FakeTransport { _ in throw JellyfinError.unreachable })
        let bristol = SignedInServer(
            id: "bristol", name: "Bristol",
            client: JellyfinClient(
                baseURL: URL(string: "https://bristol.example.com")!,
                identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "t", userID: "u",
                transport: says ? gone : off))
        var show = BaseItem(id: "show-bristol", name: "Harbour Lights", serverID: "bristol", type: .series)
        show.productionYear = 2021
        await Waits.$pace.withValue(0.1) {
            await playback.play(
                MergedItem(serverID: "bristol", item: show), explicit: nil, start: .resume(nil),
                servers: alone ? [bristol] : [bristol, servers[1]], down: [], display: display, prefs: prefs)
        }
        #expect(playback.player?.item.id == "e2-bristol" && playback.player?.localManifest != nil)
        // Asked for the show and for its episodes, and not for the one that plays.
        #expect(off.waitedOut == 0 && !off.paths.contains("/Items/e2-bristol"))
        #expect(!gone.requests.contains { $0.url?.path == "/Items/e2-bristol" })
        // Closing waits for the last report, and the silent one is as long over that.
        if says { await playback.close() }
    }

    /// `items`, each downloaded whole from its server.
    private func downloaded(_ items: [BaseItem]) throws -> TouchDownloads {
        let store = DownloadStore(root: temporaryDirectory(), freeSpace: { 1_000_000_000_000 })
        for item in items {
            let manifest = DownloadManifest(itemID: item.id, serverID: item.serverID, sourceID: item.id, container: "mp4", total: 1, seriesID: item.seriesID)
            try store.create(manifest)
            try Data([1]).write(to: store.partURL(manifest))
            try store.finish(manifest)
            store.saveItem(item, for: manifest)
        }
        return TouchDownloads(store: store, defaults: prefs.defaults, configuration: .ephemeral)
    }

    /// The next episode, and the next film of a collection there, stay on it.
    @Test func whatFollowsStaysThere() async throws {
        let first = episodes.filter { $0.indexNumber == 1 }
        #expect(await play(MergedItem(id: "e1", copies: first.map { ItemCopy(serverID: $0.serverID, item: $0) })) == "e1-edinburgh")
        playback.player?.playEpisode?(title("e2", .episode, on: "edinburgh", episode: 2), false, 0)
        await waitUntil { playback.player?.item.indexNumber == 2 }
        #expect(playback.player?.item.id == "e2-edinburgh")

        #expect(await play(MergedItem(serverID: "edinburgh", item: BaseItem(id: "set-edinburgh", name: "Set", serverID: "edinburgh", type: .boxSet))) == "film-edinburgh")
        playback.player?.playEpisode?(title("sequel", on: "edinburgh"), false, 0)
        await waitUntil { playback.player?.item.name == "sequel" }
        #expect(playback.player?.item.id == "sequel-edinburgh")
        await playback.close()
    }

    /// Play on this iPhone is told whose library it was pressed in; from anywhere else, nothing.
    @Test func playHereIsToldTheServer() async throws {
        var told: [String?] = []
        let remote = RemoteModel(servers: [], open: FakeSockets().open, defaults: prefs.defaults, playHere: { _, _, _, _, _, server in told.append(server) })
        let library = GridKind.library(ItemCopy(serverID: "edinburgh", item: BaseItem(id: "films", name: "Films", serverID: "edinburgh", type: .collectionFolder)))
        let film = MergedItem(serverID: "edinburgh", item: films[2])
        await remote.playFromLibrary(film, playFrom: library.libraryServer)
        await remote.playFromLibrary(film, playFrom: GridKind.movies.libraryServer)
        #expect(told == ["edinburgh", nil])
    }
}
