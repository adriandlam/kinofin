import Foundation

/// One server's copy of a title.
public struct ItemCopy: Codable, Hashable, Sendable {
    public let serverID: String
    public let item: BaseItem

    /// The copy belongs to the server it was fetched from: its images and plays go there, whatever ServerId its JSON
    /// names.
    public init(serverID: String, item: BaseItem) {
        self.serverID = serverID
        var item = item
        item.serverID = serverID
        self.item = item
    }
}

/// A title as the person sees it: one tile, however many servers hold a copy.
public struct MergedItem: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public var copies: [ItemCopy]

    public init(id: String, copies: [ItemCopy]) {
        self.id = id
        self.copies = copies
    }

    /// The first copy found: its artwork and text stand for the title.
    // Inlinable: the other modules can't see into a getter that isn't, and each read of one field there copied the whole
    // item: 648 bytes, and every string and list in it retained and released.
    @inlinable public var representative: BaseItem { copies[0].item }
    public var title: String { representative.name }
    public var year: Int? { representative.productionYear }
    /// Watched anywhere is watched, until it is started again anywhere (`resumeTicks`).
    public var isPlayed: Bool { resumeTicks == nil && copies.contains { $0.item.userData?.played == true } }
    public var isFavorite: Bool { copies.contains { $0.item.userData?.isFavorite == true } }

    /// One title in two lists, whatever ID each gave it.
    public func sharesCopy(with other: MergedItem) -> Bool {
        copies.contains { mine in other.copies.contains { $0.serverID == mine.serverID && $0.item.id == mine.item.id } }
    }

    /// The position from the copy played most recently, nil if that play finished.
    public var resumeTicks: Int64? {
        let plays = copies.compactMap(\.item.userData)
        // Undated plays tie: the one part way through wins them, so a copy never played can't hide a resume point.
        func order(_ data: UserData) -> (Date, Int) { (data.lastPlayedDate ?? .distantPast, data.playbackPositionTicks > 0 ? 1 : 0) }
        guard let last = plays.max(by: { order($0) < order($1) }), last.playbackPositionTicks > 0 else { return nil }
        return last.playbackPositionTicks
    }
}

public enum LibraryMerger {
    /// The providers whose IDs name a title, the most trusted first.
    private static let providers = ["tmdb", "imdb", "tvdb"]

    /// What tells one title from another.
    private struct Identity {
        /// In `providers`' order, nil where it has none.
        var ids: [String?] = [nil, nil, nil]
        /// An episode has one beside its IDs, any other title only without them.
        let guess: String?
        /// When an episode first aired.
        var aired: Date?

        init(_ item: BaseItem) {
            for (provider, id) in item.providerIDs ?? [:] where !id.isEmpty {
                if let place = providers.firstIndex(of: provider.lowercased()) { ids[place] = id }
            }
            guess = item.type == .episode || ids.allSatisfy { $0 == nil } ? LibraryMerger.guess(for: item) : nil
            aired = item.type == .episode ? item.premiereDate : nil
        }

        /// Its IDs, then the guess, each after `type`.
        func keys(_ type: String = "") -> [String] {
            var keys: [String] = []
            for case let (provider, id?) in zip(providers, ids) { keys.append("\(type)\(provider):\(id)") }
            if let guess { keys.append(type + guess) }
            return keys
        }

        /// What the IDs say: one title, two, or nil when the two have none in common. TMDB's decides where both have
        /// it. A server that reads TMDB and one that reads TheTVDB can share only the others, and then every one they
        /// share must match: IMDb can have one number for a two-part episode where TheTVDB has two.
        func agrees(with other: Identity) -> Bool? {
            if let mine = ids[0], let theirs = other.ids[0] { return mine == theirs }
            var agrees: Bool?
            for case let (mine?, theirs?) in zip(ids, other.ids) { agrees = agrees != false && mine == theirs }
            return agrees
        }

        /// The same guess, when the IDs say nothing. Two shows can share a name, so two episodes must have aired within
        /// two days of each other (each server writes midnight in its own time zone). Undated, and for any other
        /// title, a guess counts only when neither has an ID.
        func resembles(_ other: Identity) -> Bool {
            guard let guess, guess == other.guess else { return false }
            if let aired, let theirs = other.aired { return abs(aired.timeIntervalSince(theirs)) <= 172_800 }
            return (ids + other.ids).allSatisfy { $0 == nil }
        }
    }

    /// TMDB, then IMDb, then TVDB, then an episode's show and number, then the title and year. An item with none of those never merges.
    public static func key(for item: BaseItem) -> String? { Identity(item).keys().first }

    /// Whether two items are one title, by the rule `merge` joins them by.
    public static func same(_ a: BaseItem, _ b: BaseItem) -> Bool {
        let (one, other) = (Identity(a), Identity(b))
        return a.type == b.type && one.agrees(with: other) ?? one.resembles(other)
    }

