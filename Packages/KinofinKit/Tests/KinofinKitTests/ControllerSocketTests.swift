import Foundation
// Not all of it: Network has a WebSocket of its own.
import class Network.NWListener
import class Network.NWParameters
import class Network.NWProtocolWebSocket
@testable import KinofinKit
import KinofinTestSupport
import Testing

private let sessionsStart = #"{"MessageType":"SessionsStart","Data":"0,15000"}"#
private let sessionsStop = #"{"MessageType":"SessionsStop"}"#
private let keepAlive = #"{"MessageType":"KeepAlive"}"#

private func fixture(_ name: String) -> String { String(decoding: Fixture.data(name), as: UTF8.self) }

private final class Inbox: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [RemoteSession.Connection] = []
    private var snapshots: [[RemoteSessionInfo]] = []
    private var heard: [RemoteCommand] = []
    var connections: [RemoteSession.Connection] { lock.withLock { states } }
    var sessions: [[RemoteSessionInfo]] { lock.withLock { snapshots } }
    func connection(_ state: RemoteSession.Connection) { lock.withLock { states.append(state) } }
    var commands: [RemoteCommand] { lock.withLock { heard } }
    func receive(_ sessions: [RemoteSessionInfo]) { lock.withLock { snapshots.append(sessions) } }
    func command(_ command: RemoteCommand) { lock.withLock { heard.append(command) } }
}

private final class Sleeps: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [Duration] = []
    private let passes: @Sendable (Duration, [Duration]) -> Bool

    init(passes: @escaping @Sendable (Duration, [Duration]) -> Bool = { _, _ in false }) { self.passes = passes }
    var asked: [Duration] { lock.withLock { all } }

    func sleep(_ duration: Duration) async throws {
        let pass = lock.withLock {
            all.append(duration)
            return passes(duration, all)
        }
        try await Task.sleep(for: pass ? .milliseconds(1) : .seconds(3600))
    }
}

/// Hold the first SessionsStop so foreground requests land while stop() is suspended.
private final class StopGate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: CheckedContinuation<Void, Never>?
    var isWaiting: Bool { lock.withLock { waiting != nil } }

    func wait() async {
        await withCheckedContinuation { continuation in
            lock.withLock { waiting = continuation }
        }
    }

    func release() {
        let continuation = lock.withLock {
            defer { waiting = nil }
            return waiting
        }
        continuation?.resume()
    }
}

private struct PausedStopSocket: WebSocket {
    let socket: any WebSocket
    let gate: StopGate

    func send(_ text: String) async throws {
        if text == sessionsStop { await gate.wait() }
        try await socket.send(text)
    }

    func receive() async throws -> String { try await socket.receive() }
    func cancel() { socket.cancel() }
}

private func client(_ transport: FakeTransport) -> JellyfinClient {
    JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!,
        identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "T", userID: "u1", transport: transport)
}

