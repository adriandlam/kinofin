import AVFoundation
import AVKit
import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Observation
import SwiftUI
import Testing

@testable import KinofinUI

@MainActor @Test func controlsHideAfterThreeSeconds() async {
    #expect(ControlsVisibility.idle == .seconds(3))
    let controls = ControlsVisibility(sleep: { _ in })
    controls.pointerMoved(to: CGPoint(x: 300, y: 200))
    #expect(controls.shown && !controls.cursorHidden)
    await waitUntil { !controls.shown }
    #expect(controls.cursorHidden)
    controls.pointerMoved(to: CGPoint(x: 340, y: 200))
    #expect(controls.shown && !controls.cursorHidden)
}

/// SwiftUI reports the pointer again when the controls fade under it, at the same place: that isn't a move, so the
/// controls stay hidden (2026-12-01: they never hid).
@MainActor @Test func aStillPointerDoesNotWakeTheControls() async {
    let controls = ControlsVisibility(sleep: { _ in })
    controls.pointerMoved(to: CGPoint(x: 300, y: 200))
    await waitUntil { !controls.shown }
    controls.pointerMoved(to: CGPoint(x: 300, y: 200))
    #expect(!controls.shown)
    controls.pointerMoved(to: CGPoint(x: 306, y: 200))
    #expect(controls.shown)
}

/// The pointer off the player: the controls go at once, as QuickTime's do, and the pointer, now over something else,
/// is never hidden (2026-12-06).
@MainActor @Test func theControlsLeaveWithThePointer() async throws {
    let controls = ControlsVisibility(sleep: { _ in try await Task.sleep(for: .milliseconds(50)) })
    controls.pointerMoved(to: CGPoint(x: 300, y: 200))
    controls.pointerMoved(to: CGPoint(x: 340, y: 200))
    #expect(controls.shown)
    controls.pointerLeft()
    #expect(!controls.shown)
    try await Task.sleep(for: .milliseconds(150))
    #expect(!controls.cursorHidden)
    // Back in, it wakes them.
    controls.pointerMoved(to: CGPoint(x: 600, y: 200))
    #expect(controls.shown)
    await waitUntil { !controls.shown }
    #expect(controls.cursorHidden)
}

/// Hidden, they wake once the pointer has gone 6 pt from where it lay, however slowly: a slow move came in steps too
/// small to count, one by one, and never woke them. A hand resting on the mouse, shaking on the spot, doesn't.
@MainActor @Test func aSlowMoveWakesTheControlsAndJitterDoesNot() async {
    let controls = ControlsVisibility(sleep: { _ in })
    controls.pointerMoved(to: CGPoint(x: 300, y: 200))
    await waitUntil { !controls.shown }
    for x in [302, 298, 303, 297, 301.0] { controls.pointerMoved(to: CGPoint(x: x, y: 200)) }
    #expect(!controls.shown)
    for step in 1...5 { controls.pointerMoved(to: CGPoint(x: 300 + Double(step), y: 200)) }
    #expect(!controls.shown)
    controls.pointerMoved(to: CGPoint(x: 306, y: 200))
    #expect(controls.shown)
}

/// A key that changes what the controls show (a seek, the volume, play and pause) shows them for a moment, 1.5 s, not
/// the pointer's 3 s; pressed again, the moment starts again. Up already for the pointer, they keep its wait.
@MainActor @Test func aKeyShowsTheControlsForAMoment() async throws {
    #expect(ControlsVisibility.glance == .seconds(1.5))
    // Only the moment ends here: the pointer's wait never does.
    let controls = ControlsVisibility(sleep: { if $0 == .seconds(3) { try await Task.sleep(for: .seconds(60)) } })
    controls.pointerMoved(to: CGPoint(x: 300, y: 200))
    #expect(controls.shown)
    controls.flash()
    try await Task.sleep(for: .milliseconds(50))
    #expect(controls.shown)
    controls.pointerLeft()
    controls.flash()
    #expect(controls.shown)
    await waitUntil { !controls.shown }
    controls.flash()
    controls.flash()
    await waitUntil { !controls.shown }
}

/// Up for a key, the pointer stays hidden through a hand's jitter: it counts from 6 pt, as it does with them hidden.
@MainActor @Test func jitterAfterAKeyKeepsThePointerHidden() async {
    let controls = ControlsVisibility(sleep: { if $0 == .seconds(1.5) { try await Task.sleep(for: .seconds(60)) } })
    var inputs = 0
    controls.onInput = { inputs += 1 }
    controls.pointerMoved(to: CGPoint(x: 300, y: 200))
    await waitUntil { !controls.shown }
    controls.flash()
    controls.pointerMoved(to: CGPoint(x: 303, y: 200))
    #expect(controls.shown && controls.cursorHidden && inputs == 0)
    controls.pointerMoved(to: CGPoint(x: 306, y: 200))
    #expect(!controls.cursorHidden && inputs == 1)
}

/// Left with a panel open, the pointer is still off the player when the panel goes: the controls' wait must not hide
/// it over another window. Back in, even beside where it left, the controls wake.
@MainActor @Test func aPointerThatLeftWithAPanelOpenIsNeverHidden() async {
    let controls = ControlsVisibility(sleep: { _ in })
    controls.pointerMoved(to: CGPoint(x: 300, y: 200))
    controls.pin(true)
    controls.pointerLeft(panelOpen: true)
    #expect(controls.shown)
    controls.pin(false)
    await waitUntil { !controls.shown }
    #expect(!controls.cursorHidden)
    controls.pointerMoved(to: CGPoint(x: 302, y: 200))
    #expect(controls.shown)
}

@MainActor @Test func pinnedControlsStay() async throws {
    let controls = ControlsVisibility(sleep: { _ in })
    controls.pin(true)
    controls.pointerMoved(to: CGPoint(x: 300, y: 200))
    try await Task.sleep(for: .milliseconds(50))
    #expect(controls.shown)
    controls.pin(false)
    await waitUntil { !controls.shown }
}

/// Paused, the controls leave like any other time, so a paused frame can be seen whole (2026-12-05). The player
/// shows them when playback pauses or resumes; that is not somebody at the keys, so "Still watching?" must not hear it,
/// and the pointer, which didn't move, stays hidden.
@MainActor @Test func theControlsShowForAPauseAndLeaveAgain() async {
    let controls = ControlsVisibility(sleep: { _ in })
    var inputs = 0
    controls.onInput = { inputs += 1 }
    controls.pointerMoved(to: CGPoint(x: 300, y: 200))
    controls.pointerMoved(to: CGPoint(x: 340, y: 200))
    await waitUntil { !controls.shown }
    controls.flash()
    #expect(controls.shown && controls.cursorHidden)
    #expect(inputs == 1)
    await waitUntil { !controls.shown }
    #expect(controls.cursorHidden)
    // The pointer anywhere on the bars holds them, the gaps between buttons too: five separate hover areas left the
    // bar's empty middle out, and moving from one to the next could leave none holding them (2026-12-06).
    let window = CGSize(width: 1440, height: 900)
    #expect(PlayerView.restsOnControls(CGPoint(x: 720, y: 880), in: window))
    #expect(PlayerView.restsOnControls(CGPoint(x: 720, y: 770), in: window))
    #expect(PlayerView.restsOnControls(CGPoint(x: PlayerControls.margin + 18, y: PlayerControls.top + 18), in: window))
    #expect(!PlayerView.restsOnControls(CGPoint(x: 720, y: 450), in: window))
    #expect(!PlayerView.restsOnControls(CGPoint(x: 720, y: 740), in: window))
    // Paused or playing, only a panel or the pointer on a control holds them.
    #expect(!PlayerView.pins(panelOpen: false, overControls: false))
    #expect(PlayerView.pins(panelOpen: true, overControls: false))
    #expect(PlayerView.pins(panelOpen: false, overControls: true))
    // VoiceOver and Switch Control can only find what is on screen.
    #expect(PlayerView.pins(panelOpen: false, overControls: false, assistive: true))
}

