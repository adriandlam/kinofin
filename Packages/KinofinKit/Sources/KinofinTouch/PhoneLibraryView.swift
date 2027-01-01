#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

/// Library's lists as plain rows, each pushing its page, followed by its Recently Added shelf.
struct PhoneLibraryView: View {
    let values: LibraryPresentation
    let link: @MainActor (LibraryLink.Kind) -> AnyView
    /// A poster opened, and the id its page grows out of (nil from its menu's Go to Show).
    let openItem: @MainActor (MergedItem, String?) -> Void
    let targets: [RemoteTarget]
    let play: @MainActor (MergedItem, RemoteTarget?) -> Void
    let openRecent: @MainActor () -> Void
    var hasSeerr = false
    var hasTrakt = false
    var hasLibraries = false
    var hasLiveTV = false
    @Binding var order: [String]
    @Binding var hidden: Set<String>
    var shelves: AnyView? = nil
    /// Home has nothing and can't get it (every server down or signed out): no shelf waiting on it.
    var recentUnavailable = false
    @Environment(\.horizontalSizeClass) private var width
    @AppStorage(Preferences.Key.posterSize.rawValue) private var posterSize = Preferences.Default.posterSize
    @AppStorage(Preferences.Key.showTitles.rawValue) private var showTitles = Preferences.Default.showTitles
    @ScaledMetric(relativeTo: .body) private var tileScale = 1.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Edit: the circles are in and the hidden rows open, with no shelves under them.
    @State var editing = false
    /// The list with the system's handles stands in the other's place, looking the same. It comes before Edit's circles
    /// and leaves after them: the system's edit mode cuts short every fade and slide that starts with it in the rows.
    @State private var handles = false
    private var reorders: Bool { editing || handles }
    /// A row tapped as the circles leave: the list with the links isn't back yet.
    @State private var opened: LibraryLink.Kind?
    /// Tall enough at first for every row to be laid out, and so measured.
    @State private var rowsHeight: CGFloat = 1000

