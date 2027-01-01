import Foundation
import KinofinKit
import Observation

/// A movie's or show's page on every device: the full item from every server at once, and for a show its episodes
/// merged across servers. It holds what the servers said: what shows it reads it through `TitleStateLog.project`.
@MainActor @Observable public final class TitlePageModel {
    public private(set) var merged: MergedItem
    public private(set) var item: BaseItem
    public private(set) var episodes: [MergedItem] = []
    public private(set) var extras: [MergedItem] = []
    public private(set) var loaded = false
    public private(set) var loading = false
    public private(set) var failed: Set<String> = []
    /// Those something plays from: of a show, also one whose episodes came while its own request `failed`.
    public private(set) var answeringServers: Set<String> = []
    /// Those whose list of a show's episodes came (`LoadedTitle.listing`): another can answer for the show alone.
    private var listingServers: Set<String> = []
    /// Those nothing plays from.
    public var silent: Set<String> { failed.subtracting(answeringServers) }
    /// Those to ask again: `failed`, or those whose lost answer left the page as it was.
    public private(set) var missed: Set<String> = []
    /// Another server was still looking for the film when the page had enough to go on: asked again, it is waited for.
    @ObservationIgnored public private(set) var isCutShort = false
    /// A show whose every episode request failed: the page says so and offers Try Again.
    public private(set) var episodesFailed = false
    public var season: Int?
    /// The Mac's: the episode that opened its show's page, for its season's row to start at.
    public var opened: MergedItem?
    public var selected: PlayableCopy?
    /// Tracks picked before Play. It takes them along and they are gone from here: by then they are the defaults, and one
    /// picked in the player since would lose to them at the next Play.
    public var picks: TrackPicks?
    @ObservationIgnored private var home: HomeSnapshot? { didSet { saved?.home = home } }
    @ObservationIgnored private var opening = false
    @ObservationIgnored private var loadingTask: Task<Void, Never>?
    private var loadedAt: Date?
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var saved: SavedTitles?
    /// The title as this device has it. The page draws from it until the servers answer; Play and the menus don't.
    private var kept: [ItemCopy]
    /// The season a show's own first frame chose, not a person.
    @ObservationIgnored private var keptSeason: Int?
    /// The servers that were down for the last load, or gave it no answer.
    private var away: Set<String> = []
    /// The accounts it was last asked for with.
    @ObservationIgnored private var accounts: [String] = []

    /// `saved`: a title downloaded or opened before is whole from the first frame.
    public init(_ merged: MergedItem, home: HomeSnapshot? = nil, now: @escaping @Sendable () -> Date = { Date() },
        saved: SavedTitles? = nil) {
        var saved = saved
        saved?.home = home
        let kept = saved?.details(merged) ?? []
        self.merged = merged; item = kept.first?.item ?? merged.representative; self.kept = kept
        self.home = home; self.now = now; self.saved = saved
    }
    public var next: MergedItem? {
        PageRules.aimedAt(merged, episodes: episodes, loaded: loaded, home: home, away: away, saved: away.isEmpty ? [] : saved?.finished ?? [])
    }
    public var playItem: MergedItem? { item.type == .series ? next : merged }

    /// Whether the page asks again, now that some of the servers that were `away` are back: it has no answer from one of
    /// them, or its question is out without it.
    public func asksAgain(away: Set<String>, now down: Set<String>) -> Bool {
        !away.subtracting(down).isDisjoint(with: loading ? Set(merged.copies.map(\.serverID)) : missed)
    }

    /// Whether `servers` are still those of whoever asked for it, or nobody has yet. Switch User finds a page open: what its
    /// view does by itself then, and a Play that waited for it, would go on as the next person.
    public func isFor(_ servers: [SignedInServer]) -> Bool {
        accounts.isEmpty || !Set(accounts).isDisjoint(with: GridRules.accountIDs(servers))
    }

