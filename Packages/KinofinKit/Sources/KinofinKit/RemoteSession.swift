import Foundation

/// One WebSocket to a server: text in, text out. `cancel()` ends a `receive()` waiting on it.
public protocol WebSocket: Sendable {
    func send(_ text: String) async throws
    func receive() async throws -> String
    func cancel()
}

public typealias SocketOpener = @Sendable (URLRequest) -> any WebSocket

public final class URLSessionSocket: WebSocket {
    /// 30 s without data: a healthy socket hears a KeepAlive reply every 20 s, and a handshake to a server that went
    /// away gives up soon.
    /// No redirects at all: the upgrade carries the token in its URL and header, and a server that redirects its socket
    /// is not one to follow (commit security review, 2026-12-05).
    private static let session = URLSession(
        configuration: URLSessionTransport.makeConfiguration(timeout: 30), delegate: NoRedirects(), delegateQueue: nil)
    private let task: URLSessionWebSocketTask

    public static let open: SocketOpener = { URLSessionSocket(request: $0) }

    init(request: URLRequest) {
        let trust = ServerAccess.trustDelegate(for: request)
        // A session goes on taking a certificate it took once: one trusted by hand is taken for this socket only.
        let session = trust == nil ? Self.session
            : URLSession(configuration: Self.session.configuration, delegate: NoRedirects(), delegateQueue: nil)
        task = session.webSocketTask(with: ServerAccess.prepared(request))
        task.delegate = trust
        // URLSession ends a socket at a message over 1 MB. With each list of sessions Jellyfin 10.11 sends all that a web
        // player has queued, whole, 15 KB a title: past some seventy of them every list ended the socket, the next one's
        // first too, so the app connected again without end and lost most of what was pressed.
        task.maximumMessageSize = 16 << 20
        task.resume()
        if trust != nil { session.finishTasksAndInvalidate() }
    }

    public func send(_ text: String) async throws { try await task.send(.string(text)) }

    public func receive() async throws -> String {
        switch try await task.receive() {
        case .string(let text): return text
        case .data(let data): return String(decoding: data, as: UTF8.self)
        @unknown default: return ""
        }
    }

    public func cancel() { task.cancel(with: .goingAway, reason: nil) }
}

/// What another device asks of this Mac through the server (Jellyfin's session remote control).
public enum RemoteCommand: Equatable, Sendable {
    case play(RemotePlay)
    case playPause, pause, unpause, stop, nextTrack, previousTrack, rewind, fastForward
    case seek(ticks: Int64)
    case audio(Int)
    /// nil turns subtitles off (-1 on the wire).
    case subtitle(Int?)
    /// 0 to 100.
    case setVolume(Int)
    case volumeUp, volumeDown, mute, unmute, toggleMute
    case displayContent(itemID: String)
    case displayMessage(header: String, text: String)
    /// Not from the server: the session took this Mac's capabilities. A reconnect makes a new session on the server,
    /// which shows nothing playing until told, so this is the moment to report.
    case connected
    /// Nor a request: something of this person's was watched, marked or made a favourite, on this device or another.
    /// `folders`: the season or folder each of them is in, which the server names with it, and a show made a favourite.
    case titlesChanged(Set<String>, folders: Set<String>)
    /// Nor a request: titles were added to the server, or taken out.
    case libraryChanged
}

/// A Play: the items in the sending server's IDs, where to start, and an explicit copy and tracks only when the
/// sender picked them.
public struct RemotePlay: Equatable, Sendable {
    public var itemIDs: [String]
    /// nil when the sender gave none.
    public var startIndex: Int?
    public var startPositionTicks: Int64?
    public var mediaSourceID: String?
    public var audioStreamIndex: Int?
    public var subtitleStreamIndex: Int?

    public init(
        itemIDs: [String], startIndex: Int? = nil, startPositionTicks: Int64? = nil, mediaSourceID: String? = nil,
        audioStreamIndex: Int? = nil, subtitleStreamIndex: Int? = nil
    ) {
        self.itemIDs = itemIDs
        self.startIndex = startIndex
        self.startPositionTicks = startPositionTicks
        self.mediaSourceID = mediaSourceID
        self.audioStreamIndex = audioStreamIndex
        self.subtitleStreamIndex = subtitleStreamIndex
    }

    /// `ItemIds[StartIndex]`: the server expands one episode into the rest of its show, and Up Next decides what
    /// follows here.
    public var itemID: String? { itemIDsFromStart.first }
    var itemIDsFromStart: ArraySlice<String> {
        itemIDs[(startIndex.flatMap { itemIDs.indices.contains($0) ? $0 : nil } ?? 0)...]
    }

