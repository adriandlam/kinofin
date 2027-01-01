import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit

private let base = URL(string: "https://jellyfin.example.com")!

private func source(_ fixture: String) throws -> MediaSource {
    try #require(try JellyfinJSON.decoder.decode(PlaybackInfo.self, from: Fixture.data(fixture)).mediaSources.first)
}

@Test func profileLists() throws {
    func encoded(_ profile: DeviceProfile) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(profile)) as? [String: Any])
    }
    let json = try encoded(.standard(av1: false))
    let direct = try #require((json["DirectPlayProfiles"] as? [[String: Any]])?.first)
    #expect(direct["Container"] as? String == "mp4,m4v,mov")
    #expect(direct["Type"] as? String == "Video")
    #expect(direct["VideoCodec"] as? String == "h264,hevc")
    // No MP3: in an MP4 it plays as silence, and the server names a MOV, where it does play, the same container.
    #expect(direct["AudioCodec"] as? String == "aac,ac3,eac3,alac,flac,opus")
    let transcode = try #require((json["TranscodingProfiles"] as? [[String: Any]])?.first)
    #expect(transcode["Type"] as? String == "Video" && transcode["Container"] as? String == "mp4")
    #expect(transcode["Protocol"] as? String == "hls" && transcode["VideoCodec"] as? String == "h264,hevc")
    // E-AC-3 first: audio the server must convert (TrueHD, DTS) stays Dolby 5.1.
    #expect(transcode["AudioCodec"] as? String == "eac3,ac3,aac" && transcode["BreakOnNonKeyFrames"] as? Bool == true)
    let subtitles = try #require(json["SubtitleProfiles"] as? [[String: String]])
    // A stream takes the first that fits: text goes into its playlist, not beside it.
    #expect(subtitles.map { "\($0["Format"]!) \($0["Method"]!)" } == ["vtt Hls", "vtt External", "pgssub External", "dvdsub Encode"])
    // A chip that decodes AV1 is sent it as it is in an MKV too. Last: what the server must convert becomes the first,
    // which every server makes in time.
    func codecs(_ profile: DeviceProfile, _ list: String) throws -> String? {
        (try encoded(profile)[list] as? [[String: Any]])?.first?["VideoCodec"] as? String
    }
    #expect(try codecs(.standard(av1: true), "DirectPlayProfiles") == "h264,hevc,av1")
    #expect(try codecs(.standard(av1: true), "TranscodingProfiles") == "h264,hevc,av1")
    // Not Dolby Vision with nothing beneath it: in a stream its colours came out wrong.
    #expect(try codecs(.standard(av1: true, rangeType: "DOVI"), "DirectPlayProfiles") == "h264,hevc,av1")
    #expect(try codecs(.standard(av1: true, rangeType: "DOVI"), "TranscodingProfiles") == "h264,hevc")
    #expect(try codecs(.standard(av1: true, rangeType: "DOVIWithHDR10"), "TranscodingProfiles") == "h264,hevc,av1")
    // Neither for a TV box over AirPlay nor for what mpv is sent under a limit.
    #expect(try codecs(.airPlay(), "TranscodingProfiles") == "h264")
    #expect(try codecs(.mpv(), "TranscodingProfiles") == "h264,hevc")
}

@Test func directPlayURL() throws {
    let decision = try #require(PlaybackDecision.decide(try source("playbackinfo-direct.json"), itemID: "i1", baseURL: base, token: "T"))
    #expect(decision.method == .directPlay)
    #expect(decision.url.absoluteString == "https://jellyfin.example.com/Videos/i1/stream?static=true&mediaSourceId=m1&ApiKey=T")
}

/// An MKV never goes to AVPlayer as a file, even when the server says it could direct play.
@Test func mkvRemuxes() throws {
    let decision = try #require(PlaybackDecision.decide(try source("playbackinfo-remux.json"), itemID: "i1", baseURL: base, token: "T"))
    #expect(decision.method == .directStream)
    #expect(decision.url.absoluteString.hasPrefix("https://jellyfin.example.com/videos/i1/master.m3u8?DeviceId=D&MediaSourceId=m1&VideoCodec=copy"))
    // Under a base path, the server's path goes after it.
    let sub = try #require(PlaybackDecision.decide(try source("playbackinfo-remux.json"), itemID: "i1", baseURL: URL(string: "https://example.com/jellyfin/")!, token: "T"))
    #expect(sub.url.absoluteString.hasPrefix("https://example.com/jellyfin/videos/i1/master.m3u8?"))
}

