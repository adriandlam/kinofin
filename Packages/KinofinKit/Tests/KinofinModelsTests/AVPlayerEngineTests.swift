import AVFoundation
import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// The engine opens paused where it was asked, and says so once it is there; nothing plays until asked.
@MainActor @Test func avPlayerEngineLandsPausedWhereAsked() async throws {
    let engine = AVPlayerEngine(player: AVPlayer(url: try fixtureFile("subtitles.mp4")), subtitles: TextSubtitles())
    var events: [EngineEvent] = []
    engine.onEvent = { events.append($0) }
    engine.start(at: 30)
    await waitUntil { events.contains(.landed) }
    #expect(abs((engine.currentTime ?? 0) - 30) < 0.5)
    #expect(!events.contains(.state(.playing)))
    engine.close()
}

/// A chapter or the timeline touched while the title still opens, on the Mac: the film started where it would have.
/// mpv's is `aSeekMadeWhileATitleOpensIsWhereItLands`. The jump is told of too, which ends the player's wait for it.
@MainActor @Test func aJumpMadeWhileAVPlayerOpensIsWhereItLands() async throws {
    let engine = AVPlayerEngine(player: AVPlayer(url: try fixtureFile("subtitles.mp4")), subtitles: TextSubtitles())
    var events: [EngineEvent] = []
    engine.onEvent = { events.append($0) }
    engine.start(at: 30)
    engine.seek(to: 90)
    await waitUntil { events.contains(.landed) && events.contains(.jumped) }
    #expect(abs((engine.currentTime ?? 0) - 90) < 0.5)
    engine.close()
}

/// AirPlay's next stream comes in the player that is there, and lands as the one before it did, on the Mac too.
@MainActor @Test(arguments: [false, true]) func theNextStreamInTheSamePlayerLands(touch: Bool) async throws {
    let file = try fixtureFile("subtitles.mp4")
    var rules = touch ? AVPlayerEngine.Rules.touch : .mac
    rules.keepsPlayer = true
    let engine = AVPlayerEngine(player: AVPlayer(url: file), subtitles: TextSubtitles(), rules: rules)
    var landings = 0
    engine.onEvent = { if $0 == .landed { landings += 1 } }
    engine.start(at: 30)
    await waitUntil { landings == 1 }
    let here = engine.player
    await engine.replace(with: file, at: 90)
    #expect(engine.currentTime == nil && engine.player === here)
    await waitUntil { landings == 2 }
    #expect(abs((engine.currentTime ?? 0) - 90) < 0.5)
    engine.close()
}

/// AirPlay's list opened while another quality still loads beside the film: what comes into the player the list is for
/// stays there. The stream asked for before it took over, and was then ended as one that nobody wants.
@MainActor @Test func aStreamLoadingBesideGivesWayToOneInTheSamePlayer() async throws {
    let file = try fixtureFile("subtitles.mp4")
    let never = PlaylistAsset(subtitles: [("English - SRT", "en")])
    var made = 0
    let engine = AVPlayerEngine(
        player: AVPlayer(url: file), subtitles: TextSubtitles(),
        make: { _ in
            made += 1
            return AVPlayer(playerItem: never.item())
        })
    engine.start(at: 30)
    let here = engine.player
    let loading = Task { await engine.replace(with: file, at: 30) }
    await waitUntil { made == 1 }
    engine.rules.keepsPlayer = true
    await engine.replace(with: file, at: 90)
    await loading.value
    #expect(engine.player === here)
    engine.close()
}

