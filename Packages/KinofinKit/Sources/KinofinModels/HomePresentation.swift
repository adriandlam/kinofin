import Foundation
import KinofinKit

/// Raw values and IDs are for storage and identity. Titles are shown on screen.
public enum HomeShelfKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case upNext = "Continue Watching", watchlist = "Watchlist", movies = "Recently Added Movies", shows = "Recently Added Shows"
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .upNext: "Continue Watching"
        case .watchlist: "Watchlist"
        case .movies: "Recently Added Movies"
        case .shows: "Recently Added Shows"
        }
    }

    public init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        let name = try value.decode(String.self)
        if name == "Recently Added in TV Shows" { self = .shows }
        // Renamed for the owner, 2026-12-13: Up Next read as "what plays next", not "pick up where you left off".
        else if name == "Up Next" { self = .upNext }
        // Watchlist is Trakt's only, so the name drops "Trakt" (owner, 2026-12-14).
        else if name == "Trakt Watchlist" { self = .watchlist }
        else if let kind = Self(rawValue: name) { self = kind }
        else { throw DecodingError.dataCorruptedError(in: value, debugDescription: "Unknown Home shelf.") }
    }

    public static func visible(snapshot: HomeSnapshot?, watchlistEmpty: Bool?) -> [Self] {
        let empty = [snapshot?.continueWatching.allSatisfy(\.isPlayed), watchlistEmpty, snapshot?.recentMovies.isEmpty, snapshot?.recentShows.isEmpty]
        return zip([Self.upNext, .watchlist, .movies, .shows], empty).compactMap { $0.1 == true ? nil : $0.0 }
    }
}