    var body: some View {
        // Only the rows are a list. A list has one menu for all of a row: with a shelf in one, holding any poster
        // opened the first one's.
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Over the shelves: they fade as its hidden rows open.
                libraryList.zIndex(1)
                if !editing {
                    if values.recent?.isEmpty != true && !(values.recent == nil && recentUnavailable) {
                        recent.padding(.top)
                    }
                    if let shelves { shelves }
                }
            }
        }
        .navigationBarTitleDisplayMode(PadLayout.wide(width) ? .large : .automatic)
        .navigationDestination(for: LibraryLink.Kind.self) { link($0) }
        .navigationDestination(item: $opened) { link($0) }
        .environment(\.editMode, .constant(reorders ? .active : .inactive))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { ListEditButton(editing: editing, toggle: toggleEditing) }
        }
        .preferredColorScheme(.dark)
    }

    /// The rows slide over for their circles, as Downloads' do. One list fading into another drew each title twice
    /// (owner, 2026-12-24).
    private func toggleEditing() {
        let on = !editing, rows = rowCount, before = gaps
        func slide() {
            withAnimation(reduceMotion ? nil : TouchMotion.move, completionCriteria: .logicallyComplete) {
                editing = on
                // A list that takes rows out says how tall it is only once it's done, and the shelves under it jumped.
                // With every row hidden there was no height to go by: it is measured again.
                rowsHeight = rows == 0 ? 1000 : (rowsHeight - before) * CGFloat(rowCount) / CGFloat(rows) + gaps
            } completion: { if !on, !editing { handles = false } }
        }
        guard on else { return slide() }
        handles = true
        // Once that list is up.
        DispatchQueue.main.async { slide() }
    }

    private var rowCount: Int { LibraryLink.Group.allCases.reduce(0) { $0 + rows($1).count } }
    /// Between two of the iPad's groups: what the system's compact spacing is. A number, as the height counts it.
    private var gap: CGFloat { PadLayout.wide(width) ? 12 : 0 }
    private var gaps: CGFloat { gap * CGFloat(max(LibraryLink.Group.allCases.count { !rows($0).isEmpty } - 1, 0)) }

    private func rows(_ group: LibraryLink.Group) -> [LibraryLink.Kind] {
        group.rows(
            hasSeerr: hasSeerr, hasTrakt: hasTrakt, hasLibraries: hasLibraries, hasLiveTV: hasLiveTV, order: order,
            hidden: editing ? [] : hidden)
    }

    private var libraryList: some View {
        let list = List {
            ForEach(LibraryLink.Group.allCases, id: \.self) { group in
                librarySection(group)
            }
        }
        return Group {
            if PadLayout.wide(width) { list.listStyle(.insetGrouped) } else { list.listStyle(.plain) }
        }
        // iPhone: one continuous list, as Music's Library: the groups keep their own order but no gap between them
        // (the gaps read as stray space, owner 2026-12-14). iPad: each group is its own rounded container, and with no
        // gap they touch, so the system's compact spacing: its default read as too big too (owner, 2026-12-19).
        .listSectionSpacing(.custom(gap))
        // The page scrolls, and the list is as tall as its rows: no room of its own above the iPad's first group.
        .scrollDisabled(true)
        .contentMargins(.top, 0, for: .scrollContent)
        .onScrollGeometryChange(for: CGFloat.self) {
            $0.contentSize.height + $0.contentInsets.top + $0.contentInsets.bottom
        } action: { _, height in
            if height > 0 { rowsHeight = height }
        }
        .frame(height: rowsHeight)
        .id(reorders)
    }

    @ViewBuilder private func librarySection(_ group: LibraryLink.Group) -> some View {
        let rows = rows(group)
        if !rows.isEmpty {
            Section {
                ForEach(rows, id: \.self) { kind in
                    let row = LibraryLink(kind)
                    if reorders {
                        let shown = !hidden.contains(kind.rawValue)
                        SelectionRow(mark: !editing ? nil : shown ? .on : .off) {
                            guard editing else { return opened = kind }
                            if shown { hidden.insert(kind.rawValue) }
                            else { hidden.remove(kind.rawValue) }
                        } content: {
                            Label(row.title, systemImage: row.symbol)
                        }
                        .accessibilityValue(shown ? "Shown" : "Hidden")
                    } else {
                        NavigationLink(value: kind) { Label(row.title, systemImage: row.symbol) }
                    }
                }
                .onMove(perform: reorders ? { from, to in
                    order = LibraryLink.moving(rows, in: group, from: from, to: to, saved: order)
                } : nil)
            }
            .listSectionSeparator(.hidden, edges: .top)
            // The line between groups is the iPhone's; the iPad's groups are separate containers, where it would hang
            // under each one.
            .listSectionSeparator(
                PadLayout.wide(width) || group == LibraryLink.Group.allCases.last ? .hidden : .visible, edges: .bottom)
        }
    }

    private var recent: some View {
        let tile = Artwork.homeTile(landscape: false, wide: PadLayout.wide(width), scale: tileScale, posterSize: posterSize)
        return VStack(alignment: .leading) {
            ShelfHeader(title: GridKind.recentlyAdded.title, open: openRecent)
            if let rows = values.recent {
                ShelfRow(first: rows.first?.id) {
                    ForEach(rows.enumerated(), id: \.element.id) { index, row in
                        Button { openItem(row.item, Self.zoom(row.item)) } label: { poster(row).frame(width: tile.width) }
                            .buttonStyle(TilePress(title: row.item))
                            .prefetchArtwork(in: rows, after: index, count: 4, enabled: true, request: \.picture)
                            .itemMenu(row.item, targets: targets, play: play, open: { openItem($0, nil) },
                                preview: ItemMenuPreview(request: row.picture, item: row.item, title: row.title))
                    }
                }
            } else {
                // As tall as a tile and its caption, as Home's shelves wait, so nothing under it moves.
                LoadingIndicator().frame(maxWidth: .infinity, minHeight: tile.height + (showTitles ? 44 * tileScale : 0))
            }
        }
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: values.recent?.map(\.id))
    }
    private func poster(_ value: LibraryPoster) -> some View {
        LibraryPosterView(value: value, zoom: Self.zoom(value.item), showsTitle: showTitles)
    }
    static func zoom(_ item: MergedItem) -> String { "recent/\(item.id)" }
}

