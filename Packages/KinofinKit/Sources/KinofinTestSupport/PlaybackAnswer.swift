import Foundation
import KinofinKit
import Synchronization

/// How the server says a title will play, for the cases both player models meet.
public enum PlaybackAnswer: Sendable {
    /// The file as it is, in a container AVPlayer reads.
    case direct
    /// The file's video as it is in another container, its audio converted.
    case remux
    /// Converted: the video's format isn't played.
    case transcode
    /// A 4K HDR10 file converted, which costs its HDR.
    case hdrTranscode
    /// A 70 Mbps file: as it is (`direct`) until an ask carries a lower limit, converted from then on.
    case limited
    /// The server is there and can't say: a 500.
    case fails

    public static let limitedBitrate = 70_000_000

    func response(to request: URLRequest) -> (Int, Data) {
        switch self {
        case .direct: (200, Fixture.data("playbackinfo-direct.json"))
        case .remux: (200, Fixture.data("playbackinfo-remux.json"))
        case .transcode: (200, Fixture.data("playbackinfo-transcode.json"))
        case .hdrTranscode: (200, Fixture.data("playbackinfo-hdr-transcode.json"))
        case .limited:
            (200, Fixture.data((Fixture.limit(asked: request) ?? .max) < Self.limitedBitrate ? "playbackinfo-limited.json" : "playbackinfo-direct.json"))
        case .fails: (500, Data())
        }
    }
}

extension Fixture {
    /// A server that answers every "how will this play" with `answer`, and anything else with 204.
    public static func playbackServer(_ answer: PlaybackAnswer) -> FakeTransport {
        FakeTransport { request in isPlaybackInfo(request) ? answer.response(to: request) : (204, Data()) }
    }

    /// `server`, with a converter that can't begin while `breaks`: its graphics driver doesn't work, or it has no
    /// folder to write to. It says how a title will play as if it could. Each stream has a play session, and so an
    /// address, of its own, as from a real one.
    public static func brokenConverter(
        of server: FakeTransport, while breaks: @escaping @Sendable () -> Bool = { true }
    ) -> FakeTransport {
        let streams = Mutex(0)
        return FakeTransport { request in
            if request.url?.pathExtension == "m3u8", breaks() { return (500, Data()) }
            let (status, answer) = try server.handle(request)
            guard isPlaybackInfo(request) else { return (status, answer) }
            let number = streams.withLock { count in
                count += 1
                return count
            }
            return (status, Data(String(decoding: answer, as: UTF8.self).replacing("ps1", with: "ps\(number)").utf8))
        }
    }