public struct HomeTile: Equatable, Identifiable, Sendable {
    public let id: String
    public let item: MergedItem?
    public let title: String
    public let detail: String
    public var shelfLine: String { CaptionFacts([detail, trailing]).text }
    public let trailing: String
    public let picture: URLRequest?
    /// The 2:3 poster the shelf's own page shows: an episode's is its show's, as a still would be cropped.
    public let poster: URLRequest?
    public let landscape: Bool
    public let progress: Double
    public var watched: Bool { item.map(PageRules.tileIsWatched) ?? false }
    public let notInLibrary: Bool
    /// Every server with a copy is away and none is downloaded, as in Library's grids.
    public let dimmed: Bool
    /// On the Trakt Watchlist shelf: the title as Trakt has it, for its menu's Remove.
    public private(set) var watchlist: TraktTitle?
    public var accessibilityLabel: String {
        // A poster's bar has no words beside it: the time left is said, as Library's posters say it.
        let left = landscape ? nil : item.flatMap { PageRules.watchBar(started: $0, isShow: false)?.timeLeft }
        return [title, detail, trailing, watched ? "Watched" : left ?? "", dimmed ? "Server Unavailable" : ""].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// The held tile's line: an episode's number, or the year of a title no server has. Nil for the rest: the menu's card
    /// says their genre, year and length, as on every other screen.
    public var menuDetail: String? { Self.menuDetail(item, detail) }
    static func menuDetail(_ item: MergedItem?, _ detail: String) -> String? {
        [nil, .episode].contains(item?.representative.type) ? detail : nil
    }

    /// `down`: servers not answering, whose copy's artwork is used only when no other copy has it. `saved`: this device's
    /// finished downloads (`TouchDownloads.savedIDs`), which play without them. `clip`: in a row of home or music
    /// videos, whose line is their library's (`LibraryWords.tileLine`).
    public init(item: MergedItem, landscape: Bool, clip: Bool = false, servers: [SignedInServer],
        down: Set<String> = [], episodeArtwork: EpisodeArtwork = .still, saved: Set<String> = []) {
        dimmed = Reachability.dimmed(item, down: down, saved: saved)
        id = item.id; self.item = item; self.landscape = landscape; notInLibrary = false
        let base = item.representative
        title = landscape && base.type == .episode ? base.seriesName ?? base.name : base.name
        detail = clip ? LibraryWords.tileLine(item)
            : landscape && base.type == .episode ? Spoilers.number(base) : LibraryWords.tileDetail(base)
        // No runtime, no time left: never a made-up "1 min left".
        let runtime = base.runTimeTicks.flatMap { $0 > 0 ? $0 : nil }
        let left = item.resumeTicks.flatMap { at in runtime.map { HomeWords.timeLeft(ticks: max($0 - at, 0)) } }
        trailing = landscape && !clip ? left ?? runtime.map(EpisodeLabels.runtime) ?? "" : ""
        progress = PageRules.tileProgress(item)
        if !landscape {
            picture = HomeWords.cover(item: item, servers: servers, down: down)
        } else if base.type == .episode, episodeArtwork != .still {
            picture = HomeWords.request(item: item, servers: servers, down: down) { episodeArtwork.reference(for: $0, width: 600) }
        } else {
            let kinds: [ImageKind] = base.type == .episode ? [.primary, .backdrop] : [.thumb, .backdrop]
            picture = kinds.lazy.compactMap { HomeWords.picture(item: item, kind: $0, servers: servers, width: 800, down: down) }.first
        }
        if !landscape { poster = picture }
        else if base.type == .episode { poster = episodeArtwork == .still ? HomeWords.seriesPoster(item: item, servers: servers, width: 600, down: down) : picture }
        else { poster = HomeWords.cover(item: item, servers: servers, down: down) }
    }

    public init(entry: WatchlistEntry, servers: [SignedInServer], down: Set<String> = [], saved: Set<String> = []) {
        if let item = entry.owned { self = HomeTile(item: item, landscape: false, servers: servers, down: down, saved: saved); watchlist = entry.title; return }
        dimmed = false
        watchlist = entry.title
        id = entry.id; item = nil; title = entry.title.title; detail = entry.title.year.map(String.init) ?? ""
        trailing = ""; landscape = false; progress = 0; notInLibrary = true
        picture = entry.title.posterURL.map { URLRequest(url: $0) }
        poster = picture
    }

    static func traktTiles(_ entries: [WatchlistEntry], visibility: LibraryVisibility,
        servers: [SignedInServer], down: Set<String>, saved: Set<String> = []) -> [HomeTile] {
        visibility.entries(entries).map { HomeTile(entry: $0, servers: servers, down: down, saved: saved) }
    }
}

/// A Home shelf's own page, pushed from its title: every tile the shelf has, as Library's grid draws them (a poster,
/// the title and one line under it).
public struct HomeShelfPage: Equatable, Sendable {
    public struct Tile: Identifiable, Equatable, Sendable {
        public let id: String
        /// nil for a watchlist title no server has: it opens on Trakt, as on the Mac.
        public let item: MergedItem?
        public let watchlist: TraktTitle?
        public let title: String
        public let detail: String
        public var menuDetail: String? { HomeTile.menuDetail(item, detail) }
        /// Up Next's time left, drawn against the caption's trailing edge as on Home's tile; empty elsewhere.
        public var trailing = ""
        public let picture: URLRequest?
        /// Continue Watching's own still, for the held card: a poster's is so tall that the menu ran off the screen.
        public var still: URLRequest? = nil
        public let progress: Double
        public var dimmed = false
        public let accessibilityLabel: String
    }

    public let title: String
    /// Keeps two pages' tiles apart in the stack's zoom ids: Home's shelf, or Explore's.
    public let key: String
    /// nil while Home is still loading the shelf; empty once it has gone (everything in it watched).
    public let tiles: [Tile]?
    public let emptyDetail: String

    public let isTrakt: Bool

    /// Every title of it is in the library (`SeerrModel.loadMarks`).
    public var isOwned: Bool { tiles?.allSatisfy { $0.item != nil } == true }

    /// Stable filtering keeps Trakt's order inside each grid.
    public var traktSections: (owned: [Tile], missing: [Tile])? {
        guard isTrakt, let tiles else { return nil }
        return (tiles.filter { $0.item != nil }, tiles.filter { $0.item == nil })
    }

