// Faults found while using the Mac app, each held by what a person expects.
import AVFoundation
import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

@testable import KinofinUI

@MainActor private func model(_ transport: any HTTPTransport, folder: URL, accounts: [Account]) async -> LibraryModel {
    let store = AccountStore(
        file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain(), service: "t"))
    for account in accounts { await store.add(account, token: "T-\(account.serverID)") }
    return makeLibrary(
        accounts: store, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), transport: transport,
        cache: HomeCache(file: folder.appending(path: "home.json")),
        imageCache: DiskImageCache(directory: folder.appending(path: "images")))
}

private let home = Account(
    serverID: "s1", serverName: "home", baseURL: URL(string: "https://jellyfin.example.com")!, userID: "u1",
    userName: "alex", primaryImageTag: nil)

/// Away from home, something else sits at the LAN address (another ID) and https is down.
@MainActor @Test func reviewTokenNeverGoesToAnAddressThatFailedTheIDCheck() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = FakeTransport { request in
        if request.url?.host() == "a.example.com" { throw JellyfinError.unreachable }
        if request.url?.path == "/System/Info/Public" {
            return (200, Data(#"{"ServerName":"Someone Else","Version":"12.4.0","Id":"other"}"#.utf8))
        }
        return (200, Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8))
    }
    var lan = home
    lan.baseURL = URL(string: "http://192.168.1.20:8096")!
    lan.addresses = [lan.baseURL, URL(string: "https://a.example.com")!]
    let library = await model(transport, folder: folder, accounts: [lan])
    await library.refreshHome()
    // Nor does Play send it there, though the server only missed this refresh's check (2026-12-01).
    await library.play(LibraryMerger.merge([[ItemCopy(serverID: "s1", item: fullItem("m1"))]])[0])
    let tokenSentTo = Set(
        transport.requests.filter { $0.value(forHTTPHeaderField: "Authorization")?.contains("Token=") == true }
            .compactMap { $0.url?.host() })
    #expect(tokenSentTo.isEmpty, "token went to \(tokenSentTo)")
}

/// Play on a show in Home's hero.
@MainActor @Test func reviewHeroPlayOnAShowPlaysSomething() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = await model(homeServer, folder: folder, accounts: [home])
    await library.refreshHome()
    let show = try #require(library.home?.recentShows.first { $0.title == "Harbour Lights" })
    await library.play(show)
    #expect(library.playing != nil)
}

/// The server's resume point moved on (60 min); the tile still holds the old one (10 min).
@MainActor @Test func reviewPlayUsesTheServersFreshResumePoint() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = FakeTransport { request in
        var item = fullItem("m1")
        item.userData = UserData(playbackPositionTicks: 60 * minute, lastPlayedDate: .now)
        return (200, json(item))
    }
    let library = await model(transport, folder: folder, accounts: [home])
    await library.loadAccounts()
    var stale = fullItem("m1")
    stale.userData = UserData(playbackPositionTicks: 10 * minute, lastPlayedDate: .now.addingTimeInterval(-3600))
    let merged = LibraryMerger.merge([[ItemCopy(serverID: "s1", item: stale)]])[0]
    await library.play(merged)
    #expect(library.playing?.start == .resume(60 * minute))
    // The detail page, opened before playback and kept for the window's life.
    let detail = library.detail(merged)
    await detail.load()
    #expect(detail.item.userData?.playbackPositionTicks == 60 * minute)
    #expect(detail.merged.resumeTicks == 60 * minute, "the page's Resume still starts at \(String(describing: detail.merged.resumeTicks.map { $0 / minute })) min")
}

/// Nothing recent has a backdrop.
@MainActor @Test func reviewHeroIsNeverBlank() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = FakeTransport { request in
        switch request.url?.path {
        case "/UserViews": return (200, Fixture.data("views.json"))
        case "/Items/Latest":
            return (200, Data(#"[{"Name":"Home Video","ServerId":"s1","Id":"h1","Type":"Movie","ImageTags":{},"BackdropImageTags":[]}]"#.utf8))
        default: return (200, Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8))
        }
    }
    let library = await model(transport, folder: folder, accounts: [home])
    await library.refreshHome()
    #expect(library.home?.recentMovies.isEmpty == false)
    #expect(library.home?.hero.isEmpty == false)
}

