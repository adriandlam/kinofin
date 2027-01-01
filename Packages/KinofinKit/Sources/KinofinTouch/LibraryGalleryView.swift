#if os(iOS)
#if DEBUG
import Foundation
import KinofinKit
import KinofinModels
import SwiftUI
import UIKit

/// The tabs with sample pages: Library opens on its list, or with a list pushed (Movies, TV Shows and the rest);
/// `tab-bar` opens on Home with every tab filled, to capture the bar.
struct LibraryGalleryView: View {
    /// `movies-genre`: Movies narrowed to Drama from the sort menu's Genre.
    /// `playlist`: its first row drawn swiped open. `person`, `person-loading`: a cast face's page, loaded and as it
    /// opens. `item-menu`: a poster's touch-and-hold menu drawn as a list, as a gallery can't hold one open;
    /// `item-menu-waiting`: with its server away and its download in line behind another.
    /// `libraries`: one server's, with two Kinofin can't play. `library-row`: Library with the row that leads there.
    /// `movies-offline-menu`: the sort menu with its Downloaded Only, on; `-all`: the page with it off.
    static let names: Set<String> = Set(libraryNames + libraryNames.map { $0 + largeText }).union(otherNames)
        .union(LiveTVGalleryPage.names)
    private static let otherNames = ["library", "library-edit", "watchlist", "watchlist-empty", "movies", "movies-pressed", "movies-sort", "movies-genre", "movies-letters", "movies-folders", "movies-no-titles", "movies-offline", "movies-offline-empty", "movies-offline-all", "movies-offline-menu", "shows", "collections", "collection", "favorites", "playlists", "playlist", "trakt-lists", "trakt-list",
        "tab-bar", "library-seerr", "library-genres", "library-loading", "library-recently-added", "person", "person-loading", "item-menu", "item-menu-waiting", "item-preview",
        "watchlist-library", "watchlist-request", "watchlist-request-failed"]
    private static let libraryNames = ["library-row", "libraries", "libraries-servers", "libraries-away",
        "library-anime", "library-home-videos", "library-music-videos", "library-mixed", "library-empty-videos"]
    /// At the largest text size: `libraries-largest-text`.
    private static let largeText = "-largest-text"
    let name: String
    private let largest: Bool
    /// `search-open`: `tab-bar`'s shell, choosing the search tab this long after appearing.
    var opensSearchAfter: Duration? = nil
    @State private var navigation: TouchShellNavigation

    init(name: String, opensSearchAfter: Duration? = nil) {
        largest = name.hasSuffix(Self.largeText)
        self.name = largest ? String(name.dropLast(Self.largeText.count)) : name
        self.opensSearchAfter = opensSearchAfter
        _navigation = State(initialValue: TouchShellNavigation(tab: name == "tab-bar" ? .home : .library))
    }
    var body: some View {
        if name == "item-preview" {
            ItemMenuPreview(request: nil, title: "Far Shore",
                overview: "A ferry captain returns to her hometown and finds that the route she knows by heart has changed.",
                metadata: MetadataLine(["Drama", "2025", "1 hr 42 min"]))
                .environment(\.images, GalleryImages(posters: true).source)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
                .preferredColorScheme(.dark)
        } else if name.hasPrefix("item-menu") {
            let menu = ItemMenuGallery(waiting: name == "item-menu-waiting")
            if UIDevice.current.userInterfaceIdiom == .pad {
                TouchShell(hasMiniPlayer: false, homePage: AnyView(GalleryShellHome()), libraryPage: AnyView(menu), navigation: TouchShellNavigation(tab: .library)) { EmptyView() }
            } else {
                menu
            }
        } else if largest {
            shell.dynamicTypeSize(.accessibility5)
        } else {
            shell
        }
    }
    private var shell: some View {
        TouchShell(hasMiniPlayer: false, person: FirstRunPerson(id: "alex", name: "Alex"),
            settingsPage: AnyView(SettingsGalleryView(name: "settings", embedded: true)),
            homePage: name == "tab-bar" ? AnyView(HomeGalleryView.page(name: "home")) : AnyView(GalleryShellHome()),
            libraryPage: AnyView(LibraryGalleryRoot(name: name)),
            downloadsPage: name == "tab-bar" ? AnyView(DownloadsGalleryPage()) : nil,
            searchPage: name == "tab-bar" ? AnyView(SearchGalleryView(name: "search", embedded: true)) : nil,
            hasSeerr: name != "explore-no-seerr", hasTrakt: true,
            // Home's bar as the app has it: the device button beside the face.
            deviceButton: AnyView(GalleryDeviceButton(playingOnTV: false)),
            navigation: navigation) { EmptyView() }
            .task {
                guard let opensSearchAfter else { return }
                do { try await Task.sleep(for: opensSearchAfter) } catch { return }
                navigation.selectedTab = .search
            }
    }
}

