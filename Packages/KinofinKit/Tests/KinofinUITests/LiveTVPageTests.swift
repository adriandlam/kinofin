import AppKit
import Foundation
import KinofinTestSupport
import SwiftUI
import Synchronization
import Testing

@testable import KinofinKit
@testable import KinofinModels
@testable import KinofinUI

/// The fixtures' guide was asked for at this moment.
private let evening = try! Date("2026-12-31T02:52:00Z", strategy: .iso8601)

/// The Home fixture's server with live TV: the recorded channels and programs.
func tvServer() -> FakeTransport {
    FakeTransport { request in
        switch request.url?.path {
        case "/UserViews":
            let views = try JSONSerialization.jsonObject(with: homeServer.handle(request).1) as? [String: Any]
            let live = try JSONSerialization.jsonObject(with: Fixture.data("livetv-views.json")) as? [String: Any]
            let items = [views, live].flatMap { $0?["Items"] as? [[String: Any]] ?? [] }
            let kept =
                items.filter { $0["CollectionType"] as? String == "livetv" }
                + (views?["Items"] as? [[String: Any]] ?? [])
            return (200, try JSONSerialization.data(withJSONObject: ["Items": kept, "TotalRecordCount": kept.count]))
        case "/LiveTv/Channels":
            let page = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "startIndex" }?.value
            return (200, Fixture.data(page == "0" ? "livetv-channels.json" : "livetv-channels-empty-page.json"))
        case "/LiveTv/Programs": return (200, Fixture.data("livetv-programs-now-and-next.json"))
        default: return try homeServer.handle(request)
        }
    }
}

