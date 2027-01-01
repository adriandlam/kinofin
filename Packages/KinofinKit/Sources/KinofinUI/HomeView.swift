import KinofinKit
import KinofinModels
import SwiftUI

/// Home: the hero, then the rows of Settings › Home in their order: Continue Watching (Next Up in it), the Trakt
/// Watchlist once signed in to Trakt, Recently Added Movies and Recently Added Shows, and those added there.
/// An empty shelf is left out; before anything has loaded every shelf shows its layout, redacted.
struct HomeView: View {
    @Environment(LibraryModel.self) private var library
    var body: some View {
        Group {
            if library.homeModel.isOffline {
                if library.onThisMac.isEmpty {
                    ServersUnreachable().background(Palette.window)
                } else {
                    OfflineHome()
                }
            } else {
                shelves
            }
        }
        .alert(library.homeModel.watchedIssueTitle, isPresented: Binding(
            get: { library.homeModel.watchedIssue != nil },
            set: { if !$0 { library.homeModel.watchedIssue = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(library.homeModel.watchedIssue ?? "")
        }
    }

    private var shelves: some View {
        let contents = library.homeContents
        return ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                // A library with nothing in it yet has no hero; the shelves start under the toolbar instead.
                if contents.home?.hero.isEmpty == true {
                    Color.clear.frame(height: 40)
                } else {
                    // The 32 pt between them, and 24 under the shelf before the window's edge.
                    HeroView(items: contents.home?.hero)
                        // The container is the whole page, the toolbar's strip included, as the hero runs under it.
                        // The hero and the first shelf share the window, the rest starting below it (owner,
                        // 2026-12-01).
                        .containerRelativeFrame(.vertical) { [shelf = library.homeShelfHeight] length, _ in
                            HeroView.height(in: length, shelf: shelf)
                        }
                }
                let first = contents.rows.first?.id
                ForEach(contents.rows) { row in
                    shelf(row)
                        // Read again when another row comes first, which changes no row's height.
                        .onGeometryChange(for: CGFloat?.self) { [first = row.id == first] in first ? $0.size.height : nil } action: {
                            if let height = $0 { library.homeShelfHeight = height }
                        }
                }
            }
            .padding(.bottom, 40)
            .pageScrolling()
        }
        .overlay {
            // A library with nothing in it: a page of bare window looked broken.
            if contents.isEmpty {
                ContentUnavailableView {
                    Label(EmptyStateWords.homeTitle, systemImage: "rectangle.stack")
                } description: {
                    Text(library.homeModel.emptyDetail)
                } actions: {
                    TryAgainButton { await library.refreshHome() }
                }
            }
        }
        .ignoresSafeArea(edges: .top)
        .background(Palette.window)
        // Every row turned off: the hero has the window to itself.
        .onChange(of: contents.rows.isEmpty, initial: true) { _, bare in if bare { library.homeShelfHeight = 0 } }
        .task {
            await library.refreshHome(unlessFresh: true)
            await library.warmUp()
            await library.trakt.start()
        }
        .task(id: library.addedRowsLoad) { await library.loadAddedRows(library.addedRowsLoad) }
        .task(id: library.addedListsLoad) { await library.loadAddedLists(library.addedListsLoad) }
    }

    @ViewBuilder private func shelf(_ row: HomeContents.Row) -> some View {
        let seeAll: (() -> Void)? = if case .pin(let pin) = row.row { { library.showAll(of: pin) } } else { nil }
        let title = AttributedString(row.row.title)
        switch row.titles {
        case .trakt(let entries)?: WatchlistShelf(title: row.row.title, entries: entries, seeAll: seeAll, allowsRemoval: !row.row.isPin)
        case nil where row.row == .builtIn(.watchlist): WatchlistShelf(title: row.row.title, entries: nil)
        case .items(let items)?: self.shelf(row.row, title, items, seeAll)
        case nil: self.shelf(row.row, title, nil, seeAll)
        }
    }

    @ViewBuilder private func shelf(_ row: HomeRow, _ title: AttributedString, _ items: [MergedItem]?, _ seeAll: (() -> Void)?) -> some View {
        // Next Up is in it: one row (HomeSnapshotBuilder.upNext).
        if row == .builtIn(.upNext) {
            Shelf(title: title, items: items, placeholderCount: 5, plays: true, continuesWatching: true) { StillTile(item: $0) }
        } else if let items, GridRules.landscape(items) {
            ClipShelf(title: title, items: items, seeAll: seeAll)
        } else {
            Shelf(title: title, items: items, seeAll: seeAll) { PosterTile(item: $0) }
        }
    }
}

/// Home with no server in reach: why, then what is under way and everything else on this Mac, as the iPhone's. Home is back
/// by itself when a server answers.
struct OfflineHome: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.signInAgain) private var signInAgain

    var body: some View {
        let underWay = library.savedUnderWay
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                if let away = library.homeModel.awayLine {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(away.text).font(.system(size: 13))
                            if away.canRetry, let last = library.homeModel.lastReached {
                                TimelineView(.periodic(from: last, by: 30)) { time in
                                    Text("Last reached \(PageRules.reached(last, now: time.date))").font(.system(size: 11))
                                }
                            }
                        }
                        .foregroundStyle(.secondary)
                        if let help = library.help(with: away.text, signIn: away.signIn) {
                            Button(help.action) { signInAgain(help.account) }
                                .buttonStyle(TextActionStyle())
                        // With no network at all there is nobody to ask.
                        } else if away.canRetry {
                            TryAgainButton { await library.health.check(); await library.refreshHome() }
                                .buttonStyle(TextActionStyle())
                        }
                    }
                    .padding(.horizontal, 40)
                }
                if !underWay.isEmpty {
                    Shelf(title: AttributedString(HomeShelfKind.upNext.title), items: underWay, plays: true, continuesWatching: true) { StillTile(item: $0) }
                }
                Shelf(title: AttributedString("On \(DeviceIdiom.current.thisDevice)"), items: library.onThisMac, seeAll: { library.sidebar = .downloads }) {
                    PosterTile(item: $0)
                }
            }
            .padding(.top, 16)
            .padding(.bottom, 40)
            .pageScrolling()
        }
        .background(Palette.window)
    }
}

