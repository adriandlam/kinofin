import Foundation

public enum PlayMethod: String, Codable, Sendable {
    case directPlay = "DirectPlay", directStream = "DirectStream", transcode = "Transcode"
}

/// The URL AVPlayer opens for a media source, and how the server serves it.
public struct PlaybackDecision: Hashable, Sendable {
    public let url: URL
    public let method: PlayMethod
    /// Why the server converts, as it names the reasons (`ContainerNotSupported`); empty for direct play.
    public var reasons: [String] = []

    public static func localFile(_ url: URL) -> Self { Self(url: url, method: .directPlay) }

    /// The text subtitle a converted stream was asked for with, which its playlist lists. nil without one, or when the
    /// server draws it into the picture.
    public var listedSubtitle: Int? {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? {
            query.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
        guard value("SubtitleMethod")?.caseInsensitiveCompare("Hls") == .orderedSame else { return nil }
        return value("SubtitleStreamIndex").flatMap(Int.init)
    }

    /// Direct play for an MP4-family file the server allows; otherwise the server's HLS URL, a remux when it copies the
    /// video. An MKV never goes to AVPlayer as a file. nil when neither exists, or the server's URL points elsewhere.
    /// `original`: the person's Quality is Original, so the server's internet limit doesn't decide the picture. Held
    /// back by that limit alone, the file is played as if the server allowed it.
    /// `mpv`: libmpv opens any container the server allows as a file. Its URL carries the token as AVPlayer's does: given
    /// as a header, mpv took it along to any host the server sent it on to.
    /// `renamed`: where Apple's player finds a film whose tag it doesn't take under one it does (`RenamedFilm`). The tag is
    /// no reason for the server to repackage the file, then.
    public static func decide(
        _ source: MediaSource, itemID: String, baseURL: URL, token: String, original: Bool = false, mpv: Bool = false,
        renamed: URL? = nil
    ) -> PlaybackDecision? {
        var file: PlaybackDecision?
        if mpv || source.isMP4, let id = source.id {
            let query = [URLQueryItem(name: "ApiKey", value: token)]
            file = JellyfinClient.streamURL(baseURL: renamed ?? baseURL, itemID: itemID, sourceID: id, query: query)
                .map { PlaybackDecision(url: $0, method: .directPlay) }
        }
        if source.supportsDirectPlay, let file { return file }
        // A path on this server only: never "//host" or another scheme.
        guard let path = source.transcodingURL, path.hasPrefix("/"), !path.hasPrefix("//"),
            let url = URL(string: ServerAddress.appendingPath(path, to: baseURL.absoluteString)),
            url.host() == baseURL.host()
        else { return nil }
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        let query = c.queryItems ?? []
        func value(_ name: String) -> String? { query.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value }
        if value("ApiKey") == nil && value("api_key") == nil {
            c.queryItems = query + [URLQueryItem(name: "ApiKey", value: token)]
        }
        // Asked for without a subtitle, the server means to draw any into the picture, and its playlist names none. With
        // them named, one picked later shows in the stream that plays (`PlayerPolicy.switchesInStream`).
        if !mpv, value("SubtitleStreamIndex") == nil, value("SubtitleMethod") != nil {
            c.queryItems = c.queryItems?.map { item in
                let isMethod = item.name.caseInsensitiveCompare("SubtitleMethod") == .orderedSame
                return isMethod ? URLQueryItem(name: item.name, value: "Hls") : item
            }
        }
        var reasons = (value("TranscodeReasons") ?? "").split(separator: ",").map(String.init)
        let limits: Set = ["ContainerBitrateExceedsLimit", "VideoBitrateNotSupported"]
        let passed = (original ? limits : []).union(renamed == nil ? [] : ["VideoCodecTagNotSupported"])
        if !reasons.isEmpty, passed.isSuperset(of: reasons), let file { return file }
        // A subtitle the server sends beside the video (as WebVTT) still names SubtitleCodecNotSupported, but only one
        // it burns in (SubtitleMethod=Encode) touches the picture.
        if let method = value("SubtitleMethod"), method.caseInsensitiveCompare("Encode") != .orderedSame {
            reasons.removeAll { $0.hasPrefix("Subtitle") }
        }
        // At Original, a conversion only to stay under the internet limit asks for the picture as it is instead.
        // Jellyfin weighs that limit when it decides (PlaybackInfo), never when it streams, which is how Plezy plays
        // these at full quality; here the server still repackages what AVPlayer can't open.
        if original, reasons.contains(where: limits.contains), !convertsVideo(reasons.filter { !limits.contains($0) }) {
            let dropped = ["VideoBitrate", "MaxStreamingBitrate", "allowVideoStreamCopy"]
            c.queryItems = (c.queryItems ?? []).filter { item in
                !dropped.contains { $0.caseInsensitiveCompare(item.name) == .orderedSame }
            } + [URLQueryItem(name: "allowVideoStreamCopy", value: "true")]
            return c.url.map {
                PlaybackDecision(url: $0, method: .directStream, reasons: reasons.filter { !limits.contains($0) })
            }
        }
        // The reasons say whether the video is converted; without them, the codec does. When all were such a subtitle,
        // AVPlayer would play the file: its picture is copied, if the server may and a stream may hold its codec.
        let (codecs, mayCopy) = (value("VideoCodec")?.lowercased() ?? "", value("allowVideoStreamCopy")?.lowercased())
        let codec = source.mediaStreams.first { $0.type == .video }?.codec?.lowercased() ?? "none"
        let onlySubtitle = value("TranscodeReasons")?.isEmpty == false && mayCopy != "false" && codecs.contains(codec)
        let copies = reasons.isEmpty
            ? codecs == "copy" || mayCopy == "true" || onlySubtitle
            : !convertsVideo(reasons)
        // A conversion keeps audio it can copy. Jellyfin copies audio only within AudioBitrate, which it caps by the
        // whole (640k at 4 Mbit/s, under E-AC-3 Atmos's 768k), so the video gives up the difference. Never when the
        // video is copied: under a lower VideoBitrate the server re-encodes it, and HDR goes with it.
        if !copies, let audioBits = value("AudioBitrate").flatMap(Int.init),
            let videoBits = value("VideoBitrate").flatMap(Int.init),
            let audio = source.mediaStreams.first(where: {
                $0.type == .audio && String($0.index) == value("AudioStreamIndex")
            }),
            ["eac3", "ac3", "aac"].contains(audio.codec?.lowercased() ?? ""), (audio.channels ?? 0) <= 6,
            let bits = audio.bitRate, bits > audioBits
        {
            let names = ["AudioBitrate", "VideoBitrate", "allowAudioStreamCopy"]
            c.queryItems = (c.queryItems ?? []).filter { item in
                !names.contains { $0.caseInsensitiveCompare(item.name) == .orderedSame }
            } + [
                URLQueryItem(name: "AudioBitrate", value: String(bits)),
                URLQueryItem(name: "VideoBitrate", value: String(max(videoBits - (bits - audioBits), 64_000))),
                URLQueryItem(name: "allowAudioStreamCopy", value: "true"),
            ]
        }
        return c.url.map { PlaybackDecision(url: $0, method: copies ? .directStream : .transcode, reasons: reasons) }
    }

    /// The audio track to ask for: in the default track's language (or `language`), a track AVPlayer decodes (E-AC-3,
    /// AC-3, AAC) over TrueHD or DTS, but only a main track as full as the default's (up to 5.1); otherwise the default,
    /// which the server converts. A commentary only where nothing else is, even if it is marked as the default. nil with
    /// no audio.
    public static func preferredAudioIndex(_ streams: [MediaStream], language: String?) -> Int? {
        let every = streams.filter { $0.type == .audio }
        let own = every.filter { !($0.displayTitle ?? "").localizedCaseInsensitiveContains("commentary") }
        let audio = own.isEmpty ? every : own
        guard let fallback = audio.first(where: { $0.isDefault == true }) ?? audio.first else { return nil }
        let wanted = language ?? fallback.language
        let same = TrackLabels.tracks(audio, in: wanted)
        let main = (same.first { $0.isDefault == true } ?? same.first ?? fallback)
        // Two that don't say their language may be in two: a dual-audio film began in the other one.
        guard TrackLabels.languageCode(main.language) != nil else { return main.index }
        let needed = min(main.channels ?? 0, 6)
        let playable = same.filter {
            ["eac3", "ac3", "aac"].contains($0.codec?.lowercased() ?? "") && ($0.channels ?? 0) >= needed
        }
        if let best = playable.max(by: { ($0.channels ?? 0) < ($1.channels ?? 0) }) { return best.index }
        return main.index
    }

    /// Any reason about the picture, or subtitles burned into it, means the video is encoded again. All but the tag and
    /// the kind of HDR (`DeviceProfile.standard`): the server writes the one, drops a Dolby Vision layer for the other,
    /// and copies the picture.
    public static func convertsVideo(_ reasons: [String]) -> Bool {
        Set(reasons).subtracting(["VideoCodecTagNotSupported", "VideoRangeTypeNotSupported"]).contains {
            $0.hasPrefix("Video") || $0.hasPrefix("Subtitle") || $0.hasPrefix("RefFrames")
                || $0.hasPrefix("Anamorphic") || $0.hasPrefix("Interlaced") || $0 == "ContainerBitrateExceedsLimit"
        }
    }

    /// The subtitle mpv loads with a file it plays as it is: the picked one, if the server serves it as its own. Another
    /// is added when it is picked (`PlaybackEngine.addServedSubtitle`): mpv fetches them all, one after another, before
    /// the picture, and five beside a film took it from 1.2 s to 3.1, on a slower line from 7.5 to 19. With a stream the
    /// server converts, none, though its text tracks come that way too: the picked one is added once the picture plays, as
    /// taking it out of the film can take the server minutes. Loaded with the stream, one that took 30 s held the picture
    /// back for 20 and then didn't show.
    public static func sidecars(
        _ streams: [MediaStream], picked: Int?, method: PlayMethod, baseURL: URL
    ) -> [Int: URL] {
        guard method == .directPlay, let picked,
            let stream = streams.first(where: { $0.type == .subtitle && $0.index == picked }),
            let url = sidecar(stream, baseURL: baseURL)
        else { return [:] }
        return [picked: url]
    }

    /// A served subtitle's URL for mpv, as the server wrote it, its key included. Only a path on this server.
    public static func sidecar(_ stream: MediaStream, baseURL: URL) -> URL? {
        guard let path = stream.deliveryURL, path.hasPrefix("/"), !path.hasPrefix("//"),
            let url = URL(string: ServerAddress.appendingPath(path, to: baseURL.absoluteString)),
            url.host() == baseURL.host()
        else { return nil }
        return url
    }

    /// A text subtitle as its own file from the server, for mpv to load while the picture plays (a track inside the
    /// file too: the server extracts it). In the format it is in, so ASS keeps its style. nil for a picture track.
    /// Where the server says it serves it, else Jellyfin's path for it; always on this server.
    public static func servedSubtitle(
        _ stream: MediaStream, itemID: String, sourceID: String, baseURL: URL, token: String?
    ) -> URL? {
        guard let format = textFormat(stream) else { return nil }
        if let url = sidecar(stream, baseURL: baseURL) { return url }
        var c = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        let path = "/Videos/\(ImageRef.pathSegment(itemID))/\(ImageRef.pathSegment(sourceID))/Subtitles/\(stream.index)/0/Stream.\(format)"
        c.percentEncodedPath = ServerAddress.appendingPath(path, to: c.percentEncodedPath)
        c.queryItems = token.map { [URLQueryItem(name: "ApiKey", value: $0)] }
        return c.url
    }

    /// The format to ask for a text subtitle in; nil for a picture track (PGS, VobSub) and any other kind of stream.
    public static func textFormat(_ stream: MediaStream) -> String? {
        guard stream.type == .subtitle else { return nil }
        if let format = DownloadStore.subtitleExtension(stream.codec), !["sup", "sub"].contains(format) { return format }
        return stream.isTextSubtitleStream == true || stream.codec?.lowercased() == "mov_text" ? "srt" : nil
    }
}
