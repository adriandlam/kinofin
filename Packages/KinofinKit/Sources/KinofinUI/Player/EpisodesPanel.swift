import KinofinKit
import KinofinModels
import SwiftUI

/// The season's episodes in a panel rising from its button: the season as its title (a menu when there are others),
/// then one row each, top to bottom; the one playing reads "Now Playing" and clicking another plays it. Hide Spoilers
/// applies. A row above the timeline covered too much of the picture (owner, 2026-12-01).
struct EpisodesPanel: View {
    let model: PlayerModel
    let play: (BaseItem) -> Void
    @State private var season: Int?
    /// The list has moved off its top: rows leave under the title through a fade, not a cut.
    @State private var scrolled = false
    @AppStorage(Preferences.Key.hideSpoilers.rawValue) private var hideSpoilers = Preferences.Default.hideSpoilers

    var body: some View {
        let (seasons, shown, episodes) = EpisodesPresentation.panel(model.episodes, playing: model.item, picked: season)
        VStack(alignment: .leading, spacing: 6) {
            title(shown, seasons: seasons)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(episodes) { episode in
                            let playing = episode.id == model.item?.id
                            Button {
                                // The player's Escape action closes the overlay without restarting the episode.
                                if playing { model.focus?().perform(.escape) } else { play(episode) }
                            } label: { row(episode, playing: playing) }
                            .buttonStyle(.plain)
                            .id(episode.id)
                        }
                    }
                }
                // The last row rests as far from the glass as the rows are from its sides.
                .contentMargins(.bottom, 6, for: .scrollContent)
                .scrollIndicators(.never)
                .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > 1 } action: { scrolled = $1 }
                .mask {
                    VStack(spacing: 0) {
                        let top = Color.black.opacity(scrolled ? 0 : 1)
                        LinearGradient(colors: [top, .black], startPoint: .top, endPoint: .bottom).frame(height: 16)
                        Color.black
                    }
                }
                .onAppear { if let id = model.item?.id { proxy.scrollTo(id, anchor: .center) } }
            }
            // Five and a half rows: the cut row says the list goes on. It runs out under the glass's own edge: stopped
            // 6 pt short of it, the row was cut by a line that wasn't there.
            .frame(height: min(CGFloat(episodes.count) * Self.rowHeight + 6, Self.rowHeight * 5.5))
            // A season's own list, so the one left behind fades out where it was scrolled to.
            .id(shown).transition(.opacity)
        }
        .animation(Motion.easeOut(0.2), value: season)
        .padding(.top, 8)
        .padding(.horizontal, 6)
        .frame(width: 320)
        .foregroundStyle(Palette.onMedia)
        .clipShape(.rect(cornerRadius: 16))
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }

    /// "Season 2", starting where the stills do. With other seasons it is their menu: a chevron, and grey under the
    /// pointer as a row is. Never glass: glass on the panel's glass was a second, fainter panel inside it.
    @ViewBuilder private func title(_ shown: Int, seasons: [Int]) -> some View {
        let name = Text(EpisodesPresentation.seasonLabel(shown)).font(.system(size: 13, weight: .semibold))
        if seasons.count > 1 {
            Menu {
                Picker("Season", selection: Binding(get: { shown }, set: { (season, scrolled) = ($0, false) })) {
                    ForEach(seasons, id: \.self) { Text(EpisodesPresentation.seasonLabel($0)).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                Hover { hovering in
                    HStack(spacing: 5) {
                        name
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    .padding(.horizontal, 6)
                    .frame(height: 28)
                    .background(.white.opacity(hovering ? 0.12 : 0), in: .rect(cornerRadius: 6))
                    .contentShape(.rect)
                }
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
        } else {
            name.padding(.horizontal, 6).frame(height: 28).accessibilityAddTraits(.isHeader)
        }
    }

    static let rowHeight: CGFloat = 56

    /// A still with the episode's number, title and length beside it; the row lights grey under the pointer, as the
    /// track panel's do.
    private func row(_ episode: BaseItem, playing: Bool) -> some View {
        let words = EpisodeRow(item: episode, current: model.item, position: nil, hideSpoilers: hideSpoilers, client: nil)
        let merged = MergedItem(id: episode.id, copies: [ItemCopy(serverID: model.copy.serverID, item: episode)])
        return Hover { hovering in
            HStack(spacing: 12) {
                SpoilerStill(ref: StillTile.still(episode, width: 160), hidden: words.hidden, eye: 14)
                    .frame(width: 80, height: 45)
                    .tileArt(
                        cornerRadius: 6,
                        mark: playing ? .progress(model.duration > 0 ? model.time / model.duration : 0)
                            : words.hidden ? .none : TileMark.of(merged),
                        // The 24 pt mark would crowd the still.
                        markSize: 16)
                VStack(alignment: .leading, spacing: 3) {
                    Text(words.title)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(2)
                    Text(words.detail)
                        .font(.system(size: 11, weight: playing ? .medium : .regular))
                        .foregroundStyle(.white.opacity(playing ? 1 : 0.6))
                        .monospacedDigit()
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(height: Self.rowHeight)
            .background(RoundedRectangle(cornerRadius: 10).fill(.white.opacity(playing ? 0.08 : hovering ? 0.12 : 0)))
            .contentShape(.rect)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(words.accessibilityLabel)
    }
}
