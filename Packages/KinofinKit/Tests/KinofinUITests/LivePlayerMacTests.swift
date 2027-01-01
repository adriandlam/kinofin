import AVFoundation
import Foundation
import KinofinTestSupport
import SwiftUI
import Synchronization
import Testing

@testable import KinofinKit
@testable import KinofinModels
@testable import KinofinUI

/// A TV channel in the Mac's player. `LivePlayerPhoneTests` has the same names on the same answers.
@MainActor @Suite struct LivePlayerMacTests {
    /// A clock the test moves: each sleep ends once it passes its start plus its length.
    private final class Clock: Sendable {
        private let state = Mutex((now: 0.0, sleeps: [UUID: Double](), begun: [Double: Int]()))
        var date: Date { Date(timeIntervalSinceReferenceDate: state.withLock { $0.now }) }
        func advance(_ by: Double) { state.withLock { $0.now += by } }
        /// Whether somebody sleeps for so long. Moved before that, the clock would let them start at the new time.
        func sleeps(_ length: Double) -> Bool { state.withLock { $0.sleeps.values.contains(length) } }
        /// How many slept for so long until now.
        func begun(_ length: Double) -> Int { state.withLock { $0.begun[length] ?? 0 } }
        var sleep: @Sendable (Duration) async throws -> Void {
            { [self] length in
                let (id, seconds) = (UUID(), length / .seconds(1))
                let end = state.withLock {
                    $0.sleeps[id] = seconds
                    $0.begun[seconds, default: 0] += 1
                    return $0.now + seconds
                }
                defer { state.withLock { $0.sleeps[id] = nil } }
                while state.withLock({ $0.now < end }) { try await Task.sleep(for: .milliseconds(2)) }
            }
        }
    }

    /// What the server says instead of its usual answer, changed as a test goes on.
    private final class Trouble: Sendable {
        private let answer = Mutex<(@Sendable () throws -> (Int, Data)?)?>(nil)
        func set(_ next: (@Sendable () throws -> (Int, Data)?)?) { answer.withLock { $0 = next } }
        func now() throws -> (Int, Data)? { try answer.withLock { $0 }?() }
    }

    @MainActor private final class Television {
        let clock = Clock()
        let trouble = Trouble()
        let server: FakeTransport
        let gate: GatedTransport
        var engines: [FakeEngine] = []
        var media: [MPVMedia] = []
        /// How many sessions the server knew to be over as each mpv was made.
        var over: [Int] = []
        /// What AVPlayer was given to open.
        var streams: [URL] = []
        var scrobbles = 0
        /// What a film would have to tell the rest of the app: its reports, its end and its place.
        var told = 0
        /// Whether what opens next shows no picture.
        var holdsLanding: Bool
        private(set) var model: PlayerModel!