/// An MP4 as Jellyfin names its container, direct play allowed, so no TranscodingUrl.
@Test func reviewRealMP4ContainerDirectPlays() {
    let source = MediaSource(id: "m1", container: "mov,mp4,m4a,3gp,3g2,mj2", supportsDirectPlay: true)
    let decision = PlaybackDecision.decide(source, itemID: "i1", baseURL: URL(string: "https://jellyfin.example.com")!, token: "T")
    #expect(decision?.method == .directPlay)
}

/// Two different shows with one name on one server, each at S1 E2 in Next Up.
@Test func reviewTwoShowsWithOneNameStayApart() {
    func episode(_ id: String, series: String) -> ItemCopy {
        var e = BaseItem(id: id, name: "Episode 2", serverID: "s1", type: "Episode")
        e.seriesName = "Doctor Who"
        e.seriesID = series
        e.parentIndexNumber = 1
        e.indexNumber = 2
        return ItemCopy(serverID: "s1", item: e)
    }
    #expect(LibraryMerger.merge([[episode("a", series: "who1963"), episode("b", series: "who2005")]]).count == 2)
}

/// A film whose only AVPlayer-friendly track is the commentary.
@Test func reviewCommentaryIsNotPreferredOverTheMainTrack() {
    let streams = [
        MediaStream(type: "Audio", index: 1, codec: "dts", language: "eng", displayTitle: "English - DTS-HD MA - 5.1 - Default", channels: 6, isDefault: true),
        MediaStream(type: "Audio", index: 2, codec: "ac3", language: "eng", displayTitle: "Commentary - English - Dolby Digital - Stereo", channels: 2),
    ]
    #expect(PlaybackDecision.preferredAudioIndex(streams, language: nil) == 1)
}

/// Every server is down; the Movies grid must not say the library is empty.
@MainActor @Test func reviewGridDoesNotCallAnUnreachableLibraryEmpty() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = await model(FakeTransport { _ in throw JellyfinError.unreachable }, folder: folder, accounts: [home])
    await library.loadAccounts()
    let grid = library.grid(.movies)
    await library.load(grid)
    #expect(!(grid.loaded && library.items(in: grid).isEmpty), "the grid draws \"\(LibraryGridView.emptyWords(grid).title)\"")
}

/// `make frametest` launches with the synthetic library straight onto Movies; the grid must fill.
@MainActor @Test func reviewScrollTestLaunchFillsTheGrid() async throws {
    let app = AppModel.live(options: LaunchOptions(syntheticCount: 50, runsScrollTest: true))
    await app.start()
    let library = try #require(app.library)
    #expect(library.sidebar == .movies)
    let grid = library.grid(.movies)
    await library.load(grid)
    #expect(library.items(in: grid).count == 50, "accounts known to the library: \(library.accounts.count)")
}

private let away = Account(
    serverID: "s2", serverName: "edinburgh", baseURL: URL(string: "https://b.example.com")!, userID: "u2",
    userName: "alex", primaryImageTag: nil)

/// A movie found on one server's shelf is looked up on the others, so Play chooses between every copy.
@MainActor @Test func reviewCopiesOnOtherServersAreFound() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let m1 = fullItem("m1")
    var other = BaseItem(id: "x1", name: m1.name, serverID: "s2", type: "Movie")
    other.providerIDs = m1.providerIDs
    other.productionYear = m1.productionYear
    other.mediaSources = m1.mediaSources
    let elsewhere = other
    let transport = FakeTransport { request in
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if request.url?.host() == "b.example.com" {
            if request.url?.path == "/Items", query.contains(where: { $0.name == "searchTerm" && $0.value == elsewhere.name }) {
                return (200, Data(#"{"Items":"#.utf8) + json([elsewhere]) + Data(#","TotalRecordCount":1}"#.utf8))
            }
            if request.url?.path == "/Items/x1" { return (200, json(elsewhere)) }
            return (404, Data())
        }
        return (200, json(fullItem("m1")))
    }
    let library = await model(transport, folder: folder, accounts: [home, away])
    await library.loadAccounts()
    let merged = LibraryMerger.merge([[ItemCopy(serverID: "s1", item: fullItem("m1"))]])[0]
    #expect(await library.details(merged).map { $0.serverID } == ["s1", "s2"])
}

/// A server that didn't answer the last refresh isn't waited on again when a page opens.
@MainActor @Test func reviewDetailsSkipUnreachableServers() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = FakeTransport { request in
        if request.url?.host() == "b.example.com" { throw JellyfinError.unreachable }
        return try homeServer.handle(request)
    }
    let library = await model(transport, folder: folder, accounts: [home, away])
    await library.refreshHome()
    #expect(library.failingIDs == ["s2"])
    let before = transport.requests.count
    var copyB = fullItem("m1")
    copyB.serverID = "s2"
    let merged = LibraryMerger.merge([[ItemCopy(serverID: "s1", item: fullItem("m1"))], [ItemCopy(serverID: "s2", item: copyB)]])[0]
    _ = await library.details(merged)
    #expect(!transport.requests.dropFirst(before).contains { $0.url?.host() == "b.example.com" })
}

