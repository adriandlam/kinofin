import Foundation
import KinofinKit
import Observation

@MainActor @Observable public final class LibraryPlaylistModel {
    public private(set) var playlist: ItemCopy
    public private(set) var entries: [PlaylistEntry] = []
    public private(set) var loaded = false
    public private(set) var failed = false
    public init(_ playlist: ItemCopy) { self.playlist = playlist }
    public func load(servers: [SignedInServer]) async {
        let client = servers.first { $0.id == playlist.serverID }?.client
        let items = try? await client?.playlistItems(playlistID: playlist.item.id)
        // Its page was left: that called the request off, and says nothing about its server.
        guard !Task.isCancelled else { return }
        guard let items else { failed = !loaded; return }
        entries = PlaylistRules.entries(items, server: playlist.serverID)
        loaded = true; failed = false
    }

    /// Rename: the new name at once, the old one back if the server refuses. True once the server has it.
    public func rename(to name: String, servers: [SignedInServer]) async -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let client = servers.first(where: { $0.id == playlist.serverID })?.client else { return false }
        let old = playlist
        var item = playlist.item
        item.name = name
        playlist = ItemCopy(serverID: playlist.serverID, item: item)
        do { try await client.renamePlaylist(playlistID: item.id, name: name); return true }
        catch { playlist = old; return false }
    }

    /// Remove from Playlist: gone from the list at once, back in its place if the server refuses. True once it's gone.
    public func remove(_ entry: PlaylistEntry, servers: [SignedInServer]) async -> Bool {
        guard let at = entries.firstIndex(where: { $0.id == entry.id }) else { return false }
        let entry = entries.remove(at: at)
        do {
            guard let client = servers.first(where: { $0.id == playlist.serverID })?.client else { throw JellyfinError.unreachable }
            try await client.removeFromPlaylist(playlistID: playlist.item.id, entryIDs: [entry.id])
            // Another app can put a title in twice: both rows have the one entry ID, and the server took both.
            entries.removeAll { $0.id == entry.id }
            return true
        } catch {
            if !entries.contains(entry) { entries.insert(entry, at: min(at, entries.count)) }
            return false
        }
    }
}

/// What came of Add to Playlist, in the words both apps say it with.
public enum PlaylistAdd: Equatable, Sendable {
    case added, alreadyThere, failed
    public func words(_ playlist: String) -> String {
        switch self {
        case .added: "Added to \(playlist)"
        case .alreadyThere: "Already in \(playlist)"
        case .failed: "Couldn’t Add to \(playlist)"
        }
    }
}