@MainActor @Suite struct LiveTVPageTests {
    private func open(_ body: @MainActor (AppModel, LibraryModel, FakeTransport) async throws -> Void) async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = tvServer()
        let (app, library) = try await signedIn(folder, server: server)
        try await body(app, library, server)
    }

    /// A film's heart notes each grid's saved list as old, and the next launch asks for it whole.
    @Test func aHeartLeavesTheGridsAlone() async throws {
        try await open { _, library, _ in
            let grids = [GridKind.movies, .shows, .collections, .favorites].map(library.grid)
            for grid in grids { await library.load(grid) }
            await library.loadLiveTV()
            @MainActor func noted() async -> Int {
                for grid in grids { await grid.saved() }
                let files = FileManager.default.enumerator(at: library.cache.folder, includingPropertiesForKeys: nil)
                return (files?.allObjects as? [URL] ?? []).count { $0.lastPathComponent.contains("-changed") }
            }
            let channel = try #require(library.liveTV.channels["s1"]?.first)
            await library.setFavorite(MergedItem(serverID: "s1", item: channel.item), true)
            #expect(await noted() == 0)
            await library.setFavorite(try #require(grids[0].all.first), true)
            #expect(await noted() > 0, "no heart is noted, so this proves nothing")
        }
    }

    /// Refresh asks for the channels and, through the rows on screen, their programs.
    @Test func refreshAsksAgain() async throws {
        try await open { _, library, server in
            func lists() -> Int { server.requests.count { $0.url?.path == "/LiveTv/Channels" } }
            library.sidebar = .liveTV
            #expect(lists() == 0, "a launch asks for no channels")
            await library.loadLiveTV()
            let (asked, round) = (lists(), library.liveTV.round)
            await library.refreshPage()
            #expect(lists() == asked * 2 && library.liveTV.round == round + 1)
        }
    }

    /// Up and down choose, and Return plays the chosen one.
    @Test func theArrowsChooseAndReturnPlays() async throws {
        try await open { _, library, _ in
            await library.loadLiveTV()
            let (host, window) = offscreen(
                LiveTVView(now: { evening }).environment(library).environment(\.images, library.images),
                size: CGSize(width: 900, height: 700), appearance: .darkAqua)
            defer { window.contentView = nil }
            @MainActor func table() -> NSTableView? {
                descendants(of: host).lazy.compactMap { $0 as? NSTableView }.first
            }
            await waitUntil {
                host.layoutSubtreeIfNeeded()
                return (table()?.numberOfRows ?? 0) > 20
            }
            let list = try #require(table())
            window.makeFirstResponder(list)
            @MainActor func press(_ key: String, _ code: UInt16) throws {
                window.sendEvent(
                    try #require(
                        NSEvent.keyEvent(
                            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                            windowNumber: window.windowNumber, context: nil, characters: key,
                            charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)))
            }
            for _ in 0..<2 { try press("\u{F701}", 125) }
            // The first row is Favorites' heading, which can't be chosen.
            #expect(list.selectedRow == 2)
            let favorites = try #require(library.liveTV.channels["s1"]).filter { $0.item.userData?.isFavorite == true }
            try press("\r", 36)
            await waitUntil { library.playing?.copy.itemID == favorites[1].id }
            library.closePlayer()
        }
    }

    /// The player takes the keys as it opens, and the page is disabled under it.
    @Test func theArrowsAreTheListsAgainOnceThePlayerCloses() async throws {
        struct Window: View {
            @Environment(LibraryModel.self) private var library
            var body: some View { LiveTVView(now: { evening }).disabled(library.playing != nil) }
        }
        try await open { _, library, _ in
            await library.loadLiveTV()
            let (host, window) = offscreen(
                Window().environment(library).environment(\.images, library.images),
                size: CGSize(width: 900, height: 700), appearance: .darkAqua)
            defer { window.contentView = nil }
            @MainActor func table() -> NSTableView? {
                host.layoutSubtreeIfNeeded()
                return descendants(of: host).lazy.compactMap { $0 as? NSTableView }.first
            }
            await waitUntil { (table()?.numberOfRows ?? 0) > 20 }
            let list = try #require(table())
            window.makeFirstResponder(list)
            @MainActor func press(_ key: String, _ code: UInt16) throws {
                window.sendEvent(
                    try #require(
                        NSEvent.keyEvent(
                            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                            windowNumber: window.windowNumber, context: nil, characters: key,
                            charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)))
            }
            let favorites = try #require(library.liveTV.channels["s1"]).filter { $0.item.userData?.isFavorite == true }
            try press("\u{F701}", 125)
            try press("\r", 36)
            await waitUntil { library.playing?.copy.itemID == favorites[0].id }
            // As `PlayerView` does when it opens.
            window.makeFirstResponder(nil)
            for _ in 0..<5 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            library.closePlayer()
            for _ in 0..<5 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            try press("\u{F701}", 125)
            try press("\r", 36)
            await waitUntil { library.playing?.copy.itemID == favorites[1].id }
            #expect(library.playing?.copy.itemID == favorites[1].id)
            library.closePlayer()
        }
    }

    /// Its account, its server and the servers that are down are the same before and after: only its sign-in is new.
    @Test func signedInAgainThePageAsksAgain() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let television = tvServer()
        let ended = Locked(false)
        let server = FakeTransport { request in
            let isOld = request.value(forHTTPHeaderField: "Authorization")?.contains("T1") == true
            if ended.value, isOld { return (401, Data()) }
            return try television.handle(request)
        }
        let (app, library) = try await signedIn(folder, server: server)
        ended.value = true
        let (host, window) = offscreen(
            LiveTVView(now: { evening }).environment(library).environment(\.images, library.images),
            size: CGSize(width: 900, height: 700), appearance: .darkAqua)
        defer { window.contentView = nil }
        await waitUntil {
            host.layoutSubtreeIfNeeded()
            return library.liveTV.failed
        }
        try #require(library.liveTV.failed && library.liveTV.channels.isEmpty)
        await app.accounts.add(try #require(app.session.savedAccounts.first), token: "T2")
        await library.loadAccounts()
        await waitUntil {
            host.layoutSubtreeIfNeeded()
            return library.liveTV.channels["s1"]?.isEmpty == false
        }
        #expect(library.liveTV.channels["s1"]?.isEmpty == false && !library.liveTV.failed)
    }

    /// The favorite taken away leaves Favorites: its channel stays chosen, in its place below.
    @Test func theChosenChannelOutlivesItsHeart() async throws {
        try await open { _, library, _ in
            await library.loadLiveTV()
            let (host, window) = offscreen(
                LiveTVView(now: { evening }).environment(library).environment(\.images, library.images),
                size: CGSize(width: 900, height: 700), appearance: .darkAqua)
            defer { window.contentView = nil }
            let channels = try #require(library.liveTV.channels["s1"])
            let favorites = channels.filter { $0.item.userData?.isFavorite == true }
            let rows = channels.count + favorites.count + 2
            @MainActor func table() -> NSTableView? {
                host.layoutSubtreeIfNeeded()
                return descendants(of: host).lazy.compactMap { $0 as? NSTableView }.first
            }
            await waitUntil { table()?.numberOfRows == rows }
            let list = try #require(table())
            list.selectRowIndexes([favorites.count], byExtendingSelection: false)
            let last = try #require(favorites.last)
            await library.setFavorite(MergedItem(serverID: "s1", item: last.item), false)
            await waitUntil { table()?.numberOfRows == rows - 1 }
            // Under Favorites' heading, those left, and the other heading.
            let place = favorites.count + 1 + (channels.firstIndex { $0.id == last.id } ?? 0)
            await waitUntil { table()?.selectedRow == place }
        }
    }

    /// A server's long name has the whole width of a narrow page, not a column's.
    @Test func aHeadingHasTheWholeWidth() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = makeApp(tvServer(), folder: folder)
        for (id, name) in [("s1", "Films"), ("s2", "Harbour House at the Old Lighthouse")] {
            await app.accounts.add(
                Account(
                    serverID: id, serverName: name, baseURL: URL(string: "https://\(id).example.com")!, userID: "u1",
                    userName: "alex", primaryImageTag: nil), token: "T")
        }
        await app.start()
        let library = try #require(app.library)
        await library.refreshHome()
        await library.loadLiveTV()
        let channels = try #require(library.liveTV.channels["s2"]).count
        let (host, window) = offscreen(
            LiveTVView(now: { evening }).environment(library).environment(\.images, library.images),
            size: CGSize(width: 660, height: 6000), appearance: .darkAqua)
        defer { window.contentView = nil }
        @MainActor func table() -> NSTableView? {
            host.layoutSubtreeIfNeeded()
            return descendants(of: host).lazy.compactMap { $0 as? NSTableView }.first
        }
        // Favorites' four, and three headings.
        await waitUntil { table()?.numberOfRows == 2 * channels + 7 }
        let list = try #require(table())
        #expect(list.rect(ofRow: channels + 6).height == list.rect(ofRow: 0).height)
    }

    /// The programs come in after the rows are drawn, and the rows show them: the picture has a thin line, which is
    /// nothing but a program's.
    @Test(arguments: [
        ("live-tv-mac-narrow", 660.0, CGRect(x: 116, y: 128, width: 440, height: 50)),
        ("live-tv-mac-wide", 1040.0, CGRect(x: 350, y: 110, width: 250, height: 680)),
    ])
    func thePageRenders(name: String, width: Double, programs: CGRect) async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let gate = GatedTransport(tvServer())
        let (_, library) = try await signedIn(folder, server: gate)
        await library.loadLiveTV()
        let first = try #require(library.liveTV.channels["s1"]?.first)
        let row = LiveTVRow(section: "all", serverID: "s1", serverName: nil, channel: first)
        gate.hold { $0.url?.path == "/LiveTv/Programs" }
        let page = LiveTVView(now: { evening }).environment(library).environment(\.images, library.images)
        let rep = try await renderWindow(
            page.frame(width: width, height: 800), size: CGSize(width: width, height: 800), name: name,
            appearance: .darkAqua,
            until: { _ in
                if gate.held > 0 { gate.open() }
                return library.liveTV.programs(row) != nil
            })
        // Not `width`: that of a box round nothing is endless.
        #expect(litBox(rep, in: programs).size.width > 40)
    }
}

