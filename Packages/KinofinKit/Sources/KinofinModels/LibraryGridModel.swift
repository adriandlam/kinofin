import Foundation
import KinofinKit
import Observation

/// A library grid across every server, on the Mac, iPhone and iPad: each server sorts its own titles, the lists are
/// interleaved in that order and merged into one tile per title. The filter, the genre and Available On are cut
/// here from that whole list: a change asks no server and shows at once. Watched and favourite are read through
/// `projectedItems`, never kept here.
@MainActor @Observable public final class LibraryGridModel {
    public let kind: GridKind
    public var choice: GridChoice {
        didSet { if choice != oldValue { memory.write(choice, for: kind) } }
    }
    public private(set) var all: [MergedItem] = [] { didSet { spotlightChanged() } }
    @ObservationIgnored var spotlightChanged: () -> Void = {}
    var spotlightCoverage: Set<String>? { didSet { spotlightChanged() } }
    /// Without the marks made here, for the tests. The pages show `projectedItems`: kept for nobody, it was sorted here a
    /// second time at each new order.
    public var items: [MergedItem] { filtered(all) }
    /// What the Genre filter offers: the genres of everything loaded, whatever else is chosen.
    public var genres: [String] { GridRules.hasGenre(kind) ? GridRules.genres(all) : [] }
    private var orderedSort: SortField = .dateAdded
    private var orderedAscending = false
    public private(set) var loaded = false
    public private(set) var loading = false
    public private(set) var failed = false
    /// What's shown came from a load some server or page didn't answer: titles may be missing.
    public private(set) var partial = false
    /// The servers that gave the last load no answer, though nothing said they were away: one can be there after all
    /// (`HomeModel.findOut`).
    @ObservationIgnored public private(set) var missed: Set<String> = []
    /// A grid can keep showing old items when a refresh fails. Requests need the most recent load to be complete.
    private(set) var completeTitleLoad = false
    @ObservationIgnored private let memory: GridChoiceMemory
    @ObservationIgnored private let cache: HomeCache
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var running:
        (query: ItemQuery, accounts: [String], without: Set<String>, task: Task<Void, Never>)?
    private var generation = 0
    private var loadedFor: ItemQuery?
    private var loadedAccounts: [String] = []
    private var loadedAt: Date?
    /// When the list shown was saved, by an earlier launch; nil once it is the servers' own.
    @ObservationIgnored private var savedAt: Date?
    public var isSaved: Bool { savedAt != nil }
    /// When every server was last asked for the whole list: what has changed since is all it asks for (`GridBuilder.renewed`).
    @ObservationIgnored private var wholeAt: Date?
    /// The servers known to be away at the last load, which it did without.
    private var loadedWithout: Set<String> = []
    private var seededFor: [String]?
    /// The saved list being read for `seededFor`: once per set of people, off the main thread, and only when the
    /// grid is first wanted.
    @ObservationIgnored private var seeding: Task<Void, Never>?
    /// Each write after the one before it, so an older list never lands over a newer one.
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// `outdate` since the servers were last asked.
    @ObservationIgnored private var outdated = false

    /// Show Folders, on Movies, TV Shows and a library's page: the library as its folders keep it, or every title in
    /// it. The Mac's `folderViews`, so both apps browse a library the same way. nil where there's no choice.
    public var showsFolders: Bool? {
        get {
            _ = folderRevision
            if let type = GridRules.folderType(kind) { return prefs.folderViews.contains(type) }
            // Home videos are kept by folder: a trip, a year. Libraries a server shows as one have no folders to list.
            guard let library = kind.library, library.type != .userView else { return nil }
            return choice.folders ?? (library.collectionType == .homeVideos)
        }
        set {
            guard let newValue, let shown = showsFolders, newValue != shown else { return }
            if let type = GridRules.folderType(kind) {
                if newValue { prefs.folderViews.insert(type) } else { prefs.folderViews.remove(type) }
            } else {
                choice.folders = newValue
            }
            folderRevision += 1
            invalidate(forget: true)
        }
    }
    private var folderRevision = 0
    @ObservationIgnored private let prefs: Preferences
    private var sourceKind: GridKind { GridRules.sourceKind(kind, folders: showsFolders ?? false) }
    /// Each way has its own saved list, so a launch doesn't flash the other.
    private var diskKey: String? { kind.diskName.map { "touch-\($0)" + (showsFolders == false ? "-titles" : "") } }

