#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI
import UIKit

struct RemoteLibraryView: View {
    @Environment(TouchDownloads.self) private var downloads
    @Environment(TouchBrowsePreferences.self) private var preferences
    @Environment(HomeModel.self) private var home
    @Environment(SeerrModel.self) private var seerr
    @Environment(TraktModel.self) private var trakt
    @Environment(LibraryBrowseModel.self) private var library
    @Environment(RemoteModel.self) private var remote
    @Environment(\.playNotices) private var playNotices
    @State private var next: ZoomPush<LibraryDestination>?
    @State private var explorePage: ExplorePage?
    var body: some View {
        let explore = library.explore
        let hasShelves = !home.isOffline && (!explore.becauseYouWatched.isEmpty || !explore.decades.isEmpty)
        PhoneLibraryView(values: LibraryPresentation(snapshot: home.projectedSnapshot, servers: library.servers, down: home.failingIDs,
            visibility: preferences.visibility, hideWatched: preferences.values.hideWatchedRecentlyAdded, saved: downloads.savedIDs,
            onlyDownloaded: home.isOffline),
            link: { AnyView(LibraryDestinationView(destination: .link($0))) }, openItem: { next = .init(page: .item($0), zoom: $1) }, targets: remote.devices.map(\.target),
            play: { playNotices.play($0, on: $1, remote: remote) },
            openRecent: { next = .init(page: .grid(.recentlyAdded)) },
            hasSeerr: seerr.hasSeerr == true, hasTrakt: trakt.signedIn,
            hasLibraries: home.serverLibraries(visibility: preferences.visibility).isOffered,
            hasLiveTV: !home.liveTVServers.isEmpty,
            order: Binding(get: { preferences.sidebarOrder }, set: preferences.setSidebarOrder),
            hidden: Binding(get: { preferences.hiddenSidebarRows }, set: preferences.setHiddenSidebarRows),
            shelves: hasShelves ? AnyView(RemoteExploreView(part: .shelves, openPage: { explorePage = $0 })) : nil,
            recentUnavailable: home.isOffline
        )
        .pageRefreshable { await RemoteExploreView.load(library: library, home: home, force: true) }
        .navigationDestination(item: $explorePage) { RemoteExploreView.destination($0) }
        .navigationDestination(item: $next) { LibraryDestinationView(destination: $0.page, zoom: $0.zoom) }
        .task { _ = await seerr.client() }
        .task(id: library.revision) { await RemoteExploreView.load(library: library, home: home) }
        .onChange(of: home.failingIDs) { old, _ in
            guard home.isBack(after: old, among: library.servers) else { return }
            Task { await RemoteExploreView.load(library: library, home: home) }
        }
    }
}

struct LibraryDestinationView: View {
    let destination: LibraryDestination
    /// The tile it grows out of, if one opened it.
    var zoom: String? = nil
    /// The server whose own library it was opened from: what plays there plays from that one.
    var server: String? = nil
    @Environment(LibraryBrowseModel.self) private var library
    var body: some View {
        Group {
            switch destination {
            case .grid(.recentlyAdded): RemoteRecentlyAdded()
            case .grid(let kind): RemoteLibraryGrid(model: library.grid(kind), server: kind.libraryServer ?? server)
            case .favorites(let filter): RemoteLibraryGrid(model: library.favoriteGrid(filter))
            case .playlists: RemotePlaylistsView()
            case .watchlist: RemoteWatchlist()
            case .traktList(let list): LibraryTraktList(list: list)
            case .playlist(let item): RemoteLibraryPlaylist(model: library.playlist(item))
            case .title(let item, let from): RemoteTitlePage(item: item, from: from, server: server)
            case .genres: RemoteExploreView(part: .genres)
            case .liveTV: RemoteLiveTVView()
            case .libraries: RemoteLibrariesView()
            case .downloads: RemoteDownloadsView()
            case .discover: RemoteDiscover()
            case .requests: RemoteRequestsView()
            case .request(let title): SeerrTitleDestination(title: title)
            }
        }
        .zoomDestination(zoom)
    }
}

private struct RemoteRecentlyAdded: View {
    @Environment(TouchDownloads.self) private var downloads
    @Environment(TouchBrowsePreferences.self) private var preferences
    @Environment(HomeModel.self) private var home
    @Environment(LibraryBrowseModel.self) private var library
    @Environment(RemoteModel.self) private var remote
    @Environment(\.playNotices) private var playNotices
    /// What `HomeModel.onlyDownloaded` said last, or the menu's Downloaded Only.
    @State private var held: Bool?
    /// Turned off in the menu: a pull with no server in reach leaves it off.
    @State private var showsAll = false

