import Foundation
import KinofinKit
import Observation
import Synchronization

/// Watched and favourite, for every screen on every device. A change is recorded here, shows at once, and goes to
/// every copy's server. A list passes what it loaded through `project` when it is read: no list is told of a
/// change, and one made while a list was on its way is still on it when it lands.
@MainActor @Observable public final class TitleStateLog {
    /// What to tell the person when a change didn't get through: the iPhone's alert and the Mac's corner card say it.
    public struct Failure: Equatable, Sendable {
        public let title: String
        public let message: String
    }

    public enum Outcome: Equatable, Sendable {
        case sent
        /// A server is away: it gets the change when it answers again, and every list shows it meanwhile.
        case waiting
        /// A server said no, or a copy sits on a server nobody is signed in to: taken back off every list. nil when
        /// there is nothing to say (the person in use changed meanwhile; a favourite, which has no words for it).
        case refused(Failure?)
    }

    struct Key: Hashable { let server: String; let item: String }
    private struct Watched {
        let ticket: UUID
        /// Marked, or put back.
        let kind: StateChange.Kind
        let at: Date
        var includesEpisodes = false
        /// Where it got to after the mark, with no connection.
        var place: UserData?
        /// Whether it leaves the title watched.
        var played: Bool { if case .restored(let before, _) = kind { before.played } else { kind == .played(true) } }
    }
    private struct Favorite { let ticket: UUID; let on: Bool }
    /// A mark with its place in the queue.
    private typealias Queued = [Key: (watched: (kind: StateChange.Kind, place: Int)?, favorite: Bool?)]
    private struct Edits {
        var pendingWatched: [Key: Watched] = [:]
        var sentWatched: [Key: Watched] = [:]
        var pendingFavorite: [Key: Favorite] = [:]
        var sentFavorite: [Key: Bool] = [:]
        /// What waits in the queues for a server that's away.
        var queued: Queued = [:]
        /// The titles made favourites here, oldest first.
        var favorited: [MergedItem] = []
        var isEmpty: Bool {
            pendingWatched.isEmpty && sentWatched.isEmpty && pendingFavorite.isEmpty && sentFavorite.isEmpty && queued.isEmpty
        }
        /// The titles, shows and episodes these are about, by ID alone.
        var items: Set<String> {
            let keys = [
                Array(pendingWatched.keys), Array(sentWatched.keys), Array(pendingFavorite.keys),
                Array(sentFavorite.keys), Array(queued.keys),
            ]
            return Set(keys.joined().map(\.item))
        }
    }

    public private(set) var servers: [SignedInServer] = []
    /// Bumped whenever what `project` shows changes, for a list that keeps its cut and makes it again then.
    public private(set) var revision = 0
    // ponytail: a change that reached its server stays over every list until the person in use changes or the app
    // quits, so one made on another device afterwards shows only then. Lists passing when they were asked for, and
    // skipping what was confirmed before that, is the upgrade if it is ever seen.
    private var edits = Edits() {
        didSet {
            revision &+= 1
            touched = nil
        }
    }
    /// What the queues hold, as last read: watched and favourite changes, and positions, waiting for a server.
    public private(set) var waiting: [StateChange] = [] { didSet { touched = nil } }
    /// The titles, shows and episodes any of these is about, by ID alone; nil until the next list is read.
    @ObservationIgnored private var touched: Set<String>?
    /// What Play goes by over a server's answer: what waits, and the marks and removals from Continue Watching still on
    /// their way. The marks as they were made: a show's reaches its episodes, and one of an episode since is the later.
    public var pending: [StateChange] {
        let marks = edits.pendingWatched.sorted { $0.value.at < $1.value.at }.map { key, edit in
            StateChange(kind: edit.kind, itemID: key.item, serverID: key.server)
        }
        return waiting + clearing + marks
    }
    /// Being taken off Continue Watching: their servers say where they were left until they have been told.
    @ObservationIgnored var clearing: [StateChange] = []
    /// A watched change or a favourite reached its server, or waits for it: server, item, what it is now, a show's
    /// episodes with it, and when.
    @ObservationIgnored public var onChangeSaved: @MainActor (String, String, StateChange.Kind, Bool, Date) -> Void = { _, _, _, _, _ in }
    /// Something that waited for its server has reached it.
    @ObservationIgnored public var onFlushed: @MainActor () -> Void = {}
    /// What was saved here in the last seconds, and whether Home was asked since, or needn't be (`isOwn`).
    @ObservationIgnored private(set) var landed: [Key: (at: Date, shown: Bool)] = [:]
    @ObservationIgnored private var write: (UUID, Task<Outcome, Never>)?
    @ObservationIgnored private var account = UUID()
    @ObservationIgnored private var queues: [String: StateQueue] = [:]
    @ObservationIgnored private let folder: URL