/// A stream that failed has no say in where the next one opens on the Mac: its clock stands where it broke, and a seek
/// made since went nowhere. One made while the next one loads is where that opens, also after one that hasn't come yet:
/// on a slow line a lighter stream takes over from it.
@MainActor @Test func theStreamAfterAFailedOneOpensWhereAsked() async throws {
    let file = try fixtureFile("subtitles.mp4")
    let engine = AVPlayerEngine(player: AVPlayer(url: file), subtitles: TextSubtitles(), make: { AVPlayer(url: $0) })
    var events: [EngineEvent] = []
    engine.onEvent = { events.append($0) }
    engine.start(at: 30)
    await waitUntil { events.contains(.landed) }
    let broken = engine.player.currentItem
    NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: broken)
    #expect(events.contains(.failed))
    await engine.replace(with: file, at: 90)
    #expect(abs((engine.currentTime ?? 0) - 90) < 0.5)
    engine.close()

    for fails in [true, false] {
        let unopened = AVPlayerEngine(
            player: fails ? AVPlayer(url: URL(filePath: "/nowhere.mp4")) : AVPlayer(), subtitles: TextSubtitles(),
            make: { AVPlayer(url: $0) })
        unopened.onEvent = { events.append($0) }
        events = []
        unopened.start(at: 30)
        if fails { await waitUntil { events.contains(.failed) } }
        let loading = Task { await unopened.replace(with: file, at: 90) }
        await Task.yield()
        unopened.seek(to: 120)
        await loading.value
        #expect(abs((unopened.currentTime ?? 0) - 120) < 0.5)
        unopened.close()
    }
}

/// The clock runs from the landing on, once playing.
@MainActor @Test func avPlayerEngineReportsTimeOncePlaying() async throws {
    let engine = AVPlayerEngine(player: AVPlayer(url: try fixtureFile("subtitles.mp4")), subtitles: TextSubtitles())
    var events: [EngineEvent] = []
    engine.onEvent = { events.append($0) }
    engine.start(at: 30)
    await waitUntil { events.contains(.landed) }
    #expect(!events.contains { if case .time = $0 { true } else { false } })
    engine.play()
    await waitUntil {
        guard let playing = events.firstIndex(of: .state(.playing)) else { return false }
        return events[playing...].contains { if case .time(let t, _, _) = $0 { t > 30 } else { false } }
    }
    engine.close()
}