    public var isFresh: Bool {
        loadedAt.map { now().timeIntervalSince($0) < PageBuilder.freshFor } ?? false
    }

    /// What it holds is asked for again the next time it is wanted: something played, or was marked watched.
    public func expire() { loadedAt = nil; expiries += 1 }
    /// Counts those, for the page on screen to ask at once: what it shows stays until the answer replaces it.
    public private(set) var expiries = 0
    /// How many there were when the last load began: one asked before something played may hold where it stood before.
    @ObservationIgnored private var askedAt = 0
    /// The same of the times this title was played here, which is over before the page hears of it, and of the newer places
    /// its servers have had since (`TitlePageCache.played`).
    @ObservationIgnored var plays = 0
    @ObservationIgnored private var askedAtPlay = 0
    /// The copies whose extras were to join the page and haven't: they are on their way, or no server gave them. The page
    /// is fresh all the same, and its next opening asks for these alone.
    @ObservationIgnored private var extrasDue: [ItemCopy] = []
    @ObservationIgnored private(set) var joining: Task<Void, Never>?

    /// The title's copies as the servers gave them less than a minute ago, which is all a Play asks for. Each Play of it
    /// comes here, also one that asks the servers all the same: the next goes by nothing from before it. nil as well with a
    /// server back that gave the page no answer: it may have the better copy, or the newer place.
    public func answersForPlay(down: Set<String>) -> [ItemCopy]? {
        defer { plays += 1 }
        guard loaded, isFresh, askedAtPlay == plays, away.isSubset(of: down) else { return nil }
        return answers(down: down)
    }

    /// The same for somebody who only looks: no Play of it.
    package func answers(down: Set<String>) -> [ItemCopy]? {
        let copies = merged.copies.filter { answeringServers.contains($0.serverID) && !down.contains($0.serverID) }
        return copies.isEmpty ? nil : copies
    }

    func open(_ incoming: MergedItem, using home: HomeSnapshot?) {
        opening = true
        self.home = home
        guard !loaded, merged != incoming else { return }
        let copies = merged.copies.map { copy in
            let fromTile = incoming.copies.first { $0.serverID == copy.serverID && $0.item.id == copy.item.id }
            return fromTile.map { ItemCopy(serverID: copy.serverID, item: copy.item.fillingTitleFields(from: $0.item)) } ?? copy
        }
        let seeded = MergedItem(id: merged.id, copies: copies)
        if merged != seeded {
            merged = seeded
            kept = saved?.details(seeded) ?? []
            item = kept.first?.item ?? seeded.representative
        }
    }

    func cancelPrefetch() {
        if !opening { loadingTask?.cancel() }
    }

    public func prefetch(servers: [SignedInServer], down: Set<String>) async {
        guard !Task.isCancelled, !isFresh, loadingTask == nil else { return }
        let task = startLoad(servers: servers, down: down)
        await withTaskCancellationHandler { await task.value } onCancel: {
            Task { @MainActor in if !self.opening { task.cancel() } }
        }
    }

    /// Returns once the page is in, which a Play tapped before waits for. Its extras can come later.
    /// `extrasFirst`: the Mac takes extras with the page so Watch Trailer knows about local trailers as soon as Play is ready.
    /// `searchingHeld`: `PageBuilder.title`'s. Without `force` a page that is in stays as it was when nobody answers.
    public func load(servers: [SignedInServer], down: Set<String>, force: Bool = false, extrasFirst: Bool = false,
        searchingHeld: Bool = true) async {
        guard isFor(servers) else { return }
        opening = true
        defer { opening = false }
        while let loadingTask {
            await loadingTask.value
            if !force && !loadingTask.isCancelled && askedAt == expiries { return }
        }
        guard !Task.isCancelled else { return }
        guard force || !isFresh else {
            if joining == nil { joinExtras(servers: servers.filter { !down.contains($0.id) }) }
            return
        }
        await startLoad(
            servers: servers, down: down, force: force, extrasFirst: extrasFirst, searchingHeld: searchingHeld
        ).value
    }

