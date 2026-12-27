import AppKit
import SwiftUI
import Testing

@testable import KinofinUI

@MainActor @Observable private final class Flip {
    var playing = false
}

private struct FlipHost: View {
    let flip: Flip
    var body: some View {
        PlayPauseIcon(playing: flip.playing).frame(width: 44, height: 44).background(.black)
    }
}

/// Play and pause swap at once and in the same place, as QuickTime's do: no frame between them shows both glyphs
/// cross-fading, or one scaled or moved (owner, 2026-12-06: the swap "looks kinda weird / off").
@MainActor @Test func playPauseIconDoesntMove() async throws {
    let flip = Flip()
    let window = farWindow(
        FlipHost(flip: flip), size: CGSize(width: 44, height: 44))
    defer { window.orderOut(nil) }
    let view = try #require(window.contentView)
    func frame() -> Data? {
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }
    try await Task.sleep(for: .milliseconds(200))
    let play = frame()
    var frames: [Data?] = []
    // In an animated change, as when the controls show for the pause: nothing around it may animate the glyph.
    withAnimation(Motion.easeOut(0.3)) { flip.playing = true }
    for _ in 0..<30 {
        try await Task.sleep(for: .milliseconds(10))
        frames.append(frame())
    }
    try await Task.sleep(for: .milliseconds(300))
    let pause = frame()
    #expect(play != pause)
    let between = frames.filter { $0 != play && $0 != pause }
    for (n, data) in between.prefix(4).enumerated() {
        if let data, let rep = NSBitmapImageRep(data: data) { _ = try write(rep, "play-pause-between-\(n)") }
    }
    #expect(between.isEmpty, "\(between.count) frames were neither play nor pause")
}
