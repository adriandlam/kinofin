import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

@testable import KinofinUI

private let serverA = Account(
    serverID: "s1", serverName: "home", baseURL: URL(string: "https://a.example.com")!, userID: "u1",
    userName: "alex", primaryImageTag: nil)
private let serverB = Account(
    serverID: "s2", serverName: "edinburgh", baseURL: URL(string: "https://b.example.com")!, userID: "u9",
    userName: "alex", primaryImageTag: nil)

/// Every browse call a server answers on Home, from the fixtures.
private func homeRoutes(_ request: URLRequest) -> (Int, Data) {
    let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
    switch request.url?.path {
    case "/UserViews": return (200, Fixture.data("views.json"))
    case "/UserItems/Resume": return (200, Fixture.data("resume.json"))
    case "/Shows/NextUp": return (200, Fixture.data("nextup.json"))
    case "/Items/Latest":
        let movies = query.contains { $0.name == "parentId" && $0.value == "v1" }
        return (200, movies ? Fixture.data("latest-movies.json") : Data("[]".utf8))
    default: return (404, Data())
    }
}

/// A library as the app makes one: `AppModel.enterLibrary` passes its own requests model and accounts, and a test
/// that passes neither gets one of each over the same store and transport.
@MainActor func makeLibrary(
    accounts: AccountStore, identity: ClientIdentity, transport: any HTTPTransport, cache: HomeCache,
    imageCache: DiskImageCache, imageTransport: (any HTTPTransport)? = nil, traktApp: TraktApp? = nil, seerr: SeerrModel? = nil,
    session: SignedInAccounts? = nil
) -> LibraryModel {
    LibraryModel(
        accounts: accounts, identity: identity, transport: transport, cache: cache, imageCache: imageCache,
        imageTransport: imageTransport, traktApp: traktApp, seerr: seerr ?? SeerrModel(accounts: accounts, transport: transport),
        session: session ?? SignedInAccounts(
            accounts: accounts, identity: identity, transport: transport, discover: nil, sleep: { try? await Task.sleep(for: $0) }))
}

@MainActor private func library(
    _ transport: any HTTPTransport, folder: URL, accounts: [Account] = [serverA, serverB]
) async -> LibraryModel {
    let store = AccountStore(
        file: folder.appending(path: "accounts.json"),
        credentials: CredentialStore(keychain: FakeKeychain(), service: "t"))
    for account in accounts { await store.add(account, token: "T-\(account.serverID)") }
    return makeLibrary(
        accounts: store, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), transport: transport,
        cache: HomeCache(file: folder.appending(path: "home.json")),
        imageCache: DiskImageCache(directory: folder.appending(path: "images")))
}

@MainActor @Test func homeMergesServers() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = await library(FakeTransport { homeRoutes($0) }, folder: folder)
    await model.refreshHome()
    let movies = try #require(model.home?.recentMovies)
    #expect(movies.count == 1 && movies[0].copies.map(\.serverID) == ["s1", "s2"])
    #expect(model.home?.continueWatching.map(\.title) == ["The Long Voyage", "Quiet Harbour", "The Second Tide"])
    #expect(model.home?.hero.map(\.title) == ["The Long Voyage"])
    #expect(!model.homeModel.isRefreshing && model.unreachable.isEmpty && model.needsSignIn.isEmpty)
}

/// A server that has never answered is down from the first Home it misses, as on the iPhone.
@MainActor @Test func oneServerDown() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = FakeTransport { request in
        if request.url?.host() == "b.example.com" { throw JellyfinError.unreachable }
        return homeRoutes(request)
    }
    let model = await library(transport, folder: folder)
    await model.refreshHome()
    #expect(model.unreachable == [serverB] && model.failingIDs == ["s2"] && model.needsSignIn.isEmpty)
    #expect(model.homeModel.awayNote(["s2"]) == "Can’t reach edinburgh")
    #expect(model.home?.recentMovies.first?.copies.map(\.serverID) == ["s1"])
    #expect(!model.homeModel.isRefreshing && !model.homeModel.allServersDown)
}

