import Foundation
import KinofinKit
import KinofinTestSupport
import Synchronization
import Testing

@testable import KinofinModels

@MainActor @Suite struct LivePlaybackTests {
    private let clock = ManualClock()
    private let home = URL(string: "https://jellyfin.example.com")!
    /// The evening's guide: from the clock's start an hour of news, then the weather for five minutes, then nothing.
    private nonisolated static let evening = [("News at Eight", 0.0, 60.0), ("Weather", 60, 65)]

    private struct Television {
        let live: LivePlayback
        let server: FakeTransport
        let gate: GatedTransport
        let client: JellyfinClient

        @MainActor var opens: Int { server.requests.count(where: Fixture.isPlaybackInfo) }
        @MainActor var closes: Int { server.requests.count { $0.url!.path == "/LiveStreams/Close" } }
        @MainActor var guides: Int { server.requests.count { $0.url!.path == "/LiveTv/Programs" } }
    }

    /// Each a server of its own: what is owed to one outlives a test.
    private func television(
        guide: @escaping @Sendable () throws -> [(String, Double, Double)] = { evening },
        opening: @escaping @Sendable () throws -> (Int, Data)? = { nil }
    ) -> Television {
        let begin = clock.date
        let server = FakeTransport { request in
            switch request.url!.path {
            case "/LiveTv/Programs":
                let list = try guide().map { name, start, end in
                    [
                        "ChannelId": "c1", "Name": name, "StartDate": (begin + start * 60).formatted(.iso8601),
                        "EndDate": (begin + end * 60).formatted(.iso8601),
                    ]
                }
                return (200, try JSONSerialization.data(withJSONObject: ["Items": list]))
            case "/LiveStreams/Close": return (204, Data())
            default:
                if let answer = try opening() { return answer }
                let sent = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
                let asked = sent?["EnableDirectPlay"] as? Bool == true ? "mpv" : "live-ts"
                return (200, Fixture.data("livetv-playbackinfo-h264-aac-\(asked).json"))
            }
        }
        let gate = GatedTransport(server)
        let client = JellyfinClient(
            baseURL: home, identity: ClientIdentity(deviceID: "d", deviceName: "Phone"), token: "t", userID: "u",
            transport: gate)
        let live = LivePlayback(
            channel: BaseItem(id: "c1", name: "Harbour News", serverID: "s", type: .channel),
            serverID: UUID().uuidString, client: client, now: { [clock] in clock.date }, sleep: clock.sleep)
        return Television(live: live, server: server, gate: gate, client: client)
    }

    @discardableResult private func tune(_ tv: Television, for engine: Engine = .mpv) async throws
        -> ChannelTuner.Stream
    {
        try await tv.live.tune(for: engine, airPlay: false, limit: nil, client: tv.client, baseURL: home)
    }

    /// Playing, with its program known.
    private func playing(_ tv: Television) async throws {
        try await tune(tv)
        tv.live.playing(true)
        tv.live.opened()
        tv.live.landed()
        await waitUntil { tv.live.program != nil }
    }

    @Test func behindAfterAPause() async throws {
        let live = television().live
        live.playing(true)
        live.playing(false)
        clock.advance(.seconds(9))
        #expect(!live.beat() && !live.isBehind)
        clock.advance(.seconds(2))
        #expect(!live.beat() && live.isBehind, "also while still paused")
        live.playing(true)
        #expect(live.isBehind)

        // Two short ones are one long one.
        let other = television().live
        for _ in 0..<2 {
            other.playing(false)
            clock.advance(.seconds(4))
            // Said twice, it is still the same pause.
            other.playing(false)
            clock.advance(.seconds(2))
            other.playing(true)
            clock.advance(.seconds(60))
        }
        #expect(other.isBehind)
    }

