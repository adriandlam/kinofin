import AVFoundation
import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Synchronization
import Testing

@testable import KinofinUI

private let mbps = 1_000_000

/// An 11 Mbit/s file the server sends as it is.
private let file = PlayableCopy(
    serverID: "s1", serverName: "home", itemID: "i1", source: MediaSource(id: "m1", container: "mkv", bitrate: 11 * mbps))

private func server() -> JellyfinClient {
    let transport = FakeTransport { request in
        guard request.url?.path.hasSuffix("/PlaybackInfo") == true else { return (204, Data()) }
        let source = #"{"Id":"m1","Container":"mkv","Bitrate":11000000,"SupportsDirectPlay":true}"#
        return (200, Data(#"{"MediaSources":[\#(source)],"PlaySessionId":"ps1"}"#.utf8))
    }
    return JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T",
        userID: "u1", transport: transport)
}

private func prefs(_ quality: Quality = .original) throws -> Preferences {
    let defaults = try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)"))
    defaults.set(quality.stored, forKey: Preferences.Key.maxBitrate.rawValue)
    let prefs = Preferences(defaults: defaults)
    prefs.engineSetting = .mpv
    return prefs
}

@MainActor private final class Factory {
    var engine: FakeEngine?
    lazy var make: @MainActor (MPVMedia) -> any PlaybackEngine = { [unowned self] _ in
        let engine = FakeEngine()
        self.engine = engine
        return engine
    }
}

private let parked: @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3600)) }

