import Foundation
import KinofinKit
import KinofinTestSupport
import Testing
@testable import KinofinModels

private let epoch = Date(timeIntervalSince1970: 1_800_000_000)
private let tick: Int64 = 10_000_000

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = epoch
    func now() -> Date { lock.withLock { date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { date.addTimeInterval(seconds) } }
}

/// Each deadline and socket wait holds until released or cancelled; no wall-clock delay passes in these tests.
private final class Sleeps: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [UUID: (Duration, CheckedContinuation<Void, any Error>)] = [:]
    private var cancelled: Set<UUID> = []
    private var asked: [Duration] = []
    var waits: [Duration] { lock.withLock { pending.values.map(\.0) } }
    var requests: [Duration] { lock.withLock { asked } }

    func sleep(_ duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let cancel = lock.withLock {
                    asked.append(duration)
                    if cancelled.remove(id) != nil || Task.isCancelled { return true }
                    pending[id] = (duration, continuation)
                    return false
                }
                if cancel { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let continuation = self.lock.withLock { () -> CheckedContinuation<Void, any Error>? in
                if let wait = self.pending.removeValue(forKey: id) { return wait.1 }
                self.cancelled.insert(id)
                return nil as CheckedContinuation<Void, any Error>?
            }
            continuation?.resume(throwing: CancellationError())
        }
    }

    func release(_ duration: Duration) {
        let continuations = lock.withLock {
            let ids = pending.filter { $0.value.0 == duration }.map(\.key)
            return ids.compactMap { pending.removeValue(forKey: $0)?.1 }
        }
        for continuation in continuations { continuation.resume() }
    }
}

private func stamp(_ date: Date) -> String {
    date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true))
}

private func session(
    _ device: String = "mac", server: String = "s1", playing: Bool = true, item: String = "movie", paused: Bool = false,
    position: Int64 = 10 * tick, reportedAt: Date = epoch, volume: Int = 40, plays: [String] = ["Video"],
    commands: [String] = SessionCapabilities.mac.supportedCommands
) -> [String: Any] {
    var session: [String: Any] = [
        "Id": "\(server)-\(device)", "DeviceId": device, "DeviceName": device == "mac" ? "Den" : device,
        "UserId": server == "s1" ? "u1" : "u2", "Client": "Kinofin", "SupportsRemoteControl": true,
        "PlayableMediaTypes": plays, "Capabilities": ["SupportedCommands": commands],
        "LastPlaybackCheckIn": stamp(reportedAt),
        "PlayState": ["PositionTicks": position, "IsPaused": paused, "IsMuted": false, "VolumeLevel": volume,
                      "CanSeek": true, "AudioStreamIndex": 1, "SubtitleStreamIndex": -1, "MediaSourceId": "source"],
    ]
    if playing {
        session["NowPlayingItem"] = ["Id": "\(server)-\(item)", "Name": "Movie", "RunTimeTicks": 1000 * tick]
    }
    return session
}

private final class Backend: @unchecked Sendable {
    private let lock = NSLock()
    private var data: [String: Data] = [:]
    private var failures: [String: JellyfinError] = [:]
    private var statuses: [String: Int] = [:]
    private var pathStatuses: [String: Int] = [:]
    /// Where its servers have the film with this ID now, in ticks.
    private var places: [String: Int64] = [:]
    let clock: Clock
    let offset: TimeInterval

    init(clock: Clock, offset: TimeInterval = 0) { self.clock = clock; self.offset = offset }
    func set(_ server: String, sessions: [[String: Any]]) throws {
        let body = try JSONSerialization.data(withJSONObject: sessions)
        lock.withLock { data[server] = body }
    }
    func fail(_ server: String, error: JellyfinError = .unreachable) { lock.withLock { failures[server] = error } }
    func recover(_ server: String) { lock.withLock { failures[server] = nil } }
    func respond(_ server: String, status: Int) { lock.withLock { statuses[server] = status } }
    func respond(path: String, status: Int?) { lock.withLock { pathStatuses[path] = status } }
    func leave(_ film: String, at ticks: Int64) { lock.withLock { places[film] = ticks } }
    func handle(_ request: URLRequest) throws -> (Int, Data) {
        let server = request.url?.host() == "s1.example.com" ? "s1" : "s2"
        return try lock.withLock {
            if let error = failures[server] { throw error }
            if let status = statuses[server] { return (status, Data()) }
            if let path = request.url?.path, let status = pathStatuses[path] { return (status, Data()) }
            if request.url?.path.hasPrefix("/Items/") == true {
                return (200, try! JSONSerialization.data(withJSONObject: [
                    "Id": request.url!.lastPathComponent, "Name": "Movie", "Type": "Movie", "ServerId": "server-reported-id",
                    "BackdropImageTags": ["backdrop"], "Chapters": [["StartPositionTicks": 0], ["StartPositionTicks": 20 * tick]],
                    "MediaSources": [["Id": "source", "Container": "mkv"]],
                    "UserData": [
                        "PlaybackPositionTicks": places[request.url!.lastPathComponent] ?? 0, "Played": false,
                        "IsFavorite": false,
                    ],
                ]))
            }
            if request.url?.path.hasPrefix("/MediaSegments/") == true {
                return (200, try! JSONSerialization.data(withJSONObject: ["Items": [["Type": "Intro", "StartTicks": 0, "EndTicks": 30 * tick]]]))
            }
            switch request.url?.path {
            case "/Sessions": return (200, data[server] ?? Data("[]".utf8))
            case "/GetUtcTime":
                let date = stamp(clock.now().addingTimeInterval(offset))
                return (200, try! JSONSerialization.data(withJSONObject: [
                    "RequestReceptionTime": date, "ResponseTransmissionTime": date,
                ]))
            default: return (204, Data())
            }
        }
    }
}

private final class CountingDefaults: TestDefaults {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]

    override func set(_ value: Any?, forKey key: String) {
        lock.withLock { counts[key, default: 0] += 1 }
        super.set(value, forKey: key)
    }

    func writes(for key: String) -> Int { lock.withLock { counts[key, default: 0] } }
}

@MainActor private final class Harness {
    let clock = Clock()
    let sleeps = Sleeps()
    let sockets = FakeSockets()
    let backend: Backend
    let transport: FakeTransport
    let gate: GatedTransport
    let defaults: CountingDefaults
    let model: RemoteModel

    init(
        first: [[String: Any]] = [session()], second: [[String: Any]] = [], offset: TimeInterval = 0,
        moveToPhone: @escaping @MainActor (RemoteModel, RemoteTarget) -> Void = { remote, _ in remote.select(.phone) },
        resolveTitle: RemoteModel.TitleResolver? = nil
    ) throws {
        defaults = CountingDefaults()
        backend = Backend(clock: clock, offset: offset)
        try backend.set("s1", sessions: first)
        try backend.set("s2", sessions: second)
        transport = FakeTransport(backend.handle)
        let gate = GatedTransport(transport)
        self.gate = gate
        let identity = ClientIdentity(deviceID: "phone", deviceName: "Phone")
        let servers = ["s1", "s2"].map { server in
            SignedInServer(id: server, name: server == "s1" ? "Bristol" : "Edinburgh", client: JellyfinClient(
                baseURL: URL(string: "https://\(server).example.com")!, identity: identity, token: "token",
                userID: server == "s1" ? "u1" : "u2", transport: gate))
        }
        if let resolveTitle {
            model = RemoteModel(servers: servers, open: sockets.open, sleep: sleeps.sleep, now: clock.now, defaults: defaults,
                moveToPhone: moveToPhone, resolveTitle: resolveTitle)
        } else {
            model = RemoteModel(servers: servers, open: sockets.open, sleep: sleeps.sleep, now: clock.now, defaults: defaults,
                moveToPhone: moveToPhone)
        }
    }

    func activate() async {
        await model.setActive(true)
        model.select(.target(deviceID: "mac"))
    }

    func socket(_ server: String) throws -> FakeSocket {
        try #require(sockets.opened.last { $0.request.url?.host() == "\(server).example.com" })
    }

