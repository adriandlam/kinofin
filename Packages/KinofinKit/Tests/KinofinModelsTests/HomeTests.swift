import Foundation
import KinofinKit
import KinofinTestSupport
import Synchronization
import Testing

@testable import KinofinModels

private func homeItem(_ name: String, server: String = "s1", added: TimeInterval = 0) -> BaseItem {
    var item = BaseItem(id: name, name: name, serverID: server, type: "Movie")
    item.dateCreated = Date(timeIntervalSince1970: added)
    item.providerIDs = ["Tmdb": name]
    return item
}

@Test func onlyTraktPagesGroupTitlesAndPreserveTheirOrder() {
    func entry(_ id: Int, owned: Bool) -> WatchlistEntry {
        let name = "Movie \(id)"
        let title = TraktTitle(kind: .movie, title: name, year: 2026, ids: .init(trakt: id, tmdb: id))
        let item = owned ? MergedItem(id: name, copies: [ItemCopy(serverID: "s1", item: homeItem(name))]) : nil
        return WatchlistEntry(title: title, owned: item)
    }

    let entries = [entry(3, owned: false), entry(4, owned: true), entry(1, owned: false), entry(2, owned: true)]
    let watchlist = HomeShelfPage(watchlist: entries, servers: [])
    let list = HomeShelfPage(listID: 2, title: "Friday Films", entries: entries, servers: [])
    for page in [watchlist, list] {
        #expect(page.traktSections?.owned.map(\.watchlist?.ids.trakt) == [4, 2])
        #expect(page.traktSections?.missing.map(\.watchlist?.ids.trakt) == [3, 1])
    }
    let owned = HomeShelfPage(watchlist: entries.filter { $0.owned != nil }, servers: [])
    #expect(owned.traktSections?.missing.isEmpty == true)
    let other = HomeShelfPage(title: "Because You Watched", key: "because/one", items: entries.compactMap(\.owned),
        servers: [], emptyDetail: "")
    #expect(other.traktSections == nil)
    #expect(other.tiles?.map(\.title) == ["Movie 4", "Movie 2"])
}

@Suite struct UpNextMergeTests {
    private func episode(_ number: Int, series: String, server: String, season: Int = 1) throws -> MergedItem {
        var item = BaseItem(id: "\(series)-\(season)-\(number)", name: "Episode \(number)", serverID: server, type: "Episode")
        item.seriesID = series
        item.seriesName = "The Office"
        item.parentIndexNumber = season
        item.indexNumber = number
        return try #require(LibraryMerger.merge([[ItemCopy(serverID: server, item: item)]]).first)
    }

    @Test func nextUpKeepsTheFurthestEpisodeAcrossServers() throws {
        let earlier = try episode(7, series: "show-a", server: "bristol")
        let later = try episode(1, series: "show-b", server: "edinburgh", season: 2)
        #expect(HomeSnapshotBuilder.upNext(resume: [], next: [earlier, later]) == [later])
        #expect(HomeSnapshotBuilder.upNext(resume: [], next: [later, earlier]) == [later])
    }

    @Test func continueWatchingKeepsTheMostRecentlyPlayedEpisode() throws {
        let olderResume = try episode(3, series: "show-a", server: "bristol", season: 2)
        let newerResume = try episode(2, series: "show-b", server: "edinburgh", season: 2)
        let next = try episode(4, series: "show-a", server: "bristol", season: 2)
        #expect(HomeSnapshotBuilder.upNext(resume: [newerResume, olderResume], next: [next]) == [newerResume])
    }

    /// Jellyfin 12 sends a title seen again as watched, with its place; it is under way, as on the servers before it.
    @Test(arguments: [true, false]) func whatIsSeenAgainStandsInContinueWatching(kept: Bool) throws {
        func again(_ item: BaseItem, at day: TimeInterval) -> BaseItem {
            var item = item
            item.runTimeTicks = 4 * 600_000_000
            item.userData = UserData(playbackPositionTicks: 3 * 600_000_000, played: kept, lastPlayedDate: Date(timeIntervalSince1970: day * 86_400))
            return item
        }
        let first = try episode(1, series: "show", server: "bristol").representative
        let second = try episode(2, series: "show", server: "bristol").representative
        let film = BaseItem(id: "film", name: "Charge", serverID: "bristol", type: "Movie")
        var part = HomeSnapshotBuilder.ServerHome()
        (part.resume, part.nextUp, part.movies) = ([again(film, at: 2), again(first, at: 1)], [second], [again(film, at: 2)])
        var builder = HomeSnapshotBuilder()
        let home = builder.combine([.init(serverID: "bristol", outcome: .home(part))], servers: ["bristol"], silent: [], previous: nil)
        let shown = HomePresentation(snapshot: home, watchlist: [], servers: [], allServersDown: false, targets: [])
        // Under way it may stand in the spotlight; watched, it isn't news.
        #expect(home?.hero.map(\.representative.id) == ["film"])
        part.movies[0].userData = UserData(played: true)
        #expect(builder.combine([.init(serverID: "bristol", outcome: .home(part))], servers: ["bristol"], silent: [], previous: nil)?.hero.isEmpty == true)
        let row = try #require(shown.shelves.first { $0.row == .builtIn(.upNext) }?.tiles)
        #expect(row.map(\.accessibilityLabel) == ["Charge, 1 min left", "The Office, S1, E1, 1 min left"])
        let poster = try #require(shown.shelves.first { $0.row == .builtIn(.movies) }?.tiles?.first?.item)
        #expect(!PageRules.tileIsWatched(poster) && PageRules.tileProgress(poster) > 0.5)
        let menu = ItemMenuRule.entries(for: poster, copies: [], hasTrailer: false, omit: []).joined()
        #expect(menu.contains(.resume) && menu.contains(.markWatched))
        // The spotlight and a show's menu say so too: here through its episode under way.
        var show = BaseItem(id: "show", name: "The Office", serverID: "bristol", type: "Series")
        show.childCount = 1
        let office = MergedItem(serverID: "bristol", item: show)
        let spotlight = HomeHero(item: poster, servers: [], home: home)
        #expect(spotlight.playTitle == "Resume" && spotlight.timeLeft == "1 min left")
        #expect(HomeHero(item: office, servers: [], home: home).timeLeft == nil)
        #expect(HomeHero(item: MergedItem(serverID: "bristol", item: film), servers: []).timeLeft == nil)
        var unknown = poster.representative
        unknown.runTimeTicks = nil
        #expect(HomeHero(item: MergedItem(serverID: "bristol", item: unknown), servers: []).timeLeft == nil)
        #expect(HomeHero(item: office, servers: [], home: home).playTitle == "Resume" && HomeHero(item: office, servers: []).playTitle == "Play")
        var facts = TouchItemMenu.Facts()
        #expect(TouchItemMenu.entries(for: office, place: .tile, facts: facts).joined().first == .play)
        facts.underWay = PageRules.resumes(office, home: home)
        #expect(TouchItemMenu.entries(for: office, place: .tile, facts: facts).joined().first == .resume)
    }

    @Test func distinctSameNamedShowsCanHaveTheSameGuessedEpisodeID() throws {
        let american = try episode(1, series: "office-us", server: "bristol")
        let british = try episode(1, series: "office-uk", server: "bristol")
        #expect(american.id == british.id)
        let merged = HomeSnapshotBuilder.upNext(resume: [american], next: [british])
        #expect(merged.map(\.representative.seriesID) == ["office-us", "office-uk"])
        #expect(Set(merged.map(\.id)).count == 2)
    }

