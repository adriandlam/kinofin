import AVFoundation
import Foundation
import KinofinTestSupport
import Synchronization
import Testing

@testable import KinofinKit
@testable import KinofinModels

/// Counts the server's speed tests; everything else is `inner`'s to answer.
private final class CountedLine: BitrateTestTransport {
    let inner: any HTTPTransport
    let tests = Mutex(0)

    init(_ inner: any HTTPTransport) { self.inner = inner }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { try await inner.send(request) }

    func bitrateTestChunks(_ request: URLRequest) -> AsyncThrowingStream<Int, any Error> {
        tests.withLock { $0 += 1 }
        return AsyncThrowingStream { $0.finish() }
    }
}

/// The title on the Up Next card, opened beside the one playing (`TouchPlayerModel.openAhead`).
@MainActor @Suite struct OpenedAheadTests {
    /// The phone's playback with a server that knows two films, and players that only say what they are told.
    @MainActor private final class Stage {
        let playback: TouchPlayback, transport: FakeTransport, gate: GatedTransport, client: JellyfinClient
        let line: CountedLine
        let prefs = Preferences(defaults: testDefaults(suiteName: "opened-ahead-\(UUID())")!)
        var mpv: [(media: MPVMedia, engine: FakeEngine)] = [], players = 0
        /// From the second film on, opening takes longer than anybody waits for it out of sight.
        var opensSlowly = false
        /// A film as its server lists it.
        private let film: (_ id: String) -> BaseItem

        /// `converts`: the files play nowhere as they are. `mp4`: Apple's player plays them.
        /// `speed`: without it no film asks for a speed test.
        init(
            converts: Bool = false, mp4: Bool = false, container: String = "mkv", isHDR: Bool = false,
            bitrates: [String: Int] = [:], speed: ServerSpeed? = nil
        ) throws {
            playback = TouchPlayback(serverSpeed: speed)
            let film = { Stage.film($0, container: container, isHDR: isHDR, bitrate: bitrates[$0]) }
            self.film = film
            let films = Dictionary(
                uniqueKeysWithValues: try ["a", "b"].map { ("/Items/\($0)", try JSONEncoder().encode(film($0))) })
            transport = FakeTransport { request in
                let path = request.url?.path ?? ""
                if let film = films[path] { return (200, film) }
                guard path.hasSuffix("/PlaybackInfo") else { return (204, Data()) }
                let id = path.split(separator: "/")[1]
                // Only mpv plays an MKV as it is: its profile is the one that draws a file's own subtitles.
                let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                let plays = !converts && (mp4 || body.contains("Embed"))
                let file =
                    #"{"MediaSources":[{"Id":"\#(id)","Container":"\#(mp4 ? "mp4" : "mkv")","SupportsDirectPlay":\#(plays),"#
                    + #""TranscodingUrl":"/Videos/\#(id)/master.m3u8?TranscodeReasons=ContainerNotSupported"}],"PlaySessionId":"play-\#(id)"}"#
                return (200, Data(file.utf8))
            }
            gate = GatedTransport(transport)
            line = CountedLine(gate)
            client = JellyfinClient(
                baseURL: URL(string: "https://server.invalid")!,
                identity: ClientIdentity(deviceID: "p", deviceName: "Phone"),
                token: "t", userID: "u", transport: line)
            playback.makeModel = { [unowned self] copy, item, client, start, prefs in
                TouchPlayerModel(
                    copy: copy, item: item, client: client, start: start, prefs: prefs,
                    sleep: { [slowly = self.opensSlowly] in
                        if !slowly || $0 != KeepUpOffer.stallLimit { try await Task.sleep(for: $0) }
                    },
                    makePlayer: { _ in
                        self.players += 1
                        return AVPlayer()
                    },
                    makeMPV: {
                        let engine = FakeEngine(answers: true)
                        engine.holdsLanding = self.opensSlowly
                        self.mpv.append(($0, engine))
                        return engine
                    })
            }
        }

