import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

@MainActor @Suite struct PlaybackSessionTests {
    @Test func sleepWinsOverASkipOnTheSameTick() {
        let player = TimelineFixture()
        let session = player.session
        session.use([MediaSegment(kind: .outro, start: 80, end: 100)])
        session.setSleepTimer(.endOfTitle)
        player.time = 80
        player.tick()
        #expect(player.pauses == 1 && player.seeks.isEmpty)
        #expect(session.skipped == nil && session.upNext == nil)
        #expect(session.sleepTimer == nil && !session.canResume() && session.holdsAtEnd())
        player.tick()
        #expect(player.pauses == 1 && player.seeks.isEmpty)

        session.wake()
        player.tick()
        #expect(player.seeks == [99] && session.skipped == .outro)
        session.stop()
    }

    @Test func wallClockFadesAndLatchesWithoutMediaTicks() async {
        let player = TimelineFixture()
        let session = player.session
        session.setSleepTimer(.minutes(15))
        #expect(session.sleepTimer?.until == player.clock.date + 900)
        await player.clock.untilSleeping(1)
        player.clock.advance(.seconds(895))
        player.tick()
        #expect(session.sleepMinutes == 1 && session.effectiveVolume(0.6) == 0.3)
        player.clock.advance(.seconds(5))
        await waitUntil { player.pauses == 1 }
        #expect(player.pauses == 1 && session.sleepTimer == nil && session.effectiveVolume(0.6) == 0.6)
        #expect(!session.canResume())
        player.time = 99
        player.tick()
        #expect(session.upNext == nil && !session.canResume())
    }

    @Test func endOfTitleSetDuringCreditsCancelsTheCardAndFadesAtTheEnd() {
        let player = TimelineFixture()
        let session = player.session
        session.use([MediaSegment(kind: .outro, start: 80, end: 100)])
        player.time = 85
        player.tick()
        #expect(session.countingDown)
        session.setSleepTimer(.endOfTitle)
        #expect(session.upNext == nil && session.countdownDeadline == nil)
        player.time = 94
        player.tick()
        #expect(session.sleepFade == 0.5 && player.pauses == 0)
        player.time = 50
        player.tick()
        #expect(session.sleepFade == 1)
        player.time = 99
        player.tick()
        #expect(player.pauses == 1 && player.played.isEmpty)
    }

