import KinofinKit
import KinofinModels
import SwiftUI

/// The Up Next card (Up Next board): "Up Next" and Cancel along the top; the show's art (never the next episode's
/// still, which would spoil it), the next episode's title and runtime, and a white Play ringed by the countdown.
struct UpNextCard: View {
    let next: BaseItem
    var playing: BaseItem? = nil
    /// The show's art, from the episode playing now.
    let art: ImageRef?
    let countdown: Int
    let counting: Bool
    /// Several episodes have played with nobody touching anything: the card waits and says why.
    var asks = false
    let play: () -> Void
    let cancel: () -> Void
    @State private var filled = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(asks ? "Still watching?" : "Up Next").font(.system(size: 12, weight: .semibold))
                Spacer()
                Button("Cancel", action: cancel)
                    .buttonStyle(TextActionStyle(size: 12, color: .white.opacity(0.7)))
            }
            .foregroundStyle(.white.opacity(0.7))
            HStack(spacing: 12) {
                Artwork(ref: art)
                    .frame(width: 144, height: 81)
                    .clipShape(.rect(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 3) {
                    if let show { Text(show).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).lineLimit(1) }
                    Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                    if let length = EpisodeLabels.length(next) {
                        Text(length)
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: play) {
                    Hover { hovering in
                    ZStack {
                        Circle().stroke(.white.opacity(0.25), lineWidth: 2)
                        if counting {
                            Circle()
                                .trim(from: 0, to: filled ? 1 : 0)
                                .stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                        Circle().fill(Palette.buttonPrimary).solidShade(Circle(), hovering: hovering).frame(width: 28, height: 28)
                        Image(systemName: "play.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.buttonPrimaryLabel)
                    }
                    .frame(width: 38, height: 38)
                    .padding(1)
                    .contentShape(.circle)
                    }
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.return, modifiers: [])
                .help("Play Now")
                .accessibilityLabel(counting ? "Play Now. Plays in \(countdown) seconds" : "Play Now")
            }
        }
        .foregroundStyle(Palette.onMedia)
        .padding(.top, 12)
        .padding([.horizontal, .bottom], 14)
        .frame(width: 440)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .onChange(of: counting, initial: true) {
            // The ring is the countdown: it fills at an even pace, the one place motion is linear. The countdown can
            // begin after the card goes up, and starts over after a pause.
            if counting {
                withAnimation(.linear(duration: Double(countdown))) { filled = true }
            } else {
                filled = false
            }
        }
        // Said as it comes up: the next one starts by itself.
        .onChange(
            of: PlayerPills.upNextAnnouncement(title: title, asksStillWatching: asks, countdown: counting ? countdown : nil), initial: true
        ) { AccessibilityNotification.Announcement($1).post() }
    }

    private var title: String { PlayerPills.upNextTitle(next, after: playing) }
    /// Its show's name, when that isn't the one playing.
    private var show: String? { PlayerPills.upNextShow(next, after: playing) }
}