/// Library, and the list a gallery opens on it.
private struct LibraryGalleryRoot: View {
    let name: String
    @State private var next: LibraryDestination?
    @State private var explorePage: ExplorePage?
    @State private var zoom: String?
    @State private var order: [String] = []
    @State private var hidden: Set<String>
    init(name: String) {
        self.name = name
        _next = State(initialValue: LibrarySamples.destination(name))
        _hidden = State(initialValue: name == "library-edit" ? ["genres"] : [])
    }
    var body: some View {
        PhoneLibraryView(values: LibraryPresentation(snapshot: LibrarySamples.home, servers: LibrarySamples.servers, down: []),
            link: { AnyView(LibraryGalleryDestination(destination: .link($0), screen: name)) }, openItem: { zoom = $1; next = .item($0) },
            targets: [TitlePageSamples.target], play: { _, _ in }, openRecent: { zoom = nil; next = .grid(.recentlyAdded) },
            hasSeerr: name != "explore-no-seerr", hasTrakt: true,
            hasLibraries: name.hasPrefix("libraries") || name == "library-row",
            hasLiveTV: LiveTVGalleryPage.names.contains(name),
            order: $order, hidden: $hidden, shelves: AnyView(ExploreGalleryPage(name: "explore", part: .shelves, openPage: { explorePage = $0 })),
            editing: name == "library-edit")
            .environment(\.images, GalleryImages(posters: true).source)
            .navigationDestination(item: $explorePage) { ExploreGalleryPage.destination($0) }
            .navigationDestination(item: $next) { LibraryGalleryDestination(destination: $0, screen: name, zoom: zoom) }
    }
}

