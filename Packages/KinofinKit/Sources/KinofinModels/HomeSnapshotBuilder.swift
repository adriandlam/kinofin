import Foundation
import KinofinKit

/// The Home fetch and merge shared by the Mac library and the phone.
public struct HomeSnapshotBuilder: Sendable {
    public static let freshFor: TimeInterval = 60
    private static let log = KinofinLog(category: "library")

    public struct Server: Sendable {
        public let id: String
        public let client: JellyfinClient
        /// Of one asked about a few titles alone: those, and what it said last, which stands for every shelf without them.
        fileprivate var changed = Changed()
        fileprivate var held: ServerHome?
        /// Told what is under way and what is next as soon as both are in. The newest of each library take longer, with
        /// many libraries or a slow line many times as long.
        fileprivate var first: (@Sendable (Result) async -> Void)?
        /// Its libraries that are hidden in Settings. Their newest aren't asked for: what had just come there stood on
        /// Home until the list of what to hide was read again.
        fileprivate var hidden: Set<String> = []
        public init(id: String, client: JellyfinClient) { self.id = id; self.client = client }
    }
    /// What was marked, made a favourite or watched on one server: films, and shows for their episodes. `folders`: what the
    /// server itself names each of them with, which for an episode is its season.
    public struct Changed: Sendable {
        var titles: Set<String>
        var folders: Set<String>
        /// Titles were added or taken out, and no server says in which library: all of Home that it gives.
        private(set) var isAll = false
        public static let all = {
            var all = Changed()
            all.isAll = true
            return all
        }()
        var isEmpty: Bool { titles.isEmpty && folders.isEmpty && !isAll }
        public init(titles: Set<String> = [], folders: Set<String> = []) {
            self.titles = titles
            self.folders = folders
        }

        static func + (one: Changed, other: Changed) -> Changed {
            if one.isAll || other.isAll { return .all }
            return Changed(titles: one.titles.union(other.titles), folders: one.folders.union(other.folders))
        }
        /// What marking these copies changes, by server. Nothing for a collection or a folder: which titles it has isn't
        /// known here.
        public static func marking(_ copies: [ItemCopy]) -> [String: Changed] {
            let known = ItemKind.playable.union([.series, .season])
            guard copies.allSatisfy({ known.contains($0.item.type) }) else { return [:] }
            return Dictionary(grouping: copies, by: \.serverID).mapValues { theirs in
                Changed(titles: Set(theirs.map { $0.item.seriesID ?? $0.item.id }))
            }
        }
    }
    public struct ServerHome: Sendable {
        public var resume: [BaseItem] = []
        public var nextUp: [BaseItem] = []
        public var movies: [BaseItem] = []
        public var shows: [BaseItem] = []
        /// Its libraries, of every kind.
        public var views: [BaseItem] = []
        fileprivate var missingResume = false
        fileprivate var missingNext = false
        fileprivate var missingViews = false
        fileprivate var libraries: [String: [BaseItem]] = [:]
        /// All that each of those has listed since launch, a show by its own ID. A film that left with its mark is back as
        /// that is undone.
        fileprivate var listed: [String: Set<String>] = [:]
        /// Those it was asked for and hasn't given: the next mark asks for them again, whatever it changed.
        fileprivate var unanswered: Set<String> = []
        fileprivate var missingMovies: [String] = []
        fileprivate var missingShows: [String] = []
        public init() {}
        init(resume: [BaseItem], nextUp: [BaseItem], movies: [BaseItem], shows: [BaseItem], views: [BaseItem]) {
            self.resume = resume; self.nextUp = nextUp; self.movies = movies; self.shows = shows; self.views = views
        }
    }
    /// `refused`: the server is there and the sign-in good, but the account may have nothing just now.
    public enum Outcome: Sendable { case home(ServerHome), unreachable, needsSignIn, refused }
    public struct Result: Sendable {
        public let serverID: String
        public let outcome: Outcome
        /// The shelves the server was still working on when Home went on without them, once it has them.
        public var rest: (@Sendable () async -> Result)?
        public init(serverID: String, outcome: Outcome) { self.serverID = serverID; self.outcome = outcome }
    }
    private var lastParts: [String: ServerHome] = [:]
    /// The servers in the order Home has them.
    private var order: [String] = []
    public init() {}