    public init(kind: HomeShelfKind, in home: HomePresentation) {
        self.init(row: .builtIn(kind), in: home)
    }

    public init(row: HomeRow, in home: HomePresentation) {
        if let shelf = home.shelves.first(where: { $0.id == row.id }) {
            self.init(row: row, tiles: shelf.tiles)
        } else {
            self.init(row: row, tiles: home.hero == nil ? nil : [])
        }
    }

    init(row: HomeRow, tiles: [HomeTile]?) {
        title = row.title; key = row.key
        switch row {
        case .builtIn(.watchlist): isTrakt = true
        case .pin(let pin): isTrakt = pin.id.isTraktList
        default: isTrakt = false
        }
        emptyDetail = switch row {
        case .builtIn(.upNext): "What you start watching appears here."
        case .builtIn(.watchlist): "Add titles to your watchlist on Trakt, and they appear here."
        case .pin(let pin) where pin.id.isTraktList: Self.traktEmptyDetail
        case .builtIn, .pin: "New titles appear here when your servers add them."
        }
        self.tiles = tiles?.map(Self.gridTile)
    }

    init(watchlist tiles: [HomeTile]?) {
        title = LibraryLink(.watchlist).title
        key = HomeRow.builtIn(.watchlist).key
        isTrakt = true
        emptyDetail = ""
        self.tiles = tiles?.map(Self.gridTile)
    }

    public init(watchlist entries: [WatchlistEntry], servers: [SignedInServer]) {
        self.init(watchlist: entries.map { HomeTile(entry: $0, servers: servers) })
    }

    public init(listID: Int, title: String, entries: [WatchlistEntry]?, servers: [SignedInServer], down: Set<String> = [],
        saved: Set<String> = []) {
        self.title = title
        isTrakt = true
        key = HomeRow.pin(HomePin(.traktList(listID), title: title)).key
        emptyDetail = Self.traktEmptyDetail
        tiles = entries?.map { Self.gridTile(HomeTile(entry: $0, servers: servers, down: down, saved: saved)) }
    }

    private static let traktEmptyDetail = "Add movies or shows to this list on Trakt, and they appear here."

    private static func gridTile(_ tile: HomeTile) -> Tile {
        Tile(id: tile.id, item: tile.item, watchlist: tile.watchlist, title: tile.title,
            detail: tile.detail.isEmpty ? tile.trailing : tile.detail, trailing: tile.detail.isEmpty ? "" : tile.trailing,
            picture: tile.poster, still: tile.landscape ? tile.picture : nil, progress: tile.progress,
            dimmed: tile.dimmed, accessibilityLabel: tile.accessibilityLabel)
    }

    /// Another page's shelf of library titles (Explore's "Because You Watched"), as posters with their year.
    public init(title: String, key: String, items: [MergedItem]?, servers: [SignedInServer], down: Set<String> = [], saved: Set<String> = [],
        emptyDetail: String) {
        self.title = title; self.key = key; self.emptyDetail = emptyDetail
        isTrakt = false
        tiles = items?.map { item in
            let tile = HomeTile(item: item, landscape: false, servers: servers, down: down, saved: saved)
            return Tile(id: tile.id, item: item, watchlist: nil, title: tile.title, detail: tile.detail, picture: tile.poster,
                progress: tile.progress, dimmed: tile.dimmed, accessibilityLabel: tile.accessibilityLabel)
        }
    }

