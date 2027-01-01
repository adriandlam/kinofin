import Foundation
import KinofinKit
import Observation

@MainActor @Observable public final class HomeModel {
    public typealias Fetch = @Sendable ([HomeSnapshotBuilder.Server]) async -> [HomeSnapshotBuilder.Result]
    public let titlePages = TitlePageCache()
    public private(set) var snapshot: HomeSnapshot? {
        didSet {
            if snapshot?.libraries ?? [] != libraries { libraries = snapshot?.libraries ?? [] }
            // Whatever was watched, wherever, moves in Continue Watching.
            if let before = oldValue?.continueWatching, let now = snapshot?.continueWatching {
                titlePages.learn(Set(before).symmetricDifference(now), servers: servers, down: failingIDs)
            }
        }
    }
    /// Every server's libraries, as Home was last told them. Apart from the snapshot, and set only when one changes:
    /// the tabs and the sidebar read it, and need not draw again for each film Home learns of.
    public private(set) var libraries: [ItemCopy] = []
    public var spotlightSnapshot: HomeSnapshot? {
        guard !servers.isEmpty else { return nil }
        return snapshot?.spotlightAccounts == GridRules.accountIDs(servers) ? snapshot : spotlightPartial
    }
    private var spotlightPartial: HomeSnapshot?
    /// Each person's Home as last shown since launch, by their accounts: there at once when they are chosen again.
    @ObservationIgnored private var homes: [[String]: HomeSnapshot] = [:]
    /// Counts the times Home became somebody else's: it cross-fades by this. By the person's name it began a moment too
    /// soon, and faded to another of the last person's films first.
    public private(set) var handovers = 0
    public var projectedSnapshot: HomeSnapshot? {
        snapshot.map { snapshot in
            HomeSnapshot(hero: snapshot.hero.map(projectWatched), continueWatching: snapshot.continueWatching.compactMap(projectContinueWatching),
                nextUp: snapshot.nextUp.map(projectWatched), recentMovies: snapshot.recentMovies.map(projectWatched),
                recentShows: snapshot.recentShows.map(projectWatched), savedAt: snapshot.savedAt)
        }
    }
    /// Continue Watching as Home lists it, which Siri and Shortcuts go by: without what was watched since, or taken off it,
    /// which Jellyfin goes on giving as Next Up. nil until Home is in.
    public var continueWatching: [MergedItem]? {
        snapshot?.continueWatching.compactMap(projectContinueWatching).filter { !$0.isPlayed }
    }
    /// Watched and favourite: every change goes through it, and every list here is read through its `project`.
    public let titles: TitleStateLog
    private var pendingResumeResets: Set<String> = []
    private var resumeResets: [String: Date]
    private var resumeResetsFile: URL { cache.folder.appending(path: "resume-resets.plist") }
    @ObservationIgnored private var watchedAccount = UUID()
    public var onChangeSaved: @MainActor (String, String, StateChange.Kind, Bool, Date) -> Void {
        get { titles.onChangeSaved }
        set { titles.onChangeSaved = newValue }
    }
    public private(set) var watchedFeedback = 0
    public var watchedIssue: String?
    public private(set) var watchedIssueTitle = ""
    public private(set) var watchlist: [WatchlistEntry]
    public private(set) var servers: [SignedInServer] = []
    public private(set) var isRefreshing = false
    /// Counts what Home was told, the answer to a mark too, which leaves `savedAt` as it is: the rows added to Home and the
    /// titles of hidden libraries are asked for again with each.
    public private(set) var revision = 0
    public let health: ServerHealth
    /// This device has a network. Without one, an unanswered server isn't the server's fault.
    public var online = true
    public var failingIDs: Set<String> { health.down.union(signedOutIDs).union(refusedIDs) }
    private var loadFailures: Set<String> = []
    /// The servers that refused the session at the last refresh: Settings › Servers says Signed Out and offers Sign In….
    /// Not one that a login proxy keeps Kinofin from, whose refusals read the same.
    public var signedOutIDs: Set<String> { endedIDs.isEmpty ? [] : endedIDs.subtracting(health.trouble.keys) }
    private var endedIDs: Set<String> = []
    /// The servers that answered and let this account have nothing: outside its hours, or away from its home network.
    /// Asked again with every refresh. Not one behind a login proxy that refuses, as above.
    public var refusedIDs: Set<String> { shutIDs.isEmpty ? [] : shutIDs.subtracting(health.trouble.keys) }
    private var shutIDs: Set<String> = [] { didSet { health.refusing = shutIDs } }
    private var builder = HomeSnapshotBuilder()
    private var asked: Date?
    @ObservationIgnored private var active = false
    @ObservationIgnored private let cache: HomeCache
    /// Where Home's file is written, off the main thread: at every refresh a large Home held an old iPhone's screen for up
    /// to a sixth of a second. One write after another, so an older Home never lands over a newer one, and signing out or
    /// Switch User waits for one on its way: the last person's never lands after them.
    @ObservationIgnored private let disk = DispatchQueue(label: "home-file", qos: .utility)
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let fetch: Fetch
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var refreshingPartially = false
    /// How often each server has been asked: a shelf that comes late joins unless its own server was asked again since.
    @ObservationIgnored private var asks: [String: Int] = [:]
    /// What changed on each server since it was last asked for Home. Its next question answers for all of it.
    @ObservationIgnored private var unasked: [String: HomeSnapshotBuilder.Changed] = [:]
    /// The libraries hidden in Settings, and those that were as their server was last asked.
    @ObservationIgnored public var hidden: @MainActor () -> Set<LibraryID> = { [] }
    @ObservationIgnored private var leftOut: Set<LibraryID> = []
    /// The servers still at work on a shelf that Home went on without, and whether one has said since that titles were
    /// added. That waits for the shelf: asked anew with each word, a server whose newest take it longer than its scan's
    /// next word never had them shown.
    @ObservationIgnored private var working: [String: Bool] = [:]
    @ObservationIgnored private var generation = UUID()

