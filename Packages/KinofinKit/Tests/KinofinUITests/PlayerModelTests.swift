import AVFoundation
import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

@testable import KinofinUI

private let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: "i1", source: MediaSource(id: "m1", container: "mkv"))

private func client(_ fixture: String?) -> (JellyfinClient, FakeTransport) {
    let transport = FakeTransport { request in
        if request.url?.path.hasSuffix("/PlaybackInfo") == true {
            return fixture.map { (200, Fixture.data($0)) } ?? (200, Data(#"{"MediaSources":[{"Id":"m1","Container":"mkv"}],"PlaySessionId":"ps1"}"#.utf8))
        }
        return (204, Data())
    }
    return (
        JellyfinClient(
            baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T",
            userID: "u1", transport: transport),
        transport
    )
}

/// No media loads in tests: the player has no item, so nothing reaches the network.
private let noMedia: @MainActor (URL) -> AVPlayer = { _ in AVPlayer() }

@MainActor @Test func nothingPlayableSaysSo() async {
    let (client, transport) = client(nil)
    let model = PlayerModel(copy: copy, client: client, start: .resume(nil), makePlayer: noMedia)
    await model.start()
    #expect(model.error == "This title can’t be played on this Mac." && model.player == nil)
    #expect(!transport.requests.contains { $0.url?.path.hasPrefix("/Sessions") == true })
}

@Test func resumeRewinds() {
    let second: Int64 = 10_000_000
    #expect(PlaybackClock.startTicks(.resume(600 * second)) == 595 * second)
    #expect(PlaybackClock.startTicks(.resume(3 * second)) == 0)
    #expect(PlaybackClock.startTicks(.resume(nil)) == 0)
}

@MainActor @Test func reportsLifecycle() async throws {
    let (client, transport) = client("playbackinfo-remux.json")
    // 25 s of playback: the 10 s timer fires twice, then waits.
    let ticks = Counter()
    let model = PlayerModel(
        copy: copy, client: client, start: .resume(600 * 10_000_000),
        sleep: { _ in if ticks.next() > 2 { try await Task.sleep(for: .seconds(3600)) } }, makePlayer: noMedia)
    await model.start()
    #expect(model.error == nil && model.player != nil)
    func posted(_ path: String) -> [URLRequest] { transport.requests.filter { $0.url?.path == path } }
    await waitUntil { posted("/Sessions/Playing/Progress").count == 2 }
    #expect(posted("/Sessions/Playing").count == 1)
    let info = try #require(transport.requests.first { $0.url?.path.hasSuffix("/PlaybackInfo") == true })
    let asked = try #require(try JSONSerialization.jsonObject(with: info.httpBody ?? Data()) as? [String: Any])
    #expect(asked["StartTimeTicks"] as? Int == 5_950_000_000)
    await model.stop()
    #expect(posted("/Sessions/Playing/Progress").count == 2)
    let stopped = try #require(posted("/Sessions/Playing/Stopped").first)
    let body = try #require(try JSONSerialization.jsonObject(with: stopped.httpBody ?? Data()) as? [String: Any])
    #expect(body["PositionTicks"] as? Int == 5_950_000_000 && body["PlayMethod"] as? String == "DirectStream")
    #expect(model.player == nil)
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
}

/// The server is asked for the tracks the defaults pick, and told -1 for no subtitles, so it never burns one in.
@MainActor @Test func asksForChosenTracks() async throws {
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)")))
    let streams = [
        MediaStream(type: "Video", index: 0, codec: "hevc"), MediaStream(type: "Audio", index: 1, codec: "eac3", language: "eng", channels: 6, isDefault: true),
        MediaStream(type: "Subtitle", index: 2, codec: "subrip", language: "eng"),
    ]
    let withTracks = PlayableCopy(serverID: "s1", serverName: "home", itemID: "i1", source: MediaSource(id: "m1", container: "mkv", mediaStreams: streams))
    func asked() async throws -> [String: Any] {
        let (client, transport) = client(nil)
        let model = PlayerModel(copy: withTracks, client: client, start: .resume(nil), prefs: prefs, makePlayer: noMedia)
        await model.start()
        let info = try #require(transport.requests.first { $0.url?.path.hasSuffix("/PlaybackInfo") == true })
        return try #require(try JSONSerialization.jsonObject(with: info.httpBody ?? Data()) as? [String: Any])
    }
    let off = try await asked()
    #expect(off["AudioStreamIndex"] as? Int == 1 && off["SubtitleStreamIndex"] as? Int == -1)
    prefs.subtitlesOn = true
    #expect(try await asked()["SubtitleStreamIndex"] as? Int == 2)
}

/// 4K HDR the server would convert: alone, it asks first and opens only on Play in SDR; with an SDR copy beside it,
/// that copy plays instead.
@MainActor @Test func hdrGuard() async throws {
    let hdr = MediaStream(type: "Video", index: 0, codec: "hevc", videoRange: "HDR", videoRangeType: "DOVI", width: 3840, height: 2160)
    let uhd = PlayableCopy(serverID: "s2", serverName: "edinburgh", itemID: "i1", source: MediaSource(id: "m1", container: "mkv", mediaStreams: [hdr]))
    let sdr = MediaStream(type: "Video", index: 0, codec: "h264", videoRange: "SDR", videoRangeType: "SDR", width: 1920, height: 1080)
    let hd = PlayableCopy(serverID: "s1", serverName: "home", itemID: "i9", source: MediaSource(id: "m9", container: "mkv", mediaStreams: [sdr]))
    let (client, _) = client("playbackinfo-transcode.json")
    let alone = PlayerModel(copy: uhd, client: client, start: .resume(nil), makePlayer: noMedia)
    await alone.start()
    // No subtitles are on and nothing limits it: the file's format is why, and the question says so (it blamed
    // subtitles whatever the reason).
    #expect(alone.question == "edinburgh has to re-encode this video in SDR for this Mac. Play in SDR?")
    #expect(alone.player == nil)
    // As the alert does it: closing it first, then its button's action (closing used to decline).
    alone.asking = false
    await alone.acceptSDR()
    #expect(alone.player != nil && alone.question == nil && !alone.ended)
    await alone.stop()
    let paired = PlayerModel(copy: uhd, client: client, start: .resume(600 * 10_000_000), alternatives: [hd], makePlayer: noMedia)
    await paired.start()
    #expect(paired.fallback == PlayerModel.Fallback(copy: hd, reason: "The 4K HDR copy would lose HDR.", start: .resume(600 * 10_000_000),
        tracks: TrackChoice(audio: nil, subtitle: -1)))
    #expect(paired.player == nil)
    // One that gave way to this copy already isn't gone back to: with no other left, it asks.
    let last = PlayerModel(copy: uhd, client: client, start: .resume(nil), alternatives: [hd], tried: [hd.id], makePlayer: noMedia)
    await last.start()
    #expect(last.fallback == nil && last.question == "edinburgh has to re-encode this video in SDR for this Mac. Play in SDR?")
    await last.stop()
}

/// Leaving with the server gone: the picture goes at once, not after the stopped report times out.
@MainActor @Test func stopTearsDownBeforeReporting() async throws {
    // The server that went away: the stopped report hangs until the test lets it go.
    let gate = DispatchSemaphore(value: 0)
    let transport = FakeTransport { request in
        if request.url?.path.hasSuffix("/PlaybackInfo") == true { return (200, Fixture.data("playbackinfo-remux.json")) }
        if request.url?.path == "/Sessions/Playing/Stopped" { gate.wait() }
        return (204, Data())
    }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T",
        userID: "u1", transport: transport)
    let model = PlayerModel(
        copy: copy, client: client, start: .resume(nil), sleep: { _ in try await Task.sleep(for: .seconds(3600)) }, makePlayer: noMedia)
    await model.start()
    #expect(model.player != nil)
    let stopping = Task { await model.stop() }
    // Gone while the report still hangs: a clock bound here failed whenever the suite was busy.
    await waitUntil { model.player == nil }
    #expect(model.player == nil)
    // Whoever asks again (Home, before it asks the servers where things stand) waits for that same report.
    let told = Counter()
    let again = Task {
        await model.stop()
        _ = told.next()
    }
    try await Task.sleep(for: .milliseconds(60))
    #expect(told.next() == 1, "the second stop returned while the report still hung")
    gate.signal()
    await stopping.value
    await again.value
    #expect(transport.requests.filter { $0.url?.path == "/Sessions/Playing/Stopped" }.count == 1)
}

