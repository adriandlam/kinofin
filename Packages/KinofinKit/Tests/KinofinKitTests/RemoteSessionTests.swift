import Foundation
@testable import KinofinKit
import KinofinTestSupport
import Testing

private func message(_ fixture: String) -> SocketMessage? {
    SocketMessage(text: String(decoding: Fixture.data(fixture), as: UTF8.self))
}

private func general(_ name: String, _ arguments: [String: String] = [:]) -> SocketMessage? {
    let data = try! JSONSerialization.data(withJSONObject: [
        "MessageType": "GeneralCommand", "Data": ["Name": name, "Arguments": arguments],
    ])
    return SocketMessage(text: String(decoding: data, as: UTF8.self))
}

private func playstate(_ command: String) -> SocketMessage? {
    SocketMessage(text: #"{"MessageType":"Playstate","Data":{"Command":"\#(command)"}}"#)
}

/// As 12.4 sent it for an episode marked: the episode, then the season it is in.
private let titlesChanged = #"{"MessageType":"UserDataChanged","Data":{"UserId":"u1","UserDataList":[{"PlaybackPositionTicks":0,"PlayCount":1,"IsFavorite":false,"Played":true,"Key":"1","ItemId":"a"},{"PlayedPercentage":50,"UnplayedItemCount":1,"PlaybackPositionTicks":0,"PlayCount":0,"IsFavorite":false,"Played":false,"Key":"2","ItemId":"season"}]}}"#

/// What the server's socket sends, as captured: a Play's items, start and picks; Playstate; GeneralCommand with string
/// Arguments; the keepalives. Sessions and anything unknown decode to nothing.
@Test func socketMessagesDecode() {
    #expect(message("socket-forcekeepalive.json") == .forceKeepAlive)
    #expect(message("socket-keepalive.json") == .keepAlive)
    #expect(
        message("socket-play.json")
            == .command(
                .play(
                    RemotePlay(
                        itemIDs: ["3f2a9c1e7b6d4e8fa0b1c2d3e4f5a6b7", "4a3b0d2f8c7e5f9ab1c2d3e4f5a6b7c8"],
                        startIndex: 1,
                        startPositionTicks: 36_000_000_000))))
    guard case .command(.play(let play))? = message("socket-play.json") else { return }
    #expect(play.itemID == "4a3b0d2f8c7e5f9ab1c2d3e4f5a6b7c8")
    #expect(
        message("socket-play-source.json")
            == .command(
                .play(
                    RemotePlay(
                        itemIDs: ["3f2a9c1e7b6d4e8fa0b1c2d3e4f5a6b7"], startIndex: 0, startPositionTicks: 0,
                        mediaSourceID: "5b4c1e3a9d8f6a0bc2d3e4f5a6b7c8d9", audioStreamIndex: 2, subtitleStreamIndex: -1)
                )))
    #expect(message("socket-playstate-seek.json") == .command(.seek(ticks: 12_345_670_000)))
    #expect(message("socket-playstate-pause.json") == .command(.pause))
    #expect(message("socket-general-volume.json") == .command(.setVolume(40)))
    #expect(
        message("socket-general-message.json")
            == .command(
                .displayMessage(header: "Moved to the TV", text: "The Long Voyage plays on in the living room.")))
    #expect(SocketMessage(text: titlesChanged) == .command(.titlesChanged(["a"], folders: ["season"])))
    #expect(SocketMessage(text: #"{"MessageType":"UserDataChanged","Data":{}}"#) == .command(.titlesChanged([], folders: [])))
    #expect(message("socket-sessions.json") == nil)
    // Three films put in a new library: they and its folder, and every library there is.
    #expect(message("socket-librarychanged.json") == .command(.libraryChanged))
    // Only looked at again, as a scan does with most of what it meets.
    #expect(
        SocketMessage(
            text: #"{"MessageType":"LibraryChanged","Data":{"ItemsAdded":[],"ItemsRemoved":[],"ItemsUpdated":["a"]}}"#)
            == nil)
    #expect(SocketMessage(text: #"{"MessageType":"LibraryChanged","Data":{}}"#) == nil)
    #expect(SocketMessage(text: "not json") == nil)
    // Queueing commands aren't this player's: only PlayNow plays.
    #expect(SocketMessage(text: #"{"MessageType":"Play","Data":{"ItemIds":["a"],"PlayCommand":"PlayNext"}}"#) == nil)
}

