import Foundation
@testable import KinofinModels
import KinofinKit
import KinofinTestSupport
import Synchronization
import Testing

@MainActor private func setUp(
    _ world: TraktTestServer, folder: URL, transport: (any HTTPTransport)? = nil
) throws -> (TraktModel, Saved, Preferences) {
    let transport = transport ?? FakeTransport(world.handle)
    let servers = [testTraktHome, testTraktEdinburgh].map { account in
        SignedInServer(id: account.serverID, name: account.serverName, client: JellyfinClient(
            baseURL: account.baseURL, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"),
            token: "T-\(account.serverID)", userID: account.userID, transport: transport))
    }
    let defaults = try #require(testDefaults(suiteName: "kinofin-tests-\(UUID())"))
    let saved = Saved(nil)
    let trakt = TraktModel(app: testTraktApp, secret: { saved.value }, setSecret: { saved.value = $0 },
        transport: transport, servers: { servers }, defaults: defaults, queueFolder: folder)
    return (trakt, saved, Preferences(defaults: defaults))
}

@MainActor @Suite struct TraktModelTests {
    private let app = TraktApp(clientID: "client", redirectURI: "kinofin://trakt")

    private func model(stored: String?, answer: @escaping @Sendable (URLRequest) throws -> (Int, Data)) -> (TraktModel, Saved) {
        let saved = Saved(stored)
        let defaults = testDefaults(suiteName: "trakt-\(UUID().uuidString)")!
        return (TraktModel(app: app, secret: { saved.value }, setSecret: { saved.value = $0 }, transport: FakeTransport(answer),
            servers: { [] }, defaults: defaults, queueFolder: URL.temporaryDirectory.appending(path: "trakt-\(UUID())")), saved)
    }

    private var storedToken: String {
        String(data: try! JSONEncoder().encode(TraktToken(accessToken: "a", refreshToken: "r", expiresAt: .distantFuture, username: "alex")), encoding: .utf8)!
    }

    @Test func theSavedSignInIsReadAndSigningOutForgetsIt() async {
        let (trakt, saved) = model(stored: storedToken) { _ in (200, Data("[]".utf8)) }
        #expect(trakt.state == .signedOut)
        await trakt.load()
        #expect(trakt.state == .signedIn(username: "alex"))
        await trakt.signOut()
        #expect(trakt.state == .signedOut && saved.value == nil)
    }

    @Test func traktListsAndPinsFollowSignInAndForgetTheirContentsOnSignOut() async {
        let (trakt, _) = model(stored: storedToken) { request in
            switch request.url?.path {
            case "/users/me/lists": (200, Fixture.data("trakt-lists.json"))
            case "/users/me/lists/101/items/movie,show": (200, Fixture.data("trakt-list-items.json"))
            case "/users/me/lists/102/items/movie,show": (200, Data("[]".utf8))
            default: (200, Data("[]".utf8))
            }
        }
        #expect(trakt.listPins.isEmpty)
        await trakt.load()
        await trakt.refresh()
        #expect(trakt.listPins.map(\.id) == [.traktList(101), .traktList(102)])
        await trakt.loadList(101)
        await trakt.loadList(102)
        #expect(trakt.listItems[101]?.map(\.title) == ["The Long Voyage", "Harbour Lights"])
        #expect(trakt.listItems[102]?.isEmpty == true)
        await trakt.signOut()
        #expect(trakt.lists == nil && trakt.listPins.isEmpty && trakt.listItems.isEmpty && trakt.failedLists.isEmpty)
    }

    @Test func traktListErrorsAreDistinctFromEmptyLists() async {
        let (trakt, _) = model(stored: storedToken) { request in
            switch request.url?.path {
            case "/users/me/lists": (200, Fixture.data("trakt-lists.json"))
            case "/users/me/lists/101/items/movie,show": (500, Data())
            default: (200, Data("[]".utf8))
            }
        }
        await trakt.load()
        await trakt.refreshLists()
        await trakt.loadList(101)
        #expect(trakt.failedLists == [101] && trakt.listItems[101] == nil)
        await trakt.loadList(102)
        #expect(trakt.failedLists == [101] && trakt.listItems[102] == [])
    }

