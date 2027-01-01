import Foundation

/// The small part of a session's item a remote needs; unlike a library item it needn't carry ServerId or Type.
public struct RemoteNowPlayingItem: Decodable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var seriesName: String?
    public var parentIndexNumber: Int?
    public var indexNumber: Int?
    public var runTimeTicks: Int64?
    public var mediaStreams: [MediaStream]?
    public var userData: UserData?
    /// "TV" or "Radio": only a TV channel says so.
    public var channelType: String?
    /// Nil where the server doesn't know it, also when it says 0: every skip went to the start.
    package var length: Int64? { runTimeTicks.flatMap { $0 > 0 ? $0 : nil } }

    public init(
        id: String, name: String, seriesName: String? = nil, parentIndexNumber: Int? = nil,
        indexNumber: Int? = nil, runTimeTicks: Int64? = nil, mediaStreams: [MediaStream]? = nil,
        userData: UserData? = nil, channelType: String? = nil
    ) {
        self.id = id
        self.name = name
        self.seriesName = seriesName
        self.parentIndexNumber = parentIndexNumber
        self.indexNumber = indexNumber
        self.runTimeTicks = runTimeTicks
        self.mediaStreams = mediaStreams
        self.userData = userData
        self.channelType = channelType
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name", seriesName = "SeriesName", parentIndexNumber = "ParentIndexNumber"
        case indexNumber = "IndexNumber", runTimeTicks = "RunTimeTicks", mediaStreams = "MediaStreams", userData = "UserData"
        case channelType = "ChannelType"
    }
}

public struct RemotePlayState: Decodable, Equatable, Sendable {
    public var positionTicks: Int64?
    public var isPaused: Bool?
    public var isMuted: Bool?
    public var volumeLevel: Int?
    public var canSeek: Bool?
    public var audioStreamIndex: Int?
    public var subtitleStreamIndex: Int?
    public var mediaSourceID: String?
    public var playMethod: String?

    public init(
        positionTicks: Int64? = nil, isPaused: Bool? = nil, isMuted: Bool? = nil, volumeLevel: Int? = nil,
        canSeek: Bool? = nil, audioStreamIndex: Int? = nil, subtitleStreamIndex: Int? = nil, mediaSourceID: String? = nil, playMethod: String? = nil
    ) {
        self.positionTicks = positionTicks
        self.isPaused = isPaused
        self.isMuted = isMuted
        self.volumeLevel = volumeLevel
        self.canSeek = canSeek
        self.audioStreamIndex = audioStreamIndex
        self.subtitleStreamIndex = subtitleStreamIndex
        self.mediaSourceID = mediaSourceID
        self.playMethod = playMethod
    }

    enum CodingKeys: String, CodingKey {
        case positionTicks = "PositionTicks", isPaused = "IsPaused", isMuted = "IsMuted", volumeLevel = "VolumeLevel"
        case canSeek = "CanSeek", audioStreamIndex = "AudioStreamIndex", subtitleStreamIndex = "SubtitleStreamIndex"
        case mediaSourceID = "MediaSourceId", playMethod = "PlayMethod"
    }
}

public struct RemoteSessionInfo: Decodable, Equatable, Sendable {
    public var id: String
    public var userID: String?
    public var deviceID: String
    public var deviceName: String
    public var client: String
    public var supportsRemoteControl: Bool?
    public var playableMediaTypes: [String]?
    public var capabilities: Capabilities?
    public var nowPlayingItem: RemoteNowPlayingItem?
    public var playState: RemotePlayState?
    public var lastPlaybackCheckIn: Date?

    public struct Capabilities: Decodable, Equatable, Sendable {
        public var supportedCommands: [String]?
        public init(supportedCommands: [String]) { self.supportedCommands = supportedCommands }
        enum CodingKeys: String, CodingKey { case supportedCommands = "SupportedCommands" }
    }

    public var supportedCommands: [String] { capabilities?.supportedCommands ?? [] }

