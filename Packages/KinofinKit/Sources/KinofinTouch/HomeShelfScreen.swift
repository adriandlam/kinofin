#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

struct ShelfHeader: View {
    let title: String
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack {
                SectionTitle(title).multilineTextAlignment(.leading)
                Image(systemName: "chevron.right").font(.title3).foregroundStyle(.secondary).imageScale(.small)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain).contentShape(.hoverEffect, .capsule).hoverEffect(.highlight)
        .browseMargins().accessibilityAddTraits(.isHeader)
    }
}

struct ShelfRow<Tiles: View>: View {
    var spacing: CGFloat? = nil
    /// Its first title. A new one there brings the row back to its start: a row stays where a finger left it for as
    /// long as Kinofin runs, and what had just been added to Home came in out of sight, to the left. Not under
    /// VoiceOver and Switch Control, which would find another title where they were.
    let first: String?
    @ViewBuilder let tiles: Tiles
    @State private var position = ScrollPosition(edge: .leading)
    @State private var wayBack = RowReturn()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: spacing) { tiles }
                .browseMargins().scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned).scrollClipDisabled().scrollIndicators(.hidden)
        .scrollPosition($position)
        .onScrollGeometryChange(for: Bool.self) {
            $0.contentOffset.x + $0.contentInsets.leading > 1
        } action: { _, away in
            wayBack.isAway = away
        }
        // As a title joins before them SwiftUI moves the row along at once, so the tiles in sight stay where they are.
        // Home animates its tiles over, though: they hopped aside by one and slid back.
        .transaction(value: first) { if wayBack.isAway { $0.animation = nil } }
        .onScrollPhaseChange { last, phase in
            if [last, phase].contains(where: { $0 != .idle && $0 != .animating }) { wayBack.use() }
        }
        .task(id: first) {
            let isDue = await wayBack.isDue(for: first) {
                UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning
            }
            if isDue { withAnimation(reduceMotion ? nil : TouchMotion.move) { position.scrollTo(edge: .leading) } }
        }
    }
}

/// A Home or Explore shelf's own page, pushed from its title (Up Next ›): every title on the shelf in Library's grid and tile,
/// under the shelf's name as a large title. A tile opens its page in this stack and has every tile's menu.
struct HomeShelfScreen: View {
    let values: HomeShelfPage
    let targets: [RemoteTarget]
    let play: @MainActor (MergedItem, RemoteTarget?) -> Void
    var playFromStart: @MainActor (MergedItem) -> Void = { _ in }
    /// The page an item opens: a playlist's, a collection's or a title's (`LibraryDestination.item`).
    let titlePage: @MainActor (MergedItem) -> AnyView
    var liveValues: (@MainActor () -> HomeShelfPage?)? = nil
    /// Up Next's page: a tile plays where the destination is, as on Home (whose Play gives the tap); its menu keeps Open.
    var playsOnTap = false
    var retry: (@MainActor () async -> Void)?
    var watchlistLists: AnyView? = nil
    var watchlistStatuses: [String: SeerrStatus] = [:]
    var requestSheet: (@MainActor ([TraktTitle], @escaping () -> Void) -> AnyView)? = nil
    @State var selectingTitles = false
    /// Settings › General › Poster size, as Library's grid.
    @AppStorage(Preferences.Key.posterSize.rawValue) private var posterSize = Preferences.Default.posterSize
    @AppStorage(Preferences.Key.showTitles.rawValue) private var showTitles = Preferences.Default.showTitles
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var opened: Opened?
    @State private var requesting: SeerrTitle?
    @State private var requestsSent = 0
    @Environment(SeerrModel.self) private var seerr: SeerrModel?

    private struct Opened: Hashable { let item: MergedItem; let zoom: String }

