import Foundation
import KinofinTestSupport
import Synchronization
import Testing

@testable import KinofinKit

private let home = URL(string: "https://jellyfin.example.com")!

private func client(
    _ transport: any HTTPTransport, at url: URL = home, isThere: @escaping @Sendable () async -> Bool = { true }
) -> JellyfinClient {
    JellyfinClient(
        baseURL: url, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T", userID: "u1",
        transport: transport, isThere: isThere)
}

private func body(_ request: URLRequest) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:]
}

/// "open c1", "ask c1" (about the one held), "close live-c1", "who".
private func word(_ request: URLRequest) -> String {
    let url = request.url!
    if Fixture.isPlaybackInfo(request) {
        return (body(request)["AutoOpenLiveStream"] as? Bool == true ? "open " : "ask ") + url.pathComponents[2]
    }
    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    return url.path == "/LiveStreams/Close" ? "close " + (query.first?.value ?? "") : "who"
}

/// A server with live TV, which gives a channel the same ID each time. `answer` goes before what it says by itself.
private func television(
    _ answer: @escaping @Sendable (_ word: String) throws -> (Int, Data)? = { _ in nil }
) -> FakeTransport {
    FakeTransport { request in
        let word = word(request)
        if let answer = try answer(word) { return answer }
        if word == "who" { return (200, Fixture.data("public-info.json")) }
        if word.hasPrefix("close") { return (204, Data()) }
        let source = MediaSource(id: "m1", container: "ts", liveStreamID: "live-" + word.split(separator: " ")[1])
        let json = try JSONEncoder().encode(source)
        return (200, Data(#"{"PlaySessionId":"p","MediaSources":["#.utf8) + json + Data("]}".utf8))
    }
}

/// Holds each request for as long as `wait` says.
private struct SlowTransport: HTTPTransport {
    let inner: FakeTransport
    let wait: @Sendable (String) async -> Duration

    init(_ inner: FakeTransport, wait: @escaping @Sendable (String) async -> Duration) {
        self.inner = inner
        self.wait = wait
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do { try await Task.sleep(for: await wait(word(request))) } catch { throw JellyfinError.unreachable }
        return try await inner.send(request)
    }
}

/// How often it was asked.
private final class Count: Sendable {
    private let value = Mutex(0)
    var last: Int { value.withLock { $0 } }
    func next() -> Int {
        value.withLock {
            $0 += 1
            return $0
        }
    }
}

extension FakeTransport {
    fileprivate var words: [String] { requests.map(word) }
    fileprivate func count(_ start: String) -> Int { words.count { $0.hasPrefix(start) } }
}

@MainActor @Suite struct ChannelTunerTests {
    /// What is owed is shared by server, so each test has one of its own.
    private let serverID = UUID().uuidString

    private func tuner(
        _ transport: any HTTPTransport, _ channelID: String = "c1", at url: URL = home,
        patience: Duration = .seconds(30), courtesy: Duration = .seconds(5)
    ) -> ChannelTuner {
        ChannelTuner(
            client: client(transport, at: url), serverID: serverID, channelID: channelID, patience: patience,
            courtesy: courtesy)
    }

    /// `tune` in a task, which has come to its first wait.
    private func tuning(_ tuner: ChannelTuner) async -> Task<Void, any Error> {
        var hasStarted = false
        let task = Task {
            hasStarted = true
            _ = try await tuner.tune(for: .mpv, baseURL: home)
        }
        await waitUntil { hasStarted }
        return task
    }

    private func query(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }) { first, _ in first }
    }

    // MARK: The answer

    @Test(arguments: ["h264-aac", "h264-ac3", "mpeg2-576i", "hevc", "no-copy"], [true, false])
    func aCopyPlaysAsItIs(name: String, isAllowed: Bool) async throws {
        let recorded = String(decoding: Fixture.data("livetv-playbackinfo-\(name)-mpv.json"), as: UTF8.self)
        // Wrong once a tuner has a limit.
        let said = try NSMutableDictionary(
            dictionary: #require(JSONSerialization.jsonObject(with: Data(recorded.utf8)) as? [String: Any]))
        var sources = try #require(said["MediaSources"] as? [[String: Any]])
        sources[0]["SupportsDirectPlay"] = isAllowed
        said["MediaSources"] = sources
        let answer = try JSONSerialization.data(withJSONObject: said)
        let transport = television { $0.hasPrefix("open") ? (200, answer) : nil }
        let tuner = tuner(transport)
        let stream = try await tuner.tune(for: .mpv, baseURL: home)
        let id = try #require(sources[0]["LiveStreamId"] as? String)
        #expect(stream.decision.method == .directPlay && stream.decision.url.path == "/Videos/c1/stream")
        #expect(
            query(stream.decision.url) == [
                "static": "true", "mediaSourceId": try #require(stream.source.id), "ApiKey": "T", "liveStreamId": id,
            ])
        #expect(tuner.liveStreamID == id && transport.words == ["open c1"])
        #expect(body(transport.requests[0])["EnableDirectPlay"] as? Bool == true)
    }

    @Test func aPlaylistIsConverted() async throws {
        let transport = television {
            $0.hasPrefix("open") ? (200, Fixture.data("livetv-playbackinfo-hls-live-ts.json")) : nil
        }
        let tuner = tuner(transport)
        let stream = try await tuner.tune(for: .mpv, baseURL: home)
        #expect(stream.decision.url.path.hasSuffix("/master.m3u8") && stream.decision.method != .directPlay)
        let query = query(stream.decision.url)
        #expect(query["PlaySessionId"] == stream.info.playSessionID && query["LiveStreamId"] == tuner.liveStreamID)
        #expect(query["ApiKey"] == "token" && tuner.liveStreamID != nil && !stream.source.supportsDirectPlay)
        #expect(transport.words == ["open c1"])
    }

    /// 10.11 has no address while it allows the playlist as it is, 12.4 one that isn't a playlist's when asked with
    /// films' profile.
    @Test(arguments: ["livetv-10-", "livetv-"]) func aPlaylistOnTheOlderServer(_ version: String) async throws {
        let transport = television {
            if $0.hasPrefix("open") { return (200, Fixture.data("\(version)playbackinfo-hls-mpv.json")) }
            return $0.hasPrefix("ask") ? (200, Fixture.data("\(version)playbackinfo-hls-live-ts.json")) : nil
        }
        let tuner = tuner(transport)
        let stream = try await tuner.tune(for: .mpv, baseURL: home)
        #expect(stream.decision.url.path.hasSuffix("/master.m3u8"))
        #expect(query(stream.decision.url)["PlaySessionId"] == stream.info.playSessionID)
        let id = try #require(tuner.liveStreamID)
        let second = body(transport.requests[1])
        #expect(second["LiveStreamId"] as? String == id && second["EnableDirectPlay"] as? Bool == false)
        await tuner.letGo().value
        #expect(transport.words == ["open c1", "ask c1", "close \(id)"])
    }

    @Test(arguments: [(Engine.mpv, false, 4_000_000 as Int?), (.avPlayer, true, nil), (.avPlayer, false, nil)])
    func aLimitAndAirPlayConvert(engine: Engine, airPlay: Bool, limit: Int?) async throws {
        let transport = television {
            $0.hasPrefix("open") ? (200, Fixture.data("livetv-playbackinfo-h264-aac-live-ts.json")) : nil
        }
        let stream = try await tuner(transport).tune(for: engine, airPlay: airPlay, limit: limit, baseURL: home)
        #expect(stream.decision.url.path.hasSuffix("/master.m3u8") && transport.words == ["open c1"])
        let sent = body(transport.requests[0])
        #expect(sent["EnableDirectPlay"] as? Bool == false)
        let profile = sent["DeviceProfile"] as? [String: Any]
        if let limit { #expect(profile?["MaxStreamingBitrate"] as? Int == limit) }
        let conversion = (profile?["TranscodingProfiles"] as? [[String: Any]])?.first
        #expect((conversion?["AudioCodec"] as? String == "aac") == airPlay)
    }

    @Test func whoMayNotConvertGetsTheCopy() async throws {
        let copy = television()
        let first = tuner(copy)
        #expect(try await first.tune(for: .mpv, limit: 4_000_000, baseURL: home).decision.method == .directPlay)
        await #expect(throws: JellyfinError.server(status: 500), "AVPlayer can't open a transport stream") {
            try await first.tune(for: .avPlayer, baseURL: home)
        }
        let playlist = television {
            $0.hasPrefix("close") ? nil : (200, Fixture.data("livetv-10-playbackinfo-hls-mpv.json"))
        }
        let second = tuner(playlist, "c2")
        await #expect(throws: JellyfinError.server(status: 500)) { try await second.tune(for: .mpv, baseURL: home) }
        #expect(second.liveStreamID != nil, "still open on the server")
        await second.letGo().value
        #expect(playlist.count("open") == 1 && playlist.count("close") == 1)
    }

    // MARK: Asking again

    @Test func askedAgainByItsID() async throws {
        let transport = television()
        let tuner = tuner(transport)
        _ = try await tuner.tune(for: .mpv, baseURL: home)
        let again = try await tuner.tune(for: .mpv, baseURL: home)
        #expect(query(again.decision.url)["liveStreamId"] == "live-c1")
        await tuner.letGo().value
        await tuner.letGo().value
        #expect(transport.words == ["open c1", "ask c1", "close live-c1"] && tuner.liveStreamID == nil)
    }

    @Test(arguments: [500, 404]) func forgottenIsOpenedAfresh(_ status: Int) async throws {
        let transport = television { $0.hasPrefix("ask") ? (status, Data()) : nil }
        let tuner = tuner(transport)
        _ = try await tuner.tune(for: .mpv, baseURL: home)
        _ = try await tuner.tune(for: .mpv, baseURL: home)
        #expect(tuner.liveStreamID == "live-c1")
        await tuner.letGo().value
        #expect(transport.words == ["open c1", "ask c1", "close live-c1", "open c1", "close live-c1"])
    }

    @Test func anotherErrorKeepsTheChannel() async throws {
        let transport = television { $0.hasPrefix("ask") ? (503, Data()) : nil }
        let tuner = tuner(transport)
        _ = try await tuner.tune(for: .mpv, baseURL: home)
        await #expect(throws: JellyfinError.server(status: 503)) { try await tuner.tune(for: .mpv, baseURL: home) }
        #expect(tuner.liveStreamID == "live-c1" && transport.words == ["open c1", "ask c1"])
    }

    @Test func callerGoneTheOpeningLives() async throws {
        let transport = television()
        let gate = GatedTransport(transport)
        gate.hold(Fixture.isPlaybackInfo)
        let tuner = tuner(gate)
        let caller = await tuning(tuner)
        await gate.untilHeld()
        caller.cancel()
        gate.open()
        await #expect(throws: CancellationError.self) { try await caller.value }
        #expect(tuner.liveStreamID == "live-c1")
        await tuner.letGo().value
        #expect(transport.words == ["open c1", "close live-c1"])
    }

    @Test func twoAsksAreOneOpening() async throws {
        let transport = television()
        let gate = GatedTransport(transport)
        gate.hold(Fixture.isPlaybackInfo)
        let tuner = tuner(gate)
        let first = await tuning(tuner)
        await gate.untilHeld()
        let second = await tuning(tuner)
        gate.open()
        try await first.value
        try await second.value
        await tuner.letGo().value
        #expect(transport.words == ["open c1", "ask c1", "close live-c1"])
    }

    /// The first call's question hangs, and it gives up long after the second had its answer. Or it is told late that the
    /// server has forgotten what the second has opened again: with the same ID.
    @Test func anOlderCallTakesNothingAway() async throws {
        let transport = television()
        let asks = Count()
        let slow = SlowTransport(transport) {
            $0.hasPrefix("ask") && asks.next() == 1 ? .seconds(60) : .zero
        }
        let first = tuner(slow, patience: .seconds(1))
        _ = try await first.tune(for: .mpv, baseURL: home)
        let hung = await tuning(first)
        await waitUntil { asks.last == 1 }
        _ = try await first.tune(for: .mpv, baseURL: home)
        await #expect(throws: JellyfinError.server(status: 504)) { try await hung.value }
        #expect(first.liveStreamID == "live-c1" && transport.words == ["open c1", "ask c1", "who"])

        // Opened again by the time the late answer comes, and still on its way.
        for reopening in [Duration.zero, .milliseconds(150)] {
            let asks = Count()
            let opens = Count()
            let answers = Count()
            let restarted = television { $0.hasPrefix("ask") && answers.next() <= 2 ? (500, Data()) : nil }
            let slow = SlowTransport(restarted) {
                if $0.hasPrefix("ask") { return asks.next() == 1 ? .milliseconds(60) : .zero }
                return $0.hasPrefix("open") && opens.next() == 2 ? reopening : .zero
            }
            let second = tuner(slow, "c2")
            _ = try await second.tune(for: .mpv, baseURL: home)
            let late = await tuning(second)
            await waitUntil { asks.last == 1 }
            _ = try await second.tune(for: .mpv, baseURL: home)
            try await late.value
            #expect(restarted.count("open") == 2 && restarted.count("close") == 1, "\(restarted.words)")
            #expect(second.liveStreamID == "live-c2")
            await second.letGo().value
        }
    }

    /// What it says is about the opening the server has forgotten: the next one has the same ID and another session.
    @Test func aLateAnswerIsntTheNextOpenings() async throws {
        let (asks, answers) = (Count(), Count())
        let transport = television { word in
            guard word.hasPrefix("ask") else { return nil }
            let answer = answers.next()
            if answer == 1 { return (500, Data()) }
            let source = try JSONEncoder().encode(MediaSource(id: "m1", container: "ts", liveStreamID: "live-c1"))
            let session = answer == 2 ? "forgotten" : "opened again"
            return (200, Data(#"{"PlaySessionId":"\#(session)","MediaSources":["#.utf8) + source + Data("]}".utf8))
        }
        let slow = SlowTransport(transport) { $0.hasPrefix("ask") && asks.next() == 1 ? .milliseconds(100) : .zero }
        let channel = tuner(slow)
        _ = try await channel.tune(for: .mpv, baseURL: home)
        let late = Task { try await channel.tune(for: .mpv, baseURL: home).info.playSessionID }
        await waitUntil { asks.last == 1 }
        _ = try await channel.tune(for: .mpv, baseURL: home)
        #expect(try await late.value == "opened again")
        #expect(transport.count("open") == 2 && transport.count("close") == 1)
        await channel.letGo().value
    }

    /// The server counts from nothing again: what was lost before has nothing to be closed.
    @Test func forgottenIsWhatWasLostToo() async throws {
        let (opens, asks) = (Count(), Count())
        let transport = television { word in
            if word.hasPrefix("open"), opens.next() == 2 { throw JellyfinError.unreachable }
            return word.hasPrefix("ask") && asks.next() == 1 ? (500, Data()) : nil
        }
        let (first, second) = (tuner(transport), tuner(transport))
        _ = try await first.tune(for: .mpv, baseURL: home)
        await #expect(throws: JellyfinError.unreachable) { try await second.tune(for: .mpv, baseURL: home) }
        _ = try await first.tune(for: .mpv, baseURL: home)
        await first.letGo().value
        let end = ["ask c1", "close live-c1", "open c1", "close live-c1"]
        #expect(transport.words == ["open c1", "open c1"] + end)
    }

    /// It says the same of a single channel, one that it closed by itself: what another one lost it may still hold.
    @Test func anotherChannelsLossIsStillOwed() async throws {
        let (opens, asks) = (Count(), Count())
        let transport = television { word in
            if word == "open c2", opens.next() == 1 { throw JellyfinError.unreachable }
            return word.hasPrefix("ask") && asks.next() == 1 ? (500, Data()) : nil
        }
        let (first, other) = (tuner(transport), tuner(transport, "c2"))
        _ = try await first.tune(for: .mpv, baseURL: home)
        await #expect(throws: JellyfinError.unreachable) { try await other.tune(for: .mpv, baseURL: home) }
        _ = try await first.tune(for: .mpv, baseURL: home)
        await first.letGo().value
        _ = try await other.tune(for: .mpv, baseURL: home)
        await other.letGo().value
        #expect(transport.count("ask c1") == 1 && transport.count("close live-c2") == 2)
    }

    // MARK: Let go meanwhile

    @Test func leftWhileItOpens() async throws {
        let transport = television()
        let gate = GatedTransport(transport)
        gate.hold(Fixture.isPlaybackInfo)
        let tuner = tuner(gate)
        let caller = await tuning(tuner)
        await gate.untilHeld()
        let closed = tuner.letGo()
        gate.open()
        await #expect(throws: CancellationError.self) { try await caller.value }
        await closed.value
        #expect(transport.words == ["open c1", "close live-c1"] && tuner.liveStreamID == nil)
    }

    /// Where the server keeps no copy, the Close for the first opening would shut the second: both have the same ID.
    @Test func wantedAgainTheOpeningIsTakenOver() async throws {
        let transport = television()
        let gate = GatedTransport(transport)
        gate.hold(Fixture.isPlaybackInfo)
        let first = tuner(gate, courtesy: .milliseconds(20))
        let gone = await tuning(first)
        await gate.untilHeld()
        let closed = first.letGo()
        let second = tuner(gate, courtesy: .milliseconds(20))
        let caller = await tuning(second)
        try await Task.sleep(for: .milliseconds(80))
        gate.open()
        await #expect(throws: CancellationError.self) { try await gone.value }
        try await caller.value
        await closed.value
        #expect(transport.words == ["open c1", "ask c1"] && second.liveStreamID == "live-c1")
        await second.letGo().value
        #expect(transport.words == ["open c1", "ask c1", "close live-c1"])
    }

    @Test func leftWhileItWaitsForAClose() async throws {
        let transport = television()
        let gate = GatedTransport(transport)
        let first = tuner(gate)
        _ = try await first.tune(for: .mpv, baseURL: home)
        gate.hold { word($0).hasPrefix("close") }
        first.letGo()
        await gate.untilHeld()
        let second = tuner(gate, "c2")
        let caller = await tuning(second)
        await second.letGo().value
        gate.open()
        await #expect(throws: CancellationError.self) { try await caller.value }
        #expect(transport.words == ["open c1", "close live-c1"])
    }

    /// Between a refusal and the second try, and between a playlist's two questions.
    @Test func leftBetweenTheTwoAsks() async throws {
        let refusing = television { $0.hasPrefix("open") ? (500, Data()) : nil }
        let first = tuner(refusing, courtesy: .seconds(1.5))
        let refused = await tuning(first)
        await waitUntil { !refusing.words.isEmpty }
        try await Task.sleep(for: .milliseconds(50))
        await first.letGo().value
        await #expect(throws: CancellationError.self) { try await refused.value }
        #expect(refusing.words == ["open c1"])

        let transport = television {
            $0.hasPrefix("open") ? (200, Fixture.data("livetv-10-playbackinfo-hls-mpv.json")) : nil
        }
        let gate = GatedTransport(transport)
        gate.hold { word($0).hasPrefix("ask") }
        let second = tuner(gate, "c2")
        let caller = await tuning(second)
        await gate.untilHeld()
        await second.letGo().value
        gate.open()
        await #expect(throws: CancellationError.self) { try await caller.value }
        #expect(transport.count("open") == 1 && transport.count("close") == 1)
    }

    @Test func leftWhileTheHeldOneIsAsked() async throws {
        // What it says to an ID that was closed meanwhile.
        let transport = television { $0.hasPrefix("ask") ? (500, Data()) : nil }
        let gate = GatedTransport(transport)
        let tuner = tuner(gate)
        _ = try await tuner.tune(for: .mpv, baseURL: home)
        gate.hold { word($0).hasPrefix("ask") }
        let caller = await tuning(tuner)
        await gate.untilHeld()
        await tuner.letGo().value
        gate.open()
        await #expect(throws: CancellationError.self) { try await caller.value }
        #expect(transport.words == ["open c1", "close live-c1", "ask c1"])
    }

    @Test func fiveChannelsInThreeSeconds() async throws {
        let transport = television()
        let slow = SlowTransport(transport) { $0.hasPrefix("open") ? .milliseconds(30) : .milliseconds(5) }
        var closings: [Task<Void, Never>] = []
        var before: ChannelTuner?
        var last: Task<Void, any Error>?
        for channel in 1...5 {
            if let before { closings.append(before.letGo()) }
            let tuner = tuner(slow, "c\(channel)")
            last = await tuning(tuner)
            before = tuner
            try await Task.sleep(for: .milliseconds(channel * 8))
        }
        try await last?.value
        for closing in closings { await closing.value }
        #expect(before?.liveStreamID == "live-c5" && transport.words.last { $0.hasSuffix("c5") } == "open c5")
        #expect(transport.count("open") == transport.count("close") + 1)
    }

    /// Two players on three channels: asked, called off and let go at any moment, while the server refuses some openings,
    /// and some requests and some answers are lost. In the end nobody is counted in, and nobody was ever counted out twice.
    @Test(arguments: 1...6) func whateverComesEveryOpeningIsClosed(_ seed: UInt64) async throws {
        let count = Count()
        let isCalm = Mutex(false)
        let viewers = Mutex<[String: Int]>([:])
        let transport = television { word in
            let isBad = isCalm.withLock { !$0 } && count.next() % 5 == 0
            let id = String(word.split(separator: " ").last ?? "").replacing("live-", with: "")
            if word.hasPrefix("close") {
                if isBad, count.next() % 2 == 0 { throw NotSent() }
                viewers.withLock { $0[id, default: 0] -= 1 }
                if viewers.withLock({ $0[id] ?? 0 }) < 0 { Issue.record("closed once too often") }
                if isBad { throw JellyfinError.unreachable }
            } else if word.hasPrefix("open") {
                let kind = isBad ? count.next() % 4 : 0
                if kind == 1 { return (500, Data()) }
                if kind == 2 { throw NotSent() }
                viewers.withLock { $0[id, default: 0] += 1 }
                if isBad { throw JellyfinError.unreachable }
            } else if viewers.withLock({ $0[id] ?? 0 }) < 1 {
                return (500, Data())
            }
            return nil
        }
        let slow = SlowTransport(transport) { .milliseconds($0.hasPrefix("open") ? 45 : 2) }
        var state = seed
        func random(_ limit: UInt64) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % limit)
        }
        func anyone() -> ChannelTuner { tuner(slow, "c\(random(3))", courtesy: .milliseconds(200)) }
        var tuners = [anyone(), anyone()]
        var callers: [Task<Void, any Error>] = []
        var closings: [Task<Void, Never>] = []
        for _ in 0..<30 {
            let place = random(2)
            switch random(6) {
            case 0, 1, 2: callers.append(await tuning(tuners[place]))
            case 3: closings.append(tuners[place].letGo())
            case 4: callers.last?.cancel()
            default:
                closings.append(tuners[place].letGo())
                tuners[place] = anyone()
            }
            try await Task.sleep(for: .milliseconds(random(4) * 12))
        }
        isCalm.withLock { $0 = true }
        closings += tuners.map { $0.letGo() }
        for caller in callers { _ = await caller.result }
        for closing in closings { await closing.value }
        // An opening whose answer was lost is closed with the channel's next one.
        for channel in 0..<3 {
            let tuner = tuner(slow, "c\(channel)", courtesy: .milliseconds(200))
            _ = try await tuner.tune(for: .mpv, baseURL: home)
            await tuner.letGo().value
        }
        #expect(viewers.withLock { $0.values.allSatisfy { $0 == 0 } }, "\(transport.words)")
        #expect(transport.count("open") > 3)
    }

    // MARK: Closing

    @Test func theNextOpeningWaitsForTheClose() async throws {
        let transport = television()
        let gate = GatedTransport(transport)
        let first = tuner(gate)
        _ = try await first.tune(for: .mpv, baseURL: home)
        gate.hold { word($0).hasPrefix("close") }
        first.letGo()
        await gate.untilHeld()
        let next = await tuning(tuner(gate, "c2"))
        try await Task.sleep(for: .milliseconds(30))
        #expect(transport.words == ["open c1"])
        gate.open()
        try await next.value
        #expect(transport.words == ["open c1", "close live-c1", "open c2"])
    }

    /// It waits at the server behind somebody's silent channel, and counts whether or not its sender still waits: sent a
    /// second time, it takes the channel from another viewer.
    @Test func aCloseThatHangsHoldsNobodyUp() async throws {
        let transport = television()
        let gate = GatedTransport(transport)
        let tuners = ["c1", "c2", "c3"].map { tuner(gate, $0, courtesy: .milliseconds(100)) }
        for tuner in tuners.prefix(2) { _ = try await tuner.tune(for: .mpv, baseURL: home) }
        gate.hold { word($0) == "close live-c1" }
        let hung = tuners[0].letGo()
        await gate.untilHeld()
        await tuners[1].letGo().value
        #expect(transport.words == ["open c1", "open c2", "close live-c2"])
        _ = try await tuners[2].tune(for: .mpv, baseURL: home)
        #expect(transport.words.last == "open c3" && gate.held == 1)
        gate.open()
        await hung.value
        #expect(transport.count("close live-c1") == 1)
    }

    /// The server may have it, and whether it does nobody can say.
    @Test func aCloseWithoutAnAnswerIsntSentAgain() async throws {
        let transport = television {
            if $0.hasPrefix("close") { throw JellyfinError.unreachable }
            return nil
        }
        let first = tuner(transport, courtesy: .milliseconds(20))
        _ = try await first.tune(for: .mpv, baseURL: home)
        await first.letGo().value
        _ = try await tuner(transport, "c2").tune(for: .mpv, baseURL: home)
        #expect(transport.words == ["open c1", "close live-c1", "open c2"])
    }

    /// One left before its answer, which takes long, doesn't keep the next channel's Close from its turn.
    @Test func aCloseDoesntWaitForAnOpening() async throws {
        let transport = television()
        let gate = GatedTransport(transport)
        gate.hold { word($0) == "open c1" }
        let tuners = ["c1", "c2", "c3"].map { tuner(gate, $0, courtesy: .milliseconds(100)) }
        let gone = await tuning(tuners[0])
        await gate.untilHeld()
        let late = tuners[0].letGo()
        _ = try await tuners[1].tune(for: .mpv, baseURL: home)
        let endless = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
        tuners[1].letGo(after: endless)
        _ = try await tuners[2].tune(for: .mpv, baseURL: home)
        #expect(transport.words == ["open c2", "close live-c2", "open c3"])
        endless.cancel()
        gate.open()
        await late.value
        await #expect(throws: CancellationError.self) { try await gone.value }
        #expect(transport.words.suffix(2) == ["open c1", "close live-c1"])
    }

    @Test func aCertificateIsSpokenOf() async throws {
        let transport = television {
            if $0.hasPrefix("close") { throw JellyfinError.untrustedCertificate }
            return nil
        }
        let first = tuner(transport)
        _ = try await first.tune(for: .mpv, baseURL: home)
        first.letGo()
        await #expect(throws: JellyfinError.untrustedCertificate) {
            try await tuner(transport, "c2").tune(for: .mpv, baseURL: home)
        }
        #expect(transport.count("open") == 1)
    }

    /// Found elsewhere, the server gets there what is still to come.
    @Test func theNewAddressGetsTheRest() async throws {
        let there = URL(string: "https://jellyfin.example.net")!
        let closes = Count()
        let transport = television { word in
            if word.hasPrefix("close"), closes.next() == 1 { throw NotSent() }
            return nil
        }
        let gate = GatedTransport(transport)
        let first = tuner(gate, courtesy: .milliseconds(200))
        _ = try await first.tune(for: .mpv, baseURL: home)
        let closed = first.letGo()
        await waitUntil { transport.count("close") == 1 }
        first.client = client(gate, at: there)
        await closed.value

        gate.hold(Fixture.isPlaybackInfo)
        let second = tuner(gate, "c2")
        let gone = await tuning(second)
        await gate.untilHeld()
        second.client = client(gate, at: there)
        let late = second.letGo()
        gate.open()
        await late.value
        await #expect(throws: CancellationError.self) { try await gone.value }
        #expect(
            transport.words == ["open c1", "close live-c1", "close live-c1", "open c2", "close live-c2"])
        let hosts = transport.requests.map { $0.url?.host() == there.host() }
        #expect(hosts == [false, false, true, false, true])
    }

    @Test func aCloseThatDidntArriveIsSentBeforeTheNextOpening() async throws {
        let isDown = Mutex(true)
        let transport = television { word in
            if word.hasPrefix("close"), isDown.withLock({ $0 }) { throw NotSent() }
            return nil
        }
        let first = tuner(transport)
        _ = try await first.tune(for: .mpv, baseURL: home)
        first.letGo()
        await waitUntil { transport.count("close") == 1 }
        let there = URL(string: "https://jellyfin.example.net")!
        let second = tuner(transport, "c2", at: there)
        await #expect(throws: JellyfinError.unreachable) { try await second.tune(for: .mpv, baseURL: there) }
        #expect(transport.count("open") == 1)
        isDown.withLock { $0 = false }
        _ = try await second.tune(for: .mpv, baseURL: there)
        #expect(transport.words.suffix(3) == ["close live-c1", "close live-c1", "open c2"])
        #expect(transport.requests.suffix(3).allSatisfy { $0.url?.host() == there.host() })
        await second.letGo().value
        #expect(transport.words.suffix(2) == ["open c2", "close live-c2"], "nothing is owed anymore")
    }

    /// Three times more by itself, then with the next channel.
    @Test func aCloseIsSentAgain() async throws {
        let closes = Count()
        let transport = television { word in
            if word.hasPrefix("close"), closes.next() <= 6 { throw NotSent() }
            return nil
        }
        let tuner = tuner(transport, courtesy: .milliseconds(20))
        _ = try await tuner.tune(for: .mpv, baseURL: home)
        await tuner.letGo().value
        #expect(transport.count("close") == 4)
        await #expect(throws: JellyfinError.unreachable) { try await tuner.tune(for: .mpv, baseURL: home) }
        await #expect(throws: JellyfinError.unreachable) { try await tuner.tune(for: .mpv, baseURL: home) }
        _ = try await tuner.tune(for: .mpv, baseURL: home)
        #expect(transport.count("close") == 7 && transport.count("open") == 2)
        await tuner.letGo().value
        #expect(transport.count("close") == 8)
    }

    /// The answer was lost, a proxy waited no longer, or it can't be read: the server has opened it all the same.
    @Test(arguments: [nil, 504, 524, 200]) func anOpeningWithoutAnAnswerIsClosedToo(status: Int?) async throws {
        let opens = Count()
        let transport = television { word in
            guard word.hasPrefix("open"), opens.next() == 1 else { return nil }
            guard let status else { throw JellyfinError.unreachable }
            return (status, Data("{}".utf8))
        }
        let first = tuner(transport)
        let error = status.map { $0 == 200 ? JellyfinError.decoding : .server(status: $0) } ?? .unreachable
        await #expect(throws: error) { try await first.tune(for: .mpv, baseURL: home) }
        await first.letGo().value
        #expect(transport.count("close") == 0, "its ID isn't known")
        let second = tuner(transport)
        _ = try await second.tune(for: .mpv, baseURL: home)
        await second.letGo().value
        #expect(transport.words == ["open c1", "open c1", "close live-c1", "close live-c1"])
    }

    /// A server that is off or starting: however often it is asked, and however long that takes, nothing was opened.
    @Test(arguments: [nil, 502, 503]) func anOpeningThatNeverArrivedIsntClosed(status: Int?) async throws {
        let opens = Count()
        let transport = television { word in
            guard word.hasPrefix("open"), opens.next() <= 4 else { return nil }
            guard let status else { throw NotSent() }
            return (status, Data())
        }
        let slow = SlowTransport(transport) { $0.hasPrefix("open") ? .milliseconds(30) : .zero }
        let tuner = tuner(slow, courtesy: .milliseconds(50))
        for _ in 0..<4 {
            await #expect(throws: status.map { JellyfinError.server(status: $0) } ?? .unreachable) {
                try await tuner.tune(for: .mpv, baseURL: home)
            }
        }
        _ = try await tuner.tune(for: .mpv, baseURL: home)
        await tuner.letGo().value
        #expect(transport.count("open") == 5 && transport.count("close") == 1)
    }

    /// Plain http, where nobody has said yet that they are the server: the client holds the request back.
    @Test func anOpeningHeldBackIsntClosed() async throws {
        let isThere = Mutex(false)
        let transport = television()
        let held = client(transport) {
            try? await Task.sleep(for: .milliseconds(30))
            return isThere.withLock { $0 }
        }
        let tuner = ChannelTuner(
            client: held, serverID: serverID, channelID: "c1", courtesy: .milliseconds(50))
        for _ in 0..<2 {
            await #expect(throws: JellyfinError.unreachable) { try await tuner.tune(for: .mpv, baseURL: home) }
        }
        isThere.withLock { $0 = true }
        _ = try await tuner.tune(for: .mpv, baseURL: home)
        await tuner.letGo().value
        #expect(transport.words == ["open c1", "close live-c1"])
    }

    @Test(arguments: [true, false]) func noAnswerInTime(isThere: Bool) async throws {
        let transport = television { word in
            if word == "who", !isThere { throw JellyfinError.unreachable }
            return nil
        }
        let (stream, answer) = AsyncStream<Void>.makeStream()
        let slow = SlowTransport(transport) { word in
            if word.hasPrefix("open") { for await _ in stream {} }
            return .zero
        }
        let tuner = tuner(slow, patience: .milliseconds(50))
        await #expect(throws: isThere ? JellyfinError.server(status: 504) : .unreachable) {
            try await tuner.tune(for: .mpv, baseURL: home)
        }
        #expect(transport.words == ["who"] && tuner.liveStreamID == nil)
        answer.finish()
        await tuner.letGo().value
        #expect(transport.words == ["who", "open c1", "close live-c1"], "the late answer")
    }

    @Test func refusedOnceIsAskedOnceMore() async throws {
        let opens = Count()
        let once = television { $0.hasPrefix("open") && opens.next() == 1 ? (500, Data()) : nil }
        let first = tuner(once, courtesy: .seconds(1))
        _ = try await first.tune(for: .mpv, baseURL: home)
        await first.letGo().value
        #expect(once.words == ["open c1", "open c1", "close live-c1"])
        let always = television { $0.hasPrefix("open") ? (500, Data()) : nil }
        await #expect(throws: JellyfinError.server(status: 500)) {
            try await tuner(always, courtesy: .seconds(1)).tune(for: .mpv, baseURL: home)
        }
        #expect(always.words == ["open c1", "open c1"])
        // A no that took longer is no matter of a moment.
        let late = television { $0.hasPrefix("open") ? (500, Data()) : nil }
        let slow = SlowTransport(late) { _ in .milliseconds(60) }
        await #expect(throws: JellyfinError.server(status: 500)) {
            try await tuner(slow, courtesy: .milliseconds(20)).tune(for: .mpv, baseURL: home)
        }
        #expect(late.words == ["open c1"])
    }

    @Test func stoppedGoesFirst() async throws {
        let transport = television()
        let first = tuner(transport)
        _ = try await first.tune(for: .mpv, baseURL: home)
        let (stream, answer) = AsyncStream<Void>.makeStream()
        let closed = first.letGo(after: Task { for await _ in stream {} })
        try await Task.sleep(for: .milliseconds(30))
        #expect(transport.count("close") == 0)
        answer.finish()
        await closed.value
        #expect(transport.count("close") == 1)

        // One that never ends holds the Close back for a fifth of the courtesy: a second.
        let second = tuner(transport, "c2", courtesy: .milliseconds(250))
        _ = try await second.tune(for: .mpv, baseURL: home)
        let endless = Task<Void, Never> { try? await Task.sleep(for: .seconds(60)) }
        let began = ContinuousClock.now
        await second.letGo(after: endless).value
        #expect(ContinuousClock.now - began >= .milliseconds(50))
        #expect(transport.words.last == "close live-c2" && !endless.isCancelled)
        endless.cancel()
    }
}
