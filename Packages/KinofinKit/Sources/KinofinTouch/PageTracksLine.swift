#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

/// Under Play on a title's page: the audio, subtitles and copy it starts with, and when that is over. A tap on the first
/// opens what else each could be; choosing starts nothing.
struct PageTracksLine: View {
    /// nil with nothing to choose, and until the servers have said (`loading`).
    let tracks: PageTracks?
    let loading: Bool
    /// What Play starts.
    let item: MergedItem?
    let action: @MainActor (TitlePageAction) -> Void
    @State private var picks = 0
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let stacked = typeSize.isAccessibilitySize
        // Its room from the first frame, then all of it at once, so nothing in it moves. Stacked, that is a line each for
        // the copy among several, the audio, the subtitles and the end.
        let lines = !stacked || !loading ? 1 : (item?.copies.count ?? 1) > 1 ? 4 : 3
        ZStack(alignment: .topLeading) {
            VStack(spacing: 8) { ForEach(0..<lines, id: \.self) { _ in Text(" ") } }.hidden().accessibilityHidden(true)
            if loading {
                EmptyView()
            } else if stacked || tracks == nil {
                VStack(alignment: .leading, spacing: 8) { menu(copyNames[0]); end }.transition(.opacity)
            } else {
                // With too little room the copy is named shorter, and only then does the end time go. Always six rows, by
                // number, whatever a pick makes of the names: two lists of the same names crashed `ViewThatFits`.
                let names = copyNames
                ViewThatFits(in: .horizontal) {
                    ForEach(0..<6, id: \.self) { row(names[min($0 % 3, names.count - 1)], ends: $0 < 3) }
                }
                .transition(.opacity)
            }
        }
        // Here, not on the menu: a pick can change which of the rows above is on screen.
        .touchHaptic(.selection, trigger: picks)
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: loading)
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: tracks)
    }

    private var copyNames: [String] { tracks?.copyNames ?? [""] }
    private func row(_ copy: String, ends: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            menu(copy)
            Spacer(minLength: ends ? 12 : 0)
            if ends { end }
        }
    }
    @ViewBuilder private func menu(_ copy: String) -> some View {
        if let tracks {
            PageTracksMenu(tracks: tracks, copy: copy) { choice in
                picks += 1
                action(choice)
            }
            .equatable()
        }
    }
    @ViewBuilder private var end: some View {
        // Its copy too: how fast a title was last played is remembered by server.
        if let item { EndsAt(item: item, copy: tracks?.copy) }
    }
}

/// "Ends at 9:42 PM", moving on with the clock by itself.
private struct EndsAt: View {
    let item: MergedItem
    let copy: PlayableCopy?

    var body: some View {
        TimelineView(.everyMinute) { _ in
            // The clock is read here: the schedule's date is the start of the minute.
            if let text = PageRules.endsAt(item, playing: copy) {
                Text(text).foregroundStyle(.overArtworkSecondary).lineLimit(1).fixedSize()
            }
        }
    }
}

/// Equatable, so a page drawn again behind the open menu (a download's progress) doesn't start it over.
private struct PageTracksMenu: View, Equatable {
    let tracks: PageTracks
    /// Its copy as the line names it here, empty for none.
    let copy: String
    let choose: @MainActor (TitlePageAction) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var symbolWidth = 18.0

    nonisolated static func == (a: Self, b: Self) -> Bool { a.tracks == b.tracks && a.copy == b.copy }

    var body: some View {
        Menu {
            if !tracks.copies.isEmpty { Section("Copy") { copies } }
            if !tracks.audio.isEmpty { Section("Audio") { rows(tracks.audio) { .audio($0) } } }
            if !tracks.subtitles.isEmpty { Section("Subtitles") { rows(tracks.subtitles) { .subtitle($0) } } }
        } label: {
            // 44 pt to touch, in a line no taller than its words.
            label.padding(.vertical, 12).contentShape(.rect)
        }
        .menuOrder(.fixed)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .contentShape(.hoverEffect, .capsule).hoverEffect(.highlight)
        .padding(.vertical, -12)
        .accessibilityLabel(tracks.title)
        .accessibilityValue(tracks.spoken)
    }

    /// One line; at the accessibility sizes a line each, which wraps rather than cut a name short.
    private var label: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            if !copy.isEmpty { part(nil, copy, last: tracks.audioName == nil && tracks.subtitleName == nil) }
            if let audio = tracks.audioName { part("speaker.wave.2", audio, last: tracks.subtitleName == nil) }
            if let subtitle = tracks.subtitleName { part("captions.bubble", subtitle, last: true) }
            if tracks.spoken.isEmpty { part(nil, tracks.title, last: true) }
        }
        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
        .multilineTextAlignment(.leading)
        .foregroundStyle(.white)
    }

    /// `last`: with the mark that says there is more to choose, right after its name.
    private func part(_ symbol: String?, _ name: String, last: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if let symbol {
                Image(systemName: symbol).imageScale(.small).foregroundStyle(.overArtworkSecondary)
                    // One under the other, the names line up.
                    .frame(width: typeSize.isAccessibilitySize ? symbolWidth : nil)
            }
            Text(name)
            if last { Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.overArtworkSecondary) }
        }
    }

    private func rows(_ rows: [NowPlayingTrackRow], _ pick: @escaping (Int) -> TitlePageAction) -> some View {
        ForEach(rows) { row in
            Toggle(row.label, isOn: Binding(get: { row.selected }, set: { _ in choose(pick(row.id)) }))
        }
    }

    @ViewBuilder private var copies: some View {
        ForEach(tracks.copies) { row in
            if row.copy != nil && row.id == tracks.copies.dropFirst().first?.id { Divider() }
            // A toggle, as Play On's rows: the menu draws both checks in the same column.
            Toggle(isOn: Binding(get: { row.selected }, set: { _ in choose(.source(row.copy?.id)) })) { sourceLabel(row) }
                .disabled(row.disabled)
        }
    }

    /// Bare Texts, not a Label: a menu row draws a button's second Text as its subtitle, but drops a Label's (owner,
    /// 2026-12-12: the copies showed no server).
    @ViewBuilder private func sourceLabel(_ row: PageSourceRow) -> some View {
        // Every row the same shape: the quality, then where it is and its size, then the warning (owner, 2026-12-12).
        Text(row.title)
        // Automatic still skips a copy that would buffer; it no longer says so (owner, 2026-12-12).
        Text(row.detail)
    }
}
#endif
