import AVFoundation
import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Synchronization
import Testing

@testable import KinofinUI

// The Mac's half of the paired player tests. Each test here has one of the same name in
// KinofinModelsTests/PlayerPairsPhoneTests.swift, on the same server answers (`PlaybackAnswer`) and the same stand-in
// engine (`FakeEngine`). Both assert what their platform does today. Where the two differ, the comment says how and
// neither is the right one: merging the player models changes one named assertion at a time.
//
// These stay in KinofinUITests, which CI skips, until PlayerModel's logic moves to KinofinModels.

@MainActor @Suite struct PlayerPairsMacTests {
    private let second = PlaybackClock.tick

    private func client(_ transport: any HTTPTransport, token: String? = "T") -> JellyfinClient {
        JellyfinClient(
            baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
            token: token, userID: "u1", transport: transport)
    }

    private func prefs(_ quality: Quality? = nil) throws -> Preferences {
        let defaults = try #require(testDefaults(suiteName: "player-pairs-mac-\(UUID().uuidString)"))
        if let quality { defaults.set(quality.stored, forKey: Preferences.Key.maxBitrate.rawValue) }
        return Preferences(defaults: defaults)
    }

    /// A 50 minute film, sent at 70 Mbps.
    private func copy(hdr: Bool = false, server: String = "s1", named: String = "Server") -> PlayableCopy {
        let video = MediaStream(
            type: "Video", index: 0, codec: hdr ? "hevc" : "h264", videoRange: hdr ? "HDR" : "SDR", videoRangeType: hdr ? "HDR10" : "SDR",
            width: hdr ? 3840 : 1920, height: hdr ? 2160 : 1080)
        var source = MediaSource(id: "m1", container: "mkv", mediaStreams: [video], bitrate: PlaybackAnswer.limitedBitrate)
        source.runTimeTicks = 3_000 * second
        return PlayableCopy(serverID: server, serverName: named, itemID: "i1", source: source)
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

    private let noMedia: @MainActor (URL) -> AVPlayer = { _ in AVPlayer() }

    /// Trakt's scrobbles, as the model sends them.
    @MainActor private final class Scrobbles {
        var actions: [TraktScrobble.Action] = []
        func note(_ action: TraktScrobble.Action, _ percent: Double) { actions.append(action) }
    }

    /// The model on the stand-in engine: Settings' player set to mpv is how the Mac is given one.
    private func onFakeEngine(
        _ transport: any HTTPTransport, copy: PlayableCopy? = nil, start: PlaybackStart = .resume(nil), scrobbles: Scrobbles? = nil,
        answers: Bool = false, holdsLanding: Bool = false, tracks: (audio: Int?, subtitle: Int?) = (nil, nil),
        item: BaseItem? = nil, queue: [BaseItem]? = nil, sleep: (@Sendable (Duration) async throws -> Void)? = nil,
        media: @escaping (MPVMedia) -> Void = { _ in }
    ) throws -> (PlayerModel, () -> FakeEngine?) {
        let prefs = try prefs()
        prefs.engineSetting = .mpv
        var made: FakeEngine?
        let model = PlayerModel(
            copy: copy ?? self.copy(), client: client(transport), start: start, item: item, prefs: prefs, queue: queue,
            tracks: tracks, scrobble: { action, percent in scrobbles?.note(action, percent) }, sleep: sleep ?? parked,
            makePlayer: noMedia,
            mpv: {
                media($0)
                let engine = FakeEngine(answers: answers)
                engine.holdsLanding = holdsLanding
                made = engine
                return engine
            })
        return (model, { made })
    }

    private func posted(_ transport: FakeTransport, _ path: String) -> [[String: Any]] {
        transport.requests.filter { $0.url?.path == path }.compactMap {
            try? JSONSerialization.jsonObject(with: $0.httpBody ?? Data()) as? [String: Any]
        }
    }

    // MARK: (1) The position reported

    /// Before the opening seek lands the engine's clock says nothing useful: the report is where the title was asked
    /// to start. The same on both.
    @Test func beforeLandingTheReportIsWhereItWasAskedToStart() async throws {
        let transport = Fixture.playbackServer(.direct)
        let (model, engine) = try onFakeEngine(transport, start: .exact(600 * second))
        await model.start()
        #expect(try #require(engine()).started == 600)
        #expect(posted(transport, "/Sessions/Playing").first?["PositionTicks"] as? Int64 == 600 * second)
        await model.stop()
        #expect(posted(transport, "/Sessions/Playing/Stopped").first?["PositionTicks"] as? Int64 == 600 * second)
    }

    /// DIFFERS. The Mac reads the engine's clock when it reports, so a report between two ticks carries where the
    /// engine is now. The phone reports its last tick, up to a quarter of a second old.
    @Test func aReportBetweenTicks() async throws {
        let transport = Fixture.playbackServer(.direct)
        let (model, made) = try onFakeEngine(transport)
        await model.start()
        let engine = try #require(made())
        engine.send(.landed)
        engine.send(.time(700, duration: 3_000, buffered: 720))
        // The engine has played on since its last tick.
        engine.currentTime = 700.2
        await model.stop()
        #expect(posted(transport, "/Sessions/Playing/Stopped").first?["PositionTicks"] as? Int64 == 7_002_000_000)
    }

    /// While a seek is under way the report is where it is headed, not where the engine still is. The same on both.
    @Test func duringASeekTheReportIsWhereItIsHeaded() async throws {
        let transport = Fixture.playbackServer(.direct)
        let (model, made) = try onFakeEngine(transport)
        await model.start()
        let engine = try #require(made())
        engine.send(.landed)
        engine.send(.time(700, duration: 3_000, buffered: 720))
        model.seek(to: 1_200)
        #expect(model.time == 1_200)
        await model.stop()
        #expect(posted(transport, "/Sessions/Playing/Stopped").first?["PositionTicks"] as? Int64 == 1_200 * second)
    }

    // MARK: (2) No token

    /// No sign-in is one held back: the server hasn't answered as itself. It can't be reached, both say, and it is
    /// asked nothing. The Mac looks for it once more first and plays when it is back; the phone did that before the
    /// player opened.
    @Test func startingWithNoSignIn() async throws {
        let transport = Fixture.playbackServer(.direct)
        func model() throws -> PlayerModel {
            PlayerModel(copy: copy(), client: client(transport, token: nil), start: .resume(nil), prefs: try prefs(), sleep: parked, makePlayer: noMedia)
        }
        let away = try model()
        await away.start()
        #expect(away.error == "Can’t reach Server." && away.player == nil && !away.ended)
        #expect(transport.requests.isEmpty)
        await away.stop()

        let (back, signedIn) = (try model(), client(transport))
        back.session.currentClient = { finding in finding ? signedIn : nil }
        await back.start()
        #expect(back.error == nil && back.player != nil && Fixture.reports(transport.requests) == [""])
        #expect(transport.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization")?.contains("Token=") == true })
        await back.stop()
    }

    // MARK: (3) The limit ladder

    /// Nothing limits it: one ask, carrying only the profile's own ceiling. The same on both.
    @Test func withNoLimitTheServerIsAskedOnce() async throws {
        let transport = Fixture.playbackServer(.direct)
        let model = PlayerModel(copy: copy(), client: client(transport), start: .resume(nil), prefs: try prefs(), sleep: parked, makePlayer: noMedia, mpv: nil)
        await model.start()
        #expect(Fixture.limits(asked: transport.requests) == [120_000_000] && model.method == .directPlay)
        await model.stop()
    }

    /// Settings' limit applies only to a conversion: a plain ask first, and a second with the limit once the server
    /// says it converts. The same on both.
    @Test func settingsLimitIsAskedOnlyOfAConversion() async throws {
        let converts = Fixture.playbackServer(.transcode)
        let model = PlayerModel(copy: copy(), client: client(converts), start: .resume(nil), prefs: try prefs(.limit(4_000_000)), sleep: parked, makePlayer: noMedia, mpv: nil)
        await model.start()
        #expect(Fixture.limits(asked: converts.requests) == [120_000_000, 4_000_000] && model.limit == 4_000_000)
        await model.stop()

        let plays = Fixture.playbackServer(.direct)
        let direct = PlayerModel(copy: copy(), client: client(plays), start: .resume(nil), prefs: try prefs(.limit(4_000_000)), sleep: parked, makePlayer: noMedia, mpv: nil)
        await direct.start()
        #expect(Fixture.limits(asked: plays.requests) == [120_000_000] && direct.limit == nil)
        await direct.stop()
    }

    /// A limit the person picked (carried here from the last title) is forced: one ask, with the limit, whatever the
    /// server would have done without it. The same on both.
    @Test func aPickedLimitIsAskedAtOnce() async throws {
        let transport = Fixture.playbackServer(.limited)
        let model = PlayerModel(
            copy: copy(), client: client(transport), start: .resume(nil), prefs: try prefs(), quality: .limit(8_000_000),
            sleep: parked, makePlayer: noMedia, mpv: nil)
        await model.start()
        #expect(Fixture.limits(asked: transport.requests) == [8_000_000] && model.limit == 8_000_000 && model.method == .transcode)
        await model.stop()
    }

    /// The server can't say how the title plays. DIFFERS only in what could come first: the Mac says so at once; the
    /// phone first tries a copy on another server (none here), then says the same words.
    @Test func anAskThatFails() async throws {
        let transport = Fixture.playbackServer(.fails)
        let model = PlayerModel(copy: copy(), client: client(transport), start: .resume(nil), prefs: try prefs(), sleep: parked, makePlayer: noMedia, mpv: nil)
        await model.start()
        #expect(model.error == "Server couldn’t start this title." && model.player == nil)
        await model.stop()
    }

    // MARK: (5) The HDR guard at the first opening

    /// A 4K HDR copy the server would convert, and no other copy: the question, and nothing plays or is reported
    /// until it is answered. Its button is a press of Play, whatever was pressed before the server answered. DIFFERS in
    /// the device's word only ("this Mac", "this iPhone").
    @Test func anHDRConversionAsksFirst() async throws {
        let transport = Fixture.playbackServer(.hdrTranscode)
        let model = PlayerModel(copy: copy(hdr: true), client: client(transport), start: .resume(nil), prefs: try prefs(), sleep: parked, makePlayer: noMedia, mpv: nil)
        model.togglePlayback()
        await model.start()
        #expect(model.question == "Server has to re-encode this video in SDR for this Mac. Play in SDR?")
        #expect(model.player == nil && Fixture.reports(transport.requests).isEmpty)
        await model.acceptSDR()
        #expect(model.question == nil && model.player != nil && Fixture.reports(transport.requests) == [""])
        #expect(model.showsPlaying)
        await model.stop()
    }

    /// Cancel at the first opening closes the player, with no error and nothing reported. The same on both.
    @Test func decliningAtTheFirstOpeningCloses() async throws {
        let transport = Fixture.playbackServer(.hdrTranscode)
        let model = PlayerModel(copy: copy(hdr: true), client: client(transport), start: .resume(nil), prefs: try prefs(), sleep: parked, makePlayer: noMedia, mpv: nil)
        await model.start()
        model.declineSDR()
        #expect(model.ended && model.question == nil && model.error == nil && model.player == nil)
        #expect(Fixture.reports(transport.requests).isEmpty)
    }

    /// Another copy that keeps what this one would lose plays instead, from where this one was asked to start, and
    /// nothing is asked. DIFFERS in how it leaves the model: the Mac publishes `fallback` (copy, reason, start, tracks);
    /// the phone calls a closure with the position in ticks and the same tracks.
    @Test func anotherCopyKeepsHDR() async throws {
        let transport = Fixture.playbackServer(.hdrTranscode)
        let other = copy(server: "s2", named: "Other")
        let model = PlayerModel(
            copy: copy(hdr: true), client: client(transport), start: .resume(600 * second), alternatives: [other], prefs: try prefs(),
            sleep: parked, makePlayer: noMedia, mpv: nil)
        await model.start()
        #expect(model.fallback == PlayerModel.Fallback(copy: other, reason: "The 4K HDR copy would lose HDR.", start: .resume(600 * second),
            tracks: TrackChoice(audio: nil, subtitle: -1)))
        #expect(model.question == nil && model.player == nil && Fixture.reports(transport.requests).isEmpty)
        await model.stop()
    }

    /// DIFFERS. Under mpv the Mac skips the guard: an HDR title opens with no question. The phone counts mpv as
    /// losing HDR and, with no other copy, asks "HDR may not look right on this iPhone. Play Anyway?".
    @Test func anHDRTitleUnderMPV() async throws {
        let transport = Fixture.playbackServer(.direct)
        let (model, engine) = try onFakeEngine(transport, copy: copy(hdr: true))
        await model.start()
        #expect(model.question == nil && engine() != nil && Fixture.reports(transport.requests) == [""])
        await model.stop()
    }

    // MARK: (9) A stream that breaks

    /// DIFFERS. In mpv a break before the opening seek has landed is an error at once on the Mac, in these words. The
    /// phone first reopens in its other engine when it has one, and only with none says its own words. AVPlayer that
    /// can't open a title hands it to mpv on both (`mpvTakesOverWhenAVPlayerCantOpenTheTitle`).
    @Test func aBreakBeforeLanding() async throws {
        let transport = Fixture.playbackServer(.direct)
        let (model, made) = try onFakeEngine(transport)
        await model.start()
        let engine = try #require(made())
        engine.failure = "mpv -13, loading failed"
        engine.send(.failed)
        #expect(model.error == "Server couldn’t send this video.")
        #expect(DiagnosticsReport.lastPlay(in: model.prefs.defaults)?.failure == "mpv -13, loading failed")
        #expect(transport.requests.filter(Fixture.isPlaybackInfo).count == 1)
        await model.stop()
    }

    /// A break midway while the server doesn't answer: it is asked again until it does, "Reconnecting" up meanwhile,
    /// and the title plays on from where it stopped. The same on both.
    @Test func aBreakMidwayIsAskedForUntilTheServerAnswers() async throws {
        let away = Mutex(0)
        let transport = troubled(Fixture.playbackServer(.direct)) {
            if away.withLock({ $0 -= 1; return $0 >= 0 }) { throw JellyfinError.unreachable }
            return nil
        }
        let (model, made) = try onFakeEngine(transport, answers: true, sleep: retrying)
        await model.start()
        let engine = try #require(made())
        await waitUntil { engine.played }
        engine.send(.time(700, duration: 3_000, buffered: 720))
        away.withLock { $0 = 3 }
        engine.send(.failed)
        // A player whose stream failed pauses by itself: nobody pressed Pause.
        engine.send(.state(.paused))
        #expect(model.notice == NowPlayingPresentation.reconnecting && model.error == nil)
        // The clock of a stream that stopped says nothing about where playback is.
        engine.send(.time(0, duration: 3_000, buffered: 0))
        #expect(model.time == 700)
        await waitUntil { Fixture.reports(transport.requests).filter { $0 == "" }.count == 2 }
        await waitUntil { engine.played }
        #expect(engine.started == 700 && model.isPlaying && model.notice == nil && model.error == nil)
        #expect(posted(transport, "/Sessions/Playing/Stopped").map { $0["PositionTicks"] as? Int64 } == [700 * second])
        await model.stop()
    }

    /// The Mac only: on the phone AVPlayer takes over. A film waits for its line in mpv, and the lighter stream picked
    /// for it, which takes its place at once, doesn't open, as when the connection drops just then. It is asked for
    /// again like any that stops: the player closed, saying that the server couldn't send the film.
    @Test func aLighterStreamThatDoesntOpenIsAskedForAgain() async throws {
        let (model, made) = try onFakeEngine(Fixture.playbackServer(.limited))
        await model.start()
        let first = try #require(made())
        first.send(.landed)
        first.send(.time(700, duration: 3_000, buffered: 700))
        first.send(.state(.waiting(nil)))
        await model.choose(.limit(8_000_000))
        #expect(model.limit == 8_000_000 && made() === first)
        first.send(.failed)
        #expect(model.notice == NowPlayingPresentation.reconnecting && model.error == nil)
        await model.stop()
    }

    /// Sought while it reconnects, the title opens where the person went.
    @Test func aSeekWhileReconnectingIsWhereItOpens() async throws {
        let away = Mutex(false)
        let transport = troubled(Fixture.playbackServer(.direct)) {
            if away.withLock({ $0 }) { throw JellyfinError.unreachable }
            return nil
        }
        let (model, made) = try onFakeEngine(transport, answers: true, sleep: retrying)
        await model.start()
        let engine = try #require(made())
        engine.send(.time(700, duration: 3_000, buffered: 720))
        away.withLock { $0 = true }
        engine.send(.failed)
        await waitUntil { transport.requests.filter(Fixture.isPlaybackInfo).count > 3 }
        model.seek(to: 1_200)
        // The stream is dead: whatever its clock says, playback is where the person went.
        engine.currentTime = 700
        away.withLock { $0 = false }
        await waitUntil { engine.started == 1_200 }
        await model.stop()
    }

    /// A server that takes longer than the limit over a conversion's first piece would begin again too, asked again: while
    /// it answers, it is left to it. The same on both.
    @Test func aServerSlowToBeginIsLeftToIt() async throws {
        let away = Mutex(false), limits = Mutex(0), stream = Fixture.playbackServer(.direct)
        let transport = FakeTransport { request in
            guard request.url?.path == "/System/Info/Public" else { return try stream.handle(request) }
            if away.withLock({ $0 }) { throw JellyfinError.unreachable }
            return (200, Data(#"{"Id":"s1","ServerName":"Bristol","Version":"12.4.0"}"#.utf8))
        }
        let (model, made) = try onFakeEngine(transport, sleep: {
            guard $0 == KeepUpOffer.stallLimit else { return try await Task.sleep(for: .seconds(3_600)) }
            limits.withLock { $0 += 1 }
        })
        await model.start()
        let engine = try #require(made())
        engine.transferred = (0, 0)
        engine.send(.landed)
        engine.send(.state(.waiting(nil)))
        await waitUntil { limits.withLock { $0 } > 4 }
        var asked: Int { transport.requests.count(where: Fixture.isPlaybackInfo) }
        #expect(limits.withLock { $0 } > 4 && !model.session.recovering && asked == 1)

        away.withLock { $0 = true }
        await waitUntil { asked == 2 }
        #expect(asked == 2)
        await model.stop()
    }

    /// A new stream that isn't ready after 15 seconds takes over as it is. It opens where the switch was asked for, and lands
    /// where the film got to since, or where the person went. The same on both.
    @Test(arguments: [nil, 900]) func aStreamThatTakesOverLateLandsWhereTheFilmIs(sought: Double?) async throws {
        let late = Mutex(false)
        let (model, made) = try onFakeEngine(Fixture.playbackServer(.limited), sleep: { wait in
            while wait != KeepUpOffer.stallLimit || !late.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
        })
        await model.start()
        let first = try #require(made())
        first.send(.landed)
        first.send(.state(.playing))
        first.send(.time(700, duration: 3_000, buffered: 720))
        let picking = Task { await model.choose(.limit(8_000_000)) }
        await waitUntil { made() !== first && made()?.started == 700 }
        let next = try #require(made())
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

    /// Whether the film still asks for a lighter stream by itself after two starved waits.
    private func turnsLighter(_ model: PlayerModel, _ engine: FakeEngine, _ transport: FakeTransport) async -> Bool {
        let asked = transport.requests.count(where: Fixture.isPlaybackInfo)
        engine.send(.time(700, duration: 3_000, buffered: 700))
        for state in [EngineState.waiting(nil), .playing, .waiting(nil), .playing] { engine.send(.state(state)) }
        for _ in 0..<50 { await Task.yield() }
        return transport.requests.count(where: Fixture.isPlaybackInfo) > asked
    }

    /// A lower quality picked on a server that can't make it: the film plays on as the file it is, and a notice says
    /// so. It was gone after 45 s of spinner. The same on both.
    @Test func aPickTheServerCantMakeLeavesTheFilmAlone() async throws {
        let transport = Fixture.brokenConverter(of: Fixture.playbackServer(.limited))
        let loading = PlaylistAsset(subtitles: [("English - SRT", "en")])
        let model = PlayerModel(
            copy: copy(), client: client(transport), start: .resume(nil), prefs: try prefs(), sleep: parked,
            makePlayer: { _ in AVPlayer(playerItem: loading.item()) }, mpv: nil)
        await model.start()
        let film = try #require(model.player)
        var carried: Quality?
        model.onQuality = { carried = $0 }
        await model.choose(.limit(8_000_000))
        #expect(model.player === film && film.currentItem != nil && model.error == nil)
        #expect(model.quality == .original && model.picked == nil && carried == nil && model.method == .directPlay)
        #expect(model.notice == "Couldn’t make that change. Try again.")
        await model.stop()
    }

    /// Parked, but for the time a stream has once the server said that it can't make it.
    private let refusing: @Sendable (Duration) async throws -> Void = {
        if $0 != PlayerSessionRules.refusalWait { try await Task.sleep(for: .seconds(3_600)) }
    }

    /// As mpv does while it opens `stream`.
    private func asks(_ media: MPVMedia?, for stream: URL?) async throws {
        let segments = try #require(media?.segments)
        let stream = try #require(stream)
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        #expect(await segments(stream, 0, folder) == nil)
    }

    /// mpv has the lighter stream here, as for a film AVPlayer can't open. The server says that it can't make it
    /// (`refused`), while mpv waits for an answer that never comes, or mpv only says that it failed. That may have been
    /// the connection: a film that has to wait still turns lighter by itself then. The same on both.
    @Test(arguments: [false, true]) func aPickMPVCantOpenLeavesTheFilmAlone(refused: Bool) async throws {
        let server = Fixture.playbackServer(.limited)
        let transport = refused ? Fixture.brokenConverter(of: server) : server
        var media: MPVMedia?
        let (model, made) = try onFakeEngine(transport, answers: true, holdsLanding: true, media: { media = $0 })
        await model.start()
        let film = try #require(made())
        film.send(.landed)
        let picking = Task { await model.choose(.limit(8_000_000)) }
        await waitUntil { made() !== film }
        let lighter = try #require(made())
        if refused { try await asks(media, for: media?.url) } else { lighter.send(.failed) }
        await picking.value
        #expect(made() === lighter && lighter.closed && model.engine === film && !film.closed && film.played)
        #expect(model.quality == .original && model.picked == nil && model.error == nil)
        #expect(model.notice == "Couldn’t make that change. Try again.")
        // The converter may only have been busy, or the line may have broken, and nobody watches what it makes.
        await waitUntil { Fixture.ended(transport.requests).count == 1 }
        #expect(await turnsLighter(model, film, transport) != refused)
        await model.stop()
    }

    /// A film that waits for its line makes way for the lighter one at once. Refused, that one gives way to the file
    /// again, under the quality it had. The same on both. mpv doesn't say why one won't open: where the server didn't
    /// either, it is asked for twice, also where the film itself stopped there a moment before.
    @Test(arguments: ["refused", "fails", "fails after the film"])
    func aLighterStreamThatNeverComesGivesWayToTheFile(how: String) async throws {
        let refused = how == "refused"
        let server = Fixture.playbackServer(.limited)
        let transport = refused ? Fixture.brokenConverter(of: server) : server
        var media: MPVMedia?
        let (model, made) = try onFakeEngine(transport, sleep: refusing, media: { media = $0 })
        await model.start()
        let film = try #require(made())
        film.send(.landed)
        film.send(.time(700, duration: 3_000, buffered: 700))
        if how == "fails after the film" {
            film.send(.failed)
            await waitUntil { posted(transport, "/Sessions/Playing").count == 2 }
            film.send(.landed)
        }
        film.send(.state(.waiting(nil)))
        await model.choose(.limit(8_000_000))
        let started = posted(transport, "/Sessions/Playing").count
        if refused { try await asks(media, for: film.replacement) }
        for stream in refused ? 1...1 : 1...2 {
            if !refused { film.send(.failed) }
            await waitUntil { posted(transport, "/Sessions/Playing").count == started + stream }
        }
        let back = try #require(made())
        back.send(.landed)
        #expect(Fixture.limits(asked: transport.requests).filter { $0 == 8_000_000 }.count == (refused ? 1 : 2))
        #expect(model.quality == .original && model.picked == nil && model.method == .directPlay)
        #expect(back.started == 700 && model.error == nil && model.notice == "Couldn’t make that change. Try again.")
        await model.stop()
    }

    /// Picked again while the film is on its way back, and refused again: the film is still what it goes back to. The
    /// same on both.
    @Test func aPickOnTheWayBackKeepsTheFilm() async throws {
        let inner = Fixture.brokenConverter(of: Fixture.playbackServer(.limited))
        let transport = GatedTransport(inner)
        var media: MPVMedia?
        let (model, made) = try onFakeEngine(transport, sleep: refusing, media: { media = $0 })
        await model.start()
        let film = try #require(made())
        film.send(.landed)
        film.send(.time(700, duration: 3_000, buffered: 700))
        film.send(.state(.waiting(nil)))
        await model.choose(.limit(8_000_000))
        transport.hold(Fixture.isPlaybackInfo)
        try await asks(media, for: film.replacement)
        await transport.untilHeld()
        let again = Task { await model.choose(.limit(8_000_000)) }
        await transport.untilHeld(2)
        transport.open()
        await again.value
        try await asks(media, for: film.replacement)
        await waitUntil { posted(inner, "/Sessions/Playing").count == 4 }
        made()?.send(.landed)
        #expect(model.method == .directPlay && model.picked == nil && model.error == nil && made()?.started == 700)
        await model.stop()
    }

    /// Two quick picks, and the first one's stream doesn't open (`fails`) or still loads: the second pick holds, and
    /// plays. The server ends what it converts for the first.
    @Test(arguments: [true, false]) func theLaterOfTwoPicksPlays(fails: Bool) async throws {
        let server = Fixture.playbackServer(.limited)
        let transport = GatedTransport(server)
        let (model, made) = try onFakeEngine(transport, answers: true, holdsLanding: true)
        await model.start()
        let film = try #require(made())
        film.send(.landed)
        let first = Task { await model.choose(.limit(8_000_000)) }
        await waitUntil { made() !== film }
        let other = try #require(made())
        transport.hold { Fixture.isPlaybackInfo($0) && Fixture.limit(asked: $0) == 4_000_000 }
        let second = Task { await model.choose(.limit(4_000_000)) }
        await transport.untilHeld()
        if fails {
            other.send(.failed)
            await first.value
        }
        #expect(model.engine === film && model.picked == .limit(4_000_000) && model.notice == nil)
        transport.open()
        await waitUntil { made() !== other }
        made()?.send(.landed)
        await second.value
        #expect(model.engine === made() && model.limit == 4_000_000 && model.picked == .limit(4_000_000))
        #expect(model.notice == nil && model.error == nil && other.closed)
        await waitUntil { Fixture.ended(server.requests).count == 1 }
        await model.stop()
    }

    /// The same in Apple's player, with the first still loading.
    @Test func theLaterOfTwoPicksPlaysInApplesPlayer() async throws {
        let server = Fixture.playbackServer(.limited)
        let loading = PlaylistAsset(subtitles: [("English - SRT", "en")])
        var made = 0
        let model = PlayerModel(
            copy: copy(), client: client(server), start: .resume(nil), prefs: try prefs(), sleep: parked,
            makePlayer: { _ in
                made += 1
                return made == 2 ? AVPlayer(playerItem: loading.item()) : AVPlayer()
            }, mpv: nil)
        await model.start()
        let first = Task { await model.choose(.limit(8_000_000)) }
        await waitUntil { made == 2 }
        await model.choose(.limit(4_000_000))
        await first.value
        #expect(made == 3 && model.limit == 4_000_000 && model.method == .transcode && model.error == nil)
        await waitUntil { Fixture.ended(server.requests).count == 1 }
        await model.stop()
    }

    /// A 70 Mbps film with two sounds.
    private var twoSounds: MediaSource {
        MediaSource(
            id: "m1", container: "mkv", supportsDirectPlay: true,
            mediaStreams: [
                MediaStream(type: .video, index: 0, codec: "h264"),
                MediaStream(type: .audio, index: 1, codec: "aac", language: "eng"),
                MediaStream(type: .audio, index: 2, codec: "aac", language: "fra"),
            ], bitrate: PlaybackAnswer.limitedBitrate)
    }

    /// `film` as the file it is, and for whoever asks for something lighter a conversion with the same tracks.
    private func serves(_ film: MediaSource) throws -> FakeTransport {
        var lighter = film
        lighter.supportsDirectPlay = false
        lighter.transcodingURL =
            "/videos/i1/master.m3u8?PlaySessionId=ps1&VideoCodec=h264&TranscodeReasons=ContainerBitrateExceedsLimit"
        lighter.runTimeTicks = 3_000 * second
        let answers = try [film, lighter].map {
            try Data(#"{"PlaySessionId":"ps1","MediaSources":["#.utf8) + JSONEncoder().encode($0) + Data("]}".utf8)
        }
        return FakeTransport { request in
            guard Fixture.isPlaybackInfo(request) else { return (204, Data()) }
            let isLighter = Fixture.limit(asked: request).map { $0 < PlaybackAnswer.limitedBitrate } == true
            return (200, answers[isLighter ? 1 : 0])
        }
    }

    /// A lower quality picked while a second player opens the film for another sound: that one takes over first, and
    /// what the pick goes back to is still known. Refused, it is unticked, and the next title doesn't get it either.
    @Test func aPickBesideAnotherTrackIsTakenBack() async throws {
        let transport = GatedTransport(Fixture.brokenConverter(of: try serves(twoSounds)))
        var media: MPVMedia?
        let (model, made) = try onFakeEngine(
            transport, copy: PlayableCopy(serverID: "s1", serverName: "Server", itemID: "i1", source: twoSounds),
            answers: true, holdsLanding: true, sleep: settling, media: { media = $0 })
        await model.start()
        let first = try #require(made())
        first.send(.landed)
        await waitUntil { first.selected != nil }
        var carried: Quality? = .limit(1)
        model.onQuality = { carried = $0 }
        model.select(audio: 2)
        await waitUntil { made() !== first }
        let second = try #require(made())
        transport.hold(Fixture.isPlaybackInfo)
        let picking = Task { await model.choose(.limit(8_000_000)) }
        await transport.untilHeld()
        second.send(.landed)
        await waitUntil { model.engine === second }
        transport.open()
        await waitUntil { made() !== second }
        try await asks(media, for: media?.url)
        await picking.value
        #expect(model.engine === second && model.method == .directPlay && model.audioIndex == 2)
        #expect(model.picked == nil && carried == nil && model.notice == "Couldn’t make that change. Try again.")
        await model.stop()
    }

    /// The other way around: the lower quality takes over while the server is still asked for another sound. That one
    /// comes in the end, or the server never says, or said no before that (`early`). The quality that plays stays
    /// ticked, and the next title gets it: Original was, and couldn't be picked. So does the sound that plays: the
    /// other one was ticked, and remembered.
    @Test(arguments: ["comes", "fails", "fails early"]) func aPickThatPlaysOutlivesALaterOne(how: String) async throws {
        let (comes, early) = (how == "comes", how == "fails early")
        let away = Locked(false)
        let transport = GatedTransport(troubled(try serves(twoSounds)) { away.value ? (503, Data()) : nil })
        let (model, made) = try onFakeEngine(
            transport, copy: PlayableCopy(serverID: "s1", serverName: "Server", itemID: "i1", source: twoSounds),
            answers: true, holdsLanding: true, sleep: settling)
        await model.start()
        let film = try #require(made())
        film.send(.landed)
        await waitUntil { film.selected != nil }
        var carried: Quality?
        model.onQuality = { carried = $0 }
        let picking = Task { await model.choose(.limit(8_000_000)) }
        await waitUntil { made() !== film }
        let lighter = try #require(made())
        transport.hold(Fixture.isPlaybackInfo)
        model.select(audio: 2)
        await transport.untilHeld()
        if !early {
            lighter.send(.landed)
            await waitUntil { model.engine === lighter }
            #expect(model.audioIndex == 2 && model.prefs.audioLanguage != "fra", "ticked, but it doesn't play yet")
        }
        away.value = !comes
        transport.open()
        if comes {
            await waitUntil { made() !== lighter }
            made()?.send(.landed)
            await waitUntil { model.engine === made() }
        } else {
            await waitUntil { model.notice != nil }
        }
        if early {
            #expect(model.engine === film && model.picked == nil && model.audioIndex == 1)
            lighter.send(.landed)
            await waitUntil { model.engine === lighter }
        }
        await picking.value
        #expect((model.engine === lighter) != comes && model.limit == 8_000_000 && model.method == .transcode)
        #expect(model.picked == .limit(8_000_000) && carried == .limit(8_000_000) && model.error == nil)
        #expect(model.audioIndex == (comes ? 2 : 1) && (model.prefs.audioLanguage == "fra") == comes)
        await model.stop()
    }

    /// The app draws a picture subtitle, so it counts from its pick on. A sound on its way counted with it: when its
    /// stream didn't come it stayed ticked over the one that plays, was remembered, and couldn't be picked again.
    @Test(arguments: [false, true]) func aPictureSubtitleLeavesASoundOnItsWayAlone(comes: Bool) async throws {
        var film = twoSounds
        film.mediaStreams.append(MediaStream(type: .subtitle, index: 3, codec: "pgssub", language: "eng"))
        let away = Locked(false)
        let transport = GatedTransport(troubled(try serves(film)) { away.value ? (503, Data()) : nil })
        let model = PlayerModel(
            copy: PlayableCopy(serverID: "s1", serverName: "Server", itemID: "i1", source: film),
            client: client(transport), start: .resume(nil), prefs: try prefs(), quality: .limit(8_000_000),
            sleep: settling, makePlayer: noMedia, mpv: nil)
        await model.start()
        try #require(model.engineKind == .avPlayer && model.method == .transcode && model.audioIndex == 1)
        transport.hold(Fixture.isPlaybackInfo)
        model.select(audio: 2)
        await transport.untilHeld()
        model.select(subtitle: 3)
        #expect(model.audioIndex == 2 && model.subtitleIndex == 3 && model.prefs.audioLanguage != "fra")
        away.value = !comes
        transport.open()
        await waitUntil { comes ? model.prefs.audioLanguage == "fra" : model.notice != nil }
        #expect(model.audioIndex == (comes ? 2 : 1) && model.subtitleIndex == 3)
        await model.stop()
    }

    /// mpv is given a film's subtitle files as it is made. Made for a quality carried over, which the server then can't
    /// make, it had none, and the ticked one never showed.
    @Test func theFilmComesBackWithItsSubtitleFiles() async throws {
        let film = try JSONDecoder().decode(
            MediaSource.self,
            from: Data(
                #"""
                {"Id":"m1","Container":"mkv","Bitrate":70000000,"RunTimeTicks":30000000000,"SupportsDirectPlay":true,
                "MediaStreams":[{"Type":"Video","Index":0,"Codec":"h264"},{"Type":"Subtitle","Index":2,"Codec":"subrip",
                "IsExternal":true,"DeliveryUrl":"/Videos/i1/m1/Subtitles/2/0/Stream.srt"}]}
                """#.utf8))
        let prefs = try prefs()
        prefs.engineSetting = .mpv
        var media: [MPVMedia] = []
        let model = PlayerModel(
            copy: PlayableCopy(serverID: "s1", serverName: "Server", itemID: "i1", source: film),
            client: client(Fixture.brokenConverter(of: try serves(film))), start: .resume(nil), prefs: prefs,
            quality: .limit(8_000_000), tracks: (nil, 2), sleep: refusing, makePlayer: noMedia,
            mpv: {
                media.append($0)
                return FakeEngine()
            })
        await model.start()
        try await asks(media.last, for: media.last?.url)
        await waitUntil { media.count == 2 }
        #expect(media.map(\.sidecars.count) == [0, 1] && model.subtitleIndex == 2 && model.method == .directPlay)
        await model.stop()
    }

    /// A conversion makes way for the next one even where the server refuses that: the old one may hold the only
    /// converter there is. Once the new one plays, nothing is held against the server. The same on both. `silent`: mpv
    /// waits for an answer that never comes, until the time beside the old one is over. From then on it has the time of
    /// any that was refused, and is asked for again: the picture stood still for minutes.
    @Test(arguments: [false, true]) func aRefusedStreamTakesOverFromAConversion(silent: Bool) async throws {
        let breaks = Mutex(false)
        let late = Locked(false)
        let transport = Fixture.brokenConverter(of: Fixture.playbackServer(.limited)) { breaks.withLock { $0 } }
        var media: MPVMedia?
        let (model, made) = try onFakeEngine(
            transport, answers: true, holdsLanding: true,
            sleep: {
                if $0 == PlayerSessionRules.refusalWait { return }
                while !late.value || $0 != KeepUpOffer.stallLimit { try await Task.sleep(for: .milliseconds(10)) }
            }, media: { media = $0 })
        await model.start()
        let film = try #require(made())
        film.send(.landed)
        await waitUntil { film.played }
        #expect(await turnsLighter(model, film, transport))
        await waitUntil { made() !== film }
        let first = try #require(made())
        first.send(.landed)
        await waitUntil { model.engine === first && first.played }
        breaks.withLock { $0 = true }
        #expect(await turnsLighter(model, first, transport))
        await waitUntil { made() !== first }
        let second = try #require(made())
        // mpv refuses a seek while it loads.
        second.holdsSeeks = true
        try await asks(media, for: media?.url)
        breaks.withLock { $0 = false }
        let asked = transport.requests.count(where: Fixture.isPlaybackInfo)
        if silent { late.value = true } else { second.send(.failed) }
        await waitUntil { first.closed }
        #expect(model.engine === second && model.method == .transcode && model.error == nil)
        if silent {
            await waitUntil {
                transport.requests.count(where: Fixture.isPlaybackInfo) > asked && !model.session.recovering
            }
        }
        #expect(transport.requests.count(where: Fixture.isPlaybackInfo) == asked + (silent ? 1 : 0))
        second.send(.landed)
        await waitUntil { second.played }
        #expect(await turnsLighter(model, second, transport))
        await model.stop()
    }

    /// AVPlayer alone, as for HDR. Refused beside the conversion that plays, the next one has its place and then comes
    /// to nothing: it is asked for again, as the old one may have held the only converter. The player closed. A film
    /// that played as the file comes back instead, also when the server's proxy answers in place of the converter.
    @Test(arguments: [500, 502]) func anHDRFilmOutlivesAStreamThatDoesntOpen(status: Int) async throws {
        let first = Fixture.playbackServer(status == 500 ? .hdrTranscode : .limited)
        let breaks = Mutex(false)
        let transport = FakeTransport { request in
            let broken = request.url?.pathExtension == "m3u8" && breaks.withLock { $0 }
            return try broken ? (status, Data()) : first.handle(request)
        }
        let model = PlayerModel(
            copy: copy(hdr: true), client: client(transport), start: .resume(nil), prefs: try prefs(), sleep: parked,
            makePlayer: { url in
                let opens = url.pathExtension != "m3u8" || !breaks.withLock { $0 }
                return opens ? AVPlayer() : AVPlayer(url: URL(filePath: "/nowhere.mp4"))
            }, mpv: { _ in FakeEngine() })
        await model.start()
        if status == 500 { await model.acceptSDR() }
        model.session.played = true
        breaks.withLock { $0 = true }
        await model.choose(.limit(8_000_000))
        await waitUntil { status == 500 ? model.session.recovering : model.method == .directPlay }
        #expect(model.error == nil && model.engineKind == .avPlayer)
        if status == 500 {
            #expect(model.session.recovering)
        } else {
            #expect(model.method == .directPlay && model.picked == nil)
            #expect(model.notice == "Couldn’t make that change. Try again.")
        }
        await model.stop()
    }

    /// A quality carried over from the last title, refused: this one plays as the file it is, and the next doesn't get
    /// the quality either. The same on both.
    @Test func aCarriedPickTheServerCantMakeGivesWayToTheFile() async throws {
        let transport = Fixture.brokenConverter(of: Fixture.playbackServer(.limited))
        let model = PlayerModel(
            copy: copy(), client: client(transport), start: .resume(nil), prefs: try prefs(),
            quality: .limit(8_000_000), sleep: refusing, makePlayer: noMedia, mpv: nil)
        var carried: Quality? = .limit(8_000_000)
        model.onQuality = { carried = $0 }
        await model.start()
        await waitUntil { model.method == .directPlay }
        #expect(model.method == .directPlay && model.picked == nil && carried == nil && model.error == nil)
        #expect(model.notice == "Couldn’t make that change. Try again.")
        await model.stop()
    }

    /// With no file to go back to, the card comes after one more try. The same stream was asked for again and again,
    /// under a spinner without end. On the iPhone it is `aFilmThatCanOnlyBeConvertedEndsInTheServersWords`.
    @Test func aCarriedPickOfAFilmThatCanOnlyBeConvertedEnds() async throws {
        let transport = Fixture.brokenConverter(of: Fixture.playbackServer(.transcode))
        let model = PlayerModel(
            copy: copy(), client: client(transport), start: .resume(nil), prefs: try prefs(),
            quality: .limit(8_000_000), sleep: refusing, makePlayer: noMedia, mpv: nil)
        await model.start()
        await waitUntil { model.error != nil }
        #expect(model.error == "Server couldn’t send this video.")
        #expect(transport.requests.count(where: Fixture.isPlaybackInfo) == 2)
        await model.stop()
    }

    /// As a real server has an MKV: repackaged for AVPlayer, as the file for mpv.
    private var repackages: FakeTransport {
        let (packed, file) = (Fixture.playbackServer(.remux), Fixture.playbackServer(.direct))
        return FakeTransport { request in
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let plays = (body?["DeviceProfile"] as? [String: Any])?["DirectPlayProfiles"] as? [[String: Any]]
            // mpv's profile plays any container, so it names none.
            return try (plays?.first?["Container"] == nil ? file : packed).handle(request)
        }
    }

    /// Play with AVPlayer, on a server that can't repackage the film for it either: mpv has it back, now and whenever
    /// it is opened again, also where AVPlayer had just failed. No Play would open the whole show any more.
    @Test(arguments: [0.0, 700]) func aPickOfAVPlayerThatCantPlayGivesMPVItsTurn(at place: Double) async throws {
        let transport = Fixture.brokenConverter(of: repackages)
        let prefs = try prefs()
        for opening in 1...2 {
            let model = PlayerModel(
                copy: copy(), client: client(transport), start: .resume(nil), prefs: prefs,
                sleep: {
                    guard $0 != PlayerSessionRules.refusalWait, $0 != PlayerSessionRules.retryInterval else { return }
                    try await Task.sleep(for: .seconds(3_600))
                },
                makePlayer: noMedia, mpv: { _ in FakeEngine(answers: true) })
            await model.start()
            await waitUntil { model.engine is FakeEngine }
            #expect(model.engineKind == .mpv && model.method == .directPlay && model.error == nil)
            if opening == 1 {
                let first = model.engine
                (first as? FakeEngine)?.send(.time(place, duration: 3_000, buffered: place + 60))
                await model.switchEngine()
                #expect(prefs.engine(for: "s1/i1") == .avPlayer)
                await waitUntil { model.engine is FakeEngine && model.engine !== first }
                #expect(model.engineKind == .mpv && model.method == .directPlay && model.error == nil)
            }
            await model.stop()
        }
    }

    /// The next title's stream, opened while the card was up, is one the server can't make: Play opens it anew, with
    /// all that follows a refusal. Taken over, it had been refused already, and AVPlayer waited half a minute. The
    /// iPhone opens no conversion ahead.
    @Test func aStreamRefusedAheadIsntTakenOver() async throws {
        let server = GatedTransport(Fixture.brokenConverter(of: Fixture.playbackServer(.transcode)))
        let prefs = try prefs()
        func player() -> PlayerModel {
            PlayerModel(
                copy: copy(), client: client(server), start: .resume(nil), prefs: prefs, sleep: parked,
                makePlayer: noMedia, mpv: nil)
        }
        let next = player()
        server.hold { $0.url?.pathExtension == "m3u8" }
        await next.openAhead(beside: player(), while: { true })
        #expect(next.isOpenAhead)
        server.open()
        await waitUntil { !next.isOpenAhead }
        await next.stop()
    }

    /// The first stream refused: mpv plays the file, not after AVPlayer's half a minute. The same on both, but that the
    /// Mac tests no speed: here it is a film in a container AVPlayer doesn't read.
    @Test func aFirstStreamThatNeverComesGivesWayToTheFile() async throws {
        let transport = Fixture.brokenConverter(of: repackages)
        var film: FakeEngine?
        let model = PlayerModel(
            copy: copy(), client: client(transport), start: .resume(nil), prefs: try prefs(),
            sleep: refusing, makePlayer: noMedia,
            mpv: { _ in
                film = FakeEngine(answers: true)
                return film!
            })
        await model.start()
        await waitUntil { film?.played == true }
        #expect(transport.requests.contains { $0.url?.pathExtension == "m3u8" })
        #expect(model.engine === film && model.method == .directPlay && model.error == nil && model.notice == nil)
        await model.stop()
    }

    /// Another quality the server doesn't answer for: the stream plays on under the choice it had, and a notice says
    /// the new one didn't take. The next title isn't given it either. The same on both.
    @Test func aPickTheServerDoesntAnswerLeavesTheStreamAlone() async throws {
        let away = Mutex(false)
        let transport = troubled(Fixture.playbackServer(.limited)) {
            if away.withLock({ $0 }) { throw JellyfinError.unreachable }
            return nil
        }
        let (model, made) = try onFakeEngine(transport, answers: true)
        await model.start()
        let engine = try #require(made())
        await waitUntil { engine.played }
        var carried: Quality?
        model.onQuality = { carried = $0 }
        away.withLock { $0 = true }
        await model.choose(.limit(8_000_000))
        #expect(model.error == nil && !engine.closed && model.engine === engine && model.isPlaying)
        #expect(model.quality == .original && model.picked == nil && carried == nil)
        #expect(model.notice == "Couldn’t make that change. Try again.")
        // The other player: refused, this one stays, and stays the show's.
        await model.switchEngine()
        #expect(model.error == nil && model.engineKind == .mpv && !engine.closed)
        #expect(model.prefs.engine(for: "s1/i1") == nil)
        await model.stop()
    }

    /// The lower quality asked for by itself after two starved waits, with the connection gone: the stream goes on
    /// waiting as it was, and nothing is said of a change nobody made. The same on both.
    @Test func aDropTheServerDoesntAnswerLeavesTheStreamAlone() async throws {
        let away = Mutex(false)
        let transport = troubled(Fixture.playbackServer(.limited)) {
            if away.withLock({ $0 }) { throw JellyfinError.unreachable }
            return nil
        }
        let (model, made) = try onFakeEngine(transport, answers: true)
        await model.start()
        let opening = Fixture.limits(asked: transport.requests).count
        let engine = try #require(made())
        engine.send(.time(700, duration: 3_000, buffered: 700))
        away.withLock { $0 = true }
        for state in [EngineState.waiting(nil), .playing, .waiting(nil)] { engine.send(.state(state)) }
        await waitUntil { Fixture.limits(asked: transport.requests).count > opening && model.quality == .original }
        #expect(model.error == nil && !engine.closed && model.engine === engine && !model.session.recovering)
        #expect(model.quality == .original && model.notice == nil)
        await model.stop()
    }

    /// The same drop, with the stream given up as stopped before the server answers: the connection went, it wasn't
    /// slow. The title comes back as it was, and nothing is said of a lower quality. The same on both.
    @Test func aDropTheConnectionCutsOffComesBackAsItWas() async throws {
        let cut = Mutex(false)
        let server = troubled(Fixture.playbackServer(.limited)) {
            if cut.withLock({ defer { $0 = false }; return $0 }) { throw JellyfinError.unreachable }
            return nil
        }
        let transport = GatedTransport(server)
        let (model, made) = try onFakeEngine(transport, answers: true, sleep: retrying)
        await model.start()
        let engine = try #require(made())
        engine.send(.time(700, duration: 3_000, buffered: 700))
        transport.hold { Fixture.limit(asked: $0) == 60_000_000 }
        for state in [EngineState.waiting(nil), .playing, .waiting(nil)] { engine.send(.state(state)) }
        await transport.untilHeld()
        model.streamFailed(.interruptedPlayback)
        cut.withLock { $0 = true }
        transport.open()
        await waitUntil { engine.started == 700 }
        #expect(Fixture.limits(asked: server.requests).suffix(1) == [120_000_000] && model.quality == .original)
        #expect(model.notice == nil && model.error == nil)
        await model.stop()
    }

    /// Another device's Play and Pause are one toggle, which goes by the button here. Told that a title still opening was
    /// paused, it showed Play, and that press paused the film. A press made here is told at once too, and one made before
    /// the server has answered (`paused`) with the first report. The same on both.
    @Test(arguments: [false, true]) func whileATitleOpensTheServerHearsWhatTheButtonSays(paused: Bool) async throws {
        let transport = Fixture.playbackServer(.direct)
        let (model, _) = try onFakeEngine(transport)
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

    /// The button says that a stream asked for again plays on, and Control Center's clock ran by it over a still picture,
    /// up to a minute. Nor does a Pause and a Play pressed meanwhile start it. The same on both.
    @Test func noClockRunsWhileAStreamIsAskedForAgain() async throws {
        let away = Mutex(false)
        let transport = troubled(Fixture.playbackServer(.direct)) {
            if away.withLock({ $0 }) { throw JellyfinError.unreachable }
            return nil
        }
        let (model, made) = try onFakeEngine(transport, answers: true)
        await model.start()
        let engine = try #require(made())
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
        #expect(model.session.recovering && model.showsPlaying && !model.pictureRuns)
        await model.stop()
    }

    /// The Mac only, where AVPlayer's next stream takes over ready: its player says that it plays a moment later, and
    /// Play showed in between.
    @Test func aStreamThatIsBackPlaysAtOnce() async throws {
        let (model, made) = try onFakeEngine(Fixture.playbackServer(.direct), answers: true, sleep: retrying)
        await model.start()
        let engine = try #require(made())
        await waitUntil { engine.played }
        engine.send(.time(700, duration: 3_000, buffered: 720))
        model.streamFailed()
        engine.send(.state(.paused))
        engine.holdsLanding = true
        let hear = engine.onEvent
        engine.onEvent = { if case .state = $0 { return } else { hear?($0) } }
        await waitUntil { !model.session.broken }
        #expect(engine.started == 700 && model.showsPlaying)
        await model.stop()
    }

    /// Home Wi-Fi left behind, the server answers at another of its addresses: the title that stopped plays on from
    /// there, its reports too. While it answers at none, nothing is sent to the last one, which may be another server's
    /// by now. The same on both.
    @Test func aServerFoundAtAnotherAddressIsAskedThere() async throws {
        let home = Fixture.playbackServer(.direct), outside = Fixture.playbackServer(.direct)
        let (model, made) = try onFakeEngine(home, answers: true, sleep: retrying)
        var looks = 0
        model.session.currentClient = { [self] finding in
            looks += finding ? 1 : 0
            return looks < 3 ? client(home, token: nil) : client(outside)
        }
        await model.start()
        let engine = try #require(made())
        engine.send(.time(700, duration: 3_000, buffered: 720))
        let asked = Fixture.limits(asked: home.requests).count
        model.streamFailed()
        await waitUntil { engine.started == 700 }
        #expect(Fixture.limits(asked: home.requests).count == asked && looks == 3)
        await waitUntil { posted(outside, "/Sessions/Playing").count == 1 }
        #expect(posted(outside, "/Sessions/Playing/Stopped").first?["PositionTicks"] as? Int64 == 700 * second)
        await model.stop()
    }

    // MARK: (10) An early end

    /// An end well short of the title's length is a stream that stopped coming: it is asked for again like a break,
    /// and a second one inside the minute is taken as the end. The same on both.
    @Test func anEarlyEndIsAskedForAgainAndASecondIsTheEnd() async throws {
        let transport = Fixture.playbackServer(.direct)
        let (model, made) = try onFakeEngine(transport)
        await model.start()
        let engine = try #require(made())
        engine.send(.landed)
        engine.send(.time(700, duration: 3_000, buffered: 700))
        engine.send(.ended)
        #expect(!model.ended)
        await waitUntil { transport.requests.filter(Fixture.isPlaybackInfo).count == 2 }
        await waitUntil { Fixture.reports(transport.requests).filter { $0 == "" }.count == 2 }
        engine.send(.ended)
        #expect(model.ended && model.error == nil)
        #expect(transport.requests.filter(Fixture.isPlaybackInfo).count == 2)
        await model.stop()
    }

    // MARK: (14) Stop

    /// A title that never opened tells Trakt nothing when it closes: resumed at 85%, its stop would count as watched.
    /// The server hears nothing either, unless it had said how the title plays. The same on both.
    @Test(arguments: [true, false]) func stoppingWhatNeverOpened(answered: Bool) async throws {
        let transport = Fixture.playbackServer(answered ? .direct : .fails)
        let scrobbles = Scrobbles()
        let (model, _) = try onFakeEngine(transport, start: .exact(2_550 * second), scrobbles: scrobbles)
        await model.start()
        await model.stop()
        #expect(scrobbles.actions.isEmpty && Fixture.reports(transport.requests) == (answered ? ["", "Stopped"] : []))
    }

    /// A title that played: one Stopped to the server and one stop to Trakt, however many times stop is called. The
    /// same on both.
    @Test func stoppingTwiceReportsOnce() async throws {
        let transport = Fixture.playbackServer(.direct)
        let scrobbles = Scrobbles()
        let (model, made) = try onFakeEngine(transport, scrobbles: scrobbles)
        await model.start()
        try #require(made()).send(.landed)
        await model.stop()
        await model.stop()
        #expect(scrobbles.actions.filter { $0 == .stop }.count == 1)
        #expect(Fixture.reports(transport.requests).filter { $0 == "Stopped" }.count == 1)
    }

    /// The Mac only, where AVPlayer's next stream takes over ready and tells of no landing. Another quality before the first
    /// picture, picked or by itself, and Trakt heard of the start and never of the stop: a film watched whole wasn't marked.
    @Test func aStreamThatTakesOverBeforeTheFirstLandedHasPlayed() async throws {
        let scrobbles = Scrobbles()
        let (model, _) = try onFakeEngine(
            Fixture.playbackServer(.limited), scrobbles: scrobbles, answers: true, holdsLanding: true)
        await model.start()
        await model.choose(.limit(8_000_000))
        await model.stop()
        #expect(scrobbles.actions == [.start, .stop])
    }

    /// DIFFERS. A second stop while the first one's report is still on its way waits for that report on the Mac
    /// (Home asks the servers where things stand only after it). On the phone it returns at once.
    @Test func aSecondStopWhileTheFirstReports() async throws {
        let transport = GatedTransport(Fixture.playbackServer(.direct))
        let (model, made) = try onFakeEngine(transport)
        await model.start()
        try #require(made()).send(.landed)
        transport.hold { $0.url?.path == "/Sessions/Playing/Stopped" }
        let first = Task { await model.stop() }
        await transport.untilHeld()
        let returned = Mutex(false)
        let second = Task {
            await model.stop()
            returned.withLock { $0 = true }
        }
        try await Task.sleep(for: .milliseconds(60))
        #expect(!returned.withLock { $0 })
        transport.open()
        await first.value
        await second.value
        #expect(returned.withLock { $0 })
    }

    // MARK: (4) A stale answer

    /// A second Quality pick made while the server is still answering the first: the first one's answer is dropped
    /// when it comes, and what plays is what was picked last. No session is begun for the dropped one. The same on
    /// both.
    @Test func anAnswerToAnOlderPickIsDropped() async throws {
        let inner = Fixture.playbackServer(.limited)
        let transport = GatedTransport(inner)
        let (model, made) = try onFakeEngine(transport, answers: true)
        await model.start()
        let first = try #require(made())
        transport.hold { Fixture.isPlaybackInfo($0) && Fixture.limit(asked: $0) == 8_000_000 }
        let older = Task { await model.choose(.limit(8_000_000)) }
        await transport.untilHeld()
        await model.choose(.limit(4_000_000))
        let second = try #require(made())
        #expect(second !== first && model.limit == 4_000_000)
        transport.open()
        await older.value
        #expect(made() === second && model.limit == 4_000_000 && model.quality == .limit(4_000_000))
        #expect(Fixture.reports(inner.requests).filter { $0 == "" }.count == 2)
        await model.stop()
    }

    // MARK: (6) Which waits count

    /// DIFFERS. A wait that follows a pause (a resume that has to load first) is not the link falling behind on the
    /// Mac: two of them lower nothing. On the phone every wait after landing counts, so the same two lower the
    /// quality. A wait that follows playing counts on both: the second starved one asks for the next step down.
    @Test func whichWaitsCountTowardALowerQuality() async throws {
        let transport = Fixture.playbackServer(.limited)
        let (model, made) = try onFakeEngine(transport)
        await model.start()
        let engine = try #require(made())
        engine.send(.landed)
        engine.send(.time(700, duration: 3_000, buffered: 700))
        for state in [EngineState.paused, .waiting(nil), .paused, .waiting(nil)] { engine.send(.state(state)) }
        for _ in 0..<50 { await Task.yield() }
        #expect(Fixture.limits(asked: transport.requests) == [120_000_000] && model.limit == nil)
        for state in [EngineState.playing, .waiting(nil), .playing, .waiting(nil)] { engine.send(.state(state)) }
        await waitUntil { model.limit == 60_000_000 }
        #expect(Fixture.limits(asked: transport.requests) == [120_000_000, 60_000_000])
        await model.stop()
    }

    // MARK: (8) The step down and a pick

    /// Two starved waits lower the quality a step when nobody picked one, and change nothing under a pick: a pick is
    /// held. The same on both. DIFFERS in what the person is told of the drop: nothing on the Mac; a notice on the
    /// phone.
    @Test func theStepDownLeavesAPickAlone() async throws {
        let free = Fixture.playbackServer(.limited)
        let unpicked = PlayerModel(copy: copy(), client: client(free), start: .resume(nil), prefs: try prefs(), sleep: parked, makePlayer: noMedia, mpv: nil)
        await unpicked.start()
        for waiting in [true, false, true] { unpicked.noteStall(waiting) }
        await waitUntil { unpicked.limit == 60_000_000 }
        #expect(Fixture.limits(asked: free.requests) == [120_000_000, 60_000_000] && unpicked.notice == nil)
        await unpicked.stop()

        let held = Fixture.playbackServer(.limited)
        let picked = PlayerModel(copy: copy(), client: client(held), start: .resume(nil), prefs: try prefs(), sleep: parked, makePlayer: noMedia, mpv: nil)
        await picked.start()
        await picked.choose(.limit(20_000_000))
        for waiting in [true, false, true] { picked.noteStall(waiting) }
        for _ in 0..<50 { await Task.yield() }
        #expect(Fixture.limits(asked: held.requests) == [120_000_000, 20_000_000] && picked.quality == .limit(20_000_000))
        await picked.stop()
    }

    /// The second of two English subtitles with no name, picked in the player: the film opened again starts with the
    /// second, another film with its first. The same on both.
    @Test func theSecondOfTwoSubtitlesComesAgain() async throws {
        let prefs = try prefs()
        prefs.engineSetting = .mpv
        func open(_ film: String) async throws -> PlayerModel {
            let (transport, copy) = Fixture.twinSubtitles(in: film)
            let model = PlayerModel(
                copy: copy, client: client(transport), start: .resume(nil), prefs: prefs, sleep: settling,
                makePlayer: noMedia,
                mpv: { _ in
                    let engine = FakeEngine(answers: true)
                    engine.subtitleLoads = [3: true]
                    return engine
                })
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
    /// falling behind asks for nothing lighter. The same on both, but for the Mac's offer at the start.
    @Test(arguments: ["original", "settings", "carried"])
    func aServerThatMayNotConvertOffersOnlyTheOriginal(under: String) async throws {
        var source = copy().source
        source.supportsTranscoding = false
        let transport = Fixture.playbackServer(.limited)
        let prefs = try prefs(under == "settings" ? .limit(4_000_000) : nil)
        prefs.rememberStreamRate(3_000_000, for: "s1")
        let model = PlayerModel(
            copy: PlayableCopy(serverID: "s1", serverName: "Server", itemID: "i1", source: source),
            client: client(transport), start: .resume(nil), prefs: prefs,
            quality: under == "carried" ? .limit(8_000_000) : nil, sleep: parked, makePlayer: noMedia, mpv: nil)
        await model.start()
        #expect(model.qualityRows.map(\.quality) == [.original] && model.checkedQuality == .original)
        #expect(model.keepUp == nil)
        let asked = Fixture.limits(asked: transport.requests)
        for waiting in [true, false, true] { model.noteStall(waiting) }
        for _ in 0..<50 { await Task.yield() }
        #expect(Fixture.limits(asked: transport.requests) == asked && model.keepUp == nil)
        await model.stop()
    }

    /// A stream that hasn't played yet and comes in slower than it plays turns lighter without waiting to: to the floor
    /// first, then to what the link carries. One that keeps up, one paused and a pick are left alone. The same on both.
    @Test func anOpeningTooHeavyForTheLinkTurnsLighter() async throws {
        let transport = Fixture.playbackServer(.limited)
        let (model, made) = try onFakeEngine(transport)
        await model.start()
        made()?.send(.arriving(PlaybackAnswer.limitedBitrate))
        for _ in 0..<50 { await Task.yield() }
        #expect(model.quality == .original, "it keeps up")
        made()?.send(.arriving(3_000_000))
        await waitUntil { model.limit == 4_000_000 }
        // The task that lowered it ends a moment later.
        await waitUntil {
            made()?.send(.arriving(3_000_000))
            return model.limit == 2_000_000
        }
        await model.stop()

        let (paused, first) = try onFakeEngine(transport)
        await paused.start()
        paused.setPlaying(false)
        let (picked, second) = try onFakeEngine(transport)
        await picked.start()
        await picked.choose(.limit(20_000_000))
        for (model, made, quality) in [(paused, first, Quality.original), (picked, second, .limit(20_000_000))] {
            made()?.send(.arriving(3_000_000))
            for _ in 0..<50 { await Task.yield() }
            #expect(model.quality == quality)
            await model.stop()
        }
    }

    // MARK: (15) The credits

    /// An episode's credits roll into the next one. A film's are only offered, though a playlist goes on after it: a
    /// scene may follow them. The same on both.
    @Test(arguments: ["Episode", "Movie"] as [ItemKind])
    func onlyAnEpisodesCreditsSkipByThemselves(kind: ItemKind) async throws {
        let item = BaseItem(id: "i1", name: "The Long Voyage", serverID: "s1", type: kind)
        let next = BaseItem(id: "i2", name: "The Way Home", serverID: "s1", type: kind)
        let (model, made) = try onFakeEngine(Fixture.playbackServer(.direct), item: item, queue: [next])
        await model.start()
        let engine = try #require(made())
        engine.send(.landed)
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
        let transport = Fixture.playbackServer(.limited)
        let (model, made) = try onFakeEngine(transport, answers: true)
        await model.start()
        let first = try #require(made())
        await waitUntil { first.played }
        await model.choose(.limit(8_000_000))
        let second = try #require(made())
        await waitUntil { second.played }
        #expect(second !== first && first.closed && !second.closed)
        #expect(Fixture.reports(transport.requests).filter { $0 != "Progress" } == ["", "Stopped", ""])
        await model.stop()
    }

    /// Paused when the new stream is asked for, paused when it takes over: the new engine is not played and the
    /// server is told the new session starts paused. Up Next's countdown knows of it. The same on both.
    @Test func aPauseIsHeldAcrossASwap() async throws {
        let transport = Fixture.playbackServer(.limited)
        let (model, made) = try onFakeEngine(transport, answers: true)
        await model.start()
        let first = try #require(made())
        await waitUntil { first.played }
        #expect(!model.session.paused)
        model.togglePlayback()
        #expect(!model.isPlaying && !first.played && model.session.paused)
        await model.choose(.limit(8_000_000))
        let second = try #require(made())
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
        let (model, _) = try onFakeEngine(transport, copy: copy, answers: true, tracks: (3, 0), sleep: settling)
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
}
