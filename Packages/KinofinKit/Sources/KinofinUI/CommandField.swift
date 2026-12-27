import AppKit
import SwiftUI

/// The command bar's field. AppKit's, because SwiftUI's TextField hands ↑, ↓ and Return to its field editor before
/// `onKeyPress` sees them: the list never moved and Return never ran. Here they arrive as the editor's commands.
struct CommandField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let move: (Int) -> Void
    /// Return; true with ⌘ held (play a title instead of opening it).
    let submit: (Bool) -> Void
    let cancel: () -> Void
    /// ← or Delete in an empty field, and → at the end of the text: true when they went back or opened a page.
    var back: () -> Bool = { false }
    var forward: () -> Bool = { false }

    func makeNSView(context: Context) -> FirstResponderField {
        let field = FirstResponderField()
        field.isBordered = false
        field.drawsBackground = false
        // The panel is the only frame: no focus ring.
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 16)
        field.placeholderString = placeholder
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.lineBreakMode = .byClipping
        field.delegate = context.coordinator
        field.setAccessibilityLabel(placeholder)
        return field
    }

    func updateNSView(_ field: FirstResponderField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        if field.placeholderString != placeholder {
            field.placeholderString = placeholder
            field.setAccessibilityLabel(placeholder)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: CommandField

        init(_ parent: CommandField) {
            self.parent = parent
        }

        func controlTextDidChange(_ note: Notification) {
            if let field = note.object as? NSTextField { parent.text = field.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): parent.move(-1)
            case #selector(NSResponder.moveDown(_:)): parent.move(1)
            case #selector(NSResponder.insertNewline(_:)): parent.submit(false)
            case #selector(NSResponder.cancelOperation(_:)): parent.cancel()
            case #selector(NSResponder.moveLeft(_:)) where textView.string.isEmpty: return parent.back()
            case #selector(NSResponder.deleteBackward(_:)) where textView.string.isEmpty: return parent.back()
            case #selector(NSResponder.moveRight(_:))
            where textView.selectedRange() == NSRange(location: (textView.string as NSString).length, length: 0):
                return parent.forward()
            // ⌘Return has no binding of its own: the editor reports it as noop.
            case NSSelectorFromString("noop:") where NSApp.currentEvent?.keyCode == 36:
                parent.submit(NSApp.currentEvent?.modifierFlags.contains(.command) == true)
            default: return false
            }
            return true
        }
    }
}

/// Takes the keyboard as soon as it's in a window.
final class FirstResponderField: NSTextField {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self)
        }
    }
}
