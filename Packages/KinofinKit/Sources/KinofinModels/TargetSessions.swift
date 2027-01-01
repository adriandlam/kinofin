import Foundation
import KinofinKit

/// The Mac's target sockets. Commands cross the socket actor as Sendable values, then run on MainActor.
@MainActor public final class TargetSessions {
    private var sessions: [String: (key: String, session: RemoteSession)] = [:]
    private var held: Set<String> = []
    private let open: SocketOpener
    private let sleep: @Sendable (Duration) async throws -> Void
    private let commands: AsyncStream<(String, String?, RemoteCommand)>.Continuation
    private var reader: Task<Void, Never>?

    public init(open: @escaping SocketOpener,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        received: @escaping @MainActor (_ server: String, _ user: String?, RemoteCommand) -> Void
    ) {
        self.open = open
        self.sleep = sleep
        let (stream, continuation) = AsyncStream.makeStream(of: (String, String?, RemoteCommand).self)
        commands = continuation
        reader = Task {
            for await (server, user, command) in stream {
                guard !Task.isCancelled else { break }
                received(server, user, command)
            }
        }
    }

    isolated deinit {
        reader?.cancel()
        commands.finish()
        for entry in sessions.values { let session = entry.session; Task { await session.stop() } }
    }

    public var isRunning: Bool { !sessions.isEmpty }

    public static func key(_ client: JellyfinClient) -> String {
        [client.baseURL.absoluteString, client.userID ?? "", client.token ?? "", client.identity.deviceName].joined(separator: "\n")
    }

    /// `capabilities`: `.controller` for sessions that are there for a TV channel alone, whose server is told that
    /// nobody controls this Mac. `held`: the servers a channel is held on. Such a server closes it when this device's
    /// last socket ends, so there the old session goes only once the server knows the new one, and stays without one.
    public func sync(
        _ clients: [(serverID: String, client: JellyfinClient)], capabilities: SessionCapabilities = .mac,
        held: Set<String> = []
    ) {
        self.held = held
        let wanted = Dictionary(clients.map { ($0.serverID, $0.client) }, uniquingKeysWith: { a, _ in a })
        let key = { Self.key($0) + "\n\(capabilities.supportsMediaControl)" }
        for (server, entry) in sessions where wanted[server].map(key) != entry.key {
            // Nobody's here any more, or away for now. It goes with the next call once the channel is given back.
            if held.contains(server), wanted[server] == nil { continue }
            let session = entry.session
            Task { [weak self, sleep] in
                while let self, self.held.contains(server),
                    await self.sessions[server]?.session.replaces(session) != true
                {
                    try? await sleep(.seconds(1))
                }
                await session.stop()
            }
            sessions[server] = nil
        }
        for (server, client) in wanted where sessions[server] == nil {
            let session = RemoteSession(
                serverID: server, client: client, open: open, sleep: sleep, capabilities: capabilities,
                role: .target { [commands, user = client.userID] in commands.yield((server, user, $0)) })
            sessions[server] = (key(client), session)
            Task { await session.start() }
        }
    }

    /// `held`: a server that holds a TV channel is left to its keepalive, as in `RemoteModel.reconnect`.
    public func reconnect(except held: Set<String> = []) {
        for (server, entry) in sessions where !held.contains(server) {
            let session = entry.session
            Task { await session.reconnect() }
        }
    }
}

/// The iPad as a target: asked once, named, and only while Kinofin is open.
public enum PadTargetRules {
    public static let allowTitle = "Allow Other Devices to Control Kinofin"
    public static let prompt = "Other devices see this name when they choose where to play."
    public static let footer = "Other devices see this name. While Kinofin is open, they can play here and control playback."
    public static func name(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "iPad" : trimmed
    }
}
