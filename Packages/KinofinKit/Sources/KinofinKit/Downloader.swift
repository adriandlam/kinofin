import Foundation
import Observation
import Synchronization

public enum DownloadWait: Hashable, Sendable {
    /// No answer, or a 5xx: tried again when the network changes, else after 1, 5, then 30 min. A line that dropped on
    /// the way first gets a second.
    case unreachable
    /// A hotspot or Low Data Mode: macOS's own flags. Download Now overrides it.
    case wifi
    /// The player streams from the same server.
    case streaming
    /// It would leave less than `DownloadStore.keepFree` of the disk.
    case space(needed: Int64, free: Int64)
    /// It would take the downloads over the person's own limit (`Preferences.downloadLimit`).
    case limit
}

public enum DownloadFailure: Error, Hashable, Sendable {
    /// 400 (a .strm or virtual item), a refused redirect, or a file that kept ending short.
    case cantDownload
    /// This device couldn't make or write its file: nothing is wrong with the server.
    case cantSave
    case signIn
    case forbidden
    /// 404: the server no longer has it, or its media is offline for now. What arrived stays until Remove.
    case gone
}

public enum DownloadState: Hashable, Sendable {
    case queued, downloading, startingOver, paused, done
    case waiting(DownloadWait)
    case stopped(DownloadFailure)

    public var isWaiting: Bool { if case .waiting = self { true } else { false } }
    public var isOutOfSpace: Bool { if case .waiting(.space) = self { true } else { self == .waiting(.limit) } }
    public var isStopped: Bool { if case .stopped = self { true } else { false } }
    public var isResumable: Bool { self == .paused || isStopped }
    public var isActive: Bool { self == .downloading || self == .startingOver }
    /// Its turn is still to come: queued, or waiting for its server, Wi-Fi or room.
    public var isInLine: Bool { self == .queued || isWaiting }

    public var isPausable: Bool {
        switch self {
        case .queued, .downloading, .startingOver, .waiting: true
        case .done, .paused, .stopped: false
        }
    }

    /// Still on its way: its remaining bytes are spoken for on the disk.
    public var holdsSpace: Bool { isPausable || self == .paused }
}

public struct Download: Identifiable, Hashable, Sendable {
    public var manifest: DownloadManifest
    /// On disk: it only grows, except when the server's file changed and it starts over.
    public var bytes: Int64
    public var state: DownloadState
    public var id: String { Self.id(manifest) }

    public init(manifest: DownloadManifest, bytes: Int64, state: DownloadState) {
        self.manifest = manifest; self.bytes = bytes; self.state = state
    }

    public static func id(_ manifest: DownloadManifest) -> String {
        id(serverID: manifest.serverID, itemID: manifest.itemID)
    }

    public static func id(serverID: String, itemID: String) -> String { "\(serverID)/\(itemID)" }

    public static func remainingBytes(total: Int64, received: Int64) -> Int64 {
        max(0, max(0, total) - max(0, received))
    }

    public var remainingBytes: Int64 { Self.remainingBytes(total: manifest.total, received: bytes) }

    public static func reservedBytes(_ downloads: some Sequence<Download>) -> Int64 {
        downloads.lazy.filter(\.state.holdsSpace).map(\.remainingBytes).sizeSum()
    }

    public static func usedBytes(_ downloads: some Sequence<Download>) -> Int64 {
        downloads.lazy.map(\.bytes).sizeSum()
    }

    /// Finished downloads by title and by show, "server/id": their tiles never dim.
    public static func savedIDs(_ downloads: [Download]) -> Set<String> {
        Set(downloads.lazy.filter { $0.state == .done }.flatMap { d in
            [d.id] + (d.manifest.seriesID.map { [id(serverID: d.manifest.serverID, itemID: $0)] } ?? [])
        })
    }

    /// A refusal lasts while an account has a download stopped by a 403.
    public static func forbiddenServers(in downloads: [Download]) -> Set<String> {
        Set(downloads.lazy.filter { $0.state == .stopped(.forbidden) }.map(\.manifest.serverID))
    }

    /// Those that say, before anything is asked of them, that this person can't download: "server/user", so nobody else
    /// there is refused with them. One that doesn't answer stays as `known` has it.
    public static func refusals(_ clients: [String: JellyfinClient], known: Set<String>) async -> Set<String> {
        await withTaskGroup(of: (id: String, allows: Bool)?.self) { group in
            for (server, client) in clients where client.token != nil {
                guard let user = client.userID else { continue }
                // Side by side: one that is away takes ten seconds to say nothing.
                group.addTask { (try? await client.allowsDownloads()).map { (id(serverID: server, itemID: user), $0) } }
            }
            var refusals = known
            for await case let (id, allows)? in group { if allows { refusals.remove(id) } else { refusals.insert(id) } }
            return refusals
        }
    }
}