    /// Favorites › Movies or › TV Shows: a grid of one kind, whose sort menu doesn't offer another.
    public let fixedFavoriteFilter: FavoriteFilter?

    public init(kind: GridKind, fixedFavoriteFilter: FavoriteFilter? = nil, defaults: UserDefaults = .standard, cache: HomeCache = HomeCache(),
        now: @escaping @Sendable () -> Date = { Date() }) {
        self.kind = kind; self.cache = cache; self.now = now; self.fixedFavoriteFilter = fixedFavoriteFilter
        memory = GridChoiceMemory(defaults: defaults); choice = memory.read(kind)
        prefs = Preferences(defaults: defaults)
        if let fixedFavoriteFilter { choice.favoriteFilter = fixedFavoriteFilter }
    }
    public var query: ItemQuery {
        var query = GridRules.query(kind: sourceKind, sort: choice.sort, ascending: choice.ascending)
        // Only a folder's row draws one. On Jellyfin 10.11 each is a database query of its own for every show listed.
        query.includeCounts = !query.recursive
        return query
    }
    /// No list, not even a saved one.
    public var isBare: Bool { all.isEmpty && !loaded }

    /// `favorites`: the titles just made favourites (`TitleStateLog.newFavorites`), which Favorites shows before it is
    /// asked for again. `downloaded`: the only titles there are to show (`GridRules.downloaded`).
    public func projectedItems(_ project: (MergedItem) -> MergedItem, adding favorites: [MergedItem] = [],
        downloaded: [MergedItem]? = nil, visibility: LibraryVisibility = LibraryVisibility()) -> [MergedItem] {
        var shown = visibility.items(kind == .favorites
            ? favorites.reduce(all) { GridRules.placing($1, in: $0, by: orderedSort, ascending: orderedAscending) } : all)
        // Of both: a title whose one download is a hidden library's stayed, for a copy that isn't here.
        if let downloaded {
            shown = GridRules.downloaded(visibility.items(downloaded), in: shown, kind: kind, by: orderedSort, ascending: orderedAscending)
        }
        return filtered(shown.map(project))
    }

    private func filtered(_ all: [MergedItem]) -> [MergedItem] {
        let genre = GridRules.hasGenre(kind) ? choice.genre : nil
        let kept = all.filter { item in
            // A folder has no genre of its own: a genre chosen leaves only titles.
            if GridRules.isFolder(item) { return genre == nil && (choice.availableOn.map { id in item.copies.contains { $0.serverID == id } } ?? true) }
            return GridRules.keeps(item, kind: kind, filter: choice.filter, availableOn: choice.availableOn, favoriteFilter: choice.favoriteFilter, genre: genre)
        }
        return orderedSort == choice.sort && orderedAscending == choice.ascending
            ? kept : GridRules.sorted(kept, by: choice.sort, ascending: choice.ascending)
    }
    public func seed(_ items: [MergedItem]) { if all.isEmpty { all = items } }
    public func invalidate(forget: Bool) {
        generation += 1; running?.task.cancel(); running = nil; loading = false; loadedAt = nil
        completeTitleLoad = false
        if forget { spotlightCoverage = nil; all = []; loaded = false; failed = false; partial = false; loadedFor = nil; loadedAccounts = []; seededFor = nil; savedAt = nil }
        if forget { missed = []; wholeAt = nil }
    }
    /// Something of it was watched or marked here, and its server has that: the list on disk hasn't, so the next launch asks
    /// for it. Noted once until it is asked for: a title that plays says so every ten seconds.
    public func outdate() {
        guard !outdated, let disk = diskKey else { return }
        outdated = true
        saving = Task.detached(priority: .utility) { [saving, cache, at = now()] in
            await saving?.value
            cache.saveList(at, as: disk + "-changed")
        }
    }

