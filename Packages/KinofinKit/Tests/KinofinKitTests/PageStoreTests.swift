import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit

/// The pages kept to be read with no server: each person's own, under names that say nothing.
@Suite struct PageStoreTests {
    private func film(_ id: String = "film") -> BaseItem {
        var film = BaseItem(id: id, name: "Far Shore", serverID: "bristol", type: .movie)
        film.overview = "A ferry captain returns to her hometown."
        film.people = [Person(id: "p1", name: "Ines Varga", role: "Ada", type: .actor)]
        film.mediaSources = [
            MediaSource(
                id: "file", container: "mkv", mediaStreams: [MediaStream(type: .audio, index: 1, language: "eng")],
                size: 9)
        ]
        film.userData = UserData(
            playbackPositionTicks: 5, isFavorite: true, lastPlayedDate: Date(timeIntervalSince1970: 1_700_000_000))
        return film
    }

    private func names(_ folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path()).filter { !$0.hasPrefix(".") }
    }

    @Test func everyDateIsReadBackAsItWas() throws {
        let dates = (0..<1000).compactMap {
            JellyfinJSON.parseDate("2026-12-24T18:30:11.\(String(format: "%03d", $0))4567Z")
        }
        let back = try JellyfinJSON.decoder.decode([Date].self, from: JellyfinJSON.encoder.encode(dates))
        #expect(dates.count == 1000 && back == dates)
    }

    @Test func aPageIsReadBackAsItWas() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = PageStore(directory: folder)
        var episode = BaseItem(id: "e1", name: "Pilot", serverID: "bristol", type: .episode)
        episode.seriesID = "show"
        episode.parentIndexNumber = 1
        episode.indexNumber = 1
        await first.keep(film(), server: "bristol", user: "alex")
        await first.keep([episode], of: "show", server: "bristol", user: "alex")
        // The next launch.
        let store = PageStore(directory: folder)
        #expect(store.item("film", server: "bristol", user: "alex") == film())
        #expect(store.episodes(of: "show", server: "bristol", user: "alex") == [episode])
        #expect(store.item("another", server: "bristol", user: "alex") == nil)
        #expect(store.episodes(of: "film", server: "bristol", user: "alex") == nil)
        #expect(await store.byteCount() > 0)
    }

    /// Two people of one server, one person on two: the folder's reader learns no name, title or server from it.
    @Test func eachPersonHasTheirOwnAndTheNamesSayNothing() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PageStore(directory: folder)
        await store.keep(film(), server: "bristol", user: "alex")
        await store.keep([film()], of: "film", server: "bristol", user: "alex")
        #expect(store.item("film", server: "bristol", user: "sam") == nil)
        #expect(store.item("film", server: "york", user: "alex") == nil)
        let kept = try names(folder)
        #expect(kept.count == 2)
        #expect(kept.allSatisfy { $0.wholeMatch(of: /[0-9a-f]{32}-[0-9a-f]{32}(-episodes)?/) != nil }, "\(kept)")
    }

    @Test func aTitleOrAPersonIsForgottenAndNothingElse() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PageStore(directory: folder)
        for (server, user) in [("bristol", "alex"), ("bristol", "sam"), ("york", "alex")] {
            await store.keep(film("show"), server: server, user: user)
            await store.keep([film("e1")], of: "show", server: server, user: user)
            await store.keep(film(), server: server, user: user)
        }
        await store.forget("show", server: "bristol", user: "alex")
        #expect(store.item("show", server: "bristol", user: "alex") == nil)
        #expect(store.episodes(of: "show", server: "bristol", user: "alex") == nil)
        #expect(store.item("film", server: "bristol", user: "alex") != nil)
        await store.forget(server: "bristol", user: "alex")
        #expect(store.item("film", server: "bristol", user: "alex") == nil)
        #expect(try names(folder).count == 6)
        await store.removeAll()
        #expect(await store.byteCount() == 0 && !FileManager.default.fileExists(atPath: folder.path()))
    }

    /// Cut short, or from a version that wrote something else.
    @Test func aFileThatDoesNotReadIsNoPage() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = PageStore(directory: folder)
        await store.keep(film(), server: "bristol", user: "alex")
        let file = folder.appending(path: try #require(try names(folder).first))
        for broken in [Data(), Data("{\"Id\":\"film\"}".utf8), try Data(contentsOf: file).prefix(40)] {
            try broken.write(to: file)
            #expect(store.item("film", server: "bristol", user: "alex") == nil)
        }
    }

    @Test func theOldestPagesMakeRoomForNewOnes() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let size = try JellyfinJSON.encoder.encode(film("film-10")).count
        let first = PageStore(directory: folder)
        for number in 10..<50 { await first.keep(film("film-\(number)"), server: "bristol", user: "alex") }
        // Counted as the next launch begins, then with each page.
        let store = PageStore(directory: folder, byteLimit: size * 5)
        await waitUntil { (try? names(folder).count) ?? 40 <= 5 }
        #expect(store.item("film-49", server: "bristol", user: "alex") != nil)
        #expect(store.item("film-10", server: "bristol", user: "alex") == nil)
        for number in 50..<60 { await store.keep(film("film-\(number)"), server: "bristol", user: "alex") }
        #expect(try names(folder).count <= 5)
        #expect(await store.byteCount() <= size * 5)
        #expect(store.item("film-59", server: "bristol", user: "alex") != nil)
    }

    /// Opened ten times, it had filled the cache ten times over, and pushed out what was still small enough to stay.
    @Test func aFileWrittenAgainCountsOnce() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = DiskCache(directory: folder, byteLimit: 1_000)
        await cache.countFilesOnDisk()
        for size in [300, 400, 100] { await cache.store(Data(count: size), named: "page") }
        await cache.store(Data(count: 200), named: "other")
        #expect(await cache.byteCount() == 300)
        await cache.remove(prefix: "pa")
        #expect(await cache.byteCount() == 200 && cache.file(named: "page") == nil && cache.file(named: "other") != nil)
    }
}

