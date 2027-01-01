import Foundation
import KinofinKit

public enum GridKind: Hashable, Sendable {
    case movies, shows, collections, favorites
    /// The titles already in Home's recent snapshot. The iPhone's and iPad's: the Mac has no such grid.
    case recentlyAdded
    /// One collection's titles: each server that has it lists its own members, merged.
    case collection(MergedItem)
    /// Explore's See All: a genre's titles, or a decade's movies.
    case genre(String)
    case decade(Int)
    /// What a person is in, on each server that knows them.
    case person(MergedItem)
    /// Movies or TV Shows by their folders on disk (Show Folders): what is directly in each library of that kind on
    /// each server. What their grids ask for then (`GridRules.sourceKind`), not a page of its own.
    case folders(CollectionKind)
    /// What is directly in one folder, on each server that has it.
    case folder(MergedItem)
    /// Everything in one library of one server, from the Libraries page (`ServerLibraries`).
    case library(ItemCopy)

    /// The name its sort is remembered under; nil for the grids whose order is their own.
    public var memory: String? {
        switch self {
        case .movies: "movies"
        case .shows: "shows"
        case .library(let library): "library/\(library.serverID)/\(library.item.id)"
        default: nil
        }
    }

    /// The library it shows.
    public var library: BaseItem? { if case .library(let library) = self { library.item } else { nil } }
    /// That library's server: what is opened there plays from it (`CopyRule.playFrom`).
    public var libraryServer: String? { if case .library(let library) = self { library.serverID } else { nil } }
    /// Where a home video library's pictures are; `noun` and an empty page's words are about its videos.
    var isPhotoAlbum: Bool {
        if case .folder(let folder) = self { folder.representative.type == .photoAlbum } else { false }
    }

    /// The file a sidebar grid's list is kept in between launches; nil for the grids that aren't kept.
    public var diskName: String? {
        switch self {
        case .movies: "movies"
        case .shows: "shows"
        case .collections: "collections"
        case .favorites: "favorites"
        case .folders(let type): "folders-\(type.rawValue)"
        default: nil
        }
    }

    public var title: String {
        switch self {
        case .movies: "Movies"
        case .shows: "TV Shows"
        case .collections: "Collections"
        case .favorites: "Favorites"
        case .recentlyAdded: "Recently Added"
        case .collection(let box): box.title
        case .genre(let name): name
        case .decade(let start): "From the \(start)s"
        case .person(let person): person.title
        case .folders(let type): type == .movies ? "Movies" : "TV Shows"
        case .folder(let folder): folder.title
        case .library(let library): library.item.name
        }
    }

    /// What the titles in it are called: "No Movies", and over those beside its folders. "Titles" where they can be of
    /// more than one kind.
    public var noun: String {
        switch self {
        case .folder where isPhotoAlbum: "Videos"
        case .person, .genre, .decade, .folder, .collection: "Titles"
        case .library(let library):
            switch library.item.collectionType {
            case .movies: Self.movies.title
            case .tvShows: Self.shows.title
            case .homeVideos, .musicVideos: "Videos"
            default: "Titles"
            }
        default: title
        }
    }

    public var types: [ItemKind] {
        switch self {
        case .movies: [.movie]
        case .shows: [.series]
        case .collections: [.boxSet]
        case .favorites, .collection, .genre, .person: ItemKind.moviesAndSeries
        case .recentlyAdded: ItemKind.moviesAndSeries
        case .decade: [.movie]
        case .folders(let type): ItemKind.folderContents.filter { $0 != (type == .movies ? .series : .movie) }
        case .folder: ItemKind.folderContents
        case .library: ItemKind.libraryTitles
        }
    }
}

/// Favorites' own filter, on its title line.
public enum FavoriteFilter: String, Codable, Sendable, Hashable, CaseIterable {
    case all, movies, shows

    public var title: String {
        switch self {
        case .all: "All"
        case .movies: "Movies"
        case .shows: "TV Shows"
        }
    }
}

/// A grid's list as it was saved, for these people and this order.
public struct GridSnapshot: Codable, Sendable {
    public var items: [MergedItem]
    public var servers: [String]
    public var sort: SortField
    public var ascending: Bool
    public var savedAt: Date
    /// When every server was last asked for all of it.
    var wholeAt: Date?
    public init(items: [MergedItem], servers: [String], sort: SortField, ascending: Bool, savedAt: Date) {
        self.items = items; self.servers = servers; self.sort = sort; self.ascending = ascending; self.savedAt = savedAt
    }
}

