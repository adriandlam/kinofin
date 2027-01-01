import Foundation
import KinofinKit
import Observation

/// Explore's Library side, on the Mac and the phone alike: every server's genres as tiles, the servers' "Because You
/// Watched" rows, and the movies by decade.
public enum ExploreRules {
    public struct GenreTile: Identifiable, Hashable, Sendable {
        public let name: String
        /// The newest title of the genre with a backdrop; nil draws the plain tile.
        public let art: MergedItem?
        public var id: String { name }
        public init(name: String, art: MergedItem?) { self.name = name; self.art = art }
    }

    public struct Decade: Equatable, Sendable {
        public let label: String
        public let start: Int
        public let items: [MergedItem]
        public init(label: String, start: Int, items: [MergedItem]) { self.label = label; self.start = start; self.items = items }
    }

    public struct Because: Equatable, Sendable {
        public let title: String
        public let items: [MergedItem]
        public init(title: String, items: [MergedItem]) { self.title = title; self.items = items }
    }

    public static let shelfLength = 20
    /// Grey before the title on the Mac; the phone's shelf title says it whole.
    public static let becauseLead = "Because You Watched "

    /// Each genre with the newest title of it that has a backdrop, one no other tile shows while there is one. Those
    /// with the fewest titles choose first: a genre with many can do without the one another has nothing but.
    public static func tiles(_ names: [String], titles: [MergedItem]) -> [GenreTile] {
        // Once through the titles, not once a genre: thousands of movies held the screen up.
        var backed: [String: [MergedItem]] = [:]
        for title in titles where title.representative.backdropImageTags?.isEmpty == false {
            for genre in Set((title.representative.genres ?? []).map { $0.lowercased() }) { backed[genre, default: []].append(title) }
        }
        let found = names.map { backed[$0.lowercased(), default: []] }
        var (tiles, shown) = (names.map { GenreTile(name: $0, art: nil) }, Set<String>())
        for index in names.indices.sorted(by: { (found[$0].count, $0) < (found[$1].count, $1) }) {
            guard let art = found[index].first(where: { !shown.contains($0.id) }) ?? found[index].first else { continue }
            shown.insert(art.id)
            tiles[index] = GenreTile(name: names[index], art: art)
        }
        return tiles
    }

    /// Decades newest first, only those with five titles or more; each keeps the list's order.
    public static func decades(_ movies: [MergedItem]) -> [Decade] {
        let grouped = Dictionary(grouping: movies.filter { $0.year != nil }) { $0.year! / 10 * 10 }
        return grouped.filter { $0.value.count >= 5 }.keys.sorted(by: >).map { start in
            Decade(label: "\(start)s", start: start, items: Array(grouped[start]!.prefix(shelfLength)))
        }
    }

    /// The servers' rows for titles watched lately, one per title however many servers suggest it, at most two.
    /// `movies`: those held already, with every server's copy. A server suggests its own alone, and a film watched on
    /// the other one had no tick here.
    public static func because(_ rows: [(String, [Recommendation])], order: [String], movies: [MergedItem] = []) -> [Because] {
        let held = Dictionary(movies.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var titles: [String] = []
        var lists: [String: [String: [BaseItem]]] = [:]
        for (server, recommendations) in rows {
            for row in recommendations where row.recommendationType == "SimilarToRecentlyPlayed" {
                guard let title = row.baselineItemName, !row.items.isEmpty else { continue }
                if !titles.contains(title) { titles.append(title) }
                lists[title, default: [:]][server] = row.items
            }
        }
        return titles.prefix(2).map { title in
            let perServer = order.compactMap { server in
                lists[title]?[server]?.map { ItemCopy(serverID: server, item: $0) }
            }
            return Because(title: title, items: LibraryMerger.merge(perServer).map { held[$0.id] ?? $0 })
        }
    }

    /// A decade, then a "Because You Watched", in turn, so neither kind sinks to the bottom.
    public static func interleave<Shelf>(_ decades: [Shelf], _ because: [Shelf]) -> [Shelf] {
        (0..<max(decades.count, because.count)).flatMap { i in
            [i < decades.count ? decades[i] : nil, i < because.count ? because[i] : nil].compactMap { $0 }
        }
    }
}

/// The phone's Explore: the Library side's lists, kept while the app runs, and which side is showing.
@MainActor @Observable public final class ExploreLibraryModel {
    public enum Mode: Hashable, Sendable { case library, discover }
    /// Remembered for the session: Explore opens on the side last chosen.
    public var mode = Mode.library
    /// Nil until the first load lands: the tiles show their layout, redacted.
    public private(set) var genres: [ExploreRules.GenreTile]?
    /// What the tiles and the decades are cut from: every movie, newest added first, then the newest shows of the genres
    /// no movie shows.
    private var newest: [MergedItem] = []
    private var genreShows: [MergedItem] = []
    /// What the servers said of genres and of the titles watched lately, for cutting the shelves again.
    @ObservationIgnored private var said: (genres: [String], because: [(String, [Recommendation])]) = ([], [])
    /// `newest` is a list this device had saved, as at the Mac's launch: the page asks for the servers' when it is opened.
    @ObservationIgnored private var fromSaved = false
    public private(set) var decades: [ExploreRules.Decade] = []
    public private(set) var becauseYouWatched: [ExploreRules.Because] = []
    /// No server answered and nothing is held.
    public private(set) var failed = false
    @ObservationIgnored private var loadedAt: Date?
    @ObservationIgnored private var loadedFor: [String] = []
    /// A load asked before a switch of person or servers drops what it brings.
    @ObservationIgnored private var ticket = 0
    @ObservationIgnored private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }

    /// The Library side without what hidden libraries hold.
    public struct Shown: Sendable {
        public let genres: [ExploreRules.GenreTile]?
        public let decades: [ExploreRules.Decade]
        public let because: [ExploreRules.Because]
    }
    /// Kept: a page asks each time it is drawn, and thousands of movies are gone through once.
    @ObservationIgnored private var cut: (visibility: LibraryVisibility, names: [String]?, shown: Shown)?

    /// `names`: the genres of the libraries that show (`TouchBrowsePreferences.visibleGenres`), nil until they are known.
    public func shown(_ visibility: LibraryVisibility, genres names: [String]?) -> Shown {
        // Read before the kept one is handed out: a page that never read them isn't drawn again when they load.
        let (genres, decades, because) = (genres, decades, becauseYouWatched)
        guard !visibility.hidden.isEmpty else { return Shown(genres: genres, decades: decades, because: because) }
        if let cut, cut.visibility == visibility, cut.names == names { return cut.shown }
        // Newest first by the copies that show: one that had just come to a hidden library put its film in front.
        let movies = GridRules.sorted(visibility.items(newest), by: .dateAdded, ascending: false)
        let titles = Set(movies.map(\.title))
        let shown = Shown(
            genres: genres == nil ? nil : names.map { ExploreRules.tiles($0, titles: movies + visibility.items(genreShows)) },
            decades: decades.isEmpty ? [] : ExploreRules.decades(movies),
            because: because.compactMap { row in
                let items = visibility.items(row.items)
                return titles.contains(row.title) && !items.isEmpty ? ExploreRules.Because(title: row.title, items: items) : nil
            })
        cut = (visibility, names, shown)
        return shown
    }

    /// Another person or other servers: what was shown is theirs, so it goes at once.
    public func forget() {
        ticket += 1
        cut = nil
        genres = nil; newest = []; genreShows = []; decades = []; becauseYouWatched = []; failed = false; loadedAt = nil; loadedFor = []
        (said, fromSaved) = (([], []), false)
    }