/// From the click on a channel until its tuner is free again.
@MainActor @Suite struct LiveTVPlaybackTests {
    /// A Mac signed in to a server that has films and channels, and keeps count.
    @MainActor private final class Stage {
        /// Its own for each test: what is owed to a server outlives one.
        let id = UUID().uuidString
        let folder: URL
        let prefs = Preferences(defaults: testDefaults(suiteName: "live-tv-\(UUID())")!)
        let server: FakeTransport, gate: GatedTransport
        let app: AppModel
        let library: LibraryModel
        let sockets = FakeSockets()
        /// The addresses that give no answer.
        let away = Locked<Set<String>>([])
        /// Quiet Harbour was finished on another device.
        let finished: FinishedElsewhere

        /// `controls`: Settings' "Allow other devices to control Kinofin".
        init(controls: Bool = true) async throws {
            folder = try scratchFolder()
            let (television, finished) = (tvServer(), FinishedElsewhere())
            self.finished = finished
            server = FakeTransport { [away, id] request in
                if away.value.contains(request.url!.host()!) { throw JellyfinError.unreachable }
                switch request.url!.path {
                case "/System/Info/Public":
                    return (200, Data(#"{"Id":"\#(id)","ServerName":"Open Films","Version":"12.4.0"}"#.utf8))
                case "/Items/m1/PlaybackInfo": return (200, Fixture.data("playbackinfo-direct.json"))
                case let path where path.hasSuffix("/PlaybackInfo"):
                    return (200, Fixture.data("livetv-playbackinfo-h264-aac-mpv.json"))
                case let path where path.hasPrefix("/Sessions/") || path == "/LiveStreams/Close": return (204, Data())
                case "/Items/c1": return (200, Fixture.data("livetv-channel-item.json"))
                case "/UserItems/Resume" where finished.value.withLock({ $0 }):
                    return (200, Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8))
                default: return try television.handle(request)
                }
            }
            gate = GatedTransport(server)
            prefs.defaults.set(controls, forKey: Preferences.Key.remoteControl.rawValue)
            app = makeApp(gate, folder: folder, prefs: prefs)
            app.remote = RemoteControl(
                open: sockets.open, sleep: { _ in try await Task.sleep(for: .seconds(3_600)) }, raise: {})
            await app.accounts.add(
                Account(
                    serverID: id, serverName: "Open Films", baseURL: URL(string: "https://open.example.com")!,
                    userID: "u1", userName: "alex", primaryImageTag: nil), token: "T1")
            await app.start()
            library = try #require(app.library)
            await library.refreshHome()
            await library.loadLiveTV()
        }

        deinit { try? FileManager.default.removeItem(at: folder) }

        final class FinishedElsewhere: Sendable { let value = Mutex(false) }

        /// A click on a channel in the list.
        func click(_ index: Int = 0) async throws {
            let channel = try #require(library.liveTV.channels[id])[index]
            await library.play(LiveTVRow(section: "all", serverID: id, serverName: nil, channel: channel).merged)
        }

        /// What the window makes of `library.playing`, with an engine that answers.
        func player() throws -> PlayerModel {
            let request = try #require(library.playing)
            let client = try #require(library.detailServers.first { $0.id == request.copy.serverID }).client
            let player = PlayerModel(
                copy: request.copy, client: client, start: request.start, title: request.item.name, item: request.item,
                prefs: prefs, mpv: { _ in FakeEngine(answers: true) })
            library.activePlayer = player
            return player
        }

        /// What the server was told of what plays, in order.
        var log: [String] {
            server.requests.compactMap { request in
                switch request.url!.path {
                case "/LiveStreams/Close": "close"
                case "/Sessions/Playing": "started"
                case "/Sessions/Playing/Stopped": "stopped"
                case "/Sessions/Logout": "logout"
                case let path where path.hasSuffix("/PlaybackInfo"): "open"
                default: nil
                }
            }
        }
        func count(_ what: String) -> Int { log.count { $0 == what } }
        /// Real time for whatever wrongly still happens.
        func settle() async { try? await Task.sleep(for: .milliseconds(150)) }
    }

