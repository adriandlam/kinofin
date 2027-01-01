import AVFoundation
import Foundation
import KinofinKit
@testable import KinofinModels
import KinofinTestSupport
import Synchronization
import Testing

// The iPhone's half of the paired player tests. Each test here has one of the same name in
// KinofinUITests/PlayerPairsMacTests.swift, on the same server answers (`PlaybackAnswer`) and the same stand-in engine
// (`FakeEngine`). Both assert what their platform does today. Where the two differ, the comment says how and neither
// is the right one: merging the player models changes one named assertion at a time.

@MainActor @Suite struct PlayerPairsPhoneTests {
    private let second = PlaybackClock.tick

    private func client(_ transport: any HTTPTransport, token: String? = "T") -> JellyfinClient {
        JellyfinClient(
            baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Phone"),
            token: token, userID: "u1", transport: transport)
    }

    private func prefs(_ quality: Quality? = nil) throws -> Preferences {
        let defaults = try #require(testDefaults(suiteName: "player-pairs-phone-\(UUID().uuidString)"))
        if let quality { defaults.set(quality.stored, forKey: Preferences.Key.maxBitrate.rawValue) }
        return Preferences(defaults: defaults)
    }

    /// A 50 minute film, sent at 70 Mbps.
    private func copy(
        hdr: Bool = false, server: String = "s1", named: String = "Server",
        bitrate: Int = PlaybackAnswer.limitedBitrate, container: String = "mkv"
    ) -> PlayableCopy {
        let video = MediaStream(
            type: "Video", index: 0, codec: hdr ? "hevc" : "h264", videoRange: hdr ? "HDR" : "SDR", videoRangeType: hdr ? "HDR10" : "SDR",
            width: hdr ? 3840 : 1920, height: hdr ? 2160 : 1080)
        var source = MediaSource(id: "m1", container: container, mediaStreams: [video], bitrate: bitrate)
        source.runTimeTicks = 3_000 * second
        return PlayableCopy(serverID: server, serverName: named, itemID: "i1", source: source)
    }

    private var film: BaseItem {
        var item = BaseItem(id: "i1", name: "The Long Voyage", serverID: "s1", type: "Movie")
        item.runTimeTicks = 3_000 * second
        return item
    }