    /// `folder`: where each account's queue is kept, in `title-state/`.
    public init(folder: URL) { self.folder = folder }

    public func replaceServers(_ servers: [SignedInServer]) {
        if GridRules.accountIDs(self.servers) != GridRules.accountIDs(servers) {
            edits = Edits(); landed = [:]; write = nil; account = UUID()
            clearing = []
        }
        self.servers = servers
        adoptSharedQueue()
        readWaiting()
    }

    // MARK: Reading

    /// Whether anything here can be about it. Every other title is shown as it is: from the first mark until the app quit,
    /// each title of each list was taken apart and put together again whenever a list was read.
    private func touches(_ title: MergedItem) -> Bool {
        let ids = touched ?? edits.items.union(waiting.map(\.itemID))
        if touched == nil { touched = ids }
        return title.copies.contains { copy in
            ids.contains(copy.item.id) || copy.item.type == .episode && copy.item.seriesID.map(ids.contains) == true
        }
    }

    /// The title with every change made here on it: one on its way, one waiting for its server, one just confirmed.
    /// Failed copies lose only their pending overlay.
    public func project(_ item: MergedItem) -> MergedItem {
        guard !edits.isEmpty, touches(item) else { return item }
        return MergedItem(id: item.id, copies: item.copies.map { copy in
            ItemCopy(serverID: copy.serverID, item: project(copy.item, server: copy.serverID))
        })
    }

    public func project(_ items: [MergedItem]) -> [MergedItem] {
        edits.isEmpty ? items : items.map(project)
    }

    /// `project`, and the positions waiting for a server that's down over what it last said: what the Mac's lists
    /// and pages read.
    public func shown(_ item: MergedItem) -> MergedItem {
        // Both are read, whichever is empty: a view that asked is told of either.
        let (held, waits) = (project(item), !waiting.isEmpty)
        return waits && touches(item) ? held.overlaying(waiting) : held
    }

    public func shown(_ items: [MergedItem]) -> [MergedItem] {
        let (held, waits) = (project(items), !waiting.isEmpty)
        return waits ? held.map { touches($0) ? $0.overlaying(waiting) : $0 } : held
    }

    public func shown(_ item: BaseItem, server: String) -> BaseItem { project(item, server: server).overlaying(waiting) }

    public func project(_ item: BaseItem, server: String) -> BaseItem {
        guard !edits.isEmpty else { return item }
        var item = item
        let key = Key(server: server, item: item.id)
        let queued = edits.queued[key]
        if let on = edits.pendingFavorite[key]?.on ?? queued?.favorite ?? edits.sentFavorite[key] {
            var data = item.userData ?? UserData()
            data.isFavorite = on
            item.userData = data
        }
        let parent = item.type == .episode ? item.seriesID.map { Key(server: server, item: $0) } : nil
        // Its show's mark reaches it too. They go to the server in the order they were made.
        let waits = [queued?.watched, parent.flatMap { edits.queued[$0]?.watched }].compactMap { $0 }
        for mark in waits.sorted(by: { $0.place < $1.place }) {
            item.userData = mark.kind.applied(to: item.userData ?? UserData())
        }
        let pendingParent = parent.flatMap { edits.pendingWatched[$0] }.flatMap { $0.includesEpisodes ? $0 : nil }
        // Once its server has a show's mark, it says nothing of an episode that came after: each new one read as
        // watched until Kinofin was quit. Nor of the show, which says when its newest came.
        func stands(_ mark: Watched) -> Bool {
            let newest = [item.dateCreated, item.dateLastMediaAdded].compactMap(\.self).max() ?? .distantPast
            return !mark.includesEpisodes || newest <= mark.at
        }
        let sentParent = parent.flatMap { edits.sentWatched[$0] }
            .flatMap { $0.includesEpisodes && stands($0) ? $0 : nil }
        let sent = edits.sentWatched[key].flatMap { stands($0) ? $0 : nil }
        let marks = [edits.pendingWatched[key], pendingParent, sent, sentParent].compactMap { $0 }
        guard let edit = marks.max(by: { $0.at < $1.at }) else { return item }
        let pending = edits.pendingWatched[key]?.ticket == edit.ticket || pendingParent?.ticket == edit.ticket
        guard pending || (item.userData?.lastPlayedDate ?? .distantPast) <= edit.at else { return item }
        let now = item.userData ?? UserData()
        item.userData = edit.place?.keeping(now) ?? edit.kind.applied(to: now)
        if edit.place == nil, edit.kind == .played(true), !pending { item.userData?.lastPlayedDate = edit.at }
        return item
    }

