import Foundation
import KinofinKit

/// What this device has of a title: what was saved beside its downloads, then its page as it was when last open. A
/// title's page draws from it until its servers answer, and while they are away.
@MainActor public struct SavedTitles {
    private let store: DownloadStore
    private let downloads: @MainActor () -> [Download]
    private let pages: PageStore?
    private let person: @MainActor (String) -> String?
    /// Its Continue Watching may know where an episode was left since the page was kept.
    var home: HomeSnapshot?

    /// `pages`: nil for Play, which goes by the downloads alone: a page kept for reading plays nothing. `person`: who
    /// uses a server now, by its ID: what was kept for anybody else stays theirs.
    public init(store: DownloadStore, downloads: @escaping @MainActor () -> [Download], pages: PageStore? = nil,
        person: @escaping @MainActor (String) -> String? = { _ in nil }) {
        self.store = store; self.downloads = downloads; self.pages = pages; self.person = person
    }

    /// The finished downloads, by title and by show.
    var finished: Set<String> { Download.savedIDs(downloads()) }

    /// Whether an episode of the show is here, to play without its servers.
    public func holds(_ show: MergedItem) -> Bool {
        downloads().contains { download in
            download.state == .done
                && show.copies.contains {
                    $0.serverID == download.manifest.serverID && $0.item.id == download.manifest.seriesID
                }
        }
    }

    /// What was saved beside the title's downloads, else its page as it was kept, for each of its copies on a server not
    /// in `besides`: a movie's or episode's item.json, a show's from any of its episodes. Watched, position and favourite
    /// are the copy's, as the saved file has them as they were at the click, unless that knows of a later play.
    public func details(_ merged: MergedItem, besides: Set<String> = []) -> [ItemCopy] {
        let downloads = downloads()
        return merged.copies.compactMap { copy in
            guard !besides.contains(copy.serverID) else { return nil }
            let mine = { (d: Download) in d.manifest.serverID == copy.serverID }
            let saved: BaseItem?
            if copy.item.type == .series {
                let episode = downloads.first { mine($0) && $0.manifest.seriesID == copy.item.id }
                saved = episode.flatMap { store.series(for: $0.manifest) }
            } else {
                let own = downloads.first { mine($0) && $0.manifest.itemID == copy.item.id }
                saved = own.flatMap { store.item(for: $0.manifest) }
            }
            guard let saved = saved ?? kept(copy) else { return nil }
            // As an answer is filled, so the page doesn't change when the same one comes.
            let marked = saved.marked(as: copy.item.userData)
            return ItemCopy(serverID: copy.serverID, item: marked.fillingTitleFields(from: copy.item))
        }
    }

    private func kept(_ copy: ItemCopy) -> BaseItem? {
        person(copy.serverID).flatMap { pages?.item(copy.item.id, server: copy.serverID, user: $0) }
    }

    /// The title as its page was kept; nil for one never opened.
    func kept(_ merged: MergedItem) -> MergedItem? {
        let copies = merged.copies.compactMap { copy in kept(copy).map { ItemCopy(serverID: copy.serverID, item: $0) } }
        return copies.isEmpty ? nil : MergedItem(id: merged.id, copies: copies)
    }

    /// A show's finished episodes from one server, as saved beside them. Off the main actor, as the rest: a long show's
    /// take a while to read.
    func episodes(of show: ItemCopy) async -> [ItemCopy] {
        let own = downloads().filter { $0.state == .done && $0.manifest.serverID == show.serverID && $0.manifest.seriesID == show.item.id }
        return await SearchModel.offMain { [store] in
            own.compactMap { store.item(for: $0.manifest) }.map { ItemCopy(serverID: show.serverID, item: $0) }
        }
    }

    /// The show's others, as its page was kept; nil when it never was. A download's own marks are kept up to date and
    /// Play goes by them, so those in `own` stay as they are.
    func keptEpisodes(of show: ItemCopy, besides own: [ItemCopy]) async -> [ItemCopy]? {
        guard let pages, let user = person(show.serverID) else { return nil }
        let watching = (home?.continueWatching ?? []).flatMap(\.copies).filter { $0.serverID == show.serverID }.map(\.item)
        return await SearchModel.offMain {
            let held = Set(own.map(\.item.id))
            return pages.episodes(of: show.item.id, server: show.serverID, user: user)?
                .filter { !held.contains($0.id) }
                .map { episode in
                    let listed = watching.first { $0.id == episode.id }?.userData
                    return ItemCopy(serverID: show.serverID, item: episode.marked(as: listed))
                }
        }
    }

