import KinofinModels
import SwiftUI

extension View {
    /// The question a destructive action asks first, as an alert: the Mac's form for it.
    func confirms(
        _ showing: Binding<Bool>, words: DestructiveWords, cancel: String = "Cancel", action: @escaping @MainActor () -> Void
    ) -> some View {
        alert(words.title, isPresented: showing) {
            Button(words.button, role: .destructive, action: action)
            Button(cancel, role: .cancel) {}
        } message: {
            if !words.message.isEmpty { Text(words.message) }
        }
    }
}