    /// The movies and shows made favourites here, for an open Favorites list to show before it is asked for again
    /// (the Mac's rule, on every device). One taken back out is no favourite when projected, and the list's own cut
    /// drops it.
    public var newFavorites: [MergedItem] { project(edits.favorited) }

    // MARK: Changing

    /// Shows `kind` on the title at once, then sends it to every copy, each change after the one before it.
    /// `failing`: servers not answering, which aren't searched for more copies; a favourite waits for them unasked.
    /// `away`: those of them out of reach (not the ones that refused the session), which a watched mark waits for
    /// unasked too. A change is in its queue's file before any server is asked, so quitting during a slow search or
    /// send doesn't lose it.
    @discardableResult public func change(
        _ item: MergedItem, _ kind: StateChange.Kind, skipping failing: Set<String> = [], away: Set<String> = []
    ) async -> Outcome {
        let at = Date(), changes = item.copies.map { StateChange(kind, of: $0, at: at, over: pending) }
        switch kind {
        case .played:
            let edit = Watched(ticket: UUID(), kind: kind, at: at, includesEpisodes: item.representative.type == .series)
            for copy in item.copies { edits.pendingWatched[Key(server: copy.serverID, item: copy.item.id)] = edit }
            return await inOrder(changes) { account in
                await self.sendWatched(item, changes, edit: edit, account: account, skipping: failing, away: away)
            }
        case .favorite(let on):
            let edit = Favorite(ticket: UUID(), on: on)
            for copy in item.copies { edits.pendingFavorite[Key(server: copy.serverID, item: copy.item.id)] = edit }
            if on, ItemKind.moviesAndSeries.contains(item.representative.type), !edits.favorited.contains(where: { $0.id == item.id }) {
                edits.favorited.append(item)
            }
            return await inOrder(changes) { account in
                await self.sendFavorite(item, edit: edit, account: account, skipping: failing)
            }
        case .progress, .restored: return .sent
        }
    }

    /// A season, or everything up to an episode: every episode shows it at once, and each copy it changes is sent by
    /// itself, as a single mark is, so what the server does with one (its Trakt plugin) it does with each. `undoing`, a mark
    /// made then: back to what it found, places and dates too, but for what was played since. `away`: as for a single mark.
    // ponytail: one request after another for each episode and server, so a long show on a slow link takes a while, safe in
    // the queue; an Undo meanwhile shows at once and what it hasn't sent yet it never does. The play count isn't put back.
    @discardableResult public func change(_ mark: EpisodesMark, at: Date = Date(), undoing made: Date? = nil,
        away: Set<String> = []) async -> Outcome {
        let ticket = UUID(), pending = pending
        var changes: [StateChange] = [], edits = edits
        for copy in mark.episodes.flatMap(\.copies) {
            let before = copy.item.userData ?? UserData()
            guard before.played != mark.played || before.playbackPositionTicks > 0 else { continue }
            let change = StateChange(made.map { .restored(before, at: $0) } ?? .played(mark.played), of: copy, at: at, over: pending)
            edits.pendingWatched[Key(server: copy.serverID, item: copy.item.id)] = Watched(ticket: ticket, kind: change.kind, at: at)
            changes.append(change)
        }
        guard !changes.isEmpty else { return .sent }
        // Assigned once: every list is cut again for each change of it.
        self.edits = edits
        return await inOrder(changes) { [changes] account in
            await self.send(changes, ticket: ticket, at: at, account: account, away: away, watched: (made != nil) != mark.played)
        }
    }