extension [Download] {
    /// The first of each server's comes next (`DownloadManifest.comesBefore`).
    public mutating func sortQueue() { sort { $0.manifest.comesBefore($1.manifest) } }

    /// Download Next: those of `ids` that are in line go before all else there is of their servers, in their own order
    /// among themselves. What is `coming` in now stays ahead of them, after a launch too. The manifests it changed, to
    /// be saved.
    public mutating func putNext(_ ids: Set<Download.ID>, after coming: Set<Download.ID>) -> [DownloadManifest] {
        var changed: [DownloadManifest] = []
        for server in Set(filter { ids.contains($0.id) }.map(\.manifest.serverID)) {
            let first = filter { $0.manifest.serverID == server }.compactMap(\.manifest.turn).min() ?? 0
            for i in indices where self[i].manifest.serverID == server {
                let steps = coming.contains(self[i].id) ? 2 : ids.contains(self[i].id) && self[i].state.isInLine ? 1 : 0
                guard steps > 0 else { continue }
                self[i].manifest.turn = first - steps
                changed.append(self[i].manifest)
            }
        }
        sortQueue()
        return changed
    }

    /// The person asked for a season, and a kept show has these of it, or from before it, in line already: they come with
    /// it, not after all that was asked for, and still go with their rule. The manifests it changed, to be saved.
    public mutating func putWithSeason(_ ids: Set<Download.ID>) -> [DownloadManifest] {
        var changed: [DownloadManifest] = []
        for i in indices where ids.contains(self[i].id) && self[i].state != .done
            && self[i].manifest.ruleID != nil && self[i].manifest.turn == nil {
            self[i].manifest.turn = 0
            changed.append(self[i].manifest)
        }
        sortQueue()
        return changed
    }
}

/// Fetches downloads into their `.part` files, one at a time per server, the servers side by side. Every byte is
/// written as it arrives, so a pause, a quit or a crash loses nothing: the next attempt asks for the rest with
/// `Range`, guarded by `If-Range`. Quitting pauses everything; the next launch picks up from the part files.
@MainActor @Observable
public final class Downloader {
    /// Settable by tests (`@testable`), to draw every state without a server.
    public internal(set) var downloads: [Download]
    /// Bytes a second of each running download, once it has run `rateAfter`: until then nothing honest can be said
    /// about when it will be ready.
    public internal(set) var rates: [Download.ID: Double] = [:]
    nonisolated static let rateAfter: Duration = .seconds(10)
    /// Servers that say this person can't download, or answered 403: Download is hidden for them.
    public var forbiddenServers: Set<String> {
        Download.forbiddenServers(in: downloads).union(refusals.compactMap { refusal in
            let parts = refusal.split(separator: "/").map(String.init)
            return parts.count == 2 && client(parts[0])?.userID == parts[1] ? parts[0] : nil
        })
    }
    private var refusals: Set<String> = []
    public func learnRefusals(_ clients: [String: JellyfinClient]) async {
        let now = await Download.refusals(clients, known: refusals)
        if now != refusals {
            refusals = now
            store.saveRefusals(now)
        }
    }
    /// Downloads a 404 stopped, for the card that says so. Whoever shows the card empties it.
    public var gone: [DownloadManifest] = []
    /// The server the player streams from: its downloads wait until playback stops.
    public var streamingServer: String? {
        didSet { streamingChanged() }
    }
    /// On a hotspot or in Low Data Mode, and a VPN hides that from the system (`NetworkUnderneath`): only Download
    /// Now's go on.
    public var isMeteredUnderVPN = false {
        didSet { if isMeteredUnderVPN != oldValue { meteredChanged() } }
    }

    /// The most the downloads may take, in GB; 0 for no limit. Nothing is deleted for it: what doesn't fit waits.
    public var limit = 0 {
        didSet { if limit != oldValue { pump() } }
    }

    public static var configuration: URLSessionConfiguration {
        let c = URLSessionConfiguration.default
        c.disableCacheAndCookies()
        // Without data for a minute, the attempt ends and waits; a slow link still sends something every second.
        c.timeoutIntervalForRequest = 60
        return c
    }

    @ObservationIgnored private let store: DownloadStore
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private let freeSpace: @Sendable () -> Int64
    @ObservationIgnored private let retryDelays: [Duration]
    @ObservationIgnored private let client: @MainActor (String) -> JellyfinClient?
    /// Which of these are converted, and to what, by what their server says of the files now (`DownloadRules.renewed`).
    @ObservationIgnored private let renewed: @MainActor ([DownloadManifest], JellyfinClient) async -> [DownloadManifest]
    /// The running transfer of each server.
    @ObservationIgnored private var transfers: [String: Transfer] = [:]
    /// Failed attempts in a row, for the wait before the next.
    @ObservationIgnored private var attempts: [Download.ID: Int] = [:]
    @ObservationIgnored private var log = DownloadLog()
    @ObservationIgnored private var endedShort: Set<Download.ID> = []
    /// Servers that say who they are before they are asked for a file nothing has come of yet: it was added while they
    /// were away, or it is from before this launch.
    @ObservationIgnored private var unheard: Set<String> = []
    /// When what waits for a server, or for Wi-Fi there, tries again.
    @ObservationIgnored private var retryAt: [String: ContinuousClock.Instant] = [:]
    /// Where each running download's rate is measured from: the moment its bytes began to arrive.
    @ObservationIgnored private var measuredFrom: [Download.ID: (at: ContinuousClock.Instant, bytes: Int64)] = [:]
    /// When a running download last asked the disk what is free: an answer holds the main thread for about 10 ms, and four a
    /// second were asked. Every five seconds is often enough beside 20 GB, as on the iPhone.
    @ObservationIgnored private var freeAsked = ContinuousClock.now - .seconds(5)

