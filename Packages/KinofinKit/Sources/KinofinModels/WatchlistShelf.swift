import Foundation
import KinofinKit

/// Each Trakt title as the library holds it, matched by its outside IDs across every server.
public enum WatchlistShelf {
    public static func entries(_ titles: [TraktTitle], held: [MergedItem]) -> [WatchlistEntry] {
        Index(held).entries(titles)
    }

    public struct Index: Sendable {
        private let items: [String: MergedItem]

        public init(_ held: [MergedItem]) {
            var items: [String: MergedItem] = [:]
            for item in held {
                guard let kind = TraktRules.kind(item) else { continue }
                for key in keys(kind, TraktRules.ids(item)) where items[key] == nil { items[key] = item }
            }
            self.items = items
        }

        public func entries(_ titles: [TraktTitle]) -> [WatchlistEntry] {
            titles.map { title in WatchlistEntry(title: title, owned: keys(title.kind, title.ids).lazy.compactMap { items[$0] }.first) }
        }
    }

    static func keys(_ kind: TraktKind, _ ids: TraktIDs) -> [String] {
        [ids.tmdb.map { "tmdb:\($0)" }, ids.imdb.map { "imdb:\($0)" }, ids.tvdb.map { "tvdb:\($0)" }].compactMap { $0 }
            .map { "\(kind.rawValue)/\($0)" }
    }

    @MainActor public static func match(
        _ trakt: TraktModel, servers: [SignedInServer], needed: Bool,
        isCurrent: () -> Bool, search: ([SignedInServer]) async -> Index?
    ) async -> Index? {
        guard trakt.signedIn, needed, !Task.isCancelled, isCurrent() else { return nil }
        let session = trakt.signInSession
        let found = await search(servers)
        guard !Task.isCancelled, trakt.signedIn, trakt.signInSession == session, isCurrent() else { return nil }
        return found
    }

    @MainActor public static func update(
        trakt: TraktModel, library: LibraryBrowseModel, home: HomeModel, accounts: SignedInAccounts,
        requests: WatchlistRequests, preparingEnable: Bool = false, prepareRequestOptions: () async -> Void
    ) async {
        let titles = trakt.watchlist
        let confirmed = trakt.confirmedWatchlist
        let (version, session, libraryVersion, accountsVersion) =
            (trakt.watchlistRevision, trakt.signInSession, library.revision, accounts.serversRevision)
        let failing = home.failingIDs
        // A cached grid can paint Home, but a request or its backlog count needs a current library match.
        let needsCurrentMatch = trakt.watchlistEligible && failing.isEmpty
            && requests.needsFreshMatch(preparingEnable: preparingEnable)
        // Nothing on the Watchlist and no lists, as with somebody who only scrobbles: the library is read for nobody.
        let isEmpty = titles?.isEmpty != false && confirmed?.isEmpty != false && trakt.listPins.isEmpty
        let index = await match(trakt, servers: accounts.servers,
            needed: titles != nil || confirmed != nil || !trakt.listPins.isEmpty,
            isCurrent: { library.revision == libraryVersion && accounts.serversRevision == accountsVersion }
        ) { servers in
            guard GridRules.accountIDs(servers) == GridRules.accountIDs(library.servers) else { return nil }
            guard !isEmpty || needsCurrentMatch else { return Index([]) }
            await library.loadTraktLibrary(failing: failing, force: needsCurrentMatch)
            return library.traktIndex
        }
        guard let index else { return }
        if trakt.watchlist == titles, let titles {
            let entries = index.entries(titles)
            if entries != home.watchlist { home.setWatchlist(entries, saved: true) }
        }
        guard let confirmed, trakt.token?.username != nil, trakt.watchlistEligible, trakt.watchlistRevision == version else { return }
        await prepareRequestOptions()
        guard !Task.isCancelled, trakt.signedIn, trakt.signInSession == session, trakt.watchlistEligible,
            trakt.watchlistRevision == version, library.revision == libraryVersion, accounts.serversRevision == accountsVersion
        else { return }
        if !needsCurrentMatch {
            requests.observeWatchlist(confirmed)
            return
        }
        let sameServers = GridRules.accountIDs(library.servers) == GridRules.accountIDs(accounts.servers)
        let complete = sameServers && failing.isEmpty && home.failingIDs.isEmpty && library.traktHeldComplete
        requests.update(watchlist: confirmed, library: complete ? index : nil) { [weak trakt, weak library, weak home, weak accounts] in
            trakt?.signedIn == true && trakt?.signInSession == session && trakt?.watchlistRevision == version
                && trakt?.watchlistEligible == true && library?.revision == libraryVersion && accounts?.serversRevision == accountsVersion
                && (!complete || (home?.failingIDs.isEmpty == true && library?.traktHeldComplete == true))
        }
    }
}

extension [WatchlistEntry] {
    /// With what Seerr said of the titles no server has, by their IDs; one it said nothing of keeps its mark.
    public func marked(_ known: [String: SeerrTitle]) -> [WatchlistEntry] {
        map { entry in
            guard entry.owned == nil, let page = entry.title.seerrTitle.flatMap({ known[$0.id] }) else { return entry }
            var entry = entry
            entry.seerr = page
            return entry
        }
    }

    /// With only the copies these servers have: a title none of them has isn't in the library.
    public func owned(on servers: Set<String>) -> [WatchlistEntry] {
        map { entry in
            var entry = entry
            entry.owned = entry.owned.flatMap { item in
                let copies = item.copies.filter { servers.contains($0.serverID) }
                return copies.isEmpty ? nil : MergedItem(id: item.id, copies: copies)
            }
            return entry
        }
    }
}

extension HomeModel {
    /// The shelf from the person's list: nil (signed out of Trakt) empties it and forgets the saved one.
    public func showWatchlist(_ titles: [TraktTitle]?, held: [MergedItem]) {
        let entries = titles.map { WatchlistShelf.entries($0, held: held) } ?? []
        guard entries != watchlist || titles == nil else { return }
        setWatchlist(entries, saved: titles != nil)
    }
}