        init(
            prefs: Preferences, start: PlaybackStart = .resume(nil), tracks: (audio: Int?, subtitle: Int?) = (nil, nil),
            sleepTimer: SleepTimer? = nil, holdsLanding: Bool = false, answers: String = "h264-aac"
        ) {
            self.holdsLanding = holdsLanding
            let server = FakeTransport { [trouble] request in
                switch request.url!.path {
                case "/LiveTv/Programs": return (200, Data(#"{"Items":[]}"#.utf8))
                case "/System/Info/Public": return (200, Fixture.data("public-info.json"))
                case _ where Fixture.isPlaybackInfo(request):
                    if let answer = try trouble.now() { return answer }
                    let asked = Television.body(request)["EnableDirectPlay"] as? Bool == true ? "mpv" : "live-ts"
                    return (200, Fixture.data("livetv-playbackinfo-\(answers)-\(asked).json"))
                default: return (204, Data())
                }
            }
            self.server = server
            gate = GatedTransport(server)
            let client = JellyfinClient(
                baseURL: URL(string: "https://jellyfin.example.com")!,
                identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T", userID: "u1", transport: gate)
            // A server of its own: what is owed to one outlives a test.
            let id = UUID().uuidString
            let channel = BaseItem(id: "c1", name: "Harbour News", serverID: id, type: .channel)
            model = PlayerModel(
                copy: .channel(ItemCopy(serverID: id, item: channel), serverName: "Open Films"), client: client,
                start: start, title: channel.name, item: channel, prefs: prefs, sleepTimer: sleepTimer, tracks: tracks,
                scrobble: { [weak self] _, _ in self?.scrobbles += 1 }, reported: { [weak self] _ in self?.told += 1 },
                ended: { [weak self] _ in self?.told += 1 }, closed: { [weak self] _, _, _ in self?.told += 1 },
                now: { [clock] in clock.date },
                sleep: clock.sleep,
                makePlayer: { [weak self] url in
                    self?.streams.append(url)
                    return AVPlayer()
                },
                mpv: { [weak self] media in
                    let engine = FakeEngine(answers: true)
                    engine.holdsLanding = self?.holdsLanding ?? false
                    self.map { $0.over.append($0.sent("/Sessions/Playing/Stopped").count) }
                    self?.engines.append(engine)
                    self?.media.append(media)
                    return engine
                })
        }

        nonisolated static func body(_ request: URLRequest) -> [String: Any] {
            (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]) ?? [:]
        }

        func sent(_ path: String) -> [[String: Any]] {
            server.requests.filter { $0.url!.path == path }.map(Self.body)
        }
        var asks: [[String: Any]] { server.requests.filter(Fixture.isPlaybackInfo).map(Self.body) }
        /// Each of these takes a tuner; the other questions are about the one that is held.
        var opens: Int { asks.count { $0["AutoOpenLiveStream"] as? Bool == true } }
        var closes: Int { sent("/LiveStreams/Close").count }
        var beats: Int { sent("/Sessions/Playing/Progress").count }

        /// Time passes once somebody waits for `length` of it.
        func advance(_ seconds: Double, past length: Double) async {
            await waitUntil { self.clock.sleeps(length) }
            clock.advance(seconds)
        }

        /// Time passes, and the regular report at its end has gone.
        func wait(_ seconds: Double) async {
            await waitUntil { self.clock.sleeps(10) }
            let begun = clock.begun(10)
            clock.advance(seconds)
            // The next one is waited for.
            await waitUntil { self.clock.begun(10) > begun }
        }

        /// Real time for whatever wrongly still happens.
        func settle() async { try? await Task.sleep(for: .milliseconds(150)) }
    }

    private func prefs(_ engine: EngineSetting = .automatic) throws -> Preferences {
        let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "live-mac-\(UUID().uuidString)")))
        prefs.engineSetting = engine
        return prefs
    }

    /// The channel plays, and its first regular report has gone.
    private func playing(answers: String = "h264-aac") async throws -> Television {
        let tv = Television(prefs: try prefs(), answers: answers)
        await tv.model.start()
        try #require(tv.model.isPlaying && tv.engines.count == 1)
        await tv.wait(10)
        // The one its landing asked for has gone too.
        await tv.settle()
        return tv
    }

    private let busy = "No signal, or no free tuner on Open Films."

    // MARK: Opening and closing

    /// Settings' player is about films: on AVPlayer too, a channel is mpv's.
    @Test(arguments: [EngineSetting.automatic, .avPlayer])
    func aChannelOpensInMPV(setting: EngineSetting) async throws {
        let tv = Television(
            prefs: try prefs(setting), start: .exact(600 * PlaybackClock.tick), tracks: (1, 2),
            sleepTimer: SleepTimer(choice: .endOfTitle, until: nil))
        await tv.model.start()
        let media = try #require(tv.media.first)
        #expect(tv.asks.count == 1 && tv.opens == 1)
        #expect(media.url.path.hasSuffix("/stream") && media.url.query()?.contains("liveStreamId=") == true)
        #expect(media.isLive && media.picked == nil && media.sidecars.isEmpty)
        #expect(tv.engines.count == 1 && tv.engines[0].started == 0 && tv.streams.isEmpty)
        #expect(tv.model.isPlaying && tv.model.streams.isEmpty && tv.model.session.sleepTimer == nil)
        await tv.model.stop()
    }

    @Test func reportsCarryTheID() async throws {
        let tv = try await playing()
        tv.engines[0].send(.time(700, duration: 900, buffered: 720))
        #expect(tv.model.duration == 0, "how much has come in is no length")
        await tv.wait(10)
        for report in tv.sent("/Sessions/Playing") + tv.sent("/Sessions/Playing/Progress") {
            #expect((report["LiveStreamId"] as? String)?.isEmpty == false)
            #expect(report["PositionTicks"] as? Int == 0 && report["CanSeek"] as? Bool == false)
        }
        await tv.model.stop()
    }

    @Test func closingIsStoppedThenClose() async throws {
        let tv = try await playing()
        await tv.model.stop()
        await tv.model.stop()
        let stopped = try #require(tv.sent("/Sessions/Playing/Stopped").first)
        #expect(stopped["LiveStreamId"] == nil && stopped["PositionTicks"] as? Int == 0)
        #expect(tv.closes == 1 && tv.opens == 1)
        #expect(tv.server.requests.suffix(2).map(\.url!.path) == ["/Sessions/Playing/Stopped", "/LiveStreams/Close"])
        #expect(tv.engines[0].closed && tv.model.live?.holds == false)
    }

    @Test func aLateProgressComesBeforeStopped() async throws {
        let tv = try await playing()
        let before = tv.beats
        tv.gate.hold { $0.url!.path == "/Sessions/Playing/Progress" }
        tv.model.reportNow()
        await tv.gate.untilHeld()
        let stopping = Task { await tv.model.stop() }
        await waitUntil { tv.engines[0].closed }
        await tv.settle()
        #expect(tv.sent("/Sessions/Playing/Stopped").isEmpty)
        tv.gate.open()
        await stopping.value
        let reports = Fixture.reports(tv.server.requests)
        #expect(tv.beats == before + 1 && reports.last == "Stopped" && tv.closes == 1)
    }

    @Test func closedBeforeItOpened() async throws {
        let tv = Television(prefs: try prefs())
        tv.gate.hold(Fixture.isPlaybackInfo)
        let starting = Task { await tv.model.start() }
        await tv.gate.untilHeld()
        let stopping = Task { await tv.model.stop() }
        await waitUntil { tv.model.live?.isLetGo == true }
        tv.gate.open()
        await stopping.value
        await starting.value
        #expect(tv.opens == 1 && tv.closes == 1 && tv.engines.isEmpty && tv.model.error == nil)
    }

    @Test func closedBeforeThePicture() async throws {
        let tv = Television(prefs: try prefs(), holdsLanding: true)
        await tv.model.start()
        #expect(tv.model.showsSpinner && tv.model.showsPlaying)
        await tv.model.stop()
        #expect(tv.opens == 1 && tv.closes == 1)
    }

    // MARK: Paused

    @Test func pausedItGoesOnReporting() async throws {
        let tv = try await playing()
        tv.model.setPlaying(false)
        await tv.settle()
        for _ in 0..<10 {
            let before = tv.beats
            await tv.wait(60)
            await waitUntil { tv.beats > before }
        }
        #expect(tv.sent("/Sessions/Playing/Progress").suffix(10).allSatisfy { $0["IsPaused"] as? Bool == true })
        #expect(tv.closes == 0 && tv.model.live?.isBehind == true)
        // Played again it goes on where it was.
        tv.model.togglePlayback()
        #expect(tv.engines.count == 1 && tv.engines[0].played && tv.asks.count == 1)
        await tv.model.stop()
    }

    enum Pause: CaseIterable { case hand, sleepTimer, engine }

    @Test(arguments: Pause.allCases) func pausedHalfAnHourItIsLetGo(by pause: Pause) async throws {
        let tv = try await playing()
        switch pause {
        case .hand: tv.model.togglePlayback()
        case .engine: tv.engines[0].send(.state(.paused))
        case .sleepTimer:
            tv.model.setSleepTimer(.minutes(15), now: tv.clock.date)
            await waitUntil { tv.clock.sleeps(900) }
            await tv.wait(900)
            await waitUntil { tv.model.session.asleep }
        }
        #expect(!tv.model.showsPlaying)
        await tv.wait(1_780)
        #expect(tv.model.live?.isLetGo == false && tv.closes == 0)
        // The next report would be the first after half an hour: Stopped goes in its place.
        await tv.advance(20, past: 10)
        await waitUntil { tv.closes == 1 }
        #expect(tv.model.live?.isLetGo == true && tv.sent("/Sessions/Playing/Stopped").count == 1)
        #expect(!tv.model.showsPlaying && !tv.model.showsSpinner && tv.model.error == nil)
        #expect(!tv.engines[0].closed, "the last picture stays")
        let reports = tv.beats
        tv.clock.advance(60)
        await tv.settle()
        #expect(tv.beats == reports)
        await tv.model.stop()
        #expect(tv.closes == 1)
    }

    @Test func playOpensItAtLive() async throws {
        let tv = try await playing()
        await tv.model.leaveChannel()?.value
        #expect(tv.closes == 1 && !tv.model.showsPlaying && !tv.model.showsSpinner)
        tv.engines[0].send(.time(900, duration: nil, buffered: 900))
        #expect(tv.model.time != 900, "what is left of the old stream is no news")
        tv.clock.advance(3_600)
        let played = tv.engines[0].playCount
        tv.model.togglePlayback()
        #expect(tv.model.showsPlaying && tv.model.showsSpinner)
        await waitUntil { tv.engines.count == 2 && tv.engines[1].played }
        try #require(tv.engines.count == 2)
        #expect(tv.engines[0].playCount == played, "nor does it sound again")
        #expect(tv.engines[1].started == 0 && tv.engines[1].played && tv.engines[0].closed)
        #expect(tv.opens == 2 && tv.model.live?.isBehind == false && tv.model.live?.isLetGo == false)
        await waitUntil { tv.sent("/Sessions/Playing").count == 2 }
        #expect(tv.sent("/Sessions/Playing")[1]["LiveStreamId"] != nil)
        await tv.model.stop()
        #expect(tv.closes == 2)
    }

    /// Picked without Play, it took a tuner for a picture that stood still.
    @Test func aQualityPickedAfterLetGoWaitsForPlay() async throws {
        let tv = try await playing()
        await tv.model.leaveChannel()?.value
        await tv.model.choose(.limit(4_000_000))
        await tv.settle()
        #expect(tv.opens == 1 && tv.engines.count == 1 && tv.model.live?.isLetGo == true)
        tv.model.togglePlayback()
        await waitUntil { tv.engines.count == 2 && tv.engines[1].played }
        #expect(tv.opens == 2 && Fixture.limits(asked: tv.server.requests).last == 4_000_000)
        await tv.model.stop()
    }

    @Test func playAfterLetGoWithEveryTunerBusy() async throws {
        let tv = try await playing()
        await tv.model.leaveChannel()?.value
        // Asked once more after a moment, as the channel before may only just have gone.
        tv.model.live?.tuner.courtesy = .milliseconds(500)
        tv.trouble.set { (500, Data()) }
        tv.model.togglePlayback()
        // No wait between two asks: the clock stands still.
        await waitUntil { tv.model.error != nil }
        #expect(tv.model.error == busy && !tv.model.showsSpinner)
        await tv.model.stop()
        #expect(tv.closes == 1)
    }

    /// The Mac goes to sleep while the channel opens for the first time, with no player made yet.
    @Test func leftWhileItOpens() async throws {
        let tv = Television(prefs: try prefs())
        tv.gate.hold(Fixture.isPlaybackInfo)
        let starting = Task { await tv.model.start() }
        await tv.gate.untilHeld()
        tv.model.leaveChannel()
        #expect(!tv.model.showsPlaying && !tv.model.showsSpinner)
        tv.gate.open()
        await starting.value
        await waitUntil { tv.closes == 1 }
        #expect(tv.engines.isEmpty && tv.model.error == nil)
        tv.model.togglePlayback()
        await waitUntil { tv.model.isPlaying }
        #expect(tv.engines.count == 1 && tv.opens == 2)
        await tv.model.stop()
        #expect(tv.closes == 2)
    }

    /// Nothing is left of the channel's first time: one opening, AVPlayer's turn, and the sentence in time.
    @Test func noPictureAfterLetGo() async throws {
        let tv = try await playing()
        await tv.model.leaveChannel()?.value
        tv.holdsLanding = true
        tv.model.togglePlayback()
        await waitUntil { tv.engines.count == 2 }
        await tv.advance(15, past: 15)
        await waitUntil { tv.streams.count == 1 && tv.model.player != nil }
        #expect(tv.streams.count == 1 && tv.opens == 2 && tv.closes == 1 && tv.model.notice == nil)
        await tv.advance(5, past: 20)
        await tv.advance(25, past: 25)
        await waitUntil { tv.model.error != nil }
        #expect(tv.model.error == busy)
        await tv.model.stop()
        #expect(tv.opens == 2 && tv.closes == 2)
    }

    /// Picture in Picture's own Play starts AVPlayer without asking the model.
    @Test func playedFromOutsideAfterLetGo() async throws {
        let tv = Television(prefs: try prefs(), holdsLanding: true)
        await tv.model.start()
        tv.engines[0].send(.failed)
        await waitUntil { tv.model.player != nil }
        let engine = try #require(tv.model.engine)
        engine.onEvent?(.landed)
        await tv.model.leaveChannel()?.value
        engine.onEvent?(.state(.paused))
        await tv.settle()
        #expect(tv.opens == 1 && tv.closes == 1 && !tv.model.showsPlaying)
        engine.onEvent?(.state(.playing))
        #expect(tv.model.showsPlaying)
        // It says so more than once before the server has answered.
        engine.onEvent?(.state(.waiting(nil)))
        await waitUntil { tv.streams.count == 2 }
        await tv.settle()
        #expect(tv.opens == 2 && tv.streams.count == 2 && tv.model.live?.isLetGo == false)
        await tv.model.stop()
        #expect(tv.closes == 2)
    }

    // MARK: Trouble

    /// The Mac goes to sleep while the server of a channel that dropped is looked for at its other address.
    @Test func leftWhileItsServerIsLookedFor() async throws {
        let tv = try await playing()
        let client = JellyfinClient(
            baseURL: URL(string: "https://jellyfin.example.com")!,
            identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T", userID: "u1", transport: tv.gate)
        var (asked, found) = (false, false)
        tv.model.session.currentClient = { _ in
            asked = true
            await waitUntil { found }
            return client
        }
        tv.engines[0].send(.ended)
        await waitUntil { asked && tv.closes == 1 }
        tv.model.leaveChannel()
        found = true
        await tv.settle()
        #expect(tv.opens == 1 && tv.closes == 1 && tv.model.error == nil && !tv.model.showsSpinner)
        await tv.model.stop()
    }

    /// Bytes keep coming, and mpv shows nothing of them.
    @Test func bytesWithoutAPicture() async throws {
        let tv = Television(prefs: try prefs(), holdsLanding: true)
        await tv.model.start()
        for _ in 0..<3 {
            await tv.advance(5, past: 15)
            tv.engines[0].send(.loading)
            await tv.settle()
        }
        await waitUntil { tv.streams.count == 1 }
        #expect(tv.streams.count == 1 && tv.model.engineKind == .avPlayer && tv.opens == 1)
        await tv.model.stop()
    }

    /// While the server is asked, and in the tuner's wait before it asks a server without a free one again.
    @Test(arguments: [false, true]) func leftWhileReconnecting(refused: Bool) async throws {
        let tv = try await playing()
        tv.model.live?.tuner.courtesy = .milliseconds(500)
        if refused { tv.trouble.set { (500, Data()) } } else { tv.gate.hold(Fixture.isPlaybackInfo) }
        tv.engines[0].send(.ended)
        await waitUntil { tv.closes == 1 && tv.model.notice == NowPlayingPresentation.reconnecting }
        if refused {
            await waitUntil { tv.opens == 2 }
            await tv.settle()
        } else {
            await tv.gate.untilHeld()
        }
        tv.model.leaveChannel()
        #expect(tv.model.notice == nil && !tv.model.showsPlaying && !tv.model.showsSpinner)
        tv.trouble.set(nil)
        tv.gate.open()
        if !refused { await waitUntil { tv.closes == 2 } }
        let opens = tv.opens
        for _ in 0..<12 {
            tv.clock.advance(10)
            try await Task.sleep(for: .milliseconds(20))
        }
        await tv.settle()
        #expect(tv.opens == opens && tv.closes == (refused ? 1 : 2) && tv.engines.count == 1 && tv.model.error == nil)
        await tv.model.stop()
    }

    @Test(arguments: [false, true]) func noPictureInMPV(fails: Bool) async throws {
        let tv = Television(prefs: try prefs(), holdsLanding: true)
        await tv.model.start()
        if fails { tv.engines[0].send(.failed) } else { await tv.advance(15, past: 15) }
        await waitUntil { tv.streams.count == 1 && tv.model.engineKind == .avPlayer && tv.model.player != nil }
        try #require(tv.streams.count == 1)
        #expect(tv.streams[0].path.hasSuffix(".m3u8") && tv.engines.count == 1 && tv.engines[0].closed)
        #expect(tv.asks.count == 2 && tv.opens == 1 && tv.closes == 0)
        #expect(tv.asks[1]["LiveStreamId"] as? String == tv.sent("/Sessions/Playing")[0]["LiveStreamId"] as? String)
        #expect(tv.model.error == nil && tv.model.showsSpinner)
        // Nothing comes of that either, though the server answers: 45 seconds from Play, not from this one.
        await tv.advance(fails ? 20 : 5, past: 20)
        await tv.advance(24, past: 25)
        await tv.settle()
        #expect(tv.model.error == nil)
        tv.clock.advance(1)
        await waitUntil { tv.model.error != nil }
        #expect(tv.model.error == busy)
        await tv.model.stop()
        #expect(tv.opens == 1 && tv.closes == 1)
    }

    /// AVPlayer's turn is refused: said at once, not asked for a minute.
    @Test func noPictureAndNoOtherWay() async throws {
        let tv = Television(prefs: try prefs(), holdsLanding: true)
        await tv.model.start()
        tv.trouble.set { (503, Data()) }
        tv.engines[0].send(.failed)
        await waitUntil { tv.model.error != nil }
        #expect(tv.model.error == busy)
        await tv.model.stop()
        #expect(tv.opens == 1 && tv.closes == 1)
    }

    @Test(arguments: [false, true]) func aDropIsAskedForAgain(silence: Bool) async throws {
        let tv = try await playing()
        if silence {
            tv.engines[0].send(.state(.waiting(nil)))
            await tv.advance(14, past: 15)
            await tv.settle()
            #expect(tv.closes == 0)
            tv.clock.advance(1)
        } else {
            tv.engines[0].send(.ended)
        }
        await waitUntil { tv.engines.count == 2 && tv.model.isPlaying }
        try #require(tv.engines.count == 2)
        #expect(tv.opens == 2 && tv.closes == 1 && tv.engines[0].closed)
        #expect(tv.model.notice == nil && !tv.model.ended && tv.model.error == nil)
        #expect(tv.model.live?.isBehind == false)
        await tv.model.stop()
        #expect(tv.closes == 2)
    }

    @Test func openingsAndClosesAreAsMany() async throws {
        let tv = try await playing()
        tv.trouble.set { throw JellyfinError.unreachable }
        tv.engines[0].send(.ended)
        await waitUntil { tv.opens == 2 }
        await tv.settle()
        #expect(tv.model.notice == NowPlayingPresentation.reconnecting)
        tv.trouble.set(nil)
        await tv.advance(4, past: 4)
        await waitUntil { tv.engines.count == 2 && tv.model.isPlaying }
        try #require(tv.engines.count == 2)
        await tv.model.stop()
        await waitUntil { tv.closes >= tv.opens }
        await tv.settle()
        #expect(tv.closes == tv.opens && tv.opens == 3)
    }

    @Test func aChannelThatKeepsDroppingEnds() async throws {
        let tv = try await playing()
        var dropped = 0
        while tv.model.error == nil, dropped < 10 {
            tv.engines[dropped].send(.ended)
            dropped += 1
            // The second time on it is asked for after 4 seconds.
            if dropped > 1, dropped < 4 { await tv.advance(4, past: 4) }
            await waitUntil { tv.engines.count > dropped && tv.model.isPlaying || tv.model.error != nil }
            try #require(tv.engines.count > dropped || tv.model.error != nil)
        }
        #expect(dropped == 4 && tv.model.error == busy)
        await tv.model.stop()
        #expect(tv.opens == 4 && tv.closes == 4)
    }

    // MARK: The same opening

    @Test func qualityKeepsTheOpening() async throws {
        let tv = try await playing()
        var made = 0
        tv.engines[0].whileEnding = { made = tv.engines.count }
        #expect(tv.model.qualityRows.count > 1)
        await tv.model.choose(.limit(4_000_000))
        try #require(tv.engines.count == 2)
        #expect(made == 1, "the old one has gone before the new one starts")
        #expect(tv.model.checkedQuality == .limit(4_000_000) && tv.media[1].url.path.hasSuffix(".m3u8"))
        #expect(tv.asks.count == 2 && tv.asks[1]["LiveStreamId"] != nil && tv.opens == 1 && tv.closes == 0)
        #expect(tv.model.isPlaying && tv.engines[1].played)

        // Refused, it plays on as it was, and says so.
        tv.trouble.set { (503, Data()) }
        await tv.model.choose(.original)
        #expect(tv.model.error == nil && tv.model.notice != nil && tv.model.checkedQuality == .limit(4_000_000))
        #expect(tv.engines.count == 2 && tv.model.isPlaying)
        await tv.model.stop()
        #expect(tv.closes == 1)
    }

    /// Each converter of a channel that the server doesn't share is on a line of its own until its session has ended.
    @Test func aConverterLetsGoOfItsLineFirst() async throws {
        let tv = try await playing(answers: "hls")
        await tv.model.choose(.limit(4_000_000))
        await tv.model.choose(.limit(2_000_000))
        #expect(tv.over == [0, 1, 2] && tv.opens == 1 && tv.closes == 0)
        await tv.model.stop()
        #expect(tv.closes == 1)

        // Read from the server's own copy, the next one needn't wait for the one before.
        let shared = try await playing()
        await shared.model.choose(.limit(4_000_000))
        await shared.model.choose(.limit(2_000_000))
        #expect(shared.over == [0, 0, 1])
        await shared.model.stop()
    }

    @Test func goLiveKeepsTheOpening() async throws {
        let tv = try await playing()
        tv.model.togglePlayback()
        await tv.wait(60)
        #expect(tv.model.live?.isBehind == true && !tv.model.showsPlaying)
        var made = 0
        tv.engines[0].whileEnding = { made = tv.engines.count }
        tv.model.goLive()
        // A second click asks for nothing more.
        tv.model.goLive()
        #expect(tv.model.showsPlaying)
        await waitUntil { tv.engines.count == 2 && tv.engines[1].played }
        try #require(tv.engines.count == 2)
        #expect(made == 1 && tv.engines[0].closed && tv.model.isPlaying && tv.model.live?.isBehind == false)
        #expect(tv.asks.allSatisfy { $0["AutoOpenLiveStream"] as? Bool == ($0["LiveStreamId"] == nil) })
        #expect(tv.opens == 1 && tv.closes == 0)
        await tv.model.stop()
        #expect(tv.closes == 1)
    }

    // MARK: What a channel hasn't got

    @Test func nothingSeeks() async throws {
        let tv = try await playing()
        let engine = tv.engines[0]
        engine.send(.time(700, duration: 900, buffered: 720))
        for action: PlayerAction in [
            .seek(5), .seek(-20), .to(30), .chapter(1), .chapter(-1), .speed(1), .speed(-1), .normalSpeed,
            .switchEngine,
        ] {
            tv.model.perform(action)
        }
        tv.model.seek(by: 15)
        tv.model.seek(to: 30)
        tv.model.seek(onTimeline: 30)
        tv.model.setSpeed(2)
        tv.model.remote(.nextTrack, from: tv.model.copy.serverID)
        tv.model.remote(.previousTrack, from: tv.model.copy.serverID)
        await tv.settle()
        #expect(engine.seeks.isEmpty && engine.near.isEmpty && engine.rate == 1 && tv.model.speed == 1)
        #expect(tv.model.nudge == nil && tv.model.notice == nil && tv.model.time == 700 && tv.engines.count == 1)
        await tv.model.stop()
    }

    /// Another app's remote can name one of the film before. It was kept as Off, for every film to come.
    @Test(arguments: [nil, Quality.limit(4_000_000)])
    func aRemotesSubtitleChangesNothing(quality: Quality?) async throws {
        let prefs = try prefs()
        prefs.subtitlesOn = true
        let tv = Television(prefs: prefs)
        await tv.model.start()
        if let quality { await tv.model.choose(quality) }
        let engines = tv.engines.count
        tv.model.remote(.subtitle(3), from: tv.model.copy.serverID)
        await tv.settle()
        tv.clock.advance(1)
        await tv.settle()
        #expect(prefs.subtitlesOn && tv.model.subtitleIndex == nil)
        #expect(tv.engines.count == engines && tv.model.notice == nil)
        await tv.model.stop()
    }

    @Test func everyTunerBusy() async throws {
        let said: [(@Sendable () throws -> (Int, Data)?, String)] = [
            ({ (500, Data()) }, busy),
            ({ (503, Data()) }, busy),
            ({ throw JellyfinError.unreachable }, "Can’t reach Open Films."),
            ({ (401, Data()) }, "Sign in to Open Films again to play this."),
        ]
        for (answer, sentence) in said {
            let tv = Television(prefs: try prefs())
            tv.model.live?.tuner.courtesy = .milliseconds(500)
            tv.trouble.set(answer)
            await tv.model.start()
            #expect(tv.model.error == sentence)
            await tv.model.stop()
        }
    }

    @Test func aChannelSaysNothingOfTheLine() async throws {
        let prefs = try prefs()
        let tv = Television(prefs: prefs)
        // Slow enough that a film would be offered less at its start.
        prefs.rememberStreamRate(1_000_000, for: tv.model.copy.serverID)
        await tv.model.start()
        tv.engines[0].observedBitrate = 900_000_000
        for _ in 0..<3 { await tv.wait(10) }
        for _ in 0..<3 {
            tv.engines[0].send(.state(.waiting(nil)))
            tv.engines[0].send(.state(.playing))
        }
        tv.engines[0].send(.arriving(1_000))
        await tv.settle()
        #expect(prefs.streamRate(for: tv.model.copy.serverID) == 1_000_000 && tv.model.keepUp == nil)
        #expect(tv.asks.count == 1 && tv.scrobbles == 0)
        let asked = Set(tv.server.requests.filter { !Fixture.isPlaybackInfo($0) }.map(\.url!.path))
        #expect(asked == ["/LiveTv/Programs", "/Sessions/Playing", "/Sessions/Playing/Progress"])
        await tv.model.stop()
        #expect(tv.closes == 1 && tv.told == 0 && tv.scrobbles == 0)
    }

    // MARK: Before and after

    @Test func aFilmAfterAChannel() async throws {
        let tv = try await playing()
        let copy = PlayableCopy(
            serverID: tv.model.copy.serverID, serverName: "Open Films", itemID: "i1",
            source: MediaSource(id: "m1", container: "mp4"))
        let client = JellyfinClient(
            baseURL: URL(string: "https://jellyfin.example.com")!,
            identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T", userID: "u1", transport: tv.server)
        tv.trouble.set { (200, Fixture.data("playbackinfo-direct.json")) }
        let film = PlayerModel(
            copy: copy, client: client, start: .exact(0), prefs: try prefs(.mpv), sleep: tv.clock.sleep,
            makePlayer: { _ in AVPlayer() }, mpv: { _ in FakeEngine(answers: true) })
        // As the app does (`LibraryModel.stop`, `activePlayer`).
        let stopping = Task.immediate { await tv.model.stop() }
        film.follow(tv.model)
        await film.start()
        await stopping.value
        #expect(Fixture.reports(tv.server.requests).suffix(2) == ["Stopped", ""])
        #expect(tv.sent("/Sessions/Playing").last?["CanSeek"] as? Bool == true)
        await film.stop()
    }

    @Test func failedPlayedFailed() async throws {
        var failures = RepeatedFailure()
        let tv = Television(prefs: try prefs())
        var played = 0
        tv.model.session.onPlayed = {
            failures.worked()
            played += 1
        }
        let first = failures.failed(["c1"])
        await tv.model.start()
        for _ in 0..<3 { await tv.wait(10) }
        let again = failures.failed(["c1"])
        #expect(played == 1 && !first && !again)
        await tv.model.stop()
    }

    // MARK: The controls

    /// The channel's controls over a still: `player-live`, `-behind` and `-no-guide`, wide and narrow.
    @Test(arguments: [CGSize(width: 1440, height: 900), CGSize(width: 640, height: 400)])
    func theControlsOfAChannel(size: CGSize) async throws {
        let now = Date.now
        func picture(
            _ name: String, guide: Bool, behind: Bool, program: String = "News at Eight"
        ) async throws -> NSBitmapImageRep {
            let programs = [
                "ChannelId": "c1", "Name": program,
                "StartDate": now.addingTimeInterval(-1_080).formatted(.iso8601),
                "EndDate": now.addingTimeInterval(720).formatted(.iso8601),
            ]
            let answer = try JSONSerialization.data(withJSONObject: ["Items": guide ? [programs] : []])
            let offset = Mutex(0.0)
            let channel = BaseItem(id: "c1", name: "Harbour News", serverID: "s1", type: .channel)
            let model = PlayerModel(
                copy: .channel(ItemCopy(serverID: "s1", item: channel), serverName: "Open Films"),
                client: JellyfinClient(
                    baseURL: URL(string: "https://jellyfin.example.com")!,
                    identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T", userID: "u1",
                    transport: FakeTransport { _ in (200, answer) }),
                start: .exact(0), title: channel.name, item: channel, prefs: try prefs(.mpv),
                now: { now + offset.withLock { $0 } }, makePlayer: { _ in AVPlayer() }, mpv: { _ in FakeEngine() })
            let live = try #require(model.live)
            // There is no stream in these answers. It is mpv's from then on, as a channel is, with mpv's buttons.
            await model.start()
            #expect(model.engineKind == .mpv)
            live.opened()
            if guide { await waitUntil { live.program != nil } }
            live.playing(!behind)
            offset.withLock { $0 = 20 }
            live.playing(true)
            model.freeze(time: 0, duration: 0, buffered: 0, chapters: [], playing: true)
            #expect(live.isBehind == behind && live.title == (guide ? program : "Harbour News"))
            let host = PlayerLayerHost(prefs: try prefs())
            host.hasPicture = true
            return try await renderWindow(
                ZStack {
                    LinearGradient(
                        colors: [Color(red: 0.25, green: 0.3, blue: 0.35), Color(red: 0.1, green: 0.1, blue: 0.12)],
                        startPoint: .top, endPoint: .bottom)
                    PlayerControls(
                        model: model, host: host, fullScreen: false, panel: .constant(nil), seekStep: 5, close: {},
                        toggleFullScreen: {})
                }
                .ignoresSafeArea()
                .environment(\.colorScheme, .dark)
                .transaction { $0.animation = nil },
                size: size, name: "player-\(name)-\(Int(size.width))", appearance: .darkAqua)
        }
        let live = try await picture("live", guide: true, behind: false)
        let behind = try await picture("live-behind", guide: true, behind: true)
        let unknown = try await picture("live-no-guide", guide: false, behind: false)
        let long = try await picture(
            "live-long", guide: true, behind: false,
            program: String(repeating: "The Harbour at Night and What Became of It, ", count: 6))
        /// Whether two pictures agree in a part of the window, in points from its top left.
        func same(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, _ part: CGRect) -> Bool {
            stride(from: part.minY, to: part.maxY, by: 1).allSatisfy { y in
                stride(from: part.minX, to: part.maxX, by: 2).allSatisfy { x in
                    a.colorAt(x: Int(x * 2), y: Int(y * 2)) == b.colorAt(x: Int(x * 2), y: Int(y * 2))
                }
            }
        }
        // The line, its times and everything below them stand where they were as LIVE makes way for the button.
        // Not where the line is white: its end moves by a point every second.
        let bar = CGRect(x: 0, y: size.height - 110, width: size.width - 130, height: 100)
        let rest = bar.divided(atDistance: size.width * 0.65, from: .minXEdge).remainder
        #expect(same(live, behind, rest) && same(live, behind, bar.offsetBy(dx: 0, dy: 25)))
        #expect(!same(live, behind, CGRect(x: size.width - 130, y: size.height - 110, width: 130, height: 40)))
        // Without a guide the buttons and LIVE do too.
        #expect(same(live, unknown, CGRect(x: 0, y: size.height - 58, width: size.width, height: 58)))
        #expect(same(live, unknown, CGRect(x: size.width - 100, y: size.height - 110, width: 100, height: 40)))
        #expect(!same(live, unknown, bar))
        // A long name ends at the margin everything else keeps.
        #expect(same(live, long, CGRect(x: size.width - PlayerControls.margin, y: 40, width: 24, height: 36)))
    }
}