    /// Asked again only once what it holds is as old as a grid's list, or on a pull. `movies`: Library's Movies grid,
    /// whose list the decades and the tiles' art come from, newest added first whatever the grid's own sort. `holding`: the
    /// Mac's launch and the iPhone's page, which cut them from the list saved here when that will do
    /// (`LibraryGridModel.load`); the page then asks for the servers' (`renew`).
    public func load(servers: [SignedInServer], failing: Set<String>, movies: LibraryGridModel, force: Bool = false,
        holding named: [MergedItem]? = nil) async {
        guard !servers.isEmpty else { return }
        let accounts = GridRules.accountIDs(servers)
        if !force, accounts == loadedFor, let loadedAt, now().timeIntervalSince(loadedAt) < GridRules.freshFor {
            if named == nil { await renew(from: movies, servers: servers, failing: failing) }
            return
        }
        ticket += 1
        let asked = ticket
        let clients = servers.filter { !failing.contains($0.id) }.map { ($0.id, $0.client) }
        // nil for a server that didn't answer.
        let names = clients.map { _, client in Task { try? await client.genres(types: ItemKind.moviesAndSeries) } }
        let rows = clients.map { _, client in
            Task { (try? await client.recommendations(limit: ExploreRules.shelfLength)) ?? [] }
        }
        // A list held is used as it is and asked for again behind, as on the Mac; a pull waits for the fresh one.
        if movies.loaded && !force { Task { await movies.load(servers: servers, failing: failing, holding: named) } }
        else { await movies.load(servers: servers, failing: failing, force: force, holding: named) }
        let apart = await Self.apart(movies, servers: servers, failing: failing)
        let held = genres != nil
        /// The tiles, which need only the genres, then the shelves. The rows of titles watched lately take a server 0.4 s,
        /// and 2.7 where it has many movies (measured), and the tiles waited for those too.
        func show(_ found: [(place: Int, answer: [String]?)]) async {
            let there = found.filter { $0.answer != nil }.map(\.place).sorted()
            let all = GridRules.sorted(apart ?? movies.all, by: .dateAdded, ascending: false)
            let genreNames = GenreRules.merge(found.compactMap(\.answer))
            let bare = ExploreRules.tiles(genreNames, titles: all).filter { $0.art == nil }.map(\.name)
            let shows = await Self.shows(of: bare, clients: there.map { clients[$0] })
            guard asked == ticket, !Task.isCancelled else { return }
            (genreShows, fromSaved) = (shows, apart == nil && movies.isSaved)
            said.genres = genreNames
            cutTiles(from: all)
            failed = false
            // In the servers' order, not the order they answered in, so the same two shelves show on every load.
            var because: [(String, [Recommendation])] = []
            for place in there { because.append((clients[place].0, await rows[place].value)) }
            guard asked == ticket else { return }
            said.because = because
            cutShelves()
        }
        // One that is asleep held the page up for ten seconds. With nothing on it yet, the others don't wait for that one.
        let found = await answers(
            to: names.map { name in { @Sendable in await name.value } }, patience: PageBuilder.patience,
            enough: { $0 != nil }, late: { if !held { await show($0) } })
        guard asked == ticket else { return }
        let whole = !clients.isEmpty && !found.contains { $0.answer == nil }
        if found.allSatisfy({ $0.answer == nil }) {
            // Nobody answered: what is held stays; with nothing held, the page says the servers can't be reached.
            if genres == nil { failed = true }
            return
        }
        // A server that didn't answer: the tiles held stay whole, and are asked for again on the next visit.
        if held, !whole { return }
        // Shown before or not: whoever answered last, `late` wasn't told of.
        await show(found)
        // The page was left: what it had asked for itself may be missing, and is asked for again.
        guard asked == ticket, !Task.isCancelled else { return }
        loadedFor = accounts
        // A server skipped as down isn't in it: asked again on the next visit, as a grid is.
        loadedAt = whole && clients.count == servers.count ? now() : nil
        if named == nil { await renew(from: movies, servers: servers, failing: failing) }
    }

    private func cutTiles(from all: [MergedItem]) {
        cut = nil
        newest = all
        genres = ExploreRules.tiles(said.genres, titles: all + genreShows)
    }

    /// Together: the Because rows landing later pushed in between shelves already up.
    private func cutShelves() {
        cut = nil
        decades = ExploreRules.decades(newest)
        becauseYouWatched = ExploreRules.because(said.because, order: said.because.map(\.0), movies: newest)
    }

    /// The page is open on shelves cut from a saved list: they are cut again once the servers' is in, if it says anything
    /// else.
    public func renew(from movies: LibraryGridModel, servers: [SignedInServer], failing: Set<String>) async {
        guard fromSaved else { return }
        let asked = ticket
        await movies.load(servers: servers, failing: failing)
        let apart = await Self.apart(movies, servers: servers, failing: failing)
        guard asked == ticket, fromSaved, !movies.isSaved else { return }
        fromSaved = false
        let all = GridRules.sorted(apart ?? movies.all, by: .dateAdded, ascending: false)
        if all != newest {
            cutTiles(from: all)
            cutShelves()
        }
    }