    private func startLoad(
        servers: [SignedInServer], down: Set<String>, force: Bool = false, extrasFirst: Bool = false,
        searchingHeld: Bool = true
    ) -> Task<Void, Never> {
        loading = true
        accounts = GridRules.accountIDs(servers)
        (askedAt, askedAtPlay) = (expiries, plays)
        let task = Task {
            await self.fetch(
                servers: servers, down: down, force: force, extrasFirst: extrasFirst, searchingHeld: searchingHeld)
            self.loadingTask = nil
            self.loading = false
            self.opening = false
        }
        loadingTask = task
        return task
    }

    /// The copy More Like This asks its server about: the one picked, else the page's own. nil until the page is in, and
    /// while that server didn't answer.
    public var similarSource: ItemCopy? {
        guard loaded, ItemKind.moviesAndSeries.contains(item.type) else { return nil }
        let server = selected?.serverID ?? item.serverID
        return merged.copies.first { $0.serverID == server && !failed.contains(server) }
    }

    /// Not on the main thread: it is merged with all the library holds, and with 20,000 films the page stood still meanwhile.
    nonisolated public static func similar(to source: ItemCopy, servers: [SignedInServer], down: Set<String>, held: [MergedItem]) async -> [MergedItem] {
        guard let client = servers.first(where: { $0.id == source.serverID })?.client,
            let items = try? await client.similarItems(id: source.item.id) else { return [] }
        let related = items.filter { ItemKind.moviesAndSeries.contains($0.type) && $0.id != source.item.id }
            .map { ItemCopy(serverID: source.serverID, item: $0) }
        guard !related.isEmpty else { return [] }
        let known = LibraryMerger.merge([related, held.flatMap(\.copies)])
        // Copies the library already holds need no question; the rest are asked by name, a few at once, every
        // server together, rather than one title after another.
        let others = servers.enumerated().filter { $0.element.id != source.serverID && !down.contains($0.element.id) }
        var found: [[[ItemCopy]]] = others.map { _ in related.map { _ in [] } }
        var searches: [(server: Int, title: Int)] = []
        for (slot, (_, server)) in others.enumerated() {
            for (index, title) in related.enumerated() where LibraryMerger.key(for: title.item) != nil {
                let matches = known.first { $0.copies.contains(title) }?.copies.filter { $0.serverID == server.id } ?? []
                if matches.isEmpty { searches.append((slot, index)) } else { found[slot][index] = matches }
            }
        }
        await withTaskGroup(of: (Int, Int, [ItemCopy]).self) { group in
            func ask(_ search: (server: Int, title: Int)) {
                let server = others[search.server].element
                let title = related[search.title].item
                group.addTask {
                    guard !Task.isCancelled else { return (search.server, search.title, []) }
                    let query = ItemQuery(types: [title.type], limit: 20, searchTerm: title.name)
                    let items = (try? await server.client.items(query))?.items ?? []
                    return (search.server, search.title, items.filter { LibraryMerger.same($0, title) }
                        .map { ItemCopy(serverID: server.id, item: $0) })
                }
            }
            var queue = searches[...]
            while let next = queue.first, searches.count - queue.count < similarSearchesAtOnce { queue.removeFirst(); ask(next) }
            for await (server, title, copies) in group {
                found[server][title] = copies
                if let next = queue.popFirst() { ask(next) }
            }
        }
        var seen = Set<[String]>()
        let lists = ([related] + found.map { $0.flatMap { $0 } }).map { list in
            list.filter { seen.insert([$0.serverID, $0.item.id]).inserted }
        }
        let origin = Set(related.map { $0.item.id })
        return LibraryMerger.merge(lists).filter {
            $0.copies.contains { $0.serverID == source.serverID && origin.contains($0.item.id) }
        }
    }