    @Test func storedShowShelfNamesSurviveTheRename() throws {
        let old = try JSONDecoder().decode(HomeShelfKind.self, from: Data(#""Recently Added in TV Shows""#.utf8))
        #expect(old == .shows && old.rawValue == "Recently Added Shows")
        #expect(String(decoding: try JSONEncoder().encode(old), as: UTF8.self) == #""Recently Added Shows""#)
        #expect(HomeShelfKind.movies.rawValue == "Recently Added Movies")
    }
}
private func homeSnapshot(_ name: String) -> HomeSnapshot {
    let item = MergedItem(id: name, copies: [ItemCopy(serverID: "s1", item: homeItem(name))])
    return HomeSnapshot(hero: [item], continueWatching: [item], nextUp: [], recentMovies: [item], recentShows: [],
        savedAt: Date(timeIntervalSince1970: 0))
}
private func homeServer(_ id: String = "s1", user: String = "alex") -> SignedInServer {
    SignedInServer(id: id, name: id, client: JellyfinClient(baseURL: URL(string: "https://\(id).example.com")!,
        identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "token-\(id)", userID: user,
        transport: FakeTransport { _ in (500, Data()) }))
}
private func homeAnswer(_ name: String, server: String = "s1", next: String? = nil) -> HomeSnapshotBuilder.Result {
    var part = HomeSnapshotBuilder.ServerHome()
    part.movies = [homeItem(name, server: server)]
    part.nextUp = next.map { [homeItem($0, server: server)] } ?? []
    return .init(serverID: server, outcome: .home(part))
}
/// Some 40 ms to write, in a debug build far more.
private let largeHome: HomeSnapshotBuilder.Result = {
    var part = HomeSnapshotBuilder.ServerHome()
    part.movies = (0..<4_000).map { homeItem("Film \($0)") }
    return .init(serverID: "s1", outcome: .home(part))
}()
private actor HomeFetchGate {
    private var started = false
    private var waiting: [CheckedContinuation<[HomeSnapshotBuilder.Result], Never>] = []
    private var observer: CheckedContinuation<Void, Never>?
    func fetch() async -> [HomeSnapshotBuilder.Result] {
        await withCheckedContinuation { continuation in
            waiting.append(continuation); started = true
            observer?.resume(); observer = nil
        }
    }
    func waitForStart() async {
        if !started { await withCheckedContinuation { observer = $0 } }
    }
    func finish(_ result: [HomeSnapshotBuilder.Result]) { for ask in waiting { ask.resume(returning: result) }; waiting = [] }
}
private final class HomeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 100)
    func now() -> Date { lock.withLock { date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { date += seconds } }
}
private actor HomeFetchCount {
    private(set) var count = 0
    func fetch() -> [HomeSnapshotBuilder.Result] { count += 1; return [homeAnswer("New")] }
}

@MainActor @Suite struct HomeModelTests {
    @Test func aFailedLatestKeepsThatShelfWithoutBlockingPlayOrResume() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = HomeCache(file: folder.appending(path: "home.json"))
        cache.save(homeSnapshot("Cached"))
        let transport = FakeTransport { request in
            switch request.url?.path {
            case "/UserViews": (200, Fixture.data("views.json"))
            case "/UserItems/Resume": (200, Fixture.data("resume.json"))
            case "/Shows/NextUp": (200, Fixture.data("nextup.json"))
            default: (503, Data())
            }
        }
        let server = homeServer()
        let client = JellyfinClient(baseURL: server.client.baseURL, identity: server.client.identity, token: "t", userID: "alex", transport: transport)
        let home = HomeModel(cache: cache, health: ServerHealth(fetch: { _ in true }))
        await home.replaceServers([.init(id: server.id, name: server.name, client: client)])
        await home.refresh()
        #expect(home.failingIDs.isEmpty && !home.allServersDown)
        #expect(home.snapshot?.recentMovies.map(\.title) == ["Cached"])
        #expect(home.snapshot?.continueWatching.first?.title == "The Long Voyage")
    }