    @Test func aNewStreamIsAtLive() async throws {
        let tv = television()
        try await playing(tv)
        tv.live.playing(false)
        clock.advance(.seconds(60))
        tv.live.playing(true)
        #expect(tv.live.isBehind)
        tv.live.letGo(after: nil)
        #expect(tv.live.isLetGo && tv.live.title == "News at Eight", "the last picture stays, and what it showed")
        tv.live.opened()
        #expect(!tv.live.isBehind && !tv.live.isLetGo)

        // Another quality while paused: from now on it counts anew.
        tv.live.playing(false)
        clock.advance(.seconds(60))
        tv.live.opened()
        clock.advance(.seconds(9))
        #expect(!tv.live.beat() && !tv.live.isBehind)
        clock.advance(.seconds(2))
        #expect(!tv.live.beat() && tv.live.isBehind)
    }

    @Test func halfAnHourPaused() async throws {
        let tv = television()
        try await playing(tv)
        clock.advance(.seconds(3_600))
        #expect(!tv.live.beat(), "it played")
        await waitUntil { tv.guides == 2 }
        tv.live.playing(false)
        clock.advance(.seconds(1_799))
        #expect(!tv.live.beat())
        clock.advance(.seconds(1))
        #expect(tv.live.beat())
        tv.live.letGo(after: nil)
        clock.advance(.seconds(3_600))
        #expect(!tv.live.beat(), "let go, there is nothing more to do")
        for _ in 0..<50 { await Task.yield() }
        #expect(tv.guides == 2, "nor to ask, overnight")
    }

    @Test func theProgramFollowsTheClock() async throws {
        let tv = television()
        #expect(tv.live.title == "Harbour News" && tv.live.line == nil, "nothing known yet")
        try await playing(tv)
        #expect(tv.live.title == "News at Eight" && tv.live.line == "Harbour News")
        clock.advance(.seconds(59 * 60))
        _ = tv.live.beat()
        #expect(tv.live.title == "News at Eight")
        clock.advance(.seconds(60))
        _ = tv.live.beat()
        #expect(tv.live.title == "Weather" && tv.live.program?.end == clock.date + 5 * 60)
        clock.advance(.seconds(5 * 60))
        _ = tv.live.beat()
        #expect(tv.live.title == "Harbour News" && tv.live.line == nil, "a gap in the guide")
    }

    @Test func noGuide() async throws {
        let tv = television(guide: { [] })
        try await tune(tv)
        tv.live.opened()
        await waitUntil { tv.guides == 1 }
        for _ in 0..<359 {
            clock.advance(.seconds(10))
            _ = tv.live.beat()
            await Task.yield()
        }
        #expect(tv.live.title == "Harbour News" && tv.live.line == nil && tv.live.program == nil)
        #expect(tv.guides == 1, "none is an answer")
    }

    @Test func programsAreAskedForOnceAnHour() async throws {
        let away = Mutex(false)
        let tv = television(guide: {
            if away.withLock({ $0 }) { throw JellyfinError.unreachable }
            return Self.evening
        })
        try await playing(tv)
        // Another quality and Go to Live ask nothing.
        try await tune(tv)
        tv.live.opened()
        clock.advance(.seconds(3_590))
        _ = tv.live.beat()
        for _ in 0..<50 { await Task.yield() }
        #expect(tv.guides == 1)
        away.withLock { $0 = true }
        clock.advance(.seconds(10))
        _ = tv.live.beat()
        await waitUntil { tv.guides == 2 }
        #expect(tv.live.title == "Weather", "an answer that failed takes nothing away")
        for _ in 0..<50 { await Task.yield() }
        clock.advance(.seconds(290))
        _ = tv.live.beat()
        for _ in 0..<50 { await Task.yield() }
        #expect(tv.guides == 2)
        clock.advance(.seconds(10))
        _ = tv.live.beat()
        await waitUntil { tv.guides == 3 }
        let body = try #require(tv.server.requests.last { $0.url!.path == "/LiveTv/Programs" }?.httpBody)
        let sent = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(sent["ChannelIds"] as? [String] == ["c1"])
        #expect(sent["MinEndDate"] as? String == clock.date.formatted(.iso8601))
        #expect(sent["MaxStartDate"] as? String == (clock.date + 3 * 3_600).formatted(.iso8601))
    }

    @Test func theProgramComesWithTheOpening() async throws {
        let tv = television()
        tv.gate.hold(Fixture.isPlaybackInfo)
        let opening = Task { try await tune(tv) }
        await waitUntil { tv.live.program != nil }
        #expect(tv.live.title == "News at Eight" && tv.gate.held == 1)
        tv.gate.open()
        _ = try await opening.value
    }

