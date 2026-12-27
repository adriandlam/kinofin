import Foundation

/// A change to a title's watched or favourite state, or a position the server couldn't be told, for one copy on one
/// server.
public struct StateChange: Codable, Hashable, Sendable {
    public enum Kind: Codable, Hashable, Sendable {
        case played(Bool), favorite(Bool)
        /// Where a session got to when its report couldn't reach the server; `finished` sends it
        /// as watched. A case of its own: `.played` keeps its shape, so a queue file written before still reads.
        /// Zero ticks, not finished, is Remove from Continue Watching (`cleared`): playing never leaves that behind.
        case progress(ticks: Int64, at: Date, finished: Bool)
        /// Undo of a mark over many episodes, made at that time: the watched state, place and date this one had before it.
        case restored(UserData, at: Date)

        public static func cleared(at: Date) -> Kind { .progress(ticks: 0, at: at, finished: false) }

        /// Watched, favourite and position are separate: a later change replaces an earlier one of the same sort only.
        var sort: Int {
            switch self {
            case .played, .restored: 0
            case .favorite: 1
            case .progress: 2
            }
        }

        /// `data` once this change, waiting, has reached the server. A position goes by dates: `overlaying`.
        public func applied(to data: UserData) -> UserData {
            var data = data
            switch self {
            case .played(let on): (data.played, data.playbackPositionTicks) = (on, 0)
            case .favorite(let on): data.isFavorite = on
            case .restored(let before, let mark): if !data.playedSince(mark, over: before) { data = before.keeping(data) }
            case .progress: break
            }
            return data
        }

        var isUndo: Bool { if case .restored = self { true } else { false } }

        /// What a report that didn't get through leaves to send, by Jellyfin's defaults: nothing under 5%; watched from
        /// 90%, or once into the credits (`credits`, where they start). Jellyfin keeps no place in a runtime under 5
        /// minutes, but finished is finished there too: a short episode seen offline never got its tick.
        public static func afterPlaying(ticks: Int64, runtime: Int64, credits: Int64?, at: Date) -> Kind? {
            // In Double: a server's numbers can be anything, and Int64 would overflow on a huge one. Exact to the tick
            // for any runtime under a hundred days.
            let (share, whole) = (Double(ticks) * 100, Double(runtime))
            guard runtime > 0, share >= whole * 5 else { return nil }
            if share >= whole * 90 || credits.map({ ticks >= $0 }) == true {
                return .progress(ticks: 0, at: at, finished: true)
            }
            return runtime < 300 * 10_000_000 ? nil : .progress(ticks: ticks, at: at, finished: false)
        }
    }

    public let kind: Kind
    public let itemID: String
    public let serverID: String
    /// When a film or an episode that had no date was marked as watched: its server takes that for the day, not the one the
    /// mark reaches it on. Undo knows the mark by it, and a place reached since is the later word.
    public let date: Date?

    public init(kind: Kind, itemID: String, serverID: String, date: Date? = nil) {
        self.kind = kind
        self.itemID = itemID
        self.serverID = serverID
        self.date = date
    }

    /// `kind`, made at `date`, for one copy. A show is never given one: its server would put it on every episode, over the
    /// days they were watched on. `pending`: what the servers haven't been told yet. A day the copy has from that is none
    /// its server knows.
    public init(_ kind: Kind, of copy: ItemCopy, at date: Date, over pending: [StateChange] = []) {
        let dated = kind == .played(true) && ItemKind.playable.contains(copy.item.type)
            && (copy.item.userData?.lastPlayedDate == nil || pending.contains {
                $0.itemID == copy.item.id && $0.serverID == copy.serverID && ($0.kind.sort == 2 || $0.kind.isUndo)
            })
        self.init(kind: kind, itemID: copy.item.id, serverID: copy.serverID, date: dated ? date : nil)
    }
}