    /// The show's episodes until its servers answer, in order. None for a page never kept: with the downloads alone it
    /// would start short and grow.
    func firstEpisodes(of show: MergedItem) async -> [MergedItem] {
        var lists: [[ItemCopy]] = []
        for copy in show.copies {
            let own = await episodes(of: copy)
            if let kept = await keptEpisodes(of: copy, besides: own) { lists += [own, kept] }
        }
        return await SearchModel.offMain { [lists] in PageRules.ordered(LibraryMerger.merge(lists)) }
    }

    /// What its servers just said, to be read while they are away. `servers`: those asked, each with who asked.
    func keep(_ answers: [(serverID: String, item: BaseItem)], episodes: [String: [ItemCopy]], servers: [SignedInServer]) {
        guard let pages else { return }
        Task.detached(priority: .utility) {
            for (server, item) in answers {
                guard let user = servers.first(where: { $0.id == server })?.client.userID, await person(server) == user else { continue }
                await pages.keep(item, server: server, user: user)
                if let list = episodes[PageBuilder.showKey(server, item.id)] {
                    await pages.keep(list.map(\.item), of: item.id, server: server, user: user)
                }
                // Signed out while it was written: what was theirs had just been removed.
                if await person(server) != user { await pages.forget(item.id, server: server, user: user) }
            }
        }
    }

    /// Its server no longer has the title: neither has this device, but for a download.
    func forget(_ id: String, server: String) async {
        guard let user = person(server) else { return }
        await pages?.forget(id, server: server, user: user)
    }
}

/// A title as its servers have it now: what its page shows, and what Play picks a show's next episode from.
public struct LoadedTitle: Sendable {
    /// The servers that answered for it.
    public var answering: Set<String>
    /// Those whose episodes came: they play, also where the show's own request failed.
    public var listing: Set<String>
    /// Each answer, then what was saved for a server that gave none. Empty when nothing is known beyond the tile.
    public var found: [ItemCopy]
    /// `found`, then the tile's copies on the servers that are down or didn't answer.
    public var merged: MergedItem
    /// The servers holding a copy that didn't answer.
    public var missed: Set<String>
    /// Another was still looking for it, and may have a copy yet.
    public var cutShort: Bool
    /// A show's episodes in order, one per episode however many servers hold it.
    public var episodes: [MergedItem]
    /// A show whose every episode request failed: its episodes are unknown, not none.
    public var episodesFailed: Bool
    /// No server gave any of it: what there is, is on this device.
    public var isHere: Bool { answering.isEmpty && listing.isEmpty }
}

/// A show's next episode: `unknown` when its episodes couldn't be asked for, which is never "the show is finished".
/// `here`: the next one on this device, no server having given any.
public enum NextEpisode: Equatable, Sendable {
    case episode(MergedItem)
    case here(MergedItem)
    case none, unknown
    public var episode: MergedItem? {
        switch self {
        case .episode(let episode), .here(let episode): episode
        case .none, .unknown: nil
        }
    }
}

/// The requests behind a title's page and Play, on every device.
public enum PageBuilder {
    public static let freshFor: TimeInterval = 60
    private static let log = KinofinLog(category: "library")
    /// How long Play waits for the other servers once one has answered.
    public static let patience: Duration = .milliseconds(1500)
    /// For a show it is this long, more than a health check gives a server: only the slow one may know how far it was
    /// watched.
    static let showPatience: Duration = .seconds(4)
    /// What disks that sleep need on top. Waited only while nothing in hand says where the show was left.
    private static let wakingPatience: Duration = .seconds(6)
    /// A copy with a file. A show has none of its own: any answer about it will do.
    public static let plays: @Sendable (ItemCopy) -> Bool = {
        $0.item.type == .series || $0.item.mediaSources?.isEmpty == false
    }

    /// `searchingHeld`: a title's page also searches the servers that already hold a copy, so a second copy on one of
    /// them is found when the page was opened from a list that held one. Play and the rest ask only the others.
    /// `until`: Play's. Once a copy it takes is in, the other servers get `patience`: one that was off, or whose disks
    /// were asleep, held up every Play for ten seconds. `saved`: forgets a title its server no longer has.
    public static func details(_ merged: MergedItem, servers: [SignedInServer], skipping: Set<String>,
        searchingHeld: Bool = false, until enough: (@Sendable (ItemCopy) -> Bool)? = nil, saved: SavedTitles? = nil
    ) async -> [(serverID: String, item: BaseItem)] {
        await ask(
            merged, servers: servers, skipping: skipping, searchingHeld: searchingHeld, until: enough, saved: saved
        ).found
    }