    /// More Like This's name searches in flight at once, across all servers.
    nonisolated public static let similarSearchesAtOnce = 4

    private func fetch(
        servers: [SignedInServer], down: Set<String>, force: Bool, extrasFirst: Bool, searchingHeld: Bool
    ) async {
        let reachable = merged.copies.filter { !down.contains($0.serverID) }
        let early = extrasFirst ? Task { await PageBuilder.extras(of: reachable, servers: servers) } : nil
        // Beside the question, when there is a server to wait for: without one the answer below is as quick.
        if !loaded, reachable.contains(where: { copy in servers.contains { $0.id == copy.serverID } }) { Task { await showKeptEpisodes(down: down) } }
        // As Play: once a film's copy that plays is in, the other servers get `patience`. One that was asleep held its page
        // up for ten seconds. The page asks such a one again (`missed`), by `force`, and then waits for it.
        let hurries = !force && merged.representative.type != .series
        guard
            let title = await PageBuilder.title(
                merged, servers: servers, down: down, saved: saved, searchingHeld: searchingHeld, forPlay: hurries)
        else { return }
        // No longer than this: Play waits for the page. Slower ones join it when they come, as on iPhone and iPad.
        let earlyExtras = await early?.value(within: PageBuilder.patience, cancelling: false) ?? nil
        guard !Task.isCancelled else { return }
        if let earlyExtras { (extras, extrasDue) = (earlyExtras, []) }
        // Back in the app the first question is often lost, before the network is up, and nothing says its server is
        // away: Play went off and the page said it couldn't load. What it had stays, and is asked for again
        // (`HomeModel.findOut`).
        let asked = Set(merged.copies.map(\.serverID))
        let isLost = title.listing.isEmpty && (title.answering.isEmpty || title.episodesFailed)
        if loaded, !force, isLost, !asked.isSubset(of: down) {
            missed = asked
            return
        }
        missed = title.missed
        isCutShort = title.cutShort
        answeringServers = title.answering.union(title.listing)
        listingServers = title.listing
        merged = title.merged
        // With no answer and nothing kept, what the tile knows: its server may just have said the title is gone.
        item = title.found.first?.item ?? title.merged.representative
        failed = title.missed
        if let selected {
            let names = servers.names
            self.selected = copies(names: names).first { $0.id == selected.id }
        }
        // A page standing where Play goes on moves with it once a season's last episode is watched; another season,
        // picked by hand, stays.
        let followsPlay = season == (loaded ? next.map(PageRules.season) : keptSeason)
        // The page is whole once its details and episodes are in.
        (loaded, away) = (true, down.union(silent))
        if item.type == .series {
            episodes = title.episodes
            let seasons = PageRules.seasons(episodes)
            if followsPlay || season.map(seasons.contains) != true { season = next.map(PageRules.season) ?? seasons.first }
        }
        episodesFailed = title.episodesFailed
        loadedAt = title.answering.isEmpty || episodesFailed || askedAt != expiries ? nil : now()
        // Extras don't hold the page back: they join it, at its end, when they come. Most titles have none, and each
        // server has just said so with the title.
        guard earlyExtras == nil, !title.answering.isEmpty else { return }
        extrasDue = merged.copies.filter { title.answering.contains($0.serverID) && $0.item.mayHaveExtras }
        if extrasDue.isEmpty { extras = [] }
        joinExtras(servers: servers, asked: early)
    }

    /// `asked`: they are asked for already.
    private func joinExtras(servers: [SignedInServer], asked: Task<[MergedItem]?, Never>? = nil) {
        joining?.cancel()
        joining = nil
        guard !extrasDue.isEmpty else { return }
        joining = Task {
            let found =
                if let asked { await asked.value } else { await PageBuilder.extras(of: extrasDue, servers: servers) }
            guard !Task.isCancelled else { return }
            if let found { (extras, extrasDue) = (found, []) }
            joining = nil
        }
    }