    /// Reads the folders at once, so the page and the bars draw their real state on the first frame.
    public init(
        store: DownloadStore = DownloadStore(), configuration: URLSessionConfiguration = Downloader.configuration,
        freeSpace: (@Sendable () -> Int64)? = nil, retryDelays: [Duration] = [.seconds(60), .seconds(300), .seconds(1800)],
        limit: Int = 0,
        renewed: @escaping @MainActor ([DownloadManifest], JellyfinClient) async -> [DownloadManifest] = { _, _ in [] },
        client: @escaping @MainActor (String) -> JellyfinClient?
    ) {
        self.limit = limit
        self.store = store
        self.freeSpace = freeSpace ?? { store.volumeFree() }
        self.retryDelays = retryDelays
        self.renewed = renewed
        self.client = client
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: configuration, delegate: nil, delegateQueue: queue)
        downloads = store.scan().map {
            Download(manifest: $0.manifest, bytes: $0.bytes, state: $0.done ? .done : $0.manifest.paused ? .paused : .queued)
        }
        unheard = Set(downloads.filter { $0.state != .done && $0.bytes == 0 }.map(\.manifest.serverID))
        refusals = store.refusals()
        pump()
    }

    deinit { session.invalidateAndCancel() }

    public func download(_ id: Download.ID) -> Download? { downloads.first { $0.id == id } }

    /// Adds downloads in order, checked as a whole against the free space rule: what comes back says by how much the
    /// set doesn't fit (a season, say), or that their server is away. Each one then starts as it fits.
    /// One whose IDs can't be a folder of the store is left out. `away`: added with no server in reach, by what this
    /// Mac knows of the file. Once there is room for it, it waits for its server to say who it is.
    @discardableResult
    public func add(_ manifests: [DownloadManifest], away: Bool = false) -> DownloadWait? {
        for m in manifests { take(Download.id(m), for: m.ownerUserID, rule: m.ruleID) }
        let fresh = manifests.filter { download(Download.id($0)) == nil && (try? store.folder($0)) != nil }
        let needed = fresh.map(\.total).sizeSum()
        let room = room(reserved: Download.reservedBytes(downloads.lazy.filter { !self.rests($0) }))
        for m in fresh {
            do {
                try store.create(m)
                // `pump` weighs it, after what waits already.
                downloads.append(Download(manifest: m, bytes: 0, state: .waiting(.limit)))
            } catch {
                downloads.append(Download(manifest: m, bytes: 0, state: .stopped(.cantSave)))
            }
        }
        downloads.sortQueue()
        let short = room.wait(for: needed)
        if away {
            unheard.formUnion(fresh.map(\.serverID))
            for i in fresh.compactMap({ index(Download.id($0)) }) where short == nil && downloads[i].state.isWaiting {
                wait(i, .unreachable)
            }
        }
        pump()
        if fresh.contains(where: { download(Download.id($0))?.state.isOutOfSpace == true }) { return short }
        return away ? .unreachable : nil
    }

    public func pause(_ id: Download.ID) {
        guard let i = index(id), downloads[i].state != .done else { return }
        cancelTransfer(of: id)
        downloads[i].state = .paused
        downloads[i].manifest.paused = true
        try? store.save(downloads[i].manifest)
        pump()
    }

    /// Paused, or stopped by the server (a 404 while its drive was offline, a 401 before signing in again): it asks
    /// for the rest of what is on disk. `asked` false: Resume All, which asks for no one of them. Somebody else's goes back
    /// in line for them.
    public func resume(_ id: Download.ID, asked: Bool = true) {
        guard let i = index(id), downloads[i].state.isResumable else { return }
        downloads[i].manifest.paused = false
        try? store.save(downloads[i].manifest)
        downloads[i].state = .queued
        if asked { take(id) }
        pump()
    }

    /// Download Now: this one may use a hotspot or Low Data Mode.
    public func downloadNow(_ id: Download.ID) {
        take(id)
        guard let i = index(id) else { return }
        downloads[i].manifest.anyNetwork = true
        try? store.save(downloads[i].manifest)
        if downloads[i].state == .waiting(.wifi) { downloads[i].state = .queued }
        pump()
    }

    /// Download Next: they come after what is coming in now, and before all else that waits at their servers.
    public func downloadNext(_ ids: Set<Download.ID>) {
        for id in ids { take(id) }
        for m in downloads.putNext(ids, after: Set(downloads.filter(\.state.isActive).map(\.id))) { try? store.save(m) }
        pump()
    }

    /// Of a season asked for, what a kept show has in line already (`[Download].putWithSeason`).
    public func putWithSeason(_ ids: Set<Download.ID>) {
        for m in downloads.putWithSeason(ids) { try? store.save(m) }
    }

    /// Stops it and deletes its folder, done or not.
    public func remove(_ id: Download.ID) {
        guard let i = index(id) else { return }
        cancelTransfer(of: id)
        store.remove(downloads[i].manifest)
        downloads.remove(at: i)
        pump()
    }

    /// Off the list with its folder kept: removed for now, while an Undo card shows. `attach` brings it back; the
    /// folder goes only when the caller deletes it, so a quit meanwhile keeps the file.
    public func detach(_ id: Download.ID) -> Download? {
        guard let i = index(id) else { return nil }
        cancelTransfer(of: id)
        let download = downloads.remove(at: i)
        pump()
        return download
    }

    /// Back from `detach`, with its manifest as given: one on its way goes on from its part file, once it fits the
    /// free rule again.
    public func attach(_ download: Download) {
        guard self.download(download.id) == nil, (try? store.folder(download.manifest)) != nil else { return }
        var download = download
        if download.state.isPausable {
            download.state = .waiting(.space(needed: 0, free: 0))
        }
        try? store.save(download.manifest)
        downloads.append(download)
        downloads.sortQueue()
        pump()
    }

    /// What is kept beside it was asked for; `complete`, all of it came. False when the download went meanwhile.
    @discardableResult public func noteDetails(_ manifest: DownloadManifest, complete: Bool) -> Bool {
        guard let i = index(Download.id(manifest)), downloads[i].manifest.addedAt == manifest.addedAt else { return false }
        downloads[i].manifest.detailsAt = complete ? .now : nil
        try? store.save(downloads[i].manifest)
        return true
    }

    /// The network came back or changed, the Mac woke, or the accounts reloaded (a server signed in to again): what
    /// waited on it tries now. `only`: one server is back.
    public func retryWaiting(only server: String? = nil) {
        for i in downloads.indices
        where (server == nil || downloads[i].manifest.serverID == server)
            && [.waiting(.unreachable), .waiting(.wifi), .stopped(.signIn)].contains(downloads[i].state) {
            downloads[i].state = .queued
        }
        pump()
    }

    // MARK: Somebody else's

    /// In line for a show that somebody else keeps, and another person uses Kinofin: it would come with a sign-in that never
    /// asked for it. It keeps its place until they are back, as on iPhone and iPad, and holds nothing up, nor any room.
    /// With nobody on its server it waits as for one that is away. Asked for since with its season (`putWithSeason`), it
    /// comes with the rest of that.
    public func rests(_ download: Download) -> Bool {
        guard download.state.isInLine, download.manifest.turn != 0, let owner = download.manifest.ownerUserID,
            let user = client(download.manifest.serverID)?.userID
        else { return false }
        return owner != user
    }

    /// Whoever uses Kinofin now asks for one that rests: it comes for them, and goes with the other's kept show no longer.
    /// Nor with the other's Download Now, which let it use their hotspot.
    private func take(_ id: Download.ID, for owner: String? = nil, rule: String? = nil) {
        guard let i = index(id), rests(downloads[i]) else { return }
        (downloads[i].manifest.ownerUserID, downloads[i].manifest.ruleID) = (owner, rule)
        downloads[i].manifest.anyNetwork = nil
        try? store.save(downloads[i].manifest)
        downloads.sortQueue()
    }

    // MARK: Running

    private func index(_ id: Download.ID) -> Int? { downloads.firstIndex { $0.id == id } }

    private func room(reserved: Int64) -> DownloadRoom {
        DownloadRoom(free: freeSpace(), reserved: reserved, used: Download.usedBytes(downloads), limit: limit)
    }

    /// Check whether a wait can end against the downloads that already fit, so waiters can't block themselves.
    private var reservedForTransfers: Int64 {
        Download.reservedBytes(downloads.lazy.filter { !$0.state.isOutOfSpace && !self.rests($0) })
    }
    private func roomForTransfers() -> DownloadRoom { room(reserved: reservedForTransfers) }

    private func pump() {
        // Under a limit, all that is in line is weighed again: the limit may be new, and a launch or Resume puts back
        // in line what waited for it. So it is with one put next that waits for room: those after it may hold that.
        if limit > 0 || downloads.contains(where: { $0.state.isOutOfSpace && $0.manifest.turn != nil }) {
            for i in downloads.indices where downloads[i].state == .queued { downloads[i].state = .waiting(.limit) }
        }
        // What waits for space starts once it fits beside everything ahead of it. The disk is asked once, not for each:
        // an answer took 90 ms on a busy Mac, and a season added at once held the app up for seconds.
        lazy var room = roomForTransfers()
        for i in downloads.indices where downloads[i].state.isOutOfSpace {
            // It waits for its person, not for room.
            if rests(downloads[i]) {
                downloads[i].state = .queued
                continue
            }
            let needed = downloads[i].remainingBytes, wait = room.wait(for: needed)
            downloads[i].state = wait.map(DownloadState.waiting) ?? .queued
            if wait == nil { room.bytes -= needed }
        }
        for i in downloads.indices where downloads[i].state == .queued && !rests(downloads[i]) {
            let server = downloads[i].manifest.serverID
            if transfers[server] == nil, server != streamingServer { start(i) }
        }
    }

    nonisolated static func request(
        _ manifest: DownloadManifest, client: JellyfinClient, offset: Int64
    ) throws -> URLRequest {
        if let bitrate = manifest.convertedBitrate {
            return try client.convertedDownloadRequest(
                itemID: manifest.itemID, sourceID: manifest.sourceID, bitrate: bitrate, audioIndex: manifest.audioIndex)
        }
        return try client.downloadRequest(sourceID: manifest.sourceID, from: offset, ifRange: manifest.lastModified)
    }

    private func start(_ i: Int) {
        let m = downloads[i].manifest, id = downloads[i].id
        guard let part = try? store.partURL(m) else { return downloads[i].state = .stopped(.cantSave) }
        // No sign-in: the server is away, or hasn't said who it is since launch. Refused by its login proxy: only the person
        // can put that right, and nothing is sent before they have.
        guard let client = client(m.serverID), client.token != nil, !ServerAccess.refusesHeaders(at: client.baseURL)
        else { return wait(i, .unreachable) }
        let onDisk = Self.size(of: part)
        if m.convertedBitrate == nil, DownloadResponse.isWholeFile(bytes: onDisk, expected: m.total) {
            return finish(i, bytes: onDisk)
        }
        let anyNetwork = m.anyNetwork == true
        guard anyNetwork || !isMeteredUnderVPN else { return downloads[i].state = .waiting(.wifi) }
        // Without the server's Last-Modified, a changed file can't be told apart: the part is thrown away instead.
        let offset = m.convertedBitrate != nil || m.lastModified == nil || onDisk > m.total ? 0 : onDisk
        guard var request = try? Self.request(m, client: client, offset: offset)
        else { return downloads[i].state = .stopped(.cantSave) }
        request.allowsExpensiveNetworkAccess = anyNetwork
        request.allowsConstrainedNetworkAccess = anyNetwork
        let trusts = ServerAccess.trustDelegate(for: request) != nil
        let transfer = (trusts ? TrustingTransfer.self : Transfer.self).init(
            id: id, server: m.serverID, part: part, offset: offset, converted: m.convertedBitrate != nil
        ) { [weak self] transfer, event in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(event, from: transfer) } }
        }
        // A session goes on taking a certificate it took once: one trusted by hand is taken for this file only.
        let session = trusts
            ? URLSession(configuration: session.configuration, delegate: nil, delegateQueue: session.delegateQueue) : session
        let task = session.dataTask(with: ServerAccess.prepared(request))
        if trusts { session.finishTasksAndInvalidate() }
        task.delegate = transfer
        transfer.task = task
        transfers[m.serverID] = transfer
        downloads[i].bytes = offset
        downloads[i].state = .downloading
        // The request carries the sign-in: over plain http it waits until the server has said who it is. So it does
        // behind a login proxy, which says no in Jellyfin's words: after this, a no is Jellyfin's; and for a file added
        // while its server was away. Cancelled, it ends as one that nothing answered.
        let isNew = onDisk == 0 && unheard.contains(m.serverID)
        let asks = isNew || !ServerAccess.headers(at: client.baseURL).isEmpty
        Task { [weak self] in
            let isThere = asks ? (try? await client.publicInfo().id) == m.serverID : await client.isThere()
            guard isThere else { return task.cancel() }
            if isNew { await self?.renew(on: m.serverID, client) }
            if asks { self?.unheard.remove(m.serverID) }
            if let self, let i = index(id), downloads[i].manifest.audioIndex != m.audioIndex {
                // The request has the old one.
                task.cancel()
                return ended(transfer, .restart)
            }
            task.resume()
        }
    }

    /// A copy to be converted, by what its server says of the file now: what this Mac knew of it can be old.
    private func renew(on server: String, _ client: JellyfinClient) async {
        let waiting = downloads.filter { $0.manifest.serverID == server && $0.bytes == 0 && $0.state != .done }
        for m in await renewed(waiting.map(\.manifest), client) {
            guard let i = index(Download.id(m)), downloads[i].manifest.addedAt == m.addedAt else { continue }
            (downloads[i].manifest.audioIndex, downloads[i].manifest.total) = (m.audioIndex, m.total)
            try? store.save(downloads[i].manifest)
        }
    }

    private func handle(_ event: Transfer.Event, from transfer: Transfer) {
        guard transfers[transfer.server] === transfer, let i = index(transfer.id) else { return }
        switch event {
        case .began(let total, let lastModified, let startingOver):
            if let total { downloads[i].manifest.total = total }
            downloads[i].manifest.lastModified = lastModified
            try? store.save(downloads[i].manifest)
            if startingOver {
                downloads[i].bytes = 0
                downloads[i].state = .startingOver
            }
            measuredFrom[transfer.id] = (.now, downloads[i].bytes)
            keepFreeRule(i)
        case .progress(let bytes):
            attempts[transfer.id] = nil
            log.moves(downloads[i])
            downloads[i].bytes = bytes
            downloads[i].state = .downloading
            if let from = measuredFrom[transfer.id] { rates[transfer.id] = Self.rate(from: from, bytes: bytes, now: .now) }
            if .now - freeAsked >= .seconds(5) { keepFreeRule(i) }
        case .ended(.rejected(.stop(let failure))) where failure == .gone || failure == .forbidden:
            // A refusal that passes (`JellyfinClient.stands`) is waited for.
            let client = client(transfer.server)
            Task {
                let stands = await client?.stands(failure == .gone ? 404 : 403, server: transfer.server) == true
                ended(transfer, stands ? .rejected(.stop(failure)) : .wait(.unreachable))
            }
        case .ended(let outcome): ended(transfer, outcome)
        }
    }

    private func ended(_ transfer: Transfer, _ outcome: Transfer.Outcome) {
        // Paused, removed or replaced while its server was asked.
        guard transfers[transfer.server] === transfer, let i = index(transfer.id) else { return }
        transfers[transfer.server] = nil
        (measuredFrom[transfer.id], rates[transfer.id]) = (nil, nil)
        end(i, outcome, from: transfer.offset)
        log.ended(downloads[i], transfer.task, fromPart: transfer.offset > 0)
        pump()
    }

    private func end(_ i: Int, _ outcome: Transfer.Outcome, from offset: Int64) {
        switch outcome {
        case .complete(let bytes, let hasLength):
            if !hasLength {
                guard DownloadResponse.isWholeFile(bytes: bytes, expected: nil) else {
                    downloads[i].state = .stopped(.cantDownload)
                    return
                }
                downloads[i].manifest.total = bytes
                try? store.save(downloads[i].manifest)
            }
            finish(i, bytes: bytes)
        case .restart:
            downloads[i].bytes = 0
            downloads[i].state = .queued
        case .wait(let reason):
            // The line dropped on the way, and is mostly back at once: each drop cost a minute. Only when the file goes on
            // from here (a converted one begins again, as does one whose server gives no date), and only with something to
            // show for it, so that a server that breaks off at once isn't asked every second.
            let m = downloads[i].manifest
            let came = ((try? store.partURL(m)).map(Self.size) ?? 0) - offset
            wait(
                i, reason,
                soon: reason == .unreachable && came > 1_000_000 && m.convertedBitrate == nil && m.lastModified != nil)
        case .noSpace:
            // The disk filled from elsewhere: everything stops until there is room again.
            for (server, transfer) in transfers {
                transfers[server] = nil
                transfer.cancel()
            }
            (measuredFrom, rates) = ([:], [:])
            for j in downloads.indices where downloads[j].state.isPausable && !downloads[j].state.isOutOfSpace {
                downloads[j].bytes = (try? store.partURL(downloads[j].manifest)).map { Self.size(of: $0) } ?? 0
                let needed = downloads[j].remainingBytes
                downloads[j].state = .waiting(.space(needed: needed, free: max(0, roomForTransfers().bytes)))
            }
        case .rejected(.wait(let reason)): wait(i, reason)
        case .rejected(.stop(let failure)):
            downloads[i].state = .stopped(failure)
            if failure == .gone { gone.append(downloads[i].manifest) }
        }
    }

    /// Whole: the part becomes the file. Short (or long): thrown away and fetched once more, then given up.
    private func finish(_ i: Int, bytes: Int64) {
        let m = downloads[i].manifest, id = downloads[i].id
        attempts[id] = nil
        let whole = DownloadResponse.isWholeFile(bytes: bytes, expected: m.total)
        if whole, (try? store.finish(m)) != nil {
            downloads[i].bytes = bytes
            downloads[i].state = .done
            if m.anyNetwork != nil {
                downloads[i].manifest.anyNetwork = nil
                try? store.save(downloads[i].manifest)
            }
            return
        }
        if let part = try? store.partURL(m) { try? FileManager.default.removeItem(at: part) }
        try? store.create(m)
        downloads[i].bytes = 0
        downloads[i].state = endedShort.insert(id).inserted ? .queued : .stopped(whole ? .cantSave : .cantDownload)
    }

    /// The rule holds while it runs, too: a file bigger than the server first said, or a disk other apps fill
    /// meanwhile, makes it wait for space like one that never started.
    // ponytail: of the disk only. A converted file that outgrows its estimate can end a little over the person's limit;
    // ask `roomForTransfers` here if that is ever too much.
    private func keepFreeRule(_ i: Int) {
        freeAsked = .now
        guard DownloadStore.availableSpace(free: freeSpace(), reserved: reservedForTransfers) < 0 else { return }
        cancelTransfer(of: downloads[i].id)
        downloads[i].state = .waiting(.space(needed: 0, free: 0))
        pump()
    }

    /// One wait for all of a server's: they try again together, the first in line first. Each with its own, the one
    /// whose wait was over first went first.
    private func wait(_ i: Int, _ reason: DownloadWait, soon: Bool = false) {
        downloads[i].state = .waiting(reason)
        let id = downloads[i].id, server = downloads[i].manifest.serverID
        let tries = attempts[id, default: 0]
        if !soon { attempts[id] = tries + 1 }
        let due = ContinuousClock.now + (soon ? .seconds(1) : retryDelays[min(tries, retryDelays.count - 1)])
        guard retryAt[server].map({ due < $0 }) ?? true else { return }
        retryAt[server] = due
        Task { [weak self] in
            try? await Task.sleep(until: due)
            guard let self, self.retryAt[server] == due else { return }
            self.retryAt[server] = nil
            for i in self.downloads.indices where self.downloads[i].manifest.serverID == server
                && [.waiting(.unreachable), .waiting(.wifi)].contains(self.downloads[i].state) {
                self.downloads[i].state = .queued
            }
            self.pump()
        }
    }

    private func streamingChanged() {
        for i in downloads.indices where downloads[i].state == .waiting(.streaming) {
            if downloads[i].manifest.serverID != streamingServer { downloads[i].state = .queued }
        }
        if let server = streamingServer, let transfer = transfers[server], let i = index(transfer.id) {
            cancelTransfer(of: transfer.id)
            downloads[i].state = .waiting(.streaming)
        }
        pump()
    }

    private func meteredChanged() {
        guard isMeteredUnderVPN else { return retryWaiting() }
        for id in transfers.values.map(\.id) where download(id)?.manifest.anyNetwork != true {
            cancelTransfer(of: id)
            // `start` has it wait for Wi-Fi.
            if let i = index(id) { downloads[i].state = .queued }
        }
        pump()
    }

    private func cancelTransfer(of id: Download.ID) {
        guard let i = index(id), let transfer = transfers[downloads[i].manifest.serverID], transfer.id == id else { return }
        transfers[transfer.server] = nil
        transfer.cancel()
        (measuredFrom[id], rates[id]) = (nil, nil)
        let part = try? store.partURL(downloads[i].manifest)
        downloads[i].bytes = max(downloads[i].bytes, part.map { Self.size(of: $0) } ?? 0)
    }

    /// Bytes a second since `from`, once `rateAfter` has passed; nil before.
    nonisolated static func rate(from: (at: ContinuousClock.Instant, bytes: Int64), bytes: Int64, now: ContinuousClock.Instant) -> Double? {
        let elapsed = now - from.at
        guard elapsed >= rateAfter else { return nil }
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        return Double(bytes - from.bytes) / seconds
    }

    static func size(of url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }
}