    private func send(_ changes: [StateChange], ticket: UUID, at: Date, account: UUID, away: Set<String>, watched: Bool) async -> Outcome {
        // What was undone, or marked again, while this waited its turn isn't sent at all.
        let changes = changes.filter { edits.pendingWatched[Key(server: $0.serverID, item: $0.itemID)]?.ticket == ticket }
        let (sent, waits) = await deliver(changes, skipping: away, kept: true)
        guard self.account == account else { return .refused(nil) }
        let landing = Set(sent)
        let through = landing.union(waits)
        // Together: one by one, each went through all that had landed before it, and a long show held the main thread for
        // over a second.
        land(changes.filter(landing.contains).map { Key(server: $0.serverID, item: $0.itemID) })
        var edits = edits, failures: Set<String> = []
        for change in changes {
            let key = Key(server: change.serverID, item: change.itemID)
            // Marked again since: that one has the word, and this is what is left if it is refused.
            let newest = edits.pendingWatched[key]?.ticket == ticket
            if newest { edits.pendingWatched[key] = nil }
            if through.contains(change) {
                edits.sentWatched[key] = Watched(ticket: ticket, kind: change.kind, at: at)
                onChangeSaved(key.server, key.item, change.kind, false, at)
            } else if newest { failures.insert(servers.first { $0.id == key.server }?.name ?? "") }
        }
        self.edits = edits
        return failures.isEmpty ? .sent : .refused(Self.failure(of: failures, watched: watched))
    }

    /// Undo sends the opposite flag, which restores only a single film or episode with no place saved: a show's or
    /// season's change reaches every episode, and a half-watched title marked watched would lose its place.
    public nonisolated static func canUndo(_ item: MergedItem, marking played: Bool) -> Bool {
        guard ItemKind.playable.contains(item.representative.type) else { return false }
        return !played || item.resumeTicks == nil
    }

    // Writes are ordered so a slow Mark as Watched cannot land after a later Mark as Unwatched.
    private func inOrder(_ changes: [StateChange], _ send: @escaping @MainActor (UUID) async -> Outcome) async -> Outcome {
        let (ticket, account, previous) = (UUID(), account, write?.1)
        let queues = Dictionary(servers.map { ($0.id, queue($0)) }, uniquingKeysWith: { first, _ in first })
        func keep() async {
            for (server, theirs) in Dictionary(grouping: changes, by: \.serverID) { await queues[server]?.keep(theirs) }
        }
        let work = Task {
            await keep()
            _ = await previous?.value
            guard self.account == account else { return Outcome.refused(nil) }
            // Again: the one before it, if it was this title's, took what waited for it off the file as it landed.
            await keep()
            return await send(account)
        }
        write = (ticket, work)
        let outcome = await work.value
        if write?.0 == ticket { write = nil }
        return outcome
    }

    /// Every copy the title already knows, plus any another server holds that only a search by title finds.
    private func everyCopy(of item: MergedItem, skipping failing: Set<String>) async -> [ItemCopy] {
        var copies = item.copies
        for found in await PageBuilder.details(item, servers: servers, skipping: failing)
            where !copies.contains(where: { $0.serverID == found.serverID && $0.item.id == found.item.id }) {
            copies.append(ItemCopy(serverID: found.serverID, item: found.item))
        }
        return copies
    }

