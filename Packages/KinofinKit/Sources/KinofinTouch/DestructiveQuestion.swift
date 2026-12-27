#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

/// A destructive action waiting for its yes. Nothing is deleted until the dialog's button is chosen.
struct DestructiveQuestion: Identifiable {
    let id = UUID()
    let words: DestructiveWords
    let cancelLabel: String
    let action: @MainActor () -> Void

    init(_ words: DestructiveWords, cancelLabel: String = "Cancel", action: @escaping @MainActor () -> Void) {
        (self.words, self.cancelLabel, self.action) = (words, cancelLabel, action)
    }

    @MainActor static func perform(
        _ entry: ItemMenuEntry, question: Binding<Self?>, words: DestructiveWords? = nil, action: @escaping @MainActor () -> Void
    ) {
        guard entry.asksFirst else { action(); return }
        let title = TouchItemMenu.title(entry)
        question.wrappedValue = Self(words ?? .init(title: title + "?", message: "", button: title), action: action)
    }
}

extension View {
    /// A visible row can anchor the system dialog where it was invoked.
    func confirms(_ showing: Binding<Bool>, words: DestructiveWords, action: @escaping @MainActor () -> Void) -> some View {
        confirmationDialog(words.title, isPresented: showing, titleVisibility: .visible) {
            Button(words.button, role: .destructive, action: action)
            Button("Cancel", role: .cancel) {}
        } message: {
            if !words.message.isEmpty { Text(words.message) }
        }
    }

    /// The question before a destructive action asked from a swipe or a touch-and-hold menu: an alert. iOS 26 draws a
    /// confirmation dialog as a bubble with an arrow to the view it hangs on, and these hang on the whole screen, so
    /// the arrow pointed at its bottom edge (owner, 2026-12-12). The button is not styled destructive: the person
    /// chose the action themselves (guidelines, alerts).
    func asksFirst(_ question: Binding<DestructiveQuestion?>) -> some View {
        alert(question.wrappedValue?.words.title ?? "",
            isPresented: Binding(presence: question),
            presenting: question.wrappedValue) { asked in
            Button(asked.words.button) { asked.action() }
            Button(asked.cancelLabel, role: .cancel) {}
        } message: { asked in Text(asked.words.message) }
    }
}

extension Binding where Value == Bool {
    /// Whether an optional holds a value; set false (the alert or sheet closing) clears it.
    init<T>(presence: Binding<T?>) {
        self.init(get: { presence.wrappedValue != nil }, set: { if !$0 { presence.wrappedValue = nil } })
    }
}
#endif