    /// `changed`: what to ask it about. nil, or with no whole answer of its own to go by, it is asked for all of Home.
    func asking(
        _ server: SignedInServer, about changed: Changed?, hidden: Set<LibraryID> = [],
        first: (@Sendable (Result) async -> Void)? = nil
    ) -> Server {
        var ask = Server(id: server.id, client: server.client)
        ask.hidden = Set(hidden.filter { $0.server == server.id }.map(\.item))
        // Not with nothing of its newest held: somebody chosen again has their own Home up, which would lose them.
        if lastParts[server.id]?.views.isEmpty != true { ask.first = first }
        if let changed, !changed.isAll, let held = lastParts[server.id], !held.missingViews, !held.views.isEmpty {
            (ask.changed, ask.held) = (changed, held)
        }
        return ask
    }

    /// Whether an answer has anything under way or next that its server hadn't said before.
    func isNews(_ rows: Result) -> Bool {
        guard case .home(let part) = rows.outcome, let held = lastParts[rows.serverID] else { return true }
        return part.resume != held.resume || part.nextUp != held.nextUp
    }

    /// Whether this library was asked for its newest and didn't give them.
    func lacks(_ library: LibraryID) -> Bool {
        let missing = lastParts[library.server]?.unanswered ?? []
        return missing.contains { $0 == library.item || $0.hasPrefix("\(library.item)/") }
    }

    /// A different person's cached titles must never be carried into this person's Home.
    public mutating func reset(server: String) { lastParts[server] = ServerHome() }

    /// Places sent after a server answered go over what is kept of its answer too: the next shelf or server to join
    /// builds Home from that, and put the title back at its old place.
    mutating func overlay(_ sent: [StateChange]) {
        for (id, part) in lastParts {
            func laid(_ items: [BaseItem]) -> [BaseItem] { items.map { ItemCopy(serverID: id, item: $0).item.overlaying(sent) } }
            var part = part
            part.resume = laid(part.resume); part.nextUp = laid(part.nextUp)
            part.movies = laid(part.movies); part.shows = laid(part.shows); part.libraries = part.libraries.mapValues(laid)
            lastParts[id] = part
        }
    }

    /// `limit`: how long Home waits for a server's Next Up and newest, which can take it a minute after a restart.
    /// Those still on their way count as missing, and are in the result's `rest` when they come.
    public static func fetch(_ servers: [Server], within limit: Duration = .seconds(10)) async -> [Result] {
        await answers(to: servers.map { server in
            { @Sendable in await fetch(server, within: limit) }
        }).map(\.answer)
    }