/// A server that stops answering is marked down by `ServerHealth`'s own check of it, which the Home that missed it
/// starts: not by a second Home 30 s later. The check that finds it back asks Home again.
@MainActor @Test func aServerThatStopsAnsweringIsMarkedDownByItsCheck() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let down = Flag()
    let transport = FakeTransport { request in
        let away = request.url?.host() == "b.example.com"
        if down.on, away { throw JellyfinError.unreachable }
        guard request.url?.path == "/System/Info/Public" else { return homeRoutes(request) }
        return (200, try JSONEncoder().encode(PublicSystemInfo(id: away ? "s2" : "s1", serverName: "Home", version: "12")))
    }
    let model = await library(transport, folder: folder)
    // The window in front: the servers are checked as they are learned.
    model.health.setForeground(true)
    defer { model.health.setForeground(false) }
    await model.refreshHome()
    await model.health.check()
    #expect(model.unreachable.isEmpty && model.health.lastReached.count == 2)

    down.on = true
    var asked = transport.requests.count
    await model.refreshHome()
    await model.health.check()
    #expect(model.unreachable == [serverB] && model.unreachableIDs == ["s2"] && !model.homeModel.allServersDown)
    #expect(transport.requests.dropFirst(asked).contains { $0.url?.host() == "b.example.com" && $0.url?.path == "/System/Info/Public" })

    down.on = false
    asked = transport.requests.count
    await model.health.check()
    #expect(model.unreachable.isEmpty)
    #expect(transport.requests.dropFirst(asked).contains { $0.url?.host() == "b.example.com" && $0.url?.path == "/UserViews" })
}

/// Every server down: Home says so instead of showing an old page as if it were current.
@MainActor @Test func allDownHome() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = await library(FakeTransport { _ in throw JellyfinError.unreachable }, folder: folder)
    await model.refreshHome()
    #expect(model.homeModel.allServersDown)
}

final class TestClock: @unchecked Sendable {
    var date = Date(timeIntervalSince1970: 1_796_000_000)
}

@MainActor @Test func revokedToken() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = FakeTransport { request in
        request.url?.host() == "b.example.com" ? (401, Data()) : homeRoutes(request)
    }
    let model = await library(transport, folder: folder)
    await model.refreshHome()
    #expect(model.needsSignIn == [serverB] && model.unreachable.isEmpty)
    #expect(model.home?.recentMovies.first?.copies.map(\.serverID) == ["s1"])
}

/// After a password change every Play said no copy could be played on this Mac.
@MainActor @Test func aRefusedPlayNamesTheServerToSignInTo() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = await library(FakeTransport { _ in (401, Data()) }, folder: folder, accounts: [serverA])
    await model.refreshHome()
    #expect(model.homeModel.allSignedOut)
    await model.play(MergedItem(serverID: "s1", item: BaseItem(id: "m1", name: "The Long Voyage", serverID: "s1", type: "Movie")))
    #expect(model.cards.cards.map(\.detail) == ["You’re signed out of home. Sign in again in Settings › Servers."])
}

@MainActor @Test func homeFromCacheFirst() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let movie = BaseItem(id: "m1", name: "The Long Voyage", serverID: "s1", type: "Movie")
    let saved = HomeSnapshot(
        hero: [], continueWatching: [], nextUp: [],
        recentMovies: [MergedItem(id: "tmdb:1", copies: [ItemCopy(serverID: "s1", item: movie)])], recentShows: [],
        savedAt: Date(timeIntervalSince1970: 1_796_000_000))
    HomeCache(file: folder.appending(path: "home.json")).save(saved)
    // Nothing ever answers: the saved Home is all there is.
    let model = await library(FakeTransport { _ in throw JellyfinError.unreachable }, folder: folder)
    #expect(model.home == saved)
    await model.refreshHome()
    #expect(model.home == saved && model.failingIDs.count == 2)
}