    /// `titles`: the log a library already keeps beside this cache (the Mac's); nil keeps one there.
    /// `recovered`: what a server that is back runs in place of asking it alone here (the Mac's `refreshHome(only:)`,
    /// which asks it through this model and then loads its playlists and keep rules). `health.recovered` has one
    /// slot, and this init is its only writer.
    public init(cache: HomeCache = HomeCache(), now: @escaping @Sendable () -> Date = { Date() }, health: ServerHealth = ServerHealth(),
        titles: TitleStateLog? = nil, recovered: (@MainActor (String) async -> Void)? = nil,
        fetch: @escaping Fetch = { await HomeSnapshotBuilder.fetch($0) }
    ) {
        self.cache = cache; self.now = now; self.fetch = fetch; self.health = health
        self.titles = titles ?? TitleStateLog(folder: cache.folder)
        let file = cache.folder.appending(path: "resume-resets.plist")
        resumeResets = (try? PropertyListDecoder().decode([String: Date].self, from: Data(contentsOf: file))) ?? [:]
        snapshot = cache.load()
        watchlist = cache.loadWatchlist() ?? []
        libraries = snapshot?.libraries ?? []
        health.recovered = { [weak self] id in
            if let recovered { await recovered(id) } else { _ = await self?.refresh(unlessFresh: false, only: id) }
        }
    }

    public func presentation(targets: [RemoteTarget], preferences: BrowsePreferences = BrowsePreferences(),
        visibility: LibraryVisibility = LibraryVisibility(), pinned: [HomePin.Source: [MergedItem]] = [:],
        traktLists: [Int: [WatchlistEntry]] = [:], trakt: (MergedItem) -> TraktScores? = { _ in nil },
        critics: (MergedItem) -> Int? = { _ in nil }, saved: Set<String> = []) -> HomePresentation {
        HomePresentation(snapshot: projectedSnapshot, watchlist: projectWatchlist(watchlist), servers: servers, allServersDown: allServersDown, targets: targets,
            // Still being asked at launch: its pictures stay its own rather than change to another server's and back.
            down: failingIDs.subtracting(health.pending), preferences: preferences,
            visibility: visibility, pinned: pinned.mapValues { $0.map(projectWatched) }, traktLists: traktLists.mapValues(projectWatchlist), trakt: trakt, critics: critics, saved: saved)
    }

    private func projectWatchlist(_ entries: [WatchlistEntry]) -> [WatchlistEntry] {
        entries.map { entry in
            var entry = entry
            entry.owned = entry.owned.map(projectWatched)
            return entry
        }
    }

    public func watchlistPage(knownEmpty: Bool, visibility: LibraryVisibility, saved: Set<String> = []) -> HomeShelfPage {
        if knownEmpty { return HomeShelfPage(watchlist: []) }
        let tiles = HomeTile.traktTiles(projectWatchlist(watchlist), visibility: visibility, servers: servers, down: failingIDs, saved: saved)
        return HomeShelfPage(watchlist: watchlist.isEmpty ? nil : tiles)
    }

    public func shelfPage(_ kind: HomeShelfKind, preferences: BrowsePreferences, visibility: LibraryVisibility,
        saved: Set<String> = []) -> HomeShelfPage {
        let row = HomeRow.builtIn(kind)
        let empty: [HomeTile]? = snapshot == nil ? nil : []
        guard preferences.home.visible(builtIns: [kind], pins: []).contains(row) else {
            return HomeShelfPage(row: row, tiles: empty)
        }
        let tiles: [HomeTile]?
        switch kind {
        case .upNext:
            tiles = continueWatching?.map {
                HomeTile(item: $0, landscape: true, servers: servers, down: failingIDs, episodeArtwork: preferences.episodeArtwork, saved: saved)
            }
        case .watchlist:
            let entries = HomeTile.traktTiles(projectWatchlist(watchlist), visibility: visibility, servers: servers, down: failingIDs, saved: saved)
            tiles = entries.isEmpty ? empty : entries
        case .movies, .shows:
            tiles = snapshot.map {
                visibility.recent((kind == .movies ? $0.recentMovies : $0.recentShows).map(projectWatched),
                    hideWatched: preferences.hideWatchedRecentlyAdded)
                    .map { HomeTile(item: $0, landscape: false, servers: servers, down: failingIDs, saved: saved) }
            }
        }
        return HomeShelfPage(row: row, tiles: tiles)
    }