    private let parked: @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3_600)) }
    /// Parked, but for the short waits: between two reads of a title, and for track picks to settle.
    private let settling: @Sendable (Duration) async throws -> Void = { if $0 > .seconds(1) { try await Task.sleep(for: .seconds(3_600)) } }
    /// Parked, but for the wait between two asks for a stream that stopped.
    private let retrying: @Sendable (Duration) async throws -> Void = {
        if $0 != PlayerSessionRules.retryInterval { try await Task.sleep(for: .seconds(3_600)) }
    }

    /// `server`, until `trouble` has an answer of its own for "how will this play".
    private func troubled(
        _ server: FakeTransport, _ trouble: @escaping @Sendable () throws -> (Int, Data)?
    ) -> FakeTransport {
        FakeTransport { request in
            if Fixture.isPlaybackInfo(request), let answer = try trouble() { return answer }
            return try server.handle(request)
        }
    }

    /// An AVPlayer that never takes an item. A recovery swaps a new item into the player it has (`replace(with:at:)`),
    /// and a real one would look the server's name up on the network and fail by itself a moment later.
    private final class Itemless: AVPlayer {
        override func replaceCurrentItem(with item: AVPlayerItem?) {}
    }

    /// One that never gets anywhere either: no seek in it lands.
    private final class Stuck: AVPlayer {
        override func replaceCurrentItem(with item: AVPlayerItem?) {}
        override func seek(
            to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime,
            completionHandler: @escaping @Sendable (Bool) -> Void
        ) {}
    }

    /// The model on AVPlayer alone, with no media in it: nothing reaches the network.
    private func onAVPlayer(
        _ transport: any HTTPTransport, copy: PlayableCopy? = nil, start: PlaybackStart = .resume(nil), quality: Quality? = nil,
        token: String? = "T"
    ) throws -> TouchPlayerModel {
        TouchPlayerModel(
            copy: copy ?? self.copy(), item: film, client: client(transport, token: token), start: start, prefs: try prefs(quality),
            sleep: parked, makePlayer: { _ in Itemless() }, makeMPV: nil)
    }

    /// The stand-in engines the model was given, newest last.
    @MainActor private final class Engines {
        var made: [FakeEngine] = []
        var media: [MPVMedia] = []
        var holdsLanding = false
        func make(_ media: MPVMedia) -> FakeEngine {
            self.media.append(media)
            let engine = FakeEngine(answers: true)
            engine.holdsLanding = holdsLanding
            made.append(engine)
            return engine
        }
        /// As mpv does while it opens the newest one's stream.
        func asksForSegments() async throws {
            let media = try #require(media.last)
            let segments = try #require(media.segments)
            let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
            #expect(await segments(media.url, 0, folder) == nil)
        }
    }

    /// A server with nothing for AVPlayer's profile, or `standard`, and `answer` for mpv's.
    private func mpvOnly(_ answer: PlaybackAnswer, standard: PlaybackAnswer? = nil) -> FakeTransport {
        let inner = Fixture.playbackServer(answer)
        return FakeTransport { request in
            guard Fixture.isPlaybackInfo(request) else { return (204, Data()) }
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let plays = (body?["DeviceProfile"] as? [String: Any])?["DirectPlayProfiles"] as? [[String: Any]]
            // mpv's profile plays any container, so it names none.
            guard plays?.first?["Container"] == nil else {
                if let standard { return try Fixture.playbackServer(standard).handle(request) }
                return (200, Data(#"{"MediaSources":[],"PlaySessionId":"av"}"#.utf8))
            }
            return try inner.handle(request)
        }
    }

    /// The model on the stand-in engine. The phone has no setting for its player: it goes to mpv when the server has
    /// nothing AVPlayer can open, which is what `mpvOnly` answers.
    private func onFakeEngine(
        _ transport: any HTTPTransport, copy: PlayableCopy? = nil, start: PlaybackStart = .resume(nil),
        engines: Engines = Engines(), prefs: Preferences? = nil, item: BaseItem? = nil,
        player: @escaping @MainActor () -> AVPlayer = { Itemless() },
        sleep: (@Sendable (Duration) async throws -> Void)? = nil
    ) throws -> (TouchPlayerModel, Engines) {
        let model = TouchPlayerModel(
            copy: copy ?? self.copy(), item: item ?? film, client: client(transport), start: start,
            prefs: try prefs ?? self.prefs(), sleep: sleep ?? parked,
            makePlayer: { _ in player() }, makeMPV: { engines.make($0) })
        return (model, engines)
    }

    private func posted(_ transport: FakeTransport, _ path: String) -> [[String: Any]] {
        transport.requests.filter { $0.url?.path == path }.compactMap {
            try? JSONSerialization.jsonObject(with: $0.httpBody ?? Data()) as? [String: Any]
        }
    }

    private func asks(_ transport: FakeTransport) -> Int { transport.requests.filter(Fixture.isPlaybackInfo).count }

    // MARK: (1) The position reported

    /// Before the opening seek lands the engine's clock says nothing useful: the report is where the title was asked
    /// to start. The same on both.
    @Test func beforeLandingTheReportIsWhereItWasAskedToStart() async throws {
        let transport = mpvOnly(.direct)
        let engines = Engines()
        engines.holdsLanding = true
        let (model, _) = try onFakeEngine(transport, start: .exact(600 * second), engines: engines)
        await model.start()
        #expect(try #require(engines.made.last).started == 600)
        #expect(posted(transport, "/Sessions/Playing").first?["PositionTicks"] as? Int64 == 600 * second)
        await model.stop()
        #expect(posted(transport, "/Sessions/Playing/Stopped").first?["PositionTicks"] as? Int64 == 600 * second)
    }

    /// DIFFERS. The phone reports its last tick, up to a quarter of a second old, so a report between two ticks
    /// carries where the engine was then. The Mac reads the engine's clock when it reports.
    @Test func aReportBetweenTicks() async throws {
        let transport = mpvOnly(.direct)
        let (model, engines) = try onFakeEngine(transport)
        await model.start()
        let engine = try #require(engines.made.last)
        engine.send(.time(700, duration: 3_000, buffered: 720))
        // The engine has played on since its last tick.
        engine.currentTime = 700.2
        await model.stop()
        #expect(posted(transport, "/Sessions/Playing/Stopped").first?["PositionTicks"] as? Int64 == 700 * second)
    }

    /// While a seek is under way the report is where it is headed, not where the engine still is. The same on both. So
    /// is where a film moved to another device goes on, which only the phone does.
    @Test func duringASeekTheReportIsWhereItIsHeaded() async throws {
        let transport = mpvOnly(.direct)
        let (model, engines) = try onFakeEngine(transport)
        await model.start()
        let engine = try #require(engines.made.last)
        engine.send(.time(700, duration: 3_000, buffered: 720))
        engine.holdsSeeks = true
        model.seek(to: 1_200)
        #expect(model.time == 1_200 && engine.seeks == [1_200])
        #expect(model.pauseForMove() == 1_200 * second)
        await model.stop()
        #expect(posted(transport, "/Sessions/Playing/Stopped").first?["PositionTicks"] as? Int64 == 1_200 * second)
    }

    // MARK: (2) No token

    /// No sign-in is one held back: the server hasn't answered as itself. It can't be reached, both say, and it is
    /// asked nothing. The Mac looks for it once more first and plays when it is back; the phone did that before the
    /// player opened.
    @Test func startingWithNoSignIn() async throws {
        let transport = Fixture.playbackServer(.direct)
        let model = try onAVPlayer(transport, token: nil)
        await model.start()
        #expect(model.error == "Can’t reach Server." && model.avPlayer == nil && !model.ended)
        #expect(transport.requests.isEmpty)
        await model.stop()
    }

    // MARK: (3) The limit ladder

    /// Nothing limits it: one ask, carrying only the profile's own ceiling. The same on both.
    @Test func withNoLimitTheServerIsAskedOnce() async throws {
        let transport = Fixture.playbackServer(.direct)
        let model = try onAVPlayer(transport)
        await model.start()
        #expect(Fixture.limits(asked: transport.requests) == [120_000_000] && model.method == .directPlay)
        await model.stop()
    }

    /// Settings' limit applies only to a conversion: a plain ask first, and a second with the limit once the server
    /// says it converts. The same on both.
    @Test func settingsLimitIsAskedOnlyOfAConversion() async throws {
        let converts = Fixture.playbackServer(.transcode)
        let model = try onAVPlayer(converts, quality: .limit(4_000_000))
        await model.start()
        #expect(Fixture.limits(asked: converts.requests) == [120_000_000, 4_000_000] && model.method == .transcode)
        await model.stop()

        let plays = Fixture.playbackServer(.direct)
        let direct = try onAVPlayer(plays, quality: .limit(4_000_000))
        await direct.start()
        #expect(Fixture.limits(asked: plays.requests) == [120_000_000] && direct.method == .directPlay)
        await direct.stop()
    }

    /// A limit the person picked (carried here from the last title) is forced: one ask, with the limit, whatever the
    /// server would have done without it. The same on both.
    @Test func aPickedLimitIsAskedAtOnce() async throws {
        let transport = Fixture.playbackServer(.limited)
        let model = try onAVPlayer(transport)
        model.inherit(quality: .limit(8_000_000), timer: nil)
        await model.start()
        #expect(Fixture.limits(asked: transport.requests) == [8_000_000] && model.quality == .limit(8_000_000) && model.method == .transcode)
        await model.stop()
    }

    /// The server can't say how the title plays. DIFFERS only in what could come first: the phone first tries a copy
    /// on another server (none here), then says the same words; the Mac says them at once.
    @Test func anAskThatFails() async throws {
        let transport = Fixture.playbackServer(.fails)
        let model = try onAVPlayer(transport)
        await model.start()
        #expect(model.error == "Server couldn’t start this title." && model.avPlayer == nil)
        await model.stop()
    }

    // MARK: (5) The HDR guard at the first opening

    /// A 4K HDR copy the server would convert, and no other copy: the question, and nothing plays or is reported
    /// until it is answered. Its button is a press of Play, whatever was pressed before the server answered. DIFFERS in
    /// the device's word only ("this iPhone", "this Mac").
    @Test func anHDRConversionAsksFirst() async throws {
        let transport = Fixture.playbackServer(.hdrTranscode)
        let model = try onAVPlayer(transport, copy: copy(hdr: true))
        model.togglePlayback()
        await model.start()
        #expect(model.question == "Server has to re-encode this video in SDR for this iPhone. Play in SDR?")
        #expect(model.confirmPlaybackTitle == "Play in SDR")
        #expect(model.avPlayer == nil && Fixture.reports(transport.requests).isEmpty)
        await model.acceptSDR()
        #expect(model.question == nil && model.avPlayer != nil && Fixture.reports(transport.requests) == [""])
        #expect(model.showsPlaying)
        await model.stop()
    }

    /// Cancel at the first opening closes the player, with no error and nothing reported. The same on both.
    @Test func decliningAtTheFirstOpeningCloses() async throws {
        let transport = Fixture.playbackServer(.hdrTranscode)
        let model = try onAVPlayer(transport, copy: copy(hdr: true))
        await model.start()
        model.declineSDR()
        #expect(model.ended && model.question == nil && model.error == nil && model.avPlayer == nil)
        #expect(Fixture.reports(transport.requests).isEmpty)
    }

    /// Another copy that keeps what this one would lose plays instead, from where this one was asked to start, and
    /// nothing is asked. DIFFERS in how it leaves the model: the phone calls a closure with the position in ticks
    /// (the resume point less its five second rewind) and the picked tracks found on the other copy (no audio picked
    /// here, subtitles off); the Mac publishes `fallback` with the start as it was given and the same tracks.
    @Test func anotherCopyKeepsHDR() async throws {
        let transport = Fixture.playbackServer(.hdrTranscode)
        let other = copy(server: "s2", named: "Other")
        let model = try onAVPlayer(transport, copy: copy(hdr: true), start: .resume(600 * second))
        model.alternatives = [other]
        var handed: [(PlayableCopy, Int64, String)] = []
        var tracks: [(audio: Int?, subtitle: Int?)] = []
        model.fallback = { handed.append(($0, $1, $2)); tracks.append($3) }
        await model.start()
        #expect(handed.count == 1 && handed.first?.0 == other && handed.first?.1 == 595 * second)
        #expect(handed.first?.2 == "The 4K HDR copy would lose HDR.")
        // No audio was picked, and subtitles were off, which is carried as -1 so they stay off.
        #expect(tracks.first?.audio == nil && tracks.first?.subtitle == -1)
        #expect(model.question == nil && model.avPlayer == nil && Fixture.reports(transport.requests).isEmpty)
        await model.stop()
    }

    /// DIFFERS. The phone counts mpv as losing HDR: with no other copy it asks, in words of its own and with the
    /// button "Play Anyway", and nothing opens until it is answered. Under mpv the Mac skips the guard.
    @Test func anHDRTitleUnderMPV() async throws {
        let transport = mpvOnly(.direct)
        let (model, engines) = try onFakeEngine(transport, copy: copy(hdr: true))
        await model.start()
        #expect(model.question == "HDR may not look right on this iPhone. Play Anyway?" && model.confirmPlaybackTitle == "Play Anyway")
        #expect(engines.made.isEmpty && Fixture.reports(transport.requests).isEmpty)
        await model.acceptSDR()
        #expect(model.question == nil && engines.made.count == 1 && Fixture.reports(transport.requests) == [""])
        await model.stop()
    }

    // MARK: (9) A stream that breaks

    /// An AVPlayer whose opening seek never lands.
    private final class NeverLands: AVPlayer {
        override func seek(
            to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime, completionHandler: @escaping @Sendable (Bool) -> Void
        ) {}
    }

    /// DIFFERS. A break before the opening seek has landed: the phone reopens in its other engine when it has one,
    /// and with none, or when that can't open it either, says these words at once: nothing played to reconnect to. The
    /// Mac shows an error at once, in words of its own ("couldn’t send this video").
    @Test func aBreakBeforeLanding() async throws {
        let transport = Fixture.playbackServer(.direct)
        let engines = Engines()
        engines.holdsLanding = true
        let model = TouchPlayerModel(
            copy: copy(container: "mp4"), item: film, client: client(transport), start: .resume(nil),
            prefs: try prefs(), sleep: parked, makePlayer: { _ in NeverLands() }, makeMPV: { engines.make($0) })
        await model.start()
        #expect(model.engineKind == .avPlayer && asks(transport) == 1)
        model.streamFailed()
        await waitUntil { model.engineKind == .mpv }
        #expect(model.error == nil && model.engine === engines.made.last && model.avPlayer == nil)
        engines.made.last?.send(.failed)
        #expect(!model.recovering && model.error == "Server couldn’t send this title.")
        await model.stop()

        let alone = TouchPlayerModel(
            copy: copy(), item: film, client: client(transport), start: .resume(nil), prefs: try prefs(), sleep: parked,
            makePlayer: { _ in NeverLands() }, makeMPV: nil)
        await alone.start()
        alone.streamFailed()
        #expect(alone.error == "Server couldn’t send this title.")
        await alone.stop()
    }

    /// The phone only: mpv goes first and can't open the title, nor can AVPlayer, which says it landed all the same,
    /// before anything has come. That is no break to reconnect after either.
    @Test func aTitleNeitherPlayerOpensSaysSoAtOnce() async throws {
        let engines = Engines()
        engines.holdsLanding = true
        let model = TouchPlayerModel(
            copy: copy(), item: film, client: client(mpvOnly(.direct, standard: .remux)), start: .resume(nil), prefs: try prefs(),
            sleep: parked, makePlayer: { _ in AVPlayer(url: URL(filePath: "/nowhere.mp4")) }, makeMPV: { engines.make($0) })
        await model.start()
        try #require(engines.made.last).send(.failed)
        await waitUntil { model.engineKind == .avPlayer && (model.error != nil || model.recovering) }
        #expect(model.error?.hasPrefix("Server couldn’t send this title.") == true)
        await model.stop()
    }

    /// The phone only: mpv fails and the server doesn't answer for AVPlayer's stream. It is asked again, as for any stream
    /// that stopped, and the player ends with the reason, not on a dead picture.
    @Test func mpvFailingWhileTheServerIsAwaySaysSoInTheEnd() async throws {
        let away = Mutex(false)
        let transport = troubled(mpvOnly(.direct, standard: .remux)) {
            if away.withLock({ $0 }) { throw JellyfinError.unreachable }
            return nil
        }
        let (model, engines) = try onFakeEngine(transport, sleep: retrying)
        await model.start()
        let before = asks(transport)
        away.withLock { $0 = true }
        try #require(engines.made.last).send(.failed)
        await waitUntil { model.error != nil }
        #expect(model.error == "Can’t reach Server." && asks(transport) > before + 1)
        await model.stop()
    }

    /// A break midway while the server doesn't answer: it is asked again until it does, "Reconnecting" up meanwhile,
    /// and the title plays on from where it stopped. The same on both.
    @Test func aBreakMidwayIsAskedForUntilTheServerAnswers() async throws {
        let away = Mutex(0)
        let transport = troubled(mpvOnly(.direct)) {
            if away.withLock({ $0 -= 1; return $0 >= 0 }) { throw JellyfinError.unreachable }
            return nil
        }
        let (model, engines) = try onFakeEngine(transport, sleep: retrying)
        await model.start()
        let first = try #require(engines.made.last)
        await waitUntil { first.played }
        first.send(.time(700, duration: 3_000, buffered: 720))
        away.withLock { $0 = 3 }
        model.streamFailed()
        #expect(model.recovering && model.error == nil)
        // The clock of a stream that stopped says nothing about where playback is.
        first.send(.time(0, duration: 3_000, buffered: 0))
        #expect(model.time == 700)
        await waitUntil { engines.made.count == 2 }
        let next = try #require(engines.made.last)
        await waitUntil { next.played }
        #expect(next.started == 700 && !model.recovering && model.error == nil)
        await waitUntil { !posted(transport, "/Sessions/Playing/Stopped").isEmpty }
        #expect(posted(transport, "/Sessions/Playing/Stopped").map { $0["PositionTicks"] as? Int64 } == [700 * second])
        await model.stop()
    }

    /// The wait right after a seek doesn't count against the link, and with the server gone nothing ended it: the still
    /// picture stood for good. The Mac times each wait on its own.
    @Test func aWaitAfterASeekEndsToo() async throws {
        let away = Mutex(false)
        let transport = troubled(mpvOnly(.direct)) {
            if away.withLock({ $0 }) { throw JellyfinError.unreachable }
            return nil
        }
        let (model, engines) = try onFakeEngine(transport, sleep: { if $0 != KeepUpOffer.stallLimit { try await Task.sleep(for: .seconds(3_600)) } })
        await model.start()
        let engine = try #require(engines.made.last)
        await waitUntil { engine.played }
        engine.send(.time(700, duration: 3_000, buffered: 720))
        engine.send(.state(.playing))
        away.withLock { $0 = true }
        model.seek(to: 2_000)
        engine.send(.time(2_000, duration: 3_000, buffered: 2_000))
        engine.send(.state(.waiting(nil)))
        await waitUntil { model.recovering }
        #expect(model.recovering)
        await model.stop()
    }

    /// A server that takes longer than the limit over a conversion's first piece would begin again too, asked again: while
    /// it answers, it is left to it. The same on both.
    @Test func aServerSlowToBeginIsLeftToIt() async throws {
        let away = Mutex(false), limits = Mutex(0), stream = mpvOnly(.direct)
        let transport = FakeTransport { request in
            guard request.url?.path == "/System/Info/Public" else { return try stream.handle(request) }
            if away.withLock({ $0 }) { throw JellyfinError.unreachable }
            return (200, Data(#"{"Id":"s1","ServerName":"Bristol","Version":"12.4.0"}"#.utf8))
        }
        let (model, engines) = try onFakeEngine(transport, sleep: {
            guard $0 == KeepUpOffer.stallLimit else { return try await Task.sleep(for: .seconds(3_600)) }
            limits.withLock { $0 += 1 }
        })
        await model.start()
        let engine = try #require(engines.made.last)
        engine.transferred = (0, 0)
        await waitUntil { engine.played }
        model.seek(to: 700)
        engine.send(.state(.waiting(nil)))
        await waitUntil { limits.withLock { $0 } > 4 }
        #expect(limits.withLock { $0 } > 4 && !model.recovering && engines.made.count == 1)

        away.withLock { $0 = true }
        await waitUntil { engines.made.count == 2 }
        #expect(engines.made.count == 2)
        await model.stop()
    }

    /// Sought while it reconnects, the title opens where the person went.
    @Test func aSeekWhileReconnectingIsWhereItOpens() async throws {
        let away = Mutex(false)
        let transport = troubled(mpvOnly(.direct)) {
            if away.withLock({ $0 }) { throw JellyfinError.unreachable }
            return nil
        }
        let (model, engines) = try onFakeEngine(transport, sleep: retrying)
        await model.start()
        let first = try #require(engines.made.last)
        first.send(.time(700, duration: 3_000, buffered: 720))
        away.withLock { $0 = true }
        model.streamFailed()
        await waitUntil { transport.requests.filter(Fixture.isPlaybackInfo).count > 3 }
        model.seek(to: 1_200)
        engines.holdsLanding = true
        away.withLock { $0 = false }
        await waitUntil { engines.made.count == 2 }
        #expect(engines.made.last?.started == 1_200)

        // That one stops before it landed, and is sought: where it was to start says nothing any more.
        away.withLock { $0 = true }
        model.streamFailed()
        model.seek(to: 1_800)
        away.withLock { $0 = false }
        await waitUntil { engines.made.count == 3 }
        #expect(engines.made.last?.started == 1_800)
        await model.stop()
    }

    /// The connection came back before the server was asked again, and the stream plays on by itself: it is left alone.
    @Test func aStreamThatPlaysOnByItselfIsKept() async throws {
        let gated = GatedTransport(mpvOnly(.direct))
        let (model, engines) = try onFakeEngine(gated)
        await model.start()
        let engine = try #require(engines.made.last)
        engine.send(.time(700, duration: 3_000, buffered: 720))
        gated.hold(Fixture.isPlaybackInfo)
        model.streamFailed()
        await gated.untilHeld()
        engine.send(.time(700.6, duration: 3_000, buffered: 720))
        engine.send(.time(701.2, duration: 3_000, buffered: 720))
        #expect(!model.recovering && model.time == 701.2)
        gated.open()
        for _ in 0..<50 { await Task.yield() }
        #expect(engines.made.count == 1 && !engine.closed && model.error == nil)
        await model.stop()
    }

    /// A new stream that isn't ready after 15 seconds takes over as it is. It opens where the switch was asked for, and lands
    /// where the film got to since, or where the person went. The same on both.
    @Test(arguments: [nil, 900]) func aStreamThatTakesOverLateLandsWhereTheFilmIs(sought: Double?) async throws {
        let late = Mutex(false)
        let (model, engines) = try onFakeEngine(mpvOnly(.limited), sleep: { wait in
            while wait != KeepUpOffer.stallLimit || !late.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
        })
        await model.start()
        let first = try #require(engines.made.last)
        await waitUntil { first.played }
        first.send(.time(700, duration: 3_000, buffered: 720))
        engines.holdsLanding = true
        let picking = Task { await model.chooseQuality(.limit(8_000_000)) }
        await waitUntil { engines.made.count == 2 && engines.made[1].started == 700 }
        // Where it opens nobody sees: the keyframe before will do.
        #expect(engines.media.map(\.onKeyframe) == [false, true])
        let next = engines.made[1]
        next.holdsSeeks = true
        first.send(.time(715, duration: 3_000, buffered: 720))
        late.withLock { $0 = true }
        await picking.value
        try #require(model.engine === next && first.closed)
        if let sought { model.seek(to: sought) }
        next.send(.landed)
        next.send(.time(700, duration: 3_000, buffered: 705))
        #expect(next.seeks.last == sought ?? 715 && model.time == sought ?? 715 && !next.played)
        next.send(.jumped)
        await waitUntil { next.played }
        next.send(.time(1_000, duration: 3_000, buffered: 1_010))
        #expect(model.time == 1_000)
        await model.stop()
    }

    /// The film for mpv as the file it is, and for whoever asks for something lighter a conversion that never begins.
    private var breaks: FakeTransport {
        let (server, lighter) = (mpvOnly(.direct), Fixture.playbackServer(.limited))
        return Fixture.brokenConverter(
            of: FakeTransport { request in
                let isLighter = Fixture.limit(asked: request).map { $0 < PlaybackAnswer.limitedBitrate } == true
                return try (isLighter ? lighter : server).handle(request)
            })
    }
    /// Parked, but for the time a stream has once the server said that it can't make it.
    private let refusing: @Sendable (Duration) async throws -> Void = {
        if $0 != PlayerSessionRules.refusalWait { try await Task.sleep(for: .seconds(3_600)) }
    }

    /// Whether the film still asks for a lighter stream by itself after two starved waits.
    private func turnsLighter(
        _ model: TouchPlayerModel, _ engine: FakeEngine, _ transport: FakeTransport
    ) async -> Bool {
        let asked = transport.requests.count(where: Fixture.isPlaybackInfo)
        engine.send(.time(700, duration: 3_000, buffered: 700))
        for state in [EngineState.waiting(nil), .playing, .waiting(nil), .playing] { engine.send(.state(state)) }
        for _ in 0..<50 { await Task.yield() }
        return transport.requests.count(where: Fixture.isPlaybackInfo) > asked
    }

    /// A lower quality picked on a server that can't make it: the film plays on as the file it is, and a notice says
    /// so. It was gone after 45 s of spinner. Nor does the film ask for one by itself from then on. The same on both.
    @Test func aPickTheServerCantMakeLeavesTheFilmAlone() async throws {
        let transport = breaks
        let loading = PlaylistAsset(subtitles: [("English - SRT", "en")])
        let (model, engines) = try onFakeEngine(transport, player: { AVPlayer(playerItem: loading.item()) })
        await model.start()
        let film = try #require(engines.made.last)
        await waitUntil { film.played }
        await model.chooseQuality(.limit(8_000_000))
        #expect(model.engine === film && !film.closed && film.played && model.error == nil && !model.isSwitching)
        #expect(model.quality == .original && model.manualQuality == nil && model.method == .directPlay)
        #expect(model.notice == "Couldn’t make that change. Try again.")
        #expect(await !turnsLighter(model, film, transport))
        await model.stop()
    }

    /// mpv has the lighter stream here, as with words that keep their own style. The server says that it can't make it
    /// (`refused`), while mpv waits for an answer that never comes, or mpv only says that it failed. That may have been
    /// the connection: a film that has to wait still turns lighter by itself then. The same on both.
    @Test(arguments: [false, true]) func aPickMPVCantOpenLeavesTheFilmAlone(refused: Bool) async throws {
        let transport = refused ? Fixture.brokenConverter(of: mpvOnly(.limited)) : mpvOnly(.limited)
        let (model, engines) = try onFakeEngine(transport)
        await model.start()
        let film = try #require(engines.made.last)
        await waitUntil { film.played }
        engines.holdsLanding = true
        let picking = Task { await model.chooseQuality(.limit(8_000_000)) }
        await waitUntil { engines.made.count == 2 }
        if refused { try await engines.asksForSegments() } else { engines.made.last?.send(.failed) }
        await picking.value
        #expect(engines.made.count == 2 && engines.made.last?.closed == true)
        #expect(model.engine === film && !film.closed && film.played && model.error == nil)
        #expect(model.quality == .original && model.manualQuality == nil)
        #expect(model.notice == "Couldn’t make that change. Try again.")
        // The converter may only have been busy, or the line may have broken, and nobody watches what it makes.
        await waitUntil { Fixture.ended(transport.requests).count == 1 }
        #expect(await turnsLighter(model, film, transport) != refused)
        await model.stop()
    }

    /// A film that waits for its line makes way for the lighter one at once. Refused, that one gives way to the file
    /// again, under the quality it had. The same on both. Here also where mpv `fails` first and the same is asked for
    /// AVPlayer: the file is mpv's again.
    @Test(arguments: [(Engine.avPlayer, false), (.mpv, false), (.mpv, true)])
    func aLighterStreamThatNeverComesGivesWayToTheFile(kind: Engine, fails: Bool) async throws {
        let (onlyForMPV, forBoth) = (Fixture.brokenConverter(of: mpvOnly(.limited)), breaks)
        let isForBoth = Locked(kind == .avPlayer)
        let server = FakeTransport { try (isForBoth.value ? forBoth : onlyForMPV).handle($0) }
        let (model, engines) = try onFakeEngine(server, sleep: refusing)
        await model.start()
        let film = try #require(engines.made.last)
        film.send(.time(700, duration: 3_000, buffered: 700))
        film.send(.state(.waiting(nil)))
        engines.holdsLanding = kind == .mpv
        await model.chooseQuality(.limit(8_000_000))
        engines.holdsLanding = false
        isForBoth.value = isForBoth.value || fails
        if fails { engines.made.last?.send(.failed) } else if kind == .mpv { try await engines.asksForSegments() }
        await waitUntil { engines.made.count == (kind == .mpv ? 3 : 2) && engines.made.last?.played == true }
        #expect(film.closed && model.engine === engines.made.last && engines.made.last?.started == 700)
        #expect(model.quality == .original && model.manualQuality == nil && model.method == .directPlay)
        #expect(model.notice == "Couldn’t make that change. Try again." && model.error == nil)
        await model.stop()
    }

    /// As a real server has an MKV: repackaged for AVPlayer, as the file for mpv, and converted for both under a limit.
    private var lifelike: FakeTransport {
        let (packed, lighter) = (mpvOnly(.direct, standard: .remux), Fixture.playbackServer(.limited))
        return FakeTransport { request in
            let isLighter = Fixture.limit(asked: request).map { $0 < PlaybackAnswer.limitedBitrate } == true
            return try (isLighter ? lighter : packed).handle(request)
        }
    }

    /// The lighter one failed twice, and the server didn't say why: that may have been the connection. The file plays
    /// again here too, and turns lighter by itself when it has to wait. The same on both. Here also where the server
    /// has a limit of its own by then, as for a phone that left home, and where the film itself had `stopped` there a
    /// moment before.
    @Test(arguments: [(false, false), (true, false), (false, true)])
    func aLighterStreamThatFailsTwiceGivesWayToTheFile(leftHome: Bool, stopped: Bool) async throws {
        let (server, left) = (lifelike, Locked(false))
        let transport = FakeTransport {
            left.value && Fixture.isPlaybackInfo($0)
                ? (200, Fixture.data("playbackinfo-limited.json")) : try server.handle($0)
        }
        let (model, engines) = try onFakeEngine(transport)
        await model.start()
        left.value = leftHome
        engines.made.last?.send(.time(700, duration: 3_000, buffered: 700))
        if stopped {
            model.streamFailed()
            await waitUntil { engines.made.count == 2 && engines.made.last?.played == true }
        }
        let film = try #require(engines.made.last)
        film.send(.state(.waiting(nil)))
        await model.chooseQuality(.limit(8_000_000))
        #expect(model.method == .transcode && film.closed)
        for _ in 1...2 {
            #expect(model.manualQuality == .limit(8_000_000))
            let asked = asks(transport)
            model.streamFailed()
            await waitUntil { asks(transport) > asked && !model.recovering }
        }
        await waitUntil { engines.made.last?.played == true && engines.made.last !== film }
        #expect(model.method == .directPlay && model.quality == .original && model.error == nil)
        #expect(model.notice == "Couldn’t make that change. Try again.")
        #expect(await turnsLighter(model, try #require(engines.made.last), transport))
        await model.stop()
    }

    /// On cellular by then, where the film weighs more than Settings lets it, there is no file to go back to: the
    /// lighter one keeps its tries. The player closed, and said that the server can't lower the quality.
    @Test func aLighterStreamThatFailsOnCellularKeepsItsTries() async throws {
        let transport = lifelike
        let (model, engines) = try onFakeEngine(transport, prefs: try savesCellularData(), sleep: retrying)
        await model.start()
        let film = try #require(engines.made.last)
        film.send(.time(700, duration: 3_000, buffered: 700))
        film.send(.state(.waiting(nil)))
        await model.chooseQuality(.limit(20_000_000))
        await model.networkChanged(onCellular: true)
        for _ in 1...2 {
            let asked = asks(transport)
            model.streamFailed()
            await waitUntil { asks(transport) > asked && !model.recovering }
        }
        #expect(model.error == nil && model.method == .transcode && model.manualQuality == .limit(20_000_000))
        await model.stop()
    }

    /// For a TV the server draws a picture subtitle into the film. One that can't has its tries, and then the title
    /// says so. The film it went back to came with the subtitle, so converted again, and was asked for without end.
    @Test func aSubtitleTheServerCantDrawInEndsOnATV() async throws {
        let (packed, drawn) = (Fixture.playbackServer(.remux), Fixture.playbackServer(.transcode))
        let transport = FakeTransport { request in
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            return try (body?["SubtitleStreamIndex"] as? Int == 3 ? drawn : packed).handle(request)
        }
        let (model, _) = try onFakeEngine(
            transport,
            sleep: { if $0 > PlayerSessionRules.retryInterval { try await Task.sleep(for: .seconds(3_600)) } })
        await model.start()
        await model.setAirPlayVideo(true)
        model.session.played = true
        model.select(subtitle: 3)
        await waitUntil { model.method == .transcode }
        for _ in 1...10 where model.error == nil {
            let asked = asks(transport)
            model.streamFailed()
            // A failure told while the next stream still opens isn't this one's.
            await waitUntil { model.error != nil || asks(transport) > asked && !model.recovering && !model.isSwitching }
        }
        #expect(model.error != nil)
        await model.stop()
    }

    /// Picked again while the film is on its way back, and refused again: the film is still what it goes back to. The
    /// same on both.
    @Test func aPickOnTheWayBackKeepsTheFilm() async throws {
        let transport = GatedTransport(Fixture.brokenConverter(of: mpvOnly(.limited)))
        let (model, engines) = try onFakeEngine(transport)
        await model.start()
        let film = try #require(engines.made.last)
        film.send(.time(700, duration: 3_000, buffered: 700))
        film.send(.state(.waiting(nil)))
        engines.holdsLanding = true
        await model.chooseQuality(.limit(8_000_000))
        try await engines.asksForSegments()
        transport.hold(Fixture.isPlaybackInfo)
        engines.made.last?.send(.failed)
        await transport.untilHeld()
        let again = Task { await model.chooseQuality(.limit(8_000_000)) }
        await transport.untilHeld(2)
        transport.open()
        await again.value
        await waitUntil { engines.made.count == 3 }
        try await engines.asksForSegments()
        engines.holdsLanding = false
        engines.made.last?.send(.failed)
        await waitUntil { engines.made.last?.played == true }
        #expect(model.method == .directPlay && model.quality == .original && model.error == nil)
        #expect(engines.made.last?.started == 700)
        await model.stop()
    }

    /// Asked for in place of an HDR film, the lighter one doesn't open in AVPlayer either, and then not in mpv, refused
    /// or without a word. The film comes back in AVPlayer, which keeps its HDR, and nothing is asked.
    @Test(arguments: [false, true]) func anHDRFilmComesBackInItsOwnPlayer(refused: Bool) async throws {
        let server = mpvOnly(.limited, standard: .limited)
        let transport = GatedTransport(refused ? Fixture.brokenConverter(of: server) : server)
        let (model, engines) = try onFakeEngine(transport, copy: copy(hdr: true), player: { Stuck() })
        await model.start()
        #expect(model.engineKind == .avPlayer && model.method == .directPlay)
        model.session.played = true
        transport.hold { $0.url?.pathExtension == "m3u8" }
        engines.holdsLanding = true
        await model.chooseQuality(.limit(8_000_000))
        #expect(model.method == .transcode)
        model.streamFailed()
        await waitUntil { engines.made.count == 1 }
        transport.open()
        if refused { try await engines.asksForSegments() }
        // Beside the last one or in its place: whenever it is there to fail.
        await waitUntil {
            engines.made.last?.send(.failed)
            return model.method == .directPlay
        }
        #expect(model.engineKind == .avPlayer && model.quality == .original)
        #expect(model.question == nil && model.error == nil && engines.made.count == 1)
        await model.stop()
    }

    /// A conversion makes way for the next one even where the server refuses that: the old one may hold the only
    /// converter there is. Once the new one plays, nothing is held against the server. The same on both. `silent`: mpv
    /// waits for an answer that never comes, until the time beside the old one is over. From then on it has the time of
    /// any that was refused, and is asked for again: the picture stood still for minutes.
    @Test(arguments: [false, true]) func aRefusedStreamTakesOverFromAConversion(silent: Bool) async throws {
        let breaks = Mutex(false)
        let late = Locked(false)
        let transport = Fixture.brokenConverter(of: mpvOnly(.limited)) { breaks.withLock { $0 } }
        let (model, engines) = try onFakeEngine(
            transport,
            sleep: {
                if $0 == PlayerSessionRules.refusalWait { return }
                while !late.value || $0 != KeepUpOffer.stallLimit { try await Task.sleep(for: .milliseconds(10)) }
            })
        await model.start()
        let film = try #require(engines.made.last)
        await waitUntil { film.played }
        #expect(await turnsLighter(model, film, transport))
        await waitUntil { engines.made.count == 2 && engines.made[1].played }
        let first = try #require(engines.made.last)
        // It has loaded some of it itself, so it isn't mpv that finds no way to the server.
        first.observedBitrate = 60_000_000
        breaks.withLock { $0 = true }
        engines.holdsLanding = true
        #expect(await turnsLighter(model, first, transport))
        await waitUntil { engines.made.count == 3 }
        try #require(engines.made.count == 3)
        let second = engines.made[2]
        second.observedBitrate = 60_000_000
        // mpv refuses a seek while it loads.
        second.holdsSeeks = true
        try await engines.asksForSegments()
        breaks.withLock { $0 = false }
        let asked = asks(transport)
        if silent { late.value = true } else { second.send(.failed) }
        await waitUntil { first.closed }
        if silent {
            await waitUntil { asks(transport) > asked }
            #expect(asks(transport) > asked)
        } else {
            #expect(model.engine === second && model.method == .transcode && model.error == nil)
            engines.holdsLanding = false
            second.send(.landed)
            #expect(await turnsLighter(model, second, transport))
        }
        await model.stop()
    }

    /// The film began to wait while the lighter stream loaded beside it. Once that one doesn't come, the wait counts.
    @Test func aWaitBesideAStreamThatDoesntComeCounts() async throws {
        let transport = mpvOnly(.limited)
        let (model, engines) = try onFakeEngine(
            transport, sleep: { if $0 != KeepUpOffer.longStall { try await Task.sleep(for: .seconds(3_600)) } })
        await model.start()
        let film = try #require(engines.made.last)
        await waitUntil { film.played }
        film.send(.time(700, duration: 3_000, buffered: 700))
        engines.holdsLanding = true
        let picking = Task { await model.chooseQuality(.limit(8_000_000)) }
        await waitUntil { engines.made.count == 2 }
        film.send(.state(.waiting(nil)))
        let asked = asks(transport)
        engines.made.last?.send(.failed)
        await picking.value
        await waitUntil { asks(transport) > asked }
        #expect(model.manualQuality == nil && model.quality != .original && model.error == nil)
        await model.stop()
    }

    /// A TV asks the server for itself, and gets what there is: a film mpv plays here as the file still goes to it.
    @Test func aTVStillGetsWhatTheServerHas() async throws {
        let transport = Fixture.brokenConverter(of: mpvOnly(.limited, standard: .transcode))
        let loading = PlaylistAsset(subtitles: [("English - SRT", "en")])
        var onTV = false
        let (model, engines) = try onFakeEngine(
            transport, player: { onTV ? Itemless() : AVPlayer(playerItem: loading.item()) })
        await model.start()
        await waitUntil { engines.made.last?.played == true }
        await model.chooseQuality(.limit(8_000_000))
        #expect(model.engineKind == .mpv && model.notice == "Couldn’t make that change. Try again.")
        onTV = true
        await model.setAirPlayVideo(true)
        #expect(model.engineKind == .avPlayer && model.engineReason == "AirPlay video is active.")
        await model.stop()
    }

    /// Refused, a film that the server can only convert says so after a moment: no player here could show it.
    @Test func aFilmThatCanOnlyBeConvertedEndsInTheServersWords() async throws {
        let transport = Fixture.brokenConverter(of: Fixture.playbackServer(.transcode))
        let (model, engines) = try onFakeEngine(transport, sleep: refusing)
        await model.start()
        await waitUntil { model.error != nil }
        #expect(model.error == "Server couldn’t start this title." && engines.made.isEmpty)
        await model.stop()
    }

    /// The first stream in mpv refused: one lighter than the file for a server's own internet limit, or for a quality
    /// carried over from the last title. The file plays. The same on both for a quality, which the next title doesn't
    /// get either.
    @Test(arguments: [false, true]) func aFirstStreamInMPVGivesWayToTheFile(carried: Bool) async throws {
        let limits = FakeTransport {
            Fixture.isPlaybackInfo($0) ? (200, Fixture.data("playbackinfo-limited.json")) : (204, Data())
        }
        let engines = Engines()
        engines.holdsLanding = true
        let (model, _) = try onFakeEngine(
            Fixture.brokenConverter(of: carried ? mpvOnly(.limited) : limits), engines: engines)
        if carried { model.inherit(quality: .limit(8_000_000), timer: nil) }
        await model.start()
        #expect(model.method == .transcode)
        engines.holdsLanding = false
        try await engines.asksForSegments()
        engines.made.last?.send(.failed)
        await waitUntil { engines.made.last?.played == true }
        #expect(model.method == .directPlay && model.manualQuality == nil && model.error == nil)
        #expect(model.notice == (carried ? "Couldn’t make that change. Try again." : nil))
        await model.stop()
    }

    /// The first stream refused, asked for because the speed test read low: the film plays as from a server that may
    /// not convert. The same on both, but that the Mac tests no speed: there it is a file in another container.
    @Test func aFirstStreamThatNeverComesGivesWayToTheFile() async throws {
        let transport = breaks
        let (model, engines) = try onFakeEngine(transport, prefs: prefs(.limit(8_000_000)), sleep: refusing)
        model.automaticBitrateLimit = 4_000_000
        await model.start()
        await waitUntil { engines.made.last?.played == true }
        let film = try #require(engines.made.last)
        #expect(transport.requests.contains { $0.url?.pathExtension == "m3u8" })
        #expect(model.engine === film && model.method == .directPlay && model.error == nil && model.notice == nil)
        #expect(await !turnsLighter(model, film, transport))
        await model.stop()
    }

    /// Another quality the server doesn't answer for: the stream plays on under the choice it had, and a notice says
    /// the new one didn't take. The same on both.
    @Test func aPickTheServerDoesntAnswerLeavesTheStreamAlone() async throws {
        let away = Mutex(false)
        let transport = troubled(mpvOnly(.limited)) {
            if away.withLock({ $0 }) { throw JellyfinError.unreachable }
            return nil
        }
        let (model, engines) = try onFakeEngine(transport)
        await model.start()
        let engine = try #require(engines.made.last)
        await waitUntil { engine.played }
        away.withLock { $0 = true }
        await model.chooseQuality(.limit(8_000_000))
        #expect(model.error == nil && !engine.closed && model.engine === engine && model.isPlaying && !model.recovering)
        #expect(model.quality == .original && model.manualQuality == nil && !model.isSwitching)
        #expect(model.notice == "Couldn’t make that change. Try again.")
        // Nor does it count as a pick: the stream still shrinks by itself when it can't keep up.
        away.withLock { $0 = false }
        engine.send(.time(700, duration: 3_000, buffered: 700))
        for state in [EngineState.waiting(nil), .playing, .waiting(nil)] { engine.send(.state(state)) }
        await waitUntil { model.quality == .limit(60_000_000) }
        await model.stop()

        // A track of a converted stream is asked for the same way.
        let converts = troubled(Fixture.playbackServer(.transcode)) {
            if away.withLock({ $0 }) { throw JellyfinError.unreachable }
            return nil
        }
        let converted = try onAVPlayer(converts)
        await converted.start()
        let playing = converted.audioIndex
        away.withLock { $0 = true }
        converted.select(audio: 5)
        await waitUntil { converted.notice != nil }
        #expect(converted.notice == "Couldn’t make that change. Try again." && converted.error == nil)
        #expect(converted.audioIndex == playing)
        await converted.stop()
    }

    /// Picked just as mpv closes for the pick before it, there is nothing left to play on: the film stood still for
    /// good under that notice. It is asked for again, as after any break, and stays paused if it was. The Mac's player
    /// closes at once.
    @Test(arguments: [false, true]) func aPickWhileThePlayerClosesForAnotherIsAskedForAgain(paused: Bool) async throws {
        let fails = Locked(false)
        let transport = troubled(mpvOnly(.limited)) {
            guard fails.value else { return nil }
            fails.value = false
            throw JellyfinError.unreachable
        }
        let (model, engines) = try onFakeEngine(transport, sleep: retrying)
        await model.start()
        let film = try #require(engines.made.last)
        await waitUntil { film.played }
        if paused { model.togglePlayback() }
        var later: Task<Void, Never>?
        film.whileEnding = { [asks] in
            let before = asks(transport)
            fails.value = true
            later = Task { await model.chooseQuality(.limit(4_000_000)) }
            await waitUntil { asks(transport) > before }
        }
        await model.chooseQuality(.limit(8_000_000))
        await later?.value
        let last = try #require(engines.made.last)
        await waitUntil { paused ? !model.isSwitching : last.played }
        #expect(engines.made.count == 3 && model.engine === last && engines.made[1].closed && last.played != paused)
        #expect(model.quality == .limit(4_000_000) && model.error == nil && !model.recovering)
        await model.stop()
    }

    /// The lower quality asked for by itself after two starved waits, with the connection gone: the stream goes on
    /// waiting as it was, and nothing is said of a change nobody made. The same on both.
    @Test func aDropTheServerDoesntAnswerLeavesTheStreamAlone() async throws {
        let away = Mutex(false)
        let transport = troubled(mpvOnly(.limited)) {
            if away.withLock({ $0 }) { throw JellyfinError.unreachable }
            return nil
        }
        let (model, engines) = try onFakeEngine(transport)
        await model.start()
        let opening = asks(transport)
        let engine = try #require(engines.made.last)
        engine.send(.time(700, duration: 3_000, buffered: 700))
        away.withLock { $0 = true }
        for state in [EngineState.waiting(nil), .playing, .waiting(nil)] { engine.send(.state(state)) }
        await waitUntil { asks(transport) > opening && !model.isSwitching }
        #expect(model.error == nil && !engine.closed && model.engine === engine && !model.recovering)
        #expect(model.quality == .original && model.notice == nil)
        await model.stop()
    }

    /// The same drop, with the stream given up as stopped before the server answers: the connection went, it wasn't
    /// slow. The title comes back as it was, and nothing is said of a lower quality. The same on both.
    @Test func aDropTheConnectionCutsOffComesBackAsItWas() async throws {
        let cut = Mutex(false)
        let server = troubled(mpvOnly(.limited)) {
            if cut.withLock({ defer { $0 = false }; return $0 }) { throw JellyfinError.unreachable }
            return nil
        }
        let transport = GatedTransport(server)
        let (model, engines) = try onFakeEngine(transport, sleep: retrying)
        await model.start()
        let engine = try #require(engines.made.last)
        engine.send(.time(700, duration: 3_000, buffered: 700))
        transport.hold { Fixture.limit(asked: $0) == 60_000_000 }
        for state in [EngineState.waiting(nil), .playing, .waiting(nil)] { engine.send(.state(state)) }
        await transport.untilHeld()
        model.streamFailed()
        cut.withLock { $0 = true }
        transport.open()
        await waitUntil { engines.made.count == 2 }
        #expect(Fixture.limits(asked: server.requests).suffix(1) == [120_000_000] && model.quality == .original)
        #expect(engines.made.last?.started == 700 && model.notice == nil && model.error == nil)
        await model.stop()
    }

    /// The phone only: AVPlayer reads as paused once its stream failed, and a phone that locks itself by then asks for
    /// no more. The screen stays on until the title is back or given up, unless the person had paused it.
    @Test(arguments: [false, true]) func theScreenStaysOnWhileItReconnects(paused: Bool) async throws {
        let away = Mutex(false)
        let transport = troubled(mpvOnly(.direct)) {
            if away.withLock({ $0 }) { throw JellyfinError.unreachable }
            return nil
        }
        let (model, engines) = try onFakeEngine(transport, sleep: retrying)
        await model.start()
        let engine = try #require(engines.made.last)
        await waitUntil { engine.played }
        engine.send(.time(700, duration: 3_000, buffered: 720))
        if paused { model.togglePlayback() }
        #expect(model.showsPlaying == !paused)
        away.withLock { $0 = true }
        model.streamFailed()
        engine.send(.state(.paused))
        #expect(model.recovering && !model.isPlaying && model.showsPlaying == !paused)
        await waitUntil { model.error != nil }
        #expect(!model.showsPlaying)
        await model.stop()
    }

    /// Until a stream lands its player says paused, and mpv nothing: the button said Play beside the spinner, and the
    /// first press on it paused nothing. A title opens as the last press says, one made before the server has answered
    /// too. The same on both (the Mac's is `aPauseBeforeTheFirstPictureHolds`).
    @Test(arguments: [false, true]) func aPauseWhileATitleOpensHolds(early: Bool) async throws {
        let engines = Engines()
        engines.holdsLanding = true
        let (model, _) = try onFakeEngine(mpvOnly(.direct), engines: engines)
        #expect(model.showsPlaying)
        if early { model.togglePlayback() }
        await model.start()
        let engine = try #require(engines.made.last)
        #expect(model.showsPlaying == !early)
        if !early { model.togglePlayback() }
        #expect(!model.showsPlaying)
        engine.send(.landed)
        for _ in 0..<50 { await Task.yield() }
        #expect(!engine.played && !model.showsPlaying)
        model.togglePlayback()
        await waitUntil { engine.played }
        #expect(model.showsPlaying)
        await model.stop()
    }

    /// Another device's Play and Pause are one toggle, which goes by the button here. Told that a title still opening was
    /// paused, it showed Play, and that press paused the film. A press made here is told at once too, and one made before
    /// the server has answered (`paused`) with the first report. The same on both.
    @Test(arguments: [false, true]) func whileATitleOpensTheServerHearsWhatTheButtonSays(paused: Bool) async throws {
        let transport = mpvOnly(.direct)
        let engines = Engines()
        engines.holdsLanding = true
        let (model, _) = try onFakeEngine(transport, engines: engines)
        if paused { model.togglePlayback() }
        await model.start()
        func told(_ report: String = "/Progress") -> [Bool?] {
            posted(transport, "/Sessions/Playing" + report).map { $0["IsPaused"] as? Bool }
        }
        await waitUntil { !told("").isEmpty }
        #expect(told("") == [paused])
        // Any command from there is answered with a report, this one with two.
        model.remote(.setVolume(50), from: "s1")
        await waitUntil { !told().isEmpty }
        #expect(told().allSatisfy { $0 == paused } && model.showsPlaying != paused)
        model.togglePlayback()
        await waitUntil { told().last == !paused }
        model.remote(.playPause, from: "s1")
        await waitUntil { told().last == paused }
        #expect(model.showsPlaying != paused)
        await model.stop()
    }

    /// The button says that a stream asked for again plays on, and the Lock Screen's clock ran by it over a still picture,
    /// up to a minute. Nor does a Pause and a Play pressed meanwhile start it. The same on both.
    @Test func noClockRunsWhileAStreamIsAskedForAgain() async throws {
        let away = Mutex(false)
        let transport = troubled(mpvOnly(.direct)) {
            if away.withLock({ $0 }) { throw JellyfinError.unreachable }
            return nil
        }
        let (model, engines) = try onFakeEngine(transport)
        await model.start()
        let engine = try #require(engines.made.last)
        await waitUntil { engine.played }
        engine.send(.time(700, duration: 3_000, buffered: 720))
        #expect(model.pictureRuns)
        away.withLock { $0 = true }
        model.streamFailed()
        // As AVPlayer does, which has nothing more to say then.
        engine.send(.state(.paused))
        engine.onEvent = nil
        #expect(model.showsPlaying && !model.pictureRuns)
        model.togglePlayback()
        model.togglePlayback()
        #expect(model.recovering && model.showsPlaying && !model.pictureRuns)
        await model.stop()
    }

    /// The phone only: moved to the TV while it still opens, a film started here as it landed. `early`: the move fails, and
    /// before the server here has answered. The film then plays as if nobody had asked.
    @Test(arguments: [false, true]) func aMoveHoldsATitleThatOpens(early: Bool) async throws {
        let engines = Engines()
        engines.holdsLanding = true
        let (model, _) = try onFakeEngine(mpvOnly(.direct), engines: engines)
        if early {
            _ = model.pauseForMove()
            model.resumeAfterMove()
        }
        await model.start()
        let engine = try #require(engines.made.last)
        if !early { _ = model.pauseForMove() }
        engine.send(.landed)
        if early { await waitUntil { engine.played } } else { for _ in 0..<50 { await Task.yield() } }
        #expect(engine.played == early && model.showsPlaying == early)
        await model.stop()
    }

    /// The phone only: Play Here waits for the title to open here. One paused meanwhile has, and stands as was asked: it
    /// passed for a device that didn't respond, and was closed.
    @Test func aTitlePausedWhileItOpensHasOpened() async throws {
        let engines = Engines()
        engines.holdsLanding = true
        let (model, _) = try onFakeEngine(mpvOnly(.direct), engines: engines)
        await model.start()
        let engine = try #require(engines.made.last)
        model.togglePlayback()
        async let opened = model.waitUntilPlaying(until: .now + 60) { !engine.closed }
        for _ in 0..<50 { await Task.yield() }
        engine.send(.landed)
        #expect(await opened)
        await model.stop()
    }

    /// The phone only: one paused under the spinner comes up as `opening` ends, and its controls with it, or the still
    /// picture had nothing on it (walk, 2026-12-25; the Mac's come by its clock). A skip while paused opens nothing: a
    /// double tap only skips.
    @Test func aTitlePausedWhileItOpensComesUpPaused() async throws {
        let engines = Engines()
        engines.holdsLanding = true
        let (model, _) = try onFakeEngine(mpvOnly(.direct), engines: engines)
        await model.start()
        let engine = try #require(engines.made.last)
        model.togglePlayback()
        #expect(model.opening && !model.showsPlaying)
        engine.send(.landed)
        await waitUntil { !model.opening }
        #expect(!model.showsPlaying)
        engine.holdsSeeks = true
        model.seek(by: 10)
        #expect(!model.opening && !model.showsPlaying)
        await model.stop()
    }

    /// Home Wi-Fi left behind, the server answers at another of its addresses: the title that stopped plays on from
    /// there, its reports too. While it answers at none, nothing is sent to the last one, which may be another server's
    /// by now. The same on both.
    @Test func aServerFoundAtAnotherAddressIsAskedThere() async throws {
        let home = mpvOnly(.direct), outside = mpvOnly(.direct)
        let (model, engines) = try onFakeEngine(home, sleep: retrying)
        var looks = 0
        model.session.currentClient = { [self] finding in
            looks += finding ? 1 : 0
            return looks < 3 ? client(home, token: nil) : client(outside)
        }
        await model.start()
        let first = try #require(engines.made.last)
        first.send(.time(700, duration: 3_000, buffered: 720))
        let asked = asks(home)
        model.streamFailed()
        await waitUntil { engines.made.count == 2 }
        #expect(engines.made.last?.started == 700 && asks(home) == asked && looks == 3)
        await waitUntil { posted(outside, "/Sessions/Playing").count == 1 }
        #expect(posted(outside, "/Sessions/Playing/Stopped").first?["PositionTicks"] as? Int64 == 700 * second)
        await model.stop()
    }

    // MARK: Phone only: a call, and cellular

    /// mpv hears nothing of a call, and its picture stood still with Pause showing. The title pauses, and plays on once
    /// the system gives the sound back, which is taken first. One that was still opening waits for that too.
    @Test func aCallPausesMPVAndTheSoundIsTakenBackBeforeItPlays() async throws {
        let engines = Engines()
        engines.holdsLanding = true
        let (model, _) = try onFakeEngine(mpvOnly(.direct), engines: engines)
        await model.start()
        let engine = try #require(engines.made.last)
        model.interruptionBegan()
        engine.send(.landed)
        for _ in 0..<50 { await Task.yield() }
        #expect(!engine.played && !model.showsPlaying)
        model.interruptionEnded(shouldResume: true)
        #expect(engine.played && model.showsPlaying)

        model.interruptionBegan()
        #expect(!engine.played && !model.showsPlaying)
        var silent = false
        model.onNowPlayingChange = { if $0, !engine.played { silent = true } }
        model.interruptionEnded(shouldResume: true)
        #expect(engine.played && model.showsPlaying && silent)
        await model.stop()
    }

    /// The limit for cellular goes with the first request, so a heavier file, which would play as it is, comes converted
    /// from the start. A lighter one plays as it is. The same limit on both networks still holds for more on cellular.
    @Test func cellularsLimitHoldsForAFilePlayedAsItIs() async throws {
        let prefs = try savesCellularData()
        func opened(_ copy: PlayableCopy? = nil, onCellular: Bool) async throws -> (TouchPlayerModel, FakeTransport) {
            let transport = Fixture.playbackServer(.limited)
            let (model, _) = try onFakeEngine(transport, copy: copy, prefs: prefs)
            model.useQuality(onCellular: onCellular)
            await model.start()
            return (model, transport)
        }
        let (heavy, asked) = try await opened(onCellular: true)
        #expect(Fixture.limits(asked: asked.requests) == [8_000_000] && heavy.method == .transcode)
        await heavy.stop()

        let (light, _) = try await opened(copy(bitrate: 5_000_000), onCellular: true)
        #expect(light.method == .directPlay)
        await light.stop()

        prefs.defaults.set(8_000_000, forKey: Preferences.Key.maxBitrate.rawValue)
        let (leaving, again) = try await opened(onCellular: false)
        #expect(leaving.method == .directPlay)
        await leaving.networkChanged(onCellular: true)
        #expect(Fixture.limits(asked: again.requests).last == 8_000_000 && leaving.method == .transcode)
        await leaving.stop()

        // A server that may not convert can't keep to the limit, and it is the limit that stands in the way.
        let onlyFile = FakeTransport { request in
            guard Fixture.isPlaybackInfo(request) else { return (204, Data()) }
            return (200, Data(#"{"MediaSources":[{"Id":"m1"}],"PlaySessionId":"p"}"#.utf8))
        }
        let (stuck, _) = try onFakeEngine(onlyFile, prefs: prefs)
        stuck.useQuality(onCellular: true)
        await stuck.start()
        #expect(stuck.error == "Server can’t lower this title’s quality to your limit. Change Quality on Cellular in Settings › Playback.")
        #expect(DiagnosticsReport.lastPlay(in: prefs.defaults)?.limit == 8_000_000, "the report says it too")
        await stuck.stop()
    }

    /// From Wi-Fi to cellular mid-title: Settings' quality for cellular, as if the title had started there. A
    /// conversion is asked for again under its limit, one lowered by itself comes down to it, a file under it plays
    /// on, and a pick made for the title holds.
    @Test func cellularBringsItsOwnQualityMidTitle() async throws {
        let prefs = try savesCellularData()
        let converts = Fixture.playbackServer(.transcode)
        let (converted, _) = try onFakeEngine(converts, prefs: prefs)
        await converted.start()
        let opening = Fixture.limits(asked: converts.requests).count
        await converted.networkChanged(onCellular: true)
        #expect(Fixture.limits(asked: converts.requests).last == 8_000_000 && converted.quality == .limit(8_000_000))
        let asked = Fixture.limits(asked: converts.requests).count
        #expect(asked > opening)
        await converted.networkChanged(onCellular: true)
        #expect(Fixture.limits(asked: converts.requests).count == asked, "still on cellular")
        await converted.networkChanged(onCellular: false)
        #expect(Fixture.limits(asked: converts.requests).last != 8_000_000 && converted.quality == .original)
        await converted.stop()

        let limited = mpvOnly(.limited)
        let (lowered, engines) = try onFakeEngine(limited, prefs: prefs)
        await lowered.start()
        let engine = try #require(engines.made.last)
        engine.send(.time(700, duration: 3_000, buffered: 700))
        for state in [EngineState.waiting(nil), .playing, .waiting(nil)] { engine.send(.state(state)) }
        await waitUntil { lowered.quality == .limit(60_000_000) && !lowered.isSwitching }
        await lowered.networkChanged(onCellular: true)
        #expect(Fixture.limits(asked: limited.requests).last == 8_000_000 && lowered.quality == .limit(8_000_000))
        await lowered.stop()

        let plays = Fixture.playbackServer(.direct)
        let (direct, _) = try onFakeEngine(
            plays, copy: copy(bitrate: 5_000_000, container: "mp4"), prefs: prefs)
        await direct.start()
        await direct.networkChanged(onCellular: true)
        #expect(direct.quality == .limit(8_000_000))
        #expect(Fixture.reports(plays.requests) == [""], "the same file, so no new session")
        await direct.chooseQuality(.limit(20_000_000))
        await direct.networkChanged(onCellular: false)
        #expect(Fixture.limits(asked: plays.requests).last == 20_000_000 && direct.quality == .limit(20_000_000))
        await direct.stop()
    }

    /// On Wi-Fi again while the title is in Picture in Picture: the original plays in the other player, which takes the
    /// small window away. It is asked for once the window closes, and not when the phone is back on cellular by then.
    @Test func wifisQualityWaitsForPictureInPictureToClose() async throws {
        let transport = Fixture.playbackServer(.limited)
        let (model, _) = try onFakeEngine(transport, prefs: try savesCellularData())
        model.useQuality(onCellular: true)
        await model.start()
        let opening = asks(transport)
        model.pictureInPicture = true
        await model.networkChanged(onCellular: false)
        #expect(asks(transport) == opening && model.method == .transcode)
        await model.networkChanged(onCellular: true)
        model.pictureInPicture = false
        for _ in 0..<50 { await Task.yield() }
        #expect(asks(transport) == opening && model.method == .transcode, "back on cellular")

        model.pictureInPicture = true
        await model.networkChanged(onCellular: false)
        model.pictureInPicture = false
        await waitUntil { model.method == .directPlay }
        #expect(Fixture.limits(asked: transport.requests).last == 120_000_000 && model.quality == .original)
        await model.stop()
    }

    /// Settings with 8 Mbps on cellular and the original on Wi-Fi.
    private func savesCellularData() throws -> Preferences {
        let prefs = try prefs()
        prefs.defaults.set(8_000_000, forKey: Preferences.Key.cellularMaxBitrate.rawValue)
        return prefs
    }

    /// Leaving home stops the stream and changes the network at once: the file is the same, and wanted all the more. So
    /// is the one a subtitle just picked asked for.
    @Test(arguments: [false, true])
    func aStreamAlreadyAskedForAsTheNetworkChangesStillComes(picked: Bool) async throws {
        let server = Fixture.playbackServer(.direct)
        let transport = GatedTransport(server)
        let (model, _) = try onFakeEngine(
            transport, copy: copy(bitrate: 5_000_000, container: "mp4"), prefs: try savesCellularData(),
            sleep: retrying)
        await model.start()
        await waitUntil { model.isPlaying }
        transport.hold(Fixture.isPlaybackInfo)
        if picked { model.select(subtitle: 2) } else { model.streamFailed() }
        await transport.untilHeld()
        let change = Task { await model.networkChanged(onCellular: true) }
        await transport.untilHeld(2)
        transport.open()
        await change.value
        #expect(!model.recovering && model.method == .directPlay)
        #expect(Fixture.reports(server.requests) == ["", "Stopped", ""])
        await model.stop()
    }

    // MARK: (10) An early end

    /// An end well short of the title's length is a stream that stopped coming: it is asked for again like a break,
    /// and a second one inside the minute is taken as the end. The same on both.
    @Test func anEarlyEndIsAskedForAgainAndASecondIsTheEnd() async throws {
        let transport = mpvOnly(.direct)
        let (model, engines) = try onFakeEngine(transport)
        await model.start()
        let opening = asks(transport)
        let engine = try #require(engines.made.last)
        engine.send(.time(700, duration: 3_000, buffered: 700))
        engine.send(.ended)
        #expect(!model.ended)
        await waitUntil { !model.recovering && engines.made.count == 2 }
        #expect(asks(transport) == opening * 2)
        let next = try #require(engines.made.last)
        #expect(next.started == 700)
        next.send(.time(700, duration: 3_000, buffered: 700))
        next.send(.ended)
        #expect(model.ended && model.error == nil)
        #expect(asks(transport) == opening * 2)
        await model.stop()
    }

    // MARK: (14) Stop

    /// A title that never opened tells Trakt nothing when it closes: resumed at 85%, its stop would count as watched.
    /// The server hears nothing either, unless it had said how the title plays. The same on both.
    @Test(arguments: [true, false]) func stoppingWhatNeverOpened(answered: Bool) async throws {
        let transport = answered ? mpvOnly(.direct) : Fixture.playbackServer(.fails)
        let engines = Engines()
        engines.holdsLanding = true
        let (model, _) = try onFakeEngine(transport, start: .exact(2_550 * second), engines: engines)
        var scrobbles: [TraktScrobble.Action] = []
        model.scrobble = { action, _ in scrobbles.append(action) }
        await model.start()
        await model.stop()
        #expect(scrobbles.isEmpty && Fixture.reports(transport.requests) == (answered ? ["", "Stopped"] : []))
    }

    /// A title that played: one Stopped to the server and one stop to Trakt, however many times stop is called. The
    /// same on both.
    @Test func stoppingTwiceReportsOnce() async throws {
        let transport = mpvOnly(.direct)
        let (model, _) = try onFakeEngine(transport)
        var scrobbles: [TraktScrobble.Action] = []
        model.scrobble = { action, _ in scrobbles.append(action) }
        await model.start()
        await model.stop()
        await model.stop()
        #expect(scrobbles.filter { $0 == .stop }.count == 1)
        #expect(Fixture.reports(transport.requests).filter { $0 == "Stopped" }.count == 1)
    }

    /// DIFFERS. A second stop while the first one's report is still on its way returns at once on the phone. On the
    /// Mac it waits for that report. The time limit turns a stop that waits into a failure, where it would hang.
    @Test(.timeLimit(.minutes(1))) func aSecondStopWhileTheFirstReports() async throws {
        let transport = GatedTransport(mpvOnly(.direct))
        let (model, _) = try onFakeEngine(transport)
        await model.start()
        transport.hold { $0.url?.path == "/Sessions/Playing/Stopped" }
        let first = Task { await model.stop() }
        await transport.untilHeld()
        await model.stop()
        #expect(transport.held == 1, "the second stop returned while the first one's report was still held")
        transport.open()
        await first.value
    }

    // MARK: (4) A stale answer

    /// A second Quality pick made while the server is still answering the first: the first one's answer is dropped
    /// when it comes, and what plays is what was picked last. No session is begun for the dropped one. The same on
    /// both.
    @Test func anAnswerToAnOlderPickIsDropped() async throws {
        let inner = mpvOnly(.limited)
        let transport = GatedTransport(inner)
        let (model, engines) = try onFakeEngine(transport)
        await model.start()
        #expect(engines.made.count == 1)
        transport.hold { Fixture.isPlaybackInfo($0) && Fixture.limit(asked: $0) == 8_000_000 }
        let older = Task { await model.chooseQuality(.limit(8_000_000)) }
        await transport.untilHeld()
        await model.chooseQuality(.limit(4_000_000))
        #expect(engines.made.count == 2 && model.engine === engines.made.last)
        transport.open()
        await older.value
        #expect(engines.made.count == 2 && model.engine === engines.made.last && model.quality == .limit(4_000_000))
        #expect(Fixture.reports(inner.requests).filter { $0 == "" }.count == 2)
        await model.stop()
    }

    // MARK: (6) Which waits count

    /// DIFFERS. On the phone every wait after landing counts as the link falling behind, so two starved waits that
    /// each follow a pause lower the quality. On the Mac a wait that follows a pause is a resume loading and lowers
    /// nothing; only a wait that follows playing counts there.
    @Test func whichWaitsCountTowardALowerQuality() async throws {
        let transport = mpvOnly(.limited)
        let (model, engines) = try onFakeEngine(transport)
        await model.start()
        let opening = Fixture.limits(asked: transport.requests)
        let engine = try #require(engines.made.last)
        engine.send(.time(700, duration: 3_000, buffered: 700))
        for state in [EngineState.paused, .waiting(nil), .paused, .waiting(nil)] { engine.send(.state(state)) }
        // The quality is set before the server is asked for it.
        await waitUntil { model.quality == .limit(60_000_000) && Fixture.limits(asked: transport.requests).count > opening.count }
        #expect(Fixture.limits(asked: transport.requests).dropFirst(opening.count).allSatisfy { $0 == 60_000_000 })
        #expect(Fixture.limits(asked: transport.requests).count > opening.count)
        await model.stop()
    }

    // MARK: (8) The step down and a pick

    /// Two starved waits lower the quality a step when nobody picked one, and change nothing under a pick: a pick is
    /// held. The same on both. DIFFERS in what the person is told of the drop: a notice on the phone; nothing on the
    /// Mac.
    @Test func theStepDownLeavesAPickAlone() async throws {
        let free = mpvOnly(.limited)
        let (unpicked, first) = try onFakeEngine(free)
        await unpicked.start()
        try #require(first.made.last).send(.time(700, duration: 3_000, buffered: 700))
        for state in [EngineState.waiting(nil), .playing, .waiting(nil)] { try #require(first.made.last).send(.state(state)) }
        await waitUntil { unpicked.quality == .limit(60_000_000) }
        await waitUntil { unpicked.notice != nil }
        #expect(unpicked.notice == "Lowered quality for a slow connection")
        await unpicked.stop()

        let held = mpvOnly(.limited)
        let (picked, second) = try onFakeEngine(held)
        await picked.start()
        await picked.chooseQuality(.limit(20_000_000))
        let asked = Fixture.limits(asked: held.requests)
        #expect(asked.last == 20_000_000)
        let engine = try #require(second.made.last)
        engine.send(.time(700, duration: 3_000, buffered: 700))
        for state in [EngineState.waiting(nil), .playing, .waiting(nil)] { engine.send(.state(state)) }
        for _ in 0..<50 { await Task.yield() }
        #expect(Fixture.limits(asked: held.requests) == asked && picked.quality == .limit(20_000_000) && picked.notice == nil)
        await picked.stop()
    }

    /// The second of two English subtitles with no name, picked in the player: the film opened again starts with the
    /// second, another film with its first. The same on both.
    @Test func theSecondOfTwoSubtitlesComesAgain() async throws {
        let prefs = try prefs()
        func open(_ film: String) async throws -> TouchPlayerModel {
            let (transport, copy) = Fixture.twinSubtitles(in: film)
            let (model, _) = try onFakeEngine(transport, copy: copy, prefs: prefs)
            await model.start()
            return model
        }
        let first = try await open("i1")
        first.select(subtitle: 3)
        await waitUntil { prefs.subtitlesOn }
        await first.stop()
        for (film, subtitle) in [("i1", 3), ("i2", 2)] {
            let next = try await open(film)
            #expect(next.engineKind == .mpv && next.subtitleIndex == subtitle)
            await next.stop()
        }
    }

    /// A server that may not have the picture converted has only the original: each lower quality in the menu could only
    /// fail (walk, 2026-12-25). None is offered, also under a limit in Settings or one the last title was left with, and
    /// falling behind asks for nothing lighter. The same on both.
    @Test(arguments: ["original", "settings", "carried"])
    func aServerThatMayNotConvertOffersOnlyTheOriginal(under: String) async throws {
        var source = copy().source
        source.supportsTranscoding = false
        let transport = mpvOnly(.limited)
        let (model, engines) = try onFakeEngine(
            transport, copy: PlayableCopy(serverID: "s1", serverName: "Server", itemID: "i1", source: source),
            prefs: try prefs(under == "settings" ? .limit(4_000_000) : nil))
        if under == "carried" { model.inherit(quality: .limit(8_000_000), timer: nil) }
        await model.start()
        #expect(model.qualityRows.map(\.quality) == [.original] && model.checkedQuality == .original)
        let (engine, asked) = (try #require(engines.made.last), asks(transport))
        engine.send(.time(700, duration: 3_000, buffered: 700))
        for state in [EngineState.waiting(nil), .playing, .waiting(nil)] { engine.send(.state(state)) }
        for _ in 0..<50 { await Task.yield() }
        #expect(asks(transport) == asked && model.notice == nil)
        await model.stop()
    }

    /// A stream that hasn't played yet and comes in slower than it plays turns lighter without waiting to: to the floor
    /// first, then to what the link carries. One that keeps up, one paused and a pick are left alone. The same on both.
    @Test func anOpeningTooHeavyForTheLinkTurnsLighter() async throws {
        let engines = Engines()
        engines.holdsLanding = true
        let transport = mpvOnly(.limited)
        let (model, _) = try onFakeEngine(transport, engines: engines)
        await model.start()
        let original = try #require(engines.made.last)
        original.send(.arriving(PlaybackAnswer.limitedBitrate))
        for _ in 0..<50 { await Task.yield() }
        #expect(engines.made.count == 1 && model.quality == .original, "it keeps up")
        original.send(.arriving(3_000_000))
        await waitUntil { engines.made.count == 2 && !model.isSwitching }
        #expect(model.quality == .limit(4_000_000) && model.notice == "Lowered quality for a slow connection")
        // The task that lowered it ends a moment later.
        await waitUntil {
            engines.made.last?.send(.arriving(3_000_000))
            return model.quality == .limit(2_000_000)
        }
        await waitUntil { engines.made.count == 3 && !model.isSwitching }
        await model.stop()

        let (paused, _) = try onFakeEngine(transport)
        await paused.start()
        paused.togglePlayback()
        let (picked, _) = try onFakeEngine(transport)
        await picked.start()
        await picked.chooseQuality(.limit(20_000_000))
        for (model, quality) in [(paused, Quality.original), (picked, .limit(20_000_000))] {
            (model.engine as? FakeEngine)?.send(.arriving(3_000_000))
            for _ in 0..<50 { await Task.yield() }
            #expect(model.quality == quality)
            await model.stop()
        }
    }

    /// Once the quality was lowered, a link with room for half as much again as the original, three ticks in a row, has
    /// the original offered back, once a title. The same on both (the Mac's is `aRoomyLinkOffersTheOriginalBack`).
    /// AVPlayer counts what it moves; mpv says how fast it filled.
    @Test(arguments: [true, false]) func aLoweredStreamIsOfferedTheOriginalBack(counts: Bool) async throws {
        let (model, engines) = try onFakeEngine(mpvOnly(.limited))
        var moved = (bytes: Int64(0), seconds: 0.0)
        func tick(_ model: TouchPlayerModel, _ engine: FakeEngine, _ rate: Int) {
            moved = (moved.bytes + Int64(rate / 8), moved.seconds + 1)
            if counts { engine.transferred = moved } else { engine.observedBitrate = rate }
            model.noteRate()
        }
        await model.start()
        let original = try #require(engines.made.last)
        for _ in 0..<5 { tick(model, original, 110_000_000) }
        #expect(model.keepUp == nil, "the original plays")
        original.send(.time(700, duration: 3_000, buffered: 700))
        for state in [EngineState.waiting(nil), .playing, .waiting(nil)] { original.send(.state(state)) }
        await waitUntil { engines.made.count == 2 && !model.isSwitching }
        let lower = try #require(engines.made.last)
        for rate in [110, 110, 110, 100, 110, 110] { tick(model, lower, rate * 1_000_000) }
        #expect(model.keepUp == nil, "two in a row")
        tick(model, lower, 110_000_000)
        #expect(model.keepUp == KeepUpOffer(limit: nil, sdr: false, why: .roomy))
        await model.chooseQuality(.original)
        #expect(model.quality == .original && model.keepUp == nil)
        await model.chooseQuality(.limit(8_000_000))
        for _ in 0..<5 { tick(model, try #require(engines.made.last), 110_000_000) }
        #expect(model.keepUp == nil, "once a title")
        await model.stop()

        // Never more than Settings' limit.
        for (limit, offered) in [(PlaybackAnswer.limitedBitrate - 1, false), (PlaybackAnswer.limitedBitrate, true)] {
            let (saving, capped) = try onFakeEngine(mpvOnly(.limited), prefs: try prefs(.limit(limit)))
            await saving.start()
            await saving.chooseQuality(.limit(8_000_000))
            for _ in 0..<5 { tick(saving, try #require(capped.made.last), 110_000_000) }
            #expect((saving.keepUp != nil) == offered)
            await saving.networkChanged(onCellular: true)
            #expect(saving.keepUp == nil, "what Wi-Fi carried says nothing about cellular")
            await saving.stop()
        }
    }

    /// Two lower qualities, one soon after the other: what the first was seen to carry doesn't count for the second.
    /// The same on both (the Mac's is `aQualityPickedJustNowIsLeftAloneAtFirst`).
    @Test func aQualityPickedJustNowIsLeftAlone() async throws {
        let (model, engines) = try onFakeEngine(mpvOnly(.limited))
        await model.start()
        for limit in [8_000_000, 4_000_000] {
            await model.chooseQuality(.limit(limit))
            let engine = try #require(engines.made.last)
            engine.observedBitrate = 110_000_000
            for _ in 0..<3 { model.noteRate() }
            #expect(model.keepUp == nil, "two in a row since")
        }
        model.noteRate()
        #expect(model.keepUp != nil)
        await model.stop()
    }

    /// AVPlayer's pause for breath: on a slow line it stood for 80 s with film loaded, and nothing on screen said so
    /// (2026-12-24). A short one still shows nothing. The phone only: the Mac's spinner comes with every wait.
    @Test func aWaitWithFilmLoadedSpinsOnceItLasts() async throws {
        let lasts = Mutex(false)
        let (model, engines) = try onFakeEngine(mpvOnly(.direct), sleep: { wait in
            guard wait == PlayerSpinner.coveredDelay else { return try await Task.sleep(for: .seconds(3_600)) }
            while !lasts.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
        })
        await model.start()
        let engine = try #require(engines.made.last)
        engine.send(.time(700, duration: 3_000, buffered: 760))
        for state in [EngineState.waiting(nil), .playing, .waiting(nil)] {
            engine.send(.state(state))
            #expect(!model.showsSpinner)
        }
        lasts.withLock { $0 = true }
        await waitUntil { model.showsSpinner }
        engine.send(.state(.playing))
        #expect(!model.showsSpinner)
        await model.stop()
    }

    /// Back in the app a channel showed an old picture, then black, for ten seconds, its sound playing and nothing to
    /// say why (2026-12-31). It isn't a wait: Pause stays, and no lighter stream is offered for it.
    @Test func aPictureNotBackYetIsSaidOnceItLasts() async throws {
        let lasts = Mutex(false)
        let (model, engines) = try onFakeEngine(
            mpvOnly(.direct),
            sleep: { wait in
                guard wait == PlayerSpinner.coveredDelay else { return try await Task.sleep(for: .seconds(3_600)) }
                while !lasts.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
            })
        await model.start()
        let engine = try #require(engines.made.last)
        engine.send(.picture(false))
        try await Task.sleep(for: .milliseconds(30))
        #expect(!model.lacksPicture)
        // Back in time.
        engine.send(.picture(true))
        lasts.withLock { $0 = true }
        try await Task.sleep(for: .milliseconds(30))
        #expect(!model.lacksPicture)
        engine.send(.picture(false))
        await waitUntil { model.lacksPicture }
        engine.send(.state(.playing))
        #expect(model.lacksPicture && !model.showsSpinner && model.pictureRuns)
        model.togglePlayback()
        #expect(!model.lacksPicture)
        model.togglePlayback()
        #expect(model.lacksPicture)
        engine.send(.picture(true))
        #expect(!model.lacksPicture)
        // Another stream has one of its own.
        engine.send(.picture(false))
        await waitUntil { model.lacksPicture }
        await model.chooseQuality(.limit(8_000_000))
        #expect(engines.made.count == 2 && !model.lacksPicture)
        await model.stop()
    }

    // MARK: (15) The credits

    /// An episode's credits roll into the next one. A film's are only offered, though a playlist goes on after it: a
    /// scene may follow them. The same on both.
    @Test(arguments: ["Episode", "Movie"] as [ItemKind])
    func onlyAnEpisodesCreditsSkipByThemselves(kind: ItemKind) async throws {
        let item = BaseItem(id: "i1", name: "The Long Voyage", serverID: "s1", type: kind)
        let (model, engines) = try onFakeEngine(mpvOnly(.direct), item: item)
        model.queue = [BaseItem(id: "i2", name: "The Way Home", serverID: "s1", type: kind)]
        await model.start()
        let engine = try #require(engines.made.last)
        engine.send(.time(2_000, duration: 3_000, buffered: 3_000))
        model.session.use([MediaSegment(kind: .outro, start: 2_900, end: 3_000)])
        engine.send(.time(2_900, duration: 3_000, buffered: 3_000))
        #expect(model.session.skipped == nil && model.session.upNext?.id == "i2")
        #expect(model.session.offer == nil, "Up Next stands in its place")
        model.session.cancelUpNext()
        #expect(model.session.offer == (kind == .episode ? nil : .offer(to: 2_999, kind: .outro)) && engine.seeks.isEmpty)
        await model.stop()
    }

    // MARK: (11) and (12) A swap

    /// A new stream for the same title (here a Quality pick): the first stream's Stopped reaches the server before the
    /// next one's Started, and the old engine is closed. The same on both.
    @Test func acrossASwapTheOldStreamStopsBeforeTheNewOneStarts() async throws {
        let transport = mpvOnly(.limited)
        let (model, engines) = try onFakeEngine(transport)
        await model.start()
        let first = try #require(engines.made.last)
        await waitUntil { first.played }
        await model.chooseQuality(.limit(8_000_000))
        let second = try #require(engines.made.last)
        await waitUntil { second.played }
        #expect(second !== first && first.closed && !second.closed)
        #expect(Fixture.reports(transport.requests).filter { $0 != "Progress" } == ["", "Stopped", ""])
        await model.stop()
    }

    /// Paused when the new stream is asked for, paused when it takes over: the new engine is not played and the
    /// server is told the new session starts paused. Up Next's countdown knows of it. The same on both.
    @Test func aPauseIsHeldAcrossASwap() async throws {
        let transport = mpvOnly(.limited)
        let (model, engines) = try onFakeEngine(transport)
        await model.start()
        let first = try #require(engines.made.last)
        await waitUntil { first.played }
        #expect(!model.session.paused)
        model.togglePlayback()
        #expect(!model.isPlaying && !first.played && model.session.paused)
        await model.chooseQuality(.limit(8_000_000))
        let second = try #require(engines.made.last)
        for _ in 0..<50 { await Task.yield() }
        #expect(second !== first && second.playCount == 0 && !model.isPlaying)
        #expect(posted(transport, "/Sessions/Playing").map { $0["IsPaused"] as? Bool } == [false, true])
        await model.stop()
    }

    /// Closed while the server adds a subtitle: nobody is there to see it, and the title was read nineteen times more, once
    /// a second. The same on both.
    @Test func aClosedPlayerDoesntWaitForItsSubtitle() async throws {
        let film = Data(#"{"Id":"i1","Name":"The Long Voyage","MediaSources":[{"Id":"m1","MediaStreams":[]}]}"#.utf8)
        let transport = FakeTransport { $0.httpMethod == "GET" ? (200, film) : (204, Data()) }
        func reads() -> Int { transport.requests.count { $0.httpMethod == "GET" } }
        let (held, go) = AsyncStream<Void>.makeStream()
        let (model, _) = try onFakeEngine(transport, sleep: { _ in for await _ in held {} })
        let subtitle = try JSONDecoder().decode(RemoteSubtitle.self, from: Data(#"{"Id":"sub"}"#.utf8))
        let adding = Task { try await model.downloadSubtitle(subtitle) }
        await waitUntil { reads() == 2 }
        await model.stop()
        go.finish()
        await #expect(throws: CancellationError.self) { try await adding.value }
        #expect(reads() == 2)
    }

    /// A subtitle downloaded while the commentary plays: the server numbers the new file before the film's own tracks, so
    /// the next stream is asked for with the commentary's new number, and the French file that had the new one's number
    /// isn't taken for it. The same on both.
    @Test func aDownloadedSubtitleKeepsTheOtherPick() async throws {
        let (transport, copy) = Fixture.subtitleServer()
        let (model, _) = try onFakeEngine(transport, copy: copy, sleep: settling)
        model.requestedTracks = (3, 0)
        await model.start()
        #expect(model.audioIndex == 3 && model.subtitleIndex == 0)
        let opened = transport.requests.filter(Fixture.isPlaybackInfo).count
        try await model.downloadSubtitle(JSONDecoder().decode(RemoteSubtitle.self, from: Data(#"{"Id":"sub"}"#.utf8)))
        await waitUntil { transport.requests.filter(Fixture.isPlaybackInfo).count > opened }
        #expect(model.audioIndex == 4 && model.subtitleIndex == 0 && model.streams.first?.language == "eng")
        let asked = transport.requests.last(where: Fixture.isPlaybackInfo)?.httpBody.flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
        }
        #expect(asked?["AudioStreamIndex"] as? Int == 4 && asked?["SubtitleStreamIndex"] as? Int == 0)
        await model.stop()
    }

    /// Asked for again while it plays, here for a subtitle, a film stays with a server that has only the file, though
    /// the speed test has since read too low for it and another server has the film: only one that won't open goes
    /// there.
    @Test func aFilmThatPlaysIsAskedForAgainWhereItIs() async throws {
        let (server, copy) = Fixture.subtitleServer()
        let transport = FakeTransport { request in
            guard Fixture.isPlaybackInfo(request), Fixture.limit(asked: request) == 4_000_000
            else { return try server.handle(request) }
            return (200, Data(#"{"MediaSources":[],"PlaySessionId":"p"}"#.utf8))
        }
        let (model, engines) = try onFakeEngine(
            transport, copy: copy, prefs: prefs(.limit(20_000_000)), sleep: settling)
        model.alternatives = [self.copy(server: "s2", named: "York")]
        model.fallback = { _, _, _, _ in Issue.record("It plays here") }
        await model.start()
        try #require(model.method == .directPlay && engines.made.count == 1)
        model.automaticBitrateLimit = 4_000_000
        try await model.downloadSubtitle(JSONDecoder().decode(RemoteSubtitle.self, from: Data(#"{"Id":"sub"}"#.utf8)))
        #expect(engines.made.count == 2 && model.method == .directPlay)
        #expect(model.subtitleIndex == 0 && model.streams.first?.language == "eng" && model.notice == nil)
        await model.stop()
    }
}
