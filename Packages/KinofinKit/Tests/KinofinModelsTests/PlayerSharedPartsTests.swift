import Foundation
import ImageIO
import KinofinKit
@testable import KinofinModels
import KinofinTestSupport
import Synchronization
import Testing

/// What the Mac's player and the iPhone's share, each with the rule the two settled on.
@MainActor @Suite struct PlayerSharedPartsTests {
    private let copy = PlayableCopy(serverID: "s", serverName: "Home", itemID: "film", source: MediaSource(id: "src", container: "mp4"))
    private var film: BaseItem {
        var item = BaseItem(id: "film", name: "The Long Voyage", serverID: "s", type: "Movie")
        item.runTimeTicks = 3_000 * PlaybackClock.tick
        return item
    }

    private func client(_ transport: any HTTPTransport) -> JellyfinClient {
        JellyfinClient(baseURL: URL(string: "https://server.invalid")!, identity: ClientIdentity(deviceID: "d", deviceName: "Device"),
            token: "t", userID: "u", transport: transport)
    }

    // MARK: Progress reports

    private func reporter(
        _ transport: any HTTPTransport, of item: BaseItem? = nil, at seconds: Int64 = 600,
        defaults: UserDefaults = testDefaults(suiteName: "reporter-\(UUID())")!, now: @escaping () -> Date = { .now }
    ) -> PlaybackReporter {
        let prefs = Preferences(defaults: defaults)
        let reporter = PlaybackReporter(
            client: client(transport), copy: copy, item: item ?? film,
            session: PlaybackSession(prefs: prefs, now: now, sleep: { _ in try await Task.sleep(for: .seconds(3_600)) }), defaults: defaults)
        reporter.state = {
            .init(position: seconds * PlaybackClock.tick, playing: true, volume: 1, muted: false, tracks: TrackChoice(audio: 1, subtitle: nil))
        }
        return reporter
    }

    private let file = PlaybackDecision.localFile(URL(string: "https://server.invalid/file.mp4")!)
    private let channel = BaseItem(id: "c1", name: "Harbour News", serverID: "s", type: .channel)

    /// A server that takes nothing: the Started report is let go, the Stopped one waits even when its caller was
    /// called off.
    @Test func aStoppedReportWaitsAfterCancellationAndAStartedOneNever() async {
        let reporter = reporter(FakeTransport { _ in throw JellyfinError.unreachable })
        var waiting: [StateChange.Kind?] = []
        reporter.reported = { waiting.append($0) }
        reporter.begin(session: "one", decision: file, engine: .avPlayer, streams: [], position: 0, playing: true)
        await reporter.announce()
        #expect(waiting.isEmpty)
        let closing = Task { await reporter.end(at: 900 * PlaybackClock.tick)?.value }
        closing.cancel()
        await closing.value
        #expect(waiting.count == 1)
        guard case .progress(900_0000000, _, finished: false)? = waiting.first ?? nil else { Issue.record("\(waiting)"); return }
    }

    /// Where it stopped is written as the player closes: an older report's answer, come after that, is no news.
    @Test func anAnswerThatComesAfterTheEndMovesNoPlace() async {
        let gate = GatedTransport(FakeTransport { _ in (204, Data()) })
        let reporter = reporter(gate)
        var took: [Int64] = []
        reporter.took = { took.append($0) }
        reporter.begin(session: "one", decision: file, engine: .avPlayer, streams: [], position: 0, playing: true)
        await reporter.announce()
        await reporter.progress()
        #expect(took == [600 * PlaybackClock.tick])
        gate.hold { $0.url!.path.hasSuffix("/Progress") }
        let late = Task { await reporter.progress() }
        await gate.untilHeld()
        let end = reporter.end(at: 900 * PlaybackClock.tick)
        gate.open()
        await late.value
        await end?.value
        #expect(took.count == 1)
    }

