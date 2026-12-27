import AppKit
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

private let tracks = CommandBarModel.trackLists(
    subtitles: [CommandAction(id: "sub-off", title: "Off", symbol: "", checked: true) {}],
    audio: ["English", "Commentary"].map { CommandAction(id: $0, title: $0, symbol: "") {} })

/// Clicking the back chevron leaves the keys in the field: ↑, ↓, Return and Esc still steer the bar.
@MainActor @Test func theBackChevronLeavesTheKeysInTheField() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let bar = CommandBarModel(library: library)
    var closed = 0
    bar.open(tracks[0])
    let window = farWindow(CommandBar(model: bar, close: { closed += 1 }), size: CGSize(width: 800, height: 600))
    defer { window.orderOut(nil) }
    func field() -> FirstResponderField? { descendants(of: window.contentView ?? NSView()).lazy.compactMap { $0 as? FirstResponderField }.first }
    func fieldHasKeys() -> Bool { (window.firstResponder as? NSTextView)?.delegate === field() }
    await waitUntil { fieldHasKeys() }
    // The bar comes to rest first, and the button is held for a moment, as by hand: SwiftUI missed a press and its
    // release sent in one go.
    try await Task.sleep(for: .milliseconds(400))
    let frame = try #require(field()).convert(try #require(field()).bounds, to: nil)
    let chevron = NSPoint(x: frame.minX - 22, y: frame.midY)
    try await gesture(until: bar.opened == nil) {
        window.sendEvent(try mouse(.leftMouseDown, at: chevron, in: window))
        try await Task.sleep(for: .milliseconds(80))
        window.sendEvent(try mouse(.leftMouseUp, at: chevron, in: window))
    }
    await waitUntil { bar.opened == nil }
    try await Task.sleep(for: .milliseconds(400))
    #expect(fieldHasKeys())
    // ← or Delete in the empty field goes back; Esc goes back, then closes.
    bar.open(tracks[0])
    let editor = try #require(window.firstResponder as? NSTextView)
    editor.doCommand(by: #selector(NSResponder.moveLeft(_:)))
    #expect(bar.opened == nil)
    bar.open(tracks[1])
    editor.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
    #expect(bar.opened == nil)
    bar.open(tracks[1])
    editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    #expect(bar.opened == nil && closed == 0)
    editor.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    #expect(closed == 1)
}