    @Test func switchingOneServerOfflineHidesItsHomeAndDownloadsAndKeepsItsReportsSeparate() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = HomeCache(file: folder.appending(path: "home.json"))
        let first = homeServer(), other = homeServer("s2")
        let home = HomeModel(cache: cache, fetch: { _ in [homeAnswer("Private"), homeAnswer("Other", server: "s2")] })
        await home.replaceServers([first, other]); await home.refresh()
        let downloads = TouchDownloads(store: DownloadStore(root: folder.appending(path: "downloads")), configuration: .ephemeral)
        downloads.servers = [first, other]
        var manifest = DownloadManifest(itemID: "Private", serverID: first.id, sourceID: "source", container: "mp4", total: 1)
        manifest.ownerUserID = "alex"
        downloads.freeze([Download(manifest: manifest, bytes: 1, state: .done)])
        let copy = PlayableCopy(serverID: first.id, serverName: first.name, itemID: "Private", source: MediaSource(id: "source", container: "mp4"))
        #expect(downloads.local(copy) != nil)
        let next = JellyfinClient(baseURL: first.client.baseURL, identity: first.client.identity, token: "new", userID: "sam",
            transport: FakeTransport { _ in throw JellyfinError.unreachable })
        let servers = [SignedInServer(id: first.id, name: first.name, client: next), other]
        await home.replaceServers(servers); downloads.servers = servers
        #expect(home.snapshot?.recentMovies.map(\.title) == ["Other"] && cache.load()?.recentMovies.map(\.title) == ["Other"])
        #expect(downloads.visible.isEmpty && downloads.quiet.isEmpty && downloads.finished.isEmpty && downloads.local(copy) == nil)
        await home.playbackReport(.progress(ticks: 900 * PlaybackClock.tick, at: .now, finished: false), server: first, copy: copy)
        #expect(home.pendingTitleChanges().isEmpty)
        await home.replaceServers([first, other])
        #expect(home.pendingTitleChanges().map(\.itemID) == [copy.itemID])
    }

    /// Finished with its server away, a film has its tick on every list and on its page, as it has on Home and in Downloads.
    @Test func aPlayWaitingForItsServerShowsOnEveryList() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = homeServer(), film = homeAnswer("Low Tide")
        let home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), fetch: { _ in [film] })
        await home.replaceServers([server]); await home.refresh()
        let title = try #require(home.snapshot?.recentMovies.first)
        let copy = PlayableCopy(serverID: server.id, serverName: server.name, itemID: title.representative.id, source: MediaSource(id: "source", container: "mp4"))
        await home.playbackReport(.progress(ticks: 900, at: .now, finished: false), server: server, copy: copy)
        #expect(home.projectWatched(title).resumeTicks == 900)
        await home.playbackReport(.progress(ticks: 0, at: .now, finished: true), server: server, copy: copy)
        #expect(home.projectWatched(title).isPlayed && home.projectWatched(title.representative, server: server.id).userData?.played == true)
    }

    /// Another person's Home is never the last one's emptied, which read as a library with nothing in it: their own
    /// when they have been here, else it loads. The file on disk is never the last person's either.
    @Test func switchingPersonShowsTheirOwnHomeOrLoads() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = HomeCache(file: folder.appending(path: "home.json"))
        let home = HomeModel(cache: cache, now: { Date(timeIntervalSince1970: 100) },
            fetch: { servers in servers.map { server in
                server.client.userID == "robin" ? .init(serverID: server.id, outcome: .home(HomeSnapshotBuilder.ServerHome()))
                    : homeAnswer("\(server.client.userID ?? "")’s", server: server.id)
            } })
        let sam = [homeServer(user: "sam")], robin = [homeServer(user: "robin")]
        await home.replaceServers([homeServer(), homeServer("s2")])
        await home.refresh()
        let alexs = try #require(home.snapshot)
        #expect(alexs.recentMovies.map(\.title) == ["alex’s"])
        home.showWatchlist([TraktTitle(kind: .movie, title: "Low Tide", year: 2026, ids: TraktIDs(tmdb: 1))],
            held: [MergedItem(id: "1", copies: [ItemCopy(serverID: "s1", item: homeItem("1"))])])
        #expect(home.watchlist.first?.owned != nil)

        await home.replaceServers(sam)
        #expect(home.snapshot == nil && cache.load() == nil && !home.presentation(targets: []).isEmpty && home.handovers == 1)
        #expect(home.watchlist.map(\.owned) == [nil] && cache.loadWatchlist()?.map(\.owned) == [nil])
        await home.refresh()
        #expect(home.snapshot?.recentMovies.map(\.title) == ["sam’s"])

        // A library that was empty last time may not be now, so it isn't called empty before its server says so.
        await home.replaceServers(robin)
        await home.refresh()
        #expect(home.snapshot?.recentMovies.isEmpty == true)
        await home.replaceServers(sam)
        await home.replaceServers(robin)
        #expect(home.snapshot == nil)

        await home.replaceServers([homeServer(), homeServer("s2")])
        #expect(home.snapshot == alexs && cache.load() == alexs)
        // A server of their own that goes leaves the other's there, on the Watchlist too: Trakt may not answer now, and
        // nothing else matches its titles again.
        home.showWatchlist([TraktTitle(kind: .movie, title: "Low Tide", year: 2026, ids: TraktIDs(tmdb: 1)),
            TraktTitle(kind: .movie, title: "Glass Coast", year: 2026, ids: TraktIDs(tmdb: 2))],
            held: ["1": ["s1", "s2"], "2": ["s1"]].map { id, servers in
                MergedItem(id: id, copies: servers.map { ItemCopy(serverID: $0, item: homeItem(id, server: $0)) })
            })
        #expect(home.watchlist.map { $0.owned?.copies.map(\.serverID) } == [["s1", "s2"], ["s1"]])
        await home.replaceServers([homeServer("s2")])
        #expect(home.snapshot?.recentMovies.flatMap(\.copies).map(\.serverID) == ["s2"] && home.handovers == 5)
        #expect(home.watchlist.map { $0.owned?.copies.map(\.serverID) } == [["s2"], nil])
        #expect(cache.loadWatchlist() == home.watchlist && cache.load() == home.snapshot)
        await home.replaceServers([])
        await home.replaceServers(sam)
        #expect(home.snapshot == nil)
    }

    @Test func openingABuiltInShelfKeepsHomesFilteringAndEmptyStates() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = HomeCache(file: folder.appending(path: "home.json"))
        let snapshot = homeSnapshot("Cached")
        cache.save(snapshot)
        let model = HomeModel(cache: cache)
        let preferences = BrowsePreferences()
        let hidden = LibraryID(server: "s1", item: "movies")
        let visibility = LibraryVisibility(hidden: [hidden], members: [hidden: ["Cached"]])
        for visibility in [LibraryVisibility(), visibility] {
            let home = model.presentation(targets: [], preferences: preferences, visibility: visibility)
            for shelf in HomeShelfKind.allCases {
                #expect(model.shelfPage(shelf, preferences: preferences, visibility: visibility) == HomeShelfPage(kind: shelf, in: home))
            }
        }
    }

    /// One server that is slow, or off and not known to be yet, held back what the other had: up to ten seconds on each
    /// return to the app. Its old titles stay up beside the new ones, and when it answers it moves nothing shown.
    @Test func aServersTitlesShowWhileAnotherIsStillWaitedFor() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = HomeCache(file: folder.appending(path: "home.json"))
        cache.save(homeSnapshot("Cached"))
        let gate = HomeFetchGate()
        let model = HomeModel(cache: cache, now: { Date(timeIntervalSince1970: 100) }, fetch: { servers in
            servers[0].id == "s1" ? await gate.fetch() : [homeAnswer("New", server: "s2", next: "Kestrel")]
        })
        await model.replaceServers([homeServer(), homeServer("s2")])
        let refresh = Task { await model.refresh() }
        await waitUntil { model.snapshot?.recentMovies.map(\.title) == ["New", "Cached"] }
        #expect(model.isRefreshing && cache.load()?.recentMovies.map(\.title) == ["Cached"])
        #expect(model.snapshot?.spotlightAccounts == nil && model.failingIDs.isEmpty)
        await gate.finish([homeAnswer("Late", next: "Salt Road")])
        await refresh.value
        #expect(model.snapshot?.recentMovies.map(\.title) == ["New", "Late"])
        #expect(model.snapshot?.continueWatching.map(\.title) == ["Kestrel", "Salt Road"])
        #expect(!model.isRefreshing && cache.load() == model.snapshot && model.snapshot?.spotlightAccounts != nil)
    }

    /// Next Up can take a server longer than Home waits, on a big library after a restart: the other shelves show without
    /// it, and it joins when it comes, where it stayed missing.
    @Test func aShelfItsServerNeedsLongerForJoinsWhenItComes() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = HomeCache(file: folder.appending(path: "home.json"))
        let gate = GatedTransport(FakeTransport { request in
            switch request.url?.path {
            case "/UserViews": (200, Fixture.data("views.json"))
            case "/UserItems/Resume": (200, Fixture.data("resume.json"))
            case "/Shows/NextUp": (200, Fixture.data("nextup.json"))
            case "/Items/Latest": (200, Data("[]".utf8))
            default: (404, Data())
            }
        })
        gate.hold { $0.url?.path == "/Shows/NextUp" }
        let server = homeServer()
        let client = JellyfinClient(baseURL: server.client.baseURL, identity: server.client.identity, token: "t", userID: "alex", transport: gate)
        let home = HomeModel(cache: cache, fetch: { await HomeSnapshotBuilder.fetch($0, within: .milliseconds(50)) })
        await home.replaceServers([.init(id: server.id, name: server.name, client: client)])
        await home.refresh()
        #expect(home.snapshot?.continueWatching.map(\.title) == ["The Long Voyage", "Quiet Harbour"])
        #expect(!home.isRefreshing && home.failingIDs.isEmpty)
        gate.open()
        await waitUntil { home.snapshot?.continueWatching.map(\.title) == ["The Long Voyage", "Quiet Harbour", "The Second Tide"] }
        await home.saved()
        #expect(cache.load()?.continueWatching.count == 3)
    }

    /// Home's file is written off the main thread, and a large one takes its time. Signed out of meanwhile, or switched to
    /// another person, it isn't there afterwards.
    @Test func aHomeStillBeingWrittenNeverComesBackAfterSigningOutOrSwitchUser() async throws {
        for next in [[], [homeServer(user: "sam")]] {
            let folder = try scratchFolder()
            defer { try? FileManager.default.removeItem(at: folder) }
            let cache = HomeCache(file: folder.appending(path: "home.json"))
            let home = HomeModel(cache: cache, fetch: { _ in [largeHome] })
            await home.replaceServers([homeServer()])
            let refresh = Task { await home.refresh() }
            while home.snapshot == nil { await Task.yield() }
            await home.replaceServers(next)
            #expect(cache.load() == nil)
            await refresh.value
            await home.saved()
            #expect(cache.load() == nil)
        }
    }

    @Test func aHomeStillBeingWrittenNeverLandsOverANewerOne() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = HomeCache(file: folder.appending(path: "home.json"))
        let answer = Locked(largeHome)
        let home = HomeModel(cache: cache, fetch: { _ in [answer.value] })
        await home.replaceServers([homeServer()])
        let refresh = Task { await home.refresh() }
        while home.snapshot == nil || home.isRefreshing { await Task.yield() }
        answer.value = homeAnswer("New")
        await home.refresh()
        await refresh.value
        #expect(cache.load()?.recentMovies.map(\.title) == ["New"])
    }

    /// A place that waited goes to its server after Home was asked, and shows over that answer. What Home kept of the
    /// answer had the old one, and put the film back there with the next shelf or the next server.
    @Test func aSentPlaceStaysWhenALateShelfOrAnotherServerJoins() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let gate = GatedTransport(FakeTransport { request in
            switch request.url?.path {
            case "/UserViews": (200, Fixture.data("views.json"))
            case "/UserItems/Resume": (200, Fixture.data("resume.json"))
            case "/Shows/NextUp": (200, Fixture.data("nextup.json"))
            case "/Items/Latest": (200, Data("[]".utf8))
            case "/UserItems/m1/UserData": (200, Data("{}".utf8))
            default: (404, Data())
            }
        })
        gate.hold { $0.url?.path == "/Shows/NextUp" }
        let client = JellyfinClient(baseURL: homeServer().client.baseURL, identity: homeServer().client.identity, token: "t", userID: "alex", transport: gate)
        let server = SignedInServer(id: "s1", name: "s1", client: client)
        let home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), fetch: { servers in
            servers[0].id == "s1" ? await HomeSnapshotBuilder.fetch(servers, within: .milliseconds(50)) : [homeAnswer("Theirs", server: "s2")]
        })
        await home.replaceServers([server, homeServer("s2")])
        await home.titles.wait(.progress(ticks: 900, at: .now, finished: false), itemID: "m1", server: server)
        func place() -> Int64? { home.snapshot?.continueWatching.first { $0.title == "The Long Voyage" }?.resumeTicks }
        await home.refresh()
        #expect(place() == 900 && home.pendingTitleChanges().isEmpty)
        // The other server asked alone, as when it is back: its answer is no reason to drop the shelf still on its way.
        await home.refresh(unlessFresh: false, only: "s2")
        #expect(place() == 900)
        gate.open()
        await waitUntil { home.snapshot?.continueWatching.contains { $0.title == "The Second Tide" } == true }
        #expect(home.snapshot?.continueWatching.contains { $0.title == "The Second Tide" } == true)
        #expect(place() == 900)
    }

    /// A first Home where one server has nothing, or hasn't got to its shelves yet, isn't an empty library while more
    /// is on its way: it stays loading until the last answer.
    @Test func aFirstHomeWithNothingYetStaysLoadingWhileMoreIsComing() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let nothing = HomeSnapshotBuilder.ServerHome()
        let gate = HomeFetchGate()
        let two = HomeModel(cache: HomeCache(file: folder.appending(path: "two.json")), fetch: { servers in
            servers[0].id == "s1" ? await gate.fetch() : [.init(serverID: "s2", outcome: .home(nothing))]
        })
        await two.replaceServers([homeServer(), homeServer("s2")])
        let refresh = Task { await two.refresh() }
        await gate.waitForStart()
        try await Task.sleep(for: PageBuilder.patience + .milliseconds(200))
        #expect(two.snapshot == nil && two.isRefreshing)
        await gate.finish([.init(serverID: "s1", outcome: .home(nothing))])
        await refresh.value
        #expect(two.snapshot != nil && two.presentation(targets: []).isEmpty)

        let shelf = HomeFetchGate()
        let slow = HomeModel(cache: HomeCache(file: folder.appending(path: "slow.json")), fetch: { _ in
            var answer = HomeSnapshotBuilder.Result(serverID: "s1", outcome: .home(nothing))
            answer.rest = { await shelf.fetch()[0] }
            return [answer]
        })
        await slow.replaceServers([homeServer()])
        await slow.refresh()
        #expect(slow.snapshot == nil && !slow.isRefreshing)
        await shelf.waitForStart()
        await shelf.finish([.init(serverID: "s1", outcome: .home(nothing))])
        await waitUntil { slow.snapshot != nil }
        #expect(slow.presentation(targets: []).isEmpty)
    }

    /// A server whose newest take it longer than its scan's next word: each word had it asked anew, and what it was at
    /// work on was never shown. That comes first now, and what was said meanwhile is asked for after it.
    @Test func aServerStillAtWorkIsNotAskedAnew() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let asked = Locked(0)
        let (shelf, next) = (HomeFetchGate(), HomeFetchGate())
        let home = HomeModel(
            cache: HomeCache(file: folder.appending(path: "home.json")),
            fetch: { _ in
                asked.value += 1
                guard asked.value == 1 else { return await next.fetch() }
                var answer = homeAnswer("Before")
                answer.rest = { await shelf.fetch()[0] }
                return [answer]
            })
        func titles() -> [String]? { home.snapshot?.recentMovies.map(\.title) }
        await home.replaceServers([homeServer()])
        home.health.setForeground(true)
        await home.refresh()
        await shelf.waitForStart()
        for _ in 0..<2 { Task.immediate { await home.titlesChanged(["s1": .all]) } }
        try await Task.sleep(for: .milliseconds(50))
        #expect(asked.value == 1 && titles() == ["Before"])

        await shelf.finish([homeAnswer("Late")])
        await waitUntil { asked.value == 2 }
        try #require(asked.value == 2)
        await next.waitForStart()
        #expect(titles() == ["Late"])
        await next.finish([homeAnswer("Newest")])
        await waitUntil { titles() == ["Newest"] }
    }

    @Test func theCacheShowsUntilTheServersAnswer() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = HomeCache(file: folder.appending(path: "home.json"))
        let old = homeSnapshot("Cached")
        cache.save(old)
        let gate = HomeFetchGate()
        let model = HomeModel(cache: cache, now: { Date(timeIntervalSince1970: 100) }, fetch: { _ in await gate.fetch() })
        #expect(model.snapshot == old)
        await model.replaceServers([homeServer(), homeServer("s2")])
        let refresh = Task { await model.refresh() }
        await gate.waitForStart()
        #expect(model.snapshot == old && model.isRefreshing)
        #expect(cache.load() == old)
        await gate.finish([homeAnswer("First"), homeAnswer("Second", server: "s2")])
        await refresh.value
        #expect(Set(model.snapshot?.recentMovies.map(\.title) ?? []) == ["First", "Second"])
        #expect(cache.load() == model.snapshot)
        #expect(!model.isRefreshing)
    }

    /// One refresh in flight answers every caller: two asking at once ask the servers once, and only the one that
    /// started it is told it did, so what follows a refresh (the Mac's playlists) is done once.
    @Test func oneRefreshInFlightIsSharedByTwoCallers() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let gate = HomeFetchGate(); let asked = Mutex(0)
        let model = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")),
            fetch: { _ in asked.withLock { $0 += 1 }; return await gate.fetch() })
        await model.replaceServers([homeServer()])
        let first = Task { await model.refresh(unlessFresh: false, only: nil) }
        await gate.waitForStart()
        let second = Task.immediate { await model.refresh(unlessFresh: false, only: nil) }
        await gate.finish([homeAnswer("New")])
        let (started, joined) = (await first.value, await second.value)
        #expect(asked.withLock { $0 } == 1 && started && !joined)
        #expect(model.snapshot?.recentMovies.map(\.title) == ["New"])
    }

    /// Home's view torn down mid-refresh at launch marked both servers failing in the same millisecond (owner,
    /// 2026-12-06: "unreachable" at launch). Its going cancels nothing, and the next call has what it brought.
    @Test func aCallerThatGoesMidRefreshCancelsNothing() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // As URLSessionTransport does: a cancelled request (-999) comes back as unreachable.
        let model = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")),
            fetch: { _ in Task.isCancelled ? [.init(serverID: "s1", outcome: .unreachable)] : [homeAnswer("New")] })
        await model.replaceServers([homeServer()])
        let gone = Task { await model.refresh() }
        gone.cancel()
        await gone.value
        #expect(model.failingIDs.isEmpty)
        await model.refresh(unlessFresh: true)
        #expect(model.snapshot?.recentMovies.count == 1)
    }

    @Test func aFailedRefreshKeepsTheShelvesAlreadyShown() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = HomeCache(file: folder.appending(path: "home.json"))
        let old = homeSnapshot("Cached"); cache.save(old)
        let model = HomeModel(cache: cache, fetch: { _ in [.init(serverID: "s1", outcome: .unreachable)] })
        await model.replaceServers([homeServer()])
        await model.refresh()
        #expect(model.snapshot == old && cache.load() == old)
        #expect(model.failingIDs == ["s1"])
    }

    @Test func returningWithinAMinuteUsesTheCacheAndReturningLaterRefreshes() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let count = HomeFetchCount(); let clock = HomeClock()
        let model = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), now: clock.now,
            fetch: { _ in await count.fetch() })
        await model.replaceServers([homeServer()])
        #expect(model.snapshot == nil)
        await model.setActive(true)
        // A page left open asks again with Home: Play on a show's started the episode seen on the TV meanwhile.
        let page = model.titlePages.page(MergedItem(serverID: "s1", item: homeItem("New")), home: nil)
        await model.setActive(false)
        clock.advance(59)
        await model.setActive(true)
        #expect(await count.count == 1 && page.expiries == 0)
        await model.setActive(false)
        clock.advance(1)
        await model.setActive(true)
        #expect(await count.count == 2 && page.expiries == 1)
        // As does a grid left open on iPhone, once its list is five minutes old and the servers have been asked who is
        // there: the first question is often lost. These tests don't build its view.
        let grid = try lines(in: "../../Sources/KinofinTouch", skipping: nil) {
            $0.contains("if now { Task { await home.health.check(); await load() } }")
        }
        #expect(grid.count == 1)
    }

    /// With one of two servers off, each of several questions in a row had the other one send all of its Home: iOS asks
    /// four times at once for the titles Siri may name. A return a moment later still asks.
    @Test func aServerAwayDoesNotHaveTheOthersAskedOverAndOver() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let clock = HomeClock()
        let asked = Locked(0)
        let model = HomeModel(
            cache: HomeCache(file: folder.appending(path: "home.json")), now: clock.now,
            fetch: { servers in
                guard servers[0].id == "s1" else { return [.init(serverID: "s2", outcome: .unreachable)] }
                asked.value += 1
                return [homeAnswer("New")]
            })
        await model.replaceServers([homeServer(), homeServer("s2")])
        await model.refresh()
        for _ in 0..<4 { await model.refresh(unlessFresh: true) }
        #expect(asked.value == 1 && model.failingIDs == ["s2"])
        clock.advance(5)
        await model.refresh(unlessFresh: true)
        #expect(asked.value == 2)
    }

    /// Control Center over the app closed every connection and asked for all of Home again.
    @Test func controlCenterIsNotLeaving() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let isAway = Locked(false)
        let home = HomeModel(
            cache: HomeCache(file: folder.appending(path: "home.json")),
            fetch: { _ in isAway.value ? [.init(serverID: "s1", outcome: .unreachable)] : [homeAnswer("New")] })
        await home.replaceServers([homeServer()])
        // On the way in it isn't in front before it is active: a launch and a return ask then, once.
        #expect(home.isInFront(active: true, covered: false) && !home.isInFront(active: false, covered: true))
        await home.setActive(true)
        #expect(home.isInFront(active: false, covered: true) && !home.isInFront(active: false, covered: false))
        await home.setActive(false)
        #expect(!home.isInFront(active: false, covered: true))
        // With a server away the look at Control Center may have switched on the VPN that leads to it.
        await home.setActive(true)
        isAway.value = true
        await home.refresh()
        #expect(home.failingIDs == ["s1"] && !home.isInFront(active: false, covered: true))
        // The app, the iPad others control and a grid go by it, and nothing starts over with each phase. These tests
        // don't build them.
        let app = try lines(in: "../../../../App-iOS", skipping: nil) {
            $0.contains(".task(id: ") || $0.contains("AnyHashable") || $0.contains("covered: ")
        }
        // By the background too: a return went on with the connection that a late Play from Siri had opened there.
        #expect(app.count { $0.contains("(id: [scenePhase != .background, inFront])") } == 2)
        // A lost connection waits up to half a minute for its next try.
        #expect(app.count { $0.contains("remote.disconnectedServerIDs.isEmpty") } == 1)
        #expect(!app.contains { $0.contains("(id: scenePhase)") || $0.contains("AnyHashable(scenePhase)") })
        let views = try lines(in: "../../Sources/KinofinTouch", skipping: nil) {
            $0.contains(".onChange(of: ") && $0.contains("inFront)")
        }
        #expect(views.count == 2)
    }

    /// A list left open asks again as a server of its own comes back, and only then: not as one goes, nor for one that
    /// gets its sign-in with its answer, whose new client brings the list back by itself.
    @Test func aServerIsBackOnceItCanBeAskedAgain() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let away = Locked(Set<String>())
        let home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), fetch: { servers in
            servers.map {
                away.value.contains($0.id)
                    ? .init(serverID: $0.id, outcome: .unreachable) : homeAnswer("New", server: $0.id)
            }
        })
        let (one, two) = (homeServer(), homeServer("s2"))
        let unnamed = SignedInServer(id: "s1", name: "s1", client: JellyfinClient(
            baseURL: one.client.baseURL, identity: one.client.identity, token: nil, userID: "alex",
            transport: FakeTransport { _ in (500, Data()) }))
        await home.replaceServers([one, two])
        /// Home asks with these away, and what an open page of `servers` makes of it.
        func brings(back servers: [SignedInServer], away now: Set<String>) async -> Bool {
            let old = home.failingIDs
            away.value = now
            await home.refresh()
            #expect(home.failingIDs == now)
            return home.isBack(after: old, among: servers)
        }
        #expect(await !brings(back: [one, two], away: ["s1", "s2"]))
        #expect(await brings(back: [one, two], away: ["s2"]))
        #expect(await !brings(back: [one, two], away: ["s1", "s2"]))
        #expect(await !brings(back: [two], away: ["s2"]))
        #expect(await !brings(back: [one, two], away: ["s1", "s2"]))
        #expect(await !brings(back: [unnamed, two], away: ["s2"]))
        // A grid, Playlists, a playlist, Library, Genres and Search on iPhone, whose views these tests don't build.
        let pages = try lines(in: "../../Sources/KinofinTouch", skipping: nil) {
            $0.contains("home.isBack(after: old, among: ")
        }
        #expect(pages.count == 6)
        // A title's page goes by the new client alone: asked with the last one, it stayed grey.
        let title = try lines(in: "../../Sources/KinofinTouch", skipping: nil) {
            $0.contains(".task(id: [model.expiries, library.revision])")
        }
        #expect(title.count == 1)
    }

    /// The episode after the one marked watched, which only the server knows, takes its place without a pull.
    @Test func markingAnEpisodeWatchedBringsTheNextOne() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let marked = Locked(false)
        let transport = FakeTransport { request in
            if request.url?.path == "/UserPlayedItems/one" { marked.value = true }
            return (200, try JSONEncoder().encode(UserData(played: marked.value)))
        }
        let server = SignedInServer(id: "s1", name: "Bristol", client: JellyfinClient(baseURL: URL(string: "https://s1.example.invalid")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"), token: "session", userID: "alex", transport: transport))
        let model = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")),
            fetch: { _ in [homeAnswer("film", next: marked.value ? "two" : "one")] })
        await model.replaceServers([server])
        await model.refresh()
        let one = try #require(model.projectedSnapshot?.continueWatching.first)
        #expect(one.representative.id == "one")
        #expect(await model.markWatched(one, true))
        await waitUntil { model.projectedSnapshot?.continueWatching.map(\.representative.id) == ["two"] }
    }

    @Test func aServerThatRefusedTheSessionIsSignedOutNotUnreachable() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")),
            fetch: { _ in [.init(serverID: "s1", outcome: .needsSignIn)] })
        await model.replaceServers([homeServer()])
        await model.refresh()
        await model.refresh()
        // Home asks to sign in; it doesn't say it can't reach the server or go offline.
        #expect(model.allSignedOut && !model.allServersDown && model.unreachableIDs.isEmpty)
        let both = HomeModel(cache: HomeCache(file: folder.appending(path: "both.json")),
            fetch: { _ in [.init(serverID: "s1", outcome: .needsSignIn), .init(serverID: "s2", outcome: .unreachable)] })
        await both.replaceServers([homeServer(), homeServer("s2")])
        await both.refresh()
        #expect(!both.allSignedOut && both.allServersDown && both.unreachableIDs == ["s2"])
    }

    /// One place says why a page is empty, why a list lacks titles and why Play can't: every page reads these.
    @Test func everyPageGetsOneReasonForServersThatAreAway() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        func home(_ first: HomeSnapshotBuilder.Outcome?, _ second: HomeSnapshotBuilder.Outcome) async -> HomeModel {
            let answers = [first.map { HomeSnapshotBuilder.Result(serverID: "s1", outcome: $0) } ?? homeAnswer("Low Tide"),
                .init(serverID: "s2", outcome: second)]
            let model = HomeModel(cache: HomeCache(file: folder.appending(path: "\(UUID()).json")), fetch: { asked in
                answers.filter { answer in asked.contains { $0.id == answer.serverID } }
            })
            await model.replaceServers([homeServer(), homeServer("s2")])
            await model.refresh()
            return model
        }
        let (one, two) = (homeServer().name, homeServer("s2").name)

        let away = await home(nil, .unreachable)
        #expect(away.awayLine?.text == "Can’t reach \(two), so some titles may be missing." && away.awayLine?.canRetry == true)
        #expect(away.signedOutLine == nil && away.blankPage(on: "s2") == .unreachable([two]))
        #expect(await away.whyItCantPlay(on: ["s2"]) == "Can’t reach \(two).")
        #expect(away.mayPlayLater(on: ["s2"]))

        let refused = await home(nil, .needsSignIn)
        #expect(refused.awayLine?.text == "You’re signed out of \(two), so some titles may be missing.")
        // The sign-in stands once, on Home, and Try Again nowhere: it can't help.
        #expect(refused.awayLine?.signIn == nil && refused.awayLine?.canRetry == false)
        #expect(refused.signedOutLine?.text == "You’re signed out of \(two)." && refused.signedOutLine?.signIn == "s2")
        #expect(refused.blankPage(on: "s2") == .signedOut([two]))
        #expect(await refused.whyItCantPlay(on: ["s2"]) == "You’re signed out of \(two). Sign in again in Settings › Servers.")
        #expect(!refused.mayPlayLater(on: ["s2"]))

        let mixed = await home(.needsSignIn, .unreachable)
        #expect(mixed.blankPage() == .unreachable([two]))
        #expect(mixed.awayLine?.text == "Can’t reach \(two), and you’re signed out of \(one)")
        #expect(await home(.needsSignIn, .needsSignIn).blankPage() == .signedOut([one, two]))

        // Let in, and to nothing: no fault of the connection, and trying again later helps.
        let shut = await home(nil, .refused)
        #expect(shut.failingIDs == ["s2"] && shut.unreachableIDs == ["s2"] && shut.blankPage(on: "s2") == .refused([two]))
        #expect(shut.awayLine?.text == "\(two) isn’t letting you in right now, so some titles may be missing." && shut.awayLine?.canRetry == true)
        #expect(await shut.whyItCantPlay(on: ["s2"]) == "\(two) isn’t letting you in right now." && shut.mayPlayLater(on: ["s2"]))
        #expect(shut.blankPage(on: "s2").detail(device: "iPhone") == "\(two) isn’t letting this account in right now. Ask whoever runs it.")
        #expect(await home(.refused, .refused).isOffline)
        // A library page opened now shows only what is downloaded; one open since before keeps its titles.
        let none = await home(.unreachable, .needsSignIn)
        #expect(none.onlyDownloaded(nil) == true && none.onlyDownloaded(true) == true && none.onlyDownloaded(false) == false)
        #expect(away.onlyDownloaded(nil) == false && away.onlyDownloaded(true) == false)
        // One with no list of its own has nothing to keep, and goes on showing the downloads until its list has come.
        #expect(none.onlyDownloaded(false, bare: true) == true)
        #expect(away.onlyDownloaded(true, bare: true) == true && away.onlyDownloaded(nil, bare: true) == false)
        #expect(await home(.refused, .unreachable).awayLine?.text == "Can’t reach \(two), and \(one) isn’t letting you in right now")

        mixed.online = false
        #expect(mixed.blankPage() == .offline && mixed.awayLine?.text == "You’re offline")
        // These run on a Mac, which has no Airplane Mode to turn off.
        #expect(mixed.blankPage().detail(device: "Mac") == "Connect to a network and try again.")
        #expect(await home(nil, .unreachable).awayNote(["s1", "s2"]) == nil)
    }

    @Test func aFavoriteChangeKeepsHomesTitlesInSystemSearch() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), fetch: { _ in [homeAnswer("Low Tide")] })
        await model.replaceServers([homeServer()])
        await model.refresh()
        let item = try #require(model.snapshot?.recentMovies.first)
        #expect(model.spotlightSnapshot != nil)
        await model.change(item, favorite: true)
        #expect(model.spotlightSnapshot?.recentMovies.first?.id == item.id)
    }

    /// Offline, Remove from Continue Watching and Mark as Watched show at once without an alert, live through a restart,
    /// and reach the server at the first refresh it answers.
    @Test func changesMadeOfflineWaitForTheServer() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let away = Locked(true)
        let transport = FakeTransport { request in
            if away.value { throw JellyfinError.unreachable }
            return (200, try JSONEncoder().encode(UserData(playbackPositionTicks: 100)))
        }
        let server = SignedInServer(id: "s1", name: "Bristol", client: JellyfinClient(baseURL: URL(string: "https://s1.example.invalid")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"), token: "session", userID: "alex", transport: transport))
        var half = homeItem("half", server: "s1")
        half.userData = UserData(playbackPositionTicks: 100, lastPlayedDate: Date(timeIntervalSince1970: 100))
        let resuming = MergedItem(id: "half", copies: [ItemCopy(serverID: "s1", item: half)])
        let film = MergedItem(id: "film", copies: [ItemCopy(serverID: "s1", item: homeItem("film", server: "s1"))])
        let cache = HomeCache(file: folder.appending(path: "home.json"))
        cache.save(HomeSnapshot(hero: [], continueWatching: [resuming], nextUp: [], recentMovies: [film], recentShows: [], savedAt: .now))
        let home = HomeModel(cache: cache, fetch: { $0.map { .init(serverID: $0.id, outcome: .unreachable) } })
        await home.replaceServers([server])
        await home.removeFromContinueWatching(resuming)
        #expect(await home.markWatched(film, true))
        #expect(home.watchedIssue == nil)
        #expect(home.projectedSnapshot?.continueWatching.isEmpty == true)
        #expect(home.projectedSnapshot?.recentMovies.first?.isPlayed == true)

        away.value = false
        let later = HomeModel(cache: cache, fetch: { _ in [] })
        await later.replaceServers([server])
        #expect(later.projectedSnapshot?.continueWatching.isEmpty == true)
        #expect(later.projectedSnapshot?.recentMovies.first?.isPlayed == true)
        #expect(later.pendingTitleChanges().count == 2)
        await later.refresh()
        #expect(later.pendingTitleChanges().isEmpty)
        let posts = transport.requests.filter { $0.httpMethod == "POST" }.compactMap { $0.url?.path }
        #expect(posts.suffix(2) == ["/UserItems/half/UserData", "/UserPlayedItems/film"])
    }

    @Test func markWatchedTapsAtOnceAndNeverNamesAServerByItsID() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")))
        let item = MergedItem(id: "m", copies: [ItemCopy(serverID: "unknown-id", item: homeItem("m", server: "unknown-id"))])
        #expect(await model.markWatched(item, true) == false)
        #expect(model.watchedFeedback == 1)
        #expect(model.watchedIssue == "A server didn’t save the change.")
    }
}

