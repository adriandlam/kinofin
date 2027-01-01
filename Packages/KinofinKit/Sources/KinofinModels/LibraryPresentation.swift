import Foundation
import KinofinKit

public struct LibraryLink: Identifiable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case movies, shows, liveTV, collections, favorites, playlists, genres, libraries, downloads, discover, watchlist
    }

    // Library's three groups (owner, 2026-12-14). A saved order can rearrange rows within a group.
    public enum Group: String, CaseIterable, Sendable {
        case discovery, catalog, personal

        public var kinds: [Kind] {
            switch self {
            case .discovery: [.discover]
            case .catalog: [.movies, .shows, .liveTV, .collections, .genres, .libraries]
            case .personal: [.watchlist, .favorites, .playlists]
            }
        }

        /// `hasLibraries`: `ServerLibraries.isOffered`. `hasLiveTV`: `HomeModel.liveTVServers` has one.
        public func rows(
            hasSeerr: Bool, hasTrakt: Bool, hasLibraries: Bool = false, hasLiveTV: Bool = false, order: [String] = [],
            hidden: Set<String> = []
        ) -> [Kind] {
            let available = kinds.filter { kind in
                (kind != .discover || hasSeerr) && (kind != .watchlist || hasTrakt)
                    && (kind != .libraries || hasLibraries) && (kind != .liveTV || hasLiveTV)
                    && !hidden.contains(kind.rawValue)
            }
            return LibraryLink.ordered(available, by: order)
        }
    }

    public let kind: Kind
    public var id: Kind { kind }
    public var title: String {
        switch kind {
        case .movies: "Movies"
        case .shows: "TV Shows"
        case .liveTV: String(localized: "Live TV")
        case .collections: "Collections"
        case .favorites: "Favorites"
        case .playlists: "Playlists"
        case .genres: "Genres"
        case .libraries: "Libraries"
        case .downloads: "Downloads"
        case .discover: "Discover"
        case .watchlist: "Watchlist"
        }
    }
    public var symbol: String {
        switch kind {
        case .movies: "film"
        case .shows: "tv"
        case .liveTV: "antenna.radiowaves.left.and.right"
        case .collections: "rectangle.stack"
        case .favorites: "heart"
        case .playlists: "list.and.film"
        case .genres: "square.grid.2x2"
        case .libraries: "books.vertical"
        case .downloads: "arrow.down.circle"
        case .discover: "sparkles"
        case .watchlist: "bookmark"
        }
    }
    public init(_ kind: Kind) { self.kind = kind }

    /// Rows absent from the saved order follow in their default order. Obsolete keys have no matching row.
    public static func ordered(_ kinds: [Kind], by saved: [String]) -> [Kind] {
        let rank = Dictionary(saved.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        return kinds.enumerated()
            .sorted { (rank[$0.element.rawValue] ?? .max, $0.offset) < (rank[$1.element.rawValue] ?? .max, $1.offset) }
            .map(\.element)
    }

    /// Keep hidden and disconnected rows in their slots when the visible rows are dragged.
    public static func moving(_ kinds: [Kind], in group: Group, from: IndexSet, to: Int, saved: [String]) -> [String] {
        guard !from.isEmpty else { return saved }
        let moved = from.map { kinds[$0] }
        var rows = kinds.enumerated().filter { !from.contains($0.offset) }.map(\.element)
        rows.insert(contentsOf: moved, at: to - from.filter { $0 < to }.count)
        var reordered = rows.makeIterator()
        let keys = ordered(group.kinds, by: saved).map { kind in
            (kinds.contains(kind) ? reordered.next() ?? kind : kind).rawValue
        }
        return saved.filter { !keys.contains($0) } + keys
    }

    public var grid: GridKind? {
        switch kind {
        case .movies: .movies
        case .shows: .shows
        case .collections: .collections
        case .favorites: .favorites
        default: nil
        }
    }
}

