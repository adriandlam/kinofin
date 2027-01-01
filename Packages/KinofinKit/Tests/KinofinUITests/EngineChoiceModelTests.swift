import AVFoundation
import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import SwiftUI
import Synchronization
import Testing
import VideoToolbox

@testable import KinofinUI

/// What a server answers when asked with mpv's profile: the MKV as it is.
private let mpvAnswer = Data(#"{"MediaSources":[{"Id":"m1","Container":"mkv","SupportsDirectPlay":true}],"PlaySessionId":"ps2"}"#.utf8)

private func asksForMPV(_ request: URLRequest) -> Bool {
    let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
    let profile = body?["DeviceProfile"] as? [String: Any]
    return profile?["DirectPlayProfiles"] as? [[String: String]] == [["Type": "Video"]]
}

/// What one that may not convert answers for AVPlayer about anything but an MP4: no file, and no stream either.
private let nothingForAVPlayer = Data(
    #"{"MediaSources":[{"Id":"m1","Container":"mkv","SupportsDirectPlay":false}],"PlaySessionId":"ps1"}"#.utf8)

/// mpv's requests get `mpvAnswer`, every other PlaybackInfo the fixture.
private func client(_ fixture: String, pgs: Int = 204) -> (JellyfinClient, FakeTransport) {
    client(answer: Fixture.data(fixture), pgs: pgs)
}

private func client(answer: Data, mpv: Data = mpvAnswer, pgs: Int = 204) -> (JellyfinClient, FakeTransport) {
    let transport = FakeTransport { request in
        guard request.url?.path.hasSuffix("/PlaybackInfo") == true
        else { return (request.url?.pathExtension == "sup" ? pgs : 204, Data()) }
        return (200, asksForMPV(request) ? mpv : answer)
    }
    return (
        JellyfinClient(
            baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T",
            userID: "u1", transport: transport),
        transport
    )
}

private func infoRequests(_ transport: FakeTransport) -> [URLRequest] {
    transport.requests.filter { $0.url?.path.hasSuffix("/PlaybackInfo") == true }
}

private func prefs() throws -> Preferences {
    Preferences(defaults: try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)")))
}

/// The mpv factory, recording what it was made with and the engine it made.
@MainActor private final class Factory {
    var media: [MPVMedia] = []
    var engine: FakeEngine?
    lazy var make: @MainActor (MPVMedia) -> any PlaybackEngine = { [unowned self] in
        media.append($0)
        let engine = FakeEngine()
        self.engine = engine
        return engine
    }
}

private func mkv(subtitle codec: String) -> PlayableCopy {
    let streams = [
        MediaStream(type: "Video", index: 0, codec: "h264", videoRange: "SDR", width: 1920, height: 1080),
        MediaStream(type: "Audio", index: 1, codec: "eac3", language: "eng", channels: 6, isDefault: true),
        MediaStream(type: "Subtitle", index: 2, codec: codec, language: "eng"),
    ]
    var source = MediaSource(id: "m1", container: "mkv", mediaStreams: streams)
    source.runTimeTicks = 100 * 10_000_000
    return PlayableCopy(serverID: "s1", serverName: "home", itemID: "i1", source: source)
}

private let noMedia: @MainActor (URL) -> AVPlayer = { _ in AVPlayer() }

/// ASS subtitles AVPlayer would flatten: asked again with mpv's profile, and mpv plays the file as it is.
@MainActor @Test func assStartsInMPV() async throws {
    let prefs = try prefs()
    prefs.subtitlesOn = true
    let (client, transport) = client("playbackinfo-remux.json")
    let factory = Factory()
    let model = PlayerModel(
        copy: mkv(subtitle: "ass"), client: client, start: .resume(nil), prefs: prefs, makePlayer: noMedia, mpv: factory.make)
    await model.start()
    let asked = infoRequests(transport)
    #expect(asked.count == 2 && !asksForMPV(asked[0]) && asksForMPV(asked[1]))
    #expect(model.engineKind == .mpv && model.mpvReason == "These subtitles keep their own style.")
    let media = try #require(factory.media.first)
    #expect(media.url.path() == "/Videos/i1/stream" && media.url.query()?.contains("ApiKey=T") == true)
    #expect(model.player == nil && factory.engine?.started == 0 && factory.engine?.delays?.subtitle == 0)
    await model.stop()
}

/// mpv reads an MP4 with more room than any other file, and a stream's address doesn't say which it is. The same on the
/// phone (`TouchEngineChoiceTests`).
@MainActor @Test(arguments: [("mkv", false), ("mov,mp4,m4a,3gp,3g2,mj2", true)])
func mpvIsToldWhatIsAnMP4(container: String, mp4: Bool) async throws {
    let source = #"{"Id":"m1","Container":"\#(container)","SupportsDirectPlay":true,"RunTimeTicks":30000000}"#
    let answer = Data(#"{"MediaSources":[\#(source)],"PlaySessionId":"ps1"}"#.utf8)
    let prefs = try prefs()
    prefs.engineSetting = .mpv
    let factory = Factory()
    let model = PlayerModel(
        copy: mkv(subtitle: "subrip"), client: client(answer: answer, mpv: answer).0, start: .resume(nil), prefs: prefs,
        makePlayer: noMedia, mpv: factory.make)
    await model.start()
    #expect(factory.media.map(\.isMP4) == [mp4])
    // And, should the server convert it, gets its segments from the app.
    #expect(factory.media.allSatisfy { $0.segments != nil })
    await model.stop()
}

private let hdr = MediaStream(type: "Video", index: 0, codec: "hevc", videoRange: "HDR", videoRangeType: "DOVI", width: 3840, height: 2160)
private let uhd = PlayableCopy(serverID: "s2", serverName: "edinburgh", itemID: "i1", source: MediaSource(id: "m1", container: "mkv", mediaStreams: [hdr]))

/// Review focus 1: until mpv is known to show HDR here, an HDR title stays on AVPlayer with today's question.
@MainActor @Test func hdrTitleStaysOnAVPlayerWhenMPVCantShowHDR() async throws {
    let (client, transport) = client("playbackinfo-transcode.json")
    let factory = Factory()
    let model = PlayerModel(
        copy: uhd, client: client, start: .resume(nil), makePlayer: noMedia, mpv: factory.make)
    await model.start()
    #expect(model.question == "edinburgh has to re-encode this video in SDR for this Mac. Play in SDR?")
    #expect(model.engineKind == .avPlayer && factory.media.isEmpty && infoRequests(transport).count == 1)
}

/// Without KinofinMPV in the build the player is today's.
@MainActor @Test func noMPVInTheBuildIsTodaysPlayer() async throws {
    let prefs = try prefs()
    prefs.subtitlesOn = true
    let (client, transport) = client("playbackinfo-remux.json")
    let model = PlayerModel(copy: mkv(subtitle: "ass"), client: client, start: .resume(nil), prefs: prefs, makePlayer: noMedia, mpv: nil)
    await model.start()
    #expect(infoRequests(transport).count == 1 && model.engineKind == .avPlayer && model.player != nil)
    #expect(!model.mpvAvailable)
    await model.stop()
}

/// Settings' Player on mpv: mpv's profile is the only ask, and there is no reason to give.
@MainActor @Test func settingMPVAsksMPVFirst() async throws {
    let prefs = try prefs()
    prefs.engineSetting = .mpv
    let (client, transport) = client("playbackinfo-remux.json")
    let factory = Factory()
    let model = PlayerModel(copy: mkv(subtitle: "subrip"), client: client, start: .resume(nil), prefs: prefs, makePlayer: noMedia, mpv: factory.make)
    await model.start()
    let asked = infoRequests(transport)
    #expect(asked.count == 1 && asksForMPV(asked[0]))
    #expect(model.engineKind == .mpv && model.mpvReason == nil && factory.media.count == 1)
    await model.stop()
}

/// A show switched to AVPlayer stays there, whatever would pick mpv.
@MainActor @Test func aShowSwitchedToAVPlayerStaysThere() async throws {
    let prefs = try prefs()
    prefs.subtitlesOn = true
    prefs.setEngine(.avPlayer, for: SubtitleSync.key(serverID: "s1", seriesID: nil, itemID: "i1"))
    let (client, transport) = client("playbackinfo-remux.json")
    let factory = Factory()
    let model = PlayerModel(copy: mkv(subtitle: "ass"), client: client, start: .resume(nil), prefs: prefs, makePlayer: noMedia, mpv: factory.make)
    await model.start()
    #expect(infoRequests(transport).count == 1 && model.engineKind == .avPlayer && factory.media.isEmpty)
    await model.stop()
}

/// mpv draws PGS itself: nothing is fetched to draw over it, and turning it on goes to mpv.
@MainActor @Test func pgsIsMPVsToDraw() async throws {
    let prefs = try prefs()
    prefs.subtitlesOn = true
    prefs.engineSetting = .mpv
    let (client, transport) = client("playbackinfo-remux.json")
    let factory = Factory()
    let model = PlayerModel(
        copy: mkv(subtitle: "pgssub"), client: client, start: .resume(nil), prefs: prefs, sleep: { if $0 > .seconds(1) { try await Task.sleep(for: .seconds(3600)) } },
        makePlayer: noMedia, mpv: factory.make)
    await model.start()
    #expect(model.subtitleIndex == 2)
    model.select(subtitle: nil)
    model.select(subtitle: 2)
    await waitUntil { factory.engine?.selected != nil }
    #expect(factory.engine?.selected?.subtitle == 2)
    #expect(!transport.requests.contains { $0.url?.path.contains("/Subtitles/") == true } && model.extras.pgs.isEmpty)
    await model.stop()
}

/// Under AVPlayer the app draws a picture track itself. One the server can't hand over went off without a word: it says
/// so, as a text track does.
@MainActor @Test func aPictureTrackTheServerHasntGotSaysSo() async throws {
    let (client, _) = client("playbackinfo-remux.json", pgs: 404)
    let model = PlayerModel(
        copy: mkv(subtitle: "pgssub"), client: client, start: .resume(nil), prefs: try prefs(), sleep: settles,
        makePlayer: noMedia)
    await model.start()
    try #require(model.engineKind == .avPlayer && model.streams.contains { $0.index == 3 && $0.codec == "PGSSUB" })
    model.select(subtitle: 3)
    #expect(model.subtitleIndex == 3 && model.notice == nil)
    await waitUntil { model.subtitleIndex == nil }
    #expect(model.notice == SubtitleTrackMatch.unavailable)
    await model.stop()
}

/// Drawn by the app, a picture track asks the server for nothing: picked while another quality loads, it stays picked
/// as that takes over. So it does with yet another quality asked for meanwhile (`again`).
@MainActor @Test(arguments: [false, true]) func aPictureTrackPickedWhileAQualityLoadsStays(again: Bool) async throws {
    let transport = GatedTransport(client("playbackinfo-remux.json").1)
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!,
        identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T", userID: "u1", transport: transport)
    var opens: (() -> Void)?
    let model = PlayerModel(
        copy: mkv(subtitle: "pgssub"), client: client, start: .resume(nil), prefs: try prefs(), sleep: settles,
        makePlayer: { _ in
            opens?()
            opens = nil
            return AVPlayer()
        })
    await model.start()
    try #require(model.engineKind == .avPlayer && model.subtitleIndex == nil)
    for (track, limit) in [(3, 8_000_000), (nil, 6_000_000)] {
        var later: Task<Void, Never>?
        opens = {
            model.select(subtitle: track)
            guard again else { return }
            transport.hold(Fixture.isPlaybackInfo)
            later = Task.immediate { await model.choose(.limit(4_000_000)) }
        }
        await model.choose(.limit(limit))
        #expect(opens == nil && model.limit == limit && model.subtitleIndex == track)
        transport.open()
        await later?.value
        #expect(model.limit == (again ? 4_000_000 : limit) && model.subtitleIndex == track)
    }
    await model.stop()
}

/// A text track picked in mpv is loaded as its own file; one that is nowhere is unticked and says so, with no new
/// stream.
@MainActor @Test func aTextSubtitleIsLoadedAsAFileInMPV() async throws {
    let prefs = try prefs()
    prefs.engineSetting = .mpv
    let (client, transport) = client("playbackinfo-remux.json")
    let factory = Factory()
    let model = PlayerModel(
        copy: mkv(subtitle: "ass"), client: client, start: .resume(nil), prefs: prefs,
        sleep: { if $0 > .seconds(1) { try await Task.sleep(for: .seconds(3600)) } }, makePlayer: noMedia, mpv: factory.make)
    await model.start()
    let engine = try #require(factory.engine), asked = infoRequests(transport).count
    let track = try #require(model.streams.first { $0.type == "Subtitle" && PlaybackDecision.textFormat($0) != nil })
    model.select(subtitle: nil)
    model.select(subtitle: track.index)
    await waitUntil { engine.selected?.subtitle == track.index }
    #expect(engine.addedSubtitles[track.index]?.path.contains("/Subtitles/\(track.index)/0/Stream.") == true)
    model.select(subtitle: nil)
    await waitUntil { engine.selected.map { $0.subtitle == nil } == true }
    engine.missesSubtitles = true
    model.select(subtitle: track.index)
    await waitUntil { model.notice == SubtitleTrackMatch.unavailable }
    #expect(model.subtitleIndex == nil && infoRequests(transport).count == asked && factory.media.count == 1)
    await model.stop()
}

/// The engine's events move the model as AVPlayer's do.
@MainActor @Test func mpvEventsDriveTheModel() async throws {
    let prefs = try prefs()
    prefs.engineSetting = .mpv
    let (client, transport) = client("playbackinfo-remux.json")
    let factory = Factory()
    let model = PlayerModel(
        copy: mkv(subtitle: "subrip"), client: client, start: .resume(nil), prefs: prefs,
        sleep: { _ in try await Task.sleep(for: .seconds(3600)) }, makePlayer: noMedia, mpv: factory.make)
    await model.start()
    let engine = try #require(factory.engine)
    engine.send(.landed)
    await waitUntil { engine.played }
    #expect(engine.played)
    engine.send(.time(12, duration: 100, buffered: 30))
    #expect(model.time == 12 && model.duration == 100 && model.buffered == 30)
    // At the runtime's end, so not a stream that stopped short.
    engine.send(.time(99.5, duration: 100, buffered: 100))
    engine.send(.ended)
    #expect(model.ended)
    await model.stop()
    #expect(engine.closed)
    #expect(transport.requests.filter { $0.url?.path == "/Sessions/Playing/Stopped" }.count == 1)
}

/// mpv opens a file on its own track picks: the person's reach it before it plays, subtitles off included.
@MainActor @Test func mpvOpensOnThePersonsTracks() async throws {
    for on in [true, false] {
        let prefs = try prefs()
        prefs.subtitlesOn = on
        prefs.engineSetting = .mpv
        let (client, _) = client("playbackinfo-remux.json")
        let factory = Factory()
        let model = PlayerModel(
            copy: mkv(subtitle: "ass"), client: client, start: .resume(nil), prefs: prefs,
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) }, makePlayer: noMedia, mpv: factory.make)
        await model.start()
        let engine = try #require(factory.engine)
        #expect(engine.selected == nil)
        engine.send(.landed)
        await waitUntil { engine.played }
        #expect(engine.selected?.audio == 1 && engine.selected?.subtitle == (on ? 2 : nil))
        await model.stop()
    }
}

/// The log says which engine plays.
@Test func summaryNamesMPV() throws {
    let source = MediaSource(id: "m1", container: "mkv", supportsDirectPlay: true)
    let decision = try #require(
        PlaybackDecision.decide(source, itemID: "i1", baseURL: URL(string: "https://jellyfin.example.com")!, token: "T", mpv: true))
    #expect(PlayerModel.summary(decision, source: source, server: "s1", engine: .mpv).hasPrefix("Play on s1 with mpv: directPlay"))
}