@Test func heroFallsBackToTitle() {
    var item = BaseItem(id: "m1", name: "The Long Voyage", serverID: "s1", type: "Movie")
    let bare = ItemCopy(serverID: "s0", item: item)
    #expect(HeroContent.for(MergedItem(bare)) == .title("The Long Voyage"))
    item.imageTags = ["Logo": "lt"]
    #expect(HeroContent.for(MergedItem(id: "m1", copies: [bare, ItemCopy(serverID: "s1", item: item)])) == .logo(ImageRef(serverID: "s1", itemID: "m1", kind: .logo, tag: "lt", maxWidth: 720)))
}

@Test func timeLeftText() {
    let minute: Int64 = 600_000_000
    // The owner's format: no space between a number and its unit.
    #expect(HomeWords.timeLeft(ticks: 41 * minute) == "41 min left")
    #expect(HomeWords.timeLeft(ticks: 72 * minute) == "1 hr 12 min left")
    #expect(HomeWords.timeLeft(ticks: 120 * minute) == "2 hr left")
    #expect(HomeWords.timeLeft(ticks: 20 * 10_000_000) == "1 min left")
    #expect(EpisodeLabels.runtime(ticks: 135 * minute) == "2 hr 15 min")
    #expect(EpisodeLabels.runtime(ticks: 50 * minute) == "50 min")
    #expect(EpisodeLabels.runtime(ticks: 120 * minute) == "2 hr")
}

/// Away from home the LAN address is silent: the server's other address answers, and becomes the one in use.
@MainActor @Test func raceUsesAnsweringAddress() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = FakeTransport { request in
        if request.url?.host() == "192.168.1.20" { throw JellyfinError.unreachable }
        if request.url?.path == "/System/Info/Public" { return (200, Fixture.data("public-info.json")) }
        return homeRoutes(request)
    }
    var home = serverA
    home.baseURL = URL(string: "http://192.168.1.20:8096")!
    home.addresses = [home.baseURL, URL(string: "https://a.example.com")!]
    let model = await library(transport, folder: folder, accounts: [home])
    await model.refreshHome()
    #expect(model.unreachable.isEmpty && model.home?.recentMovies.count == 1)
    #expect(model.client(for: "s1")?.baseURL.host() == "a.example.com")
    #expect(await model.store.accounts().first?.baseURL.host() == "a.example.com")
    let tokenSentTo = Set(transport.requests.filter { $0.value(forHTTPHeaderField: "Authorization")?.contains("Token=") == true }.compactMap { $0.url?.host() })
    #expect(tokenSentTo == ["a.example.com"])
}

/// The window opens on what this Mac holds while its server is still being asked who it is, and says nothing is away.
/// What is played or opened in that moment waits for the server rather than find nothing.
@MainActor @Test func theWindowOpensBeforeItsServerAnswers() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let gate = GatedTransport(FakeTransport { request in
        request.url?.path == "/System/Info/Public" ? (200, Fixture.data("public-info.json")) : try homeServer.handle(request)
    })
    gate.hold { $0.url?.path == "/System/Info/Public" }
    let app = makeApp(gate, folder: folder)
    var home = serverA
    home.baseURL = URL(string: "http://192.168.1.20:8096")!
    home.addresses = [home.baseURL]
    await app.accounts.add(home, token: "T-s1")
    let start = Task { await app.start() }
    await waitUntil { app.phase == .library }
    let library = try #require(app.library)
    #expect(library.failingIDs == ["s1"] && library.unreachable.isEmpty && !library.homeModel.allServersDown)

    let movie = MergedItem(serverID: "s1", item: BaseItem(id: "m1", name: "The Long Voyage", serverID: "s1", type: "Movie"))
    let page = library.detail(MergedItem(serverID: "s1", item: BaseItem(id: "t1", name: "Harbour Lights", serverID: "s1", type: "Series")))
    let (movies, opened) = (library.grid(.movies), Task { await page.load() })
    let (play, grid, refresh) = (Task { await library.play(movie) }, Task { await library.load(movies) }, Task { await library.refreshHome() })
    await gate.untilHeld()
    gate.open()
    for work in [start, play, grid, opened, refresh] { await work.value }
    #expect(library.playing?.copy.serverID == "s1" && library.cards.cards.isEmpty)
    #expect(!movies.all.isEmpty && !page.episodes.isEmpty)
    #expect(library.failingIDs.isEmpty && library.home?.recentMovies.isEmpty == false)
}

