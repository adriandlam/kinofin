import KinofinKit
import KinofinModels
import SwiftUI

/// "Intro skipped" with Watch Intro, top right for 5 s after a skip (Up Next board): glass, the text white at 70%,
/// the button styled as a corner card's Undo.
struct SkipPill: View {
    let kind: MediaSegment.Kind
    let watch: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Label(SkipLabels.skipped(kind), systemImage: "forward.end.fill")
                .labelStyle(PillLabelStyle())
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
            Button(SkipLabels.watch(kind), action: watch)
                .buttonStyle(PillButtonStyle())
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .frame(height: 36)
        .glassEffect(.regular, in: .capsule)
        .onChange(of: kind, initial: true) { _, kind in AccessibilityNotification.Announcement(SkipLabels.skipped(kind)).post() }
    }

    private struct PillLabelStyle: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 6) {
                configuration.icon.font(.system(size: 10))
                configuration.title
            }
        }
    }
}

/// Top right when playback keeps stopping to load: a lighter stream on offer, and a way to say no. It leaves by
/// itself after 15 s, not while the pointer is on it; time spent hidden under Skip, Up Next, a panel or the pill
/// doesn't count.
struct KeepUpCard: View {
    let offer: KeepUpOffer
    let take: () -> Void
    let close: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: offer.symbol).font(.system(size: 11))
                Text(offer.text)
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white.opacity(0.7))
            Button(offer.button, action: take).buttonStyle(SolidCapsuleStyle())
            Button(action: close) { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                .buttonStyle(PillButtonStyle(circle: true))
                .accessibilityLabel("Close")
                .help("Close")
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .frame(height: 48)
        .glassEffect(.regular, in: .capsule)
        .onHover { hovering = $0 }
        .closesItself(after: .seconds(15), when: true, hovering: $hovering, close: close)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(offer.text)
        .onAppear { AccessibilityNotification.Announcement(offer.text).post() }
    }
}

/// A small white-on-glass capsule: Watch Intro, Watch Credits; a circle round an icon.
private struct PillButtonStyle: ButtonStyle {
    var circle = false

    func makeBody(configuration: Configuration) -> some View {
        Hover { hovering in
            configuration.label
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, circle ? 0 : 10)
                .frame(width: circle ? 24 : nil, height: 24)
                .background(.white.opacity(configuration.isPressed ? 0.32 : hovering ? 0.26 : 0.2), in: .capsule)
                .contentShape(.capsule)
        }
    }
}

/// "Skip Intro", "Skip Recap": a solid button for as long as the segment plays. Counting down (`left` seconds until
/// it skips by itself), a ring after the title fills as Up Next's does, the seconds left inside it (owner, 2026-12-06).
struct SkipButton: View {
    let kind: MediaSegment.Kind
    var left: Double?
    let skip: () -> Void

    var body: some View {
        Button(action: skip) {
            HStack(spacing: 8) {
                Text(Self.title(kind))
                if let left {
                    ZStack {
                        Circle().stroke(Palette.buttonPrimaryLabel.opacity(0.25), lineWidth: 2)
                        Circle()
                            .trim(from: 0, to: 1 - left / SkipOffers.countdown)
                            .stroke(Palette.buttonPrimaryLabel, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(Self.countdownTick, value: left)
                        Text("\(Int(left.rounded(.up)))")
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .contentTransition(.numericText(countsDown: true))
                            .animation(Motion.artwork, value: Int(left.rounded(.up)))
                    }
                    .frame(width: 20, height: 20)
                    .padding(.trailing, -6)
                    // The button's value says the seconds.
                    .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(SolidCapsuleStyle())
        .keyboardShortcut(.return, modifiers: [])
        .accessibilityValue(SkipLabels.countdownValue(left))
        .onChange(of: kind, initial: true) { _, kind in AccessibilityNotification.Announcement(Self.title(kind)).post() }
    }

    /// The clock ticks ten times a second: each tick's step is drawn evenly, so the ring sweeps as Up Next's does.
    static let countdownTick = Animation.linear(duration: 0.1)

    static func title(_ kind: MediaSegment.Kind) -> String { SkipLabels.title(kind) }
}


/// What a key just changed, top centre for a moment: "1.25×", "Subtitles 100 ms later".
struct NoticePill: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(Palette.onMedia)
            .padding(.horizontal, 14)
            .frame(height: 32)
            .glassEffect(.regular, in: .capsule)
            .accessibilityHidden(true)
    }
}