@Test func everyCommandDecodes() {
    let states: [(String, RemoteCommand)] = [
        ("PlayPause", .playPause), ("Pause", .pause), ("Unpause", .unpause), ("Stop", .stop), ("NextTrack", .nextTrack),
        ("PreviousTrack", .previousTrack), ("Rewind", .rewind), ("FastForward", .fastForward),
    ]
    for (name, command) in states { #expect(playstate(name) == .command(command), "\(name)") }
    #expect(playstate("Seek") == nil, "a Seek without a position")
    #expect(general("SetAudioStreamIndex", ["Index": "2"]) == .command(.audio(2)))
    #expect(general("SetSubtitleStreamIndex", ["Index": "5"]) == .command(.subtitle(5)))
    #expect(general("SetSubtitleStreamIndex", ["Index": "-1"]) == .command(.subtitle(nil)))
    #expect(general("SetVolume", ["Volume": "140"]) == .command(.setVolume(100)))
    let plain: [(String, RemoteCommand)] = [
        ("VolumeUp", .volumeUp), ("VolumeDown", .volumeDown), ("Mute", .mute), ("Unmute", .unmute),
        ("ToggleMute", .toggleMute),
    ]
    for (name, command) in plain { #expect(general(name) == .command(command), "\(name)") }
    #expect(
        general("DisplayContent", ["ItemId": "abc", "ItemName": "The Long Voyage", "ItemType": "Movie"])
            == .command(.displayContent(itemID: "abc")))
    #expect(general("DisplayMessage", ["Text": "Hello"]) == .command(.displayMessage(header: "", text: "Hello")))
    #expect(general("GoHome") == nil)
}

@Test func capabilitiesSayWhatThisMacTakes() throws {
    let body = try #require(
        JSONSerialization.jsonObject(with: JSONEncoder().encode(SessionCapabilities.mac)) as? [String: Any])
    #expect(body["PlayableMediaTypes"] as? [String] == ["Video"])
    #expect(body["SupportsMediaControl"] as? Bool == true && body["SupportsPersistentIdentifier"] as? Bool == true)
    #expect(
        body["SupportedCommands"] as? [String] == [
            "Play", "PlayState", "PlayMediaSource", "SetAudioStreamIndex", "SetSubtitleStreamIndex", "DisplayContent",
            "DisplayMessage", "SetVolume", "VolumeUp", "VolumeDown", "Mute", "Unmute", "ToggleMute",
        ])
    #expect(body["DeviceProfile"] == nil)
}

private let identity = ClientIdentity(deviceID: "D1", deviceName: "Den Mac")

private func client(
    _ transport: FakeTransport = FakeTransport { _ in (204, Data()) }, base: String = "https://jellyfin.example.com"
)
    -> JellyfinClient
{
    JellyfinClient(baseURL: URL(string: base)!, identity: identity, token: "T", userID: "u1", transport: transport)
}

/// The socket joins this Mac's session: the token, the device ID and the same Authorization header as HTTP.
@Test func theSocketJoinsThisMacsSession() throws {
    let request = try client().socketRequest()
    #expect(request.url?.absoluteString == "wss://jellyfin.example.com/socket?ApiKey=T&deviceId=D1")
    let header = try #require(request.value(forHTTPHeaderField: "Authorization"))
    #expect(
        header.contains(#"Client="Kinofin""#) && header.contains(#"Device="Den Mac""#)
            && header.contains(#"DeviceId="D1""#))
    #expect(
        try client(base: "http://media.example.com:8096/jellyfin").socketRequest().url?.absoluteString
            == "ws://media.example.com:8096/jellyfin/socket?ApiKey=T&deviceId=D1")
}

@Test func backoffDoublesTo30Seconds() {
    #expect((1...7).map { RemoteSession.backoff(after: $0) } == [2, 4, 8, 16, 30, 30, 30].map { Duration.seconds($0) })
}

/// The session's clock: each wait is recorded, and goes by at once only when `passes` says so; otherwise it lasts until
/// cancelled.
private final class Sleeps: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Duration] = []
    /// Given the wait and the waits so far, this one included.
    private let passes: @Sendable (Duration, [Duration]) -> Bool

    init(passes: @escaping @Sendable (Duration, [Duration]) -> Bool = { _, _ in false }) { self.passes = passes }

    var asked: [Duration] { lock.withLock { all } }

    func sleep(_ duration: Duration) async throws {
        let pass = lock.withLock {
            all.append(duration)
            return passes(duration, all)
        }
        // A millisecond even when it goes by: what the session is reading meanwhile lands first.
        try await Task.sleep(for: pass ? .milliseconds(1) : .seconds(3600))
    }
}

private final class Inbox: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [RemoteCommand] = []
    var commands: [RemoteCommand] { lock.withLock { all } }
    func add(_ command: RemoteCommand) { lock.withLock { all.append(command) } }
}

private func eventually(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
    let end = ContinuousClock.now + .seconds(20)
    while !condition() {
        guard ContinuousClock.now < end else {
            Issue.record("Timed out waiting", sourceLocation: sourceLocation)
            return
        }
        try? await Task.sleep(for: .milliseconds(5))
    }
}