/// A favourite goes to every server that has the title, not just the one it was clicked from.
@MainActor @Test func favoriteGoesToEveryCopy() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = FakeTransport { homeRoutes($0) }
    let model = await library(transport, folder: folder)
    await model.refreshHome()
    let movie = try #require(model.home?.recentMovies.first)
    #expect(movie.copies.count == 2)
    await model.setFavorite(movie, true)
    let posts = transport.requests.filter { $0.httpMethod == "POST" && $0.url?.path.hasPrefix("/UserFavoriteItems/") == true }
    #expect(Set(posts.compactMap { $0.url?.host() }) == ["a.example.com", "b.example.com"])
}

/// Home's fixture server, and a second one that is off or whose disks are asleep.
private struct SecondServerAsleep: HTTPTransport {
    let asleep = SilentTransport()
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        request.url?.host() == "b.example.com" ? try await asleep.send(request) : try await homeServer.send(request)
    }
}

/// A server that doesn't answer held up Play for ten seconds, whatever was clicked: a film, a show, a page still on its
/// way. Its requests are called off, and the good server's copy plays.
@MainActor @Test func playGoesOnWithoutAServerThatDoesNotAnswer() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = SecondServerAsleep()
    let model = await library(transport, folder: folder)
    await model.loadAccounts()
    var calledOff = 0
    for (id, onItsPage) in [("m1", false), ("t1", false), ("m3", true)] {
        let title = MergedItem(id: id, copies: [ItemCopy(serverID: "s1", item: fullItem(id))])
        if onItsPage { await model.detail(title).play() } else { await model.play(title) }
        #expect(model.playing?.copy.serverID == "s1", "\(id)")
        #expect(transport.asleep.calledOff > calledOff, "\(id) waited for the other server")
        calledOff = transport.asleep.calledOff
        model.playing = nil
    }
}

/// A film half watched on the server that is off resumes where its tile says, from the copy that plays.
@MainActor @Test func playResumesWhereAServerThatDoesNotAnswerLeftIt() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = await library(SecondServerAsleep(), folder: folder)
    await model.loadAccounts()
    var left = fullItem("m3")
    left.userData = UserData(playbackPositionTicks: 36_000_000_000, lastPlayedDate: .now)
    await model.play(MergedItem(id: "m3", copies: [ItemCopy(serverID: "s1", item: fullItem("m3")), ItemCopy(serverID: "s2", item: left)]))
    #expect(model.playing?.copy.serverID == "s1" && model.playing?.start == .resume(36_000_000_000))
}

/// A server that goes down keeps the titles it last showed, so a title held on both still names its copy there, and a
/// change made now waits for it instead of being lost.
@MainActor @Test func downServerKeepsItsTitles() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let down = Flag()
    let transport = FakeTransport { request in
        if down.on, request.url?.host() == "b.example.com" { throw JellyfinError.unreachable }
        if request.url?.path().hasPrefix("/UserFavoriteItems/") == true { return (200, try JSONEncoder().encode(UserData(isFavorite: true))) }
        return homeRoutes(request)
    }
    let model = await library(transport, folder: folder)
    await model.refreshHome()
    down.on = true
    await model.refreshHome()
    #expect(model.unreachable == [serverB])
    let movie = try #require(model.home?.recentMovies.first)
    #expect(movie.copies.map(\.serverID) == ["s1", "s2"])
    // Its page keeps the down copy too, so the change reaches the queue from there as well.
    let page = model.detail(movie)
    await page.load()
    #expect(page.merged.copies.map(\.serverID) == ["s1", "s2"])
    await model.setFavorite(movie, true)
    #expect(model.waiting.map(\.serverID) == ["s2"])
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var on: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// Continue Watching and Next Up are one row (owner, 2026-12-05: "the same"): what's under way, then each other
/// show's next episode. Jellyfin's Next Up also lists an episode already under way, and a show already in the row by
/// its started episode doesn't come twice, whichever server spells it.
@Test func upNextIsOneRow() {
    func episode(_ id: String, _ show: String, server: String = "s1") -> MergedItem {
        var item = BaseItem(id: id, name: id, serverID: server, type: "Episode")
        item.seriesName = show
        return MergedItem(id: id, copies: [ItemCopy(serverID: server, item: item)])
    }
    let film = MergedItem(id: "m1", copies: [ItemCopy(serverID: "s1", item: BaseItem(id: "m1", name: "Film", serverID: "s1", type: "Movie"))])
    let started = episode("e5", "Harbour Lights")
    let row = HomeSnapshotBuilder.upNext(
        resume: [started, film],
        next: [episode("e5", "Harbour Lights"), episode("x9", "harbour lights", server: "s2"), episode("t1", "Tidewater")])
    #expect(row.map(\.id) == ["e5", "m1", "t1"])
}

