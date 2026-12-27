#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

struct LibraryGridScreen: View {
    let values: LibraryGridPresentation
    let targets: [RemoteTarget]
    let open: @MainActor (MergedItem) -> Void
    let openFavorites: @MainActor (FavoriteFilter) -> Void
    let play: @MainActor (MergedItem, RemoteTarget?) -> Void
    let playCollection: @MainActor () -> Void
    let retry: @MainActor () async -> Void
    /// A person's page: their photo, dates and biography over what they're in.
    var person: PersonPresentation? = nil
    /// Named in "Can’t Reach Your Servers", as Home and Explore name them.
    var serverNames: [String] = []
    /// The sort menu's (`LibrarySortMenu`): on with nothing downloaded, the page offers to turn it off.
    var downloadedOnly: Binding<Bool>? = nil
    var pressedPosterID: String? = nil
    /// Settings › General › Poster size, shared with the Mac.
    @AppStorage(Preferences.Key.posterSize.rawValue) private var posterSize = Preferences.Default.posterSize
    @AppStorage(Preferences.Key.showTitles.rawValue) private var showTitles = Preferences.Default.showTitles
    @ScaledMetric(relativeTo: .body) private var shelfPoster = Artwork.shelfPoster
    /// The title page's circle symbol box, so a collection's buttons stand at the same size.
    @ScaledMetric(relativeTo: .body) private var symbolSize: CGFloat = 24
    /// Fixed, the folder grew over its own name at the accessibility sizes.
    @ScaledMetric(relativeTo: .body) private var folderGlyph: CGFloat = 26
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var width
    /// A collection's title block sits lower on the phone, as a title page's does.
    @State private var pageHeight = PhoneHero.assumedHeight
    private var headerTop: CGFloat { 228 + (PadLayout.wide(width) ? 0 : PhoneHero.lift(pageHeight)) }
    /// A collection's artwork still under the bar.
    @State private var backdropShown = true
    @State private var screenful = 12
    @State private var position = ScrollPosition(edge: .top)