    /// The password was changed meanwhile, the account is outside its hours, a proxy answers for a server that is off:
    /// where a download got to waits.
    @Test(arguments: [401, 403, 404]) func aRefusedReportWaits(_ status: Int) async {
        let reporter = reporter(FakeTransport { _ in (status, Data()) })
        var waiting: [StateChange.Kind?] = []
        reporter.reported = { waiting.append($0) }
        reporter.begin(session: "one", decision: file, engine: .avPlayer, streams: [], position: 0, playing: true)
        await reporter.end(at: 900 * PlaybackClock.tick)?.value
        #expect(waiting.count == 1)
        guard case .progress(900_0000000, _, finished: false)? = waiting.first ?? nil else { Issue.record("\(waiting)"); return }
    }

    /// Finished with no server, then opened again for a moment before it is back: its tick still waits to be sent. A report
    /// that lands is the later word.
    @Test func aShortLookWithNoServerLeavesTheTickWaiting() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let queue = StateQueue(file: folder.appending(path: "changes.json"))
        func plays(to seconds: Int64, lands: Bool = false) async {
            let server = FakeTransport { _ in
                guard lands else { throw JellyfinError.unreachable }
                return (204, Data())
            }
            let reporter = reporter(server, at: seconds)
            reporter.reported = { await queue.wait($0, itemID: "film", serverID: "s") }
            reporter.begin(session: "one", decision: file, engine: .avPlayer, streams: [], position: 0, playing: true)
            await reporter.announce()
            await reporter.progress()
            await reporter.end(at: seconds * PlaybackClock.tick)?.value
        }
        await plays(to: 2_990)
        await plays(to: 20)
        guard case .progress(_, _, finished: true)? = await queue.pending.first?.kind else {
            Issue.record("the tick is gone")
            return
        }
        await plays(to: 20, lands: true)
        #expect(await queue.pending.isEmpty)
    }

    /// A new stream of the same title: the old session ends where it was left before the new one starts, and nothing
    /// is sent after the last one's end.
    @Test func reportsGoInOrderAcrossSessions() async throws {
        let transport = FakeTransport { _ in (204, Data()) }
        let reporter = reporter(transport)
        await reporter.progress()
        #expect(transport.requests.isEmpty, "no session is open")
        reporter.begin(session: "one", decision: file, engine: .avPlayer, streams: [], position: 0, playing: true)
        await reporter.announce()
        await reporter.progress()
        reporter.begin(session: "two", decision: file, engine: .avPlayer, streams: [], position: 600 * PlaybackClock.tick, playing: true)
        await reporter.progress()
        await reporter.announce(leftAt: 601 * PlaybackClock.tick)
        await reporter.end(at: 700 * PlaybackClock.tick)?.value
        await reporter.progress()
        #expect(reporter.end(at: 0) == nil)
        let sent = try transport.requests.map { request in
            let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
            return "\(request.url!.lastPathComponent) \(body["PlaySessionId"]!) \((body["PositionTicks"] as! Int) / 10_000_000)"
        }
        #expect(sent == ["Playing one 0", "Progress one 600", "Stopped one 601", "Playing two 600", "Stopped two 700"])
    }

    /// One title's user data as Jellyfin keeps it: every report writes its position over whatever is there, unless it
    /// says the session failed; past 90% of the film it keeps only that it was watched. `stamps`: from 12 on a report
    /// dates the play too; before, only Started does.
    private final class Kept: Sendable {
        let data = Mutex(UserData())
        let sent = Mutex<[String]>([])
        let clock = ManualClock()
        let stamps: Bool
        init(stamps: Bool = false) { self.stamps = stamps }

        func change(_ edit: (inout UserData) -> Void) { data.withLock { edit(&$0) } }
        var seconds: Int64 { data.withLock { $0.playbackPositionTicks / PlaybackClock.tick } }

        var transport: FakeTransport {
            FakeTransport { [self] request in
                let name = request.url!.lastPathComponent
                if name == "UserData" {
                    let encoder = JSONEncoder()
                    encoder.dateEncodingStrategy = .iso8601
                    return (200, try encoder.encode(data.withLock { $0 }))
                }
                let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data("{}".utf8)) as? [String: Any] ?? [:]
                let failed = body["Failed"] as? Bool == true
                sent.withLock { $0.append(failed ? "\(name) failed" : name) }
                change {
                    if name == "Playing" { ($0.played, $0.lastPlayedDate) = (false, clock.date) }
                    if name == "film" { ($0.played, $0.playbackPositionTicks) = (true, 0) }
                    guard name == "Progress" || name == "Stopped", !failed else { return }
                    let ticks = (body["PositionTicks"] as? NSNumber)?.int64Value ?? 0
                    if ticks > 2_700 * PlaybackClock.tick { $0.played = true }
                    $0.playbackPositionTicks = ticks > 2_700 * PlaybackClock.tick ? 0 : ticks
                    if stamps { $0.lastPlayedDate = clock.date }
                }
                return (204, Data())
            }
        }
    }

    /// A reporter playing at 10:00 on `kept`'s server, and paused there.
    private func paused(on kept: Kept, at seconds: Int64 = 600) async -> PlaybackReporter {
        let reporter = reporter(kept.transport, now: { kept.clock.date })
        reporter.begin(session: "one", decision: file, engine: .avPlayer, streams: [], position: 0, playing: true)
        await reporter.announce()
        reporter.state = { Self.state(playing: false, at: seconds) }
        await reporter.progress()
        return reporter
    }

    private static func state(playing: Bool, at seconds: Int64 = 600) -> PlaybackReporter.State {
        .init(position: seconds * PlaybackClock.tick, playing: playing, volume: 1, muted: false, tracks: TrackChoice(audio: 1, subtitle: nil))
    }

    /// Paused here overnight, watched on from there on the TV: nothing sent afterwards takes the title back, whether the
    /// volume is touched, another stream is opened or the player is closed. The server is still told the session ended,
    /// or it would save the old position itself; and isn't told a new one started, which marks a finished title unwatched.
    @Test(arguments: [false, true]) func aLongPauseDoesNotUndoWhatPlayedElsewhere(stamps: Bool) async {
        let kept = Kept(stamps: stamps)
        let reporter = await paused(on: kept)
        #expect(kept.seconds == 600)
        kept.clock.advance(.seconds(3_600))
        kept.change { ($0.playbackPositionTicks, $0.played, $0.lastPlayedDate) = (0, true, kept.clock.date) }
        kept.clock.advance(.seconds(7 * 3_600))
        kept.sent.withLock { $0 = [] }

        await reporter.progress()
        reporter.begin(session: "two", decision: file, engine: .avPlayer, streams: [], position: 600 * PlaybackClock.tick, playing: false)
        await reporter.announce(leftAt: 600 * PlaybackClock.tick)
        await reporter.end(at: 600 * PlaybackClock.tick)?.value
        #expect(kept.seconds == 0 && kept.data.withLock { $0.played })
        #expect(kept.sent.withLock { $0 } == ["Stopped failed", "Stopped failed"])
    }

    /// Nothing played elsewhere: a long pause ends as any other does, though the server counts its reports as plays.
    @Test(arguments: [false, true]) func aLongPauseOfItsOwnIsStillReported(stamps: Bool) async {
        let kept = Kept(stamps: stamps)
        let reporter = await paused(on: kept)
        kept.clock.advance(.seconds(8 * 3_600))
        await reporter.end(at: 600 * PlaybackClock.tick)?.value
        #expect(kept.seconds == 600 && kept.sent.withLock { $0 } == ["Playing", "Progress", "Stopped"])
    }

    /// Paused in the credits, where the server keeps no position: that is its answer to this one, not news. The title ends
    /// there as after a short pause, which the server's Trakt plugin counts; hours later the server has ended it itself.
    /// Watched again elsewhere since, it is left alone.
    @Test func aLongPauseInTheCreditsStillEndsTheTitle() async {
        func leaves(after pause: Duration, elsewhere seconds: Int64 = 0) async -> String? {
            let kept = Kept()
            let reporter = await paused(on: kept, at: 2_900)
            kept.clock.advance(pause)
            kept.change { $0.playbackPositionTicks = seconds * PlaybackClock.tick }
            await reporter.end(at: 2_900 * PlaybackClock.tick)?.value
            #expect(kept.seconds == seconds && kept.data.withLock { $0.played } == (seconds == 0))
            return kept.sent.withLock { $0.last }
        }
        #expect(await leaves(after: .seconds(300)) == "Stopped")
        #expect(await leaves(after: .seconds(8 * 3_600)) == "Stopped failed")
        #expect(await leaves(after: .seconds(300), elsewhere: 60) == "Stopped failed")
    }

    /// The reports every few seconds end with a few minutes of pause; Play is reported at once.
    @Test func aLongPauseGoesQuietUntilPlay() async {
        let kept = Kept()
        let reporter = await paused(on: kept)
        kept.clock.advance(.seconds(60))
        await reporter.progress(regular: true)
        #expect(kept.sent.withLock { $0 } == ["Playing", "Progress", "Progress"])
        kept.clock.advance(.seconds(300))
        await reporter.progress(regular: true)
        #expect(kept.sent.withLock { $0 }.count == 3)
        reporter.state = { Self.state(playing: true) }
        await reporter.progress()
        await reporter.progress(regular: true)
        #expect(kept.sent.withLock { $0 }.count == 5)
    }

    /// "Playing one" and its body, for each report sent.
    private func sent(_ transport: FakeTransport) throws -> [(line: String, body: [String: Any])] {
        try transport.requests.map { request in
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data("{}".utf8)) as? [String: Any]
            return ("\(request.url!.lastPathComponent) \(body?["PlaySessionId"] ?? "")", body ?? [:])
        }
    }

    /// A channel let go and opened again in one player. Stopped has no `LiveStreamId`: with it the server counts the viewer
    /// out, and the Close does so again.
    @Test func leaveThenBegin() async throws {
        let transport = FakeTransport { _ in (204, Data()) }
        let reporter = reporter(transport, of: channel, at: 0)
        func begin(_ session: String) {
            reporter.begin(
                session: session, decision: file, engine: .mpv, streams: [], position: 0, playing: true,
                liveStreamID: "live")
        }
        begin("one")
        await reporter.announce()
        await reporter.progress()
        await reporter.leave(at: 0)?.value
        await reporter.progress()
        #expect(reporter.leave(at: 0) == nil)
        begin("two")
        await reporter.announce()
        await reporter.progress()
        // Another quality keeps the stream, and its session ends as any other.
        begin("three")
        await reporter.announce()
        await reporter.end(at: 0)?.value
        let sent = try sent(transport)
        #expect(
            sent.map(\.line) == [
                "Playing one", "Progress one", "Stopped one", "Playing two", "Progress two", "Stopped two",
                "Playing three", "Stopped three",
            ])
        for (line, body) in sent {
            #expect(body["LiveStreamId"] as? String == (line.hasPrefix("Stopped") ? nil : "live"))
            #expect(body["CanSeek"] as? Bool == false && body["PositionTicks"] as? Int == 0)
        }
    }

    /// Paused for hours a channel goes on reporting, and asks nothing before its Stopped. Also one whose stream has no
    /// ID, which a server's plugin can hand over: it was taken for a film, and other devices showed buttons to skip.
    @Test(arguments: ["live", nil]) func aChannelsPauseIsReported(liveStreamID: String?) async throws {
        let transport = FakeTransport { _ in (204, Data()) }
        let clock = ManualClock()
        let reporter = reporter(transport, of: channel, at: 0, now: { clock.date })
        reporter.begin(
            session: "one", decision: file, engine: .mpv, streams: [], position: 0, playing: true,
            liveStreamID: liveStreamID)
        await reporter.announce()
        reporter.state = { Self.state(playing: false, at: 0) }
        for _ in 0..<3 {
            await reporter.progress(regular: true)
            clock.advance(.seconds(600))
        }
        await reporter.leave(at: 0)?.value
        let sent = try sent(transport)
        #expect(
            sent.map(\.line) == ["Playing one", "Progress one", "Progress one", "Progress one", "Stopped one"])
        #expect(sent.allSatisfy { $0.body["CanSeek"] as? Bool == false })
    }

    /// One that arrives after Stopped makes the channel play again on the server.
    @Test func stoppedWaitsForAChannelsProgress() async throws {
        let transport = FakeTransport { _ in (204, Data()) }
        let gate = GatedTransport(transport)
        let reporter = reporter(gate, of: channel, at: 0)
        reporter.begin(
            session: "one", decision: file, engine: .mpv, streams: [], position: 0, playing: true, liveStreamID: "live")
        await reporter.announce()
        gate.hold { _ in true }
        // Its caller is called off as the player closes, and the server may have it all the same.
        let late = Task { await reporter.progress() }
        await gate.untilHeld()
        late.cancel()
        let last = reporter.end(at: 0)
        for _ in 0..<50 { await Task.yield() }
        #expect(gate.held == 1)
        gate.open()
        await last?.value
        #expect(try sent(transport).map(\.line) == ["Playing one", "Progress one", "Stopped one"])
    }

    @Test func aFilmsPauseStillEndsItsReports() async throws {
        let transport = FakeTransport { _ in (204, Data()) }
        let clock = ManualClock()
        let reporter = reporter(transport, now: { clock.date })
        reporter.begin(session: "one", decision: file, engine: .mpv, streams: [], position: 0, playing: true)
        await reporter.announce()
        reporter.state = { Self.state(playing: false) }
        await reporter.progress(regular: true)
        clock.advance(.seconds(180))
        await reporter.progress(regular: true)
        let sent = try sent(transport)
        #expect(sent.map(\.line) == ["Playing one", "Progress one"])
        #expect(sent.allSatisfy { $0.body["CanSeek"] as? Bool == true && $0.body["LiveStreamId"] == nil })
    }

    /// The server took nothing since the pause: what waits for it carries the time of the pause, so the queue's own check
    /// sees a play from after it.
    @Test func aPositionThatWaitsCarriesTheTimeOfThePause() async throws {
        let kept = Kept(), away = Mutex(false)
        let base = kept.transport
        let reporter = reporter(FakeTransport {
            if away.withLock({ $0 }) { throw JellyfinError.unreachable }
            return try base.handle($0)
        }, now: { kept.clock.date })
        var waiting: StateChange.Kind?
        reporter.reported = { waiting = $0 }
        reporter.begin(session: "one", decision: file, engine: .avPlayer, streams: [], position: 0, playing: true)
        await reporter.announce()
        away.withLock { $0 = true }
        reporter.state = { Self.state(playing: false) }
        await reporter.progress()
        let pause = kept.clock.date
        kept.clock.advance(.seconds(8 * 3_600))
        await reporter.end(at: 600 * PlaybackClock.tick)?.value
        #expect(waiting == .progress(ticks: 600 * PlaybackClock.tick, at: pause, finished: false))
    }

    /// Up Next moves on in credits that start before 90%, where Jellyfin leaves the episode in Continue Watching: it is
    /// marked watched, as it is offline. Not what the server marked itself, nor a title left before its credits.
    @Test func aTitleLeftInItsCreditsIsMarkedWatched() async {
        func leaves(at seconds: Int64, played: Bool = false) async -> [String] {
            let kept = Kept()
            let prefs = Preferences(defaults: testDefaults(suiteName: "reporter-\(UUID())")!)
            let session = PlaybackSession(prefs: prefs, sleep: { _ in try await Task.sleep(for: .seconds(3_600)) })
            session.position = { (0, 3_000) }
            session.use([MediaSegment(kind: .outro, start: 2_600, end: 3_000)])
            let reporter = PlaybackReporter(client: client(kept.transport), copy: copy, item: film, session: session)
            reporter.state = { Self.state(playing: true) }
            reporter.begin(session: "one", decision: file, engine: .avPlayer, streams: [], position: 0, playing: true)
            await reporter.announce()
            kept.change { $0.played = played }
            await reporter.end(at: seconds * PlaybackClock.tick)?.value
            return kept.sent.withLock { $0 }
        }
        #expect(await leaves(at: 2_640) == ["Playing", "Stopped", "film"])
        // Watched before: Jellyfin 12 keeps that mark, and the place in the credits with it.
        #expect(await leaves(at: 2_640, played: true) == ["Playing", "Stopped", "film"])
        #expect(await leaves(at: 2_900, played: true) == ["Playing", "Stopped"])
        #expect(await leaves(at: 2_500) == ["Playing", "Stopped"])
    }

    /// Both reports of diagnostics read the one the reporter writes as a play session begins.
    @Test func aPlaySessionIsTheLastPlayInDiagnostics() throws {
        let defaults = try #require(testDefaults(suiteName: "reporter-\(UUID())"))
        let reporter = reporter(FakeTransport { _ in (204, Data()) }, defaults: defaults)
        var decision = file
        decision.reasons = ["ContainerNotSupported"]
        reporter.begin(session: "one", decision: decision, engine: .avPlayer, streams: [], position: 0, playing: true)
        let play = try #require(DiagnosticsReport.lastPlay(in: defaults))
        #expect(play.method == .directPlay && play.reasons == ["ContainerNotSupported"])
        #expect(DiagnosticsReport.text(app: "", system: "", servers: [], play: play, errors: []).contains("Playback: Direct Play"))
    }

    // MARK: Another stream

    /// Open in time, but the wait ends as it seeks to where the film is by then. Taken for ready, it stood where the film
    /// was as that seek began, and the player went back there; `loading`, it catches up again.
    @Test func aStreamStillCatchingUpIsNotReady() async {
        let next = FakeEngine(answers: true)
        next.holdsSeeks = true
        var asks = 0
        let state = await next.warmUp(
            at: {
                asks += 1
                return asks == 1 ? 700 : 710
            }, while: { true }, sleep: { _ in try await Task.sleep(for: .milliseconds(100)) })
        #expect(next.seeks == [710] && state == .loading)
    }

    // MARK: Remote commands

    private final class Screen {
        var log: [String] = []
        var isOpen = true
        var previous: BaseItem?
        var changes = true

        @MainActor func send(_ command: RemoteCommand, from server: String = "s") -> [String] {
            log = []
            TargetCommandRouter.control(command, from: server, player: .init(
                server: "s", isOpen: isOpen, isPlaying: true, isMuted: false, seekStep: 10, previous: previous,
                setPlaying: { self.log.append("playing \($0)") }, seekTo: { self.log.append("to \($0)") },
                seekBy: { self.log.append("by \($0)") }, setVolume: { self.log.append("volume \($0)") },
                changeVolume: { self.log.append("volume by \($0)") }, setMuted: { self.log.append("muted \($0)") },
                selectAudio: { self.log.append("audio \($0)"); return self.changes },
                selectSubtitle: { self.log.append("subtitle \($0 ?? -1)"); return self.changes },
                playNext: { self.log.append("next"); return self.changes },
                play: { self.log.append("play \($0.id)"); return self.changes },
                noteInput: { self.log.append("input") }, reportNow: { self.log.append("report") }))
            return log
        }
    }

    @Test func commandsThatMoveThePositionNoteInputAndReportAtOnce() {
        let screen = Screen()
        #expect(screen.send(.seek(ticks: 600 * PlaybackClock.tick)) == ["to 600.0", "input", "report"])
        #expect(screen.send(.rewind) == ["by -10.0", "input", "report"])
        #expect(screen.send(.fastForward) == ["by 10.0", "input", "report"])
        #expect(screen.send(.playPause) == ["playing false", "input", "report"])
        #expect(screen.send(.volumeUp) == ["volume by 0.05", "input", "report"])
        #expect(screen.send(.volumeDown) == ["volume by -0.05", "input", "report"])
        #expect(screen.send(.toggleMute) == ["muted true", "input", "report"])
    }

    @Test func previousPlaysTheEpisodeBeforeOrRestarts() {
        let screen = Screen()
        #expect(screen.send(.previousTrack) == ["to 0.0", "input", "report"])
        screen.previous = BaseItem(id: "e1", name: "E1", serverID: "s", type: "Episode")
        #expect(screen.send(.previousTrack) == ["play e1", "input", "report"])
    }

    /// A command that does nothing still reports, and isn't the person being there.
    @Test func commandsThatChangeNothingOnlyReport() {
        let screen = Screen()
        #expect(screen.send(.audio(2), from: "another") == ["report"])
        #expect(screen.send(.subtitle(nil), from: "another") == ["report"])
        #expect(screen.send(.audio(2)) == ["audio 2", "input", "report"])
        screen.changes = false
        #expect(screen.send(.audio(2)) == ["audio 2", "report"])
        #expect(screen.send(.nextTrack) == ["next", "report"])
        screen.isOpen = false
        #expect(screen.send(.pause) == ["report"] && screen.send(.previousTrack) == ["report"])
    }

    /// The iPhone's player as the Mac's: Previous goes back an episode only near the start, and never in a playlist.
    @Test func thePhonesPreviousRestartsPastTheGrace() {
        func episode(_ n: Int) -> BaseItem {
            var item = BaseItem(id: "e\(n)", name: "E\(n)", serverID: "s", type: "Episode")
            (item.seriesID, item.parentIndexNumber, item.indexNumber) = ("show", 1, n)
            return item
        }
        let model = TouchPlayerModel(copy: copy, item: episode(2), client: client(FakeTransport { _ in (404, Data()) }), start: .resume(nil),
            prefs: Preferences(defaults: testDefaults(suiteName: "previous-\(UUID())")!))
        var played: [String] = []
        model.playEpisode = { episode, _, _ in played.append(episode.id) }
        model.freezePanels(episodes: [episode(1), episode(2)], streams: [])
        model.freeze(time: 40, duration: 3_000, buffered: 3_000, chapters: [], playing: true)
        model.remote(.previousTrack, from: "s")
        #expect(played.isEmpty)
        model.freeze(time: 3, duration: 3_000, buffered: 3_000, chapters: [], playing: true)
        model.queue = []
        model.remote(.previousTrack, from: "s")
        #expect(played.isEmpty)
        model.queue = nil
        model.remote(.previousTrack, from: "s")
        #expect(played == ["e1"])
    }

    // MARK: Chapters, scenes, picture subtitles

    private nonisolated static let sheet: Data = {
        let context = CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let data = NSMutableData()
        let file = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(file, context.makeImage()!, nil)
        CGImageDestinationFinalize(file)
        return data as Data
    }()

    private func extrasServer() -> FakeTransport {
        FakeTransport { request in
            let path = request.url?.path ?? ""
            if path.contains("/Trickplay/") { return (200, Self.sheet) }
            guard path.hasSuffix("/Items/film") else { return (404, Data()) }
            return (200, Data(#"""
                {"Id":"film","Name":"Film","ServerId":"s","Type":"Movie",
                 "Chapters":[{"StartPositionTicks":0,"Name":"Opening"},{"StartPositionTicks":6000000000,"Name":"The Harbour"}],
                 "Trickplay":{"src":{"320":{"Width":320,"Height":180,"TileWidth":1,"TileHeight":1,"ThumbnailCount":20,"Interval":1000}}}}
                """#.utf8))
        }
    }

    private func session() -> PlaybackSession {
        PlaybackSession(prefs: Preferences(defaults: testDefaults(suiteName: "extras-\(UUID())")!), sleep: { _ in })
    }

    /// The four sheets nearest the one last asked for are held, also when a far one comes in late.
    @Test func onlyTheNearestSheetsAreHeld() async {
        let gate = GatedTransport(extrasServer())
        let extras = PlayerExtras(client: client(gate), copy: copy)
        let session = session()
        extras.load(for: session)
        await waitUntil { extras.trickplay != nil && !extras.chapters.isEmpty }
        #expect(extras.chapters.map(\.name) == ["Opening", "The Harbour"] && extras.chapterStarts == [600])
        gate.hold { $0.url?.lastPathComponent == "0.jpg" }
        extras.loadSheet(0)
        await gate.untilHeld()
        for index in 6...10 {
            extras.loadSheet(index)
            await waitUntil { extras.sheets[index] != nil }
        }
        #expect(extras.sheets.keys.sorted() == [7, 8, 9, 10])
        extras.loadSheet(9)
        gate.open()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(extras.sheets.keys.sorted() == [7, 8, 9, 10])
    }

    /// An episode's chapter names stand in for segments its server hasn't found. With the chapters there from the start
    /// they would come before its answer, and skip what its own segments don't.
    @Test(arguments: [false, true]) func chapterNamesWaitForTheServersOwnSegments(serverHasSome: Bool) async throws {
        let credits = serverHasSome ? #"{"Type":"Outro","StartTicks":28000000000,"EndTicks":29000000000}"# : ""
        let gate = GatedTransport(FakeTransport { _ in (200, Data(#"{"Items":[\#(credits)]}"#.utf8)) })
        gate.hold { _ in true }
        let client = client(gate)
        let extras = PlayerExtras(client: client, copy: copy)
        var episode = BaseItem(id: copy.itemID, name: "Low Tide", serverID: copy.serverID, type: "Episode")
        episode.chapters = [
            Chapter(startPositionTicks: 0, name: "Intro"), Chapter(startPositionTicks: PlaybackClock.ticks(60)),
        ]
        episode.previews = try JSONDecoder().decode(ScenePreviews.self, from: Data("{}".utf8))
        let session = session()
        session.position = { (5, 3_000) }
        var skips: [Double] = []
        session.seek = { skips.append($0) }
        let segments = Task { await session.loadSegments(from: client, itemID: "film") }
        extras.load(for: session, of: episode, after: segments)
        await gate.untilHeld()
        await waitUntil { !extras.chapters.isEmpty }
        for _ in 0..<50 { await Task.yield() }
        session.tick(held: false, speed: 1)
        #expect(skips.isEmpty)
        gate.open()
        await segments.value
        for _ in 0..<50 { await Task.yield() }
        session.tick(held: false, speed: 1)
        #expect(skips == (serverHasSome ? [] : [60]))
    }

    /// The sheets a quick drag has passed would share the line with the one it stops on. One beside it stays, and one let
    /// go is asked for again when the finger is back.
    @Test func theSheetsADragHasPassedAreLetGo() async {
        let gate = GatedTransport(extrasServer())
        let extras = PlayerExtras(client: client(gate), copy: copy)
        let session = session()
        extras.load(for: session)
        await waitUntil { extras.trickplay != nil }
        gate.hold { _ in true }
        for index in [0, 3, 4] { extras.loadSheet(index) }
        await gate.untilHeld(3)
        gate.open()
        await waitUntil { extras.sheets.count == 2 }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(extras.sheets.keys.sorted() == [3, 4])
        extras.loadSheet(0)
        await waitUntil { extras.sheets[0] != nil }
        #expect(extras.sheets.keys.sorted() == [0, 3, 4])
    }

    @Test func stoppingDropsWhatIsStillLoading() async {
        let gate = GatedTransport(extrasServer())
        let extras = PlayerExtras(client: client(gate), copy: copy)
        let session = session()
        extras.load(for: session)
        await waitUntil { extras.trickplay != nil }
        gate.hold { _ in true }
        var failed = false
        extras.pgsTrack = { MediaStream(type: .subtitle, index: 3, codec: "pgssub") }
        extras.pgsFailed = { failed = true }
        extras.loadSheet(0)
        extras.loadPGS()
        await gate.untilHeld(2)
        extras.stop()
        gate.open()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(extras.sheets.isEmpty && !failed)
    }

    /// A film's picture subtitles are 20 to 60 MB: they are fetched once, until another track is chosen.
    @Test func aPGSTrackThatIsHereIsNotFetchedAgain() async {
        let transport = FakeTransport { _ in (200, Fixture.data("picture-subtitle.sup")) }
        let extras = PlayerExtras(client: client(transport), copy: copy)
        var track: MediaStream? = MediaStream(type: .subtitle, index: 3, codec: "pgssub", language: "eng")
        extras.pgsTrack = { track }
        extras.loadPGS()
        await waitUntil { !extras.pgs.isEmpty }
        extras.loadPGS()
        #expect(!extras.pgs.isEmpty)
        // The file's tracks have other numbers now.
        track?.language = "fre"
        extras.loadPGS()
        #expect(extras.pgs.isEmpty)
        await waitUntil { !extras.pgs.isEmpty }
        #expect(transport.requests.count == 2)
        track = nil
        extras.loadPGS()
        #expect(extras.pgs.isEmpty)
    }

    /// A PGS track that doesn't load is unticked; one no longer chosen when its answer comes is dropped.
    @Test func aPGSTrackThatFailsIsUntickedOnlyWhileChosen() async {
        let gate = GatedTransport(extrasServer())
        let extras = PlayerExtras(client: client(gate), copy: copy)
        var chosen: Int? = 3, failures = 0
        extras.pgsTrack = { chosen.map { MediaStream(type: .subtitle, index: $0, codec: "pgssub") } }
        extras.pgsFailed = { failures += 1 }
        extras.loadPGS()
        await waitUntil { failures == 1 }
        gate.hold { _ in true }
        extras.loadPGS()
        await gate.untilHeld()
        chosen = 4
        gate.open()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(failures == 1)
    }
}