@Suite struct HomePresentationTests {
    @Test func shelvesKeepTheMacsOrderAndLeaveOutOnlyKnownEmptyShelves() {
        var snapshot = homeSnapshot("Movie")
        snapshot.recentShows = snapshot.recentMovies
        #expect(HomeShelfKind.visible(snapshot: snapshot, watchlistEmpty: false) == [.upNext, .watchlist, .movies, .shows])
        snapshot.continueWatching = []; snapshot.recentShows = []
        #expect(HomeShelfKind.visible(snapshot: snapshot, watchlistEmpty: true) == [.movies])
        #expect(HomeShelfKind.visible(snapshot: nil, watchlistEmpty: true) == [.upNext, .movies, .shows])
    }

    @Test func theTilesReadTheEpisodeAndTimeLeftAndPicturesUseOnlyTheirOwnServersToken() throws {
        var episode = BaseItem(id: "episode", name: "Don't Do Anything Rash", serverID: "s2", type: "Episode")
        episode.seriesName = "Harbour Lights"; episode.parentIndexNumber = 4; episode.indexNumber = 7
        episode.runTimeTicks = 51 * 600_000_000; episode.userData = UserData(playbackPositionTicks: 30 * 600_000_000)
        episode.imageTags = ["Primary": "still"]
        let merged = MergedItem(id: "episode", copies: [ItemCopy(serverID: "s2", item: episode)])
        let tile = HomeTile(item: merged, landscape: true, servers: [homeServer(), homeServer("s2")])
        #expect(tile.accessibilityLabel == "Harbour Lights, S4, E7, 21 min left")
        // A poster draws the bar alone; VoiceOver hears what it means.
        #expect(HomeTile(item: merged, landscape: false, servers: []).accessibilityLabel.hasSuffix("21 min left"))
        #expect(tile.progress > 0.58 && tile.progress < 0.60)
        let request = try #require(tile.picture)
        #expect(request.url?.host() == "s2.example.com")
        #expect(request.value(forHTTPHeaderField: "Authorization")?.contains("token-s2") == true)
        #expect(request.value(forHTTPHeaderField: "Authorization")?.contains("token-s1") == false)
    }