/// Also Explore's galleries' pushes (a genre, a decade, a title).
struct LibraryGalleryDestination: View {
    let destination: LibraryDestination
    let screen: String
    var zoom: String? = nil
    @State private var next: LibraryDestination?
    @State private var nextZoom: String?
    @State private var choice: GridChoice
    init(destination: LibraryDestination, screen: String, zoom: String? = nil) {
        self.destination = destination; self.screen = screen; self.zoom = zoom
        _choice = State(initialValue: GridChoice(genre: screen == "movies-genre" ? "Drama" : nil))
    }
    var body: some View {
        page.zoomDestination(zoom)
            .navigationDestination(item: $next) { LibraryGalleryDestination(destination: $0, screen: "", zoom: nextZoom) }
            .toolbar {
                if let kind {
                    ToolbarItem(placement: .topBarTrailing) {
                        LibrarySortMenu(kind: kind, choice: choice, servers: LibrarySamples.servers,
                            genres: GridRules.hasGenre(kind) ? GridRules.genres(LibrarySamples.items(kind, folders: false)) : [],
                            folders: GridRules.folderType(kind) == nil && kind.library == nil ? nil
                                : .constant(screen == "movies-folders" || kind.library?.collectionType == .homeVideos),
                            downloadedOnly: screen.hasPrefix("movies-offline") ? .constant(screen != "movies-offline-all") : nil,
                            fixedFavorites: fixedFavorites, select: { choice = $0 })
                            .disabled(screen == "person-loading")
                    }
                }
            }
    }
    private var fixedFavorites: Bool {
        if case .favorites(let filter) = destination { filter != .all } else { false }
    }
    private var kind: GridKind? {
        switch destination {
        case .grid(.recentlyAdded): nil
        case .grid(let kind): kind
        case .favorites: .favorites
        default: nil
        }
    }
    @ViewBuilder private var page: some View {
        switch destination {
        case .grid(.recentlyAdded):
            let values = LibraryPresentation(snapshot: LibrarySamples.home, servers: LibrarySamples.servers, down: [])
            RecentlyAddedScreen(recent: values.recent, servers: LibrarySamples.servers, down: [], targets: [TitlePageSamples.target],
                play: { _, _ in }, destination: { AnyView(LibraryGalleryDestination(destination: $0, screen: "", zoom: $1)) })
                .environment(\.images, GalleryImages(posters: true).source)
        case .grid(let kind): grid(kind)
        case .favorites(let filter): grid(.favorites, filter: filter)
        case .playlists:
            LibraryPlaylistsView(rows: LibrarySamples.playlists.map { LibraryPlaylistRow($0, among: LibrarySamples.playlists, servers: LibrarySamples.servers) },
                loaded: true, failed: false, destination: { AnyView(LibraryGalleryDestination(destination: .playlist($0), screen: "")) },
                play: { _ in }, retry: {})
        case .watchlist:
            let requestsGallery = ["watchlist-library", "watchlist-request", "watchlist-request-failed"].contains(screen)
            let entries = screen == "watchlist-empty" ? [] : requestsGallery ? LibrarySamples.watchlistEntries
                : Array(LibrarySamples.traktEntries(LibrarySamples.traktLists[0]).suffix(2))
            let lists = screen == "watchlist-empty" ? [] : LibrarySamples.traktLists
            HomeShelfScreen(values: HomeShelfPage(watchlist: entries, servers: LibrarySamples.servers), targets: [], play: { _, _ in },
                titlePage: { AnyView(TitleGalleryPage(item: $0)) },
                watchlistLists: AnyView(WatchlistLists(lists: lists,
                    destination: { AnyView(LibraryGalleryDestination(destination: .traktList($0), screen: "")) })),
                watchlistStatuses: requestsGallery ? LibrarySamples.watchlistStatuses : [:],
                requestSheet: requestsGallery ? { titles, _ in
                    AnyView(WatchlistGallerySheet(titles: titles, failed: screen == "watchlist-request-failed"))
                } : nil, selectingTitles: screen == "watchlist-request" || screen == "watchlist-request-failed")
                .environment(\.images, GalleryImages(backdrops: true, posters: true).source)
                .environment(\.openURL, OpenURLAction { _ in .discarded })
        case .traktList(let list):
            HomeShelfScreen(values: HomeShelfPage(listID: list.id, title: list.name, entries: LibrarySamples.traktEntries(list),
                servers: LibrarySamples.servers), targets: [], play: { _, _ in },
                titlePage: { AnyView(TitleGalleryPage(item: $0)) })
                .environment(\.images, GalleryImages(posters: true).source)
                .environment(\.openURL, OpenURLAction { _ in .discarded })
        case .playlist(let item):
            let values = LibraryPlaylistPresentation(playlist: item, entries: LibrarySamples.entries, servers: LibrarySamples.servers)
            let swiped = screen == "playlist" ? values.rows.first?.id : nil
            LibraryPlaylistScreen(values: values,
                targets: [TitlePageSamples.target], play: {}, playItem: { _, _ in }, open: { next = .item($0) }, retry: {},
                more: AnyView(LibraryPlaylistMenu(targets: [TitlePageSamples.target], playOn: { _ in })),
                trailingAction: { $0.id == swiped ? AnyView(playlistSwipe) : nil },
                rowOffset: { $0.id == swiped ? -86 : 0 })
                .environment(\.images, GalleryImages(posters: true).source)
        case .title(let item, _): TitleGalleryPage(item: item)
        case .downloads: DownloadsGalleryView(name: "downloads")
        case .genres: ExploreGalleryPage(name: screen, part: .genres)
        case .liveTV: LiveTVGalleryPage(screen: screen)
        case .libraries: LibrariesGalleryPage(screen: screen)
        case .discover: DiscoverGallery(name: "discover")
        case .requests: RequestGalleryView.requests(name: "requests")
        case .request(let title): RequestGalleryView.page(title, name: "request")
        }
    }
    private var playlistSwipe: some View {
        Label(ItemMenuRule.title(.removeFromPlaylist), systemImage: TouchItemMenu.symbol(.removeFromPlaylist))
            .labelStyle(.iconOnly).font(.title3).foregroundStyle(.white)
            .frame(width: 74).frame(maxHeight: .infinity).background(.red, in: .capsule)
            .padding(.vertical, -4).padding(.trailing, -12)
    }

    private func grid(_ kind: GridKind, filter: FavoriteFilter? = nil) -> some View {
        var selected = choice
        if screen == "movies-letters" { selected.sort = .title; selected.ascending = true }
        if let filter { selected.favoriteFilter = filter }
        let all = screen == "movies-letters" ? LibrarySamples.letterMovies : LibrarySamples.items(kind, folders: screen == "movies-folders")
        let genre = GridRules.hasGenre(kind) ? selected.genre : nil
        let items = GridRules.sorted(all, by: selected.sort, ascending: selected.ascending).filter {
            GridRules.isFolder($0) ? genre == nil : GridRules.keeps($0, kind: kind, filter: selected.filter, availableOn: selected.availableOn,
                favoriteFilter: selected.favoriteFilter, genre: genre)
        }
        let loading = ["person-loading", "library-loading"].contains(screen)
        // With no server in reach, only what is downloaded, until that is turned off.
        let offline = screen.hasPrefix("movies-offline"), servers = LibrarySamples.servers, here = Array(items.prefix(3))
        let onlyDownloaded = offline && screen != "movies-offline-all"
        let shown = loading || screen == "movies-offline-empty" ? [] : onlyDownloaded ? here : items
        let values = LibraryGridPresentation(kind: kind, choice: selected, items: shown, servers: servers,
            down: offline ? Set(servers.map(\.id)) : [], loaded: !loading,
            saved: offline ? Set(here.flatMap(\.copies).map { Download.id(serverID: $0.serverID, itemID: $0.item.id) }) : [],
            onlyDownloaded: onlyDownloaded)
        var person: PersonPresentation?
        if case .person(let face) = kind {
            person = PersonPresentation(person: face, full: loading ? nil : LibrarySamples.personDetails(face), loaded: !loading, servers: LibrarySamples.servers)
        }
        return LibraryGridScreen(values: values,
            targets: [TitlePageSamples.target], open: { nextZoom = LibraryGridScreen.opened($0, in: values); next = .item($0) },
            openFavorites: { nextZoom = nil; next = .favorites($0) }, play: { _, _ in },
            playCollection: {}, retry: {}, person: person, serverNames: offline ? servers.map(\.name) : [],
            downloadedOnly: offline ? .constant(onlyDownloaded) : nil,
            pressedPosterID: screen == "movies-pressed" ? values.posters.first?.id : nil)
            .overlay(alignment: .top) {
                if screen == "movies-sort" || screen == "movies-offline-menu" {
                    LibrarySortGallery(choice: values.choice, downloadedOnly: offline).padding(.top, 8)
                }
            }
            .environment(\.images, GalleryImages(backdrops: true, posters: true, stills: true).source)
    }
}