/// What it shows is worked out where it is drawn: a grid makes one for every title at each draw, and shows thirty.
public struct LibraryPoster: Identifiable, Equatable, Sendable {
    public let item: MergedItem
    private let servers: [SignedInServer], down: Set<String>, saved: Set<String>
    public var id: String { item.id }
    public var title: String { item.title }
    /// The year, as the Mac's poster says it: a show's ChildCount counts Specials as a season, so "4 Seasons" for three.
    public var detail: String { LibraryWords.tileLine(item) }
    public var picture: URLRequest? { HomeWords.cover(item: item, servers: servers, down: down) }
    public var progress: Double { PageRules.tileProgress(item) }
    public var watched: Bool { PageRules.tileIsWatched(item) }
    public var dimmed: Bool { Reachability.dimmed(item, down: down, saved: saved) }
    public var accessibilityLabel: String {
        // A video's line has it already.
        let clip = ItemKind.clips.contains(item.representative.type)
        let detail = detail
        let state = watched ? "Watched" : clip ? nil : PageRules.watchBar(started: item, isShow: false)?.timeLeft
        return [title, detail.isEmpty ? nil : detail, state, dimmed ? "Server Unavailable" : nil]
            .compactMap { $0 }.joined(separator: ", ")
    }
    /// `saved`: this device's finished downloads (`TouchDownloads.savedIDs`), which play while their servers are away.
    public init(_ item: MergedItem, servers: [SignedInServer], down: Set<String>, saved: Set<String> = []) {
        (self.item, self.servers, self.down, self.saved) = (item, servers, down, saved)
    }
    /// Whether they show the same: the rest is the item's own, and the picture has its server's address. That is made only
    /// where the servers aren't the same, as SwiftUI compares a whole library this way.
    public static func == (a: Self, b: Self) -> Bool {
        a.item == b.item && a.dimmed == b.dimmed
            && (a.down == b.down && a.servers.areAsked(as: b.servers) || a.picture == b.picture)
    }
}

public struct LibraryPresentation: Equatable, Sendable {
    public let recent: [LibraryPoster]?

    /// `onlyDownloaded`: with no server in reach (`HomeModel.onlyDownloaded`).
    public init(snapshot: HomeSnapshot?, servers: [SignedInServer], down: Set<String>,
        visibility: LibraryVisibility = LibraryVisibility(), hideWatched: Bool = false, saved: Set<String> = [], onlyDownloaded: Bool = false) {
        recent = snapshot.map { snapshot in
            var seen = Set<String>()
            let items = GridRules.sorted(visibility.recent(snapshot.recentMovies + snapshot.recentShows, hideWatched: hideWatched), by: .dateAdded, ascending: false)
                .filter { seen.insert($0.id).inserted }
            return items.map { LibraryPoster($0, servers: servers, down: down, saved: saved) }.filter { !onlyDownloaded || !$0.dimmed }
        }
    }

    public static func recentItems(_ posters: [LibraryPoster], choice: GridChoice) -> [MergedItem] {
        let items = posters.map(\.item).filter { GridRules.keeps($0, filter: choice.filter, availableOn: choice.availableOn) }
        return GridRules.sorted(items, by: choice.sort, ascending: choice.ascending)
    }
}

