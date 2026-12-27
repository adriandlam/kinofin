import AVFoundation
import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

/// Each edge and font as the app draws it: yellow serif with an outline on no box, white rounded with a shadow on a
/// solid one, a small monospaced line on the translucent box.
@MainActor @Test func styledSubtitlesRender() async throws {
    let base = SubtitleCue(text: AttributedString("Keep the lamp lit until I’m back."))
    var sign = base.styled(SubtitleStyle(size: .small, font: .monospaced))
    sign.text = AttributedString("HARBOUR OFFICE")
    sign.top = true
    var last = base.styled(SubtitleStyle(background: .solid, edge: .dropShadow, font: .rounded))
    last.text = AttributedString("Whatever you hear.")
    let view = ZStack {
        LinearGradient(
            colors: [Color(red: 0.85, green: 0.8, blue: 0.7), Color(red: 0.2, green: 0.2, blue: 0.22)],
            startPoint: .top, endPoint: .bottom)
        TextSubtitleOverlay.Lines(cues: [
            sign,
            base.styled(SubtitleStyle(size: .large, color: .yellow, background: .none, edge: .outline, font: .serif)),
            last,
        ])
    }
    let rep = try await renderWindow(
        view, size: CGSize(width: 1280, height: 720), name: "player-subtitles-styled", appearance: .darkAqua)
    #expect(hasContent(rep))
}

/// The lines sit on the picture, not the window: a 2.39:1 film in a 16:9 window leaves bars above and below, and
/// Fill and the zoom move the picture's edges, cut to the window (owner: the default subtitles looked bad; they sat
/// in the bar under the picture, 2026-12-06).
@Test func linesGoOnThePicture() {
    let window = CGSize(width: 1920, height: 1021)
    func picture(_ video: CGSize, fills: Bool = false, zoom: Double = 1) -> [Double] {
        let r = TextSubtitleOverlay.picture(in: window, video: video, fills: fills, zoom: zoom)
        return [r.minX, r.minY, r.width, r.height].map { (Double($0) * 100).rounded() / 100 }
    }
    let scope = CGSize(width: 1920, height: 804)
    #expect(picture(scope) == [0, 108.5, 1920, 804])
    #expect(picture(scope, fills: true) == [0, 0, 1920, 1021])
    #expect(picture(scope, zoom: 0.5) == [480, 309.5, 960, 402])
    #expect(picture(scope, zoom: 2) == [0, 0, 1920, 1021])
    // Not known yet (or the settings preview): the whole view.
    #expect(picture(.zero) == [0, 0, 1920, 1021])
}

/// As AVPlayer draws the system's default: the box's bottom 5% of the picture's height above the picture's, the text
/// 1/32 of the picture high, on a 50% black box with the system's 8 pt corners. A 1920 × 1021 window with a 2.39:1
/// picture, then a 16:9 one.
@MainActor @Test func defaultSubtitlesSitOnThePicture() async throws {
    for (name, video) in [("scope", CGSize(width: 1920, height: 804)), ("flat", CGSize(width: 1920, height: 1080))] {
        let window = CGSize(width: 1920, height: 1021)
        let picture = TextSubtitleOverlay.picture(in: window, video: video, fills: false, zoom: 1)
        var cue = SubtitleCue(text: AttributedString("In case we don’t come back."))
        cue.size = 0.031
        let view = ZStack {
            Color.black
            Color(red: 0.3, green: 0.45, blue: 0.5).frame(width: picture.width, height: picture.height)
            TextSubtitleOverlay.Lines(cues: [cue], video: video)
        }
        .frame(width: window.width, height: window.height)
        let rep = try renderWithHostingView(view, name: "player-subtitles-default-\(name)", appearance: .darkAqua)
        // The box's bottom edge, up the middle from the picture's bottom: the first pixel that isn't the picture.
        let scale = CGFloat(rep.pixelsHigh) / window.height
        let pictureColor = try #require(rep.colorAt(x: rep.pixelsWide / 2, y: Int((picture.maxY - 2) * scale)))
        let bottom = try #require(
            stride(from: Int((picture.maxY - 1) * scale), to: Int(picture.minY * scale), by: -1).first { y in
                rep.colorAt(x: rep.pixelsWide / 2, y: y) != pictureColor
            })
        #expect(abs(CGFloat(bottom) / scale - (picture.maxY - picture.height * 0.05)) < 2, "\(name)")
    }
}

/// Following the system, the pane shows the system's style; changing any part of it makes it Custom, the rest kept
/// as the system has it.
@Test func changingAPartLeavesTheSystemStyle() {
    let system = SubtitleStyle(size: .small, color: .yellow, background: .solid)
    #expect(
        SettingsChoices.change(nil, system: system) { $0.size = .large }
            == SubtitleStyle(size: .large, color: .yellow, background: .solid))
    let custom = SubtitleStyle(edge: .outline)
    #expect(
        SettingsChoices.change(custom, system: system) { $0.font = .serif }
            == SubtitleStyle(edge: .outline, font: .serif)
    )
}

/// The preview: a line in the chosen style over the still, at its size on a 16:9 picture.
@MainActor @Test func subtitlePreviewRenders() async throws {
    for (name, style) in [
        ("custom", SubtitleStyle(size: .large, color: .yellow, background: .none, edge: .outline)),
        ("system", SubtitleStyle()),
    ] {
        let rep = try await renderWindow(
            SubtitlePreview(style: style, still: nil).frame(width: 640), name: "settings-subtitle-preview-\(name)",
            appearance: .darkAqua)
        #expect(hasContent(rep))
    }
}