    @Test func aTileWithNoRuntimeSaysNoTimeLeft() {
        var episode = BaseItem(id: "episode", name: "Pilot", serverID: "s1", type: "Episode")
        episode.seriesName = "Harbour Lights"; episode.parentIndexNumber = 1; episode.indexNumber = 1
        episode.userData = UserData(playbackPositionTicks: 30 * 600_000_000)
        let tile = HomeTile(item: MergedItem(id: "episode", copies: [ItemCopy(serverID: "s1", item: episode)]), landscape: true, servers: [])
        #expect(tile.trailing.isEmpty && tile.detail == "S1, E1")
    }

    @Test func artworkComesFromACopyWhoseServerAnswers() {
        let copies = ["s1", "s2"].map { server in
            var item = homeItem("Low Tide", server: server); item.imageTags = ["Primary": "poster"]
            return ItemCopy(serverID: server, item: item)
        }
        let item = MergedItem(id: "Low Tide", copies: copies)
        let servers = [homeServer(), homeServer("s2")]
        #expect(HomeTile(item: item, landscape: false, servers: servers).picture?.url?.host() == "s1.example.com")
        #expect(HomeTile(item: item, landscape: false, servers: servers, down: ["s1"]).picture?.url?.host() == "s2.example.com")
        // Every copy's server down: the first still draws, as before.
        #expect(HomeTile(item: item, landscape: false, servers: servers, down: ["s1", "s2"]).picture?.url?.host() == "s1.example.com")
    }