public struct LibraryGridPresentation: Equatable, Sendable {
    public let kind: GridKind
    public let choice: GridChoice
    public let posters: [LibraryPoster]
    public let backdrop: URLRequest?
    /// Wide tiles (`GridRules.landscape`).
    public let landscape: Bool
    public let folders: [MergedItem]
    public let loaded: Bool
    public let failed: Bool
    /// Not every server answered, so titles may be missing: one line over the posters.
    public let note: String?
    /// It has titles, all of them in libraries hidden in Settings.
    private var hidden = false
    /// The loaded count and every choice that narrows the grid, so a short grid says why.
    public let subtitle: String
    /// Favorites' own Movies and TV Shows say so: under those names alone they passed for Library's.
    public var title: String {
        kind == .favorites && choice.favoriteFilter != .all ? "Favorite \(choice.favoriteFilter.title)" : kind.title
    }
    public var movies: [LibraryPoster] { posters.filter { $0.item.representative.type == .movie } }
    public var shows: [LibraryPoster] { posters.filter { $0.item.representative.type == .series } }
    public var isCollection: Bool { if case .collection = kind { true } else { false } }
    public var isFavorites: Bool { kind == .favorites }
    public var hasFilter: Bool { GridRules.hasFilter(kind) }
    /// The genre chosen, under the title.
    public var genre: String? { GridRules.hasGenre(kind) ? choice.genre : nil }
    public var emptyTitle: String {
        if kind == .favorites || choice.filter == .favorites { return "No Favorites" }
        if choice.filter == .unwatched { return "Nothing Unwatched" }
        if let genre { return "Nothing in \(genre)" }
        return choice.availableOn == nil ? "No \(kind.noun)" : "No \(kind.noun) on This Server"
    }
    /// Under the empty title: what would fill it.
    public var emptyDetail: String {
        // Jellyfin has one kind of library for home videos and for photos.
        if choice.filter == .all, genre == nil, kind.library?.collectionType == .homeVideos || kind.isPhotoAlbum {
            return EmptyStateWords.photos
        }
        if hidden, choice.filter == .all, choice.favoriteFilter == .all, genre == nil, choice.availableOn == nil {
            return EmptyStateWords.hidden
        }
        return EmptyStateWords.grid(favorites: kind == .favorites || choice.filter == .favorites,
            filtered: choice.filter != .all || genre != nil, server: choice.availableOn != nil)
    }
    /// The count, the years it spans and its length, set apart on the line as a page's facts are.
    public var collectionFacts: [String] {
        // Nothing while it loads, not "0 Movies"; "Titles" when a collection holds more than movies.
        guard !posters.isEmpty else { return [] }
        let count = posters.count
        let noun = posters.allSatisfy { $0.item.representative.type == .movie } ? (count == 1 ? "Movie" : "Movies") : (count == 1 ? "Title" : "Titles")
        let years = posters.compactMap { $0.item.year }.sorted()
        let span = years.first.flatMap { first in years.last.map { $0 == first ? "\(first)" : "\(first) to \($0)" } }
        return ["\(count) \(noun)", span, LibraryWords.totalRuntime(posters.map(\.item))].compactMap { $0 }
    }
    /// `onlyDownloaded` (`HomeModel.onlyDownloaded`): `items` are. With none, the page says which servers are away.
    public init(
        kind: GridKind, choice: GridChoice, items: [MergedItem], servers: [SignedInServer], down: Set<String>,
        loaded: Bool = true, failed: Bool = false, partial: Bool = false, saved: Set<String> = [],
        onlyDownloaded: Bool = false, hidden: Bool = false
    ) {
        self.hidden = hidden
        let failed = failed || onlyDownloaded && loaded && items.isEmpty, loaded = loaded || onlyDownloaded && !items.isEmpty
        self.kind = kind; self.choice = choice; self.loaded = loaded; self.failed = failed
        note = partial && !failed ? EmptyStateWords.incomplete : nil
        let filter = choice.filter == .all ? nil : GridRules.filters.first { $0.0 == choice.filter }?.1
        // A library says whose it is, where there are several servers: two can have one of the same name.
        let on = kind.library.map { servers.count > 1 ? $0.serverID : nil } ?? choice.availableOn
        let server = on.flatMap { id in servers.first { $0.id == id }?.name }
        // Count what made it through the filters, including folder rows. A collection already has its own count.
        let count: String?
        // Its own, else the first of its titles that has one: few have their own, and the page opened with a third of the
        // screen empty. Once all titles are in, so a later page of them doesn't bring another.
        if case .collection(let item) = kind {
            count = nil
            backdrop = ([item] + (loaded ? items : [])).lazy
                .compactMap { HomeWords.picture(item: $0, kind: .backdrop, servers: servers, width: 1600, down: down) }.first
        } else {
            count = loaded && (!failed || !items.isEmpty) ? LibraryWords.items(items.count) : nil
            backdrop = nil
        }
        subtitle = CaptionFacts([count, onlyDownloaded && !items.isEmpty ? Self.downloaded : nil, filter,
            GridRules.hasGenre(kind) ? choice.genre : nil, server]).text
        folders = GridRules.folders(items)
        landscape = GridRules.landscape(items, in: kind)
        posters = items.filter { !GridRules.isFolder($0) }.map { LibraryPoster($0, servers: servers, down: down, saved: saved) }
    }