    /// With nobody answering, nil keeps the caller's snapshot intact. `inPlace`: the servers stay in the order they are in.
    /// One asked about a mark would put its copies before the others', and with them other pictures and another order.
    public mutating func combine(_ results: [Result], servers: [String], silent: Set<String>, previous: HomeSnapshot?, savedAt: Date? = nil,
        inPlace: Bool = false) -> HomeSnapshot? {
        let answered = results.compactMap { result -> (String, ServerHome)? in
            guard case .home(var part) = result.outcome else { return nil }
            let id = result.serverID
            if let old = lastParts[id] ?? Self.part(of: previous, server: id) {
                if part.missingResume { part.resume = old.resume }
                if part.missingNext { part.nextUp = old.nextUp }
                if part.missingViews {
                    part.movies = old.movies; part.shows = old.shows
                    part.libraries = old.libraries; part.views = old.views
                } else if !part.missingMovies.isEmpty || !part.missingShows.isEmpty {
                    for library in part.missingMovies + part.missingShows { part.libraries[library] = old.libraries[library] }
                    // A disk snapshot has no library IDs. Keep its unassigned titles until that shelf answers.
                    let assigned = Set((old.libraries.values.flatMap { $0 } + part.movies + part.shows).map(\.id))
                    func carried(_ missing: [String], from items: [BaseItem]) -> [BaseItem] {
                        guard !missing.isEmpty else { return [] }
                        return missing.flatMap { old.libraries[$0] ?? [] } + items.filter { !assigned.contains($0.id) }
                    }
                    part.movies += carried(part.missingMovies, from: old.movies)
                    part.shows += carried(part.missingShows, from: old.shows)
                }
            }
            return (id, part)
        }
        guard !answered.isEmpty else { return nil }
        for (id, var part) in answered {
            part.listed = part.libraries.mapValues { Set($0.map { $0.seriesID ?? $0.id }) }
                .merging(lastParts[id]?.listed ?? [:]) { $0.union($1) }
            lastParts[id] = part
        }
        var seen = Set(answered.map(\.0))
        let carried = servers.compactMap { id -> (String, ServerHome)? in
            guard silent.contains(id), seen.insert(id).inserted,
                let part = lastParts[id] ?? Self.part(of: previous, server: id) else { return nil }
            return (id, part)
        }
        var parts = answered + carried
        // At launch the saved Home is up, and which order that has nobody says: the accounts', as a rule.
        func place(_ server: String) -> Int { (order.isEmpty ? servers : order).firstIndex(of: server) ?? .max }
        if inPlace { parts.sort { place($0.0) < place($1.0) } }
        order = parts.map(\.0)
        return Self.snapshot(parts, savedAt: savedAt)
    }

    /// A server's own part of a Home already drawn (the cached one at launch), when it has one.
    private static func part(of snapshot: HomeSnapshot?, server: String) -> ServerHome? {
        guard let snapshot else { return nil }
        func items(_ list: [MergedItem]) -> [BaseItem] { list.flatMap { $0.copies.filter { $0.serverID == server }.map(\.item) } }
        // One row holds what is under way and what is next. All of it taken for the first, its order changed at launch with
        // each server that answered.
        let row = snapshot.continueWatching
        let part = ServerHome(
            resume: items(row.filter { $0.resumeTicks != nil }),
            nextUp: items(row.filter { $0.resumeTicks == nil } + snapshot.nextUp), movies: items(snapshot.recentMovies),
            shows: items(snapshot.recentShows),
            views: (snapshot.libraries ?? []).filter { $0.serverID == server }.map(\.item))
        return [part.resume, part.nextUp, part.movies, part.shows, part.views].allSatisfy(\.isEmpty) ? nil : part
    }

    private struct Shelf: Sendable {
        var items: [BaseItem] = []
        var failure: JellyfinError?
        /// Not asked for: what the server said before.
        var isHeld = false

        /// Nothing of Jellyfin answered. It never says 404 to these lists: that is a proxy whose server is off, as are 502
        /// and what follows it, and 503 is Jellyfin while it starts. Nor does it send them elsewhere or say 407: that is a
        /// login proxy, and the check this brings on says so.
        var isAway: Bool {
            switch failure {
            case .unreachable, .untrustedCertificate: true
            case .server(let status): status < 400 || [404, 407].contains(status) || status > 501
            default: false
            }
        }
    }

    private static func shelf(_ load: () async throws -> [BaseItem]) async -> Shelf {
        do { return Shelf(items: try await load()) }
        catch { return Shelf(failure: error as? JellyfinError ?? .decoding) }
    }