/// A stream that breaks off says so in Kinofin's words, never the system's error text.
@MainActor @Test func brokenStreamIsSaidPlainly() async throws {
    let (client, _) = client("playbackinfo-remux.json")
    let model = PlayerModel(
        copy: copy, client: client, start: .resume(nil), sleep: { _ in try await Task.sleep(for: .seconds(3600)) }, makePlayer: noMedia)
    await model.start()
    model.streamFailed()
    #expect(model.error == "\(copy.serverName) couldn’t send this video.")
    await model.stop()
}

/// A pressed three times quickly: one reload, of the last choice, not three racing ones.
@MainActor @Test func quickTrackPressesReloadOnce() async throws {
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)")))
    let (client, transport) = client("playbackinfo-remux.json")
    let model = PlayerModel(
        copy: copy, client: client, start: .resume(nil), prefs: prefs,
        sleep: { wait in try await Task.sleep(for: wait == PlayerModel.trackSettle ? .milliseconds(30) : .seconds(3600)) },
        makePlayer: noMedia)
    await model.start()
    func asked() -> [URLRequest] { transport.requests.filter { $0.url?.path.hasSuffix("/PlaybackInfo") == true } }
    let opened = asked().count
    model.select(audio: 1)
    model.select(audio: 2)
    model.select(audio: 1)
    await waitUntil { asked().count > opened }
    try await Task.sleep(for: .milliseconds(200))
    #expect(asked().count == opened + 1)
    let body = try #require(try JSONSerialization.jsonObject(with: asked().last?.httpBody ?? Data()) as? [String: Any])
    #expect(body["AudioStreamIndex"] as? Int == 1)
    await model.stop()
}

@MainActor @Test func switchingConvertedAudioOpensAVPlayerOnTheEnglishRendition() async throws {
    let (client, transport) = client("playbackinfo-remux.json")
    let prefs = try settings()
    prefs.audioLanguage = "por"
    let streams = [
        MediaStream(type: "Audio", index: 2, language: "por", isDefault: true),
        MediaStream(type: "Audio", index: 1, language: "eng"),
    ]
    var source = copy.source
    source.mediaStreams = streams
    let title = PlayableCopy(serverID: copy.serverID, serverName: copy.serverName, itemID: copy.itemID, source: source)
    var opened: [URL] = []
    let model = PlayerModel(copy: title, client: client, start: .resume(nil), prefs: prefs,
        sleep: { if $0 != PlayerModel.trackSettle { try await parked($0) } },
        makePlayer: { opened.append($0); return AVPlayer() }, mpv: nil)
    await model.start()
    #expect(model.audioIndex == 2)
    model.select(audio: 1)
    await waitUntil { opened.count == 2 && prefs.audioLanguage == "eng" }
    #expect(try lastAsked(transport)["AudioStreamIndex"] as? Int == 1)
    let url = try #require(opened.last)
    #expect(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "AudioStreamIndex" }?.value == "1")
    await model.stop()
}

/// Each skip shows how far it went; quick skips one way add up, the other way starts again (owner: seeking showed
/// nothing, 2026-12-01).
@MainActor @Test func skipsAddUpWhileQuick() {
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: FakeTransport { _ in (204, Data()) })
    let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: "m1", source: MediaSource(id: "m1", container: "mp4"))
    let model = PlayerModel(copy: copy, client: client, start: .resume(nil), makePlayer: { _ in AVPlayer() })
    model.seek(by: 5)
    model.seek(by: 5)
    model.seek(by: 5)
    #expect(model.nudge?.seconds == 15)
    model.seek(by: -5)
    #expect(model.nudge?.seconds == -5)
}

// MARK: Quality

/// A server holding one 70 Mbit/s remux, and the limit each PlaybackInfo was asked under.
private func remux() -> (JellyfinClient, FakeTransport) {
    let transport = FakeTransport { request in
        if request.url?.path.hasSuffix("/PlaybackInfo") == true {
            let source = #"{"Id":"m1","Container":"mkv","Bitrate":70000000,"TranscodingUrl":"/videos/i1/master.m3u8?VideoCodec=copy&MediaSourceId=m1"}"#
            return (200, Data(#"{"MediaSources":[\#(source)],"PlaySessionId":"ps1"}"#.utf8))
        }
        return (204, Data())
    }
    return (
        JellyfinClient(
            baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T",
            userID: "u1", transport: transport),
        transport
    )
}

private func limits(_ transport: FakeTransport) -> [Int] { limits(transport.requests) }

private func limits(_ requests: [URLRequest]) -> [Int] {
    requests.filter { $0.url?.path.hasSuffix("/PlaybackInfo") == true }.compactMap { request in
        let body = try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
        return (body?["DeviceProfile"] as? [String: Any])?["MaxStreamingBitrate"] as? Int
    }
}

private func settings(_ quality: Quality? = nil) throws -> Preferences {
    let defaults = try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)"))
    if let quality { defaults.set(quality.stored, forKey: Preferences.Key.maxBitrate.rawValue) }
    return Preferences(defaults: defaults)
}

private let parked: @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3600)) }

/// Original, the default, asks once and plays the file as it is; a limit from Settings applies only to a conversion,
/// and this file is sent as it is.
@MainActor @Test func originalAsksOnce() async throws {
    func play(_ quality: Quality?) async throws -> ([Int], Int?) {
        let (client, transport) = remux()
        let model = PlayerModel(copy: copy, client: client, start: .resume(nil), prefs: try settings(quality), sleep: parked, makePlayer: noMedia)
        await model.start()
        #expect(model.error == nil && model.player != nil)
        await model.stop()
        return (limits(transport), model.limit)
    }
    #expect(try await play(nil) == ([120_000_000], nil))
    #expect(try await play(.limit(8_000_000)) == ([120_000_000], nil))
}

/// The second starved wait lowers quality. The wait from a seek does not count.
@MainActor @Test func aRealStutterLowersQuality() async throws {
    let (client, transport) = remux()
    let model = PlayerModel(copy: copy, client: client, start: .resume(600 * PlaybackClock.tick),
        prefs: try settings(), sleep: parked, makePlayer: noMedia)
    var carried: [Quality?] = []
    model.onQuality = { carried.append($0) }
    await model.start()
    model.noteStall(true)
    model.noteStall(false)
    model.seek(to: 595)
    model.noteStall(true)
    model.noteStall(false)
    #expect(limits(transport) == [120_000_000])
    model.noteStall(true)
    await waitUntil { model.limit == 60_000_000 }
    #expect(limits(transport) == [120_000_000, 60_000_000])
    #expect(model.qualityTitle == "60 Mbps" && model.picked == nil && carried.isEmpty)
    #expect(try lastAsked(transport)["StartTimeTicks"] as? Int64 == 595 * PlaybackClock.tick)
    await model.stop()
}

@MainActor @Test func theAutomaticLimitFitsTheRememberedRate() async throws {
    let (client, transport) = remux()
    let prefs = try settings()
    prefs.rememberStreamRate(5_000_000, for: "s1")
    prefs.declineStartOffer("s1/i1")
    let model = PlayerModel(copy: copy, client: client, start: .resume(nil), prefs: prefs, sleep: parked, makePlayer: noMedia)
    await model.start()
    model.noteStall(true)
    model.noteStall(false)
    model.noteStall(true)
    await waitUntil { model.limit == 4_000_000 }
    #expect(limits(transport) == [120_000_000, 4_000_000])
    await model.stop()
}

/// An offer at the start remains a manual pick, carried into what Up Next plays.
@MainActor @Test func acceptingTheOfferSwitchesLikeTheMenu() async throws {
    let (client, transport) = remux()
    let prefs = try settings()
    prefs.rememberStreamRate(5_000_000, for: "s1")
    var told: [Quality?] = []
    let model = PlayerModel(copy: copy, client: client, start: .resume(nil), prefs: prefs, sleep: parked, makePlayer: noMedia)
    model.onQuality = { told.append($0) }
    await model.start()
    let offer = try #require(model.keepUp)
    await model.take(offer)
    #expect(limits(transport) == [120_000_000, 4_000_000] && model.limit == 4_000_000 && model.keepUp == nil)
    #expect(model.quality == .limit(4_000_000) && model.qualityTitle == "4 Mbps" && told == [.limit(4_000_000)])
    await model.stop()
}

/// Closing a start offer keeps it away the next time this title opens.
@MainActor @Test func aDeclinedOfferStaysAway() async throws {
    let (client, transport) = remux()
    let prefs = try settings()
    prefs.rememberStreamRate(5_000_000, for: "s1")
    let first = PlayerModel(copy: copy, client: client, start: .resume(nil), prefs: prefs, sleep: parked, makePlayer: noMedia)
    await first.start()
    #expect(first.keepUp != nil)
    first.closeOffer()
    await first.stop()
    let second = PlayerModel(copy: copy, client: client, start: .resume(nil), prefs: prefs, sleep: parked, makePlayer: noMedia)
    await second.start()
    #expect(second.keepUp == nil && limits(transport) == [120_000_000, 120_000_000])
    await second.stop()
}

