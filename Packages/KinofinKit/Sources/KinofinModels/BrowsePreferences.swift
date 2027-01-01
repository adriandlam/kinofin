import Foundation
import KinofinKit
import Observation

public struct LibraryID: Codable, Hashable, Sendable {
    public let server: String
    public let item: String

    public init(server: String, item: String) {
        self.server = server; self.item = item
    }
}

public struct BrowseLibrary: Codable, Identifiable, Hashable, Sendable {
    public let id: LibraryID
    public let name: String
    /// nil for a library of films and shows together, and in a list saved before it was kept.
    public let kind: CollectionKind?

    public init(id: LibraryID, name: String, kind: CollectionKind? = nil) {
        self.id = id; self.name = name; self.kind = kind
    }

    /// Settings can hide it: what is in it shows somewhere in the app.
    public var canHide: Bool { canPin || kind == .playlists }
    /// Home can have a row of it.
    var canPin: Bool { ServerLibraries.plays(kind) || kind == .boxSets }
}

/// Browse surfaces keep visible copies of a title, even when another copy belongs to a hidden library.
public struct LibraryVisibility: Hashable, Sendable {
    public let hidden: Set<LibraryID>
    private let pendingServers: Set<String>
    private let hiddenItems: [String: Set<String>]

    public init(hidden: Set<LibraryID> = [], members: [LibraryID: Set<String>] = [:]) {
        self.hidden = hidden
        var pending = Set<String>()
        var items: [String: Set<String>] = [:]
        for library in hidden {
            items[library.server, default: []].insert(library.item)
            if let found = members[library] { items[library.server, default: []].formUnion(found) }
            else { pending.insert(library.server) }
        }
        pendingServers = pending
        hiddenItems = items
    }

    public func shows(_ library: LibraryID) -> Bool { !hidden.contains(library) }

    /// Whether any title of a server can show yet: none does until what its hidden libraries hold is known.
    public func canShowTitles(of server: String) -> Bool { !pendingServers.contains(server) }

    /// Whether every one of these is in a hidden library. Not said while a server's are held back until that is known.
    public func hidesAll(_ items: [MergedItem]) -> Bool {
        !items.isEmpty && pendingServers.isEmpty && self.items(items).isEmpty
    }

    public func shows(_ pin: HomePin) -> Bool {
        switch pin.id {
        case .library(let id): shows(id) && !pendingServers.contains(id.server)
        case .collection(let id): !pendingServers.contains(id.server) && !(hiddenItems[id.server]?.contains(id.item) ?? false)
        case .genre, .traktList: true
        }
    }

    public func shows(_ copy: ItemCopy) -> Bool {
        guard let ids = hiddenItems[copy.serverID] else { return true }
        // Until this server's hidden membership is known, its cached browse lists could include hidden titles.
        return !pendingServers.contains(copy.serverID) && !ids.contains(copy.item.id)
            && !(copy.item.seriesID.map(ids.contains) ?? false)
    }

    public func item(_ item: MergedItem, skipping down: Set<String> = []) -> MergedItem? {
        func stays(_ copy: ItemCopy) -> Bool { shows(copy) && !down.contains(copy.serverID) }
        // With nothing to leave out, the usual case, the title itself: a copy of each cost every list, every time it was read.
        if item.copies.allSatisfy(stays) { return item }
        let copies = item.copies.filter(stays)
        return copies.isEmpty ? nil : MergedItem(id: item.id, copies: copies)
    }

    public func items(_ items: [MergedItem], skipping down: Set<String> = []) -> [MergedItem] {
        hidden.isEmpty && down.isEmpty ? items : items.compactMap { item($0, skipping: down) }
    }

    /// Trakt's titles, without those only a hidden library has.
    public func entries(_ entries: [WatchlistEntry]) -> [WatchlistEntry] {
        hidden.isEmpty ? entries : entries.compactMap { entry in
            guard let owned = entry.owned else { return entry }
            guard let item = item(owned) else { return nil }
            var shown = entry
            shown.owned = item
            return shown
        }
    }

    public func search(_ results: SearchResults) -> SearchResults {
        var results = results
        results.top = items(results.top)
        results.episodes = items(results.episodes)
        results.videos = items(results.videos)
        results.collections = items(results.collections)
        results.playlists = items(results.playlists)
        return results
    }

