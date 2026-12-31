import AVFoundation
import Foundation
import KinofinKit
@testable import KinofinModels
import KinofinTestSupport
import Testing

@MainActor @Suite struct PhonePlayerRecoveryTests {
    private func model(hdr: Bool = false, episode: Bool = false, transport: FakeTransport, maxBitrate: Int? = nil) -> TouchPlayerModel {
        var item = BaseItem(id: "movie", name: "The Long Voyage", serverID: "s", type: episode ? "Episode" : "Movie")
        item.runTimeTicks = 3_000 * PlaybackClock.tick
        if episode {
            item.seriesID = "series"; item.parentIndexNumber = 1; item.indexNumber = 1
        }
        let source = MediaSource(id: "src", container: "mp4", supportsDirectPlay: !hdr, mediaStreams: hdr ? [
            MediaStream(type: "Video", index: 0, videoRangeType: "HDR10", width: 3840, height: 2160)
        ] : [])
        let copy = PlayableCopy(serverID: "s", serverName: "Server", itemID: item.id, source: source)
        let client = JellyfinClient(baseURL: URL(string: "https://server.invalid")!, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"),
            token: "t", userID: "u", transport: transport)
        let defaults = testDefaults(suiteName: "recovery-\(UUID())")!
        defaults.set(maxBitrate, forKey: Preferences.Key.maxBitrate.rawValue)
        return TouchPlayerModel(copy: copy, item: item, client: client, start: .resume(600 * PlaybackClock.tick),
            prefs: Preferences(defaults: defaults),
            sleep: { if $0 != PlayerSessionRules.retryInterval { try await Task.sleep(for: .seconds(3_600)) } },
            makePlayer: { _ in AVPlayer() })
    }
    private var converted: Data {
        Data(#"{"MediaSources":[{"Id":"src","Container":"mkv","SupportsDirectPlay":false,"TranscodingUrl":"/Videos/movie/master.m3u8?VideoCodec=h264&TranscodeReasons=VideoCodecNotSupported"}],"PlaySessionId":"ps"}"#.utf8)
    }
    @Test func changingConvertedAudioReopensWithTheExplicitIndex() async throws {
        let transport = FakeTransport { request in
            guard request.url?.path.hasSuffix("PlaybackInfo") == true else { return (204, Data()) }
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let index = body?["AudioStreamIndex"] as? Int ?? -1
            return (200, Data(#"{"MediaSources":[{"Id":"src","Container":"mkv","TranscodingUrl":"/Videos/movie/master.m3u8?AudioStreamIndex=\#(index)&VideoCodec=h264&TranscodeReasons=VideoCodecNotSupported"}],"PlaySessionId":"ps\#(index)"}"#.utf8))
        }
        let source = MediaSource(id: "src", container: "mkv", mediaStreams: [
            MediaStream(type: "Audio", index: 6, language: "por"),
            MediaStream(type: "Audio", index: 9, language: "eng"),
        ])
        let copy = PlayableCopy(serverID: "s", serverName: "Server", itemID: "movie", source: source)
        let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "audio-switch-\(UUID())")))
        prefs.audioLanguage = "por"
        let model = TouchPlayerModel(copy: copy, item: BaseItem(id: "movie", name: "Film", serverID: "s", type: "Movie"),
            client: self.model(transport: transport).artworkClient, start: .resume(nil), prefs: prefs, makePlayer: { _ in AVPlayer() })
        model.requestedTracks.audio = 6
        await model.start()
        #expect(model.audioIndex == 6)
        model.select(audio: 9)
        await waitUntil { model.avPlayer?.currentItem != nil }
        let opens = transport.requests.filter { $0.url?.path.hasSuffix("PlaybackInfo") == true }
        let indices = try opens.map { request in
            let body = try #require(request.httpBody)
            return (try JSONSerialization.jsonObject(with: body) as? [String: Any])?["AudioStreamIndex"] as? Int
        }
        #expect(indices == [6, 9])
        let asset = try #require(model.avPlayer?.currentItem?.asset as? AVURLAsset)
        let query = URLComponents(url: asset.url, resolvingAgainstBaseURL: false)?.queryItems
        #expect(query?.first { $0.name == "AudioStreamIndex" }?.value == "9")
        #expect(model.audioIndex == 9 && prefs.audioLanguage == "eng")
        await model.stop()
    }
    @Test func theAutomaticTranscodeHonorsTheTighterQualityCapAndKeepsTheSelectedCopy() async throws {
        let converted = self.converted
        let transport = FakeTransport { request in
            request.url?.path.hasSuffix("PlaybackInfo") == true ? (200, converted) : (204, Data())
        }
        let model = model(hdr: true, transport: transport, maxBitrate: 4_000_000)
        model.automaticBitrateLimit = 6_000_000
        var fellBack = false
        model.alternatives = [PlayableCopy(serverID: "other", serverName: "Other", itemID: "copy", source: model.copy.source)]
        model.fallback = { _, _, _, _ in fellBack = true }
        await model.start()
        let opens = transport.requests.filter { $0.url?.path.hasSuffix("PlaybackInfo") == true }
        #expect(opens.count == 1)
        let body = try #require(opens.first?.httpBody)
        let payload = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let profile = try #require(payload["DeviceProfile"] as? [String: Any])
        #expect(profile["MaxStreamingBitrate"] as? Int == 4_000_000)
        #expect(!fellBack && model.question == nil && model.avPlayer != nil)
        await model.stop()
    }
    @Test func hdrConversionWaitsForConsentAndCancelCloses() async {
        let data = converted
        let transport = FakeTransport { _ in (200, data) }
        let model = model(hdr: true, transport: transport)
        // Nothing played: a download asked to play from the beginning keeps the place it has.
        var closed = false
        model.closed = { _, _, _ in closed = true }
        await model.start()
        #expect(model.question?.contains("this iPhone") == true && model.avPlayer == nil)
        #expect(!transport.requests.contains { $0.url?.path == "/Sessions/Playing" })
        model.declineSDR()
        #expect(model.ended && model.question == nil)
        await model.stop()
        #expect(!closed)
    }
    @Test func sdrConsentOpensAndAnAlternativeIsUsedBeforeAsking() async {
        let data = converted
        let transport = FakeTransport { request in request.url?.path.hasSuffix("PlaybackInfo") == true ? (200, data) : (204, Data()) }
        let first = model(hdr: true, transport: transport)
        await first.start(); await first.acceptSDR()
        #expect(first.avPlayer != nil && first.question == nil)
        await first.stop()
        let second = model(hdr: true, transport: transport)
        let other = PlayableCopy(serverID: "other", serverName: "Other", itemID: "copy", source: MediaSource(id: "copy", container: "mp4", supportsDirectPlay: true))
        second.alternatives = [other]
        var picked: PlayableCopy?
        second.fallback = { copy, _, _, _ in picked = copy }
        await second.start()
        #expect(picked == other && second.question == nil && second.avPlayer == nil)
        await second.stop()
    }
    /// The server answers, but its streams keep stopping at the same place: three of them, then the reason.
    @Test func aMidwayBreakReopensAtTheSamePositionUntilThreeStreamsHaveBroken() async {
        let transport = FakeTransport { request in
            if request.url?.path.hasSuffix("PlaybackInfo") == true {
                return (200, Data(#"{"MediaSources":[{"Id":"src","Container":"mp4","SupportsDirectPlay":true}],"PlaySessionId":"ps"}"#.utf8))
            }
            return (204, Data())
        }
        let model = model(transport: transport)
        await model.start()
        model.freeze(time: 700, duration: 3_000, buffered: 720, chapters: [], playing: true, stops: false)
        model.session.played = true
        func opens() -> [URLRequest] { transport.requests.filter { $0.url?.path.hasSuffix("PlaybackInfo") == true } }
        for stream in 1...3 {
            model.streamFailed()
            #expect(model.recovering)
            await waitUntil { !model.recovering }
            #expect(opens().count == stream + 1 && model.error == nil)
            let body = opens().last?.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            #expect(body?["StartTimeTicks"] as? Int64 == 700 * PlaybackClock.tick)
        }
        model.streamFailed()
        #expect(model.error?.split(separator: "\n").first == "Lost the connection to Server.")
        await model.stop()
    }
    /// Pause pressed while "Reconnecting" shows was undone by the new stream.
    @Test(arguments: [false, true]) func aPauseDuringARecoveryHolds(pauses: Bool) async throws {
        let transport = FakeTransport { request in
            request.url?.path.hasSuffix("PlaybackInfo") == true
                ? (200, Data(#"{"MediaSources":[{"Id":"src","Container":"mp4","SupportsDirectPlay":true}],"PlaySessionId":"ps"}"#.utf8))
                : (204, Data())
        }
        let model = model(transport: transport)
        await model.start()
        await waitUntil { model.isPlaying }
        model.streamFailed()
        #expect(model.recovering)
        if pauses { model.togglePlayback() }
        func started() -> [URLRequest] { transport.requests.filter { $0.url?.path == "/Sessions/Playing" } }
        await waitUntil { !model.recovering && started().count == 2 }
        let body = started().last?.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        #expect(body?["IsPaused"] as? Bool == pauses)
        await model.stop()
    }
    private var directPlay: FakeTransport {
        let info = #"{"MediaSources":[{"Id":"src","Container":"mp4","SupportsDirectPlay":true}],"PlaySessionId":"ps"}"#
        return FakeTransport { $0.url?.path.hasSuffix("PlaybackInfo") == true ? (200, Data(info.utf8)) : (204, Data()) }
    }
    /// After a call the title plays on when the system says to, unless a person had paused it. AVPlayer pauses itself
    /// before the app is told of the call; a Pause in Picture in Picture's window looks the same, only earlier.
    @Test func aTitleAPersonPausedStaysPausedAfterACall() async throws {
        let model = model(transport: directPlay)
        await model.start()
        await waitUntil { model.isPlaying }
        let player = try #require(model.avPlayer)
        player.pause()
        await waitUntil { !model.isPlaying }
        model.interruptionBegan()
        model.interruptionEnded(shouldResume: true)
        #expect(model.showsPlaying && player.rate == 1, "the call paused it")
        model.interruptionBegan()
        model.pause()
        model.interruptionEnded(shouldResume: true)
        #expect(!model.showsPlaying && player.rate == 0, "Siri was asked to pause it")
        model.togglePlayback()
        model.interruptionBegan()
        #expect(!model.showsPlaying && player.rate == 0)
        model.interruptionEnded(shouldResume: false)
        #expect(!model.showsPlaying, "the system says to leave it")
        model.interruptionBegan()
        model.interruptionEnded(shouldResume: true)
        #expect(!model.showsPlaying, "it was paused when the next call came")
        model.togglePlayback()
        await waitUntil { model.isPlaying && model.intendsToPlay == nil }
        player.pause()
        await waitUntil { !model.isPlaying }
        model.interruptionBegan(now: .now + .seconds(60))
        model.interruptionEnded(shouldResume: true)
        #expect(!model.showsPlaying, "paused in Picture in Picture a minute before the call")
        await model.stop()
    }
    /// The system's media services restart, and every player made before is dead: the title opens where it was in a new
    /// one, and waits for Play, as Apple asks.
    @Test func aNewPlayerWaitsForPlayAfterTheMediaServicesRestart() async throws {
        let transport = directPlay
        let model = model(transport: transport)
        await model.start()
        await waitUntil { model.isPlaying }
        model.freeze(time: 700, duration: 3_000, buffered: 720, chapters: [], playing: true, stops: false)
        let dead = try #require(model.avPlayer)
        model.mediaServicesReset()
        func started() -> [[String: Any]] {
            transport.requests.filter { $0.url?.path == "/Sessions/Playing" }
                .compactMap { $0.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }
        }
        await waitUntil { started().count == 2 }
        #expect(model.avPlayer != nil && model.avPlayer !== dead && !model.showsPlaying && model.error == nil)
        #expect(started().last?["PositionTicks"] as? Int64 == 700 * PlaybackClock.tick)
        #expect(started().last?["IsPaused"] as? Bool == true)
        model.togglePlayback()
        #expect(model.showsPlaying)
        await model.stop()
    }
    @Test func replacementIsPreparingWhileTheOldPlayerReportsItsStop() async throws {
        let opens = Data(#"{"MediaSources":[{"Id":"src","Container":"mp4","SupportsDirectPlay":true}],"PlaySessionId":"ps"}"#.utf8)
        let transport = FakeTransport { $0.url?.path.hasSuffix("/movie/PlaybackInfo") == true ? (200, opens) : (404, Data()) }
        let old = model(transport: transport)
        await old.start()
        let playback = TouchPlayback()
        playback.show(old)
        playback.moveIssue = "The other device didn’t respond"
        let item = BaseItem(id: "next", name: "Next episode", serverID: "s", type: "Episode")
        let merged = MergedItem(id: item.id, copies: [ItemCopy(serverID: "s", item: item)])
        let copy = PlayableCopy(serverID: "s", serverName: "Server", itemID: item.id,
            source: MediaSource(id: "next", container: "mp4", supportsDirectPlay: true))
        let servers = [SignedInServer(id: "s", name: "Server", client: old.artworkClient)]
        var closed = 0
        old.closed = { _, _, _ in
            #expect(playback.player == nil && playback.phase == .preparing(item.name))
            #expect(playback.moveIssue == nil)
            closed += 1
            await Task.yield()
        }
        await playback.play(merged, explicit: copy, start: .resume(0), servers: servers, down: [], display: .init(supportsHDR: false, maxHeight: 1080))
        let new = try #require(playback.player)
        #expect(new.item.id == item.id && playback.phase == .playing(new.id))
        await playback.close()

        // Closed while the last one is still reporting: the next never opens.
        let last = model(transport: transport)
        await last.start()
        playback.show(last)
        last.closed = { _, _, _ in
            #expect(playback.phase == .preparing(item.name))
            closed += 1
            await playback.close()
        }
        await playback.play(merged, explicit: copy, start: .resume(0), servers: servers, down: [], display: .init(supportsHDR: false, maxHeight: 1080))
        #expect(playback.player == nil && playback.phase == .idle && closed == 2)
    }

    @Test(arguments: ["audio", "quality", "subtitle", "audio and subtitle"])
    func decliningSDRRestoresOnlyThePendingChanges(change: String) async throws {
        let direct = Data(#"{"MediaSources":[{"Id":"src","Container":"mp4","SupportsDirectPlay":true}],"PlaySessionId":"hdr"}"#.utf8)
        let converted = self.converted
        let transport = FakeTransport { request in
            guard request.url?.path.hasSuffix("PlaybackInfo") == true else { return (204, Data()) }
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let audio = body?["AudioStreamIndex"] as? Int
            let subtitles = body?["SubtitleStreamIndex"] as? Int
            let cap = body?["MaxStreamingBitrate"] as? Int
            let reopensInSDR = switch change {
            case "audio", "audio and subtitle": audio == 1
            case "quality": cap != 8_000_000
            default: subtitles != 2
            }
            return (200, reopensInSDR ? converted : direct)
        }
        let item = BaseItem(id: "movie", name: "Film", serverID: "s", type: "Movie")
        let source = MediaSource(id: "src", container: "mp4", supportsDirectPlay: true, mediaStreams: [
            MediaStream(type: "Video", index: 0, videoRangeType: "HDR10", width: 3840, height: 2160),
            MediaStream(type: "Audio", index: 0, language: "eng"),
            MediaStream(type: "Audio", index: 1, language: "fra"),
            MediaStream(type: "Subtitle", index: 2, language: "eng")
        ])
        let copy = PlayableCopy(serverID: "s", serverName: "Server", itemID: item.id, source: source)
        let prefs = Preferences(defaults: testDefaults(suiteName: "hdr-cancel-\(UUID())")!)
        prefs.subtitlesOn = true
        prefs.audioLanguage = "eng"
        let model = TouchPlayerModel(copy: copy, item: item, client: self.model(transport: transport).artworkClient,
            start: .resume(nil), prefs: prefs, makePlayer: { _ in AVPlayer() }, makeMPV: nil, deviceIdiom: .pad)
        model.requestedTracks.subtitle = 2
        if change == "quality" { model.inherit(quality: .limit(8_000_000), timer: nil) }
        await model.start()
        let player = try #require(model.avPlayer)
        let quality = model.pickedQuality
        switch change {
        case "audio": model.select(audio: 1)
        case "quality": await model.chooseQuality(.original)
        case "audio and subtitle":
            model.select(audio: 1)
            model.select(subtitle: nil)
        default: model.select(subtitle: nil)
        }
        await waitUntil { model.question != nil }
        #expect(model.question?.contains("this iPad") == true)
        model.declineSDR()
        #expect(model.avPlayer === player && !model.ended && model.question == nil)
        #expect(model.audioIndex == 0 && prefs.audioLanguage == "eng")
        #expect(model.subtitleIndex == 2 && prefs.subtitlesOn)
        #expect(model.pickedQuality == quality)
        await model.stop()
    }

    @Test(arguments: ["closing", "dismissed", "midway"])
    func creditsChooseBetweenSkippingAndUpNext(mode: String) async {
        let model = model(episode: true, transport: FakeTransport { request in
            if request.url?.path.hasSuffix("PlaybackInfo") == true {
                return (200, Data(#"{"MediaSources":[{"Id":"src","Container":"mp4","SupportsDirectPlay":true}],"PlaySessionId":"ps"}"#.utf8))
            }
            return (204, Data())
        })
        await model.start()
        var next = BaseItem(id: "next", name: "Next episode", serverID: "s", type: "Episode")
        next.seriesID = model.item.seriesID; next.parentIndexNumber = 1; next.indexNumber = 2
        model.freezePanels(episodes: [model.item, next], streams: [])
        if mode == "dismissed" { model.session.cancelUpNext() }
        model.freeze(time: mode == "midway" ? 300 : 2_950, duration: 3_000, buffered: 3_000,
            chapters: [], playing: true, stops: false)
        model.session.use([MediaSegment(kind: .outro, start: 300, end: 350), MediaSegment(kind: .outro, start: 2_940, end: 3_000)])
        #expect(model.session.creditsTicks == 2_940 * PlaybackClock.tick)
        model.checkSegments()
        if mode == "closing" {
            #expect(model.upNext?.id == next.id && model.time == 2_950)
            model.session.cancelUpNext()
            #expect(model.upNext == nil && !model.countingDown && model.time == 2_950)
        } else {
            #expect(model.upNext == nil && model.time == (mode == "midway" ? 350 : 2_999))
        }
        await model.stop()
    }

    @Test func reportsThatCannotReachTheServerAreHandedToTheOfflineQueue() async {
        let transport = FakeTransport { request in
            if request.url?.path.hasSuffix("PlaybackInfo") == true {
                return (200, Data(#"{"MediaSources":[{"Id":"src","Container":"mp4","SupportsDirectPlay":true}],"PlaySessionId":"ps"}"#.utf8))
            }
            if request.url?.path.hasPrefix("/Sessions/Playing") == true { return (503, Data()) }
            return (404, Data())
        }
        let model = model(transport: transport)
        var waiting: [StateChange.Kind?] = []
        model.reporter.reported = { waiting.append($0) }
        await model.start(); await model.stop()
        // The Started report is best effort; the Stopped one waits.
        #expect(waiting.count == 1)
        guard case .progress(595_0000000, _, finished: false)? = waiting.first ?? nil else { Issue.record("\(waiting)"); return }
    }
    @Test func aProgressReportCutOffByStopIsNotQueued() async {
        let inner = FakeTransport { request in
            request.url?.path.hasSuffix("PlaybackInfo") == true
                ? (200, Data(#"{"MediaSources":[{"Id":"src","Container":"mp4","SupportsDirectPlay":true}],"PlaySessionId":"ps"}"#.utf8))
                : (204, Data())
        }
        let transport = HangingProgress(inner)
        var item = BaseItem(id: "movie", name: "The Long Voyage", serverID: "s", type: "Movie")
        item.runTimeTicks = 3_000 * PlaybackClock.tick
        let copy = PlayableCopy(serverID: "s", serverName: "Server", itemID: item.id, source: MediaSource(id: "src", container: "mp4"))
        let client = JellyfinClient(baseURL: URL(string: "https://server.invalid")!, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"),
            token: "t", userID: "u", transport: transport)
        // Only the ten-second report clock runs quickly.
        let model = TouchPlayerModel(copy: copy, item: item, client: client, start: .resume(nil),
            prefs: Preferences(defaults: testDefaults(suiteName: "cutoff-\(UUID())")!),
            sleep: { try await Task.sleep(for: $0 == .seconds(10) ? .milliseconds(5) : .seconds(3_600)) }, makePlayer: { _ in AVPlayer() })
        var waiting: [StateChange.Kind?] = []
        model.reporter.reported = { waiting.append($0) }
        await model.start()
        await transport.untilHanging()
        #expect(transport.hanging == 1)
        await model.stop()
        #expect(waiting == [nil], "the Stopped report landed, and nothing else waits")
    }
    @Test func eachVisibleSkipRenewsTheControlsTimer() async {
        let clock = ManualClock()
        let controls = TouchControlsVisibility(sleep: clock.sleep)
        await clock.untilSleeping(1)
        clock.advance(.seconds(2))
        controls.refreshIfShown()
        await clock.untilSleeping(2)
        clock.advance(.seconds(2))
        try? await Task.sleep(for: .milliseconds(10))
        #expect(controls.shown)
        clock.advance(.seconds(1))
        await waitUntil { !controls.shown }
        #expect(!controls.shown)
        controls.refreshIfShown()
        #expect(!controls.shown)
    }

    @Test func aNewNoticeKeepsItsWholeTime() async {
        let clock = ManualClock()
        let model = TouchPlayerModel(copy: PlayableCopy(serverID: "s", serverName: "Server", itemID: "m", source: MediaSource(id: "src", container: "mp4")),
            item: BaseItem(id: "m", name: "M", serverID: "s", type: "Movie"),
            client: JellyfinClient(baseURL: URL(string: "https://server.invalid")!, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"),
                token: "t", userID: "u", transport: FakeTransport { _ in (204, Data()) }),
            start: .resume(nil), sleep: clock.sleep, makePlayer: { _ in AVPlayer() })
        model.showNotice("First", for: .seconds(5))
        await clock.untilSleeping(1)
        clock.advance(.seconds(3))
        model.showNotice("Second", for: .seconds(4))
        await clock.untilSleeping(2)
        clock.advance(.seconds(3))
        try? await Task.sleep(for: .milliseconds(100))
        #expect(model.notice == "Second")
        clock.advance(.seconds(1))
        await waitUntil { model.notice == nil }
        #expect(model.notice == nil)
    }
}

/// Answers through another transport, except progress reports, which hang until their task is cancelled and then
/// fail the way the app's own transport reports a cancelled request.
private final class HangingProgress: HTTPTransport, @unchecked Sendable {
    private let inner: any HTTPTransport
    private let lock = NSLock()
    private var count = 0
    init(_ inner: any HTTPTransport) { self.inner = inner }
    var hanging: Int { lock.withLock { count } }
    func untilHanging() async {
        for _ in 0..<4_000 where hanging == 0 { try? await Task.sleep(for: .milliseconds(5)) }
    }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if request.url?.path == "/Sessions/Playing/Progress" {
            lock.withLock { count += 1 }
            do { try await Task.sleep(for: .seconds(3_600)) } catch { throw JellyfinError.unreachable }
        }
        return try await inner.send(request)
    }
}

/// A clock the test moves: each sleep ends once the clock passes its start plus its length.
final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var now: Duration = .zero
    private var started = 0
    private var sleeps: [UUID: Duration] = [:]
    var date: Date {
        let (seconds, attoseconds) = lock.withLock { now.components }
        return Date(timeIntervalSinceReferenceDate: Double(seconds) + Double(attoseconds) / 1e18)
    }
    func advance(_ by: Duration) { lock.withLock { now += by } }
    func untilSleeping(_ count: Int) async {
        for _ in 0..<4_000 where lock.withLock({ started }) < count { try? await Task.sleep(for: .milliseconds(5)) }
    }
    /// Whether somebody sleeps for so long. Moved before that, the clock would let them start at the new time.
    func sleeps(for length: Duration) -> Bool { lock.withLock { sleeps.values.contains(length) } }
    var sleep: @Sendable (Duration) async throws -> Void {
        { [self] length in
            let id = UUID()
            let end = lock.withLock {
                started += 1
                sleeps[id] = length
                return now + length
            }
            defer { lock.withLock { sleeps[id] = nil } }
            while lock.withLock({ now }) < end { try await Task.sleep(for: .milliseconds(2)) }
        }
    }
}
