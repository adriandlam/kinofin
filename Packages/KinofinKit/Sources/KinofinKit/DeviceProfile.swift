import Foundation

/// What AVPlayer plays itself, as Jellyfin's `DeviceProfile`: MP4-family files with H.264 and HEVC (AV1
/// where the hardware decodes it) play directly; anything else is remuxed or transcoded to HLS in fragmented MP4,
/// copying the video whenever it can. Text subtitles come as WebVTT in the stream; image subtitles are burned in.
public struct DeviceProfile: Encodable, Sendable {
    struct DirectPlay: Encodable, Sendable {
        // nil is left out of the JSON: mpv's one profile names no container or codec, so anything direct plays.
        var container: String? = nil
        let type = "Video"
        var videoCodec: String? = nil
        var audioCodec: String? = nil
        enum CodingKeys: String, CodingKey { case container = "Container", type = "Type", videoCodec = "VideoCodec", audioCodec = "AudioCodec" }
    }

    struct Transcoding: Encodable, Sendable {
        let type = "Video"
        var container = "mp4"
        let `protocol` = "hls"
        // H.264 first: the server converts to the first it can, and a server with no hardware encoder can't make HEVC
        // in real time (playback stalled). HEVC stays listed, so an HEVC file still goes through untouched.
        var videoCodec = "h264,hevc"
        // E-AC-3 first, as the server converts to the first: audio it must convert (TrueHD, DTS) stays Dolby 5.1.
        var audioCodec = "eac3,ac3,aac"
        let context = "Streaming"
        let breakOnNonKeyFrames = true
        let maxAudioChannels = "6"
        // A channel's: seconds in a piece, and how many the server has ready before it answers.
        var segmentLength: Int? = nil
        var minSegments: Int? = nil
        enum CodingKeys: String, CodingKey {
            case type = "Type", container = "Container", `protocol` = "Protocol", videoCodec = "VideoCodec"
            case audioCodec = "AudioCodec", context = "Context", breakOnNonKeyFrames = "BreakOnNonKeyFrames"
            case maxAudioChannels = "MaxAudioChannels"
            case segmentLength = "SegmentLength"
            case minSegments = "MinSegments"
        }
    }

    /// What AVPlayer needs of a codec it plays. The server repackages a file that differs and copies its video.
    struct Codec: Encodable, Sendable {
        struct Condition: Encodable, Sendable {
            var condition = "EqualsAny"
            let property: String
            let value: String
            let isRequired: Bool
            enum CodingKeys: String, CodingKey {
                case condition = "Condition", property = "Property", value = "Value", isRequired = "IsRequired"
            }
        }
        let type = "Video"
        let codec: String
        let conditions: [Condition]
        enum CodingKeys: String, CodingKey { case type = "Type", codec = "Codec", conditions = "Conditions" }
    }

    struct Subtitle: Encodable, Equatable, Sendable {
        let format: String
        let method: String
        enum CodingKeys: String, CodingKey { case format = "Format", method = "Method" }
    }

    let name = KinofinInfo.clientName
    /// 120 Mbit/s: a 4K remux plays at its own bitrate on a home network. Settings' Quality lowers it, and the player
    /// only asks with it lowered once the server has said it must convert.
    var maxStreamingBitrate = 120_000_000
    let maxStaticBitrate = 120_000_000
    let directPlayProfiles: [DirectPlay]
    var transcodingProfiles = [Transcoding()]
    var codecProfiles: [Codec] = []
    var subtitleProfiles = [
        Subtitle(format: "vtt", method: "Hls"), textBesideFile, Subtitle(format: "pgssub", method: "External"),
        Subtitle(format: "dvdsub", method: "Encode"),
    ]
    /// A file the player plays as it is keeps its text too: the player shows what is inside, Kinofin draws what lies
    /// beside it. Without this the server repackaged an MP4 only for its subtitle. After "Hls", which a stream takes.
    private static let textBesideFile = Subtitle(format: "vtt", method: "External")

    enum CodingKeys: String, CodingKey {
        case name = "Name", maxStreamingBitrate = "MaxStreamingBitrate", maxStaticBitrate = "MaxStaticBitrate"
        case directPlayProfiles = "DirectPlayProfiles", transcodingProfiles = "TranscodingProfiles"
        case codecProfiles = "CodecProfiles", subtitleProfiles = "SubtitleProfiles"
    }

    // What AVPlayer plays. A download has no server to weigh these, so the phone holds its file to them itself.
    public static let containers = ["mp4", "m4v", "mov"]
    public static func videoCodecs(av1: Bool) -> [String] { ["h264", "hevc"] + (av1 ? ["av1"] : []) }
    /// No MP3: AVPlayer plays it in a MOV and is silent in an MP4, and the server calls both by the same name.
    public static let audioCodecs = ["aac", "ac3", "eac3", "alac", "flac", "opus"]
    /// Under any other tag ("hev1", which ffmpeg writes) HEVC plays its sound over a black picture, with no error.
    public static let hevcTags = ["hvc1", "dvh1"]