    /// When the shelf has nothing left (all of Up Next watched, the watchlist emptied).
    public var emptyTitle: String { "Nothing in \(title)" }
}

public struct HomeHero: Equatable, Identifiable, Sendable {
    public let item: MergedItem
    public var id: String { item.id }
    public let title: String
    public let line: MetadataLine
    public var metadata: String { line.text }
    public var rating: String? { line.rating }
    public var score: String? { line.score }
    public let overview: String
    public let picture: URLRequest?
    /// The title's logo, at the title page's size so the one fetched serves both.
    public let logo: URLRequest?
    /// Its button's word, as on its page: it says Resume once the title is under way.
    public let playTitle: String
    public let timeLeft: String?
    /// Loses its colour, as its own page does. Play stays, and says why.
    public let dimmed: Bool
    public var accessibilityLabel: String { [title, metadata, rating, score, overview].compactMap { $0 }.joined(separator: ", ") }
    public init(item: MergedItem, servers: [SignedInServer], down: Set<String> = [], trakt: TraktScores? = nil, seerrCritics: Int? = nil,
        home: HomeSnapshot? = nil, saved: Set<String> = []) {
        self.item = item
        playTitle = PageRules.resumes(item, home: home) ? "Resume" : "Play"
        // A show's Resume belongs to an episode, whose length the series can't tell us.
        timeLeft = item.representative.type == .movie ? PageRules.watchBar(started: item, isShow: false)?.timeLeft : nil
        dimmed = Reachability.dimmed(item, down: down, saved: saved)
        let base = item.representative
        title = base.name
        // The title page's own line (seasons, the Tomatometer and audience badges), so the two never disagree (owner,
        // 2026-12-12). Trakt's own score is the page's alone.
        line = PageMetadata(item: base, seasons: base.type == .series ? base.childCount : nil, merged: item,
            trakt: TraktScores(critics: trakt?.critics), seerrCritics: seerrCritics).line
        overview = base.overview ?? ""
        picture = HomeWords.picture(item: item, kind: .backdrop, servers: servers, width: 1600, down: down)
        logo = HomeWords.picture(item: item, kind: .logo, servers: servers, width: 720, down: down)
    }
}

public struct HomeShelf: Identifiable, Equatable, Sendable {
    public let row: HomeRow
    public let tiles: [HomeTile]?
    public var id: HomeRow.ID { row.id }
    public var kind: HomeShelfKind? { if case .builtIn(let kind) = row { kind } else { nil } }
    /// Continue Watching, and an added library of home or music videos (`GridRules.landscape`).
    public var landscape: Bool { row == .builtIn(.upNext) || tiles?.first?.landscape == true }
    /// Every title of it is in the library (`SeerrModel.loadMarks`).
    public var isOwned: Bool { tiles?.allSatisfy { $0.item != nil } == true }
}

/// Which of Home's rows show, in which order and with what: the person's rows, less what hidden libraries and Hide
/// Watched take out. The iPhone's tiles (`HomePresentation`) and the Mac's shelves are both drawn from it.
public struct HomeContents: Equatable, Sendable {
    public enum Titles: Equatable, Sendable { case items([MergedItem]), trakt([WatchlistEntry]) }

    public struct Row: Identifiable, Equatable, Sendable {
        public let row: HomeRow
        /// nil while they load.
        public let titles: Titles?
        public var id: HomeRow.ID { row.id }
    }

    /// Home as loaded, without what hidden libraries hold: its hero is drawn from this.
    public let home: HomeSnapshot?
    public let rows: [Row]
    /// Home has loaded and there is nothing for it: a server still scanning, or an account with no movie or TV library.
    /// Judged before Edit Home and hidden libraries, which leave a bare Home on purpose.
    public let isEmpty: Bool