    var body: some View {
        let letters = typeSize.isAccessibilitySize ? [] : GridLetterIndex.entries(
            kind: values.kind, sort: values.choice.sort, posters: values.posters)
        // A reader finds a poster by the grid's own identities. Marking the grid as the scroll position's target layout
        // instead opened the page scrolled to its first poster: no large title, no leading margin.
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading) {
                    if values.isCollection { collectionHeader }
                    // A page with nothing on it says why itself.
                    if !values.posters.isEmpty || !values.folders.isEmpty { ServersAwayLine(note: values.note, retry: retry).browseMargins() }
                    if let person { PersonHeaderView(values: person, subtitle: values.subtitle).browseMargins() }
                    // Clear of the letter strip, as the posters are.
                    if !values.folders.isEmpty { folders.padding(.trailing, letters.isEmpty ? 0 : LibraryLetterStrip.width - 16) }
                    // The loose titles after the folders, named, so the two read as sections.
                    if !values.folders.isEmpty && !values.posters.isEmpty {
                        SectionTitle(looseTitles).browseMargins().padding(.top)
                    }
                    contents.padding(.top).padding(.trailing, letters.isEmpty ? 0 : LibraryLetterStrip.width - 16)
                }.padding(.bottom)
                .refreshSpinnerBelowBar()
            }
            .modifier(PullToRefresh(on: person == nil && !values.isCollection, refresh: retry))
            .ignoresSafeArea(edges: values.isCollection ? .top : [])
            .measuresPageHeight($pageHeight)
            .scrollPosition($position)
            // As on a title's page: no dark band over the artwork until the title nears the bar. Never a change on an
            // ordinary grid, which would be drawn again for it mid-scroll.
            .onScrollGeometryChange(for: Bool.self) { geometry in
                !values.isCollection || geometry.contentOffset.y + geometry.contentInsets.top < headerTop - 170
            } action: { _, shown in backdropShown = shown }
            .scrollEdgeEffectHidden(values.isCollection && backdropShown, for: .top)
            .onScrollGeometryChange(for: Int.self) {
                Artwork.posterScreenful($0.containerSize, posterSize: posterSize, wide: PadLayout.wide(width),
                    typeSize: typeSize, titles: showsTitles, landscape: values.landscape)
            } action: { _, count in screenful = count }
            // Over the grid's trailing margin, as a list's index is.
            .overlay(alignment: .trailing) {
                if !letters.isEmpty {
                    LibraryLetterStrip(entries: letters) { entry in reader.scrollTo(entry.firstID, anchor: .top) }
                        .id(letters.map(\.id))
                }
            }
        }
        .onChange(of: values.choice) { _, _ in position.scrollTo(edge: .top) }
        .background(Color(.systemBackground)).preferredColorScheme(.dark)
        // A browse page takes the large title that folds into the bar on scroll; a collection is a title's page, whose
        // header draws its name: the bar keeps it only for the next page's Back.
        .navigationTitle(values.title).browseTitle(values.isCollection ? .inline : .large)
        // So does a person's on the iPad, beside their face.
        .toolbar(removing: values.isCollection || person != nil && PadLayout.wide(width) ? .title : nil)
        .browseSubtitle(values.isCollection || person != nil && PadLayout.wide(width) ? "" : values.subtitle)
        .animation(reduceMotion ? nil : TouchMotion.toggle, value: values.choice)
        // The first posters fade in over the spinner, as a Home shelf's page does, and one that leaves fades while the
        // rest close up. The count, not the ids: a grid can hold over 1,000. Not while more pages of it load.
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: values.loaded ? values.posters.count : min(values.posters.count, 1))
    }

    private var showAll: (title: String, run: @MainActor () -> Void)? {
        guard let downloadedOnly, downloadedOnly.wrappedValue else { return nil }
        return (GridSortChoices.showAllTitle(values.kind), { downloadedOnly.wrappedValue = false })
    }

    @ViewBuilder private var contents: some View {
        // The page's middle, as Explore's empty state; right below a collection's or a person's header, or folders.
        let alone: Axis.Set = person == nil && !values.isCollection && values.folders.isEmpty ? [.horizontal, .vertical] : .horizontal
        if values.failed && values.posters.isEmpty && values.folders.isEmpty {
            ServersUnreachableView(serverNames: serverNames, showAll: showAll, retry: retry).containerRelativeFrame(alone)
        } else if values.loaded && values.posters.isEmpty && values.folders.isEmpty {
            ContentUnavailableView(values.emptyTitle, systemImage: emptySymbol, description: Text(values.emptyDetail))
                .containerRelativeFrame(alone)
        } else if values.posters.isEmpty && !values.loaded {
            LoadingIndicator().frame(minHeight: shelfPoster * 3 + 68).containerRelativeFrame(alone)
        } else if values.isFavorites && values.choice.favoriteFilter == .all {
            if !values.movies.isEmpty { favoriteShelf("Movies", rows: values.movies, filter: .movies) }
            if !values.shows.isEmpty { favoriteShelf("TV Shows", rows: values.shows, filter: .shows) }
        } else {
            grid
        }
    }

    private var emptySymbol: String {
        if values.isFavorites { return "heart" }
        if let library = values.kind.library { return ServerLibraries.symbol(library.collectionType) }
        return values.kind == .shows ? "tv" : "film"
    }

    /// Show Titles is the posters', as on Home: a frame of a video has no name on it.
    private var showsTitles: Bool { showTitles || values.landscape }

    private var grid: some View {
        let columns = Artwork.gridColumns(posterSize: posterSize, wide: PadLayout.wide(width), typeSize: typeSize,
            landscape: values.landscape)
        return LazyVGrid(columns: columns, alignment: .leading, spacing: PosterLook.rowSpacing(titles: showsTitles)) {
            ForEach(values.posters.enumerated(), id: \.element.id) { index, row in
                posterButton(row).transition(.opacity)
                    .prefetchArtwork(in: values.posters, after: index, count: screenful, stride: max(1, screenful / 2),
                        enabled: true, landscape: values.landscape, request: \.picture)
            }
        }.browseMargins()
    }
    private var looseTitles: String { values.landscape ? "Videos" : values.kind.noun }
    /// The page's margins hold the rows and their separators, which end where the content does.
    private var folders: some View {
        VStack(spacing: 0) {
            ForEach(values.folders) { folder in
                Button { open(folder) } label: {
                    // A list row's: the label's icon at body size, the standard height, the disclosure chevron.
                    HStack(spacing: 14) {
                        Image(systemName: "folder.fill").foregroundStyle(.tint).frame(width: folderGlyph)
                            .accessibilityHidden(true)
                        Text(folder.title).lineLimit(2)
                        Spacer()
                        // Not in a library of home videos: the server counts the photos kept beside them.
                        if values.kind.library?.collectionType != .homeVideos,
                            let count = GridRules.folderCount(folder) {
                            Text(String(count)).foregroundStyle(.secondary)
                        }
                        Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }.padding(.vertical, 11).frame(minHeight: 44).contentShape(.rect)
                }.buttonStyle(.plain).hoverEffect(.highlight)
                // Between rows only, as a list's separators: none under the last. From the name, past the folder glyph.
                if folder.id != values.folders.last?.id { Divider().padding(.leading, folderGlyph + 14) }
            }
        }.browseMargins()
    }
    private func favoriteShelf(_ title: String, rows: [LibraryPoster], filter: FavoriteFilter) -> some View {
        VStack(alignment: .leading) {
            ShelfHeader(title: title) { openFavorites(filter) }
            posterShelf(rows)
        }
    }
    private func posterShelf(_ rows: [LibraryPoster]) -> some View {
        ScrollView(.horizontal) {
            // Home's and Explore's poster size: one poster width on every shelf.
            let tile = Artwork.homeTile(landscape: false, wide: PadLayout.wide(width), scale: shelfPoster / Artwork.shelfPoster, posterSize: posterSize).width
            LazyHStack(alignment: .top) {
                ForEach(rows.enumerated(), id: \.element.id) { index, row in
                    posterButton(row).frame(width: tile)
                        .prefetchArtwork(in: rows, after: index, count: 4, enabled: true, request: \.picture)
                }
            }
                .browseMargins().scrollTargetLayout()
        }.scrollTargetBehavior(.viewAligned).scrollClipDisabled().scrollIndicators(.hidden)
    }
    private func posterButton(_ row: LibraryPoster) -> some View {
        let forced = row.id == pressedPosterID
        return Button { open(row.item) } label: { poster(row) }
            .buttonStyle(TilePress(forced: forced, title: row.item))
            .itemMenu(row.item, targets: targets, play: play, open: open,
                preview: ItemMenuPreview(request: row.picture, item: row.item, title: row.title,
                    landscape: values.landscape))
    }
    private func poster(_ row: LibraryPoster) -> some View {
        LibraryPosterView(value: row, landscape: values.landscape, zoom: Self.zoom(row.item, in: values),
            showsTitle: showsTitles)
    }

    /// The page a poster opens grows out of it. The grid's title keeps the same title on two pages of one stack
    /// (Favorites, then Favorite Movies) from sharing an id.
    static func zoom(_ item: MergedItem, in values: LibraryGridPresentation) -> String { "\(values.title)/\(item.id)" }
    /// What an opened item's page grows out of: its poster here, or nothing (a folder row, Go to Show).
    static func opened(_ item: MergedItem, in values: LibraryGridPresentation) -> String? {
        values.posters.contains { $0.item.id == item.id } ? zoom(item, in: values) : nil
    }
    private var collectionHeader: some View {
        // A title page's hero spacing; the kicker stays with its title.
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Collection").font(.subheadline).foregroundStyle(.overArtworkSecondary)
                Text(values.title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                if !values.subtitle.isEmpty { Text(values.subtitle).font(.subheadline).foregroundStyle(.overArtworkSecondary) }
            }
            MetadataLineView(line: values.collectionLine).accessibilityElement(children: .combine)
            TitleActionRow { PlayButton(play: playCollection) } circles: {
                // Play On alone (no Share, the owner's call): no More when there's nowhere else to play.
                if case .collection(let item) = values.kind, !targets.isEmpty {
                    Menu {
                        Menu("Play On", systemImage: "play.tv") {
                            PlayOnTargets(targets: targets) { play(item, $0) }
                        }
                    } label: { Image(systemName: "ellipsis").frame(width: symbolSize, height: symbolSize) }
                    .menuIndicator(.hidden)
                    .circleButton(floating: true)
                    .accessibilityLabel("More")
                }
            }
            .disabled(values.posters.isEmpty)
        }
        .browseMargins().padding(.top, headerTop).padding(.bottom, 8)
        // The page's width, so the backdrop runs edge to edge rather than stopping at the title's.
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            HomePicture(request: values.backdrop, artwork: .backdrop).shadedUnderBar()
                .overlay { LinearGradient(colors: [.clear, Color(.systemBackground)], startPoint: .top, endPoint: .bottom) }
        }
    }
}

