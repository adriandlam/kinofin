import Foundation
import KinofinKit

/// The Mac and iPad's target sockets. Commands cross the socket actor as Sendable values, then run on MainActor.
@MainActor public final class TargetSessions {
    private var sessions: [String: (key: String, session: RemoteSession)] = [:]
    private let open: SocketOpener
    private let sleep: @Sendable (Duration) async throws -> Void
    private let commands: AsyncStream<(String, RemoteCommand)>.Continuation
    private var reader: Task<Void, Never>?
    private var stopping: [Task<Void, Never>] = []

    public init(open: @escaping SocketOpener,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        received: @escaping @MainActor (String, RemoteCommand) -> Void) {
        self.open = open
        self.sleep = sleep
        let (stream, continuation) = AsyncStream.makeStream(of: (String, RemoteCommand).self)
        commands = continuation
        reader = Task {
            for await (server, command) in stream {
                guard !Task.isCancelled else { break }
                received(server, command)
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

    public func sync(_ clients: [(serverID: String, client: JellyfinClient)]) {
        let wanted = Dictionary(clients.map { ($0.serverID, $0.client) }, uniquingKeysWith: { a, _ in a })
        for (server, entry) in sessions where wanted[server].map(Self.key) != entry.key {
            let session = entry.session
            stopping.append(Task { await session.stop() })
            sessions[server] = nil
        }
        for (server, client) in wanted where sessions[server] == nil {
            let session = RemoteSession(serverID: server, client: client, open: open, sleep: sleep,
                role: .target { [commands] in commands.yield((server, $0)) })
            sessions[server] = (Self.key(client), session)
            Task { await session.start() }
        }
    }

    /// Returns once every session `sync` let go has closed, so what's posted next isn't overtaken by their sockets.
    public func idle() async {
        let pending = stopping
        for task in pending { await task.value }
        stopping.removeAll { pending.contains($0) }
    }

    public func reconnect() {
        for entry in sessions.values { let session = entry.session; Task { await session.reconnect() } }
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