/// Every server's video playlists by name, and each one's page: Library's list on the iPhone, the Mac's sidebar, and
/// Add to Playlist on both. Each playlist lives on one server. One person's: the next gets another of these, as every
/// change ends by asking for the lists with the servers it began with.
@MainActor @Observable public final class LibraryPlaylists {
    public private(set) var all: [ItemCopy] = []
    public private(set) var loaded = false
    public private(set) var failed = false
    /// The servers a load under way asks.
    @ObservationIgnored private var asking: Set<String> = []
    /// Those that answered the last one, and those that were asked, didn't, and aren't known to be away.
    @ObservationIgnored private var answered: Set<String> = []
    @ObservationIgnored private var silent: Set<String> = []
    @ObservationIgnored private var loadedAt: Date?
    @ObservationIgnored private var pages: [String: LibraryPlaylistModel] = [:]
    /// A load asked before a later one drops what it brings.
    @ObservationIgnored private var ticket = 0
    @ObservationIgnored private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }

    /// The page of the playlist with this key: one listed, or one opened from Search, which can find what isn't yet.
    public func page(key: String) -> LibraryPlaylistModel? { pages[key] ?? all.first { PlaylistRules.key($0) == key }.map(page) }

    public func page(_ playlist: ItemCopy) -> LibraryPlaylistModel {
        let key = PlaylistRules.key(playlist)
        if let model = pages[key] { return model }
        let model = LibraryPlaylistModel(playlist); pages[key] = model
        return model
    }

    /// Every answering server's playlists; one that doesn't answer keeps those it had.
    public func load(servers: [SignedInServer], failing: Set<String>) async {
        ticket += 1
        let asked = ticket
        let inReach = Set(servers.map(\.id)).subtracting(failing)
        asking = inReach
        var shown: Set<String> = []
        /// Each server's list once: a title added while another server is waited for stays counted.
        func show(_ found: [String: [BaseItem]]) {
            guard asked == ticket else { return }
            let new = found.filter { shown.insert($0.key).inserted }
            all = PlaylistRules.combine(new, servers: servers.map(\.id), previous: all)
        }
        // Its own task: the page or the tile that asked takes its task along as it leaves the screen, which read as no
        // server having answered.
        let found = await Task {
            await PlaylistBuilder.lists(servers: servers, failing: failing, includeCounts: true, late: show)
        }.value
        guard asked == ticket else { return }
        failed = found.isEmpty && !servers.isEmpty
        show(found)
        loaded = true
        asking = []; answered = Set(found.keys); silent = inReach.subtracting(found.keys); loadedAt = now()
    }

    /// Something played: the pages opened so far hold where their titles stood before.
    public func loadPages(servers: [SignedInServer]) async {
        for page in pages.values where page.loaded { await page.load(servers: servers) }
    }

    /// The playlists for Add to Playlist, on a title's page and in its tile's menu: asked for once for all of them. Again
    /// as soon as a server that was away is back, and half a minute after one was asked and didn't answer, as Request's
    /// options are: one failure left only New Playlist… all session. `renewing`: a page's, for a playlist made on another
    /// device, once the list is five minutes old, as a grid. Not a tile's: Home's spotlight turns by itself, and a Home
    /// left open would never stop asking.
    public func loadOnce(servers: [SignedInServer], failing: Set<String>, renewing: Bool = false) async {
        silent.subtract(failing)
        let inReach = Set(servers.map(\.id)).subtracting(failing), missing = inReach.subtracting(answered)
        // With none to ask it isn't a try: as the app opens no server has answered yet. Nor is anything left to ask while a
        // load under way asks them all. One that left out a server which has answered since makes way for this one.
        guard !inReach.isSubset(of: asking) else { return }
        if let loadedAt, missing.isSubset(of: silent) {
            let lasts = missing.isEmpty ? (renewing ? GridRules.freshFor : .infinity) : 30
            if now().timeIntervalSince(loadedAt) < lasts { return }
        }
        await load(servers: servers, failing: failing)
    }

    /// The playlists a title can go in: those on a server that has a copy of it.
    public func rows(for item: MergedItem, servers: [SignedInServer]) -> [PagePlaylistRow] {
        PagePlaylistRow.rows(for: item, playlists: all, servers: servers)
    }

    /// Puts the title in the playlist, unless it is there: Jellyfin 12 lists it twice under one entry ID, and removing
    /// either row takes both. Of a show or a season, which go in as their episodes, the ones missing are added.
    public func add(_ row: PagePlaylistRow, servers: [SignedInServer]) async -> PlaylistAdd {
        guard let client = servers.first(where: { $0.id == row.serverID })?.client else { return .failed }
        do {
            let there = try await client.playlistItems(playlistID: row.playlistID)
            func isPart(_ item: BaseItem) -> Bool { item.seriesID == row.itemID || item.seasonID == row.itemID }
            var adding = [row.itemID]
            if let series = there.first(where: isPart)?.seriesID {
                adding = try await client.episodes(seriesID: series).filter(isPart).map(\.id)
            }
            let known = Set(there.map(\.id))
            adding.removeAll(where: known.contains)
            guard !adding.isEmpty else { return .alreadyThere }
            // A hundred at a time: they go in the address, and a server refuses one over 8 KB.
            for start in stride(from: 0, to: adding.count, by: 100) {
                try await client.addToPlaylist(playlistID: row.playlistID, itemIDs: Array(adding[start...].prefix(100)))
            }
        } catch { return .failed }
        // How many it holds isn't known until the list is asked for again: counted empty, its Play stayed off.
        if let at = all.firstIndex(where: { PlaylistRules.key($0) == row.id }) {
            var item = all[at].item
            item.childCount = nil
            all[at] = ItemCopy(serverID: row.serverID, item: item)
        }
        // Its page, if it was opened, holds the list from before, and so would its Play.
        if let page = pages[row.id], page.loaded { await page.load(servers: servers) }
        return .added
    }

    /// Rename…, from a playlist's page: its page and Library's list say the new name.
    public func rename(_ playlist: ItemCopy, to name: String, servers: [SignedInServer], failing: Set<String>) async -> Bool {
        guard await page(playlist).rename(to: name, servers: servers) else { return false }
        all.removeAll { PlaylistRules.key($0) == PlaylistRules.key(playlist) }
        list(page(playlist).playlist)
        askAgain(servers: servers, failing: failing)
        return true
    }

    /// Delete Playlist: the playlist goes from the server and Library's list; the titles in it stay.
    public func delete(_ playlist: ItemCopy, servers: [SignedInServer], failing: Set<String>) async -> Bool {
        guard let client = servers.first(where: { $0.id == playlist.serverID })?.client,
            (try? await client.deletePlaylist(playlistID: playlist.item.id)) != nil else { return false }
        pages[PlaylistRules.key(playlist)] = nil
        all.removeAll { PlaylistRules.key($0) == PlaylistRules.key(playlist) }
        askAgain(servers: servers, failing: failing)
        return true
    }

    /// A change is made once its own server has made it. Every server's playlists, asked for after, correct the list, and
    /// nobody waits for them: one that was asleep kept a deleted playlist's page open for ten seconds.
    private func askAgain(servers: [SignedInServer], failing: Set<String>) {
        // What a load still under way brings is from before the change.
        ticket += 1
        Task { await load(servers: servers, failing: failing) }
    }

    /// In the list, where its name puts it.
    private func list(_ playlist: ItemCopy) {
        let after = all.firstIndex { $0.item.name.localizedStandardCompare(playlist.item.name) == .orderedDescending }
        all.insert(playlist, at: after ?? all.endIndex)
    }

    /// New Playlist…: one named `name` holding the title, on `PlaylistRules.home`'s server. True once it is made.
    /// `rowAtOnce`: the Mac's sidebar lists it before the server has made it, and drops it again if the server
    /// refuses; called with that row and the playlist made, so a row chosen meanwhile stays chosen. nil lists it
    /// once it is made (the iPhone's Library).
    public func create(named name: String, with item: MergedItem, servers: [SignedInServer], failing: Set<String>,
        rowAtOnce: ((_ row: ItemCopy, _ made: ItemCopy) -> Void)? = nil) async -> Bool {
        guard let name = PlaylistRules.newName(name), let copy = PlaylistRules.home(for: item, failing: failing),
            let client = servers.first(where: { $0.id == copy.serverID })?.client else { return false }
        let row = ItemCopy(serverID: copy.serverID, item: BaseItem(id: "new-\(UUID())", name: name, serverID: copy.serverID, type: .playlist))
        if rowAtOnce != nil { list(row) }
        guard let id = try? await client.createPlaylist(name: name, itemIDs: [copy.item.id]) else {
            all.removeAll { $0 == row }
            return false
        }
        let made = ItemCopy(serverID: copy.serverID, item: BaseItem(id: id, name: name, serverID: copy.serverID, type: .playlist))
        if let at = all.firstIndex(of: row) { all[at] = made } else if rowAtOnce == nil { list(made) }
        rowAtOnce?(row, made)
        askAgain(servers: servers, failing: failing)
        return true
    }
}
