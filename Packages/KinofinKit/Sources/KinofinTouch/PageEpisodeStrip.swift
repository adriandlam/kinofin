#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

struct PageEpisodeStrip: View {
    let rows: [PageEpisode]
    let stand: EpisodeStand
    let select: @MainActor (String) -> Void
    /// Each episode's menu, as any tile's: Play On a device, and Play from Beginning.
    var targets: [RemoteTarget] = []
    var playOn: @MainActor (String, RemoteTarget) -> Void = { _, _ in }
    var playHere: @MainActor (String) -> Void = { _ in }
    var playFromStart: @MainActor (String) -> Void = { _ in }
    /// Everything up to one: the page's to say, since `rows` are one season's.
    var markUpTo: @MainActor (MergedItem) -> EpisodesMark? = { _ in nil }
    @State private var position: String?
    @Environment(TouchDownloads.self) private var downloads: TouchDownloads?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var width
    /// Stills grow with Dynamic Type, as Home's tiles do, short of a phone's width so the next one still peeks in.
    @ScaledMetric(relativeTo: .body) private var stillWidth: CGFloat = 220

    var body: some View {
        let saved = downloads?.savedIDs ?? []
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 16) {
                ForEach(rows.enumerated(), id: \.element.id) { index, episode in
                    let downloaded = episode.merged.copies.contains {
                        saved.contains(Download.id(serverID: $0.serverID, itemID: $0.item.id))
                    }
                    Button {
                        select(episode.id)
                    } label: {
                        tile(episode, downloaded: downloaded)
                    }
                    .buttonStyle(TilePress()).hoverEffect(.lift, isEnabled: !episode.dimmed).id(episode.id)
                    .disabled(episode.dimmed)
                    // The next few, as in Home's rows. The page asked for the season's first eighty, wherever it stood.
                    .prefetchArtwork(
                        in: rows, after: index, count: 4, enabled: true, landscape: true, request: \.row.picture
                    )
                    .accessibilityElement(children: .ignore).accessibilityLabel(
                        episode.accessibilityLabel + (downloaded ? ", Downloaded" : "")
                    )
                    .accessibilityAddTraits(episode.dimmed ? [] : .isButton)
                    // Its show is this page: no Go to Show. A still kept from spoilers stays hidden in the preview too.
                    .itemMenu(
                        episode.merged, targets: targets,
                        play: { item, target in
                            if let target { playOn(item.id, target) } else { select(item.id) }
                        }, playFromStart: { playFromStart($0.id) }, playHere: { playHere($0.id) },
                        open: episode.dimmed ? nil : { select($0.id) }, opensShow: false,
                        preview: ItemMenuPreview(
                            request: episode.row.picture, landscape: true,
                            title: episode.row.title, detail: episode.detail, overview: episode.row.menuSynopsis,
                            hidden: episode.row.hidden),
                        mark: { markUpTo(episode.merged) })
                }
            }.scrollTargetLayout()
        }
        // The page's margin (`browseMargins`), the season heading's, so the first still and a scrolled-to one sit on it.
        .contentMargins(.horizontal, PadLayout.wide(width) ? 20 : 16, for: .scrollContent)
        .scrollIndicators(.hidden).scrollTargetBehavior(.viewAligned)
            .scrollClipDisabled()
        .scrollPosition(id: $position, anchor: .leading)
        .onChange(of: stand, initial: true) { old, now in
            guard let id = old == now ? now.start : old.moves(to: now) else { return }
            withAnimation(old == now || old.opened != now.opened || reduceMotion ? nil : TouchMotion.move) { position = id }
        }
    }

    private func tile(_ episode: PageEpisode, downloaded: Bool) -> some View {
        Self.tileLayout(title: episode.row.title, detail: episode.detail, downloaded: downloaded, synopsis: episode.synopsis, width: min(stillWidth, 320),
            titleLines: typeSize.isAccessibilitySize ? 3 : 1) {
            picture(episode.row)
                .spoilerHidden(episode.row.hidden)
                .watchedArtwork(!episode.row.hidden && PageRules.tileIsWatched(episode.merged), episode: true, unavailable: episode.dimmed)
                .overlay(alignment: .bottom) {
                    if !episode.row.hidden, let bar = PageRules.watchBar(started: episode.merged, isShow: false) {
                        HomeTileProgress(progress: bar.fraction)
                    }
                }
        }
        .opacity(episode.dimmed ? 0.5 : 1)
    }

    /// An episode's still, title, detail and three lines of synopsis (always three, so tiles line up).
    /// `width`: the still's, 220 at the default text size and growing with it; the title wraps at the accessibility sizes.
    private static func tileLayout(title: String, detail: String, downloaded: Bool = false, synopsis: String, width: CGFloat = 220, titleLines: Int = 1,
        @ViewBuilder picture: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            picture().frame(width: width, height: width * 124 / 220).clipShape(.rect(cornerRadius: Artwork.cornerRadius))
                .padding(.bottom, 2)
            // The room for all of it is held at the tile's foot; the lines follow each other in it.
            ZStack(alignment: .topLeading) {
                words(title: Array(repeating: " ", count: titleLines).joined(separator: "\n"), detail: " ", synopsis: " \n \n ",
                    titleLines: titleLines).hidden()
                words(title: title, detail: detail, downloaded: downloaded, synopsis: synopsis, titleLines: titleLines)
            }
        }
        .frame(width: width, alignment: .leading)
    }

    private static func words(title: String, detail: String, downloaded: Bool = false, synopsis: String, titleLines: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline).lineLimit(titleLines)
            // In the text line, as on the Mac: the still keeps its one mark.
            HStack(spacing: 5) {
                Text(detail).lineLimit(1)
                if downloaded { Image(systemName: "arrow.down.circle.fill").imageScale(.small) }
            }
            .font(.subheadline).foregroundStyle(.secondary)
            Text(synopsis).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
        }
    }

    struct Loading: View {
        @ScaledMetric(relativeTo: .body) private var stillWidth: CGFloat = 220
        @Environment(\.dynamicTypeSize) private var typeSize

        var body: some View {
            PageEpisodeStrip.tileLayout(title: "Title", detail: "50 min", synopsis: "", width: min(stillWidth, 320),
                titleLines: typeSize.isAccessibilitySize ? 3 : 1) { Color.clear }
                .hidden()
                .frame(maxWidth: .infinity)
                .overlay { LoadingIndicator() }
        }
    }

    private func picture(_ row: EpisodeRow) -> some View {
        HomePicture(request: row.picture, artwork: .backdrop)
    }
}
#endif
