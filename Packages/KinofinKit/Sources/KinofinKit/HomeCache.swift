import Foundation

/// What Home showed last, so the next launch draws it at once while the servers answer.
public struct HomeSnapshot: Codable, Hashable, Sendable {
    public var hero: [MergedItem]
    public var continueWatching: [MergedItem]
    public var nextUp: [MergedItem]
    public var recentMovies: [MergedItem]
    public var recentShows: [MergedItem]
    public var savedAt: Date
    public var spotlightAccounts: [String]?
    /// Every server's libraries, of any kind; nil in a file saved before they were kept.
    public var libraries: [ItemCopy]?

    public init(
        hero: [MergedItem], continueWatching: [MergedItem], nextUp: [MergedItem], recentMovies: [MergedItem],
        recentShows: [MergedItem], savedAt: Date
    ) {
        self.hero = hero
        self.continueWatching = continueWatching
        self.nextUp = nextUp
        self.recentMovies = recentMovies
        self.recentShows = recentShows
        self.savedAt = savedAt
    }

    public var shelves: [[MergedItem]] { [hero, continueWatching, nextUp, recentMovies, recentShows] }
}

// ponytail: a JSON file, not GRDB; move to GRDB with the merged item index when grids need it offline.
public struct HomeCache: Sendable {
    public static var defaultFile: URL { ApplicationData.directory.appending(path: "home.json") }

    private let file: URL
    /// The folder the cache lives in, for the app's other small files.
    public var folder: URL { file.deletingLastPathComponent() }

    public init(file: URL = HomeCache.defaultFile) {
        self.file = file
    }

    public func load() -> HomeSnapshot? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JellyfinJSON.decoder.decode(HomeSnapshot.self, from: data)
    }

    /// Signing out of the last server: nothing of the library stays on disk.
    public func clear() {
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.removeItem(at: folder.appending(path: Self.watchlistFile))
        clearLists()
    }

    /// The library grids' lists, one file each.
    private var lists: URL { folder.appending(path: "lists") }

    public func loadList<T: Decodable>(_ name: String, as: T.Type = T.self) -> T? {
        guard let data = try? Data(contentsOf: lists.appending(path: "\(name).json")) else { return nil }
        return try? JellyfinJSON.decoder.decode(T.self, from: data)
    }

    /// Never makes the folder: a list still being written once the library has been signed out of goes nowhere.
    public func saveList<T: Encodable>(_ value: T, as name: String) {
        try? JellyfinJSON.encoder.encode(value).write(to: lists.appending(path: "\(name).json"), options: .atomic)
    }

    /// Where the lists go; made by the library that saves them.
    public func makeListsFolder() {
        try? FileManager.default.createDirectory(at: lists, withIntermediateDirectories: true)
    }

    public func clearLists() {
        try? FileManager.default.removeItem(at: lists)
    }

    static let watchlistFile = "watchlist.json"

    /// Home's Trakt Watchlist as last shown, beside Home's own shelves.
    public func loadWatchlist() -> [WatchlistEntry]? {
        guard let data = try? Data(contentsOf: folder.appending(path: Self.watchlistFile)) else { return nil }
        return try? JellyfinJSON.decoder.decode([WatchlistEntry].self, from: data)
    }

    /// nil forgets it: signed out of Trakt.
    public func saveWatchlist(_ entries: [WatchlistEntry]?) {
        let url = folder.appending(path: Self.watchlistFile)
        guard let entries else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JellyfinJSON.encoder.encode(entries).write(to: url, options: .atomic)
    }

    /// nil forgets it: it was another person's.
    public func save(_ snapshot: HomeSnapshot?) {
        guard let snapshot else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JellyfinJSON.encoder.encode(snapshot).write(to: file, options: .atomic)
    }
}