    public func recent(_ items: [MergedItem], hideWatched: Bool) -> [MergedItem] {
        self.items(hideWatched ? items.filter { !$0.isPlayed } : items)
    }

    public func home(_ snapshot: HomeSnapshot, hideWatched: Bool) -> HomeSnapshot {
        var snapshot = snapshot
        // Filled up with the newest of what is left: a hidden library with the five newest titles emptied it. Those that
        // still show stay, one just marked watched too, as with nothing hidden.
        let kept = items(snapshot.hero)
        if kept.count < snapshot.hero.count {
            let more = HomeSnapshotBuilder.hero(items(snapshot.recentMovies + snapshot.recentShows))
            snapshot.hero = Array((kept + more.filter { title in !kept.contains { $0.id == title.id } }).prefix(5))
        }
        snapshot.recentMovies = recent(snapshot.recentMovies, hideWatched: hideWatched)
        snapshot.recentShows = recent(snapshot.recentShows, hideWatched: hideWatched)
        return snapshot
    }
}

public struct HomePin: Codable, Hashable, Identifiable, Sendable {
    public enum Source: Codable, Hashable, Sendable {
        case library(LibraryID), collection(LibraryID), genre(String), traktList(Int)

        public var isTraktList: Bool { if case .traktList = self { true } else { false } }

        public var location: LibraryID? {
            switch self {
            case .library(let id), .collection(let id): id
            case .genre, .traktList: nil
            }
        }
    }

    public let id: Source
    public let title: String

    public init(_ id: Source, title: String) { self.id = id; self.title = title }

    var libraryQuery: ItemQuery? {
        switch id {
        case .library(let id):
            ItemQuery(parentID: id.item, types: ItemKind.libraryTitles)
        case .collection(let id):
            ItemQuery(parentID: id.item, types: ItemKind.moviesAndSeries)
        case .genre(let name):
            GridRules.query(kind: .genre(name), sort: .dateAdded, ascending: false)
        case .traktList: nil
        }
    }
}

/// Add Row's choices of one kind, without those Home has.
public struct HomePinChoices: Identifiable, Sendable {
    public struct Choice: Identifiable, Sendable {
        public let pin: HomePin
        /// Said beside one of two of a name.
        public let server: String?
        public var id: HomePin.Source { pin.id }
    }

    public let title: String
    public let choices: [Choice]
    public var id: String { title }

    /// `options`: `TouchBrowsePreferences.pinOptions`, and Trakt's `listPins`.
    public static func all(_ options: [HomePin], in rows: HomeRows, servers: [String: String]) -> [HomePinChoices] {
        let existing = Set(rows.entries.map(\.id))
        func kind(_ title: String, _ including: (HomePin.Source) -> Bool) -> HomePinChoices? {
            let all = options.filter { including($0.id) }
            // Of all there are: with one of two Films added, the other still says its server.
            let repeated = Dictionary(grouping: all, by: \.title).filter { $0.value.count > 1 }
            let choices = all.filter { !existing.contains(.pin($0.id)) }.map { pin in
                Choice(pin: pin, server: repeated[pin.title] == nil ? nil : pin.id.location.flatMap { servers[$0.server] })
            }
            return choices.isEmpty ? nil : HomePinChoices(title: title, choices: choices)
        }
        return [
            kind("Libraries") { if case .library = $0 { true } else { false } },
            kind("Collections") { if case .collection = $0 { true } else { false } },
            kind("Genres") { if case .genre = $0 { true } else { false } },
            kind("Trakt Lists", \.isTraktList),
        ].compactMap(\.self)
    }
}

public enum HomeRow: Codable, Hashable, Identifiable, Sendable {
    public enum ID: Hashable, Sendable {
        case builtIn(HomeShelfKind), pin(HomePin.Source)
    }

    case builtIn(HomeShelfKind), pin(HomePin)

    public var id: ID {
        switch self {
        case .builtIn(let kind): .builtIn(kind)
        case .pin(let pin): .pin(pin.id)
        }
    }

    public var key: String {
        switch self {
        case .builtIn(let kind): kind.rawValue
        case .pin(let pin):
            switch pin.id {
            case .library(let id): "library/\(id.server)/\(id.item)"
            case .collection(let id): "collection/\(id.server)/\(id.item)"
            case .genre(let name): "genre/\(name)"
            case .traktList(let id): "trakt-list/\(id)"
            }
        }
    }

