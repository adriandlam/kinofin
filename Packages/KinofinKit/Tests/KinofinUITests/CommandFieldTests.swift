import AppKit
import SwiftUI
import Testing

@testable import KinofinUI

/// The command bar's keys arrive as the field editor's commands; SwiftUI's TextField gave them to its editor first, so
/// ↑ and ↓ never moved the list and Return never ran (2026-12-01).
@MainActor @Test func commandFieldKeys() {
    var moves: [Int] = [], runs: [Bool] = [], cancels = 0
    let field = CommandField(
        text: .constant(""), placeholder: "Search", move: { moves.append($0) }, submit: { runs.append($0) }, cancel: { cancels += 1 })
    let coordinator = field.makeCoordinator()
    let control = NSTextField()
    let editor = NSTextView()
    #expect(coordinator.control(control, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:))))
    #expect(coordinator.control(control, textView: editor, doCommandBy: #selector(NSResponder.moveUp(_:))))
    #expect(coordinator.control(control, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
    #expect(coordinator.control(control, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
    // Typing and moving the caret stay the field's own.
    #expect(!coordinator.control(control, textView: editor, doCommandBy: #selector(NSResponder.moveLeft(_:))))
    #expect(moves == [1, -1] && runs == [false] && cancels == 1)
}
