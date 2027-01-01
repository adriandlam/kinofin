import AVFoundation
import Foundation
import KinofinTestSupport
import Synchronization
import Testing

@testable import KinofinKit
@testable import KinofinModels

/// A TV channel in the player of the iPhone and iPad, with a server that keeps count and a clock the test moves.
@MainActor @Suite struct LivePlayerPhoneTests {
    private static let sentence = "Harbour News has no signal, or Open Films has no free tuner."

    /// How the server answers a question that opens a channel.
    private enum Tuner { case free, busy, silent, signedOut }
    private final class TunerNow: Sendable {
        private let value = Mutex(Tuner.free)
        var now: Tuner {
            get { value.withLock { $0 } }
            set { value.withLock { $0 = newValue } }
        }
    }

    @MainActor private final class Stage {
        let clock = ManualClock()
        let tuner = TunerNow()
        let server: FakeTransport, gate: GatedTransport, client: JellyfinClient
        /// Its own for each test: what is owed to a server outlives one.
        let id = UUID().uuidString
        let prefs = Preferences(defaults: testDefaults(suiteName: "live-phone-\(UUID())")!)
        let playback = TouchPlayback()
        var engines: [FakeEngine] = []
        var media: [MPVMedia] = []
        var players: [URL] = []
        var holdsLanding = false
        /// Whether the engine before had let go of its line as each mpv was made.
        var alone: [Bool] = []
        /// How many sessions the server knew to be over by then.
        var over: [Int] = []
        var ended = 0
        var awake = 0