    /// Added by the person, who can take it off again.
    public var isPin: Bool { if case .pin = self { true } else { false } }

    public var title: String {
        switch self {
        case .builtIn(let kind): kind.title
        case .pin(let pin): pin.title
        }
    }
}

public struct HomeRows: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Identifiable, Sendable {
        public let row: HomeRow
        public var enabled = true
        public var id: HomeRow.ID { row.id }

        public init(row: HomeRow, enabled: Bool = true) {
            self.row = row; self.enabled = enabled
        }
    }

    public static let defaults = HomeShelfKind.allCases.map { Entry(row: .builtIn($0)) }
    public var entries: [Entry]

    public init(entries: [Entry] = Self.defaults) {
        var seen = Set<HomeRow.ID>()
        self.entries = (entries + Self.defaults).filter { seen.insert($0.id).inserted }
    }

    /// By the row, not its place in the list: a switch is read once more while its row is taken away, when a place
    /// past the end crashed the app.
    public subscript(enabled id: HomeRow.ID) -> Bool {
        get { entries.first { $0.id == id }?.enabled ?? false }
        set { if let index = entries.firstIndex(where: { $0.id == id }) { entries[index].enabled = newValue } }
    }

    public var enabledPins: [HomePin] {
        entries.compactMap { entry in
            if entry.enabled, case .pin(let pin) = entry.row { pin } else { nil }
        }
    }

    /// As read on screen: two pinned rows of one name say which server each is on, as playlists do.
    public func named(servers: [String: String]) -> HomeRows {
        let titles = Dictionary(grouping: entries.compactMap { entry in
            if case .pin(let pin) = entry.row, pin.id.location != nil { pin.title.lowercased() } else { nil }
        }, by: \.self)
        var rows = self
        rows.entries = entries.map { entry in
            guard case .pin(let pin) = entry.row, titles[pin.title.lowercased(), default: []].count > 1,
                let server = pin.id.location.flatMap({ servers[$0.server] }) else { return entry }
            return Entry(row: .pin(HomePin(pin.id, title: "\(pin.title) (\(server))")), enabled: entry.enabled)
        }
        return rows
    }

    /// The rows Settings lists: Watchlist only with a Trakt account to have one.
    public func listed(watchlist: Bool) -> [Entry] {
        entries.filter { watchlist || $0.row != .builtIn(.watchlist) }
    }

    /// The listed rows in a new order; one that isn't listed keeps its place.
    public mutating func reorder(_ listed: [HomeRow.ID]) {
        var order = listed
        for (place, entry) in entries.enumerated() where !listed.contains(entry.id) {
            order.insert(entry.id, at: min(place, order.count))
        }
        entries = order.compactMap { id in entries.first { $0.id == id } }
    }

    public func visible(builtIns: Set<HomeShelfKind>, pins: Set<HomePin.Source>) -> [HomeRow] {
        entries.filter { entry in
            guard entry.enabled else { return false }
            switch entry.row {
            case .builtIn(let kind): return builtIns.contains(kind)
            case .pin(let pin): return pins.contains(pin.id)
            }
        }.map(\.row)
    }
}

public struct BrowsePreferences: Codable, Equatable, Sendable {
    public var home = HomeRows()
    public var hiddenLibraries: Set<LibraryID> = []
    public var hideWatchedRecentlyAdded = false
    public var episodeArtwork = EpisodeArtwork.still
    public init() {}
}

/// What a hidden library holds, by ID, as last listed. Kept between launches: until it is known, everything on its
/// server is held back.
struct HiddenMembers: Codable, Equatable, Sendable {
    /// An episode with a show is there as the show.
    var ids: Set<String>
    /// When the whole library was last read; nil while what is new since is still being read.
    var listedAt: Date?
}