    /// `holding`: what Home has just named of the kind, at the Mac's launch. A list saved less than a day ago that has all
    /// of it, and what was changed here since (`outdate`), will do until its page is opened, which asks as ever: the launch
    /// fetched every library whole each time.
    public func load(servers: [SignedInServer], failing: Set<String>, force: Bool = false, holding named: [MergedItem]? = nil) async {
        guard !servers.isEmpty else { return }
        // Kept between launches: a server signed out of since, or another person's, would leave nothing to see.
        if let on = choice.availableOn, !servers.contains(where: { $0.id == on }) { choice.availableOn = nil }
        let accounts = GridRules.accountIDs(servers)
        if seededFor != accounts {
            seededFor = accounts
            seeding = nil
            if !loaded, let disk = diskKey {
                seeding = Task { [cache] in
                    let (saved, changed) = await Task.detached(priority: .userInitiated) {
                        (cache.loadList(disk, as: GridSnapshot.self), cache.loadList(disk + "-changed", as: Date.self))
                    }.value
                    guard let saved, !loaded, seededFor == accounts, diskKey == disk else { return }
                    show(saved, changed: changed, for: accounts)
                }
            }
        }
        await seeding?.value
        // Other people or other servers in that time: the list is theirs, and this would fill it with the last ones'.
        guard seededFor == accounts else { return }
        let base = query
        let held = loadedFor == base && loadedAccounts == accounts
        if !force, isFresh(servers: servers, failing: failing) { return }
        if let named, held, let savedAt, now().timeIntervalSince(savedAt) < 86_400, holds(named) { return }
        if let running, running.query == base, running.accounts == accounts {
            let asked = generation
            await running.task.value
            // One that waited beside this one has asked again, and that list is the answer. Or this is somebody else's by now,
            // and nothing is asked.
            guard generation == asked else {
                if let newer = self.running, newer.query == base, newer.accounts == accounts { await newer.task.value }
                return
            }
            // It left out a server that is back by now, and nobody would ask that one: once more, with it.
            guard !running.without.isSubset(of: failing) else { return }
        }
        running?.task.cancel(); generation += 1
        let ticket = generation
        completeTitleLoad = false
        loading = true
        // Pulled down or asked for again: the servers' own list, and all of it.
        let since =
            held && !force ? wholeAt.flatMap { now().timeIntervalSince($0) < GridRules.wholeEvery ? $0 : nil } : nil
        let task = Task {
            await self.fetch(
                servers: servers, failing: failing, base: base, accounts: accounts, since: since, ticket: ticket)
        }
        running = (base, accounts, failing, task)
        await task.value
        if generation == ticket { running = nil; loading = false }
    }
    /// Its list is these servers' own, whole and a moment old: nothing is asked for.
    public func isFresh(servers: [SignedInServer], failing: Set<String>) -> Bool {
        guard loaded, !failed, loadedFor == query, loadedAccounts == GridRules.accountIDs(servers),
            failing == loadedWithout, let loadedAt
        else { return false }
        return now().timeIntervalSince(loadedAt) < GridRules.freshFor
    }
    private func show(_ saved: GridSnapshot, changed: Date?, for accounts: [String]) {
        guard saved.servers == accounts, saved.sort == choice.sort, saved.ascending == choice.ascending else { return }
        orderedSort = saved.sort; orderedAscending = saved.ascending
        all = saved.items; loaded = true; loadedFor = query; loadedAccounts = accounts
        savedAt = changed.map { $0 >= saved.savedAt } == true ? .distantPast : saved.savedAt
        wholeAt = saved.wholeAt
    }
    /// A new grid with the list that the launch has read from the disk for system search: its page read the same file again,
    /// and stood empty until it had.
    fileprivate func open(with read: LibraryBrowseModel.SavedList, for accounts: [String]) {
        guard read.name == diskKey else { return }
        seededFor = accounts
        show(read.list, changed: read.changed, for: accounts)
    }
    /// Every copy of `named` is in the list: a film new on one server is one the list lacks, though another had it before.
    private func holds(_ named: [MergedItem]) -> Bool {
        var missing = Dictionary(grouping: named.flatMap(\.copies), by: \.serverID).mapValues { Set($0.map(\.item.id)) }
        for copy in all.lazy.flatMap(\.copies) { missing[copy.serverID]?.remove(copy.item.id) }
        return missing.values.allSatisfy(\.isEmpty)
    }
    /// `since`: when the list shown was asked for whole, while what has changed since will do.
    private func fetch(
        servers: [SignedInServer], failing: Set<String>, base: ItemQuery, accounts: [String], since: Date?, ticket: Int
    ) async {
        let (wasEmpty, asked) = (all.isEmpty, now())
        outdated = false
        guard let (sources, missed) = await GridBuilder.sourcesAndMisses(kind: sourceKind, query: base, servers: servers, failing: failing) else {
            if generation == ticket { (failed, self.missed) = (true, Set(servers.map(\.id)).subtracting(failing)) }
            return
        }
        guard generation == ticket else { return }
        var (renewed, silent): ([String: [BaseItem]], Set<String>) = ([:], [])
        if let since { (renewed, silent) = await GridBuilder.renewed(sources, base: base, held: all, since: since) }
        guard generation == ticket else { return }
        var shown = 0
        // One that has just said nothing keeps its titles, as one that is away does: asked for its whole list as well, it
        // held up the others' news for ten seconds more.
        let unknown = sources.filter { renewed[$0.key] == nil && !silent.contains($0.key) }
        // With titles on screen, a server that leaves out a page keeps those (`short`, below): 20,000 of them were asked for in
        // 99 small pages more while it was failing, for nothing.
        func isCurrent() -> Bool { generation == ticket }
        var batch = await GridBuilder.pages(
            sources: unknown, base: base, allOrNothing: !wasEmpty, isCurrent: isCurrent
        ) { update in
            // Nothing on screen: each page as it lands, a server's first as soon as it has anything. A list on
            // screen (another sort's, sorted here at once; one cut from lists already held) stays until the
            // servers' is whole: its first pages alone shrank the grid, and a server with nothing of the kind
            // emptied it until the others answered.
            guard wasEmpty else { return }
            // Every page is merged with all before it: drawn again only once there is half as much more, or 20,000 titles
            // kept the main thread busy for thirteen seconds. A whole list doesn't wait for another server's.
            let count = update.pages.values.reduce(0) { $0 + $1.values.reduce(0) { $0 + $1.count } }
            guard update.listIsWhole || count >= shown + shown / 2 else { return }
            shown = count
            let items = GridRules.merged(update.pages, sources: sources, by: base.sortBy, ascending: base.ascending)
            if !items.isEmpty {
                self.orderedSort = base.sortBy; self.orderedAscending = base.ascending
                self.all = items
            }
        }
        guard generation == ticket, !Task.isCancelled else { return }
        for (list, films) in renewed { batch.pages[list] = [0: films] }
        // The servers that are away, or left out a page or their libraries. Each keeps the titles it was last seen
        // with, beside what the others have now: one server off for a week kept a new film on another out of Movies.
        // Shown, but not saved, nor fresh unless they were known to be away. With nothing on screen before, what came
        // is all there is to keep: one page that failed of twelve hundred titles hid two hundred that had come too.
        let short = missed.union(sources.filter {
            batch.pages[$0.key] == nil || batch.failedSources.contains($0.key)
        }.map(\.server))
        self.missed = short.subtracting(failing)
        failed = batch.pages.isEmpty && !sources.isEmpty
        guard !failed else { return }
        let whole = short.isEmpty
        completeTitleLoad = base.recursive && whole && batch.incompleteSources.isEmpty && failing.isEmpty
        orderedSort = base.sortBy; orderedAscending = base.ascending
        // The same list again (a revisit past freshness) is left alone: assigned, the grid drew itself again mid-scroll.
        let kept = wasEmpty ? [] : short
        let merged = GridRules.merged(batch.pages, sources: sources.filter { !kept.contains($0.server) },
            held: kept.sorted().map { GridRules.copies(on: $0, in: all, by: base.sortBy, ascending: base.ascending) },
            by: base.sortBy, ascending: base.ascending)
        // As it was, and on the disk already: written again each time, 20,000 titles are 26 MB.
        let same = merged == all && !partial && renewed.count == sources.count
        if merged != all { all = merged }
        if whole, renewed.isEmpty { wholeAt = asked }
        loaded = true; loadedFor = base; loadedAccounts = accounts; loadedWithout = failing; savedAt = nil
        loadedAt = short.isSubset(of: failing) ? now() : nil; partial = !whole
        if [.movies, .shows, .collections].contains(kind) {
            let complete = base.recursive && whole && batch.incompleteSources.isEmpty
            spotlightCoverage = complete ? Set(all.flatMap(\.copies).map(SpotlightTitle.copyID)) : nil
        }
        if whole, !same, let disk = diskKey {
            // The folder here, the list off the main thread: one still being written once the library has been
            // signed out of finds no folder and goes nowhere.
            cache.makeListsFolder()
            var snapshot = GridSnapshot(
                items: all, servers: accounts, sort: base.sortBy, ascending: base.ascending, savedAt: asked)
            snapshot.wholeAt = wholeAt
            saving = Task.detached(priority: .utility) { [saving, cache] in
                await saving?.value
                cache.saveList(snapshot, as: disk)
            }
        }
    }