    var body: some View {
        let values = liveValues?() ?? values
        let statuses = values.isTrakt ? watchlistStatuses : [:]
        ScrollView {
            if let tiles = values.tiles, tiles.isEmpty {
                if watchlistLists != nil {
                    ContentUnavailableView("No Titles in Your Watchlist", systemImage: "bookmark")
                } else {
                    ContentUnavailableView(values.emptyTitle, systemImage: "rectangle.stack", description: Text(values.emptyDetail))
                        .containerRelativeFrame(alone)
                }
            } else if let sections = values.traktSections {
                VStack(alignment: .leading, spacing: 24) {
                    if !sections.owned.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            if !sections.missing.isEmpty { SectionTitle("In Your Library") }
                            grid(sections.owned)
                        }
                    }
                    if !sections.missing.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            let heading = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading))
                                : AnyLayout(HStackLayout(spacing: 8))
                            heading {
                                SectionTitle("Not in Your Library")
                                if canRequest(sections.missing, statuses: statuses) {
                                    if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                                    Button("Request") { selectingTitles = true }
                                        .secondaryButton().controlSize(.large)
                                        .accessibilityHint("Choose titles to request in Seerr")
                                }
                            }
                            // Their line says what was requested and how far it is.
                            grid(sections.missing, titles: true, statuses: statuses)
                        }
                    }
                }
                .browseMargins().padding(.vertical)
            } else if let tiles = values.tiles {
                grid(tiles).browseMargins().padding(.vertical)
            } else if let retry {
                TraktListsUnavailable(detail: watchlistLists == nil ? "Try again to load your Trakt lists." : "Try again to load your watchlist.",
                    retry: retry)
                    .frame(minHeight: 240).containerRelativeFrame(alone)
            } else {
                LoadingIndicator().frame(minHeight: 240).containerRelativeFrame(alone)
            }
            if let watchlistLists { watchlistLists }
        }
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: values.tiles?.map(\.id))
        .background(Color(.systemBackground)).preferredColorScheme(.dark)
        .navigationTitle(values.title).browseTitle(.large)
        .navigationDestination(item: $opened) { opened in titlePage(opened.item).zoomDestination(opened.zoom) }
        .navigationDestination(item: $requesting) { LibraryDestinationView(destination: .request($0)) }
        .sheet(isPresented: $selectingTitles) {
            requestSheet?(values.traktSections?.missing.compactMap(\.watchlist) ?? []) { requestsSent += 1 }
        }
        .touchHaptic(.success, trigger: requestsSent)
        .task(id: values.isOwned) { if values.isTrakt { await seerr?.loadMarks(owned: values.isOwned) } }
    }

    /// A message or the spinner has the page's middle, as on every page; over Watchlist's Trakt lists only a band.
    private var alone: Axis.Set { watchlistLists == nil ? [.horizontal, .vertical] : .horizontal }

    private func canRequest(_ tiles: [HomeShelfPage.Tile], statuses: [String: SeerrStatus]) -> Bool {
        guard requestSheet != nil else { return false }
        return tiles.contains {
            guard let title = $0.watchlist?.seerrTitle, title.tmdbID > 0 else { return false }
            return (statuses[title.id] ?? .notRequested) == .notRequested
        }
    }

    /// Show Titles, except on Continue Watching's page: its posters are episodes, and the words say which.
    private func grid(_ tiles: [HomeShelfPage.Tile], titles: Bool = false, statuses: [String: SeerrStatus] = [:]) -> some View {
        let titles = titles || playsOnTap || showTitles
        return LazyVGrid(columns: Artwork.gridColumns(posterSize: posterSize, wide: PadLayout.wide(width), typeSize: typeSize),
            alignment: .leading, spacing: PosterLook.rowSpacing(titles: titles)) {
            ForEach(tiles) { tile in
                let status = tile.watchlist?.seerrTitle.flatMap { statuses[$0.id] }
                let caption = WatchlistRequests.missingLabel(status)
                button(tile, caption: caption, showsTitle: titles).transition(.opacity)
            }
        }
    }

    private func button(_ tile: HomeShelfPage.Tile, caption: String?, showsTitle: Bool) -> some View {
        let zoom = "shelf/\(values.key)/\(tile.id)"
        return Button {
            if playsOnTap, let item = tile.item { play(item, nil) }
            else if let item = tile.item { opened = Opened(item: item, zoom: zoom) }
            else if let title = tile.watchlist {
                if seerr?.hasSeerr == true, let request = title.seerrTitle { requesting = request } else { openURL(title.webURL) }
            }
        } label: {
            LibraryPosterView(tile: poster(tile, caption: caption), zoom: tile.item == nil ? nil : zoom, showsTitle: showsTitle)
        }
        .buttonStyle(TilePress(title: playsOnTap ? nil : tile.item))
        .accessibilityHint(tile.item == nil ? (seerr?.hasSeerr == true ? "Opens its request page" : "Opens on Trakt") : "")
        .itemMenu(tile.item, targets: targets, play: play, playFromStart: playFromStart,
            open: { item in opened = Opened(item: item, zoom: zoom) }, offersOpen: playsOnTap,
            preview: ItemMenuPreview(request: tile.still ?? tile.picture, symbol: tile.item.flatMap(PlaylistRules.symbol), landscape: tile.still != nil, title: tile.title, detail: tile.menuDetail),
            watchlistTitle: values.key == HomeRow.builtIn(.watchlist).key ? tile.watchlist : nil)
    }

    private func poster(_ tile: HomeShelfPage.Tile, caption: String?) -> LibraryPosterView.Tile {
        .init(title: tile.title, detail: caption ?? tile.detail, trailing: tile.trailing, picture: tile.picture, symbol: tile.item.flatMap(PlaylistRules.symbol),
            progress: tile.progress, watched: tile.item.map(PageRules.tileIsWatched) ?? false, dimmed: tile.dimmed,
            accessibilityLabel: caption.map { "\(tile.title), \($0)" } ?? tile.accessibilityLabel)
    }
}

/// A collection pinned to Home opens Library's page of it. The pin keeps only its ID and name, so the rest is asked for first.
struct PinnedCollection: View {
    let id: LibraryID
    let title: String
    @Environment(HomeModel.self) private var home
    @State private var item: MergedItem?

    var body: some View {
        if let item {
            LibraryDestinationView(destination: .grid(.collection(item)))
        } else {
            LoadingIndicator().frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .task {
                    let named = MergedItem(serverID: id.server, item: BaseItem(id: id.item, name: title, serverID: id.server, type: .boxSet))
                    let full = await PageBuilder.details(named, servers: home.servers, skipping: home.failingIDs).first?.item
                    if !Task.isCancelled { item = full.map { MergedItem(serverID: id.server, item: $0) } ?? named }
                }
        }
    }
}
#endif