    /// Every server that still has a session is out of reach. One that refused the session answered: it waits for
    /// Sign In…, which Try Again can't do (`allSignedOut`).
    public var allServersDown: Bool {
        servers.contains { !signedOutIDs.contains($0.id) }
            && servers.allSatisfy { signedOutIDs.contains($0.id) || unreachableIDs.contains($0.id) }
    }
    /// Every server refused the session: Home asks to sign in again rather than saying it can't reach them.
    public var allSignedOut: Bool { !servers.isEmpty && servers.allSatisfy { signedOutIDs.contains($0.id) } }
    /// No server to play from: Home shows what is downloaded in place of its shelves.
    public var isOffline: Bool { allServersDown || allSignedOut }
    /// Whether a page of the library shows only what is downloaded: with no server in reach, as Home does (owner,
    /// 2026-12-24). One that is open already keeps its titles, faded, until it is opened again or pulled: a tunnel would
    /// lose the place in it. `held`: what this said last for the page, nil as it opens. `bare`: it has no list of its own
    /// to keep, and shows the downloads until one has come. nil: not known yet.
    public func onlyDownloaded(_ held: Bool?, bare: Bool = false) -> Bool? {
        // Before the check under way: a server known to be away is away until it answers.
        if isOffline { return bare || held ?? true }
        // Before `connecting` is read: that goes on and off for every server asked, and an open grid was drawn again each time.
        if held == false { return false }
        return health.connecting || bare && held == true ? held : false
    }
    /// When a server last answered, of those that are silent now: one that refused the session or the account answered.
    public var lastReached: Date? {
        servers.filter { !signedOutIDs.contains($0.id) && !refusedIDs.contains($0.id) }.compactMap { health.lastReached[$0.id] }.max()
    }
    /// The unreachable servers, leaving out those that need a new session and those still being asked at launch.
    public var unreachableIDs: Set<String> { failingIDs.subtracting(signedOutIDs).subtracting(health.pending) }
    /// Where the servers known to be away would be asked for a picture (`ImageLoader.setAway`). One that refuses the session
    /// still gives them, and nothing says yet that one still being asked at launch is away. Not an address another server
    /// here answers at: one set up anew has another ID, and its old entry held back every picture of the new one's.
    public var awayAddresses: Set<URL> {
        let away = health.down.subtracting(health.pending)
        func addresses(away gone: Bool) -> Set<URL> {
            Set(servers.filter { away.contains($0.id) == gone }.map(\.client.baseURL))
        }
        return addresses(away: true).subtracting(addresses(away: false))
    }
    public var serverNames: [String] { Self.names(servers) }
    /// Each once, in the accounts' order, as every line that names them has it.
    private static func names(_ servers: [SignedInServer]) -> [String] {
        servers.map(\.name).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// The Libraries page, and whether Library and the sidebar have a row for it.
    public func serverLibraries(visibility: LibraryVisibility) -> ServerLibraries {
        ServerLibraries(libraries, servers: servers, visibility: visibility)
    }

    /// The servers with live TV for this person: one lists a view for it only for those who may watch, and with a tuner.
    /// One that is silent just now is among them.
    public var liveTVServers: [SignedInServer] {
        let theirs = Set(libraries.filter { $0.item.collectionType == .liveTV }.map(\.serverID))
        return servers.filter { theirs.contains($0.id) }
    }

    /// The page of a library that has a row on Home.
    public func grid(library id: LibraryID, title: String) -> GridKind {
        let known = libraries.first { $0.serverID == id.server && $0.item.id == id.item }
        let named = BaseItem(id: id.item, name: title, serverID: id.server, type: .collectionFolder)
        return .library(known ?? ItemCopy(serverID: id.server, item: named))
    }

    /// Whether a server may have home or music videos to search for: without a library for them it is asked for less.
    public func mayHaveClips(_ server: String) -> Bool {
        let kinds = libraries.filter { $0.serverID == server }.map(\.item.collectionType)
        return kinds.isEmpty || kinds.contains { [nil, .homeVideos, .musicVideos].contains($0) }
    }

    /// Why a page none of the servers answered for has nothing to show. `on`: the one server a playlist lives on.
    public func blankPage(on server: String? = nil) -> BlankPage {
        let asked = servers.filter { server == nil || $0.id == server }
        if !online { return .offline }
        if !asked.isEmpty, asked.allSatisfy({ signedOutIDs.contains($0.id) }) { return .signedOut(Self.names(asked)) }
        if health.connecting { return .connecting }
        let away = asked.filter { !signedOutIDs.contains($0.id) }
        if let first = away.first, let trouble = health.trouble[first.id], away.allSatisfy({ health.trouble[$0.id] != nil }) {
            return .blocked(id: first.id, name: first.name, ConnectionState(trouble))
        }
        if !away.isEmpty, away.allSatisfy({ refusedIDs.contains($0.id) }) { return .refused(Self.names(away)) }
        return .unreachable(Self.names(away.filter { !refusedIDs.contains($0.id) }))
    }

    /// The server a line is about, when its login proxy or its certificate keeps Kinofin away: only the person can put
    /// that right, so what helps stands in Try Again's place. Found by the line's own words (`awayNote`), which is all a
    /// title's page has.
    public func blocked(in line: String) -> String? {
        let trouble = health.trouble
        guard online, !trouble.isEmpty else { return nil }
        return servers.map(\.id).first { trouble[$0] != nil && awayNote([$0]).map(line.hasPrefix) == true }
    }

    /// What helps with a server that has no session, or that something stands in front of: a button's words.
    public func action(for server: String) -> String {
        (health.trouble[server].map(ConnectionState.init) ?? .signedOut).action ?? ""
    }

    /// Why nothing on these servers plays, when none of them can be used: the one reason a title's page, Play from a tile
    /// and every list give.
    public func awayNote(_ ids: [String]) -> String? {
        PageRules.downNote(servers: ids, down: servers.names.filter { failingIDs.contains($0.key) },
            signedOut: servers.names.filter { signedOutIDs.contains($0.key) },
            refusing: servers.names.filter { refusedIDs.contains($0.key) }, online: online)
    }

    /// Over every list while a server is away. Not while the first check since launch is on its way.
    public var awayLine: AwayLine? {
        let away = servers.map(\.id).filter { signedOutIDs.contains($0) || unreachableIDs.contains($0) }
        guard let note = awayNote(away) else { return nil }
        return AwayLine(text: away.count == servers.count || !online ? note : EmptyStateWords.missing(note),
            // Sign In… stands on Home while another server works, and once is enough.
            signIn: allSignedOut ? away.first : nil, canRetry: online && away.contains { !signedOutIDs.contains($0) })
    }

    /// Over Home's shelves, when some servers signed this person out and another still works.
    public var signedOutLine: AwayLine? {
        let out = servers.map(\.id).filter(signedOutIDs.contains)
        guard online, !allSignedOut, let note = awayNote(out) else { return nil }
        return AwayLine(text: note + ".", signIn: out.first, canRetry: false)
    }

    /// Some servers gave no answer for a title or a list (nil: which isn't known): whether they are away or have signed
    /// this person out is asked now, so the page and Play name it from the first moment and not at the next check. Also
    /// with no network, which may be back in the second a check waits. True: one of them is there after all, and a
    /// title's page asks it once more.
    @discardableResult public func findOut(_ ids: Set<String>? = nil) async -> Bool {
        // Of those in use now. After Switch User the last person's servers aren't failing, nor are they there, and their
        // page went on to ask the next person's.
        func there(_ ids: Set<String>) -> Set<String> { ids.intersection(servers.map(\.id)).subtracting(failingIDs) }
        let unknown = there(ids ?? Set(servers.map(\.id)))
        guard !unknown.isEmpty else { return false }
        await health.check(only: unknown)
        for id in there(unknown) { await refresh(unlessFresh: false, only: id) }
        return health.foreground && !there(unknown).isEmpty
    }

    /// Whether a page should ask once more, by `force`: a server that gave it no answer is there after all, or one was
    /// still looking for its film.
    public func asksAgain(_ page: TitlePageModel) async -> Bool {
        if page.isCutShort { return health.foreground }
        return await findOut(page.missed)
    }

    /// A title's page, or that of a show's next episode, which its show's page asks for: only its answer has the files.
    public func load(_ page: TitlePageModel, force: Bool = false) async {
        await page.load(servers: servers, down: failingIDs, force: force)
        // It answers after all: opened in the moment it was away, the page would have stayed grey. Once more, not for ever.
        if await asksAgain(page) { await page.load(servers: servers, down: failingIDs, force: true) }
    }

    /// Play or a link found nothing on these servers: why, as a sentence, when the servers are the reason.
    public func whyItCantPlay(on ids: [String]) async -> String? {
        await findOut(Set(ids))
        return awayNote(ids).map {
            if !online { return "\($0)." }
            if !signedOutIDs.isDisjoint(with: ids) { return "\($0). Sign in again in Settings › Servers." }
            return ids.contains { health.trouble[$0] != nil } ? String(localized: "\($0). See Settings › Servers.") : "\($0)."
        }
    }

    /// What Resume Watching plays: the first title of Continue Watching with a copy on a server that is there, or on this
    /// device; else, of the downloads part way through (`underWay`), the one watched last. With no server at all the
    /// downloads go first, as Home shows them then: Continue Watching is from before. nil: `whyNothingResumes`.
    /// A server that was there a moment ago and gave Home no answer is asked first whether it is there. Taken for away, one
    /// that only missed a single request had its film passed over; taken for there, one that is off had Play fail.
    public func resumed(underWay: [MergedItem], isHere: (MergedItem) -> Bool) async -> MergedItem? {
        await findOut(loadFailures)
        let away = failingIDs
        let row = continueWatching ?? []
        return (isOffline ? underWay + row : row + underWay).first { title in
            !Reachability.dimmed(title.copies.map(\.serverID), down: away) || isHere(title)
        }
    }

    /// Why it has nothing to play, as a sentence: the servers of the first title, or all of them, are away; or nothing is
    /// started.
    public func whyNothingResumes() async -> String {
        let ids = continueWatching?.first?.copies.map(\.serverID) ?? servers.map(\.id)
        if failingIDs.isSuperset(of: ids), let why = await whyItCantPlay(on: ids) { return why }
        return String(localized: "Nothing is in Continue Watching.")
    }

    /// Whether trying again may help, after `whyItCantPlay`: not when every one of them has signed this person out.
    public func mayPlayLater(on ids: [String]) -> Bool { ids.contains { !signedOutIDs.contains($0) } }

    /// Try Again and a pull on any page: the servers that are away say first whether they are back, or the page would
    /// still leave them out. Nothing to ask while none is.
    public func askAway() async {
        guard !failingIDs.isEmpty else { return }
        await health.check()
        await refresh()
    }
    /// For a page left open, as `failingIDs` changes: whether one of `servers`, those it asks, was away and can be
    /// asked again. Not one that gets its sign-in only with its answer: the page has its client a moment later, and
    /// goes by that (`LibraryBrowseModel.revision`).
    public func isBack(after old: Set<String>, among servers: [SignedInServer]) -> Bool {
        let back = old.subtracting(failingIDs)
        return servers.contains { back.contains($0.id) && $0.client.token != nil }
    }
    /// Under Nothing Here Yet: what may be behind it.
    public var emptyDetail: String {
        failingIDs.isEmpty ? EmptyStateWords.home(servers: servers.count) : EmptyStateWords.incomplete
    }

    public func replaceServers(_ servers: [SignedInServer]) async {
        generation = UUID()
        refreshTask?.cancel(); refreshTask = nil; isRefreshing = false
        let previous = self.servers.isEmpty ? snapshot?.spotlightAccounts : GridRules.accountIDs(self.servers)
        let changed = Set(servers.compactMap { server -> String? in
            guard let previous, previous.contains(where: { $0.hasPrefix(server.id + "/") }),
                !previous.contains("\(server.id)/\(server.client.userID ?? "")") else { return nil }
            return server.id
        })
        if GridRules.accountIDs(self.servers) != GridRules.accountIDs(servers) {
            titlePages.reset()
            spotlightPartial = nil
            pendingResumeResets = []
            watchedIssue = nil; watchedAccount = UUID()
        }
        let allowed = Set(servers.map(\.id)).subtracting(changed)
        for id in Set(self.servers.map(\.id)).subtracting(allowed).union(changed) { builder.reset(server: id) }
        titlePages.expire(without: servers.signedIn(since: self.servers))
        self.servers = servers
        titles.replaceServers(servers)
        asked = nil; loadFailures = []; endedIDs = []; shutIDs = []; unasked = [:]
        leftOut = []
        working = [:]
        health.replaceServers(servers)
        if servers.isEmpty { snapshot = nil; homes = [:]; watchlist = []; disk.sync { cache.clear() }; return }
        let accounts = GridRules.accountIDs(servers)
        let someoneElse = previous.map { Set($0).isDisjoint(with: accounts) } ?? false
        func kept(_ items: [MergedItem]) -> [MergedItem] {
            items.compactMap { item in
                let copies = someoneElse ? [] : item.copies.filter { allowed.contains($0.serverID) }
                return copies.isEmpty ? nil : MergedItem(id: item.id, copies: copies)
            }
        }
        if someoneElse, let previous {
            // Their own Home, or none yet, which loads. The last person's, emptied of all that was theirs, read as a
            // library with nothing in it until the servers had answered. One that was empty is asked for again too.
            handovers += 1
            homes[previous] = snapshot
            snapshot = nil
            if let theirs = homes[accounts], !isBlank(theirs) { snapshot = theirs }
        } else if var old = snapshot {
            old.hero = kept(old.hero); old.continueWatching = kept(old.continueWatching); old.nextUp = kept(old.nextUp)
            old.recentMovies = kept(old.recentMovies); old.recentShows = kept(old.recentShows)
            old.libraries = old.libraries?.filter { allowed.contains($0.serverID) }
            snapshot = old
        }
        // Somebody else's now, or one server of several signed out of: while Trakt doesn't answer nothing matches its
        // list again, and what only that server had went on standing there as in the library.
        if let previous, !Set(previous).isSubset(of: accounts) {
            disk.sync { cache.save(snapshot) }
            let theirs = someoneElse ? [] : allowed
            watchlist = watchlist.owned(on: theirs)
            // The one saved, which is the one held unless the Mac saved its own there since.
            if let saved = cache.loadWatchlist() { cache.saveWatchlist(saved.owned(on: theirs)) }
        }
        if active { await refresh() }
    }

    func setWatchlist(_ entries: [WatchlistEntry], saved: Bool) {
        watchlist = entries
        cache.saveWatchlist(saved ? entries : nil)
    }

    /// Whether the app counts as in front. Control Center, a call or the app switcher only cover it: its connections
    /// stay, and nothing is asked again afterwards. Not on the way in, nor with a server away: what was switched on in
    /// Control Center may be the way to it.
    public func isInFront(active: Bool, covered: Bool) -> Bool {
        active || covered && self.active && failingIDs.isEmpty
    }

    public func setActive(_ active: Bool) async {
        self.active = active
        guard active else { return }
        titlePages.forgetWhole()
        // Nobody told Kinofin what was watched elsewhere while it was left: Play on a show's page left open started the
        // episode already seen on the TV. It asks again with Home, by the same minute.
        if let asked, now().timeIntervalSince(asked) >= HomeSnapshotBuilder.freshFor { titlePages.expire() }
        await refresh(unlessFresh: true)
    }

    public func refresh(unlessFresh: Bool = false) async {
        await refresh(unlessFresh: unlessFresh, only: nil)
    }

    /// Returns once the refresh in flight, if any, has landed: a change made here asks again after it, since it was
    /// asked before the servers had the change.
    public func settled() async { await refreshTask?.value }

    /// `only`: a server that is back, asked alone. True when this call asked the servers itself; false when what is
    /// held is fresh, or a refresh another caller started answers for it: what follows a refresh (the Mac's playlists
    /// and keep rules) is done once, by the caller that started it.
    /// `about`: what a mark changed, by server. Those are asked for Continue Watching and the shelves it stands on. The
    /// rest of Home stays as it is, and as old: the next return or pull asks for all of it. With 30 libraries on each of
    /// three servers a mark was 234 questions. All of Home is still asked for while none has come whole, when nobody can
    /// say what changed, and when the servers it changed on are away.
    @discardableResult public func refresh(
        unlessFresh: Bool, only recoveredID: String?, about changes: [String: HomeSnapshotBuilder.Changed] = [:]
    ) async -> Bool {
        guard !servers.isEmpty else { return false }
        // With a server away it is fresh for a moment only. iOS asks four times in a row for the titles Siri may name,
        // and each time the other servers sent all of their Home.
        let freshFor = failingIDs.isEmpty ? HomeSnapshotBuilder.freshFor : 5
        if unlessFresh, snapshot != nil, unasked.isEmpty, let asked, now().timeIntervalSince(asked) < freshFor {
            return false
        }
        let changes = changes.filter { !failingIDs.contains($0.key) }
        let isMark = asked != nil && snapshot != nil && !changes.isEmpty && !changes.values.contains(where: \.isEmpty)
        if isMark { note(changes) }
        let isPartial = isMark || recoveredID != nil
        // A server that hasn't said who it is gets no request below. Try Again and a pull ask it that now, not at the next
        // check, and the sign-in it gets for its answer brings a refresh of its own.
        let unnamed = unlessFresh || isPartial ? [] : health.unverified
        async let named: Void = unnamed.isEmpty ? () : health.check(only: unnamed)
        if servers.allSatisfy({ unnamed.contains($0.id) }) { await named; return false }
        let generation = generation
        while let refreshTask {
            let alreadyRefreshingAll = !refreshingPartially
            await refreshTask.value
            guard self.generation == generation, !Task.isCancelled else { return false }
            if alreadyRefreshingAll && !isPartial {
                // What was noted since that one asked isn't in its answer.
                let noted = unasked.filter { !failingIDs.contains($0.key) }
                return noted.isEmpty ? false : await refresh(unlessFresh: false, only: nil, about: noted)
            }
        }
        // Of several that waited the first asks for all, or a whole refresh has meanwhile.
        if isMark, unasked.isEmpty { return false }
        // Continue Watching is right as soon as its server has said it: after a film, a mark or back in the app it waited
        // for the newest of every library. Not on the first Home: they would come in above it, and push it down.
        let first: (@Sendable (HomeSnapshotBuilder.Result) async -> Void)? = snapshot == nil ? nil : {
            @MainActor [weak self] rows in
            guard let self, self.generation == generation, self.builder.isNews(rows) else { return }
            self.showMeanwhile([rows], inPlace: true)
        }
        let serverIDs = servers.map(\.id)
        let hidden = hidden()
        let unverified = health.unverified
        /// Not for a mark, which asks at once.
        func waits(_ id: String) -> Bool { working[id] != nil && changes[id]?.isAll != false }
        if isMark { for id in unasked.keys where waits(id) { working[id] = true } }
        var inputs = servers.filter { !unverified.contains($0.id) && (recoveredID == nil || $0.id == recoveredID) }
            .filter { !isMark || unasked[$0.id] != nil && !failingIDs.contains($0.id) && !waits($0.id) }
            .map { builder.asking($0, about: isMark ? unasked[$0.id] : nil, hidden: hidden, first: first) }
        // One known to be away held up what the others had for ten seconds. With every one away all are asked, or Try
        // Again would do nothing.
        let away = isPartial ? [] : health.recheckDown()
        if inputs.contains(where: { !away.contains($0.id) }) { inputs.removeAll { away.contains($0.id) } }
        guard !inputs.isEmpty else { return false }
        let checked = Set(inputs.map(\.id))
        let unchecked = Set(serverIDs).subtracting(checked)
        refreshingPartially = isPartial
        isRefreshing = true
        for id in checked {
            asks[id, default: 0] += 1
            unasked[id] = nil
            working[id] = nil
        }
        leftOut = leftOut.filter { !checked.contains($0.server) }.union(hidden.filter { checked.contains($0.server) })
        titles.asked(checked)
        let asks = asks
        let fetch = fetch
        // Not the caller's task: Home's view torn down mid-refresh at launch cancelled every request, and both
        // servers read as unreachable (owner, 2026-12-06).
        let work = Task { [weak self] in
            let found = await answers(to: inputs.map { input in { @Sendable in await fetch([input]) } },
                patience: PageBuilder.patience,
                enough: { $0.contains { if case .home = $0.outcome { true } else { false } } },
                late: { [weak self] found in
                    guard let self, self.generation == generation else { return }
                    self.showMeanwhile(found.flatMap(\.answer), inPlace: isMark)
                })
            guard let self, self.generation == generation else { return }
            let results = found.flatMap(\.answer)
            let date = self.now()
            if !isPartial { self.asked = date }
            let failed = Set(results.compactMap { result -> String? in
                if case .home = result.outcome { nil } else { result.serverID }
            })
            self.loadFailures = self.loadFailures.subtracting(checked).union(failed).union(unverified)
                .union(away.subtracting(checked))
            let signedOut = Set(results.compactMap { result -> String? in
                if case .needsSignIn = result.outcome { result.serverID } else { nil }
            })
            self.endedIDs = self.endedIDs.subtracting(checked).union(signedOut)
            let refusing = Set(results.compactMap { result -> String? in
                if case .refused = result.outcome { result.serverID } else { nil }
            })
            // A login proxy refuses in Jellyfin's words: what every server answers for anybody tells them apart.
            let doubted = signedOut.union(refusing).filter { id in
                self.servers.contains { $0.id == id && !ServerAccess.headers(at: $0.client.baseURL).isEmpty }
            }
            // One that refused before goes on counting while it is checked: an open list took it for a server that is
            // back, every 30 seconds. The check alone mustn't know: it would ask Home, which is waiting for it here.
            self.shutIDs = self.shutIDs.subtracting(checked.subtracting(refusing)).union(refusing.subtracting(doubted))
            self.health.refusing.subtract(doubted)
            let silent = Set(results.compactMap { result -> String? in
                if case .unreachable = result.outcome { result.serverID } else { nil }
            })
            self.health.recordHome(checked: checked, failed: silent)
            if !doubted.isEmpty { await self.health.check(only: doubted) }
            guard self.generation == generation else { return }
            // Not before its check: Home asks a refusing server again after each one, and this would go round and round.
            self.shutIDs = self.shutIDs.union(refusing)
            let carried = silent.union(refusing).union(unchecked.subtracting(self.signedOutIDs))
            let savedAt = isMark ? self.snapshot?.savedAt : date
            if let snapshot = self.builder.combine(results, servers: serverIDs, silent: carried,
                previous: self.snapshot, savedAt: savedAt, inPlace: isMark), !self.isBlank(snapshot) || !results.contains(where: { $0.rest != nil }) {
                let accounts = GridRules.accountIDs(self.servers)
                var shown = snapshot
                if self.loadFailures.isEmpty || self.snapshot?.spotlightAccounts == accounts {
                    shown.spotlightAccounts = accounts
                    self.spotlightPartial = nil
                } else {
                    var answered = HomeSnapshotBuilder()
                    self.spotlightPartial = answered.combine(results, servers: serverIDs, silent: carried,
                        previous: self.spotlightPartial, savedAt: date)
                }
                self.snapshot = shown
                self.revision += 1
                self.save(shown)
            }
            // A server back: what waited for it goes now. Home was asked before, so what went shows over its answer.
            let before = self.titles.waiting
            await self.titles.flush(excluding: self.failingIDs)
            guard self.generation == generation else { return }
            let sent = before.filter { !self.titles.waiting.contains($0) }
            if !sent.isEmpty { self.snapshot = self.snapshot?.overlaying(sent); self.builder.overlay(sent) }
            self.isRefreshing = false
            self.refreshTask = nil
            // A shelf its server needed longer for joins when it comes, unless that server has been asked again since.
            for result in results {
                guard let rest = result.rest else { continue }
                let id = result.serverID
                self.working[id] = false
                Task { [weak self] in
                    let late = await rest()
                    guard let self, self.generation == generation, self.asks[id] == asks[id] else { return }
                    let hasNews = self.working.removeValue(forKey: id) == true
                    self.showMeanwhile([late], last: true, inPlace: true)
                    if let snapshot = self.snapshot { self.save(snapshot) }
                    // Behind another app it stays noted: the return asks.
                    if hasNews, self.health.foreground, let news = self.unasked[id] {
                        await self.refresh(unlessFresh: false, only: nil, about: [id: news])
                    }
                }
            }
        }
        refreshTask = work
        await work.value
        await named
        // One of them has signed this person out: only a whole answer takes its titles off Home.
        if isMark, self.generation == generation, !checked.isDisjoint(with: endedIDs) {
            return await refresh(unlessFresh: false, only: nil)
        }
        await saved()
        return true
    }

    private func save(_ snapshot: HomeSnapshot) { disk.async { [cache] in cache.save(snapshot) } }

    /// Returns once what was shown last is on the disk.
    func saved() async { await withCheckedContinuation { done in disk.async { done.resume() } } }

    /// What has come while a server is still being waited for, whose titles stay as they were. Neither saved nor
    /// fresh, and system search keeps what it had. `last`: nothing more is coming.
    private func showMeanwhile(_ results: [HomeSnapshotBuilder.Result], last: Bool = false, inPlace: Bool = false) {
        let ids = servers.map(\.id)
        let refused = results.filter { if case .needsSignIn = $0.outcome { true } else { false } }.map(\.serverID)
        guard var shown = builder.combine(results, servers: ids, silent: Set(ids).subtracting(signedOutIDs).subtracting(refused),
            previous: snapshot, savedAt: snapshot?.savedAt ?? now(), inPlace: inPlace), last || !isBlank(shown) else { return }
        shown.spotlightAccounts = snapshot?.spotlightAccounts
        snapshot = shown
    }

    /// A first Home with nothing on it. While more is still coming Home stays loading: it isn't an empty library yet.
    private func isBlank(_ home: HomeSnapshot) -> Bool {
        snapshot == nil && HomeShelfKind.visible(snapshot: home, watchlistEmpty: true).isEmpty
    }
}

extension HomeModel {
    public func playbackReport(_ waiting: StateChange.Kind?, server: SignedInServer, copy: PlayableCopy) async {
        titlePages.played([copy.itemID], on: server.id)
        await titles.wait(waiting, itemID: copy.itemID, server: server)
    }
    public func pendingTitleChanges() -> [StateChange] { titles.pending }