/// A stream handed over loaded (`preroll`) plays at once on the phone too: left to AVPlayer, its first play waited
/// until AVPlayer judged the stream would keep up, with the old stream's sound already stopped. One opened the usual
/// way is still left to AVPlayer there. (Asked either way, AVPlayer says it waits for a moment on a local file, so
/// what the engine asked for is what is checked.)
@MainActor @Test(arguments: [true, false]) func aPrerolledStreamPlaysAtOnceOnThePhone(prerolled: Bool) async throws {
    final class Player: AVPlayer {
        nonisolated(unsafe) var playedAtOnce = false
        override func playImmediately(atRate rate: Float) {
            playedAtOnce = true
            super.playImmediately(atRate: rate)
        }
    }
    let scratch = Player(url: try fixtureFile("subtitles.mp4"))
    let began = ContinuousClock.now
    let player = try #require(await AVPlayerEngine.preroll(scratch, at: { 30 }, while: { true }))
    // `preroll` leaves the stream where the old one is. Only when it came back inside its limit: `start` below seeks
    // too, so this is the one line that fails if `preroll` stops seeking.
    if ContinuousClock.now - began < KeepUpOffer.stallLimit { #expect(abs(player.currentTime().seconds - 30) < 0.5) }
    let engine = AVPlayerEngine(player: player, subtitles: TextSubtitles(), rules: .touch, prerolled: prerolled)
    // Waited for here, not taken from `preroll`: it gives up by the clock, and a full test run can keep the main
    // actor past its limit, handing the stream over neither sought nor loaded (which the engine rightly won't play
    // at once).
    await waitUntil { (engine.loadedThrough(30) ?? 0) >= 30 + AVPlayerEngine.handoverAhead }
    var events: [EngineEvent] = []
    engine.onEvent = { events.append($0) }
    engine.start(at: 30)
    await waitUntil { events.contains(.landed) }
    #expect(abs((engine.currentTime ?? 0) - 30) < 0.5)
    engine.play()
    #expect(scratch.playedAtOnce == prerolled)
    await waitUntil { events.contains(.state(.playing)) }
    // Only the first play: a resume from pause is AVPlayer's to time.
    engine.pause()
    scratch.playedAtOnce = false
    engine.play()
    #expect(!scratch.playedAtOnce)
    engine.close()
}

/// The next stream is sent after the old one once, to where some of it has come: 4 s for one that plays on, a picture for
/// one that ran out of film. Sent sooner, AVPlayer began it anew 15 s before, and a converting server with it. Only when
/// the old one was sought away does it load from there, not when that has just played past what had come.
@MainActor
@Test(arguments: [
    (32.0, true, 36.5, [30.0]), (34, false, 34.2, [30]), (36, true, 40.5, [30]), (90, true, 95, [30, 90]),
])
func theNextStreamIsSentToWhatHasCome(place: Double, plays: Bool, through: Double, loads: [Double]) async throws {
    let item = Loading(url: try fixtureFile("subtitles.mp4"))
    let next = Sought(playerItem: item)
    // Loaded from where the film was, which has gone on by the time that has opened.
    let film = Locked(30.0)
    let here: @MainActor () -> Double = {
        defer { film.value = place }
        return film.value
    }
    let loading = Task { await AVPlayerEngine.preroll(next, at: here, plays: { plays }, while: { true }) }
    await waitUntil { item.status == .readyToPlay && next.loads == loads }
    try await Task.sleep(for: .milliseconds(200))
    #expect(next.places.isEmpty)
    item.come = 30...through
    #expect(await loading.value === next && next.places == [place] && next.loads == loads)
}

/// So does the Mac's, whose engine takes it on itself. A paused one has nothing to wait for.
@MainActor @Test func theMacsNextStreamStaysAheadOfOneThatPlays() async throws {
    let file = try fixtureFile("subtitles.mp4")
    var next = Sought()
    let engine = AVPlayerEngine(player: AVPlayer(url: file), subtitles: TextSubtitles(), make: { _ in next })
    engine.muted = true
    var events: [EngineEvent] = []
    engine.onEvent = { events.append($0) }
    engine.start(at: 30)
    await waitUntil { events.contains(.landed) }
    let short = Loading(url: file)
    short.come = 0...1
    next = Sought(playerItem: short)
    let began = ContinuousClock.now
    await engine.replace(with: file, at: 30)
    #expect(engine.player === next && next.places.count == 1 && ContinuousClock.now - began < .seconds(10))

    engine.play()
    await waitUntil { events.contains(.state(.playing)) }
    let item = Loading(url: file)
    next = Sought(playerItem: item)
    let loading = Task { await engine.replace(with: file, at: 30) }
    await waitUntil { item.status == .readyToPlay }
    try await Task.sleep(for: .milliseconds(200))
    #expect(engine.player !== next && next.places.isEmpty)
    item.come = 30...90
    await loading.value
    // Sent a second time where the first took over a second, as beside all the other tests.
    #expect(engine.player === next && !next.places.isEmpty)
    engine.close()
}

/// A downloaded title's own subtitle file is the app's to draw: turning the file's own track on or off while paused
/// took its line away until playback moved, as nothing looked the line up again.
@MainActor @Test func aDownloadsOwnLineStaysWhenTheFilesTrackChangesWhilePaused() async throws {
    let subtitles = TextSubtitles()
    let player = AVPlayer(url: try fixtureFile("subtitles.mp4"))
    let engine = AVPlayerEngine(player: player, subtitles: subtitles, rules: .touch)
    var landed = false
    engine.onEvent = { if $0 == .landed { landed = true } }
    engine.start(at: 30)
    await waitUntil { landed }
    engine.pause()
    subtitles.file = OfflineSubtitle.parse("1\n00:00:00,000 --> 00:10:00,000\nA line\n", format: "srt")
    func shown() -> [String] { subtitles.cues.map { String($0.text.characters) } }
    #expect(shown() == ["A line"])
    let group = try #require(try await player.currentItem?.asset.loadMediaSelectionGroup(for: .legible))
    let options = group.options.filter { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
    try #require(!options.isEmpty && group.allowsEmptySelection)
    let streams = options.indices.map { MediaStream(type: .subtitle, index: 10 + $0) }
    // On, then off: whichever the system had picked, one of the two changes the selection.
    #expect(await engine.selectInPlace(audio: nil, subtitle: 10, streams: streams, changed: [.subtitle]))
    #expect(shown() == ["A line"])
    #expect(await engine.selectInPlace(audio: nil, subtitle: nil, streams: streams, changed: [.subtitle]))
    #expect(shown() == ["A line"])
    engine.close()
}

/// iOS 27 lists its automatic subtitles beside the file's own. Counted with them, the file had one more than its server
/// says, and every pick went to the server or wasn't found. Here a machine made the French ones, as the file's tag says.
@MainActor @Test func applesAutomaticSubtitlesAreNotTheFilesOwn() async throws {
    let file = try fixtureFile("subtitles.mp4")
    var data = try Data(contentsOf: file)
    func box(_ name: String, _ body: Data) -> Data {
        withUnsafeBytes(of: UInt32(8 + body.count).bigEndian) { Data($0) } + Data(name.utf8) + body
    }
    let tag = box("udta", box("tagc", Data(AVMediaCharacteristic.machineGenerated.rawValue.utf8)))
    let movie = try #require(data.range(of: Data("moov".utf8))).lowerBound - 4
    let french = try #require(data.range(of: Data("trak".utf8), options: .backwards)).lowerBound - 4
    func size(_ at: Int) -> Int { data[at..<at + 4].reduce(0) { $0 << 8 | Int($1) } }
    data.insert(contentsOf: tag, at: french + size(french))
    for at in [movie, french] {
        data.replaceSubrange(at..<at + 4, with: withUnsafeBytes(of: UInt32(size(at) + tag.count).bigEndian) { Data($0) })
    }
    try data.write(to: file)

    let player = AVPlayer(url: file)
    let engine = AVPlayerEngine(player: player, subtitles: TextSubtitles())
    let group = try #require(try await player.currentItem?.asset.loadMediaSelectionGroup(for: .legible))
    try #require(group.options.contains { $0.hasMediaCharacteristic(.machineGenerated) })
    let english = MediaStream(type: .subtitle, index: 2, language: "eng")
    #expect(await engine.selectInPlace(audio: nil, subtitle: 2, streams: [english], changed: [.subtitle]))
    #expect(player.currentItem?.currentMediaSelection.selectedMediaOption(in: group)?.extendedLanguageTag == "en")
    engine.close()
}

/// Only a wait that ran out of video while playing says the link fell behind: not the opening, a resume from pause or
/// a new stream's first wait, nor one with video still loaded under the playhead. A range further on doesn't count.
@Test func onlyAStarvedWaitCounts() {
    #expect(AVPlayerEngine.ahead([0...10, 50...90], at: 5) == 5)
    #expect(AVPlayerEngine.ahead([0...10, 50...90], at: 20) == 0)
    for last in [nil, EngineState.paused] {
        #expect(AutomaticKeepUp.wait(afterPlaying: last == .playing, ahead: 0) == .start)
    }
    #expect(AutomaticKeepUp.wait(afterPlaying: true, ahead: 5.4) == .cautious)
    #expect(AutomaticKeepUp.wait(afterPlaying: true, ahead: 0.1) == .starved)
}

/// AVPlayer waits to be sure even with plenty loaded (2026-12-05: 15.6 s with 42.6 s loaded): with 10 s under the
/// playhead it plays on. A wait for anything else stays a wait.
@Test func aFullBufferPlaysThroughACautiousWait() {
    #expect(AVPlayerEngine.playsThrough(.toMinimizeStalls, ahead: 42.6))
    #expect(!AVPlayerEngine.playsThrough(.toMinimizeStalls, ahead: 3))
    #expect(!AVPlayerEngine.playsThrough(.evaluatingBufferingRate, ahead: 42.6))
    #expect(!AVPlayerEngine.playsThrough(nil, ahead: 42.6))
}

/// What AVPlayer saw the link carry is the whole session's, and only once it has 15 s of transfer: the first
/// segments wait on the server starting, and read as a slow link.
@Test func theLinkSeenNeedsTimeToCount() {
    #expect(AVPlayerEngine.seen([(1_000, 2.68), (839_000, 4.68)]) == nil)
    #expect(AVPlayerEngine.seen([(5_000_000, 10), (5_000_000, 10)]) == 4_000_000)
}

/// AVPlayer turned on the subtitles a playlist marks as its default by itself, and held the picture until the server had
/// read the whole film for them. Neither the player it opens with nor a new stream's picks a track.
@MainActor @Test(arguments: [false, true]) func avPlayerPicksNoTrackByItself(touch: Bool) async throws {
    let file = try fixtureFile("subtitles.mp4")
    var made: AVPlayer?
    let first = AVPlayer(url: file)
    let engine = AVPlayerEngine(player: first, subtitles: TextSubtitles(), rules: touch ? .touch : .mac) {
        let next = AVPlayer(url: $0)
        made = next
        return next
    }
    #expect(!first.appliesMediaSelectionCriteriaAutomatically)
    engine.start(at: 0)
    await engine.replace(with: file, at: 5)
    // The iPhone keeps its one player.
    #expect(made?.appliesMediaSelectionCriteriaAutomatically == (touch ? nil : false))
    #expect(!engine.player.appliesMediaSelectionCriteriaAutomatically)
    engine.close()
}

/// Lines the server draws into the picture stand in no list: it isn't asked to read the whole film for them.
@MainActor @Test(arguments: [true, false]) func onlyListedSubtitlesAreAskedFor(listed: Bool) async throws {
    let asset = listed ? AVURLAsset(url: try fixtureFile("subtitles.mp4")) : AVMutableComposition()
    let engine = AVPlayerEngine(player: AVPlayer(playerItem: AVPlayerItem(asset: asset)), subtitles: TextSubtitles())
    var asked = false
    engine.showServedSubtitle(true, named: nil) {
        asked = true
        return true
    }
    if listed { await waitUntil { asked } } else { try await Task.sleep(for: .milliseconds(100)) }
    #expect(asked == listed)
    engine.close()
}

/// A stream's playlist names every text subtitle of its film, and any of them is shown by its name. The one showing stays
/// until the server has the lines of the next, and goes with a next one that can't be made.
@MainActor @Test(arguments: [true, false]) func aServedSubtitleIsPickedByItsName(has: Bool) async throws {
    let film = PlaylistAsset(subtitles: [("English - SRT", "en"), ("French - SRT", "fr")], asked: "English - SRT")
    let item = film.item()
    let engine = AVPlayerEngine(player: AVPlayer(playerItem: item), subtitles: TextSubtitles())
    let group = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
    func shown() -> String? { item.currentMediaSelection.selectedMediaOption(in: group)?.extendedLanguageTag }
    item.select(nil, in: group)
    engine.showServedSubtitle(true, named: nil) { true }
    await waitUntil { shown() == "en" }
    #expect(shown() == "en" && engine.servedSubtitles == ["English - SRT", "French - SRT"])
    engine.showServedSubtitle(true, named: "French - SRT") {
        #expect(shown() == "en")
        return has
    }
    await waitUntil { shown() != "en" }
    #expect(shown() == (has ? "fr" : nil))
    engine.close()
}

/// Turned off in the stream that plays, its last line goes with it: nothing more is handed over that would take it away.
@MainActor @Test func aServedSubtitleTakesItsLineAlong() async throws {
    let subtitles = TextSubtitles()
    let item = AVPlayerItem(url: try fixtureFile("subtitles.mp4"))
    let engine = AVPlayerEngine(player: AVPlayer(playerItem: item), subtitles: subtitles)
    let group = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
    // No line comes before the film is ready. Until then an item can say again that nothing is picked, for up to 43 ms
    // (5 picks in 30, macOS 27.0, 2026-12-27; none of 160 after it).
    await waitUntil { item.status == .readyToPlay }
    item.select(nil, in: group)
    engine.showServedSubtitle(true, named: nil) { true }
    await waitUntil { item.currentMediaSelection.selectedMediaOption(in: group) != nil }
    subtitles.attach(to: item, of: engine.player)
    let output = try #require(item.outputs.compactMap { $0 as? AVPlayerItemLegibleOutput }.first)
    let line = [NSAttributedString(string: "A line")]
    subtitles.legibleOutput(output, didOutputAttributedStrings: line, nativeSampleBuffers: [], forItemTime: .zero)
    #expect(subtitles.cues.count == 1)
    engine.showServedSubtitle(false, named: nil) { true }
    await waitUntil { subtitles.cues.isEmpty }
    #expect(subtitles.cues.isEmpty)
    engine.close()
}

/// Off where nothing is on is no pick: AVPlayer began a converted stream anew for it, just after it had taken over.
@MainActor @Test func offWhereNothingIsOnPicksNothing() async throws {
    let item = Picked(asset: AVURLAsset(url: try fixtureFile("subtitles.mp4")), automaticallyLoadedAssetKeys: nil)
    let engine = AVPlayerEngine(player: AVPlayer(playerItem: item), subtitles: TextSubtitles())
    let group = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
    await waitUntil { item.status == .readyToPlay }
    item.select(nil, in: group)
    item.picks = 0
    let streams = [1, 2].map { MediaStream(type: "Subtitle", index: $0, codec: "mov_text") }
    var picks: [Int] = []
    for index in [nil, 1, nil, nil] {
        #expect(await engine.selectInPlace(audio: nil, subtitle: index, streams: streams, changed: [.subtitle]))
        picks.append(item.picks)
    }
    #expect(picks == [0, 1, 2, 2])
    engine.close()
}

/// Off picked, or the title closed, while the server is still taking the subtitles out: they don't come on after that.
@MainActor @Test(arguments: [false, true]) func aLaterPickOrAnEndIsNotOvertakenByLateSubtitles(closes: Bool) async throws {
    let item = AVPlayerItem(url: try fixtureFile("subtitles.mp4"))
    let engine = AVPlayerEngine(player: AVPlayer(playerItem: item), subtitles: TextSubtitles())
    let group = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
    item.select(nil, in: group)
    let (server, answer) = AsyncStream.makeStream(of: Void.self)
    var asked = false
    engine.showServedSubtitle(true, named: nil) {
        asked = true
        for await _ in server {}
        return true
    }
    await waitUntil { asked }
    if closes { engine.letGo() } else { engine.showServedSubtitle(false, named: nil) { true } }
    answer.finish()
    try await Task.sleep(for: .milliseconds(100))
    #expect(item.currentMediaSelection.selectedMediaOption(in: group) == nil)
    engine.close()
}

/// AVPlayer doesn't go back over what it has loaded of a film from a server, so a track picked in it brought no line for
/// minutes (macOS 27.0). Sought to where it is, it does. A file on this device needs none, nor does the opening's pick.
@MainActor @Test(arguments: [true, false])
func aTrackPickedInAFilmFromAServerIsReadFromWhereItIs(served: Bool) async throws {
    let file = try fixtureFile("subtitles.mp4")
    let loader = Loader(film: try Data(contentsOf: file))
    let asset = AVURLAsset(url: served ? URL(string: "served://bristol/subtitles.mp4")! : file)
    asset.resourceLoader.setDelegate(loader, queue: .main)
    let player = Sought(playerItem: AVPlayerItem(asset: asset))
    let engine = AVPlayerEngine(player: player, subtitles: TextSubtitles())
    var landed = false
    engine.onEvent = { if case .landed = $0 { landed = true } }
    engine.start(at: 30)
    await waitUntil { landed }
    let streams = [1, 2].map { MediaStream(type: "Subtitle", index: $0, codec: "mov_text") }
    var places: [[Double]] = []
    for index in [1, 2, 2, nil] {
        #expect(await engine.selectInPlace(audio: nil, subtitle: index, streams: streams, changed: [.subtitle]))
        places.append(player.places)
    }
    #expect(places == (served ? [[30], [30, 30], [30, 30], [30, 30]] : Array(repeating: [30], count: 4)))
    engine.close()
}

/// For the very frame, AVPlayer first loads all since the keyframe, with the sound already running (`early`). A jump
/// and a resumed film that may land before it don't wait for that; a file here and a converted stream gain nothing.
@MainActor @Test(arguments: [true, false]) func aFilmFromAServerMayLandEarly(served: Bool) async throws {
    let file = try fixtureFile("subtitles.mp4")
    let loader = Loader(film: try Data(contentsOf: file))
    for rules in [AVPlayerEngine.Rules.mac, .touch] {
        let asset = AVURLAsset(url: served ? URL(string: "served://bristol/subtitles.mp4")! : file)
        asset.resourceLoader.setDelegate(loader, queue: .main)
        let player = Sought(playerItem: AVPlayerItem(asset: asset))
        let engine = AVPlayerEngine(player: player, subtitles: TextSubtitles(), rules: rules)
        engine.opensOnKeyframe = true
        var landed = false
        engine.onEvent = { if case .landed = $0 { landed = true } }
        engine.start(at: 30)
        await waitUntil { landed }
        engine.seek(near: 200)
        engine.seek(to: 90)
        #expect(player.places == [30, 200, 90])
        #expect(player.before == (served ? [10, 10, 0] : [0, 0, 0]))
        engine.close()
    }
    let converted = Sought(playerItem: AVPlayerItem(url: URL(string: "served://bristol/master.m3u8")!))
    let engine = AVPlayerEngine(player: converted, subtitles: TextSubtitles(), rules: .touch)
    engine.opensOnKeyframe = true
    engine.start(at: 30)
    engine.seek(near: 200)
    #expect(converted.before == [0, 0])
    engine.close()
}

/// Counts the tracks it is told to show, None too.
private final class Picked: AVPlayerItem {
    var picks = 0
    override func select(_ option: AVMediaSelectionOption?, in group: AVMediaSelectionGroup) {
        picks += 1
        super.select(option, in: group)
    }
}

/// Says how much of it has come, whatever has.
private final class Loading: AVPlayerItem {
    var come = 30.0...33
    override var loadedTimeRanges: [NSValue] {
        let ends = [come.lowerBound, come.upperBound].map { CMTime(seconds: $0, preferredTimescale: 600) }
        return [NSValue(timeRange: CMTimeRange(start: ends[0], end: ends[1]))]
    }
}

/// Notes where it was sought, and how far before that it may land; and where it was to load, without waiting for that.
private final class Sought: AVPlayer {
    var places: [Double] = [], before: [Double] = [], loads: [Double] = []
    override func seek(to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime) {
        loads.append(time.seconds)
        super.seek(to: time, toleranceBefore: toleranceBefore, toleranceAfter: toleranceAfter)
    }
    override func seek(
        to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime,
        completionHandler: @escaping @Sendable (Bool) -> Void
    ) {
        places.append(time.seconds)
        before.append(toleranceBefore.seconds)
        super.seek(
            to: time, toleranceBefore: toleranceBefore, toleranceAfter: toleranceAfter,
            completionHandler: completionHandler)
    }
}

/// Hands out a film as a server does, so AVPlayer has no path to read it from.
private final class Loader: NSObject, AVAssetResourceLoaderDelegate {
    let film: Data
    init(film: Data) { self.film = film }
    func resourceLoader(
        _ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest
    ) -> Bool {
        if let info = request.contentInformationRequest {
            (info.contentType, info.contentLength) = ("public.mpeg-4", Int64(film.count))
            info.isByteRangeAccessSupported = true
        }
        if let asked = request.dataRequest {
            let from = Int(asked.requestedOffset)
            asked.respond(with: film[from..<min(from + asked.requestedLength, film.count)])
        }
        request.finishLoading()
        return true
    }
}
