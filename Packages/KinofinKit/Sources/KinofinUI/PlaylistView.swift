import KinofinKit
import KinofinModels
import Observation
import SwiftUI

/// A playlist's page on the Mac, over the shared `LibraryPlaylistModel`.
extension LibraryModel {
    /// Its titles in its own order, read through `titles`: one marked watched or favourite shows it at once.
    func entries(of page: LibraryPlaylistModel) -> [PlaylistEntry] {
        page.entries.compactMap { entry in
            visibility.item(entry.item).map { PlaylistEntry(id: entry.id, item: titles.project($0)) }
        }
    }

    /// The first title not yet watched, the rest queued after it as Up Next; shuffled, in another order each time.
    func playPlaylist(_ key: String, shuffled: Bool = false) async {
        guard let page = playlist(key) else { return }
        // Somebody else may be using the Mac by the time its titles are in: they didn't ask for it.
        let person = currentPerson
        if !page.loaded { await page.load(servers: detailServers) }
        guard person == currentPerson else { return }
        let entries = entries(of: page).map(\.item)
        let order = shuffled ? entries.shuffled() : entries
        guard let set = shuffled ? order.first.map({ ($0, Array(order.dropFirst())) }) : PageRules.playThrough(order, collection: false) else {
            if page.failed { playlistFailed("Couldn’t Play \(page.playlist.item.name)", server: page.playlist.serverID) }
            return
        }
        await play(set.0, queue: set.1)
    }

    /// Gone from the page at once; back if the server says no.
    func remove(_ entry: PlaylistEntry, from page: LibraryPlaylistModel) async {
        let person = currentPerson
        guard await !page.remove(entry, servers: detailServers), person == currentPerson else { return }
        playlistFailed("Couldn’t Remove \(entry.item.title)", detail: PagePresentation.playlistRefusedMessage)
    }
}

/// A playlist's menu: in the sidebar, on the Playlists page, behind its page's ⋯ (`omitsPlay`: the buttons beside it do
/// that) and in the menu bar while its page is open.
struct PlaylistMenu: View {
    let playlist: ItemCopy
    var omitsPlay = false
    @Environment(LibraryModel.self) private var library

    var body: some View {
        let key = LibraryModel.key(playlist)
        if !omitsPlay {
            Group {
                Button(ItemMenuRule.title(.play)) { Task { await library.playPlaylist(key) } }
                    .keyboardShortcut(ItemMenu.shortcut(.play))
                Button(ItemMenuRule.title(.shuffle)) { Task { await library.playPlaylist(key, shuffled: true) } }
            }
            .disabled(playlist.item.childCount == 0)
            Divider()
        }
        Button("Rename…") { library.renamingPlaylist = playlist }
        Divider()
        Button("Delete Playlist…", role: .destructive) { library.askToDelete(playlist) }
    }
}

/// A playlist's page: its name and count, Play, Shuffle and its menu, then its titles as stills, as Continue Watching draws them.
struct PlaylistView: View {
    let model: LibraryPlaylistModel
    @Environment(LibraryModel.self) private var library
    @AppStorage(Preferences.Key.hideSpoilers.rawValue) private var hideSpoilers = Preferences.Default.hideSpoilers
    private var key: String { LibraryModel.key(model.playlist) }