/// Taken while a wait is still going, the offer doesn't come back for the stream it is leaving while the server
/// answers for the new one: the card would offer what is already playing, and its button would do nothing.
@MainActor @Test func anOfferTakenStaysTaken() async throws {
    let (_, base) = remux()
    let transport = FakeTransport { request in
        if limits([request]) == [4_000_000] { Thread.sleep(forTimeInterval: 0.3) }
        return try base.handle(request)
    }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T",
        userID: "u1", transport: transport)
    let prefs = try settings()
    prefs.rememberStreamRate(5_000_000, for: "s1")
    let model = PlayerModel(
        copy: copy, client: client, start: .resume(nil), prefs: prefs,
        sleep: { try await Task.sleep(for: $0 == KeepUpOffer.longStall ? .milliseconds(100) : .seconds(3600)) }, makePlayer: noMedia)
    await model.start()
    let offer = try #require(model.keepUp)
    model.noteStall(false)
    model.noteStall(true)
    await model.take(offer)
    #expect(model.limit == 4_000_000 && model.keepUp == nil)
    await model.stop()
}

/// 2026-12-05: Severance's opening wait and a resume from pause 40 s later lowered it at once, Atmos and all. Neither
/// says anything about the link; nor does a short wait with video still loaded.
@MainActor @Test func theSeveranceEveningLowersNothing() async throws {
    let (client, transport) = remux()
    let model = PlayerModel(
        copy: copy, client: client, start: .resume(nil), prefs: try settings(),
        sleep: { if $0 != KeepUpOffer.longStall { try await Task.sleep(for: .seconds(3600)) } }, makePlayer: noMedia)
    await model.start()
    model.noteStall(true, .start)
    model.noteStall(false)
    model.noteStall(true, .start)
    model.noteStall(false)
    model.noteStall(true, .cautious)
    model.noteStall(false)
    try await Task.sleep(for: .milliseconds(50))
    #expect(limits(transport) == [120_000_000] && model.keepUp == nil)
    await model.stop()
}

/// A new stream starts as the first did: its first wait is the server starting it, not the link falling behind.
@MainActor @Test func aWaitAfterASwapIsAStart() async throws {
    let (client, _) = remux()
    let model = PlayerModel(copy: copy, client: client, start: .resume(nil), prefs: try settings(), sleep: parked, makePlayer: noMedia)
    await model.start()
    model.lastStatus = .playing
    #expect(AutomaticKeepUp.wait(afterPlaying: model.lastStatus == .playing, ahead: 0) == .starved)
    await model.choose(.limit(8_000_000))
    #expect(AutomaticKeepUp.wait(afterPlaying: model.lastStatus == .playing, ahead: 0) == .start)
    await model.stop()
}

/// One wait while playing that goes on for five seconds is enough.
@MainActor @Test func aLongWaitLowersQualityToo() async throws {
    let (client, transport) = remux()
    let model = PlayerModel(
        copy: copy, client: client, start: .resume(nil), prefs: try settings(),
        sleep: { if $0 != KeepUpOffer.longStall { try await Task.sleep(for: .seconds(3600)) } }, makePlayer: noMedia)
    await model.start()
    model.noteStall(true, .cautious)
    await waitUntil { model.limit == 60_000_000 }
    #expect(limits(transport) == [120_000_000, 60_000_000])
    await model.stop()
}

// MARK: Quality menu

/// Original, then the limits under what the copy weighs (one over it would send the original again). Under an HDR
/// copy each limit means a conversion to SDR, and says so. There is no Auto.
@Test func qualityMenuRows() {
    func titles(_ bitrate: Int?, hdr: Bool = false, current: Quality = .original) -> [String] {
        QualityRow.rows(bitrate: bitrate, hdr: hdr, current: current).map(\.title)
    }
    #expect(titles(30_000_000) == ["Original", "20 Mbps", "12 Mbps", "8 Mbps", "4 Mbps", "2 Mbps"])
    #expect(
        titles(70_000_000, hdr: true)
            == ["Original", "40 Mbps, SDR", "20 Mbps, SDR", "12 Mbps, SDR", "8 Mbps, SDR", "4 Mbps, SDR", "2 Mbps, SDR"])
    #expect(titles(3_000_000) == ["Original", "2 Mbps"])
    // Settings' 15 Mbps isn't one of the menu's: it gets a row, so the menu shows it checked.
    #expect(titles(30_000_000, current: .limit(15_000_000)).contains("15 Mbps"))
    let fitted = QualityRow.rows(bitrate: 30_000_000, hdr: false, current: .limit(8_005_484))
    #expect(fitted.filter { $0.title == "8 Mbps" }.map(\.quality) == [.limit(8_005_484)])
    #expect(QualityRow.rows(bitrate: nil, hdr: false, current: .original).count == 7)
}

private let tracked = PlayableCopy(
    serverID: "s1", serverName: "home", itemID: "i1",
    source: MediaSource(
        id: "m1", container: "mkv",
        mediaStreams: [
            MediaStream(type: "Video", index: 0, codec: "hevc"),
            MediaStream(type: "Audio", index: 1, codec: "eac3", language: "eng", channels: 6, isDefault: true),
            MediaStream(type: "Subtitle", index: 2, codec: "subrip", language: "eng"),
        ],
        bitrate: 70_000_000))

private func lastAsked(_ transport: FakeTransport) throws -> [String: Any] {
    let info = try #require(transport.requests.last { $0.url?.path.hasSuffix("/PlaybackInfo") == true })
    return try #require(try JSONSerialization.jsonObject(with: info.httpBody ?? Data()) as? [String: Any])
}

/// A limit picked while watching asks the server for that bitrate from where playback is, with the same tracks, in
/// a new player that takes over (the old one's picture stays until then). The pick is told, so Up Next keeps it,
/// and the info panel says it.
@MainActor @Test func pickingALimitRestartsWhereItWas() async throws {
    let (client, transport) = remux()
    let prefs = try settings()
    prefs.subtitlesOn = true
    var told: [Quality?] = []
    let model = PlayerModel(
        copy: tracked, client: client, start: .resume(600 * 10_000_000), prefs: prefs, sleep: parked,
        makePlayer: noMedia)
    model.onQuality = { told.append($0) }
    await model.start()
    #expect(model.quality == .original && model.qualityTitle == "Original")
    let first = model.player
    await model.choose(.limit(8_000_000))
    let asked = try lastAsked(transport)
    #expect((asked["DeviceProfile"] as? [String: Any])?["MaxStreamingBitrate"] as? Int == 8_000_000)
    #expect(asked["StartTimeTicks"] as? Int == 5_950_000_000)
    #expect(asked["AudioStreamIndex"] as? Int == 1 && asked["SubtitleStreamIndex"] as? Int == 2)
    #expect(model.player != nil && model.player !== first && model.limit == 8_000_000)
    #expect(model.quality == .limit(8_000_000) && model.qualityTitle == "8 Mbps" && told == [.limit(8_000_000)])
    #expect(transport.requests.contains { $0.url?.path == "/Sessions/Playing/Stopped" })
    // The same choice again changes nothing.
    await model.choose(.limit(8_000_000))
    #expect(limits(transport) == [120_000_000, 8_000_000])
    await model.stop()
}

/// The pick carries into the next title Up Next opens: asked for under it at once, Settings untouched.
@MainActor @Test func aPickCarriesIntoTheNextTitle() async throws {
    let (client, transport) = remux()
    let prefs = try settings()
    let model = PlayerModel(
        copy: copy, client: client, start: .resume(nil), prefs: prefs, quality: .limit(4_000_000), sleep: parked, makePlayer: noMedia)
    await model.start()
    #expect(limits(transport) == [4_000_000] && model.limit == 4_000_000 && prefs.quality == .original)
    await model.stop()
}

/// An HDR copy under a picked limit converts to SDR without asking again: its row said so. Original picked back plays
/// the HDR copy as it is.
@MainActor @Test func aPickedLimitOnHDRIsTheChoice() async throws {
    let (client, transport) = squeezable()
    let model = PlayerModel(copy: hdrCopy, client: client, start: .resume(nil), prefs: try settings(), sleep: parked, makePlayer: noMedia)
    await model.start()
    #expect(model.qualityRows.dropFirst().allSatisfy { $0.title.hasSuffix(", SDR") })
    await model.choose(.limit(8_000_000))
    #expect(model.question == nil && model.fallback == nil && model.limit == 8_000_000 && model.method == .transcode)
    await model.choose(.original)
    #expect(limits(transport).last == 120_000_000 && model.limit == nil && model.question == nil)
    await model.stop()
}

