import Foundation
import KinofinKit
@testable import KinofinModels
import KinofinTestSupport
import Testing

@MainActor @Suite struct PadTargetTests {
    @Test func namesHaveAUsableDefault() {
        #expect(PadTargetRules.name(" \n ") == "iPad")
        #expect(PadTargetRules.name("  Alex’s iPad \n") == "Alex’s iPad")
    }

    @Test func socketIdentityChangesWithCredentialsAndName() {
        let identity = ClientIdentity(deviceID: "pad", deviceName: "Hotel")
        let transport = FakeTransport { _ in (204, Data()) }
        func client(token: String, name: String = "Hotel") -> JellyfinClient {
            JellyfinClient(baseURL: URL(string: "https://example.com")!, identity: ClientIdentity(deviceID: identity.deviceID, deviceName: name), token: token, userID: "user", transport: transport)
        }
        #expect(TargetSessions.key(client(token: "a")) != TargetSessions.key(client(token: "b")))
        #expect(TargetSessions.key(client(token: "a")) != TargetSessions.key(client(token: "a", name: "Bedroom")))
    }

    @Test func missingIncomingItemDoesNotPlayAnotherTitle() async throws {
        #expect(try await TargetPlayback.resolve(RemotePlay(itemIDs: []), from: "server", servers: []) == nil)
    }

    @Test func sentItemSurvivesWhenOtherCopiesCannotBeFound() async throws {
        var item = BaseItem(id: "film", name: "The Long Voyage", serverID: "server", type: "Movie")
        item.providerIDs = ["Tmdb": "603"]
        let data = try JSONEncoder().encode(item)
        let transport = FakeTransport { request in
            request.url?.path == "/Items/film" ? (200, data) : (404, Data())
        }
        let client = JellyfinClient(baseURL: URL(string: "https://example.com")!, identity: ClientIdentity(deviceID: "pad", deviceName: "Hotel"), token: "token", userID: "user", transport: transport)
        let servers = [SignedInServer(id: "server", name: "Server", client: client)]
        let result = try await TargetPlayback.resolve(RemotePlay(itemIDs: ["film"]), from: "server", servers: servers)
        #expect(result?.item.copies.first?.item.id == "film")
    }

    @Test func onlyAnAvailableVersionOnAMultiSourceItemIsAnExplicitPick() async throws {
        var item = BaseItem(id: "film", name: "The Long Voyage", serverID: "server", type: "Movie")
        let primary = MediaSource(id: "default", container: "mp4")
        let alternate = MediaSource(id: "alternate", container: "mkv")
        let cases: [([MediaSource], String, String?)] = [
            ([primary, alternate], "alternate", "alternate"),
            ([primary, alternate], "stale", nil),
            ([primary], "default", nil),
        ]
        for (sources, requested, expected) in cases {
            item.mediaSources = sources
            let data = try JSONEncoder().encode(item)
            let transport = FakeTransport { _ in (200, data) }
            let client = JellyfinClient(baseURL: URL(string: "https://example.com")!,
                identity: ClientIdentity(deviceID: "pad", deviceName: "Hotel"), transport: transport)
            let servers = [SignedInServer(id: "server", name: "Server", client: client)]
            let resolved = try await TargetPlayback.resolve(
                RemotePlay(itemIDs: [item.id], mediaSourceID: requested), from: "server", servers: servers)
            let result = try #require(resolved)
            #expect(result.item.representative.mediaSources?.map(\.id) == sources.map(\.id))
            #expect(result.explicit?.source.id == expected)
        }
    }