    var body: some View {
        let values = LibraryPlaylistPresentation(playlist: model.playlist, entries: library.entries(of: model),
            servers: [], loaded: model.loaded, failed: model.failed)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header(values)
                HStack(spacing: 12) {
                    Group {
                        PendingButton { await library.playPlaylist(key) } label: { PlayLabel(title: "Play", pending: $0) }
                            .buttonStyle(SolidCapsuleStyle())
                            .keyboardShortcut(.defaultAction)
                        PendingButton { await library.playPlaylist(key, shuffled: true) } label: { pending in
                            Label { Text("Shuffle") } icon: { PendingIcon(systemName: "shuffle", pending: pending) }
                        }
                        .buttonStyle(QuietCapsuleStyle())
                    }
                    .disabled(values.rows.isEmpty)
                    Menu { PlaylistMenu(playlist: model.playlist, omitsPlay: true) } label: { Image(systemName: "ellipsis") }
                        .menuIndicator(.hidden)
                        .menuStyle(.button)
                        .buttonStyle(QuietCapsuleStyle(circle: true))
                        .help("More")
                        .accessibilityLabel("More")
                }
                .padding(.bottom, 8)
                stills(values)
            }
            .padding(.horizontal, 40)
            .padding(.top, 4)
            .padding(.bottom, 40)
            .pageScrolling()
        }
        .background(Palette.window)
        .task(id: ObjectIdentifier(model)) { await model.load(servers: library.detailServers) }
        .onChange(of: library.homeModel.failingIDs) { old, _ in
            guard library.isBack(after: old, on: model.playlist.serverID) else { return }
            Task { await model.load(servers: library.detailServers) }
        }
        .focusedSceneValue(\.title, TitleFocus(item: MergedItem(model.playlist), copies: [], library: library))
    }

    private func header(_ values: LibraryPlaylistPresentation) -> some View {
        (Text(library.playlistTitle(model.playlist))
            + Text(values.summary.isEmpty ? "" : "  \(values.summary)").font(.system(size: 16)).foregroundStyle(.secondary))
            .font(.system(size: 26, weight: .bold))
            .monospacedDigit()
            .contentTransition(.numericText())
            .accessibilityAddTraits(.isHeader)
            .frame(height: 52, alignment: .leading)
            .animation(Motion.easeOut(0.2), value: values.rows.count)
    }

    @ViewBuilder private func stills(_ values: LibraryPlaylistPresentation) -> some View {
        if values.failed {
            ServersUnreachable(server: model.playlist.serverID) { await model.load(servers: library.detailServers) }
                .centeredInPage(taken: 4 + 52 + 16 + 44 + 40)
        } else if values.loaded, values.rows.isEmpty {
            ContentUnavailableView(
                "Nothing in This Playlist", systemImage: "list.and.film",
                description: Text(EmptyStateWords.playlist))
                .centeredInPage(taken: 4 + 52 + 16 + 44 + 40)
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 280, maximum: 280), spacing: 20, alignment: .top)], alignment: .leading, spacing: 24) {
                if values.rows.isEmpty {
                    ForEach(0..<8, id: \.self) { _ in StillTile(item: Shelf<EmptyView>.placeholder) }
                        .redacted(reason: .placeholder)
                } else {
                    let hidden = values.spoilerRows(on: hideSpoilers, known: library.home?.continueWatching ?? [])
                    ForEach(values.rows) { row in
                        let entry = row.entry
                        Button { library.open(entry.item) } label: {
                            StillTile(item: entry.item, hidden: hidden.contains(row.id),
                                words: entry.item.representative.type == .episode ? (row.title, row.detail) : nil)
                        }
                        .buttonStyle(.plain)
                        .fetchedWhenPointedAt(entry.item)
                        .itemMenu(entry.item)
                        .environment(\.playlistEntry, PlaylistEntryAction { await library.remove(entry, from: model) })
                    }
                }
            }
        }
    }
}

/// The second button beside the solid one, on the page's own background rather than over artwork: a quiet fill, no
/// glass: glass only goes over media.
struct QuietCapsuleStyle: ButtonStyle {
    var circle = false

    func makeBody(configuration: Configuration) -> some View {
        Hover { hovering in
            configuration.label
                .font(.system(size: 14, weight: .semibold))
                .padding(.horizontal, circle ? 0 : 20)
                .frame(width: circle ? 36 : nil, height: 36)
                .background(hovering ? Palette.fillStrong : Palette.fill, in: .capsule)
                .contentShape(.capsule)
        }
    }
}

/// The Library's Playlists row opens the same server playlists that also have sidebar shortcuts.
struct PlaylistsView: View {
    @Environment(LibraryModel.self) private var library

    var body: some View {
        List {
            ForEach(library.playlists, id: \.self) { playlist in
                let key = LibraryModel.key(playlist)
                NavigationLink(value: LibraryModel.Route.playlist(key)) {
                    Label(library.playlistTitle(playlist), systemImage: "list.and.film")
                }
                .contextMenu { PlaylistMenu(playlist: playlist) }
            }
            .listRowInsets(.horizontal, ListPage.inset)
        }
        .modifier(ListPage())
        // Over the list and not a row in it: in the middle of the page, as every page's one message is.
        .overlay {
            if library.playlists.isEmpty {
                if library.playlistsFailed {
                    ServersUnreachable { await library.loadPlaylists() }
                } else if library.playlistsLoaded {
                    ContentUnavailableView("No Playlists", systemImage: "list.and.film", description: Text(EmptyStateWords.playlists))
                } else {
                    ProgressView()
                }
            }
        }
        .safeAreaInset(edge: .top) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Playlists").font(.system(size: 26, weight: .bold)).accessibilityAddTraits(.isHeader)
                if !library.playlists.isEmpty { ServersAwayLine() }
            }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 40).padding(.vertical, 8)
        }
        .task { await library.loadPlaylists() }
    }
}
