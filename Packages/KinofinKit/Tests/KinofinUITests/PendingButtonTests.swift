import AppKit
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

/// Play shows its click at once: its icon turns to a spinner while the servers are asked for the copies (one or two
/// round trips, with nothing on screen changing), and a second click meanwhile starts nothing. The spinner is a dark
/// one: the dark windows' own was white on the white button, and Play only lost its symbol.
@MainActor @Test func playShowsItsClickWhileTheCopiesAreFound() async throws {
    final class Gate { var open: CheckedContinuation<Void, Never>? }
    let gate = Gate()
    var plays = 0
    let button = PlayButton(copies: [], selected: .constant(nil), title: "Play") {
        plays += 1
        await withCheckedContinuation { gate.open = $0 }
    }
    let window = farWindow(button.frame(width: 300, height: 120), size: CGSize(width: 300, height: 120))
    defer { window.orderOut(nil) }
    func spinner() -> NSView? { descendants(of: window.contentView ?? NSView()).first { $0 is NSProgressIndicator } }
    let middle = NSPoint(x: 150, y: 60)
    await waitUntil { window.contentView?.subviews.isEmpty == false }
    try await Task.sleep(for: .milliseconds(100))
    #expect(spinner() == nil)
    for _ in 0..<2 {
        window.sendEvent(try mouse(.leftMouseDown, at: middle, in: window))
        window.sendEvent(try mouse(.leftMouseUp, at: middle, in: window))
        await waitUntil { plays == 1 }
    }
    await waitUntil { spinner() != nil }
    #expect(plays == 1 && spinner()?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua)
    gate.open?.resume()
    await waitUntil { spinner() == nil }
}