/// Back from a title re-runs the grid's task: the list it had stays, and nothing is asked again.
@MainActor @Test func reviewGridReloadKeepsItsList() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = FakeTransport { try homeServer.handle($0) }
    let library = await model(transport, folder: folder, accounts: [home])
    await library.loadAccounts()
    let grid = library.grid(.movies)
    await library.load(grid)
    let (items, sent) = (library.items(in: grid).map(\.id), transport.requests.count)
    #expect(!items.isEmpty)
    await library.load(grid)
    #expect(library.items(in: grid).map(\.id) == items && transport.requests.count == sent)
}

/// Closing while the opening seek is still on its way reports where playback was asked to start, not 0.
@Test func reviewStopBeforeSeekKeepsResumePoint() {
    #expect(PlaybackClock.reportTicks(current: 0, start: 5_950_000_000, seekLanded: false) == 5_950_000_000)
    #expect(PlaybackClock.reportTicks(current: 6_000_000_000, start: 5_950_000_000, seekLanded: true) == 6_000_000_000)
}

/// Closed while the server was still answering PlaybackInfo: no player opens afterwards, no session is reported.
@MainActor @Test func reviewStopDuringStartOpensNothing() async throws {
    let transport = FakeTransport { request in
        if request.url?.path.hasSuffix("/PlaybackInfo") == true {
            Thread.sleep(forTimeInterval: 0.3)
            return (200, Fixture.data("playbackinfo-direct.json"))
        }
        return (204, Data())
    }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: transport)
    let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: "i1", source: MediaSource(id: "m1", container: "mp4"))
    let model = PlayerModel(copy: copy, client: client, start: .resume(nil), makePlayer: { _ in AVPlayer() })
    let starting = Task { await model.start() }
    try await Task.sleep(for: .milliseconds(50))
    await model.stop()
    await starting.value
    #expect(model.player == nil)
    #expect(!transport.requests.contains { $0.url?.path.hasPrefix("/Sessions") == true })
}

/// A server that missed one Home check isn't offline: Play still asks it for the copy it holds, rather than saying no
/// copy can be played (The Other Guys, 2026-12-01).
@MainActor @Test func playAsksAServerThatMissedOneCheck() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = FakeTransport { request in
        request.url?.path == "/UserViews" ? (500, Data()) : (200, json(fullItem("m1")))
    }
    let library = await model(transport, folder: folder, accounts: [home])
    await library.refreshHome()
    // A failed Home row no longer marks the server failing at all (only a transport failure does, 2026-12-14).
    #expect(library.unreachable.isEmpty)
    let merged = LibraryMerger.merge([[ItemCopy(serverID: "s1", item: fullItem("m1"))]])[0]
    await library.play(merged)
    #expect(library.playing != nil)
}