    var body: some View {
        let servers = library.servers
        let down = home.failingIDs
        let onlyDownloaded = home.onlyDownloaded(held)
        let values = LibraryPresentation(snapshot: home.projectedSnapshot, servers: servers, down: down,
            visibility: preferences.visibility, hideWatched: preferences.values.hideWatchedRecentlyAdded, saved: downloads.savedIDs,
            onlyDownloaded: onlyDownloaded == true)
        RecentlyAddedScreen(recent: values.recent, servers: servers, down: down, targets: remote.devices.map(\.target),
            play: { playNotices.play($0, on: $1, remote: remote) }, saved: downloads.savedIDs, onlyDownloaded: onlyDownloaded == true,
            downloadedOnly: home.isOffline ? Binding(get: { onlyDownloaded == true }, set: { (held, showsAll) = ($0, !$0) }) : nil,
            serverNames: home.serverNames,
            retry: {
                if home.failingIDs.isEmpty { await home.refresh() } else { await home.askAway() }
                if home.isOffline, !showsAll { held = true }
            },
            destination: { AnyView(LibraryDestinationView(destination: $0, zoom: $1)) })
            .onChange(of: onlyDownloaded, initial: true) { held = $1 }
    }
}

/// A Seerr title (Discover, Search, Requests): the library's own page when Seerr says it's there and a server has it,
/// else the Request page, as the Mac's `openSeerr`.
private struct SeerrTitleDestination: View {
    let title: SeerrTitle
    @Environment(HomeModel.self) private var home
    @Environment(SeerrModel.self) private var seerr
    @Environment(LibraryBrowseModel.self) private var library
    @State private var lookup: MergedItem??

    var body: some View {
        if !SeerrInLibrary.looks(title) {
            RemoteRequestPage(title: title)
        } else if let lookup {
            if let item = lookup {
                RemoteTitlePage(item: item, partialShow: title.isPartiallyAvailable ? title : nil)
            } else { RemoteRequestPage(title: title) }
        } else if let item = SeerrInLibrary.shared.remembered(title, servers: home.servers) {
            RemoteTitlePage(item: item, partialShow: title.isPartiallyAvailable ? title : nil)
        } else {
            // Looking on the servers: a loading page, not the Request page it may not be.
            LoadingIndicator().frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(LibraryDestinationToolbar())
                .task {
                    var candidate = title
                    if title.isPartiallyAvailable, title.jellyfinItemIDs == nil,
                        let full = try? await seerr.client()?.title(.tv, tmdbID: title.tmdbID) { candidate = full }
                    let found = await SeerrInLibrary.shared.item(for: candidate, servers: home.servers,
                        down: home.failingIDs, held: library.heldForSearch(home: home.spotlightSnapshot) ?? [])
                    if !Task.isCancelled { lookup = .some(found) }
                }
        }
    }
}

