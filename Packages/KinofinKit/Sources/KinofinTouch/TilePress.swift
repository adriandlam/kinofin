#if os(iOS)
import KinofinKit
import SwiftUI

struct TilePress: ButtonStyle {
    var shrinks = true
    var forced = false
    var title: MergedItem?
    var pressed: @MainActor (Bool) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        let down = configuration.isPressed || forced
        // Darkened, not faded: faded layer by layer, the dark gradient over the hero let its artwork's edge show through.
        let label = configuration.label
            .brightness(down ? -0.3 : 0)
            .scaleEffect(shrinks && down && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : TouchMotion.press, value: down)
            .onChange(of: configuration.isPressed) { _, on in pressed(on) }
        if let title {
            label.modifier(PressTitleWarming(item: title, pressed: configuration.isPressed))
        } else {
            label
        }
    }
}
#endif