    /// What the title's page was told a moment ago, for a Play here, with what was changed here since over it. Nothing while
    /// another device has the title open: where it stands moves there, and its server says so only once it is closed.
    public func answersForPlay(_ item: MergedItem, down: Set<String>, remote: RemoteModel? = nil) -> [ItemCopy]? {
        let told = titlePages.onScreen(item)?.answersForPlay(down: down)
        guard remote?.hasOpen(item) != true else { return nil }
        return told?.map { ItemCopy(serverID: $0.serverID, item: projectWatched($0.item, server: $0.serverID)) }
    }

    public func change(_ item: MergedItem, favorite: Bool? = nil, played: Bool? = nil) async {
        if let favorite { await send(item, .favorite(favorite)) }
        else if let played { await markWatched(item, played) }
    }

    /// A change that didn't get through brings the alert, in the log's words.
    @discardableResult private func send(_ item: MergedItem, _ kind: StateChange.Kind) async -> Bool {
        settled(await titles.change(item, kind, skipping: failingIDs, away: unreachableIDs))
    }
    @discardableResult private func settled(_ outcome: TitleStateLog.Outcome) -> Bool {
        if case .refused(let failure?) = outcome { (watchedIssueTitle, watchedIssue) = (failure.title, failure.message) }
        return outcome == .sent
    }