/// A season (search, Recently Added) opens its show's page on that season; as a page of its own it had no episodes and
/// a greyed Play (owner, 2026-12-01).
@MainActor @Test func seasonOpensItsShowOnThatSeason() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = await model(FakeTransport { _ in throw JellyfinError.unreachable }, folder: folder, accounts: [home])
    var season = BaseItem(id: "season2", name: "Season 2", serverID: "s1", type: "Season")
    season.seriesID = "series1"
    season.seriesName = "Harbour Lights"
    season.indexNumber = 2
    library.open(MergedItem(id: "season2", copies: [ItemCopy(serverID: "s1", item: season)]))
    guard case .item(let show)? = library.path.last else { Issue.record("nothing opened"); return }
    #expect(show.representative.type == "Series" && show.representative.id == "series1")
    #expect(library.detail(show).season == 2)
    // An episode opens its show on its own season too, as on iPhone and iPad.
    var episode = BaseItem(id: "e31", name: "Low Water", serverID: "s1", type: "Episode")
    (episode.seriesID, episode.seriesName, episode.parentIndexNumber, episode.indexNumber) = ("series9", "Tidewater", 3, 1)
    library.open(MergedItem(id: "e31", copies: [ItemCopy(serverID: "s1", item: episode)]))
    guard case .item(let other)? = library.path.last else { Issue.record("nothing opened"); return }
    #expect(other.representative.id == "series9" && library.detail(other).season == 3)
}

private func playing(_ transport: any HTTPTransport) -> JellyfinClient {
    JellyfinClient(
        baseURL: home.baseURL, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), token: "T", userID: "u1", transport: transport)
}

/// Quitting mid-film, or just after the player closed, waits until the server knows where it stopped, but not for one
/// that doesn't answer.
@MainActor @Test(arguments: [false, true]) func quittingWaitsForTheLastReport(closed: Bool) async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = await model(homeServer, folder: folder, accounts: [home])
    await library.loadAccounts()
    let server = GatedTransport(Fixture.playbackServer(.direct))
    let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: "m1", source: MediaSource(id: "m1", container: "mkv"))
    let player = PlayerModel(
        copy: copy, client: playing(server), start: .resume(nil),
        prefs: Preferences(defaults: try #require(testDefaults(suiteName: "quitting-\(UUID().uuidString)"))),
        sleep: { _ in try await Task.sleep(for: .seconds(3600)) }, makePlayer: { _ in AVPlayer() }, mpv: nil)
    await player.start()
    try #require(player.player != nil)
    library.play(fullItem("m1"), copy: copy, from: .resume(nil), copies: [copy])
    library.activePlayer = player
    server.hold { $0.url?.path == "/Sessions/Playing/Stopped" }
    if closed { library.closePlayer() }
    #expect(library.hasMoreToReport)
    var gone = false
    let quitting = Task {
        await library.finishPlaying(within: .seconds(60))
        gone = true
    }
    await server.untilHeld()
    #expect(player.player == nil && !gone)
    await library.finishPlaying(within: .milliseconds(50))
    server.open()
    await quitting.value
    #expect(gone)
    library.activePlayer = nil
    await waitUntil { !library.hasMoreToReport }
}

/// What can happen to the title playing while the next one's copies are still looked for.
enum Meanwhile: CaseIterable { case ends, fails, fallsAsleep, nextIsGone }