    /// Watched waits for a server that's away, and counts as saved meanwhile; a copy whose server says no loses the
    /// mark, and the person is told. `changes`: what is kept already, of the copies the title knew.
    private func sendWatched(
        _ item: MergedItem, _ changes: [StateChange], edit: Watched, account: UUID, skipping failing: Set<String>, away: Set<String>
    ) async -> Outcome {
        let servers = servers
        let copies = await everyCopy(of: item, skipping: failing)
        guard self.account == account else { return .refused(nil) }
        let failures = await withTaskGroup(of: (key: Key, landed: Bool, failure: String?).self) { group in
            for copy in copies {
                let key = Key(server: copy.serverID, item: copy.item.id)
                if edits.pendingWatched[key] == nil { edits.pendingWatched[key] = edit }
                let server = servers.first { $0.id == copy.serverID }
                let queue = server.map(queue)
                // Known to be away: kept at once, not after a timeout the app may not live through.
                let client = away.contains(copy.serverID) ? nil : server?.client
                group.addTask {
                    let change = changes.first { $0.serverID == key.server && $0.itemID == key.item } ?? StateChange(edit.kind, of: copy, at: edit.at)
                    // Saved before it is sent: quitting during a slow send doesn't lose the mark.
                    await queue?.keep(change)
                    do {
                        try await Self.send(change, client: client)
                        await queue?.discardPlaybackState(itemID: key.item, serverID: key.server, before: edit.at)
                        return (key, true, nil)
                    } catch {
                        // Goes when the server answers again, as Favorite does.
                        if let queue, StateQueue.waits(error), await !queue.saved([change]).isEmpty { return (key, false, nil) }
                        // Refused: only this mark leaves the queue, as a refused favourite does.
                        await queue?.forget(change)
                        // Never the server's ID: an unknown name reads as "A server" below.
                        return (key, false, server?.name ?? "")
                    }
                }
            }
            var failed = Set<String>()
            for await (key, landed, failure) in group {
                guard self.account == account else { continue }
                if let failure { failed.insert(failure) }
                else {
                    if landed { land([key]) }
                    edits.sentWatched[key] = edit
                    onChangeSaved(key.server, key.item, edit.kind, edit.includesEpisodes, edit.at)
                }
                if edits.pendingWatched[key]?.ticket == edit.ticket { edits.pendingWatched[key] = nil }
            }
            return failed
        }
        guard self.account == account else { return .refused(nil) }
        readWaiting()
        return failures.isEmpty ? .sent : .refused(Self.failure(of: failures, watched: edit.played))
    }

    /// `servers`: their names, "" for one nobody is signed in to.
    private static func failure(of servers: Set<String>, watched: Bool) -> Failure {
        let names = servers.contains("") ? (servers.count == 1 ? "A server" : "Your servers") : servers.sorted().formatted(.list(type: .and))
        return Failure(title: watched ? "Couldn’t Mark as Watched" : "Couldn’t Mark as Unwatched",
            // Not that it didn't answer: a server that is away gets the change later, and nobody is told.
            message: String(localized: "\(names) didn’t save the change."))
    }

    /// A favourite waits for a server that's away; one a server says no to is taken back.
    private func sendFavorite(_ item: MergedItem, edit: Favorite, account: UUID, skipping failing: Set<String>) async -> Outcome {
        let copies = await everyCopy(of: item, skipping: failing)
        guard self.account == account else { return .refused(nil) }
        for copy in copies {
            let key = Key(server: copy.serverID, item: copy.item.id)
            if edits.pendingFavorite[key] == nil { edits.pendingFavorite[key] = edit }
        }
        let (sent, waits) = await deliver(.favorite(edit.on), to: copies, skipping: failing)
        guard self.account == account else { return .refused(nil) }
        var refused = false
        for copy in copies {
            let key = Key(server: copy.serverID, item: copy.item.id)
            let landed = sent.contains { $0.serverID == key.server && $0.itemID == key.item }
            if landed {
                edits.sentFavorite[key] = edit.on
                // Every list shows it by itself: nothing asks for Home after it.
                land([key], shown: true)
            }
            // One that waits too, as a mark does: the Mac shows its downloads by their own details.
            if landed || waits.contains(where: { $0.serverID == key.server && $0.item.id == key.item }) {
                onChangeSaved(key.server, key.item, .favorite(edit.on), false, .now)
            } else {
                refused = true
            }
            if edits.pendingFavorite[key]?.ticket == edit.ticket { edits.pendingFavorite[key] = nil }
        }
        return refused ? .refused(nil) : waits.isEmpty ? .sent : .waiting
    }

    /// `kind` to each copy through its account's queue: what a server can't be told now waits there, and what one
    /// refuses is dropped. The copies that took it, and those waiting. `people`: for whom, if not for those in use.
    @discardableResult public func deliver(
        _ kind: StateChange.Kind, to copies: [ItemCopy], on people: [SignedInServer]? = nil, skipping failing: Set<String> = []
    ) async -> (sent: [StateChange], waiting: [ItemCopy]) {
        let changes = copies.map { StateChange(kind: kind, itemID: $0.item.id, serverID: $0.serverID) }
        let (sent, waits) = await deliver(changes, on: people, skipping: failing)
        return (sent, zip(copies, changes).filter { waits.contains($1) }.map(\.0))
    }