    private static func guess(for item: BaseItem) -> String? {
        // A playlist is its server's own: two of one name hold different titles.
        if item.type == .playlist { return nil }
        // An episode without IDs is its show's season and number; its own year says nothing.
        if item.type == .episode, let show = item.seriesName, let season = item.parentIndexNumber,
            let number = item.indexNumber
        {
            return "episode:\(show.lowercased())|\(season)|\(number)"
        }
        // A collection made by hand has no IDs and no year: the same name on two servers is the same collection.
        if item.type == .boxSet, item.productionYear == nil { return "collection:\(item.name.lowercased())" }
        // A folder is its name too: "Kids" on two servers is one folder to browse.
        if ItemKind.folders.contains(item.type) { return "folder:\(item.name.lowercased())" }
        // A person is their name: each server names them by its own ID.
        if item.type == .person { return "person:\(item.name.lowercased())" }
        guard let year = item.productionYear else { return nil }
        return "title:\(item.name.lowercased())|\(year)"
    }

    /// Titles in the order they first appear across `lists`; each server item is included once, in list order.
    // ponytail: a copy that shares an ID with two titles already apart joins the first, and they stay two. It takes
    // three servers that each identify a title their own way; joining the two is the upgrade if it is ever seen.
    public static func merge(_ lists: [[ItemCopy]]) -> [MergedItem] {
        var titles: [(identity: Identity, copies: [ItemCopy])] = []
        /// Each ID and guess, to the titles that have it.
        var places: [String: [Int]] = [:]
        for copy in lists.joined() {
            let identity = Identity(copy.item)
            var keys = identity.keys(copy.item.type.rawValue.lowercased() + "/")
            // A title with no key is its own entry, named by server and item so it stays unique.
            if keys.isEmpty { keys = ["\(copy.serverID):\(copy.item.id)"] }
            var isHeld = false
            let found = keys.flatMap { places[$0] ?? [] }.first { place in
                let mine = titles[place].copies.filter { $0.serverID == copy.serverID }
                isHeld = mine.contains { $0.item.id == copy.item.id }
                // A guessed key (show and number, or title and year) never joins two items of one server: two shows
                // called "Doctor Who" on one server are two shows.
                let known = titles[place].identity
                return isHeld || known.agrees(with: identity) ?? (mine.isEmpty && known.resembles(identity))
            }
            if isHeld { continue }
            let place = found ?? titles.count
            if found == nil {
                titles.append((identity, [copy]))
            } else {
                titles[place].copies.append(copy)
                titles[place].identity.ids = zip(titles[place].identity.ids, identity.ids).map { $0 ?? $1 }
                titles[place].identity.aired = titles[place].identity.aired ?? identity.aired
            }
            for key in keys where places[key]?.contains(place) != true { places[key, default: []].append(place) }
        }
        var taken = Set<String>()
        return titles.map { identity, copies in
            let first = copies[0]
            // Two titles can have one guess, never one ID: the second is named by server and item.
            let key = identity.keys(first.item.type.rawValue.lowercased() + "/").first
            let id = key.flatMap { taken.insert($0).inserted ? Self.publicID($0) : nil }
            return MergedItem(id: id ?? "\(first.serverID):\(first.item.id)", copies: copies)
        }
    }

    /// "movie/tmdb:603" → "tmdb:603". Other types keep theirs ("series/tmdb:1399"), so a show and a movie that share a
    /// TMDB number never share an ID.
    private static func publicID(_ key: String) -> String {
        key.hasPrefix("movie/") ? String(key.dropFirst("movie/".count)) : key
    }
}

extension MergedItem {
    /// The same title with every copy's watched or favourite state changed, as the servers will have it.
    public func updatingUserData(_ change: (inout UserData) -> Void) -> MergedItem {
        MergedItem(id: id, copies: copies.map { copy in
            var item = copy.item
            var data = item.userData ?? UserData()
            change(&data)
            item.userData = data
            return ItemCopy(serverID: copy.serverID, item: item)
        })
    }
}

extension HomeSnapshot {
    /// Every shelf's titles through `transform`, the rest of the snapshot as it was.
    func mapping(_ transform: (MergedItem) -> MergedItem) -> HomeSnapshot {
        var home = self
        (home.hero, home.continueWatching, home.nextUp) = (hero.map(transform), continueWatching.map(transform), nextUp.map(transform))
        (home.recentMovies, home.recentShows) = (recentMovies.map(transform), recentShows.map(transform))
        return home
    }
}

extension MergedItem {
    /// A title with the one copy, under the ID the merger gives it.
    public init(_ copy: ItemCopy) { self = LibraryMerger.merge([[copy]])[0] }

    public init(serverID: String, item: BaseItem) { self.init(ItemCopy(serverID: serverID, item: item)) }
}