public enum GridRules {
    public static let freshFor: TimeInterval = 300
    public static let maxTitles = 100_000
    public static let pagesAtOnce = 4
    /// Up to so many films a server is asked for its whole list, and once a week for any: a list that `GridBuilder.renewed`
    /// brings up to date has nothing wrong with it that lasts.
    static let askedWhole = 400
    static let wholeEvery: TimeInterval = 7 * 86_400
    public static func interleave(_ lists: [[ItemCopy]], by field: SortField, ascending: Bool) -> [ItemCopy] {
        var heads = Array(repeating: 0, count: lists.count)
        var out: [ItemCopy] = []
        out.reserveCapacity(lists.reduce(0) { $0 + $1.count })
        while true {
            var best: Int?
            for (i, list) in lists.enumerated() where heads[i] < list.count {
                guard let b = best else {
                    best = i
                    continue
                }
                if precedes(list[heads[i]].item, lists[b][heads[b]].item, field, ascending) { best = i }
            }
            guard let best else { return out }
            out.append(lists[best][heads[best]])
            heads[best] += 1
        }
    }

    /// Missing values sort first ascending and last descending, matching the server's lists.
    public static func precedes(_ a: BaseItem, _ b: BaseItem, _ field: SortField, _ ascending: Bool) -> Bool {
        func ordered<T: Comparable>(_ x: T?, _ y: T?) -> Bool {
            switch (x, y) {
            case let (x?, y?): x != y && (ascending ? x < y : x > y)
            case (nil, .some): ascending
            case (.some, nil): !ascending
            case (nil, nil): false
            }
        }
        switch field {
        case .dateAdded: return ordered(a.dateCreated, b.dateCreated)
        case .title: return ordered(sortName(a), sortName(b))
        case .year: return ordered(a.productionYear, b.productionYear)
        case .rating: return ordered(a.communityRating, b.communityRating)
        case .runtime: return ordered(a.runTimeTicks, b.runTimeTicks)
        }
    }

    /// The server's own sort name, which its list is in the order of: two servers' lists joined by their names went
    /// wrong at the first accented one. Without it, the name much as the server makes it.
    public static func sortName(_ item: BaseItem) -> String { item.sortName ?? sortName(item.name) }

    public static func sortName(_ name: String) -> String {
        let lower = CommandRanking.fold(name)
        for article in ["the ", "a ", "an "] where lower.hasPrefix(article) { return String(lower.dropFirst(article.count)) }
        return lower
    }

    /// `genre`: Movies' and TV Shows' Genre filter.
    public static func keeps(_ item: MergedItem, kind: GridKind? = nil, filter: ItemFilter, availableOn: String?, favoriteFilter: FavoriteFilter = .all,
        genre: String? = nil) -> Bool {
        if let availableOn, !item.copies.contains(where: { $0.serverID == availableOn }) { return false }
        if let genre, !inGenre(item, genre) { return false }
        if kind == .favorites {
            guard item.isFavorite else { return false }
            return switch favoriteFilter {
            case .all: true
            case .movies: item.representative.type == .movie
            case .shows: item.representative.type == .series
            }
        }
        return switch filter {
        case .all: true
        case .unwatched: !item.isPlayed
        case .favorites: item.isFavorite
        }
    }

    public static func query(kind: GridKind, sort: SortField, ascending: Bool) -> ItemQuery {
        switch kind {
        case .genre(let name): ItemQuery(types: kind.types, sortBy: sort, ascending: ascending, genres: [name])
        case .decade(let start): ItemQuery(types: kind.types, sortBy: sort, ascending: ascending, years: Array(start..<start + 10))
        // Only the favourites are asked for; Movies and TV Shows are cut from them here.
        case .favorites: ItemQuery(types: kind.types, sortBy: sort, ascending: ascending, filter: .favorites)
        case .folders, .folder: ItemQuery(types: kind.types, sortBy: sort, ascending: ascending, recursive: false)
        default: ItemQuery(types: kind.types, sortBy: sort, ascending: ascending)
        }
    }

    /// What one server is asked: a collection's, a person's or a folder's titles under that server's own copy of it,
    /// one query per copy it holds. LibraryMerger joins two of one server's items on a
    /// shared TMDB, IMDb or TVDB id, and each one's titles belong on the page.
    public static func queries(for server: String, kind: GridKind, base query: ItemQuery) -> [ItemQuery] {
        switch kind {
        case .collection(let item), .person(let item), .folder(let item):
            item.copies.filter { $0.serverID == server }.map { copy in
                var q = query
                if case .person = kind { q.personIDs = [copy.item.id] } else { q.parentID = copy.item.id }
                return q
            }
        case .library: queries(for: server, kind: sourceKind(kind, folders: true), base: query)
        default: [query]
        }
    }