    private func deliver(_ changes: [StateChange], on people: [SignedInServer]? = nil, skipping failing: Set<String> = [], kept: Bool = false)
        async -> (sent: [StateChange], waiting: [StateChange]) {
        let sent = Sent()
        var waits: [StateChange] = []
        for server in people ?? servers {
            let theirs = changes.filter { $0.serverID == server.id }
            guard !theirs.isEmpty else { continue }
            let client = failing.contains(server.id) ? nil : server.client, queue = queue(server)
            let left = await queue.apply(theirs, kept: kept) { change in try await Self.send(change, client: client, sent: sent) }
            // Nobody is told of what was watched, not marked (`people`): that waits for as long as the app runs.
            waits += people == nil ? await queue.saved(left) : left
        }
        readWaiting()
        return (sent.all, waits)
    }

    // MARK: The queues

    /// Sends what waits for every server but `failed`; what gets through shows as just confirmed, over a list that
    /// was asked for before it went. A change still being sent is in the file as well, and sends itself: sent here too,
    /// Jellyfin's Trakt plugin counted the title twice.
    public func flush(excluding failed: Set<String>) async {
        let (sent, account) = (Sent(), account)
        for server in servers where !failed.contains(server.id) {
            let (watched, favorite) = (Set(edits.pendingWatched.keys), Set(edits.pendingFavorite.keys))
            await queue(server).flush(server: server.id, leaving: { change in
                let key = Key(server: change.serverID, item: change.itemID)
                return switch change.kind {
                case .played, .restored: watched.contains(key)
                case .favorite: favorite.contains(key)
                case .progress: false
                }
            }) { change in
                // Somebody else was chosen meanwhile: it waits for the person who made it.
                guard await self.account == account else { throw JellyfinError.unreachable }
                try await Self.send(change, client: server.client, sent: sent)
            }
        }
        guard self.account == account else { return }
        for change in sent.all {
            let key = Key(server: change.serverID, item: change.itemID)
            switch change.kind {
            case .favorite(let on): edits.sentFavorite[key] = on
            case .played, .restored: edits.sentWatched[key] = Watched(ticket: UUID(), kind: change.kind, at: Date())
            case .progress(let ticks, let at, let finished):
                // Played again after its mark, with no connection: the mark alone would hide where it got to.
                guard let mark = edits.sentWatched[key] else { break }
                edits.sentWatched[key]?.place = UserData(playbackPositionTicks: finished ? 0 : ticks,
                    played: finished || mark.played, lastPlayedDate: at)
            }
        }
        if !sent.all.isEmpty { onFlushed() }
        readWaiting()
    }

    /// Where a session got to when its report couldn't reach `server`, waiting for it; nil, nothing waits.
    public func wait(_ kind: StateChange.Kind?, itemID: String, server: SignedInServer) async {
        if kind == nil { land([Key(server: server.id, item: itemID)]) }
        await queue(server).wait(kind, itemID: itemID, serverID: server.id)
        readWaiting()
    }

    /// Clears the resume point on the server, then forgets the queued progress it supersedes.
    public func clearResumePosition(itemID: String, server: SignedInServer, through date: Date) async throws {
        defer { readWaiting() }
        let queue = queue(server)
        try await Self.judged(server.client, server: server.id) {
            try await queue.clearResumePosition(itemID: itemID, serverID: server.id, through: date, client: server.client)
        }
    }

    // MARK: The servers' word

    /// Half a second after a save its server tells every device of the person, this one too, and all that was asked for as
    /// it landed was asked for again. Whether that is all a server's word is about: titles saved here, with nothing of
    /// another device's among them, and Home asked since. Not what went from the queue or left Continue Watching: only
    /// this word brings what follows it. The same title changed elsewhere within five seconds shows at the next refresh.
    public func isOwn(_ titles: Set<String>, folders: Set<String>, from server: String, at date: Date = Date()) -> Bool {
        func own(_ item: String) -> Bool {
            let key = Key(server: server, item: item)
            // Still being sent, a season's episodes among others: Home is asked once they have landed.
            if edits.pendingWatched[key] != nil || edits.pendingFavorite[key] != nil { return true }
            return landed[key].map { $0.shown && date.timeIntervalSince($0.at) < Self.echo } ?? false
        }
        return titles.allSatisfy(own) && titles.union(folders).contains(where: own)
    }
    private static let echo: TimeInterval = 5