    private func resumeKey(server: SignedInServer, itemID: String) -> String {
        "\(server.id)/\(server.client.userID ?? "")/\(itemID)"
    }

    private func hidesResume(_ item: BaseItem, serverID: String) -> Bool {
        guard !pendingResumeResets.isEmpty || !resumeResets.isEmpty,
            let server = servers.first(where: { $0.id == serverID }) else { return false }
        return hidesResume(key: resumeKey(server: server, itemID: item.id), lastPlayed: item.userData?.lastPlayedDate)
    }

    private func hidesResume(key: String, lastPlayed: Date?) -> Bool {
        if pendingResumeResets.contains(key) { return true }
        guard let clearedThrough = resumeResets[key] else { return false }
        return (lastPlayed ?? .distantPast) <= clearedThrough
    }

    public func projectContinueWatching(_ item: MergedItem) -> MergedItem? {
        if !pendingResumeResets.isEmpty || !resumeResets.isEmpty {
            let lastPlayed = item.lastPlayed
            // A merged tile stays hidden even if a different server still offers an older resume point for it.
            if servers.contains(where: { hidesResume(key: resumeKey(server: $0, itemID: "shelf/\(item.id)"), lastPlayed: lastPlayed) }) {
                return nil
            }
        }
        return projectWatched(item)
    }

