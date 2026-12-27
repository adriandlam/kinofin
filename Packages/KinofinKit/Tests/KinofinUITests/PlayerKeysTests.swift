import AppKit
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

@Test func keyMap() {
    func action(_ key: KeyEquivalent, _ modifiers: EventModifiers = []) -> PlayerAction? {
        PlayerAction.for(key: key, modifiers: modifiers, step: 5, bigStep: 20)
    }
    #expect(action(.space) == .toggle)
    #expect(action(.leftArrow) == .seek(-5))
    #expect(action(.rightArrow) == .seek(5))
    #expect(action(.leftArrow, .shift) == .seek(-20))
    #expect(action(.rightArrow, .shift) == .seek(20))
    #expect(action(.upArrow) == .volume(0.1))
    #expect(action(.downArrow) == .volume(-0.1))
    #expect(action("m") == .mute)
    #expect(action("f") == .fullScreen)
    #expect(action("s") == .cycleSubtitles)
    #expect(action("c") == .toggleSubtitles)
    #expect(action("a") == .cycleAudio)
    #expect(action("i", .command) == .info)
    #expect(action(.escape) == .escape)
    #expect(action("q") == nil)
    #expect(action("f", .command) == nil)
}

/// Every key the player answers to is in the Playback menu, with its key beside it.
@Test func menuListsEveryKey() {
    let menu = PlayerAction.menu(step: 5, bigStep: 20, playing: true)
    #expect(menu.map(\.title) == [
        "Pause", "Back 5 Seconds", "Forward 5 Seconds", "Back 20 Seconds", "Forward 20 Seconds", "Previous Chapter", "Next Chapter",
        "Slower", "Faster", "Normal Speed", "Volume Up", "Volume Down", "Mute", "Picture in Picture", "Full Screen", "Show Subtitles", "Next Subtitle Track", "Next Audio Track",
        "Subtitles Earlier", "Subtitles Later", "Audio Earlier", "Audio Later", "Playback Info", "Close Player",
    ])
    func action(_ key: KeyEquivalent, _ modifiers: EventModifiers = []) -> PlayerAction? {
        PlayerAction.for(key: key, modifiers: modifiers, step: 5, bigStep: 20)
    }
    #expect(action("]") == .speed(1) && action("[") == .speed(-1) && action("\\") == .normalSpeed)
    #expect(action("z") == .subtitleDelay(-1) && action("x") == .subtitleDelay(1))
    #expect(action("-", .control) == .audioDelay(-1) && action("=", .control) == .audioDelay(1))
    #expect(action(.rightArrow, [.command, .shift]) == .chapter(1) && action(.leftArrow, [.command, .shift]) == .chapter(-1))
    #expect(PlayerAction.menu(step: 5, bigStep: 20, playing: false).first?.title == "Play")
    #expect(PlayerAction.menu(step: 5, bigStep: 20, playing: true, muted: true).map(\.title).contains("Unmute"))
    let titles = { (showing: Bool) in PlayerAction.menu(step: 5, bigStep: 20, playing: true, subtitles: showing).map(\.title) }
    #expect(titles(false).contains("Show Subtitles") && titles(true).contains("Hide Subtitles"))
}

/// P is Picture in Picture, the plain key the player had free: ⌘P is the Title menu's Play, off while it plays.
@Test func pictureInPictureHasP() {
    #expect(PlayerAction.for(key: "p", modifiers: [], step: 5, bigStep: 20) == .pictureInPicture)
    let titles = { (pip: Bool) in PlayerAction.menu(step: 5, bigStep: 20, playing: true, pictureInPicture: pip).map(\.title) }
    #expect(titles(false).contains("Picture in Picture") && titles(true).contains("Exit Picture in Picture"))
    // mpv draws its own picture, which AVKit can't float.
    #expect(PlayerFocus(playing: true, step: 5, bigStep: 20, perform: { _ in }).allows(.pictureInPicture))
    #expect(!PlayerFocus(playing: true, step: 5, bigStep: 20, engine: .mpv, perform: { _ in }).allows(.pictureInPicture))
}

/// A key as the Mac's menus write it: modifiers in ⌃⌥⇧⌘ order, then the key.
@Test func keyLabels() {
    #expect(KeyLabel.text(.rightArrow, [.command, .shift]) == "⇧⌘→")
    #expect(KeyLabel.text("u", [.command, .shift]) == "⇧⌘U")
    #expect(KeyLabel.text(.space, []) == "Space")
    #expect(KeyLabel.text(.escape, []) == "Esc")
    #expect(KeyLabel.text("=", .command) == "⌘=")
    #expect(KeyLabel.text("-", [.control, .option]) == "⌃⌥-")
    #expect(KeyLabel.text("p", []) == "P")
}

@Test func floatOnTopIsThePlayersAlone() {
    #expect(PlayerView.floats(asked: true, minimized: false, fullScreen: false))
    #expect(!PlayerView.floats(asked: false, minimized: false, fullScreen: false))
    // Picture in Picture floats by itself, and a full-screen window has nothing to float over.
    #expect(!PlayerView.floats(asked: true, minimized: true, fullScreen: false))
    #expect(!PlayerView.floats(asked: true, minimized: false, fullScreen: true))
}

@MainActor @Observable private final class Flag { var on = true }

private struct FloatingVideo: View {
    let flag: Flag
    let host: PlayerLayerHost
    var body: some View { PlayerSurface(host: host, floats: flag.on) }
}

@Test @MainActor func theVideoFloatsItsWindowAndLetsItGo() async {
    let flag = Flag()
    let window = farWindow(FloatingVideo(flag: flag, host: PlayerLayerHost()), size: CGSize(width: 320, height: 180))
    defer { window.close() }
    await waitUntil { window.level == .floating }
    #expect(window.level == .floating)
    flag.on = false
    await waitUntil { window.level == .normal }
    #expect(window.level == .normal)
    flag.on = true
    await waitUntil { window.level == .floating }
    // The player closing takes the video out of the window, which gets its own level back.
    window.contentView = NSView()
    #expect(window.level == .normal)
}

/// A mouse's back button goes back like ⌘[ (jellyfin-desktop#1115). There is no forward to go to, so its forward
/// button does nothing; nor does either while a text field has the keys.
@Test func mouseBackButtonGoesBack() throws {
    func press(_ button: Int64) throws -> NSEvent {
        let event = try #require(
            CGEvent(mouseEventSource: nil, mouseType: .otherMouseDown, mouseCursorPosition: .zero, mouseButton: .center))
        event.setIntegerValueField(.mouseEventButtonNumber, value: button)
        return try #require(NSEvent(cgEvent: event))
    }
    #expect(BackGesture.goesBack(try press(3), typing: false))
    #expect(!BackGesture.goesBack(try press(3), typing: true))
    #expect(!BackGesture.goesBack(try press(4), typing: false))
    #expect(!BackGesture.goesBack(try press(2), typing: false))
}