extension Sequence<Int64> {
    /// Sizes from a server, summed without trapping: any of them can be Int64.max. A negative one counts as none.
    public func sizeSum() -> Int64 {
        reduce(0) { sum, size in
            let (total, overflow) = sum.addingReportingOverflow(Swift.max(0, size))
            return overflow ? .max : total
        }
    }
}

/// One attempt at one file: writes each piece to the part file as it arrives, on the session's queue.
private class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    enum Event: Sendable {
        case began(total: Int64?, lastModified: String?, startingOver: Bool)
        case progress(Int64)
        case ended(Outcome)
    }

    enum Outcome: Sendable {
        case complete(Int64, hasLength: Bool)
        case restart, wait(DownloadWait), noSpace, rejected(DownloadResponse.Rejection)
    }

    let id: Download.ID
    let server: String
    /// Set on the main actor before the task starts.
    var task: URLSessionDataTask?
    private let part: URL
    let offset: Int64
    private let converted: Bool
    private let send: @Sendable (Transfer, Event) -> Void
    private let cancelled = Mutex(false)
    // Touched on the session's queue only.
    private var handle: FileHandle?
    private var written: Int64 = 0
    /// The file's size, as the answer gave it: nothing past it is written.
    private var size: Int64?
    private var outcome: Outcome?
    /// The first piece is reported at once: the bar moves as soon as anything arrives.
    private var reported = ContinuousClock.now - .seconds(1)

    required init(
        id: Download.ID, server: String, part: URL, offset: Int64, converted: Bool,
        send: @escaping @Sendable (Transfer, Event) -> Void
    ) {
        self.id = id
        self.server = server
        self.part = part
        self.offset = offset
        self.converted = converted
        self.send = send
    }

    /// Paused, removed or streaming: nothing more is written or reported.
    func cancel() {
        cancelled.withLock { $0 = true }
        task?.cancel()
    }

    private func stop(_ outcome: Outcome, _ task: URLSessionTask) {
        self.outcome = outcome
        task.cancel()
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            outcome = .rejected(.stop(.cantDownload))
            return completionHandler(.cancel)
        }
        // A 416 can be recovered by restarting this foreground range request.
        if http.statusCode != 416, let rejection = DownloadResponse.rejection(response: http) {
            outcome = .rejected(rejection)
            return completionHandler(.cancel)
        }
        var start: Int64 = 0
        let total: Int64?
        // "bytes 1000-57999/58000": the rest, from where the part ends to the end of the file.
        let range = (http.value(forHTTPHeaderField: "Content-Range") ?? "").split { !$0.isNumber }.compactMap { Int64($0) }
        switch http.statusCode {
        case 206 where range.count == 3 && range[1] != range[2] - 1:
            outcome = .rejected(.stop(.cantDownload))
            return completionHandler(.cancel)
        case 206 where range.count == 3 && range[0] == offset:
            start = offset
            total = range[2]
        // Asked for all of it, an answer that isn't all of it from the start is no file at all.
        case 206 where offset == 0:
            outcome = .rejected(.stop(.cantDownload))
            return completionHandler(.cancel)
        case 206, 416:
            // Not the rest of this part, or the part runs past the file: begin again.
            FileManager.default.createFile(atPath: part.path, contents: nil)
            outcome = .restart
            return completionHandler(.cancel)
        // Without its length, nothing says where the file ends.
        case 200 where http.expectedContentLength >= 0:
            total = http.expectedContentLength
        // Jellyfin can produce the converted MP4 as it sends it. URLSession checks that the transfer ends cleanly.
        case 200 where converted && http.mimeType == "video/mp4":
            total = nil
        default:
            outcome = .rejected(.stop(.cantDownload))
            return completionHandler(.cancel)
        }
        do {
            // Never through a symlink planted where the part goes.
            let fd = open(part.path, O_WRONLY | O_NOFOLLOW)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try handle.truncate(atOffset: UInt64(start))
            self.handle = handle
        } catch {
            outcome = Self.outOfSpace(error) ? .noSpace : .rejected(.stop(.cantSave))
            return completionHandler(.cancel)
        }
        written = start
        size = total
        send(
            self,
            .began(
                total: total, lastModified: http.value(forHTTPHeaderField: "Last-Modified"),
                startingOver: offset > 0 && start == 0))
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let handle, outcome == nil, !cancelled.withLock({ $0 }) else { return }
        if let size, Int64(data.count) > size - written { return stop(.rejected(.stop(.cantDownload)), dataTask) }
        do {
            try handle.write(contentsOf: data)
        } catch {
            return stop(Self.outOfSpace(error) ? .noSpace : .rejected(.stop(.cantSave)), dataTask)
        }
        written += Int64(data.count)
        if ContinuousClock.now - reported >= .milliseconds(250) {
            reported = .now
            send(self, .progress(written))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        try? handle?.close()
        handle = nil
        if cancelled.withLock({ $0 }), outcome == nil { return }
        let result: Outcome =
            if let outcome { outcome } else if let error = error as? URLError, error.networkUnavailableReason != nil {
                .wait(.wifi)
            } else if error != nil { .wait(.unreachable) } else { .complete(written, hasLength: size != nil) }
        send(self, .ended(result))
    }

    /// A redirect stays on the same server, so the token never leaves it.
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(RedirectPolicy.follow(task, to: request))
    }

    static func outOfSpace(_ error: any Error) -> Bool {
        let e = error as NSError
        let underlying = e.userInfo[NSUnderlyingErrorKey] as? NSError
        return e.code == NSFileWriteOutOfSpaceError || (e.domain == NSPOSIXErrorDomain && e.code == Int(ENOSPC))
            || (underlying?.domain == NSPOSIXErrorDomain && underlying?.code == Int(ENOSPC))
    }
}

/// One from a server whose certificate the person trusted: only these are asked about it.
private final class TrustingTransfer: Transfer, @unchecked Sendable {
    // Named by hand: a subclass's method for an optional requirement isn't seen by URLSession otherwise.
    @objc(URLSession:task:didReceiveChallenge:completionHandler:)
    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let (answer, credential) = ServerAccess.answer(challenge, onlyTo: task.originalRequest?.url)
        completionHandler(answer, credential)
    }
}
