import KinofinKit
import KinofinModels
import SwiftUI

/// An episode's still, blurred behind an eye when it would spoil what's coming.
struct SpoilerStill: View {
    let ref: ImageRef?
    let hidden: Bool
    /// The eye's size: smaller on a small still, where a column of them at 18 pt was louder than the titles.
    var eye: CGFloat = 18

    var body: some View {
        Artwork(ref: ref)
            .blur(radius: hidden ? 14 : 0)
            .scaleEffect(hidden ? 1.12 : 1)
            .overlay {
                if hidden {
                    Image(systemName: "eye.slash")
                        .font(.system(size: eye, weight: .medium))
                        .foregroundStyle(.white)
                        .accessibilityLabel("Still hidden to avoid spoilers")
                }
            }
            .clipped()
    }
}
