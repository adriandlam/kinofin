import AVFoundation
import AVKit
import KinofinKit
import KinofinModels
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

private func prefs() throws -> Preferences {
    Preferences(defaults: try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)")))
}

/// Zoom In and Out step 50% to 200%, by tens to 150% and quarters past it; a pinch lands anywhere between, and the
/// next step goes on from there.
@MainActor @Test func zoomSteps() throws {
    let host = PlayerLayerHost(prefs: try prefs())
    #expect(host.zoom == 1)
    host.zoom(by: 1)
    #expect(host.zoom == 1.1)
    host.zoom(by: -1)
    host.zoom(by: -1)
    #expect(host.zoom == 0.9)
    for _ in 0..<10 { host.zoom(by: -1) }
    #expect(host.zoom == 0.5)
    for _ in 0..<20 { host.zoom(by: 1) }
    #expect(host.zoom == 2)
    host.pinch(0.6)
    #expect(abs(host.zoom - 1.2) < 0.001)
    host.pinch(0.1)
    #expect(host.zoom == 0.5)
    host.endPinch()
    host.pinch(1.5)
    #expect(host.zoom == 0.75)
    host.endPinch()
    host.zoom(by: 1)
    #expect(host.zoom == 0.8)
    host.actualSize()
    #expect(host.zoom == 1)
}

/// The video's layer is the window's size times the zoom, about its middle; the window cuts it.
@Test func zoomedFrameIsCentred() {
    let bounds = CGRect(x: 0, y: 0, width: 1000, height: 500)
    #expect(PlayerLayerHost.videoFrame(in: bounds, zoom: 1) == bounds)
    #expect(PlayerLayerHost.videoFrame(in: bounds, zoom: 2) == CGRect(x: -500, y: -250, width: 2000, height: 1000))
    #expect(PlayerLayerHost.videoFrame(in: bounds, zoom: 0.5) == CGRect(x: 250, y: 125, width: 500, height: 250))
}

@MainActor private func engine() -> AVPlayerEngine { AVPlayerEngine(player: AVPlayer(), subtitles: TextSubtitles()) }

/// Fill crops the picture to the window and is kept for every title; a zoom is this title's alone.
@MainActor @Test func fillIsRememberedAndZoomIsNot() throws {
    let prefs = try prefs()
    let host = PlayerLayerHost(prefs: prefs)
    let first = engine()
    host.attach(first)
    #expect(!host.fills && first.video.videoGravity == .resizeAspect)
    host.fills = true
    host.zoom(by: 1)
    #expect(first.video.videoGravity == .resizeAspectFill && prefs.videoFill)
    let next = PlayerLayerHost(prefs: prefs)
    let second = engine()
    next.attach(second)
    #expect(next.fills && next.zoom == 1 && second.video.videoGravity == .resizeAspectFill)
}

/// In a window, the video's layer follows the zoom and the window's size, inside a layer that cuts it off.
@MainActor @Test func theVideoLayerFollowsZoomAndWindow() async throws {
    let host = PlayerLayerHost(prefs: try prefs())
    let engine = engine()
    host.attach(engine)
    let window = farWindow(PlayerSurface(host: host), size: CGSize(width: 400, height: 200))
    defer { window.close() }
    await waitUntil { host.layer?.frame.width == 400 }
    #expect(host.layer?.superlayer === host.clip && host.clip.masksToBounds)
    host.zoom(by: 1)
    await waitUntil { abs((host.layer?.frame.width ?? 0) - 440) < 0.5 }
    #expect(abs((host.layer?.frame.minX ?? 0) + 20) < 0.5)
    window.setContentSize(CGSize(width: 800, height: 400))
    await waitUntil { abs((host.layer?.frame.width ?? 0) - 880) < 0.5 }
    let frame = try #require(host.layer?.frame)
    let wanted = PlayerLayerHost.videoFrame(in: host.clip.bounds, zoom: 1.1)
    #expect(abs(frame.height - wanted.height) < 0.5 && abs(frame.minY - wanted.minY) < 0.5)
}

/// View's zoom items and their keys: Preview's, and ⌘9 for Fill Screen, none taken by another menu.
@Test func zoomMenu() {
    let menu = PlayerAction.zoomMenu
    #expect(menu.map(\.title) == ["Actual Size", "Zoom In", "Zoom Out", "Fill Screen"])
    #expect(menu.map(\.action) == [.actualSize, .zoom(1), .zoom(-1), .fill])
    #expect(menu.map { "\($0.key.character)" } == ["0", "=", "-", "9"] && menu.allSatisfy { $0.modifiers == .command })
}

/// A stream change keeps the old frame up over the new player, then lets the old stream go (review, 2026-12-05).
@MainActor @Test func aStreamChangeKeepsTheOldFrameUpUntilTheNewOneDraws() async throws {
    let host = PlayerLayerHost(prefs: try prefs())
    let old = AVPlayer(url: URL(fileURLWithPath: "/nonexistent/old.mp4"))
    let engine = AVPlayerEngine(player: old, subtitles: TextSubtitles())
    host.attach(engine)
    #expect(host.cover == nil, "nothing to cover on the first player")
    // What the engine does when a new stream takes over.
    engine.video.player = AVPlayer(url: URL(fileURLWithPath: "/nonexistent/new.mp4"))
    let cover = try #require(host.cover)
    #expect(cover.player === old && cover.superlayer === host.clip)
    // The new one never draws here: the cover lets go by itself, and the old stream with it.
    for _ in 0..<60 where old.currentItem != nil { try await Task.sleep(for: .milliseconds(50)) }
    #expect(host.cover == nil && cover.superlayer == nil && old.currentItem == nil)
}

/// Any engine's picture goes in the clip and takes fill and zoom; Picture in Picture only with AVPlayer's layer.
@MainActor @Test func hostShowsTheEngineLayer() throws {
    let host = PlayerLayerHost(prefs: try prefs())
    host.clip.frame = CGRect(x: 0, y: 0, width: 400, height: 200)
    host.attach(engine())
    #expect(host.clip.sublayers?.first is AVPlayerLayer && host.canPictureInPicture)
    let fake = FakeEngine()
    host.attach(fake)
    #expect(host.clip.sublayers == [fake.layer] && !host.canPictureInPicture)
    host.fills = true
    #expect(fake.fills == true)
    host.zoom(by: 1)
    host.place()
    let wanted = PlayerLayerHost.videoFrame(in: host.clip.bounds, zoom: 1.1)
    #expect(abs(fake.layer.frame.minX - wanted.minX) < 0.01 && abs(fake.layer.frame.width - wanted.width) < 0.01)
}

/// mpv taking over (Play with mpv, or a track only it keeps) while AVPlayer floats: mpv can't float, so the player
/// comes back to its window and Picture in Picture ends, rather than leaving a closed stream floating.
@MainActor @Test func mpvTakingOverEndsPictureInPicture() throws {
    let host = PlayerLayerHost(prefs: try prefs())
    host.attach(engine())
    var restored = false
    host.onRestore = { restored = true }
    host.pictureInPictureControllerDidStartPictureInPicture(try #require(AVPictureInPictureController(playerLayer: AVPlayerLayer())))
    #expect(host.inPictureInPicture)
    host.attach(FakeEngine())
    #expect(restored && !host.inPictureInPicture && !host.canPictureInPicture)
}