    /// `rangeType`: the file's kind of HDR, as its server names it.
    /// `drawsText`: Kinofin draws the text that lies beside the file. Not where mpv is to play the film with it.
    public static func standard(
        av1: Bool, rangeType: String? = nil, maxBitrate: Int? = nil, drawsText: Bool = true
    ) -> DeviceProfile {
        var profile = DeviceProfile(directPlayProfiles: [
            DirectPlay(
                container: containers.joined(separator: ","),
                videoCodec: videoCodecs(av1: av1).joined(separator: ","),
                audioCodec: audioCodecs.joined(separator: ","))
        ])
        // AV1 is listed for a stream too: left out, the server converted every MKV with it to H.264, in SDR, for a chip
        // that decodes it. Last, as what must be converted becomes the first. Not Dolby Vision with no HDR10 or HLG
        // beneath it: the server doesn't say in the stream that it is, and AVPlayer shows its colours wrong.
        let copied = videoCodecs(av1: av1 && rangeType != "DOVI")
        profile.transcodingProfiles = [Transcoding(videoCodec: copied.joined(separator: ","))]
        // The server keeps Dolby Vision in a file it repackages only for a player that lists it, and converts HDR of a
        // kind the list leaves out. So every kind is here but profile 7 (DOVIWithEL): no Apple device decodes its second
        // layer, and the server then sends the HDR10 under it.
        let ranges = "SDR|HDR10|HDR10Plus|HLG|DOVI|DOVIWithHDR10|DOVIWithHDR10Plus|DOVIWithHLG|DOVIWithSDR"
        profile.codecProfiles = [
            Codec(codec: "hevc", conditions: [
                .init(property: "VideoRangeType", value: ranges, isRequired: false),
                .init(property: "VideoCodecTag", value: hevcTags.joined(separator: "|"), isRequired: true),
            ])
        ]
        if let maxBitrate { profile.maxStreamingBitrate = maxBitrate }
        if !drawsText { profile.subtitleProfiles.removeAll { $0 == textBesideFile } }
        return profile
    }

    /// The common H.264/AAC formats for AirPlay video receivers.
    public static func airPlay(maxBitrate: Int? = nil) -> DeviceProfile {
        var profile = DeviceProfile(directPlayProfiles: [
            DirectPlay(container: "mp4,m4v,mov", videoCodec: "h264", audioCodec: "aac")
        ])
        profile.transcodingProfiles = [Transcoding(videoCodec: "h264", audioCodec: "aac")]
        profile.subtitleProfiles = [Subtitle(format: "vtt", method: "Hls"), Subtitle(format: "pgssub", method: "Encode"),
            Subtitle(format: "dvdsub", method: "Encode")]
        if let maxBitrate { profile.maxStreamingBitrate = maxBitrate }
        return profile
    }

    /// What libmpv plays itself: every file as it is, its subtitles drawn by mpv (embedded, or a text sidecar), never
    /// burned in. The transcoding profile stays as the fallback under a bitrate limit.
    public static func mpv(maxBitrate: Int? = nil) -> DeviceProfile {
        let embedded = ["ass", "ssa", "subrip", "srt", "webvtt", "vtt", "mov_text", "pgssub", "dvdsub", "dvbsub"]
        let external = ["ass", "ssa", "subrip", "srt", "webvtt", "vtt"]
        var profile = DeviceProfile(directPlayProfiles: [DirectPlay()])
        profile.subtitleProfiles = embedded.map { Subtitle(format: $0, method: "Embed") }
            + external.map { Subtitle(format: $0, method: "External") }
        if let maxBitrate { profile.maxStreamingBitrate = maxBitrate }
        return profile
    }

    /// A TV channel's. What must be converted comes in MPEG-TS: in fragmented MP4 the server offers a channel no HLS.
    public static func channel(for engine: Engine, airPlay: Bool = false, maxBitrate: Int? = nil) -> DeviceProfile {
        let inMPV = engine == .mpv && !airPlay
        var profile = inMPV ? mpv(maxBitrate: maxBitrate) : standard(av1: false, maxBitrate: maxBitrate)
        // The server waits for the first pieces, which a channel gives no faster than it is watched: one in place of two
        // halves the wait (4.8 seconds, not 9.6). AVPlayer hasn't been tried with one.
        profile.transcodingProfiles = [
            Transcoding(
                container: "ts", videoCodec: inMPV ? "h264,hevc" : "h264",
                audioCodec: airPlay ? "aac" : "aac,ac3,eac3,mp3", segmentLength: 3, minSegments: inMPV ? 1 : 2)
        ]
        if !inMPV {
            // Many channels are interlaced, and AVPlayer shows the lines. Not required: a server that doesn't know
            // whether one is copies it.
            profile.codecProfiles.append(
                Codec(
                    codec: "h264",
                    conditions: [
                        .init(condition: "NotEquals", property: "IsInterlaced", value: "true", isRequired: false)
                    ]))
        }
        return profile
    }
}