    /// A show's episodes as its page was kept, until its servers answer.
    private func showKeptEpisodes(down: Set<String>) async {
        guard merged.representative.type == .series, let saved else { return }
        let first = await saved.firstEpisodes(of: merged)
        let next = PageRules.aimedAt(merged, episodes: first, loaded: false, home: home, away: down, saved: saved.finished)
        // The page stands at a season, or Home at an episode, that wasn't there yet: it waits for the answer.
        let begun = PageRules.underWay(merged, home: home)
        guard !loaded, begun.map({ first.contains(where: $0.sharesCopy) }) != false,
            let at = season ?? next.map(PageRules.season), PageRules.seasons(first).contains(at) else { return }
        episodes = first
        if season == nil { (season, keptSeason) = (at, at) }
    }

    /// Whether every one of these episodes of the page is among `downloads`, from whichever server. Only when a server
    /// has listed each of them: one the page has from its download alone may have others beside it that no server told
    /// of, and one of ten was called the whole season.
    public func holdsAll(_ episodes: [MergedItem], in downloads: Set<String>) -> Bool {
        !episodes.isEmpty
            && episodes.allSatisfy { episode in
                episode.copies.contains { listingServers.contains($0.serverID) }
                    && episode.copies.contains {
                        downloads.contains(Download.id(serverID: $0.serverID, itemID: $0.item.id))
                    }
            }
    }

    /// The copies Play chooses between. `answeringOnly`: the Mac's menu has no dimmed rows, so it lists only the copies
    /// on servers that answered (what a download saved draws the page and never streams); iPhone and iPad list every
    /// copy and dim what can't play.
    public func copies(names: [String: String], answeringOnly: Bool = false) -> [PlayableCopy] {
        PageRules.copies(merged.copies.filter { !answeringOnly || answeringServers.contains($0.serverID) }.map { ($0.serverID, $0.item) }, names: names)
    }

    /// The file Information tells of while there is none to play: the one Play would take, as the page was kept, until the
    /// servers answer and while they are away. It is offered nowhere.
    public func describedCopy(names: [String: String], down: Set<String>, display: DisplayCapabilities, prefer: String? = nil,
        mode: CopyChoice.Mode = .bestPicture) -> PlayableCopy? {
        let known = loaded ? copies(names: names) : PageRules.copies(kept.map { ($0.serverID, $0.item) }, names: names)
        return [down.union(failed), []].lazy.compactMap {
            CopyChoice.defaultCopy(known, display: display, unreachable: $0, prefer: prefer, mode: mode)
        }.first
    }