    public init(recent: [LibraryPoster]?, choice: GridChoice, servers: [SignedInServer], down: Set<String>, saved: Set<String> = [],
        onlyDownloaded: Bool = false) {
        self.init(kind: .recentlyAdded, choice: choice, items: LibraryPresentation.recentItems(recent ?? [], choice: choice),
            servers: servers, down: down, loaded: recent != nil, saved: saved, onlyDownloaded: onlyDownloaded)
    }

    /// Beside the count, as a filter is.
    public static let downloaded = "Downloaded"
}

public struct LibraryPlaylistRow: Equatable, Identifiable, Sendable {
    public let playlist: ItemCopy
    public let title: String
    public let caption: CaptionFacts
    public var detail: String { caption.text }
    public var id: String { PlaylistRules.key(playlist) }
    public init(_ playlist: ItemCopy, among: [ItemCopy], servers: [SignedInServer]) {
        self.playlist = playlist
        title = PlaylistRules.title(playlist, among: among, names: servers.names)
        let count = playlist.item.childCount.map(LibraryWords.items)
        // The server only where it tells two apart: with one server, or a name that already carries it, it's noise.
        let server = servers.count > 1 && title == playlist.item.name ? servers.first { $0.id == playlist.serverID }?.name : nil
        caption = CaptionFacts([count, server])
    }
}

/// Worked out where it is drawn, as a poster is.
public struct LibraryPlaylistEntry: Equatable, Identifiable, Sendable {
    public let entry: PlaylistEntry
    private let servers: [SignedInServer], episodeArtwork: EpisodeArtwork
    private var base: BaseItem { entry.item.representative }
    private var tile: HomeTile {
        HomeTile(item: entry.item, landscape: true, servers: servers, episodeArtwork: episodeArtwork)
    }
    public var id: String { entry.id }
    /// An episode or a season is named by its show; the kind in words, as Search says it, not Jellyfin's type.
    public var title: String { ItemKind.seriesChildren.contains(base.type) ? base.seriesName ?? base.name : base.name }
    public var detail: String {
        switch base.type {
        case .episode: [Spoilers.number(base), base.name].joined(separator: " ")
        case .season: base.name
        default:
            CaptionFacts([
                [ItemKind.movie: "Movie", .series: "TV Show", .musicVideo: "Music Video", .video: "Video"][base.type],
                base.productionYear.map(String.init),
            ]).text
        }
    }
    /// Started: the time left, as its resume bar and the title page's stills say it.
    public var runtime: String {
        PageRules.watchBar(started: entry.item, isShow: false)?.timeLeft
            ?? LibraryWords.ownRuntime(base).map(EpisodeLabels.runtime) ?? ""
    }
    public var picture: URLRequest? { tile.picture }
    public var progress: Double { tile.progress }
    public var accessibilityLabel: String {
        [title, detail, runtime, tile.watched ? "Watched" : ""].filter { !$0.isEmpty }.joined(separator: ", ")
    }
    public init(_ entry: PlaylistEntry, servers: [SignedInServer], episodeArtwork: EpisodeArtwork = .still) {
        (self.entry, self.servers, self.episodeArtwork) = (entry, servers, episodeArtwork)
    }
    public static func == (a: Self, b: Self) -> Bool {
        a.entry == b.entry
            && (a.episodeArtwork == b.episodeArtwork && a.servers.areAsked(as: b.servers) || a.picture == b.picture)
    }
}