/// A manual pick disables automatic step-down.
@MainActor @Test func stallsUnderAPick() async throws {
    let (client, transport) = remux()
    let model = PlayerModel(copy: copy, client: client, start: .resume(nil), prefs: try settings(), sleep: parked, makePlayer: noMedia)
    await model.start()
    await model.choose(.limit(20_000_000))
    model.noteStall(true)
    model.noteStall(false)
    model.noteStall(true)
    await Task.yield()
    #expect(limits(transport) == [120_000_000, 20_000_000] && model.qualityTitle == "20 Mbps")
    await model.stop()
}

/// Original chosen while it is already checked is a pick too: nothing reloads, and stalls no longer lower it.
@MainActor @Test func pickingTheCheckedQualityHoldsIt() async throws {
    let (client, transport) = remux()
    var told: [Quality?] = []
    let model = PlayerModel(
        copy: copy, client: client, start: .resume(nil), prefs: try settings(), sleep: parked, makePlayer: noMedia)
    model.onQuality = { told.append($0) }
    await model.start()
    await model.choose(.original)
    #expect(model.picked == .original && told == [.original])
    model.noteStall(true)
    model.noteStall(false)
    model.noteStall(true)
    for _ in 0..<20 { await Task.yield() }
    #expect(limits(transport) == [120_000_000] && model.qualityTitle == "Original")
    await model.stop()
}

/// Up Next's player has opened by the time the last one's picture has faded and it stops: the note stays the new one's,
/// for a crash report, and is marked closed only when the new one closes.
@MainActor @Test func theLastPlayerDoesNotCloseTheNextOnesNote() async throws {
    let (client, _) = remux()
    let prefs = try settings()
    func player() -> PlayerModel {
        PlayerModel(copy: copy, client: client, start: .resume(nil), prefs: prefs, sleep: parked, makePlayer: noMedia)
    }
    let (first, next) = (player(), player())
    await first.start()
    await next.start()
    await first.stop()
    let playing = try #require(DiagnosticsReport.lastPlay(in: prefs.defaults))
    #expect(playing.closed == nil)
    await next.stop()
    #expect(DiagnosticsReport.lastPlay(in: prefs.defaults)?.closed == true)
}

/// A limit carried in from the title before (Up Next, a queue) never costs an HDR copy its HDR: no row here said
/// SDR. It plays as Settings has it; the next SDR title still gets the pick.
@MainActor @Test func aCarriedPickNeverCostsHDR() async throws {
    let (client, transport) = squeezable()
    let model = PlayerModel(
        copy: hdrCopy, client: client, start: .resume(nil), prefs: try settings(), quality: .limit(8_000_000), sleep: parked,
        makePlayer: noMedia)
    await model.start()
    #expect(!limits(transport).contains(8_000_000) && model.method != .transcode && model.limit == nil)
    #expect(model.qualityTitle == "Original" && model.question == nil)
    await model.stop()
}

/// Settings' limit only caps a conversion: on a file the server sends as it is, the menu checks Original, not a
/// limit (on HDR, one that says SDR) that isn't playing. Picking the limit then applies it.
@MainActor @Test func anUnusedSettingsLimitReadsOriginal() async throws {
    let (client, transport) = squeezable()
    let model = PlayerModel(
        copy: hdrCopy, client: client, start: .resume(nil), prefs: try settings(.limit(8_000_000)), sleep: parked, makePlayer: noMedia)
    await model.start()
    #expect(model.limit == nil && model.method != .transcode && model.qualityTitle == "Original")
    await model.choose(.limit(8_000_000))
    #expect(limits(transport).last == 8_000_000 && model.limit == 8_000_000 && model.qualityTitle == "8 Mbps, SDR")
    await model.stop()
}

// MARK: Speed and chapters

/// Speed moves a step at a time between half and double, Normal Speed goes back, and what a show was left at is
/// what its next episode starts at. Another title starts at normal.
@MainActor @Test func speedStepsAndIsRememberedForTheShow() throws {
    let prefs = try settings()
    let (client, _) = remux()
    func episode(_ id: String, show: String) -> BaseItem {
        var item = BaseItem(id: id, name: id, serverID: "s1", type: "Episode")
        item.seriesID = show
        return item
    }
    let first = PlayerModel(copy: copy, client: client, start: .resume(nil), item: episode("e1", show: "t1"), prefs: prefs, makePlayer: noMedia)
    #expect(first.speed == 1 && PlaybackClock.speedLabel(first.speed) == "1×")
    first.perform(.speed(1))
    #expect(first.speed == 1.25 && PlaybackClock.speedLabel(first.speed) == "1.25×")
    for _ in 0..<9 { first.perform(.speed(1)) }
    #expect(first.speed == 2)
    for _ in 0..<9 { first.perform(.speed(-1)) }
    #expect(first.speed == 0.5 && PlaybackClock.speedLabel(first.speed) == "0.5×")
    first.perform(.normalSpeed)
    #expect(first.speed == 1)
    first.perform(.speed(1))
    first.perform(.speed(1))
    #expect(PlayerModel(copy: copy, client: client, start: .resume(nil), item: episode("e2", show: "t1"), prefs: prefs, makePlayer: noMedia).speed == 1.5)
    #expect(PlayerModel(copy: copy, client: client, start: .resume(nil), item: episode("e9", show: "t2"), prefs: prefs, makePlayer: noMedia).speed == 1)
}

/// Next Chapter goes to the next chapter's start. Previous Chapter goes back to this one's start, or, within three
/// seconds of it, to the one before, as a CD's button does. Past either end, nothing.
@Test func chapterKeysJump() {
    let chapters: [Double] = [300, 900, 1500]
    #expect(PlaybackClock.chapterTarget(from: 100, chapters: chapters, direction: 1) == 300)
    #expect(PlaybackClock.chapterTarget(from: 900, chapters: chapters, direction: 1) == 1500)
    #expect(PlaybackClock.chapterTarget(from: 1600, chapters: chapters, direction: 1) == nil)
    #expect(PlaybackClock.chapterTarget(from: 1000, chapters: chapters, direction: -1) == 900)
    #expect(PlaybackClock.chapterTarget(from: 902, chapters: chapters, direction: -1) == 300)
    // Before the first mark the film's own start is the chapter.
    #expect(PlaybackClock.chapterTarget(from: 301, chapters: chapters, direction: -1) == 0)
    #expect(PlaybackClock.chapterTarget(from: 100, chapters: chapters, direction: -1) == 0)
    #expect(PlaybackClock.chapterTarget(from: 100, chapters: [], direction: 1) == nil)
}

// MARK: A stream that breaks off

/// A stream that breaks off once it was playing is asked for again from where it is, saying only that Kinofin is
/// reconnecting: the server's converter dying, or a connection dropped, used to close the player with a card. A server
/// whose streams keep breaking there is given up after three, and says so.
@MainActor @Test func aBrokenStreamIsAskedForAgain() async throws {
    let (client, transport) = remux()
    let model = PlayerModel(
        copy: copy, client: client, start: .resume(nil), prefs: try settings(.original),
        sleep: { if $0 != PlayerSessionRules.retryInterval { try await Task.sleep(for: .seconds(3600)) } },
        makePlayer: noMedia)
    await model.start()
    #expect(limits(transport).count == 1)
    for stream in 1...3 {
        model.streamFailed(.interruptedPlayback)
        #expect(model.notice == NowPlayingPresentation.reconnecting)
        await waitUntil { model.notice == nil }
        #expect(limits(transport).count == stream + 1 && model.error == nil && model.player != nil)
    }
    model.streamFailed(.interruptedPlayback)
    #expect(model.error == "Lost the connection to \(copy.serverName).")
    await model.stop()
}

/// An end well short of the file's length is a stream that stopped coming, not the end of the film.
@Test func anEndShortOfTheLengthIsNotTheEnd() {
    #expect(PlayerSessionRules.endsEarly(at: 1800, runtime: 7200))
    #expect(!PlayerSessionRules.endsEarly(at: 7185, runtime: 7200))
    // A length nobody knows can't be fallen short of.
    #expect(!PlayerSessionRules.endsEarly(at: 1800, runtime: 0))
}

// MARK: Nothing costs HDR by itself

