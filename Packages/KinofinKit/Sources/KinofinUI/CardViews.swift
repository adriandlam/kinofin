// Adapted from Loupe, the maintainer's own earlier app.
import AppKit
import SwiftUI

/// A corner card's icon, title and detail line.
struct CardLabel<Icon: View>: View {
    let title: String
    var detail = ""
    @ViewBuilder let icon: Icon

    var body: some View {
        HStack(spacing: 10) {
            icon.frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.body.weight(.medium)).lineLimit(2)
                if !detail.isEmpty {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                        .lineLimit(2).contentTransition(.numericText())
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A finished card's symbol, drawn on as it arrives, as the system's own checks are.
struct DoneSymbol: View {
    var name = "checkmark.circle.fill"
    var style: Color = .green
    @State private var drawn = false

    var body: some View {
        // Reduce Motion turns the effect off by itself.
        Image(systemName: name).font(.system(size: 20)).foregroundStyle(style).accessibilityHidden(true)
            .symbolEffect(.drawOn, isActive: !drawn)
            .onAppear { drawn = true }
    }
}

/// The look every corner card shares: glass, 320 pt wide, and a close button while the pointer is on the card.
struct CornerCardStyle: ViewModifier {
    @Binding var hovering: Bool
    /// The card doesn't leave by itself, so its close button is there all the time: VoiceOver and Switch Control can't
    /// find a hidden one.
    var stays = false
    var close: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let animation = Motion.card(reduceMotion: reduceMotion)
        content
            .padding(12)
            .frame(width: 320)
            .glassEffect(.regular, in: .rect(cornerRadius: 16))
            .overlay(alignment: .topLeading) {
                if let close {
                    Button {
                        withAnimation(animation) { close() }
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                            .frame(width: 18, height: 18).background(.regularMaterial, in: .circle)
                            .overlay(Circle().stroke(.separator))
                    }
                    .buttonStyle(QuietIconStyle())
                    .offset(x: -6, y: -6)
                    .opacity(hovering || stays ? 1 : 0)
                    .accessibilityLabel("Close")
                    .help("Close")
                }
            }
            .onHover { hovering = $0 }
            .animation(animation, value: hovering)
    }

    /// With VoiceOver a card waits at least 20 s: time to hear it out and reach its button.
    static func closeDelay(_ delay: Duration, voiceOver: Bool) -> Duration {
        voiceOver ? max(delay, .seconds(20)) : delay
    }
}

extension View {
    /// Once `waiting` turns true, waits `delay`, then for as long as `hovering` holds the card, and closes it.
    func closesItself(
        after delay: Duration, when waiting: Bool, hovering: Binding<Bool>, close: @escaping () -> Void
    ) -> some View {
        task(id: waiting) {
            guard waiting else { return }
            try? await Task.sleep(
                for: CornerCardStyle.closeDelay(delay, voiceOver: NSWorkspace.shared.isVoiceOverEnabled))
            while hovering.wrappedValue, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled else { return }
            close()
        }
    }
}