/// Turned off in place while the app draws them, the line on screen goes with them. AVPlayer hands over nothing when
/// a file's subtitles are deselected, so the line it last handed over stayed until its end (2026-12-05).
@MainActor @Test(.timeLimit(.minutes(10))) func subtitlesTurnedOffInPlaceLeaveTheScreen() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    // Ten minutes of black with an English and a French line for the first nine: long enough to outlast a busy run.
    let file = folder.appending(path: "subtitles.mp4")
    try Fixture.data("subtitles.mp4").write(to: file)
    let info = #"""
        {"MediaSources":[{"Id":"m1","Container":"mp4","SupportsDirectPlay":true,"MediaStreams":[
        {"Type":"Video","Index":0,"Codec":"h264"},
        {"Type":"Subtitle","Index":1,"Codec":"mov_text","Language":"eng"},
        {"Type":"Subtitle","Index":2,"Codec":"mov_text","Language":"fra"}]}],"PlaySessionId":"ps1"}
        """#
    let transport = FakeTransport { request in
        request.url?.path.hasSuffix("/PlaybackInfo") == true ? (200, Data(info.utf8)) : (204, Data())
    }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: transport)
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)")))
    let model = PlayerModel(
        copy: PlayableCopy(serverID: "s1", serverName: "home", itemID: "i1", source: MediaSource(id: "m1", container: "mp4")),
        client: client, start: .resume(nil), prefs: prefs,
        sleep: { [settle = PlayerModel.trackSettle] in if $0 != settle { try await Task.sleep(for: .seconds(3600)) } },
        makePlayer: { _ in AVPlayer(url: file) })
    model.subtitles.style = SubtitleStyle()
    await model.start()
    #expect(model.method == .directPlay)
    // French: the file starts on English's forced-only option, and the whole of the same track hands over nothing new.
    await waitUntil { (model.player?.currentTime().seconds ?? 0) > 1 }
    model.select(subtitle: 2)
    // AVPlayer hands the line over only between other tests' window renders on the main thread, which in a full run
    // is later than any count of turns or seconds (30 s was tried, 2026-12-17). So the wait is on the hand-over
    // itself, and gives up when the film is past its last French line, nine minutes in: none can come after that.
    while model.subtitles.cues.map({ String($0.text.characters) }) != ["French line"] {
        guard let player = model.player, model.error == nil, player.currentTime().seconds < 540 else {
            Issue.record("AVPlayer handed over no French line while the film had one")
            break
        }
        try await Task.sleep(for: .milliseconds(20))
    }
    model.select(subtitle: nil)
    await waitUntil { model.subtitles.cues.isEmpty }
    await model.stop()
}

/// A text file beside an MP4 had the server repackage the film. It plays on as it is, and Kinofin draws the lines; the
/// file's own track is the player's to show, and Picture in Picture gets a stream with the lines in it.
@MainActor @Test func aTextFileBesideTheFilmIsDrawnOverIt() async throws {
    let info = #"""
        {"MediaSources":[{"Id":"m1","Container":"mp4","SupportsDirectPlay":true,"MediaStreams":[
        {"Type":"Video","Index":0,"Codec":"h264"},{"Type":"Subtitle","Index":1,"Codec":"mov_text","Language":"eng"},
        {"Type":"Subtitle","Index":2,"Codec":"mov_text","Language":"fra"},
        {"Type":"Subtitle","Index":3,"Codec":"subrip","IsExternal":true}]}],"PlaySessionId":"ps1"}
        """#
    let transport = FakeTransport { request in
        let path = request.url?.path ?? ""
        if path.hasSuffix("/3/Stream.srt") { return (200, Data("1\n00:00:00,000 --> 00:10:00,000\nBeside\n".utf8)) }
        return path.hasSuffix("/PlaybackInfo") ? (200, Data(info.utf8)) : (204, Data())
    }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!,
        identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T", userID: "u1", transport: transport)
    let film = try fixtureFile("subtitles.mp4")
    let source = try #require(JSONDecoder().decode(PlaybackInfo.self, from: Data(info.utf8)).mediaSources.first)
    let model = PlayerModel(
        copy: PlayableCopy(serverID: "s1", serverName: "home", itemID: "i1", source: source),
        client: client, start: .resume(nil),
        prefs: Preferences(defaults: try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)"))),
        tracks: (nil, 3), sleep: { if $0 != PlayerModel.trackSettle { try await Task.sleep(for: .seconds(3600)) } },
        makePlayer: { _ in AVPlayer(url: film) })
    func opens() -> Int { transport.requests.count { $0.url?.path.hasSuffix("/PlaybackInfo") == true } }
    await model.start()
    let item = try #require(model.player?.currentItem)
    let group = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
    func shown() -> String? { item.currentMediaSelection.selectedMediaOption(in: group)?.extendedLanguageTag }
    await waitUntil { model.subtitles.file?.map(\.text) == ["Beside"] && shown() == nil && model.isPlaying }
    model.select(subtitle: 2)
    await waitUntil { shown() == "fr" }
    #expect(model.subtitles.file == nil)
    model.select(subtitle: 3)
    await waitUntil { model.subtitles.file != nil && shown() == nil }
    #expect(opens() == 1 && model.method == .directPlay && model.subtitleIndex == 3)
    await model.stop()
}