/// The server makes a film from the place it goes on at, not from 0:00 first, as on the iPhone (`PhoneAVPlayerTests`).
@MainActor @Test func aConvertedFilmBeginsWhereItGoesOn() async throws {
    let segments = (0..<3).map { "#EXTINF:60.0, nodesc\nhls1/main/\($0).mp4?a=1\n" }.joined()
    let source = #"{"Id":"m1","RunTimeTicks":1800000000,"TranscodingUrl":"/videos/i1/master.m3u8?VideoCodec=h264"}"#
    let transport = FakeTransport { request in
        switch request.url?.lastPathComponent {
        case "PlaybackInfo": (200, Data(#"{"MediaSources":[\#(source)],"PlaySessionId":"ps1"}"#.utf8))
        case "master.m3u8": (200, Data("#EXTM3U\nmain.m3u8?a=1\n".utf8))
        case "main.m3u8": (200, Data(("#EXTM3U\n" + segments).utf8))
        default: (206, Data([0]))
        }
    }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: transport)
    let model = PlayerModel(
        copy: copy, client: client, start: .resume(150 * 10_000_000), prefs: try settings(), sleep: parked,
        makePlayer: noMedia)
    await model.start()
    func begun() -> [String?] { transport.requests.map(\.url).filter { $0?.pathExtension == "mp4" }.map(\.?.lastPathComponent) }
    await waitUntil { !begun().isEmpty }
    #expect(begun() == ["2.mp4"])
    await model.stop()
}

/// A server that sends the file as it is when nothing limits it, and converts it under a limit the file is over.
private func squeezable() -> (JellyfinClient, FakeTransport) {
    let transport = FakeTransport { request in
        guard request.url?.path.hasSuffix("/PlaybackInfo") == true else { return (204, Data()) }
        let body = try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
        let limit = (body?["DeviceProfile"] as? [String: Any])?["MaxStreamingBitrate"] as? Int ?? .max
        let video = limit < 70_000_000 ? "h264" : "copy"
        let source = #"{"Id":"m1","Container":"mkv","Bitrate":70000000,"TranscodingUrl":"/videos/i1/master.m3u8?VideoCodec=\#(video)&MediaSourceId=m1"}"#
        return (200, Data(#"{"MediaSources":[\#(source)],"PlaySessionId":"ps1"}"#.utf8))
    }
    return (
        JellyfinClient(
            baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T",
            userID: "u1", transport: transport),
        transport
    )
}

private let hdrCopy = PlayableCopy(
    serverID: "s2", serverName: "edinburgh", itemID: "i1",
    source: MediaSource(
        id: "m1", container: "mkv",
        mediaStreams: [MediaStream(type: "Video", index: 0, codec: "hevc", videoRange: "HDR", videoRangeType: "HDR10", width: 3840, height: 2160)],
        bitrate: 70_000_000))
/// After repeated starvation, an HDR stream can step down on the same copy without waiting for consent.
@MainActor @Test func anHDRTitleStepsDownOnTheSameCopy() async throws {
    let (client, transport) = squeezable()
    let model = PlayerModel(
        copy: hdrCopy, client: client, start: .resume(nil), prefs: try settings(), sleep: parked, makePlayer: noMedia)
    await model.start()
    #expect(limits(transport) == [120_000_000] && model.limit == nil && model.question == nil && model.player != nil)
    model.noteStall(true)
    model.noteStall(false)
    model.noteStall(true)
    await waitUntil { model.limit == 60_000_000 }
    #expect(limits(transport) == [120_000_000, 60_000_000] && model.method == .transcode)
    #expect(model.question == nil && model.fallback == nil && model.qualityTitle == "60 Mbps, SDR")
    await model.stop()
}

// MARK: What a key changed, said

/// Z and X move the subtitles a tenth of a second, the slider's detent, and back again lands exactly on time.
@MainActor @Test func keysStepATenth() throws {
    let (client, _) = remux()
    let model = PlayerModel(copy: copy, client: client, start: .resume(nil), prefs: try settings(), sleep: parked, makePlayer: noMedia)
    let streams = [MediaStream(type: "Subtitle", index: 3, language: "eng")]
    model.freeze(time: 10, duration: 100, buffered: 20, chapters: [], playing: true, streams: streams, audio: nil, subtitle: 3)
    model.perform(.subtitleDelay(1))
    #expect(model.subtitleOffset == 0.1 && model.notice == "Subtitles 100 ms later")
    for _ in 0..<7 { model.perform(.subtitleDelay(-1)) }
    #expect(model.subtitleOffset == -0.6)
    for _ in 0..<6 { model.perform(.subtitleDelay(1)) }
    #expect(model.subtitleOffset == 0 && model.notice == "Subtitles on time")
}

/// Z and X move the subtitles a step and say where they are now; the speed keys say the speed. With subtitles off
/// the delay keys do nothing.
@MainActor @Test func aKeysChangeIsSaid() throws {
    let (client, _) = remux()
    let model = PlayerModel(copy: copy, client: client, start: .resume(nil), prefs: try settings(), sleep: parked, makePlayer: noMedia)
    let streams = [MediaStream(type: "Audio", index: 1, language: "eng"), MediaStream(type: "Subtitle", index: 3, language: "eng")]
    model.freeze(time: 10, duration: 100, buffered: 20, chapters: [], playing: true, streams: streams, audio: 1, subtitle: nil)
    model.perform(.subtitleDelay(1))
    #expect(model.subtitleOffset == 0 && model.notice == nil)
    model.freeze(time: 10, duration: 100, buffered: 20, chapters: [], playing: true, streams: streams, audio: 1, subtitle: 3)
    model.perform(.subtitleDelay(1))
    model.perform(.subtitleDelay(1))
    #expect(model.notice == "Subtitles 200 ms later")
    model.perform(.subtitleDelay(-2))
    #expect(model.notice == "Subtitles on time" && model.subtitleOffset == 0)
    model.perform(.speed(1))
    #expect(model.notice == "1.25×")
    model.perform(.normalSpeed)
    #expect(model.notice == "1×")
}

/// French picked in one episode: the next episode of the show starts in French; a film keeps English, the default.
@MainActor @Test func aShowKeepsTheTracksPickedInIt() async throws {
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)")))
    prefs.audioLanguage = "eng"
    let streams = [
        MediaStream(type: "Video", index: 0, codec: "hevc"), MediaStream(type: "Audio", index: 1, codec: "eac3", language: "eng", isDefault: true),
        MediaStream(type: "Audio", index: 2, codec: "eac3", language: "fre"),
    ]
    func episode(_ id: String) -> BaseItem {
        var item = BaseItem(id: id, name: id, serverID: "s1", type: "Episode")
        item.seriesID = "show"
        return item
    }
    func model(_ item: BaseItem) -> (PlayerModel, FakeTransport) {
        let response = Data(#"""
            {"MediaSources":[{"Id":"m1","Container":"mkv","TranscodingUrl":"/Videos/title/master.m3u8?VideoCodec=copy"}],
            "PlaySessionId":"play"}
            """#.utf8)
        let transport = FakeTransport { request in
            request.url?.path.hasSuffix("/PlaybackInfo") == true ? (200, response) : (204, Data())
        }
        let client = JellyfinClient(baseURL: URL(string: "https://server.invalid")!,
            identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T", transport: transport)
        let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: item.id, source: MediaSource(id: "m1", container: "mkv", mediaStreams: streams))
        let model = PlayerModel(
            copy: copy, client: client, start: .resume(nil), item: item, prefs: prefs,
            sleep: { if $0 != PlayerModel.trackSettle { try await parked($0) } }, makePlayer: noMedia, mpv: nil)
        return (model, transport)
    }
    func askedAudio(_ transport: FakeTransport) throws -> Int? {
        let info = try #require(transport.requests.first { $0.url?.path.hasSuffix("/PlaybackInfo") == true })
        return try #require(try JSONSerialization.jsonObject(with: info.httpBody ?? Data()) as? [String: Any])["AudioStreamIndex"] as? Int
    }
    let (first, _) = model(episode("e1"))
    await first.start()
    first.select(audio: 2)
    await waitUntil { prefs.tracks(forShow: SubtitleSync.key(serverID: "s1", seriesID: "show", itemID: "e1")).audioLanguage == "fre" }
    await first.stop()
    let (second, nextAsked) = model(episode("e2"))
    await second.start()
    #expect(try askedAudio(nextAsked) == 2)
    await second.stop()
    let (film, filmAsked) = model(BaseItem(id: "m1", name: "Film", serverID: "s1", type: "Movie"))
    await film.start()
    #expect(try askedAudio(filmAsked) == 1 && prefs.audioLanguage == "eng")
    await film.stop()
}

/// Trakt hears the play start where it resumed and stop where it was left, as a percentage of the title's length.
@MainActor @Test func scrobblesStartAndStop() async throws {
    let (client, _) = client("playbackinfo-remux.json")
    var item = BaseItem(id: "i1", name: "The Long Voyage", serverID: "s1", type: "Movie")
    item.runTimeTicks = 6000 * 10_000_000
    let heard = Heard()
    let prefs = try settings()
    prefs.engineSetting = .mpv
    let engine = FakeEngine()
    let model = PlayerModel(
        copy: copy, client: client, start: .resume(3005 * 10_000_000), item: item, prefs: prefs,
        scrobble: { heard.add("\($0.rawValue) \(Int($1))") },
        sleep: { _ in try await Task.sleep(for: .seconds(3600)) }, makePlayer: noMedia, mpv: { _ in engine })
    await model.start()
    #expect(heard.all.isEmpty)
    engine.send(.landed)
    engine.send(.state(.playing))
    await model.stop()
    #expect(heard.all == ["start 50", "stop 50"])
}

/// The sleep timer paused it; Play pressed outside the model (Picture in Picture's own button) plays on as usual.
@MainActor @Test func playingAgainFromOutsideEndsTheSleep() async throws {
    let (client, _) = client("playbackinfo-remux.json")
    let prefs = try settings()
    prefs.engineSetting = .mpv
    let engine = FakeEngine()
    let model = PlayerModel(
        copy: copy, client: client, start: .resume(nil),
        item: BaseItem(id: "i1", name: "The Long Voyage", serverID: "s1", type: "Movie"), prefs: prefs,
        sleep: { _ in try await Task.sleep(for: .seconds(3600)) }, makePlayer: noMedia, mpv: { _ in engine })
    await model.start()
    engine.send(.landed)
    engine.send(.state(.playing))
    let start = Date.now
    model.setSleepTimer(.minutes(15), now: start)
    model.session.checkSleep(now: start + 900)
    engine.send(.state(.paused))
    #expect(model.session.sleepTimer == nil && !model.isPlaying)
    engine.send(.state(.playing))
    #expect(model.isPlaying)
    await model.stop()
}

private final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var said: [String] = []
    func add(_ s: String) { lock.withLock { said.append(s) } }
    var all: [String] { lock.withLock { said } }
}

/// A stream's subtitles are moved back by what its master playlist says the server stamps on them: 10 s on Jellyfin
/// 12.4, which stamps MPEG-TS's 10 s on fMP4 segments (jellyfin#16647); nothing on a server that names its stamp.
@MainActor @Test func aStreamsSubtitlesAreMovedBackByTheServersLag() async throws {
    func play(_ subtitleQuery: String) async throws -> (Double, Double) {
        let master = """
            #EXTM3U
            #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="English",DEFAULT=YES,FORCED=NO,AUTOSELECT=YES,URI="m1/Subtitles/3/subtitles.m3u8?SegmentLength=30&ApiKey=T\(subtitleQuery)",LANGUAGE="eng"
            #EXT-X-STREAM-INF:BANDWIDTH=3593000,CODECS="avc1.640028,mp4a.40.2",SUBTITLES="subs"
            main.m3u8?MediaSourceId=m1
            """
        let transport = FakeTransport { request in
            if request.url?.path.hasSuffix("/PlaybackInfo") == true { return (200, Fixture.data("playbackinfo-remux.json")) }
            if request.url?.path == "/videos/i1/master.m3u8" { return (200, Data(master.utf8)) }
            return (204, Data())
        }
        let client = JellyfinClient(
            baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T",
            userID: "u1", transport: transport)
        let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)")))
        let model = PlayerModel(copy: copy, client: client, start: .resume(nil), prefs: prefs, sleep: parked, makePlayer: noMedia)
        await model.start()
        await waitUntil { transport.requests.contains { $0.url?.path == "/videos/i1/master.m3u8" } }
        await waitUntil { model.subtitles.serverShift != 0 || !subtitleQuery.isEmpty }
        let shift = model.subtitles.serverShift
        await model.stop()
        return (shift, model.subtitleOffset)
    }
    #expect(try await play("") == (-10, 0))
    #expect(try await play("&VttTimestampMapMpegts=0") == (0, 0))
}

/// Holds every seek until told, its clock still where it was: a stream seeking and loading.
private final class SlowSeeks: AVPlayer {
    var landings: [@Sendable (Bool) -> Void] = []
    var clock = CMTime(seconds: 100, preferredTimescale: 600)
    override func currentTime() -> CMTime { clock }
    override func seek(
        to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime, completionHandler: @escaping @Sendable (Bool) -> Void
    ) { landings.append(completionHandler) }
}

/// A seek moves the timeline to where it goes at once, and it stays there while the player seeks and loads, though
/// the player's clock still says where it was; a second seek takes over the first's. Landed or failed, the clock is
/// the player's again. The server hears the target meanwhile (owner: the timeline didn't move until it loaded).
@MainActor @Test func aSeekHoldsTheTimelineAtItsTarget() async throws {
    let player = SlowSeeks()
    let (client, transport) = client("playbackinfo-remux.json")
    let model = PlayerModel(copy: copy, client: client, start: .resume(nil), prefs: try settings(), sleep: parked, makePlayer: { _ in player })
    await model.start()
    model.tick(player.clock.seconds)
    #expect(model.time == 100)
    model.seek(to: 600)
    model.tick(player.clock.seconds)
    #expect(model.time == 600 && model.isBuffering)
    model.seek(by: 10)
    #expect(model.time == 610)
    // The first, called off by the second, leaves the second's hold.
    player.landings[0](false)
    try await Task.sleep(for: .milliseconds(50))
    model.tick(player.clock.seconds)
    #expect(model.time == 610)
    model.reportNow()
    await waitUntil {
        transport.requests.contains { request in
            guard request.url?.path == "/Sessions/Playing/Progress",
                let body = try? JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
            else { return false }
            return body["PositionTicks"] as? Int64 == 610 * PlaybackClock.tick
        }
    }
    player.clock = CMTime(seconds: 610, preferredTimescale: 600)
    player.landings[1](true)
    try await Task.sleep(for: .milliseconds(50))
    model.tick(611)
    #expect(model.time == 611)
    // A seek that fails lets go too: the player is still where it was.
    model.seek(to: 50)
    player.landings[2](false)
    try await Task.sleep(for: .milliseconds(50))
    model.tick(player.clock.seconds)
    #expect(model.time == 610)
    await model.stop()
}

/// A real file whose seeks are held until told, its clock still where it was, and that notes where each went.
private final class HeldFile: AVPlayer {
    var held = true
    var sought: [Double] = []
    var landings: [@Sendable (Bool) -> Void] = []
    var clock: CMTime?
    override func currentTime() -> CMTime { clock ?? super.currentTime() }
    override func seek(
        to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime, completionHandler: @escaping @Sendable (Bool) -> Void
    ) {
        sought.append(time.seconds)
        if held { landings.append(completionHandler) } else {
            super.seek(to: time, toleranceBefore: toleranceBefore, toleranceAfter: toleranceAfter, completionHandler: completionHandler)
        }
    }
}

/// A new stream (a quality picked, a recovery) while a seek is still loading opens where the seek went: it opened
/// where the old player's clock still was, and the timeline went back there.
@MainActor @Test func aStreamSwappedMidSeekGoesWhereTheSeekWent() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "subtitles.mp4")
    try Fixture.data("subtitles.mp4").write(to: file)
    let old = HeldFile(url: file)
    let next = HeldFile(url: file)
    next.held = false
    var made = 0
    let info = #"{"MediaSources":[{"Id":"m1","Container":"mp4","SupportsDirectPlay":true}],"PlaySessionId":"ps1"}"#
    let transport = FakeTransport { request in
        request.url?.path.hasSuffix("/PlaybackInfo") == true ? (200, Data(info.utf8)) : (204, Data())
    }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: transport)
    let model = PlayerModel(
        copy: copy, client: client, start: .resume(nil), prefs: try settings(.original), sleep: parked,
        makePlayer: { _ in
            made += 1
            return made == 1 ? old : next
        })
    await model.start()
    // The opening seek lands; then the clock stands at 100 while a seek to 300 loads.
    await waitUntil { old.landings.count == 1 }
    try #require(old.landings.count == 1)
    old.landings[0](true)
    old.pause()
    old.clock = CMTime(seconds: 100, preferredTimescale: 600)
    try await Task.sleep(for: .milliseconds(50))
    model.seek(to: 300)
    await model.choose(.limit(4_000_000))
    #expect(model.player === next)
    #expect(next.sought.first == 300)
    // Not back where the old clock stood; the new one may have played on from 300 by now.
    #expect(model.time >= 299.9)
    await model.stop()
}

/// So does one that takes over before the first has shown a picture, as a lighter one does by itself on a slow line.
/// AVPlayer ends a seek at once where nothing has loaded, so none is under way then, and the film went back to where it
/// was to open. `late`: the jump is made once the next stream loads.
@MainActor @Test(arguments: [false, true])
func aJumpBeforeTheFirstPictureIsKeptInTheNextStream(late: Bool) async throws {
    let next = HeldFile(url: try fixtureFile("subtitles.mp4"))
    next.held = late
    var made = 0
    let (client, _) = client("playbackinfo-direct.json")
    let model = PlayerModel(
        copy: copy, client: client, start: .exact(30 * PlaybackClock.tick), prefs: try settings(.original),
        sleep: parked,
        makePlayer: { _ in
            made += 1
            return made == 1 ? AVPlayer() : next
        })
    await model.start()
    if !late {
        model.seek(to: 90)
        for _ in 0..<50 { await Task.yield() }
    }
    let picking = Task { await model.choose(.limit(4_000_000)) }
    if late {
        await waitUntil { next.landings.count == 1 }
        try #require(next.landings.count == 1)
        model.seek(to: 90)
        next.held = false
        next.landings[0](true)
    }
    await picking.value
    #expect(model.player === next && next.sought.last == 90 && model.time >= 89.9)
    await model.stop()
}

/// Another quality picked just as the server hangs: the new stream takes over without having landed, and one that still
/// hasn't in the time a wait gets is asked for again. The picture stood still, with no new try and nothing said. Paused,
/// it waits for nothing until Play is pressed.
@MainActor @Test(arguments: [true, false])
func aStreamThatTakesOverAndNeverLandsIsAskedForAgain(plays: Bool) async throws {
    let (client, transport) = client("playbackinfo-remux.json")
    let model = PlayerModel(
        copy: copy, client: client, start: .resume(nil), prefs: try settings(.original),
        sleep: { if $0 != KeepUpOffer.stallLimit { try await parked($0) } }, makePlayer: noMedia)
    await model.start()
    model.setPlaying(plays)
    await model.choose(.limit(4_000_000))
    if !plays {
        for _ in 0..<100 { await Task.yield() }
        #expect(limits(transport).count == 2 && model.notice == nil)
        model.setPlaying(true)
    }
    await waitUntil { limits(transport).count == 3 && model.notice == NowPlayingPresentation.reconnecting }
    #expect(limits(transport).count == 3 && model.error == nil)
    await model.stop()
}

/// The server went away mid-film: a Progress or Stopped report that can't get through leaves its position waiting,
/// and one that lands leaves nothing waiting.
@MainActor @Test func failedReportQueuesProgress() async throws {
    let away = Away()
    let transport = FakeTransport { request in
        if request.url?.path.hasSuffix("/PlaybackInfo") == true { return (200, Fixture.data("playbackinfo-remux.json")) }
        if away.on, request.url?.path.hasPrefix("/Sessions/Playing/") == true { throw JellyfinError.unreachable }
        return (204, Data())
    }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T",
        userID: "u1", transport: transport)
    var film = BaseItem(id: "i1", name: "The Long Voyage", serverID: "s1", type: "Movie")
    film.runTimeTicks = 7200 * 10_000_000
    let told = Told()
    let ticks = Counter()
    let model = PlayerModel(
        copy: copy, client: client, start: .resume(600 * 10_000_000), item: film,
        reported: { told.add($0) },
        sleep: { _ in if ticks.next() > 1 { try await Task.sleep(for: .seconds(3600)) } }, makePlayer: noMedia)
    await model.start()
    await waitUntil { told.all.count == 1 }
    #expect(told.all == [nil])
    away.on = true
    await model.stop()
    let last = try #require(told.all.last ?? nil)
    guard case .progress(let position, _, false) = last else {
        Issue.record("\(last)")
        return
    }
    #expect(position == 5_950_000_000)
}

private final class Told: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [StateChange.Kind?] = []
    func add(_ kind: StateChange.Kind?) { lock.withLock { list.append(kind) } }
    var all: [StateChange.Kind?] { lock.withLock { list } }
}

private final class Away: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var on: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

/// Closing cancels a Progress report on its way, which HTTPTransport reports as unreachable (URLError.cancelled): the
/// server never went away, so nothing older than the Stopped report is left waiting.
@MainActor @Test func cancelledReportLeavesNothingWaiting() async throws {
    let cut = Away()
    let transport = HangingProgress(
        FakeTransport { request in
            if request.url?.path.hasSuffix("/PlaybackInfo") == true { return (200, Fixture.data("playbackinfo-remux.json")) }
            return (204, Data())
        }, cut: cut)
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T",
        userID: "u1", transport: transport)
    var film = BaseItem(id: "i1", name: "The Long Voyage", serverID: "s1", type: "Movie")
    film.runTimeTicks = 7200 * 10_000_000
    let told = Told()
    let ticks = Counter()
    let model = PlayerModel(
        copy: copy, client: client, start: .resume(600 * 10_000_000), item: film,
        reported: { told.add($0) },
        sleep: { _ in if ticks.next() > 1 { try await Task.sleep(for: .seconds(3600)) } }, makePlayer: noMedia)
    await model.start()
    await waitUntil { transport.hanging.on }
    await model.stop()
    await waitUntil { cut.on }
    try await Task.sleep(for: .milliseconds(200))
    #expect(told.all.compactMap { $0 }.isEmpty, "\(told.all)")
}

/// A Progress report that waits until it is called off, then fails as HTTPTransport fails a cancelled request.
private struct HangingProgress: HTTPTransport {
    let base: FakeTransport
    let cut: Away
    let hanging = Away()
    init(_ base: FakeTransport, cut: Away) { (self.base, self.cut) = (base, cut) }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        if request.url?.path == "/Sessions/Playing/Progress" {
            hanging.on = true
            do { try await Task.sleep(for: .seconds(3600)) } catch {
                cut.on = true
                throw JellyfinError.unreachable
            }
        }
        return try await base.send(request)
    }
}

/// Closing the player says whether the title was watched through (past 90%, or into the credits), once its Stopped
/// report has gone: what Remove Watched Downloads acts on.
@MainActor @Test func endedSaysWhetherItWasWatched() async throws {
    for (resume, finished) in [(Int64(3500), true), (Int64(600), false)] {
        let transport = FakeTransport { request in
            if request.url?.path.hasSuffix("/PlaybackInfo") == true { return (200, Fixture.data("playbackinfo-remux.json")) }
            return (204, Data())
        }
        let client = JellyfinClient(
            baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T",
            userID: "u1", transport: transport)
        var film = BaseItem(id: "i1", name: "The Long Voyage", serverID: "s1", type: "Movie")
        film.runTimeTicks = 3600 * 10_000_000
        let told = Told()
        let ended = Locked<[Bool]>([])
        let ticks = Counter()
        let model = PlayerModel(
            copy: copy, client: client, start: .resume(resume * 10_000_000), item: film,
            reported: { told.add($0) }, ended: { ended.value.append($0) },
            sleep: { _ in if ticks.next() > 1 { try await Task.sleep(for: .seconds(3600)) } }, makePlayer: noMedia)
        await model.start()
        await waitUntil { told.all.count == 1 }
        await model.stop()
        await model.stop()
        #expect(ended.value == [finished], "\(resume)")
    }
}

/// Credits a server says start past any runtime (StartTicks near Int64.max, read before the file's length is known)
/// never trap the report that checks for them.
@MainActor @Test func hugeCreditsNeverTrap() async throws {
    let transport = FakeTransport { request in
        if request.url?.path.hasSuffix("/PlaybackInfo") == true { return (200, Fixture.data("playbackinfo-remux.json")) }
        return (204, Data())
    }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T",
        userID: "u1", transport: transport)
    // No runtime from the server: nothing bounds the segments until the file says how long it is.
    let film = BaseItem(id: "i1", name: "The Long Voyage", serverID: "s1", type: "Movie")
    let told = Told()
    let ended = Locked<[Bool]>([])
    let ticks = Counter()
    let model = PlayerModel(
        copy: copy, client: client, start: .resume(600 * 10_000_000), item: film, reported: { told.add($0) },
        ended: { ended.value.append($0) },
        sleep: { _ in if ticks.next() > 1 { try await Task.sleep(for: .seconds(3600)) } }, makePlayer: noMedia)
    await model.start()
    await waitUntil { told.all.count == 1 }
    let far = Double(Int64.max) / 10_000_000
    model.session.use([MediaSegment(kind: .outro, start: far, end: far + 60)])
    await model.stop()
    #expect(ended.value == [false])
}

// MARK: A download

/// A download in `folder`, played by a model whose engines are stand-ins; each one made is noted in `made`.
@MainActor private final class PlayedDownload {
    let model: PlayerModel
    let transport: FakeTransport
    var engine: FakeEngine? { made.last }
    private(set) var made: [FakeEngine] = []
    private(set) var media: [MPVMedia] = []
    private(set) var stops: [Int64] = []
    private(set) var waiting: [StateChange.Kind?] = []
    let prefs: Preferences

    init(
        _ folder: URL, container: String = "mkv", hdr: Bool = false, engine setting: EngineSetting = .automatic,
        subtitle: Int? = nil, seasons: [Int] = [], prefs: Preferences? = nil
    ) throws {
        let prefs = try prefs ?? Preferences(defaults: #require(testDefaults(suiteName: "played-download-\(UUID().uuidString)")))
        self.prefs = prefs
        prefs.engineSetting = setting
        let store = DownloadStore(root: folder)
        func save(_ item: BaseItem) throws -> Download {
            let m = DownloadManifest(itemID: item.id, serverID: "s1", sourceID: "m1", container: container, total: 1, seriesID: item.seriesID)
            try store.create(m)
            try Data([1]).write(to: store.partURL(m))
            try store.finish(m)
            store.saveItem(item, for: m)
            return Download(manifest: m, bytes: 1, state: .done)
        }
        func item(_ id: String, number: Int? = nil) -> BaseItem {
            var item = BaseItem(id: id, name: "Dune", serverID: "s1", type: number == nil ? .movie : .episode)
            if let number { (item.seriesID, item.parentIndexNumber, item.indexNumber) = ("show", 1, number) }
            item.runTimeTicks = 6_000 * PlaybackClock.tick
            item.chapters = [Chapter(startPositionTicks: 0, name: "One"), Chapter(startPositionTicks: 600 * PlaybackClock.tick, name: "Two")]
            item.mediaSources = [MediaSource(id: "m1", container: container, mediaStreams: [
                MediaStream(type: .video, index: 0, codec: hdr ? "hevc" : "h264", videoRangeType: hdr ? "HDR10" : "SDR"),
                MediaStream(type: .audio, index: 1, codec: "aac"),
                MediaStream(type: .subtitle, index: 2, codec: "subrip", language: "eng"),
            ])]
            return item
        }
        let downloads = try seasons.isEmpty ? [save(item("i1"))] : seasons.map { try save(item("i\($0)", number: $0)) }
        let subs = try store.folder(downloads[0].manifest).appending(path: "subs")
        try FileManager.default.createDirectory(at: subs, withIntermediateDirectories: true)
        try Data("1\n00:00:01,000 --> 00:00:02,000\nHello\n".utf8).write(to: subs.appending(path: "2.eng.srt"))
        let file = SavedFile(store: store, manifest: downloads[0].manifest, among: downloads)
        let played = try #require(file.item), source = try #require(played.mediaSources?.first)
        // Its server is away.
        transport = FakeTransport { _ in throw JellyfinError.unreachable }
        let client = JellyfinClient(
            baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T",
            userID: "u1", transport: transport)
        var make: (MPVMedia) -> any PlaybackEngine = { _ in FakeEngine() }, stop: (Int64) -> Void = { _ in }
        var report: (StateChange.Kind?) -> Void = { _ in }
        model = PlayerModel(
            copy: PlayableCopy(serverID: "s1", serverName: "home", itemID: played.id, source: source), client: client, start: .exact(600 * PlaybackClock.tick),
            item: played, saved: file, prefs: prefs, tracks: (nil, subtitle), reported: { report($0) }, closed: { ticks, _, _ in stop(ticks) },
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) }, makePlayer: noMedia, mpv: { make($0) })
        make = { [weak self] media in
            let engine = FakeEngine(answers: true)
            self?.made.append(engine)
            self?.media.append(media)
            return engine
        }
        stop = { [weak self] in self?.stops.append($0) }
        report = { [weak self] in self?.waiting.append($0) }
    }
}

/// The file is all it needs: no server is asked how to play it, and its tracks, chapters and place are on the disk. mpv
/// opens an MKV even where Settings says AVPlayer, as no server is there to convert it.
@MainActor @Test func aDownloadPlaysFromItsFileAlone() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let played = try PlayedDownload(folder, engine: .avPlayer, subtitle: 2)
    let model = played.model
    await model.start()
    #expect(model.error == nil && model.engineKind == .mpv && model.method == .directPlay)
    #expect(played.media.first?.url.isFileURL == true && played.media.first?.sidecars.keys.sorted() == [2])
    #expect(!played.transport.requests.contains { $0.url?.path.hasSuffix("/PlaybackInfo") == true })
    #expect(model.extras.chapters.map(\.name) == ["One", "Two"])
    // The scene thumbnails aren't saved with it: its server is asked for them.
    await waitUntil { played.transport.requests.contains { $0.url?.path == "/Items/i1" } }
    // A disk's speed isn't its server's, and there is no lighter copy to choose.
    model.noteRate()
    played.engine?.observedBitrate = 900_000_000
    model.noteRate()
    #expect(played.prefs.streamRate(for: "s1") == nil && model.qualityRows.isEmpty)
    await model.choose(.limit(2_000_000))
    #expect(model.notice == "Playing the downloaded copy." && played.made.count == 1)
    // Asked for AVPlayer, which can't open it.
    await model.switchEngine()
    #expect(model.engineKind == .mpv && played.made.count == 1)
    // Picked by name in the Playback menu, the chapter playing goes back to its start.
    model.perform(.to(model.extras.chapters[1].start))
    #expect(model.extras.currentChapter == 1 && played.engine?.seeks.last == 600)
    // Far on the timeline a jump may end some seconds early, close by it may not.
    model.seek(onTimeline: 2_000)
    model.seek(onTimeline: 1_990)
    model.seek(to: 600)
    #expect(played.engine?.seeks.suffix(3) == [2_000, 1_990, 600] && played.engine?.near == [2_000])
    await model.stop()
    // Kept beside the file, and for its server, which is away.
    #expect(played.stops == [600 * PlaybackClock.tick])
    guard case .progress(let ticks, _, let finished)?? = played.waiting.last else { Issue.record("nothing waits for the server"); return }
    #expect(ticks == 600 * PlaybackClock.tick && !finished)
}

/// AVPlayer plays an MP4's file; the subtitles saved beside it are the app's to draw. What it can't open goes to mpv,
/// once, and then the file is at fault, not a server.
@MainActor @Test func aDownloadThatFailsTriesMPVOnce() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let played = try PlayedDownload(folder, container: "mp4", subtitle: 2)
    let model = played.model
    await model.start()
    #expect(model.engineKind == .avPlayer && model.subtitles.file?.map(\.text) == ["Hello"])
    model.streamFailed()
    await waitUntil { played.made.count == 1 }
    #expect(model.engineKind == .mpv && model.error == nil && model.subtitles.file == nil)
    await waitUntil { played.engine?.started != nil }
    played.engine?.send(.failed)
    #expect(model.error == "Couldn’t play the downloaded file." && played.made.count == 1)
    await model.stop()
}

/// The iPhone's question, for this Mac: asked once, and Play Anyway holds for that title.
@MainActor @Test func aDownloadsHDRQuestionIsAskedOnceOnTheMac() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let first = try PlayedDownload(folder, hdr: true)
    await first.model.start()
    #expect(first.model.question == "HDR may not look right on this Mac. Play Anyway?" && first.made.isEmpty)
    #expect(first.model.acceptTitle == "Play Anyway")
    first.model.declineSDR()
    #expect(first.model.ended)
    let again = try PlayedDownload(folder.appending(path: "again"), hdr: true, prefs: first.prefs)
    await again.model.start()
    await again.model.acceptSDR()
    #expect(again.model.engineKind == .mpv && again.made.count == 1)
    await again.model.stop()
    let kept = try PlayedDownload(folder.appending(path: "kept"), hdr: true, prefs: first.prefs)
    await kept.model.start()
    #expect(kept.model.question == nil && kept.made.count == 1)
    await kept.model.stop()
}

/// With no connection Up Next is the next episode when it is here, and nothing when it isn't: never a later one.
@MainActor @Test func aDownloadsUpNextSkipsNoEpisode() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let both = try PlayedDownload(folder, seasons: [1, 2])
    await both.model.start()
    #expect(both.model.next?.id == "i2")
    await both.model.stop()
    let gap = try PlayedDownload(folder.appending(path: "gap"), seasons: [1, 3])
    await gap.model.start()
    #expect(gap.model.episodes.count == 2 && gap.model.next == nil)
    await gap.model.stop()
}