/// Connected once the server speaks: capabilities are posted, and its commands come out in order.
@Test func aConnectedSessionPostsCapabilitiesAndPassesCommandsOn() async throws {
    let server = FakeTransport { _ in (204, Data()) }
    let sockets = FakeSockets()
    let sleeps = Sleeps()
    let inbox = Inbox()
    let session = RemoteSession(
        serverID: "s1", client: client(server), open: sockets.open, sleep: sleeps.sleep, role: .target(inbox.add))
    await session.start()
    await eventually { sockets.opened.count == 1 }
    let socket = sockets.opened[0]
    #expect(socket.request.url?.path == "/socket")
    #expect(server.requests.isEmpty, "capabilities before the socket is up")
    for fixture in [
        "socket-forcekeepalive.json", "socket-play.json", "socket-sessions.json", "socket-playstate-pause.json",
    ] {
        socket.push(String(decoding: Fixture.data(fixture), as: UTF8.self))
    }
    await eventually { inbox.commands.filter { $0 != .connected }.count == 2 }
    #expect(inbox.commands.filter { $0 != .connected }.last == .pause)
    await eventually { inbox.commands.contains(.connected) }
    await eventually { !server.requests.isEmpty }
    let posted = try #require(server.requests.first)
    #expect(posted.httpMethod == "POST" && posted.url?.path == "/Sessions/Capabilities/Full")
    let body = try #require(JSONSerialization.jsonObject(with: posted.httpBody ?? Data()) as? NSDictionary)
    #expect(
        body == (try JSONSerialization.jsonObject(with: JSONEncoder().encode(SessionCapabilities.mac)) as? NSDictionary)
    )
    await session.stop()
    #expect(socket.isClosed)
}

/// A KeepAlive every 20 s; three unanswered and the socket is given up, and the next one tried 2 s later.
@Test func threeMissedKeepAlivesReconnect() async {
    let sockets = FakeSockets()
    // Four keepalive ticks go by; the wait before reconnecting holds, so the test can look.
    let sleeps = Sleeps { duration, all in duration == RemoteSession.keepAliveEvery && all.count <= 4 }
    let session = RemoteSession(serverID: "s1", client: client(), open: sockets.open, sleep: sleeps.sleep, role: .target { _ in })
    await session.start()
    await eventually { sleeps.asked.contains(.seconds(2)) }
    let socket = sockets.opened[0]
    #expect(socket.sent == Array(repeating: #"{"MessageType":"KeepAlive"}"#, count: 3))
    #expect(socket.isClosed)
    #expect(sleeps.asked == [.seconds(20), .seconds(20), .seconds(20), .seconds(20), .seconds(2)])
    await session.stop()
}

/// A reply keeps the socket: the count of missed replies starts again.
@Test func aReplyKeepsTheSocket() async {
    let sockets = FakeSockets { socket, _ in
        socket.reply = String(decoding: Fixture.data("socket-keepalive.json"), as: UTF8.self)
    }
    let sleeps = Sleeps { duration, all in duration == RemoteSession.keepAliveEvery && all.count <= 6 }
    let session = RemoteSession(serverID: "s1", client: client(), open: sockets.open, sleep: sleeps.sleep, role: .target { _ in })
    await session.start()
    await eventually { sleeps.asked.count == 7 }
    let socket = sockets.opened[0]
    #expect(!socket.isClosed && socket.sent.count == 6 && sockets.opened.count == 1)
    await session.stop()
}

/// A server that refuses the socket is tried again 2, 4, 8, 16, then every 30 s.
@Test func failedConnectsBackOff() async {
    let sockets = FakeSockets { socket, _ in socket.drop() }
    let sleeps = Sleeps { duration, all in
        duration != RemoteSession.keepAliveEvery && all.filter { $0 != RemoteSession.keepAliveEvery }.count < 6
    }
    let session = RemoteSession(serverID: "s1", client: client(), open: sockets.open, sleep: sleeps.sleep, role: .target { _ in })
    await session.start()
    await eventually { sleeps.asked.filter { $0 != RemoteSession.keepAliveEvery }.count == 6 }
    #expect(
        sleeps.asked.filter { $0 != RemoteSession.keepAliveEvery }
            == [2, 4, 8, 16, 30, 30].map { Duration.seconds($0) })
    #expect(sockets.opened.count == 6)
    await session.stop()
}

/// On wake or a network change a new socket opens at once, with no wait.
@Test func reconnectOpensANewSocketAtOnce() async {
    let sockets = FakeSockets()
    let sleeps = Sleeps()
    let session = RemoteSession(serverID: "s1", client: client(), open: sockets.open, sleep: sleeps.sleep, role: .target { _ in })
    await session.start()
    await eventually { sockets.opened.count == 1 }
    sockets.opened[0].push(String(decoding: Fixture.data("socket-forcekeepalive.json"), as: UTF8.self))
    await session.reconnect()
    await eventually { sockets.opened.count == 2 }
    #expect(sockets.opened[0].isClosed && !sockets.opened[1].isClosed)
    #expect(!sleeps.asked.contains { $0 != RemoteSession.keepAliveEvery })
    await session.stop()
    #expect(sockets.opened[1].isClosed)
}