public struct LibraryPlaylistPresentation: Equatable, Sendable {
    public let playlist: ItemCopy
    public let rows: [LibraryPlaylistEntry]
    public let loaded: Bool
    public let failed: Bool
    public let episodeArtwork: EpisodeArtwork
    public var title: String { playlist.item.name }
    /// Before its items arrive: the count the playlist itself carries, or nothing, not "0 Items".
    public var summary: String {
        guard let count = loaded ? rows.count : playlist.item.childCount else { return "" }
        return [LibraryWords.items(count), loaded ? LibraryWords.totalRuntime(rows.map { $0.entry.item }) : nil].compactMap { $0 }.joined(separator: ", ")
    }
    public init(playlist: ItemCopy, entries: [PlaylistEntry], servers: [SignedInServer], loaded: Bool = true, failed: Bool = false,
        episodeArtwork: EpisodeArtwork = .still) {
        self.playlist = playlist; self.loaded = loaded; self.failed = failed; self.episodeArtwork = episodeArtwork
        rows = entries.map { LibraryPlaylistEntry($0, servers: servers, episodeArtwork: episodeArtwork) }
    }

    /// Hide Spoilers: the rows whose stills stay blurred.
    public func spoilerRows(on: Bool, known: [MergedItem]) -> Set<String> {
        rowsAhead(on: on && episodeArtwork == .still, known: known)
    }

    /// The rows whose synopsis stays back, whatever their picture: each episode judged by its show's next one, in this
    /// playlist or on Home (`known`).
    public func rowsAhead(on: Bool, known: [MergedItem]) -> Set<String> {
        guard on else { return [] }
        let next = Spoilers.next(among: rows.map(\.entry.item) + known)
        return Set(rows.filter { row in
            Spoilers.hidden(row.entry.item.representative, next: next(row.entry.item), on: true)
        }.map(\.id))
    }
}

public enum LibraryWords {
    /// A list's size, one wording for Playlists and Trakt Lists: "1 Item", "1,204 Items".
    public static func items(_ count: Int) -> String { count == 1 ? "1 Item" : "\(count.formatted()) Items" }
    public static func totalRuntime(_ items: [MergedItem]) -> String? {
        let ticks = items.reduce(0.0) { $0 + Double(max(ownRuntime($1.representative) ?? 0, 0)) }
        guard ticks > 0 else { return nil }
        return EpisodeLabels.runtime(ticks: ticks >= Double(Int64.max) ? .max : Int64(ticks))
    }
    /// Who a music video is by, else the year.
    public static func tileDetail(_ item: BaseItem) -> String {
        if item.type == .musicVideo, let artists = item.artists, !artists.isEmpty {
            return artists.formatted(.list(type: .and))
        }
        return item.productionYear.map(String.init) ?? ""
    }
    /// The line under a tile's title. A home or music video's also has its length, or what is left of one under way:
    /// few say their year, and a length alone at the line's far end, as Continue Watching has it, read as the next
    /// tile's.
    public static func tileLine(_ item: MergedItem) -> String {
        let base = item.representative
        let length = !ItemKind.clips.contains(base.type) ? nil
            : PageRules.watchBar(started: item, isShow: false)?.timeLeft ?? base.runTimeTicks.map(EpisodeLabels.runtime)
        return CaptionFacts([tileDetail(base), length]).text
    }
    /// A show's or a season's RunTimeTicks is one episode's length, not its own: left out, as Home's hero does.
    static func ownRuntime(_ item: BaseItem) -> Int64? {
        [ItemKind.series, .season].contains(item.type) ? nil : item.runTimeTicks
    }
}
