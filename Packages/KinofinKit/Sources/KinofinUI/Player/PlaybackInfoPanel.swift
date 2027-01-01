import KinofinKit
import KinofinModels
import SwiftUI

/// ⌘I in the player: how the server serves this copy (as it is, remuxed or converted) and why, in words.
struct PlaybackInfoPanel: View {
    let model: PlayerModel

    var body: some View {
        let audio = model.streams.filter { $0.type == .audio }
        let subtitles = model.streams.filter { $0.type == .subtitle }
        let why = model.method == .directPlay ? [] : PlaybackDecision.reasonText(model.reasons)
        VStack(alignment: .leading, spacing: 8) {
            Text("Playback Info").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.7))
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                row("Player", Self.engine(model.engineKind, reason: model.mpvReason))
                row("Playback", Self.method(model.method))
                if !why.isEmpty { row("Why", why.joined(separator: ", ")) }
                // The server says of a channel's tracks only what it guesses, and none of them can be picked.
                let copy = model.isLive ? "" : "\(model.copy.quality) from "
                row("Copy", copy + model.copy.serverName)
                if model.saved != nil {
                    row("Source", "Playing the downloaded file.")
                } else {
                    if let rate = model.streamRate { row("Server", Self.rate(rate)) }
                    row("Quality", model.qualityTitle)
                }
                if let stream = audio.first(where: { $0.index == model.audioIndex }) {
                    row("Audio", TrackLabels.label(stream, among: audio))
                }
                if !model.isLive {
                    let shown = subtitles.first { $0.index == model.subtitleIndex }
                    row("Subtitles", shown.map { TrackLabels.label($0, among: subtitles) } ?? "Off")
                }
            }
            if model.engineKind == .mpv || !model.airPlaysVideo {
                Text(model.engineKind == .mpv ? PlayerModel.mpvLimits : ServerAccessWords.airPlay)
                    .foregroundStyle(.white.opacity(0.6)).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(Palette.onMedia)
        .padding(14)
        .frame(width: 300, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.white.opacity(0.6))
            Text(value).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// "mpv. These subtitles keep their own style." when mpv chose itself.
    nonisolated static func engine(_ kind: Engine, reason: String?) -> String {
        switch kind {
        case .avPlayer: "AVPlayer"
        case .mpv: reason.map { "mpv. \($0)" } ?? "mpv"
        }
    }

    /// What the server was seen to stream at, over every title played from it.
    nonisolated static func rate(_ bits: Int) -> String { "Streams at about \(LinkSpeed.text(bits))" }

    static func method(_ method: PlayMethod?) -> String { DiagnosticsReport.method(method) }
}