/// Up from the start, the controls stayed over a title that opened with the pointer elsewhere: nothing began their
/// three seconds. One paused while it opened came up with nothing on it, as if it were stuck. `swaps`: the first picture is
/// a lighter stream's, which takes over ready and tells of no landing.
@MainActor @Test(arguments: [(false, false), (true, false), (false, true)])
func theControlsLeaveATitleThatOpens(paused: Bool, swaps: Bool) async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = Fixture.playbackServer(.direct)
    let identity = ClientIdentity(deviceID: "D", deviceName: "Mac")
    let library = makeLibrary(
        accounts: AccountStore(
            file: folder.appending(path: "accounts.json"),
            credentials: CredentialStore(keychain: FakeKeychain(), service: "t")),
        identity: identity, transport: transport, cache: HomeCache(file: folder.appending(path: "home.json")),
        imageCache: DiskImageCache(directory: folder.appending(path: "images")))
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: identity, token: "T", userID: "u1",
        transport: transport)
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "controls-\(UUID().uuidString)")))
    prefs.engineSetting = .mpv
    let engine = FakeEngine(answers: true)
    engine.holdsLanding = true
    let copy = PlayableCopy(
        serverID: "s1", serverName: "home", itemID: "i1", source: MediaSource(id: "m1", container: "mkv"))
    let model = PlayerModel(
        copy: copy, client: client, start: .resume(nil), title: "The Long Voyage", prefs: prefs,
        sleep: { _ in try await Task.sleep(for: .seconds(3_600)) }, makePlayer: { _ in AVPlayer() },
        mpv: { _ in engine })
    // Their three seconds, which end when the test says so: with every other window test drawing too, it sometimes
    // looked only once they were over.
    let isOver = Locked(false)
    let controls = ControlsVisibility(sleep: { _ in
        while !isOver.value { try await Task.sleep(for: .milliseconds(5)) }
    })
    let (host, window) = offscreen(
        PlayerView(model: model, controls: controls, close: {}).environment(library),
        size: CGSize(width: 640, height: 360))
    /// The transport's strip, under the spinner: black once the controls are gone.
    func shown() async throws -> Bool {
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        let strip = CGRect(x: 0, y: host.isFlipped ? 260 : 0, width: 640, height: 100)
        let picture = try #require(host.bitmapImageRepForCachingDisplay(in: strip))
        host.cacheDisplay(in: strip, to: picture)
        return hasContent(picture)
    }
    func waitFor(_ wanted: Bool) async throws {
        // 15 seconds left little room: with every other window test drawing too, this one took 52 (2026-12-25).
        let deadline = ContinuousClock.now + .seconds(60)
        isOver.value = !wanted
        while ContinuousClock.now < deadline { if try await shown() == wanted { return } }
        Issue.record("the controls never \(wanted ? "came" : "left")")
    }
    try await waitFor(true)
    await waitUntil { engine.started != nil }
    if paused {
        model.togglePlayback()
        try await waitFor(false)
        isOver.value = false
    }
    if swaps { await model.choose(.limit(8_000_000)) } else { engine.send(.landed) }
    if paused { try await waitFor(true) }
    try await waitFor(false)
    #expect(model.showsPlaying != paused)
    window.contentView = nil
    await model.stop()
}

@Test func seekClamps() {
    #expect(PlaybackClock.seekTarget(10 - 20, duration: 100) == 0)
    #expect(PlaybackClock.seekTarget(98 + 5, duration: 100) == 99)
    #expect(PlaybackClock.seekTarget(40, duration: 100) == 40)
    // Duration not known yet: only the start is a limit.
    #expect(PlaybackClock.seekTarget(30, duration: 0) == 30)
}

@Test func clockText() {
    #expect(PlaybackClock.text(1940) == "32:20")
    #expect(PlaybackClock.text(3723) == "1:02:03")
    #expect(PlaybackClock.text(5) == "0:05")
    #expect(PlayerControls.remaining(1240) == "−20:40")
}

/// A server that stops answering mid-playback: after 15 s of stall the player closes and says why.
@MainActor @Test func stallClosesWithCard() async {
    #expect(KeepUpOffer.stallLimit == .seconds(15))
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: FakeTransport { _ in (204, Data()) })
    let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: "i1", source: MediaSource(id: "m1", container: "mp4"))
    let model = PlayerModel(copy: copy, client: client, start: .resume(nil), sleep: { _ in }, makePlayer: { _ in AVPlayer() })
    model.noteStall(true)
    await waitUntil { model.error != nil }
    #expect(model.error == "Lost the connection to home.")
}

/// A stall that ends in time leaves playback alone.
@MainActor @Test func shortStallIsFine() async throws {
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: FakeTransport { _ in (204, Data()) })
    let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: "i1", source: MediaSource(id: "m1", container: "mp4"))
    let model = PlayerModel(
        copy: copy, client: client, start: .resume(nil), sleep: { _ in try await Task.sleep(for: .milliseconds(100)) },
        makePlayer: { _ in AVPlayer() })
    model.noteStall(true)
    model.noteStall(false)
    try await Task.sleep(for: .milliseconds(200))
    #expect(model.error == nil)
}