    /// A music player says "Audio" alone. One that says nothing is taken for a video player.
    public var playsVideo: Bool { playableMediaTypes.map { $0.isEmpty || $0.contains("Video") } ?? true }

    public init(
        id: String, userID: String?, deviceID: String, deviceName: String, client: String,
        supportsRemoteControl: Bool = true, playableMediaTypes: [String]? = nil, supportedCommands: [String] = [],
        nowPlayingItem: RemoteNowPlayingItem? = nil, playState: RemotePlayState? = nil, lastPlaybackCheckIn: Date? = nil
    ) {
        self.id = id
        self.userID = userID
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.client = client
        self.supportsRemoteControl = supportsRemoteControl
        self.playableMediaTypes = playableMediaTypes
        self.capabilities = Capabilities(supportedCommands: supportedCommands)
        self.nowPlayingItem = nowPlayingItem
        self.playState = playState
        self.lastPlaybackCheckIn = lastPlaybackCheckIn
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id", userID = "UserId", deviceID = "DeviceId", deviceName = "DeviceName", client = "Client"
        case supportsRemoteControl = "SupportsRemoteControl"
        case playableMediaTypes = "PlayableMediaTypes"
        case capabilities = "Capabilities"
        case nowPlayingItem = "NowPlayingItem", playState = "PlayState", lastPlaybackCheckIn = "LastPlaybackCheckIn"
    }
}

public struct ServerUtcTime: Decodable, Equatable, Sendable {
    public var requestReceptionTime: Date
    public var responseTransmissionTime: Date

    public init(requestReceptionTime: Date, responseTransmissionTime: Date) {
        self.requestReceptionTime = requestReceptionTime
        self.responseTransmissionTime = responseTransmissionTime
    }

    enum CodingKeys: String, CodingKey {
        case requestReceptionTime = "RequestReceptionTime", responseTransmissionTime = "ResponseTransmissionTime"
    }
}

extension JellyfinClient {
    struct SessionList: Decodable {
        let sessions: [RemoteSessionInfo]

        init(from decoder: any Decoder) throws {
            var list = try decoder.unkeyedContainer()
            var sessions: [RemoteSessionInfo] = []
            while !list.isAtEnd {
                let entry = try list.superDecoder()
                guard let session = try? RemoteSessionInfo(from: entry),
                    [session.id, session.client, session.deviceID, session.deviceName].allSatisfy({
                        !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    })
                else { continue }
                sessions.append(session)
            }
            self.sessions = sessions
        }
    }

    /// The devices whose connection is open, so that a Play gets there. Without `activeWithinSeconds`: the server
    /// counts from a device's last request, and a TV that stands at its Home sends none. After sixteen minutes it was
    /// missing from Play On.
    public func sessions() async throws -> [RemoteSessionInfo] {
        guard let userID else { throw JellyfinError.unauthorized }
        let list: SessionList = try await send(
            "GET", "/Sessions", query: [URLQueryItem(name: "controllableByUserId", value: userID)])
        return list.sessions
    }

    public func utcTime() async throws -> ServerUtcTime { try await send("GET", "/GetUtcTime") }

    /// Measured once per server per connect; positive means the server's clock is ahead.
    public func clockOffset() async throws -> TimeInterval {
        let sent = Date()
        let time = try await utcTime()
        return SessionClient.clockOffset(time, sent: sent, received: Date())
    }