    /// `watchlist`: nil while it loads.
    public init(snapshot: HomeSnapshot?, watchlist: [WatchlistEntry]?, servers: [SignedInServer], down: Set<String> = [],
        preferences: BrowsePreferences = BrowsePreferences(), visibility: LibraryVisibility = LibraryVisibility(),
        pinned: [HomePin.Source: [MergedItem]] = [:], traktLists: [Int: [WatchlistEntry]] = [:]) {
        home = snapshot.map { visibility.home($0, hideWatched: false) }
        let recent = preferences.hideWatchedRecentlyAdded ? snapshot.map { visibility.home($0, hideWatched: true) } : home
        let watchlist = watchlist.map(visibility.entries)
        let availablePins = pinned.mapValues { visibility.items($0, skipping: down) }.filter { !$0.value.isEmpty }
        let availableLists = traktLists.mapValues(visibility.entries).filter { !$0.value.isEmpty }
        let builtIns = Set(HomeShelfKind.visible(snapshot: recent, watchlistEmpty: watchlist?.isEmpty))
        let pins = Set(preferences.home.enabledPins.filter { pin in
            if case .traktList(let id) = pin.id { return availableLists[id] != nil }
            return visibility.shows(pin) && availablePins[pin.id] != nil && !down.contains(pin.id.location?.server ?? "")
        }.map(\.id))
        isEmpty = HomeShelfKind.visible(snapshot: snapshot, watchlistEmpty: watchlist?.isEmpty).isEmpty && pins.isEmpty
        rows = preferences.home.named(servers: servers.names).visible(builtIns: builtIns, pins: pins).map { row in
            let titles: Titles? = switch row {
            case .builtIn(.upNext): snapshot.map { .items($0.continueWatching.filter { !$0.isPlayed }) }
            case .builtIn(.watchlist): watchlist.map(Titles.trakt)
            case .builtIn(.movies): recent.map { .items($0.recentMovies) }
            case .builtIn(.shows): recent.map { .items($0.recentShows) }
            case .pin(let pin):
                if case .traktList(let id) = pin.id { availableLists[id].map(Titles.trakt) } else { availablePins[pin.id].map(Titles.items) }
            }
            return Row(row: row, titles: titles)
        }
    }
}

public struct HomePresentation: Equatable, Sendable {
    public let hero: [HomeHero]?
    public let shelves: [HomeShelf]
    /// `HomeContents.isEmpty`.
    public let isEmpty: Bool
    public let allServersDown: Bool
    public let serverNames: String
    public let targets: [RemoteTarget]
    public init(snapshot: HomeSnapshot?, watchlist: [WatchlistEntry], servers: [SignedInServer], allServersDown: Bool,
        targets: [RemoteTarget], down: Set<String> = [], day: Int = SpotlightPicks.today, preferences: BrowsePreferences = BrowsePreferences(),
        visibility: LibraryVisibility = LibraryVisibility(), pinned: [HomePin.Source: [MergedItem]] = [:],
        traktLists: [Int: [WatchlistEntry]] = [:], trakt: (MergedItem) -> TraktScores? = { _ in nil },
        critics: (MergedItem) -> Int? = { _ in nil }, saved: Set<String> = []) {
        let contents = HomeContents(snapshot: snapshot, watchlist: watchlist, servers: servers, down: down, preferences: preferences,
            visibility: visibility, pinned: pinned, traktLists: traktLists)
        // `trakt`, `critics`: Trakt's and Seerr's Tomatometer for a hero title no copy has one for, the stores its page
        // reads too.
        hero = contents.home.map { SpotlightPicks.daily($0, day: day).map { HomeHero(item: $0, servers: servers, down: down, trakt: trakt($0), seerrCritics: critics($0), home: snapshot, saved: saved) } }
        isEmpty = contents.isEmpty
        shelves = contents.rows.map { row in
            let tiles: [HomeTile]? = switch row.titles {
            case .items(let items)?:
                items.map { [watching = row.row == .builtIn(.upNext), clips = GridRules.landscape(items)] item in
                    HomeTile(item: item, landscape: watching || clips, clip: clips && !watching, servers: servers,
                        down: down, episodeArtwork: preferences.episodeArtwork, saved: saved)
                }
            case .trakt(let entries)?: entries.map { HomeTile(entry: $0, servers: servers, down: down, saved: saved) }
            case nil: nil
            }
            return HomeShelf(row: row.row, tiles: tiles)
        }
        self.allServersDown = allServersDown
        serverNames = Array(Set(servers.map(\.name))).sorted().joined(separator: " and ")
        self.targets = targets
    }