private struct RemoteLibraryGrid: View {
    @Environment(TouchDownloads.self) private var downloads
    @Bindable var model: LibraryGridModel
    /// The server whose own library it is, or was opened from.
    var server: String? = nil
    @Environment(TouchBrowsePreferences.self) private var preferences
    @Environment(HomeModel.self) private var home
    @Environment(LibraryBrowseModel.self) private var library
    @Environment(RemoteModel.self) private var remote
    @Environment(\.playNotices) private var playNotices
    @State private var next: ZoomPush<LibraryDestination>?
    /// A person's full item (a face carries only the name and the picture), and whether it was asked for.
    @State private var person: BaseItem?
    @State private var personAsked = false
    /// What `HomeModel.onlyDownloaded` said last, or the menu's Downloaded Only.
    @State private var held: Bool?
    /// Turned off in the menu: a pull with no server in reach leaves it off.
    @State private var showsAll = false
    @Environment(\.inFront) private var inFront
    var body: some View {
        let onlyDownloaded = home.onlyDownloaded(held, bare: model.isBare)
        let items = model.projectedItems(
            home.projectWatched, adding: home.titles.newFavorites,
            downloaded: onlyDownloaded == true ? downloads.titles : nil, visibility: preferences.visibility)
        // A library was just hidden: until what it holds is known its server shows nothing, which is no empty library.
        let listing =
            items.isEmpty
            && library.servers.contains {
                !home.failingIDs.contains($0.id) && !preferences.visibility.canShowTitles(of: $0.id)
            }
        let values = LibraryGridPresentation(
            kind: model.kind, choice: model.choice, items: items, servers: library.servers,
            down: home.failingIDs, loaded: model.loaded && !listing, failed: model.failed, partial: model.partial,
            saved: downloads.savedIDs, onlyDownloaded: onlyDownloaded == true,
            hidden: items.isEmpty && !model.partial && preferences.visibility.hidesAll(model.all))
        let downloadedOnly = home.isOffline && !model.isBare
            ? Binding(get: { onlyDownloaded == true }, set: { (held, showsAll) = ($0, !$0) }) : nil
        return LibraryGridScreen(values: values, targets: remote.devices.map(\.target),
            open: { next = .init(page: .item($0), zoom: LibraryGridScreen.opened($0, in: values)) },
            openFavorites: { next = .init(page: .favorites($0)) }, play: { item, target in send(item, target: target) }, playCollection: playCollection,
            retry: { await home.askAway(); if home.isOffline, !showsAll { held = true }; await load(force: true) }, person: personValues, serverNames: home.serverNames,
            downloadedOnly: downloadedOnly)
            .environment(\.playFrom, server)
            .modifier(LibraryDestinationToolbar(sort: model.kind, choice: model.choice, genres: GridRules.hasGenre(model.kind) ? GridRules.genres(preferences.visibility.items(model.all)) : [],
                fixedFavorites: model.fixedFavoriteFilter != nil, sortEnabled: personValues == nil || values.loaded, select: { model.choice = $0 },
                folders: model.showsFolders == nil ? nil : Binding(get: { model.showsFolders ?? false }, set: { model.showsFolders = $0 }),
                downloadedOnly: downloadedOnly))
            .navigationDestination(item: $next) { LibraryDestinationView(destination: $0.page, zoom: $0.zoom, server: server) }
            .onChange(of: onlyDownloaded, initial: true) { held = $1 }
            .task(id: model.query) { await load() }
            .task(id: [library.revision, library.plays]) { await load() }
            // Left open while Kinofin was away, its list may have grown old. After the check, which asks twice: a
            // question lost as the network woke left the list as it was, with the line that some servers didn't answer.
            .onChange(of: inFront) { _, now in
                if now { Task { await home.health.check(); await load() } }
            }
            // A server answers again: its titles, which were missing, or its list in place of what is downloaded.
            .onChange(of: home.failingIDs) { old, _ in
                if home.isBack(after: old, among: library.servers) { Task { await load() } }
            }
            .task { await loadPerson() }
    }
    private var personValues: PersonPresentation? {
        guard case .person(let face) = model.kind else { return nil }
        return PersonPresentation(person: face, full: person, loaded: personAsked, servers: library.servers)
    }
    private func loadPerson() async {
        guard case .person(let face) = model.kind, person == nil else { return }
        // Any server's will do: they tell the same life.
        person = await PageBuilder.details(
            face, servers: library.servers, skipping: home.failingIDs, until: { _ in true }
        ).first?.item
        personAsked = true
    }
    private func load(force: Bool = false) async {
        await model.load(servers: library.servers, failing: home.failingIDs, force: force)
        // One that didn't answer is there after all, before the others' lists were in: once more, not for ever. Not for a
        // page that Switch User closed meanwhile.
        guard await home.findOut(model.missed), !Task.isCancelled else { return }
        await model.load(servers: library.servers, failing: home.failingIDs, force: true)
    }
    private func send(_ item: MergedItem, target: RemoteTarget? = nil) {
        playNotices.play(item, on: target, remote: remote, playFrom: server)
    }
    private func playCollection() {
        guard case .collection(let item) = model.kind else { return }
        send(item)
    }
}

private struct RemoteLibrariesView: View {
    @Environment(TouchBrowsePreferences.self) private var preferences
    @Environment(HomeModel.self) private var home

    var body: some View {
        ServerLibrariesView(values: home.serverLibraries(visibility: preferences.visibility), retry: refresh)
            .pageRefreshable { await refresh() }
            .modifier(LibraryDestinationToolbar())
            .task { await home.refresh(unlessFresh: true) }
    }

    private func refresh() async { if home.failingIDs.isEmpty { await home.refresh() } else { await home.askAway() } }
}

