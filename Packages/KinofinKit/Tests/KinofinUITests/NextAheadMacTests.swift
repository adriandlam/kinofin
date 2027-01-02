import Foundation
import KinofinTestSupport
import MediaPlayer
import SwiftUI
import Testing

@testable import KinofinKit
@testable import KinofinModels
@testable import KinofinUI

/// The title on the Up Next card, opened on the Mac beside the one playing (`LibraryModel.openAhead`), in the real window.
@MainActor @Suite struct NextAheadMacTests {
    /// Films a, b and c on one server. The players' engines only say what they are told.
    @MainActor private final class Stage {
        let app: AppModel, library: LibraryModel, transport: FakeTransport, gate: GatedTransport
        let prefs = Preferences(defaults: testDefaults(suiteName: "next-ahead-\(UUID())")!)
        private let folder: URL, window: NSWindow
        private(set) var made: [(media: MPVMedia, engine: FakeEngine)] = []
        /// From the second film on, opening takes longer than anybody waits for it.
        var opensSlowly = false

        /// `converts`: the files play nowhere as they are.
        init(converts: Bool = false) async throws {
            let films = Dictionary(
                uniqueKeysWithValues: try ["a", "b", "c"].map {
                    ("/Items/\($0)", try JSONEncoder().encode(Stage.film($0)))
                })
            transport = FakeTransport { request in
                let path = request.url?.path ?? ""
                if let film = films[path] { return (200, film) }
                if path.hasPrefix("/Sessions") || path.hasPrefix("/Videos") { return (204, Data()) }
                guard path.hasSuffix("/PlaybackInfo") else { return try homeServer.handle(request) }
                let id = path.split(separator: "/")[1]
                let file =
                    #"{"MediaSources":[{"Id":"\#(id)","Container":"mkv","SupportsDirectPlay":\#(!converts),"#
                    + #""TranscodingUrl":"/Videos/\#(id)/master.m3u8?TranscodeReasons=ContainerNotSupported"}],"PlaySessionId":"play-\#(id)"}"#
                return (200, Data(file.utf8))
            }
            gate = GatedTransport(transport)
            folder = try scratchFolder()
            (app, library) = try await signedIn(folder, server: gate)
            let view = LibraryView(app: app, library: library).transaction {
                ($0.animation, $0.disablesAnimations) = (nil, true)
            }
            window = offscreen(view, size: CGSize(width: 900, height: 600)).1
            prefs.engineSetting = .mpv
            // The tests press Play themselves.
            prefs.defaults.set(600, forKey: Preferences.Key.countdown.rawValue)
            library.remembers = prefs
            library.ahead.isLineFree = { true }
            library.ahead.mpv = { [unowned self] media in
                let engine = FakeEngine(answers: true)
                engine.holdsLanding = opensSlowly && !made.isEmpty
                made.append((media, engine))
                return engine
            }
        }
        isolated deinit {
            window.contentView = nil
            try? FileManager.default.removeItem(at: folder)
        }

        static func film(_ id: String) -> BaseItem {
            var item = BaseItem(id: id, name: "Film \(id)", serverID: "s1", type: .movie)
            item.runTimeTicks = 3_000 * PlaybackClock.tick
            item.chapters = [
                Chapter(startPositionTicks: 0, name: "Low Tide"),
                Chapter(startPositionTicks: PlaybackClock.ticks(600), name: "The Harbour"),
            ]
            item.mediaSources = [MediaSource(id: id, container: "mkv", supportsDirectPlay: true)]
            return item
        }
        static func title(_ id: String) -> MergedItem { MergedItem(serverID: "s1", item: film(id)) }

        /// A window that is never shown lays nothing out by itself.
        func waits(_ done: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
            await waitUntil(
                {
                    window.contentView?.layoutSubtreeIfNeeded()
                    return done()
                }, sourceLocation: sourceLocation)
        }
        /// Film a plays, b and c after it; at `seconds` of it, loaded to its end.
        func play(to seconds: Double = 2_980) async throws -> PlayerModel {
            await library.play(Stage.title("a"), queue: [Stage.title("b"), Stage.title("c")])
            await waits { made.first?.engine.played == true }
            made[0].engine.send(.time(seconds, duration: 3_000, buffered: 3_000))
            return try #require(library.activePlayer)
        }
        /// The same, and b is open beside it.
        func playWithNextOpen() async throws -> PlayerModel {
            let first = try await play()
            await waits { made.count == 2 && made[1].engine.started != nil }
            try #require(made.count == 2 && first.session.upNext?.id == "b")
            return first
        }