    func connect() throws {
        for socket in sockets.opened { socket.push(#"{"MessageType":"ForceKeepAlive","Data":60}"#) }
    }

    func push(_ server: String, _ sessions: [[String: Any]]) throws {
        let data = try JSONSerialization.data(withJSONObject: ["MessageType": "Sessions", "Data": sessions])
        try socket(server).push(String(decoding: data, as: UTF8.self))
    }

    var commands: [URLRequest] { transport.requests.filter { $0.httpMethod == "POST" } }

    func finish() async {
        await model.setActive(false)
        model.cancelQueuedPlay()
    }
}

private func movie(_ id: String = "movie", name: String = "Movie") -> MergedItem {
    MergedItem(
        id: id,
        copies: ["s1", "s2"].map {
            ItemCopy(serverID: $0, item: BaseItem(id: "\($0)-\(id)", name: name, serverID: $0, type: "Movie"))
        })
}

@MainActor @Suite struct RemoteModelTests {
    @Test(arguments: [-5 * tick, 2 * tick, 5 * tick]) func aNearbySeekReportConfirmsAndKeepsTheReportedPosition(delta: Int64) async throws {
        let h = try Harness(first: [session(reportedAt: epoch.addingTimeInterval(25))], offset: 30)
        await h.activate()
        try h.connect()
        await waitUntil { h.model.offsets["s1"] == 30 }
        h.model.command(.seek(ticks: 100 * tick))
        #expect(h.model.position(at: epoch.addingTimeInterval(10)) == 100 * tick)
        h.clock.advance(1)
        try h.push("s1", [session(position: 100 * tick + delta, reportedAt: h.clock.now().addingTimeInterval(30))])
        await waitUntil { h.model.state?.position.isPending == false }
        #expect(h.model.state?.position.value == 100 * tick + delta && h.model.issues.isEmpty)
        await h.finish()
    }

    @Test func whatIsWatchedElsewhereIsPassedOnWhileTheAppIsOpen() async throws {
        let h = try Harness()
        var heard: [String] = []
        h.model.command = { if case .titlesChanged = $0 { heard.append($1) } }
        await h.activate()
        try h.connect()
        let message = #"{"MessageType":"UserDataChanged","Data":{"UserId":"u2","UserDataList":[]}}"#
        let socket = try h.socket("s2")
        socket.push(message)
        await waitUntil { heard == ["s2"] }
        await h.model.setActive(false)
        socket.push(message)
        await h.finish()
        #expect(heard == ["s2"])
    }

    @Test func nextAndPreviousDoNotGuessAnOptimisticPosition() async throws {
        let h = try Harness()
        await h.activate()
        h.model.command(.nextTrack)
        h.model.command(.previousTrack)
        #expect(h.model.state?.position.value == 10 * tick && h.model.state?.position.isPending == false)
        await waitUntil { h.commands.count == 2 }
        await h.finish()
    }

    @Test func aContradictingPushAtTwoHundredMillisecondsWaitsButOneAtOneSecondReverts() async throws {
        let h = try Harness(first: [session(reportedAt: epoch.addingTimeInterval(25))], offset: 30)
        await h.activate()
        try h.connect()
        await waitUntil { h.model.offsets["s1"] == 30 }
        h.model.command(.setVolume(60))
        h.clock.advance(0.2)
        try h.push("s1", [session(reportedAt: epoch.addingTimeInterval(30.2), volume: 30)])
        await waitUntil { h.model.state?.volume.confirmed == 30 }
        #expect(h.model.state?.volume.value == 60 && h.model.state?.volume.isPending == true)
        #expect(h.model.issues.isEmpty)
        #expect(h.model.directResponseFailures == 0)
        h.clock.advance(0.8)
        try h.push("s1", [session(reportedAt: epoch.addingTimeInterval(31), volume: 30)])
        await waitUntil { h.model.state?.volume.isPending == false }
        #expect(h.model.state?.volume.value == 30)
        #expect(h.model.issues.contains(.targetDidNotRespond(deviceID: "mac", name: "Den")))
        #expect(h.model.directResponseFailures == 1)
        await h.finish()
    }

    @Test func anAgreeingPushClearsTheIssueAfterTheTapTimedOut() async throws {
        let h = try Harness()
        await h.activate()
        h.model.command(.setVolume(60))
        await waitUntil { h.sleeps.waits.contains(.seconds(3)) }
        h.clock.advance(3)
        h.sleeps.release(.seconds(3))
        await waitUntil { h.model.issues.contains(.targetDidNotRespond(deviceID: "mac", name: "Den")) }
        h.clock.advance(1)
        try h.push("s1", [session(reportedAt: h.clock.now(), volume: 60)])
        await waitUntil { h.model.issues.isEmpty }
        #expect(h.model.state?.volume.value == 60)
        await h.finish()
    }

    @Test func tryAgainResendsTheClampedSeekToTheSameSession() async throws {
        let h = try Harness()
        await h.activate()
        let target = try #require(h.model.destinationTarget)
        h.model.command(.seek(ticks: 100 * tick), for: target)
        await waitUntil { h.commands.count == 1 && h.sleeps.waits.contains(.seconds(3)) }
        h.clock.advance(3)
        h.sleeps.release(.seconds(3))
        await waitUntil { h.model.canRetryCommand(for: target) }
        await h.model.retryCommand(for: target)
        await waitUntil { h.commands.count == 2 }
        #expect(h.commands.first?.url == h.commands.last?.url)
        #expect(h.model.state?.position.value == 100 * tick)
        #expect(!h.model.canRetryCommand(for: target))
        await h.finish()
    }

    @Test func leavingSettlesEveryPendingTapQuietlyAndTheReturnFetchSetsTheTruth() async throws {
        let h = try Harness()
        await h.activate()
        for command in [RemoteCommand.playPause, .seek(ticks: 100 * tick), .setVolume(60), .toggleMute, .audio(2), .subtitle(3), .stop] {
            h.model.command(command)
        }
        await waitUntil { h.sleeps.waits.contains(.seconds(3)) }
        await h.model.setActive(false)
        #expect(h.model.state?.playing.value == false && h.model.state?.playing.isPending == false)
        #expect(h.model.state?.paused.value == true && h.model.state?.paused.isPending == false)
        #expect(h.model.state?.position.value == 100 * tick && h.model.state?.position.isPending == false)
        #expect(h.model.state?.volume.value == 60 && h.model.state?.volume.isPending == false)
        #expect(h.model.state?.muted.value == true && h.model.state?.muted.isPending == false)
        #expect(h.model.state?.audio.value == 2 && h.model.state?.audio.isPending == false)
        #expect(h.model.state?.subtitle.value == 3 && h.model.state?.subtitle.isPending == false)
        #expect(!h.sleeps.waits.contains(.seconds(3)))
        #expect(h.model.position(at: h.clock.now().addingTimeInterval(10)) == 100 * tick)
        h.clock.advance(3)
        h.sleeps.release(.seconds(3))
        #expect(h.model.issues.isEmpty)
        await h.model.setActive(true)
        #expect(h.model.state?.playing.value == true && h.model.state?.paused.value == false)
        #expect(h.model.state?.position.value == 10 * tick && h.model.state?.volume.value == 40)
        #expect(h.model.issues.isEmpty)
        await h.finish()
    }

    @Test func aQueuedPlayStillExpiresWhileThePhoneIsInTheBackground() async throws {
        let h = try Harness()
        await h.activate()
        try h.push("s1", [])
        await waitUntil { h.model.targets.first?.isOpen == false }
        #expect(h.model.play(movie()) == .queued)
        await waitUntil { h.sleeps.waits.contains(.seconds(120)) }
        await h.model.setActive(false)
        await waitUntil { h.sleeps.waits.contains(.seconds(120)) }
        h.clock.advance(120)
        h.sleeps.release(.seconds(120))
        await waitUntil { h.model.queuedPlay.pending == nil }
        #expect(h.model.issues.contains(.queuedPlayExpired(deviceID: "mac", name: "Den")))
        await h.model.setActive(true)
        let retry = try #require(h.model.queuedPlayRetry)
        retry()
        await waitUntil { h.commands.count == 1 }
        #expect(h.commands.first?.url?.path.hasSuffix("/Playing") == true)
        await h.finish()
    }

    @Test func aMissingSessionResponseDoesNotMakeTheServerUnreachableOrRetryElsewhere() async throws {
        let h = try Harness(first: [session(playing: false)], second: [session(server: "s2")])
        await h.activate()
        h.backend.respond("s2", status: 404)
        h.model.command(.setVolume(60))
        await waitUntil { h.commands.count == 1 && h.sleeps.waits.contains(.seconds(3)) }
        h.clock.advance(3)
        h.sleeps.release(.seconds(3))
        await waitUntil { h.model.state?.volume.isPending == false }
        #expect(h.commands.count == 1)
        #expect(h.model.issues == [.targetDidNotRespond(deviceID: "mac", name: "Den")])
        #expect(h.model.playIssue == nil, "a lost volume is Now Playing's to say")
        h.model.command(.playPause)
        await waitUntil { h.commands.count == 2 }
        #expect(h.commands.allSatisfy { $0.url?.host() == "s2.example.com" })
        await h.finish()
    }

    /// On an idle device: no Now Playing shows it there, and "Playing on Den" was the last word.
    @Test func aPlayTheDeviceDidNotAnswerIsSaidWithTryAgain() async throws {
        let h = try Harness(first: [session(playing: false)])
        await h.activate()
        h.backend.respond("s1", status: 500)
        #expect(h.model.play(movie()) == .sent)
        await waitUntil { h.model.playIssue != nil }
        #expect(h.model.playIssue?.title == "Can’t Play on Den" && h.model.playIssue?.message == "Den didn’t respond.")
        let again = try #require(h.model.queuedPlayRetry)
        h.model.dismissPlayIssue()
        #expect(h.model.playIssue == nil)
        again()
        await waitUntil { h.commands.count == 2 }
        await h.finish()
    }

    /// Now Playing says it for the device it shows. For another one the alert still has to, once it has closed.
    @Test(arguments: [("mac", true), ("tv", false)])
    func aPlayThatFailedIsSaidOnce(shown: String, said: Bool) async throws {
        let h = try Harness(first: [session(playing: false)])
        await h.activate()
        h.model.onScreen = shown
        h.backend.respond("s1", status: 500)
        #expect(h.model.play(movie()) == .sent)
        await waitUntil { h.model.playIssue != nil }
        #expect((h.model.playIssue?.deviceID == h.model.onScreen) == said)
        h.model.onScreen = nil
        #expect((h.model.playIssue == nil) == said)
        await h.finish()
    }

    /// Its server takes a Play for a TV that was just switched off, and for a browser that waits for a click.
    @Test func aPlayAnIdleDeviceNeverStartsIsSaidWithTryAgain() async throws {
        let h = try Harness(first: [session(playing: false)])
        await h.activate()
        try h.connect()
        #expect(!h.model.hasMiniPlayer)
        #expect(h.model.play(movie()) == .sent)
        let starting = try #require(h.model.miniPlayerPresentation(at: h.clock.now()))
        #expect(starting.title == "Movie" && starting.deviceID == "mac" && !starting.waiting)
        #expect(starting.starting && !starting.controls.contains(.playPause), "nothing to pause yet")
        let den = try #require(h.model.targets.first?.target)
        #expect(h.model.presentation(for: den, at: h.clock.now()).title == "Movie", "the sheet it opens")
        await waitUntil { h.sleeps.waits.contains(.seconds(RemoteModel.startingWait)) }
        h.clock.advance(RemoteModel.startingWait)
        h.sleeps.release(.seconds(RemoteModel.startingWait))
        await waitUntil { h.model.playIssue != nil }
        #expect(h.model.playIssue?.message == "Den didn’t respond." && h.model.queuedPlayRetry != nil)
        #expect(!h.model.hasMiniPlayer && !h.model.presentation(for: den, at: h.clock.now()).playing)
        // It was only slow.
        h.clock.advance(5)
        try h.push("s1", [session(reportedAt: h.clock.now())])
        await waitUntil { h.model.playIssue == nil }
        await h.finish()
    }

    /// The server took it and the device plays: only the answer got lost on its way back.
    @Test(arguments: [false, true]) func aPlayWhoseAnswerIsLostIsNoFailureOnceTheDevicePlays(another: Bool) async throws
    {
        let h = try Harness(first: [session(playing: another, item: "another")])
        await h.activate()
        try h.connect()
        h.gate.hold { $0.httpMethod == "POST" }
        #expect(h.model.play(movie()) == .sent)
        await h.gate.untilHeld()
        h.clock.advance(5)
        try h.push("s1", [session(reportedAt: h.clock.now())])
        await waitUntil { h.model.targets.first?.target.nowPlayingItem?.id == "s1-movie" }
        h.backend.fail("s1")
        h.gate.open()
        await waitUntil { h.commands.count == 1 }
        for _ in 0..<50 { await Task.yield() }
        #expect(h.model.playIssue == nil)
        await h.finish()
    }

    /// The wrong movie tapped, then the right one, before the TV had started either.
    @Test func theMovieSentBeforeIsNotTakenForTheOneAwaited() async throws {
        let h = try Harness(first: [session(playing: false)])
        await h.activate()
        try h.connect()
        #expect(h.model.play(movie()) == .sent)
        await waitUntil { h.commands.count == 1 }
        h.gate.hold { $0.httpMethod == "POST" }
        #expect(h.model.play(movie("ferry", name: "Night Ferry")) == .sent)
        await h.gate.untilHeld()
        h.clock.advance(5)
        try h.push("s1", [session(reportedAt: h.clock.now())])
        await waitUntil { h.model.playingItems["mac"] != nil }
        let bar = try #require(h.model.miniPlayerPresentation(at: h.clock.now()))
        #expect(bar.title == "Night Ferry" && bar.starting && h.model.handoff == nil)
        h.backend.fail("s1")
        h.gate.open()
        await waitUntil { h.model.playIssue != nil }
        await h.finish()
    }

    /// An empty playlist sent to a TV that hasn't started the movie before it: said over the spinner, not lost with it.
    @Test func whatADeviceCannotPlayIsSaidWhileItStarts() async throws {
        let h = try Harness(first: [session(playing: false)])
        await h.activate()
        #expect(h.model.play(movie()) == .sent)
        let den = try #require(h.model.targets.first?.target)
        #expect(h.model.presentation(for: den, at: h.clock.now()).statusLine == nil)
        _ = h.model.cannotPlay(on: den, nothingIn: "Rainy Evening")
        let panel = h.model.presentation(for: den, at: h.clock.now())
        #expect(panel.starting && panel.statusLine == EmptyStateWords.nothingToPlay(in: "Rainy Evening"))
        await h.finish()
    }

    /// A proxy that lets no live connection through: only asking the server shows that the TV plays.
    @Test func aDeviceIsAskedForOnceMoreBeforeItIsCalledSilent() async throws {
        let h = try Harness(first: [session(playing: false)])
        await h.activate()
        #expect(h.model.play(movie()) == .sent)
        await waitUntil { h.commands.count == 1 && h.sleeps.waits.contains(.seconds(RemoteModel.startingWait)) }
        h.clock.advance(RemoteModel.startingWait)
        try h.backend.set("s1", sessions: [session(reportedAt: h.clock.now())])
        h.sleeps.release(.seconds(RemoteModel.startingWait))
        await waitUntil { h.model.miniPlayerTarget?.id == "mac" }
        #expect(h.model.playIssue == nil)
        await h.finish()
    }

    /// Play, and the phone goes into a pocket; or Siri sent it, and iOS stopped the app right after.
    @Test(arguments: [true, false]) func aDeviceIsNotCalledSilentLongAfterwards(left: Bool) async throws {
        let h = try Harness(first: [session(playing: false)])
        await h.activate()
        try h.connect()
        #expect(h.model.play(movie()) == .sent)
        if left { await h.model.setActive(false) }
        await waitUntil { h.sleeps.waits.contains(.seconds(RemoteModel.startingWait)) }
        h.clock.advance(4 * RemoteModel.startingWait)
        h.sleeps.release(.seconds(RemoteModel.startingWait))
        await waitUntil { !h.model.hasMiniPlayer }
        await h.model.setActive(true)
        for _ in 0..<3 { await h.model.refreshSessions() }
        #expect(h.model.playIssue == nil)
        await h.finish()
    }

    @Test func aPlayStandsInOnlyUntilTheDeviceReportsATitle() async throws {
        let h = try Harness(first: [session(playing: false)])
        await h.activate()
        try h.connect()
        let item = BaseItem(id: "s1-show", name: "Road Trip", serverID: "s1", type: "Series")
        let show = MergedItem(id: "show", copies: [ItemCopy(serverID: "s1", item: item)])
        #expect(h.model.play(show) == .sent)
        #expect(h.model.miniPlayerPresentation(at: h.clock.now())?.title == "Road Trip")
        h.clock.advance(1)
        try h.push("s1", [session(reportedAt: h.clock.now())])
        await waitUntil { h.model.miniPlayerPresentation(at: h.clock.now())?.title == "Movie" }
        h.clock.advance(RemoteModel.startingWait)
        h.sleeps.release(.seconds(RemoteModel.startingWait))
        await waitUntil { h.commands.count == 1 }
        #expect(h.model.playIssue == nil)
        // One that plays keeps its own title until it changes.
        #expect(h.model.play(show) == .sent)
        #expect(h.model.miniPlayerPresentation(at: h.clock.now())?.title == "Movie")
        await h.finish()
    }

    @Test func aFailedPlayReportsTheTargetWithoutCallingAReachableServerUnreachable() async throws {
        let h = try Harness(first: [session(playing: false)], second: [session(server: "s2")])
        await h.activate()
        h.backend.respond("s2", status: 404)
        #expect(h.model.play(movie()) == .sent)
        await waitUntil { h.model.issues.contains(.targetDidNotRespond(deviceID: "mac", name: "Den")) }
        #expect(h.model.issues == [.targetDidNotRespond(deviceID: "mac", name: "Den")])
        #expect(h.commands.count == 1)
        try h.push("s2", [session(server: "s2", position: 10 * tick)])
        await waitUntil { h.model.state?.position.value == 10 * tick }
        #expect(!h.model.issues.isEmpty)
        try h.push("s2", [session(server: "s2", position: 0)])
        await waitUntil { h.model.issues.isEmpty }
        await h.finish()
    }

    @Test func playbackOnlyPushesDoNotRewriteRememberedTargetsBeforeAMinute() async throws {
        let h = try Harness()
        await h.activate()
        let key = Preferences.Key.rememberedTargets.rawValue
        let writes = h.defaults.writes(for: key)
        try h.push("s1", [session()])
        try h.push("s1", [session(volume: 41)])
        await waitUntil { h.model.state?.volume.value == 41 }
        #expect(h.defaults.writes(for: key) == writes)
        h.clock.advance(60)
        try h.push("s1", [session(volume: 42)])
        await waitUntil { h.model.state?.volume.value == 42 }
        #expect(h.defaults.writes(for: key) == writes)
        h.clock.advance(1)
        try h.push("s1", [session(volume: 43)])
        await waitUntil { h.model.state?.volume.value == 43 }
        #expect(h.defaults.writes(for: key) == writes + 1)
        var renamed = session(volume: 44)
        renamed["DeviceName"] = "New Den"
        try h.push("s1", [renamed])
        await waitUntil { h.model.destinationTarget?.name == "New Den" }
        #expect(h.defaults.writes(for: key) == writes + 2)
        try h.push("s1", [renamed, session("tv")])
        await waitUntil { h.model.targets.count == 2 }
        #expect(h.defaults.writes(for: key) == writes + 3)
        await h.finish()
    }

    @Test func activationFillsTheListFromHTTPBeforeAnyPushAndMergesTheSecondServersPush() async throws {
        let h = try Harness()
        await h.activate()
        #expect(h.model.targets.map(\.id) == ["mac"])
        #expect(h.model.destinationTarget?.sessions.count == 1)
        #expect(h.transport.requests.filter { $0.url?.path == "/Sessions" }.count == 2)
        #expect(h.sockets.opened.allSatisfy { $0.sent.isEmpty })
        try h.push("s2", [session(server: "s2")])
        await waitUntil { h.model.destinationTarget?.sessions.count == 2 }
        #expect(h.model.targets.count == 1)
        await h.finish()
    }

    @Test func theDestinationAndCachedStateSurviveADisconnectAndTheFactClearsOnReconnect() async throws {
        let h = try Harness(second: [session(server: "s2", playing: false)])
        await h.activate()
        try h.connect()
        await waitUntil { h.transport.requests.filter { $0.url?.path == "/GetUtcTime" }.count == 2 }
        try h.socket("s1").drop()
        await waitUntil { h.model.issues.contains(.reconnecting(serverID: "s1", name: "Bristol")) }
        #expect(h.model.destination == .target(deviceID: "mac") && h.model.state?.volume.value == 40)
        await waitUntil { h.sleeps.waits.contains(.seconds(2)) }
        h.sleeps.release(.seconds(2))
        await waitUntil { h.sockets.opened.count == 3 }
        try h.socket("s1").push(#"{"MessageType":"ForceKeepAlive","Data":60}"#)
        await waitUntil { h.model.issues.isEmpty }
        await waitUntil { h.transport.requests.filter { $0.url?.path == "/GetUtcTime" }.count == 3 }
        #expect(h.model.destination == .target(deviceID: "mac"))
        await h.finish()
    }

    /// An iPad others may control says so on the one connection it has to each server, on each that opens, and again when
    /// its word didn't get through. Others' commands come there too. An iPhone says nothing.
    @Test func aDeviceOthersMayControlSaysSoOnItsOneConnection() async throws {
        for allowed in [true, false] {
            let h = try Harness(second: [session(server: "s2", playing: false)])
            func said() -> [URLRequest] { h.commands.filter { $0.url?.path == "/Sessions/Capabilities/Full" } }
            var heard: [String] = []
            h.model.command = { if $0 == .connected { heard.append($1) } }
            if allowed { h.model.capabilities = { .mac } }
            h.backend.respond(path: "/Sessions/Capabilities/Full", status: 503)
            await h.activate()
            try h.connect()
            await waitUntil { h.transport.requests.filter { $0.url?.path == "/GetUtcTime" }.count == 2 }
            if allowed {
                await waitUntil {
                    said().count == 2 && h.sleeps.waits.filter { $0 == RemoteSession.keepAliveEvery }.count == 4
                }
                #expect(heard.isEmpty)
                h.backend.respond(path: "/Sessions/Capabilities/Full", status: nil)
                h.sleeps.release(RemoteSession.keepAliveEvery)
                await waitUntil { heard.sorted() == ["s1", "s2"] }
                #expect(said().count == 4 && h.sockets.opened.count == 2)
                let body = try #require(said().last?.httpBody)
                #expect(String(decoding: body, as: UTF8.self).contains(#""SupportsMediaControl":true"#))
                // The next connection is another session: told again, on that server alone.
                h.model.reconnect()
                await waitUntil { h.sockets.opened.count == 4 }
                try h.socket("s1").push(#"{"MessageType":"ForceKeepAlive","Data":60}"#)
                await waitUntil { heard.count == 3 }
                #expect(heard.last == "s1" && said().count == 5)
            } else {
                #expect(said().isEmpty && heard.isEmpty)
            }
            await h.finish()
        }
    }

    @Test func aTapShowsImmediatelyAndAFreshPushConfirmsIt() async throws {
        let h = try Harness()
        await h.activate()
        try h.connect()
        await waitUntil { h.transport.requests.filter { $0.url?.path == "/GetUtcTime" }.count == 2 }
        h.model.command(.playPause)
        #expect(h.model.state?.paused.value == true && h.model.state?.paused.isPending == true)
        await waitUntil { h.commands.count == 1 }
        h.clock.advance(1)
        try h.push("s1", [session(paused: true, reportedAt: h.clock.now())])
        await waitUntil { h.model.state?.paused.isPending == false }
        #expect(h.model.state?.paused.value == true && h.model.issues.isEmpty)
        await h.finish()
    }

    @Test func aStalePushKeepsTheTapAndTheDeadlineRevertsAtThreeSeconds() async throws {
        let h = try Harness()
        await h.activate()
        try h.connect()
        await waitUntil { h.transport.requests.filter { $0.url?.path == "/GetUtcTime" }.count == 2 }
        h.clock.advance(1)
        h.model.command(.setVolume(60))
        #expect(h.model.state?.volume.value == 60)
        await waitUntil { h.sleeps.waits.contains(.seconds(3)) }
        try h.push("s1", [session(volume: 30)])
        await waitUntil { h.model.state?.volume.confirmed == 30 }
        #expect(h.model.state?.volume.value == 60 && h.model.state?.volume.isPending == true)
        h.clock.advance(3)
        h.sleeps.release(.seconds(3))
        await waitUntil { h.model.state?.volume.isPending == false }
        #expect(h.model.state?.volume.value == 30)
        #expect(h.model.issues.contains(.targetDidNotRespond(deviceID: "mac", name: "Den")))
        #expect(h.sleeps.requests.filter { $0 == .seconds(3) }.count == 1)
        await h.finish()
    }

    @Test func allSixFieldsAreOptimisticAndAClockAdjustedPushConfirmsThem() async throws {
        let h = try Harness(first: [session(reportedAt: epoch.addingTimeInterval(25))], offset: 30)
        await h.activate()
        try h.connect()
        await waitUntil { h.model.offsets["s1"] == 30 }
        for command in [RemoteCommand.playPause, .seek(ticks: 100 * tick), .setVolume(60), .toggleMute, .audio(2), .subtitle(3)] {
            h.model.command(command)
        }
        #expect(h.model.state?.paused.value == true && h.model.state?.position.value == 100 * tick)
        #expect(h.model.state?.volume.value == 60 && h.model.state?.muted.value == true)
        #expect(h.model.state?.audio.value == 2 && h.model.state?.subtitle.value == 3)
        await waitUntil { h.commands.count == 6 }
        h.clock.advance(1)
        var push = session(paused: true, position: 100 * tick, reportedAt: h.clock.now().addingTimeInterval(30), volume: 60)
        var state = try #require(push["PlayState"] as? [String: Any])
        state["IsMuted"] = true
        state["AudioStreamIndex"] = 2
        state["SubtitleStreamIndex"] = 3
        push["PlayState"] = state
        try h.push("s1", [push])
        await waitUntil { h.model.state?.subtitle.isPending == false }
        #expect(h.model.state?.paused.isPending == false && h.model.state?.position.isPending == false)
        #expect(h.model.state?.volume.isPending == false && h.model.state?.muted.isPending == false)
        #expect(h.model.state?.audio.isPending == false && h.model.issues.isEmpty)
        h.model.command(.subtitle(nil))
        #expect(h.model.state?.subtitle.value == nil && h.model.state?.subtitle.isPending == true)
        await h.finish()
    }

    @Test func theWaitingMiniPlayerBecomesOrdinaryWhenTheQueuedPlayGoesOut() async throws {
        let h = try Harness()
        await h.activate()
        try h.connect()
        try h.push("s1", [session(), session("tv", playing: false)])
        await waitUntil { h.model.targets.contains { $0.id == "tv" } }
        try h.push("s1", [session()])
        await waitUntil { h.model.targets.first { $0.id == "tv" }?.target.sessions.isEmpty == true }
        h.model.select(.target(deviceID: "tv"))
        #expect(h.model.play(movie()) == .queued)
        let waiting = try #require(h.model.miniPlayerPresentation(at: h.clock.now()))
        #expect(waiting.waiting && waiting.deviceID == "tv" && h.model.hasMiniPlayer)
        try h.push("s1", [session(), session("tv", playing: false)])
        await waitUntil { h.commands.count == 1 && h.model.queuedPlay.pending == nil }
        let starting = try #require(h.model.miniPlayerPresentation(at: h.clock.now()))
        #expect(!starting.waiting && starting.deviceID == "tv" && starting.title == waiting.title)
        h.clock.advance(1)
        try h.push("s1", [session(), session("tv", reportedAt: h.clock.now())])
        await waitUntil { h.model.miniPlayerTarget?.id == "tv" }
        #expect(h.model.miniPlayerPresentation(at: h.clock.now())?.waiting == false)
        await h.finish()
    }

    @Test func aQueuedPlaylistStopsStandingInOnceTheDeviceReportsItsFirstEntry() async throws {
        let h = try Harness()
        await h.activate()
        try h.connect()
        try h.push("s1", [session(), session("tv", playing: false)])
        await waitUntil { h.model.targets.contains { $0.id == "tv" } }
        try h.push("s1", [session()])
        await waitUntil { h.model.targets.first { $0.id == "tv" }?.target.sessions.isEmpty == true }
        h.model.select(.target(deviceID: "tv"))
        let list = MergedItem(id: "list", copies: [ItemCopy(serverID: "s1",
            item: BaseItem(id: "s1-list", name: "Road Trip", serverID: "s1", type: "Playlist"))])
        #expect(h.model.play(list) == .queued)
        try h.push("s1", [session(), session("tv", playing: false)])
        await waitUntil { h.commands.count == 1 && h.model.queuedPlay.pending == nil }
        #expect(h.model.miniPlayerPresentation(at: h.clock.now())?.title == "Road Trip")
        h.clock.advance(1)
        try h.push("s1", [session(), session("tv", reportedAt: h.clock.now())])
        await waitUntil { h.model.miniPlayerPresentation(at: h.clock.now())?.title == "Movie" }
        await h.finish()
    }

    @Test func aQueuedPlayTheDeviceNeverStartsGivesUpAndSaysSo() async throws {
        let h = try Harness()
        await h.activate()
        try h.connect()
        try h.push("s1", [session(), session("tv", playing: false)])
        await waitUntil { h.model.targets.contains { $0.id == "tv" } }
        try h.push("s1", [session()])
        await waitUntil { h.model.targets.first { $0.id == "tv" }?.target.sessions.isEmpty == true }
        h.model.select(.target(deviceID: "tv"))
        #expect(h.model.play(movie()) == .queued)
        try h.push("s1", [session(), session("tv", playing: false)])
        await waitUntil { h.commands.count == 1 && h.model.queuedPlay.pending == nil }
        await waitUntil { h.sleeps.waits.contains(.seconds(RemoteModel.startingWait)) }
        h.clock.advance(RemoteModel.startingWait)
        h.sleeps.release(.seconds(RemoteModel.startingWait))
        await waitUntil { h.model.issues.contains(.targetDidNotRespond(deviceID: "tv", name: "tv")) }
        #expect(h.model.miniPlayerPresentation(at: h.clock.now())?.deviceID != "tv")
        await h.finish()
    }

    @Test func tappingThePlayingEpisodeSendsNothingAndAnotherEpisodeUsesTheSheetsTarget() async throws {
        let h = try Harness(first: [session(), session("tv")])
        await h.activate()
        let tv = try #require(h.model.targets.first { $0.id == "tv" }?.target)
        var item = BaseItem(id: "s1-movie", name: "Current", serverID: "s1", type: "Episode")
        h.model.playEpisode(item, on: tv)
        #expect(h.commands.isEmpty)
        item = BaseItem(id: "next-episode", name: "Next", serverID: "s1", type: "Episode")
        h.model.playEpisode(item, on: tv)
        await waitUntil { h.commands.count == 1 }
        #expect(h.commands[0].url?.path == "/Sessions/s1-tv/Playing")
        #expect(h.commands[0].url?.query()?.contains("itemIds=next-episode") == true)
        #expect(h.model.destination == .target(deviceID: "mac"))
        await h.finish()
    }

    @Test func playFromBeginningStartsThePlayingEpisodeOver() async throws {
        let h = try Harness(first: [session(), session("tv")])
        await h.activate()
        let tv = try #require(h.model.targets.first { $0.id == "tv" }?.target)
        var item = BaseItem(id: "s1-movie", name: "Current", serverID: "s1", type: "Episode")
        (item.runTimeTicks, item.userData) = (100 * tick, UserData(playbackPositionTicks: 40 * tick))
        h.model.playEpisode(item, on: tv, fromStart: true)
        await waitUntil { h.commands.count == 1 }
        #expect(h.commands.first?.url?.query()?.contains("startPositionTicks=0") == true)
        await h.finish()
    }

    @Test func anAutomaticIntroSkipOffersWatchAndWatchSeeksOnceWithoutOfferingSkipAgain() async throws {
        let h = try Harness()
        await h.activate()
        try h.connect()
        await waitUntil { h.model.playingItems["mac"] != nil && !h.model.segments(for: h.model.destinationTarget!).isEmpty }
        h.clock.advance(1)
        try h.push("s1", [session(position: 30 * tick, reportedAt: h.clock.now())])
        await waitUntil { h.model.presentation(for: h.model.destinationTarget!, at: h.clock.now()).pill?.watchLabel == "Watch Intro" }
        h.model.watchSkipped(for: h.model.destinationTarget!)
        await waitUntil { h.commands.count == 1 }
        #expect(h.commands[0].url?.path == "/Sessions/s1-mac/Playing/Seek")
        #expect(h.commands[0].url?.query()?.contains("seekPositionTicks=0") == true)
        #expect(h.model.presentation(for: h.model.destinationTarget!, at: h.clock.now()).pill == nil)
        h.model.watchSkipped(for: h.model.destinationTarget!)
        #expect(h.commands.count == 1)
        h.clock.advance(1)
        try h.push("s1", [session(position: 0, reportedAt: h.clock.now())])
        await waitUntil { h.model.state?.position.isPending == false }
        #expect(h.model.presentation(for: h.model.destinationTarget!, at: h.clock.now()).pill == nil)
        await h.finish()
    }

    @Test func trackChoicesUseOnlyTheServingSessionAndRevertWithoutAConfirmation() async throws {
        let h = try Harness(first: [session(playing: false)], second: [session(server: "s2")])
        await h.activate()
        try h.connect()
        h.model.command(.subtitle(7))
        h.model.command(.audio(2))
        #expect(h.model.state?.subtitle.value == 7 && h.model.state?.audio.value == 2)
        await waitUntil { h.commands.count == 2 && h.sleeps.waits.contains(.seconds(3)) }
        for request in h.commands {
            #expect(request.url?.host() == "s2.example.com" && request.url?.path == "/Sessions/s2-mac/Command")
        }
        let bodies = try h.commands.map { try JSONSerialization.jsonObject(with: $0.httpBody ?? Data()) as? [String: Any] }
        #expect(bodies.contains { $0?["Name"] as? String == "SetSubtitleStreamIndex" && ($0?["Arguments"] as? [String: String])?["Index"] == "7" })
        #expect(bodies.contains { $0?["Name"] as? String == "SetAudioStreamIndex" && ($0?["Arguments"] as? [String: String])?["Index"] == "2" })
        h.clock.advance(3)
        h.sleeps.release(.seconds(3))
        await waitUntil { h.model.state?.subtitle.isPending == false }
        #expect(h.model.state?.subtitle.value == nil && h.model.state?.audio.value == 1)
        #expect(h.model.issues.contains(.targetDidNotRespond(deviceID: "mac", name: "Den")))
        await h.finish()
    }

    @Test func turningSubtitlesOffIsConfirmedByANullIndex() async throws {
        var initial = session()
        var state = try #require(initial["PlayState"] as? [String: Any])
        state["SubtitleStreamIndex"] = 7
        initial["PlayState"] = state
        let h = try Harness(first: [initial])
        await h.activate()
        try h.connect()
        h.model.command(.subtitle(nil))
        await waitUntil { h.commands.count == 1 }
        let body = try #require(try JSONSerialization.jsonObject(with: h.commands[0].httpBody ?? Data()) as? [String: Any])
        #expect((body["Arguments"] as? [String: String])?["Index"] == "-1")
        state["SubtitleStreamIndex"] = NSNull()
        initial["PlayState"] = state
        try h.push("s1", [initial])
        await waitUntil { h.model.state?.subtitle.isPending == false }
        #expect(h.model.state?.subtitle.value == nil && h.model.issues.isEmpty)
        await h.finish()
    }

    @Test func markingWatchedUsesTheServingItemAndAFailureOnlyRaisesTheQuietIssue() async throws {
        let h = try Harness(first: [session(playing: false)], second: [session(server: "s2")])
        await h.activate()
        let target = try #require(h.model.destinationTarget)
        h.backend.respond(path: "/UserPlayedItems/s2-movie", status: 500)
        h.model.setPlayed(true, for: target)
        await waitUntil { h.model.issues.contains(.targetDidNotRespond(deviceID: "mac", name: "Den")) }
        let request = try #require(h.commands.first)
        #expect(request.url?.host() == "s2.example.com" && request.url?.path == "/UserPlayedItems/s2-movie")
        #expect(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.contains(URLQueryItem(name: "userId", value: "u2")) == true)
        #expect(h.model.destinationTarget?.nowPlayingItem?.id == "s2-movie")
        #expect(!h.model.issues.contains(.reconnecting(serverID: "s2", name: "Edinburgh")))
        await h.finish()
    }

    @Test func showOnTheTargetSendsItsPlayingTitleToViewing() async throws {
        let h = try Harness()
        await h.activate()
        h.model.command(.displayContent(itemID: "s1-movie"))
        await waitUntil { h.commands.count == 1 }
        let request = try #require(h.commands.first)
        #expect(request.url?.path == "/Sessions/s1-mac/Viewing")
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query.contains(URLQueryItem(name: "itemId", value: "s1-movie")))
        #expect(query.contains(URLQueryItem(name: "itemType", value: "Movie")))
        #expect(query.contains(URLQueryItem(name: "itemName", value: "Movie")))
        await h.finish()
    }

    @Test func aFreshContradictionRevertsImmediatelyUsingTheAdjustedCheckIn() async throws {
        let h = try Harness(first: [session(reportedAt: epoch.addingTimeInterval(25))], offset: 30)
        await h.activate()
        try h.connect()
        await waitUntil { h.model.offsets["s1"] == 30 }
        h.model.command(.setVolume(60))
        h.clock.advance(1)
        try h.push("s1", [session(reportedAt: h.clock.now().addingTimeInterval(30), volume: 30)])
        await waitUntil { h.model.state?.volume.isPending == false }
        #expect(h.model.state?.volume.value == 30)
        #expect(h.model.issues.contains(.targetDidNotRespond(deviceID: "mac", name: "Den")))
        await h.finish()
    }

    @Test(arguments: [JellyfinError.unreachable, .untrustedCertificate]) func aTransportFailureRetriesAPlaystateCommandThroughTheOtherSession(error: JellyfinError) async throws {
        let h = try Harness(first: [session(playing: false)], second: [session(server: "s2")])
        await h.activate()
        h.backend.fail("s2", error: error)
        h.model.command(.playPause)
        await waitUntil { h.commands.count == 2 }
        #expect(h.commands.map { $0.url?.host() } == ["s2.example.com", "s1.example.com"])
        #expect(h.commands.allSatisfy { $0.url?.path.hasSuffix("/Playing/PlayPause") == true })
        await h.finish()
    }

    @Test func mergingAnotherServerDoesNotReplayTheCachedServingStateOverATap() async throws {
        let h = try Harness(second: [session(server: "s2", playing: false)])
        await h.activate()
        try h.connect()
        h.model.command(.setVolume(60))
        try h.push("s2", [session(server: "s2", playing: false), session("tv", server: "s2")])
        await waitUntil { h.model.targets.count == 2 }
        #expect(h.model.state?.volume.value == 60 && h.model.state?.volume.isPending == true)
        await h.finish()
    }

    @Test func aVanishedOtherPlayersTimeoutStillNamesTheTarget() async throws {
        var web = session("web")
        web["Client"] = "Jellyfin Web"
        web["DeviceName"] = "Browser"
        let h = try Harness(first: [web])
        await h.model.setActive(true)
        h.model.select(.target(deviceID: "web"))
        h.model.command(.setVolume(60))
        await waitUntil { h.sleeps.waits.contains(.seconds(3)) }
        try h.push("s1", [])
        await waitUntil { h.model.targets.isEmpty }
        h.clock.advance(3)
        h.sleeps.release(.seconds(3))
        await waitUntil { h.model.issues.contains(.targetDidNotRespond(deviceID: "web", name: "Browser")) }
        await h.finish()
    }

    @Test func aCommandUsesTheServingServerAndFallsBackWhenThatServerIsUnreachable() async throws {
        let h = try Harness(first: [session(playing: false)], second: [session(server: "s2")])
        await h.activate()
        try h.connect()
        h.model.command(.setVolume(50))
        await waitUntil { h.commands.count == 1 }
        #expect(h.commands[0].url?.host() == "s2.example.com" && h.commands[0].url?.path == "/Sessions/s2-mac/Command")
        try h.socket("s2").drop()
        await waitUntil { h.model.issues.contains(.reconnecting(serverID: "s2", name: "Edinburgh")) }
        h.model.command(.playPause)
        await waitUntil { h.commands.count == 2 }
        #expect(h.commands[1].url?.host() == "s1.example.com" && h.commands[1].url?.path == "/Sessions/s1-mac/Playing/PlayPause")
        h.model.command(.audio(2))
        #expect(h.commands.count == 2 && h.model.state?.audio.isPending == false)
        await h.finish()
    }

    @Test func aPressAfterOneThatGotLostGoesOutWhileTheConnectionStands() async throws {
        let h = try Harness()
        await h.activate()
        try h.connect()
        await waitUntil { h.transport.requests.filter { $0.url?.path == "/GetUtcTime" }.count == 2 }
        h.backend.fail("s1")
        h.model.command(.nextTrack)
        await waitUntil { h.model.issues.contains(.targetDidNotRespond(deviceID: "mac", name: "Den")) }
        h.model.command(.playPause)
        await waitUntil { h.commands.count == 2 }
        #expect(h.commands.last?.url?.path == "/Sessions/s1-mac/Playing/PlayPause")
        await h.finish()
    }

    /// The next list, which brought the server back, can be ten seconds away. `elsewhere`: the device is on another server
    /// too, which takes the next one.
    @Test(arguments: [false, true]) func aPlayAfterOneThatGotLostGoesOut(elsewhere: Bool) async throws {
        let h = try Harness(second: elsewhere ? [session(server: "s2", playing: false)] : [])
        await h.activate()
        try h.connect()
        await waitUntil { h.transport.requests.filter { $0.url?.path == "/GetUtcTime" }.count == 2 }
        h.backend.fail("s1")
        #expect(h.model.play(movie()) == .sent)
        await waitUntil { h.model.issues.contains(.targetDidNotRespond(deviceID: "mac", name: "Den")) }
        #expect(h.model.play(movie()) == .sent)
        await waitUntil { h.commands.count == 2 }
        #expect(h.commands.last?.url?.path == (elsewhere ? "/Sessions/s2-mac/Playing" : "/Sessions/s1-mac/Playing"))
        await h.finish()
    }

    @Test func unsupportedControlsDoNothingAndStepsSendAnAbsoluteSeek() async throws {
        let h = try Harness(first: [session(commands: ["Play", "PlayState"])])
        await h.activate()
        h.model.command(.setVolume(50))
        #expect(h.commands.isEmpty && h.model.state?.volume.isPending == false)
        h.model.command(.rewind)
        await waitUntil { h.commands.count == 1 }
        #expect(h.commands[0].url?.path == "/Sessions/s1-mac/Playing/Seek")
        #expect(h.commands[0].url?.query == "seekPositionTicks=50000000")
        #expect(h.model.position(at: h.clock.now()) == 5 * tick)
        await h.finish()
    }

    @Test func aPlayToAClosedTargetFiresWhenItsSessionAppears() async throws {
        let h = try Harness()
        await h.activate()
        try h.push("s1", [])
        await waitUntil { h.model.targets.first?.isOpen == false }
        #expect(h.model.play(movie()) == .queued && h.model.queuedPlay.pending != nil)
        #expect(h.commands.isEmpty)
        try h.push("s2", [session(server: "s2", playing: false)])
        await waitUntil { h.commands.count == 1 }
        #expect(h.model.queuedPlay.pending == nil)
        #expect(h.commands[0].url?.path == "/Sessions/s2-mac/Playing")
        #expect(h.commands[0].url?.query?.contains("itemIds=s2-movie") == true)
        await h.finish()
    }

    @Test func aQueuedPlayExpiresAfterTwoMinutesAndCancelIsSilent() async throws {
        let h = try Harness()
        await h.activate()
        try h.push("s1", [])
        await waitUntil { h.model.targets.first?.isOpen == false }
        #expect(h.model.play(movie()) == .queued)
        await waitUntil { h.sleeps.waits.contains(.seconds(120)) }
        h.clock.advance(120)
        h.sleeps.release(.seconds(120))
        await waitUntil { h.model.queuedPlay.pending == nil }
        #expect(h.model.issues.contains(.queuedPlayExpired(deviceID: "mac", name: "Den")))
        #expect(h.commands.isEmpty)
        #expect(h.model.play(movie()) == .queued)
        h.model.cancelQueuedPlay()
        h.model.dismissIssue()
        #expect(h.model.queuedPlay.pending == nil && h.model.issues.isEmpty)
        await h.finish()
    }

    @Test func positionAtADateCountsFromTheListAndOptimisticPauseFreezesIt() async throws {
        let h = try Harness(first: [session(reportedAt: epoch.addingTimeInterval(25))], offset: 30)
        await h.activate()
        try h.connect()
        await waitUntil { h.model.offsets["s1"] == 30 }
        #expect(h.model.position(at: epoch.addingTimeInterval(2)) == 12 * tick)
        h.model.command(.playPause)
        #expect(h.model.position(at: epoch.addingTimeInterval(2)) == 10 * tick)
        await h.finish()
    }

    /// As a real server sends it: it moves the place on by itself, and the time of the last report stays. Counted from
    /// that time, the remote said 16 s when the film was 8 s in, and went back at each report.
    @Test func thePlaceIsTheTrueOneWhileTheServerMovesItOn() async throws {
        let h = try Harness(first: [session(playing: false, reportedAt: epoch.addingTimeInterval(-60))])
        await h.activate()
        try h.connect()
        await waitUntil { h.model.offsets["s1"] != nil }
        // The film starts at `epoch`, which some players say without a place, and is reported every ten seconds.
        var start = session(volume: 99)
        start["PlayState"] = ["IsPaused": false, "VolumeLevel": 99]
        try h.push("s1", [start])
        await waitUntil { h.model.state?.volume.value == 99 }
        for seconds in stride(from: 0, through: 20, by: 2) {
            let report = epoch.addingTimeInterval(Double(seconds / 10 * 10))
            try h.push("s1", [session(position: Int64(seconds) * tick, reportedAt: report, volume: seconds)])
            await waitUntil { h.model.state?.volume.value == seconds }
            #expect(h.model.position(at: h.clock.now()) == Int64(seconds) * tick)
            #expect(h.model.position(at: h.clock.now().addingTimeInterval(1)) == Int64(seconds + 1) * tick)
            h.clock.advance(2)
        }
        await h.finish()
    }

    /// It brings a list with this one's place as the server had it a second ago. The clock doesn't go back, and the
    /// intro was watched, not skipped.
    @Test func anotherDevicesReportChangesNothingHere() async throws {
        let h = try Harness(first: [session(position: 20 * tick), session("tv")])
        await h.activate()
        try h.connect()
        let mac = try #require(h.model.destinationTarget)
        await waitUntil {
            h.model.offsets["s1"] != nil && h.model.segments(for: mac).count == 1 && h.model.playingItems["mac"] != nil
        }
        h.clock.advance(9)
        try h.push("s1", [session(position: 28 * tick, volume: 41), session("tv", reportedAt: h.clock.now())])
        await waitUntil { h.model.state?.volume.value == 41 }
        #expect(h.model.position(at: h.clock.now()) == 29 * tick)
        #expect(h.model.presentation(for: mac, at: h.clock.now()).pill == .intro(endTicks: 30 * tick))
        await h.finish()
    }

    @Test func aPendingSeekHoldsTheReleasedPositionEvenWhenPlayingOrPaused() async throws {
        let h = try Harness(first: [session(reportedAt: epoch.addingTimeInterval(25))], offset: 30)
        await h.activate()
        try h.connect()
        await waitUntil { h.model.offsets["s1"] == 30 }
        h.model.command(.seek(ticks: 100 * tick))
        h.clock.advance(1)
        #expect(h.model.position(at: h.clock.now()) == 100 * tick)
        h.model.command(.playPause)
        #expect(h.model.position(at: h.clock.now().addingTimeInterval(10)) == 100 * tick)
        await h.finish()
    }

    @Test func stopHidesTheMiniPlayerAtOnceAndAnIdlePushConfirmsIt() async throws {
        let h = try Harness()
        await h.activate()
        h.model.command(.stop)
        #expect(h.model.state?.playing.value == false && h.model.state?.playing.isPending == true)
        #expect(h.model.miniPlayerTarget == nil)
        await waitUntil { h.commands.count == 1 }
        #expect(h.commands[0].url?.path == "/Sessions/s1-mac/Playing/Stop")
        h.clock.advance(1)
        try h.push("s1", [session(playing: false, reportedAt: h.clock.now())])
        await waitUntil { h.model.state?.playing.isPending == false }
        #expect(h.model.state?.playing.value == false && h.model.issues.isEmpty)
        await h.finish()
    }

    @Test func presentationUsesTheOptimisticStateAndSurvivesTheGapBetweenEpisodes() async throws {
        let h = try Harness()
        await h.activate()
        var target = try #require(h.model.destinationTarget)
        h.model.command(.seek(ticks: 70 * tick))
        h.model.command(.setVolume(60))
        let pending = h.model.presentation(for: target, at: epoch.addingTimeInterval(10))
        #expect(pending.position == 70 * tick && pending.volume == 60 && pending.playing)
        #expect(pending.controls == target.controls && pending.step == h.model.seekStep)
        h.model.command(.stop)
        #expect(!h.model.presentation(for: target, at: epoch).playing)
        try h.push("s1", [session(playing: false)])
        await waitUntil { h.model.destinationTarget?.nowPlayingItem == nil }
        target = try #require(h.model.destinationTarget)
        let idle = h.model.presentation(for: target, at: epoch)
        #expect(!idle.playing && idle.title == "Nothing Playing" && idle.controls.isEmpty && idle.menu.isEmpty)
        try h.push("s1", [session(position: 0)])
        await waitUntil { h.model.destinationTarget?.nowPlayingItem != nil }
        target = try #require(h.model.destinationTarget)
        #expect(h.model.presentation(for: target, at: epoch).playing)
        await h.finish()
    }

    @Test func presentationPrefersItsOwnFailureThenAConnectionIssueAndNeverAnotherTargetsFailure() async throws {
        let h = try Harness(first: [session(), session("tv")])
        await h.activate()
        try h.connect()
        await waitUntil { h.transport.requests.filter { $0.url?.path == "/GetUtcTime" }.count == 2 }
        let mac = try #require(h.model.destinationTarget)
        let tv = try #require(h.model.targets.first { $0.id == "tv" }?.target)
        h.model.command(.setVolume(60), for: tv)
        await waitUntil { h.sleeps.waits.contains(.seconds(3)) }
        h.clock.advance(3)
        h.sleeps.release(.seconds(3))
        let failure = RemoteModel.Issue.targetDidNotRespond(deviceID: "tv", name: "tv")
        await waitUntil { h.model.issues.contains(failure) }
        #expect(h.model.presentation(for: tv, at: h.clock.now()).issue == failure)
        #expect(h.model.presentation(for: mac, at: h.clock.now()).issue == nil)
        try h.socket("s1").drop()
        let connection = RemoteModel.Issue.reconnecting(serverID: "s1", name: "Bristol")
        await waitUntil { h.model.issues.contains(connection) }
        #expect(h.model.presentation(for: tv, at: h.clock.now()).issue == failure)
        #expect(h.model.presentation(for: mac, at: h.clock.now()).issue == connection)
        try h.socket("s2").drop()
        await waitUntil { h.model.issues.contains(.noServerReachable) }
        #expect(h.model.presentation(for: mac, at: h.clock.now()).issue == .noServerReachable)
        await h.finish()
    }

    @Test func presentationShowsOnlyItsOwnQueuedPlayExpiry() async throws {
        let h = try Harness(first: [session(), session("tv", playing: false)])
        await h.activate()
        let mac = try #require(h.model.destinationTarget)
        h.model.select(.target(deviceID: "tv"))
        try h.push("s1", [session()])
        await waitUntil { h.model.destinationTarget?.sessions.isEmpty == true }
        #expect(h.model.play(movie()) == .queued)
        await waitUntil { h.sleeps.waits.contains(.seconds(120)) }
        h.clock.advance(120)
        h.sleeps.release(.seconds(120))
        let expiry = RemoteModel.Issue.queuedPlayExpired(deviceID: "tv", name: "tv")
        await waitUntil { h.model.issues.contains(expiry) }
        let tv = try #require(h.model.destinationTarget)
        #expect(h.model.presentation(for: tv, at: h.clock.now()).issue == expiry)
        #expect(h.model.presentation(for: mac, at: h.clock.now()).issue == nil)
        await h.finish()
    }

    /// Where a title was left may be known only to a server that doesn't answer in time: another player starts there all
    /// the same.
    @Test func anOtherPlayerResumesWhereAServerThatDoesNotAnswerLeftIt() async throws {
        var web = session("web", playing: false)
        web["Client"] = "Jellyfin Web"
        let h = try Harness(first: [web])
        h.backend.respond(path: "/Items/s2-movie", status: 503)
        await h.activate()
        let target = try #require(h.model.targets.first { $0.id == "web" }?.target)
        let left = movie().updatingUserData { $0.playbackPositionTicks = 600 * tick }
        let item = MergedItem(id: "movie", copies: [movie().copies[0], left.copies[1]])
        #expect(await h.model.playFromLibrary(item, on: target) == .sent)
        await waitUntil { !h.commands.isEmpty }
        #expect(h.commands.first?.url?.path == "/Sessions/s1-web/Playing")
        #expect(h.commands.first?.url?.query()?.contains("startPositionTicks=\(600 * tick)") == true)
        await h.finish()
    }

    /// Siri's and a shortcut's Play take the title from the lists in memory, which can be days old, and another Kinofin
    /// starts where it is told: the place it was left at since was lost. A tile's Play asks nothing first, as ever.
    @Test(arguments: [true, false]) func aTitleFromAnOldListPlaysFromWhereItWasLeftSince(mayBeOld: Bool) async throws {
        let h = try Harness(first: [session(playing: false)])
        await h.activate()
        h.backend.leave("s1-movie", at: 4_200 * tick)
        #expect(await h.model.playFromLibrary(movie(), mayBeOld: mayBeOld) == .sent)
        await waitUntil { !h.commands.isEmpty }
        let start = mayBeOld ? 4_200 * tick : 0
        #expect(h.commands.first?.url?.path == "/Sessions/s1-mac/Playing")
        #expect(h.commands.first?.url?.query()?.contains("startPositionTicks=\(start)") == true)
        #expect(h.transport.requests.contains { $0.url?.path == "/Items/s1-movie" } == mayBeOld)
        await h.finish()
        // Said in the iPhone's part, which these tests don't build.
        let app = "../../Sources/KinofinTouch"
        #expect(try lines(in: app, skipping: nil) { $0.contains("mayBeOld: true") }.count == 1)
    }

    @Test func anOtherPlayerLeavesTheListWhenItsSessionDisappears() async throws {
        var other = session("other")
        other["Client"] = "Jellyfin Web"
        let h = try Harness(first: [session(), other])
        await h.activate()
        #expect(h.model.targets.contains { $0.id == "other" })
        try h.push("s1", [session()])
        await waitUntil { !h.model.targets.contains { $0.id == "other" } }
        #expect(h.model.destinationTarget?.deviceID == "mac")
        await h.finish()
    }

    @Test func nowPlayingLoadsSegmentsOnceAndUsesTheServingServersPictureAndChapters() async throws {
        let h = try Harness(first: [session(playing: false)], second: [session(server: "s2")])
        await h.activate()
        let target = try #require(h.model.destinationTarget)
        await waitUntil { h.model.playingItems["mac"] != nil && h.model.segments(for: target).count == 1 }
        let values = h.model.presentation(for: target, at: h.clock.now())
        #expect(values.picture?.url?.host() == "s2.example.com")
        #expect(values.picture?.value(forHTTPHeaderField: "Authorization") == h.model.servers[1].client.identity.authorization(token: "token"))
        #expect(values.chapters.map(\.startPositionTicks) == [0, 20 * tick])
        #expect(values.pill == .intro(endTicks: 30 * tick))
        let request = try #require(h.transport.requests.first { $0.url?.path == "/MediaSegments/s2-movie" })
        #expect(request.url?.host() == "s2.example.com")
        #expect(request.value(forHTTPHeaderField: "Authorization") == h.model.servers[1].client.identity.authorization(token: "token"))
        try h.push("s2", [session(server: "s2", volume: 41)])
        await waitUntil { h.model.state?.volume.value == 41 }
        #expect(h.transport.requests.filter { $0.url?.path == "/MediaSegments/s2-movie" }.count == 1)
        h.model.command(try #require(values.pill).command)
        await waitUntil { h.commands.count == 1 }
        #expect(h.commands.first?.url?.path == "/Sessions/s2-mac/Playing/Seek")
        let seek = try #require(h.commands.first?.url)
        #expect(URLComponents(url: seek, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == String(30 * tick))
        var next = session(server: "s2")
        next["NowPlayingItem"] = ["Id": "next", "Name": "Next"]
        try h.push("s2", [next])
        await waitUntil { h.transport.requests.contains { $0.url?.path == "/MediaSegments/next" } }
        await h.finish()
    }

    @Test func failedSegmentsStayOptionalAndDoNotRaiseAnIssueOrRetryOnPushes() async throws {
        let h = try Harness()
        h.backend.respond(path: "/MediaSegments/s1-movie", status: 500)
        await h.activate()
        await waitUntil { h.model.playingItems["mac"] != nil && h.transport.requests.contains { $0.url?.path == "/MediaSegments/s1-movie" } }
        let target = try #require(h.model.destinationTarget)
        #expect(h.model.presentation(for: target, at: h.clock.now()).pill == nil && h.model.issues.isEmpty)
        try h.push("s1", [session(volume: 42)])
        await waitUntil { h.model.state?.volume.value == 42 }
        #expect(h.transport.requests.filter { $0.url?.path == "/MediaSegments/s1-movie" }.count == 1)
        #expect(h.model.issues.isEmpty)
        await h.finish()
    }

    @Test func theMiniPlayerCommandsItsTargetWithoutChangingTheDestination() async throws {
        let h = try Harness(first: [session(), session("tv", position: 80 * tick)])
        await h.activate()
        let tv = try #require(h.model.targets.first { $0.id == "tv" }?.target)
        h.model.select(.phone)
        h.model.command(.playPause, for: tv)
        #expect(h.model.destination == .phone)
        #expect(h.model.state(for: tv)?.paused.value == true)
        #expect(h.model.miniPlayerTarget?.deviceID == "tv")
        await waitUntil { h.commands.count == 1 }
        #expect(h.commands[0].url?.path == "/Sessions/s1-tv/Playing/PlayPause")
        await h.finish()
    }

    @Test func aStepForAnotherTargetUsesThatTargetsPositionAndTheSetting() async throws {
        let h = try Harness(first: [session(), session("tv", position: 80 * tick)])
        await h.activate()
        let tv = try #require(h.model.targets.first { $0.id == "tv" }?.target)
        h.defaults.set(10, forKey: Preferences.Key.seekStep.rawValue)
        #expect(h.model.seekStep == 10)
        h.model.command(.rewind, for: tv)
        #expect(h.model.state(for: tv)?.position.value == 70 * tick)
        #expect(h.model.destination == .target(deviceID: "mac"))
        await h.finish()
    }

    @Test func theMiniPlayerFollowsTheLastCommandedOfTwoPlayingTargets() async throws {
        let h = try Harness(first: [session(), session("tv")])
        await h.activate()
        #expect(h.model.miniPlayerTarget?.deviceID == "mac")
        h.model.select(.target(deviceID: "tv"))
        h.model.command(.toggleMute)
        #expect(h.model.miniPlayerTarget?.deviceID == "tv")
        h.model.select(.target(deviceID: "mac"))
        h.model.command(.setVolume(50))
        #expect(h.model.miniPlayerTarget?.deviceID == "mac")
        await h.finish()
    }

    @Test func leavingTheForegroundStopsSocketsAndReturningKeepsTheDestinationAndRefreshes() async throws {
        let h = try Harness()
        await h.activate()
        try h.connect()
        await waitUntil { h.sockets.opened.allSatisfy { !$0.sent.isEmpty } }
        let state = h.model.state
        await h.model.setActive(false)
        #expect(h.sockets.opened.allSatisfy { $0.isClosed && $0.sent.last == #"{"MessageType":"SessionsStop"}"# })
        #expect(h.model.state == state && h.model.destination == .target(deviceID: "mac"))
        try h.backend.set("s1", sessions: [session(volume: 70)])
        await h.model.setActive(true)
        #expect(h.model.state?.volume.value == 70)
        #expect(h.sockets.opened.count == 4 && h.model.destination == .target(deviceID: "mac"))
        await h.finish()
    }

    @Test func theDestinationIsRestoredAndReplacingAccountsStopsOldSockets() async throws {
        let h = try Harness()
        await h.activate()
        let restored = RemoteModel(
            servers: [], open: h.sockets.open, sleep: h.sleeps.sleep, now: h.clock.now, defaults: h.defaults)
        #expect(restored.destination == .target(deviceID: "mac") && restored.targets.first?.isOpen == false)
        await h.model.replaceServers([])
        #expect(h.sockets.opened.allSatisfy { $0.isClosed })
        #expect(h.model.destination == .target(deviceID: "mac") && h.model.targets.first?.isOpen == false)
        #expect(h.model.state == nil)
        await h.finish()
    }

    @Test func failedServersExposeTheNoServerReachableFact() async throws {
        let h = try Harness()
        h.backend.fail("s1")
        h.backend.fail("s2")
        await h.activate()
        #expect(h.model.issues == [.noServerReachable])
        await h.finish()
    }
}

@MainActor @Suite struct RemoteModelMoveTests {
    private func start(_ h: Harness) async throws -> RemoteTarget {
        await h.activate()
        await waitUntil { h.model.playingItems["mac"] != nil }
        _ = try #require(h.model.playingItems["mac"])
        let source = try #require(h.model.destinationTarget)
        h.model.choose(.target(deviceID: "tv"), from: source)
        await waitUntil { h.commands.count == 1 && h.sleeps.waits.contains(.seconds(1.5)) }
        try #require(h.commands.count == 1)
        return source
    }

    private func pause(_ h: Harness, at position: Int64 = 100 * tick) async throws {
        h.clock.advance(0.5)
        try h.push("s1", [session(paused: true, position: position, reportedAt: h.clock.now()), session("tv", playing: false)])
        await waitUntil { h.commands.count == 2 && h.sleeps.waits.contains(.seconds(10)) }
        try #require(h.commands.count == 2)
    }

    private func confirm(_ h: Harness, server: String = "s1") throws {
        h.clock.advance(0.1)
        var sessions = [session("tv", server: server, position: 98 * tick, reportedAt: h.clock.now())]
        if server == "s1" { sessions.append(session(paused: true, position: 100 * tick, reportedAt: h.clock.now())) }
        try h.push(server, sessions)
    }

    private func query(_ request: URLRequest) -> [String: String] {
        Dictionary(uniqueKeysWithValues: (URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }

    @Test func aMovePausesPlaysTwoSecondsBackThenMessagesAndStopsInOrder() async throws {
        let h = try Harness(first: [session(position: 90 * tick), session("tv", playing: false)])
        let source = try await start(h)
        #expect(h.model.destination == .target(deviceID: "tv"))
        #expect(h.defaults.string(forKey: Preferences.Key.lastRemoteDestination.rawValue) == "tv")
        let moving = h.model.presentation(for: source, at: h.clock.now())
        #expect(moving.isMoving && moving.paused && moving.deviceName == "tv" && moving.title == "Movie")
        #expect(h.model.miniPlayerTarget?.id == "mac")
        try await pause(h)
        #expect(h.commands.map { $0.url!.path } == ["/Sessions/s1-mac/Playing/Pause", "/Sessions/s1-tv/Playing"])
        #expect(query(h.commands[1]) == ["playCommand": "PlayNow", "itemIds": "s1-movie", "startPositionTicks": String(98 * tick)])
        #expect(h.model.presentation(for: source, at: h.clock.now()).position == 100 * tick)
        try confirm(h)
        await waitUntil { h.model.move == nil && h.commands.count == 4 }
        #expect(h.commands.map { $0.url!.path } == [
            "/Sessions/s1-mac/Playing/Pause", "/Sessions/s1-tv/Playing", "/Sessions/s1-mac/Message", "/Sessions/s1-mac/Playing/Stop",
        ])
        try #require(h.commands.count == 4)
        let body = try #require(h.commands[2].httpBody)
        #expect(try JSONSerialization.jsonObject(with: body) as? [String: String] == ["Header": "Kinofin", "Text": "Now playing on tv"])
        #expect(h.model.destination == .target(deviceID: "tv") && h.model.miniPlayerTarget?.id == "tv")
        let destination = try #require(h.model.destinationTarget)
        let playing = h.model.presentation(for: destination, at: h.clock.now())
        #expect(!playing.isMoving && playing.playing && !playing.paused && playing.title == moving.title)
        #expect(h.model.issues.isEmpty)
        await h.finish()
    }

    @Test func noPauseConfirmationUsesTheExtrapolatedPositionAfterOneAndAHalfSeconds() async throws {
        let h = try Harness(first: [session(position: 90 * tick), session("tv", playing: false)])
        await h.activate()
        try h.connect()
        await waitUntil { h.model.position(at: epoch.addingTimeInterval(1)) == 91 * tick && h.model.playingItems["mac"] != nil }
        let source = try #require(h.model.destinationTarget)
        h.model.choose(.target(deviceID: "tv"), from: source)
        await waitUntil { h.sleeps.waits.contains(.seconds(1.5)) }
        h.clock.advance(1.5)
        h.sleeps.release(.seconds(1.5))
        await waitUntil { h.commands.count == 2 }
        try #require(h.commands.count == 2)
        #expect(query(h.commands[1])["startPositionTicks"] == String(Int64(89.5 * Double(tick))))
        await h.finish()
    }

    /// The move didn't happen: the source plays on from where it paused.
    @Test func anUnconfirmedMoveReturnsThePointerAndResumesTheSource() async throws {
        let h = try Harness(first: [session(), session("tv", playing: false)])
        let source = try await start(h)
        try await pause(h)
        h.clock.advance(10)
        h.sleeps.release(.seconds(10))
        await waitUntil { h.model.move == nil && h.commands.count == 3 }
        #expect(h.commands.last?.url?.path == "/Sessions/s1-mac/Playing/PlayPause" && h.model.destination == .target(deviceID: "mac"))
        #expect(h.model.state?.paused.value == false)
        #expect(h.defaults.string(forKey: Preferences.Key.lastRemoteDestination.rawValue) == "mac")
        #expect(h.model.presentation(for: source, at: h.clock.now()).issue == .targetDidNotRespond(deviceID: "tv", name: "tv"))
        await h.finish()
    }

    @Test func anotherTitleOrAnotherDevicesPushDoesNotConfirmTheDestination() async throws {
        let h = try Harness(first: [session(), session("tv", playing: false)])
        _ = try await start(h)
        try await pause(h)
        var wrong = session("tv", reportedAt: h.clock.now())
        wrong["NowPlayingItem"] = ["Id": "another-movie", "Name": "Another Movie"]
        try h.push("s1", [session(paused: true, position: 100 * tick, reportedAt: h.clock.now()), wrong, session("ipad", reportedAt: h.clock.now())])
        await waitUntil { h.model.targets.first { $0.id == "tv" }?.target.nowPlayingItem?.id == "another-movie" }
        #expect(h.commands.count == 2 && h.model.move != nil)
        h.clock.advance(10)
        h.sleeps.release(.seconds(10))
        // The third tells the source to play on: it leaves a moment after the move has ended.
        await waitUntil { h.model.move == nil && h.commands.count == 3 }
        #expect(h.commands.last?.url?.path == "/Sessions/s1-mac/Playing/PlayPause")
        #expect(h.model.destination == .target(deviceID: "mac"))
        await h.finish()
    }

    @Test func aFailedMessageDoesNotPreventTheStop() async throws {
        let h = try Harness(first: [session(), session("tv", playing: false)])
        h.backend.respond(path: "/Sessions/s1-mac/Message", status: 500)
        _ = try await start(h)
        try await pause(h)
        try confirm(h)
        await waitUntil { h.model.move == nil && h.commands.count == 4 }
        #expect(h.commands.last?.url?.path == "/Sessions/s1-mac/Playing/Stop")
        #expect(h.model.destination == .target(deviceID: "tv") && h.model.issues.isEmpty)
        await h.finish()
    }

    @Test func aSecondMoveAndCommandsForEitherDeviceAreIgnoredWhileMoving() async throws {
        let h = try Harness(first: [session(), session("tv", playing: false), session("ipad", playing: false)])
        let source = try await start(h)
        let tv = try #require(h.model.destinationTarget)
        h.model.choose(.target(deviceID: "ipad"), from: source)
        h.model.command(.playPause, for: source)
        h.model.command(.playPause, for: tv)
        #expect(h.commands.count == 1 && h.model.destination == .target(deviceID: "tv"))
        #expect(h.model.state(for: source)?.paused.isPending == false)
        #expect(h.model.state(for: tv)?.paused.isPending == false)
        await h.finish()
    }

    @Test func leavingMidMoveAbandonsItQuietlyAndDoesNotRetryOnReturn() async throws {
        let h = try Harness(first: [session(), session("tv", playing: false)])
        _ = try await start(h)
        try await pause(h)
        await h.model.setActive(false)
        #expect(h.model.move == nil && h.model.issues.isEmpty && h.commands.count == 2)
        try confirm(h)
        h.clock.advance(10)
        h.sleeps.release(.seconds(10))
        await h.model.setActive(true)
        #expect(h.commands.count == 2 && h.model.move == nil)
        await h.finish()
    }

    /// The network is another with a move under way: each server gets a new connection at once, and the move goes on.
    @Test func anotherNetworkConnectsAnewAndTheMoveGoesOn() async throws {
        let h = try Harness(first: [session(), session("tv", playing: false)])
        _ = try await start(h)
        try h.connect()
        let old = h.sockets.opened
        h.model.reconnect()
        await waitUntil { h.sockets.opened.count == old.count + 2 }
        #expect(old.count == 2 && old.allSatisfy(\.isClosed))
        try h.connect()
        try await pause(h)
        try confirm(h)
        await waitUntil { h.model.move == nil && h.commands.count == 4 }
        #expect(h.model.destination == .target(deviceID: "tv") && h.model.issues.isEmpty)
        await h.finish()
    }

    @Test func choosingWithNothingPlayingOrChoosingThePhoneOnlySelects() async throws {
        let h = try Harness(first: [session(playing: false), session("tv", playing: false)])
        await h.activate()
        let source = try #require(h.model.destinationTarget)
        h.model.choose(.target(deviceID: "tv"), from: source)
        #expect(h.model.destination == .target(deviceID: "tv") && h.commands.isEmpty && h.model.move == nil)
        try h.push("s1", [session(), session("tv", playing: false)])
        await waitUntil { h.model.targets.first { $0.id == "mac" }?.target.nowPlayingItem != nil }
        let playing = try #require(h.model.targets.first { $0.id == "mac" }?.target)
        h.model.choose(.phone, from: playing)
        #expect(h.model.destination == .phone && h.commands.isEmpty && h.model.move == nil)
        await h.finish()
    }

    @Test func aFailedPauseNamesTheSourceAndSendsNothingElse() async throws {
        let h = try Harness(first: [session(), session("tv", playing: false)])
        h.backend.respond(path: "/Sessions/s1-mac/Playing/Pause", status: 404)
        await h.activate()
        await waitUntil { h.model.playingItems["mac"] != nil }
        let source = try #require(h.model.destinationTarget)
        h.model.choose(.target(deviceID: "tv"), from: source)
        await waitUntil { h.model.move == nil }
        #expect(h.commands.count == 1 && h.model.destination == .target(deviceID: "mac"))
        #expect(h.model.issues.contains(.targetDidNotRespond(deviceID: "mac", name: "Den")))
        await h.finish()
    }

    /// The source plays on where it paused, and is never stopped.
    @Test func aFailedPlayResumesTheSourceAndNeverStopsIt() async throws {
        let h = try Harness(first: [session(), session("tv", playing: false)])
        h.backend.respond(path: "/Sessions/s1-tv/Playing", status: 404)
        _ = try await start(h)
        h.clock.advance(0.5)
        try h.push("s1", [session(paused: true, position: 100 * tick, reportedAt: h.clock.now()), session("tv", playing: false)])
        await waitUntil { h.model.move == nil && h.commands.count == 3 }
        #expect(h.commands.last?.url?.path == "/Sessions/s1-mac/Playing/PlayPause" && h.model.state?.paused.value == false)
        #expect(!h.commands.contains { $0.url?.path == "/Sessions/s1-mac/Playing/Stop" })
        #expect(h.model.destination == .target(deviceID: "mac"))
        #expect(h.model.issues.contains(.targetDidNotRespond(deviceID: "tv", name: "tv")))
        await h.finish()
    }

    /// Jellyfin's app for Fire TV and Android TV starts a paused title when it is sent a Pause.
    @Test func aPausedSourceIsNeitherPausedForAMoveNorStartedByOneThatFails() async throws {
        let h = try Harness(first: [session(paused: true, position: 100 * tick), session("tv", playing: false)])
        h.backend.respond(path: "/Sessions/s1-tv/Playing", status: 404)
        await h.activate()
        await waitUntil { h.model.playingItems["mac"] != nil }
        let source = try #require(h.model.destinationTarget)
        h.model.choose(.target(deviceID: "tv"), from: source)
        await waitUntil { h.sleeps.waits.contains(.seconds(1.5)) }
        h.clock.advance(1.5)
        h.sleeps.release(.seconds(1.5))
        await waitUntil { h.model.move == nil }
        #expect(h.commands.map { $0.url!.path } == ["/Sessions/s1-tv/Playing"] && h.model.state?.paused.value == true)
        #expect(query(h.commands[0])["startPositionTicks"] == String(98 * tick))
        await h.finish()
    }

    @Test func anUnresolvedTitleWaitsAfterPausingAndAFailedResolutionNeverPlays() async throws {
        let resolution = Sleeps()
        let h = try Harness(first: [session(), session("tv", playing: false)], resolveTitle: { _, _ in
            try await resolution.sleep(.seconds(999))
            throw JellyfinError.unreachable
        })
        await h.activate()
        let source = try #require(h.model.destinationTarget)
        h.model.choose(.target(deviceID: "tv"), from: source)
        await waitUntil { h.commands.count == 1 && h.sleeps.waits.contains(.seconds(1.5)) && resolution.waits.contains(.seconds(999)) }
        h.clock.advance(1.5)
        h.sleeps.release(.seconds(1.5))
        await waitUntil { !h.sleeps.waits.contains(.seconds(1.5)) }
        #expect(h.model.move != nil && h.commands.count == 1)
        resolution.release(.seconds(999))
        // Paused for the move that couldn't happen: it plays on.
        await waitUntil { h.model.move == nil && h.commands.count == 2 }
        #expect(h.commands.last?.url?.path == "/Sessions/s1-mac/Playing/PlayPause" && h.model.state?.paused.value == false)
        #expect(h.model.destination == .target(deviceID: "mac"))
        #expect(h.model.issues.contains(.targetDidNotRespond(deviceID: "tv", name: "tv")))
        await h.finish()
    }

    @Test func aTitleAlreadyKnownToBeUnresolvableDoesNotPauseAgainOrChangeThePointer() async throws {
        let resolution = Sleeps()
        let h = try Harness(first: [session(), session("tv", playing: false)], resolveTitle: { _, _ in
            try await resolution.sleep(.seconds(999))
            throw JellyfinError.decoding
        })
        await h.activate()
        let source = try #require(h.model.destinationTarget)
        h.model.choose(.target(deviceID: "tv"), from: source)
        await waitUntil { h.commands.count == 1 && resolution.waits.contains(.seconds(999)) }
        resolution.release(.seconds(999))
        // All the first choice sends has gone out, its Play On and the title's intro too: a late one counted as the second's.
        await waitUntil { h.model.move == nil && h.commands.count == 2 && h.model.segments(for: source).count == 1 }
        let sent = h.transport.requests.count
        h.model.dismissIssue()
        h.model.choose(.target(deviceID: "tv"), from: source)
        #expect(h.model.move == nil && h.model.destination == .target(deviceID: "mac"))
        #expect(h.transport.requests.count == sent)
        #expect(h.model.issues == [.targetDidNotRespond(deviceID: "tv", name: "tv")])
        await h.finish()
    }

    @Test func aMoveWaitsForTheResolverAndThenUsesTheHeldPausePosition() async throws {
        let resolution = Sleeps()
        let h = try Harness(first: [session(), session("tv", playing: false)], resolveTitle: { _, _ in
            try await resolution.sleep(.seconds(999))
            return movie()
        })
        await h.activate()
        let source = try #require(h.model.destinationTarget)
        h.model.choose(.target(deviceID: "tv"), from: source)
        await waitUntil { h.sleeps.waits.contains(.seconds(1.5)) && resolution.waits.contains(.seconds(999)) }
        h.clock.advance(0.5)
        try h.push("s1", [session(paused: true, position: 100 * tick, reportedAt: h.clock.now()), session("tv", playing: false)])
        await waitUntil { h.model.move?.positionTicks == 100 * tick }
        #expect(h.commands.count == 1 && h.model.move != nil)
        resolution.release(.seconds(999))
        await waitUntil { h.commands.count == 2 && h.sleeps.waits.contains(.seconds(10)) }
        try #require(h.commands.count == 2)
        #expect(query(h.commands[1])["startPositionTicks"] == String(98 * tick))
        await h.finish()
    }

    @Test func theDefaultResolverBuildsOneCopyAndOnlyRefetchesWhenThePlayingItemChanges() async throws {
        let h = try Harness()
        await h.activate()
        await waitUntil { h.model.playingItems["mac"] != nil }
        let item = try #require(h.model.playingItems["mac"])
        #expect(item.copies.count == 1 && item.copies[0].serverID == "s1" && item.copies[0].item.id == "s1-movie")
        let request = try #require(h.transport.requests.first { $0.url?.path == "/Items/s1-movie" })
        #expect(query(request)["userId"] == "u1")
        try h.push("s1", [session(volume: 42)])
        await waitUntil { h.model.state?.volume.value == 42 }
        #expect(h.transport.requests.filter { $0.url?.path == "/Items/s1-movie" }.count == 1)
        var next = session()
        next["NowPlayingItem"] = ["Id": "next", "Name": "Next"]
        try h.push("s1", [next])
        await waitUntil { h.model.playingItems["mac"]?.copies.first?.item.id == "next" }
        await h.finish()
    }

    @Test func anInjectedMergedTitleLetsTheMoveUseTheDestinationsOtherServer() async throws {
        let h = try Harness(first: [session()], second: [session("tv", server: "s2", playing: false)], resolveTitle: { _, _ in movie() })
        _ = try await start(h)
        let tv = try #require(h.model.destinationTarget)
        #expect(h.model.deviceRows(source: h.model.move?.source, idiom: .phone).first { $0.destination == .target(deviceID: "tv") }?.isEnabled == true)
        h.clock.advance(0.5)
        try h.push("s1", [session(paused: true, position: 100 * tick, reportedAt: h.clock.now())])
        await waitUntil { h.commands.count == 2 && h.sleeps.waits.contains(.seconds(10)) }
        #expect(h.commands[1].url?.host() == "s2.example.com" && h.commands[1].url?.path == "/Sessions/s2-tv/Playing")
        #expect(query(h.commands[1])["itemIds"] == "s2-movie")
        try confirm(h, server: "s2")
        await waitUntil { h.model.move == nil && h.commands.count == 4 }
        #expect(h.model.destination == .target(deviceID: tv.id))
        await h.finish()
    }
}

@MainActor @Suite struct PhoneMoveTests {
    /// What holds the app awake now, of `counted`.
    private let awake = Locked(0)
    private func counted(_ playback: TouchPlayback) {
        playback.staysAwake = { [awake] in
            awake.value += 1
            return { awake.value -= 1 }
        }
    }
    private func local(_ h: Harness) -> (TouchPlayback, TouchPlayerModel) {
        var item = BaseItem(id: "s1-movie", name: "Movie", serverID: "s1", type: "Movie")
        item.runTimeTicks = 1_000 * tick
        let copy = PlayableCopy(serverID: "s1", serverName: "Bristol", itemID: item.id,
            source: MediaSource(id: "source", container: "mp4", supportsDirectPlay: true))
        let model = TouchPlayerModel(copy: copy, item: item, client: h.model.servers[0].client, start: .resume(nil),
            prefs: Preferences(defaults: h.defaults))
        model.freeze(time: 600, duration: 1_000, buffered: 650, chapters: [], playing: true)
        let playback = TouchPlayback(); playback.show(model)
        return (playback, model)
    }
    @Test func aPhoneMoveClosesOnlyAfterTheDestinationPushAndSendsNoSourceOrTracks() async throws {
        let h = try Harness(first: [session(), session("tv", playing: false)])
        await h.activate(); try h.connect()
        await waitUntil { h.model.targets.count == 2 }
        let target = try #require(h.model.targets.first { $0.id == "tv" }?.target)
        let (playback, player) = local(h)
        let moving = Task { await playback.move(to: target, remote: h.model) }
        await waitUntil { h.commands.count == 1 }
        #expect(playback.player === player && !player.isPlaying)
        let query = try #require(URLComponents(url: h.commands[0].url!, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(query.first { $0.name == "startPositionTicks" }?.value == String(598 * tick))
        #expect(!query.contains { ["mediaSourceId", "audioStreamIndex", "subtitleStreamIndex"].contains($0.name) })
        try h.push("s1", [session(), session("tv", paused: false, position: 598 * tick, reportedAt: Date().addingTimeInterval(60))])
        await moving.value
        #expect(playback.player == nil && playback.moveIssue == nil && h.model.destination == .target(deviceID: "tv"))
        await h.finish()
    }
    /// Locked before the TV has said that it plays, the iPhone hears nothing of it, and its server is asked. The film played
    /// there and stood paused here, and nothing said so. `plays`: the TV does; if not, it is said, and the film stays here.
    /// iOS is asked to leave the app running until then. The other server is asleep: each look waited for its ten seconds
    /// too, the only one came too early, and the film played in both places.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func aPhoneMoveIsFinishedBehindTheLockScreen(plays: Bool) async throws {
        let h = try Harness(first: [session(), session("tv", playing: false)])
        await h.activate(); try h.connect()
        await waitUntil { h.model.targets.count == 2 && h.model.offsets["s1"] != nil }
        let target = try #require(h.model.targets.first { $0.id == "tv" }?.target)
        let (playback, player) = local(h)
        counted(playback)
        let moving = Task { await playback.move(to: target, remote: h.model) }
        await waitUntil { h.commands.count == 1 }
        #expect(awake.value == 1)
        h.gate.hold { $0.url?.host() == "s2.example.com" }
        func looks() -> Int { h.transport.requests.count { $0.url?.path == "/Sessions" } }
        let before = looks()
        await h.model.setActive(false)
        await waitUntil { looks() > before }
        #expect(playback.moving && playback.player === player)
        if plays {
            let tv = session("tv", paused: false, position: 598 * tick, reportedAt: Date().addingTimeInterval(60))
            try h.backend.set("s1", sessions: [session(), tv])
        }
        await moving.value
        h.gate.open()
        #expect((playback.player == nil) == plays && playback.moveIssue == (plays ? nil : "tv didn’t respond."))
        #expect(h.model.destination == .target(deviceID: plays ? "tv" : "mac") && awake.value == 0)
        await h.finish()
    }
    /// The server's clock is read once, as the connection is made. That answer lost, nothing it said of a TV counted, and
    /// no film could be moved until the app was opened again.
    @Test(.timeLimit(.minutes(1))) func aPhoneMoveReadsTheClockItLacks() async throws {
        let h = try Harness(first: [session(), session("tv", playing: false)])
        h.backend.respond(path: "/GetUtcTime", status: 500)
        await h.activate()
        try h.connect()
        await waitUntil {
            h.model.targets.count == 2 && h.transport.requests.contains { $0.url?.path == "/GetUtcTime" }
        }
        let target = try #require(h.model.targets.first { $0.id == "tv" }?.target)
        let (playback, _) = local(h)
        #expect(h.model.offsets["s1"] == nil)
        h.backend.respond(path: "/GetUtcTime", status: nil)
        let moving = Task { await playback.move(to: target, remote: h.model) }
        await waitUntil { h.commands.count == 1 }
        let tv = session("tv", paused: false, position: 598 * tick, reportedAt: Date().addingTimeInterval(60))
        try h.push("s1", [session(), tv])
        await moving.value
        #expect(playback.player == nil && playback.moveIssue == nil && h.model.destination == .target(deviceID: "tv"))
        await h.finish()
    }
    /// The tests' player has no engine to start again, so it stays paused here; a real one plays on (`resumeAfterMove`).
    @Test func anUnansweredPhoneMoveSaysSo() async throws {
        let h = try Harness(first: [session(), session("tv", playing: false)])
        await h.activate(); try h.connect()
        await waitUntil { h.model.targets.count == 2 }
        let target = try #require(h.model.targets.first { $0.id == "tv" }?.target)
        let (playback, player) = local(h)
        await playback.move(to: target, remote: h.model)
        #expect(playback.player === player && !player.isPlaying)
        #expect(playback.moveIssue?.contains("didn’t respond") == true)
        await h.finish()
    }
    /// Asked before pausing: a device that can't take the title never stops what plays here.
    @Test func aPhoneMoveToADeviceThatCantPlayNeverPauses() async throws {
        let h = try Harness(first: [session(), session("tv", playing: false, plays: ["Audio"])])
        await h.activate(); try h.connect()
        await waitUntil { h.model.targets.count == 2 }
        let target = try #require(h.model.targets.first { $0.id == "tv" }?.target)
        let (playback, player) = local(h)
        await playback.move(to: target, remote: h.model)
        #expect(player.isPlaying && h.commands.isEmpty)
        #expect(playback.moveIssue == "tv can’t play this title.")
        await h.finish()
    }
    /// Jellyfin's app for Fire TV and Android TV starts a paused title when it is sent a Pause.
    @Test func aPausedTitleMovesHereWithoutAPause() async throws {
        let h = try Harness(first: [session("tv", paused: true, position: 100 * tick, reportedAt: Date().addingTimeInterval(60))])
        await h.activate(); try h.connect()
        await waitUntil { h.model.playingItems["tv"] != nil }
        let source = try #require(h.model.targets.first { $0.id == "tv" }?.target)
        let playback = TouchPlayback()
        let pulling = Task {
            await playback.pull(from: source, remote: h.model, display: DisplayCapabilities(supportsHDR: false, maxHeight: 1080),
                prefs: Preferences(defaults: h.defaults))
        }
        await waitUntil { playback.player != nil }
        #expect(playback.player != nil && !h.commands.contains { $0.url?.path == "/Sessions/s1-tv/Playing/Pause" })
        pulling.cancel()
        await playback.close()
        await pulling.value
        await h.finish()
    }
    /// The TV's film, paused there and on its way here. The TV is the chosen device until then, and iOS is asked to leave
    /// the app running: nothing plays here yet, and locked it stood still with the film paused on the TV.
    private func pulled(holding: Bool) async throws -> (Harness, TouchPlayback, Task<Void, Never>) {
        let paused = session("tv", paused: true, position: 100 * tick, reportedAt: Date().addingTimeInterval(60))
        let h = try Harness(first: [paused])
        if holding { h.gate.hold { Fixture.isPlaybackInfo($0) } }
        await h.activate()
        try h.connect()
        await waitUntil { h.model.playingItems["tv"] != nil }
        h.model.select(.target(deviceID: "tv"))
        let source = try #require(h.model.destinationTarget)
        let (playback, prefs) = (TouchPlayback(), Preferences(defaults: h.defaults))
        counted(playback)
        let pulling = Task {
            await playback.pull(
                from: source, remote: h.model, display: DisplayCapabilities(supportsHDR: false, maxHeight: 1080),
                prefs: prefs)
        }
        if holding {
            await h.gate.untilHeld()
            #expect(awake.value == 1)
        }
        return (h, playback, pulling)
    }
    /// Its player says why itself, with Try Again: closed as one that didn't respond, it took that away. This iPhone stays
    /// the chosen device, for Try Again and for the next title. `away`: the iPhone is locked before the server
    /// has said how it plays. That ended the move, the opening with it, and the spinner never stopped.
    @Test(arguments: [false, true]) func aTitleThatCantPlayHereIsLeftToItsPlayer(away: Bool) async throws {
        let (h, playback, pulling) = try await pulled(holding: away)
        if away {
            await h.model.setActive(false)
            for _ in 0..<50 { await Task.yield() }
            h.gate.open()
        }
        await waitUntil { playback.player?.error != nil }
        await pulling.value
        #expect(playback.moveIssue == nil && !playback.moving && h.model.destination == .phone && awake.value == 0)
        await playback.close()
        await h.finish()
    }
    /// The film plays here, so the TV is stopped if it still has it. With another title on, or nothing, it is left alone and
    /// nothing is said. `away`: locked, the remote hears nothing, so the TV is asked what it has. The film
    /// stayed paused there, and the TV the chosen device.
    @Test(arguments: [false, true], ["s1-movie", "s1-other", nil])
    func aFilmThatPlaysHereIsStoppedWhereItWas(away: Bool, has: String?) async throws {
        let (h, playback, pulling) = try await pulled(holding: true)
        #expect(h.model.destination == .phone)
        var now = session("tv", playing: false)
        if let has { now["NowPlayingItem"] = ["Id": has, "Name": "Movie"] }
        if away {
            await h.model.setActive(false)
            try h.backend.set("s1", sessions: [now])
        } else {
            try h.push("s1", [now])
            await waitUntil { h.model.targets.first?.target.nowPlayingItem?.id == has }
        }
        try #require(playback.player).freeze(time: 98, duration: 1_000, buffered: 110, chapters: [], playing: true)
        await pulling.value
        #expect(h.commands.contains { $0.url?.path == "/Sessions/s1-tv/Playing/Stop" } == (has == "s1-movie"))
        #expect(playback.player != nil && playback.moveIssue == nil && h.model.destination == .phone)
        h.gate.open()
        await playback.close()
        await h.finish()
    }
    @Test func choosingThisIPhoneCallsTheMoveReceiverInsteadOfChangingTheDestination() async throws {
        var received: String?
        let h = try Harness(moveToPhone: { _, source in received = source.id })
        await h.activate()
        let source = try #require(h.model.targets.first { $0.id == "mac" }?.target)
        h.model.choose(.phone, from: source)
        #expect(received == "mac" && h.model.destination == .target(deviceID: "mac") && h.commands.isEmpty)
        await h.finish()
    }
}

private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
    var value: Int { lock.withLock { count } }
}

@MainActor @Suite struct RemoteModelTitleRetryTests {
    @Test func aTitleLookupThatDidNotGetThroughIsAskedAgainAtTheNextPush() async throws {
        let calls = Calls()
        let h = try Harness(resolveTitle: { _, _ in
            if calls.next() == 1 { throw JellyfinError.unreachable }
            return movie()
        })
        await h.activate()
        try h.connect()
        await waitUntil { calls.value == 1 }
        // The failure reaches the model a moment after the question, on a slow machine after the first of these. A player
        // says where it is every few seconds.
        for _ in 0..<1_000 where h.model.playingItems["mac"] == nil {
            try h.push("s1", [session(reportedAt: h.clock.now())])
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(calls.value == 2 && h.model.playingItems["mac"] != nil)
        await h.finish()
    }

    @Test func aTitleThatCannotBeResolvedIsNotAskedAgain() async throws {
        let calls = Calls()
        let h = try Harness(resolveTitle: { _, _ in _ = calls.next(); throw JellyfinError.decoding })
        await h.activate()
        try h.connect()
        await waitUntil { calls.value == 1 }
        for _ in 0..<500 { await Task.yield() }
        try h.push("s1", [session(reportedAt: h.clock.now())])
        for _ in 0..<2_000 { await Task.yield() }
        #expect(calls.value == 1 && h.model.playingItems["mac"] == nil)
        await h.finish()
    }
}

@MainActor @Suite struct RemoteModelPlayIssueTests {
    @Test func retryingPlayRefreshesTheOnlyRouteAfterAConnectionFailure() async throws {
        let h = try Harness(first: [session(playing: false)])
        await h.model.replaceServers(Array(h.model.servers.prefix(1)))
        await h.activate()
        let target = try #require(h.model.destinationTarget)
        h.backend.fail("s1")
        #expect(h.model.play(movie(), on: target) == .sent)
        await waitUntil { h.model.canRetryCommand(for: target) }
        #expect(h.model.disconnectedServerIDs == ["s1"])

        h.backend.recover("s1")
        await h.model.retryCommand(for: target)
        await waitUntil { h.commands.count == 2 }
        #expect(h.commands.first?.url == h.commands.last?.url)
        #expect(h.model.disconnectedServerIDs.isEmpty)
        await h.finish()
    }

    /// What the Lock Screen's Now Playing waits for after Play. The device's own server is enough, also behind another that
    /// says nothing for its ten seconds.
    @Test func aDevicePlaysOnceItsOwnServerSaysSo() async throws {
        let h = try Harness(first: [], second: [session(server: "s2")])
        h.gate.hold { $0.url?.host() == "s1.example.com" }
        let plays = Locked(false)
        let waiting = Task { plays.value = await h.model.waitForPlayback(deviceID: "mac", item: movie()) { true } }
        await waitUntil { plays.value }
        await h.gate.untilHeld()
        #expect(h.gate.held == 1)
        h.gate.open()
        await waiting.value
        await h.finish()
    }

    /// The servers' first answers come before most devices play: it has ten more seconds, in which its server says so by
    /// itself.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func aDeviceHasTenSecondsMoreToStart(starts: Bool) async throws {
        let h = try Harness(first: [session(playing: false)])
        await h.activate()
        let waiting = Task { await h.model.waitForPlayback(deviceID: "mac", item: movie()) { true } }
        await waitUntil { h.sleeps.waits.contains(.seconds(10)) }
        if starts { try h.push("s1", [session()]) } else { h.sleeps.release(.seconds(10)) }
        #expect(await waiting.value == starts)
        await h.finish()
    }

    @Test func aPlayWithNoWayToThatDeviceSaysSoInsteadOfNothing() async throws {
        let h = try Harness(first: [session(playing: false)])
        await h.activate()
        let elsewhere = MergedItem(id: "film", copies: [ItemCopy(serverID: "s3", item: BaseItem(id: "film", name: "Film", serverID: "s3", type: "Movie"))])
        let failures = h.model.directResponseFailures
        #expect(h.model.play(elsewhere) == .unavailable)
        #expect(h.model.issues.contains(.cannotPlay(deviceID: "mac", name: "Den")))
        #expect(h.model.playIssue?.title == "Can’t Play on Den")
        #expect(h.model.directResponseFailures == failures + 1 && h.commands.isEmpty)
        h.model.dismissPlayIssue()
        #expect(h.model.playIssue == nil)
        await h.finish()
    }

    /// It is signed in and its server answers, so the alert doesn't blame either.
    @Test func aPlayerThatTakesNoTitlesIsSaidToBeOne() async throws {
        let h = try Harness(first: [session(playing: false, plays: ["Audio"])])
        await h.activate()
        #expect(h.model.play(movie()) == .unavailable)
        #expect(h.model.playIssue?.message == "Den can’t be sent titles to play. Choose another device in Play On.")
        await h.finish()
    }
}

/// `RemoteModel.devices`, for pages with a Play On menu: each change makes Home, or a grid of every film, anew.
@MainActor @Suite struct RemoteModelDevicesTests {
    @Test func twoThatPlayOnTellNoPageAnything() async throws {
        let h = try Harness(first: [session(), session("tv")])
        await h.activate()
        try h.connect()
        await waitUntil { h.transport.requests.filter { $0.url?.path == "/GetUtcTime" }.count == 2 }
        #expect(h.model.devices.count == 2)
        let told = Calls()
        withObservationTracking {
            _ = (h.model.devices, h.model.destinationDevice, h.model.disconnectedServerIDs)
            _ = h.model.deviceRows(source: nil, idiom: .phone)
        } onChange: {
            _ = told.next()
        }
        for push in 1...40 {
            h.clock.advance(2)
            let place = Int64(10 + push) * tick
            let mac = session(position: place, reportedAt: h.clock.now(), volume: push)
            let tv = session("tv", paused: push > 20, position: place, reportedAt: h.clock.now())
            // The last to report comes first.
            try h.push("s1", push.isMultiple(of: 2) ? [mac, tv] : [tv, mac])
            await waitUntil { h.model.state?.volume.value == push }
        }
        #expect(told.value == 0)
        #expect(h.model.destinationTarget?.playState?.positionTicks == 50 * tick)
        await h.finish()
    }

    @Test func aDeviceThatChangesIsFollowedAtOnce() async throws {
        let h = try Harness()
        await h.activate()
        func follows(_ sessions: [[String: Any]], until there: ([RemoteTarget]) -> Bool) async throws {
            let told = Calls()
            withObservationTracking {
                _ = h.model.devices
            } onChange: {
                _ = told.next()
            }
            try h.push("s1", sessions)
            await waitUntil { there(h.model.devices.map(\.target)) }
            #expect(told.value == 1)
        }
        var mac = session()
        mac["Id"] = "opened-again"
        try await follows([mac]) { $0.first?.sessions.first?.session.id == "opened-again" }
        mac["DeviceName"] = "New Den"
        try await follows([mac]) { $0.first?.name == "New Den" }
        mac["PlayableMediaTypes"] = ["Audio"]
        try await follows([mac]) { $0.first?.takesTitles == false }
        mac["NowPlayingItem"] = nil
        try await follows([mac]) { $0.first.map { $0.nowPlayingItem == nil } == true }
        try await follows([mac, session("tv")]) { $0.count == 2 }
        try await follows([session("tv")]) { $0.contains { $0.id == "mac" && $0.sessions.isEmpty } }
        await h.finish()
    }

    @Test func aPlayFromAMenuOpenedBeforeTheDeviceStartedAgainReachesIt() async throws {
        let h = try Harness(first: [session(playing: false)])
        await h.activate()
        let inTheMenu = try #require(h.model.devices.first?.target)
        var again = session(playing: false)
        again["Id"] = "opened-again"
        try h.push("s1", [again])
        await waitUntil { h.model.destinationTarget?.sessions.first?.session.id == "opened-again" }
        #expect(await h.model.playFromLibrary(movie(), on: inTheMenu) == .sent)
        await waitUntil { !h.commands.isEmpty }
        #expect(h.commands.first?.url?.path == "/Sessions/opened-again/Playing")
        await h.finish()
    }

    /// Every row is the one the whole list gives: two servers, both with a title open, the same name twice, closed ones.
    @Test func itsRowsSayWhatTheWholeListsSay() async throws {
        let h = try Harness()
        await h.activate()
        var seed: UInt64 = 7
        func pick(_ below: UInt64) -> UInt64 {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (seed >> 33) % below
        }
        for push in 1...300 {
            h.clock.advance(1)
            let server = pick(2) == 0 ? "s1" : "s2"
            let sessions = ["mac", "tv", "pad", "web"].filter { $0 == "mac" || pick(3) > 0 }.map { device in
                var one = session(
                    device, server: server, playing: pick(3) > 0, paused: pick(2) == 0,
                    reportedAt: epoch.addingTimeInterval(Double(pick(60))), volume: push,
                    plays: pick(4) == 0 ? ["Audio"] : ["Video"])
                if one["NowPlayingItem"] != nil {
                    one["NowPlayingItem"] = ["Id": "\(server)-movie", "Name": "Title \(pick(5))"]
                }
                if device == "pad" { one["DeviceName"] = "tv" }
                if device == "web" { one["Client"] = "Jellyfin Web" }
                return one
            }
            try h.push(server, sessions)
            await waitUntil {
                h.model.targets.flatMap(\.target.sessions).contains {
                    $0.serverID == server && $0.session.playState?.volumeLevel == push
                }
            }
            func rows(_ entries: [RememberedTargetEntry]) -> [[DeviceSheetRow]] {
                let entries = entries.sorted { $0.id < $1.id }
                return [
                    DeviceSheetPresentation.rows(targets: entries, destination: h.model.destination, idiom: .phone),
                    DeviceSheetPresentation.moveRows(targets: entries, item: movie(), serverName: "Bristol"),
                ]
            }
            #expect(rows(h.model.devices) == rows(h.model.targets), "after \(push)")
        }
        await h.finish()
    }
}