/// `libraries-away`: Home was answered by Bristol alone, and has Edinburgh's from before.
private struct LibrariesGalleryPage: View {
    let screen: String
    @State private var home = HomeModel(cache: HomeCache(file: FileManager.default.temporaryDirectory
        .appending(path: "libraries-gallery-\(UUID())/home.json")), fetch: { servers in
            servers.map { .init(serverID: $0.id, outcome: $0.id == "edinburgh" ? .unreachable : .home(.init())) }
        })

    var body: some View {
        let page = ServerLibrariesView(values: ServerLibraries(LibrarySamples.libraries,
            servers: Array(LibrarySamples.servers.prefix(screen == "libraries" ? 1 : 2))), retry: {})
        if screen == "libraries-away" {
            page.environment(home).task {
                await home.replaceServers(LibrarySamples.servers)
                await home.refresh()
            }
        } else {
            page
        }
    }
}

/// A title page's cast face, opened in a gallery: the person's page from the samples.
struct PersonGalleryPage: View {
    let person: MergedItem
    var body: some View { LibraryGalleryDestination(destination: .grid(.person(person)), screen: "person") }
}

/// `item-menu`: a Library poster held down, its menu drawn as the system lays it out: the preview, then each group of
/// `TouchItemMenu` (a movie part-watched and downloaded, Trakt signed in), separated, the destructive in red.
struct ItemMenuGallery: View {
    var item = LibrarySamples.movies[3].updatingUserData { $0.playbackPositionTicks = 30 * 60 * 10_000_000 }
    var place: TouchItemMenu.Place = .tile
    /// Its server is away, and its download waits for that behind another.
    var waiting = false

    private var groups: [ItemMenuGroup] {
        let download = waiting ? DownloadOffer.existing(.waiting(.unreachable), next: true) : .existing(.done)
        return TouchItemMenu.groups(for: item, place: place, facts: place == .tile
            ? TouchItemMenu.Facts(watchlisted: false, download: download, away: waiting) : .init(showsFavoriteButton: true))
    }
    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 12) {
                // The real tile's preview: the picture, title, facts and description.
                ItemMenuPreview(request: nil, item: item, title: item.title).environment(\.images, GalleryImages(posters: true).source).scaleEffect(0.7, anchor: .topLeading)
                    .frame(width: 168, height: 252, alignment: .topLeading)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                        if index > 0 { Rectangle().fill(.separator).frame(height: 8).opacity(0.5) }
                        let slot = group.kind == .play ? TouchItemMenu.playOnSlot(in: group.entries) : group.entries.count
                        // A tile's menu opens its page first, as the real one does.
                        if group.kind == .play && place == .tile { row("Open", symbol: TouchItemMenu.openSymbol) }
                        ForEach(Array(group.entries.enumerated()), id: \.offset) { index, entry in
                            if group.kind == .play && index == slot { row("Play On", symbol: "play.tv", chevron: true) }
                            row(TouchItemMenu.title(entry), symbol: TouchItemMenu.symbol(entry), chevron: entry == .addToPlaylist,
                                destructive: entry.isDestructive || entry == .stopDownload)
                        }
                        if group.kind == .play && slot == group.entries.count && slot > 0 {
                            row("Play On", symbol: "play.tv", chevron: true)
                        }
                        if group.kind == .play, TouchItemMenu.resumeCopy(for: item) != nil {
                            row("Remove from Continue Watching", symbol: "minus.circle")
                        }
                    }
                }
                .frame(width: 300).background(.regularMaterial, in: .rect(cornerRadius: 22))
            }
            .padding(.top, 70).padding(.horizontal, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .preferredColorScheme(.dark)
    }
    private func row(_ title: String, symbol: String, chevron: Bool = false, destructive: Bool = false) -> some View {
        HStack {
            Text(title)
            Spacer()
            if chevron { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary) }
            Image(systemName: symbol).frame(width: 24)
        }
        .foregroundStyle(destructive ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
        .padding(.horizontal, 16).frame(height: 44)
    }
}