    /// The credits play on under the card, so nothing says they were skipped, and Cancel is the one way to stay.
    @Test func cancelLeavesTheCreditsPlayingWithoutSeeking() async {
        let player = TimelineFixture()
        let session = player.session
        session.use([MediaSegment(kind: .outro, start: 80, end: 100)])
        player.time = 80
        player.tick()
        #expect(session.skipped == nil && session.upNext != nil && session.countingDown)
        #expect(session.countdownDeadline == player.clock.date + Double(player.prefs.countdown))
        await player.clock.untilSleeping(1)
        session.cancelUpNext()
        player.clock.advance(.seconds(60))
        player.tick()
        #expect(
            session.upNext == nil && session.skipped == nil && !session.countingDown && session.countdownDeadline == nil
        )
        #expect(player.seeks.isEmpty && player.played.isEmpty && session.attended)
    }

    /// After the credits of a film, or of a show's last episode, there is often one more scene: they are only offered.
    @Test(arguments: [(true, true), (true, false), (false, true), (false, false)])
    func creditsSkipByThemselvesOnlyIntoAnotherEpisode(episode: Bool, followed: Bool) {
        let player = TimelineFixture()
        let session = player.session
        session.isEpisode = episode
        if !followed { session.next = { nil } }
        session.use([MediaSegment(kind: .outro, start: 80, end: 100)])
        player.time = 80
        player.tick()
        #expect(player.seeks.isEmpty && (session.upNext != nil) == followed)
        guard !(episode && followed) else {
            #expect(session.skipped == nil && session.offer == nil)
            return
        }
        // Up Next stands where the button does, which waits for its Cancel.
        #expect(session.skipped == nil && (session.offer == nil) == followed)
        session.cancelUpNext()
        #expect(session.offer == .offer(to: 99, kind: .outro))
        session.takeOffer()
        #expect(player.seeks == [99])
    }

    @Test func aSkipUsesTheNewPositionForUpNextWithoutReenteringTheTick() {
        let player = TimelineFixture()
        let session = player.session
        session.use([MediaSegment(kind: .intro, start: 10, end: 75), MediaSegment(kind: .intro, start: 75, end: 85)])
        session.seek = { [unowned player] in
            player.seeks.append($0)
            player.time = $0
            player.tick()
        }
        player.time = 10
        player.tick()
        #expect(player.seeks == [75] && session.upNext != nil)
        session.watchSkipped()
        #expect(player.seeks == [75, 10] && session.upNext == nil)
    }

    @Test func onlyAutoplayIncrementsTheUnattendedCount() async {
        let player = TimelineFixture(unattended: 2)
        player.time = 99
        player.tick()
        await player.clock.untilSleeping(1)
        player.clock.advance(.seconds(player.prefs.countdown))
        await waitUntil { !player.played.isEmpty }
        #expect(player.played == [3])

        let waiting = TimelineFixture(unattended: 3)
        waiting.time = 99
        waiting.tick()
        #expect(waiting.session.asksStillWatching && waiting.session.upNext != nil && !waiting.session.countingDown)
        waiting.session.noteInput()
        waiting.tick()
        #expect(!waiting.session.asksStillWatching && waiting.session.countingDown)
        await waiting.clock.untilSleeping(1)
        waiting.clock.advance(.seconds(waiting.prefs.countdown))
        await waitUntil { !waiting.played.isEmpty }
        #expect(waiting.played == [0])

        let manual = TimelineFixture(unattended: 2)
        manual.time = 99
        manual.tick()
        manual.session.play()
        #expect(manual.played == [0] && manual.session.attended)
    }

    /// Paused to talk, or by a call: the next episode waits, and its countdown starts over once playback goes on.
    @Test func aPauseStopsTheCountdownUntilPlay() async {
        let player = TimelineFixture()
        let session = player.session
        player.time = 99
        player.tick()
        await player.clock.untilSleeping(1)
        session.paused = true
        // Apple's player tells the time once more as it stops.
        player.tick()
        #expect(session.upNext != nil && !session.countingDown && session.countdownDeadline == nil)
        player.clock.advance(.seconds(60))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(player.played.isEmpty)
        session.paused = false
        player.tick()
        #expect(session.countdownDeadline == player.clock.date + Double(player.prefs.countdown))
        await player.clock.untilSleeping(2)
        player.clock.advance(.seconds(player.prefs.countdown))
        await waitUntil { !player.played.isEmpty }
        #expect(player.played == [1])
    }

    /// Skipped back while the next episode counts down, with its card still up: the ending seen again isn't cut off.
    @Test func goingBackStopsTheCountdown() async {
        let player = TimelineFixture()
        let session = player.session
        let start = 100 - Double(player.prefs.countdown)
        player.time = start + 1
        player.tick()
        #expect(session.countingDown)
        await player.clock.untilSleeping(1)
        player.time = 75
        player.tick()
        #expect(session.upNext != nil && !session.countingDown && session.countdownDeadline == nil)
        player.clock.advance(.seconds(60))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(player.played.isEmpty)
        player.time = start
        player.tick()
        #expect(session.countdownDeadline == player.clock.date + Double(player.prefs.countdown))
    }

    /// Another title picked while the next episode counts down: the countdown, or the file's end, would call it off.
    @Test func aTitleBeingLookedForEndsTheCountdown() async {
        let player = TimelineFixture()
        player.time = 99
        player.tick()
        await player.clock.untilSleeping(1)
        player.session.findsNext = true
        player.clock.advance(.seconds(60))
        player.tick()
        #expect(player.session.upNext == nil && player.session.holdsAtEnd() && player.played.isEmpty)
    }

    /// A player pauses at the end of its file too. That is nobody's pause, so the next episode plays, but not over an
    /// answer it waits for.
    @Test func theEndIsNotAPause() {
        let player = TimelineFixture()
        player.time = 99
        player.tick()
        player.session.paused = true
        #expect(player.session.holdsAtEnd() && player.played == [1])

        let asking = TimelineFixture(unattended: 3)
        asking.time = 99
        asking.tick()
        asking.session.paused = true
        #expect(asking.session.holdsAtEnd() && asking.played.isEmpty && asking.session.upNext != nil)
    }

    @Test func sleepWinsWhenAutoplayIsDueAtTheSameInstant() async {
        let player = TimelineFixture()
        let session = player.session
        player.time = 99
        player.tick()
        session.setSleepTimer(.minutes(15), until: session.countdownDeadline)
        await player.clock.untilSleeping(2)
        player.clock.advance(.seconds(player.prefs.countdown))
        // End can arrive before either scheduled task gets its turn on the main actor.
        #expect(session.holdsAtEnd())
        #expect(player.pauses == 1 && player.played.isEmpty && session.upNext == nil)
    }

    /// The server is asked for a stream that stopped until it answers, for about a minute. A clear refusal is final,
    /// and so is the first failure while the old stream still plays.
    @Test(arguments: [
        (JellyfinError.unreachable, 15), (.server(status: 503), 15), (.unauthorized, 1), (.server(status: 404), 1),
    ])
    func aStoppedStreamIsAskedForForAMinute(error: JellyfinError, asks: Int) async {
        let prefs = Preferences(defaults: testDefaults(suiteName: "outage-\(UUID())")!)
        let session = PlaybackSession(prefs: prefs, sleep: { _ in })
        var asked = 0
        func ask() async -> Result<Int, any Error> {
            await session.ask {
                asked += 1
                return .failure(error)
            }
        }
        _ = await ask()
        #expect(asked == 1 && !session.recovering)
        (session.broken, asked) = (true, 0)
        _ = await ask()
        #expect(asked == asks)
    }

    /// With another server's copy that would play, about ten seconds of that are enough: three asks, or one that hears
    /// nothing. A phone that slept through one hasn't asked for long.
    @Test(arguments: [(true, 3), (false, 15)]) func anotherServersCopyShortensTheAsking(plays: Bool, asks: Int) async {
        let session = PlaybackSession(prefs: Preferences(defaults: testDefaults(suiteName: "other-\(UUID())")!), sleep: { _ in })
        session.otherPlays = { plays }
        session.broken = true
        var asked = 0
        let _: Result<Int, any Error> = await session.ask {
            asked += 1
            return .failure(JellyfinError.unreachable)
        }
        #expect(asked == asks)

        let now = ContinuousClock.now
        var outage = StreamOutage(at: 0, now: now)
        outage.noteAsk(answered: false, now: now)
        #expect([0, 10, 3_600].map { outage.isLong(since: now - .seconds($0), now: now) } == [false, true, false])
    }

    /// The server answers, but each stream it gives stops at the same place: the third is the last, not a minute of
    /// them.
    @Test func streamsThatKeepStoppingAreGivenUp() async {
        let player = TimelineFixture()
        var opened = 0
        func fail() -> Bool {
            player.session.broken = true
            return player.session.reconnect {
                let answer: Result<Int, any Error> = await player.session.ask { .success(1) }
                if case .success = answer { opened += 1 }
            }
        }
        for stream in 1...3 {
            #expect(fail() && player.session.recovering)
            // The first is asked for at once, the next ones after a pause.
            if stream > 1 {
                await player.clock.untilSleeping(stream - 1)
                player.clock.advance(PlayerSessionRules.retryInterval)
            }
            await waitUntil { opened == stream }
            player.session.broken = false
            #expect(!player.session.recovering)
        }
        #expect(!fail())
        // Played on past it, another stop is asked for afresh.
        player.time = 50
        #expect(fail())
    }

    /// A dead stream's clock stands where it broke, ahead of a seek back made since. That is no playing on, which would
    /// end the asking.
    @Test func aClockThatStandsStillIsNotPlayingOn() {
        let player = TimelineFixture()
        player.time = 50
        player.session.broken = true
        player.time = 48
        for _ in 1...3 { #expect(!player.session.follows(50)) }
        #expect(player.session.broken)
        #expect(player.session.follows(50.1) && !player.session.broken)
    }

    /// A conversion that makes way for another stream may be ended by it, and the server answers that like one that
    /// broke. It is no word that the server can't.
    @Test func aStreamThatMadeWayWasNotRefused() async throws {
        let player = TimelineFixture()
        let server = GatedTransport(FakeTransport { _ in (500, Data()) })
        let client = JellyfinClient(
            baseURL: URL(string: "https://bristol.example")!,
            identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T1", userID: "U1", transport: server)
        let stream = client.baseURL.appending(path: "videos/i1/master.m3u8")
        let film = MediaSource(id: "i1", container: "mkv", runTimeTicks: 1)
        server.hold { _ in true }
        player.session.begin(stream, at: 0, of: film, from: client)
        await server.untilHeld()
        let _: Result<Int, any Error> = await player.session.ask { .success(1) }
        server.open()
        // Asked once more here: by then the first one has its answer too.
        #expect(await !client.begin(stream, at: 0, lasting: 1))
        for _ in 1...3 { await Task.yield() }
        #expect(player.session.refused == nil)

        player.session.begin(stream, at: 0, of: film, from: client)
        await waitUntil { player.session.refused == stream }

        // mpv's first segments are a question of their own, called off as mpv gives up on the stream.
        player.session.drop(stream, of: "s1")
        #expect(player.session.refused == nil && player.session.brokenConverter == "s1")
        var media = MPVMedia(url: stream)
        media.takeSegments(from: client, of: film) { player.session.refuse($0) }
        let segments = try #require(media.segments)
        server.hold { _ in true }
        let opening = Task { await segments(stream, 0, .temporaryDirectory) }
        await server.untilHeld()
        opening.cancel()
        server.open()
        #expect(await opening.value == nil && player.session.refused == nil)
        #expect(await segments(stream, 0, .temporaryDirectory) == nil && player.session.refused == stream)
    }

    /// Refused while it loaded beside the last one, a stream that takes over all the same has its whole time from then
    /// on in AVPlayer. mpv asks for it again as it opens, so the first answer's time says nothing any more.
    @Test(arguments: [Engine.avPlayer, .mpv]) func aRefusedStreamsTimeBeginsAsItTakesOver(engine: Engine) async {
        let player = TimelineFixture()
        let stream = URL(filePath: "/videos/i1/master.m3u8")
        func waits() -> Bool { player.clock.sleeps(for: PlayerSessionRules.refusalWait) }
        var told = 0
        player.session.onRefused = { told += 1 }
        player.session.refuse(stream)
        await player.clock.untilSleeping(1)
        player.clock.advance(.seconds(2))
        // The one it loads beside goes on after a wait: that says nothing of this one.
        player.session.plays(URL(filePath: "/videos/i1/stream.mkv"))
        player.session.tookOver(stream, in: engine)
        if engine == .avPlayer {
            await player.clock.untilSleeping(2)
            player.clock.advance(.seconds(2))
            // The first time is over by now, and called off.
            try? await Task.sleep(for: .milliseconds(50))
            #expect(told == 0 && waits())
            player.clock.advance(.seconds(1))
            await waitUntil { told == 1 }
        }
        await waitUntil { !waits() }
        #expect(told == (engine == .avPlayer ? 1 : 0))
    }

    /// Closing the player ends the asking at once, whatever is left of the wait.
    @Test func closingEndsTheAsking() async {
        let player = TimelineFixture()
        player.session.broken = true
        var (asked, done) = (0, false)
        #expect(
            player.session.reconnect {
                let _: Result<Int, any Error> = await player.session.ask {
                    asked += 1
                    return .failure(JellyfinError.unreachable)
                }
                done = true
            })
        await player.clock.untilSleeping(1)
        #expect(asked == 1 && !done)
        player.session.stop()
        await waitUntil { done }
        #expect(asked == 1)
    }
}

@MainActor private final class TimelineFixture {
    let prefs = Preferences(defaults: testDefaults(suiteName: "timeline-\(UUID())")!)
    let clock = ManualClock()
    let session: PlaybackSession
    var time: Double = 0
    var pauses = 0
    var seeks: [Double] = []
    var played: [Int] = []

    init(unattended: Int = 0) {
        session = PlaybackSession(
            prefs: prefs, unattended: unattended, now: { [clock] in clock.date }, sleep: clock.sleep)
        session.position = { [unowned self] in (time, 100) }
        session.next = { BaseItem(id: "next", name: "Next", serverID: "s", type: "Episode") }
        session.isEpisode = true
        session.seek = { [unowned self] in
            seeks.append($0)
            time = $0
        }
        session.pause = { [unowned self] in pauses += 1 }
        session.onPlayNext = { [unowned self] in played.append($2) }
    }

    func tick() { session.tick(held: false, speed: 1) }
}