    /// Home is being asked again: what these servers answer has all that was saved there until now.
    func asked(_ servers: Set<String>) {
        for key in landed.keys where servers.contains(key.server) { landed[key]?.shown = true }
    }

    private func land(_ keys: [Key], shown: Bool = false) {
        let now = Date()
        landed = landed.filter { now.timeIntervalSince($0.value.at) < Self.echo }
        // A favourite just after a report: the report is still to be shown.
        for key in keys { landed[key] = (now, shown && landed[key]?.shown != false) }
    }

    private func queueFile(_ server: SignedInServer) -> URL {
        let account = Data("\(server.id)/\(server.client.userID ?? "")".utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
        return folder.appending(path: "title-state/\(account).json")
    }

    func queue(_ server: SignedInServer) -> StateQueue {
        let file = queueFile(server)
        if let queue = queues[file.path] { return queue }
        let queue = StateQueue(file: file); queues[file.path] = queue
        return queue
    }

    private func readWaiting() {
        // Read after every change and report: assigned when the same, this or what is made of it below, it drew again every
        // list that reads it. Somebody else's, just chosen, can be the same and is still to be made something of.
        let read = servers.flatMap { StateQueue.read(queueFile($0)) }
        guard read != waiting || edits.queued.isEmpty && !read.isEmpty else { return }
        if read != waiting { waiting = read }
        var queued: Queued = [:]
        for (place, change) in waiting.enumerated() {
            let key = Key(server: change.serverID, item: change.itemID)
            switch change.kind {
            case .played, .restored: queued[key, default: (nil, nil)].watched = (change.kind, place)
            case .favorite(let on): queued[key, default: (nil, nil)].favorite = on
            case .progress: break
            }
        }
        if !queued.isEmpty || !edits.queued.isEmpty { edits.queued = queued }
    }

    /// The Mac kept one queue for every account in `state-queue.json`: each change in it joins the queue of the
    /// person in use on its server, and the file goes once nothing is left in it.
    private func adoptSharedQueue() {
        let url = folder.appending(path: "state-queue.json")
        let shared = JSONFile<[StateChange]>(url)
        guard var left = shared.load() else { return }
        for server in servers {
            let theirs = left.filter { $0.serverID == server.id }
            let file = JSONFile<[StateChange]>(queueFile(server))
            guard !theirs.isEmpty, file.save((file.load() ?? []) + theirs) else { continue }
            // Read again from the file when next wanted.
            queues[queueFile(server).path] = nil
            left.removeAll { $0.serverID == server.id }
        }
        if left.isEmpty { try? FileManager.default.removeItem(at: url) } else { shared.save(left) }
    }

    private nonisolated static func send(_ change: StateChange, client: JellyfinClient?, sent: Sent? = nil) async throws {
        guard let client else { throw JellyfinError.unreachable }
        try await judged(client, server: change.serverID) {
            switch change.kind {
            case .played(let on):
                // Dated, it had never been watched when it was marked, on a page that can be as old as the last visit. Watched
                // since on another device, it keeps the day it was, and Trakt hears of it once.
                if change.date != nil {
                    do {
                        if try await client.userData(itemID: change.itemID).played { break }
                    } catch where !StateQueue.waits(error) {}
                }
                try await client.setPlayed(on, itemID: change.itemID, on: change.date)
            case .favorite(let on): try await client.setFavorite(on, itemID: change.itemID)
            case .progress: try await client.syncPosition(change.kind, itemID: change.itemID)
            case .restored(let before, let mark): try await client.restore(before, itemID: change.itemID, at: mark)
            }
        }
        sent?.changes.withLock { $0.append(change) }
    }

    /// A refusal that lasts is about this change, and drops it. One that passes (`JellyfinClient.stands`) counts as no
    /// answer: the change waits.
    private nonisolated static func judged(_ client: JellyfinClient, server: String,
        _ write: @Sendable () async throws -> Void) async throws {
        do { try await write() } catch JellyfinError.server(let status) {
            throw await client.stands(status, server: server) ? JellyfinError.server(status: status) : .unreachable
        }
    }
}

/// The changes a queue's sends got through, gathered off the main actor: the queue itself says only what waits.
private final class Sent: Sendable {
    let changes = Mutex<[StateChange]>([])
    var all: [StateChange] { changes.withLock { $0 } }
}
