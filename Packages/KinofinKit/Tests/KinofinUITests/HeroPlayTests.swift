import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

@testable import KinofinUI

/// What the featured title's Play asks for: asked as the title comes up on Home, and again under the pointer.
@MainActor @Suite struct HeroPlayTests {
    private static let show = BaseItem(id: "show", name: "Harbour Lights", serverID: "s1", type: "Series")
    private static let episode: BaseItem = {
        var episode = BaseItem(id: "e1", name: "Pilot", serverID: "s1", type: "Episode")
        episode.seriesID = "show"; episode.seriesName = "Harbour Lights"; episode.parentIndexNumber = 1; episode.indexNumber = 1
        episode.mediaSources = [MediaSource(id: "e1", container: "mkv")]
        return episode
    }()
    private let clock = TestClock()
    private let away = Locked(false)
    private let transport: FakeTransport

    init() {
        let listed = String(decoding: json(Self.episode), as: UTF8.self)
        let answers = ["/Items/show": json(Self.show), "/Items/e1": json(Self.episode),
            "/Shows/show/Episodes": Data(#"{"Items":[\#(listed)],"TotalRecordCount":1}"#.utf8)]
        transport = FakeTransport { [away] request in
            if away.value { throw JellyfinError.unreachable }
            return (200, answers[request.url?.path ?? ""] ?? Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8))
        }
    }

    private func library(_ folder: URL) async -> LibraryModel {
        let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain(), service: "t"))
        await store.add(Account(serverID: "s1", serverName: "Bristol", baseURL: URL(string: "https://bristol.example.com")!, userID: "u1",
            userName: "alex", primaryImageTag: nil), token: "T")
        let library = makeLibrary(accounts: store, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), transport: transport,
            cache: HomeCache(file: folder.appending(path: "home.json")), imageCache: DiskImageCache(directory: folder.appending(path: "images")))
        library.now = { [clock] in clock.date }
        await library.loadAccounts()
        return library
    }
    private let featured = MergedItem(id: "show", copies: [ItemCopy(serverID: "s1", item: Self.show)])

    /// The click on Play: how many questions it still had.
    private func click(_ library: LibraryModel) async -> Int {
        let asked = transport.requests.count
        await library.play(featured)
        #expect(library.playing?.item.id == "e1")
        library.playing = nil
        return transport.requests.count - asked
    }

    /// Asked again only while there is no answer: a window left open on Home asked for a show and its next episode each
    /// time the show came round (2026-12-24). Under the pointer it is asked for again once it is old, as a tile's page
    /// is, so the player still opens in the click.
    @Test func aShowIsAskedForOnceAndAgainUnderThePointer() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = await library(folder), page = library.detail(featured)
        away.value = true
        await page.warmPlay()
        #expect(page.playing == nil)
        away.value = false
        clock.date += PageBuilder.freshFor + 1
        await page.warmPlay()
        #expect(page.playing?.copies.map(\.itemID) == ["e1"])
        #expect(await click(library) == 0)
        let asked = transport.requests.count
        for _ in 0..<3 {
            clock.date += PageBuilder.freshFor + 1
            await page.warmPlay()
        }
        #expect(transport.requests.count == asked)
        await page.warmPlay(pointedAt: true)
        #expect(transport.requests.count > asked)
        #expect(await click(library) == 0)
        // Pressed with no pointer, Play asks itself: the show may have been watched on elsewhere.
        clock.date += PageBuilder.freshFor + 1
        #expect(await click(library) > 0)
    }

    /// The file on this Mac counted as an answer: its server was first asked in the click, which waited for it.
    @Test func aDownloadedEpisodesServerIsAskedToo() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = await library(folder), store = library.downloadStore
        let manifest = DownloadManifest(itemID: "e1", serverID: "s1", sourceID: "e1", container: "mkv", total: 4, seriesID: "show")
        try store.create(manifest)
        try Data(count: 4).write(to: store.partURL(manifest))
        try store.finish(manifest)
        store.saveItem(Self.episode, for: manifest)
        library.downloads = Downloader(store: store, configuration: StubServer.configuration, client: { _ in nil })
        await library.detail(featured).warmPlay()
        #expect(await click(library) == 0)
    }
}