    @Test func theHeroUsesTheTitlesFactsAndLeavesUnknownFactsOut() {
        var base = homeItem("The Long Way Home")
        base.genres = ["Drama"]; base.productionYear = 2026; base.runTimeTicks = 112 * 600_000_000
        base.officialRating = "PG-13"; base.communityRating = 8.4; base.overview = "A summer on the coast."
        let item = MergedItem(id: base.id, copies: [ItemCopy(serverID: "s1", item: base)])
        let hero = HomeHero(item: item, servers: [homeServer()])
        #expect(hero.metadata == "Drama, 2026, 1 hr 52 min")
        #expect(hero.rating == "PG-13" && hero.score == "8.4" && hero.overview == "A summer on the coast.")
        let unknown = HomeHero(item: homeSnapshot("Unknown").recentMovies[0], servers: [])
        #expect(unknown.metadata.isEmpty && unknown.rating == nil && unknown.score == nil)
    }

    @Test func anUnownedWatchlistTitleShowsItsYearAndSendsNoTokenWithItsPoster() {
        let entry = WatchlistEntry(title: TraktTitle(kind: .movie, title: "A New Horizon", year: 2026,
            ids: TraktIDs(tmdb: 1), posterURL: URL(string: "https://images.example.com/poster.jpg")))
        let tile = HomeTile(entry: entry, servers: [homeServer()])
        #expect(tile.notInLibrary && tile.item == nil && tile.trailing.isEmpty && tile.shelfLine == "2026")
        #expect(tile.picture?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(tile.menuDetail == "2026")
    }