struct LibrarySortGallery: View {
    let choice: GridChoice
    var downloadedOnly = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if downloadedOnly {
                HStack { row(GridSortChoices.downloadedTitle, checked: true); Spacer(); Image(systemName: "arrow.down.circle") }
                Divider().padding(.vertical, 8)
            }
            caption("Sort By")
            ForEach(SortField.allCases, id: \.self) { row($0.title, checked: $0 == choice.sort) }
            Divider().padding(.vertical, 8)
            // Each inline picker under its own title, as the live menu shows them.
            caption("Order")
            row("Ascending", checked: choice.ascending)
            row("Descending", checked: !choice.ascending)
            Divider().padding(.vertical, 8)
            caption("Filter")
            ForEach(GridRules.filters, id: \.0) { row($0.1, checked: $0.0 == choice.filter) }
            Divider().padding(.vertical, 8)
            submenu("Genre", choice.genre ?? "All Genres")
            submenu("Available On", "All Servers")
            Divider().padding(.vertical, 8)
            // Movies' and TV Shows' Show Folders, the menu's last section.
            HStack { Text("Show Folders"); Spacer(); Image(systemName: "folder") }.padding(.leading, 30).frame(minHeight: 44)
        }
        .font(.body).padding(16).frame(width: 250)
        .background(.regularMaterial, in: .rect(cornerRadius: 26)).shadow(radius: 16)
        .offset(y: -58)
    }
    private func caption(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).padding(.leading, 30).padding(.vertical, 12)
    }
    private func submenu(_ name: String, _ value: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                Text(value).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
        }.padding(.leading, 30).frame(minHeight: 52)
    }
    private func row(_ name: String, checked: Bool) -> some View {
        HStack(spacing: 12) { Image(systemName: "checkmark").opacity(checked ? 1 : 0).frame(width: 18); Text(name) }.frame(minHeight: 44)
    }
}