/// Mark as Watched, Unwatched and favourites are about the title: they go to every copy, and a server
/// that can't be reached gets them when it answers again. The waiting changes live in a file across restarts.
public actor StateQueue {
    private struct ItemKey: Hashable { let server: String; let item: String }
    private var resettingResume: Set<ItemKey> = []
    /// How often each waiting mark has met a 500 since the app opened.
    private var faults: [StateChange: Int] = [:]
    private let file: JSONFile<[StateChange]>
    public private(set) var pending: [StateChange]
    /// What each of `pending` replaced since the app opened, for `giveUp`.
    private var replaced: [StateChange: [StateChange]] = [:]

    public init(file: URL) {
        self.file = JSONFile(file)
        pending = self.file.load() ?? []
    }

    /// What waits in `file`, for a page that draws before the queue can be asked.
    public static func read(_ file: URL) -> [StateChange] {
        JSONFile<[StateChange]>(file).load() ?? []
    }

    /// Sends `kind` for every copy; returns the copies whose server couldn't be reached, which wait in the queue.
    /// A server that refuses (signed out, the item gone) isn't retried.
    public func apply(
        _ kind: StateChange.Kind, to copies: [ItemCopy], send: @Sendable (StateChange) async throws -> Void
    ) async -> [ItemCopy] {
        let changes = copies.map { StateChange(kind: kind, itemID: $0.item.id, serverID: $0.serverID) }
        let waiting = Set(await apply(changes, send: send))
        return zip(copies, changes).filter { waiting.contains($1) }.map(\.0)
    }

    /// The same for many titles at once, a season's episodes: returns the changes that wait. `kept`: they are in the file
    /// already (`keep`), but for those a newer change has replaced since, which aren't sent.
    public func apply(_ changes: [StateChange], kept: Bool = false, send: @Sendable (StateChange) async throws -> Void) async -> [StateChange] {
        // Saved before anything is sent: quitting during a slow send doesn't lose the change.
        if !kept { keep(changes) }
        var waiting: [StateChange] = []
        var away: Set<String> = [], refused: Set<String> = []
        for change in changes {
            // Undone or changed again while an earlier one was sending: the newer one goes, not this.
            guard pending.contains(change) else { continue }
            guard !away.contains(change.serverID) else { waiting.append(change); continue }
            guard !refused.contains(change.serverID) else { giveUp(change); continue }
            // Only this change leaves: a newer one of the same sort, queued while this was sending, still waits.
            do {
                try await send(change)
                pending.removeAll { $0 == change }
                // Each as it goes: sent again after a quit, Jellyfin's Trakt plugin counts it twice.
                if changes.count > 1 { save() }
            } catch where Self.waits(error) || (change.kind.isUndo && error as? JellyfinError == .unauthorized) {
                // An Undo is the only record of the places it puts back: it waits for the next sign-in too.
                waiting.append(change)
                // The rest would each wait out the same silence. One that fails on a title (500) may well take the next.
                if error as? JellyfinError != .server(status: 500) { away.insert(change.serverID) }
            } catch {
                giveUp(change)
                if error as? JellyfinError == .unauthorized { refused.insert(change.serverID) }
            }
        }
        save()
        return waiting
    }

    /// An unreachable server or a temporary HTTP failure leaves the change queued. So does a redirect: Jellyfin sends none
    /// for a change, so it is the way to a proxy's sign-in page or hotel Wi-Fi's. Over https that Wi-Fi shows a certificate
    /// that isn't the server's. A 407 is a login proxy's too.
    public static func waits(_ error: any Error) -> Bool {
        switch error {
        case JellyfinError.unreachable, JellyfinError.untrustedCertificate: true
        case JellyfinError.server(let status): HTTPStatus.isTemporary(status) || (300..<400).contains(status) || status == 407
        default: false
        }
    }

    /// Sends what waits for `server`, in order; anything that still can't get through stays. `leaving`: the changes on
    /// their way by themselves.
    public func flush(server: String, leaving: @Sendable (StateChange) -> Bool = { _ in false },
        send: @Sendable (StateChange) async throws -> Void) async {
        // Behind a mark that didn't get through only favourites go: a show's mark reaches its episodes, and sent after
        // the places reached since, it would clear them.
        var held = false
        for change in pending.filter({ $0.serverID == server && !leaving($0) }) {
            // Superseded while an earlier one was sending (the loop walks a copy): the newer change went instead.
            guard pending.contains(change), !held || change.kind.sort == 1 else { continue }
            if case .progress = change.kind {
                let key = ItemKey(server: server, item: change.itemID)
                guard !resettingResume.contains(key) else { continue }
            }
            do {
                try await send(change)
                (faults[change], pending) = (nil, pending.filter { $0 != change })
                // Each as it goes, as in `apply`.
                save()
            } catch JellyfinError.server(status: 500) {
                // Jellyfin's own fault with this title: a place or a favourite doesn't hold up the others for good. A mark
                // is given up the third time, as each try may have reached some of a show's episodes.
                guard change.kind.sort == 0 else { continue }
                faults[change, default: 0] += 1
                if faults[change] == 3 { (faults[change], pending) = (nil, pending.filter { $0 != change }) } else { held = true }
            } catch where Self.waits(error) || error as? JellyfinError == .unauthorized {
                break
            } catch {
                pending.removeAll { $0 == change }
            }
        }
        save()
    }

    /// A newer manual watched write reached the server, superseding any older waiting playback state.
    public func discardPlaybackState(itemID: String, serverID: String, before date: Date) {
        let before = pending
        pending.removeAll { change in
            guard change.itemID == itemID, change.serverID == serverID else { return false }
            switch change.kind {
            case .played, .restored: return true
            case .progress(_, let at, _): return at <= date
            case .favorite: return false
            }
        }
        if before != pending { save() }
    }

    /// Clear on the server before forgetting the superseded queued progress.
    public func clearResumePosition(itemID: String, serverID: String, through date: Date, client: JellyfinClient) async throws {
        let key = ItemKey(server: serverID, item: itemID)
        resettingResume.insert(key)
        defer { resettingResume.remove(key) }
        try await client.clearResumePosition(itemID: itemID)
        let before = pending
        pending.removeAll { change in
            guard change.itemID == itemID, change.serverID == serverID,
                case .progress(_, let at, _) = change.kind else { return false }
            return at <= date
        }
        if before != pending { save() }
    }

    /// Where a session got to, waiting for a server that didn't take the report; it replaces the copy's earlier one.
    /// nil: a report landed (or too little was watched to keep), and nothing waits for the copy.
    public func wait(_ kind: StateChange.Kind?, itemID: String, serverID: String) {
        let before = pending
        pending.removeAll { $0.itemID == itemID && $0.serverID == serverID && $0.kind.sort == 2 }
        if let kind { pending.append(StateChange(kind: kind, itemID: itemID, serverID: serverID)) }
        if pending != before { save() }
    }

    /// A change whose server didn't take it just now: it goes with the next `flush`.
    public func keep(_ change: StateChange) { keep([change]) }

    /// The file is written once, however many there are.
    public func keep(_ changes: [StateChange]) {
        changes.forEach(enqueue)
        save()
    }

    /// Those of `changes`, which couldn't be sent, that are kept for later. A full disk takes no more, and one that isn't in
    /// the file would be gone with the app: it is given up, for the person to be told.
    public func saved(_ changes: [StateChange]) -> [StateChange] {
        if changes.isEmpty || save() { return changes }
        let there = file.load() ?? []
        changes.filter { !there.contains($0) }.forEach(giveUp)
        return changes.filter(there.contains)
    }

    /// A change kept before it was sent, which its server then refused: it isn't retried.
    public func forget(_ change: StateChange) {
        guard pending.contains(change) else { return }
        giveUp(change)
        save()
    }

    /// Just made, and refused or not kept: it never goes, and the person is told. What it had replaced waits again, unless
    /// something since has replaced that too: a place reached with no connection, and a mark the file has still. Any other
    /// mark was undone before it got to the server, and got there after all.
    private func giveUp(_ change: StateChange) {
        guard pending.contains(change) else { return }
        pending.removeAll { $0 == change }
        guard let earlier = replaced[change] else { return }
        let kept = file.load() ?? []
        // Ahead of what waits for the copy now, the newest first: a mark doesn't clear the place reached after it.
        let first = pending.firstIndex { $0.itemID == change.itemID && $0.serverID == change.serverID } ?? pending.endIndex
        for old in earlier.reversed() where (old.kind.sort == 2 || kept.contains(old))
            && !pending.contains(where: { supersedes($0, old) }) {
            pending.insert(old, at: first)
        }
    }

    private func enqueue(_ change: StateChange) {
        let earlier = pending.filter { $0 != change && supersedes(change, $0) }
        // After what each had replaced itself: a mark undone at once had a place under it.
        if !earlier.isEmpty { replaced[change] = earlier.flatMap { (replaced[$0] ?? []) + [$0] }.filter { $0 != change } }
        pending.removeAll { supersedes(change, $0) }
        pending.append(change)
    }

    /// The same copy's earlier change of the same sort, superseded. A mark supersedes a waiting position too: marked
    /// watched or unwatched is the last word on where it got to. Not its Undo: what waits by then was reached since the mark.
    private func supersedes(_ change: StateChange, _ earlier: StateChange) -> Bool {
        earlier.itemID == change.itemID && earlier.serverID == change.serverID
            && (earlier.kind.sort == change.kind.sort || (change.kind.sort == 0 && !change.kind.isUndo && earlier.kind.sort == 2))
    }

    @discardableResult private func save() -> Bool {
        replaced = replaced.filter { pending.contains($0.key) }
        return file.save(pending)
    }
}