/// The controls over a still, compared by eye with the Player board.
@MainActor @Test func playerControlsRender() async throws {
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: FakeTransport { _ in (204, Data()) })
    var episode = BaseItem(id: "e7", name: "Don't Do Anything Rash", serverID: "s1", type: "Episode")
    (episode.seriesName, episode.parentIndexNumber, episode.indexNumber) = ("Harbour Lights", 4, 7)
    let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: "e7", source: MediaSource(id: "m1", container: "mp4"))
    let model = PlayerModel(copy: copy, client: client, start: .resume(nil), item: episode, makePlayer: { _ in AVPlayer() })
    model.freeze(time: 1940, duration: 3160, buffered: 2275, chapters: [300, 960, 1900, 2700], playing: true)
    #expect(PlayerControls.heading(episode).title == "Harbour Lights")
    #expect(PlayerControls.heading(episode).number == "S4, E7")
    func view(_ host: PlayerLayerHost) -> some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.25, green: 0.3, blue: 0.35), Color(red: 0.1, green: 0.1, blue: 0.12)], startPoint: .top, endPoint: .bottom)
            PlayerControls(
                model: model, host: host, fullScreen: false, panel: .constant(nil),
                seekStep: 5, close: {}, toggleFullScreen: {})
        }
        // As PlayerView lays it out: under the title bar.
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .transaction { $0.animation = nil }
    }
    let drawn = PlayerLayerHost()
    drawn.hasPicture = true
    let size = CGSize(width: 1440, height: 900)
    let rep = try await renderWindow(view(drawn), size: size, name: "player", appearance: .darkAqua, until: underTitleBar)
    // The timeline's played part, 808 pt down: white.
    func timeline(_ rep: NSBitmapImageRep) -> CGFloat {
        let k = CGFloat(rep.pixelsWide) / size.width
        return rep.colorAt(x: Int(100 * k), y: Int(808 * k))?.usingColorSpace(.sRGB)?.brightnessComponent ?? 0
    }
    #expect(timeline(rep) > 0.9)
    // Opening, with no frame yet: Back and the title alone over the spinner (owner, 2026-12-06: "dont think controls
    // should be shown if video is not playing").
    let opening = try await renderWindow(view(PlayerLayerHost()), size: size, name: "player-opening", appearance: .darkAqua, until: underTitleBar)
    #expect(timeline(opening) < 0.5)
}

@MainActor @Observable private final class Visibility { var shown = true }

/// The controls as `PlayerView` has them, but seen while they are hidden.
private struct SeenThroughout: View {
    let model: PlayerModel
    let host: PlayerLayerHost
    let controls: Visibility

    var body: some View {
        PlayerControls(
            model: model, host: host, fullScreen: false, panel: .constant(nil), seekStep: 5, close: {},
            toggleFullScreen: {},
            shown: controls.shown
        )
        .background(.black).transaction { $0.animation = nil }
    }
}

/// Hidden, the timeline doesn't follow the clock; as the controls come back it is where the film is by then.
@MainActor @Test func theHiddenTimelineStandsStill() async throws {
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!,
        identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: FakeTransport { _ in (204, Data()) })
    let copy = PlayableCopy(
        serverID: "s1", serverName: "home", itemID: "m1", source: MediaSource(id: "m1", container: "mp4"))
    let model = PlayerModel(copy: copy, client: client, start: .resume(nil), makePlayer: { _ in AVPlayer() })
    let (drawn, controls) = (PlayerLayerHost(), Visibility())
    drawn.hasPicture = true
    let (host, window) = offscreen(
        SeenThroughout(model: model, host: drawn, controls: controls), size: CGSize(width: 640, height: 360))
    /// Three quarters along the timeline, between its times: white once the film is past there.
    func isPlayedThere() async throws -> Bool {
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        let strip = CGRect(x: 480, y: host.isFlipped ? 240 : 60, width: 4, height: 60)
        let picture = try #require(host.bitmapImageRepForCachingDisplay(in: strip))
        host.cacheDisplay(in: strip, to: picture)
        return (0..<picture.pixelsHigh).contains {
            (picture.colorAt(x: 2, y: $0)?.usingColorSpace(.sRGB)?.brightnessComponent ?? 0) > 0.9
        }
    }
    func stand(at time: Double) {
        model.freeze(time: time, duration: 1_000, buffered: time, chapters: [], playing: true)
    }
    stand(at: 900)
    #expect(try await isPlayedThere())
    stand(at: 100)
    #expect(try await !isPlayedThere())
    controls.shown = false
    #expect(try await !isPlayedThere())
    stand(at: 900)
    #expect(try await !isPlayedThere())
    controls.shown = true
    #expect(try await isPlayedThere())
    window.contentView = nil
}

/// The title bar draws its own band in a snapshot; the player's shows the video under it.
@MainActor private func underTitleBar(_ window: NSWindow) -> Bool {
    window.titlebarAppearsTransparent = true
    return true
}

/// Back and the title sit just under the title bar's band, on the same left edge as the timeline, windowed or full
/// screen (owner, 2026-12-06: in the band, past the traffic lights, it "looks too high up and sits far from the left").
@MainActor @Test func theHeadingSitsUnderTheTitleBar() {
    // Where macOS puts the traffic lights in a window like the player's: titled, its toolbar hidden.
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1000, height: 600), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
        backing: .buffered, defer: false)
    let lights = [NSWindow.ButtonType.closeButton, .zoomButton].compactMap { window.standardWindowButton($0) }
        .map { $0.convert($0.bounds, to: nil) }.reduce(CGRect.null) { $0.union($1) }
    let band = window.frame.height - window.contentLayoutRect.height
    let lightsMidFromTop = window.frame.height - lights.midY
    // Back is 36 pt; the show's name is the first of the two lines beside it, 15 pt type.
    let back = CGRect(x: PlayerControls.margin, y: PlayerControls.top, width: 36, height: 36)
    #expect(back.minY >= band + 8 && back.minY > lightsMidFromTop + 12 && back.minY <= band + 16)
    #expect(back.minX == PlayerControls.margin)
}

/// The track panel over the controls, compared by eye with the Player board.
@MainActor @Test func trackPanelRenders() async throws {
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: FakeTransport { _ in (204, Data()) })
    let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: "m1", source: MediaSource(id: "m1", container: "mp4"))
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)")))
    let model = PlayerModel(copy: copy, client: client, start: .resume(nil), prefs: prefs, makePlayer: { _ in AVPlayer() })
    var sdh = MediaStream(type: "Subtitle", index: 4, language: "eng")
    sdh.isHearingImpaired = true
    let streams = [
        MediaStream(type: "Audio", index: 1, language: "eng", channels: 6), MediaStream(type: "Audio", index: 2, language: "eng", channels: 2),
        MediaStream(type: "Subtitle", index: 3, language: "eng"), sdh, MediaStream(type: "Subtitle", index: 5, language: "ara"),
        MediaStream(type: "Subtitle", index: 6, language: "cze"), MediaStream(type: "Subtitle", index: 7, language: "dan"),
    ]
    model.freeze(time: 1940, duration: 3160, buffered: 2275, chapters: [], playing: true, streams: streams, audio: 1, subtitle: 3)
    let view = ZStack(alignment: .bottomTrailing) {
        Color(red: 0.2, green: 0.24, blue: 0.28)
        TrackPanel(model: model).padding(.trailing, PlayerControls.margin).padding(.bottom, PlayerControls.panelBottom)
    }
    .environment(\.colorScheme, .dark)
    .transaction { $0.animation = nil }
    _ = try await renderWindow(view, size: CGSize(width: 1000, height: 560), name: "player-tracks", appearance: .darkAqua)
    model.moveSubtitles(by: -25)
    _ = try await renderWindow(view, size: CGSize(width: 1000, height: 560), name: "player-tracks-delay", appearance: .darkAqua)
}

