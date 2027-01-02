import KinofinKit
import KinofinModels
import SwiftUI

/// "Play", or "Resume" with its time left inside the button at weight 400 and 70 %. For a white button.
struct PlayLabel: View {
    let title: String
    var timeLeft: String?
    var pending = false

    var body: some View {
        HStack(spacing: 6) {
            PendingIcon(systemName: "play.fill", pending: pending, onWhite: true).font(.system(size: 12))
            Text(title)
            if let timeLeft {
                Text(timeLeft).fontWeight(.regular).opacity(0.7).monospacedDigit().padding(.leading, 2)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The solid split button: Play or Resume on the left; with more than one copy, a chevron on the right opens
/// "Play From", each copy's quality and its server, the one Play plays checked.
struct PlayButton: View {
    let copies: [PlayableCopy]
    @Binding var selected: PlayableCopy?
    let title: String
    /// Resume's time left, inside the button (Home's hero).
    var timeLeft: String?
    var enabled = true
    let onPlay: () async -> Void

    var body: some View {
        HStack(spacing: 0) {
            PendingButton(action: onPlay) { pending in
                PlayLabel(title: title, timeLeft: timeLeft, pending: pending)
                    .padding(.leading, 20)
                    .padding(.trailing, copies.count > 1 ? 14 : 20)
                    .frame(height: 36)
                    .modifier(HalfHover())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.defaultAction)
            .disabled(!enabled)
            if copies.count > 1 {
                Rectangle().fill(Palette.buttonPrimaryLabel.opacity(0.18)).frame(width: 1).padding(.vertical, 9)
                Menu {
                    Picker("Play From", selection: $selected) {
                        ForEach(copies) { copy in
                            Text(PageSourceRow(copy: copy, destination: "", selected: selected, down: []).quality).badge(Text(copy.serverName)).tag(Optional(copy))
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold))
                        .padding(.leading, 10)
                        .padding(.trailing, 14)
                        .frame(height: 36)
                        .modifier(HalfHover())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Choose a copy to play")
                .help(selected.map { "\($0.quality) from \($0.serverName)" } ?? "Choose a copy to play")
            }
        }
        .frame(height: 36)
        .fixedSize()
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(Palette.buttonPrimaryLabel)
        .background(Palette.buttonPrimary, in: .capsule)
        .clipShape(.capsule)
        .opacity(enabled ? 1 : 0.5)
        .animation(Motion.easeOut(Motion.fade), value: enabled)
    }
}

/// One half of the split button darkens a little under the pointer, so it's clear which half a click takes.
struct HalfHover: ViewModifier {
    func body(content: Content) -> some View {
        Hover { hovering in
            content
                .solidShade(Rectangle(), hovering: hovering)
                .contentShape(.rect)
        }
    }
}

/// A button whose action may wait on the servers (Play, Shuffle, a Seerr tile): the click shows at once, its icon a
/// spinner until the action is done, and a click meanwhile does nothing. Before, nothing on screen changed for a round
/// trip or two. An action with nothing to wait for (its answer fetched ahead) is done in the click, and no spinner
/// draws.
struct PendingButton<Label: View>: View {
    let action: () async -> Void
    @ViewBuilder let label: (_ pending: Bool) -> Label
    @State private var pending = false

    var body: some View {
        Button {
            guard !pending else { return }
            pending = true
            Task.immediate {
                await action()
                pending = false
            }
        } label: {
            label(pending)
        }
    }
}

/// Try Again beside something that stays as it is while it asks: a spinner in the words' place until the answer, as the
/// iPhone's has.
struct TryAgainButton: View {
    let retry: () async -> Void

    var body: some View {
        PendingButton(action: retry) { pending in
            Text("Try Again").opacity(pending ? 0 : 1).overlay { if pending { ProgressView().controlSize(.small) } }
        }
    }
}

/// A symbol, or a spinner in its place: nothing around it moves. `onWhite`: on a white button, where the dark windows'
/// own spinner is as white as the button.
struct PendingIcon: View {
    let systemName: String
    let pending: Bool
    var onWhite = false

    var body: some View {
        Image(systemName: systemName)
            .opacity(pending ? 0 : 1)
            .overlay {
                if pending {
                    ProgressView().controlSize(.mini).environment(\.colorScheme, onWhite ? .light : .dark)
                }
            }
    }
}