private struct RemotePlaylistsView: View {
    @Environment(TouchBrowsePreferences.self) private var preferences
    @Environment(HomeModel.self) private var home
    @Environment(LibraryBrowseModel.self) private var library
    @Environment(RemoteModel.self) private var remote
    @Environment(\.playNotices) private var playNotices
    var body: some View {
        let playlists = library.playlists.filter(preferences.visibility.shows)
        LibraryPlaylistsView(rows: playlists.map { LibraryPlaylistRow($0, among: playlists, servers: library.servers) },
            loaded: library.playlistsLoaded, failed: library.playlistsFailed,
            destination: { AnyView(LibraryDestinationView(destination: .playlist($0))) },
            play: { playNotices.play(MergedItem($0), remote: remote) }, retry: { await home.askAway(); await library.loadPlaylists(failing: home.failingIDs) }, serverNames: home.serverNames)
            .pageRefreshable { await home.askAway(); await library.loadPlaylists(failing: home.failingIDs) }
            .modifier(LibraryDestinationToolbar())
            .task(id: library.revision) { await library.loadPlaylists(failing: home.failingIDs) }
            .onChange(of: home.failingIDs) { old, new in
                guard home.isBack(after: old, among: library.servers) else { return }
                Task { await library.loadPlaylists(failing: new) }
            }
    }
}

private struct RemoteLibraryPlaylist: View {
    @Bindable var model: LibraryPlaylistModel
    @Environment(LibraryBrowseModel.self) private var library
    @Environment(TouchBrowsePreferences.self) private var preferences
    @Environment(HomeModel.self) private var home
    @Environment(RemoteModel.self) private var remote
    @Environment(\.playNotices) private var playNotices
    @Environment(\.dismiss) private var dismiss
    @State private var next: LibraryDestination?
    var body: some View {
        LibraryPlaylistScreen(values: LibraryPlaylistPresentation(playlist: model.playlist, entries: model.entries.compactMap { entry in
            preferences.visibility.item(entry.item).map { PlaylistEntry(id: entry.id, item: home.projectWatched($0)) }
        }, servers: library.servers, loaded: model.loaded, failed: model.failed, episodeArtwork: preferences.values.episodeArtwork), targets: remote.devices.map(\.target),
            play: play, playItem: { item, target in send(item, target: target) }, open: { next = .item($0) }, retry: { await home.askAway(); await load() },
            remove: { await model.remove($0, servers: library.servers) }, serverNames: home.serverNames, server: model.playlist.serverID,
            // Always a menu: Rename… and Delete Playlist are in it even with nothing to Play On.
            more: AnyView(LibraryPlaylistMenu(targets: targets,
                playOn: { send(MergedItem(model.playlist), target: $0) }, name: model.playlist.item.name,
                rename: { await library.rename(model.playlist, to: $0, failing: home.failingIDs) },
                delete: {
                    let deleted = await library.delete(model.playlist, failing: home.failingIDs)
                    // From here: the menu sits in a row of the list, which has nothing to go back from.
                    if deleted { dismiss() }
                    return deleted
                })))
            .navigationDestination(item: $next) { LibraryDestinationView(destination: $0) }
            .task(id: library.revision) { await load() }
            .onChange(of: home.failingIDs) { old, _ in
                let its = library.servers.filter { $0.id == model.playlist.serverID }
                if home.isBack(after: old, among: its) { Task { await load() } }
            }
    }
    private var targets: [RemoteTarget] { remote.devices.map(\.target) }
    private func play() { send(MergedItem(model.playlist)) }
    private func load() async {
        await model.load(servers: library.servers)
    }
    private func send(_ item: MergedItem, target: RemoteTarget? = nil) {
        playNotices.play(item, on: target, remote: remote)
    }
}

struct LibraryDestinationToolbar: ViewModifier {
    var sort: GridKind? = nil
    var choice = GridChoice()
    var genres: [String] = []
    var fixedFavorites = false
    var sortEnabled = true
    var select: @MainActor (GridChoice) -> Void = { _ in }
    var folders: Binding<Bool>? = nil
    var downloadedOnly: Binding<Bool>? = nil
    @Environment(LibraryBrowseModel.self) private var library
    func body(content: Content) -> some View {
        content.toolbar {
            if let sort {
                ToolbarItem(placement: .topBarTrailing) {
                    LibrarySortMenu(kind: sort, choice: choice, servers: library.servers, genres: genres, folders: folders,
                        downloadedOnly: downloadedOnly, fixedFavorites: fixedFavorites, select: select)
                        .disabled(!sortEnabled)
                }
            }
        }
    }
}
#endif