/// The title playing ends, its stream fails or its sleep timer runs out while the next one is looked for: the next one
/// still plays, paused if the timer ran out. The player closed and called it off, or it played aloud to a sleeper. When
/// it isn't found, the stream that failed closes the player after all.
@MainActor @Test(arguments: Meanwhile.allCases)
func theNextTitlePlaysWhateverThisOneDoesMeanwhile(_ meanwhile: Meanwhile) async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let gate = GatedTransport(homeServer)
    let library = await model(gate, folder: folder, accounts: [home])
    await library.loadAccounts()
    let source = MediaSource(id: "m1", container: "mkv")
    let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: "m1", source: source)
    library.play(fullItem("m1"), copy: copy, from: .resume(nil), copies: [copy])
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "meanwhile-\(UUID().uuidString)")))
    prefs.engineSetting = .mpv
    let engine = FakeEngine(answers: true)
    let timer = SleepTimer(choice: .minutes(15), until: .now + 900)
    let player = PlayerModel(
        copy: copy, client: playing(Fixture.playbackServer(.direct)), start: .resume(nil), title: "Signal Hill",
        prefs: prefs, sleepTimer: timer, sleep: { _ in try await Task.sleep(for: .seconds(3600)) },
        makePlayer: { _ in AVPlayer() }, mpv: { _ in engine })
    let request = try #require(library.playing)
    let view = PlayerView(
        model: player, close: { library.closePlayer() },
        playNext: { library.playNext($0, after: request, fromStart: $1, unattended: $2) })
    let (host, window) = offscreen(view.environment(library), size: CGSize(width: 640, height: 360))
    host.layoutSubtreeIfNeeded()
    await waitUntil { library.activePlayer === player && player.isPlaying && !player.showsSpinner }
    engine.send(.time(2_999, duration: 3_000, buffered: 3_000))

    let gone = BaseItem(id: "gone", name: "Gone", serverID: "s1", type: "Movie")
    let next = meanwhile == .nextIsGone ? gone : fullItem("m2")
    gate.hold { $0.url?.path == "/Items/\(next.id)" }
    player.session.play(next)
    switch meanwhile {
    case .ends: engine.send(.ended)
    case .fails, .nextIsGone: player.error = "Can’t reach home."
    case .fallsAsleep: player.session.checkSleep(now: .distantFuture)
    }
    await gate.untilHeld()
    // A moment for the window to act on it.
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(100))
    #expect(library.playing?.item.id == "m1" && library.cards.cards.isEmpty && player.showsSpinner)
    gate.open()
    await waitUntil { library.playing?.item.id != "m1" }
    if meanwhile == .nextIsGone {
        #expect(library.playing == nil)
        #expect(library.cards.cards.map(\.title) == ["Can’t Play Gone", "Can’t Play Signal Hill"])
    } else {
        #expect(library.playing?.item.id == "m2" && library.cards.cards.isEmpty && library.sleepTimer == timer)
    }
    window.contentView = nil
    library.closePlayer()
    await player.stop()
}

/// A player that gave up says why on a card, and its Try Again plays the same copy from where it stopped, with the
/// tracks, the quality, the queue and the sleep timer it had. Closing the player lets go of all of them.
@MainActor @Test func tryAgainPlaysOnFromWhereItStopped() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let library = await model(homeServer, folder: folder, accounts: [home])
    await library.loadAccounts()
    let copy = PlayableCopy(
        serverID: "s1", serverName: "home", itemID: "m1",
        source: MediaSource(
            id: "m1", container: "mkv",
            mediaStreams: [MediaStream(type: "Audio", index: 1, language: "eng"), MediaStream(type: "Audio", index: 2, language: "eng")]))
    library.play(fullItem("m1"), copy: copy, from: .resume(600 * PlaybackClock.tick), copies: [copy])
    library.queue = [MergedItem(serverID: "s1", item: fullItem("m2"))]
    (library.quality, library.sleepTimer) = (.limit(8_000_000), SleepTimer(choice: .endOfTitle, until: nil))

    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "try-again-\(UUID().uuidString)")))
    prefs.engineSetting = .mpv
    let engine = FakeEngine(answers: true)
    let player = PlayerModel(
        copy: copy, client: playing(Fixture.playbackServer(.direct)), start: .resume(600 * PlaybackClock.tick), title: "Signal Hill",
        prefs: prefs, tracks: (2, nil), sleep: { _ in try await Task.sleep(for: .seconds(3600)) }, makePlayer: { _ in AVPlayer() },
        mpv: { _ in engine })
    // Not open yet, it stands where it was asked to start.
    #expect(player.place == .resume(600 * PlaybackClock.tick))
    await player.start()
    try #require(player.engine === engine)
    engine.send(.time(1_200, duration: 3_000, buffered: 0))
    library.playerFailed(player, "Can’t reach home.")
    library.closePlayer()
    #expect(library.playing == nil && library.queue == nil && library.sleepTimer == nil)

    let card = try #require(library.cards.cards.last)
    #expect(card.title == "Can’t Play Signal Hill" && card.detail == "Can’t reach home." && card.action?.label == "Try Again")
    card.action?.run()
    let playing = try #require(library.playing)
    #expect(playing.copy == copy && playing.copies == [copy] && playing.start == .exact(1_200 * PlaybackClock.tick))
    #expect(playing.audio == 2 && playing.subtitle == -1)
    #expect(library.queue?.map(\.title) == ["Quiet Harbour"] && library.quality == .limit(8_000_000) && library.sleepTimer?.choice == .endOfTitle)
    library.closePlayer()
    await player.stop()
}