    /// The disk of `copy`, the file Play would open, starts while the page is read (`JellyfinClient.wakeDisk`). Once the
    /// page has stood for a second, so that looking through pages wakes none.
    public func wakeDisk(
        of copy: PlayableCopy?, servers: [SignedInServer],
        sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async {
        guard let copy, let client = servers.first(where: { $0.id == copy.serverID })?.client,
            (try? await sleep(.seconds(1))) != nil
        else { return }
        await client.wakeDisk(of: copy, watched: merged.resumeTicks)
    }

    /// Another copy for Play, or Automatic (nil). It starts nothing. Tracks picked on the last one are looked for in the
    /// file that plays now, `playing`.
    public func select(_ copy: PlayableCopy?, playing: () -> PlayableCopy?) {
        let picked = picks
        (selected, picks) = (copy, nil)
        if let picked { picks = playing().flatMap(picked.moved) }
    }

    /// Another audio track or other subtitles (-1 for Off) of `copy`, the one Play would open. It starts nothing.
    public func pick(audio: Int? = nil, subtitle: Int? = nil, of copy: PlayableCopy) {
        let held = picks?.on(copy)
        picks = TrackPicks(copy: copy, audio: audio ?? held?.audio, subtitle: subtitle ?? held?.subtitle)
    }

    /// The tracks picked, for the Play on this device that uses them up. They are the defaults from the tap on: the line
    /// went back to the old ones while the player was opening.
    @discardableResult public func takePicks(prefs: Preferences) -> TrackPicks? {
        guard let picks else { return nil }
        if let item = PlayerPolicy.item(for: picks.copy, in: merged.copies) { picks.remember(for: item, on: picks.copy, in: prefs) }
        self.picks = nil
        return picks
    }

    /// `playlists`: those the title can go in (`LibraryPlaylists.rows`). `saved`: this device's finished downloads, by
    /// `Download.id`: they play with no server. `online`: this device has a network.
    public func presentation(servers: [SignedInServer], playlists: [PagePlaylistRow] = [], destination: String?, down: Set<String>,
        display: DisplayCapabilities, idiom: DeviceIdiom = .phone, hideSpoilers: Bool, remembersTracks: Bool = false,
        prefer: String? = nil, mode: CopyChoice.Mode = .bestPicture, speeds: [String: Int] = [:],
        episodeArtwork: EpisodeArtwork = .still, initialSeason: Int? = nil, trakt: TraktScores? = nil, mine: Int? = nil, seerrCritics: Int? = nil,
        saved downloaded: Set<String> = [], online: Bool = true, signedOut: Set<String> = [], refusing: Set<String> = [],
        project: (MergedItem) -> MergedItem = { $0 }) -> PagePresentation {
        let names = servers.names
        let copies = self.copies(names: names)
        return PagePresentation(merged: project(merged), item: item, copies: copies, episodes: episodes.map(project), extras: extras.map(project), season: initialSeason ?? season,
            loaded: loaded, playlists: playlists, destination: destination, selected: selected,
            automaticCopy: CopyChoice.defaultCopy(copies, display: display, unreachable: down.union(failed), prefer: prefer, mode: mode),
            described: describedCopy(names: names, down: down, display: display, prefer: prefer, mode: mode), fallbackEpisode: next.map(project),
            servers: servers, down: down, unavailable: silent, idiom: idiom, hideSpoilers: hideSpoilers, remembersTracks: remembersTracks,
            episodesFailed: episodesFailed, speeds: speeds, episodeArtwork: episodeArtwork, trakt: trakt, mine: mine, seerrCritics: seerrCritics,
            saved: downloaded, online: online, signedOut: signedOut, refusing: refusing)
    }
}

extension BaseItem {
    /// A detail response or another list can omit fields that were already on the tile.
    func fillingTitleFields(from tile: BaseItem) -> BaseItem {
        var item = self
        item.genres = genres ?? tile.genres
        item.productionYear = productionYear ?? tile.productionYear
        item.runTimeTicks = runTimeTicks ?? tile.runTimeTicks
        item.officialRating = officialRating ?? tile.officialRating
        item.communityRating = communityRating ?? tile.communityRating
        item.criticRating = criticRating ?? tile.criticRating
        item.childCount = childCount ?? tile.childCount
        item.overview = overview ?? tile.overview
        item.providerIDs = providerIDs ?? tile.providerIDs
        item.remoteTrailers = remoteTrailers ?? tile.remoteTrailers
        if let tags = tile.imageTags { item.imageTags = (imageTags ?? [:]).merging(tags) { tag, _ in tag } }
        item.backdropImageTags = backdropImageTags ?? tile.backdropImageTags
        item.parentBackdropItemID = parentBackdropItemID ?? tile.parentBackdropItemID
        item.parentBackdropImageTags = parentBackdropImageTags ?? tile.parentBackdropImageTags
        item.parentLogoItemID = parentLogoItemID ?? tile.parentLogoItemID
        item.parentLogoImageTag = parentLogoImageTag ?? tile.parentLogoImageTag
        item.userData = userData ?? tile.userData
        return item
    }
}