        /// Where a request to `path` about film `id` stands among all of them.
        func asked(_ path: String, _ id: String) -> [Int] {
            transport.requests.enumerated().filter { _, request in
                let asked = request.url?.path ?? ""
                let query = request.url?.query() ?? ""
                let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                return asked.hasSuffix(path)
                    && (asked.contains("/\(id)/") || query.contains("play-\(id)")
                        || body.contains(#""ItemId":"\#(id)""#))
            }.map(\.offset)
        }
        /// The server was told to end what it converts for film `id`.
        func ended(_ id: String) -> [Int] { asked("/Videos/ActiveEncodings", id) }
        /// Everything the server heard of film `id` playing.
        func reports(_ id: String) -> Int {
            ["", "/Progress", "/Stopped"].map { asked("/Sessions/Playing\($0)", id).count }.reduce(0, +)
        }
    }

    /// Its server was asked for the whole film twice: for Play, and a moment later for its chapters and scene previews.
    @Test func aStartReadsItsTitleOnce() async throws {
        let stage = try await Stage()
        let model = try await stage.play(to: 10)
        await stage.waits { !model.extras.chapters.isEmpty }
        #expect(stage.transport.requests.count { $0.url?.path == "/Items/a" } == 1)
    }

    /// Opened at the switch, the picture was gone for as long as the next file took to open. Its card is up for seconds
    /// before that. Until then it is silent, and its server hears nothing of it: the end of the first goes before it.
    @Test func theTitleOnTheCardIsOpenBeforeItsTurn() async throws {
        let stage = try await Stage()
        let first = try await stage.playWithNextOpen()
        let film = stage.made[0]
        let next = stage.made[1]
        #expect(next.engine.started == 0 && !next.engine.played)
        #expect(
            !film.media.opensSilently && next.media.opensSilently, "gone with its card, it would take the sound along")
        #expect(
            film.media.loadsAhead == nil && next.media.loadsAhead != nil, "a little of it, not all there is room for")
        #expect(film.engine.played && !film.engine.closed && stage.library.activePlayer === first)
        #expect(stage.reports("b") == 0)