/// Home's Trakt Watchlist or another of Trakt's lists, in its own order. A title on a server opens its page; one that
/// isn't opens Seerr's when Seerr is set up, and is Seerr's tile (its Request) once Seerr has answered. Without Seerr
/// it is Trakt's poster, opening the title on trakt.tv.
struct WatchlistShelf: View {
    var title = HomeShelfKind.watchlist.title
    let entries: [WatchlistEntry]?
    var seeAll: (() -> Void)?
    /// Remove from Watchlist, which another list's titles aren't in.
    var allowsRemoval = true
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ShelfHeader(title: AttributedString(title), seeAll: seeAll)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 16) {
                    if let entries {
                        ForEach(entries) { WatchlistTile(entry: $0, allowsRemoval: allowsRemoval) }
                    } else {
                        ForEach(0..<8, id: \.self) { _ in PosterTile(item: Shelf<PosterTile>.placeholder) }
                            .redacted(reason: .placeholder)
                    }
                }
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, 40, for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .pagingArrows(artHeight: 148 * 3 / 2, first: entries?.first?.id)
            .scrollClipDisabled()
        }
    }
}

/// Reused by Home's shelf and Library's Watchlist grid so both open an unowned title the same way.
struct WatchlistTile: View {
    let entry: WatchlistEntry
    var allowsRemoval = true
    @Environment(LibraryModel.self) private var library
    @Environment(\.openURL) private var openURL

    var body: some View {
        // One view for certain, as in `ItemMenuUnlessFolder`.
        ZStack {
            if let item = entry.owned {
                Button { library.open(item) } label: { PosterTile(item: item) }
                    .buttonStyle(.plain)
                    .fetchedWhenPointedAt(item)
                    .itemMenu(item)
            } else if library.hasSeerr, let title = entry.title.seerrTitle {
                let known = library.seerr.known[title.id] ?? entry.seerr
                SeerrOpenButton(title: known ?? title) {
                    if let known {
                        SeerrTile(title: known, poster: entry.title.posterURL)
                    } else {
                        TraktTile(title: entry.title)
                    }
                }
                .contextMenu { if allowsRemoval { remove } }
            } else {
                Button { openURL(entry.title.webURL) } label: { TraktTile(title: entry.title) }
                    .buttonStyle(.plain)
                    .help("Open on trakt.tv")
                    .contextMenu { if allowsRemoval { remove } }
            }
        }
    }

    private var remove: some View {
        Button(ItemMenuRule.title(.removeFromWatchlist)) { Task { await library.setTraktWatchlist(entry.title, false) } }
    }
}

/// A watchlist title no server has, without Seerr or before it has answered: Trakt's poster, the year, and where it
/// stands.
private struct TraktTile: View {
    let title: TraktTitle

    var body: some View {
        TileBody(caption: title.title, detail: title.year.map(String.init) ?? "", trailing: "Not in Library", width: 148) {
            RemoteArt(url: title.posterURL, name: title.posterURL == nil ? title.title : "")
                .aspectRatio(2 / 3, contentMode: .fit)
                .frame(width: 148)
                .tileArt(cornerRadius: 12, mark: .none)
        }
    }
}