@MainActor enum LibrarySamples {
    static var servers: [SignedInServer] { TitlePageSamples.servers }
    /// For the sort menu's Genre.
    static let genres = ["Drama", "Science Fiction", "Comedy", "Adventure", "Documentary"]
    /// What Library pushes for a gallery.
    static func destination(_ name: String) -> LibraryDestination? {
        switch name {
        case "movies", "movies-letters", "movies-pressed", "movies-sort", "movies-genre", "movies-folders", "movies-no-titles", "movies-offline", "movies-offline-empty", "movies-offline-all", "movies-offline-menu",
            "library-loading": .grid(.movies)
        case "library-genres", "explore-loading", "explore-empty", "explore-unreachable": .genres
        case "pad-discover": .discover
        case "library-recently-added": .grid(.recentlyAdded)
        case "shows": .grid(.shows)
        case "collections": .grid(.collections)
        case "collection": .grid(.collection(collection))
        case "favorites": .grid(.favorites)
        case "playlists": .playlists
        case "watchlist", "watchlist-empty", "watchlist-library", "watchlist-request", "watchlist-request-failed",
            "trakt-lists": .watchlist
        case "trakt-list": .traktList(traktLists[0])
        case "playlist": .playlist(playlists[0])
        case "person", "person-loading": .grid(.person(person))
        case "libraries", "libraries-servers", "libraries-away": .libraries
        case let name where name.hasPrefix("live-tv"): .liveTV
        case "library-anime": .grid(.library(libraries[2]))
        case "library-mixed": .grid(.library(libraries[3]))
        case "library-home-videos": .grid(.library(libraries[4]))
        case "library-music-videos": .grid(.library(libraries[5]))
        case "library-empty-videos": .grid(.library(libraries[6]))
        default: nil
        }
    }
    /// Two servers', in their own orders. "Photos" has no video in it.
    static var libraries: [ItemCopy] {
        let bristol: [(String, CollectionKind?)] = [("Movies", .movies), ("TV Shows", .tvShows), ("Anime", .tvShows),
            ("Kids", nil), ("Home Videos", .homeVideos), ("Music Videos", .musicVideos), ("Photos", .homeVideos),
            ("Music", .music), ("Audiobooks", .books)]
        let edinburgh: [(String, CollectionKind?)] = [("Kids", .tvShows), ("Movies", .movies),
            ("Documentaries", .movies), ("Music", .music)]
        return [("bristol", bristol), ("edinburgh", edinburgh)].flatMap { server, libraries in
            libraries.map { name, kind in
                var item = BaseItem(id: "\(server)-\(name)", name: name, serverID: server, type: .collectionFolder)
                item.collectionType = kind
                return ItemCopy(serverID: server, item: item)
            }
        }
    }
    /// A home video library's folders and loose videos, few of which say their year.
    static var homeVideos: [MergedItem] {
        let folders = ["2023", "2024", "Weddings"].map {
            BaseItem(id: $0, name: $0, serverID: "bristol", type: .folder)
        }
        let clips = [("First Steps", 74, nil), ("Beach Day at Low Tide", 912, 2024), ("Ferry Ride", 35, nil),
            ("Grandparents’ Fiftieth Anniversary", 4_310, 2023), ("Snow in the Garden", 128, nil),
            ("Birthday", 641, 2025)].enumerated().map { index, clip in
            var item = BaseItem(id: "clip\(index)", name: clip.0, serverID: "bristol", type: .video)
            item.runTimeTicks = Int64(clip.1) * 10_000_000; item.productionYear = clip.2
            item.dateCreated = Date(timeIntervalSince1970: Double(1_000 - index))
            item.userData = UserData(playbackPositionTicks: index == 3 ? 1_800 * 10_000_000 : 0, played: index == 2)
            return item
        }
        return (folders + clips).map(merged)
    }
    static var musicVideos: [MergedItem] {
        [("Slow Harbour", ["Ines Varga"], 243),
            ("Paper Boats", ["The Cartographers", "Mira Sol and the Long Night Orchestra"], 198),
            ("Lantern", ["Kai Lund"], 312), ("Undertow", [], 221)].enumerated().map { index, clip in
            var item = BaseItem(id: "song\(index)", name: clip.0, serverID: "bristol", type: .musicVideo)
            item.artists = clip.1; item.runTimeTicks = Int64(clip.2) * 10_000_000; item.productionYear = 2021
            item.dateCreated = Date(timeIntervalSince1970: Double(1_000 - index))
            return merged(item)
        }
    }
    /// A cast member as a title's people list has them: a name and a face, the rest on their full item.
    static var person: MergedItem {
        merged(BaseItem(id: "actor0", name: "Ines Varga", serverID: "bristol", type: "Person"))
    }
    static func personDetails(_ face: MergedItem) -> BaseItem {
        var item = face.representative
        item.premiereDate = Date(timeIntervalSince1970: 296_438_400)
        item.productionLocations = ["Lisbon, Portugal"]
        item.overview = "Ines Varga began on the stage in Lisbon before her first film, a small drama about a lighthouse keeper's daughter, travelled further than anyone expected. She has since worked with directors on three continents, often in roles that ask her to say very little, and divides her year between the theatre and the screen."
        return item
    }
    static var movies: [MergedItem] {
        let names = ["The Long Voyage", "Low Tide", "Quiet Orbit", "The Paper Fleet", "Glass Coast", "North Light", "Second Harbour", "Signal Hill", "Salt Road", "Lantern Bay", "Small Hours", "Copper Sky"]
        let years = [2026, 2025, 2027, 2019, 2026, 2024, 2023, 2021, 2022, 2026, 2025, 2024]
        return names.enumerated().map { index, name in
            var item = BaseItem(id: "movie\(index)", name: name, serverID: "bristol", type: "Movie")
            item.productionYear = years[index]; item.runTimeTicks = (index == 0 ? 173 : index == 7 ? 108 : 112) * 600_000_000
            item.genres = [genres[index % genres.count]]
            item.dateCreated = Date(timeIntervalSince1970: Double(10_000 - index))
            item.userData = UserData(playbackPositionTicks: index == 1 ? 38 * 600_000_000 : 0, played: [3, 7].contains(index), isFavorite: [0, 4, 8].contains(index))
            return merged(item)
        }
    }
    static var letterMovies: [MergedItem] {
        let titles = ["An Atlas", "Beacon", "The Coast", "Distant Waters", "Eastbound", "Ferry", "Glasshouse", "Harbour",
            "Inlet", "Juniper", "Kestrel", "Lantern", "Mooring", "Northward", "Open Sea", "Paper Fleet", "Quiet Orbit",
            "River Road", "Signal Hill", "Tidewater", "Undertow", "Voyage", "Winter Rooms", "Yarrow"]
        return titles.enumerated().flatMap { index, title in
            (0..<4).map { number in
                var item = BaseItem(id: "letter-\(index)-\(number)", name: number == 0 ? title : "\(title) \(number + 1)",
                    serverID: "bristol", type: "Movie")
                item.productionYear = 2025 - number
                return merged(item)
            }
        }
    }
    static var shows: [MergedItem] {
        let names = ["Harbour Lights", "Field Notes", "The Cartographers", "Night Ferry", "Weather Station", "Tidewater", "Second Spring", "Pilot Light", "Kestrel"]
        let seasons = [4, 1, 2, 3, 1, 2, 5, 1, 2]
        return names.enumerated().map { index, name in
            var item = BaseItem(id: "show\(index)", name: name, serverID: "bristol", type: "Series")
            item.childCount = seasons[index]; item.productionYear = 2024; item.genres = [genres[(index + 1) % genres.count]]
            item.userData = UserData(isFavorite: [0, 2, 5].contains(index))
            item.dateCreated = Date(timeIntervalSince1970: Double(10_000 - index))
            return merged(item)
        }
    }
    static var collection: MergedItem {
        var item = BaseItem(id: "fleet", name: "The Fleet Collection", serverID: "bristol", type: "BoxSet")
        item.childCount = 3
        return merged(item)
    }
    static var collectionItems: [MergedItem] {
        ["The Paper Fleet", "The Paper Fleet: Landfall", "The Paper Fleet: Home Waters"].enumerated().map { index, name in
            var item = BaseItem(id: "fleet\(index)", name: name, serverID: "bristol", type: "Movie")
            item.productionYear = [2019, 2022, 2026][index]; item.runTimeTicks = [130, 137, 134][index] * 600_000_000
            item.userData = UserData(playbackPositionTicks: index == 1 ? 60 * 600_000_000 : 0, played: index == 0)
            return merged(item)
        }
    }
    static var playlists: [ItemCopy] {
        ["Rainy Sunday", "Friday Films", "Weekend"].enumerated().map { index, name in
            var item = BaseItem(id: "playlist\(index)", name: name, serverID: "bristol", type: "Playlist")
            item.childCount = 6
            return ItemCopy(serverID: "bristol", item: item)
        }
    }
    static let traktLists = [
        TraktList(name: "Friday Films", ids: .init(trakt: 101, slug: "friday-films"), itemCount: 6),
        TraktList(name: "Weekend Watch", ids: .init(trakt: 102, slug: "weekend-watch"), itemCount: 3),
        TraktList(name: "Coastal Stories", ids: .init(trakt: 103, slug: "coastal-stories"), itemCount: 0),
    ]