/// One person's preferences, shared with their other devices (`SettingsSync`). Library membership is refreshed
/// independently of the saved settings.
@MainActor @Observable public final class TouchBrowsePreferences {
    public private(set) var person: String?
    public var values = BrowsePreferences() {
        didSet { if let person { Self.save(values, over: oldValue, for: person, in: defaults) } }
    }
    public private(set) var sidebarOrder: [String] = []
    public private(set) var hiddenSidebarRows: Set<String> = []
    public private(set) var visibility = LibraryVisibility()
    public private(set) var libraries: [BrowseLibrary] = []
    /// When libraries are hidden, Explore uses genre names scoped to the remaining libraries.
    public private(set) var visibleGenres: [String]?
    /// Whom they were asked of, once every library had answered.
    @ObservationIgnored private var genresFor: (accounts: [String], down: Set<String>, at: Date)?
    @ObservationIgnored var now: () -> Date = { Date() }
    /// Each person's: another account on the same server can see other titles.
    @ObservationIgnored private var members: [String: [LibraryID: HiddenMembers]]
    @ObservationIgnored private var listings: [LibraryID: Task<Void, Never>] = [:]
    /// Of those, the ones that still wait for the one before them: whoever asks meanwhile shares it. A slow server had
    /// one more in line with each film that came to another.
    @ObservationIgnored private var waiting: [LibraryID: Task<Void, Never>] = [:]
    /// As last handed over: by a listing's turn its server may have another address or sign-in.
    @ObservationIgnored private var servers: [SignedInServer] = []
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let sync: SettingsSync?
    @ObservationIgnored private let cache: HomeCache
    private static let membersFile = "hidden"

    public init(defaults: UserDefaults = .standard, sync: SettingsSync? = nil, cache: HomeCache = HomeCache()) {
        self.defaults = defaults
        self.sync = sync
        self.cache = cache
        members = cache.loadList(Self.membersFile) ?? [:]
    }

    /// Only what changed, each part under its own key: what another device changed since stays as it left it.
    private static func save(
        _ new: BrowsePreferences, over old: BrowsePreferences, for person: String, in defaults: UserDefaults
    ) {
        typealias Key = Preferences.Key
        if new.home != old.home, let data = try? JSONEncoder().encode(new.home) {
            defaults.set(data, forKey: Key.browseHome.rawValue + person)
        }
        if new.hiddenLibraries != old.hiddenLibraries, let data = try? JSONEncoder().encode(new.hiddenLibraries) {
            defaults.set(data, forKey: Key.browseHidden.rawValue + person)
        }
        if new.hideWatchedRecentlyAdded != old.hideWatchedRecentlyAdded {
            defaults.set(new.hideWatchedRecentlyAdded, forKey: Key.browseHideWatched.rawValue + person)
        }
        if new.episodeArtwork != old.episodeArtwork {
            defaults.set(new.episodeArtwork.rawValue, forKey: Key.browseArtwork.rawValue + person)
        }
    }

    private static func saved(for person: String, in defaults: UserDefaults) -> BrowsePreferences {
        typealias Key = Preferences.Key
        func decoded<Value: Decodable>(_ type: Value.Type, _ key: Key) -> Value? {
            defaults.data(forKey: key.rawValue + person).flatMap { try? JSONDecoder().decode(type, from: $0) }
        }
        var values = BrowsePreferences()
        if let home = decoded(HomeRows.self, .browseHome) { values.home = HomeRows(entries: home.entries) }
        if let hidden = decoded(Set<LibraryID>.self, .browseHidden) { values.hiddenLibraries = hidden }
        values.hideWatchedRecentlyAdded = defaults.bool(forKey: Key.browseHideWatched.rawValue + person)
        if let artwork = defaults.string(forKey: Key.browseArtwork.rawValue + person).flatMap(EpisodeArtwork.init) {
            values.episodeArtwork = artwork
        }
        return values
    }

    /// Takes apart what versions before 0.1.0 (16) saved as one value. At launch, before `SettingsSync` first reads:
    /// after that, the parts would pass for changes made here, and win over what iCloud has.
    public static func splitSaved(in defaults: UserDefaults) {
        let prefix = Preferences.Key.browsePrefix.rawValue
        for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix(prefix) {
            if let data = value as? Data, let old = try? JSONDecoder().decode(BrowsePreferences.self, from: data) {
                save(old, over: BrowsePreferences(), for: String(key.dropFirst(prefix.count)), in: defaults)
            }
            defaults.removeObject(forKey: key)
        }
    }

    private static func catalogKey(_ person: String) -> String { "touchBrowseLibraries/\(person)" }