/// Seen at home, asked for from somewhere else: the same file, while another server's or another size's stays apart.
@Test func aPictureSeenAtHomeIsFoundFromAnywhere() throws {
    func name(_ address: String, _ item: String = "film", tag: String = "t", kind: ImageKind = .backdrop) -> String? {
        ImageLoader.fileName(
            URLRequest(
                url: ImageRef(serverID: "s", itemID: item, kind: kind, tag: tag, maxWidth: 1600).url(
                    baseURL: URL(string: address)!)))
    }
    let home = try #require(name("http://192.168.1.20:8096"))
    #expect(name("https://example.com/jellyfin") == home)
    #expect(name("https://example.com", "other") != home && name("https://example.com", tag: "u") != home)
    #expect(name("https://example.com", kind: .logo) != home)
    // Nothing says what these are but where they are.
    #expect(name("https://example.com", tag: "") != name("https://example.org", tag: ""))
    #expect(name("https://example.com", kind: .user) != name("https://example.org", kind: .user))
}

/// Every picture of a page waited for a server that wasn't there, and held the slots of the servers that were.
@Test func aServerKnownToBeAwayIsNotAskedForAPicture() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let png = tinyPNG()
    let transport = FakeTransport { _ in (200, png) }
    let disk = DiskCache(directory: folder)
    let bristol = URL(string: "https://example.com")!
    let york = URL(string: "https://example.com/york")!
    let loader = ImageLoader(cache: disk, transport: transport, baseURL: { $0 == "bristol" ? bristol : york })
    func picture(_ server: String, _ item: String) -> ImageRef {
        ImageRef(serverID: server, itemID: item, kind: .backdrop, tag: "t", maxWidth: 1600)
    }
    loader.setAway([bristol])
    #expect(await loader.image(picture("bristol", "film")) == nil)
    let phone = ImageLoader.Artwork(
        request: URLRequest(url: picture("bristol", "film").url(baseURL: bristol)), diskName: "film")
    #expect(await loader.data(for: phone) == nil)
    #expect(transport.requests.isEmpty)
    // What it gave before is still here, and the server beside it answers.
    await disk.store(png, named: picture("bristol", "seen").cacheName)
    #expect(await loader.image(picture("bristol", "seen")) != nil && transport.requests.isEmpty)
    #expect(await loader.image(picture("york", "film")) != nil && transport.requests.count == 1)
    loader.setAway([])
    #expect(await loader.image(picture("bristol", "film")) != nil && transport.requests.count == 2)
}
