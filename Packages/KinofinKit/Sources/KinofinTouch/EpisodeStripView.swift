#if os(iOS)
import KinofinModels
import SwiftUI

/// Now Playing's episodes: values and what a pick does, with no model or transport of its own.
struct EpisodeStripView: View {
    let rows: [EpisodeRow]
    let scrollID: String?
    let animateScroll: Bool
    let select: @MainActor (EpisodeRow) -> Void
    let playFromStart: @MainActor (EpisodeRow) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Under the still: 6, a headline line, 6 and a subheadline line.
    @ScaledMetric(relativeTo: .subheadline) private var textHeight: CGFloat = 54
    /// The title's second line at the accessibility sizes, as the title page's tiles wrap theirs.
    @ScaledMetric(relativeTo: .headline) private var titleLine: CGFloat = 22
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(rows) { row in
                        Button {
                            select(row)
                        } label: {
                            tile(row)
                        }
                        .buttonStyle(TilePress()).hoverEffect(.lift).id(row.id)
                        .accessibilityElement(children: .ignore).accessibilityLabel(row.accessibilityLabel)
                        .accessibilityAddTraits(.isButton)
                        // The menu every episode has; its plays go where this one is playing.
                        .itemMenu(
                            EpisodesPresentation.itemToPlay(row.item, playingID: nil), play: { _, _ in select(row) },
                            playFromStart: { _ in playFromStart(row) }, open: { _ in select(row) }, opensShow: false,
                            preview: ItemMenuPreview(
                                request: row.picture, landscape: true, title: row.title,
                                detail: row.detail, overview: row.menuSynopsis, hidden: row.hidden))
                    }
                }.scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .scrollClipDisabled()
            .contentMargins(.horizontal, 16, for: .scrollContent)
            .scrollIndicators(.hidden)
            .frame(height: 112.5 + textHeight + (typeSize.isAccessibilitySize ? titleLine : 0))
            // An iPad popover's content starts as wide as the window, where a whole season fits and nothing scrolls, and
            // narrows from there: the scroll to the episode playing now is asked again as it does.
            .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.width } action: { _, _ in
                if let scrollID { proxy.scrollTo(scrollID, anchor: .leading) }
            }
            .task(id: scrollID) {
                await Task.yield()
                guard !Task.isCancelled, let scrollID else { return }
                withAnimation(animateScroll && !reduceMotion ? TouchMotion.move : nil) { proxy.scrollTo(scrollID, anchor: .leading) }
            }
        }
    }

    private func tile(_ row: EpisodeRow) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            still(row)
            Text(row.title).font(.headline).lineLimit(typeSize.isAccessibilitySize ? 2 : 1).truncationMode(.tail)
            Text(row.detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(width: 200, alignment: .leading).contentShape(.rect)
    }

    private func still(_ row: EpisodeRow) -> some View {
        picture(row)
            .spoilerHidden(row.hidden)
            .watchedArtwork(row.watched, episode: true)
            .overlay(alignment: .bottom) {
                if !row.hidden && !row.watched { HomeTileProgress(progress: row.progress) }
            }
            .clipShape(.rect(cornerRadius: Artwork.cornerRadius))
    }

    private func picture(_ row: EpisodeRow) -> some View {
        NowPlayingPicture(title: row.item.name, request: row.picture)
    }
}
#endif