    @Test(arguments: [true, false]) func theDeadline(hidden: Bool) async throws {
        let tv = television()
        var said = 0
        tv.live.tooLong = { said += 1 }
        tv.live.hidden = { hidden }
        try await tune(tv)
        tv.live.opened()
        await clock.untilSleeping(1)
        clock.advance(.seconds(19))
        // mpv shows nothing: AVPlayer is asked for on the same opening, and gets what is left.
        try await tune(tv, for: .avPlayer)
        #expect(tv.opens >= 2 && said == 0)
        clock.advance(.seconds(1))
        if hidden { return await waitUntil { said == 1 } }
        await clock.untilSleeping(2)
        #expect(said == 0)
        clock.advance(.seconds(25))
        await waitUntil { said == 1 }
        tv.live.letGo(after: nil)
    }

    /// The picture, a refusal and letting go each end it: the sentence would come over a channel that plays.
    @Test(arguments: ["landed", "refused", "let go"]) func theDeadlineEnds(by what: String) async throws {
        let tv = television(opening: { what == "refused" ? (503, Data()) : nil })
        var said = 0
        tv.live.tooLong = { said += 1 }
        tv.live.hidden = { true }
        switch what {
        case "refused": await #expect(throws: JellyfinError.server(status: 503)) { try await tune(tv) }
        case "landed":
            try await tune(tv)
            tv.live.opened()
            tv.live.landed()
        default:
            try await tune(tv)
            tv.live.letGo(after: nil)
        }
        clock.advance(.seconds(60))
        try await Task.sleep(for: .milliseconds(20))
        #expect(said == 0)
    }

    @Test func awakeUntilThePictureOrTheClose() async throws {
        let tv = television()
        var (taken, ended) = (0, 0)
        tv.live.staysAwake = {
            taken += 1
            return { ended += 1 }
        }
        try await tune(tv)
        try await tune(tv, for: .avPlayer)
        #expect(taken == 1 && ended == 0, "one hold, and AVPlayer goes on with it")
        tv.live.opened()
        tv.live.landed()
        #expect(ended == 1)

        tv.gate.hold { $0.url!.path == "/LiveStreams/Close" }
        tv.live.letGo(after: nil)
        #expect(taken == 2 && ended == 1)
        await tv.gate.untilHeld()
        // What the old engine still says ends nothing.
        tv.live.landed()
        #expect(ended == 1)
        tv.gate.open()
        await waitUntil { ended == 2 }
        #expect(taken == 2)
    }

    @Test func holdsUntilItIsClosed() async throws {
        let tv = television()
        var changes: [Bool] = []
        tv.live.onHolds = { [live = tv.live] in changes.append(live.holds) }
        #expect(!tv.live.holds)
        tv.gate.hold(Fixture.isPlaybackInfo)
        let opening = Task { try await tune(tv) }
        await tv.gate.untilHeld()
        #expect(tv.live.holds, "from its start: the server opens it, whatever becomes of the answer")
        tv.gate.open()
        _ = try await opening.value
        tv.live.opened()

        tv.gate.hold { $0.url!.path == "/LiveStreams/Close" }
        let closing = tv.live.letGo(after: nil)
        await tv.gate.untilHeld()
        #expect(tv.live.holds, "the socket has to outlive the Close")
        tv.gate.open()
        await closing.value
        #expect(!tv.live.holds && tv.closes == 1 && changes == [true, false])
        // `leaveChannel` and then `stop`.
        await tv.live.letGo(after: nil).value
        #expect(!tv.live.holds && tv.closes == 1)

        // Opened again before the Close was answered, it isn't given up.
        try await tune(tv)
        let first = tv.live.letGo(after: nil)
        let again = Task { try await tune(tv) }
        await first.value
        _ = try await again.value
        #expect(tv.live.holds && tv.closes == 2)
        await tv.live.letGo(after: nil).value
        #expect(!tv.live.holds)
    }