    /// No details, no other copies and no speed test: its details are the list's, and it has one copy.
    @Test func playGoesPastTheCopies() async throws {
        let stage = try await Stage()
        let library = stage.library
        (library.queue, library.sleepTimer) = ([], SleepTimer(choice: .minutes(30), until: .now + 1_800))
        let asked = stage.server.requests.count
        try await stage.click()
        let request = try #require(library.playing)
        #expect(request.item.type == .channel && request.copy.serverID == stage.id && request.start == .exact(0))
        #expect(request.copy.itemID == request.item.id && request.copy.serverName == "Open Films")
        #expect(library.queue == nil && library.sleepTimer == nil, "those were a film's")
        let player = try stage.player()
        await player.start()
        // Beside it goes only the question of what is on.
        let first = stage.server.requests.dropFirst(asked).first { $0.url?.path != "/LiveTv/Programs" }
        #expect(first?.url?.path == "/Items/\(request.item.id)/PlaybackInfo" && player.isPlaying)
        library.closePlayer()
        await waitUntil { stage.count("close") == 1 }
    }

    /// What other devices change isn't fetched while something plays here: Home asks as the player closes.
    @Test func closingAChannelCatchesUp() async throws {
        let stage = try await Stage()
        let library = stage.library
        func isThere() -> Bool { library.home?.continueWatching.contains { $0.title == "Quiet Harbour" } == true }
        #expect(isThere())
        try await stage.click()
        let player = try stage.player()
        await player.start()
        stage.finished.value.withLock { $0 = true }
        stage.app.remote?.handle(.titlesChanged(["m2"], folders: []), from: stage.id)
        await stage.settle()
        #expect(isThere(), "heard while the channel plays, so this proves nothing")
        library.closePlayer()
        await waitUntil { !isThere() }
        #expect(player.live?.isLetGo == true)
    }