@MainActor private func player(
    _ prefs: Preferences, item: BaseItem? = nil, sleep: @escaping @Sendable (Duration) async throws -> Void = parked
) async throws -> (PlayerModel, FakeEngine) {
    let factory = Factory()
    let model = PlayerModel(
        copy: file, client: server(), start: .resume(nil), item: item, prefs: prefs, sleep: sleep, makePlayer: { _ in AVPlayer() },
        mpv: factory.make)
    await model.start()
    return (model, try #require(factory.engine))
}

/// A tick samples what the link carried only when playback ran the whole 10 s before it: not the opening, a resume, a
/// seek, a wait or a new stream, when what was loading isn't the link's pace.
@MainActor @Test func onlySteadyPlaybackIsSampled() async throws {
    let prefs = try prefs()
    let (model, engine) = try await player(prefs)
    // mpv's fastest second can be several times what the link carries: half of it is remembered. Automatic took a copy
    // too heavy for the line by the whole of it.
    engine.observedBitrate = 16 * mbps
    engine.send(.state(.playing))
    model.noteRate()
    #expect(prefs.streamRate(for: "s1") == nil, "the opening")
    model.noteRate()
    #expect(prefs.streamRate(for: "s1") == 8 * mbps)
    engine.observedBitrate = 8 * mbps
    engine.send(.state(.paused))
    engine.send(.state(.playing))
    model.noteRate()
    #expect(prefs.streamRate(for: "s1") == 8 * mbps, "a resume")
    model.noteRate()
    #expect(prefs.streamRate(for: "s1") == 7 * mbps)
    model.seek(to: 60)
    model.noteRate()
    engine.send(.jumped)
    model.noteRate()
    #expect(prefs.streamRate(for: "s1") == 7 * mbps, "a seek")
    engine.send(.state(.waiting(nil)))
    model.noteRate()
    engine.send(.state(.playing))
    model.noteRate()
    #expect(prefs.streamRate(for: "s1") == 7 * mbps, "a wait")
    await model.choose(.limit(4 * mbps))
    model.noteRate()
    #expect(prefs.streamRate(for: "s1") == 7 * mbps, "a new stream")
    model.noteRate()
    #expect(prefs.streamRate(for: "s1") == 25 * mbps / 4)
    await model.stop()
}

/// A wait the link is still filling is a slow link, not a server gone: each sign of bytes arriving gives it the whole
/// `stallLimit` again. On Bristol at Original a starved wait ran past 15 s while still loading, and the restart threw
/// the buffer away; a second ended playback with "Lost the connection". Outside a wait it changes nothing.
@MainActor @Test func aSlowLinkIsNotALostOne() async throws {
    let deadlines = Mutex(0)
    let (model, engine) = try await player(try prefs()) { wait in
        if wait == KeepUpOffer.stallLimit { deadlines.withLock { $0 += 1 } }
        try await Task.sleep(for: .seconds(3600))
    }
    func set() -> Int { deadlines.withLock { $0 } }
    func settle() async throws { try await Task.sleep(for: .milliseconds(50)) }
    engine.send(.landed)
    engine.send(.state(.playing))
    engine.send(.loading)
    try await settle()
    #expect(set() == 0, "playing: no deadline")
    engine.send(.state(.waiting(nil)))
    await waitUntil { set() == 1 }
    engine.send(.loading)
    engine.send(.loading)
    await waitUntil { set() == 3 }
    engine.send(.state(.playing))
    engine.send(.loading)
    try await settle()
    #expect(set() == 3, "the wait is over")
    await model.stop()
}

/// A new stream picked during a wait is still opening: the wait's deadline went with the old one, and bytes the new
/// one loads don't bring it back. It had none before it lands, and one would end it while the server starts.
@MainActor @Test func aNewStreamOpeningGetsNoDeadlineBack() async throws {
    let deadlines = Mutex(0)
    let (model, engine) = try await player(try prefs()) { wait in
        if wait == KeepUpOffer.stallLimit { deadlines.withLock { $0 += 1 } }
        try await Task.sleep(for: .seconds(3600))
    }
    engine.send(.landed)
    engine.send(.state(.playing))
    engine.send(.state(.waiting(nil)))
    await waitUntil { deadlines.withLock { $0 } == 1 }
    await model.choose(.limit(4 * mbps))
    engine.send(.loading)
    try await Task.sleep(for: .milliseconds(50))
    #expect(deadlines.withLock { $0 } == 1)
    await model.stop()
}

private func episode(_ id: String, show: String) -> BaseItem {
    var item = BaseItem(id: id, name: id, serverID: "s1", type: "Episode")
    item.seriesID = show
    return item
}

/// A server remembered to stream at 3.2 Mbit/s and an 11 Mbit/s title: before it can stop to load, the top-right card
/// offers what fits. Closed, it isn't offered again for that show; a film is its own.
@MainActor @Test func aSlowServerOffersLighterAtTheStart() async throws {
    let prefs = try prefs()
    prefs.rememberStreamRate(3_200_000, for: "s1")
    let (first, _) = try await player(prefs, item: episode("e1", show: "t1"))
    let offer = try #require(first.keepUp)
    #expect(offer == KeepUpOffer(limit: 4 * mbps, sdr: false, why: .start))
    #expect(offer.text == "Playback may stop to load" && offer.button == "Play at 4 Mbps")
    first.closeOffer()
    await first.stop()
    let (next, _) = try await player(prefs, item: episode("e2", show: "t1"))
    #expect(next.keepUp == nil)
    await next.stop()
    let (film, _) = try await player(prefs)
    await film.take(try #require(film.keepUp))
    #expect(film.limit == 4 * mbps && film.keepUp == nil)
    await film.stop()
}

/// Nothing is offered when the server keeps up, or hasn't been seen yet.
@MainActor @Test func aServerThatKeepsUpOffersNothing() async throws {
    let prefs = try prefs()
    let (unknown, _) = try await player(prefs)
    #expect(unknown.keepUp == nil)
    await unknown.stop()
    prefs.rememberStreamRate(8 * mbps, for: "s1")
    let (fast, _) = try await player(prefs)
    #expect(fast.keepUp == nil)
    await fast.stop()
}

/// A lighter stream picked, and the link turns out to carry half as much again as the original: after three such
/// samples in a row, the original is offered back, once a title. Playing the original already, nothing is offered.
@MainActor @Test func aRoomyLinkOffersTheOriginalBack() async throws {
    let prefs = try prefs()
    let (model, engine) = try await player(prefs)
    engine.send(.state(.playing))
    engine.observedBitrate = 20 * mbps
    for _ in 0..<5 { model.noteRate() }
    #expect(model.keepUp == nil, "the original plays")
    await model.choose(.limit(4 * mbps))
    model.noteRate()
    model.noteRate()
    model.noteRate()
    engine.observedBitrate = 10 * mbps
    model.noteRate()
    engine.observedBitrate = 20 * mbps
    model.noteRate()
    model.noteRate()
    #expect(model.keepUp == nil, "two in a row")
    model.noteRate()
    let offer = try #require(model.keepUp)
    #expect(offer == KeepUpOffer(limit: nil, sdr: false, why: .roomy))
    #expect(offer.text == "Your connection is fast enough now" && offer.button == "Play in Original")
    await model.take(offer)
    #expect(model.limit == nil && model.quality == .original && model.keepUp == nil)
    await model.choose(.limit(4 * mbps))
    for _ in 0..<5 { model.noteRate() }
    #expect(model.keepUp == nil, "once a title")
    await model.stop()
}

/// Two lower qualities, one soon after the other: what the first was seen to carry doesn't count for the second.
@MainActor @Test func aQualityPickedJustNowIsLeftAloneAtFirst() async throws {
    let (model, engine) = try await player(try prefs())
    engine.send(.state(.playing))
    engine.observedBitrate = 20 * mbps
    await model.choose(.limit(4 * mbps))
    for _ in 0..<3 { model.noteRate() }
    await model.choose(.limit(2 * mbps))
    for _ in 0..<3 { model.noteRate() }
    #expect(model.keepUp == nil, "two in a row since")
    model.noteRate()
    #expect(model.keepUp != nil)
    await model.stop()
}

/// Settings' limit may be there to save data: the original isn't offered past it. The same on the phone.
@MainActor @Test(arguments: [(10, false), (11, true)])
func theOriginalIsOfferedBackWithinSettingsLimit(limit: Int, offered: Bool) async throws {
    let (model, engine) = try await player(try prefs(.limit(limit * mbps)))
    engine.send(.state(.playing))
    engine.observedBitrate = 20 * mbps
    await model.choose(.limit(4 * mbps))
    for _ in 0..<5 { model.noteRate() }
    #expect((model.keepUp != nil) == offered)
    await model.stop()
}

/// ⌘I says what the server streams at, once known, and keeps up as playback samples it.
@MainActor @Test func playbackInfoSaysWhatTheServerStreamsAt() async throws {
    #expect(PlaybackInfoPanel.rate(3_240_000) == "Streams at about 3.2 Mbps")
    #expect(PlaybackInfoPanel.rate(23_400_000) == "Streams at about 23 Mbps")
    let prefs = try prefs()
    prefs.rememberStreamRate(12 * mbps, for: "s1")
    let (model, engine) = try await player(prefs)
    #expect(model.streamRate == 12 * mbps)
    engine.send(.state(.playing))
    engine.observedBitrate = 16 * mbps
    model.noteRate()
    model.noteRate()
    #expect(model.streamRate == 11 * mbps)
    await model.stop()
}

/// Where the engine counts what it moved (AVPlayer), a sample is the steady tick's transfers alone: the opening's
/// slow start, in the whole session's average, isn't in it. A tick that moved nothing isn't a sample.
@MainActor @Test func aSampleIsTheTicksOwnTransfers() async throws {
    let prefs = try prefs()
    let (model, engine) = try await player(prefs)
    engine.send(.state(.playing))
    engine.observedBitrate = 2 * mbps
    engine.transferred = (bytes: 1_000_000, seconds: 4)
    model.noteRate()
    engine.transferred = (bytes: 3_000_000, seconds: 5)
    model.noteRate()
    #expect(prefs.streamRate(for: "s1") == 16 * mbps)
    model.noteRate()
    #expect(prefs.streamRate(for: "s1") == 16 * mbps, "nothing moved")
    await model.stop()
}

/// mpv's figure is its fastest fill so far, not what a tick carried, so a stall fits to what it reads by then and not
/// to a minute of earlier readings: 8 Mbit/s plays 6 Mbps, where the 5 read at first would have gone to 4.
@MainActor @Test func mpvsFigureIsNotSampledAsTheLinksPace() async throws {
    let (model, engine) = try await player(try prefs())
    engine.send(.state(.playing))
    engine.observedBitrate = 5 * mbps
    for _ in 0..<7 { model.noteRate() }
    engine.observedBitrate = 8 * mbps
    model.noteStall(true)
    model.noteStall(false)
    model.noteStall(true)
    await waitUntil { model.limit != nil }
    #expect(model.limit == 6 * mbps)
    await model.stop()
}

/// The start's card closed, playback that then stops to load doesn't offer the same stream again: as after a stall
/// card closed, only a clearly lighter one.
@MainActor @Test func aClosedStartCardIsntRepeatedOnStalls() async throws {
    let prefs = try prefs()
    prefs.rememberStreamRate(3_200_000, for: "s1")
    let (model, _) = try await player(prefs)
    #expect(model.keepUp?.limit == 4 * mbps)
    model.closeOffer()
    model.noteStall(true)
    model.noteStall(false)
    model.noteStall(true)
    #expect(model.keepUp == nil)
    await model.stop()
}