        static func film(
            _ id: String, container: String = "mkv", isHDR: Bool = false, bitrate: Int? = nil
        ) -> BaseItem {
            var item = BaseItem(id: id, name: id, serverID: "s", type: "Movie")
            item.runTimeTicks = 3_000 * PlaybackClock.tick
            item.chapters = [
                Chapter(startPositionTicks: 0, name: "Low Tide"),
                Chapter(startPositionTicks: PlaybackClock.ticks(600), name: "The Harbour"),
            ]
            let hdr = MediaStream(type: .video, index: 0, codec: "hevc", videoRange: "HDR", videoRangeType: "HDR10")
            item.mediaSources = [
                MediaSource(
                    id: id, container: container, supportsDirectPlay: true, mediaStreams: isHDR ? [hdr] : [],
                    bitrate: bitrate)
            ]
            return item
        }

        /// Film a plays, b after it; at `seconds` of it, loaded to its end or `buffered`.
        func play(to seconds: Double, buffered: Double = 3_000) async throws -> TouchPlayerModel {
            await playback.play(
                MergedItem(id: "a", copies: [ItemCopy(serverID: "s", item: Stage.film("a"))]), explicit: nil,
                start: .resume(0),
                servers: [SignedInServer(id: "s", name: "Bristol", client: client)], down: [],
                display: DisplayCapabilities(supportsHDR: false, maxHeight: 1080), prefs: prefs,
                queue: [ItemCopy(serverID: "s", item: Stage.film("b"))])
            let model = try #require(playback.player)
            await model.start()
            mpv.first?.engine.send(.time(seconds, duration: 3_000, buffered: buffered))
            return model
        }

        /// Film `id`'s page stands open, until the task is cancelled.
        func stands(_ id: String) -> Task<Void, Never> {
            let film = film(id)
            let copy = PlayableCopy(serverID: "s", serverName: "Bristol", itemID: id, source: film.mediaSources![0])
            let title = MergedItem(id: id, copies: [ItemCopy(serverID: "s", item: film)])
            return Task {
                await playback.openFirst(
                    copy, of: title, servers: [SignedInServer(id: "s", name: "Bristol", client: client)], prefs: prefs) { _ in }
            }
        }

        /// Play on film `id`'s page.
        func play(_ id: String = "a", onCellular: Bool = false) async throws -> TouchPlayerModel {
            await playback.play(
                MergedItem(id: id, copies: [ItemCopy(serverID: "s", item: film(id))]), explicit: nil,
                start: .resume(nil), servers: [SignedInServer(id: "s", name: "Bristol", client: client)], down: [],
                display: DisplayCapabilities(supportsHDR: false, maxHeight: 1080), prefs: prefs)
            let model = try #require(playback.player)
            if onCellular { model.useQuality(onCellular: true) }
            await model.start()
            return model
        }

        /// Where a request to `path` about `id` stands among all of them.
        func asked(_ path: String, _ id: String) -> [Int] {
            transport.requests.enumerated().filter { _, request in
                let asked = request.url?.path ?? ""
                let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                return asked.hasSuffix(path) && (asked.contains("/\(id)/") || body.contains(#""ItemId":"\#(id)""#))
            }.map(\.offset)
        }
    }

    /// Opened at the switch, the picture was gone for as long as the next file took to open. Its card is up for seconds
    /// before that. The server hears of the two in order.
    @Test func theTitleOnTheCardIsOpenBeforeItsTurn() async throws {
        let stage = try Stage()
        let first = try await stage.play(to: 2_980)
        await waitUntil { stage.mpv.count == 2 && stage.mpv[1].engine.started != nil }
        #expect(first.upNext?.id == "b")
        #expect(stage.mpv[1].engine.started == 0 && !stage.mpv[1].engine.played, "paused, out of sight")
        #expect(
            stage.mpv[0].media.loadsAhead == nil && stage.mpv[1].media.loadsAhead != nil,
            "a little of it, not all there is room for")
        #expect(
            !stage.mpv[0].media.opensSilently && stage.mpv[1].media.opensSilently,
            "gone with its card, it would take the sound of the one playing along")
        let questions = stage.asked("/PlaybackInfo", "b").count
        try await Task.sleep(for: .milliseconds(100))