    /// `details`, and whether a server was still looking for the title when `enough` called it off. `having`: one that
    /// plays is in already. `isWhole`: its copies are what the servers just sent. `heard`: whether a server known to
    /// have it said anything, if only that it failed.
    private static func ask(
        _ merged: MergedItem, servers: [SignedInServer], skipping: Set<String>, searchingHeld: Bool,
        until enough: (@Sendable (ItemCopy) -> Bool)?, having: Bool = false, isWhole: Bool = false, saved: SavedTitles?
    ) async -> (found: [(serverID: String, item: BaseItem)], cutShort: Bool, heard: Bool) {
        let down = skipping
        let clients = Dictionary(servers.map { ($0.id, $0.client) }, uniquingKeysWith: { first, _ in first })
            .filter { !down.contains($0.key) }
        // Each copy asked for by its ID beside the other servers' searches by name, not after them.
        var lookups: [@Sendable () async -> [ItemCopy?]] = []
        for copy in merged.copies {
            guard let client = clients[copy.serverID] else { continue }
            lookups.append { [isWhole ? copy : await full(copy.item.id, on: copy.serverID, client, saved: saved)] }
        }
        let known = lookups.count
        let title = merged.representative
        if ItemKind.moviesAndSeries.contains(title.type), LibraryMerger.key(for: title) != nil {
            let held = searchingHeld ? [] : Set(merged.copies.map(\.serverID))
            let have = Set(merged.copies.map { "\($0.serverID)/\($0.item.id)" })
            for (server, client) in clients.sorted(by: { $0.key < $1.key }) where !held.contains(server) {
                lookups.append {
                    let page = try? await client.items(ItemQuery(types: [title.type], limit: 20, searchTerm: title.name))
                    // What a grid shows as this one title. Every match that shares an ID: a server can hold a title
                    // twice (a 4K file and a 1080p file Jellyfin didn't group), and both are copies to offer. Of those
                    // that share only the name and year, one a server: they can be two films, and a mark or Delete
                    // reached both.
                    let theirs = (page?.items ?? []).map { ItemCopy(serverID: server, item: $0) }
                    let matches = LibraryMerger.merge([merged.copies, theirs])[0].copies.filter {
                        !have.contains("\($0.serverID)/\($0.item.id)")
                    }
                    return await answers(to: matches.map { match in
                        { @Sendable in await full(match.item.id, on: server, client) }
                    }).map(\.answer)
                }
            }
        }
        let limit = enough == nil ? nil : title.type == .series ? showPatience : patience
        let found = await answers(to: lookups, patience: limit, having: having) { copies in
            copies.contains { copy in copy.map { enough?($0) == true } == true }
        }
        let all = found.flatMap(\.answer).compactMap { $0 }.map { (serverID: $0.serverID, item: $0.item) }
        return (all, found.count { $0.place >= known } < lookups.count - known, found.contains { $0.place < known })
    }

    /// The title whole, as one server has it; nil when it didn't come.
    private static func full(_ id: String, on server: String, _ client: JellyfinClient, saved: SavedTitles? = nil) async -> ItemCopy? {
        do {
            return ItemCopy(serverID: server, item: try await client.item(id: id))
        } catch {
            // Called off, as Play went on without this server: nothing went wrong.
            guard !Task.isCancelled else { return nil }
            // Otherwise silent: the title just reads as having no copy that plays. The client's own error
            // says what went wrong (a status, unreachable); any other is its domain and code, because a
            // URL error's description can carry the server's address.
            let system = error as NSError
            let reason = (error as? JellyfinError).map { String(describing: $0) } ?? "\(system.domain) \(system.code)"
            log.error("Item \(id, privacy: .public) on \(server, privacy: .public) didn't load: \(reason, privacy: .public)")
            if let saved, error as? JellyfinError == .server(status: 404), await client.stands(404, server: server) {
                await saved.forget(id, server: server)
            }
            return nil
        }
    }