    @Test func aHeldTileSaysWhichEpisodeAndLeavesATitlesFactsToTheCard() {
        var episode = BaseItem(id: "e", name: "Low Water", serverID: "s1", type: .episode)
        (episode.seriesName, episode.parentIndexNumber, episode.indexNumber) = ("Night Ferry", 1, 4)
        var movie = BaseItem(id: "m", name: "Night Boat", serverID: "s1", type: .movie)
        movie.productionYear = 2026
        let tiles = [episode, movie].map { HomeTile(item: MergedItem(serverID: "s1", item: $0), landscape: true, servers: [homeServer()]) }
        #expect(tiles[0].menuDetail == tiles[0].detail && !tiles[0].detail.isEmpty)
        #expect(tiles[1].detail == "2026" && tiles[1].menuDetail == nil)
    }
}

@Suite struct HomeSnapshotBuilderTests {
    @Test func anUnreachableServersLastTitlesStayBesideTheNewTitles() throws {
        var builder = HomeSnapshotBuilder()
        let initial = builder.combine([homeAnswer("First"), homeAnswer("Second", server: "s2")],
            servers: ["s1", "s2"], silent: [], previous: nil)
        let first = try #require(initial)
        let combined = builder.combine([homeAnswer("New"), .init(serverID: "s2", outcome: .unreachable)],
            servers: ["s1", "s2"], silent: ["s2"], previous: first)
        let next = try #require(combined)
        #expect(Set(next.recentMovies.map(\.title)) == ["New", "Second"])
        let failed = builder.combine([.init(serverID: "s1", outcome: .unreachable)], servers: ["s1"], silent: ["s1"], previous: next)
        #expect(failed == nil)
    }