    public func removeFromContinueWatching(_ item: MergedItem) async {
        guard let copy = TouchItemMenu.resumeCopy(for: projectWatched(item)),
            let server = servers.first(where: { $0.id == copy.serverID }) else { return }
        let key = resumeKey(server: server, itemID: copy.item.id)
        let shelfKey = resumeKey(server: server, itemID: "shelf/\(item.id)")
        guard !pendingResumeResets.contains(shelfKey), pendingResumeResets.insert(key).inserted else { return }
        pendingResumeResets.insert(shelfKey)
        let account = watchedAccount
        let requested = now()
        // Play goes by it from now on: it asks the servers, and resumed what had just been taken off.
        let clearing = StateChange(
            kind: .cleared(at: max(copy.item.userData?.lastPlayedDate ?? .distantPast, requested)),
            itemID: copy.item.id, serverID: server.id)
        titles.clearing.append(clearing)
        defer { titles.clearing.removeAll { $0 == clearing } }
        // Let an older refresh finish flushing queued progress before clearing it on the server.
        await refreshTask?.value
        guard account == watchedAccount else { return }
        do {
            do {
                // A server known to be away isn't waited for: the change is kept at once. Whatever sits at an
                // address that hasn't answered as its server gets no token, as in a refresh, and is kept too.
                guard !health.unverified.contains(server.id), !unreachableIDs.contains(server.id),
                    let current = servers.first(where: { $0.id == server.id }) else { throw JellyfinError.unreachable }
                try await titles.clearResumePosition(itemID: copy.item.id, server: current, through: requested)
            } catch where StateQueue.waits(error) {
                await titles.wait(.cleared(at: requested), itemID: copy.item.id, server: server)
            }
            guard account == watchedAccount else { return }
            // Jellyfin may return the same episode as Next Up once its resume point is gone.
            resumeResets[key] = max(copy.item.userData?.lastPlayedDate ?? .distantPast, requested)
            resumeResets[shelfKey] = max(item.lastPlayed ?? .distantPast, requested)
            try? FileManager.default.createDirectory(at: cache.folder, withIntermediateDirectories: true)
            try? PropertyListEncoder().encode(resumeResets).write(to: resumeResetsFile, options: .atomic)
        } catch {
            guard account == watchedAccount else { return }
            watchedIssueTitle = "Couldn’t Remove from Continue Watching"
            watchedIssue = String(localized: "\(server.name) didn’t save the change.")
        }
        pendingResumeResets.remove(key)
        pendingResumeResets.remove(shelfKey)
    }