    /// The copy, or tracks of it, were picked by hand. Jellyfin's own web app sends what its page shows with every
    /// Play, picked or not, but never a start index with it (its item page and SessionPlayer, 10.11). Kinofin sends one
    /// with every pick.
    public var isPicked: Bool { startIndex != nil && mediaSourceID != nil }
}

/// A message from the server's socket that this Mac acts on; everything else (Sessions, RefreshProgress…) decodes to
/// nil and is ignored.
public enum SocketMessage: Equatable, Sendable {
    case command(RemoteCommand)
    case forceKeepAlive
    case keepAlive

    public init?(text: String) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
            let type = object["MessageType"] as? String
        else { return nil }
        let data = object["Data"] as? [String: Any] ?? [:]
        switch type {
        case "KeepAlive": self = .keepAlive
        case "ForceKeepAlive": self = .forceKeepAlive
        case "UserDataChanged":
            let named = data["UserDataList"] as? [[String: Any]] ?? []
            // What holds others says how many of them aren't watched (as 10.11 and 12.4 answered).
            func ids(folders: Bool) -> Set<String> {
                Set(named.filter { ($0["UnplayedItemCount"] != nil) == folders }.compactMap { $0["ItemId"] as? String })
            }
            self = .command(.titlesChanged(ids(folders: false), folders: ids(folders: true)))
        case "LibraryChanged":
            // What a scan only looked at again is no news. Which library it is about isn't said: `CollectionFolders`
            // names them all (as 10.11 and 12.4 sent it, half a minute after the last file).
            let isNews = ["ItemsAdded", "ItemsRemoved"].contains { (data[$0] as? [String])?.isEmpty == false }
            guard isNews else { return nil }
            self = .command(.libraryChanged)
        case "Play":
            // PlayNext, PlayLast and the mixes queue on a player with a queue of its own; this one plays now only.
            guard data["PlayCommand"] as? String ?? "PlayNow" == "PlayNow",
                let ids = data["ItemIds"] as? [String], !ids.isEmpty
            else { return nil }
            self = .command(
                .play(
                    RemotePlay(
                        itemIDs: ids, startIndex: Self.int(data["StartIndex"]),
                        startPositionTicks: Self.int64(data["StartPositionTicks"]),
                        mediaSourceID: (data["MediaSourceId"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                        audioStreamIndex: Self.int(data["AudioStreamIndex"]),
                        subtitleStreamIndex: Self.int(data["SubtitleStreamIndex"]))))
        case "Playstate":
            let command: RemoteCommand
            switch data["Command"] as? String {
            case "PlayPause": command = .playPause
            case "Pause": command = .pause
            case "Unpause": command = .unpause
            case "Stop": command = .stop
            case "NextTrack": command = .nextTrack
            case "PreviousTrack": command = .previousTrack
            case "Rewind": command = .rewind
            case "FastForward": command = .fastForward
            case "Seek":
                guard let ticks = Self.int64(data["SeekPositionTicks"]) else { return nil }
                command = .seek(ticks: ticks)
            default: return nil
            }
            self = .command(command)
        case "GeneralCommand":
            guard let command = Self.general(data["Name"] as? String, data["Arguments"] as? [String: Any] ?? [:]) else {
                return nil
            }
            self = .command(command)
        default: return nil
        }
    }

    /// Arguments arrive as strings: `{"Index":"2"}`.
    private static func general(_ name: String?, _ arguments: [String: Any]) -> RemoteCommand? {
        switch name {
        case "SetAudioStreamIndex": int(arguments["Index"]).map(RemoteCommand.audio)
        case "SetSubtitleStreamIndex": int(arguments["Index"]).map { .subtitle($0 < 0 ? nil : $0) }
        case "SetVolume": int(arguments["Volume"]).map { .setVolume(min(max($0, 0), 100)) }
        case "VolumeUp": .volumeUp
        case "VolumeDown": .volumeDown
        case "Mute": .mute
        case "Unmute": .unmute
        case "ToggleMute": .toggleMute
        case "DisplayContent": (arguments["ItemId"] as? String).map { .displayContent(itemID: $0) }
        case "DisplayMessage":
            (arguments["Text"] as? String).map {
                .displayMessage(header: arguments["Header"] as? String ?? "", text: $0)
            }
        default: nil
        }
    }

    private static func int64(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber { return number.int64Value }
        return (value as? String).flatMap { Int64($0) }
    }

    private static func int(_ value: Any?) -> Int? { int64(value).map { Int($0) } }
}

/// What this Mac tells the server it is: a video player that takes the commands above. No DeviceProfile:
/// the server keeps it per device and falls back to it when opening media, so a stub would be a latent playback bug.
public struct SessionCapabilities: Encodable, Sendable, Equatable {
    public var playableMediaTypes = ["Video"]
    public var supportedCommands: [String]
    public var supportsMediaControl = true
    public var supportsPersistentIdentifier = true