extension UserData {
    /// This title's watched state, place and date from before a mark, on what else is known of it now: a heart tapped in
    /// between stays.
    public func keeping(_ now: UserData) -> UserData {
        var data = self
        (data.isFavorite, data.unplayedItemCount) = (now.isFavorite, now.unplayedItemCount)
        return data
    }

    /// Played since it was marked at `mark`, when it was `before`: its date isn't gone, nor the mark's, and is later than the
    /// one it had. An older one is all a server knows that never heard of what was then watched with no connection. Not
    /// whether it is later than the mark, as the server's clock may differ from this one. A date is sent to the second.
    package func playedSince(_ mark: Date, over before: UserData) -> Bool {
        guard let date = lastPlayedDate else { return false }
        return abs(date.timeIntervalSince(mark)) >= 1 && date.timeIntervalSince(before.lastPlayedDate ?? .distantPast) >= 1
    }
}

extension BaseItem {
    /// The state as it will be once `pending`'s waiting position for this copy reaches its server, unless the server
    /// already knows of a later play (another device), which wins then too.
    public func overlaying(_ pending: [StateChange]) -> BaseItem {
        guard
            let change = pending.last(where: { $0.itemID == id && $0.serverID == serverID && $0.kind.sort == 2 }),
            case .progress(let ticks, let at, let finished) = change.kind,
            (userData?.lastPlayedDate ?? .distantPast) <= at
        else { return self }
        var item = self
        var data = userData ?? UserData()
        data.playbackPositionTicks = ticks
        // Removing a title from Continue Watching isn't playing it.
        if ticks > 0 || finished { data.lastPlayedDate = at }
        if finished { data.played = true }
        item.userData = data
        return item
    }
}

extension MergedItem {
    public func overlaying(_ pending: [StateChange]) -> MergedItem {
        let waits = copies.contains { copy in
            pending.contains { $0.itemID == copy.item.id && $0.serverID == copy.serverID && $0.kind.sort == 2 }
        }
        guard waits else { return self }
        return MergedItem(id: id, copies: copies.map { ItemCopy(serverID: $0.serverID, item: $0.item.overlaying(pending)) })
    }
}

extension HomeSnapshot {
    public func overlaying(_ pending: [StateChange]) -> HomeSnapshot {
        guard pending.contains(where: { $0.kind.sort == 2 }) else { return self }
        return mapping { $0.overlaying(pending) }
    }
}