    /// A film with a French subtitle file beside it and two English soundtracks, whose server is asked for an English
    /// one. As Jellyfin does, it answers at once, lists the file in its library only a few reads later, and numbers
    /// outside files before the film's own tracks: every other number moves.
    public static func subtitleServer() -> (transport: FakeTransport, copy: PlayableCopy) {
        func source(outside: [String]) -> MediaSource {
            var streams = outside.map { language in
                var stream = MediaStream(type: .subtitle, index: 0, codec: "subrip", language: language)
                stream.isExternal = true
                return stream
            }
            streams += [
                MediaStream(type: .video, index: 0, codec: "h264"),
                MediaStream(type: .audio, index: 0, codec: "truehd", language: "eng"),
                MediaStream(type: .audio, index: 0, codec: "ac3", language: "eng"),
            ]
            for place in streams.indices { streams[place].index = place }
            return MediaSource(id: "m1", container: "mkv", supportsDirectPlay: true, mediaStreams: streams)
        }
        let (before, after) = (source(outside: ["fre"]), source(outside: ["eng", "fre"]))
        let reads = Mutex<Int?>(nil)
        let transport = FakeTransport { request in
            let path = request.url?.path ?? ""
            if path.contains("/RemoteSearch/Subtitles/") { reads.withLock { $0 = 0 } }
            let isItem = request.httpMethod == "GET" && path.hasSuffix("/Items/i1")
            guard isItem || isPlaybackInfo(request) else { return (204, Data()) }
            let listed = reads.withLock { count in
                defer { if isItem, let read = count { count = read + 1 } }
                return (count ?? 0) < 2 ? before : after
            }
            guard isItem else {
                let source = try JSONEncoder().encode(listed)
                return (200, Data(#"{"PlaySessionId":"p","MediaSources":["#.utf8) + source + Data("]}".utf8))
            }
            var film = BaseItem(id: "i1", name: "The Long Voyage", serverID: "s1", type: "Movie")
            film.mediaSources = [listed]
            return (200, try JSONEncoder().encode(film))
        }
        return (transport, PlayableCopy(serverID: "s1", serverName: "Server", itemID: "i1", source: before))
    }

    /// A film with two English subtitle tracks that have no name, as ripped discs often have.
    public static func twinSubtitles(in film: String) -> (transport: FakeTransport, copy: PlayableCopy) {
        let streams = [
            MediaStream(type: .video, index: 0, codec: "h264"),
            MediaStream(type: .audio, index: 1, codec: "truehd", language: "eng"),
            MediaStream(type: .subtitle, index: 2, codec: "subrip", language: "eng"),
            MediaStream(type: .subtitle, index: 3, codec: "subrip", language: "eng"),
        ]
        let source = MediaSource(id: "m1", container: "mkv", supportsDirectPlay: true, mediaStreams: streams)
        let transport = FakeTransport { request in
            guard isPlaybackInfo(request) else { return (204, Data()) }
            let answer = try JSONEncoder().encode(source)
            return (200, Data(#"{"PlaySessionId":"p","MediaSources":["#.utf8) + answer + Data("]}".utf8))
        }
        return (transport, PlayableCopy(serverID: "s1", serverName: "Server", itemID: film, source: source))
    }

    /// An HDR film in AV1, answered as Jellyfin 12.4 does: copied out of its MKV for a player that lists AV1 in a
    /// stream, converted for one that doesn't, and the file itself for mpv, whose profile names no container.
    public static func av1Server(rangeType: String) -> (transport: FakeTransport, copy: PlayableCopy) {
        let video = MediaStream(
            type: .video, index: 0, codec: "av1", videoRange: "HDR", videoRangeType: rangeType, width: 3840,
            height: 2160)
        let source = MediaSource(id: "m1", container: "mkv", mediaStreams: [video])
        let transport = FakeTransport { request in
            guard isPlaybackInfo(request) else { return (204, Data()) }
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
            let profile = body?["DeviceProfile"] as? [String: Any]
            func first(_ list: String) -> [String: Any]? { (profile?[list] as? [[String: Any]])?.first }
            let copied = (first("TranscodingProfiles")?["VideoCodec"] as? String)?.contains("av1") == true
            var answer = source
            answer.supportsDirectPlay = first("DirectPlayProfiles")?["Container"] == nil
            let reasons = "ContainerNotSupported" + (copied ? "" : ",VideoCodecNotSupported")
            answer.transcodingURL = "/videos/i1/master.m3u8?VideoCodec=h264&TranscodeReasons=\(reasons)"
            let json = try JSONEncoder().encode(answer)
            return (200, Data(#"{"PlaySessionId":"p","MediaSources":["#.utf8) + json + Data("]}".utf8))
        }
        return (transport, PlayableCopy(serverID: "s2", serverName: "edinburgh", itemID: "i1", source: source))
    }

    public static func isPlaybackInfo(_ request: URLRequest) -> Bool { request.url?.path.hasSuffix("/PlaybackInfo") == true }

    /// The bitrate limit one ask carried in its device profile.
    public static func limit(asked request: URLRequest) -> Int? {
        let body = try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
        return (body?["DeviceProfile"] as? [String: Any])?["MaxStreamingBitrate"] as? Int
    }

    /// The limit each "how will this play" carried, in the order asked.
    public static func limits(asked requests: [URLRequest]) -> [Int] {
        requests.filter(isPlaybackInfo).compactMap(limit(asked:))
    }

    /// The paths posted under /Sessions/Playing, in order: Started is "", then "Progress" and "Stopped".
    public static func reports(_ requests: [URLRequest]) -> [String] {
        requests.compactMap { $0.url?.path }.filter { $0.hasPrefix("/Sessions/Playing") }
            .map { String($0.dropFirst("/Sessions/Playing".count).drop { $0 == "/" }) }
    }

    /// The play sessions whose conversion the server was told to end.
    public static func ended(_ requests: [URLRequest]) -> [String] {
        requests.filter { $0.url?.path == "/Videos/ActiveEncodings" }.compactMap {
            URLComponents(url: $0.url!, resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "playSessionId" }?.value
        }
    }
}