private func controller(
    _ sockets: FakeSockets, inbox: Inbox = Inbox(), sleeps: Sleeps = Sleeps(),
    server: FakeTransport = FakeTransport { _ in (204, Data()) }, stopGate: StopGate? = nil
) -> RemoteSession {
    RemoteSession(
        serverID: "s1", client: client(server), open: { request in
            let socket = sockets.open(request)
            if let stopGate, sockets.opened.count == 1 { return PausedStopSocket(socket: socket, gate: stopGate) }
            return socket
        }, sleep: sleeps.sleep,
        role: .controller(sessions: inbox.receive, connection: inbox.connection, command: inbox.command))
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

@Suite struct ControllerSocketTests {
    @Test func aStartDuringStopOpensAndSubscribesASecondSocketWhenStopFinishes() async throws {
        let sockets = FakeSockets { socket, _ in socket.push(fixture("socket-forcekeepalive.json")) }
        let gate = StopGate()
        let session = controller(sockets, stopGate: gate)
        await session.start()
        await eventually { sockets.opened.first?.sent == [sessionsStart] }
        let first = try #require(sockets.opened.first)
        let stopping = Task { await session.stop() }
        await eventually { gate.isWaiting }
        await session.start()
        await session.reconnect()
        #expect(sockets.opened.count == 1 && !first.isClosed)
        gate.release()
        await stopping.value
        await eventually { sockets.opened.count == 2 && sockets.opened[1].sent == [sessionsStart] }
        #expect(first.sent == [sessionsStart, sessionsStop] && first.isClosed)
        #expect(sockets.opened.count == 2 && !sockets.opened[1].isClosed)
        await session.stop()
    }

    @Test func aLaterStopDuringStopCancelsThePendingStart() async throws {
        let sockets = FakeSockets { socket, _ in socket.push(fixture("socket-forcekeepalive.json")) }
        let gate = StopGate()
        let session = controller(sockets, stopGate: gate)
        await session.start()
        await eventually { sockets.opened.first?.sent == [sessionsStart] }
        let first = try #require(sockets.opened.first)
        let stopping = Task { await session.stop() }
        await eventually { gate.isWaiting }
        await session.start()
        await session.stop()
        await session.reconnect()
        #expect(sockets.opened.count == 1 && !first.isClosed)
        gate.release()
        await stopping.value
        #expect(sockets.opened.count == 1 && first.isClosed)
        #expect(first.sent == [sessionsStart, sessionsStop])
    }

    @Test func aControllerSubscribesOnceAfterTheServerSpeaksAndPostsNoCapabilities() async throws {
        let server = FakeTransport { _ in (204, Data()) }
        let sockets = FakeSockets()
        let inbox = Inbox()
        let session = controller(sockets, inbox: inbox, server: server)
        await session.start()
        await eventually { sockets.opened.count == 1 }
        let socket = try #require(sockets.opened.first)
        #expect(socket.sent.isEmpty && inbox.connections.isEmpty && server.requests.isEmpty)
        socket.push(fixture("socket-forcekeepalive.json"))
        await eventually { socket.sent == [sessionsStart] }
        #expect(inbox.connections == [.connected])
        socket.push(fixture("socket-forcekeepalive.json"))
        socket.push(fixture("socket-sessions.json"))
        await eventually { inbox.sessions.count == 1 }
        #expect(socket.sent == [sessionsStart])
        #expect(server.requests.isEmpty)
        await session.stop()
    }

    /// Something watched on another device, or a command for this one: the server tells the one socket that spoke last.
    @Test func aControllerHearsWhatTheServerTellsThisDevice() async throws {
        let sockets = FakeSockets(), inbox = Inbox()
        let session = controller(sockets, inbox: inbox)
        await session.start()
        await eventually { sockets.opened.count == 1 }
        sockets.opened[0].push(#"{"MessageType":"UserDataChanged","Data":{"UserId":"u1","UserDataList":[{"ItemId":"a","Played":true}]}}"#)
        sockets.opened[0].push(#"{"MessageType":"Playstate","Data":{"Command":"Stop"}}"#)
        sockets.opened[0].push(fixture("socket-sessions.json"))
        await eventually { inbox.sessions.count == 1 }
        #expect(inbox.commands == [.titlesChanged(["a"], folders: []), .stop])
        await session.stop()
    }

    @Test func aControllerResubscribesAfterReconnectAndReportsConnectionAndLoss() async throws {
        let sockets = FakeSockets()
        let inbox = Inbox()
        let sleeps = Sleeps()
        let session = controller(sockets, inbox: inbox, sleeps: sleeps)
        await session.start()
        await eventually { sockets.opened.count == 1 }
        let first = try #require(sockets.opened.first)
        first.push(fixture("socket-forcekeepalive.json"))
        await eventually { first.sent == [sessionsStart] }
        first.drop()
        await eventually { inbox.connections == [.connected, .disconnected] && sleeps.asked.contains(.seconds(2)) }
        await session.reconnect()
        await eventually { sockets.opened.count == 2 }
        let second = sockets.opened[1]
        #expect(second.sent.isEmpty)
        second.push(fixture("socket-forcekeepalive.json"))
        await eventually { second.sent == [sessionsStart] }
        #expect(inbox.connections == [.connected, .disconnected, .connected])
        await session.reconnect()
        await eventually { sockets.opened.count == 3 }
        #expect(second.isClosed)
        let third = sockets.opened[2]
        third.push(fixture("socket-forcekeepalive.json"))
        await eventually { third.sent == [sessionsStart] }
        await session.stop()
        #expect(inbox.connections == [.connected, .disconnected, .connected, .disconnected, .connected, .disconnected])
    }

    @Test func sessionsPushesUseTheSameLenientDecoderAsHTTPAndCommandsAreIgnored() async throws {
        let envelope = try #require(JSONSerialization.jsonObject(with: Fixture.data("socket-sessions.json")) as? [String: Any])
        let good = try #require(envelope["Data"] as? [[String: Any]])
        var bad = good[0]
        bad["DeviceName"] = NSNull()
        var second = good[0]
        second["Id"] = "second-session"
        second["DeviceId"] = "second-device"
        let entries: [Any] = [good[0], bad, NSNull(), second]
        let body = try JSONSerialization.data(withJSONObject: entries)
        let push = try JSONSerialization.data(withJSONObject: ["MessageType": "Sessions", "Data": entries])
        let server = FakeTransport { _ in (200, body) }
        let expected = try await client(server).sessions()
        let sockets = FakeSockets()
        let inbox = Inbox()
        let session = controller(sockets, inbox: inbox, server: server)
        await session.start()
        await eventually { sockets.opened.count == 1 }
        let socket = try #require(sockets.opened.first)
        socket.push(fixture("socket-sessions.json"))
        socket.push(fixture("socket-play.json"))
        socket.push(String(decoding: push, as: UTF8.self))
        socket.push(#"{"MessageType":"Sessions","Data":{}}"#)
        socket.push(#"{"MessageType":"Sessions","Data":[]}"#)
        await eventually { inbox.sessions.count == 3 }
        #expect(inbox.sessions[0].first?.deviceName == "Firefox")
        #expect(inbox.sessions[1] == expected && expected.map(\.deviceID) == ["web-1", "second-device"])
        #expect(inbox.sessions[2].isEmpty)
        #expect(server.requests.count == 1 && server.requests[0].httpMethod == "GET")
        await session.stop()
    }

    /// Jellyfin 10.11 sends all that a web player has queued, whole, with each list: 15 KB a title.
    @Test func aListOfFourMegabytesComesInAndTheSocketStaysOpen() async throws {
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols = [NWProtocolWebSocket.Options()]
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            for length in [4 << 20, 1] {
                connection.send(
                    content: Data(repeating: 0x20, count: length),
                    contentContext: .init(identifier: "list", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)]),
                    completion: .idempotent)
            }
        }
        listener.start(queue: .global())
        defer { listener.cancel() }
        await eventually { listener.state == .ready }
        let port = try #require(listener.port)
        let socket = URLSessionSocket.open(URLRequest(url: try #require(URL(string: "ws://127.0.0.1:\(port)/socket"))))
        #expect(try await socket.receive().utf8.count == 4 << 20)
        #expect(try await socket.receive().utf8.count == 1)
        socket.cancel()
    }

    /// An administrator is sent everybody's sessions, whole, at each report of anybody's.
    @Test func aLongListEndsTheSubscriptionUntilTheNextConnection() async throws {
        let list = fixture("socket-sessions.json").trimmingCharacters(in: .whitespacesAndNewlines)
        func long(_ bytes: Int) -> String { list + String(repeating: " ", count: bytes - list.utf8.count) }
        let sockets = FakeSockets { socket, _ in socket.push(fixture("socket-forcekeepalive.json")) }
        let inbox = Inbox()
        let session = controller(sockets, inbox: inbox)
        await session.start()
        await eventually { sockets.opened.first?.sent == [sessionsStart] }
        let socket = try #require(sockets.opened.first)
        socket.push(long(RemoteSession.longestList))
        await eventually { inbox.sessions.count == 1 }
        #expect(socket.sent == [sessionsStart] && inbox.connections == [.connected])
        for _ in 0..<2 { socket.push(long(RemoteSession.longestList + 1)) }
        await eventually { inbox.sessions.count == 3 }
        #expect(socket.sent == [sessionsStart, sessionsStop] && inbox.connections == [.connected, .crowded])
        await session.reconnect()
        await eventually { sockets.opened.count == 2 && sockets.opened[1].sent == [sessionsStart] }
        #expect(inbox.connections == [.connected, .crowded, .disconnected, .connected])
        await session.stop()
    }

    @Test func stoppingSendsSessionsStopBeforeClosingAndDoesNotSendItTwice() async throws {
        let sockets = FakeSockets()
        let inbox = Inbox()
        let session = controller(sockets, inbox: inbox)
        await session.start()
        await eventually { sockets.opened.count == 1 }
        let socket = try #require(sockets.opened.first)
        socket.push(fixture("socket-forcekeepalive.json"))
        await eventually { socket.sent == [sessionsStart] }
        await session.stop()
        #expect(socket.sent == [sessionsStart, sessionsStop] && socket.isClosed)
        #expect(inbox.connections == [.connected, .disconnected])
        await session.stop()
        #expect(socket.sent == [sessionsStart, sessionsStop])
    }

    @Test func stoppingBeforeTheServerSpeaksClosesTheOpenSocketWithoutAnnouncingAConnection() async throws {
        let sockets = FakeSockets()
        let inbox = Inbox()
        let session = controller(sockets, inbox: inbox)
        await session.start()
        await eventually { sockets.opened.count == 1 }
        let socket = try #require(sockets.opened.first)
        await session.stop()
        #expect(socket.sent == [sessionsStop] && socket.isClosed)
        #expect(inbox.connections.isEmpty)
    }

    @Test func aControllerUsesTheSharedMissedKeepAlivesAndExponentialBackoff() async throws {
        let sockets = FakeSockets { socket, count in
            if count == 1 { socket.push(fixture("socket-forcekeepalive.json")) } else { socket.drop() }
        }
        let sleeps = Sleeps { duration, all in
            if duration == RemoteSession.keepAliveEvery { return all.filter { $0 == duration }.count <= 4 }
            return duration == .seconds(2) || duration == .seconds(4)
        }
        let inbox = Inbox()
        let session = controller(sockets, inbox: inbox, sleeps: sleeps)
        await session.start()
        await eventually { sleeps.asked.contains(.seconds(8)) }
        let socket = try #require(sockets.opened.first)
        #expect(socket.sent == [sessionsStart] + Array(repeating: keepAlive, count: 3))
        #expect(socket.isClosed && sockets.opened.count == 3)
        #expect(sleeps.asked.filter { $0 != RemoteSession.keepAliveEvery } == [.seconds(2), .seconds(4), .seconds(8)])
        #expect(inbox.connections == [.connected, .disconnected])
        await session.stop()
    }
}