    /// Returns once the last list asked to be saved is written.
    public func saved() async { await saving?.value }
}

@MainActor @Observable public final class LibraryBrowseModel {
    public private(set) var servers: [SignedInServer] = []
    public private(set) var revision = 0
    /// Every server's playlists and their pages: the Mac's too (`LibraryPlaylists`). Another person gets new ones, as
    /// there: a playlist still being made at the switch ends by asking for the lists, and put the last person's before
    /// the next.
    private var lists: LibraryPlaylists
    public var playlists: [ItemCopy] { lists.all }
    public var playlistsLoaded: Bool { lists.loaded }
    public var playlistsFailed: Bool { lists.failed }
    /// The channels and what is on them, made anew with the playlists.
    public private(set) var liveTV: LiveTVModel
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var favoriteGrids: [FavoriteFilter: LibraryGridModel] = [:]
    @ObservationIgnored private var grids: [GridKind: LibraryGridModel] = [:]
    public private(set) var spotlightRevision = 0
    private var spotlightDisk: [GridKind: [MergedItem]] = [:]
    /// The copies on those lists, by server and ID, that have been asked for again since they were read.
    @ObservationIgnored private var renewed: Set<[String]> = []
    /// The saved lists are among `spotlightLists`. Before, a title that isn't there isn't gone.
    @ObservationIgnored public private(set) var savedListsRead = false
    /// The same lists as they were saved, each until its grid opens with it.
    @ObservationIgnored private var read: [GridKind: SavedList] = [:]
    fileprivate struct SavedList { let name: String, list: GridSnapshot, changed: Date? }
    @ObservationIgnored package private(set) var readingSaved: Task<Void, Never>?

