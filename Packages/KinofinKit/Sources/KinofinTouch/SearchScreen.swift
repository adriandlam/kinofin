#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

/// Where a search result leads, pushed on Search's own stack. `zoom`: the poster or still the page grows out of.
enum SearchLink: Hashable {
    case item(MergedItem, zoom: String)
    case seerr(SeerrTitle, zoom: String)
}

/// Search: the system's search tab, one search for everything. Before anything is typed, Recent alone, or
/// nothing; typed, covers: Library's posters for titles, stills for episodes, faces for people, and last Seerr's
/// posters, which open their pages.
struct SearchScreen: View {
    let values: SearchPresentation
    @Binding var text: String
    let submit: @MainActor () -> Void
    let removeRecent: @MainActor (String) -> Void
    let clearRecent: @MainActor () -> Void
    let request: @MainActor (SeerrTitle, RequestQuality, RequestTarget?) async -> Bool
    var selection: ((SeerrTitle) -> RequestMenuSelection)? = nil
    /// A show's one-tap Request asks which seasons first.
    var seasonsPicker: (@MainActor (SeerrTitle) -> AnyView)? = nil
    /// A poster or still tapped: the stack pushes its page. Buttons, not links, so no row grows a chevron.
    var open: @MainActor (SearchLink) -> Void = { _ in }
    /// A result's touch-and-hold menu plays it, here or on a device, as every tile's does.
    var targets: [RemoteTarget] = []
    var play: @MainActor (MergedItem, RemoteTarget?) -> Void = { _, _ in }
    /// Named in "Can’t Reach Your Servers", as Home and Explore name them.
    var serverNames: [String] = []
    /// Try Again when no server answered.
    var retry: @MainActor () async -> Void = {}