    /// Each show's episodes keyed "server/show", so a server holding a show twice keeps both copies' episodes, and the
    /// keys of the shows whose request failed. `patience`: Play's, as in `details`; `having`: some are in already.
    public static func episodesByShow(of shows: [(serverID: String, id: String)], servers: [SignedInServer],
        patience: Duration? = nil, having: Bool = false) async -> (lists: [String: [ItemCopy]], failed: Set<String>) {
        let asked = shows.compactMap { show in
            servers.first { $0.id == show.serverID }.map { (show: show, client: $0.client) }
        }
        let found = await answers(to: asked.map { show, client in
            { @Sendable in
                (try? await client.episodes(seriesID: show.id))?.map { ItemCopy(serverID: show.serverID, item: $0) }
            }
        }, patience: patience, having: having) { $0 != nil }
        let keys = asked.map { showKey($0.show.serverID, $0.show.id) }
        let lists = Dictionary(found.compactMap { place, list in list.map { (keys[place], $0) } },
            uniquingKeysWith: { _, last in last })
        return (lists, Set(keys).subtracting(lists.keys))
    }
    public static func showKey(_ serverID: String, _ id: String) -> String { "\(serverID)/\(id)" }

    /// Every copy of the title on every server that answers and, for a show, its episodes merged across them, asked
    /// for along with the show: one wait, not two. nil when the task was cancelled. `saved`: what stands in for a
    /// server that gave no answer. `searchingHeld` false is the Mac's lookup: a name search on every server before the
    /// title's own request made each of its pages and Get Info slow to fill. `forPlay`: once one server has answered,
    /// the others get `patience`; a page waits for them all. A show's episodes, which a server can take a minute over,
    /// get no more than ten seconds once another has given them.
    @MainActor public static func title(_ merged: MergedItem, servers: [SignedInServer], down: Set<String>,
        saved: SavedTitles? = nil, searchingHeld: Bool = true, forPlay: Bool = false) async -> LoadedTitle? {
        let (patience, enough) = (Duration.seconds(10), forPlay ? plays : nil)
        let isShow = merged.representative.type == .series
        let reachable = merged.copies.filter { !down.contains($0.serverID) }
        let shows = isShow ? reachable.map { (serverID: $0.serverID, id: $0.item.id) } : []
        // Only one of several servers may know how far a show was watched: without its episodes Play started the show
        // over. So Play asks those that answered for the show and waits for them; one that is off hasn't by then. With no
        // episode in hand watched or begun, the others are asked again: their disks may only be waking.
        let known = forPlay && Set(shows.map(\.serverID)).count > 1 ? [] : shows
        async let early = episodesByShow(of: known, servers: servers, patience: patience)
        // An episode on this device plays without them: they get as long as beside one that has answered. One that was
        // off took its ten seconds here, and three more for the episode.
        let isHere = forPlay && isShow && saved?.holds(merged) == true
        let holders = servers.filter { server in isHere && shows.contains { $0.serverID == server.id } }
        async let there = answers(
            to: holders.map { server in { @Sendable in (try? await server.client.publicInfo()) != nil } },
            patience: showPatience, having: true)
        var (answered, cutShort, heard) = await ask(
            merged, servers: servers, skipping: down, searchingHeld: searchingHeld, until: enough, having: isHere,
            saved: saved)
        // One whose disks are asleep says at once who it is, and the rest late: it is there, so it is asked again and
        // waited for. What is on this device may be watched long since, or a season ahead.
        if isHere, !heard, await there.contains(where: \.answer) {
            (answered, cutShort, heard) = await ask(
                merged, servers: servers, skipping: down, searchingHeld: searchingHeld, until: enough, saved: saved)
        }
        guard !Task.isCancelled else { return nil }
        // A show opened from an episode knows only its name: once its details say what it is, look on the other servers.
        if isShow, LibraryMerger.key(for: merged.representative) == nil,
            answered.contains(where: { LibraryMerger.key(for: $0.item) != nil }) {
            let fuller = PageRules.merged(merged, found: answered.map { ItemCopy(serverID: $0.serverID, item: $0.item) }, down: down)
            (answered, cutShort, heard) = await ask(
                fuller, servers: servers, skipping: down, searchingHeld: searchingHeld, until: enough, isWhole: true,
                saved: nil)
        }
        // With no word from any that has the show, nor are their lists waited for; that another doesn't have it says
        // nothing of them. One that answers is, however long its list takes: it may know of a later episode.
        var (byShow, episodeFailures) = isHere && !heard ? ([:], []) : await early
        guard !Task.isCancelled else { return nil }
        func addEpisodes(of late: [(serverID: String, item: BaseItem)]) async {
            let more = await episodesByShow(of: late.map { (serverID: $0.serverID, id: $0.item.id) }, servers: servers,
                patience: patience, having: !byShow.isEmpty)
            byShow.merge(more.lists) { _, new in new }
            episodeFailures.formUnion(more.failed)
        }
        if isShow {
            await addEpisodes(of: answered.filter { show in !known.contains { $0.serverID == show.serverID && $0.id == show.item.id } })
        }
        let silent = servers.filter { server in !answered.contains { $0.serverID == server.id } }
        if forPlay, isShow, !answered.isEmpty, !silent.isEmpty, !Task.isCancelled, !byShow.values.joined().contains(where: \.isBegun) {
            let late = await answers(to: [{ @Sendable [merged] in await details(merged, servers: silent, skipping: down, until: plays) }],
                patience: wakingPatience, having: true).flatMap(\.answer)
            answered += late
            await addEpisodes(of: late)
        }
        guard !Task.isCancelled else { return nil }
        saved?.keep(answered, episodes: byShow, servers: servers)
        var found = answered.map { answer in
            let tile = merged.copies.first { $0.serverID == answer.serverID && $0.item.id == answer.item.id }
            let details = tile.map { answer.item.fillingTitleFields(from: $0.item) } ?? answer.item
            return ItemCopy(serverID: answer.serverID, item: details)
        }
        let answering = Set(found.map(\.serverID))
        let missed = Set(merged.copies.map(\.serverID)).subtracting(answering)
        // A server that didn't answer: what this device has of the title stands in for it.
        found += saved?.details(merged, besides: answering) ?? []
        let all = PageRules.merged(merged, found: found, down: down.union(missed))
        var lists: [[ItemCopy]] = []
        for show in isShow ? all.copies : [] {
            let answer = byShow[showKey(show.serverID, show.item.id)]
            if let answer, !answer.isEmpty {
                lists.append(answer)
            } else if let saved {
                // A server that gave no episodes: the ones downloaded from it. The others its page had only stand in for
                // one that said nothing at all: one that did is believed, and one whose episodes failed says so.
                let own = await saved.episodes(of: show)
                lists.append(own)
                if answer == nil, !answering.contains(show.serverID), let kept = await saved.keptEpisodes(of: show, besides: own) {
                    lists.append(kept)
                }
            }
        }
        let episodes = PageRules.ordered(LibraryMerger.merge(lists))
        return LoadedTitle(answering: answering, listing: Set(byShow.values.compactMap { $0.first?.serverID }), found: found,
            merged: all, missed: missed, cutShort: cutShort, episodes: episodes, episodesFailed: isShow && byShow.isEmpty && !(episodeFailures.isEmpty && known.count == shows.count))
    }

