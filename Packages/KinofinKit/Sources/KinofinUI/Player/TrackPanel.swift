import KinofinKit
import KinofinModels
import SwiftUI

/// Subtitles and Audio side by side in one glass panel, rising from its button. A check marks the track playing;
/// choosing one makes it the default for everything. Under one rule, below each list, the one thing about
/// it that is tuned by steps: the subtitles' delay, the speed, and under mpv the audio's delay.
struct TrackPanel: View {
    @Bindable var model: PlayerModel
    var searchSubtitles: (() -> Void)?

    var body: some View {
        let subtitles = model.streams.filter { $0.type == .subtitle }
        let audio = model.streams.filter { $0.type == .audio }
        VStack(spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                TrackColumn(
                    title: "Subtitles",
                    rows: [TrackRow(index: nil, label: "Off")] + subtitles.map { TrackRow(index: $0.index, label: TrackLabels.label($0, among: subtitles)) },
                    selected: model.subtitleIndex, search: searchSubtitles
                ) { model.select(subtitle: $0) }
                TrackColumn(
                    title: "Audio",
                    rows: audio.map { TrackRow(index: $0.index, label: TrackLabels.label($0, among: audio)) },
                    selected: model.audioIndex
                ) { if let index = $0 { model.select(audio: index) } }
            }
            // One rule, as far from the glass on both sides. Three that never met (one down the middle, one a column)
            // read as a broken grid (owner, 2026-12-06: "something feels off").
            Rectangle().fill(.white.opacity(0.12)).frame(height: 1).padding(.horizontal, 12)
            HStack(alignment: .top, spacing: 8) {
                StepRow(
                    title: "Delay", value: SubtitleSync.label(model.subtitleOffset), changed: model.subtitleOffset != 0,
                    names: ("Reset the Subtitle Delay", "Subtitles Earlier", "Subtitles Later"), reset: { model.resetSubtitleOffset() },
                    down: { model.moveSubtitles(by: -1) }, up: { model.moveSubtitles(by: 1) },
                    slider: $model.subtitleSlider, range: SubtitleSync.sliderRange, neutral: 0
                )
                .opacity(model.subtitleIndex == nil ? 0.4 : 1)
                .disabled(model.subtitleIndex == nil)
                // Under mpv the audio's delay joins the speed, under Audio.
                VStack(spacing: 6) {
                    StepRow(
                        title: "Speed", value: PlaybackClock.speedLabel(model.speed), changed: model.speed != 1,
                        names: ("Normal Speed", "Slower", "Faster"), reset: { model.setSpeed(1) }, down: { model.stepSpeed(by: -1) },
                        up: { model.stepSpeed(by: 1) }, slider: $model.speedSlider, range: PlayerModel.speedRange, neutral: 1)
                    if model.engineKind == .mpv {
                        StepRow(
                            title: "Delay", value: SubtitleSync.label(model.audioOffset), changed: model.audioOffset != 0,
                            names: ("Reset the Audio Delay", "Audio Earlier", "Audio Later"), reset: { model.resetAudioOffset() },
                            down: { model.moveAudio(by: -1) }, up: { model.moveAudio(by: 1) },
                            slider: $model.audioSlider, range: SubtitleSync.sliderRange, neutral: 0)
                    }
                }
            }
        }
        .padding(.top, 14)
        .padding([.horizontal, .bottom], 6)
        .frame(width: 520)
        .foregroundStyle(Palette.onMedia)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }
}

/// Under a list of tracks, a value moved a step a press or dragged: the subtitles a tenth of a second earlier or later
/// (for a file whose subtitles miss the dialogue), or the speed. Both are one shape: the name and the value, then a
/// slider between its buttons. Held down, a button repeats. A value that was changed is white and offers the way back;
/// always there, so the panel keeps its height.
struct StepRow: View {
    let title: String
    let value: String
    let changed: Bool
    /// What the reset, minus and plus buttons are called.
    let names: (reset: String, down: String, up: String)
    let reset: () -> Void
    let down: () -> Void
    let up: () -> Void
    @Binding var slider: Double
    let range: ClosedRange<Double>
    /// Where nothing is changed: the slider fills from here.
    let neutral: Double

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 2) {
                Text(title).padding(.leading, 22)
                Spacer(minLength: 4)
                step("arrow.counterclockwise", names.reset, reset)
                    .opacity(changed ? 1 : 0)
                    .disabled(!changed)
                // VoiceOver hears it as the slider's value.
                Text(value).monospacedDigit().foregroundStyle(.white.opacity(changed ? 1 : 0.6)).padding(.trailing, 12)
                    .accessibilityHidden(true)
            }
            .frame(height: 24)
            HStack(spacing: 6) {
                step("minus", names.down, down).buttonRepeatBehavior(.enabled)
                // No `step`: the system draws a tick for each, and the delay's hundred were a dotted smear under the
                // bar. The model takes the nearest step. White, as the timeline and the volume are; never the accent.
                Slider(value: $slider, in: range, neutralValue: neutral, label: { Text(title) })
                    .labelsHidden()
                    .controlSize(.small)
                    .tint(.white)
                    .accessibilityValue(value)
                    .accessibilityAdjustableAction { $0 == .increment ? up() : down() }
                step("plus", names.up, up).buttonRepeatBehavior(.enabled)
            }
            // The symbols start and end where the rows' words do.
            .padding(.leading, 16)
            .padding(.trailing, 6)
            .frame(height: 24)
        }
        .frame(maxWidth: .infinity)
        .font(.system(size: 13))
    }

    private func step(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 24, height: 24)
                .contentShape(.rect)
        }
        .buttonStyle(TrackRowStyle())
        .help(name)
        .accessibilityLabel(name)
    }
}

struct TrackRow: Identifiable {
    let index: Int?
    let label: String
    var id: String { index.map(String.init) ?? "off" }
}

private struct TrackColumn: View {
    let title: String
    let rows: [TrackRow]
    let selected: Int?
    var search: (() -> Void)?
    let choose: (Int?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))
                .padding(.leading, 22)
                .padding(.top, 4)
                .padding(.bottom, 2)
                .accessibilityAddTraits(.isHeader)
            // A long list scrolls inside the panel rather than growing past the window.
            if rows.count > 11 {
                // As a page scrolls: the overlay bar only while it moves (the legacy one ran a grey bar down the
                // column), and no pulling away from the heading. The last row is cut by the edge.
                ScrollView { list.pageScrolling() }.frame(height: 24 * 11.5)
            } else {
                list
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                Button { choose(row.index) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 12)
                            .opacity(row.index == selected ? 1 : 0)
                        Text(row.label).lineLimit(1)
                    }
                    .font(.system(size: 13))
                    .padding(.leading, 5)
                    .padding(.trailing, 12)
                    .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                    .contentShape(.rect)
                }
                .buttonStyle(TrackRowStyle())
                .accessibilityAddTraits(row.index == selected ? .isSelected : [])
            }
            if let search {
                Button(action: search) {
                    Text(SubtitleSearch.menuTitle)
                        .font(.system(size: 13))
                        .padding(.leading, 22)
                        .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(TrackRowStyle())
            }
        }
    }
}

/// A row lights grey under the pointer, as Loupe's selections do; never the accent. On and off at once, as a menu's:
/// the usual fade out left a grey streak down a list scrolled under a still pointer.
struct TrackRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Hover { hovering in
            configuration.label
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(.white.opacity(configuration.isPressed ? 0.2 : hovering ? 0.12 : 0))
                        .transaction { $0.animation = nil })
        }
    }
}
