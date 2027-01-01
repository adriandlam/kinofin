import AVFoundation
import Foundation
import KinofinKit
@testable import KinofinModels
import KinofinTestSupport
import Synchronization
import Testing

@MainActor @Suite struct TouchEngineChoiceTests {
    private let base = URL(string: "https://jellyfin.invalid")!

    private func source(_ name: String) throws -> MediaSource {
        try #require(JSONDecoder().decode(PlaybackInfo.self, from: Fixture.data("playbackinfo-\(name).json")).mediaSources.first)
    }

    private func copy(_ source: MediaSource) -> PlayableCopy {
        PlayableCopy(serverID: "s", serverName: "Home", itemID: "i1", source: source)
    }

    @Test(arguments: [(false, VolumeBoost.off), (true, .off), (false, .oneFifty), (false, .twoHundred)])
    func audioSettingsPreferMPVWhenItCanKeepHDRAndPlayWithoutTranscoding(nightAudio: Bool, boost: VolumeBoost) {
        let usesAudioSettings = nightAudio || boost != .off
        #expect(TouchEngineChoice.prefersMPVForAudio(nightAudio: nightAudio, volumeBoost: boost,
            isHDR: false, method: .directPlay) == usesAudioSettings)
        #expect(!TouchEngineChoice.prefersMPVForAudio(nightAudio: nightAudio, volumeBoost: boost,
            isHDR: true, method: .directPlay))
        #expect(!TouchEngineChoice.prefersMPVForAudio(nightAudio: nightAudio, volumeBoost: boost,
            isHDR: false, method: .transcode))
        // A repackaged stream still counts as playing without converting.
        #expect(TouchEngineChoice.prefersMPVForAudio(nightAudio: nightAudio, volumeBoost: boost,
            isHDR: false, method: .directStream) == usesAudioSettings)
    }

    #if os(iOS)
    @Test(arguments: [VolumeBoost.off, .oneFifty])
    func volumeBoostSelectsMPVForANativelyPlayableStream(boost: VolumeBoost) async throws {
        let data = Fixture.data("playbackinfo-direct.json")
        let client = JellyfinClient(baseURL: base, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "secret",
            transport: FakeTransport { ($0.url?.path.hasSuffix("/PlaybackInfo") == true) ? (200, data) : (204, Data()) })
        let defaults = testDefaults(suiteName: "audio-engine-\(UUID())")!
        defaults.set(boost.rawValue, forKey: Preferences.Key.volumeBoost.rawValue)
        let model = TouchPlayerModel(copy: copy(try source("direct")),
            item: BaseItem(id: "i1", name: "Title", serverID: "s", type: "Movie"), client: client, start: .resume(nil),
            prefs: Preferences(defaults: defaults), makePlayer: { _ in AVPlayer() }, makeMPV: { _ in FakeEngine(answers: true) })
        await model.start()
        #expect(model.engineKind == (boost == .off ? .avPlayer : .mpv))
        #expect(model.method == .directPlay)
        await model.stop()
    }
    #endif

    @Test(arguments: [
        ("direct", nil), ("remux", nil), ("transcode", "The video plays as it is, without converting."),
        ("dts", "The audio plays as it is."), ("ass", "These subtitles keep their own style."),
        ("pgs", "These subtitles keep their own style."),
    ] as [(String, String?)])
    func automaticChoice(name: String, expected: String?) throws {
        let source = try source(name)
        let av = try #require(PlaybackDecision.decide(source, itemID: "i1", baseURL: base, token: "secret"))
        let subtitle = source.mediaStreams.first { $0.type == "Subtitle" }
        let audio = source.mediaStreams.first { $0.type == "Audio" }
        #expect(TouchEngineChoice.mpvReason(av, copy: copy(source), subtitle: subtitle, audio: audio,
            limited: false) == expected)
        #expect(TouchEngineChoice.mpvReason(av, copy: copy(source), subtitle: subtitle, audio: audio,
            limited: true) == nil)
    }

    /// A download's file against what AVPlayer plays, which the server weighs for a stream. A black or silent picture is
    /// no error there, so these must be known before it opens. What isn't known, as the tag of a download saved before it
    /// was kept, counts as fine.
    @Test(arguments: [
        ("mp4", "h264", "aac", false), ("mov", "hevc", "eac3", false), ("m4v", "HEVC", nil, false), ("mp4", nil, nil, false),
        ("mkv", "h264", "aac", true), ("mp4", "vp9", "aac", true), ("mp4", "mpeg4", "aac", true),
        ("mp4", "h264", "mp3", true), ("mp4", "h264", "dts", true), ("mp4", "h264", "truehd", true),
    ] as [(String, String?, String?, Bool)])
    func aDownloadIsHeldToWhatAVPlayerPlays(container: String, video: String?, audio: String?, mpv: Bool) {
        let streams = [MediaStream(type: "Video", index: 0, codec: video), MediaStream(type: "Audio", index: 1, codec: audio)]
        #expect(TouchEngineChoice.needsMPV(container: container, streams: streams, audio: 1, av1: true) == mpv)
    }

    /// HEVC's tag, as the server sends it and the download's folder keeps it.
    @Test(arguments: [("hvc1", false), ("dvh1", false), ("hev1", true), ("dvhe", true)])
    func aDownloadedHEVCFileGoesByItsTag(tag: String, mpv: Bool) throws {
        let served = Data(#"{"Type":"Video","Index":0,"Codec":"hevc","CodecTag":"\#(tag)"}"#.utf8)
        let saved = try JSONEncoder().encode(JSONDecoder().decode(MediaStream.self, from: served))
        let video = try JSONDecoder().decode(MediaStream.self, from: saved)
        #expect(TouchEngineChoice.needsMPV(container: "mp4", streams: [video], audio: nil, av1: true) == mpv)
    }

    @Test func aDownloadGoesByTheDevicesAV1AndThePickedAudio() {
        let streams = [
            MediaStream(type: "Video", index: 0, codec: "av1"), MediaStream(type: "Audio", index: 1, codec: "aac"),
            MediaStream(type: "Audio", index: 2, codec: "dts"),
        ]
        func needsMPV(_ picked: Int, av1: Bool) -> Bool {
            TouchEngineChoice.needsMPV(container: "mp4", streams: streams, audio: picked, av1: av1)
        }
        #expect(!needsMPV(1, av1: true) && needsMPV(1, av1: false) && needsMPV(2, av1: true))
    }

    /// An SDR MKV the server would only repackage plays in mpv as it is; an MP4 AVPlayer opens itself stays.
    @Test func aFileOnlyTheContainerStopsPlaysInMPV() throws {
        let text = try #require(String(data: Fixture.data("playbackinfo-remux.json"), encoding: .utf8))
            .replacingOccurrences(of: #""VideoRange": "HDR""#, with: #""VideoRange": "SDR""#)
            .replacingOccurrences(of: #""VideoRangeType": "DOVIWithHDR10""#, with: #""VideoRangeType": "SDR""#)
        let source = try #require(JSONDecoder().decode(PlaybackInfo.self, from: Data(text.utf8)).mediaSources.first)
        let av = try #require(PlaybackDecision.decide(source, itemID: "i1", baseURL: base, token: "secret"))
        let audio = source.mediaStreams.first { $0.type == "Audio" }
        #expect(!copy(source).isHDR && av.method == .directStream)
        #expect(TouchEngineChoice.mpvReason(av, copy: copy(source), subtitle: nil, audio: audio,
            limited: false) == "The file plays as it is.")
        #expect(TouchEngineChoice.mpvReason(av, copy: copy(source), subtitle: nil, audio: audio,
            limited: true) == nil)
    }

    @Test func originalRequiresHeadroomAndWithoutASampleTrustsTheServer() {
        let bitrate = 7_900_000
        #expect(TouchEngineChoice.mpvStream(limited: false, speed: nil, bitrate: bitrate) == .original)
        #expect(TouchEngineChoice.mpvStream(limited: true, speed: nil, bitrate: bitrate) == .converted(cap: nil))
        #expect(TouchEngineChoice.mpvStream(limited: true, speed: 9_875_000, bitrate: bitrate) == .original)
        #expect(TouchEngineChoice.mpvStream(limited: false, speed: 9_874_999, bitrate: bitrate) == .converted(cap: 7_899_996))
        for limited in [true, false] {
            #expect(TouchEngineChoice.mpvStream(limited: limited, speed: 3_000_000, bitrate: bitrate) == .converted(cap: 4_000_000))
        }
        #expect(TouchEngineChoice.mpvStream(limited: false, speed: 3_000_000, bitrate: nil) == .converted(cap: 4_000_000))
        // A reading of a tenth of the line never sinks a title under a watchable 1080p, or converts one already lighter.
        #expect(TouchEngineChoice.mpvStream(limited: false, speed: 1_300_000, bitrate: 11_000_000) == .converted(cap: 4_000_000))
        #expect(TouchEngineChoice.mpvStream(limited: false, speed: 1_300_000, bitrate: 3_000_000) == .original)
    }

    /// A limit set in Settings, on a file AVPlayer can't play: the server converts it either way, and ASS keeps its style only
    /// in mpv, which holds to the same limit. HDR stays with AVPlayer at every quality, and so do words alone.
    /// `link`: what the connection carries, where that was tested. Only when it is the tighter of the two is it said.
    @Test(arguments: [("ass", false, nil, Engine.mpv), ("ssa", false, nil, .mpv), ("subrip", false, nil, .avPlayer),
        ("ass", true, nil, .avPlayer), ("ass", false, 6_000_000, .mpv), ("ass", false, 2_000_000, .mpv),
        ("ass", false, 4_000_000, .mpv)] as [(String, Bool, Int?, Engine)])
    func aLimitInSettingsKeepsASSInMPV(codec: String, hdr: Bool, link: Int?, expected: Engine) async throws {
        let answer = Data(#"""
            {"MediaSources":[{"Id":"m1","Container":"mkv","Bitrate":7900000,"SupportsDirectPlay":false,
            "TranscodingUrl":"/Videos/m1/master.m3u8?VideoBitrate=3000000&TranscodeReasons=VideoCodecNotSupported","MediaStreams":[
            {"Type":"Video","Index":0,"Codec":"h264","VideoRange":"\#(hdr ? "HDR" : "SDR")"},{"Type":"Audio","Index":1,"Codec":"aac"},
            {"Type":"Subtitle","Index":2,"Codec":"\#(codec)"}]}],"PlaySessionId":"p"}
            """#.utf8)
        let transport = FakeTransport { $0.url?.path.hasSuffix("/PlaybackInfo") == true ? (200, answer) : (204, Data()) }
        let client = JellyfinClient(baseURL: base, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "secret", transport: transport)
        let defaults = testDefaults(suiteName: "settings-limit-\(UUID())")!
        defaults.set(4_000_000, forKey: Preferences.Key.maxBitrate.rawValue)
        let model = TouchPlayerModel(copy: copy(try #require(JSONDecoder().decode(PlaybackInfo.self, from: answer).mediaSources.first)),
            item: BaseItem(id: "i1", name: "Title", serverID: "s", type: "Movie"), client: client, start: .resume(nil),
            prefs: Preferences(defaults: defaults), makePlayer: { _ in AVPlayer() },
            makeMPV: { _ in FakeEngine(answers: true) })
        model.requestedTracks = (nil, 2)
        model.automaticBitrateLimit = link
        await model.start()
        if model.question != nil { await model.acceptSDR() }
        #expect(model.engineKind == expected && model.method == .transcode)
        let cap = min(4_000_000, link ?? .max)
        #expect(model.notice == (cap < 4_000_000 ? TouchPlayerModel.lowered : nil))
        let asked = transport.requests.last { $0.url?.path.hasSuffix("/PlaybackInfo") == true }?.httpBody
        #expect(String(decoding: asked ?? Data(), as: UTF8.self).contains("\"MaxStreamingBitrate\":\(cap)"))
        await model.stop()
    }

    /// mpv plays the seconds the app handed it and has nothing from the server after them (`comesIn` false), as where only
    /// the phone trusts its certificate: FFmpeg asks on in silence, and every next stream in mpv ended the same way. Words
    /// with a style of their own are mpv's at every quality, and a film as light as this one steps down no further.
    @Test(
        arguments: [
            ("ass", 7_900_000, false), ("ass", 7_900_000, true),
            ("subrip", 500_000, false), ("subrip", 500_000, true),
        ])
    func aStreamThatNeverReachesMPVGoesToApplesPlayer(codec: String, bitrate: Int, comesIn: Bool) async throws {
        let answer = Data(#"""
            {"MediaSources":[{"Id":"m1","Container":"mkv","Bitrate":\#(bitrate),"SupportsDirectPlay":false,
            "TranscodingUrl":"/Videos/m1/master.m3u8?TranscodeReasons=ContainerBitrateExceedsLimit","MediaStreams":[
            {"Type":"Video","Index":0,"Codec":"h264"},{"Type":"Audio","Index":1,"Codec":"aac"},
            {"Type":"Subtitle","Index":2,"Codec":"\#(codec)"}]}],"PlaySessionId":"p"}
            """#.utf8)
        let transport = FakeTransport { Fixture.isPlaybackInfo($0) ? (200, answer) : (204, Data()) }
        let client = JellyfinClient(
            baseURL: base, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "secret",
            transport: transport)
        let info = try JSONDecoder().decode(PlaybackInfo.self, from: answer)
        var engines: [FakeEngine] = []
        let waits = [KeepUpOffer.longStall, KeepUpOffer.stallLimit - KeepUpOffer.longStall]
        let model = TouchPlayerModel(
            copy: copy(try #require(info.mediaSources.first)),
            item: BaseItem(id: "i1", name: "Title", serverID: "s", type: "Movie"), client: client, start: .resume(nil),
            prefs: Preferences(defaults: testDefaults(suiteName: "no-way-\(UUID())")!),
            sleep: { try await Task.sleep(for: waits.contains($0) ? .milliseconds(1) : .seconds(3_600)) },
            makePlayer: { _ in AVPlayer() },
            makeMPV: { _ in
                engines.append(FakeEngine(answers: true))
                return engines[engines.count - 1]
            })
        model.requestedTracks = (nil, 2)
        await model.start()
        await waitUntil { engines.first?.played == true }
        try #require(model.engineKind == .mpv && model.method == .transcode)
        if comesIn { engines[0].observedBitrate = 40_000_000 }
        engines[0].send(.time(4, duration: 3_000, buffered: 4))
        engines[0].send(.state(.waiting(nil)))
        await waitUntil { model.engine != nil && model.engine !== engines[0] }
        #expect(model.engine !== engines[0] && model.engineKind == (comesIn ? .mpv : .avPlayer) && model.error == nil)
        await model.stop()
    }

    @Test(arguments: [false, true])
    func limitedOriginalOpensTheServerPlaylistInMPV(measureSpeed: Bool) async throws {
        let fixture = #"{"MediaSources":[{"Id":"m1","Container":"mkv","Bitrate":7900000,"SupportsDirectPlay":false,"TranscodingUrl":"/Videos/m1/master.m3u8?api_key=secret&SegmentContainer=mp4&VideoBitrate=3000000&TranscodeReasons=ContainerBitrateExceedsLimit"}],"PlaySessionId":"converted"}"#
        let serverLimit = 3_000_000
        let transport = FakeTransport { request in
            guard request.url?.path.hasSuffix("/PlaybackInfo") == true else { return (204, Data()) }
            let payload = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let profile = payload?["DeviceProfile"] as? [String: Any]
            let cap = min(serverLimit, profile?["MaxStreamingBitrate"] as? Int ?? serverLimit)
            return (200, Data(fixture.replacingOccurrences(of: "VideoBitrate=3000000", with: "VideoBitrate=\(cap)").utf8))
        }
        let client = JellyfinClient(baseURL: base, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"),
            token: "secret", transport: measureSpeed ? SlowProbeTransport(transport: transport) : transport)
        let source = try #require(JSONDecoder().decode(PlaybackInfo.self, from: Data(fixture.utf8)).mediaSources.first)
        let item = BaseItem(id: "i1", name: "Title", serverID: "s", type: "Movie")
        let prefs = Preferences(defaults: testDefaults(suiteName: "stream-engine-\(UUID())")!)
        let engine = FakeEngine(answers: true)
        var media: MPVMedia?
        let model = TouchPlayerModel(copy: copy(source), item: item, client: client, start: .resume(nil), prefs: prefs,
            makePlayer: { _ in Issue.record("The converted playlist should open in mpv"); return AVPlayer() },
            makeMPV: { media = $0; return engine })
        let speed = ServerSpeed()
        speed.path = "wifi"
        if measureSpeed { model.serverSpeed = speed }
        await model.start()
        #expect(model.method == .transcode && model.engine === engine)
        #expect(model.engineReason?.hasPrefix("Converted to fit this connection") == true)
        #expect(media?.url.pathExtension == "m3u8")
        // mpv opens it at 0:00 whatever its place: a conversion begun there would be one more.
        #expect(!transport.requests.contains { $0.url?.pathExtension == "m3u8" })
        #expect(media?.url.query()?.contains("api_key=secret") == true)

        let opens = transport.requests.filter { $0.url?.path.hasSuffix("/PlaybackInfo") == true }
        #expect(opens.count == (measureSpeed ? 2 : 1))
        var expectedCap = serverLimit
        if measureSpeed {
            let measured = try #require(speed.rates(for: ["s": client])["s"])
            let body = try #require(opens.last?.httpBody)
            let payload = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let profile = try #require(payload["DeviceProfile"] as? [String: Any])
            #expect(profile["MaxStreamingBitrate"] as? Int == LinkSpeed.start(measured))
            #expect(payload["EnableDirectPlay"] as? Bool == false)
            #expect(payload["AllowVideoStreamCopy"] as? Bool == false)
            expectedCap = min(serverLimit, LinkSpeed.start(measured))
        }
        #expect(media?.url.query()?.contains("VideoBitrate=\(expectedCap)&") == true)
        await model.stop()
    }

    /// A film the connection tests too slow for starts lighter and says so, once. Original picked in the menu is the file
    /// itself, also from a server with a limit of its own.
    @Test(arguments: [false, true]) func originalPickedInTheMenuPlaysTheFileWhateverTheTestRead(limited: Bool) async throws {
        @Sendable nonisolated func answer(converts: Bool) -> Data {
            Data(#"""
                {"MediaSources":[{"Id":"m1","Container":"mkv","Bitrate":7900000,"SupportsDirectPlay":\#(!converts && !limited),
                "TranscodingUrl":"/Videos/m1/master.m3u8?TranscodeReasons=\#(converts || limited ? "ContainerBitrateExceedsLimit" : "ContainerNotSupported")",
                "MediaStreams":[{"Type":"Video","Index":0,"Codec":"h264"},{"Type":"Audio","Index":1,"Codec":"aac"},
                {"Type":"Audio","Index":2,"Codec":"aac"}]}],"PlaySessionId":"p"}
                """#.utf8)
        }
        let transport = FakeTransport { request in
            guard request.url?.path.hasSuffix("/PlaybackInfo") == true else { return (204, Data()) }
            let payload = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            return (200, answer(converts: payload?["EnableDirectPlay"] as? Bool == false))
        }
        let client = JellyfinClient(baseURL: base, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"),
            token: "secret", transport: SlowProbeTransport(transport: transport))
        let source = try #require(JSONDecoder().decode(PlaybackInfo.self, from: answer(converts: false)).mediaSources.first)
        var engines: [FakeEngine] = []
        let model = TouchPlayerModel(copy: copy(source), item: BaseItem(id: "i1", name: "Title", serverID: "s", type: "Movie"),
            client: client, start: .resume(nil), prefs: Preferences(defaults: testDefaults(suiteName: "original-\(UUID())")!),
            makePlayer: { _ in AVPlayer() }, makeMPV: { _ in
                engines.append(FakeEngine(answers: true))
                return engines[engines.count - 1]
            })
        let speed = ServerSpeed()
        speed.path = "wifi"
        model.serverSpeed = speed
        await model.start()
        #expect(model.method == .transcode && model.notice == TouchPlayerModel.lowered)
        let told = model.noticeRevision
        model.select(audio: 2)
        await waitUntil { engines.count == 2 && model.engine === engines[1] }
        #expect(model.audioIndex == 2 && model.method == .transcode && model.noticeRevision == told)
        // The menu checks what plays, not Original.
        #expect(model.quality == .original && model.checkedQuality != .original)
        #expect(model.qualityRows.contains { $0.quality == model.checkedQuality })
        await model.chooseQuality(.original)
        #expect(model.method == .directPlay && model.engineReason == "Plays the original file" && model.checkedQuality == .original)
        await model.stop()
    }

    /// Read in a slow minute, the speed stood for ten, and films went on coming lighter over a line that was fast again
    /// (walk, 2026-12-25). What a stream carries takes its place: all that AVPlayer counts, half of mpv's fastest second.
    /// Not once the phone has left the network the stream was opened on, nor back on it: that second can be the other's.
    @Test(
        arguments: [
            (12, true, ["wifi"], true), (12, false, ["wifi"], false), (40, false, ["wifi"], true),
            (40, false, ["cellular"], false), (40, false, ["cellular", "wifi"], false),
        ])
    func theNextFilmGoesByWhatTheLastOneCarried(mbps: Int, counts: Bool, networks: [String], asItIs: Bool) async throws {
        @Sendable nonisolated func answer(converts: Bool) -> Data {
            let why = converts ? "ContainerBitrateExceedsLimit" : "ContainerNotSupported"
            return Data(
                #"""
                {"MediaSources":[{"Id":"m1","Container":"mkv","Bitrate":7900000,"SupportsDirectPlay":\#(!converts),
                "TranscodingUrl":"/Videos/m1/master.m3u8?TranscodeReasons=\#(why)",
                "MediaStreams":[{"Type":"Video","Index":0,"Codec":"h264"}]}],"PlaySessionId":"p"}
                """#.utf8)
        }
        let transport = FakeTransport { request in
            guard Fixture.isPlaybackInfo(request) else { return (204, Data()) }
            let payload = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
            return (200, answer(converts: payload?["EnableDirectPlay"] as? Bool == false))
        }
        let client = JellyfinClient(
            baseURL: base, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "secret",
            transport: SlowProbeTransport(transport: transport))
        let info = try JSONDecoder().decode(PlaybackInfo.self, from: answer(converts: false))
        let film = copy(try #require(info.mediaSources.first))
        let prefs = Preferences(defaults: testDefaults(suiteName: "carried-\(UUID())")!)
        let speed = ServerSpeed()
        speed.path = "wifi"
        var engine: FakeEngine?
        func open() async -> TouchPlayerModel {
            let model = TouchPlayerModel(
                copy: film, item: BaseItem(id: "i1", name: "Title", serverID: "s", type: "Movie"), client: client,
                start: .resume(nil), prefs: prefs, makePlayer: { _ in AVPlayer() },
                makeMPV: { _ in
                    let made = FakeEngine(answers: true)
                    engine = made
                    return made
                })
            model.serverSpeed = speed
            await model.start()
            return model
        }
        let first = await open()
        #expect(first.method == .transcode && first.notice == TouchPlayerModel.lowered)
        for network in networks {
            speed.path = network
            speed.start(["s": client])
            #expect(await !speed.rates(for: ["s": client], waitingUntil: .now + .seconds(5)).isEmpty)
            for tick in 1...3 {
                if counts { engine?.transferred = (Int64(tick * mbps * 125_000), Double(tick)) }
                engine?.observedBitrate = mbps * 1_000_000
                first.noteRate()
            }
        }
        await first.stop()
        let next = await open()
        #expect((next.method == .transcode) == !asItIs && (next.notice == nil) == asItIs)
        await next.stop()
    }

    /// mpv reads an MP4 with more room than any other file, and a stream's address doesn't say which it is. The same on
    /// the Mac (`EngineChoiceModelTests`).
    @Test(arguments: [("mkv", false), ("mov,mp4,m4a,3gp,3g2,mj2", true)])
    func mpvIsToldWhatIsAnMP4(container: String, mp4: Bool) async throws {
        let source = #"{"Id":"m1","Container":"\#(container)","SupportsDirectPlay":true,"RunTimeTicks":30000000}"#
        let transport = FakeTransport { request in
            guard Fixture.isPlaybackInfo(request) else { return (204, Data()) }
            // Only mpv's profile takes the subtitles inside a file.
            let mpv = String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("Embed")
            return (200, Data(#"{"MediaSources":[\#(mpv ? source : "")],"PlaySessionId":"p"}"#.utf8))
        }
        let client = JellyfinClient(
            baseURL: base, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "secret",
            transport: transport)
        var media: MPVMedia?
        let model = TouchPlayerModel(
            copy: copy(try JSONDecoder().decode(MediaSource.self, from: Data(source.utf8))),
            item: BaseItem(id: "i1", name: "Title", serverID: "s", type: "Movie"), client: client, start: .resume(nil),
            prefs: Preferences(defaults: testDefaults(suiteName: "mp4-\(UUID())")!), makePlayer: { _ in AVPlayer() },
            makeMPV: {
                media = $0
                return FakeEngine(answers: true)
            })
        await model.start()
        #expect(media?.isMP4 == mp4)
        // An MKV is mpv's whatever the server would make of it for AVPlayer, so that isn't asked.
        #expect(transport.requests.count(where: Fixture.isPlaybackInfo) == (mp4 ? 2 : 1))
        // A converted stream's segments come from the film's own server.
        let converted = base.appending(path: "Videos/m1/master.m3u8")
        _ = await media?.segments?(converted, 0, URL.temporaryDirectory)
        #expect(transport.requests.contains { $0.url == converted })
        await model.stop()
    }

    /// The speed test is short and can read a tenth of the line. An HDR film it called too heavy was converted, or asked
    /// about as one whose HDR may not look right, where AVPlayer shows it as it is.
    @Test func aLowReadingLeavesAnHDRFilmWithAVPlayer() async throws {
        let data = Data(#"""
            {"MediaSources":[{"Id":"m1","Container":"mkv","Bitrate":60000000,"SupportsDirectPlay":false,
            "TranscodingUrl":"/Videos/m1/master.m3u8?VideoCodec=copy&TranscodeReasons=ContainerNotSupported",
            "MediaStreams":[{"Type":"Video","Index":0,"Codec":"hevc","VideoRange":"HDR","VideoRangeType":"HDR10"},
            {"Type":"Audio","Index":1,"Codec":"eac3"}]}],"PlaySessionId":"p"}
            """#.utf8)
        let transport = FakeTransport { $0.url?.path.hasSuffix("/PlaybackInfo") == true ? (200, data) : (204, Data()) }
        let client = JellyfinClient(baseURL: base, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"),
            token: "secret", transport: SlowProbeTransport(transport: transport))
        let source = try #require(JSONDecoder().decode(PlaybackInfo.self, from: data).mediaSources.first)
        let model = TouchPlayerModel(copy: copy(source), item: BaseItem(id: "i1", name: "Title", serverID: "s", type: "Movie"),
            client: client, start: .resume(nil), prefs: Preferences(defaults: testDefaults(suiteName: "hdr-\(UUID())")!),
            makePlayer: { _ in AVPlayer() }, makeMPV: { _ in FakeEngine(answers: true) })
        let speed = ServerSpeed()
        speed.path = "wifi"
        model.serverSpeed = speed
        // The reading is there before the film opens, as it is a moment after the app does.
        speed.start(["s": client])
        #expect(try #require(await speed.rates(for: ["s": client], waitingUntil: .now + .seconds(5))["s"]) < 60_000_000)
        await model.start()
        #expect(model.engineKind == .avPlayer && model.method == .directStream && model.question == nil)
        #expect(model.notice == nil && model.checkedQuality == .original)
        await model.stop()
    }

    /// An HDR film from a server with an internet limit. Original picked in the menu, or on a line that carries the film,
    /// plays it in AVPlayer with its HDR, and over AirPlay. It went to mpv, which asked whether HDR that may not look
    /// right was fine. With neither, the server's word stands.
    @Test(arguments: ["picked", "over AirPlay", "carried", "neither"])
    func aServersLimitCostsAnOriginalNoHDR(why: String) async throws {
        let data = Data(#"""
            {"MediaSources":[{"Id":"m1","Container":"mkv","Bitrate":30000000,"SupportsDirectPlay":false,
            "TranscodingUrl":"/Videos/m1/master.m3u8?VideoCodec=hevc,h264&VideoBitrate=7000000&TranscodeReasons=ContainerNotSupported,ContainerBitrateExceedsLimit",
            "MediaStreams":[{"Type":"Video","Index":0,"Codec":"hevc","VideoRange":"HDR","VideoRangeType":"HDR10"},
            {"Type":"Audio","Index":1,"Codec":"eac3"}]}],"PlaySessionId":"p"}
            """#.utf8)
        let transport = FakeTransport { Fixture.isPlaybackInfo($0) ? (200, data) : (204, Data()) }
        let client = JellyfinClient(
            baseURL: base, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "secret",
            transport: SlowProbeTransport(transport: transport))
        let source = try #require(JSONDecoder().decode(PlaybackInfo.self, from: data).mediaSources.first)
        var opened: [URL] = []
        let model = TouchPlayerModel(
            copy: copy(source), item: BaseItem(id: "i1", name: "Title", serverID: "s", type: "Movie"), client: client,
            start: .resume(nil), prefs: Preferences(defaults: testDefaults(suiteName: "limit-hdr-\(UUID())")!),
            makePlayer: {
                opened.append($0)
                return AVPlayer()
            }, makeMPV: { _ in FakeEngine(answers: true) })
        if why == "carried" {
            let speed = ServerSpeed()
            speed.path = "wifi"
            model.serverSpeed = speed
            speed.start(["s": client])
            #expect(await !speed.rates(for: ["s": client], waitingUntil: .now + .seconds(5)).isEmpty)
            speed.carried(60_000_000, from: "s", client)
        } else if why != "neither" {
            model.inherit(quality: .original, timer: nil)
        }
        if why == "over AirPlay" { await model.setAirPlayVideo(true) }
        await model.start()
        if why == "neither" {
            #expect(model.question != nil && opened.isEmpty)
        } else {
            #expect(model.engineKind == .avPlayer && model.method == .directStream && model.question == nil)
            #expect(opened.first?.query()?.contains("VideoBitrate") == false && model.checkedQuality == .original)
        }
        await model.stop()
    }

    /// A line slower than the limit in Settings: the stream is as light and says so in whichever player opens it.
    @Test func aLighterStreamSaysSoInWhicheverPlayerOpensIt() async throws {
        @Sendable nonisolated func answer(opens: Bool) -> Data {
            let stream = opens ? #""TranscodingUrl":"/Videos/m1/master.m3u8?TranscodeReasons=ContainerBitrateExceedsLimit","# : ""
            return Data(#"""
                {"MediaSources":[{"Id":"m1","Container":"mkv","Bitrate":7900000,"SupportsDirectPlay":false,\#(stream)
                "MediaStreams":[{"Type":"Video","Index":0,"Codec":"h264"},{"Type":"Audio","Index":1,"Codec":"aac"}]}],"PlaySessionId":"p"}
                """#.utf8)
        }
        let transport = FakeTransport { request in
            guard request.url?.path.hasSuffix("/PlaybackInfo") == true else { return (204, Data()) }
            return (200, answer(opens: String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains("Embed")))
        }
        let client = JellyfinClient(baseURL: base, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "secret", transport: transport)
        let source = try #require(JSONDecoder().decode(PlaybackInfo.self, from: answer(opens: true)).mediaSources.first)
        let defaults = testDefaults(suiteName: "either-\(UUID())")!
        defaults.set(6_000_000, forKey: Preferences.Key.maxBitrate.rawValue)
        let model = TouchPlayerModel(copy: copy(source), item: BaseItem(id: "i1", name: "Title", serverID: "s", type: "Movie"),
            client: client, start: .resume(nil), prefs: Preferences(defaults: defaults),
            makePlayer: { _ in AVPlayer() }, makeMPV: { _ in FakeEngine(answers: true) })
        model.automaticBitrateLimit = 4_000_000
        await model.start()
        #expect(model.engineKind == .mpv && model.method == .transcode)
        #expect(model.notice == TouchPlayerModel.lowered && model.checkedQuality == .limit(4_000_000))
        await model.stop()
    }

    /// A limit in Settings caps only a conversion: a file played as it is is Original in the menu, as on the Mac.
    @Test func aFileUnderTheLimitIsOriginalInTheMenu() async throws {
        let fixture = Data(#"""
            {"MediaSources":[{"Id":"m1","Container":"mp4","Bitrate":3000000,"SupportsDirectPlay":true,
            "MediaStreams":[{"Type":"Video","Index":0,"Codec":"h264"},{"Type":"Audio","Index":1,"Codec":"aac"}]}],"PlaySessionId":"p"}
            """#.utf8)
        let transport = FakeTransport { $0.url?.path.hasSuffix("/PlaybackInfo") == true ? (200, fixture) : (204, Data()) }
        let client = JellyfinClient(baseURL: base, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "secret", transport: transport)
        let source = try #require(JSONDecoder().decode(PlaybackInfo.self, from: fixture).mediaSources.first)
        let defaults = testDefaults(suiteName: "under-\(UUID())")!
        defaults.set(4_000_000, forKey: Preferences.Key.maxBitrate.rawValue)
        let model = TouchPlayerModel(copy: copy(source), item: BaseItem(id: "i1", name: "Title", serverID: "s", type: "Movie"),
            client: client, start: .resume(nil), prefs: Preferences(defaults: defaults), makePlayer: { _ in AVPlayer() }, makeMPV: nil)
        await model.start()
        #expect(model.method == .directPlay && model.quality == .limit(4_000_000) && model.checkedQuality == .original)
        await model.stop()
    }

    @Test func bitrateLimitTakesPrecedenceOverCodecReasons() throws {
        let source = try source("dts")
        var av = try #require(PlaybackDecision.decide(source, itemID: "i1", baseURL: base, token: "secret"))
        av.reasons.append("ContainerBitrateExceedsLimit")
        #expect(PlayerPolicy.bitrateLimited(av))
        #expect(TouchEngineChoice.mpvReason(av, copy: copy(source), subtitle: nil, audio: source.mediaStreams.last,
            limited: false) == nil)
    }

    @Test func missingStandardStreamFallsBackToCompatibilityPlayer() async throws {
        let unavailable = Data(#"{"MediaSources":[],"PlaySessionId":"av"}"#.utf8)
        let direct = Data(#"{"MediaSources":[{"Id":"m1","Container":"mkv","SupportsDirectPlay":true}],"PlaySessionId":"mpv"}"#.utf8)
        let transport = FakeTransport { request in
            guard request.url?.path.hasSuffix("/PlaybackInfo") == true else { return (204, Data()) }
            let payload = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let profile = payload?["DeviceProfile"] as? [String: Any]
            let profiles = profile?["DirectPlayProfiles"] as? [[String: Any]]
            return (200, profiles?.first?["Container"] == nil ? direct : unavailable)
        }
        let client = JellyfinClient(baseURL: base, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"),
            token: "secret", transport: transport)
        let prefs = Preferences(defaults: testDefaults(suiteName: "stream-engine-\(UUID())")!)
        let engine = FakeEngine(answers: true)
        let model = TouchPlayerModel(copy: copy(try source("dts")), item: BaseItem(id: "i1", name: "Title", serverID: "s", type: "Movie"),
            client: client, start: .resume(nil), prefs: prefs, makeMPV: { _ in engine })
        await model.start()
        #expect(model.engine === engine && model.engineReason == "Plays the original file")
        await model.stop()
    }

    /// A server that may not convert has only the file, and it plays in mpv: whatever the connection tested at, over a
    /// limit in Settings, which is for conversions, over the two together, and once AVPlayer couldn't open it. A limit
    /// picked here can't be kept there, nor cellular's, and HDR isn't opened in mpv unasked: those say so. A `roomy`
    /// limit is over what the film weighs, and has no say, nor has a line that was fast before the launch. `elsewhere`:
    /// the film is on another server too, which may make it lighter for a slow line. That one takes over, as from any
    /// server that can't play it.
    @Test(
        arguments: [
            "reading", "fast before", "settings", "settings and reading", "roomy settings and reading",
            "AVPlayer failed", "picked", "cellular", "roomy cellular and reading", "HDR",
        ], [false, true])
    func aServerThatMayNotConvertPlaysTheFile(under: String, elsewhere: Bool) async throws {
        let (mp4, bitrate) = (under == "AVPlayer failed", 15_000_000)
        let limit = under.hasPrefix("roomy") ? 20_000_000 : 8_000_000
        let (container, range) = (mp4 ? "mp4" : "mkv", under == "HDR" ? "HDR" : "SDR")
        @Sendable nonisolated func answer(plays: Bool) -> Data {
            Data(
                #"""
                {"MediaSources":[{"Id":"m1","Container":"\#(container)","Bitrate":\#(bitrate),"SupportsDirectPlay":\#(plays),
                "SupportsTranscoding":false,"MediaStreams":[{"Type":"Video","Index":0,"Codec":"hevc","VideoRange":"\#(range)"},
                {"Type":"Audio","Index":1,"Codec":"aac"}]}],"PlaySessionId":"p"}
                """#.utf8)
        }
        let transport = FakeTransport { request in
            guard Fixture.isPlaybackInfo(request) else { return (204, Data()) }
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let direct = (body?["DeviceProfile"] as? [String: Any])?["DirectPlayProfiles"] as? [[String: Any]]
            // mpv's profile names no container.
            let opens = mp4 || direct?.first?["Container"] == nil
            let fits = Fixture.limit(asked: request).map { $0 >= bitrate } != false
            return (200, answer(plays: opens && fits && body?["EnableDirectPlay"] as? Bool != false))
        }
        func client(reads bytes: Int = 4_000) -> JellyfinClient {
            JellyfinClient(
                baseURL: base, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "secret",
                transport: SlowProbeTransport(transport: transport, bytes: bytes))
        }
        let info = try JSONDecoder().decode(PlaybackInfo.self, from: answer(plays: false))
        let source = try #require(info.mediaSources.first)
        let defaults = testDefaults(suiteName: "only-the-file-\(UUID())")!
        let prefs = Preferences(defaults: defaults)
        if under.contains("settings") { defaults.set(limit, forKey: Preferences.Key.maxBitrate.rawValue) }
        if under.contains("cellular") { defaults.set(limit, forKey: Preferences.Key.cellularMaxBitrate.rawValue) }
        let engine = FakeEngine(answers: true)
        // The line has room for the film and more, which the speed test missed.
        engine.observedBitrate = 40_000_000
        let model = TouchPlayerModel(
            copy: copy(source), item: BaseItem(id: "i1", name: "Title", serverID: "s", type: "Movie"), client: client(),
            start: .resume(nil), prefs: prefs, makePlayer: { _ in HeldOpeningPlayer() }, makeMPV: { _ in engine })
        if under == "fast before" {
            let last = ServerSpeed(prefs: prefs)
            last.path = "wifi"
            last.start(["s": client(reads: 2_000_000)])
            #expect(await !last.rates(for: ["s": client()], waitingUntil: .now + .seconds(30)).isEmpty)
        }
        let speed = ServerSpeed(prefs: prefs)
        speed.path = "wifi"
        model.serverSpeed = speed
        if under.hasSuffix("and reading") { model.automaticBitrateLimit = 4_000_000 }
        if under == "picked" { model.inherit(quality: .limit(limit), timer: nil) }
        model.useQuality(onCellular: under.contains("cellular"))
        let other = PlayableCopy(serverID: "t", serverName: "York", itemID: "i2", source: source)
        if elsewhere { model.alternatives = [other] }
        var handed: [PlayableCopy] = []
        model.fallback = { copy, _, _, _ in handed.append(copy) }
        await model.start()
        if mp4 {
            try #require(model.avPlayer != nil)
            model.streamFailed()
            await waitUntil { model.engineKind == .mpv || model.error != nil || !handed.isEmpty }
        }
        #expect(handed == (elsewhere ? [other] : []))
        switch under {
        case _ where elsewhere: #expect(engine.started == nil && model.error == nil)
        case "picked", "HDR": #expect(model.error == "This title can’t play on this device." && model.engine == nil)
        case "cellular": #expect(model.error?.hasPrefix("Home can’t lower this title’s quality to your limit.") == true)
        default:
            #expect(model.engineKind == .mpv && model.method == .directPlay && model.error == nil)
            // What plays is the original: nothing was lowered, and it isn't offered back.
            for _ in 0..<5 { model.noteRate() }
            #expect(model.checkedQuality == .original && model.notice == nil && model.keepUp == nil)
        }
        await model.stop()
    }

    /// An HDR film in AV1: on a chip that decodes it the server copies it, and it plays with its HDR and nothing asked.
    /// Where AVPlayer can't open it after all, or lands and nothing comes, and on a chip without AV1, the file is
    /// offered in mpv, as it was on both before AV1 was copied. So is Dolby Vision with nothing beneath it, which no
    /// server copies right.
    @Test(arguments: [("HDR10", false), ("HDR10", true), ("DOVI", false)])
    func av1IsCopiedForAChipThatDecodesIt(rangeType: String, neverComes: Bool) async throws {
        let (transport, copy) = Fixture.av1Server(rangeType: rangeType)
        let client = JellyfinClient(
            baseURL: base, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "secret",
            transport: transport)
        let engine = FakeEngine(answers: true)
        let model = TouchPlayerModel(
            copy: copy, item: BaseItem(id: "i1", name: "Title", serverID: "s2", type: "Movie"), client: client,
            start: .resume(nil), prefs: Preferences(defaults: testDefaults(suiteName: "av1-\(UUID())")!),
            sleep: {
                if $0 != KeepUpOffer.stallLimit, $0 != PlayerSessionRules.retryInterval {
                    try await Task.sleep(for: .seconds(3_600))
                }
            },
            makePlayer: { _ in neverComes ? WaitingPlayer() : HeldOpeningPlayer() }, makeMPV: { _ in engine })
        await model.start()
        if VTCapabilities.av1, rangeType == "HDR10" {
            if !neverComes {
                #expect(model.engineKind == .avPlayer && model.method == .directStream && model.question == nil)
                model.streamFailed()
            }
            await waitUntil { model.question != nil || model.error != nil }
        }
        #expect(model.question == "HDR may not look right on this iPhone. Play Anyway?" && model.error == nil)
        await model.acceptSDR()
        #expect(model.engineKind == .mpv && model.method == .directPlay && engine.started != nil)
        await model.stop()
    }

    /// An account that may have the sound converted and the file repackaged, but not the picture converted. Asked for
    /// something lighter, Jellyfin 10.11 and 12.4 send the same picture, as a plain stream nobody can jump in or, under
    /// the server's own limit, as a playlist (tried on both, 2026-12-25). It was called lighter. The film plays as the
    /// file it is. `settings`: a limit there, with the speed test's cap under it. `elsewhere`: another server has the
    /// film too, and takes over, as from a server that may convert nothing.
    @Test(arguments: [(false, false, false), (true, false, false), (false, true, false), (false, true, true)])
    func anAccountThatMayNotConvertThePictureGetsTheFile(limited: Bool, settings: Bool, elsewhere: Bool) async throws {
        @Sendable nonisolated func answer(plays: Bool, stream: String) -> Data {
            Data(
                #"""
                {"MediaSources":[{"Id":"m1","Container":"mkv","Bitrate":7900000,"SupportsDirectPlay":\#(plays),
                "SupportsTranscoding":false,"TranscodingUrl":"/videos/m1/\#(stream)",
                "MediaStreams":[{"Type":"Video","Index":0,"Codec":"h264"}]}],"PlaySessionId":"p"}
                """#.utf8)
        }
        let transport = FakeTransport { request in
            guard Fixture.isPlaybackInfo(request) else { return (204, Data()) }
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
            let direct = (body?["DeviceProfile"] as? [String: Any])?["DirectPlayProfiles"] as? [[String: Any]]
            let converting = body?["EnableDirectPlay"] as? Bool == false
            let heavy = limited || Fixture.limit(asked: request).map { $0 < 7_900_000 } == true
            let why = heavy ? "ContainerBitrateExceedsLimit" : "ContainerNotSupported"
            // mpv's profile names no container.
            return (200, answer(plays: !converting && !heavy && direct?.first?["Container"] == nil,
                stream: (converting ? "stream" : "master.m3u8") + "?TranscodeReasons=" + why))
        }
        let client = JellyfinClient(
            baseURL: base, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "secret",
            transport: SlowProbeTransport(transport: transport))
        let info = try JSONDecoder().decode(PlaybackInfo.self, from: answer(plays: false, stream: "master.m3u8"))
        let source = try #require(info.mediaSources.first)
        let defaults = testDefaults(suiteName: "same-picture-\(UUID())")!
        if settings { defaults.set(6_000_000, forKey: Preferences.Key.maxBitrate.rawValue) }
        var media: MPVMedia?
        let model = TouchPlayerModel(
            copy: copy(source), item: BaseItem(id: "i1", name: "Title", serverID: "s", type: "Movie"), client: client,
            start: .resume(nil), prefs: Preferences(defaults: defaults), makePlayer: { _ in AVPlayer() },
            makeMPV: {
                media = $0
                return FakeEngine(answers: true)
            })
        let speed = ServerSpeed()
        speed.path = "wifi"
        model.serverSpeed = speed
        if settings { model.automaticBitrateLimit = 4_000_000 }
        let other = PlayableCopy(serverID: "t", serverName: "York", itemID: "i2", source: source)
        if elsewhere { model.alternatives = [other] }
        var handed: [PlayableCopy] = []
        model.fallback = { copy, _, _, _ in handed.append(copy) }
        await model.start()
        #expect(handed == (elsewhere ? [other] : []) && model.notice == nil && model.error == nil)
        if !elsewhere {
            #expect(model.engineKind == .mpv && model.method == .directPlay && model.checkedQuality == .original)
            #expect(media?.url.path() == "/Videos/i1/stream" && media?.url.query()?.contains("TranscodeReasons") == false)
        }
        await model.stop()
    }

    @Test(arguments: [false, true])
    func sleepAndVolumeReachTheEngineBeforeALateLanding(useMPV: Bool) async throws {
        let direct = Fixture.data("playbackinfo-direct.json")
        let unavailable = Data(#"{"MediaSources":[],"PlaySessionId":"av"}"#.utf8)
        let transport = FakeTransport { request in
            guard request.url?.path.hasSuffix("/PlaybackInfo") == true else { return (204, Data()) }
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let profile = body?["DeviceProfile"] as? [String: Any]
            let profiles = profile?["DirectPlayProfiles"] as? [[String: Any]]
            return (200, useMPV && profiles?.first?["Container"] != nil ? unavailable : direct)
        }
        let client = JellyfinClient(baseURL: base, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"),
            token: "secret", transport: transport)
        let engine = FakeEngine(answers: true)
        engine.holdsLanding = true
        let av = HeldOpeningPlayer()
        let prefs = Preferences(defaults: testDefaults(suiteName: "landing-\(UUID())")!)
        let item = BaseItem(id: "i1", name: "Title", serverID: "s", type: "Movie")
        let model = TouchPlayerModel(copy: copy(try source("direct")), item: item,
            client: client, start: .resume(nil), prefs: prefs, sleep: { _ in try await Task.sleep(for: .seconds(3_600)) },
            makePlayer: { _ in av }, makeMPV: { _ in engine })
        let start = Date.now
        model.session.setSleepTimer(.minutes(15), now: start)
        await model.start()
        try #require(useMPV ? model.engine === engine : model.avPlayer === av)
        model.session.checkSleep(now: start + 895)
        model.remote(.setVolume(60), from: "s")
        #expect((useMPV ? engine.volume : av.volume) == 0.3)
        model.session.checkSleep(now: start + 900)

        var landed = false
        model.onNowPlayingChange = { if $0 { landed = true } }
        if useMPV {
            engine.onEvent?(.landed)
        } else {
            let finish = try #require(av.finishOpening)
            finish(true)
        }
        await waitUntil { landed }
        await Task.yield()
        #expect(landed && !model.showsPlaying && av.rate == 0 && engine.playCount == 0)
        #expect((useMPV ? engine.volume : av.volume) == 0.6)
        await model.stop()
    }

    @Test func automaticKeepUpReopensAtTheSamePositionAndCountsEachWaitOnce() async throws {
        let unavailable = Data(#"{"MediaSources":[],"PlaySessionId":"av"}"#.utf8)
        let direct = Data(#"{"MediaSources":[{"Id":"m1","Container":"mkv","SupportsDirectPlay":true,"Bitrate":60000000}],"PlaySessionId":"mpv"}"#.utf8)
        let converted = Data(#"{"MediaSources":[{"Id":"m1","Container":"mkv","TranscodingUrl":"/Videos/i1/master.m3u8?VideoCodec=h264"}],"PlaySessionId":"lower"}"#.utf8)
        let transport = FakeTransport { request in
            guard request.url?.path.hasSuffix("/PlaybackInfo") == true else { return (204, Data()) }
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let profile = body?["DeviceProfile"] as? [String: Any]
            if profile?["MaxStreamingBitrate"] as? Int == 40_000_000 { return (200, converted) }
            let directPlay = profile?["DirectPlayProfiles"] as? [[String: Any]]
            return (200, directPlay?.first?["Container"] == nil ? direct : unavailable)
        }
        let client = JellyfinClient(baseURL: base, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"),
            token: "secret", transport: transport)
        let prefs = Preferences(defaults: testDefaults(suiteName: "auto-keep-up-\(UUID())")!)
        let engine = FakeEngine(answers: true)
        let model = TouchPlayerModel(copy: copy(try source("dts")), item: BaseItem(id: "i1", name: "Title", serverID: "s", type: "Movie"),
            client: client, start: .resume(nil), prefs: prefs, sleep: { _ in try await Task.sleep(for: .seconds(3_600)) },
            makePlayer: { _ in AVPlayer() }, makeMPV: { _ in engine })
        await model.start()
        try #require(model.engine === engine)
        engine.onEvent?(.time(700, duration: 900, buffered: 700))
        engine.onEvent?(.state(.waiting(nil)))
        engine.onEvent?(.state(.waiting(nil)))
        await Task.yield()
        #expect(model.quality == .original)
        engine.onEvent?(.state(.playing))
        engine.onEvent?(.state(.waiting(nil)))
        await waitUntil { model.notice != nil }
        #expect(model.quality == .limit(40_000_000))
        #expect(model.notice == "Lowered quality for a slow connection")
        let opens = transport.requests.filter { $0.url?.path.hasSuffix("/PlaybackInfo") == true }
        #expect(opens.count == 2)
        let body = try #require(opens.last?.httpBody)
        let payload = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(payload["StartTimeTicks"] as? Int64 == 700 * PlaybackClock.tick)
        await model.stop()
    }

    @Test func airPlayUsesNewSessionsAndIgnoresRememberedEngines() async throws {
        let av = Fixture.data("playbackinfo-dts.json")
        let direct = Data(#"{"MediaSources":[{"Id":"m1","Container":"mkv","SupportsDirectPlay":true}],"PlaySessionId":"mpv"}"#.utf8)
        let transport = FakeTransport { request in
            guard request.url?.path.hasSuffix("/PlaybackInfo") == true else { return (204, Data()) }
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let profile = body?["DeviceProfile"] as? [String: Any]
            let directProfiles = profile?["DirectPlayProfiles"] as? [[String: Any]]
            return (200, directProfiles?.first?["Container"] == nil ? direct : av)
        }
        let defaults = testDefaults(suiteName: "stream-engine-\(UUID())")!
        let prefs = Preferences(defaults: defaults)
        let engine = FakeEngine(answers: true)
        var onKeyframe: [Bool] = []
        var item = BaseItem(id: "i1", name: "Title", serverID: "s", type: "Episode")
        item.seriesID = "show"
        let model = TouchPlayerModel(copy: copy(try source("dts")), item: item, client: JellyfinClient(baseURL: base,
            identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "secret", transport: transport),
            start: .resume(600 * PlaybackClock.tick), prefs: prefs, makePlayer: { _ in AVPlayer() }, makeMPV: { media in
                #expect(media.url.query()?.contains("ApiKey=secret") == true)
                onKeyframe.append(media.onKeyframe)
                return engine
            })
        prefs.engineSetting = .avPlayer
        prefs.setEngine(.avPlayer, for: model.syncKey)
        await model.start()
        #expect(model.engine === engine && model.method == .directPlay && engine.startAt == 595)
        #expect(model.offersPictureInPicture(supported: true) && !model.offersPictureInPicture(supported: false))
        #expect(engine.subtitleStyle == .system())
        let custom = SubtitleStyle(size: .small, color: .cyan)
        model.setSubtitleStyle(custom)
        #expect(engine.subtitleStyle == custom)
        model.setSubtitleStyle(nil)
        #expect(engine.subtitleStyle == .system())
        // Before the view has laid the picture out, the lines mpv draws are lifted a quarter.
        #expect(engine.subtitlePosition == 0.25)
        model.setPicture(height: 226, spaceBelow: 324)
        #expect(engine.subtitlePosition == prefs.subtitlePosition)
        // On its side the phone has its controls over the lines, until they go or the picture is on another display.
        model.setPicture(height: 400, spaceBelow: 0)
        #expect(engine.subtitlePosition == 0.25)
        model.setSubtitleClearance(0)
        #expect(engine.subtitlePosition == prefs.subtitlePosition)
        // Picture in Picture starts from one of the controls: its window has none for a line to clear.
        model.setSubtitleClearance(80)
        model.pictureInPicture = true
        #expect(engine.subtitlePosition == prefs.subtitlePosition)
        model.pictureInPicture = false
        #expect(engine.subtitlePosition == 0.25)
        // Held, the timeline raises the scene under the finger, and the app's own lines go back down.
        model.scrubbing = true
        #expect(engine.subtitlePosition == prefs.subtitlePosition)
        model.finishTimelineScrub(at: nil)
        #expect(engine.subtitlePosition == 0.25)
        #expect(prefs.engine(for: model.syncKey) == .avPlayer)
        // Far on the timeline a jump may end some seconds early, at a chapter or close by it may not.
        model.freeze(time: 700, duration: 3_000, buffered: 750, chapters: [(1_200, "Two")], playing: true, stops: false)
        model.finishTimelineScrub(at: 2_000)
        model.finishTimelineScrub(at: 1_200)
        model.finishTimelineScrub(at: 1_210)
        #expect(engine.seeks.suffix(3) == [2_000, 1_200, 1_210] && engine.near == [2_000])
        model.freeze(time: 700, duration: 900, buffered: 750, chapters: [], playing: true, stops: false)
        defaults.set(15, forKey: Preferences.Key.seekStep.rawValue)
        #expect(model.skipInPictureInPicture(by: CMTime(seconds: -30, preferredTimescale: 1)))
        #expect(model.time == 685)
        #expect(model.skipInPictureInPicture(by: CMTime(seconds: 30, preferredTimescale: 1)))
        #expect(model.time == 700)
        #expect(!model.skipInPictureInPicture(by: .invalid))
        await model.setAirPlayVideo(true)
        #expect(model.avPlayer != nil && model.engineReason == "AirPlay video is active.")
        #expect(model.engineKind == .avPlayer)
        #expect(model.offersPictureInPicture(supported: true) && !model.offersPictureInPicture(supported: false))
        #expect(prefs.engine(for: model.syncKey) == .avPlayer)
        await model.setAirPlayVideo(false)
        #expect(model.engine === engine && engine.startAt == 700)
        // Resumed, it may open some seconds back; coming home from the TV it goes on where it was.
        #expect(onKeyframe == [true, false])
        let paths = transport.requests.compactMap { $0.url?.path }
        #expect(paths.filter { $0 == "/Sessions/Playing" }.count == 3)
        #expect(paths.filter { $0 == "/Sessions/Playing/Stopped" }.count == 2)
        await model.stop()
    }

    @Test func pictureInPictureKeepsOriginalHDRInlineInMPV() throws {
        let copy = copy(try source("remux"))
        let item = BaseItem(id: "i1", name: "Title", serverID: "s", type: "Movie")
        let client = JellyfinClient(baseURL: base, identity: ClientIdentity(deviceID: "test", deviceName: "Test"),
            transport: FakeTransport { _ in (204, Data()) })
        let model = TouchPlayerModel(copy: copy, item: item, client: client, start: .resume(nil))
        #expect(copy.isHDR && model.offersPictureInPicture(supported: true))
        model.freezeEngine(.mpv)
        model.freezeMethod(.directPlay)
        #expect(!model.offersPictureInPicture(supported: true))
        model.freezeMethod(.transcode)
        #expect(model.offersPictureInPicture(supported: true))
    }

    /// A resume shows where it resumes before anything opens, and at landing the model says playing as it presses
    /// Play, not a turn later when AVPlayer reports it: the Play glyph flashed in between.
    @Test func landingPlaysBeforeThePlayerSaysSo() async throws {
        let transport = FakeTransport { request in
            request.url?.path.hasSuffix("/PlaybackInfo") == true ? (200, Fixture.data("playbackinfo-direct.json")) : (204, Data())
        }
        let client = JellyfinClient(baseURL: base, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"),
            token: "secret", transport: transport)
        let av = HeldOpeningPlayer()
        let prefs = Preferences(defaults: testDefaults(suiteName: "landing-\(UUID())")!)
        let resume = 600 * PlaybackClock.tick
        let model = TouchPlayerModel(copy: copy(try source("direct")),
            item: BaseItem(id: "i1", name: "Title", serverID: "s", type: "Movie"),
            client: client, start: .resume(resume), prefs: prefs, sleep: { _ in try await Task.sleep(for: .seconds(3_600)) },
            makePlayer: { _ in av }, makeMPV: { _ in FakeEngine(answers: true) })
        let expected = Double(PlaybackClock.startTicks(.resume(resume), rewind: prefs.resumeRewind)) / Double(PlaybackClock.tick)
        #expect(expected > 0 && model.time == expected)
        await model.start()
        try #require(model.avPlayer === av)
        var landed = false
        model.onNowPlayingChange = { if $0 { landed = true; #expect(model.isPlaying) } }
        let finish = try #require(av.finishOpening)
        finish(true)
        await waitUntil { landed }
        #expect(model.isPlaying)
        await model.stop()
    }

    /// The sleep timer paused it; Play pressed outside the app (Picture in Picture's own button, the TV's remote)
    /// plays on as usual.
    @Test func playingAgainFromOutsideEndsTheSleep() async throws {
        let transport = FakeTransport { request in
            request.url?.path.hasSuffix("/PlaybackInfo") == true ? (200, Fixture.data("playbackinfo-direct.json")) : (204, Data())
        }
        let client = JellyfinClient(baseURL: base, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"),
            token: "secret", transport: transport)
        let av = HeldOpeningPlayer()
        let prefs = Preferences(defaults: testDefaults(suiteName: "outside-\(UUID())")!)
        let model = TouchPlayerModel(copy: copy(try source("direct")),
            item: BaseItem(id: "i1", name: "Title", serverID: "s", type: "Movie"),
            client: client, start: .resume(nil), prefs: prefs, sleep: { _ in try await Task.sleep(for: .seconds(3_600)) },
            makePlayer: { _ in av }, makeMPV: { _ in FakeEngine(answers: true) })
        await model.start()
        try #require(model.avPlayer === av)
        var landed = false
        model.onNowPlayingChange = { if $0 { landed = true } }
        let finish = try #require(av.finishOpening)
        finish(true)
        await waitUntil { landed }
        let start = Date.now
        model.session.setSleepTimer(.minutes(15), now: start)
        model.session.checkSleep(now: start + 900)
        #expect(model.session.sleepTimer == nil && !model.isPlaying)
        av.report(.playing)
        await waitUntil { model.isPlaying }
        #expect(model.isPlaying)
        await model.stop()
    }
}

/// Lands at once, as AVPlayer does before anything has come, and waits for good.
private final class WaitingPlayer: AVPlayer {
    override var timeControlStatus: AVPlayer.TimeControlStatus { .waitingToPlayAtSpecifiedRate }
    override func seek(
        to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime,
        completionHandler: @escaping @Sendable (Bool) -> Void
    ) { completionHandler(true) }
}

private final class HeldOpeningPlayer: AVPlayer {
    private nonisolated let opening = Mutex<(@Sendable (Bool) -> Void)?>(nil)
    private nonisolated let playbackRate = Mutex<Float>(0)
    private nonisolated let reported = Mutex<AVPlayer.TimeControlStatus>(.paused)

    override var timeControlStatus: AVPlayer.TimeControlStatus { reported.withLock { $0 } }
    /// The system's own Play or Pause: the status changes without the model asking.
    func report(_ value: AVPlayer.TimeControlStatus) {
        willChangeValue(for: \.timeControlStatus)
        reported.withLock { $0 = value }
        didChangeValue(for: \.timeControlStatus)
    }
    var finishOpening: (@Sendable (Bool) -> Void)? { opening.withLock { $0 } }

    override var rate: Float {
        get { playbackRate.withLock { $0 } }
        set { playbackRate.withLock { $0 = newValue } }
    }
    override func seek(
        to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime, completionHandler: @escaping @Sendable (Bool) -> Void
    ) { opening.withLock { $0 = completionHandler } }
}

/// Returns a small partial sample after a short delay, using the production ServerSpeed measurement.
private struct SlowProbeTransport: BitrateTestTransport {
    let transport: FakeTransport
    var bytes = 4_000

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { try await transport.send(request) }

    func bitrateTestChunks(_ request: URLRequest) -> AsyncThrowingStream<Int, any Error> {
        AsyncThrowingStream { continuation in
            Task {
                try? await Task.sleep(for: .milliseconds(30))
                continuation.yield(bytes)
                continuation.finish()
            }
        }
    }
}