    /// A list's pages after the first, each as long as all before it together, up to 2,000 titles: the server goes through
    /// its whole library for every page, and 200 at a time took 98 of them and 18 seconds for 19,500 films.
    public static func pages(total: Int, after first: Int) -> [Range<Int>] {
        var pages: [Range<Int>] = [], start = max(first, 1)
        while start < min(total, maxTitles) {
            pages.append(start..<min(start + min(start, 2_000), total, maxTitles))
            start = pages[pages.count - 1].upperBound
        }
        return pages
    }
    /// `held`: the lists of the servers that didn't answer, as `copies(on:in:by:ascending:)` has them.
    public static func merged(_ pages: [String: [Int: [BaseItem]]], sources: [GridSource], held: [[ItemCopy]] = [],
        by field: SortField, ascending: Bool) -> [MergedItem] {
        let lists = sources.map { source in
            (pages[source.key] ?? [:]).sorted { $0.key < $1.key }.flatMap(\.value).map { ItemCopy(serverID: source.server, item: $0) }
        }
        return LibraryMerger.merge([interleave(lists + held, by: field, ascending: ascending)])
    }
    /// One server's titles as a list already held has them, in the order asked for.
    static func copies(on server: String, in items: [MergedItem], by field: SortField, ascending: Bool) -> [ItemCopy] {
        let copies = items.flatMap(\.copies).filter { $0.serverID == server }
        return sorted(copies.map { MergedItem(id: "", copies: [$0]) }, by: field, ascending: ascending).flatMap(\.copies)
    }
    /// In the order of `precedes`; titles it can't tell apart stay as they were.
    public static func sorted(_ items: [MergedItem], by field: SortField, ascending: Bool) -> [MergedItem] {
        switch field {
        // By its newest copy, or oldest first by its oldest, which is where `interleave` has it: a film one server has
        // had for a year came to another today.
        case .dateAdded: sorted(items, ascending: ascending, keys: items.map(ascending ? \.oldestAdded : \.newestAdded))
        case .title: sorted(items, ascending: ascending) { sortName($0) }
        case .year: sorted(items, ascending: ascending, by: \.productionYear)
        case .rating: sorted(items, ascending: ascending, by: \.communityRating)
        case .runtime: sorted(items, ascending: ascending, by: \.runTimeTicks)
        }
    }
    /// Reads each title's key once. Read at every comparison, 1,500 titles took 62,000 reads on the main thread, and a name
    /// that came without its sort name was folded at each.
    package static func sorted<Key: Comparable>(_ items: [MergedItem], ascending: Bool, by key: (BaseItem) -> Key?)
        -> [MergedItem]
    {
        sorted(items, ascending: ascending, keys: items.map { key($0.representative) })
    }
    private static func sorted<Key: Comparable>(_ items: [MergedItem], ascending: Bool, keys: [Key?]) -> [MergedItem] {
        items.indices.sorted { a, b in
            switch (keys[a], keys[b]) {
            case (let x?, let y?) where x < y: ascending
            case (let x?, let y?) where x > y: !ascending
            case (nil, .some): ascending
            case (.some, nil): !ascending
            default: a < b
            }
        }.map { items[$0] }
    }
    /// `item` in its place in `list`, unless the list has it: a title just made a favourite, in a Favorites list
    /// asked for before it was.
    public static func placing(_ item: MergedItem, in list: [MergedItem], by field: SortField, ascending: Bool) -> [MergedItem] {
        guard !list.contains(where: { $0.id == item.id || $0.sharesCopy(with: item) }) else { return list }
        var list = list
        list.insert(item, at: list.firstIndex { precedes(item.representative, $0.representative, field, ascending) } ?? list.endIndex)
        return list
    }
    /// What is left of `list` with no server in reach (`HomeModel.onlyDownloaded`): its titles that are downloaded, and in
    /// Movies, TV Shows and Favorites the downloads it lacks, as it was never asked for, or before they were there.
    /// `downloads`: the files' own titles, marked as they were last known, which the list can be too old for; an episode is
    /// here for its show.
    public static func downloaded(_ downloads: [MergedItem], in list: [MergedItem], kind: GridKind, by field: SortField, ascending: Bool) -> [MergedItem] {
        let titles = downloads + downloads.compactMap(PageRules.show)
        func id(_ copy: ItemCopy) -> String { Download.id(serverID: copy.serverID, itemID: copy.item.id) }
        let saved = Dictionary(
            titles.flatMap(\.copies).map { (id($0), $0.item) }, uniquingKeysWith: { first, _ in first })
        let here = list.filter { $0.copies.contains { saved[id($0)] != nil } }.map { title in
            let copies = title.copies.map {
                ItemCopy(serverID: $0.serverID, item: $0.item.marked(as: saved[id($0)]?.userData))
            }
            return MergedItem(id: title.id, copies: copies)
        }
        let own: ItemKind? =
            switch kind {
            case .movies, .favorites: .movie
            case .shows: .series
            default: nil
            }
        return titles.filter { $0.representative.type == own }
            .reduce(here) { placing($1, in: $0, by: field, ascending: ascending) }
    }
    public static func defaultSort(_ kind: GridKind) -> (field: SortField, ascending: Bool) {
        switch kind {
        case .collections, .folders, .folder: (.title, true)
        case .collection: (.year, true)
        case .person: (.year, false)
        default: (.dateAdded, false)
        }
    }
}

extension SortField {
    public var title: String {
        switch self {
        case .dateAdded: "Date Added"
        case .title: "Title"
        case .year: "Year"
        case .rating: "Rating"
        case .runtime: "Runtime"
        }
    }
}