    /// The same overlay drives lists, menus and pages: what was changed here, and the places still waiting for a server.
    /// Failed copies lose only their pending overlay.
    public func projectWatched(_ item: MergedItem) -> MergedItem {
        // Nothing to lay over it (the usual case): the item itself, not a copy, since Home maps every list through
        // this each time it draws. The same for a title with no place to take away: from the day one was taken off Continue
        // Watching, every title of every list was a copy.
        guard !pendingResumeResets.isEmpty || !resumeResets.isEmpty,
            item.copies.contains(where: { ($0.item.userData?.playbackPositionTicks ?? 0) > 0 })
        else { return titles.shown(item) }
        return MergedItem(id: item.id, copies: item.copies.map { copy in
            ItemCopy(serverID: copy.serverID, item: projectWatched(copy.item, server: copy.serverID))
        })
    }

    public func projectWatched(_ item: BaseItem, server: String) -> BaseItem {
        var item = item
        if hidesResume(item, serverID: server) { item.userData?.playbackPositionTicks = 0 }
        return titles.shown(item, server: server)
    }

    @discardableResult public func markWatched(_ item: MergedItem, _ played: Bool) async -> Bool {
        // The tap's own soft impact, as the check fades in; a failure brings the alert after.
        watchedFeedback += 1
        let sent = await send(item, .played(played))
        if sent {
            Task {
                await titlesChanged(HomeSnapshotBuilder.Changed.marking(item.copies))
                // Continue Watching needn't move for it.
                titlePages.learn([item], servers: servers, down: failingIDs)
            }
        }
        return sent
    }