    /// Show Folders has the grid hold folders: the movies are asked for apart, as Trakt's lists ask.
    private static func apart(_ movies: LibraryGridModel, servers: [SignedInServer], failing: Set<String>) async -> [MergedItem]? {
        movies.showsFolders == true ? await GridBuilder.titles(.movies, servers: servers, failing: failing).items : nil
    }
}

extension ExploreLibraryModel {
    /// One request a server, only for the genres no movie has a picture for.
    private static func shows(of genres: [String], clients: [(String, JellyfinClient)]) async -> [MergedItem] {
        guard !genres.isEmpty else { return [] }
        let query = ItemQuery(types: [.series], limit: 100, genres: genres)
        let found = await withTaskGroup(of: (String, [BaseItem]).self) { group in
            for (server, client) in clients { group.addTask { (server, (try? await client.items(query).items) ?? []) } }
            var found: [String: [BaseItem]] = [:]
            for await (server, items) in group { found[server] = items }
            return found
        }
        return GridRules.sorted(LibraryMerger.merge(clients.map { server, _ in
            (found[server] ?? []).map { ItemCopy(serverID: server, item: $0) }
        }), by: .dateAdded, ascending: false)
    }
}

/// What the phone's Explore draws from the model: the tiles' and posters' pictures, and the shelves in the Mac's order.
public struct ExplorePresentation: Equatable, Sendable {
    public enum State: Equatable, Sendable { case loading, ready, empty, unreachable }

    public struct Genre: Identifiable, Equatable, Sendable {
        public let name: String
        public let picture: URLRequest?
        public var id: String { name }
    }

    public struct Shelf: Identifiable, Equatable, Sendable {
        public enum Kind: Hashable, Sendable { case decade(Int), because(String) }
        public let kind: Kind
        /// "From the 2010s", "Because You Watched Low Tide": the decade's as its grid page names it.
        public let title: String
        public let posters: [LibraryPoster]
        public var id: Kind { kind }
    }

    public let state: State
    public let genres: [Genre]
    public let shelves: [Shelf]

    public init(genres: [ExploreRules.GenreTile]?, decades: [ExploreRules.Decade], because: [ExploreRules.Because], failed: Bool,
        allServersDown: Bool, servers: [SignedInServer], down: Set<String>, saved: Set<String> = [], project: (MergedItem) -> MergedItem = { $0 }) {
        self.genres = (genres ?? []).map { tile in
            Genre(name: tile.name, picture: tile.art.flatMap { HomeWords.picture(item: $0, kind: .backdrop, servers: servers, width: 800, down: down) })
        }
        let decadeShelves = decades.map { decade in
            Shelf(kind: .decade(decade.start), title: GridKind.decade(decade.start).title,
                posters: decade.items.map { LibraryPoster(project($0), servers: servers, down: down, saved: saved) })
        }
        let becauseShelves = because.map { row in
            Shelf(kind: .because(row.title), title: ExploreRules.becauseLead + row.title,
                posters: row.items.map { LibraryPoster(project($0), servers: servers, down: down, saved: saved) })
        }
        // A title on two shelves shows on the first only, as Discover's do.
        shelves = ShelvesOnce.apply(ExploreRules.interleave(decadeShelves, becauseShelves).map { ($0, $0.posters) }) { $0.id }
            .map { Shelf(kind: $0.0.kind, title: $0.0.title, posters: $0.1) }
        if allServersDown || (failed && genres == nil) { state = .unreachable }
        else if genres == nil { state = .loading }
        else { state = self.genres.isEmpty && shelves.isEmpty ? .empty : .ready }
    }

    /// Under "Nothing to Explore": what fills the page.
    public static let emptyTitle = "Nothing to Explore Yet"
    public static let emptyDetail = "Genres and shelves of movies appear here once your servers have titles."

    public static let becauseSubtitle = ExploreRules.becauseLead.trimmingCharacters(in: .whitespaces)

    /// A "Because You Watched" shelf's own page: every title on it, in Library's grid.
    public static func becausePage(_ row: ExploreRules.Because, servers: [SignedInServer], down: Set<String> = [],
        saved: Set<String> = []) -> HomeShelfPage {
        // The film's name is the page's title; the lead stands under it (`becauseSubtitle`), or the two were cut short.
        HomeShelfPage(title: row.title, key: "because/\(row.title)", items: row.items, servers: servers,
            down: down, saved: saved,
            emptyDetail: "Titles like ones you watched lately appear here.")
    }
}
