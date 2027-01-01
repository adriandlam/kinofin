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
    /// Started and Progress of a channel: the server lets go of its tuner should the app die. Never Stopped, which would
    /// count this viewer out before the Close does it again.
    public var liveStreamID: String?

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
        case liveStreamID = "LiveStreamId"
    }
}

public enum PlaybackEvent: Sendable {
    case started(PlaybackReport), progress(PlaybackReport), stopped(PlaybackReport)
}

extension JellyfinClient {
    private struct PlaybackInfoRequest: Encodable, Sendable {
        let userID: String?
        /// nil for a channel: the server knows its source only once it is open.
        let mediaSourceID: String?
        let audioStreamIndex: Int?
        /// -1 is off: left out, the server picks the user's default and may burn it in.
        let subtitleStreamIndex: Int
        let startTimeTicks: Int64
        let deviceProfile: DeviceProfile
        let enableDirectPlay: Bool
        let enableDirectStream: Bool
        let allowVideoStreamCopy: Bool?
        let enableTranscoding = true
        var autoOpenLiveStream = false
        var liveStreamID: String? = nil

        enum CodingKeys: String, CodingKey {
            case userID = "UserId", mediaSourceID = "MediaSourceId", audioStreamIndex = "AudioStreamIndex"
            case subtitleStreamIndex = "SubtitleStreamIndex"
            case startTimeTicks = "StartTimeTicks", deviceProfile = "DeviceProfile", enableDirectPlay = "EnableDirectPlay"
            case enableDirectStream = "EnableDirectStream", enableTranscoding = "EnableTranscoding"
            case allowVideoStreamCopy = "AllowVideoStreamCopy"
            case autoOpenLiveStream = "AutoOpenLiveStream"
            case liveStreamID = "LiveStreamId"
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

    /// Opens a channel, or asks about the opening it has by `liveStreamID`, which takes no second tuner. Whoever opens it
    /// closes it (`closeLiveStream`). Throws `NotSent` when the server never saw the question.
    func channelInfo(
        channelID: String, liveStreamID: String? = nil, profile: DeviceProfile, converting: Bool
    ) async throws -> PlaybackInfo {
        // The server looks for a picture before it answers: a channel without a signal took it 152 seconds.
        let data = try await exchange(
            "POST", "/Items/\(segment(channelID))/PlaybackInfo",
            body: PlaybackInfoRequest(
                userID: userID, mediaSourceID: nil, audioStreamIndex: nil, subtitleStreamIndex: -1, startTimeTicks: 0,
                deviceProfile: profile, enableDirectPlay: !converting, enableDirectStream: !converting,
                allowVideoStreamCopy: nil, autoOpenLiveStream: liveStreamID == nil, liveStreamID: liveStreamID),
            timeout: 300, once: true)
        guard let info = try? JellyfinJSON.decoder.decode(PlaybackInfo.self, from: data) else {
            throw JellyfinError.decoding
        }
        // It can be the provider's own address, with the password in it. The server's copy has none.
        let sources = info.mediaSources.map { source in
            var source = source
            if !source.isShared { source.path = nil }
            return source
        }
        return PlaybackInfo(mediaSources: sources, playSessionID: info.playSessionID)
    }

    /// Counts one viewer of the channel out, and the last one's frees the tuner. The server answers alike for an ID that
    /// it doesn't know. It counts every copy, also one whose sender gave up, and takes openings and Closes one after the
    /// other: behind a channel without a signal this waits as long as that opening does. Throws `NotSent` when it surely
    /// never arrived, and only then may it be sent again.
    func closeLiveStream(_ id: String) async throws {
        _ = try await exchange(
            "POST", "/LiveStreams/Close", query: [URLQueryItem(name: "liveStreamId", value: id)], timeout: 300,
            once: true)
    }

    public func report(_ event: PlaybackEvent) async throws {
        switch event {
        case .started(let r): _ = try await exchange("POST", "/Sessions/Playing", body: r)
        case .progress(let r): _ = try await exchange("POST", "/Sessions/Playing/Progress", body: r)
        case .stopped(let r): _ = try await exchange("POST", "/Sessions/Playing/Stopped", body: r)
        }
    }

    /// Ends what the server converts for a stream that gave way before anybody saw it. A Stopped report ends it too,
    /// and with it what this device really plays.
    @discardableResult public func endConversion(of stream: PlaybackDecision, session: String) -> Task<Void, Never>? {
        guard stream.method != .directPlay else { return nil }
        return Task {
            _ = try? await exchange(
                "DELETE", "/Videos/ActiveEncodings",
                query: [
                    URLQueryItem(name: "deviceId", value: identity.deviceID),
                    URLQueryItem(name: "playSessionId", value: session),
                ])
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