@Test func transcodeWhenNeeded() throws {
    let decision = try #require(PlaybackDecision.decide(try source("playbackinfo-transcode.json"), itemID: "i1", baseURL: base, token: "T"))
    #expect(decision.method == .transcode)
}

@Test func nothingPlayable() {
    #expect(PlaybackDecision.decide(MediaSource(id: "m1", container: "mkv"), itemID: "i1", baseURL: base, token: "T") == nil)
    // A server's transcoding URL must be a path on that server, not another host.
    var elsewhere = MediaSource(id: "m1", container: "mkv")
    elsewhere.transcodingURL = "https://evil.example.net/videos/i1/master.m3u8?VideoCodec=copy"
    #expect(PlaybackDecision.decide(elsewhere, itemID: "i1", baseURL: base, token: "T") == nil)
    elsewhere.transcodingURL = "//evil.example.net/videos/i1/master.m3u8"
    #expect(PlaybackDecision.decide(elsewhere, itemID: "i1", baseURL: base, token: "T") == nil)
}

@Test func prefersEAC3OverTrueHD() throws {
    let streams = try source("playbackinfo-remux.json").mediaStreams
    #expect(PlaybackDecision.preferredAudioIndex(streams, language: nil) == 2)
    #expect(PlaybackDecision.preferredAudioIndex(try source("playbackinfo-direct.json").mediaStreams, language: nil) == 1)
    #expect(PlaybackDecision.preferredAudioIndex([], language: nil) == nil)
    let french = [
        MediaStream(type: "Audio", index: 1, codec: "aac", language: "eng", isDefault: true),
        MediaStream(type: "Audio", index: 2, codec: "dts", language: "fre"),
        MediaStream(type: "Audio", index: 3, codec: "ac3", language: "fre"),
    ]
    #expect(PlaybackDecision.preferredAudioIndex(french, language: "fre") == 3)
}

/// Sounds that don't say their language may be in two: the file's own default plays, not the fuller one.
@Test(arguments: [nil, "und"]) func anUntaggedSoundIsntTakenForAnother(language: String?) {
    let streams = [
        MediaStream(type: "Audio", index: 1, codec: "aac", language: language, channels: 2, isDefault: true),
        MediaStream(type: "Audio", index: 2, codec: "ac3", language: language, channels: 6),
    ]
    #expect(PlaybackDecision.preferredAudioIndex(streams, language: nil) == 1)
}

@Test(arguments: [nil, "eng"]) func aCommentaryMarkedAsTheDefaultIsntTheFilmsSound(language: String?) {
    let commentary = MediaStream(
        type: "Audio", index: 2, codec: "aac", language: language, displayTitle: "Director’s Commentary", channels: 2,
        isDefault: true)
    let film = MediaStream(type: "Audio", index: 1, codec: "dts", language: language, channels: 6)
    #expect(PlaybackDecision.preferredAudioIndex([film, commentary], language: nil) == 1)
    let french = MediaStream(type: "Audio", index: 3, codec: "dts", language: "fre", channels: 6)
    #expect(PlaybackDecision.preferredAudioIndex([french, commentary], language: language) == 3)
    #expect(PlaybackDecision.preferredAudioIndex([commentary], language: nil) == 2)
}