        /// `guide`: programs by name, with the minutes they start and end at. `answers`: whose recorded answers it has.
        init(
            host: String = "open.example.com", guide: [(String, Double, Double)] = [], answers: String = "h264-aac"
        ) {
            let begin = clock.date
            let programs = guide.map { name, start, end in
                [
                    "ChannelId": "c1", "Name": name, "StartDate": (begin + start * 60).formatted(.iso8601),
                    "EndDate": (begin + end * 60).formatted(.iso8601),
                ]
            }
            server = FakeTransport { [tuner, id] request in
                switch request.url!.path {
                case "/System/Info/Public":
                    return (200, Data(#"{"Id":"\#(id)","ServerName":"Open Films","Version":"12.4.0"}"#.utf8))
                case "/LiveTv/Programs": return (200, try JSONEncoder().encode(["Items": programs]))
                case "/Items/film": return (200, try JSONEncoder().encode(Stage.film))
                case "/Items/film/PlaybackInfo": return (200, Fixture.data("playbackinfo-direct.json"))
                case let path where path.hasSuffix("/PlaybackInfo"):
                    let sent = Stage.body(request)
                    if sent["LiveStreamId"] == nil {
                        switch tuner.now {
                        case .free: break
                        // A 500 is asked once more after two real seconds (`ChannelTunerTests`).
                        case .busy: return (503, Data())
                        case .silent: throw URLError(.networkConnectionLost)
                        case .signedOut: return (401, Data())
                        }
                    }
                    let asked = sent["EnableDirectPlay"] as? Bool == true ? "mpv" : "live-ts"
                    return (200, Fixture.data("livetv-playbackinfo-\(answers)-\(asked).json"))
                default: return (204, Data())
                }
            }
            gate = GatedTransport(server)
            client = JellyfinClient(
                baseURL: URL(string: "https://\(host)")!,
                identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "t", userID: "u", transport: gate)
            // Kept alive by its own closures: a Close still on its way as a test ends comes back to them.
            playback.makeModel = { [self] in made($0, $1, $2, $3, $4) }
            playback.staysAwake = { [self] in
                awake += 1
                return { self.awake -= 1 }
            }
        }

        nonisolated static var film: BaseItem {
            var item = BaseItem(id: "film", name: "The Long Voyage", serverID: "s", type: .movie)
            item.runTimeTicks = 3_000 * PlaybackClock.tick
            item.mediaSources = [MediaSource(id: "film", container: "mp4", supportsDirectPlay: true)]
            return item
        }

        let channel = BaseItem(id: "c1", name: "Harbour News", serverID: "s", type: .channel)

        private func made(
            _ copy: PlayableCopy, _ item: BaseItem, _ client: JellyfinClient, _ start: PlaybackStart,
            _ prefs: Preferences, mpv: Bool = true
        ) -> TouchPlayerModel {
            let make: @MainActor (MPVMedia) -> any PlaybackEngine = { [self] in
                alone.append(ended == engines.count)
                over.append(count("stopped"))
                let engine = FakeEngine(answers: true)
                engine.whileEnding = { self.ended += 1 }
                engine.holdsLanding = holdsLanding
                media.append($0)
                engines.append(engine)
                return engine
            }
            return TouchPlayerModel(
                copy: copy, item: item, client: client, start: start, prefs: prefs, sleep: clock.sleep,
                makePlayer: { [self] url in
                    players.append(url)
                    return AVPlayer()
                }, makeMPV: mpv ? make : nil, now: { [clock] in clock.date })
        }

        func model(mpv: Bool = true) -> TouchPlayerModel {
            let copy = ItemCopy(serverID: id, item: channel)
            return made(.channel(copy, serverName: "Open Films"), channel, client, .exact(0), prefs, mpv: mpv)
        }

        /// Through `TouchPlayback`, as Play on a page does.
        func play(_ item: BaseItem? = nil) async throws -> TouchPlayerModel {
            let item = item ?? channel
            await playback.play(
                MergedItem(id: item.id, copies: [ItemCopy(serverID: id, item: item)]), explicit: nil,
                start: .resume(nil), servers: [SignedInServer(id: id, name: "Open Films", client: client)], down: [],
                display: DisplayCapabilities(supportsHDR: false, maxHeight: 1080), prefs: prefs)
            return try #require(playback.player)
        }

        /// Lets what is due by now happen, then moves the clock on.
        func pass(_ seconds: Int, by step: Int = 10) async {
            for at in stride(from: 0, to: seconds, by: step) {
                try? await Task.sleep(for: .milliseconds(12))
                clock.advance(.seconds(min(step, seconds - at)))
            }
            try? await Task.sleep(for: .milliseconds(40))
        }

        /// Moves the clock on until it has happened: on a busy machine a wait may begin late, and then ends late.
        func pass(until done: () -> Bool) async {
            for _ in 0..<200 where !done() { await pass(5) }
        }

        /// Moves the clock on once somebody waits for `length` seconds of it. For a wait the test counts by the second.
        func advance(_ seconds: Int, past length: Int) async {
            await waitUntil { self.clock.sleeps(for: .seconds(length)) }
            clock.advance(.seconds(seconds))
        }

        nonisolated static func body(_ request: URLRequest) -> [String: Any] {
            (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:]
        }

        /// What the server was told, in order. "open" takes a tuner, "ask" is about the channel held already.
        var log: [String] {
            server.requests.compactMap { request in
                switch request.url!.path {
                case "/LiveStreams/Close": "close"
                case "/Sessions/Playing": "started"
                case "/Sessions/Playing/Progress": "progress"
                case "/Sessions/Playing/Stopped": "stopped"
                case "/Sessions/Logout": "logout"
                case "/Items/c1/PlaybackInfo": Self.body(request)["LiveStreamId"] == nil ? "open" : "ask"
                default: nil
                }
            }
        }
        func count(_ what: String) -> Int { log.count { $0 == what } }
        func sent(_ path: String) -> [[String: Any]] {
            server.requests.filter { $0.url!.path == path }.map(Self.body)
        }
    }

    /// Playing, with its first report gone.
    private func playing(_ stage: Stage) async -> TouchPlayerModel {
        let model = stage.model()
        await model.start()
        #expect(model.isPlaying && model.error == nil)
        return model
    }

    @Test func aChannelOpensInMPV() async throws {
        let stage = Stage()
        let model = await playing(stage)
        #expect(stage.count("open") == 1 && stage.count("ask") == 0 && stage.count("close") == 0)
        let media = try #require(stage.media.first)
        let query = URLComponents(url: media.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(media.isLive && media.url.path.hasSuffix("/stream"))
        #expect(query.contains { $0.name == "liveStreamId" && $0.value?.isEmpty == false })
        #expect(stage.engines.count == 1 && stage.engines[0].started == 0 && stage.engines[0].rate == 1)
        #expect(model.engineKind == .mpv && model.streams.isEmpty && model.duration == 0 && !model.showsSpinner)
        await model.stop()
    }

    @Test func reportsCarryTheID() async throws {
        let stage = Stage()
        let model = await playing(stage)
        stage.engines[0].send(.time(300, duration: 300, buffered: 306))
        #expect(model.duration == 0)
        await model.reporter.progress()
        let reports = stage.sent("/Sessions/Playing") + stage.sent("/Sessions/Playing/Progress")
        #expect(reports.count >= 2)
        for report in reports {
            #expect((report["LiveStreamId"] as? String)?.isEmpty == false)
            #expect(report["PositionTicks"] as? Int == 0 && report["CanSeek"] as? Bool == false)
        }
        await model.stop()
    }

    /// The screen is gone at once: neither answer has come as `stop` returns.
    @Test func closingIsStoppedThenClose() async throws {
        let stage = Stage()
        let model = await playing(stage)
        stage.gate.hold { ["/Sessions/Playing/Stopped", "/LiveStreams/Close"].contains($0.url!.path) }
        await model.stop()
        #expect(stage.engines[0].closed && stage.count("stopped") == 0)
        await stage.gate.untilHeld()
        stage.gate.open()
        await waitUntil { stage.count("close") == 1 }
        #expect(stage.log.suffix(2) == ["stopped", "close"])
        #expect(try #require(stage.sent("/Sessions/Playing/Stopped").first)["LiveStreamId"] == nil)
        await stage.pass(60)
        #expect(stage.count("close") == 1)
    }

    @Test func aLateProgressComesBeforeStopped() async throws {
        let stage = Stage()
        let model = await playing(stage)
        await model.reporter.progress()
        stage.gate.hold { $0.url!.path == "/Sessions/Playing/Progress" }
        model.reportNow()
        await stage.gate.untilHeld()
        await model.stop()
        try await Task.sleep(for: .milliseconds(50))
        #expect(stage.count("stopped") == 0)
        stage.gate.open()
        await waitUntil { stage.count("close") == 1 && stage.count("stopped") == 1 }
        // The Close waits a real second for Stopped, which a busy machine may take: `closingIsStoppedThenClose`.
        #expect(stage.log.filter { $0 != "close" }.suffix(2) == ["progress", "stopped"])
    }

    @Test func closedBeforeItOpened() async throws {
        let stage = Stage()
        let model = stage.model()
        stage.gate.hold { $0.url!.path.hasSuffix("PlaybackInfo") }
        let start = Task { await model.start() }
        await stage.gate.untilHeld()
        await model.stop()
        stage.gate.open()
        await start.value
        await waitUntil { stage.count("close") == 1 }
        #expect(stage.log == ["open", "close"] && stage.engines.isEmpty && model.error == nil)
    }

    @Test func closedBeforeThePicture() async throws {
        let stage = Stage()
        stage.holdsLanding = true
        let model = stage.model()
        await model.start()
        await model.stop()
        await waitUntil { stage.count("close") == 1 }
        await stage.pass(60)
        #expect(stage.count("open") == 1 && stage.count("close") == 1 && model.error == nil)
    }

    @Test func pausedItGoesOnReporting() async throws {
        let stage = Stage()
        let model = await playing(stage)
        model.togglePlayback()
        await waitUntil { stage.sent("/Sessions/Playing/Progress").last?["IsPaused"] as? Bool == true }
        await stage.pass(600)
        // A film's reports end after three minutes. One for each step would ask too much of a busy machine.
        let before = stage.count("progress")
        for _ in 0..<60 where stage.count("progress") < before + 3 { await stage.pass(10) }
        #expect(stage.count("progress") >= before + 3)
        #expect(stage.count("stopped") == 0 && stage.count("close") == 0 && !model.isPlaying)
        await model.stop()
    }

    private enum Pause: CaseIterable { case byHand, sleepTimer, engine }

    @Test(arguments: Pause.allCases) private func pausedHalfAnHourItIsLetGo(_ pause: Pause) async throws {
        let stage = Stage()
        let model = await playing(stage)
        switch pause {
        case .byHand: model.togglePlayback()
        case .engine: stage.engines[0].send(.state(.paused))
        case .sleepTimer:
            model.session.setSleepTimer(.minutes(15))
            await stage.advance(900, past: 900)
            await waitUntil { model.session.asleep }
        }
        #expect(!model.isPlaying)
        await stage.pass(1_700, by: 100)
        #expect(stage.count("close") == 0)
        await stage.pass(120)
        await waitUntil { stage.count("close") == 1 }
        #expect(!model.showsPlaying && !model.showsSpinner && !model.recovering && model.error == nil)
        #expect(!stage.engines[0].closed, "the last picture stays")
        // Nothing opens it again by itself: no other network, no other quality.
        await model.chooseQuality(.limit(4_000_000))
        stage.engines[0].send(.failed)
        await stage.pass(300, by: 20)
        #expect(stage.count("open") == 1 && stage.count("close") == 1 && stage.count("ask") == 0)
        await model.stop()
        #expect(stage.count("close") == 1)
    }

    @Test func playOpensItAtLive() async throws {
        let stage = Stage()
        let model = await playing(stage)
        model.togglePlayback()
        await stage.pass(60)
        #expect(model.live?.isBehind == true)
        model.togglePlayback()
        #expect(model.isPlaying && model.live?.isBehind == true, "it goes on where it was")
        #expect(stage.engines.count == 1)
        model.leaveChannel()
        #expect(!model.showsPlaying && !model.showsSpinner)
        // The rest of the stream that was given back, running out.
        stage.engines[0].send(.time(900, duration: nil, buffered: 900))
        stage.engines[0].send(.state(.playing))
        #expect(model.time != 900 && !model.isPlaying && !model.showsPlaying)
        model.togglePlayback()
        #expect(model.showsPlaying && model.showsSpinner)
        await waitUntil { model.isPlaying }
        #expect(stage.engines.count == 2 && stage.engines[1].started == 0 && stage.engines[0].closed)
        #expect(model.live?.isBehind == false && model.live?.isLetGo == false && !model.showsSpinner)
        #expect(stage.log.filter { ["open", "ask", "close"].contains($0) } == ["open", "close", "open"])
        await model.stop()
    }

    @Test func playAfterLetGoWithEveryTunerBusy() async throws {
        let stage = Stage()
        let model = await playing(stage)
        await model.leaveChannel()?.value
        stage.tuner.now = .busy
        model.togglePlayback()
        await waitUntil { model.error != nil }
        #expect(model.error == Self.sentence && !model.showsSpinner && !model.showsPlaying)
        let asked = stage.count("open")
        await stage.pass(120)
        #expect(stage.count("open") == asked, "nothing goes on asking")
        await model.stop()
    }

    @Test func leftWhileReconnecting() async throws {
        let stage = Stage()
        let model = await playing(stage)
        stage.tuner.now = .silent
        stage.engines[0].send(.failed)
        await waitUntil { model.recovering && stage.count("open") > 1 }
        stage.gate.hold { $0.url!.path.hasSuffix("PlaybackInfo") }
        await stage.advance(4, past: 4)
        await stage.gate.untilHeld()
        model.leaveChannel()
        #expect(!model.recovering && !model.showsPlaying)
        stage.tuner.now = .free
        stage.gate.open()
        await stage.pass(120)
        await waitUntil { stage.count("close") == stage.count("open") }
        #expect(stage.engines.count == 1 && stage.log.last == "close" && model.error == nil)
        await model.stop()
    }

    /// A picture that takes too long, and mpv saying it can't: AVPlayer, on the same opening. That one gets nothing either.
    @Test(arguments: [false, true]) func noPictureInMPV(fails: Bool) async throws {
        let stage = Stage()
        stage.holdsLanding = true
        let model = stage.model()
        await model.start()
        if fails { stage.engines[0].send(.failed) } else { await stage.advance(15, past: 15) }
        await waitUntil { !stage.players.isEmpty }
        #expect(stage.log.filter { ["open", "ask", "close"].contains($0) } == ["open", "ask"])
        #expect(stage.players[0].pathExtension == "m3u8" && model.engineKind == .avPlayer && stage.engines[0].closed)
        #expect(model.error == nil && model.showsSpinner)
        await stage.advance(fails ? 20 : 5, past: 20)
        await stage.advance(24, past: 25)
        await stage.pass(0)
        #expect(model.error == nil)
        stage.clock.advance(.seconds(1))
        await waitUntil { model.error != nil }
        #expect(model.error == Self.sentence)
        await model.stop()
        await waitUntil { stage.count("close") == 1 }
        #expect(stage.count("open") == 1)
    }

    @Test(arguments: [false, true]) func aDropIsAskedForAgain(silent: Bool) async throws {
        let stage = Stage()
        let model = await playing(stage)
        stage.engines[0].send(.time(400, duration: nil, buffered: 400))
        if silent {
            stage.engines[0].send(.state(.waiting(nil)))
            await stage.pass(until: { stage.count("close") == 1 })
        } else {
            stage.engines[0].send(.ended)
            #expect(model.recovering && model.showsPlaying && !model.ended)
        }
        await waitUntil { stage.engines.count == 2 && model.isPlaying && !model.recovering }
        #expect(stage.alone == [true, true])
        #expect(stage.log.filter { ["open", "ask", "close"].contains($0) } == ["open", "close", "open"])
        await model.stop()
    }

    @Test func openingsAndClosesAreAsMany() async throws {
        let stage = Stage()
        let model = await playing(stage)
        stage.tuner.now = .silent
        stage.engines[0].send(.failed)
        await waitUntil { stage.count("open") == 2 }
        await stage.advance(4, past: 4)
        await waitUntil { stage.count("open") == 3 }
        stage.tuner.now = .free
        await stage.advance(4, past: 4)
        await waitUntil { stage.engines.count == 2 && model.isPlaying }
        await model.stop()
        await waitUntil { stage.count("close") == stage.count("open") }
        await stage.pass(60)
        #expect(stage.count("close") == stage.count("open"))
    }

    @Test func aChannelThatKeepsDroppingEnds() async throws {
        let stage = Stage()
        let model = await playing(stage)
        for stream in 1...10 where model.error == nil {
            stage.engines.last?.send(.failed)
            await waitUntil {
                if stage.engines.count <= stream { stage.clock.advance(.milliseconds(5)) }
                return model.error != nil || stage.engines.count > stream && model.isPlaying
            }
        }
        #expect(model.error == Self.sentence && stage.count("open") == 4)
        await model.stop()
        await waitUntil { stage.count("close") == 4 }
    }

    @Test func qualityKeepsTheOpening() async throws {
        let stage = Stage()
        let model = await playing(stage)
        await model.chooseQuality(.limit(4_000_000))
        #expect(stage.engines.count == 2 && stage.alone == [true, true] && stage.media[1].isLive)
        #expect(stage.media[1].url.pathExtension == "m3u8")
        #expect(model.isPlaying && !model.isSwitching && model.checkedQuality == .limit(4_000_000))
        await model.chooseQuality(.original)
        #expect(stage.media.last?.url.path.hasSuffix("/stream") == true)
        #expect(stage.log.filter { ["open", "ask", "close"].contains($0) } == ["open", "ask", "ask"])
        await model.stop()
        await waitUntil { stage.count("close") == 1 }
    }

    /// Each converter of a channel that the server doesn't share is on a line of its own until its session has ended.
    @Test func aConverterLetsGoOfItsLineFirst() async throws {
        let stage = Stage(answers: "hls")
        let model = await playing(stage)
        await model.chooseQuality(.limit(4_000_000))
        model.togglePlayback()
        await stage.pass(20)
        model.goLive()
        await waitUntil { stage.engines.count == 3 && model.isPlaying }
        #expect(stage.over == [0, 1, 2] && stage.count("open") == 1 && stage.count("close") == 0)
        // The server takes its time over the answer, and the next stream doesn't wait for that.
        stage.gate.hold { $0.url!.path == "/Sessions/Playing/Stopped" }
        let change = Task { await model.chooseQuality(.limit(2_000_000)) }
        await waitUntil { stage.engines.count == 4 }
        #expect(stage.gate.held == 1 && model.error == nil)
        stage.gate.open()
        await change.value
        await waitUntil { stage.count("started") == 4 }
        #expect(stage.log.suffix(2) == ["stopped", "started"])
        await model.stop()
        await waitUntil { stage.count("close") == 1 }

        // Read from the server's own copy, the next one needn't wait for the one before.
        let shared = Stage()
        let other = await playing(shared)
        await other.chooseQuality(.limit(4_000_000))
        await other.chooseQuality(.limit(2_000_000))
        #expect(shared.over == [0, 0, 1] && shared.count("stopped") == 2)
        await other.stop()
    }

    @Test func goLiveKeepsTheOpening() async throws {
        let stage = Stage()
        let model = await playing(stage)
        model.togglePlayback()
        await stage.pass(60)
        #expect(model.live?.isBehind == true)
        stage.gate.hold { $0.url!.path.hasSuffix("PlaybackInfo") }
        model.goLive()
        await stage.gate.untilHeld()
        // The press's own answer stands a second and a half, and the server may take longer.
        await stage.pass(4, by: 1)
        #expect(model.showsPlaying)
        // Pressed once more, it is the same question.
        model.goLive()
        await stage.pass(0)
        stage.gate.open()
        await waitUntil { stage.engines.count == 2 && model.isPlaying }
        #expect(stage.alone == [true, true] && model.live?.isBehind == false)
        #expect(stage.log.filter { ["open", "ask", "close"].contains($0) } == ["open", "ask"])
        await model.stop()
    }

    @Test func nothingSeeks() async throws {
        let stage = Stage()
        let model = await playing(stage)
        stage.engines[0].send(.time(300, duration: nil, buffered: 330))
        model.seek(by: 10)
        model.seek(to: 60)
        model.finishTimelineScrub(at: 60)
        model.chapter(1)
        model.skipInPictureInPicture(by: CMTime(seconds: 10, preferredTimescale: 600))
        model.session.seek(5)
        for command: RemoteCommand in [.seek(ticks: 600_000_000), .previousTrack, .nextTrack, .rewind, .fastForward] {
            model.remote(command, from: stage.id)
        }
        model.hold(true)
        #expect(!model.holding)
        model.setSpeed(2)
        model.select(subtitle: 3)
        model.select(audio: 2)
        await stage.pass(20)
        #expect(stage.engines[0].seeks.isEmpty && stage.engines[0].rate == 1 && stage.engines.count == 1)
        #expect(model.run == nil && model.speed == 1 && model.subtitleIndex == nil && model.audioIndex == nil)
        #expect(stage.engines[0].selected == nil && model.isPlaying)
        await model.stop()
    }

    @Test func everyTunerBusy() async throws {
        for (tuner, words) in [
            (Tuner.busy, Self.sentence), (.silent, "Can’t reach Open Films."),
            (.signedOut, "Sign in to Open Films again to play this."),
        ] {
            let stage = Stage()
            stage.tuner.now = tuner
            let model = stage.model()
            await model.start()
            #expect(model.error == words && stage.engines.isEmpty && !model.showsSpinner)
            await model.stop()
        }
    }

    @Test func aChannelSaysNothingOfTheLine() async throws {
        let stage = Stage()
        var scrobbled = 0
        stage.playback.scrobbler = { _, _, _, _ in { _, _ in scrobbled += 1 } }
        let model = try await stage.play()
        await model.start()
        await model.chooseQuality(.limit(4_000_000))
        let engine = try #require(stage.engines.last)
        engine.observedBitrate = 60_000_000
        for wait in 1...3 {
            engine.transferred = (Int64(wait) * 40_000_000, Double(wait) * 5)
            engine.send(.arriving(100_000))
            engine.send(.state(.waiting(nil)))
            await stage.pass(4, by: 2)
            engine.send(.state(.playing))
            await stage.pass(20)
        }
        #expect(model.keepUp == nil && stage.prefs.streamRate(for: stage.id) == nil && stage.engines.count == 2)
        #expect(scrobbled == 0 && model.chapters.isEmpty && model.episodes.isEmpty)
        let known = ["/PlaybackInfo", "/LiveTv/Programs", "/Playing", "/Playing/Progress", "/Playing/Stopped"]
        let others = stage.server.requests.map(\.url!.path).filter { path in !known.contains { path.hasSuffix($0) } }
        #expect(others == [])
        await stage.playback.close()
    }

    /// Nobody waited for the channel's Stopped, which would end the session of the film.
    @Test func aFilmAfterAChannel() async throws {
        let stage = Stage()
        await (try await stage.play()).start()
        stage.gate.hold { $0.url!.path == "/Sessions/Playing/Stopped" }
        await stage.playback.close()
        #expect(stage.playback.player == nil)
        let film = try await stage.play(Stage.film)
        #expect(!film.isLive)
        let start = Task { await film.start() }
        await waitUntil { film.avPlayer != nil || !stage.engines.isEmpty && stage.engines.count > 1 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(stage.count("started") == 1)
        stage.gate.open()
        await start.value
        #expect(stage.log.filter { ["started", "stopped"].contains($0) } == ["started", "stopped", "started"])
        #expect(try #require(stage.sent("/Sessions/Playing").last)["LiveStreamId"] == nil)
        await stage.playback.close()
        await waitUntil { stage.count("close") == 1 }
    }

    @Test func failedPlayedFailed() async throws {
        let stage = Stage()
        func fail() async throws {
            let player = try #require(stage.playback.player)
            stage.tuner.now = .signedOut
            await player.start()
            player.streamFailed()
            await waitUntil { player.error != nil }
            stage.playback.gaveUp(try #require(player.error))
            await stage.playback.close()
        }
        func tryAgain() async throws -> TouchPlayerModel {
            let (retry, failed) = (try #require(stage.playback.retry), stage.playback.player)
            stage.playback.problem = nil
            stage.tuner.now = .free
            retry()
            await waitUntil { stage.playback.player != nil && stage.playback.player !== failed }
            return try #require(stage.playback.player)
        }
        _ = try await stage.play()
        try await fail()
        #expect(!stage.playback.offersDiagnostics)
        let player = try await tryAgain()
        await player.start()
        await stage.pass(until: { player.session.onPlayed == nil })
        try await fail()
        #expect(stage.playback.retry != nil && !stage.playback.offersDiagnostics)
        _ = try await tryAgain()
        try await fail()
        #expect(stage.playback.offersDiagnostics, "twice, with nothing played between")
    }

    // MARK: The phone's own

    @Test func airPlayIsAVPlayers() async throws {
        let stage = Stage()
        let model = await playing(stage)
        await model.setAirPlayVideo(true)
        #expect(model.engineKind == .avPlayer && stage.engines[0].closed)
        #expect(stage.players.last?.pathExtension == "m3u8")
        #expect(stage.log.filter { ["open", "ask", "close"].contains($0) } == ["open", "ask"])
        await model.stop()
        await waitUntil { stage.count("close") == 1 }

        // A build without mpv has only this one.
        let other = Stage()
        let bare = other.model(mpv: false)
        await bare.start()
        #expect(bare.engineKind == .avPlayer && other.players.count == 1 && other.count("open") == 1)
        await bare.stop()
        await waitUntil { other.count("close") == 1 }
    }

    /// Paused off screen by anybody, and paused as the app is left (`PhonePlayerPresenter`).
    @Test func leftWhilePausedItIsLetGo() async throws {
        let stage = Stage()
        let model = await playing(stage)
        model.live?.hidden = { true }
        stage.engines[0].send(.state(.paused))
        await stage.advance(1, past: 1)
        await waitUntil { stage.count("close") == 1 }
        // A call that ended gives it back.
        model.togglePlayback()
        await waitUntil { model.isPlaying }
        model.interruptionBegan()
        await stage.advance(1, past: 1)
        await waitUntil { model.live?.isLetGo == true }
        model.interruptionEnded(shouldResume: true)
        await waitUntil { model.isPlaying }
        #expect(stage.count("open") == 3)
        await model.stop()
        await waitUntil { stage.count("close") == 3 }
    }

    /// mpv pauses itself at the end of what it got, before it says that it ended. Nobody paused it.
    @Test func aBreakOffScreenIsAskedForAgain() async throws {
        let stage = Stage()
        let model = await playing(stage)
        model.live?.hidden = { true }
        stage.gate.hold { $0.url!.path.hasSuffix("PlaybackInfo") }
        stage.engines[0].send(.state(.paused))
        stage.engines[0].send(.ended)
        await stage.gate.untilHeld()
        await stage.advance(1, past: 1)
        await stage.pass(0)
        #expect(model.recovering && model.showsPlaying)
        stage.gate.open()
        await waitUntil { stage.engines.count == 2 && model.isPlaying }
        await stage.pass(10)
        #expect(model.isPlaying && stage.count("open") == 2 && stage.count("close") == 1)
        await model.stop()
    }

    /// Its window belongs to the engine it shows: a short pause goes on in it.
    @Test func pausedInPictureInPicture() async throws {
        let stage = Stage()
        let model = try await stage.play()
        await model.start()
        model.live?.hidden = { true }
        model.pictureInPicture = true
        await waitUntil { !stage.clock.sleeps(for: .seconds(20)) }
        model.togglePlayback()
        #expect(stage.awake == 1)
        await stage.advance(19, past: 20)
        await stage.pass(0)
        model.togglePlayback()
        #expect(model.live?.isLetGo == false && model.isPlaying)
        await waitUntil { stage.awake == 0 && !stage.clock.sleeps(for: .seconds(20)) }
        model.togglePlayback()
        await stage.advance(20, past: 20)
        await waitUntil { stage.count("close") == 1 && stage.awake == 0 }
        #expect(stage.engines.count == 1 && stage.count("open") == 1)
        await stage.playback.close()
    }

    /// Paused off screen over AirPlay it was let go, and Play on the TV's remote is AVPlayer's own.
    @Test func playedFromTheTVsRemote() async throws {
        let stage = Stage()
        let model = await playing(stage)
        await model.setAirPlayVideo(true)
        await model.leaveChannel()?.value
        let engine = try #require(model.engine)
        engine.onEvent?(.state(.paused))
        #expect(!model.showsPlaying)
        engine.onEvent?(.state(.playing))
        #expect(model.showsPlaying)
        await waitUntil { stage.count("open") == 2 }
        await model.stop()
        await waitUntil { stage.count("close") == 2 }
    }

    /// The channel drops as the phone leaves home, and its server is looked for at its other address. What is over
    /// meanwhile has been let go, and nobody would close what that opened.
    @Test(arguments: [false, true]) func overWhileItsServerIsLookedFor(closed: Bool) async throws {
        let stage = Stage()
        let model = try await stage.play()
        await model.start()
        let (found, find) = AsyncStream.makeStream(of: Void.self)
        var looks = 0
        stage.playback.currentServers = { [stage] _ in
            looks += 1
            for await _ in found {}
            return [SignedInServer(id: stage.id, name: "Open Films", client: stage.client)]
        }
        stage.engines[0].send(.failed)
        await waitUntil { looks == 1 }
        if closed { await stage.playback.close() } else { model.leaveChannel() }
        find.finish()
        await waitUntil { stage.playback.channelServers.isEmpty }
        await stage.pass(60)
        #expect(stage.count("open") == 1 && stage.count("close") == 1 && model.error == nil)
        #expect(stage.playback.channelServers.isEmpty && stage.awake == 0)
        await stage.playback.close()
    }

    /// A server behind a login proxy is reached through this device's relay, which takes a moment to listen.
    @Test func closedOnTheWayToItsServer() async throws {
        let stage = Stage(host: "\(UUID().uuidString.lowercased()).example.com")
        let url = stage.client.baseURL
        ServerAccess.setHeaders([ServerHeader(name: "CF-Access-Client-Id", value: "9f2c")], at: url)
        defer { ServerAccess.setHeaders([], at: url) }
        let model = try await stage.play()
        let start = Task { await model.start() }
        while model.session.relays.isEmpty { await Task.yield() }
        await stage.playback.close()
        await start.value
        #expect(stage.count("open") == 0 && stage.playback.channelServers.isEmpty && stage.engines.isEmpty)
    }

    /// Signed out sooner, the Close was refused, and nobody had a sign-in left to give the tuner back with.
    /// In Settings, or in Switch User.
    @Test(arguments: [false, true], [false, true])
    func signOutWaitsForTheClose(closedBefore: Bool, inSwitchUser: Bool) async throws {
        let stage = Stage()
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AccountStore(
            file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        let account = Account(
            serverID: stage.id, serverName: "Open Films", baseURL: stage.client.baseURL, userID: "u", userName: "Alex",
            primaryImageTag: nil)
        await store.add(account, token: "t")
        let accounts = SignedInAccounts(
            accounts: store, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), transport: stage.gate,
            prefs: stage.prefs, discover: nil, sleep: { _ in })
        await accounts.start()
        let remote = RemoteModel(servers: [], open: FakeSockets().open, defaults: stage.prefs.defaults)
        remote.channelServers = { stage.playback.channelServers }
        let settings = SettingsModel(accounts: accounts, remote: remote, defaults: stage.prefs.defaults)
        #expect(stage.playback.closing() == nil, "nothing plays")

        await (try await stage.play()).start()
        #expect(stage.playback.closing(on: "another") == nil)
        await stage.playback.closing(plays: false)?.value
        #expect(stage.playback.player != nil && stage.count("close") == 0, "somebody else signs out: it plays on")
        stage.gate.hold { ["/Sessions/Playing/Stopped", "/LiveStreams/Close"].contains($0.url!.path) }
        if closedBefore { await stage.playback.close() }
        // Closed, it may be somebody's who isn't the person here any more.
        let closing = stage.playback.closing(on: inSwitchUser ? nil : stage.id, plays: !closedBefore)
        settings.requestSignOut(accountID: account.id)
        let alex = SwitchUserPerson(name: "Alex", servers: "Open Films", current: !closedBefore)
        let signingOut =
            inSwitchUser
            ? Task { await settings.signOut(alex, downloads: nil, after: closing) }
            : settings.confirmSignOut(after: closing)
        await stage.gate.untilHeld()
        await stage.pass(0)
        #expect(stage.count("logout") == 0 && remote.signingOut == 1)
        stage.gate.open()
        await signingOut?.value
        #expect(remote.signingOut == 0)
        await waitUntil { stage.count("logout") == 1 }
        #expect(stage.log.suffix(3).sorted() == ["close", "logout", "stopped"] && stage.log.last == "logout")
    }

    /// With the phone locked no view may hear of the next program, and the Lock Screen went on with the one before.
    @Test func theLockScreenHearsOfTheNextProgram() async throws {
        let stage = Stage(guide: [("News at Eight", 0, 60), ("Weather", 60, 65)])
        let model = await playing(stage)
        await waitUntil { model.live?.program != nil }
        var told: [String?] = []
        model.onNowPlayingChange = { [unowned model] _ in told.append(model.live?.title) }
        await stage.advance(3_600, past: 10)
        await waitUntil { model.live?.title == "Weather" }
        #expect(told == ["Weather"])
        await model.stop()
    }

    /// Held awake until its picture or its Close: iOS suspends an app that makes no sound.
    @Test(arguments: [false, true]) func leftForTheHomeScreenWhileItOpens(lands: Bool) async throws {
        let stage = Stage()
        stage.holdsLanding = !lands
        let model = try await stage.play()
        model.live?.hidden = { true }
        stage.gate.hold { $0.url!.path.hasSuffix("PlaybackInfo") }
        let start = Task { await model.start() }
        await stage.gate.untilHeld()
        #expect(stage.awake == 1)
        stage.gate.open()
        await start.value
        if lands {
            #expect(model.isPlaying && stage.awake == 0 && stage.count("close") == 0)
        } else {
            #expect(stage.awake == 1)
            await stage.advance(20, past: 20)
            // Nobody closes the player: off screen its view hears of nothing.
            await waitUntil { stage.count("close") == 1 && stage.awake == 0 }
            #expect(model.error == Self.sentence && stage.count("open") == 1)
        }
        await stage.playback.close()
        await waitUntil { stage.count("close") == 1 }
    }

    @Test(arguments: [false, true]) func playedFromTheLockScreen(lands: Bool) async throws {
        let stage = Stage()
        let model = try await stage.play()
        await model.start()
        model.live?.hidden = { true }
        model.togglePlayback()
        await stage.advance(1, past: 1)
        await waitUntil { stage.count("close") == 1 && stage.awake == 0 }
        await waitUntil { !stage.clock.sleeps(for: .seconds(20)) }
        stage.holdsLanding = !lands
        stage.gate.hold { $0.url!.path.hasSuffix("PlaybackInfo") }
        model.togglePlayback()
        await stage.gate.untilHeld()
        #expect(stage.awake == 1 && model.showsPlaying)
        stage.gate.open()
        if lands {
            await waitUntil { model.isPlaying }
            #expect(stage.awake == 0)
        } else {
            await stage.advance(20, past: 20)
            await waitUntil { model.error != nil }
        }
        await stage.playback.close()
        await waitUntil { stage.count("close") == 2 && stage.awake == 0 }
        #expect(stage.count("open") == 2)
    }

    /// Left as it opened: its screen coming back asks for nothing, Play does.
    @Test func leftBeforeItOpened() async throws {
        let stage = Stage()
        let model = stage.model()
        stage.gate.hold { $0.url!.path.hasSuffix("PlaybackInfo") }
        let start = Task { await model.start() }
        await stage.gate.untilHeld()
        model.togglePlayback()
        model.leaveChannel()
        stage.gate.open()
        await start.value
        await model.start()
        await waitUntil { stage.count("close") == 1 }
        #expect(stage.count("open") == 1 && stage.engines.isEmpty && !model.showsPlaying && !model.showsSpinner)
        model.togglePlayback()
        #expect(model.showsPlaying && model.showsSpinner)
        await waitUntil { model.isPlaying }
        #expect(stage.count("open") == 2 && stage.engines.count == 1)
        await model.stop()
    }

    @Test func aChannelIsntOpenedAhead() async throws {
        let stage = Stage()
        let model = stage.model()
        #expect(await !model.openAhead(beside: nil, while: { true }))
        #expect(stage.server.requests.isEmpty && stage.engines.isEmpty)
        await model.stop()
    }

    /// The app's last socket goes with the last of `channelServers`, and the server closes the channel with it once more.
    @Test(arguments: [false, true]) func theSocketOutlivesTheClose(closed: Bool) async throws {
        let stage = Stage()
        #expect(stage.playback.channelServers.isEmpty)
        let model = try await stage.play()
        #expect(stage.playback.channelServers.isEmpty, "nothing before it opens")
        await model.start()
        #expect(stage.playback.channelServers == [stage.id])
        model.live?.hidden = { true }
        stage.gate.hold { $0.url!.path == "/LiveStreams/Close" }
        if closed {
            await stage.playback.close()
        } else {
            model.togglePlayback()
            await stage.advance(1, past: 1)
        }
        await stage.gate.untilHeld()
        #expect(stage.count("stopped") == 1 && stage.playback.channelServers == [stage.id])
        stage.gate.open()
        await waitUntil { stage.playback.channelServers.isEmpty }
        #expect(stage.log.suffix(2) == ["stopped", "close"])
        await stage.playback.close()
        #expect(stage.playback.channelServers.isEmpty)
    }

    /// From the tap on its row, by way of the remote, as `TouchAway` hands it on. A film's details are asked for first.
    @Test func aTapAsksForTheChannelsCopyFirst() async throws {
        let stage = Stage()
        let servers = [SignedInServer(id: stage.id, name: "Open Films", client: stage.client)]
        let remote = RemoteModel(
            servers: servers, open: FakeSockets().open, defaults: stage.prefs.defaults,
            playHere: { _, item, copy, start, picks, playFrom in
                stage.playback.open(item, finding: { servers }) { servers, _ in
                    await stage.playback.play(
                        item, explicit: copy, start: .resume(start), servers: servers, down: [],
                        display: DisplayCapabilities(supportsHDR: false, maxHeight: 1080), prefs: stage.prefs,
                        picks: picks, playFrom: playFrom)
                }
            })
        let row = LiveTVRow(
            section: "all", serverID: stage.id, serverName: nil, channel: LiveChannel(item: stage.channel, number: "1"))
        #expect(await remote.playFromLibrary(row.merged) == .phone)
        await waitUntil { stage.playback.player != nil }
        let model = try #require(stage.playback.player)
        #expect(model.isLive && stage.server.requests.isEmpty)
        await model.start()
        // Beside it goes only the question of what is on.
        let first = stage.server.requests.first { $0.url?.path != "/LiveTv/Programs" }
        #expect(first?.url?.path == "/Items/c1/PlaybackInfo" && model.isPlaying)
        await stage.playback.close()
    }

    /// Another app's player is told which channel, and nobody is asked about it first.
    @Test func aSentChannelAsksForNoDetails() async throws {
        let stage = Stage()
        let kitchen: [String: Any] = [
            "Id": "web", "UserId": "u", "DeviceId": "kitchen", "DeviceName": "Kitchen", "Client": "Jellyfin Web",
            "SupportsRemoteControl": true, "PlayableMediaTypes": ["Video"],
        ]
        let sessions = try JSONSerialization.data(withJSONObject: [kitchen])
        let server = FakeTransport { $0.url!.path == "/Sessions" ? (200, sessions) : (204, Data()) }
        let client = JellyfinClient(
            baseURL: stage.client.baseURL, identity: stage.client.identity, token: "t", userID: "u", transport: server)
        let remote = RemoteModel(
            servers: [SignedInServer(id: stage.id, name: "Open Films", client: client)], open: FakeSockets().open,
            sleep: { _ in try await Task.sleep(for: .seconds(3_600)) }, defaults: stage.prefs.defaults)
        await remote.setActive(true)
        await remote.refreshSessions()
        let target = try #require(remote.targets.first?.target)
        #expect(target.kind == .other)
        let row = LiveTVRow(
            section: "all", serverID: stage.id, serverName: nil, channel: LiveChannel(item: stage.channel, number: "1"))
        #expect(await remote.playFromLibrary(row.merged, on: target) == .sent)
        await waitUntil { server.requests.contains { $0.url!.path == "/Sessions/web/Playing" } }
        #expect(!server.requests.contains { $0.url!.path.contains("Items") })
        await remote.setActive(false)
    }

    /// The network changed while it played: the server hears the Close where it is now.
    @Test func theCloseGoesWhereTheServerIsNow() async throws {
        let stage = Stage()
        let model = try await stage.play()
        await model.start()
        func servers(user: String, token: String?, host: String) -> [SignedInServer] {
            let client = JellyfinClient(
                baseURL: URL(string: "https://\(host)")!, identity: stage.client.identity, token: token, userID: user,
                transport: stage.gate)
            return [SignedInServer(id: stage.id, name: "Open Films", client: client)]
        }
        stage.playback.follow(servers(user: "u", token: "t", host: "away.example.com"))
        stage.playback.follow(servers(user: "someone", token: "t", host: "other.example.com"))
        stage.playback.follow(servers(user: "u", token: nil, host: "unproven.example.com"))
        await stage.playback.close()
        await waitUntil { stage.count("close") == 1 }
        let closes = stage.server.requests.filter { $0.url!.path == "/LiveStreams/Close" }
        #expect(closes.map { $0.url?.host() } == ["away.example.com"])
    }

    /// The server isn't signed in here any more, or never was.
    @Test func noServerNoChannel() async throws {
        let stage = Stage()
        await stage.playback.play(
            MergedItem(id: "c1", copies: [ItemCopy(serverID: "gone", item: stage.channel)]), explicit: nil,
            start: .resume(nil), servers: [SignedInServer(id: stage.id, name: "Open Films", client: stage.client)],
            down: [], display: DisplayCapabilities(supportsHDR: false, maxHeight: 1080), prefs: stage.prefs)
        #expect(stage.playback.player == nil && stage.playback.problem != nil && stage.server.requests.isEmpty)
    }

    /// Of a film's timers the one that waits for its end doesn't come along.
    @Test func aFilmsTimerForItsEndIsDropped() {
        let model = Stage().model()
        model.inherit(quality: nil, timer: SleepTimer(choice: .endOfTitle, until: nil))
        #expect(model.session.sleepTimer == nil)
        model.inherit(quality: nil, timer: SleepTimer(choice: .minutes(30), until: .now + 1_800))
        #expect(model.session.sleepTimer?.choice == .minutes(30))
    }
}