    /// It takes a converter apart before it answers Stopped, and only then is the channel off this device's session: a
    /// socket that ended in between counted one viewer too many out, and somebody else lost the picture.
    @Test func holdsUntilStoppedIsAnswered() async throws {
        let tv = television()
        try await playing(tv)
        let (answer, answered) = AsyncStream.makeStream(of: Void.self)
        tv.live.letGo(after: Task { for await _ in answer {} })
        // `leaveChannel` and then `stop`, which has no last report of its own.
        let again = tv.live.letGo(after: nil)
        await waitUntil { tv.closes == 1 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(tv.live.holds)
        answered.finish()
        await again.value
        #expect(!tv.live.holds && tv.closes == 1)
    }

    /// The server may stand behind somebody else's channel without a signal, which takes it minutes.
    @Test func aCloseWithoutAnAnswerHoldsForHalfAMinute() async throws {
        let tv = television()
        var ended = 0
        tv.live.staysAwake = { { ended += 1 } }
        try await playing(tv)
        #expect(ended == 1)
        tv.gate.hold { $0.url!.path == "/LiveStreams/Close" }
        // The deadline's was the first.
        let closing = tv.live.letGo(after: nil)
        await tv.gate.untilHeld()
        await clock.untilSleeping(2)
        clock.advance(.seconds(29))
        try await Task.sleep(for: .milliseconds(20))
        #expect(tv.live.holds && ended == 1)
        clock.advance(.seconds(1))
        await closing.value
        #expect(!tv.live.holds && ended == 2)
        tv.gate.open()
        await waitUntil { tv.closes == 1 }
    }

    /// LIVE stood beside the spinner of a channel that opened, and over the still picture of one that had dropped.
    @Test func liveOnlyWithAPicture() async throws {
        let tv = television()
        try await tune(tv)
        tv.live.opened()
        #expect(!tv.live.isShown)
        tv.live.landed()
        #expect(tv.live.isShown)
        try await tune(tv)
        #expect(tv.live.isShown, "another quality is asked for: the old picture plays on")
        tv.live.opened()
        #expect(!tv.live.isShown)
        tv.live.landed()
        tv.live.letGo(after: nil)
        tv.live.landed()
        #expect(!tv.live.isShown)
    }

    @Test func spokenWordForWord() async throws {
        let tv = television()
        #expect(tv.live.spoken(at: clock.date) == "Harbour News", "it opens")
        tv.live.landed()
        #expect(tv.live.spoken(at: clock.date) == "Live")
        let times = "\(LiveWords.time(clock.date)) to \(LiveWords.time(clock.date + 3_600))"
        try await playing(tv)
        #expect(tv.live.spoken(at: clock.date + 48 * 60) == "News at Eight, \(times), 12 minutes left, live")
        tv.live.playing(false)
        clock.advance(.seconds(11))
        _ = tv.live.beat()
        #expect(
            tv.live.spoken(at: clock.date + 48 * 60) == "News at Eight, \(times), 12 minutes left, behind live",
            "the minute under way counts")
        tv.live.opened()
        #expect(tv.live.spoken(at: clock.date + 48 * 60) == "News at Eight, \(times), 12 minutes left")
        let bare = television(guide: { [] }).live
        bare.playing(false)
        clock.advance(.seconds(11))
        _ = bare.beat()
        #expect(bare.spoken(at: clock.date) == "Behind live")
    }

    @Test func aCopyForThePlayers() {
        let item = BaseItem(id: "c1", name: "Harbour News", serverID: "s", type: .channel)
        let copy = PlayableCopy.channel(ItemCopy(serverID: "s1", item: item), serverName: "Open Films")
        #expect(copy.serverID == "s1" && copy.serverName == "Open Films" && copy.itemID == "c1")
        #expect(PlayerPolicy.sourceID(copy) == "c1" && copy.source.runTimeTicks == nil)
    }

    @Test func theSentences() {
        #expect(
            PlaybackFailure.channel("Harbour News", server: "Open Films")
                == "Harbour News has no signal, or Open Films has no free tuner.")
        #expect(PlaybackFailure.channel(nil, server: "Open Films") == "No signal, or no free tuner on Open Films.")
    }
}