    /// The spotlight's titles that no copy has a Tomatometer for: Trakt, then Seerr, is asked for each. With Show Spotlight off
    /// nothing on Home shows one, and a title's page asks for its own.
    public func unscored(spotlight: Bool) -> [MergedItem] {
        spotlight ? (hero ?? []).map(\.item).filter { CriticsRules.jellyfin($0) == nil } : []
    }
}

public enum HomeWords {
    public static func timeLeft(ticks: Int64) -> String { EpisodeLabels.runtime(ticks: ticks) + " left" }
    /// The first copy's that has one: not every server holds a title's logo. `down`: servers not answering; a copy on
    /// one is the last choice.
    public static func picture(item: MergedItem, kind: ImageKind, servers: [SignedInServer], width: Int,
        down: Set<String> = []) -> URLRequest? {
        request(item: item, servers: servers, down: down) { $0.image(kind, maxWidth: width) }
    }
    /// A title's own picture. 600 is asked for smaller where a poster is drawn smaller (`PictureSize.cover`). Any
    /// other picture is one size, everywhere.
    static func cover(item: MergedItem, servers: [SignedInServer], down: Set<String>) -> URLRequest? {
        request(item: item, servers: servers, down: down) { $0.image(.primary, maxWidth: $0.hasPoster ? 600 : 800) }
    }
    /// An episode's show's poster, from the episode's own server.
    public static func seriesPoster(item: MergedItem, servers: [SignedInServer], width: Int, down: Set<String> = []) -> URLRequest? {
        request(item: item, servers: servers, down: down) { $0.seriesPoster(maxWidth: width) }
    }
    static func request(item: MergedItem, servers: [SignedInServer], down: Set<String>,
        image: (BaseItem) -> ImageRef?) -> URLRequest? {
        let copies = item.copies.filter { image($0.item) != nil }
        guard let copy = copies.first(where: { !down.contains($0.serverID) }) ?? copies.first,
            let server = servers.first(where: { $0.id == copy.serverID }), let ref = image(copy.item) else { return nil }
        var request = URLRequest(url: ref.url(baseURL: server.client.baseURL))
        request.setValue(server.client.identity.authorization(token: server.client.token), forHTTPHeaderField: "Authorization")
        return request
    }
}

/// The iPhone and iPad spotlight (owner, 2026-12-12): the two newest additions, then three unstarted titles from the
/// rest of what Home loaded, a new three each day and the same all day. The Mac keeps the five newest.
public enum SpotlightPicks {
    public static var today: Int { Calendar.current.ordinality(of: .day, in: .era, for: .now) ?? 0 }

    public static func daily(_ snapshot: HomeSnapshot, day: Int, newest: Int = 2, total: Int = 5) -> [MergedItem] {
        let lead = Array(snapshot.hero.prefix(newest))
        let taken = Set(lead.map(\.id))
        var seen = taken
        let pool = (snapshot.recentMovies + snapshot.recentShows).filter {
            seen.insert($0.id).inserted && $0.representative.image(.backdrop, maxWidth: 1) != nil && !started($0)
        }
        // ponytail: picks only from what Home already loaded (the recent shelves), not the whole library; widen with a
        // library query if the same titles come round too often.
        let picks = pool.sorted { mix($0.id, day) < mix($1.id, day) }.prefix(total - lead.count)
        let rest = snapshot.hero.filter { !taken.contains($0.id) && !picks.contains($0) }
        return Array((lead + picks + rest).prefix(total))
    }

    private static func started(_ item: MergedItem) -> Bool {
        // On any server: the shelves it picks from hold the watched too.
        item.copies.contains { $0.item.userData.map { $0.played || $0.playbackPositionTicks > 0 } == true }
    }

    /// A stable shuffle key: FNV-1a over the id and the day, the same on every launch (Swift's `hashValue` isn't).
    static func mix(_ id: String, _ day: Int) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in "\(day)/\(id)".utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return hash
    }
}
