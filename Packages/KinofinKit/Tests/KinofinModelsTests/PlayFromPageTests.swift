import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// Play from a title's page on iPhone and iPad: the page was told a moment ago what the title is, which files it has and
/// where it was left, and asked for it all a second time.
@MainActor @Suite struct PlayFromPageTests {
    /// Where the servers have the film, in seconds. Edinburgh's file is the better one.
    private let place = Locked(Int64(600))
    /// What Bristol says other devices have open.
    private let sessions = Locked("[]")
    private let display = DisplayCapabilities(supportsHDR: false, maxHeight: 2160)

    private nonisolated static func film(_ server: String, at seconds: Int64) -> BaseItem {
        var film = BaseItem(id: "\(server)-film", name: "The Long Voyage", serverID: server, type: .movie)
        (film.productionYear, film.providerIDs, film.runTimeTicks) = (2021, ["Tmdb": "603"], 7_200 * PlaybackClock.tick)
        let (width, height) = server == "bristol" ? (1920, 1080) : (3840, 2160)
        film.mediaSources = [MediaSource(id: film.id, container: "mp4", supportsDirectPlay: true,
            mediaStreams: [MediaStream(type: .video, index: 0, codec: "h264", width: width, height: height)])]
        film.userData = UserData(playbackPositionTicks: seconds * PlaybackClock.tick, lastPlayedDate: Date(timeIntervalSince1970: 1_000))
        (film.localTrailerCount, film.specialFeatureCount) = (0, 0)
        return film
    }
    private let title = MergedItem(id: "tmdb:603", copies: ["bristol", "edinburgh"].map { ItemCopy(serverID: $0, item: film($0, at: 0)) })
    private nonisolated static func dated<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(value)
    }
    /// `asked`: each question about the title itself.
    private func servers() -> (all: [SignedInServer], gate: GatedTransport, asked: () -> Int) {
        let transport = FakeTransport { [place, sessions] request in
            let server = request.url!.host()!.components(separatedBy: ".")[0], path = request.url!.path
            guard request.httpMethod == "GET" else { return (204, Data()) }
            if path == "/Sessions" { return (200, Data((server == "bristol" ? sessions.value : "[]").utf8)) }
            let film = Self.film(server, at: place.value)
            if path.hasSuffix("/UserData") { return (200, try Self.dated(film.userData)) }
            return path == "/Items/\(film.id)" ? (200, try Self.dated(film)) : (200, Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8))
        }
        let gate = GatedTransport(transport)
        return (["bristol", "edinburgh"].map { id in
            SignedInServer(id: id, name: id.capitalized, client: JellyfinClient(baseURL: URL(string: "https://\(id).example.com")!,
                identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "t", userID: "alex", transport: gate))
        }, gate, { transport.requests.count { $0.url!.path.hasPrefix("/Items/") } })
    }
    private func play(_ title: MergedItem, on playback: TouchPlayback, _ servers: [SignedInServer], explicit: PlayableCopy? = nil,
        down: Set<String> = []) async {
        await playback.play(title, explicit: explicit, start: .resume(nil), servers: servers, down: down, display: display,
            prefs: Preferences(defaults: testDefaults(suiteName: "play-from-page-\(UUID())")!))
    }

    /// Edinburgh is there, only slower than a page waits, and has the better file: the page asks it once more. A show's page
    /// didn't for its next episode, which was then offered without that file for as long as the page stood.
    @Test(.timeLimit(.minutes(1))) func aSlowServersFileJoinsThePage() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (_, gate, asked) = servers()
        let slow = SlowOnce(gate)
        let servers = ["bristol", "edinburgh"].map { id in
            SignedInServer(
                id: id, name: id.capitalized,
                client: JellyfinClient(
                    baseURL: URL(string: "https://\(id).example.com")!,
                    identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "t", userID: "alex",
                    transport: slow))
        }
        let health = ServerHealth(fetch: { _ in true })
        let home = HomeModel(
            cache: HomeCache(file: folder.appending(path: "home.json")), health: health, fetch: { _ in [] })
        await home.replaceServers(servers)
        health.setForeground(true)
        defer { health.setForeground(false) }
        let page = home.titlePages.page(title, home: nil)
        await home.load(page)
        #expect(slow.isSlow.value == false && page.answeringServers == ["bristol", "edinburgh"] && page.failed.isEmpty)
        #expect(page.copies(names: servers.names).count == 2)
        let before = asked()
        await home.load(page)
        #expect(asked() == before, "a page that has them all asks nothing more")
        // The iPhone's own page and its next episode's, in a part these tests don't build.
        let app = "../../Sources/KinofinTouch"
        for page in ["model", "page"] {
            #expect(try lines(in: app, skipping: nil) { $0.contains("await home.load(\(page))") }.count == 1)
        }
    }

    @Test func aPageJustLoadedIsNotAskedForAgain() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (servers, _, asked) = servers()
        let home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), fetch: { _ in [] }), playback = TouchPlayback()
        await home.replaceServers(servers)
        // As `TouchAway` and the app set it up.
        playback.known = { home.answersForPlay($0, down: $1) }
        playback.pendingChanges = { home.pendingTitleChanges() }
        let page = home.titlePages.page(title, home: nil)
        await page.load(servers: servers, down: [])
        #expect(asked() == 2)
        await play(page.merged, on: playback, servers)
        #expect(asked() == 2 && playback.player?.copy.serverID == "edinburgh" && playback.player?.time == 595)

        // Closed and started again before the page has heard where it was left: only the servers know.
        await playback.close()
        place.value = 1_200
        await play(page.merged, on: playback, servers)
        #expect(asked() == 4 && playback.player?.time == 1_195)
        await playback.close()

        // A place that waits for its server is newer than the page's; one taken out of Continue Watching is gone.
        await page.load(servers: servers, down: [], force: true)
        await home.titles.wait(.progress(ticks: 1_800 * PlaybackClock.tick, at: .now, finished: false), itemID: "bristol-film", server: servers[0])
        await play(page.merged, on: playback, servers)
        #expect(asked() == 6 && playback.player?.time == 1_795)
        await playback.close()
        await home.titles.wait(nil, itemID: "bristol-film", server: servers[0])
        await page.load(servers: servers, down: [], force: true)
        for copy in page.merged.copies { await home.removeFromContinueWatching(MergedItem(id: title.id, copies: [copy])) }
        let before = asked()
        await play(page.merged, on: playback, servers)
        #expect(asked() == before && playback.player?.time == 0)
        await playback.close()
    }

    /// A removal from Continue Watching waits for a refresh of Home, then for its server, which has the old place until it
    /// is told: a Play that asked in that time went back there. `switched`: somebody else is chosen first, and it isn't theirs.
    @Test(arguments: [false, true]) func aRemovalStillOnItsWayIsNotResumed(switched: Bool) async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (servers, gate, asked) = servers()
        let bristol = [servers[0]]
        let film = MergedItem(
            id: title.id, copies: [ItemCopy(serverID: "bristol", item: Self.film("bristol", at: 600))])
        let home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), fetch: { _ in [] })
        let playback = TouchPlayback()
        await home.replaceServers(bristol)
        playback.pendingChanges = { home.pendingTitleChanges() }
        gate.hold { $0.httpMethod == "POST" && $0.url!.path == "/UserItems/bristol-film/UserData" }
        let removing = Task { await home.removeFromContinueWatching(film) }
        await gate.untilHeld()
        if switched {
            await home.replaceServers([
                SignedInServer(
                    id: "bristol", name: "Bristol",
                    client: JellyfinClient(
                        baseURL: URL(string: "https://bristol.example.com")!,
                        identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "t", userID: "robin",
                        transport: gate))
            ])
        }
        await play(film, on: playback, bristol)
        #expect(asked() == 1 && playback.player?.time == (switched ? 595 : 0))
        await playback.close()
        gate.open()
        await removing.value
        #expect(home.pendingTitleChanges().isEmpty)
    }

    /// The film plays on in Picture in Picture, or on a TV, while its page is open. The page has the place it was told as it was
    /// opened, and Play went back to that one: a TV that is paused has its server say nothing.
    @Test func aFilmThatPlaysBesideItsPageGoesOnFromWhereItIs() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (servers, _, asked) = servers()
        let home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), fetch: { _ in [] }), playback = TouchPlayback()
        let remote = RemoteModel(servers: servers, open: FakeSockets().open, defaults: testDefaults(suiteName: "play-from-page-\(UUID())")!)
        await home.replaceServers(servers)
        playback.known = { home.answersForPlay($0, down: $1, remote: remote) }
        playback.reported = { await home.playbackReport($2, server: $0, copy: $1) }
        await play(title, on: playback, servers)
        try #require(playback.player).reporter.begin(session: "one", decision: .localFile(URL(filePath: "/film.mp4")), engine: .avPlayer,
            streams: [], position: 0, playing: true)
        let page = home.titlePages.page(title, home: nil)
        await page.load(servers: servers, down: [])
        #expect(asked() == 4)
        // Its small window closes, and the last report lands.
        place.value = 1_200
        await play(page.merged, on: playback, servers)
        #expect(asked() == 6 && playback.player?.time == 1_195)
        await playback.close()

        await page.load(servers: servers, down: [], force: true)
        sessions.value = #"[{"Id":"1","DeviceId":"tv","DeviceName":"TV","Client":"Kinofin","NowPlayingItem":{"Id":"bristol-film","Name":"Film"}}]"#
        await remote.refreshSessions()
        place.value = 1_800
        await play(page.merged, on: playback, servers)
        #expect(asked() == 10 && playback.player?.time == 1_795)
        await playback.close()

        // Another device's word, which nothing here goes by while something plays.
        sessions.value = "[]"
        await remote.refreshSessions()
        await page.load(servers: servers, down: [], force: true)
        home.titlePages.played(["other-film"], on: "bristol")
        home.titlePages.played(["bristol-film"], on: "edinburgh")
        #expect(home.answersForPlay(page.merged, down: [], remote: remote) != nil)
        await page.load(servers: servers, down: [], force: true)
        home.titlePages.played(["bristol-film"], on: "bristol")
        #expect(home.answersForPlay(page.merged, down: [], remote: remote) == nil && page.isFresh)
    }

    @Test func thePagesAnswerIsForOnePlayAndForAMinute() async throws {
        let (servers, gate, _) = servers(), clock = Locked(Date())
        let page = TitlePageModel(title, now: { clock.value })
        func answers(_ down: Set<String> = []) -> [String]? { page.answersForPlay(down: down)?.map(\.serverID) }
        #expect(answers() == nil)
        await page.load(servers: servers, down: [])
        #expect(answers() == ["bristol", "edinburgh"] && answers() == nil)

        // One that was asked for before a Play and came after it holds where the title stood before.
        await page.load(servers: servers, down: [], force: true)
        gate.hold { $0.url!.path.hasPrefix("/Items/") }
        let loading = Task { await page.load(servers: servers, down: [], force: true) }
        await gate.untilHeld(2)
        #expect(answers() != nil)
        gate.open()
        await loading.value
        #expect(page.isFresh && answers() == nil)

        await page.load(servers: servers, down: [], force: true)
        #expect(answers(["edinburgh"]) == ["bristol"], "Edinburgh went away since")
        await page.load(servers: servers, down: ["edinburgh"], force: true)
        #expect(answers() == nil, "Edinburgh is back")
        await page.load(servers: servers, down: [], force: true)
        page.expire()
        #expect(answers() == nil, "something was watched, here or elsewhere")
        await page.load(servers: servers, down: [], force: true)
        clock.value += PageBuilder.freshFor
        #expect(answers() == nil)
    }

    /// A version the page has no answer for, a title found here for a show, and one that is on this device, which plays though
    /// its server has gone since: each asks, as before.
    @Test func whatThePageCannotAnswerIsAsked() async throws {
        let (servers, _, asked) = servers(), playback = TouchPlayback()
        playback.known = { title, _ in title.copies }
        await play(title, on: playback, servers)
        #expect(asked() == 0)
        await playback.close()
        let other = PlayableCopy(serverID: "bristol", serverName: "Bristol", itemID: "bristol-1080p", source: MediaSource(id: "bristol-1080p", container: "mkv"))
        await play(title, on: playback, servers, explicit: other)
        #expect(asked() == 2)

        let store = DownloadStore(root: try scratchFolder(), freeSpace: { 112_000_000_000 })
        defer { try? FileManager.default.removeItem(at: store.root) }
        let downloads = TouchDownloads(store: store, defaults: testDefaults(suiteName: "play-from-page-\(UUID())")!, configuration: .ephemeral)
        downloads.add(items: [Self.film("bristol", at: 0)], serverID: "bristol", copy: .original)
        let manifest = try #require(store.scan(tidy: false).first?.manifest)
        try Data([1]).write(to: store.partURL(manifest))
        try store.finish(manifest)
        playback.downloads = TouchDownloads(store: store, defaults: testDefaults(suiteName: "play-from-page-\(UUID())")!, configuration: .ephemeral)
        await play(title, on: playback, servers)
        #expect(asked() == 4 && playback.player != nil)
        await playback.close()
    }

    /// Chapters, the segments they name and the scene previews: one answer holds them, and it was asked for twice. Play
    /// has it already, and doesn't ask for it again.
    @Test func chaptersAndPreviewsComeFromOneAnswer() async throws {
        let transport = FakeTransport { _ in
            (200, Data(#"""
                {"Id":"film","Name":"Film","ServerId":"s","Type":"Movie",
                 "Chapters":[{"StartPositionTicks":0,"Name":"Opening"},{"StartPositionTicks":6000000000,"Name":"The Harbour"}],
                 "Trickplay":{"src":{"320":{"Width":320,"Height":180,"TileWidth":1,"TileHeight":1,"ThumbnailCount":20,"Interval":1000}}}}
                """#.utf8))
        }
        let client = JellyfinClient(baseURL: URL(string: "https://bristol.example.com")!,
            identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "t", userID: "alex", transport: transport)
        let copy = PlayableCopy(
            serverID: "s", serverName: "Bristol", itemID: "film", source: MediaSource(id: "src", container: "mkv"))
        let session = PlaybackSession(
            prefs: Preferences(defaults: testDefaults(suiteName: "play-from-page-\(UUID())")!), sleep: { _ in })
        let extras = PlayerExtras(client: client, copy: copy)
        extras.load(for: session)
        await waitUntil { extras.trickplay != nil && !extras.chapters.isEmpty }
        for _ in 0..<50 { await Task.yield() }
        #expect(transport.requests.map { $0.url!.path } == ["/Items/film"])
        #expect(extras.chapters.map(\.name) == ["Opening", "The Harbour"] && extras.trickplay?.thumbnailCount == 20)

        let opened = PlayerExtras(client: client, copy: copy)
        opened.load(for: session, of: try await client.item(id: "film"))
        await waitUntil { opened.trickplay != nil }
        #expect(opened.chapters.map(\.name) == ["Opening", "The Harbour"] && transport.requests.count == 2)
        // Another copy's answer says nothing of this one.
        var other = try await client.item(id: "film")
        other.serverID = "edinburgh"
        let second = PlayerExtras(client: client, copy: copy)
        second.load(for: session, of: other)
        await waitUntil { second.trickplay != nil }
        #expect(transport.requests.count == 4)
    }
}

/// Edinburgh takes longer over its first answer about the film than anybody waits.
private final class SlowOnce: HTTPTransport {
    let isSlow = Locked(true)
    private let inner: any HTTPTransport
    init(_ inner: any HTTPTransport) { self.inner = inner }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if isSlow.value, request.url?.host() == "edinburgh.example.com",
            request.url?.path.hasPrefix("/Items/") == true
        {
            isSlow.value = false
            try await Task.sleep(for: .seconds(9))
        }
        return try await inner.send(request)
    }
}