    /// Volume is Kinofin's player volume, never the system's.
    public static let mac = SessionCapabilities(supportedCommands: [
        "Play", "PlayState", "PlayMediaSource", "SetAudioStreamIndex", "SetSubtitleStreamIndex", "DisplayContent",
        "DisplayMessage", "SetVolume", "VolumeUp", "VolumeDown", "Mute", "Unmute", "ToggleMute",
    ])

    public static let controller = SessionCapabilities(supportedCommands: [], supportsMediaControl: false)

    enum CodingKeys: String, CodingKey {
        case playableMediaTypes = "PlayableMediaTypes"
        case supportedCommands = "SupportedCommands"
        case supportsMediaControl = "SupportsMediaControl"
        case supportsPersistentIdentifier = "SupportsPersistentIdentifier"
    }
}

extension JellyfinClient {
    /// `/socket` with the token and device ID, and the same Authorization header as every request: the server keys
    /// sessions by Client, DeviceId and user, so the socket joins this Mac's session instead of making another.
    public func socketRequest() throws -> URLRequest {
        guard let token, var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw JellyfinError.unauthorized
        }
        components.scheme = components.scheme?.lowercased() == "https" ? "wss" : "ws"
        components.percentEncodedPath += "/socket"
        components.queryItems = [
            URLQueryItem(name: "ApiKey", value: token), URLQueryItem(name: "deviceId", value: identity.deviceID),
        ]
        guard let url = components.url else { throw JellyfinError.invalidAddress }
        var request = URLRequest(url: url)
        request.setValue(identity.authorization(token: token), forHTTPHeaderField: "Authorization")
        return request
    }

    public func postCapabilities(_ capabilities: SessionCapabilities = .mac) async throws {
        _ = try await exchange("POST", "/Sessions/Capabilities/Full", body: capabilities)
    }
}

