import Foundation

/// One signed-in account's latest sessions, in account order when passed to `merge`.
public struct ServerSessions: Equatable, Sendable {
    public var serverID: String
    public var userID: String
    public var sessions: [RemoteSessionInfo]
    /// When this was made. `AwayRemote` does so as the server answers, and what plays goes on from there.
    public let arrival = Date()

    public init(serverID: String, userID: String, sessions: [RemoteSessionInfo]) {
        self.serverID = serverID
        self.userID = userID
        self.sessions = sessions
    }
}

public struct TargetSession: Equatable, Sendable {
    public var serverID: String
    public var session: RemoteSessionInfo

    public init(serverID: String, session: RemoteSessionInfo) {
        self.serverID = serverID
        self.session = session
    }
}

public enum TargetControl: CaseIterable, Hashable, Sendable {
    case play, playPause, seek, nextTrack, previousTrack, stop, audio, subtitle, volume, toggleMute
    case displayContent, displayMessage
}

public struct RemoteTarget: Equatable, Identifiable, Sendable {
    /// The raw values are what `RememberedTargets` has stored in UserDefaults since the first builds; keep them.
    public enum Kind: String, Sendable {
        case mac, tv, iPad, other

        public init(client: String) {
            switch KinofinInfo.ClientName(rawValue: client) {
            case .mac: self = .mac
            case .tv: self = .tv
            case .iPad: self = .iPad
            case .iPhone, nil: self = .other
            }
        }
    }

    public var name: String
    public var deviceID: String
    public var kind: Kind
    /// At most one per server, in account order.
    public var sessions: [TargetSession]
    public var id: String { deviceID }

    public init(name: String, deviceID: String, kind: Kind, sessions: [TargetSession]) {
        self.name = name
        self.deviceID = deviceID
        self.kind = kind
        self.sessions = sessions
    }

    /// If two servers report playback, the latest check-in wins; ties keep account order.
    public var servingSession: TargetSession? {
        sessions.filter { $0.session.nowPlayingItem != nil }.reduce(nil) { latest, next in
            guard let latest else { return next }
            return (next.session.lastPlaybackCheckIn ?? .distantPast) > (latest.session.lastPlaybackCheckIn ?? .distantPast)
                ? next : latest
        }
    }

    public var servingServerID: String? { servingSession?.serverID }
    public var playState: RemotePlayState? { servingSession?.session.playState }
    public var nowPlayingItem: RemoteNowPlayingItem? { servingSession?.session.nowPlayingItem }
    public var controls: Set<TargetControl> {
        (servingSession ?? sessions.first).map { SessionClient.controls(for: $0.session) } ?? []
    }

    /// False for a player that is there and plays no video. A closed one is asked once it opens.
    public var takesTitles: Bool {
        sessions.isEmpty || sessions.contains { SessionClient.controls(for: $0.session).contains(.play) }
    }
}

public struct RemotePlayRoute: Equatable, Sendable {
    public var destination: TargetSession
    public var play: RemotePlay

    public init(destination: TargetSession, play: RemotePlay) {
        self.destination = destination
        self.play = play
    }
}

public enum SessionClient {
    /// Missing servers contribute no new sessions; remembered targets and cached snapshots belong to the caller.
    public static func merge(_ servers: [ServerSessions], deviceID: String) -> [RemoteTarget] {
        var targets: [RemoteTarget] = []
        for server in servers {
            for session in server.sessions {
                guard session.userID == server.userID, session.deviceID != deviceID, !session.deviceID.isEmpty,
                    session.supportsRemoteControl == true, session.client != KinofinInfo.ClientName.iPhone.rawValue
                else { continue }
                if let index = targets.firstIndex(where: { $0.deviceID == session.deviceID }) {
                    if !targets[index].sessions.contains(where: { $0.serverID == server.serverID }) {
                        targets[index].sessions.append(TargetSession(serverID: server.serverID, session: session))
                    }
                } else {
                    targets.append(RemoteTarget(
                        name: session.deviceName, deviceID: session.deviceID, kind: RemoteTarget.Kind(client: session.client),
                        sessions: [TargetSession(serverID: server.serverID, session: session)]))
                }
            }
        }
        return targets
    }