        first.session.play()
        await waitUntil { stage.playback.player?.item.id == "b" }
        let second = try #require(stage.playback.player)
        #expect(stage.mpv[0].engine.closed && !stage.mpv[1].engine.closed)
        await second.start()
        #expect(second.engine === stage.mpv[1].engine && stage.mpv.count == 2, "taken over, not opened again")
        await waitUntil { stage.mpv[1].engine.played }
        #expect(stage.asked("/PlaybackInfo", "b").count == questions)
        let stopped = try #require(stage.asked("/Sessions/Playing/Stopped", "a").first)
        let started = try #require(stage.asked("/Sessions/Playing", "b").first)
        #expect(stopped < started, "or the end of the one would end the other")
        await stage.playback.close()
    }

    /// Its server was asked for the whole film twice: for Play, and a moment later for its chapters and scene previews.
    @Test func aStartReadsItsTitleOnce() async throws {
        let stage = try Stage()
        let model = try await stage.play()
        await waitUntil { !model.extras.chapters.isEmpty }
        #expect(stage.transport.requests.count { $0.url?.path == "/Items/a" } == 1)
        await stage.playback.close()
    }

    /// A film of up to 4 Mbit/s starts without a speed test, and its card made one all the same. A heavier one is
    /// tested there, as is one that doesn't say how heavy it is, or the switch would wait for it.
    @Test(arguments: [3_000_000, 8_000_000, nil]) func whatStartsUntestedIsNotTestedAtTheCredits(
        bitrate: Int?
    ) async throws {
        let speed = ServerSpeed()
        speed.path = "cellular"
        var bitrates = ["a": 3_000_000]
        bitrates["b"] = bitrate
        let stage = try Stage(bitrates: bitrates, speed: speed)
        // Still loading, so the next one isn't opened yet: what is asked for now is the card's doing.
        let first = try await stage.play(to: 2_980, buffered: 2_990)
        let tests = bitrate == 3_000_000 ? 0 : 1
        await waitUntil {
            first.upNext?.id == "b" && stage.transport.requests.contains { $0.url?.path == "/Items/b" }
                && stage.line.tests.withLock { $0 } == tests
        }

        first.session.play()
        await waitUntil { stage.playback.player?.item.id == "b" }
        await stage.playback.player?.start()
        #expect(stage.line.tests.withLock { $0 } == tests)
        await stage.playback.close()
    }

    /// The same limit for both networks holds for a file played as it is on cellular alone. Opened on Wi-Fi while its page
    /// stood, it went on there whole.
    @Test(arguments: [false, true]) func whatWiFiOpenedKeepsToCellularsLimit(onCellular: Bool) async throws {
        let stage = try Stage()
        for key in [Preferences.Key.maxBitrate, .cellularMaxBitrate] {
            stage.prefs.defaults.set(8_000_000, forKey: key.rawValue)
        }
        let page = stage.stands("a")
        await waitUntil { stage.mpv.first?.engine.started != nil }
        try await Task.sleep(for: .milliseconds(100))
        let model = try await stage.play("a", onCellular: onCellular)
        #expect(stage.mpv[0].engine.closed == onCellular && (model.engine === stage.mpv[0].engine) != onCellular)
        #expect((Fixture.limits(asked: stage.transport.requests).last == 8_000_000) == onCellular)
        page.cancel()
        await stage.playback.close()
    }

    /// Watching the credits after all: the player beside it goes with the card, and with the player.
    @Test(arguments: [false, true]) func itGoesWithTheCard(closed: Bool) async throws {
        let stage = try Stage()
        let first = try await stage.play(to: 2_980)
        await waitUntil { stage.mpv.count == 2 && stage.mpv[1].engine.started != nil }
        try await Task.sleep(for: .milliseconds(100))
        if closed { await stage.playback.close() } else { first.session.cancelUpNext() }
        await waitUntil { stage.mpv[1].engine.closed }
        #expect(stage.mpv[0].engine.closed == closed)
        await stage.playback.close()
    }