/// The Delay slider draws no ticks: one a step made a dotted row under it (owner, 2026-12-06: "why are there little
/// ticks under the delay slider"). − and +, Z and X, and VoiceOver still move it 100 ms a step.
@MainActor @Test func theDelaySliderHasNoTicks() throws {
    var value = SubtitleSync.sliderRange.lowerBound
    let row = StepRow(
        title: "Delay", value: "", changed: false, names: ("", "", ""), reset: {}, down: {}, up: {},
        slider: Binding(get: { value }, set: { value = $0 }), range: SubtitleSync.sliderRange, neutral: 0)
    let rep = try renderWithHostingView(
        row.frame(width: 300).background(.black).environment(\.colorScheme, .dark), name: "delay-slider", appearance: .darkAqua)
    // The slider's line, right of the knob (at the far left) and short of +: the track, and nothing else.
    let scale = CGFloat(rep.pixelsWide) / 300
    let xs = Int(120 * scale)..<Int(250 * scale)
    let ys = Int(36 * scale)..<rep.pixelsHigh
    func brightness(_ x: Int, _ y: Int) -> CGFloat { rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.brightnessComponent ?? 0 }
    let changes = ys.map { y in xs.dropFirst().filter { abs(brightness($0, y) - brightness($0 - 1, y)) > 0.03 }.count }
    #expect(changes.max() ?? 0 < 8)
}

/// A long list (Severance has 42 subtitle tracks) scrolls as a page does: the bar shows over it while it moves, and the
/// list never pulls away from its heading and springs back inside the glass.
@MainActor @Test func aLongTrackListScrollsLikeAPage() async throws {
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: FakeTransport { _ in (204, Data()) })
    let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: "m1", source: MediaSource(id: "m1", container: "mkv"))
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)")))
    let model = PlayerModel(copy: copy, client: client, start: .resume(nil), prefs: prefs, makePlayer: { _ in AVPlayer() })
    let streams = [MediaStream(type: "Audio", index: 1, language: "eng", channels: 6)]
        + (2...43).map { MediaStream(type: "Subtitle", index: $0, language: "eng") }
    model.freeze(time: 30, duration: 3160, buffered: 60, chapters: [], playing: true, streams: streams, audio: 1, subtitle: 2)
    var list: NSScrollView?
    _ = try await renderWindow(
        TrackPanel(model: model).padding(40).environment(\.colorScheme, .dark).transaction { $0.animation = nil },
        size: CGSize(width: 700, height: 560), name: "player-tracks-long", appearance: .darkAqua,
        until: { window in
            list = descendants(of: window.contentView?.superview ?? NSView()).lazy.compactMap { $0 as? NSScrollView }.first
            return list?.verticalScrollElasticity == NSScrollView.Elasticity.none
        })
    let scroll = try #require(list)
    #expect(scroll.verticalScrollElasticity == .none)
    #expect(scroll.hasVerticalScroller && scroll.scrollerStyle == .overlay)
}

/// The subtitle delay is the show's on this server: the next episode opens with it, another show doesn't, and a
/// film's is its own. 100 ms a press.
@MainActor @Test func theSubtitleDelayFollowsTheShow() throws {
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)")))
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: FakeTransport { _ in (204, Data()) })
    func player(_ id: String, series: String?) -> PlayerModel {
        var item = BaseItem(id: id, name: id, serverID: "s1", type: series == nil ? "Movie" : "Episode")
        item.seriesID = series
        let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: id, source: MediaSource(id: id, container: "mkv"))
        return PlayerModel(copy: copy, client: client, start: .resume(nil), item: item, prefs: prefs, makePlayer: { _ in AVPlayer() })
    }
    let first = player("e1", series: "t1")
    #expect(first.subtitleOffset == 0)
    first.moveSubtitles(by: 3)
    first.moveSubtitles(by: -8)
    #expect(SubtitleSync.label(first.subtitleOffset) == "500 ms earlier" && first.subtitles.offset == first.subtitleOffset)
    #expect(player("e2", series: "t1").subtitleOffset == first.subtitleOffset)
    #expect(player("e9", series: "t2").subtitleOffset == 0 && player("m1", series: nil).subtitleOffset == 0)
    first.resetSubtitleOffset()
    #expect(player("e2", series: "t1").subtitleOffset == 0)
}

/// What the Mac kept in its old dictionaries is there the first time the shared memory is read, and what changes from
/// then on is kept in it. Fill is not the show's here, and changing anything else leaves the iPhone's alone.
@MainActor @Test func theMacsOldChangesMoveToTheSharedMemory() throws {
    let suite = "kinofin-tests-\(UUID().uuidString)"
    let defaults = try #require(testDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(["s1/t1": 1.25, "s1/t2": 0.75], forKey: Preferences.Key.speeds.rawValue)
    defaults.set(["s1/t1": -0.5], forKey: Preferences.Key.subtitleOffsets.rawValue)
    defaults.set(["s1/t1": 0.3], forKey: Preferences.Key.audioOffsets.rawValue)
    let prefs = Preferences(defaults: defaults)
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: FakeTransport { _ in (204, Data()) })
    func player(_ series: String) -> PlayerModel {
        var item = BaseItem(id: "e-\(series)", name: series, serverID: "s1", type: "Episode")
        item.seriesID = series
        let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: item.id, source: MediaSource(id: item.id, container: "mkv"))
        return PlayerModel(copy: copy, client: client, start: .resume(nil), item: item, prefs: prefs, makePlayer: { _ in AVPlayer() })
    }
    let old = player("t1")
    #expect(old.speed == 1.25 && old.subtitleOffset == -0.5 && old.audioOffset == 0.3 && old.subtitles.offset == -0.5)
    let memory = PlayerMemory(preferences: prefs)
    memory.remember(true, at: \.fills, for: "s1/t1")
    old.setSpeed(1)
    old.resetSubtitleOffset()
    let next = player("t1")
    #expect(next.speed == 1 && next.subtitleOffset == 0 && next.audioOffset == 0.3, "the old dictionaries are not read again")
    #expect(memory.changes(for: "s1/t1").fills && player("t2").speed == 0.75)
}

/// The Delay slider reaches 5 s either way in detents of 100 ms: where it's let go is on the grid, and it says so.
@MainActor @Test func theSliderMovesInTenthsOfASecond() throws {
    let model = try delayModel()
    model.subtitleSlider = 0.27
    #expect(model.subtitleOffset == 0.3 && SubtitleSync.label(model.subtitleSlider) == "300 ms later")
    model.subtitleSlider = -0.04
    #expect(model.subtitleOffset == 0 && SubtitleSync.label(model.subtitleSlider) == "On time")
    #expect(SubtitleSync.sliderRange == -5...5)
}

/// The Speed slider, let go between two speeds, takes the nearer; its ends are the slowest and the fastest.
@MainActor @Test func theSpeedSliderLandsOnASpeed() throws {
    let model = try delayModel()
    model.speedSlider = 1.3
    #expect(model.speed == 1.25 && model.speedSlider == 1.25)
    model.speedSlider = 1.95
    #expect(model.speed == 2 && PlayerModel.speedRange == 0.5...2)
}