    /// An explicit pick stays on its server; automatic Play leaves Kinofin's copy and track defaults to the target.
    public static func playRoute(
        to target: RemoteTarget, item: MergedItem, unreachable: Set<String>, explicit: PlayableCopy? = nil,
        audioStreamIndex: Int? = nil, subtitleStreamIndex: Int? = nil, startPositionTicks: Int64? = nil
    ) -> RemotePlayRoute? {
        let available = target.sessions.filter {
            !unreachable.contains($0.serverID) && controls(for: $0.session).contains(.play)
        }
        // A channel has no file to choose and no place to go on from, so any player takes it by its ID.
        if item.representative.type == .channel {
            for destination in available {
                guard let copy = item.copies.first(where: { $0.serverID == destination.serverID }) else { continue }
                return RemotePlayRoute(
                    destination: destination, play: RemotePlay(itemIDs: [copy.item.id], startPositionTicks: 0))
            }
            return nil
        }
        let start = startPositionTicks ?? item.resumeTicks ?? 0
        if let explicit {
            guard let destination = available.first(where: { $0.serverID == explicit.serverID }),
                item.copies.contains(where: { $0.serverID == explicit.serverID && $0.item.id == explicit.itemID }),
                let sourceID = explicit.source.id
            else { return nil }
            return RemotePlayRoute(destination: destination, play: RemotePlay(
                itemIDs: [explicit.itemID], startPositionTicks: start, mediaSourceID: sourceID,
                audioStreamIndex: audioStreamIndex, subtitleStreamIndex: subtitleStreamIndex))
        }
        if target.kind == .other {
            // Other players cannot resolve a merged title: fetch their sources before asking for a route.
            let servers = Set(available.map(\.serverID))
            let copies = item.copies.filter { servers.contains($0.serverID) }.flatMap { copy in
                (copy.item.mediaSources ?? []).filter { $0.id != nil }.map {
                    PlayableCopy(serverID: copy.serverID, serverName: "", itemID: copy.item.id, source: $0)
                }
            }
            guard let best = CopyChoice.defaultCopy(
                copies, display: DisplayCapabilities(supportsHDR: true, maxHeight: .max), unreachable: []),
                let destination = available.first(where: { $0.serverID == best.serverID })
            else { return nil }
            return RemotePlayRoute(destination: destination, play: RemotePlay(
                itemIDs: [best.itemID], startPositionTicks: start, mediaSourceID: best.source.id))
        }
        let candidates = available.filter { session in item.copies.contains { $0.serverID == session.serverID } }
        guard let destination = candidates.first(where: { $0.serverID == target.servingServerID }) ?? candidates.first,
            let copy = item.copies.first(where: { $0.serverID == destination.serverID })
        else { return nil }
        return RemotePlayRoute(destination: destination, play: RemotePlay(itemIDs: [copy.item.id], startPositionTicks: start))
    }

    /// The copy a device is best sent when it has to be told which: the best picture on the servers it is signed in to.
    /// Closed, it may be signed in to any.
    public static func bestCopy(_ copies: [PlayableCopy], for target: RemoteTarget) -> PlayableCopy? {
        let servers = Set(target.sessions.map(\.serverID))
        return CopyChoice.defaultCopy(copies.filter { servers.isEmpty || servers.contains($0.serverID) },
            display: DisplayCapabilities(supportsHDR: true, maxHeight: .max), unreachable: [])
    }

    /// Track indexes belong to the serving source; all other controls may use another reachable session.
    public static func commandRoute(
        to target: RemoteTarget, control: TargetControl, unreachable: Set<String>
    ) -> TargetSession? {
        if control == .audio || control == .subtitle {
            guard let serving = target.servingSession, !unreachable.contains(serving.serverID),
                controls(for: serving.session).contains(control)
            else { return nil }
            return serving
        }
        let available = target.sessions.filter {
            guard !unreachable.contains($0.serverID) else { return false }
            if control == .seek {
                // The other session can be idle while the target's one player is seekable.
                return target.playState?.canSeek == true && $0.session.supportsRemoteControl == true
            }
            return controls(for: $0.session).contains(control)
        }
        return available.first(where: { $0.serverID == target.servingServerID }) ?? available.first
    }

    public static func controls(for session: RemoteSessionInfo) -> Set<TargetControl> {
        guard session.supportsRemoteControl == true else { return [] }
        // Play, Pause, Stop and seeking are messages of their own: Jellyfin's apps for Android TV, Samsung, LG and
        // the web take them and leave them out of their list, which decides only the rest.
        var controls: Set<TargetControl> = [.playPause, .nextTrack, .previousTrack, .stop]
        if session.playsVideo { controls.insert(.play) }
        if session.playState?.canSeek == true { controls.insert(.seek) }
        let commands = Set(session.supportedCommands)
        let named: [(String, TargetControl)] = [
            ("SetAudioStreamIndex", .audio), ("SetSubtitleStreamIndex", .subtitle), ("SetVolume", .volume),
            ("ToggleMute", .toggleMute), ("DisplayContent", .displayContent), ("DisplayMessage", .displayMessage),
        ]
        for (command, control) in named where commands.contains(command) { controls.insert(control) }
        return controls
    }

    /// Midpoints cancel server processing time; network transit is assumed symmetric.
    public static func clockOffset(_ time: ServerUtcTime, sent: Date, received: Date) -> TimeInterval {
        (time.requestReceptionTime.timeIntervalSince(sent) + time.responseTransmissionTime.timeIntervalSince(received)) / 2
    }

    /// Where the title is at `date`, from a list that came at `arrival`. Not counted from the last report: between two
    /// of them the server moves the place on by itself, and the time since would count twice.
    public static func positionTicks(for session: RemoteSessionInfo, since arrival: Date, at date: Date) -> Int64? {
        guard let position = session.playState?.positionTicks else { return nil }
        var ticks = Double(position)
        if session.nowPlayingItem != nil, session.playState?.isPaused == false {
            ticks += date.timeIntervalSince(arrival) * 10_000_000
        }
        if let length = session.nowPlayingItem?.length { ticks = min(ticks, Double(length)) }
        // Double rounds Int64.max upward; keep malformed server positions from trapping on conversion.
        if ticks >= Double(Int64.max) { return Int64.max }
        return Int64(max(ticks, 0))
    }
}