    /// The answer has the only name the channel can be closed by: the app stays for it, and longer than for a film.
    @Test func quittingWhileItOpens() async throws {
        let stage = try await Stage()
        let library = stage.library
        #expect(library.reportPatience == .seconds(2) && !library.hasMoreToReport)
        try await stage.click()
        let player = try stage.player()
        stage.gate.hold { $0.url!.path.hasSuffix("/PlaybackInfo") }
        let starting = Task { await player.start() }
        await stage.gate.untilHeld()
        #expect(library.hasMoreToReport && library.reportPatience == .seconds(10))
        library.channelPatience = .seconds(60)
        var gone = false
        let quitting = Task {
            await library.finishPlaying()
            gone = true
        }
        await stage.settle()
        #expect(!gone && stage.count("close") == 0)
        stage.gate.open()
        await quitting.value
        await starting.value
        #expect(stage.log == ["open", "close"] && library.channelServers.isEmpty)
        #expect(library.reportPatience == .seconds(2))
        library.activePlayer = nil
        await waitUntil { !library.hasMoreToReport }
    }

    /// The lid closes while a channel plays: the Mac sleeps once the server has the Close, not before.
    @Test func sleepWaitsForTheClose() async throws {
        let stage = try await Stage()
        let library = stage.library
        library.channelPatience = .seconds(60)
        try await stage.click()
        let player = try stage.player()
        await player.start()
        stage.gate.hold { $0.url!.path == "/LiveStreams/Close" }
        var sleeps = false
        let leaving = Task {
            await library.leaveChannels()
            sleeps = true
        }
        await stage.gate.untilHeld()
        await stage.settle()
        #expect(!sleeps && library.playing != nil && !player.showsPlaying)
        stage.gate.open()
        await leaving.value
        #expect(stage.count("close") == 1 && library.channelServers.isEmpty)
        library.closePlayer()
    }

    /// Nothing comes from a server that is away: quitting waits for it as long as after a film.
    @Test func anAwayServerDoesntHoldUpQuitting() async throws {
        let stage = try await Stage()
        try await stage.click()
        let player = try stage.player()
        await player.start()
        #expect(stage.library.reportPatience == .seconds(10))
        stage.away.value = ["open.example.com"]
        stage.library.health.setForeground(true)
        await stage.library.health.check()
        #expect(stage.library.reportPatience == .seconds(2))
        stage.away.value = []
        stage.library.closePlayer()
        await waitUntil { !stage.library.hasMoreToReport }
    }

    /// The Mac has moved to another network while the picture stood still. At its old address the server hears nothing.
    @Test func theCloseGoesWhereTheServerIsNow() async throws {
        let stage = try await Stage()
        let (app, library) = (stage.app, stage.library)
        try await stage.click()
        let player = try stage.player()
        await player.start()
        await app.session.addAddress(URL(string: "https://away.example.com")!, toServer: stage.id)
        stage.away.value = ["open.example.com"]
        library.health.setForeground(true)
        await library.health.check()
        await library.sessionChanged()
        library.closePlayer()
        await waitUntil { stage.count("close") == 1 }
        let closes = stage.server.requests.filter { $0.url!.path == "/LiveStreams/Close" }
        #expect(closes.map { $0.url?.host() } == ["away.example.com"])
    }