    static func traktEntries(_ list: TraktList) -> [WatchlistEntry] {
        let owned: [MergedItem] = switch list.id {
        case 101: Array(movies.prefix(4)) + Array(shows.prefix(1))
        case 102: Array(shows.prefix(3))
        default: []
        }
        var entries = owned.enumerated().map { index, item in
            WatchlistEntry(title: TraktTitle(kind: item.representative.type == .movie ? .movie : .show,
                title: item.title, year: item.year, ids: .init(trakt: index + 1)), owned: item)
        }
        if list.id == 101 {
            entries.append(WatchlistEntry(title: TraktTitle(kind: .movie, title: "The Last Ferry", year: 2024,
                ids: .init(trakt: 8, slug: "the-last-ferry"))))
        }
        return entries
    }

    static var watchlistEntries: [WatchlistEntry] {
        Array(traktEntries(traktLists[0]).prefix(2)) + [
            WatchlistEntry(title: TraktTitle(kind: .movie, title: "The Last Ferry", year: 2026, ids: .init(trakt: 8, tmdb: 8))),
            WatchlistEntry(title: TraktTitle(kind: .show, title: "Stillwater", year: 2027, ids: .init(trakt: 9, tmdb: 9))),
            WatchlistEntry(title: TraktTitle(kind: .movie, title: "A Map of the Night", year: 2026, ids: .init(trakt: 10, tmdb: 10))),
            WatchlistEntry(title: TraktTitle(kind: .movie, title: "Glass Harbour", year: 2027, ids: .init(trakt: 11, tmdb: 11))),
        ]
    }

    static let watchlistStatuses: [String: SeerrStatus] = ["movie/8": .requested]

    static var watchlistRequestOptions: [SeerrMediaType: SeerrRequestOptions] {
        let profiles = [SeerrProfile(id: 1, name: "HD-1080p"), SeerrProfile(id: 2, name: "HD-720p")]
        let bristol = SeerrQualityServer(serverID: 1, profileID: 1, profiles: profiles, name: "Radarr Bristol")
        let edinburgh = SeerrQualityServer(serverID: 2, profileID: 1, profiles: profiles, name: "Radarr Edinburgh")
        let shows = SeerrQualityServer(serverID: 3, profileID: 1, profiles: profiles, name: "Sonarr")
        return [.movie: SeerrRequestOptions(hd: bristol, uhd: nil, choosesProfile: true, additionalHD: [edinburgh]),
            .tv: SeerrRequestOptions(hd: shows, uhd: nil, choosesProfile: true)]
    }