private func lastAsked(_ transport: FakeTransport) throws -> [String: Any] {
    let info = try #require(infoRequests(transport).last)
    return try #require(try JSONSerialization.jsonObject(with: info.httpBody ?? Data()) as? [String: Any])
}

private func stoppedTicks(_ transport: FakeTransport) -> [Int] {
    transport.requests.filter { $0.url?.path == "/Sessions/Playing/Stopped" }.compactMap {
        ((try? JSONSerialization.jsonObject(with: $0.httpBody ?? Data())) as? [String: Any])?["PositionTicks"] as? Int
    }
}

/// Only the track settle is short; everything else waits for the test to end.
private let settles: @Sendable (Duration) async throws -> Void = { wait in
    try await Task.sleep(for: wait == PlayerModel.trackSettle ? .milliseconds(30) : .seconds(3600))
}

/// Review focus 2: Play with AVPlayer from mpv picks up where mpv was, the old session ends there once, mpv is let go,
/// and the show remembers the choice.
@MainActor @Test func switchingEngineResumesWhereItWas() async throws {
    let prefs = try prefs()
    prefs.engineSetting = .mpv
    let (client, transport) = client("playbackinfo-remux.json")
    let factory = Factory()
    let model = PlayerModel(
        copy: mkv(subtitle: "subrip"), client: client, start: .resume(nil), prefs: prefs, sleep: settles, makePlayer: noMedia,
        mpv: factory.make)
    await model.start()
    let engine = try #require(factory.engine)
    engine.send(.landed)
    await waitUntil { engine.played }
    engine.send(.time(600, duration: 3000, buffered: 650))
    await model.switchEngine()
    let asked = try lastAsked(transport)
    #expect(asked["StartTimeTicks"] as? Int == 6_000_000_000)
    let profile = asked["DeviceProfile"] as? [String: Any]
    #expect((profile?["DirectPlayProfiles"] as? [[String: Any]])?.first?["Container"] as? String == "mp4,m4v,mov")
    #expect(stoppedTicks(transport) == [6_000_000_000])
    #expect(engine.closed && model.engineKind == .avPlayer && model.player != nil && model.question == nil)
    #expect(prefs.engine(for: "s1/i1") == .avPlayer && factory.media.count == 1)
    await model.stop()
}