/// − and + go on past the slider's 5 s to the minute's limit; the slider rests at its end meanwhile.
@MainActor @Test func theButtonsGoPastTheSlidersEnd() throws {
    let model = try delayModel()
    model.subtitleSlider = 5
    model.moveSubtitles(by: 1)
    #expect(model.subtitleOffset == 5.1 && model.subtitleSlider == 5)
    model.moveSubtitles(by: 1000)
    #expect(model.subtitleOffset == 60 && model.subtitleSlider == 5)
    model.moveSubtitles(by: -1200)
    #expect(model.subtitleOffset == -60 && model.subtitleSlider == -5)
}

@MainActor private func delayModel() throws -> PlayerModel {
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: FakeTransport { _ in (204, Data()) })
    let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: "m1", source: MediaSource(id: "m1", container: "mkv"))
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)")))
    return PlayerModel(copy: copy, client: client, start: .resume(nil), prefs: prefs, makePlayer: { _ in AVPlayer() })
}

/// A line as AVPlayer hands it over keeps its italics and the system's caption style, and is drawn where that says:
/// low and centred, or at the top for a line placed there.
@MainActor @Test func aSubtitleLineKeepsItsStyle() throws {
    func key(_ name: CFString) -> NSAttributedString.Key { NSAttributedString.Key(name as String) }
    let style: [NSAttributedString.Key: Any] = [
        key(kCMTextMarkupAttribute_BaseFontSizePercentageRelativeToVideoHeight): 5,
        key(kCMTextMarkupAttribute_ForegroundColorARGB): [1, 1, 1, 0], key(kCMTextMarkupAttribute_BackgroundColorARGB): [0.5, 0, 0, 0],
        key(kCMTextMarkupAttribute_CharacterEdgeStyle): kCMTextMarkupCharacterEdgeStyle_DropShadow as String,
        key(kCMTextMarkupAttribute_OrthogonalLinePositionPercentageRelativeToWritingDirection): 100,
    ]
    let string = NSMutableAttributedString(string: "two lines\nof text", attributes: style)
    string.addAttribute(key(kCMTextMarkupAttribute_ItalicStyle), value: true, range: NSRange(location: 0, length: 3))
    let cue = SubtitleCue(string)
    #expect(String(cue.text.characters) == "two lines\nof text")
    #expect(cue.size == 0.05 && cue.color == [1, 1, 1, 0] && cue.background == [0.5, 0, 0, 0] && cue.shadowed && !cue.top)
    let italic = cue.text.runs.filter { $0.inlinePresentationIntent == .emphasized }.map { String(cue.text[$0.range].characters) }
    #expect(italic == ["two"])
    var above = style
    above[key(kCMTextMarkupAttribute_OrthogonalLinePositionPercentageRelativeToWritingDirection)] = 10
    #expect(SubtitleCue(NSAttributedString(string: "A SIGN", attributes: above)).top)
    // A line with no style on it at all: white on half black, a thirtieth of the picture high.
    let plain = SubtitleCue(NSAttributedString(string: "plain"))
    #expect(plain.size == 0.0333 && plain.color == [1, 1, 1, 1] && !plain.shadowed && !plain.top)
}

@Test func skipButtonTitles() {
    #expect(SkipButton.title(.intro) == "Skip Intro")
    #expect(SkipButton.title(.outro) == "Skip Credits")
    #expect(SkipButton.title(.recap) == "Skip Recap")
}

/// A model playing an episode with a recap over its first minute; `recaps` is Skip recaps.
@MainActor private func recapModel(recaps: Bool = true) throws -> PlayerModel {
    let defaults = try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)"))
    defaults.set(recaps, forKey: Preferences.Key.skipRecaps.rawValue)
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: FakeTransport { _ in (204, Data()) })
    let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: "e7", source: MediaSource(id: "m1", container: "mp4"))
    let model = PlayerModel(
        copy: copy, client: client, start: .resume(nil), item: BaseItem(id: "e7", name: "E7", serverID: "s1", type: "Episode"),
        prefs: Preferences(defaults: defaults), makePlayer: { _ in AVPlayer() })
    model.freeze(time: 0, duration: 3000, buffered: 3000, chapters: [], playing: true)
    model.session.use([MediaSegment(kind: .recap, start: 0, end: 60)])
    return model
}

/// Plays `model` on from where it is to `to`, a tenth of a second at a time, as the player's clock does.
@MainActor private func play(_ model: PlayerModel, to end: Double, playing: Bool = true) {
    var time = model.time
    repeat {
        model.freeze(time: time, duration: 3000, buffered: 3000, chapters: [], playing: playing)
        model.checkSegments()
        time = (time * 10 + 1).rounded() / 10
    } while time <= end
}

/// Played into, a recap counts down 5 s on its Skip button, then skips; it counts once only.
@MainActor @Test func aRecapSkipsItselfAfterItsCountdown() throws {
    let model = try recapModel()
    play(model, to: 0)
    #expect(model.session.offer == .offer(to: 60, kind: .recap) && model.session.skipLeft == SkipOffers.countdown)
    play(model, to: 4.8)
    #expect(model.session.offer != nil && abs(model.session.skipLeft! - 0.2) < 0.01)
    play(model, to: 5)
    #expect(model.session.offer == nil && model.session.skipLeft == nil)
    // Back in it after all (here, the skip's seek not landing): the plain button, no second countdown.
    play(model, to: 5.3)
    #expect(model.session.offer == .offer(to: 60, kind: .recap) && model.session.skipLeft == nil)
}

/// Paused, with a panel open, or with the timeline held, the countdown waits and then carries on.
@MainActor @Test func aPauseHoldsTheCountdown() throws {
    let model = try recapModel()
    play(model, to: 2)
    // Paused, the clock stands still.
    for _ in 0..<50 { play(model, to: 2, playing: false) }
    #expect(abs(model.session.skipLeft! - 3) < 0.01)
    model.panelOpen = true
    play(model, to: 6)
    model.panelOpen = false
    model.scrubbing = true
    play(model, to: 10)
    model.scrubbing = false
    #expect(model.session.offer != nil && abs(model.session.skipLeft! - 3) < 0.01)
    play(model, to: 13)
    #expect(model.session.offer == nil)
}

/// A seek back into a recap, or a jump inside one, means it's being watched: the plain button, no countdown.
@MainActor @Test func aSeekBackIntoASegmentDoesntCountDown() throws {
    let model = try recapModel()
    model.freeze(time: 120, duration: 3000, buffered: 3000, chapters: [], playing: true)
    model.checkSegments()
    model.freeze(time: 30, duration: 3000, buffered: 3000, chapters: [], playing: true)
    model.checkSegments()
    #expect(model.session.offer == .offer(to: 60, kind: .recap) && model.session.skipLeft == nil)
    play(model, to: 40)
    #expect(model.session.offer != nil && model.session.skipLeft == nil)
    // Counting, then 5 s back with a key: it stops.
    let other = try recapModel()
    play(other, to: 3)
    other.freeze(time: 0, duration: 3000, buffered: 3000, chapters: [], playing: true)
    other.checkSegments()
    #expect(other.session.offer != nil && other.session.skipLeft == nil)
}