    public func select(_ person: String?) {
        guard self.person != person else { return }
        if let person { sync?.include(person) }
        load(person)
        // Signed out of the last server, which took the saved lists with it.
        if person == nil { members = [:] }
        waiting = [:]
        libraries = person.flatMap { defaults.data(forKey: Self.catalogKey($0)) }
            .flatMap { try? JSONDecoder().decode([BrowseLibrary].self, from: $0) } ?? []
        visibleGenres = nil
        applyHidden()
    }

    private func applyHidden() {
        let known = person.flatMap { members[$0] } ?? [:]
        visibility = LibraryVisibility(hidden: values.hiddenLibraries, members: known.mapValues(\.ids))
    }

    /// Another device changed them.
    public func reload() {
        let hidden = values.hiddenLibraries
        load(person)
        guard values.hiddenLibraries != hidden else { return }
        applyHidden()
        visibleGenres = nil
    }

    private func load(_ person: String?) {
        // `values` saves itself under `person`. What is only being read must not count as a change made here, or the
        // last person's settings leaving would save plain defaults for the next, and send them to their other devices.
        self.person = nil
        let storage = Preferences(defaults: defaults)
        sidebarOrder = person.map { storage.sidebarOrder(for: $0) } ?? []
        hiddenSidebarRows = person.map { storage.hiddenSidebarRows(for: $0) } ?? []
        values = person.map { Self.saved(for: $0, in: defaults) } ?? BrowsePreferences()
        self.person = person
    }

    public func setSidebarOrder(_ order: [String]) {
        sidebarOrder = order
        if let person { Preferences(defaults: defaults).setSidebarOrder(order, for: person) }
    }

    public func setHiddenSidebarRows(_ hidden: Set<String>) {
        hiddenSidebarRows = hidden
        if let person { Preferences(defaults: defaults).setHiddenSidebarRows(hidden, for: person) }
    }

    public func setLibrary(_ id: LibraryID, shown: Bool) {
        if shown { values.hiddenLibraries.remove(id) } else { values.hiddenLibraries.insert(id) }
        applyHidden()
        visibleGenres = nil
    }

    func restoreSettingDefaults() {
        sidebarOrder = []
        hiddenSidebarRows = []
        values = BrowsePreferences()
        visibility = LibraryVisibility()
        visibleGenres = nil
    }

    /// Whether every server asked has answered.
    @discardableResult public func loadLibraries(servers: [SignedInServer], skipping down: Set<String>) async -> Bool {
        let person = person
        /// In each server's own order. One that is away keeps those it had.
        func show(_ found: [String: [BrowseLibrary]]) {
            guard !Task.isCancelled, self.person == person else { return }
            libraries = servers.flatMap { server in found[server.id] ?? libraries.filter { $0.id.server == server.id } }
        }
        let found = await BrowseSources.libraries(servers: servers, skipping: down, late: show)
        guard !Task.isCancelled, self.person == person else { return false }
        show(found)
        if let person, !servers.isEmpty, let data = try? JSONEncoder().encode(libraries) {
            defaults.set(data, forKey: Self.catalogKey(person))
        }
        return servers.allSatisfy { down.contains($0.id) || found[$0.id] != nil }
    }

    /// What can be added to Home as a row, Trakt's lists aside. All asked side by side: a server that is asleep takes ten
    /// seconds over each.
    public func pinOptions(servers: [SignedInServer], skipping down: Set<String>) async -> [HomePin] {
        let visibility = visibility
        func shown() -> [BrowseLibrary] { libraries.filter { visibility.shows($0.id) && !down.contains($0.id.server) } }
        async let listed = loadLibraries(servers: servers, skipping: down)
        async let collections = BrowseSources.collections(servers: servers, skipping: down, visibility: visibility)
        // With a library hidden, each that shows is asked for its genres, so those have to be known first.
        if !visibility.hidden.isEmpty { _ = await listed }
        let parents = visibility.hidden.isEmpty ? nil : shown()
        async let genres = BrowseSources.genres(libraries: parents, servers: servers, skipping: down)
        let (_, boxes, found) = await (listed, collections, genres)
        return shown().filter(\.canPin).map { HomePin(.library($0.id), title: $0.name) }
            + boxes + found.names.map { HomePin(.genre($0), title: $0) }
    }