/// AVPlayer can't open the stream: mpv opens the title from the same place, and why is said. What mpv can't open either
/// ends in words at once: nothing played to reconnect to.
@MainActor @Test func mpvTakesOverWhenAVPlayerCantOpenTheTitle() async throws {
    let (client, transport) = client("playbackinfo-remux.json")
    let factory = Factory()
    let model = PlayerModel(
        copy: mkv(subtitle: "subrip"), client: client, start: .exact(600 * PlaybackClock.tick), prefs: try prefs(), sleep: settles,
        makePlayer: noMedia, mpv: factory.make)
    await model.start()
    try #require(model.engineKind == .avPlayer && model.player != nil)
    model.streamFailed()
    #expect(model.error == nil)
    await waitUntil { factory.engine?.started != nil }
    #expect(model.engineKind == .mpv && model.mpvReason == "AVPlayer couldn’t open this title.")
    #expect(factory.engine?.started == 600 && infoRequests(transport).last.map(asksForMPV) == true)
    factory.engine?.send(.failed)
    #expect(model.error == "home couldn’t send this video." && model.notice == nil)
    #expect(model.engineKind == .mpv && model.player == nil)
    await model.stop()
}

/// A server that may not convert has nothing for AVPlayer but an MP4, and every other film closed with these words,
/// though mpv plays the file. What mpv can't play either still ends in them.
@MainActor @Test(arguments: [true, false]) func mpvPlaysTheFileOfAServerThatMayNotConvert(plays: Bool) async throws {
    let (client, transport) = client(answer: nothingForAVPlayer, mpv: plays ? mpvAnswer : nothingForAVPlayer)
    let factory = Factory()
    let model = PlayerModel(
        copy: mkv(subtitle: "subrip"), client: client, start: .exact(600 * PlaybackClock.tick), prefs: try prefs(),
        makePlayer: noMedia, mpv: factory.make)
    await model.start()
    #expect(infoRequests(transport).map(asksForMPV) == [false, true])
    #expect(model.error == (plays ? nil : "This title can’t be played on this Mac."))
    #expect(model.engineKind == (plays ? .mpv : .avPlayer))
    #expect(model.mpvReason == (plays ? "AVPlayer couldn’t open this title." : nil))
    #expect(factory.media.first?.url.path() == (plays ? "/Videos/i1/stream" : nil))
    #expect(factory.engine?.started == (plays ? 600 : nil))
    await model.stop()
}

/// An MP4 AVPlayer plays there, until it needs a stream: for subtitles the server would draw into the picture, or once
/// its connection broke with some on. mpv plays on from the same place.
@MainActor @Test(arguments: [false, true]) func mpvPlaysOnWhereNothingIsConverted(breaks: Bool) async throws {
    let needsStream = Mutex(false)
    let mp4 = Data(
        #"{"MediaSources":[{"Id":"m1","Container":"mp4","SupportsDirectPlay":true}],"PlaySessionId":"ps1"}"#.utf8)
    let transport = FakeTransport { request in
        guard Fixture.isPlaybackInfo(request) else { return (204, Data()) }
        return (200, asksForMPV(request) ? mpvAnswer : needsStream.withLock { $0 } ? nothingForAVPlayer : mp4)
    }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!,
        identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T", userID: "u1", transport: transport)
    let factory = Factory()
    let model = PlayerModel(
        copy: mkv(subtitle: breaks ? "subrip" : "dvdsub"), client: client, start: .exact(600 * PlaybackClock.tick),
        prefs: try prefs(),
        sleep: settles, makePlayer: noMedia, mpv: factory.make)
    await model.start()
    try #require(model.engineKind == .avPlayer && model.method == .directPlay && factory.media.isEmpty)
    needsStream.withLock { $0 = true }
    if breaks { model.streamFailed(.interruptedPlayback) } else { model.select(subtitle: 2) }
    await waitUntil { factory.engine?.started != nil }
    #expect(model.engineKind == .mpv && model.player == nil && factory.engine?.started == 600)
    #expect(model.mpvReason == "AVPlayer couldn’t open this title." && model.error == nil && model.notice == nil)
    #expect(model.subtitleIndex == (breaks ? nil : 2))
    await model.stop()
}

/// Not in place of the AVPlayer someone picked, nor for HDR, which mpv isn't known to show here. `converts`: the server
/// has a stream for AVPlayer, which then fails, or has none.
@MainActor @Test(arguments: [false, true], [false, true])
func mpvLeavesAFailedOpeningAlone(pickedAVPlayer: Bool, converts: Bool) async throws {
    let (client, _) = converts ? client("playbackinfo-remux.json") : client(answer: nothingForAVPlayer)
    let (factory, prefs) = (Factory(), try prefs())
    if pickedAVPlayer { prefs.engineSetting = .avPlayer }
    let model = PlayerModel(
        copy: pickedAVPlayer ? mkv(subtitle: "subrip") : uhd, client: client, start: .resume(nil), prefs: prefs, sleep: settles,
        makePlayer: noMedia, mpv: factory.make)
    await model.start()
    try #require((model.player != nil) == converts)
    if converts { model.streamFailed() }
    #expect(model.error?.hasSuffix(converts ? "couldn’t send this video." : "can’t be played on this Mac.") == true)
    #expect(factory.media.isEmpty)
    await model.stop()
}

/// An HDR film in AV1 on a chip that decodes it: the server copies it, and nothing is asked. Where AVPlayer can't open
/// it after all, or it never comes, however often it is asked for, the server is asked as for a chip without AV1, and
/// the Mac asks about the SDR as it did before AV1 was copied. That stream is the last one tried. Dolby Vision with
/// nothing beneath it, which no server copies right, is converted from the start.
@MainActor
@Test(
    .enabled(if: VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)),
    arguments: [("HDR10", false), ("HDR10", true), ("DOVI", false)])
func av1ThatDoesntOpenIsConverted(rangeType: String, neverComes: Bool) async throws {
    let (transport, copy) = Fixture.av1Server(rangeType: rangeType)
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!,
        identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T", userID: "u1", transport: transport)
    let factory = Factory()
    let model = PlayerModel(
        copy: copy, client: client, start: .resume(nil), prefs: try prefs(),
        sleep: { if $0 != PlayerSessionRules.retryInterval { try await settles($0) } },
        makePlayer: noMedia, mpv: factory.make)
    await model.start()
    if rangeType == "HDR10" {
        #expect(model.question == nil && model.method == .directStream && model.player != nil)
        for _ in 0..<(neverComes ? 3 : 0) {
            model.streamFailed(.interruptedPlayback)
            await waitUntil { model.notice == nil }
        }
        model.streamFailed(neverComes ? .interruptedPlayback : .engineFailure)
        await waitUntil { model.question != nil || model.error != nil }
    }
    #expect(model.question == "edinburgh has to re-encode this video in SDR for this Mac. Play in SDR?")
    await model.acceptSDR()
    #expect(model.method == .transcode && model.error == nil && factory.media.isEmpty)
    model.streamFailed()
    #expect(model.error == "edinburgh couldn’t send this video.")
    #expect(infoRequests(transport).count == (neverComes ? 5 : rangeType == "HDR10" ? 2 : 1))
    await model.stop()
}

