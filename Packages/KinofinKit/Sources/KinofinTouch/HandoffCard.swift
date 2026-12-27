#if os(iOS)
import KinofinModels
import SwiftUI

struct HandoffCard: View {
    let device: String
    /// The destination's symbol, as the mini player and Play On draw it.
    let glyph: String
    let title: String
    /// Opens Now Playing for the device.
    let open: () -> Void
    let play: () -> Void
    /// Inline with a folded tab bar: the title alone beside the symbol, in the bar's shorter height.
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.horizontalSizeClass) private var width
    /// A light tap says Play Here took, as every Play's.
    @State private var plays = 0
    var body: some View {
        let inline = placement == .inline
        HStack(spacing: 12) {
            // As the mini player beside it: one button that opens Now Playing (the whole row, for VoiceOver too),
            // then Play Here beside it, not inside it.
            Button(action: open) {
                HStack(spacing: 12) {
                    Image(systemName: glyph).font(.title3).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        // The device under the title, as the mini player in the same slot has it.
                        if !inline { Text(device).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Spacer(minLength: 8)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title), playing on \(device)")
            .accessibilityHint("Opens Now Playing")
            Button("Play Here") { plays += 1; play() }
                // Regular in the 48 pt row, a target a thumb doesn't miss (buttons: 44 pt); small only in the folded bar.
                .primaryButton(floating: true).controlSize(inline ? .small : .regular)
        }.padding(.horizontal, 16)
        // The mini player's row, in the same slot.
        .frame(minHeight: inline ? nil : PadLayout.wide(width) ? 64 : 48)
        .touchHaptic(.impact(weight: .light), trigger: plays)
    }
}
#endif