    /// The episode a show's Play starts, found as its page finds it, without making a page. `home`: Home's snapshot,
    /// whose Continue Watching stands in when the task was cancelled before the servers answered. `pending`: what they
    /// haven't been told yet (`TitleStateLog.pending`). An episode watched on a plane started over, and its first
    /// report took the mark that waited for it.
    @MainActor public static func nextEpisode(
        of show: MergedItem, servers: [SignedInServer], down: Set<String>, home: HomeSnapshot? = nil,
        saved: SavedTitles? = nil, pending: @MainActor () -> [StateChange] = { [] }
    ) async -> NextEpisode {
        // What goes out while they are asked isn't in their answer either.
        let before = pending()
        guard let title = await title(show, servers: servers, down: down, saved: saved, forPlay: true) else {
            return PageRules.aimedAt(show, episodes: [], loaded: false, home: home).map(NextEpisode.episode) ?? .unknown
        }
        let changes = before + pending()
        let episodes = title.episodes.map { PageRules.applying(changes, to: $0).overlaying(changes) }
        if let next = PageRules.next(in: episodes) {
            return title.isHere ? .here(next) : .episode(next)
        }
        return title.episodesFailed ? .unknown : .none
    }

    /// What Play on a playlist or a collection goes through (`PageRules.playThrough`): what its page has, a
    /// collection's titles by year from every server that holds it. `shown`: as the page shows them, hidden libraries
    /// left out and what was marked here on them. nil when there are none and a server that may have some didn't answer.
    /// Once a server has given a title Play can start with (`enough`), the others get `showPatience`, as for a show: the
    /// first title may be theirs, but one that is off held Play up for ten seconds, a slow one for up to a minute.
    @MainActor public static func titles(
        in list: MergedItem, servers: [SignedInServer], down: Set<String>,
        until enough: @Sendable (MergedItem) -> Bool = { _ in true },
        shown: @escaping @MainActor ([MergedItem]) -> [MergedItem]
    ) async -> [MergedItem]? {
        let servers = servers.filter { server in
            !down.contains(server.id) && list.copies.contains { $0.serverID == server.id }
        }
        guard !servers.isEmpty else { return nil }
        if list.representative.type == .playlist {
            let page = LibraryPlaylistModel(list.copies[0])
            await page.load(servers: servers)
            return page.loaded ? shown(page.entries.map(\.item)) : nil
        }
        let lists = await answers(to: servers.map { server in
            { @Sendable in
                let found = await GridBuilder.titles(.collection(list), by: .year, servers: [server], failing: [])
                return (titles: await shown(found.items), whole: found.whole)
            }
        }, patience: showPatience) { $0.titles.contains(where: enough) }.map(\.answer)
        let titles = GridRules.merged([:], sources: [], held: lists.map { $0.titles.flatMap(\.copies) }, by: .year, ascending: true)
        return titles.isEmpty && !lists.allSatisfy(\.whole) ? nil : titles
    }