    /// Play on a page that has stood open: what it starts is there, silent until then.
    @Test func aPagesTitleIsOpenBeforePlay() async throws {
        let stage = try Stage()
        let page = stage.stands("a")
        await waitUntil { stage.mpv.first?.engine.started != nil }
        #expect(stage.mpv[0].media.opensSilently && stage.mpv[0].media.loadsAhead != nil && !stage.mpv[0].engine.played)
        try await Task.sleep(for: .milliseconds(100))
        let first = try await stage.play()
        #expect(first.engine === stage.mpv[0].engine && stage.mpv.count == 1, "taken over, not opened again")
        await waitUntil { stage.mpv[0].engine.played }
        // The page goes under the player: what it opened is the player's now.
        page.cancel()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!stage.mpv[0].engine.closed && stage.asked("/PlaybackInfo", "a").count <= 2)
        await stage.playback.close()
    }

    /// A film in Picture in Picture has the line for itself: what a page reads ahead waits for its end, or goes with it.
    @Test func whatIsReadAheadWaitsForTheFilmThatPlays() async throws {
        let stage = try Stage()
        #expect(await stage.playback.waitsForLine())
        _ = try await stage.play(to: 10)
        var read = false
        let (stays, leaves) = (
            Task {
                read = await stage.playback.waitsForLine()
            }, Task { await stage.playback.waitsForLine() }
        )
        try await Task.sleep(for: .milliseconds(50))
        leaves.cancel()
        #expect(await !leaves.value && !read)
        await stage.playback.close()
        await stays.value
        #expect(read)
    }

    /// Play comes while it is still on its way: it isn't begun again.
    @Test func playJoinsWhatIsOnItsWay() async throws {
        let stage = try Stage()
        let gate = stage.gate
        gate.hold { $0.url?.path.hasSuffix("/PlaybackInfo") == true }
        let page = stage.stands("a")
        await gate.untilHeld()
        let playing = Task { try await stage.play() }
        await waitUntil { stage.playback.player != nil }
        page.cancel()
        gate.open()
        let first = try await playing.value
        #expect(stage.mpv.count == 1 && first.engine === stage.mpv[0].engine && !stage.mpv[0].engine.closed)
        #expect(stage.asked("/PlaybackInfo", "a").count <= 2)
        await stage.playback.close()
    }

    /// The page is left while its film is still being asked for: no player is made for it.
    @Test func aPageThatIsLeftOpensNothing() async throws {
        let stage = try Stage()
        stage.gate.hold { $0.url?.path.hasSuffix("/PlaybackInfo") == true }
        let page = stage.stands("a")
        await stage.gate.untilHeld()
        page.cancel()
        try await Task.sleep(for: .milliseconds(20))
        stage.gate.open()
        await page.value
        #expect(stage.mpv.isEmpty && stage.players == 0)
    }

    /// Apple's player loads all it can get, so a page waits with it for Play. For an MP4 the server isn't even asked.
    /// An MKV is Apple's player's only where it is HDR.
    @Test(arguments: ["mkv", "mov,mp4,m4a,3gp,3g2,mj2"])
    func aPageOpensNothingInApplesPlayer(container: String) async throws {
        let stage = try Stage(mp4: true, container: container, isHDR: container == "mkv")
        await stage.stands("a").value
        #expect(stage.asked("/PlaybackInfo", "a").isEmpty == (container != "mkv"))
        #expect(stage.players == 0 && stage.mpv.isEmpty)
        let first = try await stage.play()
        #expect(stage.players == 1 && first.engineKind == .avPlayer)
        await stage.playback.close()
    }

    /// Left again, or another title played: it goes, and nothing was ever said to a server about it.
    @Test(arguments: [false, true]) func itGoesWithThePage(another: Bool) async throws {
        let stage = try Stage()
        let page = stage.stands("a")
        await waitUntil { stage.mpv.first?.engine.started != nil }
        try await Task.sleep(for: .milliseconds(100))
        if another { _ = try await stage.play("b") } else { page.cancel() }
        await waitUntil { stage.mpv[0].engine.closed }
        #expect(stage.asked("/Sessions/Playing", "a").isEmpty && stage.asked("/Sessions/Playing/Stopped", "a").isEmpty)
        await stage.playback.close()
        page.cancel()
    }

    /// Before the card nothing is opened, nor what the server would have to convert.
    @Test func aConversionWaitsForItsTurn() async throws {
        let stage = try Stage()
        _ = try await stage.play(to: 1_000)
        #expect(stage.mpv.count == 1)
        #expect(stage.asked("/PlaybackInfo", "b").isEmpty)
        await stage.playback.close()

        let converts = try Stage(converts: true)
        _ = try await converts.play(to: 2_980)
        let first = try #require(converts.playback.player)
        let opened = converts.players
        first.session.onUpNext?(Stage.film("b"))
        await waitUntil { !converts.asked("/PlaybackInfo", "b").isEmpty || first.upNext == nil }
        try await Task.sleep(for: .milliseconds(200))
        #expect(converts.players == opened && converts.mpv.isEmpty)
        await converts.playback.close()
    }

    /// One that takes long to open goes on from where it is: closed and begun again at its Play, the wait was twice as long.
    @Test func oneStillLoadingIsTakenOver() async throws {
        let stage = try Stage()
        let first = try await stage.play(to: 1_000)
        stage.opensSlowly = true
        stage.mpv[0].engine.send(.time(2_980, duration: 3_000, buffered: 3_000))
        await waitUntil { stage.mpv.count == 2 && stage.mpv[1].engine.started != nil }
        try await Task.sleep(for: .milliseconds(200))
        #expect(!stage.mpv[1].engine.closed)
        first.session.play()
        await waitUntil { stage.playback.player?.item.id == "b" }
        let second = try #require(stage.playback.player)
        await second.start()
        #expect(second.engine === stage.mpv[1].engine && stage.mpv.count == 2)
        stage.mpv[1].engine.send(.landed)
        await waitUntil { stage.mpv[1].engine.played }
        #expect(stage.mpv[1].engine.played)
        await stage.playback.close()
    }

    /// Its server signs in another way by then: it is opened anew, and still tells the server after the one before has.
    @Test func whateverPlaysNextIsToldAfterTheLastOne() async throws {
        let stage = try Stage()
        let first = try await stage.play(to: 2_980)
        await waitUntil { stage.mpv.count == 2 && stage.mpv[1].engine.started != nil }
        try await Task.sleep(for: .milliseconds(100))
        let other = JellyfinClient(
            baseURL: stage.client.baseURL, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "new",
            userID: "u", transport: stage.gate)
        stage.playback.currentServers = { _ in [SignedInServer(id: "s", name: "Bristol", client: other)] }
        stage.gate.hold { $0.url?.path.hasSuffix("/Sessions/Playing/Stopped") == true }
        first.session.play()
        await waitUntil { stage.playback.player?.item.id == "b" }
        let second = try #require(stage.playback.player), starting = Task { await second.start() }
        await waitUntil { stage.mpv.count == 3 && stage.mpv[1].engine.closed }
        await stage.gate.untilHeld()
        try await Task.sleep(for: .milliseconds(200))
        #expect(stage.asked("/Sessions/Playing", "b").isEmpty, "the end of the one would end the other")
        stage.gate.open()
        await starting.value
        await waitUntil { !stage.asked("/Sessions/Playing", "b").isEmpty }
        #expect(stage.asked("/Sessions/Playing", "b").count == 1)
        await stage.playback.close()
    }

    /// Another quality chosen since, or other subtitles for the show: it is opened as it is wanted now.
    @Test func anotherPickSinceOpensItAnew() async throws {
        let stage = try Stage()
        let first = try await stage.play(to: 2_980)
        await waitUntil { stage.mpv.count == 2 && stage.mpv[1].engine.started != nil }
        try await Task.sleep(for: .milliseconds(100))
        stage.prefs.defaults.set(4_000_000, forKey: Preferences.Key.maxBitrate.rawValue)
        first.session.play()
        await waitUntil { stage.playback.player?.item.id == "b" }
        let second = try #require(stage.playback.player)
        await second.start()
        #expect(stage.mpv[1].engine.closed && second.engine != nil && second.engine !== stage.mpv[1].engine)
        await stage.playback.close()
    }
}