    /// On a weak line its server counts as away for a moment. The connection stands, and Stop on the phone still
    /// counts.
    @Test func aRemoteCountsWhileTheServerSeemsAway() async throws {
        let stage = try await Stage()
        let (app, library) = (stage.app, stage.library)
        await waitUntil { stage.sockets.opened.count == 1 }
        try await stage.click()
        let player = try stage.player()
        await player.start()
        // With a second address it says who it is before it gets the sign-in.
        await app.session.addAddress(URL(string: "https://away.example.com")!, toServer: stage.id)
        stage.away.value = ["open.example.com", "away.example.com"]
        library.health.setForeground(true)
        await library.health.check()
        await library.sessionChanged()
        #expect(library.remoteClients.isEmpty && stage.sockets.opened.count == 1)
        let socket = try #require(stage.sockets.opened.last)
        #expect(!socket.isClosed)
        socket.push(#"{"MessageType":"Playstate","Data":{"Command":"Stop"}}"#)
        await waitUntil { library.playing == nil }
        stage.away.value = []
        await waitUntil { !library.hasMoreToReport }
    }

    /// Another network, and then Settings' "Allow other devices to control Kinofin" turned off: the server never sees this
    /// Mac without a socket while it holds the channel.
    @Test func theSocketStaysWhileAChannelIsHeld() async throws {
        let stage = try await Stage()
        await waitUntil { stage.sockets.opened.count == 1 }
        try await stage.click()
        let player = try stage.player()
        await player.start()
        let first = try #require(stage.sockets.opened.first)
        stage.app.remote?.reconnect()
        await stage.settle()
        #expect(!first.isClosed && stage.sockets.opened.count == 1)
        stage.prefs.defaults.set(false, forKey: Preferences.Key.remoteControl.rawValue)
        stage.app.syncRemote()
        await waitUntil { stage.sockets.opened.count == 2 }
        await stage.settle()
        // The first waits for a clock that stands still here.
        #expect(stage.sockets.opened.count == 2 && stage.sockets.opened.allSatisfy { !$0.isClosed })
        stage.library.closePlayer()
        await waitUntil { stage.sockets.opened.last?.isClosed == true }
    }

    /// It has no page of its own: a link, or "Show Details" from another device, brings the list it is in.
    @Test func aChannelOpensTheList() async throws {
        let stage = try await Stage()
        await stage.library.showRemote("c1", from: stage.id)
        #expect(stage.library.sidebar == .liveTV && stage.library.path.isEmpty)
    }

    /// The next one asks for a tuner at once, and a house may have only one. Its picture takes a moment to fade out.
    @Test func whatIsClickedOverItWaitsForItsTuner() async throws {
        let stage = try await Stage()
        try await stage.click()
        let first = try stage.player()
        // The waits are real time, which the whole suite running at once can use up.
        first.live?.tuner.courtesy = .seconds(60)
        await first.start()
        try await stage.click(1)
        #expect(first.live?.isLetGo == true)
        let second = try stage.player()
        second.live?.tuner.courtesy = .seconds(60)
        await second.start()
        #expect(stage.log == ["open", "started", "stopped", "close", "open", "started"] && second.isPlaying)
        #expect(stage.library.channelServers == [stage.id])
        stage.library.stop(first)
        stage.library.closePlayer()
        await waitUntil { stage.library.channelServers.isEmpty && !stage.library.hasMoreToReport }
        #expect(stage.count("open") == 2 && stage.count("close") == 2)
    }

    /// Over the Stopped of a channel it converted the server takes a second and a half, and what plays by then ends
    /// with it: for ten seconds other devices saw this Mac play nothing.
    @Test(arguments: [false, true]) func aFilmAfterItWaitsForItsStopped(closed: Bool) async throws {
        let stage = try await Stage()
        stage.prefs.engineSetting = .mpv
        try await stage.click()
        let channel = try stage.player()
        await channel.start()
        stage.gate.hold { $0.url!.path == "/Sessions/Playing/Stopped" }
        if closed {
            stage.library.closePlayer()
            await stage.gate.untilHeld()
        }
        let copy = PlayableCopy(
            serverID: stage.id, serverName: "Open Films", itemID: "m1", source: MediaSource(id: "m1", container: "mp4"))
        stage.library.play(fullItem("m1"), copy: copy, from: .exact(0))
        let film = try stage.player()
        let starting = Task { await film.start() }
        await stage.gate.untilHeld()
        await waitUntil { film.engine != nil }
        await stage.settle()
        #expect(stage.count("started") == 1)
        stage.gate.open()
        await starting.value
        await waitUntil { stage.count("started") == 2 }
        #expect(stage.log.filter { $0 != "open" && $0 != "close" } == ["started", "stopped", "started"])
        #expect(channel.live?.isLetGo == true)
        await film.stop()
    }

    enum Gone: CaseIterable { case playing, closed, madeWay }

    /// Signed out sooner, the Close is refused, and the tuner stays taken until the server starts again. The socket goes
    /// only after the sign-out: one that ends beside it can end Jellyfin itself.
    @Test(arguments: Gone.allCases, [true, false])
    func signOutWaitsForTheClose(_ gone: Gone, controls: Bool) async throws {
        let stage = try await Stage(controls: controls)
        let library = stage.library
        library.channelPatience = .seconds(60)
        try await stage.click()
        let player = try stage.player()
        await player.start()
        stage.gate.hold { ["/Sessions/Playing/Stopped", "/LiveStreams/Close"].contains($0.url!.path) }
        switch gone {
        case .playing: break
        case .closed: library.closePlayer()
        case .madeWay:
            let film = PlayableCopy(
                serverID: stage.id, serverName: "Open Films", itemID: "m1",
                source: MediaSource(id: "m1", container: "mkv"))
            library.play(fullItem("m1"), copy: film, from: .resume(nil))
            library.activePlayer = nil
        }
        let account = try #require(stage.app.session.savedAccounts.first)
        let signingOut = Task { await stage.app.signOut(account) }
        await stage.gate.untilHeld()
        await stage.settle()
        #expect(stage.count("logout") == 0)
        stage.gate.open()
        stage.gate.hold { $0.url!.path == "/Sessions/Logout" }
        await stage.gate.untilHeld()
        await stage.settle()
        #expect(stage.sockets.opened.count == 1 && stage.sockets.opened.allSatisfy { !$0.isClosed })
        stage.gate.open()
        await signingOut.value
        await waitUntil { stage.count("logout") == 1 && stage.sockets.opened.allSatisfy(\.isClosed) }
        #expect(stage.sockets.opened.allSatisfy { $0.isClosed })
        #expect(stage.count("stopped") == 1 && stage.count("close") == 1 && stage.log.last == "logout")
    }

    /// From another device, from a time that a broadcast hasn't got.
    @Test func aSentChannelPlays() async throws {
        let stage = try await Stage()
        await stage.library.playRemote(
            RemotePlay(itemIDs: ["c1"], startPositionTicks: 600 * PlaybackClock.tick, audioStreamIndex: 1),
            from: stage.id)
        let request = try #require(stage.library.playing)
        #expect(request.item.type == .channel && request.start == .exact(0) && request.audio == nil)
        #expect(request.copy.serverID == stage.id && stage.library.cards.cards.isEmpty)
        stage.library.closePlayer()
    }

    /// With control by other devices turned off nothing listens, but a server frees the tuner of a Mac that died only
    /// when it had a socket.
    @Test func withoutControlASocketIsThereForTheChannel() async throws {
        let stage = try await Stage(controls: false)
        #expect(stage.sockets.opened.isEmpty)
        try await stage.click()
        let player = try stage.player()
        await player.start()
        await waitUntil { stage.sockets.opened.count == 1 }
        let socket = try #require(stage.sockets.opened.first)
        socket.push(String(decoding: Fixture.data("socket-forcekeepalive.json"), as: UTF8.self))
        func said() -> [String: Any]? {
            let body = stage.server.requests.last { $0.url?.path == "/Sessions/Capabilities/Full" }?.httpBody
            return body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
        func beats() -> Int { stage.server.requests.count { $0.url?.path == "/Sessions/Playing/Progress" } }
        let before = beats()
        await waitUntil { said() != nil }
        #expect(said()?["SupportsMediaControl"] as? Bool == false && said()?["SupportedCommands"] as? [String] == [])
        await waitUntil { beats() > before }
        for command: RemoteCommand in [.pause, .setVolume(10), .stop, .displayMessage(header: "", text: "Hello")] {
            stage.app.remote?.handle(command, from: stage.id)
        }
        #expect(player.isPlaying && player.volume == 1 && stage.library.playing != nil)
        #expect(stage.library.cards.cards.isEmpty)
        // It outlives the Close.
        stage.gate.hold { $0.url!.path == "/LiveStreams/Close" }
        stage.library.closePlayer()
        await stage.gate.untilHeld()
        await stage.settle()
        #expect(!socket.isClosed && stage.sockets.opened.count == 1)
        stage.gate.open()
        await waitUntil { socket.isClosed && stage.app.remote?.isRunning == false }
    }
}