    public private(set) var traktHeld: [MergedItem]? {
        didSet { if traktHeld != oldValue { traktIndex = traktHeld.map(WatchlistShelf.Index.init) } }
    }
    public private(set) var traktIndex: WatchlistShelf.Index?
    public private(set) var traktHeldComplete = false
    @ObservationIgnored private var traktFolderMatches: [GridKind: (items: [MergedItem], loadedAt: Date)] = [:]

    public var spotlightLists: [[MergedItem]] {
        let roots: [GridKind] = [.movies, .shows, .collections, .favorites]
        let savedOrLive = roots.compactMap { live($0) ?? spotlightDisk[$0] }
        return savedOrLive + grids.filter { !roots.contains($0.key) }
            .sorted { $0.key.title < $1.key.title }.map { $0.value.all }
    }

    public var spotlightInventory: [String: Set<String>] {
        var found: [String: Set<String>] = [:]
        for kind: GridKind in [.movies, .shows, .collections] {
            guard let coverage = grids[kind]?.spotlightCoverage, let type = kind.types.first else { continue }
            found[type.rawValue] = coverage
        }
        return found
    }
    /// Explore's Library side and which side shows, kept while the app runs.
    public let explore = ExploreLibraryModel()
    private let defaults: UserDefaults
    private let cache: HomeCache
    public init(defaults: UserDefaults = .standard, cache: HomeCache = HomeCache(), now: @escaping @Sendable () -> Date = { Date() }) {
        self.defaults = defaults; self.cache = cache; self.now = now
        lists = LibraryPlaylists(now: now)
        liveTV = LiveTVModel(now: now)
    }
    public func replaceServers(_ servers: [SignedInServer]) {
        let changed = GridRules.accountIDs(self.servers) != GridRules.accountIDs(servers)
        self.servers = servers; revision += 1
        traktHeldComplete = false
        traktFolderMatches = [:]
        for grid in Array(grids.values) + Array(favoriteGrids.values) { grid.invalidate(forget: changed) }
        if changed {
            traktHeld = nil
            lists = LibraryPlaylists(now: now)
            liveTV = LiveTVModel(now: now)
            explore.forget()
            (spotlightDisk, read) = ([:], [:]); savedListsRead = false
            renewed = []
            // Off the main thread: Home waits for this function at launch, and it read up to eight files.
            readingSaved?.cancel()
            readingSaved = Task(priority: .utility) { [cache, accounts = GridRules.accountIDs(servers)] in
                let saved = await SearchModel.offMain { Self.savedLists(of: accounts, in: cache) }
                // Other people, or other servers, since.
                guard !Task.isCancelled else { return }
                (spotlightDisk, read) = (saved.mapValues(\.list.items), saved)
                savedListsRead = true
                spotlightRevision += 1
            }
        }
    }
    private nonisolated static func savedLists(of accounts: [String], in cache: HomeCache) -> [GridKind: SavedList] {
        var lists: [GridKind: SavedList] = [:]
        for kind: GridKind in [.movies, .shows, .collections, .favorites] {
            guard let name = kind.diskName else { continue }
            lists[kind] = ["touch-\(name)-titles", "touch-\(name)"].lazy.compactMap { name in
                cache.loadList(name, as: GridSnapshot.self).map {
                    SavedList(name: name, list: $0, changed: cache.loadList(name + "-changed", as: Date.self))
                }
            }.first { $0.list.servers == accounts }
        }
        return lists
    }
    /// Something played: every grid asks its servers again the next time it is wanted, the one on screen now, and the
    /// playlists' pages do at once. Fresh for five minutes, Movies showed no bar on the film just left.
    public func played() async {
        for grid in Array(grids.values) + Array(favoriteGrids.values) { grid.invalidate(forget: false) }
        plays += 1
        await lists.loadPages(servers: servers)
    }
    public private(set) var plays = 0
    public func grid(_ kind: GridKind) -> LibraryGridModel {
        if let grid = grids[kind] { return grid }
        let grid = LibraryGridModel(kind: kind, defaults: defaults, cache: cache)
        if let list = read.removeValue(forKey: kind) { grid.open(with: list, for: GridRules.accountIDs(servers)) }
        // Before `spotlightChanged`: a page makes its grid as it is drawn, which may change nothing that is watched.
        grid.seed(GridRules.cut(kind, from: wholeLists(for: kind), by: grid.choice))
        grid.spotlightChanged = { [weak self] in self?.spotlightRevision += 1 }
        grids[kind] = grid
        return grid
    }
    /// Movies and TV Shows, or only Movies for a decade, as they were last whole, this launch or one before: a genre's page
    /// waited for its servers though its titles were here (0.11 s for the first at 60 ms, 0.53 s at 400 ms, measured).
    /// None when one of them was never opened, or is kept by folder: a part of the titles would stay alone on the page
    /// until the servers' list is whole.
    private func wholeLists(for kind: GridKind) -> [MergedItem] {
        var titles: [MergedItem] = []
        for root in [GridKind.movies, .shows] where kind.types.contains(root.types[0]) {
            let list = grids[root].flatMap { $0.loaded ? $0.all : nil } ?? spotlightDisk[root]
            guard let list, !list.contains(where: GridRules.isFolder) else { return [] }
            titles += list
        }
        return titles
    }
    public func favoriteGrid(_ filter: FavoriteFilter) -> LibraryGridModel {
        if filter == .all { return grid(.favorites) }
        if let grid = favoriteGrids[filter] { return grid }
        let model = LibraryGridModel(kind: .favorites, fixedFavoriteFilter: filter, defaults: defaults, cache: cache)
        model.seed(grid(.favorites).all)
        favoriteGrids[filter] = model
        return model
    }
    public func playlist(_ playlist: ItemCopy) -> LibraryPlaylistModel { lists.page(playlist) }
    /// The movies and shows the grids already hold, and Home's newest, for Search to answer from as it is typed; nil
    /// while none are.
    public func heldForSearch(home: HomeSnapshot?) -> [MergedItem]? {
        LibrarySearchModel.held(movies: grids[.movies]?.all, shows: grids[.shows]?.all, home: home)
    }
    /// The same for a text being typed, with what the lists showed in an earlier launch until their pages have asked again:
    /// the first searches after a launch knew Home's newest alone, and every other film waited for the servers.
    public func heldWhileTyping(home: HomeSnapshot?) -> [MergedItem]? {
        LibrarySearchModel.held(
            movies: live(.movies) ?? spotlightDisk[.movies], shows: live(.shows) ?? spotlightDisk[.shows], home: home)
    }
    private func live(_ kind: GridKind) -> [MergedItem]? {
        grids[kind].flatMap { $0.loaded || !$0.all.isEmpty ? $0.all : nil }
    }
    /// What a search found on those older lists alone: one question to each server, once for each copy. One its server has no
    /// more leaves them, and the others come as they are now. The Mac asks for both lists whole at the first letter; on a
    /// phone's line that is two megabytes for 1,500 films.
    public func renew(_ titles: [MergedItem], failing: Set<String>) async {
        let kinds = [GridKind.movies, .shows].filter { live($0) == nil && spotlightDisk[$0] != nil }
        guard !kinds.isEmpty else { return }
        let revision = revision
        let fresh = await withTaskGroup(of: [[String]: BaseItem?].self) { group in
            for server in servers where !failing.contains(server.id) {
                let ids = titles.flatMap(\.copies)
                    .filter { $0.serverID == server.id && !renewed.contains([server.id, $0.item.id]) }.map(\.item.id)
                guard !ids.isEmpty else { continue }
                group.addTask {
                    guard let items = try? await server.client.items(ids: ids) else { return [:] }
                    let gone = Dictionary(ids.map { ([server.id, $0], BaseItem?.none) }, uniquingKeysWith: { $1 })
                    return gone.merging(items.map { ([server.id, $0.id], $0) }, uniquingKeysWith: { $1 })
                }
            }
            var fresh: [[String]: BaseItem?] = [:]
            for await answer in group { fresh.merge(answer, uniquingKeysWith: { $1 }) }
            return fresh
        }
        // Other people, or other servers, since; or no server answered.
        guard self.revision == revision, !fresh.isEmpty else { return }
        renewed.formUnion(fresh.keys)
        let asked = Set(titles.map(\.id))
        for kind in kinds {
            spotlightDisk[kind] = spotlightDisk[kind]?.compactMap { title in
                guard asked.contains(title.id) else { return title }
                let copies = title.copies.compactMap { copy in
                    guard let now = fresh[[copy.serverID, copy.item.id]] else { return copy }
                    return now.map { ItemCopy(serverID: copy.serverID, item: $0) }
                }
                return copies.isEmpty ? nil : MergedItem(id: title.id, copies: copies)
            }
        }
        // One that is gone leaves the system's search too.
        if fresh.values.contains(where: { $0 == nil }) { spotlightRevision += 1 }
    }
    /// Match Trakt titles by outside IDs against the full Movies and TV Shows grids.
    public func loadTraktLibrary(failing: Set<String>, force: Bool = false) async {
        let revision = revision
        let servers = servers
        var held: [MergedItem] = []
        var complete = !servers.isEmpty && failing.isEmpty
        for kind in [GridKind.movies, .shows] {
            let grid = grid(kind)
            if grid.showsFolders == true {
                if !force, failing.isEmpty, let cached = traktFolderMatches[kind],
                    now().timeIntervalSince(cached.loadedAt) < GridRules.freshFor {
                    held += cached.items
                    continue
                }
                let (items, whole) = await GridBuilder.titles(kind, servers: servers, failing: failing)
                guard !Task.isCancelled, self.revision == revision else { return }
                held += items
                traktFolderMatches[kind] = whole ? (items, now()) : nil
                complete = complete && whole
            } else {
                await grid.load(servers: servers, failing: failing, force: force)
                // Before the next kind is asked for: TV Shows came with the last person's servers, and the next one's
                // search found what only the last may see.
                guard !Task.isCancelled, self.revision == revision else { return }
                held += grid.all
                complete = complete && grid.completeTitleLoad
            }
        }
        traktHeld = held
        traktHeldComplete = complete
    }
    public func loadPlaylists(failing: Set<String>) async { await lists.load(servers: servers, failing: failing) }
    public func loadPlaylistsOnce(failing: Set<String>, renewing: Bool = false) async {
        await lists.loadOnce(servers: servers, failing: failing, renewing: renewing)
    }
    public func playlistRows(for item: MergedItem) -> [PagePlaylistRow] { lists.rows(for: item, servers: servers) }
    public func add(_ row: PagePlaylistRow) async -> PlaylistAdd { await lists.add(row, servers: servers) }
    public func rename(_ playlist: ItemCopy, to name: String, failing: Set<String>) async -> Bool {
        await lists.rename(playlist, to: name, servers: servers, failing: failing)
    }
    public func delete(_ playlist: ItemCopy, failing: Set<String>) async -> Bool {
        await lists.delete(playlist, servers: servers, failing: failing)
    }
    public func createPlaylist(named name: String, with item: MergedItem, failing: Set<String>) async -> Bool {
        await lists.create(named: name, with: item, servers: servers, failing: failing)
    }
}

extension PagePlaylistRow {
    /// Each playlist on a server that has a copy of the title, named as Library names it.
    public static func rows(for item: MergedItem, playlists: [ItemCopy], servers: [SignedInServer]) -> [PagePlaylistRow] {
        guard ItemMenuRule.playlistTypes.contains(item.representative.type) else { return [] }
        let names = servers.names
        return playlists.compactMap { playlist in
            guard let copy = item.copies.first(where: { $0.serverID == playlist.serverID }) else { return nil }
            return PagePlaylistRow(serverID: playlist.serverID, playlistID: playlist.item.id, itemID: copy.item.id,
                title: PlaylistRules.title(playlist, among: playlists, names: names))
        }
    }
}