    @Test func targetRoutingReportsConnectionAndShowsAnOwnHeaderAsText() {
        var reports = 0
        var messages: [(String, String)] = []
        var controls: [RemoteCommand] = []
        let actions = TargetCommandRouter.Actions(
            play: { _, _ in }, stop: {}, showContent: { _, _ in },
            showMessage: { messages.append(($0, $1)) }, reportNow: { reports += 1 },
            control: { command, _ in controls.append(command) })
        for combineHeader in [false, true] {
            TargetCommandRouter.route(.connected, from: "server", combineMessageHeader: combineHeader, actions: actions)
            TargetCommandRouter.route(.displayMessage(header: KinofinInfo.clientName, text: "Playback moved"),
                from: "server", combineMessageHeader: combineHeader, actions: actions)
        }
        #expect(reports == 2)
        #expect(controls.isEmpty)
        #expect(messages.map { $0.0 } == ["Playback moved", "Playback moved"])
        #expect(messages.allSatisfy { $0.1.isEmpty })
    }

    @Test func targetVolumeIsClampedAndMuteRetainsIt() {
        let item = BaseItem(id: "film", name: "Film", serverID: "server", type: "Movie")
        let copy = PlayableCopy(serverID: "server", serverName: "Server", itemID: "film", source: MediaSource(id: "source", container: "mp4"))
        let client = JellyfinClient(baseURL: URL(string: "https://example.com")!, identity: ClientIdentity(deviceID: "pad", deviceName: "Hotel"), transport: FakeTransport { _ in (204, Data()) })
        let model = TouchPlayerModel(copy: copy, item: item, client: client, start: .resume(nil))
        model.remote(.setVolume(40), from: "server")
        #expect(abs(model.volume - 0.4) < 0.001)
        model.remote(.mute, from: "server")
        #expect(model.muted && abs(model.volume - 0.4) < 0.001)
        model.remote(.unmute, from: "server")
        #expect(!model.muted)
        model.setVolume(4)
        #expect(model.volume == 1)
        model.setVolume(-1)
        #expect(model.volume == 0)
    }
}