    public func loadVisibility(servers: [SignedInServer], skipping down: Set<String>) async {
        let hidden = values.hiddenLibraries
        guard let person, !hidden.isEmpty else { return }
        self.servers = servers
        let listings = hidden.compactMap { library -> Task<Void, Never>? in
            guard !down.contains(library.server), servers.contains(where: { $0.id == library.server })
            else { return nil }
            if let waiting = waiting[library] { return waiting }
            // Not the caller's task: each refreshed Home calls that off, and a large library was never read to its end.
            // Each waits for the one before it, which leaves it little to read.
            let listing = Task { [before = self.listings[library]] in
                await before?.value
                waiting[library] = nil
                guard values.hiddenLibraries.contains(library),
                    let client = self.servers.first(where: { $0.id == library.server })?.client
                else { return }
                await list(library, client: client, for: person)
            }
            self.listings[library] = listing
            waiting[library] = listing
            return listing
        }
        // Every new Home comes by here. The genres, a question for each library that shows, are asked for again after
        // an hour, or once other servers answer.
        let accounts = GridRules.accountIDs(servers)
        let asked = genresFor.flatMap { $0.accounts == accounts && $0.down == down ? $0.at : nil }
        if visibleGenres == nil || now().timeIntervalSince(asked ?? .distantPast) >= 3600 {
            let answered = await loadLibraries(servers: servers, skipping: down)
            let genres = await BrowseSources.genres(
                libraries: libraries.filter { !hidden.contains($0.id) }, servers: servers, skipping: down)
            if !Task.isCancelled, self.person == person, values.hiddenLibraries == hidden {
                // A server whose libraries didn't come was asked for no genres: that isn't the whole answer, nor is none
                // at all. The next Home asks again, and what was known stays until then.
                let whole = answered && genres.whole && !genres.names.isEmpty
                visibleGenres = whole ? genres.names : GenreRules.merge([genres.names, visibleGenres ?? []])
                genresFor = whole ? (accounts, down, now()) : nil
            }
        }
        for listing in listings { await listing.value }
    }

    /// Newest first, so what was added since is hidden as its page lands. Read whole in the last day, a library is done
    /// at a page with nothing new. Any other is read to the end: a title can come with an older date, and others leave.
    private func list(_ library: LibraryID, client: JellyfinClient, for person: String) async {
        let known = members[person]?[library]
        let recent = known?.listedAt.map { abs($0.timeIntervalSinceNow) < 86_400 } ?? false
        // Include loose episodes that carry no series ID and folders that can be browsed on their own.
        var query = ItemQuery(parentID: library.item,
            types: ItemKind.folderContents + [.collectionFolder, .playlist], limit: 500)
        query.identifiersOnly = true
        var found = Set<String>()
        while self.person == person {
            let page: ItemPage
            do { page = try await client.items(query) } catch {
                // Renamed or deleted on the server, a library's ID is gone for good, and Settings can't show it again:
                // it hides nothing, or the whole server would stay held back. Only when the server refuses it: My Media
                // leaves out libraries that are still there.
                let refused = switch error as? JellyfinError { case .server(status: 400), .unauthorized: true; default: false }
                if refused, let views = try? await client.views(), !views.contains(where: { $0.id == library.item }) {
                    keep(HiddenMembers(ids: []), of: library, for: person)
                }
                return
            }
            let ids = Set(page.items.map { $0.seriesID ?? $0.id })
            found.formUnion(ids)
            query.startIndex += page.sent
            // The server goes through the whole library for every page (`GridRules.pages`), and none of its titles show
            // until the list is whole: 2,041 entries 200 ms away took 3.6 s at 500 a page, and now 1.6.
            if !recent { query.limit = 2_000 }
            if page.items.isEmpty || query.startIndex >= page.totalRecordCount {
                return keep(HiddenMembers(ids: found, listedAt: .now), of: library, for: person)
            }
            if let known, !ids.isSubset(of: known.ids) {
                keep(HiddenMembers(ids: known.ids.union(found)), of: library, for: person)
            } else if let known, recent {
                return keep(HiddenMembers(ids: known.ids.union(found), listedAt: known.listedAt), of: library, for: person)
            }
        }
    }

    private func keep(_ list: HiddenMembers, of library: LibraryID, for person: String) {
        guard self.person == person, members[person]?[library] != list else { return }
        members[person, default: [:]][library] = list
        applyHidden()
        cache.makeListsFolder()
        cache.saveList(members, as: Self.membersFile)
    }
}