/// Another sound, or a subtitle that is a picture, in the file mpv plays: it threw away all it had loaded and read it
/// again, with the picture standing still for seconds. A second player opens the film with it and takes over once it has
/// a picture. For the server it is the same showing. `fails`: it lets nobody in twice, and the first changes it itself.
@MainActor @Test(arguments: [2, 3], [false, true])
func anotherTrackComesInASecondPlayer(track: Int, fails: Bool) async throws {
    let prefs = try prefs()
    prefs.engineSetting = .mpv
    let answer = Data(
        #"""
        {"MediaSources":[{"Id":"m1","Container":"mkv","SupportsDirectPlay":true,"MediaStreams":[
        {"Type":"Video","Index":0,"Codec":"h264"},{"Type":"Audio","Index":1,"Codec":"aac","Language":"eng"},
        {"Type":"Audio","Index":2,"Codec":"aac","Language":"fra"},{"Type":"Subtitle","Index":3,"Codec":"pgssub"}
        ]}],"PlaySessionId":"ps2"}
        """#.utf8)
    let source = try #require(JSONDecoder().decode(PlaybackInfo.self, from: answer).mediaSources.first)
    let server = FakeTransport { Fixture.isPlaybackInfo($0) ? (200, answer) : (204, Data()) }
    let factory = Factory()
    let model = PlayerModel(
        copy: PlayableCopy(serverID: "s1", serverName: "home", itemID: "i1", source: source),
        client: JellyfinClient(
            baseURL: URL(string: "https://home.example.com")!,
            identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T", userID: "u1", transport: server),
        start: .resume(nil), prefs: prefs, sleep: settles, makePlayer: noMedia, mpv: factory.make)
    await model.start()
    let first = try #require(factory.engine)
    first.send(.landed)
    first.send(.state(.playing))
    first.send(.time(700, duration: 3_000, buffered: 760))
    await waitUntil { first.selected != nil }
    func asks() -> Int { server.requests.filter(Fixture.isPlaybackInfo).count }
    let asked = asks()
    if track == 2 { model.select(audio: 2) } else { model.select(subtitle: 3) }
    await waitUntil { factory.media.count == 2 && factory.engine?.started == 700 }
    let second = try #require(factory.engine)
    #expect(!first.closed && model.engine === first && factory.media[1].url == factory.media[0].url)
    #expect((track == 2 ? factory.media[1].picked?.audio : factory.media[1].picked?.subtitle) == track)
    second.send(fails ? .failed : .landed)
    let plays = fails ? first : second
    func shown() -> Int? { track == 2 ? plays.selected?.audio : plays.selected?.subtitle }
    await waitUntil { model.engine === plays && shown() == track }
    await waitUntil { (track == 2 ? model.audioIndex : model.subtitleIndex) == track }
    #expect(!plays.closed && (fails ? second : first).closed && model.error == nil && model.notice == nil)
    let said = server.requests.compactMap { $0.url?.path }
    #expect(asks() == asked && !said.contains("/Sessions/Playing/Stopped"))
    await model.stop()
}

/// Sought to where the film is by then, the second player lands there: a jump made in that moment was lost, and the film
/// went back. As on the iPhone.
@MainActor @Test func aJumpWhileTheSecondPlayerLandsIsKept() async throws {
    let prefs = try prefs()
    prefs.engineSetting = .mpv
    let streams = [
        MediaStream(type: "Video", index: 0, codec: "h264"),
        MediaStream(type: "Audio", index: 1, codec: "aac", language: "eng", isDefault: true),
        MediaStream(type: "Audio", index: 2, codec: "aac", language: "fra"),
    ]
    var engines: [FakeEngine] = []
    let model = PlayerModel(
        copy: PlayableCopy(
            serverID: "s1", serverName: "home", itemID: "i1",
            source: MediaSource(id: "m1", container: "mkv", mediaStreams: streams)),
        client: JellyfinClient(
            baseURL: URL(string: "https://home.example.com")!,
            identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T", userID: "u1",
            transport: FakeTransport { Fixture.isPlaybackInfo($0) ? (200, mpvAnswer) : (204, Data()) }),
        start: .resume(nil), prefs: prefs, sleep: settles, makePlayer: noMedia,
        mpv: { _ in
            engines.append(FakeEngine(answers: true))
            engines[engines.count - 1].holdsLanding = engines.count == 2
            return engines[engines.count - 1]
        })
    await model.start()
    await waitUntil { engines.first?.played == true && engines[0].selected != nil }
    engines[0].send(.time(700, duration: 3_000, buffered: 760))
    model.select(audio: 2)
    await waitUntil { engines.count == 2 && engines[1].started == 700 }
    let second = engines[1]
    second.holdsSeeks = true
    engines[0].send(.time(702, duration: 3_000, buffered: 760))
    second.send(.landed)
    await waitUntil { second.seeks == [702] }
    model.seek(to: 2_000)
    second.send(.time(702, duration: 3_000, buffered: 760))
    second.send(.jumped)
    await waitUntil { model.engine === second }
    #expect(second.seeks == [702, 2_000] && !second.played && model.time == 2_000)
    second.send(.jumped)
    await waitUntil { second.played }
    await model.stop()
}

/// Picked while a lower quality is asked for: that question went with the old tracks, and its answer brought them back
/// under the new one's tick. It is asked again with both, also when a third pick comes before that. As on the iPhone.
@MainActor @Test(arguments: [false, true]) func aPickWhileAQualityIsAskedForGoesWithIt(again: Bool) async throws {
    let prefs = try prefs()
    prefs.engineSetting = .mpv
    let streams = [
        MediaStream(type: "Video", index: 0, codec: "h264"),
        MediaStream(type: "Audio", index: 1, codec: "aac", language: "eng", isDefault: true),
        MediaStream(type: "Audio", index: 2, codec: "aac", language: "fra"),
        MediaStream(type: "Audio", index: 3, codec: "aac", language: "deu"),
    ]
    let server = FakeTransport { Fixture.isPlaybackInfo($0) ? (200, mpvAnswer) : (204, Data()) }
    let gate = GatedTransport(server)
    var engines: [FakeEngine] = []
    let source = MediaSource(id: "m1", container: "mkv", mediaStreams: streams, bitrate: 20_000_000)
    let model = PlayerModel(
        copy: PlayableCopy(serverID: "s1", serverName: "home", itemID: "i1", source: source),
        client: JellyfinClient(
            baseURL: URL(string: "https://home.example.com")!,
            identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T", userID: "u1", transport: gate),
        start: .resume(nil), prefs: prefs, sleep: settles, makePlayer: noMedia,
        mpv: { _ in
            engines.append(FakeEngine(answers: true))
            return engines[engines.count - 1]
        })
    await model.start()
    await waitUntil { engines.first?.played == true && engines[0].selected != nil }
    gate.hold(Fixture.isPlaybackInfo)
    let quality = Task { await model.choose(.limit(4_000_000)) }
    await gate.untilHeld()
    for track in again ? [3, 2] : [2] {
        model.select(audio: track)
        await waitUntil { gate.held == (again && track == 2 ? 3 : 2) }
    }
    #expect(gate.held == (again ? 3 : 2) && engines.count == 1 && engines[0].selected?.audio == 1)
    gate.open()
    await quality.value
    await waitUntil { engines.count == 2 && model.engine === engines[1] }
    func asksForBoth(_ request: URLRequest) -> Bool {
        let body = try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
        return Fixture.limit(asked: request) == 4_000_000 && body?["AudioStreamIndex"] as? Int == 2
    }
    #expect(server.requests.contains(where: asksForBoth))
    #expect(model.audioIndex == 2 && model.picked == .limit(4_000_000) && model.limit == 4_000_000)
    #expect(model.error == nil)
    await model.stop()
}

/// The first time, the server reads the whole film to take its text out, and for a large one the words came minutes
/// later. They are in the film mpv plays: with no file after a second, or none to be had, a second player opens with
/// them. The first of the two to have them shows them, and Off needs neither. A film that isn't ready in time doesn't
/// stand still for them: the file is waited for.
@MainActor @Test(arguments: ["film", "film, no file", "file", "file, slow film", "off"])
func wordsInTheFilmDontWaitForTheServer(from: String) async throws {
    let prefs = try prefs()
    prefs.engineSetting = .mpv
    let (client, server) = client(answer: mpvAnswer)
    let second = from.hasPrefix("film")
    var engines: [FakeEngine] = []
    var media: [MPVMedia] = []
    let model = PlayerModel(
        copy: mkv(subtitle: "subrip"), client: client, start: .resume(nil), prefs: prefs,
        sleep: {
            var ends = [PlayerModel.trackSettle]
            if from != "film, no file" { ends.append(PlayerPolicy.servedSubtitleWait) }
            if from == "file, slow film" { ends.append(KeepUpOffer.stallLimit) }
            try await Task.sleep(for: ends.contains($0) ? .milliseconds(30) : .seconds(3_600))
        }, makePlayer: noMedia,
        mpv: {
            media.append($0)
            engines.append(FakeEngine(answers: true))
            engines[engines.count - 1].holdsLanding = engines.count == 2 && !second
            return engines[engines.count - 1]
        })
    await model.start()
    await waitUntil { engines[0].played }
    let asked = infoRequests(server).count
    if from == "film, no file" { engines[0].subtitleLoads = [2: false] }
    model.select(subtitle: 2)
    await waitUntil { engines.count == 2 && engines[1].started != nil }
    #expect(media[1].picked?.subtitle == 2 && !engines[0].subtitlePicks.contains(2))
    if from == "file, slow film" { await waitUntil { engines[1].closed } }
    if from.hasPrefix("file") { engines[0].subtitleLoads = [2: true] }
    if from == "off" { model.select(subtitle: nil) }
    let shows = from == "off" ? nil : 2
    let plays = engines[second ? 1 : 0]
    await waitUntil { engines[second ? 0 : 1].closed && plays.subtitlePicks.last == .some(shows) }
    #expect(engines.count == 2 && model.engine === plays && !plays.closed && model.subtitleIndex == shows)
    #expect(model.notice == nil && model.error == nil && infoRequests(server).count == asked)
    await model.stop()
}

/// A server found at another address: mpv would ask for the subtitle files it was made with at the old one, up to a
/// minute for each before the picture comes, so the title goes on in a new one that has them from the new.
@MainActor @Test func mpvGetsItsSubtitleFilesWhereTheServerIsNow() async throws {
    let prefs = try prefs()
    prefs.engineSetting = .mpv
    prefs.subtitlesOn = true
    let answer = Data(
        #"""
        {"MediaSources":[{"Id":"m1","Container":"mkv","SupportsDirectPlay":true,"MediaStreams":[
        {"Type":"Subtitle","Index":2,"Codec":"ass","IsExternal":true,"DeliveryUrl":"/Videos/i1/m1/Subtitles/2/0/Stream.ass"}
        ]}],"PlaySessionId":"ps2"}
        """#.utf8)
    func client(at host: String) -> JellyfinClient {
        JellyfinClient(
            baseURL: URL(string: "https://\(host)")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
            token: "T", userID: "u1",
            transport: FakeTransport { Fixture.isPlaybackInfo($0) ? (200, answer) : (204, Data()) })
    }
    let factory = Factory()
    let model = PlayerModel(
        copy: mkv(subtitle: "ass"), client: client(at: "home.example.com"),
        start: .resume(600 * PlaybackClock.tick), prefs: prefs,
        sleep: settles, makePlayer: noMedia, mpv: factory.make)
    let away = client(at: "away.example.com")
    model.session.currentClient = { _ in away }
    await model.start()
    let first = try #require(factory.engine)
    first.send(.landed)
    first.send(.time(700, duration: 3_000, buffered: 700))
    model.streamFailed(.interruptedPlayback)
    await waitUntil { factory.media.count == 2 && factory.engine?.started == 700 }
    #expect(factory.media.map { $0.sidecars[2]?.host() } == ["home.example.com", "away.example.com"])
    let (audio, subtitle) = (model.audioIndex, model.subtitleIndex)
    #expect(factory.media.allSatisfy { $0.picked?.audio == audio && $0.picked?.subtitle == subtitle })
    #expect(factory.media.map(\.onKeyframe) == [true, false])
    #expect(first.closed && model.engine === factory.engine && model.engineKind == .mpv)
    await model.stop()
}

/// Paused before its first picture, a film waits for Play, whichever stream that picture comes from: it started by
/// itself, and so it did when another quality was picked meanwhile. Then the button stayed on Play, whatever was
/// pressed. The iPhone's rule.
@MainActor @Test(arguments: [false, true]) func aPauseBeforeTheFirstPictureHolds(picksQuality: Bool) async throws {
    let prefs = try prefs()
    prefs.engineSetting = .mpv
    let (client, transport) = client("playbackinfo-remux.json")
    let factory = Factory()
    let model = PlayerModel(
        copy: mkv(subtitle: "ass"), client: client, start: .resume(nil), prefs: prefs, sleep: settles,
        makePlayer: noMedia, mpv: factory.make)
    await model.start()
    let engine = try #require(factory.engine)
    #expect(model.showsPlaying)
    model.togglePlayback()
    #expect(!model.showsPlaying)
    if picksQuality {
        await model.choose(.limit(8_000_000))
        model.togglePlayback()
        #expect(model.showsPlaying)
        model.togglePlayback()
        #expect(!model.showsPlaying)
    }
    let plays = engine.playCount
    #expect(infoRequests(transport).count == (picksQuality ? 2 : 1) && model.engine === engine)
    engine.send(.landed)
    for _ in 0..<50 { await Task.yield() }
    #expect(engine.playCount == plays && !model.isPlaying)
    await model.stop()
}

/// Paused in one player, the title waits in the other too, until Play: pressed while that one opened, the button stayed on
/// Play, and no further press paused it.
@MainActor @Test func aPressWhileTheOtherPlayerOpensCounts() async throws {
    let (client, _) = client("playbackinfo-direct.json")
    let factory = Factory()
    let model = PlayerModel(
        copy: mkv(subtitle: "subrip"), client: client, start: .resume(nil), prefs: try prefs(), sleep: settles,
        makePlayer: noMedia, mpv: factory.make)
    await model.start()
    model.setPlaying(false)
    await model.switchEngine()
    let engine = try #require(factory.engine)
    #expect(model.engineKind == .mpv && !model.showsPlaying)
    model.togglePlayback()
    #expect(model.showsPlaying)
    model.togglePlayback()
    #expect(!model.showsPlaying)
    model.togglePlayback()
    engine.send(.landed)
    #expect(model.showsPlaying)
    await waitUntil { engine.played }
    await model.stop()
}

/// The same in AVPlayer, with a real film, and `early`: before the server has answered.
@MainActor @Test(arguments: [false, true]) func aPauseWhileAVPlayerOpensHolds(early: Bool) async throws {
    let (client, _) = client("playbackinfo-direct.json")
    let film = try fixtureFile("subtitles.mp4")
    let model = PlayerModel(
        copy: mkv(subtitle: "subrip"), client: client, start: .exact(30 * PlaybackClock.tick), prefs: try prefs(),
        sleep: settles, makePlayer: { _ in AVPlayer(url: film) })
    if early { model.togglePlayback() }
    await model.start()
    if !early { model.togglePlayback() }
    #expect(!model.showsPlaying)
    await waitUntil { model.engine?.currentTime != nil }
    for _ in 0..<50 { await Task.yield() }
    #expect(model.player?.rate == 0 && !model.isPlaying)
    await model.stop()
}

/// Resuming goes some seconds back as it is, so the opening needn't end at the very frame. At a place that was picked
/// it does.
@MainActor @Test(arguments: [true, false]) func aResumedFilmMayOpenEarlyInAVPlayer(resumed: Bool) async throws {
    let place = 600 * PlaybackClock.tick
    let model = PlayerModel(
        copy: mkv(subtitle: "subrip"), client: client("playbackinfo-direct.json").0,
        start: resumed ? .resume(place) : .exact(place), prefs: try prefs(), sleep: settles, makePlayer: noMedia)
    await model.start()
    #expect((model.engine as? AVPlayerEngine)?.opensOnKeyframe == resumed)
    await model.stop()
}

/// Paused while Reconnecting shows, or just as the stream is back, a film stays paused. The old stream's clock passed
/// for the new one having landed: it played on, with nobody there perhaps.
@MainActor @Test(arguments: [false, true]) func aPauseWhileMPVReconnectsIsKept(late: Bool) async throws {
    let prefs = try prefs()
    prefs.engineSetting = .mpv
    let (client, _) = client("playbackinfo-remux.json")
    let factory = Factory()
    let model = PlayerModel(
        copy: mkv(subtitle: "ass"), client: client, start: .resume(nil), prefs: prefs, sleep: settles,
        makePlayer: noMedia, mpv: factory.make)
    await model.start()
    let engine = try #require(factory.engine)
    engine.send(.landed)
    await waitUntil { engine.played }
    engine.send(.time(700, duration: 3_000, buffered: 700))
    model.streamFailed(.interruptedPlayback)
    engine.send(.state(.paused))
    #expect(model.notice == NowPlayingPresentation.reconnecting)
    #expect(model.showsPlaying)
    if !late { model.togglePlayback() }
    await waitUntil { engine.started == 700 }
    for _ in 0..<50 { await Task.yield() }
    let plays = engine.playCount
    engine.send(.landed)
    if late { model.togglePlayback() }
    for _ in 0..<50 { await Task.yield() }
    #expect(engine.playCount == plays && !engine.played && !model.showsPlaying && model.engine === engine)
    await model.stop()
}

/// Turning on ASS while AVPlayer plays moves to mpv from the same place, with no SDR question.
@MainActor @Test func turningOnASSMovesToMPV() async throws {
    let prefs = try prefs()
    prefs.subtitlesOn = true
    // AVPlayer's answer: remuxed to HLS, with a plain and an ASS track.
    let (client, transport) = client(answer: Data(#"""
        {"MediaSources":[{"Id":"m1","Container":"mkv","SupportsDirectStream":true,"SupportsTranscoding":true,
        "TranscodingUrl":"/videos/i1/master.m3u8?DeviceId=D&MediaSourceId=m1&VideoCodec=copy&AudioCodec=eac3&PlaySessionId=ps1&ApiKey=T&TranscodeReasons=ContainerNotSupported",
        "MediaStreams":[{"Type":"Video","Index":0,"Codec":"h264","VideoRange":"SDR","Width":1920,"Height":1080},
        {"Type":"Audio","Index":1,"Codec":"eac3","Language":"eng","Channels":6,"IsDefault":true},
        {"Type":"Subtitle","Index":2,"Codec":"subrip","Language":"eng"},{"Type":"Subtitle","Index":3,"Codec":"ass","Language":"eng"}]}],
        "PlaySessionId":"ps1"}
        """#.utf8))
    let factory = Factory()
    var source = mkv(subtitle: "subrip").source
    source.mediaStreams.append(MediaStream(type: "Subtitle", index: 3, codec: "ass", language: "eng"))
    let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: "i1", source: source)
    let model = PlayerModel(
        copy: copy, client: client, start: .resume(600 * 10_000_000), prefs: prefs, sleep: settles, makePlayer: noMedia,
        mpv: factory.make)
    await model.start()
    #expect(model.engineKind == .avPlayer && model.subtitleIndex == 2 && factory.media.isEmpty)
    model.select(subtitle: 3)
    // The old session's Stopped is sent after the new engine starts, so wait for it too.
    await waitUntil { model.engineKind == .mpv && factory.engine?.started != nil && !stoppedTicks(transport).isEmpty }
    #expect(model.question == nil && model.player == nil && model.mpvReason == "These subtitles keep their own style.")
    let asked = try #require(infoRequests(transport).last)
    #expect(asksForMPV(asked))
    let body = try #require(try JSONSerialization.jsonObject(with: asked.httpBody ?? Data()) as? [String: Any])
    #expect(body["StartTimeTicks"] as? Int == 5_950_000_000 && stoppedTicks(transport) == [5_950_000_000])
    #expect(factory.engine?.started == 595)
    // An automatic pick: nothing is remembered for the show.
    #expect(prefs.engine(for: "s1/i1") == nil)
    await model.stop()
}

/// Off, and the same subtitle on again, each opened a whole new stream, for seconds of a picture that stood still. The one
/// playing lists it; another track still needs a stream of its own.
@MainActor @Test func aStreamsOwnSubtitleGoesOffAndOnInIt() async throws {
    let prefs = try prefs()
    prefs.subtitlesOn = true
    let answer = #"""
        {"MediaSources":[{"Id":"m1","Container":"mkv","SupportsDirectStream":true,"SupportsTranscoding":true,
        "TranscodingUrl":"/videos/i1/master.m3u8?VideoCodec=copy&SubtitleStreamIndex=2&SubtitleMethod=Hls&ApiKey=T&TranscodeReasons=ContainerNotSupported",
        "MediaStreams":[{"Type":"Video","Index":0,"Codec":"h264","VideoRange":"SDR","Width":1920,"Height":1080},
        {"Type":"Audio","Index":1,"Codec":"eac3","Language":"eng","Channels":6,"IsDefault":true},
        {"Type":"Subtitle","Index":2,"Codec":"subrip","Language":"eng"},{"Type":"Subtitle","Index":3,"Codec":"subrip","Language":"fre"}]}],
        "PlaySessionId":"ps1"}
        """#
    let (client, transport) = client(answer: Data(answer.utf8))
    var source = mkv(subtitle: "subrip").source
    source.mediaStreams.append(MediaStream(type: "Subtitle", index: 3, codec: "subrip", language: "fre"))
    let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: "i1", source: source)
    let model = PlayerModel(
        copy: copy, client: client, start: .resume(nil), prefs: prefs, sleep: settles, makePlayer: noMedia, mpv: nil)
    await model.start()
    #expect(model.engineKind == .avPlayer && model.subtitleIndex == 2)
    model.select(subtitle: nil)
    await waitUntil { !prefs.subtitlesOn }
    model.select(subtitle: 2)
    await waitUntil { prefs.subtitlesOn }
    #expect(model.subtitleIndex == 2 && infoRequests(transport).count == 1)
    model.select(subtitle: 3)
    await waitUntil { infoRequests(transport).count == 2 }
    #expect(infoRequests(transport).count == 2 && model.subtitleIndex == 3)
    await model.stop()
}

/// An HDR title switched to AVPlayer, which would re-encode it, asks first. Cancel stays on mpv as it was; Play in SDR
/// goes.
@MainActor @Test func switchingAnHDRTitleToAVPlayerAsksFirst() async throws {
    for accept in [false, true] {
        let prefs = try prefs()
        prefs.engineSetting = .mpv
        let (client, _) = client("playbackinfo-transcode.json")
        let factory = Factory()
        let model = PlayerModel(
            copy: uhd, client: client, start: .resume(nil), prefs: prefs, sleep: settles, makePlayer: noMedia, mpv: factory.make)
        await model.start()
        let engine = try #require(factory.engine)
        await model.switchEngine()
        #expect(model.question == "edinburgh has to re-encode this video in SDR for this Mac. Play in SDR?")
        #expect(!engine.closed)
        if accept {
            await model.acceptSDR()
            #expect(engine.closed && model.engineKind == .avPlayer && model.player != nil)
            #expect(prefs.engine(for: "s2/i1") == .avPlayer)
        } else {
            model.declineSDR()
            #expect(!engine.closed && model.engineKind == .mpv && model.error == nil && !model.ended)
            #expect(prefs.engine(for: "s2/i1") == nil)
        }
        await model.stop()
    }
}

/// Audio sync moves mpv's audio in 50 ms steps, half the subtitle delay's, says so, and is remembered for the show.
@MainActor @Test func audioSyncStepsAndIsRemembered() async throws {
    let prefs = try prefs()
    prefs.engineSetting = .mpv
    let (client, _) = client("playbackinfo-remux.json")
    let factory = Factory()
    let model = PlayerModel(
        copy: mkv(subtitle: "subrip"), client: client, start: .resume(nil), prefs: prefs, sleep: settles, makePlayer: noMedia,
        mpv: factory.make)
    await model.start()
    model.perform(.audioDelay(1))
    model.perform(.audioDelay(1))
    #expect(factory.engine?.delays?.audio == 0.1 && model.audioOffset == 0.1)
    #expect(model.notice == "Audio 100 ms later" && PlayerMemory(preferences: prefs).changes(for: "s1/i1").audioOffset == 0.1)
    model.resetAudioOffset()
    #expect(factory.engine?.delays?.audio == 0 && PlayerMemory(preferences: prefs).changes(for: "s1/i1").audioOffset == 0)
    model.perform(.audioDelay(-1))
    #expect(model.notice == "Audio 50 ms earlier")
    model.perform(.audioDelay(1))
    #expect(model.notice == "Audio on time")
    #expect(!PlayerFocus(playing: true, step: 5, bigStep: 20, engine: .avPlayer, perform: { _ in }).allows(.audioDelay(1)))
    #expect(PlayerFocus(playing: true, step: 5, bigStep: 20, engine: .mpv, perform: { _ in }).allows(.audioDelay(1)))
    #expect(!PlayerFocus(playing: true, step: 5, bigStep: 20, perform: { _ in }).allows(.switchEngine))
    #expect(PlayerFocus(playing: true, step: 5, bigStep: 20, mpvAvailable: true, perform: { _ in }).allows(.switchEngine))
    await model.stop()
}

/// The sync a show keeps reaches the engine a switch makes.
@MainActor @Test func audioSyncFollowsASwitchToMPV() async throws {
    let prefs = try prefs()
    prefs.setAudioOffset(-0.3, for: "s1/i1")
    // A kept sync alone would pick mpv: this show was switched back to AVPlayer.
    prefs.setEngine(.avPlayer, for: "s1/i1")
    let (client, _) = client("playbackinfo-remux.json")
    let factory = Factory()
    let model = PlayerModel(
        copy: mkv(subtitle: "subrip"), client: client, start: .resume(nil), prefs: prefs, sleep: settles, makePlayer: noMedia,
        mpv: factory.make)
    await model.start()
    #expect(model.engineKind == .avPlayer)
    await model.switchEngine()
    #expect(model.engineKind == .mpv && model.mpvReason == nil && factory.engine?.delays?.audio == -0.3)
    #expect(prefs.engine(for: "s1/i1") == .mpv)
    await model.stop()
}

/// ASS picked, then the subrip back while mpv was still being asked: the move to mpv is dropped with the pick, and the
/// subrip comes on AVPlayer, which plays on.
@MainActor @Test func aMoveToMPVForAPickSinceUndoneStaysOnAVPlayer() async throws {
    let prefs = try prefs()
    prefs.subtitlesOn = true
    let answer = Data(#"""
        {"MediaSources":[{"Id":"m1","Container":"mkv","SupportsDirectStream":true,"SupportsTranscoding":true,
        "TranscodingUrl":"/videos/i1/master.m3u8?DeviceId=D&MediaSourceId=m1&VideoCodec=copy&AudioCodec=eac3&PlaySessionId=ps1&ApiKey=T&TranscodeReasons=ContainerNotSupported",
        "MediaStreams":[{"Type":"Video","Index":0,"Codec":"h264","VideoRange":"SDR","Width":1920,"Height":1080},
        {"Type":"Audio","Index":1,"Codec":"eac3","Language":"eng","Channels":6,"IsDefault":true},
        {"Type":"Subtitle","Index":2,"Codec":"subrip","Language":"eng"},{"Type":"Subtitle","Index":3,"Codec":"ass","Language":"eng"}]}],
        "PlaySessionId":"ps1"}
        """#.utf8)
    // mpv's answer waits until the test lets it go.
    let gate = DispatchSemaphore(value: 0)
    let transport = FakeTransport { request in
        guard request.url?.path.hasSuffix("/PlaybackInfo") == true else { return (204, Data()) }
        guard asksForMPV(request) else { return (200, answer) }
        gate.wait()
        return (200, mpvAnswer)
    }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T",
        userID: "u1", transport: transport)
    let factory = Factory()
    var source = mkv(subtitle: "subrip").source
    source.mediaStreams.append(MediaStream(type: "Subtitle", index: 3, codec: "ass", language: "eng"))
    let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: "i1", source: source)
    let model = PlayerModel(
        copy: copy, client: client, start: .resume(nil), prefs: prefs, sleep: settles, makePlayer: noMedia, mpv: factory.make)
    await model.start()
    model.select(subtitle: 3)
    await waitUntil { infoRequests(transport).last.map(asksForMPV) == true }
    // While mpv's answer is out, AVPlayer still plays: nothing of mpv's shows yet.
    #expect(model.engineKind == .avPlayer)
    model.select(subtitle: 2)
    gate.signal()
    await waitUntil { infoRequests(transport).count == 4 }
    #expect(!asksForMPV(try #require(infoRequests(transport).last)))
    #expect(model.engineKind == .avPlayer && model.mpvReason == nil && factory.media.isEmpty)
    await model.stop()
}

/// Reduce Loud Sounds turns mpv's filter on and off at once, for every title; the menu has it only under mpv.
@MainActor @Test func reduceLoudSoundsSetsTheFilter() async throws {
    let prefs = try prefs()
    prefs.engineSetting = .mpv
    let (client, _) = client("playbackinfo-remux.json")
    let factory = Factory()
    let model = PlayerModel(
        copy: mkv(subtitle: "subrip"), client: client, start: .resume(nil), prefs: prefs, sleep: settles, makePlayer: noMedia,
        mpv: factory.make)
    await model.start()
    #expect(factory.engine?.reducesLoudSounds == false)
    model.perform(.reduceLoudSounds)
    #expect(factory.engine?.reducesLoudSounds == true && model.reduceLoudSounds && prefs.reduceLoudSounds)
    model.perform(.reduceLoudSounds)
    #expect(factory.engine?.reducesLoudSounds == false && !model.reduceLoudSounds && !prefs.reduceLoudSounds)
    // The fixture's audio is E-AC-3, whose mix carries the compression; under AVPlayer, or on other audio, it's off.
    #expect(model.dolbyAudio)
    #expect(!PlayerFocus(playing: true, step: 5, bigStep: 20, engine: .avPlayer, dolbyAudio: true, perform: { _ in }).allows(.reduceLoudSounds))
    #expect(!PlayerFocus(playing: true, step: 5, bigStep: 20, engine: .mpv, perform: { _ in }).allows(.reduceLoudSounds))
    #expect(PlayerFocus(playing: true, step: 5, bigStep: 20, engine: .mpv, dolbyAudio: true, perform: { _ in }).allows(.reduceLoudSounds))
    #expect(!PlayerFocus(playing: true, step: 5, bigStep: 20, engine: .mpv, dolbyAudio: true, nightAudio: true, perform: { _ in })
        .allows(.reduceLoudSounds), "Night Audio does it already")
    await model.stop()
}

/// Turned on in one title, the next one's engine starts with it.
@MainActor @Test func reduceLoudSoundsHoldsAcrossUpNext() async throws {
    let prefs = try prefs()
    prefs.engineSetting = .mpv
    prefs.reduceLoudSounds = true
    let (client, _) = client("playbackinfo-remux.json")
    let factory = Factory()
    let model = PlayerModel(
        copy: mkv(subtitle: "subrip"), client: client, start: .resume(nil), prefs: prefs, sleep: settles, makePlayer: noMedia,
        mpv: factory.make)
    await model.start()
    #expect(factory.engine?.reducesLoudSounds == true && factory.engine?.started == 0)
    await model.stop()
}

/// Owner, 2026-12-19: "When someone selects a quality, we shouldn't immediately cut streaming." mpv plays on while a
/// second one opens the lighter stream, which takes over ready and playing.
@MainActor @Test func aPickedQualityLoadsBesideTheStreamPlaying() async throws {
    let prefs = try prefs()
    prefs.subtitlesOn = true
    let (client, transport) = client("playbackinfo-remux.json")
    let factory = Factory()
    let model = PlayerModel(
        copy: mkv(subtitle: "ass"), client: client, start: .resume(nil), prefs: prefs, makePlayer: noMedia, mpv: factory.make)
    await model.start()
    let old = try #require(factory.engine)
    old.send(.landed)
    old.send(.state(.playing))
    old.send(.time(20, duration: 100, buffered: 60))
    let picking = Task { await model.choose(.limit(4_000_000)) }
    await waitUntil { factory.media.count == 2 && factory.engine?.started != nil }
    let next = try #require(factory.engine)
    #expect(!old.closed && model.engine === old && model.isPlaying && !model.isBuffering && !next.played)
    #expect(next.started == 20)
    // Where it opens nobody sees: the keyframe before will do, and it goes on to the film's place from there.
    #expect(factory.media.map(\.onKeyframe) == [false, true])
    // Changed while it loads, which only the one playing hears.
    model.muted = true
    model.setSpeed(1.5)
    next.send(.landed)
    await picking.value
    await waitUntil { next.played }
    #expect(old.closed && model.engine === next && !model.isBuffering)
    #expect(next.muted && next.rate == 1.5)
    #expect(stoppedTicks(transport) == [200_000_000])
    await model.stop()
}

/// Beside a stream it converts, the server serves a track inside the file as a file of its own. Only tracks stored beside
/// the video were loaded, so a lower quality picked in mpv lost the subtitles the title came with. One the server can't
/// give is unticked, and said; one it is still taking out of the film as mpv gives up on it comes later, without a
/// word.
@MainActor @Test(arguments: ["at once", "late", "never"])
func aLowerQualityKeepsTheSubtitlesInMPV(comes: String) async throws {
    let prefs = try prefs()
    prefs.subtitlesOn = true
    let converted = Data(#"""
        {"MediaSources":[{"Id":"m1","Container":"mkv","SupportsDirectPlay":false,
        "TranscodingUrl":"/videos/i1/master.m3u8?VideoCodec=h264&ApiKey=T&TranscodeReasons=ContainerBitrateExceedsLimit","MediaStreams":[
        {"Type":"Video","Index":0,"Codec":"h264"},{"Type":"Audio","Index":1,"Codec":"eac3","Language":"eng","IsDefault":true},
        {"Type":"Subtitle","Index":2,"Codec":"ass","Language":"eng","IsExternal":false,"DeliveryUrl":"/Videos/i1/m1/Subtitles/2/0/Stream.ass?ApiKey=T"},
        {"Type":"Subtitle","Index":3,"Codec":"subrip","Language":"fra","IsExternal":true,"DeliveryUrl":"/Videos/i1/m1/Subtitles/3/0/Stream.srt?ApiKey=T"}
        ]}],"PlaySessionId":"ps3"}
        """#.utf8)
    let transport = FakeTransport { request in
        guard request.url?.path.hasSuffix("/PlaybackInfo") == true else { return (204, Data()) }
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        return (200, body.contains(#""MaxStreamingBitrate":4000000"#) ? converted : mpvAnswer)
    }
    let gate = GatedTransport(transport)
    gate.hold { $0.url?.pathExtension == "vtt" }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T",
        userID: "u1", transport: gate)
    prefs.engineSetting = .mpv
    var engines: [FakeEngine] = []
    let model = PlayerModel(
        copy: mkv(subtitle: "ass"), client: client, start: .resume(nil), prefs: prefs, makePlayer: noMedia,
        mpv: { _ in
            engines.append(FakeEngine(answers: true))
            // The converted stream comes without the track.
            if engines.count == 2 { engines[1].missingSubtitles = [2] }
            return engines[engines.count - 1]
        })
    await model.start()
    await waitUntil { engines[0].played && engines[0].selectedSubtitle == 2 }
    await model.choose(.limit(4_000_000))
    try #require(engines.count == 2 && model.engine === engines[1] && model.method == .transcode)
    // The picture plays on while the server takes the track out of the file.
    await waitUntil { engines[1].addedSubtitles[2] != nil && engines[1].played }
    #expect(engines[1].addedSubtitles[2]?.absoluteString == "https://jellyfin.example.com/Videos/i1/m1/Subtitles/2/0/Stream.ass?ApiKey=T")
    engines[1].send(.state(.playing))
    let loads = comes != "never"
    engines[1].missingSubtitles = loads ? [] : [2]
    engines[1].subtitleLoads = [2: comes == "at once"]
    if comes != "at once" {
        await gate.untilHeld()
        #expect(model.subtitleIndex == 2 && model.notice == nil)
        engines[1].subtitleLoads = [2: loads]
        gate.open()
    }
    await waitUntil { loads ? engines[1].selectedSubtitle == 2 : model.subtitleIndex == nil }
    #expect(model.subtitleIndex == (loads ? 2 : nil) && model.notice == (loads ? nil : SubtitleTrackMatch.unavailable))
    await model.stop()
}

/// "The video plays as it is" is why mpv took over. At a lower quality the server converts it, and neither Playback Info
/// nor the report may go on saying so.
@MainActor @Test func atALowerQualityNothingPlaysAsItIs() async throws {
    let prefs = try prefs()
    let transport = FakeTransport { request in
        guard Fixture.isPlaybackInfo(request) else { return (204, Data()) }
        let asItIs = asksForMPV(request) && Fixture.limit(asked: request) != 4_000_000
        return (200, asItIs ? mpvAnswer : Fixture.data("playbackinfo-transcode.json"))
    }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T",
        userID: "u1", transport: transport)
    let model = PlayerModel(
        copy: mkv(subtitle: "subrip"), client: client, start: .resume(nil), prefs: prefs, makePlayer: noMedia,
        mpv: { _ in FakeEngine(answers: true) })
    await model.start()
    var play = try #require(DiagnosticsReport.lastPlay(in: prefs.defaults))
    #expect(model.engineKind == .mpv && model.mpvReason == "The video plays as it is, without converting.")
    #expect(play.method == .directPlay && play.choice == model.mpvReason && play.limit == nil)

    await model.choose(.limit(4_000_000))
    play = try #require(DiagnosticsReport.lastPlay(in: prefs.defaults))
    #expect(model.engineKind == .mpv && model.method == .transcode && model.mpvReason == nil)
    #expect(play.method == .transcode && play.choice == nil && play.limit == 4_000_000 && play.picture == "720x480")
    await model.stop()
}

/// mpv's lines are drawn as AVPlayer's are: in the chosen style, on the picture, and no larger with Fill, which cropped
/// a line mpv drew itself. The delay is mpv's to keep.
@MainActor @Test func mpvsLinesAreDrawnByTheApp() async throws {
    let prefs = try prefs()
    prefs.engineSetting = .mpv
    let (client, _) = client("playbackinfo-remux.json")
    let factory = Factory()
    let model = PlayerModel(
        copy: mkv(subtitle: "subrip"), client: client, start: .resume(nil), prefs: prefs, makePlayer: noMedia, mpv: factory.make)
    await model.start()
    let engine = try #require(factory.engine), host = PlayerLayerHost(prefs: prefs)
    engine.videoSize = CGSize(width: 1920, height: 804)
    engine.cues = SubtitleCue.lines(ass: "HHHH", system: SubtitleStyle())
    /// The rows of the picture with ink of a colour in them, in points from the top.
    func rows(_ name: String, _ inked: (NSColor) -> Bool) throws -> ClosedRange<Int>? {
        let view = ZStack { Color.black; TextSubtitleOverlay(model: model, host: host) }.frame(width: 960, height: 540)
        let rep = try renderWithHostingView(view, name: "player-subtitles-mpv-\(name)"), k = rep.pixelsWide / 960
        let found = (0..<540).filter { y in
            stride(from: 440, to: 520, by: 1).contains { x in
                rep.colorAt(x: x * k, y: y * k)?.usingColorSpace(.sRGB).map(inked) == true
            }
        }
        return found.first.map { $0...found[found.count - 1] }
    }
    func white(_ c: NSColor) -> Bool { c.blueComponent > 0.6 }
    func yellow(_ c: NSColor) -> Bool { c.redComponent > 0.6 && c.blueComponent < 0.3 }
    let line = try #require(try rows("system", white))
    // On the picture, whose bottom is at 471, not in the black under it.
    #expect(line.upperBound < 452 && line.lowerBound > 420)
    host.fills = true
    let filled = try #require(try rows("fills", white))
    #expect(filled.count == line.count && filled.upperBound > 480 && filled.upperBound < 540)
    host.fills = false
    model.subtitles.style = SubtitleStyle(size: .extraLarge, color: .yellow)
    let chosen = try #require(try rows("chosen", yellow))
    #expect(try rows("chosen", white) == nil && Double(chosen.count) > Double(line.count) * 1.7)
    model.moveSubtitles(by: 10)
    #expect(engine.delays?.subtitle == 1)
    #expect(try rows("delayed", yellow) == chosen)
    engine.cues = []
    #expect(try rows("none", yellow) == nil)
    await model.stop()
}

/// A film cropped of its black bars keeps the disc's own picture subtitles as large as the disc has them, and in place.
@MainActor @Test func aCroppedFilmKeepsItsPictureSubtitles() async throws {
    let (client, _) = client("playbackinfo-remux.json")
    let prefs = try prefs()
    let factory = Factory()
    prefs.engineSetting = .mpv
    let model = PlayerModel(
        copy: mkv(subtitle: "PGSSUB"), client: client, start: .resume(nil), prefs: prefs, makePlayer: noMedia,
        mpv: factory.make)
    await model.start()
    try #require(factory.engine).videoSize = CGSize(width: 1920, height: 804)
    let white = PGSImage(x: 760, y: 960, width: 400, height: 60, rgba: [UInt8](repeating: 255, count: 400 * 60 * 4))
    model.freeze(
        time: 2, duration: 100, buffered: 0, chapters: [], playing: true,
        pgs: [PGSDisplaySet(start: 1, end: 3, screenWidth: 1920, screenHeight: 1080, images: [white])])
    let view = PGSOverlay(model: model).background(.black).frame(width: 960, height: 540)
    let rep = try renderWithHostingView(view, name: "pgs-cropped")
    let k = rep.pixelsWide / 960
    let inked = (0..<540).filter { y in
        rep.colorAt(x: 480 * k, y: y * k)?.usingColorSpace(.sRGB).map { $0.brightnessComponent > 0.5 } == true
    }
    // 60 of the frame's 1,080 lines, at half size.
    #expect(inked.first.map { abs($0 - 480) <= 1 } == true && abs(inked.count - 30) <= 1)
    await model.stop()
}

/// Night Audio and Volume Boost are mpv's: with either on, a title AVPlayer would play opens in mpv, set as Settings has
/// them, and turning Reduce Loud Sounds off doesn't undo Night Audio.
@MainActor @Test func audioSettingsPlayWithMPV() async throws {
    let defaults = try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)"))
    defaults.set(true, forKey: Preferences.Key.nightAudio.rawValue)
    defaults.set(VolumeBoost.oneFifty.rawValue, forKey: Preferences.Key.volumeBoost.rawValue)
    let prefs = Preferences(defaults: defaults)
    let (client, _) = client("playbackinfo-remux.json")
    let factory = Factory()
    let model = PlayerModel(
        copy: mkv(subtitle: "subrip"), client: client, start: .resume(nil), prefs: prefs, makePlayer: noMedia, mpv: factory.make)
    await model.start()
    #expect(model.engineKind == .mpv && model.mpvReason == "Uses your audio settings.")
    let engine = try #require(factory.engine)
    #expect(engine.nightAudio == true && engine.volumeBoost == .oneFifty && engine.reducesLoudSounds == true)
    model.perform(.reduceLoudSounds)
    model.perform(.reduceLoudSounds)
    #expect(!model.reduceLoudSounds && engine.reducesLoudSounds == true)
    await model.stop()
}

/// A show switched to AVPlayer stays there, whatever the audio settings.
@MainActor @Test func audioSettingsLeaveAPickedPlayerAlone() async throws {
    let defaults = try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)"))
    defaults.set(true, forKey: Preferences.Key.nightAudio.rawValue)
    let prefs = Preferences(defaults: defaults)
    prefs.setEngine(.avPlayer, for: SubtitleSync.key(serverID: "s1", seriesID: nil, itemID: "i1"))
    let (client, _) = client("playbackinfo-remux.json")
    let factory = Factory()
    let model = PlayerModel(
        copy: mkv(subtitle: "subrip"), client: client, start: .resume(nil), prefs: prefs, makePlayer: noMedia, mpv: factory.make)
    await model.start()
    #expect(model.engineKind == .avPlayer && factory.media.isEmpty)
    await model.stop()
}