    @Test func aRatingTraktRefusesIsPutBack() async {
        let (trakt, _) = model(stored: storedToken) { _ in (500, Data()) }
        await trakt.load()
        var item = BaseItem(id: "m", name: "The Long Voyage", serverID: "s1", type: "Movie")
        item.providerIDs = ["Tmdb": "42"]
        let movie = MergedItem(id: "m", copies: [ItemCopy(serverID: "s1", item: item)])
        #expect(trakt.canRate(movie))
        #expect(await trakt.rate(movie, 8) == .refused)
        #expect(trakt.rating(movie) == nil)
        let episode = MergedItem(id: "e", copies: [ItemCopy(serverID: "s1", item: BaseItem(id: "e", name: "E", serverID: "s1", type: "Episode"))])
        #expect(!trakt.canRate(episode))
    }
}

@MainActor private final class Saved {
    var value: String?
    init(_ value: String?) { self.value = value }
}

/// A state that isn't ours is a page someone else started: refused, and nothing is kept.
@MainActor @Test func signInRefusesAForeignState() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (trakt, _, _) = try setUp(TraktTestServer(), folder: folder)
    let message = await trakt.signIn { _, _ in URL(string: "kinofin://trakt?code=C1&state=other")! }
    #expect(message == "Trakt didn’t sign you in. During the beta, only invited people can sign in to Trakt." && !trakt.signedIn)
}

/// A movie by its IDs, an episode by its show's (fetched once from its server) and its number; in order.
@MainActor @Test func scrobblesInOrder() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    let sent = Mutex<[String]>([])
    let transport = FakeTransport { request in
        if request.url?.path.hasPrefix("/scrobble") == true {
            let body = String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
            sent.withLock { $0.append("\(request.url!.lastPathComponent) \(body)") }
        }
        return try world.handle(request)
    }
    let (trakt, _, _) = try setUp(world, folder: folder, transport: transport)
    _ = await trakt.signIn(authenticate: approveTraktSignIn)
    let movie = traktTestItem("m1", "The Long Voyage", "Movie", server: "s2", ids: ["Tmdb": "1001"])
    var episode = BaseItem(id: "e1", name: "Fog Bank", serverID: "s1", type: "Episode")
    (episode.seriesID, episode.parentIndexNumber, episode.indexNumber) = ("t1", 4, 3)
    let scrobbleMovie = trakt.scrobbler(for: movie, serverID: "s2", userID: testTraktEdinburgh.userID)
    scrobbleMovie(.start, 0)
    scrobbleMovie(.pause, 40)
    trakt.scrobbler(for: episode, serverID: "s1", userID: testTraktHome.userID)(.stop, 95.5)
    await waitUntil { sent.withLock { $0.count } == 3 }
    let log = sent.withLock { $0 }
    #expect(log.map { $0.split(separator: " ")[0] } == ["start", "pause", "stop"])
    #expect(log[0].contains(#""tmdb":1001"#) && log[1].contains(#""progress":40"#))
    #expect(log[2].contains(#""tvdb":2001"#) && log[2].contains(#""season":4"#) && log[2].contains(#""number":3"#))
}

/// Offline: a finished title's stop waits (on disk) and goes with the next call; a start or pause is dropped.
@MainActor @Test func aWatchedStopWaitsForTrakt() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    let (trakt, _, _) = try setUp(world, folder: folder)
    _ = await trakt.signIn(authenticate: approveTraktSignIn)
    let movie = traktTestItem("m1", "The Long Voyage", "Movie", server: "s2", ids: ["Tmdb": "1001"])
    world.traktDown.withLock { $0 = true }
    let scrobble = trakt.scrobbler(for: movie, serverID: "s2", userID: testTraktEdinburgh.userID)
    scrobble(.start, 85)
    scrobble(.stop, 30)
    scrobble(.stop, 80)
    await waitUntil { !trakt.pending.isEmpty }
    #expect(trakt.pending.map(\.progress) == [80])
    let key = Data("traktfan".utf8).base64EncodedString()
    #expect(JSONFile<[TraktScrobble]>(folder.appending(path: "trakt-stops-\(key).json")).load()?.count == 1)
    world.traktDown.withLock { $0 = false }
    await trakt.refresh()
    #expect(trakt.pending.isEmpty)
}