@MainActor @Test func targetSocketsRegisterOnceAndWithdrawWhenDisabled() async throws {
    let transport = FakeTransport { _ in (204, Data()) }
    let client = JellyfinClient(baseURL: URL(string: "https://example.com")!, identity: ClientIdentity(deviceID: "pad", deviceName: "Hotel"), token: "token", userID: "user", transport: transport)
    let sockets = FakeSockets()
    var received: [RemoteCommand] = []
    let target = TargetSessions(
        open: sockets.open, sleep: { _ in try await Task.sleep(for: .seconds(3_600)) },
        received: { _, _, command in received.append(command) })
    target.sync([("server", client)])
    await waitUntil { sockets.opened.count == 1 }
    let socket = try #require(sockets.opened.first)
    socket.push(#"{"MessageType":"ForceKeepAlive","Data":60}"#)
    await waitUntil { received.contains(.connected) }
    #expect(transport.requests.filter { $0.url?.path == "/Sessions/Capabilities/Full" }.count == 1)
    target.sync([("server", client)])
    #expect(sockets.opened.count == 1)
    socket.push(#"{"MessageType":"Playstate","Data":{"Command":"Pause"}}"#)
    await waitUntil { received.contains(.pause) }
    target.sync([])
    await waitUntil { socket.isClosed }
    #expect(!target.isRunning)
}

/// Jellyfin closes a channel when this Mac's last socket there ends, and counts one viewer too many out: a new one is
/// there before the old one goes, and a new network leaves it alone.
@MainActor @Test func aHeldServerKeepsASocket() async throws {
    let transport = FakeTransport { _ in (204, Data()) }
    func client(
        _ server: String, at host: String, user: String = "user"
    ) -> (serverID: String, client: JellyfinClient) {
        let client = JellyfinClient(
            baseURL: URL(string: "https://\(host).example.com")!,
            identity: ClientIdentity(deviceID: "mac", deviceName: "Den"), token: "token", userID: user,
            transport: transport)
        return (server, client)
    }
    let sockets = FakeSockets()
    let clock = ManualClock()
    var received: [(user: String?, command: RemoteCommand)] = []
    let target = TargetSessions(open: sockets.open, sleep: clock.sleep) { _, user, command in
        if command != .connected { received.append((user, command)) }
    }
    target.sync([client("held", at: "a"), client("other", at: "b")], held: ["held"])
    await waitUntil { sockets.opened.count == 2 }
    @MainActor func last(_ host: String) -> FakeSocket? {
        sockets.opened.last { $0.request.url?.host() == "\(host).example.com" }
    }
    let (first, other) = (try #require(last("a")), try #require(last("b")))
    /// Time passes, for whoever looks each second whether the new one stands.
    @MainActor func pass(_ seconds: Int) async {
        for _ in 0..<seconds {
            await waitUntil { clock.sleeps(for: .seconds(1)) }
            clock.advance(.seconds(1))
            try? await Task.sleep(for: .milliseconds(10))
        }
    }
    /// However often that is until it closes.
    @MainActor func closes(_ socket: FakeSocket) async {
        await waitUntil {
            clock.advance(.seconds(1))
            return socket.isClosed
        }
    }

    target.reconnect(except: ["held"])
    await waitUntil { sockets.opened.count == 3 }
    #expect(other.isClosed && !first.isClosed && last("a") === first)

    // Control turned off: the held one stays without it, the other goes at once.
    let second = try #require(last("b"))
    target.sync([client("held", at: "a")], capabilities: .controller, held: ["held"])
    await waitUntil { second.isClosed && sockets.opened.count == 4 }
    let quiet = try #require(last("a"))
    await pass(10)
    #expect(quiet !== first && !first.isClosed, "its server knows this Mac by nothing else yet")
    quiet.push(#"{"MessageType":"ForceKeepAlive","Data":60}"#)
    @MainActor func capabilities() -> [Bool] {
        transport.requests.filter { $0.url?.path == "/Sessions/Capabilities/Full" }.compactMap {
            let body = try? JSONSerialization.jsonObject(with: $0.httpBody ?? Data()) as? [String: Any]
            return body?["SupportsMediaControl"] as? Bool
        }
    }
    await waitUntil { capabilities() == [false] }
    await closes(first)
    #expect(!quiet.isClosed)

    // Its server is found at another address, where somebody else signs in: that is another session.
    target.sync([client("held", at: "c", user: "another")], capabilities: .controller, held: ["held"])
    await waitUntil { last("c") != nil }
    last("c")?.push(#"{"MessageType":"ForceKeepAlive","Data":60}"#)
    await waitUntil { capabilities() == [false, false] }
    await pass(10)
    #expect(!quiet.isClosed)
    // Whose remotes they are is told with each command.
    quiet.push(#"{"MessageType":"Playstate","Data":{"Command":"Stop"}}"#)
    await waitUntil { received.count == 1 }
    last("c")?.push(#"{"MessageType":"Playstate","Data":{"Command":"Pause"}}"#)
    await waitUntil { received.count == 2 }
    #expect(received.map(\.user) == ["user", "another"] && received.map(\.command) == [.stop, .pause])

    // Nobody's here any more, or away for now: it stays until the channel is given back.
    let moved = try #require(last("c"))
    target.sync([], held: ["held"])
    moved.push(#"{"MessageType":"Playstate","Data":{"Command":"Stop"}}"#)
    await waitUntil { received.count == 3 }
    #expect(!moved.isClosed && target.isRunning && received.last?.user == "another")

    // Given back, its socket is as any other.
    target.sync([client("held", at: "a")])
    await waitUntil { moved.isClosed }
    await closes(quiet)
    target.sync([])
    await waitUntil { sockets.opened.allSatisfy(\.isClosed) }
}

@Test func disabledPadCapabilitiesWithdrawControlAndVolume() throws {
    let data = try JSONEncoder().encode(SessionCapabilities.controller)
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(json["SupportsMediaControl"] as? Bool == false)
    #expect((json["SupportedCommands"] as? [String])?.isEmpty == true)
}