    @Test func anEpisodeOnlyLatestResultBecomesItsShowWithTheShowsOwnFacts() async throws {
        let ids = LockedIDs()
        let transport = FakeTransport { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            switch request.url!.path {
            case "/UserViews":
                return (200, Data(#"{"Items":[{"Id":"tv","Name":"TV","ServerId":"x","Type":"CollectionFolder","CollectionType":"tvshows"}],"TotalRecordCount":1}"#.utf8))
            case "/Items/Latest":
                return (200, Data("[\(latestEpisode("e1", show: "t1", added: "01")),\(latestEpisode("e2", show: "t1", added: "05")),\(latestEpisode("e3", show: "t2", added: "03"))]".utf8))
            case "/Items":
                ids.append(query.first { $0.name == "ids" }?.value ?? "")
                return (200, Data(#"{"Items":[\#(series("t1", "Harbour Lights")),\#(series("t2", "Night Ferry"))],"TotalRecordCount":2}"#.utf8))
            default: return (200, Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8))
            }
        }
        let client = JellyfinClient(baseURL: URL(string: "https://s1.example.com")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "t", userID: "alex", transport: transport)
        let results = await HomeSnapshotBuilder.fetch([.init(id: "s1", client: client)])
        var builder = HomeSnapshotBuilder()
        let combined = builder.combine(results, servers: ["s1"], silent: [], previous: nil)
        let home = try #require(combined)
        #expect(ids.values == ["t1,t2"])
        // Two episodes of one show are one tile, newest first by its newest episode.
        #expect(home.recentShows.map(\.title) == ["Harbour Lights", "Night Ferry"])
        #expect(home.recentShows.allSatisfy { $0.representative.type == "Series" })
        #expect(home.recentShows[0].newestAdded == latestDate("05"))
        #expect(home.hero.map(\.title) == ["Harbour Lights", "Night Ferry"])
        #expect(home.hero[0].representative.overview == "About Harbour Lights." && home.hero[0].representative.productionYear == 2019)
        // Its year, not one episode's runtime as if it were the show's length.
        #expect(HomeHero(item: home.hero[0], servers: []).metadata == "2019")
    }

    /// An account outside its hours or away from its home network gets a 403 for everything, and a proxy whose server is off
    /// says 404 or 502: no empty library, which read as "Your server may still be scanning". In trouble (500), what a server
    /// can't send is only missing.
    @Test func aServerThatGivesNothingIsNotAnEmptyLibrary() async throws {
        func outcome(_ status: Int) async throws -> HomeSnapshotBuilder.Outcome {
            let client = JellyfinClient(baseURL: URL(string: "https://s1.example.com")!,
                identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "t", userID: "alex",
                transport: FakeTransport { _ in (status, Data()) })
            return try #require(await HomeSnapshotBuilder.fetch([.init(id: "s1", client: client)]).first).outcome
        }
        guard case .refused = try await outcome(403) else { Issue.record("outside the account's hours"); return }
        for status in [404, 502, 503, 530] {
            guard case .unreachable = try await outcome(status) else { Issue.record("a proxy's \(status)"); return }
        }
        guard case .needsSignIn = try await outcome(401) else { Issue.record("signed out"); return }
        guard case .home = try await outcome(500) else { Issue.record("a server in trouble"); return }
    }

    /// "Mixed Movies and Shows" comes with no type: its owner's Home had neither row, nor a spotlight.
    @Test func aMixedLibraryFeedsBothRows() async throws {
        let showsAnswer = Locked(true)
        let transport = FakeTransport { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func asked(_ name: String) -> String? { query.first { $0.name == name }?.value }
            switch request.url!.path {
            case "/UserViews":
                return (200, Data(#"{"Items":[{"Id":"mixed","Name":"Everything","ServerId":"x","Type":"CollectionFolder"},{"Id":"channel","Name":"Trailers","ServerId":"x","Type":"Channel"}],"TotalRecordCount":2}"#.utf8))
            case "/Items/Latest" where asked("parentId") == "mixed" && asked("includeItemTypes") == "Movie":
                return (200, Data(#"[{"Id":"m1","Name":"The Long Voyage","ServerId":"x","Type":"Movie"}]"#.utf8))
            case "/Items/Latest" where asked("parentId") == "mixed" && asked("includeItemTypes") == "Episode":
                return showsAnswer.value ? (200, Data("[\(latestEpisode("e1", show: "t1", added: "01"))]".utf8)) : (503, Data())
            case "/Items": return (200, Data(#"{"Items":[\#(series("t1", "Harbour Lights"))],"TotalRecordCount":1}"#.utf8))
            case "/Items/Latest": return (400, Data())
            default: return (200, Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8))
            }
        }
        let client = JellyfinClient(baseURL: URL(string: "https://s1.example.com")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "t", userID: "alex", transport: transport)
        var builder = HomeSnapshotBuilder()
        var home: HomeSnapshot?
        // The second time its shows don't answer: they stay, and stay shows.
        for answers in [true, false] {
            showsAnswer.value = answers
            home = builder.combine(await HomeSnapshotBuilder.fetch([.init(id: "s1", client: client)]), servers: ["s1"], silent: [], previous: home)
            #expect(home?.recentMovies.map(\.title) == ["The Long Voyage"] && home?.recentShows.map(\.title) == ["Harbour Lights"])
        }
        #expect(!transport.requests.contains { $0.url?.query()?.contains("parentId=channel") == true })
    }

    @Test func twoEpisodesOfOneShowAreOneShowAddedWhenTheNewestWas() {
        func episode(_ id: String, show: String, added: TimeInterval) -> BaseItem {
            var item = BaseItem(id: id, name: id, serverID: "s1", type: "Episode")
            item.seriesID = show; item.seriesName = "Show \(show)"; item.dateCreated = Date(timeIntervalSince1970: added)
            return item
        }
        var season = BaseItem(id: "season", name: "Season 2", serverID: "s1", type: "Season")
        season.seriesID = "t2"; season.dateCreated = Date(timeIntervalSince1970: 50)
        var show = BaseItem(id: "t1", name: "Harbour Lights", serverID: "s1", type: "Series")
        show.overview = "About Harbour Lights."; show.dateCreated = Date(timeIntervalSince1970: 1)
        let shows = HomeSnapshotBuilder.wholeShows(
            [episode("e1", show: "t1", added: 10), season, episode("e2", show: "t1", added: 30), episode("e3", show: "t3", added: 20)],
            series: [show])
        #expect(shows.map(\.id) == ["t1", "t2", "t3"] && shows.allSatisfy { $0.type == "Series" })
        #expect(shows[0].overview == "About Harbour Lights." && shows[0].dateCreated == Date(timeIntervalSince1970: 30))
        #expect(shows[1].dateCreated == Date(timeIntervalSince1970: 50))
        // Its show not fetched, the episode's own word for it stands in.
        #expect(shows[2].name == "Show t3" && shows[2].dateCreated == Date(timeIntervalSince1970: 20))
        // Its unwatched episode first and then itself, among the watched: it lost its year and description.
        let both = HomeSnapshotBuilder.wholeShows([episode("e1", show: "t1", added: 10), show], series: [])
        #expect(both.map(\.id) == ["t1"] && both[0].overview == show.overview && both[0].dateCreated == Date(timeIntervalSince1970: 10))
    }
}

private final class LockedIDs: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    var values: [String] { lock.withLock { list } }
    func append(_ value: String) { lock.withLock { list.append(value) } }
}
private func latestDate(_ day: String) -> Date? { ISO8601DateFormatter().date(from: "2026-12-\(day)T10:00:00Z") }
private func latestEpisode(_ id: String, show: String, added day: String) -> String {
    #"{"Id":"\#(id)","Name":"\#(id)","ServerId":"x","Type":"Episode","SeriesId":"\#(show)","SeriesName":"\#(show)","DateCreated":"2026-12-\#(day)T10:00:00.0000000Z"}"#
}
private func series(_ id: String, _ name: String) -> String {
    #"{"Id":"\#(id)","Name":"\#(name)","ServerId":"x","Type":"Series","Overview":"About \#(name).","ProductionYear":2019,"RunTimeTicks":30600000000,"BackdropImageTags":["b"],"ProviderIds":{"Tvdb":"\#(id)"}}"#
}