    @Environment(HomeModel.self) private var home: HomeModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.touchSearchFocusRequest) private var focusRequest
    @FocusState private var searchFocused: Bool
    @State private var lastFocusRequest = 0
    @State private var searchPresented = false
    @State private var seasonsAnchor: String?
    @State private var requested = 0
    @State private var failed = 0
    @State private var question: DestructiveQuestion?
    @State private var cleared = 0
    @State private var screenful = 12
    /// Settings › General › Poster size, as Library's grids.
    @AppStorage(Preferences.Key.posterSize.rawValue) private var posterSize = Preferences.Default.posterSize
    /// Artwork from the shared table, scaled with Dynamic Type.
    @ScaledMetric(relativeTo: .body) private var scaledStillWidth = Artwork.stillWidth
    private var stillWidth: CGFloat { min(scaledStillWidth, Artwork.stillWidth * Artwork.maxTileScale) }
    @ScaledMetric(relativeTo: .body) private var faceSize = Artwork.face
    @Environment(\.dynamicTypeSize) private var typeSize

    static let fade = TouchMotion.easeOut(0.15)

    var body: some View {
        page
            // Small, over the field: left to the system (or asked to be large), it came up small or large by how the page
            // was reached.
            .navigationTitle("Search").navigationBarTitleDisplayMode(.inline)
            // The always-visible drawer keeps iPad's field expanded before focus. Keeping it on this page lets
            // Search stay selected while a result is open and brings the query back with the page.
            .searchable(text: $text, isPresented: $searchPresented,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: Text(SearchPresentation.prompt))
            // The iPad's field took the tab bar's place, and nothing led back to Home and Library. Not where the bar is at
            // the foot: there it only left the empty title's room above the page.
            .searchPresentationToolbarBehavior(PadLayout.wide(width) ? .avoidHidingContent : .automatic)
            .searchFocused($searchFocused)
            .background { TypingEndsAtTabBar() }
            .task(id: focusRequest) {
                guard focusRequest != lastFocusRequest else { return }
                searchPresented = true
                await Task.yield()
                guard !Task.isCancelled else { return }
                lastFocusRequest = focusRequest
                searchFocused = true
            }
            .onSubmit(of: .search, submit)
            .autocorrectionDisabled()
            .touchHaptic(.success, trigger: requested)
            .touchHaptic(.error, trigger: failed)
            .asksFirst($question)
            .touchHaptic(.warning, trigger: cleared)
    }

    /// A result opens with the keyboard put away: the field stays behind on this page.
    private func show(_ link: SearchLink) {
        searchFocused = false
        open(link)
    }

    // MARK: The page

    @ViewBuilder private var page: some View {
        ZStack {
            content.id(contentKey).transition(.opacity)
        }
        .animation(reduceMotion ? nil : Self.fade, value: contentKey)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// The page fades from one state to the next (searching, the results, none); results stay put as groups join them,
    /// so a page being scrolled or pressed isn't rebuilt under the finger.
    private var contentKey: String {
        switch values.content {
        case .start: "start"
        case .searching: "searching"
        case .noResults: "none"
        case .unreachable: "unreachable"
        case .results: "results"
        }
    }

    @ViewBuilder private var content: some View {
        switch values.content {
        case .start(let recent): start(recent: recent)
        case .searching:
            LoadingIndicator().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .noResults:
            if let note = values.note {
                // Not "check the spelling": a server that didn't answer may hold it.
                ContentUnavailableView {
                    Label("No Results for “\(values.term)”", systemImage: "magnifyingglass")
                } description: { Text(home?.awayLine?.text ?? note) } actions: { if home?.awayLine?.canRetry ?? true { TryAgainButton(retry: retry).controlSize(.large) } }
            } else {
                ContentUnavailableView.search(text: values.term)
            }
        case .unreachable:
            ServersUnreachableView(serverNames: serverNames, retry: retry)
        case .results(let sections):
            // A scrolling media page, as Music's and TV's results are: each section a title, then its posters. A group
            // that joins later (Seerr's) fades in where it lands.
            ScrollView {
                LazyVStack(alignment: .leading) {
                    ServersAwayLine(note: values.note, retry: retry).browseMargins().padding(.top, 8)
                    ForEach(sections) { section in
                        SectionTitle(section.title).browseMargins().padding(.top)
                        rows(section)
                    }
                }
                .animation(reduceMotion ? nil : Self.fade, value: sections.map(\.title))
            }
            .contentMargins(.bottom, 16, for: .scrollContent)
            .scrollDismissesKeyboard(.immediately)
            .onScrollGeometryChange(for: Int.self) {
                Artwork.posterScreenful($0.containerSize, posterSize: posterSize, wide: PadLayout.wide(width), typeSize: typeSize)
            } action: { _, count in screenful = count }
        }
    }

    /// Recent alone, as a plain list, the guidelines' suggested terms; with none, nothing. Genres are a filter on
    /// Library's Movies and TV Shows.
    @ViewBuilder private func start(recent: [String]) -> some View {
        if recent.isEmpty {
            Color.clear
        } else {
            List {
                Section {
                    ForEach(recent, id: \.self) { term in
                        Button { text = term } label: { Label(term, systemImage: "magnifyingglass").foregroundStyle(.primary) }
                            .swipeActions { Button("Delete", systemImage: "trash", role: .destructive) { removeRecent(term) } }
                            // With the row under it swiped away the list kept the last one's line: as a new row it has none.
                            .id(term == recent.last ? term + "\n" : term)
                    }
                } header: {
                    HStack {
                        Text("Recent")
                        Spacer()
                        Button("Clear") { question = DestructiveQuestion(.clearRecentSearches(device: DeviceIdiom.current.name)) { cleared += 1; clearRecent() } }
                            .accessibilityLabel("Clear Recent Searches")
                    }
                }
                .listSectionSeparator(.hidden)
            }
            .listStyle(.plain)
            // Recent sits right under the field, as Music's Recently Searched: the list's own top inset left a
            // screen-wide gap (owner, 2026-12-14).
            .contentMargins(.top, 0, for: .scrollContent)
            .scrollDismissesKeyboard(.immediately)
        }
    }

    // MARK: Results

    @ViewBuilder private func rows(_ section: SearchSection) -> some View {
        switch section.rows {
        case .titles(let titles):
            grid {
                ForEach(titles.enumerated(), id: \.element.id) { index, row in
                    posterTile(row, section: section.title)
                        .prefetchArtwork(in: titles, after: index, count: screenful, stride: max(1, screenful / 2),
                            enabled: true, request: \.picture)
                }
            }
        case .episodes(let episodes):
            shelf(spacing: 16) { ForEach(episodes) { stillTile($0) } }
        case .people(let people):
            shelf(spacing: 16) { ForEach(people) { face($0) } }
        case .seerr(let titles):
            grid {
                ForEach(titles.enumerated(), id: \.element.id) { index, row in
                    seerrTile(row)
                        .prefetchArtwork(in: titles, after: index, count: screenful, stride: max(1, screenful / 2),
                            enabled: true, request: { $0.poster.map { URLRequest(url: $0) } })
                }
            }
        }
    }

    /// Library's grid and Library's tile, so a poster looks the same wherever it is.
    private func grid(@ViewBuilder _ tiles: () -> some View) -> some View {
        LazyVGrid(columns: Artwork.gridColumns(posterSize: posterSize, wide: PadLayout.wide(width), typeSize: typeSize), alignment: .leading, spacing: Artwork.gridRowSpacing, content: tiles)
            .browseMargins()
    }

    /// A row that scrolls sideways: episodes' stills, people's faces.
    private func shelf(spacing: CGFloat, @ViewBuilder _ tiles: () -> some View) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: spacing, content: tiles).browseMargins().scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned).scrollClipDisabled().scrollIndicators(.hidden)
    }

    private func posterTile(_ row: SearchTitleRow, section: String) -> some View {
        let zoom = "\(section)/\(row.id)"
        return Button { show(.item(row.item, zoom: zoom)) } label: {
            LibraryPosterView(
                tile: .init(
                    title: row.title, detail: row.detail, picture: row.picture,
                    symbol: PlaylistRules.symbol(for: row.item), progress: row.progress, watched: row.watched,
                    dimmed: row.dimmed, accessibilityLabel: row.accessibilityLabel),
                zoom: zoom
            )
            .contentShape(.rect)
        }
        .buttonStyle(TilePress(title: row.item))
        .accessibilityAddTraits(.isButton)
        .itemMenu(row.item, targets: targets, play: play, open: { show(.item($0, zoom: zoom)) },
            preview: ItemMenuPreview(request: row.picture, item: row.item, title: row.title))
    }

    private func stillTile(_ row: SearchTitleRow) -> some View {
        let zoom = "Episodes/\(row.id)"
        return Button { show(.item(row.item, zoom: zoom)) } label: {
            // The posters' spacing and type (`LibraryPosterView`).
            VStack(alignment: .leading, spacing: 8) {
                picture(row.picture, title: row.title, showsTitle: false)
                    .frame(width: stillWidth, height: stillWidth * 9 / 16)
                    .spoilerHidden(row.hidden)
                    .watchedArtwork(row.watched, episode: true)
                    .overlay(alignment: .bottom) { HomeTileProgress(progress: row.progress) }
                    .clipShape(.rect(cornerRadius: Artwork.cornerRadius))
                    .zoomSource(zoom, cornerRadius: Artwork.cornerRadius)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(row.detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(width: stillWidth, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(TilePress(title: PageRules.show(from: row.item) ?? row.item)).hoverEffect(.lift)
        .accessibilityElement(children: .ignore).accessibilityLabel(row.accessibilityLabel).accessibilityAddTraits(.isButton)
        .itemMenu(
            row.item, targets: targets, play: play, open: { show(.item($0, zoom: "Episodes/\(row.id)")) },
            preview: ItemMenuPreview(
                request: row.picture, landscape: true, title: row.title, overview: row.menuSynopsis,
                hidden: row.hidden))
    }

    /// A face opens what the person is in, as a cast face on a title's page does.
    private func face(_ row: SearchTitleRow) -> some View {
        let zoom = "People/\(row.id)"
        return Button { show(.item(row.item, zoom: zoom)) } label: {
            VStack {
                picture(row.picture, title: row.title, showsTitle: false)
                    .overlay { if row.picture == nil { Image(systemName: "person.fill").font(.title2).foregroundStyle(.secondary) } }
                    .frame(width: faceSize, height: faceSize).clipShape(.circle)
                    .zoomSource(zoom, cornerRadius: faceSize / 2)
                // Both lines held: the row is as tall as its first tile, and cut the longer names after a short one.
                Text(row.title).font(.subheadline).lineLimit(2, reservesSpace: true).multilineTextAlignment(.center)
            }
            .frame(width: faceSize)
            .contentShape(.rect)
        }
        .buttonStyle(TilePress()).hoverEffect(.lift)
        .accessibilityElement(children: .ignore).accessibilityLabel(row.accessibilityLabel).accessibilityAddTraits(.isButton)
    }

    /// The poster, its title and one grey line; it opens the title's page.
    private func seerrTile(_ row: SearchSeerrRow) -> some View {
        let zoom = "Seerr/\(row.id)"
        let menu = selection?(row.title) ?? RequestMenuSelection(title: row.title)
        let choose: @MainActor (RequestQuality, RequestTarget?) -> Void = { quality, target in
            if row.title.mediaType == .tv { seasonsAnchor = row.id; return }
            Task {
                if await request(row.title, quality, target) { requested += 1 } else { failed += 1 }
            }
        }
        return VStack(alignment: .leading) {
            Button { show(.seerr(row.title, zoom: zoom)) } label: {
                Group {
                    // On its way in: Discover's tile, with the download's mark and bar.
                    if row.title.status == .downloading { LibraryPosterView(seerr: SeerrPoster(row.title), zoom: zoom) } else {
                        LibraryPosterView(tile: .init(title: row.name, detail: row.detail, picture: row.poster.map { URLRequest(url: $0) },
                            accessibilityLabel: row.accessibilityLabel), zoom: zoom)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(TilePress())
            .accessibilityAddTraits(.isButton)
            .holdHaptic().contextMenu {
                Button("Open", systemImage: TouchItemMenu.openSymbol) { show(.seerr(row.title, zoom: zoom)) }
                if row.request == .offer { menu.item(choose: choose) }
            } preview: {
                ItemMenuPreview(request: row.poster.map { URLRequest(url: $0) }, title: row.name,
                    detail: row.title.status == .downloading ? SeerrPoster(row.title).line : row.detail, overview: row.title.overview)
                    .onTapGesture { show(.seerr(row.title, zoom: zoom)) }
            }
            // No Request under the poster: a tap opens the page, where Request is; the long press keeps it.
            .touchOptions(isPresented: Binding(get: { seasonsAnchor == row.id && seasonsPicker != nil },
                set: { if !$0 && seasonsAnchor == row.id { seasonsAnchor = nil } }),
                idealHeight: RequestSeasonsSheet.popoverHeight(seasons: row.title.seasons.count)) { seasonsPicker?(row.title) }
        }
    }

    @ViewBuilder private func picture(_ request: URLRequest?, title: String, showsTitle: Bool) -> some View {
        HomePicture(request: request, artwork: showsTitle ? .poster(title: title, badged: false) : .thumbnail(title: title))
    }
}

/// Puts the keyboard away as a finger lands on the tab bar, which stays in reach on the iPad. Asked at the change of tab
/// it was too late: iOS took Search away with its field in use, never brought the next page, and left the keyboard over
/// every tab (iPadOS 27.2, 26 December 2026).
private struct TypingEndsAtTabBar: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView { Page() }
    func updateUIView(_ view: UIView, context: Context) {}

    private final class Page: UIView {
        private let touch = TouchDown()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            touch.view?.removeGestureRecognizer(touch)
            let page = sequence(first: self as UIResponder, next: \.next).lazy.compactMap {
                $0 as? UIViewController
            }.first
            touch.tabs = page?.tabBarController
            window?.addGestureRecognizer(touch)
        }
    }

    /// Fails at once: the touch goes on to what it landed on.
    private final class TouchDown: UIGestureRecognizer {
        weak var tabs: UITabBarController?

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            if let tabs, let touched = touches.first?.view, touched.isDescendant(of: tabs.view),
                tabs.selectedViewController.map({ touched.isDescendant(of: $0.view) }) == false
            {
                view?.endEditing(true)
            }
            state = .failed
        }
    }
}
#endif