/// A pull refreshes a list. A title's page, a collection's, a playlist's and a person's grow out of the picture they were
/// opened from, and the system closes such a page on a pull: one pull means one thing, so on none of them it refreshes.
/// They ask again on their own as they show.
private struct PullToRefresh: ViewModifier {
    let on: Bool
    let refresh: @MainActor () async -> Void
    func body(content: Content) -> some View {
        if on { content.pageRefreshable { await refresh() } } else { content }
    }
}

struct RecentlyAddedScreen: View {
    let recent: [LibraryPoster]?
    let servers: [SignedInServer]
    let down: Set<String>
    let targets: [RemoteTarget]
    let play: @MainActor (MergedItem, RemoteTarget?) -> Void
    var saved: Set<String> = []
    var onlyDownloaded = false
    var downloadedOnly: Binding<Bool>? = nil
    var serverNames: [String] = []
    var retry: @MainActor () async -> Void = {}
    let destination: @MainActor (LibraryDestination, String?) -> AnyView
    @State private var choice = GridChoice()
    @State private var next: ZoomPush<LibraryDestination>?

    var body: some View {
        let values = LibraryGridPresentation(recent: recent, choice: choice, servers: servers, down: down, saved: saved,
            onlyDownloaded: onlyDownloaded)
        LibraryGridScreen(values: values, targets: targets, open: { item in
            next = .init(page: .item(item), zoom: LibraryGridScreen.opened(item, in: values))
        }, openFavorites: { _ in }, play: play, playCollection: {}, retry: retry, serverNames: serverNames, downloadedOnly: downloadedOnly)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                LibrarySortMenu(kind: values.kind, choice: choice, servers: servers, downloadedOnly: downloadedOnly, select: { choice = $0 })
            }
        }
        .navigationDestination(item: $next) { destination($0.page, $0.zoom) }
    }
}