    static var entries: [PlaylistEntry] {
        let rows = [movies[0], TitlePageSamples.episodes.first { $0.representative.parentIndexNumber == 4 && $0.representative.indexNumber == 7 }!, episode("Field Notes", season: 1, number: 5, title: "The Survey", minutes: 32), movies[7], episode("Tidewater", season: 2, number: 1, title: "Slack Water", minutes: 44), movies[10]]
        return rows.enumerated().map { PlaylistEntry(id: "entry\($0.offset)", item: $0.element) }
    }
    static var home: HomeSnapshot {
        var orbit = movies[2].representative; orbit.userData = UserData(played: true)
        var coast = movies[4].representative; coast.userData = UserData(playbackPositionTicks: 32 * 600_000_000)
        return HomeSnapshot(hero: [], continueWatching: [], nextUp: [], recentMovies: [merged(orbit), merged(coast), movies[5], movies[9]],
            recentShows: [shows[1], shows[3]], savedAt: Date(timeIntervalSince1970: 0))
    }
    static func items(_ kind: GridKind, folders: Bool) -> [MergedItem] {
        switch kind {
        case .movies:
            if folders {
                let rows = ["4K", "Documentaries", "Kids", "World Cinema"].enumerated().map { index, name in
                    var item = BaseItem(id: "folder\(index)", name: name, serverID: "bristol", type: "Folder")
                    item.recursiveItemCount = [38, 112, 64, 207][index]
                    return merged(item)
                }
                return rows + Array(movies.dropFirst(2))
            }
            return movies
        case .shows: return shows
        case .collections: return [collection]
        case .collection: return collectionItems
        case .favorites: return (movies + shows).filter(\.isFavorite)
        case .recentlyAdded: return home.recentMovies + home.recentShows
        case .folder, .folders: return Array(movies.dropFirst(2))
        case .person: return [movies[0], shows[1], movies[3], movies[7], shows[4], movies[10]]
        // Explore's genre tiles and decade shelves.
        case .genre(let name): return (movies + shows).filter { $0.representative.genres?.contains(name) == true }
        case .decade(let start): return movies.filter { ($0.year ?? 0) / 10 * 10 == start }
        case .library(let library):
            return switch library.item.name {
            case "Photos": []
            case "Home Videos": homeVideos
            case "Music Videos": musicVideos
            case "Kids": [shows[2], movies[1], homeVideos[4], movies[9], shows[7], movies[2]]
            default: shows
            }
        }
    }
    private static func merged(_ item: BaseItem) -> MergedItem { MergedItem(id: "\(item.serverID)/\(item.id)", copies: [ItemCopy(serverID: item.serverID, item: item)]) }
    private static func episode(_ show: String, season: Int, number: Int, title: String, minutes: Int64) -> MergedItem {
        var item = BaseItem(id: show, name: title, serverID: "bristol", type: "Episode")
        item.seriesName = show; item.seriesID = show; item.parentIndexNumber = season; item.indexNumber = number; item.runTimeTicks = minutes * 600_000_000
        return merged(item)
    }
}

struct LibraryFixtureArt: View {
    let title: String
    /// A check or a dot sits at the top right: the title wraps short of it rather than running under it.
    var badged = false
    /// Small pictures (a search result's) are colour alone.
    var showsTitle = true
    private var color: Color {
        let colors: [Color] = [Color(red: 0.18, green: 0.32, blue: 0.36), Color(red: 0.18, green: 0.26, blue: 0.40),
            Color(red: 0.35, green: 0.23, blue: 0.19), Color(red: 0.25, green: 0.24, blue: 0.29),
            Color(red: 0.22, green: 0.22, blue: 0.34), Color(red: 0.25, green: 0.30, blue: 0.21)]
        return colors[title.utf8.reduce(0) { ($0 + Int($1)) % colors.count }]
    }
    var body: some View {
        color.overlay(alignment: .topLeading) {
            if showsTitle {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.white).padding(10).padding(.trailing, badged ? 22 : 0)
            }
        }
    }
}


private struct WatchlistGallerySheet: View {
    let titles: [TraktTitle]
    let failed: Bool
    @State private var destinations: [SeerrMediaType: WatchlistRequests.Destination] = [:]

    var body: some View {
        let statuses = LibrarySamples.watchlistStatuses
        let available = titles.filter { title in
            guard let title = title.seerrTitle, title.tmdbID > 0 else { return false }
            return WatchlistRequests.statusLabel(statuses[title.id]) == nil
        }
        WatchlistRequestSheet(titles: titles, statuses: statuses, options: LibrarySamples.watchlistRequestOptions,
            getDestination: { destinations[$0] ?? .automatic }, setDestination: { destinations[$0] = $1 },
            chosen: Set(available.prefix(2).map(\.id)),
            problem: failed ? WatchlistRequestSheet.failureLine(count: 2, errors: [.quotaReached]) : nil)
            .environment(\.images, GalleryImages(backdrops: true).source)
    }
}

#endif
#endif