/// One server's socket, as a target or controller, with the same keepalive, backoff and reconnect life.
public actor RemoteSession {
    public enum Connection: Equatable, Sendable {
        case connected, disconnected
        /// It stands, but brings no more lists: one was over `longestList`. Whoever wants the next one asks for it.
        case crowded
    }

    /// A longer list is mostly other people's. An administrator is sent everybody's sessions, whole, at each report of
    /// anybody's: beside thirty who watch, three times a second and 6.5 GB an hour. No interval changes that.
    public static let longestList = 64 << 10

    public enum Role: Sendable {
        case target(@Sendable (RemoteCommand) -> Void)
        case controller(
            sessions: @Sendable ([RemoteSessionInfo]) -> Void,
            connection: @Sendable (Connection) -> Void,
            command: @Sendable (RemoteCommand) -> Void)
    }

    public nonisolated let serverID: String
    private let client: JellyfinClient
    private let open: SocketOpener
    private let sleep: @Sendable (Duration) async throws -> Void
    private let capabilities: SessionCapabilities
    private let role: Role
    private var socket: (any WebSocket)?
    private var running: Task<Void, Never>?
    /// The wait before the next attempt, which a reconnect cuts short.
    private var waiting: Task<Void, any Error>?
    private var missed = 0
    /// The server spoke on this socket, and took the capabilities or subscription.
    private var spoke = false, announced = false, crowded = false
    private var now = false
    private var stopping = false
    private var pendingStart = false
    private var connectionID: UUID?
    private var announcing: Task<Void, Never>?

    public static let keepAliveEvery: Duration = .seconds(20)
    public static let missedLimit = 3

    public init(
        serverID: String, client: JellyfinClient, open: @escaping SocketOpener,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        capabilities: SessionCapabilities = .mac, role: Role
    ) {
        self.serverID = serverID
        self.client = client
        self.open = open
        self.sleep = sleep
        self.capabilities = capabilities
        self.role = role
    }

    /// The wait before the next attempt after `failures` in a row: 2, 4, 8, 16, then 30 s.
    public static func backoff(after failures: Int) -> Duration {
        .seconds(min(2 << min(max(failures - 1, 0), 4), 30))
    }

    public func start() {
        if stopping {
            pendingStart = true
            return
        }
        guard running == nil else { return }
        pendingStart = false
        running = Task { await run() }
    }

    public func stop() async {
        pendingStart = false
        guard !stopping else { return }
        stopping = true
        let running = self.running
        waiting?.cancel()
        if case .controller = role {
            // Finish an in-flight SessionsStart before sending its matching SessionsStop.
            await announcing?.value
            if let socket { try? await socket.send(#"{"MessageType":"SessionsStop"}"#) }
        }
        running?.cancel()
        socket?.cancel()
        await running?.value
        self.running = nil
        waiting = nil
        socket = nil
        now = false
        stopping = false
        if pendingStart { start() }
    }

    /// The server has spoken here, to the same person as on `old`: it knows this device by this connection too.
    /// Jellyfin 12 keeps a session for each person on a device.
    public func replaces(_ old: RemoteSession) -> Bool { spoke && old.client.userID == client.userID }

    /// A new socket at once, without the wait: the Mac woke, or the network changed under the old one.
    public func reconnect() {
        guard running != nil, !stopping else { return }
        if let waiting { return waiting.cancel() }
        now = true
        socket?.cancel()
    }

    private func run() async {
        var failures = 0
        while !Task.isCancelled, !stopping {
            guard let request = try? client.socketRequest() else { return }
            var connected = false
            // The request carries the token: nothing opens at an address that may be another machine's by now. Nor at a
            // login proxy that refuses this server's headers, until its next check gets through.
            if await client.isThere(), !ServerAccess.refusesHeaders(at: client.baseURL), !Task.isCancelled, !stopping {
                let socket = open(request)
                self.socket = socket
                connected = await serve(socket)
                socket.cancel()
                self.socket = nil
            }
            guard !Task.isCancelled, !stopping else { return }
            if now {
                now = false
                failures = 0
                continue
            }
            failures = connected ? 1 : failures + 1
            let wait = Task { [sleep, failures] in try await sleep(Self.backoff(after: failures)) }
            waiting = wait
            // Cut short by `reconnect()`: the next attempt now, and from the shortest wait if it fails.
            if case .failure = await wait.result { failures = 0 }
            waiting = nil
        }
    }

    /// Reads until the socket ends; true when the server spoke on it, which is when it counts as connected.
    private func serve(_ socket: any WebSocket) async -> Bool {
        let id = UUID()
        connectionID = id
        missed = 0
        (spoke, announced, crowded) = (false, false, false)
        let keepAlive = Task { await keepAlive(socket, id: id) }
        defer {
            keepAlive.cancel()
            announcing?.cancel()
            announcing = nil
            connectionID = nil
            if spoke, case .controller(_, let connection, _) = role { connection(.disconnected) }
            spoke = false
        }
        while let text = try? await socket.receive() {
            if stopping { continue }
            missed = 0
            if !spoke {
                spoke = true
                // The server sends ForceKeepAlive as the socket opens: from here the session takes commands.
                if case .controller(_, let connection, _) = role { connection(.connected) }
                announcing = Task { await announce(socket, id: id) }
            }
            switch role {
            case .target(let received):
                if case .command(let command)? = SocketMessage(text: text) { received(command) }
            case .controller(let sessions, let connection, let received):
                if let message = try? JellyfinJSON.decoder.decode(SessionsMessage.self, from: Data(text.utf8)),
                    message.messageType == "Sessions"
                {
                    sessions(message.data.sessions)
                    if !crowded, text.utf8.count > Self.longestList {
                        crowded = true
                        connection(.crowded)
                        try? await socket.send(#"{"MessageType":"SessionsStop"}"#)
                    }
                } else if case .command(let command)? = SocketMessage(text: text) {
                    // An iPad other devices may control gets their commands here (`RemoteModel.capabilities`).
                    received(command)
                }
            }
        }
        return spoke
    }

    /// A failed capability post or subscription is tried again with the next KeepAlive.
    private func announce(_ socket: any WebSocket, id: UUID) async {
        guard connectionID == id, spoke, !announced, !stopping else { return }
        announced = true
        do {
            switch role {
            case .target:
                try await client.postCapabilities(capabilities)
            case .controller:
                // The least time between two lists for what the server changes by itself: it moves a playing device's
                // place on every second. A report, a start, a stop or a device that comes or goes brings one at once,
                // and players report every 10 s. No longer than this: a player that opens its socket only after saying
                // what it can do is in the next list, not in one of its own.
                try await socket.send(#"{"MessageType":"SessionsStart","Data":"0,15000"}"#)
            }
        } catch {
            guard connectionID == id else { return }
            announced = false
            return
        }
        guard connectionID == id, !stopping else { return }
        if case .target(let received) = role { received(.connected) }
    }

    private func keepAlive(_ socket: any WebSocket, id: UUID) async {
        while true {
            do { try await sleep(Self.keepAliveEvery) } catch { return }
            guard !Task.isCancelled, connectionID == id, !stopping else { return }
            if missed >= Self.missedLimit {
                socket.cancel()
                return
            }
            missed += 1
            try? await socket.send(#"{"MessageType":"KeepAlive"}"#)
            await announce(socket, id: id)
        }
    }

    private struct SessionsMessage: Decodable {
        let messageType: String
        let data: JellyfinClient.SessionList
        enum CodingKeys: String, CodingKey { case messageType = "MessageType", data = "Data" }
    }
}

final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