    public func play(sessionID: String, play: RemotePlay) async throws {
        // What follows the first goes along, for a player with a queue of its own. A hundred at most: they go in the
        // address, and a server refuses one over 8 KB.
        let itemIDs = play.itemIDsFromStart.prefix(100).joined(separator: ",")
        guard !itemIDs.isEmpty else { throw JellyfinError.invalidAddress }
        var query = [
            URLQueryItem(name: "playCommand", value: "PlayNow"), URLQueryItem(name: "itemIds", value: itemIDs),
            URLQueryItem(name: "startPositionTicks", value: String(play.startPositionTicks ?? 0)),
        ]
        if let source = play.mediaSourceID { query.append(URLQueryItem(name: "mediaSourceId", value: source)) }
        if let index = play.audioStreamIndex { query.append(URLQueryItem(name: "audioStreamIndex", value: String(index))) }
        if let index = play.subtitleStreamIndex { query.append(URLQueryItem(name: "subtitleStreamIndex", value: String(index))) }
        // Always the first of those sent: it says that the copy or its tracks were picked (`RemotePlay.isPicked`).
        if play.mediaSourceID != nil { query.append(URLQueryItem(name: "startIndex", value: "0")) }
        _ = try await exchange("POST", "/Sessions/\(segment(sessionID))/Playing", query: query)
    }

    /// A device that is paused already is sent nothing: Jellyfin's app for Fire TV and Android TV takes every Pause as
    /// Play/Pause, and would start.
    public func pause(_ target: RemoteTarget, sessionID: String) async throws {
        guard target.playState?.isPaused != true else { return }
        _ = try await exchange("POST", "/Sessions/\(segment(sessionID))/Playing/Pause")
    }

    public func playPause(sessionID: String) async throws {
        _ = try await exchange("POST", "/Sessions/\(segment(sessionID))/Playing/PlayPause")
    }

    /// Steps, scrub releases and Skip Intro all send an absolute position.
    public func seek(sessionID: String, ticks: Int64) async throws {
        _ = try await exchange("POST", "/Sessions/\(segment(sessionID))/Playing/Seek", query: [
            URLQueryItem(name: "seekPositionTicks", value: String(ticks)),
        ])
    }

    public func nextTrack(sessionID: String) async throws {
        _ = try await exchange("POST", "/Sessions/\(segment(sessionID))/Playing/NextTrack")
    }

    public func previousTrack(sessionID: String) async throws {
        _ = try await exchange("POST", "/Sessions/\(segment(sessionID))/Playing/PreviousTrack")
    }

    public func stop(sessionID: String) async throws {
        _ = try await exchange("POST", "/Sessions/\(segment(sessionID))/Playing/Stop")
    }

    public func setAudioStream(sessionID: String, index: Int) async throws {
        try await sessionCommand(sessionID, name: "SetAudioStreamIndex", arguments: ["Index": String(index)])
    }

    public func setSubtitleStream(sessionID: String, index: Int?) async throws {
        try await sessionCommand(sessionID, name: "SetSubtitleStreamIndex", arguments: ["Index": String(index ?? -1)])
    }

    public func setVolume(sessionID: String, volume: Int) async throws {
        try await sessionCommand(sessionID, name: "SetVolume", arguments: ["Volume": String(min(max(volume, 0), 100))])
    }

    public func toggleMute(sessionID: String) async throws {
        _ = try await exchange("POST", "/Sessions/\(segment(sessionID))/Command/ToggleMute")
    }

    public func view(sessionID: String, itemType: ItemKind, itemID: String, itemName: String) async throws {
        _ = try await exchange("POST", "/Sessions/\(segment(sessionID))/Viewing", query: [
            URLQueryItem(name: "itemType", value: itemType.rawValue), URLQueryItem(name: "itemId", value: itemID),
            URLQueryItem(name: "itemName", value: itemName),
        ])
    }

    public func message(sessionID: String, header: String, text: String) async throws {
        _ = try await exchange("POST", "/Sessions/\(segment(sessionID))/Message", body: ["Header": header, "Text": text])
    }

    private func sessionCommand(_ id: String, name: String, arguments: [String: String]) async throws {
        struct Command: Encodable, Sendable {
            let name: String
            let arguments: [String: String]
            enum CodingKeys: String, CodingKey { case name = "Name", arguments = "Arguments" }
        }
        _ = try await exchange("POST", "/Sessions/\(segment(id))/Command", body: Command(name: name, arguments: arguments))
    }
}