/// Library's Libraries row: each server's libraries, as the server has them. One opens its titles.
struct ServerLibrariesView: View {
    let values: ServerLibraries
    let retry: @MainActor () async -> Void

    var body: some View {
        List {
            ServersAwayLine(retry: retry).listRowSeparator(.hidden)
            ForEach(values.sections) { section in
                Section {
                    // A row and not the section's header, which stays at the top with nothing behind it: at the larger
                    // text sizes a library's name went through it.
                    if let title = section.title {
                        Text(title).font(.headline).foregroundStyle(.secondary).listRowSeparator(.hidden)
                            .accessibilityAddTraits(.isHeader)
                    }
                    ForEach(section.libraries, id: \.self) { library in
                        NavigationLink { LibraryDestinationView(destination: .grid(.library(library))) } label: {
                            Label(library.item.name, systemImage: ServerLibraries.symbol(library.item.collectionType))
                        }
                    }
                }
                .listSectionSeparator(.hidden)
            }
            if let note = values.note {
                Text(note).font(.footnote).foregroundStyle(.secondary).listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .preferredColorScheme(.dark)
        .navigationTitle("Libraries").browseTitle()
    }
}

struct LibraryPlaylistsView: View {
    let rows: [LibraryPlaylistRow]
    let loaded: Bool
    let failed: Bool
    let destination: @MainActor (ItemCopy) -> AnyView
    let play: @MainActor (ItemCopy) -> Void
    let retry: @MainActor () async -> Void
    /// Named in "Can’t Reach Your Servers", as Home and Explore name them.
    var serverNames: [String] = []
    @State private var plays = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        Group {
            if failed && rows.isEmpty {
                ServersUnreachableView(serverNames: serverNames, retry: retry)
            } else if loaded && rows.isEmpty {
                ContentUnavailableView("No Playlists", systemImage: "list.and.film", description: Text(EmptyStateWords.playlists))
            } else if rows.isEmpty {
                // The first load, as a grid's: not an empty list under the title.
                LoadingIndicator().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // The row opens the playlist; Play beside it starts it where the destination is.
                List {
                    ServersAwayLine(retry: retry).listRowSeparator(.hidden)
                    ForEach(rows) { row in
                        HStack(spacing: 12) {
                            // A button's size, apart from the row it starts: not a small disc that reads as the row's icon.
                            Button("Play \(row.title)", systemImage: "play.fill") { plays += 1; play(row.playlist) }
                                .labelStyle(.iconOnly).circleButton().controlSize(.large)
                                // Nothing in it to play, as its own page says.
                                .disabled(row.playlist.item.childCount == 0)
                            NavigationLink { destination(row.playlist) } label: {
                                VStack(alignment: .leading) {
                                    Text(row.title).lineLimit(1)
                                    // One after the other where a line can't hold both ends: the count was cut to "2…".
                                    Group {
                                        if typeSize.isAccessibilitySize { Text(row.detail) } else { CaptionFactsView(facts: row.caption) }
                                    }
                                    .font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityLabel("Open \(row.title)")
                            .accessibilityValue(row.detail)
                        }
                        // A playlist's own menu: Play and what the others have; Play's choice of place is its own.
                        .itemMenu(MergedItem(row.playlist), play: { _, _ in play(row.playlist) })
                    }
                    // The system's separators between rows only, as in Downloads.
                    .listSectionSeparator(.hidden)
                }
                // Plain, as Trakt Lists is: one look for Library's lists.
                .listStyle(.plain)
            }
        }
        // The rows fade in over the spinner, as a grid's posters do.
        .animation(reduceMotion ? nil : TouchMotion.easeOut(0.2), value: rows.isEmpty)
        .touchHaptic(.impact(weight: .light), trigger: plays)
        .preferredColorScheme(.dark)
        // A browse page: the large title Library has, folding into the bar on scroll.
        .navigationTitle("Playlists").browseTitle()
    }
}
#endif