/// Watched part way with its server away: Home shows where it got to at once, and the server is told when it's back.
/// Finished, the other servers' copies are marked watched too.
@MainActor @Test func waitingPositionShowsThenSends() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let down = Flag()
    let transport = FakeTransport { request in
        if down.on, request.url?.host() == "b.example.com" { throw JellyfinError.unreachable }
        if request.url?.path.hasSuffix("/UserData") == true {
            return (200, Data(#"{"PlaybackPositionTicks":0,"Played":false,"IsFavorite":false}"#.utf8))
        }
        if request.url?.path.hasPrefix("/UserPlayedItems/") == true { return (200, Data("{}".utf8)) }
        return homeRoutes(request)
    }
    let model = await library(transport, folder: folder)
    let clock = TestClock()
    model.now = { clock.date }
    await model.refreshHome()
    let movie = try #require(model.home?.recentMovies.first)
    let (here, there) = (try #require(movie.copies.first { $0.serverID == "s1" }), try #require(movie.copies.first { $0.serverID == "s2" }))
    func playable(_ copy: ItemCopy) -> PlayableCopy {
        PlayableCopy(serverID: copy.serverID, serverName: copy.serverID, itemID: copy.item.id, source: MediaSource(id: copy.item.id, container: "mkv"))
    }
    down.on = true
    let at = Date(timeIntervalSince1970: 2_000_000_000)
    let tick: Int64 = 10_000_000
    await model.reportWaits(.progress(ticks: 900 * tick, at: at, finished: false), item: there.item, copy: playable(there), copies: [playable(here), playable(there)], servers: model.detailServers)
    #expect(model.home?.recentMovies.first?.resumeTicks == 900 * tick)
    #expect(!transport.requests.contains { $0.url?.path.hasPrefix("/UserPlayedItems/") == true })
    // Home asked again with the server still away, and the title's page: both keep showing where it got to.
    await model.refreshHome()
    #expect(model.home?.recentMovies.first?.resumeTicks == 900 * tick)
    let page = model.detail(movie)
    await page.load()
    #expect(page.merged.resumeTicks == 900 * tick && page.moviePlayTitle == "Resume")
    // Finished: the copy on the server that answers is marked now.
    await model.reportWaits(.progress(ticks: 0, at: at, finished: true), item: there.item, copy: playable(there), copies: [playable(here), playable(there)], servers: model.detailServers)
    #expect(model.home?.recentMovies.first?.isPlayed == true)
    let marked = transport.requests.filter { $0.httpMethod == "POST" && $0.url?.path.hasPrefix("/UserPlayedItems/") == true }
    #expect(marked.map { $0.url?.host() } == ["a.example.com"] && marked.first?.url?.path == "/UserPlayedItems/\(here.item.id)")
    #expect(model.waiting == [StateChange(kind: .progress(ticks: 0, at: at, finished: true), itemID: there.item.id, serverID: "s2")])
    // Back: asked what it holds, then told.
    down.on = false
    await model.refreshHome()
    let sent = transport.requests.filter { $0.url?.host() == "b.example.com" && $0.url?.path == "/UserItems/\(there.item.id)/UserData" }
    #expect(sent.map(\.httpMethod) == ["GET", "POST"])
    #expect(model.waiting.isEmpty)
}