@Test func playbackRequests() async throws {
    let transport = FakeTransport { request in
        request.url?.path.hasSuffix("/PlaybackInfo") == true ? (200, Fixture.data("playbackinfo-direct.json")) : (204, Data())
    }
    let client = JellyfinClient(
        baseURL: base, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T", userID: "u1", transport: transport)
    let info = try await client.playbackInfo(itemID: "i/1", mediaSourceID: "m1", audioIndex: 2, startTicks: 50, profile: .standard(av1: false))
    #expect(info.playSessionID == "ps1" && info.mediaSources.count == 1)
    let request = try #require(transport.requests.first)
    #expect(request.httpMethod == "POST" && request.url?.path(percentEncoded: true) == "/Items/i%2F1/PlaybackInfo")
    let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
    #expect(body["UserId"] as? String == "u1" && body["MediaSourceId"] as? String == "m1")
    #expect(body["AudioStreamIndex"] as? Int == 2 && body["StartTimeTicks"] as? Int == 50)
    #expect(body["EnableDirectPlay"] as? Bool == true && body["AutoOpenLiveStream"] as? Bool == false && body["DeviceProfile"] != nil)

    let report = PlaybackReport(itemID: "i1", mediaSourceID: "m1", playSessionID: "ps1", positionTicks: 7, isPaused: true, playMethod: .directStream, audioStreamIndex: nil)
    try await client.report(.started(report))
    try await client.report(.progress(report))
    try await client.report(.stopped(report))
    #expect(transport.requests.dropFirst().map { $0.url?.path ?? "" } == ["/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped"])
    let sent = try #require(try JSONSerialization.jsonObject(with: transport.requests[1].httpBody ?? Data()) as? [String: Any])
    #expect(sent["ItemId"] as? String == "i1" && sent["PositionTicks"] as? Int == 7 && sent["IsPaused"] as? Bool == true)
    #expect(sent["PlayMethod"] as? String == "DirectStream" && sent["PlaySessionId"] as? String == "ps1")
}

/// Jellyfin's remux URL carries no copy flag: the reasons say whether the video is converted.
@Test func methodFromReasons() throws {
    var remux = MediaSource(id: "m1", container: "mkv", supportsTranscoding: true)
    remux.transcodingURL = "/videos/i1/master.m3u8?VideoCodec=hevc&TranscodeReasons=ContainerNotSupported,AudioCodecNotSupported"
    let r = try #require(PlaybackDecision.decide(remux, itemID: "i1", baseURL: base, token: "T"))
    #expect(r.method == .directStream && r.reasons == ["ContainerNotSupported", "AudioCodecNotSupported"])
    var burn = remux
    burn.transcodingURL = "/videos/i1/master.m3u8?VideoCodec=hevc&SubtitleMethod=Encode&TranscodeReasons=SubtitleCodecNotSupported"
    #expect(try #require(PlaybackDecision.decide(burn, itemID: "i1", baseURL: base, token: "T")).method == .transcode)
}

/// A text subtitle sent beside the video as WebVTT (SubtitleMethod=Hls) still lists SubtitleCodecNotSupported, but the
/// picture is copied: a 4K HDR film with English SRT on is a remux, not a conversion that loses HDR.
@Test func subtitlesBesideTheVideoAreNoConversion() throws {
    var source = MediaSource(id: "m1", container: "mkv", supportsTranscoding: true)
    source.transcodingURL = "/videos/i1/master.m3u8?VideoCodec=hevc&SubtitleMethod=Hls&TranscodeReasons=ContainerNotSupported,SubtitleCodecNotSupported"
    let decision = try #require(PlaybackDecision.decide(source, itemID: "i1", baseURL: base, token: "T"))
    #expect(decision.method == .directStream)
    #expect(decision.reasons == ["ContainerNotSupported"])
}

/// An MP4 that AVPlayer would play, but for a text subtitle: the server names nothing else and copies the picture.
/// Called a conversion, it asked to play HDR in SDR. It is one where the subtitle is burned in, the stream may not hold
/// the codec, or the server may not copy.
@Test(arguments: [
    ("hevc", "SubtitleMethod=Hls", PlayMethod.directStream), ("hevc", "SubtitleMethod=Encode", .transcode),
    ("av1", "SubtitleMethod=Hls", .transcode), ("hevc", "SubtitleMethod=Hls&AllowVideoStreamCopy=false", .transcode),
])
func aSubtitleAloneIsNoConversion(codec: String, answer: String, method: PlayMethod) throws {
    let path = "/videos/i1/master.m3u8?VideoCodec=h264,hevc&\(answer)&TranscodeReasons=SubtitleCodecNotSupported"
    let source = MediaSource(
        id: "m1", container: "mov,mp4,m4a,3gp,3g2,mj2", transcodingURL: path,
        mediaStreams: [MediaStream(type: "Video", index: 0, codec: codec)])
    #expect(PlaybackDecision.decide(source, itemID: "i1", baseURL: base, token: "T")?.method == method)
}

/// The subtitle a stream was asked for with is in its playlist, so it goes off and on again in it: not one the server
/// draws into the picture, and none without a pick.
@Test(arguments: [
    ("StreamIndex=3&SubtitleMethod=Hls", 3), ("StreamIndex=3&SubtitleMethod=Encode", nil), ("Method=Hls", nil),
])
func aStreamListsTheSubtitleItWasAskedForWith(query: String, listed: Int?) throws {
    var source = MediaSource(id: "m1", container: "mkv", supportsTranscoding: true)
    source.transcodingURL = "/videos/i1/master.m3u8?VideoCodec=hevc&Subtitle\(query)"
    let decision = try #require(PlaybackDecision.decide(source, itemID: "i1", baseURL: base, token: "T"))
    #expect(decision.listedSubtitle == listed)
}

/// Asked for without a subtitle, the server writes that it would draw one in, and its playlist names none. AVPlayer has it
/// name them all, for a pick in the stream that plays. mpv takes each as a file of its own.
@Test(arguments: [
    ("Method=Encode", false, "Hls"), ("Method=Encode", true, "Encode"), ("StreamIndex=3&SubtitleMethod=Encode", false, "Encode"),
])
func aStreamWithoutASubtitleListsThemAll(query: String, mpv: Bool, method: String) throws {
    var source = MediaSource(id: "m1", container: "mkv", supportsTranscoding: true)
    source.transcodingURL = "/videos/i1/master.m3u8?VideoCodec=hevc&Subtitle\(query)&ApiKey=T"
    let decision = try #require(PlaybackDecision.decide(source, itemID: "i1", baseURL: base, token: "T", mpv: mpv))
    let items = URLComponents(url: decision.url, resolvingAgainstBaseURL: false)?.queryItems
    #expect(items?.first { $0.name == "SubtitleMethod" }?.value == method && items?.first?.value == "hevc")
}

/// At Original, a server that would convert only to stay under its internet limit is asked for the picture as it is,
/// as Plezy does: Jellyfin checks that limit when it decides, never when it streams (2026-12-01).
@Test func originalSkipsTheInternetLimit() throws {
    var capped = MediaSource(id: "m1", container: "mkv")
    capped.transcodingURL = "/videos/i1/master.m3u8?VideoCodec=h264,hevc&AudioCodec=aac&VideoBitrate=7360000&allowVideoStreamCopy=false&TranscodeReasons=ContainerBitrateExceedsLimit"
    let original = try #require(PlaybackDecision.decide(capped, itemID: "i1", baseURL: base, token: "T", original: true))
    let query = URLComponents(url: original.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    #expect(original.method == .directStream && original.reasons.isEmpty)
    #expect(!query.contains { $0.name == "VideoBitrate" } && query.contains { $0.name == "allowVideoStreamCopy" && $0.value == "true" })
    // Where only the limit is in the way, a player that opens the file gets it.
    var mp4 = capped
    mp4.container = "mp4"
    for (source, mpv) in [(capped, true), (mp4, false)] {
        let file = try #require(
            PlaybackDecision.decide(source, itemID: "i1", baseURL: base, token: "T", original: true, mpv: mpv))
        #expect(file.method == .directPlay && file.url.path() == "/Videos/i1/stream")
    }
    // A Quality cap the person chose stands.
    #expect(try #require(PlaybackDecision.decide(capped, itemID: "i1", baseURL: base, token: "T")).method == .transcode)
    // A picture this Mac can't play converts whatever the limit.
    var unplayable = capped
    unplayable.transcodingURL = capped.transcodingURL! + ",VideoCodecNotSupported"
    #expect(try #require(PlaybackDecision.decide(unplayable, itemID: "i1", baseURL: base, token: "T", original: true)).method == .transcode)
}

/// A file with this audio, served by the URL the server made for it.
private func served(_ codec: String, channels: Int, bitRate: Int, _ query: String) -> MediaSource {
    var audio = MediaStream(type: "Audio", index: 1, codec: codec, channels: channels)
    audio.bitRate = bitRate
    return MediaSource(
        id: "m1", container: "mkv", transcodingURL: "/videos/i1/master.m3u8?AudioStreamIndex=1&\(query)",
        mediaStreams: [MediaStream(type: "Video", index: 0, codec: "h264"), audio])
}

private func query(_ decision: PlaybackDecision) -> [String: String] {
    Dictionary((URLComponents(url: decision.url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { $1 }
}

/// 2026-12-05: Severance lowered to 4 Mbps lost its E-AC-3 Atmos (768k) to AAC, because Jellyfin keeps 640k of a 4 Mbps
/// stream for audio and copies audio only within that. A converted stream keeps audio it can copy: the audio gets its
/// own bitrate and the video gives up the difference, so the whole stays at the limit.
@Test func aLoweredStreamKeepsItsAudio() throws {
    let source = served("eac3", channels: 6, bitRate: 768_000, "VideoCodec=h264&VideoBitrate=3360000&AudioBitrate=640000&TranscodeReasons=ContainerBitrateExceedsLimit")
    let decision = try #require(PlaybackDecision.decide(source, itemID: "i1", baseURL: base, token: "T"))
    let asked = query(decision)
    #expect(decision.method == .transcode)
    #expect(asked["AudioBitrate"] == "768000" && asked["VideoBitrate"] == "3232000" && asked["allowAudioStreamCopy"] == "true")
}

/// Under a lower VideoBitrate the server re-encodes video it was copying, and an HDR picture goes with it: a stream
/// that copies the video is never touched.
@Test func aCopiedVideoIsNeverRewritten() throws {
    let source = served("eac3", channels: 6, bitRate: 768_000, "VideoCodec=hevc&VideoBitrate=3360000&AudioBitrate=640000&TranscodeReasons=ContainerNotSupported")
    let decision = try #require(PlaybackDecision.decide(source, itemID: "i1", baseURL: base, token: "T"))
    #expect(decision.method == .directStream && query(decision)["VideoBitrate"] == "3360000" && query(decision)["AudioBitrate"] == "640000")
}

/// Audio this Mac can't take as it is (TrueHD, more than six channels) is converted by the server, as before.
@Test func audioItCannotCopyIsLeftToTheServer() throws {
    let source = served("truehd", channels: 8, bitRate: 4_000_000, "VideoCodec=h264&VideoBitrate=3360000&AudioBitrate=640000&TranscodeReasons=ContainerBitrateExceedsLimit")
    let decision = try #require(PlaybackDecision.decide(source, itemID: "i1", baseURL: base, token: "T"))
    #expect(query(decision)["VideoBitrate"] == "3360000" && query(decision)["AudioBitrate"] == "640000" && query(decision)["allowAudioStreamCopy"] == nil)
}

private func jsonObject(_ value: some Encodable) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
}

@Test func mpvProfileDirectPlaysEverything() throws {
    let json = try jsonObject(DeviceProfile.mpv())
    #expect(json["DirectPlayProfiles"] as? [[String: String]] == [["Type": "Video"]])
    let subs = json["SubtitleProfiles"] as? [[String: String]] ?? []
    #expect(subs.contains(["Format": "ass", "Method": "Embed"]) && subs.contains(["Format": "pgssub", "Method": "Embed"]))
    #expect(subs.contains(["Format": "srt", "Method": "External"]) && !subs.contains { $0["Method"] == "Encode" })
    #expect(json["MaxStreamingBitrate"] as? Int == 120_000_000)
    #expect(try jsonObject(DeviceProfile.mpv(maxBitrate: 8_000_000))["MaxStreamingBitrate"] as? Int == 8_000_000)
    // AVPlayer's needs aren't mpv's: a condition here would keep a file from it.
    #expect((json["CodecProfiles"] as? [Any] ?? []).isEmpty)
}

/// What the server is told an HEVC picture must be for AVPlayer, by the property it is about.
private func hevcConditions() throws -> [String: (values: [String], required: Bool)] {
    let profiles = try jsonObject(DeviceProfile.standard(av1: false))["CodecProfiles"] as? [[String: Any]]
    let hevc = try #require(profiles?.first { $0["Type"] as? String == "Video" && $0["Codec"] as? String == "hevc" })
    let conditions = try #require(hevc["Conditions"] as? [[String: Any]])
    return try Dictionary(uniqueKeysWithValues: conditions.map { condition in
        #expect(condition["Condition"] as? String == "EqualsAny")
        let values = try #require(condition["Value"] as? String).split(separator: "|").map(String.init)
        return (try #require(condition["Property"] as? String), (values, try #require(condition["IsRequired"] as? Bool)))
    })
}

/// An HEVC film of each kind, by the server's name for its picture, in an MKV. Jellyfin leaves Dolby Vision in what it
/// repackages only for a player that lists it, and converts HDR10 and HLG that aren't listed. Profile 7 (DOVIWithEL) is
/// left out, as no Apple device decodes it: the server then sends its HDR10 layer, which is no conversion either.
@Test(arguments: [
    "SDR", "HDR10", "HDR10Plus", "HLG", "DOVI", "DOVIWithHDR10", "DOVIWithHDR10Plus", "DOVIWithHLG", "DOVIWithSDR",
    "DOVIWithEL", "DOVIWithELHDR10Plus",
])
func everyKindOfHEVCIsRepackagedNotConverted(kind: String) throws {
    let range = try #require(try hevcConditions()["VideoRangeType"])
    #expect(range.values.contains(kind) == !kind.hasPrefix("DOVIWithEL") && !range.required)
    // An MKV's tracks carry no tag, so the required one always fails there.
    let reasons = "ContainerNotSupported,VideoCodecTagNotSupported" + (range.values.contains(kind) ? "" : ",VideoRangeTypeNotSupported")
    let path = "/videos/i1/master.m3u8?VideoCodec=h264,hevc&TranscodeReasons=\(reasons)"
    let source = MediaSource(id: "m1", container: "mkv", transcodingURL: path)
    let decision = try #require(PlaybackDecision.decide(source, itemID: "i1", baseURL: base, token: "T"))
    #expect(decision.method == .directStream)
}

/// An MP4 tagged hev1, as ffmpeg writes HEVC, played its sound over a black picture. Told which tags AVPlayer needs,
/// the server repackages the file and copies the picture.
@Test func anMP4TaggedHev1IsRepackaged() throws {
    let tag = try #require(try hevcConditions()["VideoCodecTag"])
    #expect(tag.values == ["hvc1", "dvh1"] && tag.required)
    let source = MediaSource(
        id: "m1", container: "mov,mp4,m4a,3gp,3g2,mj2",
        transcodingURL: "/videos/i1/master.m3u8?VideoCodec=h264,hevc&TranscodeReasons=VideoCodecTagNotSupported")
    let decision = try #require(PlaybackDecision.decide(source, itemID: "i1", baseURL: base, token: "T"))
    #expect(decision.method == .directStream)
}

@Test func macProfileStillNamesItsContainers() throws {
    let direct = try jsonObject(DeviceProfile.standard(av1: false))["DirectPlayProfiles"] as? [[String: String]]
    #expect(direct?.first?["Container"] == "mp4,m4v,mov" && direct?.first?["VideoCodec"] == "h264,hevc")
}

@Test func mpvPlaysMKVDirect() throws {
    let source = MediaSource(id: "m1", container: "matroska,webm", supportsDirectPlay: true)
    let d = try #require(PlaybackDecision.decide(source, itemID: "i1", baseURL: URL(string: "https://jellyfin.example.com")!, token: "T", mpv: true))
    #expect(d.method == .directPlay && d.url.path() == "/Videos/i1/stream")
    #expect(d.url.query() == "static=true&mediaSourceId=m1&ApiKey=T")
    // Without mpv the same MKV is never direct play.
    #expect(PlaybackDecision.decide(source, itemID: "i1", baseURL: URL(string: "https://jellyfin.example.com")!, token: "T")?.method != .directPlay)
}

@Test func deliveryURLDecodes() throws {
    let s = try JSONDecoder().decode(MediaStream.self, from: Data(#"{"Type":"Subtitle","Index":3,"Codec":"ass","IsExternal":true,"DeliveryUrl":"/Videos/i1/m1/Subtitles/3/0/Stream.ass"}"#.utf8))
    #expect(s.deliveryURL == "/Videos/i1/m1/Subtitles/3/0/Stream.ass")
}

/// Jellyfin puts the token in every URL it hands out (`&ApiKey=` on TranscodingUrl, `?ApiKey=` on DeliveryUrl). mpv
/// opens them as AVPlayer does: a header it was given went along to any host the server sent it on to.
@Test(arguments: ["&ApiKey=T", "&api_key=T", ""]) func mpvOpensTheAddressAVPlayerDoes(key: String) throws {
    let source = MediaSource(
        id: "m1", container: "mkv", transcodingURL: "/videos/i1/master.m3u8?MediaSourceId=m1&VideoCodec=h264" + key)
    let d = try #require(PlaybackDecision.decide(source, itemID: "i1", baseURL: base, token: "T", mpv: true))
    #expect(d == PlaybackDecision.decide(source, itemID: "i1", baseURL: base, token: "T"))
    #expect(d.url.query()?.hasSuffix(key.isEmpty ? "&ApiKey=T" : key) == true)
}

@Test func sidecarIsTheServersOwnAddressOnThisServer() throws {
    func stream(_ url: String) -> MediaStream {
        var s = MediaStream(type: "Subtitle", index: 9, codec: "ass")
        s.deliveryURL = url
        return s
    }
    let url = PlaybackDecision.sidecar(stream("/Videos/i1/m1/Subtitles/9/0/Stream.ass?ApiKey=T"), baseURL: base)
    #expect(url?.absoluteString == "https://jellyfin.example.com/Videos/i1/m1/Subtitles/9/0/Stream.ass?ApiKey=T")
    // Only a path on this server.
    #expect(PlaybackDecision.sidecar(stream("https://elsewhere.example.com/a.ass"), baseURL: base) == nil)
    #expect(PlaybackDecision.sidecar(stream("//elsewhere.example.com/a.ass"), baseURL: base) == nil)
    #expect(PlaybackDecision.sidecar(MediaStream(type: "Subtitle", index: 9), baseURL: base) == nil)
}

@Test func aServedSubtitleIsATextFileOnThisServer() {
    func url(_ codec: String, delivery: String? = nil, text: Bool? = nil) -> String? {
        var s = MediaStream(type: "Subtitle", index: 4, codec: codec)
        (s.deliveryURL, s.isTextSubtitleStream) = (delivery, text)
        return PlaybackDecision.servedSubtitle(
            s, itemID: "i1", sourceID: "m/1", baseURL: URL(string: "https://jellyfin.example.com/jf/")!, token: "T")?.absoluteString
    }
    let path = "https://jellyfin.example.com/jf/Videos/i1/m%2F1/Subtitles/4/0/Stream.", srt = path + "srt?ApiKey=T"
    #expect(url("ass") == path + "ass?ApiKey=T" && url("subrip") == srt && url("mov_text") == srt)
    #expect(url("eia_608", text: true) == srt)
    #expect(url("pgssub") == nil && url("dvdsub") == nil && url("sub") == nil)
    #expect(url("srt", delivery: "/Videos/a/Stream.srt?api_key=T") == "https://jellyfin.example.com/jf/Videos/a/Stream.srt?api_key=T")
    // A file kept elsewhere is asked of this server, which fetches it.
    #expect(url("srt", delivery: "https://elsewhere.example.com/a.srt") == srt)
}

/// The file as it is comes with the picked track where the server serves it as a file, and with no other: each is fetched
/// before the picture. A converted stream comes alone: its track is added once it plays, whether it was stored beside
/// the film or inside it.
@Test func onlyAFilePlayedAsItIsComesWithItsSubtitle() {
    func stream(_ index: Int, beside: Bool, served: Bool = true) -> MediaStream {
        var s = MediaStream(type: "Subtitle", index: index, codec: "subrip")
        s.isExternal = beside
        if served { s.deliveryURL = "/Videos/i1/m1/Subtitles/\(index)/0/Stream.srt" }
        return s
    }
    let streams = [stream(2, beside: false), stream(3, beside: false), stream(4, beside: true), stream(5, beside: false, served: false)]
    func files(_ picked: Int?, _ method: PlayMethod = .directPlay) -> [Int] {
        PlaybackDecision.sidecars(streams, picked: picked, method: method, baseURL: base).keys.sorted()
    }
    #expect(files(4) == [4] && files(2) == [2] && files(5).isEmpty && files(nil).isEmpty)
    #expect(files(4, .transcode).isEmpty && files(4, .directStream).isEmpty)
}