    /// What Download Season and Download Seasons fetch from `server`: the episodes of `seasons` it has a file of, in
    /// order, from every entry it holds of the show, as each can have seasons of its own. Each comes with its own
    /// show's ID, one that two entries hold comes once, and none that is here already from any server (`here`, asked
    /// once the lists are in; `page`, the show's episodes, knows an equal one elsewhere). nil when an entry's didn't
    /// come.
    @MainActor public static func files(
        of seasons: Set<Int>, in show: MergedItem, on server: SignedInServer, page: [MergedItem],
        here: @MainActor () -> Set<Download.ID>
    ) async -> [BaseItem]? {
        var entries: [[ItemCopy]] = []
        for id in show.copies.filter({ $0.serverID == server.id }).map(\.item.id) {
            guard let episodes = try? await server.client.episodes(seriesID: id, files: true) else { return nil }
            entries.append(DownloadRules.stamped(episodes, seriesID: id).filter { $0.mediaSources?.isEmpty == false }
                .map { ItemCopy(serverID: server.id, item: $0) })
        }
        let episodes = LibraryMerger.merge(entries)
        return DownloadRules.episodes(episodes.map(\.representative), seasons: seasons, serverID: server.id,
            covered: DownloadRules.coveredEpisodeIDs(page + episodes, existingIDs: here()))
    }

    public static func extras(of copies: [ItemCopy], servers: [SignedInServer]) async -> [MergedItem]? {
        let lists = await withTaskGroup(of: (Int, [BaseItem]?).self) { group in
            for (index, copy) in copies.enumerated() {
                guard let client = servers.first(where: { $0.id == copy.serverID })?.client else { continue }
                group.addTask { (index, try? await client.extras(itemID: copy.item.id)) }
            }
            var lists: [Int: [BaseItem]] = [:]
            for await (index, list) in group { if let list { lists[index] = list } }
            return lists
        }
        guard !lists.isEmpty else { return nil }
        let (index, list) = lists.sorted { $0.key < $1.key }.first { !$0.value.isEmpty } ?? (0, [])
        return list.map { extra in
            let copy = ItemCopy(serverID: copies[index].serverID, item: extra)
            return MergedItem(id: "\(copy.serverID)/\(extra.id)", copies: [copy])
        }
    }
}

extension BaseItem {
    /// As a list has it marked, unless this one knows of a later play: either can be the older of the two.
    func marked(as listed: UserData?) -> BaseItem {
        guard let listed else { return self }
        var item = self
        let later = (userData?.lastPlayedDate ?? .distantPast) > (listed.lastPlayedDate ?? .distantPast)
        item.userData = later ? userData?.keeping(listed) : listed
        return item
    }
}

extension ItemCopy {
    /// Watched, or left part way: a sign of where its show was left.
    fileprivate var isBegun: Bool { item.userData?.played == true || (item.userData?.playbackPositionTicks ?? 0) > 0 }
}