/// The ring promises seconds of watching: a resume into a recap is watching it, a recap ending sooner has no ring,
/// and at 2× the 5 s are still 5 s.
@MainActor @Test func theCountdownKeepsItsWord() throws {
    let resumed = try recapModel()
    resumed.freeze(time: 20, duration: 3000, buffered: 3000, chapters: [], playing: true)
    resumed.checkSegments()
    #expect(resumed.session.offer != nil && resumed.session.skipLeft == nil)
    let short = try recapModel()
    short.session.use([MediaSegment(kind: .recap, start: 0, end: 4)])
    play(short, to: 1)
    #expect(short.session.offer != nil && short.session.skipLeft == nil)
    let fast = try recapModel()
    fast.setSpeed(2)
    play(fast, to: 5)
    #expect(fast.session.offer != nil && abs(fast.session.skipLeft! - 2.5) < 0.01)
    play(fast, to: 10)
    #expect(fast.session.offer == nil)
}

/// Skip recaps, off: today's plain button.
@MainActor @Test func theSettingTurnsItOff() throws {
    let model = try recapModel(recaps: false)
    play(model, to: 10)
    #expect(model.session.offer == .offer(to: 60, kind: .recap) && model.session.skipLeft == nil)
    #expect(Preferences(defaults: try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)"))).skipRecaps)
}

/// The Skip button partway through its countdown, compared by eye with Up Next's ring.
@MainActor @Test func skipButtonCountdownRenders() async throws {
    let view = ZStack {
        Color(red: 0.2, green: 0.24, blue: 0.28)
        VStack(spacing: 16) {
            SkipButton(kind: .recap, left: 2) {}
            SkipButton(kind: .recap) {}
        }
    }
    .environment(\.colorScheme, .dark)
    .transaction { $0.animation = nil }
    _ = try await renderWindow(view, size: CGSize(width: 300, height: 140), name: "player-skip-countdown", appearance: .darkAqua)
}

@MainActor private func upNextModel(
    type: ItemKind, unattended: Int = 0, sleep: @escaping @Sendable (Duration) async throws -> Void
) throws -> PlayerModel {
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: FakeTransport { _ in (204, Data()) })
    let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: "e7", source: MediaSource(id: "m1", container: "mp4"))
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)")))
    return PlayerModel(
        copy: copy, client: client, start: .resume(nil), item: BaseItem(id: "e7", name: "E7", serverID: "s1", type: type),
        prefs: prefs, unattended: unattended, sleep: sleep, makePlayer: { _ in AVPlayer() })
}

@MainActor @Test func ignoredRemoteCommandsDoNotAttendButManualNextDoes() throws {
    let model = try upNextModel(type: "Episode", unattended: 3, sleep: { _ in })
    let next = BaseItem(id: "e8", name: "E8", serverID: "s1", type: "Episode")
    var count: Int?
    model.onPlayNext = { _, _, unattended in count = unattended }
    model.freeze(time: 2993, duration: 3000, buffered: 3000, chapters: [], playing: true, next: next)
    model.session.updateUpNext()
    model.remote(.subtitle(1), from: "another server")
    #expect(model.session.asksStillWatching && !model.session.countingDown && count == nil)
    model.session.play()
    #expect(count == 0 && model.session.attended)
}

/// A movie, or a finale with nothing after it: Up Next never starts.
@MainActor @Test func movieHasNoUpNext() throws {
    let model = try upNextModel(type: "Movie", sleep: { _ in })
    model.freeze(time: 2990, duration: 3000, buffered: 3000, chapters: [], playing: true)
    model.session.updateUpNext()
    #expect(model.session.upNext == nil)
}

@MainActor @Test func countdownPlays() async throws {
    let model = try upNextModel(type: "Episode", sleep: { _ in })
    let next = BaseItem(id: "e8", name: "E8", serverID: "s1", type: "Episode")
    var played: [String] = []
    model.onPlayNext = { played.append($0.id); #expect($2 == 1) }
    // The card going up is the moment to fetch what playing the next one will ask for.
    var warmed: [String] = []
    model.onUpNext = { warmed.append($0.id) }
    model.freeze(time: 2975, duration: 3000, buffered: 3000, chapters: [], playing: true, next: next)
    model.session.updateUpNext()
    // No credits known: the card is up, but its countdown waits to end with the episode.
    #expect(model.session.upNext?.id == "e8" && !model.session.countingDown && warmed == ["e8"])
    model.freeze(time: 2993, duration: 3000, buffered: 3000, chapters: [], playing: true, next: next)
    model.session.updateUpNext()
    await waitUntil { !played.isEmpty }
    #expect(played == ["e8"])
}

@MainActor @Test func cancelledUpNextStaysAway() throws {
    let model = try upNextModel(type: "Episode", sleep: { _ in try await Task.sleep(for: .seconds(3600)) })
    model.freeze(time: 2975, duration: 3000, buffered: 3000, chapters: [], playing: true, next: BaseItem(id: "e8", name: "E8", serverID: "s1", type: "Episode"))
    model.session.updateUpNext()
    model.session.cancelUpNext()
    model.session.updateUpNext()
    #expect(model.session.upNext == nil)
}

/// Playback Info shares the top right with the pill and the keep-up card: it sits under whichever shows, not over it.
@Test func playbackInfoSitsUnderTheCard() {
    #expect(PlayerView.infoTop(pill: false, card: false) == PlayerControls.top)
    #expect(PlayerView.infoTop(pill: true, card: false) == PlayerControls.top + 48)
    #expect(PlayerView.infoTop(pill: false, card: true) == PlayerControls.top + 60)
}

/// Played over AirPlay, nothing draws here, yet the timeline and the AirPlay button to come back must show.
@Test func airPlayCountsAsAPicture() {
    #expect(!PlayerLayerHost.pictureUp(drawn: false, external: false, held: false))
    #expect(PlayerLayerHost.pictureUp(drawn: false, external: true, held: false))
    #expect(PlayerLayerHost.pictureUp(drawn: false, external: false, held: true))
    #expect(PlayerLayerHost.pictureUp(drawn: true, external: false, held: false))
}

/// The Up Next card and the credits pill, compared by eye with the Up Next board.
@MainActor @Test func upNextRenders() async throws {
    var next = BaseItem(id: "e8", name: "Don't Leave Me Hanging Here", serverID: "s1", type: "Episode")
    (next.indexNumber, next.runTimeTicks) = (8, 51 * 600_000_000)
    let view = ZStack {
        Color(red: 0.2, green: 0.24, blue: 0.28)
        Color.black.opacity(0.4)
        SkipPill(kind: .outro) {}
            .padding(.top, PlayerControls.top).padding(.trailing, PlayerControls.margin)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        UpNextCard(next: next, art: nil, countdown: 8, counting: true, play: {}, cancel: {})
            .padding(.trailing, PlayerControls.margin).padding(.bottom, 48)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
    }
    .environment(\.colorScheme, .dark)
    .transaction { $0.animation = nil }
    _ = try await renderWindow(view, size: CGSize(width: 1000, height: 560), name: "player-upnext", appearance: .darkAqua)
}

/// The Episodes panel: watched, Now Playing, and a blurred spoiler, compared by eye with the board.
@MainActor @Test func episodesPanelRenders() async throws {
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: FakeTransport { _ in (204, Data()) })
    func episode(_ n: Int, _ name: String, played: Bool = false) -> BaseItem {
        var e = BaseItem(id: "e\(n)", name: name, serverID: "s1", type: "Episode")
        (e.parentIndexNumber, e.indexNumber, e.runTimeTicks, e.seriesName) = (4, n, 51 * 600_000_000, "Harbour Lights")
        e.userData = UserData(played: played)
        return e
    }
    let episodes = [episode(5, "Give Us a Moment", played: true), episode(6, "You Look Horrible", played: true), episode(7, "Don't Do Anything Rash"), episode(8, "Don't Leave Me Hanging Here")]
    let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: "e7", source: MediaSource(id: "m1", container: "mp4"))
    let model = PlayerModel(copy: copy, client: client, start: .resume(nil), item: episodes[2], makePlayer: { _ in AVPlayer() })
    model.freeze(time: 1940, duration: 3160, buffered: 2275, chapters: [], playing: true, episodes: episodes)
    let view = ZStack(alignment: .bottomTrailing) {
        Color(red: 0.2, green: 0.24, blue: 0.28)
        EpisodesPanel(model: model) { _ in }.padding(.trailing, PlayerControls.margin).padding(.bottom, PlayerControls.panelBottom)
    }
    .environment(\.colorScheme, .dark)
    .transaction { $0.animation = nil }
    _ = try await renderWindow(view, size: CGSize(width: 1100, height: 560), name: "player-episodes", appearance: .darkAqua)
}

