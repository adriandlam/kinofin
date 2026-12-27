import Foundation
import KinofinKit

public struct GridChoice: Codable, Equatable, Sendable {
    public var sort: SortField
    public var ascending: Bool
    public var filter: ItemFilter
    public var availableOn: String?
    public var favoriteFilter: FavoriteFilter
    /// The Genre filter; nil is All Genres. Choices saved before it read as nil.
    public var genre: String?
    /// A library's Show Folders; nil is its own way (`LibraryGridModel.showsFolders`). Movies' and TV Shows' are
    /// `Preferences.folderViews`.
    public var folders: Bool?
    public init(sort: SortField = .dateAdded, ascending: Bool = false, filter: ItemFilter = .all,
        availableOn: String? = nil, favoriteFilter: FavoriteFilter = .all, genre: String? = nil) {
        self.sort = sort; self.ascending = ascending; self.filter = filter
        self.availableOn = availableOn; self.favoriteFilter = favoriteFilter; self.genre = genre
    }
    /// A sort picked from a menu: a new one starts its natural way round, names from A and the rest from the newest, the
    /// best or the longest; the one already on is turned round.
    public mutating func pick(_ field: SortField) {
        ascending = field == sort ? !ascending : field == .title
        sort = field
    }
    /// A filter, a genre or a server narrows the grid: its sort button shows it's on.
    public var narrows: Bool { filter != .all || genre != nil || availableOn != nil }
}

public struct GridChoiceMemory {
    private let defaults: UserDefaults
    private static let key = Preferences.Key.gridChoices.rawValue
    public init(defaults: UserDefaults) { self.defaults = defaults }
    public func read(_ kind: GridKind) -> GridChoice {
        let initial = GridRules.defaultSort(kind)
        var choice = GridChoice(sort: initial.field, ascending: initial.ascending)
        guard let key = kind.memory else { return choice }
        // Where the Mac kept a library's sort before its grids were these: taken out the first time the grid is
        // read, and kept here if nothing is, so the sort a person chose survives the update.
        let old = Preferences(defaults: defaults).takeSort(for: key)
        if let data = defaults.dictionary(forKey: Self.key)?[key] as? Data,
            let saved = try? JSONDecoder().decode(GridChoice.self, from: data) { return saved }
        if let old {
            (choice.sort, choice.ascending) = (old.field, old.ascending)
            write(choice, for: kind)
        }
        return choice
    }
    public func write(_ choice: GridChoice, for kind: GridKind) {
        guard let key = kind.memory else { return }
        var all = defaults.dictionary(forKey: Self.key) ?? [:]
        all[key] = try? JSONEncoder().encode(choice)
        defaults.set(all, forKey: Self.key)
    }
}

/// The sort controls and their choices. A saved server choice can always be cleared.
public struct GridSortChoices {
    public static let sortTitle = "Sort By"
    public static let orderTitle = "Order"
    public static let filterTitle = "Filter"
    public static let genreTitle = "Genre"
    public static let serversTitle = "Available On"
    /// Offered while no server is in reach (`HomeModel.onlyDownloaded`).
    public static let downloadedTitle = String(localized: "Downloaded Only")
    /// Turns that off, on a page with nothing downloaded and a list to show.
    public static func showAllTitle(_ kind: GridKind) -> String {
        switch kind {
        case .movies: String(localized: "Show All Movies")
        case .shows: String(localized: "Show All TV Shows")
        default: String(localized: "Show All")
        }
    }

    public static let sorts = SortField.allCases.map { ($0, $0.title) }
    public static let orders = [(true, "Ascending"), (false, "Descending")]

    public let filters: [(ItemFilter, String)]
    public let favoriteFilters: [(FavoriteFilter, String)]
    public let servers: [(String?, String)]
    /// All Genres, then those the grid's titles have; empty where there are none to pick.
    public let genres: [(String?, String)]