        stage.gate.hold { $0.url?.path == "/Sessions/Playing/Stopped" }
        first.session.play()
        await stage.waits { next.engine.played && next.engine.layer.superlayer != nil }
        #expect(film.engine.closed && !next.engine.closed, "never both at once")
        #expect(
            stage.library.activePlayer?.engine === next.engine && stage.library.queue?.map(\.representative.id) == ["c"]
        )
        await stage.gate.untilHeld()
        #expect(stage.reports("b") == 0, "it says nothing before its server knows where the first one stopped")
        stage.gate.open()
        await stage.waits { stage.reports("b") > 0 }
        let stopped = stage.asked("/Sessions/Playing/Stopped", "a")
        let started = stage.asked("/Sessions/Playing", "b")
        #expect(stopped.count == 1 && started.count == 1 && stopped[0] < started[0])
        #expect(stage.made.count == 2 && stage.asked("/PlaybackInfo", "b").count == 1, "taken over, not opened again")
        #expect(stage.ended("b").isEmpty)
    }

    /// Nor does any other title that takes over, such as one sent from another device over the film.
    @Test func whatTakesOverWaitsForTheLastOnesStopped() async throws {
        let stage = try await Stage()
        _ = try await stage.play(to: 600)
        stage.gate.hold { $0.url?.path == "/Sessions/Playing/Stopped" }
        await stage.library.play(Stage.title("b"))
        await stage.waits { stage.made.count == 2 && stage.made[1].engine.started != nil }
        await stage.gate.untilHeld()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(stage.made[0].engine.closed && stage.reports("b") == 0)
        stage.gate.open()
        await stage.waits { stage.reports("b") > 0 }
        let stopped = stage.asked("/Sessions/Playing/Stopped", "a")
        let started = stage.asked("/Sessions/Playing", "b")
        #expect(stopped.count == 1 && started.count == 1 && stopped[0] < started[0])
    }

    /// Nor with a film from another server on for a moment in between, as when its copy would lose its HDR there.
    @Test func anotherServersFilmInBetweenChangesNothing() async throws {
        let stage = try await Stage()
        _ = try await stage.play(to: 600)
        stage.gate.hold { $0.url?.path == "/Sessions/Playing/Stopped" }
        await stage.library.play(Stage.title("b"))
        // Nothing has been drawn since: the first one's picture takes a moment to fade out.
        stage.library.activePlayer = nil
        #expect(stage.library.hasMoreToReport)
        let film = MediaSource(id: "z", container: "mkv")
        let other = PlayerModel(
            copy: PlayableCopy(serverID: "s2", serverName: "Leeds", itemID: "z", source: film),
            client: JellyfinClient(
                baseURL: URL(string: "https://leeds.example.com")!,
                identity: ClientIdentity(deviceID: "mac", deviceName: "Den"),
                transport: FakeTransport { _ in (204, Data()) }),
            start: .resume(nil), prefs: stage.prefs, mpv: nil)
        stage.library.activePlayer = other
        await stage.library.play(Stage.title("c"))
        await stage.waits { stage.made.count == 2 && stage.made[1].engine.started != nil }
        await stage.gate.untilHeld()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(stage.made[0].engine.closed && stage.library.activePlayer?.item?.id == "c" && stage.reports("c") == 0)
        stage.gate.open()
        await stage.waits { stage.reports("c") > 0 }
        let stopped = stage.asked("/Sessions/Playing/Stopped", "a")
        let started = stage.asked("/Sessions/Playing", "c")
        #expect(stopped.count == 1 && started.count == 1 && stopped[0] < started[0])
    }

    enum Way: CaseIterable { case dismissed, timer, serverAway, closed, another, signedOut }

    /// It goes with its card, and what the server converts for it ends. A Stopped report would end that too, and what
    /// really plays with it. For a file, as the dismissed one is here, there is nothing to end.
    @Test(arguments: Way.allCases) func itGoesWithItsCard(_ way: Way) async throws {
        let conversions = way == .dismissed ? 0 : 1
        let stage = try await Stage(converts: conversions > 0)
        let first = try await stage.playWithNextOpen()
        let film = stage.made[0].engine
        let next = stage.made[1].engine
        switch way {
        case .dismissed: first.session.cancelUpNext()
        case .timer: first.session.setSleepTimer(.endOfTitle)
        case .serverAway:
            stage.library.health.recordHome(checked: ["s1"], failed: ["s1"])
            try #require(stage.library.failingIDs == ["s1"])
        case .closed: stage.library.closePlayer()
        case .another: await stage.library.play(Stage.title("c"))
        case .signedOut: await stage.app.signOut(try #require(stage.library.accounts.first))
        }
        await stage.waits { next.closed && stage.ended("b").count >= conversions }
        #expect(stage.reports("b") == 0 && !next.played && stage.ended("a").isEmpty)
        switch way {
        case .dismissed, .timer, .serverAway:
            #expect(film.played && !film.closed && stage.made.count == 2, "the one before it plays on")
        case .another:
            await stage.waits { stage.made.last?.engine.played == true }
            #expect(film.closed && stage.made.count == 3 && stage.library.activePlayer?.item?.id == "c")
        case .signedOut:
            let left = try #require(stage.transport.requests.firstIndex { $0.url?.path == "/Sessions/Logout" })
            #expect(try #require(stage.ended("b").first) < left, "asked for with the sign-in still there")
        case .closed: #expect(film.closed)
        }
        for _ in 0..<50 { await Task.yield() }
        #expect(stage.ended("b").count == conversions)
    }

    /// The next file can take longer than the credits. It was on its way, and is not begun again.
    @Test func oneStillOpeningIsTakenOverAsItIs() async throws {
        let stage = try await Stage()
        stage.opensSlowly = true
        let first = try await stage.playWithNextOpen()
        let next = stage.made[1].engine
        first.session.play()
        await stage.waits { stage.library.activePlayer?.engine === next }
        #expect(!next.played && !next.closed)
        next.send(.landed)
        await stage.waits { next.played }
        #expect(stage.made.count == 2 && stage.asked("/PlaybackInfo", "b").count == 1)
    }

    enum Change: CaseIterable { case quality, sound, timer }

    /// Something was picked since that the next title goes by: it opens anew, as it would have without a card.
    @Test(arguments: Change.allCases) func oneOpenedForSomethingElseOpensAnew(_ change: Change) async throws {
        let stage = try await Stage()
        let first = try await stage.playWithNextOpen()
        switch change {
        case .quality: stage.library.quality = .limit(3_000_000)
        case .sound: stage.prefs.defaults.set(true, forKey: Preferences.Key.nightAudio.rawValue)
        case .timer: stage.library.sleepTimer = SleepTimer(choice: .minutes(30), until: .now + 1_800)
        }
        first.session.play()
        await stage.waits { stage.made.last?.engine.played == true }
        try #require(stage.made.count == 3)
        #expect(stage.made[1].engine.closed && !stage.made[1].engine.played)
        #expect(!stage.made[2].media.opensSilently && stage.library.activePlayer?.engine === stage.made[2].engine)
        let limits = Fixture.limits(asked: stage.asked("/PlaybackInfo", "b").map { stage.transport.requests[$0] })
        #expect(limits.count == 2 && (limits[1] == 3_000_000) == (change == .quality))
    }

    /// Nobody pays for a title they may not watch before the credits, nor on a line that costs, and never for two.
    @Test func onlyOneAndOnlyWithTheCard() async throws {
        let stage = try await Stage()
        let first = try await stage.play(to: 100)
        try await Task.sleep(for: .milliseconds(600))
        #expect(stage.made.count == 1 && stage.asked("/PlaybackInfo", "b").isEmpty)

        let asked = Locked(false)
        stage.library.ahead.isLineFree = {
            asked.value = true
            return false
        }
        stage.made[0].engine.send(.time(2_980, duration: 3_000, buffered: 3_000))
        try #require(first.session.upNext?.id == "b")
        await stage.waits { asked.value }
        try await Task.sleep(for: .milliseconds(100))
        #expect(stage.made.count == 1 && stage.asked("/PlaybackInfo", "b").isEmpty)

        stage.library.ahead.isLineFree = { true }
        func look() -> Task<Void, Never> {
            Task { await stage.library.openAhead(Stage.film("b"), beside: first) }
        }
        let one = look()
        await stage.waits { stage.made.count == 2 && stage.made[1].engine.started != nil }
        let two = look()
        await stage.waits { stage.made.count == 3 && stage.made[2].engine.started != nil }
        #expect(stage.made.map(\.engine.closed) == [false, true, false])
        stage.library.closePlayer()
        await one.value
        await two.value
        #expect(stage.made.allSatisfy { $0.engine.closed })
    }

    /// The window of the title before goes a moment after the next one's is there: it took that one's name off the
    /// Mac's Now Playing, or put its own back as its picture came.
    @Test func nowPlayingIsTheOneShown() {
        func player(_ id: String) -> PlayerModel {
            let copy = PlayableCopy(
                serverID: "s1", serverName: "Bristol", itemID: id, source: MediaSource(id: id, container: "mkv"))
            let client = JellyfinClient(
                baseURL: URL(string: "https://server.invalid")!,
                identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
                transport: FakeTransport { _ in (204, Data()) })
            return PlayerModel(copy: copy, client: client, start: .resume(nil), title: "Film \(id)")
        }
        let (a, b) = (player("a"), player("b"))
        let (last, next) = (NowPlaying(), NowPlaying())
        var shown: String? { MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyTitle] as? String }
        last.attach(a, images: nil)
        next.attach(b, images: nil)
        last.update()
        #expect(shown == "Film b")
        last.detach()
        #expect(shown == "Film b")
        next.detach()
        next.update()
        #expect(shown == nil)
    }
}