/// A PGS bitmap lands where its frame puts it, scaled to the player, and only while it's on screen.
@MainActor @Test func pgsDrawnInPlace() throws {
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: FakeTransport { _ in (204, Data()) })
    let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: "m1", source: MediaSource(id: "m1", container: "mkv"))
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)")))
    let model = PlayerModel(copy: copy, client: client, start: .resume(nil), prefs: prefs, makePlayer: { _ in AVPlayer() })
    let white = PGSImage(x: 760, y: 960, width: 400, height: 60, rgba: [UInt8](repeating: 255, count: 400 * 60 * 4))
    let sets = [PGSDisplaySet(start: 1, end: 3, screenWidth: 1920, screenHeight: 1080, images: [white])]
    func brightness(at time: Double, _ x: CGFloat, _ y: CGFloat) throws -> CGFloat {
        model.freeze(time: time, duration: 100, buffered: 0, chapters: [], playing: true, pgs: sets)
        let rep = try renderWithHostingView(ZStack { Color.black; PGSOverlay(model: model) }.frame(width: 960, height: 540), name: "pgs")
        let k = CGFloat(rep.pixelsWide) / 960
        return try #require(rep.colorAt(x: Int(x * k), y: Int(y * k))?.usingColorSpace(.sRGB)).brightnessComponent
    }
    // The bitmap's centre, (960, 990) in its 1920 × 1080 frame, is (480, 495) at half size.
    #expect(try brightness(at: 2, 480, 495) > 0.9)
    #expect(try brightness(at: 2, 480, 200) < 0.1)
    #expect(try brightness(at: 4, 480, 495) < 0.1)
    // A second late (the delay): on from 2 s to 4 s.
    model.moveSubtitles(by: 10)
    #expect(try brightness(at: 1.5, 480, 495) < 0.1)
    #expect(try brightness(at: 3.5, 480, 495) > 0.9)
    #expect(try brightness(at: 4.5, 480, 495) < 0.1)
}

/// The app's own drawing of a text subtitle, while there is a delay: low and centred on the picture.
@MainActor @Test func textSubtitlesRender() async throws {
    var line = SubtitleCue(text: AttributedString("Keep the lamp lit until I’m back.\nWhatever you hear."))
    line.text[line.text.range(of: "Whatever you hear.")!].inlinePresentationIntent = .emphasized
    var sign = SubtitleCue(text: AttributedString("HARBOUR OFFICE"))
    sign.top = true
    let view = ZStack {
        LinearGradient(colors: [Color(red: 0.25, green: 0.3, blue: 0.36), Color(red: 0.08, green: 0.09, blue: 0.1)], startPoint: .top, endPoint: .bottom)
        TextSubtitleOverlay.Lines(cues: [line, sign])
    }
    let rep = try await renderWindow(view, size: CGSize(width: 1280, height: 720), name: "player-subtitles", appearance: .darkAqua)
    #expect(hasContent(rep))
}

/// Hover lights at once, as a Mac's own lists do, and leaves quickly: a 0.1 s fade in on the system's gentle curve read
/// as sluggish (2026-12-01).
@Test func hoverIsImmediate() throws {
    let fade = try #require(Motion.hoverFade(reduceMotion: false))
    #expect(fade.in == 0 && fade.out <= 0.15)
}

/// Minimised to Picture in Picture, the hidden player must not answer the Playback menu's plain keys: typing in Search
/// toggled full screen and cycled tracks, and the arrows seeked. Nor while the command bar is open.
@Test func playerKeysOnlyWhileShown() {
    #expect(PlayerView.takesKeys(commandBarOpen: false, minimized: false))
    #expect(!PlayerView.takesKeys(commandBarOpen: true, minimized: false))
    #expect(!PlayerView.takesKeys(commandBarOpen: false, minimized: true))
    // With the Mac's keyboard navigation on, a focused control (Back) took Space and closed the player (owner,
    // 2026-12-06): Space plays and pauses, whatever holds focus, unless text is being typed.
    #expect(PlayerView.spacePlays(keyCode: 49, modifiers: [], typing: false, takesKeys: true))
    #expect(PlayerView.spacePlays(keyCode: 49, modifiers: [.capsLock], typing: false, takesKeys: true))
    #expect(!PlayerView.spacePlays(keyCode: 49, modifiers: [], typing: true, takesKeys: true))
    #expect(!PlayerView.spacePlays(keyCode: 49, modifiers: [.command], typing: false, takesKeys: true))
    #expect(!PlayerView.spacePlays(keyCode: 49, modifiers: [], typing: false, takesKeys: false))
    #expect(!PlayerView.spacePlays(keyCode: 36, modifiers: [], typing: false, takesKeys: true))
}

/// Muted, the volume bar is empty; unmuted, it's back where it was; dragging it unmutes (2026-12-01).
@MainActor @Test func muteEmptiesTheVolumeBar() {
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: FakeTransport { _ in (204, Data()) })
    let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: "i1", source: MediaSource(id: "m1", container: "mp4"))
    let model = PlayerModel(copy: copy, client: client, start: .resume(nil), sleep: { _ in }, makePlayer: { _ in AVPlayer() })
    model.volume = 0.6
    model.muted = true
    #expect(model.shownVolume == 0)
    model.muted = false
    #expect(model.shownVolume == 0.6)
    model.muted = true
    model.shownVolume = 0.3
    #expect(!model.muted && model.volume == 0.3)
}

