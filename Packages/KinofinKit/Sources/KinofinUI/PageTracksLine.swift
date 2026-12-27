import KinofinKit
import KinofinModels
import SwiftUI

/// Under Play on a title's page: the copy, audio and subtitles it starts with, and when that is over. A click on the first
/// opens what else each could be; choosing starts nothing. The iPhone's line of the same name.
struct PageTracksLine: View {
    let page: TitlePage
    /// With the 12 pt over it: what fits in the hero's foot (`DetailHero`).
    static let height: CGFloat = 28

    var body: some View {
        let playing = page.playing
        // Its room from the first frame; then all of it at once, so nothing in it moves.
        let settled = page.loaded && playing?.loaded != false
        ZStack(alignment: .leading) {
            Text(" ").hidden().accessibilityHidden(true)
            if settled {
                HStack(spacing: 16) {
                    let tracks = playing?.tracks
                    if let playing, let tracks { PageTracksMenu(tracks: tracks, page: playing) }
                    if let item = page.resumeItem { EndsAt(item: item, copy: tracks?.copy) }
                }
                .transition(.opacity)
            }
        }
        .font(.system(size: 13))
        .frame(height: Self.height - 12)
        .padding(.top, 12)
        .animation(Motion.easeOut(Motion.fade), value: settled)
        .task(id: settled ? playing?.selected : nil) { if settled { await playing?.wakeDisk() } }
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
                Text(text).foregroundStyle(Palette.onMediaSecondary).fixedSize()
            }
        }
    }
}

private struct PageTracksMenu: View {
    let tracks: PageTracks
    let page: TitlePage

    var body: some View {
        Menu {
            PageTracksRows(tracks: tracks, page: page)
        } label: {
            HStack(spacing: 12) {
                let copy = [tracks.quality, tracks.server].compactMap(\.self)
                if !copy.isEmpty { Text(copy.joined(separator: ", ")) }
                if let audio = tracks.audioName { part("speaker.wave.2", audio) }
                if let subtitle = tracks.subtitleName { part("captions.bubble", subtitle) }
                if tracks.spoken.isEmpty { Text(tracks.title) }
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold)).padding(.leading, -6)
            }
        }
        .menuStyle(.button)
        .buttonStyle(TextActionStyle(size: 13, color: Palette.onMedia))
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Choose \(tracks.title)")
        .accessibilityLabel(tracks.title)
        .accessibilityValue(tracks.spoken)
    }

    private func part(_ symbol: String, _ name: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(Palette.onMediaSecondary)
            Text(name)
        }
    }
}

/// What the line's menu lists.
struct PageTracksRows: View {
    let tracks: PageTracks
    let page: TitlePage

    var body: some View {
        if !tracks.copies.isEmpty {
            Section("Copy") {
                ForEach(tracks.copies) { row in
                    // Its quality, then under it whose copy it is and its size, as Download's copies have it.
                    Toggle(isOn: Binding(get: { row.selected }, set: { _ in page.choose(row.copy) })) {
                        Text(row.title)
                        Text(row.detail)
                    }
                    .disabled(row.disabled)
                    if row.copy == nil { Divider() }
                }
            }
        }
        if !tracks.audio.isEmpty { Section("Audio") { rows(tracks.audio) { page.pick(audio: $0) } } }
        if !tracks.subtitles.isEmpty { Section("Subtitles") { rows(tracks.subtitles) { page.pick(subtitle: $0) } } }
    }

    private func rows(_ rows: [NowPlayingTrackRow], _ pick: @escaping (Int) -> Void) -> some View {
        ForEach(rows) { row in
            Toggle(row.label, isOn: Binding(get: { row.selected }, set: { _ in pick(row.id) }))
        }
    }
}
