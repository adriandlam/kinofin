import KinofinKit
import KinofinModels
import SwiftUI

/// Movies or TV Shows: the title and its count, the filter and the sort beside them, then the posters.
struct LibraryGridView: View {
    @Bindable var model: LibraryGridModel
    @Environment(LibraryModel.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var typed = ""
    @State private var typedAt = Date.distantPast
    @State private var target: String?
    @FocusState private var focused: Bool
    /// Settings › General's poster size: the grid's density.
    @AppStorage(Preferences.Key.posterSize.rawValue) private var posterWidth = Preferences.Default.posterSize
    @State private var shownFilter: ItemFilter?
    @State private var shownFavorites: FavoriteFilter?
    /// The grid whose grey tiles may show: a cold grid's wait 300 ms, as most lists land sooner and the tiles only
    /// flashed. Keyed by the grid, as one view shows every sidebar grid in turn.
    @State private var patientFor: GridKind?
    private struct Held: Equatable {
        let kind: GridKind
        let onlyDownloaded: Bool?
        /// Turned off in the menu: Refresh with no server in reach leaves it off.
        var showsAll = false
    }
    /// What `HomeModel.onlyDownloaded` said last, or the menu's Downloaded Only, and for which grid.
    @State private var held: Held?

    var body: some View {
        let scroll = library.scroll(model.kind)
        let last = held?.kind == model.kind ? held : nil
        let onlyDownloaded = library.homeModel.onlyDownloaded(last?.onlyDownloaded, bare: model.isBare)
        // Read once: the list is projected and cut each time it is asked for.
        let items = library.items(in: model, onlyDownloaded: onlyDownloaded == true)
        // The number beside the title: how many the grid holds once it has all of them, nil before.
        let count = (onlyDownloaded == true ? !items.isEmpty : model.loaded) ? items.count : nil
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if case .person(let person) = model.kind {
                        PersonHeader(person: person) { header(count, onlyDownloaded: onlyDownloaded == true) }
                    } else {
                        header(count, onlyDownloaded: onlyDownloaded == true)
                    }
                    if let collection { playButtons(collection).disabled(items.isEmpty) }
                    // A page with nothing on it says why itself.
                    if !items.isEmpty { ServersAwayLine(note: model.partial && !model.failed ? EmptyStateWords.incomplete : nil) }
                    grid(items, failed: model.failed || onlyDownloaded == true && model.loaded,
                        downloadedOnly: onlyDownloaded == true && library.homeModel.isOffline && !model.isBare)
                }
                .padding(.horizontal, 40)
                .padding(.top, 4)
                .padding(.bottom, 40)
                .pageScrolling()
            }
            .background(Palette.window)
            .modifier(ScrollPositionKept(scroll: scroll))
            .onScrollGeometryChange(for: [CGFloat].self) { [$0.contentSize.height, $0.containerSize.height] } action: { _, size in
                scroll.geometry = (size[0], size[1])
            }
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onKeyPress(characters: .alphanumerics.union(.whitespaces)) { press in
                select(typing: press.characters, in: items, proxy: proxy)
                return .handled
            }
            .onKeyPress(.return) {
                guard let target, let item = items.first(where: { $0.id == target }) else { return .ignored }
                library.open(item)
                return .handled
            }
        }
        // Another person switched to is another list.
        .task(id: [AnyHashable(model.query), AnyHashable(library.accounts.map(\.id))]) {
            await library.loadPage(model)
            await library.images.prefetch(Self.otherFirstScreens(model, in: library.everything(in: model)).compactMap(Self.poster))
        }
        // A server answers again: its titles, which were missing, or its list in place of what is downloaded.
        .onChange(of: library.homeModel.failingIDs) { old, _ in
            if library.isBack(after: old) { Task { await library.loadPage(model) } }
        }
        .task(id: model.kind) {
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            patientFor = model.kind
        }
        .onAppear { focused = true }
        .onChange(of: Held(kind: model.kind, onlyDownloaded: onlyDownloaded, showsAll: last?.showsAll == true), initial: true) { held = $1 }
        .onChange(of: library.refreshes) {
            if library.homeModel.isOffline, held?.showsAll != true { held = Held(kind: model.kind, onlyDownloaded: true) }
        }
        // A collection's page is the collection's: the Title menu offers Play, Shuffle and the rest of its menu.
        .focusedSceneValue(\.title, collection.map { TitleFocus(item: $0, copies: [], library: library) })
    }

    /// As a playlist's page has them. No Return key: here it opens the title typed for.
    private func playButtons(_ collection: MergedItem) -> some View {
        HStack(spacing: 12) {
            PendingButton { await library.play(collection, playFrom: library.openedFrom) } label: { PlayLabel(title: "Play", pending: $0) }
                .buttonStyle(SolidCapsuleStyle())
            PendingButton { await library.shuffle(collection, playFrom: library.openedFrom) } label: { pending in
                Label { Text("Shuffle") } icon: { PendingIcon(systemName: "shuffle", pending: pending) }
            }
            .buttonStyle(QuietCapsuleStyle())
        }
        .padding(.bottom, 8)
    }

    private var collection: MergedItem? {
        if case .collection(let box) = model.kind { box } else { nil }
    }

    @ViewBuilder private func filter(_ choices: GridSortChoices) -> some View {
        if !choices.favoriteFilters.isEmpty {
            PageTabs(
                selection: echoed($model.choice.favoriteFilter, shown: $shownFavorites),
                tabs: choices.favoriteFilters)
        } else if !choices.filters.isEmpty {
            PageTabs(
                selection: echoed($model.choice.filter, shown: $shownFilter),
                tabs: choices.filters)
        }
    }

    /// The title with the page's controls at its trailing edge, centred on it, scrolling with it (owner, 2026-12-05:
    /// "think the tabs for each section should be aligned on the same line as the title of the section"). They were
    /// in the toolbar because on this line the system's controls drew boxed; these are glass, as the toolbar's were.
    private func header(_ count: Int?, onlyDownloaded: Bool) -> some View {
        let choices = GridSortChoices(kind: model.kind, fixedFavorites: model.fixedFavoriteFilter != nil,
            servers: library.accounts.map { ($0.serverID, $0.serverName) }, availableOn: model.choice.availableOn, genres: GridRules.hasGenre(model.kind) ? GridRules.genres(library.visibility.items(model.all)) : [], genre: model.choice.genre)
        // Two servers can each have a "Kids": a library says whose it is, before the count, which lands later.
        let server = library.detailServers.count > 1 ? model.kind.library.map { library.serverName($0.serverID) } : nil
        let facts = CaptionFacts([server, count.map(String.init), onlyDownloaded && count != nil ? LibraryGridPresentation.downloaded : nil]).text
        return HStack(spacing: 8) {
            (Text(model.kind.title)
                + Text(facts.isEmpty ? "" : "  \(facts)").font(.system(size: 26)).foregroundStyle(.secondary))
                .font(.system(size: 26, weight: .bold))
                .monospacedDigit()
                .contentTransition(.numericText())
                .accessibilityAddTraits(.isHeader)
            Spacer()
            filter(choices)
            // Every title the page has a list of is a click away while no server is in reach.
            sortMenu(choices, downloadedOnly: library.homeModel.isOffline && !model.isBare
                ? Binding(get: { onlyDownloaded }, set: { held = Held(kind: model.kind, onlyDownloaded: $0, showsAll: !$0) }) : nil)
        }
        // A new page's title line is a new one: the count rolls and the chosen tab glides when a filter changes them,
        // never from one page's to the next (Movies' rolling into TV Shows', owner 2026-12-05).
        // Inside it, so only this page's own changes count: a new sort, filter or server, or its folders, starts at
        // the top.
        .onChange(of: model.choice) { library.scroll(model.kind).position = ScrollPosition(edge: .top) }
        .onChange(of: model.showsFolders) { library.scroll(model.kind).position = ScrollPosition(edge: .top) }
        .id(model.kind)
        .frame(height: 52)
        .animation(Motion.easeOut(0.2), value: count)
    }

    private func sortMenu(_ choices: GridSortChoices, downloadedOnly: Binding<Bool>?) -> some View {
        Menu {
            if let downloadedOnly {
                Toggle(GridSortChoices.downloadedTitle, isOn: downloadedOnly)
                Divider()
            }
            Picker(GridSortChoices.sortTitle, selection: Binding(get: { model.choice.sort }, set: { model.choice.pick($0) })) {
                ForEach(GridSortChoices.sorts, id: \.0) { Text($0.1).tag($0.0) }
            }
            .pickerStyle(.inline)
            Picker(GridSortChoices.orderTitle, selection: $model.choice.ascending) {
                ForEach(GridSortChoices.orders, id: \.0) { Text($0.1).tag($0.0) }
            }
            .pickerStyle(.inline)
            // A menu of its own: a library has as many genres as fill the screen.
            if !choices.genres.isEmpty {
                Picker(GridSortChoices.genreTitle, selection: $model.choice.genre) {
                    ForEach(choices.genres, id: \.0) { Text($0.1).tag($0.0) }
                }
                .pickerStyle(.menu)
            }
            if !choices.servers.isEmpty {
                Picker(GridSortChoices.serversTitle, selection: $model.choice.availableOn) {
                    ForEach(choices.servers, id: \.0) { Text($0.1).tag($0.0) }
                }
                .pickerStyle(.inline)
            }
        } label: {
            Hover { hovering in
                HStack(spacing: 6) {
                    Text(Self.sortLabel(model.choice, kind: model.kind, accounts: library.accounts))
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(hovering ? Palette.onMedia : Palette.onMediaSecondary)
                .padding(.horizontal, 14)
                .frame(height: 36)
                .glassEffect(.regular, in: .capsule)
                .glassWash(Capsule(), hovering: hovering)
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Sort and filter")
    }

    /// `downloadedOnly`: the menu's is on, over a list the page has.
    @ViewBuilder private func grid(_ items: [MergedItem], failed: Bool, downloadedOnly: Bool) -> some View {
        let wide = GridRules.landscape(items, in: model.kind)
        // A 148 pt poster's column, give or take: seven fit beside the sidebar in the default 1440 pt window. Wide
        // tiles take half as much again.
        let column = (posterWidth - 16) * (wide ? 1.5 : 1)
        let columns = [GridItem(.adaptive(minimum: column), spacing: 20, alignment: .top)]
        if failed, items.isEmpty {
            let showAll = { held = Held(kind: model.kind, onlyDownloaded: false, showsAll: true) }
            ServersUnreachable(showAll: downloadedOnly ? (GridSortChoices.showAllTitle(model.kind), showAll) : nil) {
                await library.loadPage(model, force: true)
            }
            .centeredInPage(taken: Self.taken)
        } else if model.loaded, items.isEmpty {
            let words = Self.emptyWords(model, hidden: !model.partial && library.visibility.hidesAll(model.all))
            ContentUnavailableView(words.title, systemImage: Self.emptySymbol(model), description: words.detail.map(Text.init))
                .centeredInPage(taken: Self.taken)
        } else {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                if items.isEmpty {
                    if patientFor == model.kind {
                        ForEach(0..<21, id: \.self) { _ in
                            PosterTile(item: Shelf<EmptyView>.placeholder, width: nil, landscape: wide)
                        }
                        .redacted(reason: .placeholder)
                    }
                } else {
                    ForEach(Array(items.enumerated()), id: \.element.id) { at, item in
                        let tile = PosterTile(item: item, width: nil, posterSize: posterWidth, landscape: wide)
                        Button { library.open(item) } label: { tile }
                            .buttonStyle(.plain)
                            .fetchedWhenPointedAt(item)
                            .modifier(ItemMenuUnlessFolder(item: item))
                            .overlay {
                                // Type-to-select.
                                if target == item.id, focused { PosterRing(landscape: wide) }
                            }
                            .id(item.id)
                            // Three rows on: by the time they scroll in, their posters are here. It holds those alone:
                            // SwiftUI compares what a closure holds, and each tile held the whole library.
                            .onAppear { [next = Array(items.dropFirst(at + 1).prefix(21))] in
                                let posters = next.compactMap(Self.poster)
                                if !posters.isEmpty { Task { await library.images.prefetch(posters) } }
                            }
                    }
                }
            }
        }
    }

    /// The title line and the page's margins: what a message in the middle of the page shares the window with.
    private static let taken: CGFloat = 4 + 52 + 16 + 40

    /// The pop-up's title: the sort, and the genre and the one server while one is picked, so a shorter grid says why.
    static func sortLabel(_ choice: GridChoice, kind: GridKind, accounts: [Account]) -> String {
        let server = choice.availableOn.flatMap { id in accounts.first { $0.serverID == id }?.serverName }
        return [choice.sort.title, GridRules.hasGenre(kind) ? choice.genre : nil, server.map { "\($0) Only" }]
            .compactMap { $0 }.joined(separator: ", ")
    }

    /// The posters a full window shows before any scrolling: four rows of seven.
    static let firstScreen = 28

    /// A grid tile's poster, as `PosterTile` asks for it at any width. The setting is read once for all of a row's.
    nonisolated static var poster: (MergedItem) -> ImageRef? {
        let size = Preferences.shared.posterSize
        return { $0.image(.primary, maxWidth: PosterTile.gridPixels($0, posterSize: size)) }
    }

    /// The first screen of each cut the filter isn't on: what its next click shows. Their posters are fetched while
    /// the page is up, so the click shows posters and not their grey for a second. `everything`: the grid's whole
    /// list, whatever its filter. None where there is no filter to click: Favorites, Collections, a folder.
    static func otherFirstScreens(_ model: LibraryGridModel, in everything: [MergedItem]) -> [MergedItem] {
        guard model.kind != .favorites, GridRules.hasFilter(model.kind) else { return [] }
        let (kind, choice) = (model.kind, model.choice)
        return ItemFilter.allCases.filter { $0 != choice.filter }.flatMap { other in
            everything.lazy.filter {
                GridRules.keeps($0, kind: kind, filter: other, availableOn: choice.availableOn, favoriteFilter: choice.favoriteFilter,
                    genre: GridRules.hasGenre(kind) ? choice.genre : nil)
            }.prefix(firstScreen)
        }
    }

    static func emptySymbol(_ model: LibraryGridModel) -> String {
        if model.choice.filter == .favorites { return "heart" }
        return switch model.kind {
        case .movies: "film"
        case .shows: "tv"
        case .favorites: "heart"
        case .collections, .collection: "rectangle.stack"
        // `.recentlyAdded` is the iPhone's grid; the Mac never makes one.
        case .genre, .decade, .person, .recentlyAdded: "film"
        case .folders, .folder: "folder"
        case .library(let library): ServerLibraries.symbol(library.item.collectionType)
        }
    }

    /// The iPhone's words for a grid with nothing in it.
    /// The second line only where it is true here: the filter is on the title line, not in the sort menu.
    static func emptyWords(_ model: LibraryGridModel, hidden: Bool = false) -> (title: String, detail: String?) {
        let page = LibraryGridPresentation(
            kind: model.kind, choice: model.choice, items: [], servers: [], down: [], hidden: hidden)
        return (page.emptyTitle, page.isFavorites || page.choice.filter != .all ? nil : page.emptyDetail)
    }

    /// Letters typed within a second of each other build one prefix, as Finder's lists do.
    private func select(typing characters: String, in items: [MergedItem], proxy: ScrollViewProxy) {
        let now = Date.now
        typed = now.timeIntervalSince(typedAt) < 1 ? typed + characters : characters
        typedAt = now
        let prefix = GridRules.sortName(typed)
        guard let match = items.first(where: { GridRules.sortName($0.title).hasPrefix(prefix) }) else { return }
        target = match.id
        withAnimation(reduceMotion ? nil : Motion.easeOut(0.2)) { proxy.scrollTo(match.id, anchor: .center) }
    }
}

/// Where a grid's page is scrolled, and how tall it and its window are: the scroll test drives these. The page's own
/// state, kept beside its grid (`LibraryModel.scroll`) so each page has its own.
@MainActor @Observable final class GridScroll {
    var position = ScrollPosition(edge: .top)
    @ObservationIgnored var geometry: (content: CGFloat, viewport: CGFloat) = (0, 0)
}

/// The page's scroll position, read in a body of its own. Making the binding reads the position, and whatever body
/// does that runs again each time it is written (every frame of the scroll test, and of a restored page): read
/// beside the tiles it rebuilt every tile on screen per frame (sampled: `Button.body` under each visible tile).
private struct ScrollPositionKept: ViewModifier {
    @Bindable var scroll: GridScroll

    func body(content: Content) -> some View { content.scrollPosition($scroll.position) }
}

/// A folder is somewhere to go, not a title to play or mark: it has no menu.
struct ItemMenuUnlessFolder: ViewModifier {
    let item: MergedItem

    func body(content: Content) -> some View {
        // The stack makes it one view for certain: without it a lazy grid makes every tile above the window to count them,
        // at each redraw.
        ZStack {
            if item.representative.isFolder { content } else { content.itemMenu(item) }
        }
    }
}

extension BaseItem {
    var isFolder: Bool { ItemKind.folders.contains(type) }
}