/// A wake or a network change while waiting out a failed connect (up to 30 s) tries again at once, not when the wait
/// ends.
@Test func reconnectCutsTheWaitShort() async {
    let sockets = FakeSockets { socket, count in if count == 1 { socket.drop() } }
    let sleeps = Sleeps()
    let session = RemoteSession(serverID: "s1", client: client(), open: sockets.open, sleep: sleeps.sleep, role: .target { _ in })
    await session.start()
    await eventually { sleeps.asked.contains(.seconds(2)) }
    await session.reconnect()
    await eventually { sockets.opened.count == 2 }
    await session.stop()
    #expect(sockets.opened.allSatisfy { $0.isClosed })
}

/// A name for this Mac from Settings is what the servers see; empty, the system's.
@Test func theMacsNameComesFromSettings() throws {
    let defaults = try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)"))
    #expect(ClientIdentity.load(defaults: defaults).deviceName == ClientIdentity.systemName)
    #expect(Preferences(defaults: defaults).remoteControl)
    defaults.set("  Den  ", forKey: Preferences.Key.deviceName.rawValue)
    let named = ClientIdentity.load(defaults: defaults)
    #expect(named.deviceName == "Den")
    #expect(ClientIdentity.load(defaults: defaults).deviceID == named.deviceID)
    defaults.set("", forKey: Preferences.Key.deviceName.rawValue)
    #expect(ClientIdentity.load(defaults: defaults).deviceName == ClientIdentity.systemName)
}

@Test func previousEpisodeIsTheOneBefore() {
    func episode(_ id: String, _ season: Int, _ number: Int) -> BaseItem {
        var e = BaseItem(id: id, name: id, serverID: "s1", type: "Episode")
        (e.parentIndexNumber, e.indexNumber) = (season, number)
        return e
    }
    let all = [episode("e3", 2, 1), episode("e1", 1, 1), episode("e2", 1, 2)]
    #expect(UpNext.previous(before: all[0], in: all)?.id == "e2")
    #expect(UpNext.previous(before: all[1], in: all) == nil)
}

/// Capabilities the server didn't take are posted again with the next KeepAlive, and only once taken does the session
/// say it is connected: until then no remote can control this Mac.
@Test func refusedCapabilitiesAreRetriedWithTheNextKeepAlive() async throws {
    let refusals = Counter()
    let server = FakeTransport { _ in refusals.next() == 0 ? (500, Data()) : (204, Data()) }
    let sockets = FakeSockets()
    // KeepAlives go by only once the server has spoken; every other wait holds.
    let spoken = Counter()
    let sleep: @Sendable (Duration) async throws -> Void = { duration in
        guard duration == RemoteSession.keepAliveEvery else { return try await Task.sleep(for: .seconds(3600)) }
        while spoken.value == 0 { try await Task.sleep(for: .milliseconds(1)) }
        try await Task.sleep(for: .milliseconds(1))
    }
    let inbox = Inbox()
    let session = RemoteSession(
        serverID: "s1", client: client(server), open: sockets.open, sleep: sleep, role: .target(inbox.add))
    await session.start()
    await eventually { sockets.opened.count == 1 }
    sockets.opened[0].push(String(decoding: Fixture.data("socket-forcekeepalive.json"), as: UTF8.self))
    await eventually { server.requests.count == 1 }
    _ = spoken.next()
    await eventually { server.requests.count >= 2 }
    await eventually { inbox.commands == [.connected] }
    #expect(server.requests.allSatisfy { $0.url?.path == "/Sessions/Capabilities/Full" })
    await session.stop()
}

/// The socket follows no redirect: its upgrade carries the token.
@Test func theSocketFollowsNoRedirect() async {
    let request = URLRequest(url: URL(string: "https://elsewhere.example.net/socket")!)
    let task = URLSession.shared.dataTask(with: URL(string: "https://jellyfin.example.com/socket")!)
    let response = HTTPURLResponse(url: URL(string: "https://jellyfin.example.com/socket")!, statusCode: 302, httpVersion: nil, headerFields: nil)!
    let followed = await withCheckedContinuation { (done: CheckedContinuation<URLRequest?, Never>) in
        NoRedirects().urlSession(URLSession.shared, task: task, willPerformHTTPRedirection: response, newRequest: request) {
            done.resume(returning: $0)
        }
    }
    #expect(followed == nil)
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { defer { count += 1 }; return count } }
    var value: Int { lock.withLock { count } }
}
