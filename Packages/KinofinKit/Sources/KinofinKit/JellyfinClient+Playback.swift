import Foundation

public struct PlaybackInfo: Decodable, Sendable {
    public let mediaSources: [MediaSource]
    public let playSessionID: String

    public init(mediaSources: [MediaSource], playSessionID: String) { self.mediaSources = mediaSources; self.playSessionID = playSessionID }

    enum CodingKeys: String, CodingKey { case mediaSources = "MediaSources", playSessionID = "PlaySessionId" }
}

/// Where playback is, for the server's resume points and its dashboard.
public struct PlaybackReport: Encodable, Sendable, Equatable {
    public var itemID: String
    public var mediaSourceID: String
    public var playSessionID: String
    public var positionTicks: Int64
    public var isPaused: Bool
    public var playMethod: PlayMethod
    public var audioStreamIndex: Int?
    public var subtitleStreamIndex: Int?
    /// For a remote's controls: whether its scrubber works, and the player's own volume (0 to 100), not the system's.
    public var canSeek = true
    public var isMuted = false
    public var volumeLevel = 100
    /// Stopped only: the session ends, and the server keeps the position it has instead of taking this one.
    public var failed: Bool?

    public init(
        itemID: String, mediaSourceID: String, playSessionID: String, positionTicks: Int64, isPaused: Bool,
        playMethod: PlayMethod, audioStreamIndex: Int?, subtitleStreamIndex: Int? = nil
    ) {
        self.itemID = itemID
        self.mediaSourceID = mediaSourceID
        self.playSessionID = playSessionID
        self.positionTicks = positionTicks
        self.isPaused = isPaused
        self.playMethod = playMethod
        self.audioStreamIndex = audioStreamIndex
        self.subtitleStreamIndex = subtitleStreamIndex
    }

    enum CodingKeys: String, CodingKey {
        case itemID = "ItemId", mediaSourceID = "MediaSourceId", playSessionID = "PlaySessionId"
        case positionTicks = "PositionTicks", isPaused = "IsPaused", playMethod = "PlayMethod"
        case audioStreamIndex = "AudioStreamIndex", subtitleStreamIndex = "SubtitleStreamIndex"
        case canSeek = "CanSeek", isMuted = "IsMuted", volumeLevel = "VolumeLevel", failed = "Failed"
    }
}

public enum PlaybackEvent: Sendable {
    case started(PlaybackReport), progress(PlaybackReport), stopped(PlaybackReport)
}

extension JellyfinClient {
    private struct PlaybackInfoRequest: Encodable, Sendable {
        let userID: String?
        let mediaSourceID: String
        let audioStreamIndex: Int?
        /// -1 is off: left out, the server picks the user's default and may burn it in.
        let subtitleStreamIndex: Int
        let startTimeTicks: Int64
        let deviceProfile: DeviceProfile
        let enableDirectPlay: Bool
        let enableDirectStream: Bool
        let allowVideoStreamCopy: Bool?
        let enableTranscoding = true
        let autoOpenLiveStream = false

        enum CodingKeys: String, CodingKey {
            case userID = "UserId", mediaSourceID = "MediaSourceId", audioStreamIndex = "AudioStreamIndex"
            case subtitleStreamIndex = "SubtitleStreamIndex"
            case startTimeTicks = "StartTimeTicks", deviceProfile = "DeviceProfile", enableDirectPlay = "EnableDirectPlay"
            case enableDirectStream = "EnableDirectStream", enableTranscoding = "EnableTranscoding"
            case allowVideoStreamCopy = "AllowVideoStreamCopy"
            case autoOpenLiveStream = "AutoOpenLiveStream"
        }
    }

    /// How the server will serve one media source to this Mac, with the play session to report under.
    public func playbackInfo(
        itemID: String, mediaSourceID: String, audioIndex: Int?, subtitleIndex: Int? = nil, startTicks: Int64,
        profile: DeviceProfile, converting: Bool = false
    ) async throws -> PlaybackInfo {
        try await send(
            "POST", "/Items/\(segment(itemID))/PlaybackInfo",
            body: PlaybackInfoRequest(
                userID: userID, mediaSourceID: mediaSourceID, audioStreamIndex: audioIndex,
                subtitleStreamIndex: subtitleIndex ?? -1, startTimeTicks: startTicks,
                deviceProfile: profile, enableDirectPlay: !converting, enableDirectStream: !converting,
                allowVideoStreamCopy: converting ? false : nil))
    }

    public func report(_ event: PlaybackEvent) async throws {
        switch event {
        case .started(let r): _ = try await exchange("POST", "/Sessions/Playing", body: r)
        case .progress(let r): _ = try await exchange("POST", "/Sessions/Playing/Progress", body: r)
        case .stopped(let r): _ = try await exchange("POST", "/Sessions/Playing/Stopped", body: r)
        }
    }
}

extension JellyfinClient {
    /// A playlist the server serves, as text: `url` carries its own key, as AVPlayer opens it (`PlaybackDecision`).
    public func playlist(at url: URL) async throws -> String {
        let (data, response) = try await transport.send(URLRequest(url: url))
        guard (200..<300).contains(response.statusCode) else { throw JellyfinError.server(status: response.statusCode) }
        return String(decoding: data, as: UTF8.self)
    }
}
