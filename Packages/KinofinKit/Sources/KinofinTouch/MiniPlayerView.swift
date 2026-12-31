#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

struct MiniPlayerView: View {
    let presentation: NowPlayingPresentation
    let open: () -> Void
    let playPause: () -> Void
    var cancel: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Inline with a folded tab bar (as Music's): one line, the device's symbol and the title, in the bar's shorter height.
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.horizontalSizeClass) private var width
    @State private var feedback = 0

    private var inline: Bool { placement == .inline }
    /// The iPad's bar, where the progress bar gets room under the lines: inside the
    /// row it touched the second line's descenders.
    private var panel: Bool { PadLayout.wide(width) }
    /// The accessory's row: a full row expanded; inline, the folded bar's own height.
    private var rowHeight: CGFloat? { inline ? nil : panel ? 44 : 48 }

    var body: some View {
        HStack(spacing: 12) {
            if presentation.waiting {
                bodyLabel.accessibilityElement(children: .ignore).accessibilityLabel(presentation.miniPlayerAccessibilityLabel)
            } else {
                Button(action: open) { bodyLabel }
                    .buttonStyle(.plain)
                    .accessibilityLabel(presentation.miniPlayerAccessibilityLabel)
            }
            controls
                .animation(
                    reduceMotion ? TouchMotion.easeOut(0.2) : TouchMotion.toggle,
                    value: [presentation.waiting, presentation.starting])
        }
        .padding(.horizontal, 16)
        .padding(.vertical, panel ? 10 : 0)
        .buttonStyle(.borderless).foregroundStyle(.primary)
        .overlay(alignment: .bottom) {
            if !presentation.waiting, !presentation.isLive {
                Capsule().fill(.white.opacity(0.26)).frame(height: 2)
                    .overlay(alignment: .leading) {
                        GeometryReader { bar in
                            Capsule().fill(.white).frame(width: max(bar.size.height, bar.size.width * ScrubPosition.fraction(
                                ticks: presentation.position, duration: presentation.duration)))
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 4)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        }
        .touchHaptic(.impact(weight: .medium), trigger: feedback)
    }

    // The accessory provides one system glass surface across both control states.
    private var controls: some View {
        HStack(spacing: 12) {
            if presentation.waiting {
                // Cancelling a wait is a dismissal: no haptic.
                Button {
                    cancel()
                } label: {
                    Text("Cancel").font(.subheadline).frame(minWidth: 44, minHeight: rowHeight)
                        .frame(maxHeight: inline ? .infinity : nil).contentShape(.rect)
                }
                .accessibilityLabel(presentation.cancelPlayLabel)
                .transition(.opacity)
            }
            if presentation.starting {
                LoadingIndicator(small: true).frame(width: 44, height: rowHeight)
                    .frame(maxHeight: inline ? .infinity : nil).transition(.opacity)
            }
            if presentation.controls.contains(.playPause) {
                Button {
                    feedback += 1
                    playPause()
                } label: {
                    Image(systemName: presentation.paused ? "play.fill" : "pause.fill")
                        // The press's pending state swaps the glyph at once, with no effect of its own.
                        .font(.title3).contentTransition(.identity).transaction { $0.animation = nil }.frame(width: 44, height: rowHeight)
                        .frame(maxHeight: inline ? .infinity : nil).contentShape(.rect)
                }
                .accessibilityLabel(presentation.paused ? "Play" : "Pause")
                .disabled(presentation.isMoving).opacity(presentation.isMoving ? 0.5 : 1)
                .transition(.opacity)
            }
        }
    }

    private var bodyLabel: some View {
        HStack(spacing: 12) {
            Image(systemName: presentation.glyph).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(presentation.title).font(.subheadline.weight(.semibold))
                if !inline {
                    Text(presentation.miniPlayerDetail).font(.subheadline).foregroundStyle(.secondary)
                        .id(presentation.miniPlayerDetail).transition(.opacity)
                }
            }
            .lineLimit(1)
            .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: presentation.miniPlayerDetail)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: rowHeight, maxHeight: inline ? .infinity : nil, alignment: .leading)
        .contentShape(.rect)
    }

}

struct RemoteMiniPlayerView: View {
    @Environment(RemoteModel.self) private var remote
    let open: (String) -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            if let presentation = remote.miniPlayerPresentation(at: context.date) {
                MiniPlayerView(
                    presentation: presentation,
                    open: { open(presentation.deviceID) }, playPause: {
                        if let target = remote.targets.first(where: { $0.id == presentation.deviceID })?.target {
                            remote.command(.playPause, for: target)
                        }
                    }, cancel: { remote.cancelQueuedPlay() })
            }
        }
    }
}

#endif