    private static func fetch(_ ask: Server, within limit: Duration) async -> Result {
        let (client, server, held) = (ask.client, ask.id, ask.held)
        let deadline = ContinuousClock.now + limit
        async let resume = shelf { try await client.resume(limit: 20) }
        let next = Task { await shelf { try await client.nextUp(limit: 20) } }
        let views =
            if let held { Shelf(items: held.views, isHeld: true) } else { await shelf { try await client.views() } }
        let libraries = views.items.flatMap { view -> [(key: String, id: String, movies: Bool, type: ItemKind?)] in
            if ask.hidden.contains(view.id) { return [] }
            if view.collectionType == .movies || view.collectionType == .tvShows {
                return [(view.id, view.id, view.collectionType == .movies, nil)]
            }
            // "Mixed Movies and Shows" comes with no type: asked for each, as two libraries.
            guard view.isMixedLibrary else { return [] }
            return [("\(view.id)/movies", view.id, true, .movie), ("\(view.id)/shows", view.id, false, .episode)]
        }
        // An episode's mark shows on its show. Not told whose seasons these are, every shelf is asked for.
        let seasons = try? await client.items(ids: ask.changed.folders.sorted())
        let changed = ask.changed.titles.union(ask.changed.folders).union((seasons ?? []).compactMap(\.seriesID))
        // ponytail: an old title on no shelf since launch can belong on one after its mark: a film marked as unwatched, a show
        // with its first watched episode. It joins with the next whole Home: nothing here says which library it is in.
        func standing(_ library: String) -> Shelf? {
            guard let held, seasons != nil, !held.unanswered.contains(library),
                let items = held.libraries[library], held.listed[library]?.isDisjoint(with: changed) == true
            else { return nil }
            return Shelf(items: items, isHeld: true)
        }
        let latest = libraries.map { library in
            let standing = standing(library.key)
            return Task {
                if let standing { return standing }
                return await shelf {
                    try await client.latest(parentID: library.id, limit: 20, type: library.type) {
                        library.movies ? $0 : await latestShows(client, newest: $0)
                    }
                }
            }
        }
        let watching = await resume
        func inTime(_ task: Task<Shelf, Never>) async -> Shelf? { await task.value(within: deadline - .now, cancelling: false) }
        let upNext = await inTime(next)
        if let first = ask.first, watching.failure == nil, let upNext, upNext.failure == nil {
            var rows = ServerHome(resume: watching.items, nextUp: upNext.items, movies: [], shows: [], views: [])
            rows.missingViews = true
            await first(Result(serverID: server, outcome: .home(rows)))
        }
        var newest: [Shelf?] = []
        for task in latest { newest.append(await inTime(task)) }
        let missing = Shelf(failure: .unreachable)
        let shelves = ([views, watching, upNext ?? missing] + newest.map { $0 ?? missing }).filter { !$0.isHeld }
        if shelves.contains(where: { $0.failure == .unauthorized }) { return Result(serverID: server, outcome: .needsSignIn) }
        if shelves.allSatisfy({ $0.failure == .server(status: 403) }) { return Result(serverID: server, outcome: .refused) }
        if shelves.allSatisfy(\.isAway) {
            log.error("Home couldn't reach \(server, privacy: .public)")
            return Result(serverID: server, outcome: .unreachable)
        }
        @Sendable func result(_ watching: Shelf, _ upNext: Shelf, _ latest: [Shelf]) -> Result {
            var part = ServerHome(resume: watching.items, nextUp: upNext.items, movies: [], shows: [],
                views: views.items.filter(\.isLibrary).map(\.asLibrary))
            part.missingResume = watching.failure != nil
            part.missingNext = upNext.failure != nil
            part.missingViews = views.failure != nil
            for (library, result) in zip(libraries, latest) {
                if result.failure == nil { part.libraries[library.key] = result.items }
                else if !result.isHeld { part.unanswered.insert(library.key) }
                if library.movies {
                    part.movies += result.items
                    if result.failure != nil { part.missingMovies.append(library.key) }
                } else {
                    part.shows += result.items
                    if result.failure != nil { part.missingShows.append(library.key) }
                }
            }
            return Result(serverID: server, outcome: .home(part))
        }
        var home = result(watching, upNext ?? missing, newest.map { $0 ?? missing })
        if upNext == nil || newest.contains(where: { $0 == nil }) {
            home.rest = { [newest] in
                var late: [Shelf] = []
                // What came in time stays as it is by now, and a mark needn't ask for it again.
                let there = Shelf(failure: .unreachable, isHeld: true)
                for (shelf, task) in zip(newest, latest) { late.append(shelf == nil ? await task.value : there) }
                return result(missing, upNext == nil ? await next.value : missing, late)
            }
        }
        return home
    }