private struct LibraryLetterStrip: View {
    /// The smallest control the guidelines allow; the letters sit over the page's margin, widened by the difference.
    static let width: CGFloat = 28
    let entries: [GridLetterIndex]
    let jump: (GridLetterIndex) -> Void
    @State private var selected: String?
    @State private var dragging: String?

    var body: some View {
        GeometryReader { space in
            let rowHeight = space.size.height / CGFloat(entries.count)
            VStack(spacing: 0) {
                ForEach(entries) { entry in
                    Text(entry.letter)
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        // Lit only under the finger, as a list's index; `selected` stays for the haptic and VoiceOver.
                        .foregroundStyle(dragging == entry.id ? .primary : .secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: rowHeight)
                }
            }
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard rowHeight > 0 else { return }
                    let index = min(max(Int(value.location.y / rowHeight), 0), entries.count - 1)
                    let entry = entries[index]
                    guard dragging != entry.id else { return }
                    dragging = entry.id
                    select(entry)
                }
                .onEnded { _ in dragging = nil })
        }
        .frame(width: Self.width)
        .frame(maxHeight: CGFloat(entries.count) * 18)
        .frame(maxHeight: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Jump to letter")
        .accessibilityValue(selected ?? "")
        .accessibilityAdjustableAction { direction in
            guard let current = entries.firstIndex(where: { $0.id == selected }) else {
                if let first = entries.first { select(first) }
                return
            }
            switch direction {
            case .increment: if current + 1 < entries.count { select(entries[current + 1]) }
            case .decrement: if current > 0 { select(entries[current - 1]) }
            @unknown default: break
            }
        }
        .touchHaptic(.selection, trigger: selected)
    }

    private func select(_ entry: GridLetterIndex) {
        selected = entry.id
        jump(entry)
    }
}
#endif