@MainActor @Test func serverPluginChecksAreSavedForEachAccount() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    let (trakt, _, prefs) = try setUp(world, folder: folder)
    _ = await trakt.signIn(authenticate: approveTraktSignIn)
    let unknown = try #require(prefs.traktPluginCheck(serverID: testTraktHome.serverID, userID: testTraktHome.userID))
    #expect(unknown.linked == nil)

    world.plugin.withLock { $0 = 200 }
    await trakt.refreshPluginChecks()
    #expect(prefs.traktPluginCheck(serverID: testTraktHome.serverID, userID: testTraktHome.userID)?.linked == true)
    #expect(prefs.traktPluginCheck(serverID: testTraktEdinburgh.serverID, userID: testTraktEdinburgh.userID)?.linked == false)
}

/// A token in its last hour is refreshed first; a refused refresh signs out. A 403 isn't Trakt's word on the sign-in: a
/// network it doesn't serve (a VPN, an office) gets one from Cloudflare.
@MainActor @Test func tokenRefreshesBeforeItRunsOut() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    let (trakt, _, _) = try setUp(world, folder: folder)
    _ = await trakt.signIn(authenticate: approveTraktSignIn)
    trakt.now = { Date(timeIntervalSince1970: 4_000_604_800 - 600) }
    world.trakt.withLock { $0["/oauth/token"] = (200, #"{"access_token":"A2","refresh_token":"R2","expires_in":604800,"created_at":4000604000}"#) }
    await trakt.refresh()
    #expect(trakt.token?.accessToken == "A2" && trakt.token?.username == "traktfan")
    trakt.now = { Date(timeIntervalSince1970: 4_001_208_000) }
    world.trakt.withLock { $0["/oauth/token"] = (403, "<html>Sorry, you have been blocked</html>") }
    await trakt.refresh()
    #expect(trakt.signedIn)
    world.trakt.withLock { $0["/oauth/token"] = (401, "") }
    await trakt.refresh()
    #expect(!trakt.signedIn)
}

/// Trakt's tokens last a day: one fresh from sign-in is used as it is, not traded for a new pair on every call.
@MainActor @Test func aDayLongTokenIsNotRefreshedOnEveryCall() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    let (trakt, _, _) = try setUp(world, folder: folder)
    world.trakt.withLock { $0["/oauth/token"] = (200, #"{"access_token":"A","refresh_token":"R","expires_in":86400,"created_at":4000000000}"#) }
    trakt.now = { Date(timeIntervalSince1970: 4_000_000_060) }
    _ = await trakt.signIn(authenticate: approveTraktSignIn)
    world.trakt.withLock { $0["/oauth/token"] = (200, #"{"access_token":"A2","refresh_token":"R2","expires_in":86400,"created_at":4000000060}"#) }
    await trakt.refresh()
    #expect(trakt.token?.accessToken == "A")
}

/// Signed out while a token refresh is on its way: the refresh that lands doesn't sign back in.
@MainActor @Test func signOutDuringARefreshStaysSignedOut() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    let asked = Mutex(false)
    let transport = FakeTransport { request in
        if request.url?.path == "/oauth/token", world.trakt.withLock({ $0["/oauth/token"] }) != nil {
            asked.withLock { $0 = true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return try world.handle(request)
    }
    let (trakt, saved, _) = try setUp(world, folder: folder, transport: transport)
    _ = await trakt.signIn(authenticate: approveTraktSignIn)
    trakt.now = { Date(timeIntervalSince1970: 4_000_604_800 - 60) }
    world.trakt.withLock { $0["/oauth/token"] = (200, #"{"access_token":"A2","refresh_token":"R2","expires_in":604800,"created_at":4000604000}"#) }
    let refreshing = Task { await trakt.refresh() }
    await waitUntil { asked.withLock { $0 } }
    await trakt.signOut()
    await refreshing.value
    #expect(!trakt.signedIn)
    #expect(saved.value == nil)
}

/// Signed out while a waiting stop is being sent: the queue it empties isn't emptied twice (that trapped).
@MainActor @Test func signOutWhileTheQueueFlushes() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    let sending = Mutex(false)
    let transport = FakeTransport { request in
        if request.url?.path == "/scrobble/stop", !world.traktDown.withLock({ $0 }) {
            sending.withLock { $0 = true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return try world.handle(request)
    }
    let (trakt, _, _) = try setUp(world, folder: folder, transport: transport)
    _ = await trakt.signIn(authenticate: approveTraktSignIn)
    world.traktDown.withLock { $0 = true }
    let movie = traktTestItem("m1", "The Long Voyage", "Movie", server: "s2", ids: ["Tmdb": "1001"])
    trakt.scrobbler(for: movie, serverID: "s2", userID: testTraktEdinburgh.userID)(.stop, 92)
    await waitUntil { !trakt.pending.isEmpty }
    world.traktDown.withLock { $0 = false }
    let flushing = Task { await trakt.refresh() }
    await waitUntil { sending.withLock { $0 } }
    await trakt.signOut()
    await flushing.value
    #expect(trakt.pending.isEmpty)
}


@MainActor @Test func expiredTokenQueuesAStopOnlyForItsAccount() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    let (trakt, saved, _) = try setUp(world, folder: folder)
    #expect(await trakt.signIn(authenticate: approveTraktSignIn) == nil)
    let firstSignIn = saved.value
    trakt.now = { Date(timeIntervalSince1970: 4_000_700_000) }
    world.traktDown.withLock { $0 = true }
    let movie = traktTestItem("m1", "Movie", "Movie", server: "s2", ids: ["Tmdb": "1001"])
    trakt.scrobbler(for: movie, serverID: "s2", userID: nil, offline: true)(.stop, 80)
    await waitUntil { trakt.pending.count == 1 }

    let (other, otherSaved, _) = try setUp(world, folder: folder)
    let otherToken = TraktToken(accessToken: "B", refreshToken: "R2", expiresAt: .distantFuture, username: "someone-else")
    otherSaved.value = String(decoding: try JSONEncoder().encode(otherToken), as: UTF8.self)
    await other.start()
    #expect(other.pending.isEmpty)

    let (again, againSaved, _) = try setUp(world, folder: folder)
    againSaved.value = firstSignIn
    await again.load()
    #expect(again.pending.map(\.progress) == [80])
    world.traktDown.withLock { $0 = false }
    await again.start()
    #expect(again.pending.isEmpty)
}

@MainActor @Test(arguments: [false, true])
func adoptsLegacyQueueOnlyAfterSignIn(savedSignIn: Bool) async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appending(path: "trakt-queue.json")
    let first = TraktScrobble(action: .stop, target: .movie(TraktIDs(tmdb: 11)), progress: 80)
    let second = TraktScrobble(action: .stop, target: .movie(TraktIDs(tmdb: 22)), progress: 95)
    let current = JSONFile<[TraktScrobble]>(folder.appending(path: "trakt-stops-\(Data("traktfan".utf8).base64EncodedString()).json"))
    try #require(current.save([first]))
    try #require(JSONFile<[TraktScrobble]>(url).save([second]))

    let world = TraktTestServer()
    world.trakt.withLock { $0["/scrobble/stop"] = (503, "") }
    let (trakt, saved, _) = try setUp(world, folder: folder)
    if savedSignIn {
        let token = TraktToken(accessToken: "A", refreshToken: "R", expiresAt: .distantFuture, username: "traktfan")
        saved.value = String(decoding: try JSONEncoder().encode(token), as: UTF8.self)
        await trakt.start()
    } else {
        await trakt.start()
        #expect(trakt.pending.isEmpty && FileManager.default.fileExists(atPath: url.path))
        #expect(await trakt.signIn(authenticate: approveTraktSignIn) == nil)
    }
    #expect(trakt.pending == [first, second] && current.load() == [first, second])
    #expect(!FileManager.default.fileExists(atPath: url.path))
    let (again, againSaved, _) = try setUp(world, folder: folder)
    againSaved.value = saved.value
    await again.load()
    #expect(again.pending == [first, second])
}

@MainActor @Test(arguments: [false, true], [false, true])
func failedChangeRestoresOnlyItsOwnTitle(rating: Bool, switchAccount: Bool) async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    let transport = FakeTransport(world.handle)
    let path = rating ? "/sync/ratings/remove" : "/sync/watchlist/remove"
    let paused = PausedTransport(base: transport, path: path, method: "POST")
    let (trakt, _, _) = try setUp(world, folder: folder, transport: paused)
    #expect(await trakt.signIn(authenticate: approveTraktSignIn) == nil)
    let original = try #require(trakt.watchlist)
    let show = original[1]
    let movie = original[0]
    let changing = Task {
        if rating { await trakt.rate(show, nil) } else { await trakt.setWatchlist(show, false) }
    }
    await paused.waitForRequest()
    if rating {
        #expect(trakt.rating(show) == nil)
        #expect(await trakt.rate(movie, 8) == nil)
    } else {
        #expect(trakt.onWatchlist(show) == false)
        #expect(await trakt.setWatchlist(movie, false) == nil)
    }
    if switchAccount {
        await trakt.signOut()
        world.trakt.withLock {
            $0["/users/settings"] = (200, #"{"user":{"username":"another"}}"#)
            $0["/sync/watchlist"] = (200, "[]")
            $0["/sync/ratings/shows"] = (200, "[]")
        }
        #expect(await trakt.signIn(authenticate: approveTraktSignIn) == nil)
    }
    world.trakt.withLock { $0[path] = (500, "") }
    await paused.resume()
    #expect(await changing.value == (switchAccount ? .signedOut : .refused))
    if rating {
        #expect(trakt.rating(show) == (switchAccount ? nil : 9))
        #expect(trakt.rating(movie) == (switchAccount ? nil : 8))
    } else {
        #expect(trakt.onWatchlist(show) == !switchAccount)
        #expect(trakt.onWatchlist(movie) == false)
    }
}

@MainActor @Test func automaticSyncUsesSuccessfulWatchlistAndExplicitSyncAlwaysRuns() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    let transport = FakeTransport(world.handle)
    let (trakt, saved, _) = try setUp(world, folder: folder, transport: transport)
    let epoch = Date(timeIntervalSince1970: 4_000_000_000)
    let token = TraktToken(accessToken: "A", refreshToken: "R", expiresAt: .distantFuture, username: "traktfan")
    saved.value = String(decoding: try JSONEncoder().encode(token), as: UTF8.self)
    func count() -> Int { transport.requests.count { $0.url?.path == "/sync/watchlist" } }
    trakt.now = { epoch }
    await trakt.start()
    #expect(count() == 1)
    trakt.now = { epoch.addingTimeInterval(299) }
    await trakt.start()
    #expect(count() == 1)
    await trakt.refresh()
    #expect(count() == 2)
    trakt.now = { epoch.addingTimeInterval(599) }
    world.trakt.withLock { $0["/sync/watchlist"] = (503, "") }
    await trakt.start()
    #expect(count() == 3 && trakt.watchlistFailed)
    world.trakt.withLock { $0["/sync/watchlist"] = nil }
    await trakt.start()
    #expect(count() == 4 && !trakt.watchlistFailed)
    await trakt.signOut()
    #expect(await trakt.signIn(authenticate: approveTraktSignIn) == nil)
    #expect(count() == 5)
}

@MainActor @Test func libraryMatchRejectsSkippedCancelledAndStaleSearches() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (trakt, _, _) = try setUp(TraktTestServer(), folder: folder)
    let search: ([SignedInServer]) async -> WatchlistShelf.Index? = { _ in
        Issue.record("A guarded match searched the library")
        return nil
    }
    #expect(await WatchlistShelf.match(trakt, servers: [], needed: true, isCurrent: { true }, search: search) == nil)
    #expect(await trakt.signIn(authenticate: approveTraktSignIn) == nil)
    #expect(await WatchlistShelf.match(trakt, servers: [], needed: false, isCurrent: { true }, search: search) == nil)

    let cancelled = await Task {
        await WatchlistShelf.match(trakt, servers: [], needed: true, isCurrent: { true }) { _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return .init([])
        }
    }.value
    #expect(cancelled == nil)
    var current = true
    let stale = await WatchlistShelf.match(trakt, servers: [], needed: true, isCurrent: { current }) { _ in
        current = false
        return .init([])
    }
    #expect(stale == nil)
    let signedOut = await WatchlistShelf.match(trakt, servers: [], needed: true, isCurrent: { true }) { _ in
        await trakt.signOut()
        return .init([])
    }
    #expect(signedOut == nil)
}

// MARK: Several people

@MainActor private func stored(_ token: TraktToken) throws -> String {
    String(decoding: try JSONEncoder().encode(token), as: UTF8.self)
}

private func queue(of username: String, in folder: URL) -> [TraktScrobble]? {
    JSONFile<[TraktScrobble]>(folder.appending(path: "trakt-stops-\(Data(username.utf8).base64EncodedString()).json")).load()
}

private let alexOnTrakt = TraktToken(accessToken: "A", refreshToken: "R", expiresAt: .distantFuture, username: "alexfan")

/// Everybody used one Trakt account until 2026-12-24. It stays with whoever used Kinofin last; the others have none, or
/// their own, and each has theirs again when they are back, also after a relaunch.
@MainActor @Test(arguments: [false, true]) func eachPersonHasTheirOwnTraktAccount(knownBeforeLoading: Bool) async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    let (trakt, saved, _) = try setUp(world, folder: folder)
    saved.value = try stored(alexOnTrakt)
    if knownBeforeLoading { await trakt.follow("Alex") }
    await trakt.load()
    await trakt.follow("Alex")
    #expect(trakt.state == .signedIn(username: "alexfan"))

    await trakt.follow("Sam")
    #expect(trakt.state == .signedOut && trakt.watchlist == nil)
    #expect(await trakt.signIn(authenticate: approveTraktSignIn) == nil)
    #expect(trakt.state == .signedIn(username: "traktfan"))
    await trakt.follow("Alex")
    #expect(trakt.state == .signedIn(username: "alexfan"))

    let (again, savedAgain, _) = try setUp(world, folder: folder)
    savedAgain.value = saved.value
    await again.load()
    #expect(!again.signedIn)
    await again.follow("Sam")
    #expect(again.state == .signedIn(username: "traktfan"))
    // One signing out leaves the other's.
    await again.signOut()
    await again.follow("Alex")
    #expect(again.state == .signedIn(username: "alexfan"))
    await again.signOut()
    #expect(savedAgain.value == nil)
}

/// Signed out of every server, somebody takes their Trakt account with them, whoever uses Kinofin by then. Kept, it had
/// nobody left who could end it.
@MainActor @Test func somebodySignedOutTakesTheirTraktAccountWithThem() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (trakt, saved, _) = try setUp(TraktTestServer(), folder: folder)
    saved.value = try stored(alexOnTrakt)
    await trakt.follow("Alex")
    await trakt.load()
    await trakt.follow("Sam")
    #expect(await trakt.signIn(authenticate: approveTraktSignIn) == nil)

    await trakt.signOut("Alex")
    #expect(trakt.state == .signedIn(username: "traktfan") && saved.value?.contains("alexfan") == false)
    await trakt.follow("Alex")
    #expect(!trakt.signedIn)
    await trakt.follow("Sam")
    await trakt.signOut("Sam")
    #expect(!trakt.signedIn && saved.value == nil)
}

/// Switch User closes the film as its own person's: Trakt hears of it when they are back, and never as somebody else's.
@MainActor @Test func aFilmClosedBySwitchUserCountsForWhoWatchedIt() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    let sent = Mutex<[String]>([])
    let transport = FakeTransport { request in
        if request.url?.path == "/scrobble/stop" {
            sent.withLock { $0.append(request.value(forHTTPHeaderField: "Authorization") ?? "") }
        }
        return try world.handle(request)
    }
    let (trakt, saved, _) = try setUp(world, folder: folder, transport: transport)
    saved.value = try stored(alexOnTrakt)
    await trakt.follow("Alex")
    await trakt.load()
    let movie = traktTestItem("m1", "The Long Voyage", "Movie", server: "s2", ids: ["Tmdb": "1001"])
    let scrobble = trakt.scrobbler(for: movie, serverID: "s2", userID: testTraktEdinburgh.userID)
    await trakt.follow("Sam")
    scrobble(.stop, 95)
    await waitUntil { queue(of: "alexfan", in: folder)?.count == 1 }
    #expect(trakt.pending.isEmpty && sent.withLock { $0.isEmpty })
    await trakt.follow("Alex")
    #expect(trakt.pending.map(\.progress) == [95])
    await trakt.refresh()
    #expect(trakt.pending.isEmpty && sent.withLock { $0 } == ["Bearer A"])
}

/// Trakt trades a refresh token once: renewed as somebody else was chosen, the new one is kept for whose it is.
@MainActor @Test func aTokenRenewedDuringASwitchStaysWithItsPerson() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    let transport = GatedTransport(FakeTransport(world.handle))
    let saved = Saved(try stored(alexOnTrakt))
    let trakt = TraktModel(app: testTraktApp, secret: { saved.value }, setSecret: { saved.value = $0 }, transport: transport,
        servers: { [] }, defaults: try #require(testDefaults(suiteName: "trakt-\(UUID())")), queueFolder: folder, person: "Alex")
    trakt.now = { .distantFuture - 60 }
    world.trakt.withLock {
        $0["/oauth/token"] = (200, #"{"access_token":"A2","refresh_token":"R2","expires_in":604800,"created_at":64092211200}"#)
    }
    transport.hold { $0.url?.path == "/oauth/token" }
    await trakt.load()
    let refreshing = Task { await trakt.refresh() }
    await transport.untilHeld()
    await trakt.follow("Sam")
    transport.open()
    await refreshing.value
    #expect(!trakt.signedIn)
    await trakt.follow("Alex")
    #expect(trakt.token?.refreshToken == "R2" && trakt.token?.username == "alexfan")
}

/// Taken back on trakt.tv while its token still had days: noticed at the next call, not shown as connected until it runs
/// out. What was watched meanwhile waits for the next sign-in.
@MainActor @Test(arguments: [false, true]) func aSignInTakenBackOnTraktSignsOutAndLosesNothing(noticedWhilePlaying: Bool) async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    let (trakt, saved, _) = try setUp(world, folder: folder)
    saved.value = try stored(alexOnTrakt)
    await trakt.follow("Alex")
    await trakt.load()
    for path in ["/scrobble/start", "/scrobble/stop", "/sync/watchlist"] { world.trakt.withLock { $0[path] = (401, "") } }
    world.trakt.withLock { $0["/oauth/token"] = (400, "{}") }
    let movie = traktTestItem("m1", "The Long Voyage", "Movie", server: "s2", ids: ["Tmdb": "1001"])
    let scrobble = trakt.scrobbler(for: movie, serverID: "s2", userID: testTraktEdinburgh.userID)
    if noticedWhilePlaying {
        await trakt.refresh()
        #expect(!trakt.signedIn)
    }
    scrobble(.stop, 95)
    await waitUntil { !trakt.signedIn && queue(of: "alexfan", in: folder)?.count == 1 }
    #expect(queue(of: "alexfan", in: folder)?.map(\.progress) == [95] && saved.value == nil)
}

/// A 403 is about the app or the network in between, never about the title: the watch waits, and the sign-in stays.
@MainActor @Test func aBlockedNetworkLosesNoWatch() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let world = TraktTestServer()
    let (trakt, _, _) = try setUp(world, folder: folder)
    _ = await trakt.signIn(authenticate: approveTraktSignIn)
    world.trakt.withLock { $0["/scrobble/stop"] = (403, "<html>Sorry, you have been blocked</html>") }
    let movie = traktTestItem("m1", "The Long Voyage", "Movie", server: "s2", ids: ["Tmdb": "1001"])
    trakt.scrobbler(for: movie, serverID: "s2", userID: testTraktEdinburgh.userID)(.stop, 95)
    await waitUntil { trakt.pending.count == 1 }
    #expect(trakt.signedIn)
}