    /// The newest shows, each whole: Latest lists a show with a single new episode by that episode.
    private static func latestShows(_ client: JellyfinClient, newest: [BaseItem]) async -> [BaseItem] {
        let listed = Set(newest.filter { $0.type == .series }.map(\.id))
        let missing = Set(newest.compactMap { $0.type == .series ? nil : $0.seriesID }).subtracting(listed)
        // Not fetched, the episodes' own references to their show stand in for it.
        let series = (try? await client.items(ids: missing.sorted())) ?? []
        return wholeShows(newest, series: series)
    }

    /// Home recommends shows, never an episode or a season: each becomes its show (from `series` when there),
    /// once, added when its newest episode was, so the order still follows what arrived last.
    public static func wholeShows(_ items: [BaseItem], series: [BaseItem]) -> [BaseItem] {
        // Listed itself after one of its episodes, it is whole there already.
        let byID = Dictionary((series + items.filter { $0.type == .series }).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var shows: [BaseItem] = []
        var at: [String: Int] = [:]
        for item in items {
            guard let id = item.type == .series ? item.id : ItemKind.seriesChildren.contains(item.type) ? item.seriesID : nil
            else { shows.append(item); continue }
            if let index = at[id] {
                shows[index].dateCreated = [shows[index].dateCreated, item.dateCreated].compactMap { $0 }.max()
                continue
            }
            var show = item.type == .series ? item : byID[id] ?? standIn(for: item, series: id)
            // A season doesn't say when its newest episode came. Its show does.
            show.dateCreated = [item.dateCreated, show.dateLastMediaAdded].compactMap { $0 }.max()
            at[id] = shows.count
            shows.append(show)
        }
        return shows
    }

    /// A show drawn from what its episode carries: its name, poster, backdrop and logo.
    private static func standIn(for episode: BaseItem, series id: String) -> BaseItem {
        var show = BaseItem(id: id, name: episode.seriesName ?? episode.name, serverID: episode.serverID, type: .series)
        show.imageTags = episode.seriesPrimaryImageTag.map { ["Primary": $0] }
        show.parentBackdropItemID = episode.parentBackdropItemID
        show.parentBackdropImageTags = episode.parentBackdropImageTags
        show.parentLogoItemID = episode.parentLogoItemID
        show.parentLogoImageTag = episode.parentLogoImageTag
        return show
    }

    /// The hero: the newest additions with a backdrop to stand on, five at most. One already watched isn't news.
    static func hero(_ recent: [MergedItem]) -> [MergedItem] {
        let unwatched = newest(recent).filter { !$0.isPlayed }
        let backed = unwatched.filter { $0.representative.image(.backdrop, maxWidth: 1) != nil }
        // Nothing recent has a backdrop: the newest anyway, its title over a plain fill, rather than a blank hero.
        return Array((backed.isEmpty ? unwatched : backed).prefix(5))
    }

    private static func newest(_ items: [MergedItem]) -> [MergedItem] {
        GridRules.sorted(items, by: .dateAdded, ascending: false)
    }

    private static func snapshot(_ parts: [(String, ServerHome)], savedAt: Date?) -> HomeSnapshot {
        func merged(_ list: KeyPath<ServerHome, [BaseItem]>) -> [MergedItem] {
            LibraryMerger.merge(parts.map { account, part in part[keyPath: list].map { ItemCopy(serverID: account, item: $0) } })
        }
        let movies = newest(merged(\.movies))
        let shows = newest(merged(\.shows))
        let resume = merged(\.resume).sorted { ($0.lastPlayed ?? .distantPast) > ($1.lastPlayed ?? .distantPast) }
        var home = HomeSnapshot(
            hero: hero(movies + shows), continueWatching: upNext(resume: resume, next: merged(\.nextUp)), nextUp: [], recentMovies: movies,
            recentShows: shows, savedAt: savedAt ?? .now)
        home.libraries = parts.flatMap { account, part in part.views.map { ItemCopy(serverID: account, item: $0) } }
        return home
    }

    /// Continue Watching: what's under way, newest first, then each other show's next episode in the servers' order.
    /// One row, as Apple's TV app has it: Jellyfin's Next Up lists the episode already under way too, so two rows
    /// showed the same tiles (owner, 2026-12-05). A show's newest resume wins, or its furthest Next Up episode.
    // ponytail: next episodes go after everything under way, not by when their show was last watched: Next Up comes in
    // that order but without the date. Their servers' recently played episodes, one more request each, have it.
    public static func upNext(resume: [MergedItem], next: [MergedItem]) -> [MergedItem] {
        struct Show {
            var seriesByServer: [String: String]
            var chosen: Int
        }
        func episodeOrder(_ item: MergedItem) -> (Int, Int) {
            (item.representative.parentIndexNumber ?? 0, item.representative.indexNumber ?? 0)
        }

        let items = resume + next
        var shows: [String: [Show]] = [:]
        var seen: Set<String> = []
        var keep: Set<Int> = []
        for (index, item) in items.enumerated() {
            guard item.representative.type == .episode,
                let name = item.copies.compactMap(\.item.seriesName).first(where: { !$0.isEmpty })?.lowercased()
            else {
                if seen.insert(item.id).inserted { keep.insert(index) }
                continue
            }
            let series = Dictionary(item.copies.compactMap { copy in
                copy.item.seriesID.map { (copy.serverID, $0) }
            }, uniquingKeysWith: { first, _ in first })
            var matches = shows[name, default: []]
            // Names match across servers unless the same server identifies two distinct shows.
            let compatible = matches.indices.filter { match in
                series.allSatisfy { server, id in matches[match].seriesByServer[server] ?? id == id }
            }
            let match = compatible.first { match in
                series.contains { server, id in matches[match].seriesByServer[server] == id }
            } ?? compatible.first
            if let match {
                matches[match].seriesByServer.merge(series) { first, _ in first }
                let chosen = matches[match].chosen
                if chosen >= resume.count, episodeOrder(item) > episodeOrder(items[chosen]) {
                    matches[match].chosen = index
                }
            } else {
                matches.append(Show(seriesByServer: series, chosen: index))
            }
            shows[name] = matches
        }
        keep.formUnion(shows.values.joined().map(\.chosen))
        var emitted: Set<String> = []
        return items.enumerated().compactMap { index, item in
            guard keep.contains(index) else { return nil }
            if emitted.insert(item.id).inserted { return item }
            // Without provider IDs, two same-named shows can give episodes the same guessed merge ID.
            let copy = item.copies[0]
            return MergedItem(id: "\(item.id)/\(copy.serverID):\(copy.item.id)", copies: item.copies)
        }
    }
}

extension MergedItem {
    /// When the newest copy arrived.
    public var newestAdded: Date? { copies.compactMap(\.item.dateCreated).max() }
    public var oldestAdded: Date? { copies.compactMap(\.item.dateCreated).min() }
    public var lastPlayed: Date? { copies.compactMap(\.item.userData?.lastPlayedDate).max() }
}