    public init(kind: GridKind, fixedFavorites: Bool = false, servers: [(id: String, name: String)] = [],
        availableOn: String? = nil, genres: [String] = [], genre: String? = nil
    ) {
        filters = kind != .favorites && GridRules.hasFilter(kind) ? GridRules.filters : []
        favoriteFilters = kind == .favorites && !fixedFavorites ? FavoriteFilter.allCases.map { ($0, $0.title) } : []
        // With one server it would change nothing, nor in a library, which is one server's; a choice left from a second
        // server can still be cleared.
        self.servers = servers.count > 1 && kind.library == nil || availableOn != nil
            ? [(nil, "All Servers")] + servers.map { (Optional($0.id), $0.name) } : []
        // The chosen genre stays offered while the grid reloads, so it can always be undone.
        let offered = GridRules.hasGenre(kind) ? GenreRules.merge([genres, [genre].compactMap { $0 }]) : []
        self.genres = offered.isEmpty ? [] : [(nil, "All Genres")] + offered.map { ($0, $0) }
    }
}

extension GridRules {
    public static let filters: [(ItemFilter, String)] = [(.all, "All"), (.unwatched, "Unwatched"), (.favorites, "Favorites")]
    public static func accountIDs(_ servers: [SignedInServer]) -> [String] { servers.map { "\($0.id)/\($0.client.userID ?? "")" } }
    public static func hasFilter(_ kind: GridKind) -> Bool { switch kind { case .collections, .folders, .folder: false; default: true } }
    /// Where browsing by genre lives on the phone, now Search's start no longer lists them.
    public static func hasGenre(_ kind: GridKind) -> Bool { kind == .movies || kind == .shows || kind.library != nil }
    /// The genres a grid's titles have, once each whatever its case, in name order.
    public static func genres(_ items: [MergedItem]) -> [String] {
        GenreRules.merge(items.map { $0.copies.flatMap { $0.item.genres ?? [] } })
    }
    public static func inGenre(_ item: MergedItem, _ genre: String) -> Bool {
        item.copies.contains { $0.item.genres?.contains { $0.caseInsensitiveCompare(genre) == .orderedSame } == true }
    }
    /// A genre's or a decade's titles, cut from the Movies and TV Shows lists already held: shown at once, the count left
    /// blank, until the servers' list is whole. None for any other kind. With Show Folders on those lists hold folders too,
    /// which aren't titles.
    public static func cut(_ kind: GridKind, from held: @autoclosure () -> [MergedItem], by choice: GridChoice)
        -> [MergedItem]
    {
        let titles: [MergedItem]
        switch kind {
        case .genre(let name):
            titles = held().filter { ItemKind.moviesAndSeries.contains($0.representative.type) && inGenre($0, name) }
        case .decade(let start):
            titles = held().filter {
                $0.representative.type == .movie && ($0.representative.productionYear ?? 0) / 10 * 10 == start
            }
        default: return []
        }
        return sorted(titles, by: choice.sort, ascending: choice.ascending)
    }
    public static func isFolder(_ item: MergedItem) -> Bool { ItemKind.folders.contains(item.representative.type) }
    /// Whether a grid's tiles are wide: a poster would cut a home or music video's picture to a strip. A library of
    /// them is known before its titles are, so its tiles don't change shape as those arrive.
    public static func landscape(_ items: [MergedItem], in kind: GridKind? = nil) -> Bool {
        if [.homeVideos, .musicVideos].contains(kind?.library?.collectionType) { return true }
        let titles = items.lazy.filter { !isFolder($0) }
        return !titles.isEmpty && titles.allSatisfy { ItemKind.clips.contains($0.representative.type) }
    }
    /// A grid's folders, in name order whatever its sort: they come before its titles.
    public static func folders(_ items: [MergedItem]) -> [MergedItem] { sorted(items.filter(isFolder), by: .title, ascending: true) }
    /// None for a photo album: it counts the photos, which don't show here.
    public static func folderCount(_ item: MergedItem) -> Int? {
        if item.representative.type == .photoAlbum { return nil }
        return item.copies.compactMap { $0.item.recursiveItemCount ?? $0.item.childCount }.max()
    }
    /// What a grid asks the servers for: Movies and TV Shows as their libraries' folders when Show Folders is on, and a
    /// library as its own, else every title in them.
    public static func sourceKind(_ kind: GridKind, folders: Bool = true) -> GridKind {
        guard folders else { return kind }
        if case .library(let library) = kind { return .folder(MergedItem(library)) }
        return folderType(kind).map(GridKind.folders) ?? kind
    }
    /// The library kind Show Folders is kept under (`Preferences.folderViews`): Movies' and TV Shows' only.
    public static func folderType(_ kind: GridKind) -> CollectionKind? {
        switch kind {
        case .movies: .movies
        case .shows: .tvShows
        default: nil
        }
    }
}
