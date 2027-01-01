#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

/// What Explore pushes: a library page (a genre's grid, a decade's, a title), or a "Because You Watched" shelf's own.
enum ExplorePage: Hashable {
    case library(LibraryDestination, zoom: String?)
    case because(String)
}

/// Library's Genres page and its shelves by decade and based on recently watched titles.
struct ExploreScreen: View {
    enum Part { case genres, shelves }

    let values: ExplorePresentation
    let part: Part
    var openPage: ((ExplorePage) -> Void)? = nil
    let serverNames: [String]
    let targets: [RemoteTarget]
    let play: @MainActor (MergedItem, RemoteTarget?) -> Void
    var playFromStart: @MainActor (MergedItem) -> Void = { _ in }
    let destination: @MainActor (ExplorePage) -> AnyView
    let refresh: @MainActor () async -> Void
    @State private var page: ExplorePage?
    /// The shelves that have come into view. The covers of every shelf were asked for as the tab opened, far below the
    /// screen. Not a lazy stack: one makes a shelf anew when it comes back, no longer pushed along to where it was.
    @State private var reached: Set<ExplorePresentation.Shelf.ID> = []
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 1 at the default text size; posters grow with Dynamic Type, as Home's.
    @ScaledMetric(relativeTo: .body) private var tileScale = 1.0
    @AppStorage(Preferences.Key.posterSize.rawValue) private var posterSize = Preferences.Default.posterSize
    @AppStorage(Preferences.Key.showTitles.rawValue) private var showTitles = Preferences.Default.showTitles

    var body: some View {
        if openPage == nil { content.navigationDestination(item: $page) { destination($0) } }
        else { content }
    }

    private var content: some View {
        Group {
            switch part {
            case .genres:
                genrePage.navigationTitle("Genres").browseTitle()
            case .shelves:
                if values.state == .ready, !values.shelves.isEmpty {
                    VStack(alignment: .leading) {
                        ForEach(values.shelves) { shelf in shelfView(shelf).padding(.top) }
                    }
                }
            }
        }
        // The tiles and shelves fade in over the spinner, as the Library grid's. The shelves come after the tiles.
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: [values.state: values.shelves.isEmpty])
    }

    private func push(_ next: ExplorePage) {
        if let openPage { openPage(next) } else { page = next }
    }

    @ViewBuilder private var genrePage: some View {
        if values.state == .ready && !values.genres.isEmpty {
            ScrollView {
                ServersAwayLine(retry: refresh).browseMargins().padding(.top, 8)
                genreTiles.padding(.vertical)
            }
                .pageRefreshable { await refresh() }
        } else if values.state == .loading {
            LoadingIndicator().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if values.state == .unreachable {
            ServersUnreachableView(serverNames: serverNames, retry: refresh)
        } else {
            ScrollView {
                // Centre the empty state while keeping pull to refresh available.
                ContentUnavailableView("No Genres", systemImage: "square.grid.2x2",
                    description: Text("Genres appear here once your servers have titles."))
                    .containerRelativeFrame([.horizontal, .vertical])
            }
            .pageRefreshable { await refresh() }
        }
    }

    // MARK: Genres

    private var genreTiles: some View {
        LazyVGrid(columns: GenreTileView.columns(wide: PadLayout.wide(width)), spacing: 12) {
            ForEach(values.genres) { genre in
                Button { push(.library(.grid(.genre(genre.name)), zoom: nil)) } label: {
                    GenreTileView(name: genre.name, picture: genre.picture)
                }
                .buttonStyle(TilePress())
                .accessibilityHint("Shows the genre’s titles")
            }
        }
        .browseMargins()
    }

    // MARK: Shelves

    private func shelfView(_ shelf: ExplorePresentation.Shelf) -> some View {
        VStack(alignment: .leading) {
            ShelfHeader(title: shelf.title) { open(shelf) }
            if reached.contains(shelf.id) {
                ShelfRow(first: shelf.posters.first?.id) {
                    ForEach(shelf.posters) { poster in posterButton(poster, shelf: shelf) }
                }
            } else {
                // As tall as a tile and its caption, as Recently Added waits.
                Color.clear.frame(height: tile.height + (showTitles ? 44 * tileScale : 0))
            }
        }
        .onScrollVisibilityChange(threshold: 0.01) { if $0 { reached.insert(shelf.id) } }
    }

    private func open(_ shelf: ExplorePresentation.Shelf) {
        switch shelf.kind {
        case .decade(let start): push(.library(.grid(.decade(start)), zoom: nil))
        case .because(let title): push(.because(title))
        }
    }

    private func posterButton(_ poster: LibraryPoster, shelf: ExplorePresentation.Shelf) -> some View {
        let zoom = "explore/\(shelf.title)/\(poster.id)"
        return Button { push(.library(.item(poster.item), zoom: zoom)) } label: {
            LibraryPosterView(value: poster, zoom: zoom, showsTitle: showTitles).frame(width: tile.width)
        }
        .buttonStyle(TilePress(title: poster.item))
        .itemMenu(poster.item, targets: targets, play: play, playFromStart: playFromStart,
            open: { push(.library(.item($0), zoom: zoom)) },
            preview: ItemMenuPreview(request: poster.picture, item: poster.item, title: poster.title))
    }

    private var tile: CGSize { Artwork.homeTile(landscape: false, wide: PadLayout.wide(width), scale: tileScale, posterSize: posterSize) }

}

/// A genre: a backdrop from its newest title under a dark fade, the name over its foot, as the Mac's tile.
struct GenreTileView: View {
    let name: String
    let picture: URLRequest?
    @Environment(\.images) private var images

    /// The phone's two; a regular-width window as many as fit (four across a full iPad, two in a narrow window).
    static func columns(wide: Bool) -> [GridItem] {
        wide ? [GridItem(.adaptive(minimum: 200), spacing: 12)] : Array(repeating: GridItem(.flexible(), spacing: 12), count: 2)
    }

    var body: some View {
        Color.clear
            .aspectRatio(16.0 / 9, contentMode: .fit)
            .overlay { art }
            .overlay {
                // The scrim keeps the name legible on any artwork.
                LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1).padding(10)
            }
            .clipShape(.rect(cornerRadius: Artwork.cornerRadius))
            .contentShape(.rect(cornerRadius: Artwork.cornerRadius))
            .hoverEffect(.lift)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name)
    }

    /// A genre none of whose titles has a backdrop: the plain tile.
    @ViewBuilder private var art: some View {
        if let art = images.picture(picture, .thumbnail(title: name)) { art }
        else if picture == nil { Rectangle().fill(.fill.tertiary) }
        else { HomePicture(request: picture) }
    }
}
#endif