/// Under the pointer the timeline shows the scene there, cut from the server's thumbnail sheet, with its time (owner,
/// 2026-12-01).
@MainActor @Test func timelineShowsTheSceneUnderThePointer() throws {
    // One 2 × 1 sheet of 160 × 90 thumbnails, a thumbnail every 10 s: red, then white.
    let context = try #require(CGContext(
        data: nil, width: 320, height: 90, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 160, height: 90))
    context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
    context.fill(CGRect(x: 160, y: 0, width: 160, height: 90))
    let sheet = try #require(context.makeImage())
    let trickplay = try JSONDecoder().decode(
        Trickplay.self,
        from: Data(#"{"Width":160,"Height":90,"TileWidth":2,"TileHeight":1,"ThumbnailCount":2,"Interval":10000}"#.utf8))
    // At 15 s of 20, the second thumbnail: white.
    let timeline = Timeline(
        time: 2, duration: 20, buffered: 8, chapters: [], step: 5, trickplay: trickplay, sheets: [0: sheet], seek: { _ in },
        hover: 0.75)
    let rep = try renderWithHostingView(
        ZStack(alignment: .bottom) { Color.black; timeline.padding(.horizontal, 24).padding(.bottom, 20) }.frame(width: 800, height: 300),
        name: "timeline-preview")
    let k = CGFloat(rep.pixelsWide) / 800
    // The thumbnail is 192 × 108, centred over 75 % of the bar (24 + 0.75 × 752 = 588), its bottom 16 pt over the bar.
    let bar = 300 - 20 - 23 - 8.5
    let color = try #require(rep.colorAt(x: Int(588 * k), y: Int((bar - 16 - 30 - 54) * k))?.usingColorSpace(.sRGB))
    #expect(color.redComponent > 0.9 && color.greenComponent > 0.9)
}

/// The card that offers a lighter stream when playback keeps stopping, top right over a frame: one line, the
/// offer, and a close button.
@MainActor @Test func theKeepUpCardRenders() async throws {
    let card = ZStack(alignment: .topTrailing) {
        LinearGradient(colors: [.indigo, .black], startPoint: .top, endPoint: .bottom)
        KeepUpCard(offer: KeepUpOffer(limit: 8_000_000, sdr: false)) {} close: {}.padding(.trailing, 24).padding(.top, PlayerControls.top)
    }
    .frame(width: 900, height: 400)
    .ignoresSafeArea()
    #expect(hasContent(try await renderWindow(card, size: CGSize(width: 900, height: 400), name: "player-keep-up", appearance: .darkAqua, until: underTitleBar)))
    let sdr = ZStack(alignment: .topTrailing) {
        LinearGradient(colors: [.indigo, .black], startPoint: .top, endPoint: .bottom)
        KeepUpCard(offer: KeepUpOffer(limit: 12_000_000, sdr: true)) {} close: {}.padding(.trailing, 24).padding(.top, PlayerControls.top)
    }
    .frame(width: 900, height: 400)
    .ignoresSafeArea()
    #expect(hasContent(try await renderWindow(sdr, size: CGSize(width: 900, height: 400), name: "player-keep-up-sdr", appearance: .darkAqua, until: underTitleBar)))
    #expect(KeepUpOffer(limit: 12_000_000, sdr: true).button == "Play at 12 Mbps in SDR")
}

/// Playback Info's first row says which engine plays, and why mpv does when it chose itself.
@Test func infoPanelNamesTheEngine() {
    #expect(PlaybackInfoPanel.engine(.avPlayer, reason: nil) == "AVPlayer")
    #expect(PlaybackInfoPanel.engine(.mpv, reason: nil) == "mpv")
    #expect(PlaybackInfoPanel.engine(.mpv, reason: "These subtitles keep their own style.") == "mpv. These subtitles keep their own style.")
}

/// Under mpv, Picture in Picture stays where it was, dimmed, and AirPlay's button goes: mpv's audio follows the
/// system's output. SwiftUI builds no accessibility tree offscreen, so the glyph's brightness and the route picker's
/// view are what's checked.
@MainActor @Test func pipDisabledUnderMPV() async throws {
    let answer = Data(#"{"MediaSources":[{"Id":"m1","Container":"mkv","SupportsDirectPlay":true}],"PlaySessionId":"ps1"}"#.utf8)
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1",
        transport: FakeTransport { $0.url?.path.hasSuffix("/PlaybackInfo") == true ? (200, answer) : (204, Data()) })
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)")))
    let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: "i1", source: MediaSource(id: "m1", container: "mkv"))
    let movie = BaseItem(id: "i1", name: "Harbour Lights", serverID: "s1", type: "Movie")
    let size = CGSize(width: 1440, height: 900)
    func render(_ engine: EngineSetting) async throws -> (NSBitmapImageRep, routePickers: Int) {
        prefs.engineSetting = engine
        let model = PlayerModel(
            copy: copy, client: client, start: .resume(nil), item: movie, prefs: prefs, makePlayer: { _ in AVPlayer() },
            mpv: { _ in FakeEngine() })
        await model.start()
        #expect(model.engineKind == (engine == .mpv ? .mpv : .avPlayer))
        model.freeze(time: 1940, duration: 3160, buffered: 2275, chapters: [], playing: true)
        let host = PlayerLayerHost(prefs: prefs)
        host.attach(model.engine)
        host.hasPicture = true
        let view = PlayerControls(model: model, host: host, fullScreen: false, panel: .constant(nil), seekStep: 5,
            close: {}, toggleFullScreen: {})
            .background(Color(red: 0.2, green: 0.22, blue: 0.25)).ignoresSafeArea().environment(\.colorScheme, .dark)
            .transaction { $0.animation = nil }
        let rep = try await renderWindow(view, size: size, name: "player-\(engine.rawValue)", appearance: .darkAqua, until: underTitleBar)
        let (hosting, window) = offscreen(view, size: size)
        hosting.layoutSubtreeIfNeeded()
        let pickers = descendants(of: hosting).count { $0 is AVRoutePickerView }
        _ = window
        await model.stop()
        return (rep, pickers)
    }
    let (av, avPickers) = try await render(.avPlayer)
    let (mpv, mpvPickers) = try await render(.mpv)
    #expect(avPickers == 1 && mpvPickers == 0)
    // The brightest pixel in a button's square, `slot` buttons in from the trailing margin: Full Screen is 0.
    func glyph(_ rep: NSBitmapImageRep, slot: Int) -> CGFloat {
        let k = CGFloat(rep.pixelsWide) / size.width
        let midX = size.width - PlayerControls.margin - 18 - CGFloat(slot) * 42
        var brightest: CGFloat = 0
        for x in stride(from: midX - 14, through: midX + 14, by: 1) {
            for y in stride(from: 830.0, through: 880, by: 1) {
                brightest = max(brightest, rep.colorAt(x: Int(x * k), y: Int(y * k))?.usingColorSpace(.sRGB)?.brightnessComponent ?? 0)
            }
        }
        return brightest
    }
    // AVPlayer: Subtitles and Audio, Picture in Picture, AirPlay, Full Screen. mpv: AirPlay's gone.
    #expect(glyph(av, slot: 2) > 0.9 && glyph(mpv, slot: 1) < 0.6 && glyph(mpv, slot: 0) > 0.9)
}