    /// A season, or everything up to an episode; `undoing`, a mark made then, back to what it was.
    public func mark(_ mark: EpisodesMark, at: Date = Date(), undoing made: Date? = nil) async {
        watchedFeedback += 1
        settled(await titles.change(mark, at: at, undoing: made, away: unreachableIDs))
        // One episode refused, the others are marked all the same.
        await titlesChanged(HomeSnapshotBuilder.Changed.marking(mark.episodes.flatMap(\.copies)))
    }

    /// What the servers hold has changed, by a mark here or on another device. What comes after it in Continue Watching
    /// only they know: asked again, after a refresh already under way, which was asked before they had it. `changes`: what
    /// it was, by server, when that is known.
    public func titlesChanged(_ changes: [String: HomeSnapshotBuilder.Changed] = [:]) async {
        titlePages.expire()
        await settled()
        await refresh(unlessFresh: false, only: nil, about: changes)
    }

    /// The same, while nobody sees Home: its next return asks, however lately it was asked.
    public func note(_ changes: [String: HomeSnapshotBuilder.Changed]) { unasked.merge(changes, uniquingKeysWith: +) }

    /// A library was hidden as Home was asked, and shows now: its server is asked again. One that is away is asked for
    /// all of it as it is back. Here the others would be, and every answer has Home's view come here again.
    public func askForShown() async {
        let back = leftOut.subtracting(hidden()).filter { !failingIDs.contains($0.server) }
        guard !back.isEmpty else { return }
        func changes(_ libraries: Set<LibraryID>) -> [String: HomeSnapshotBuilder.Changed] {
            Dictionary(libraries.map { ($0.server, .all) }, uniquingKeysWith: +)
        }
        await titlesChanged(changes(back))
        // One whose newest didn't come: once more at the next return or pull, however soon.
        note(changes(back.filter { working[$0.server] == nil && builder.lacks($0) }))
    }
}
