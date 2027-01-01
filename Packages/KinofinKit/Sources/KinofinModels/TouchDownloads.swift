import Foundation
import KinofinKit
import Observation
#if os(iOS)
import UIKit
import UserNotifications
#endif

/// The phone uses the Mac's manifests, folders and sidecars. The system owns media transfers across suspension, but for
/// what Wi-Fi Only holds back and a VPN would carry (`isCarriedHere`): that comes only while Kinofin runs.
@MainActor @Observable public final class TouchDownloads {
    // URLSession uses this identifier to reconnect to downloads that started before the rename.
    public static let sessionID = "com.kinofin.downloads.phone"
    public static let wifiSessionID = sessionID + ".wifi"
    /// A second pair for the servers that need a header or show a certificate of their own (`ServerAccess.isGuarded`).
    static let guardedSessionID = sessionID + ".guarded", guardedWiFiSessionID = guardedSessionID + ".wifi"
    public static let sessionIDs = [sessionID, wifiSessionID, guardedSessionID, guardedWiFiSessionID]
    public static let shared = TouchDownloads(network: DownloadNetwork())
    public let store: DownloadStore
    public private(set) var downloads: [Download] {
        didSet { let next = downloads.map(Self.quieted); if next != allQuiet { allQuiet = next } }
    }
    /// The list without the byte counts of what is still coming: tiles' menus and offers read it, so a progress beat doesn't redraw them.
    public var quiet: [Download] { allQuiet.filter { owns($0) } }
    private var allQuiet: [Download] = []
    public var visible: [Download] { downloads.filter { owns($0) } }
    public var savedIDs: Set<String> { Download.savedIDs(quiet) }
    /// The finished ones' own titles: what the library's pages have left with no server in reach.
    public var titles: [MergedItem] { quiet.filter { $0.state == .done }.compactMap(merged) }
    private func owns(_ download: Download) -> Bool {
        owns(download, userID: client(download.manifest.serverID)?.userID)
    }
    private func owns(_ download: Download, userID: String?) -> Bool { download.manifest.ownerUserID == userID }
    public private(set) var artworkRevisions: [String: Int] = [:]
    public private(set) var rates: [String: Double] = [:]
    public var servers: [SignedInServer] = []
    public struct Completion: Equatable, Sendable {
        public let downloadID: String
        public let eventID: UUID
    }
    public private(set) var manualCompletion: Completion?
    public var issue: String?
    public static let cantStart = "Couldn’t Start Download"
    /// Over `issue` in an alert.
    public private(set) var issueTitle = TouchDownloads.cantStart
    /// What Remove When Watched took last, for a word about it: its row is gone when the player closes.
    public private(set) var removedWatched: BaseItem?
    /// Downloads the person started: each one buzzes once, as the heart beside it does. The keep rule's never do.
    public var started = 0
    @ObservationIgnored public var onUserDownloadStart: ((Set<String>) -> Void)?
    /// The app carries these itself, and somebody tapped for them, maybe days ago: once it is left, only the Live Activity
    /// keeps them going. Apple allows none without a tap behind it, so what a kept show brings has none.
    @ObservationIgnored public var onCarry: ((Set<String>) -> Void)?
    /// Queued, but about to go on. A queued download can still hold its old task while Download Now saves resume data for
    /// the replacement, or its server is being asked before its part goes on, or whether a VPN would carry it.
    public var downloadTaskIDs: Set<String> {
        Set(tasks.filter { stopping[ObjectIdentifier($0.value)] != nil }.keys)
            .union(asking.values).union(findingOut.values)
    }
    /// In front, a server's downloads start one after another. As the app is left the system gets the rest of the queue
    /// too: iOS puts off what is started from the background, longer each time, and may have closed the app by then.
    /// It then asks for these files on every network the device joins, sign-in included. Over plain http whatever has
    /// the server's address there gets it, and with the app closed nothing can hold that back.
    @ObservationIgnored public var inFront = true {
        didSet {
            guard !inFront else {
                returned = .now
                carryOn()
                fetchPictures()
                return watchForStalls()
            }
            downloads.indices.forEach(noteBytes)
            pump()
        }
    }
    /// When the app last came to the front.
    @ObservationIgnored var returned = Date.distantPast
    /// How much of a film the app carries comes before it is kept again, or five minutes' worth where that is more. Each
    /// time is another request, and with it a line in the server's log of activity.
    @ObservationIgnored var keptEvery: Int64 = 1_000_000_000
    /// Whether anything arrived lately. iOS ends the Live Activity of downloads that stall as it does on the person's
    /// Cancel, and only the second is a pause.
    public func isMoving(at now: Date = .now) -> Bool { tasks.keys.contains { speeds[$0]?.isMoving(at: now) == true } }
    public var quality: DownloadRules.Copy {
        didSet { if !restoringSettings { prefs.downloadQuality = quality } }
    }
    private var rulesRevision = 0
    public var keepCount: Int {
        didSet {
            guard !restoringSettings else { return }
            prefs.keepDownloads = keepCount
            updateRuleCounts()
        }
    }
    public var removeWatched: Bool {
        didSet {
            guard !restoringSettings else { return }
            prefs.removeWatchedDownloads = removeWatched
            if removeWatched { Task { await refill() } }
        }
    }
    public var wifiOnly: Bool {
        didSet {
            guard !restoringSettings else { return }
            prefs.downloadWiFi = wifiOnly
            restartForNetworkPolicy()
        }
    }
    /// The most the downloads on this device may take, in GB; 0 for no limit. What doesn't fit waits.
    public var limit: Int {
        didSet {
            guard !restoringSettings else { return }
            prefs.downloadLimit = limit
            pump()
        }
    }
    /// The Downloads tab's filter and sort, kept on this device.
    public var listFilter: DownloadsFilter {
        didSet { if !restoringSettings { prefs.downloadsFilter = listFilter } }
    }
    public var listSort: DownloadsSort {
        didSet { if !restoringSettings { prefs.downloadsSort = listSort } }
    }
    @ObservationIgnored private var restoringSettings = false
    @ObservationIgnored private let prefs: Preferences
    private typealias Sessions = (any: URLSession, wifi: URLSession)
    @ObservationIgnored private var sessions: Sessions!
    /// Made for the first download that needs them (`madeGuarded`), so nobody else has them.
    @ObservationIgnored private(set) var guardedSessions: (any: URLSession, wifi: URLSession)?
    /// The app's own, for what it carries itself (`madeOwn`).
    @ObservationIgnored private(set) var ownSession: URLSession?
    @ObservationIgnored private let configuration: URLSessionConfiguration?
    @ObservationIgnored private let publish: @Sendable (PhoneDownloadEvent) -> Void
    @ObservationIgnored private var wifiTasks: Set<String> = []
    /// Whose task is in the app's own session.
    @ObservationIgnored private var carried: Set<String> = []
    @ObservationIgnored private var wifiPathAvailable = true
    @ObservationIgnored private var receiver: Task<Void, Never>?
    @ObservationIgnored private var tasks: [String: URLSessionDownloadTask] = [:]
    @ObservationIgnored private var log = DownloadLog()
    @ObservationIgnored private var stopping: [ObjectIdentifier: [@MainActor () -> Void]] = [:]
    /// Keeps what a guarded server's downloads go on from (`savePart`).
    @ObservationIgnored private let keychain: any KeychainAccess
    @ObservationIgnored private var speeds: [String: DownloadSpeed] = [:]
    @ObservationIgnored private var estimated: [String: Date] = [:]
    @ObservationIgnored private var restoring = true
    @ObservationIgnored private var refreshingRules = false
    @ObservationIgnored private var backgroundCompletions: [String: () -> Void] = [:]
    @ObservationIgnored private var finishedBackgroundEvents: Set<String> = []
    #if os(iOS)
    @ObservationIgnored private var pendingNotices = 0
    @ObservationIgnored private var handledNotices: Set<String> = []
    #endif
    @ObservationIgnored private let retryAfter: Duration
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var watch: Task<Void, Never>?
    /// Servers being asked who they are, each with the download whose part waits for the answer.
    @ObservationIgnored private var asking: [String: String] = [:]
    /// Servers that say who they are before anything new is asked of them, a file or what lies beside it: a download was
    /// added while they were away, or nothing was asked for it before this launch.
    @ObservationIgnored private var unheard: Set<String> = []
    /// Servers known to be away, as Home finds them: `update` asks them nothing until they are back. Each question waited out
    /// its ten seconds, four of them for a download, and everything after them stood in line.
    @ObservationIgnored public var away: Set<String> = []
    /// Nil in a test that isn't about it: the system carries everything, and nothing is asked.
    @ObservationIgnored private let network: DownloadNetwork?
    /// The network as last reported.
    @ObservationIgnored private var underneath: NetworkUnderneath?
    /// Whether a VPN would carry what comes from an address, until the network changes or the app is in front again.
    @ObservationIgnored private var behindVPN: [String: Bool] = [:]
    /// Those being asked about, each with the download that waits for it. An answer to an earlier `round` is dropped.
    @ObservationIgnored private var findingOut: [String: String] = [:]
    @ObservationIgnored private var round = 0
    /// Whether the app is in front or kept running. A launch in the background is neither.
    @ObservationIgnored private var mayCarry = false
    /// Something was the app's to carry since the launch: what waits is tried on every other network and in front.
    @ObservationIgnored private var waitsHere = false
    /// Wi-Fi is gone, maybe for a moment.
    @ObservationIgnored private var blink: Task<Void, Never>?
    /// Downloads whose picture subtitles wait for Wi-Fi, and nothing else.
    @ObservationIgnored private var lacksPictures: Set<String> = []
    /// Those on their way, the download each is for, and whether the system holds it to Wi-Fi.
    @ObservationIgnored private var pictureTracks: [Task<Data, any Error>: (id: String, isHeld: Bool)] = [:]

    public init(store: DownloadStore = DownloadStore(), defaults: UserDefaults = .standard,
        configuration: URLSessionConfiguration? = nil, retryAfter: Duration = .seconds(30),
        keychain: any KeychainAccess = LoginKeychain(), network: DownloadNetwork? = nil) {
        let prefs = Preferences(defaults: defaults)
        self.network = network
        self.store = store; self.prefs = prefs; self.retryAfter = retryAfter; self.configuration = configuration
        self.keychain = keychain
        let (events, continuation) = AsyncStream<PhoneDownloadEvent>.makeStream()
        publish = { continuation.yield($0) }
        quality = prefs.downloadQuality
        keepCount = prefs.keepDownloads
        removeWatched = prefs.removeWatchedDownloads
        wifiOnly = prefs.downloadWiFi
        limit = prefs.downloadLimit
        listFilter = prefs.downloadsFilter
        listSort = prefs.downloadsSort
        downloads = store.scan().map {
            let received = max($0.bytes, $0.manifest.receivedBytes ?? 0, $0.manifest.seenBytes ?? 0)
            return Download(
                manifest: $0.manifest, bytes: $0.done ? $0.bytes : received,
                state: $0.done ? .done : $0.manifest.paused ? .paused : .queued)
        }
        allQuiet = downloads.map(Self.quieted)
        unheard = Set(downloads.filter { $0.state == .queued && $0.manifest.requestURL == nil }.map(\.manifest.serverID))
        refusals = store.refusals()
        sessions = makeSessions(guarded: false)
        var running = [sessions!]
        if downloads.contains(where: { $0.manifest.guarded == true && $0.state != .done }) { running.append(madeGuarded()) }
        Task { [weak self, running] in
            var unrestricted: [URLSessionTask] = [], restricted: [URLSessionTask] = []
            for sessions in running {
                unrestricted += await sessions.any.allTasks
                restricted += await sessions.wifi.allTasks
            }
            guard let self else { return }
            // The delegate may have moved a finished file meanwhile. Only of those that weren't: another look into every
            // folder held up each launch as long as the first.
            for at in self.downloads.indices where self.downloads[at].state != .done {
                if SavedFile(store: self.store, manifest: self.downloads[at].manifest).isThere {
                    self.downloads[at].state = .done
                }
            }
            for at in self.downloads.indices { self.endDownloadNow(at) }
            for case let task as URLSessionDownloadTask in unrestricted + restricted {
                guard let id = PhoneDownloadIdentity.id(task), let at = self.index(id),
                    task.taskDescription == PhoneDownloadIdentity.description(self.downloads[at].manifest), self.downloads[at].state != .done else { task.cancel(); continue }
                self.tasks[id] = task
                if self.downloads[at].manifest.requestURL == nil {
                    self.downloads[at].manifest.requestURL = task.originalRequest?.url
                }
                if restricted.contains(task) { self.wifiTasks.insert(id) }
                self.downloads[at].bytes = max(task.countOfBytesReceived, self.downloads[at].bytes)
                if task.countOfBytesExpectedToReceive > 0 { self.downloads[at].manifest.total = task.countOfBytesExpectedToReceive }
                // Ended while the app was away: it holds its place until its own event, below, says how. Kinofin's own
                // cancel has none: a pause just as the app was closed, with nobody left to take its resume data.
                if task.state == .completed {
                    if let error = task.error, PhoneDownloadDelegate.isOurs(error) {
                        self.tasks[id] = nil; self.keep(PhoneDownloadDelegate.part(error), at)
                    }
                    continue
                }
                if self.downloads[at].manifest.paused {
                    self.pause(id)
                } else if self.wifiTasks.contains(id) != self.isKeptToWiFi(id) {
                    self.stopTask(id, paused: false)
                } else {
                    task.resume()
                }
            }
            self.restoring = false
            // The one coming in is known before the rest are put in line: what goes before it now doesn't stop it.
            self.showRunning()
            #if os(iOS)
            // Killed with a transfer of its own, the app left its file. Not while the system has any: it may still hand
            // over parts nobody knows of yet. Nor before what has come of them was heard, below.
            let hadOurs = self.downloads.contains { $0.manifest.byApp == true && $0.state != .done }
            if hadOurs, (unrestricted + restricted).isEmpty { self.publish(.leftovers(.now)) }
            #endif
            self.sortOut()
            self.pump()
            // Only now: what ended while the app was away comes at once, and finds its task known.
            self.receiver = Task { [weak self] in
                for await event in events { self?.receive(event) }
            }
        }
    }

    deinit {
        receiver?.cancel()
        for sessions in [sessions, guardedSessions] {
            sessions?.any.finishTasksAndInvalidate(); sessions?.wifi.finishTasksAndInvalidate()
        }
        ownSession?.invalidateAndCancel()
    }

    private func madeGuarded() -> Sessions {
        let sessions = guardedSessions ?? makeSessions(guarded: true)
        guardedSessions = sessions
        return sessions
    }
    /// It bans no network: a ban goes by the one the VPN was made on, in either direction. Kinofin sees to that itself.
    private func madeOwn() -> URLSession {
        if let ownSession { return ownSession }
        let config = configuration.map { $0.copy() as! URLSessionConfiguration } ?? .default
        config.disableCacheAndCookies()
        // It fails at once and is tried again. Waiting, it said nothing and stayed so with its server back (measured).
        config.waitsForConnectivity = false
        // A server can take minutes to make the first byte of a smaller copy.
        config.timeoutIntervalForRequest = 300
        config.httpMaximumConnectionsPerHost = 1
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        // Within the app every redirect and certificate is asked about, so nothing needs a second one.
        let delegate = GuardedDownloadDelegate(store: store, receive: publish)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: queue)
        ownSession = session
        return session
    }
    private func makeSessions(guarded: Bool) -> Sessions {
        func config(wifi: Bool) -> URLSessionConfiguration {
            let config: URLSessionConfiguration
            if let configuration { config = configuration.copy() as! URLSessionConfiguration }
            else {
                #if os(iOS)
                config = .background(withIdentifier: guarded
                    ? wifi ? Self.guardedWiFiSessionID : Self.guardedSessionID : wifi ? Self.wifiSessionID : Self.sessionID)
                config.sessionSendsLaunchEvents = true
                config.isDiscretionary = false
                #else
                config = .default
                #endif
            }
            // Resume data restores the original request, not today's network choice.
            config.allowsCellularAccess = !wifi
            config.allowsExpensiveNetworkAccess = !wifi; config.allowsConstrainedNetworkAccess = !wifi
            config.disableCacheAndCookies()
            config.waitsForConnectivity = true
            // What the app hands over as it is left goes one after another, in the order asked for. Over HTTP/2 one
            // connection still carries them side by side (measured).
            config.httpMaximumConnectionsPerHost = 1
            // The system follows a redirect by itself and takes the headers along. To another https host it has to ask first
            // (`GuardedDownloadDelegate`); to plain http it asks nothing, so all of that goes to a port where nobody listens.
            // `proxyConfigurations`, the newer way, does nothing in a background session (measured).
            if guarded {
                config.connectionProxyDictionary = [
                    kCFNetworkProxiesHTTPEnable as String: 1, kCFNetworkProxiesHTTPProxy as String: "127.0.0.1",
                    kCFNetworkProxiesHTTPPort as String: 9,
                ]
            }
            return config
        }
        let delegate = guarded
            ? GuardedDownloadDelegate(store: store, receive: publish) : PhoneDownloadDelegate(store: store, receive: publish)
        let queue = OperationQueue(); queue.maxConcurrentOperationCount = 1
        return (URLSession(configuration: config(wifi: false), delegate: delegate, delegateQueue: queue),
            URLSession(configuration: config(wifi: true), delegate: delegate, delegateQueue: queue))
    }

    /// Restore the settings and reapply Wi-Fi Only to affected transfers.
    func restoreSettingDefaults() {
        let networkPolicyChanged = wifiOnly != Preferences.Default.downloadWiFi
        restoringSettings = true
        quality = Preferences.Default.downloadQuality
        keepCount = Preferences.Default.keepDownloads
        removeWatched = Preferences.Default.removeWatchedDownloads
        wifiOnly = Preferences.Default.downloadWiFi
        limit = Preferences.Default.downloadLimit
        listFilter = Preferences.Default.downloadsFilter
        listSort = Preferences.Default.downloadsSort
        restoringSettings = false
        if networkPolicyChanged { restartForNetworkPolicy() }
        // What waited for the limit.
        pump()
    }

    public func backgroundEvents(_ identifier: String, completion: @escaping () -> Void) {
        backgroundCompletions[identifier] = completion
        // Its last download may have been removed since: the session has to be there all the same to say that it is done.
        if [Self.guardedSessionID, Self.guardedWiFiSessionID].contains(identifier) { _ = madeGuarded() }
        finishEvents()
    }
    private func finishEvents() {
        #if os(iOS)
        guard pendingNotices == 0 else { return }
        #endif
        for id in finishedBackgroundEvents {
            guard let completion = backgroundCompletions.removeValue(forKey: id) else { continue }
            finishedBackgroundEvents.remove(id); completion()
        }
    }
    public var used: Int64 { visible.reduce(0) { $0 + $1.bytes } }
    public var finished: [Download] { visible.filter { $0.state == .done } }

    /// Spotlight can ask about a new set of accounts before the download model has refreshed its servers.
    public func finished(ownedBy users: [String: String]) -> [Download] {
        finished.filter { download in
            guard let user = users[download.manifest.serverID] else { return false }
            return owns(download, userID: user)
        }
    }
    /// Every download of this title's own files, one per server that holds it: Remove Download takes them all.
    public func held(_ item: MergedItem) -> [Download] {
        visible.filter { d in item.copies.contains { $0.serverID == d.manifest.serverID && $0.item.id == d.manifest.itemID } }
    }
    public func forTitle(_ item: MergedItem, prefer serverID: String) -> [Download] {
        let show = item.representative.type == .series
        func own(_ list: [Download]) -> [Download] {
            list.filter { download in
                item.copies.contains { copy in
                    copy.serverID == download.manifest.serverID
                        && (show ? download.manifest.seriesID : download.manifest.itemID) == copy.item.id
                }
            }
        }
        // Asked of the quiet list first: the page of a title with nothing on its way isn't made anew at each beat of others.
        guard own(quiet).contains(where: { $0.state != .done }) else { return [] }
        let matches = own(visible)
        guard let chosen = matches.first(where: { $0.manifest.serverID == serverID && $0.state != .done })
            ?? matches.first(where: { $0.state != .done }) else { return [] }
        return matches.filter { $0.manifest.serverID == chosen.manifest.serverID }
    }

    public func titleProgress(_ matches: [Download], isShow: Bool) -> (status: String, progress: Double, stopped: Bool, outOfSpace: Bool)? {
        guard let first = matches.first else { return nil }
        let server = servers.first { $0.id == first.manifest.serverID }?.name ?? first.manifest.serverID
        guard let status = DownloadGroup.status(matches, isShow: isShow, server: server, rates: rates) else { return nil }
        let resumable = matches.filter { $0.state != .done }.allSatisfy(\.state.isResumable)
        return (status.text, DownloadGroup.progress(matches), resumable, matches.contains(where: \.state.isOutOfSpace))
    }

    /// The same live title projection the library uses, including while a watched write is in flight.
    @ObservationIgnored public var projectWatched: @MainActor (BaseItem, String) -> BaseItem = { item, _ in item }
    /// What still waits for its server, and the titles the library holds, with every server's copy.
    @ObservationIgnored public var pendingChanges: @MainActor () -> [StateChange] = { [] }
    @ObservationIgnored public var knownTitles: @MainActor () -> [MergedItem] = { [] }

    /// Watched, place and favourite as each download's server has them now, wherever that was done; for a title another
    /// server has too, the newest play. Kept with the download, for when no server answers.
    public func learnStates() async {
        let learned = await SavedFile.learnStates(
            of: visible, store: store, held: storedItem, waiting: pendingChanges(),
            client: { away.contains($0) ? nil : client($0) }, titles: knownTitles, project: projectWatched
        ) { [weak self] in Set((self?.visible ?? []).map(\.id)) }
        for id in learned { forgetStored(id) }
    }

    /// A downloaded episode's show as saved with it, for its outside IDs with the server away.
    public func savedSeries(serverID: String, seriesID: String) -> BaseItem? {
        visible.first { $0.manifest.serverID == serverID && $0.manifest.seriesID == seriesID }.flatMap { store.series(for: $0.manifest) }
    }

    public func item(_ download: Download) -> BaseItem? {
        guard owns(download) else { return nil }
        return storedItem(download).map { projectWatched($0, download.manifest.serverID) }
    }

    /// Each download's saved details, read from disk once: the Downloads tab asks for every row on every progress beat.
    /// Keyed by download, checked against when it was added, so a download made again isn't given the old one's.
    /// To show only: they list the tracks that are here. What is saved again starts from the file, which lists them all.
    @ObservationIgnored private var storedItems: [String: (addedAt: Date, item: BaseItem?)] = [:]
    /// Bumped when a download's saved details change on disk, so what shows them reads them again.
    private var storedRevision = 0
    private func forgetStored(_ id: String) {
        storedItems[id] = nil
        storedRevision += 1
    }

    public func saveChange(server: String, itemID: String, _ kind: StateChange.Kind, includesEpisodes: Bool, at: Date) {
        // A season's marks come one by one: only a show's own needs a look into every download.
        for download in visible
        where download.manifest.serverID == server && (includesEpisodes || download.manifest.itemID == itemID) {
            guard let shown = storedItem(download), shown.id == itemID || (includesEpisodes && shown.seriesID == itemID),
                SavedFile(store: store, manifest: download.manifest).saveChange(kind, at: at) else { continue }
            forgetStored(download.id)
        }
    }

    private func storedItem(_ download: Download) -> BaseItem? {
        _ = storedRevision
        if let held = storedItems[download.id], held.addedAt == download.manifest.addedAt { return held.item }
        let item = SavedFile(store: store, manifest: download.manifest).item
        storedItems[download.id] = (download.manifest.addedAt, item)
        return item
    }

    public func local(_ copy: PlayableCopy) -> DownloadManifest? {
        finished.first { SavedFile(store: store, manifest: $0.manifest).matches(copy) }?.manifest
    }
    public func merged(_ download: Download) -> MergedItem? {
        item(download).map { MergedItem(id: download.id, copies: [ItemCopy(serverID: download.manifest.serverID, item: $0)]) }
    }
    /// Launch, a sign-in and coming back to the foreground each call this, often together: a call while one runs
    /// takes the new servers at once and asks for one more pass of the slow part, as `refill` does.
    @ObservationIgnored private var updating = false
    @ObservationIgnored private var updateAgain = false
    public func update(servers: [SignedInServer]) async {
        self.servers = servers
        // Signed in again: what waited for it goes back in the queue.
        for at in downloads.indices where downloads[at].state == .stopped(.signIn) && client(downloads[at].manifest.serverID)?.token != nil {
            if downloads[at].manifest.ownerUserID == nil {
                downloads[at].manifest.ownerUserID = client(downloads[at].manifest.serverID)?.userID
                try? store.save(downloads[at].manifest)
            }
            guard owns(downloads[at]) else { continue }
            downloads[at].state = .queued
        }
        pump()
        guard !updating else { updateAgain = true; return }
        updating = true
        defer { updating = false }
        repeat {
            updateAgain = false
            // Beside the rest: a server that is away doesn't hold up the others' downloads.
            async let refused = Download.refusals(Dictionary(self.servers.map { ($0.id, $0.client) }, uniquingKeysWith: { first, _ in first }),
                known: refusals)
            // A new download can be far down the line, and what lies beside it comes at once.
            for server in self.servers where unheard.contains(server.id) && server.client.token != nil
                && !ServerAccess.refusesHeaders(at: server.client.baseURL) {
                if let first = downloads.first(where: { $0.manifest.serverID == server.id && $0.state.isInLine }) {
                    ask(first.id, at: server.client.baseURL, of: server, [:])
                } else { unheard.remove(server.id) }
            }
            // Before the rest: once a day that is a question or more for every download, one after another. What Keep Next adds
            // asks for its own.
            let known = Set(downloads.map(\.id))
            await learnStates()
            await refill()
            // Retry sidecars interrupted by suspension, too; pictures and subtitles already saved aren't fetched again.
            // What all came is left alone for a day: this runs at every return to the app.
            for download in downloads where known.contains(download.id) {
                guard owns(download) || download.manifest.ownerUserID == nil, let client = client(download.manifest.serverID),
                    !away.contains(download.manifest.serverID), download.manifest.wantsDetails, !unheard.contains(download.manifest.serverID),
                    !lacksPictures.contains(download.id) || mayFetchPictures(download.id) else { continue }
                await saveSidecars(download.manifest, client: client, keepSaved: true)
            }
            note(await refused)
        } while updateAgain
    }
    private var refusals: Set<String> = []
    private func note(_ now: Set<String>) {
        guard now != refusals else { return }
        refusals = now
        store.saveRefusals(now)
    }
    public var forbiddenServers: Set<String> {
        Download.forbiddenServers(in: quiet).union(servers.filter { server in
            server.client.userID.map { refusals.contains(Download.id(serverID: server.id, itemID: $0)) } == true
        }.map(\.id))
    }
    public func downloadOffer(_ item: MergedItem) -> DownloadOffer? {
        DownloadRules.offer(item, downloads: quiet, forbiddenServers: forbiddenServers)
    }
    /// Asked of the file system at most every five seconds: a title page's body reads it on every pass.
    @ObservationIgnored private var freeAsked: (at: ContinuousClock.Instant, bytes: Int64)?
    private func volumeFree() -> Int64 {
        if let freeAsked, ContinuousClock.now - freeAsked.at < .seconds(5) { return freeAsked.bytes }
        let bytes = store.volumeFree()
        freeAsked = (.now, bytes)
        return bytes
    }

    /// Everybody's downloads count: the limit is this device's.
    private func room(reserved: Int64) -> DownloadRoom {
        DownloadRoom(free: volumeFree(), reserved: reserved, used: Download.usedBytes(downloads), limit: limit)
    }

    public func storage(items: [BaseItem], serverID: String, source: MediaSource? = nil) -> DownloadRules.Storage {
        let here = Set(visible.lazy.filter { $0.manifest.serverID == serverID }.map(\.manifest.itemID))
        let pending = items.filter { !here.contains($0.id) }
        func total(_ copy: DownloadRules.Copy) -> Int64? {
            let sizes = pending.compactMap { DownloadRules.bytes($0, source: source ?? $0.mediaSources?.first, copy: copy) }
            return sizes.count == pending.count ? sizes.sizeSum() : nil
        }
        let room = room(reserved: Download.reservedBytes(downloads))
        return DownloadRules.Storage(
            original: total(.original), smaller: total(.smaller), available: room.bytes, limited: room.limited)
    }

    /// Use local details immediately when present. Tiles may only have the list record.
    public func downloadCopy(of item: MergedItem, picked: PlayableCopy? = nil, prefer: String?, itemID: String? = nil,
        excluding: Set<String>, servers: [SignedInServer]) async -> (item: BaseItem, serverID: String, source: MediaSource)? {
        // Several copies and none picked (a tile's Download): the one Play would choose, not the first listed.
        if picked == nil, itemID == nil, item.copies.filter({ !excluding.contains($0.serverID) }).count > 1 {
            let details = await PageBuilder.details(
                item, servers: servers, skipping: excluding,
                until: CopyRule.enough(for: item, setting: prefer ?? CopyRule.best, down: excluding))
            let names = servers.names
            if let best = CopyChoice.defaultCopy(PageRules.copies(details, names: names), display: .current(), unreachable: excluding, prefer: prefer),
                let full = details.first(where: { $0.serverID == best.serverID && $0.item.id == best.itemID })?.item {
                return (full, best.serverID, best.source)
            }
        }
        for copy in CopyRule.ordered(item.copies, prefer: picked?.serverID ?? prefer)
        where !excluding.contains(copy.serverID) && (itemID == nil || copy.item.id == itemID) {
            if let picked, picked.serverID == copy.serverID, picked.itemID == copy.item.id {
                return (copy.item, copy.serverID, picked.source)
            }
            if let source = copy.item.mediaSources?.first { return (copy.item, copy.serverID, source) }
            if let client = servers.first(where: { $0.id == copy.serverID })?.client,
                let full = try? await client.item(id: copy.item.id), let source = full.mediaSources?.first {
                return (full, copy.serverID, source)
            }
        }
        return nil
    }

    /// What Download adds while none of the title's servers answers (`CopyRule.queued`). `signedOut`: servers that no
    /// longer know this person.
    public func queuedCopy(of item: MergedItem, picked: PlayableCopy? = nil, saved: SavedTitles?,
        signedOut: Set<String>, prefer: String?) -> (item: BaseItem, serverID: String, source: MediaSource)? {
        CopyRule.queued(item, picked: picked, saved: saved, names: servers.names, display: .current(),
            excluding: forbiddenServers.union(signedOut), prefer: prefer
        ).map { ($0.item, $0.copy.serverID, $0.copy.source) }
    }

    /// `away`: added with no server in reach, by what this device knows of the file. Nothing is asked of its server,
    /// nor handed to the system, before that has said who it is.
    public func add(items: [BaseItem], serverID: String, copy override: DownloadRules.Copy? = nil, source: MediaSource? = nil, ruleID: String? = nil, seasonBatchTitle: String? = nil, away: Bool = false) {
        let copy = override ?? quality
        issue = nil
        if away { unheard.insert(serverID) }
        #if os(iOS)
        // A finished download notifies (no switch, the owner's call). iOS asks once, the first time someone downloads;
        // a download the keep-next rule starts never raises the question.
        if ruleID == nil { Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) } }
        #endif
        // One file, one person's: nothing of it is shown to somebody else, but why nothing comes is.
        let others = Set(downloads.filter { $0.manifest.serverID == serverID && !owns($0) }.map(\.manifest.itemID))
        let taken = items.filter { others.contains($0.id) }.count
        if ruleID == nil, taken > 0 {
            issueTitle = taken == items.count ? Self.cantStart : "Not All Episodes Were Added"
            issue = items.count == 1 ? "Someone else who uses this \(Self.device) has already downloaded this."
                : "Someone else who uses this \(Self.device) has already downloaded \(taken == items.count ? "these episodes" : "some of these episodes")."
        }
        var seen = Set(downloads.filter { $0.manifest.serverID == serverID }.map { $0.manifest.itemID })
        let pending = items.filter { (source ?? $0.mediaSources?.first) != nil && seen.insert($0.id).inserted }
        let batch = seasonBatchTitle.map {
            DownloadManifest.NotificationBatch(title: $0, seasons: Set(pending.compactMap(\.parentIndexNumber)).sorted(),
                episodeCount: pending.count)
        }
        var added: Set<String> = []
        let together = DownloadStore.Batch()
        for item in pending {
            guard let source = source ?? item.mediaSources?.first else { continue }
            var manifest = DownloadRules.manifest(
                item: item, serverID: serverID, source: source, quality: copy, ruleID: ruleID, prefs: prefs)
            manifest.notificationBatch = batch
            manifest.ownerUserID = client(serverID)?.userID
            do {
                try store.create(manifest)
                var saved = item; saved.serverID = serverID; saved.mediaSources = [source]
                store.saveItem(saved, for: manifest)
                let download = Download(manifest: manifest, bytes: 0, state: away ? .waiting(.unreachable) : .queued)
                downloads.append(download)
                added.insert(download.id)
                if !away, let client = client(serverID) {
                    Task { await saveSidecars(manifest, client: client, batch: together) }
                }
            } catch { issueTitle = Self.cantStart; issue = "Couldn’t save this download. Check the free space on this \(Self.device)." }
        }
        if let last = batch?.seasons.last {
            // Keep Next can have the first of them in line already.
            let rules = Set(pending.compactMap { $0.seriesID.map { Download.id(serverID: serverID, itemID: $0) } })
            let kept = downloads.filter { d in
                d.manifest.ruleID.map(rules.contains) == true && owns(d) && storedItem(d)?.parentIndexNumber ?? 0 <= last
            }
            for manifest in downloads.putWithSeason(Set(kept.map(\.id))) { try? store.save(manifest) }
        }
        downloads.sortQueue()
        pump()
        if ruleID == nil, !added.isEmpty { onUserDownloadStart?(added) }
    }

    private func saveSidecars(_ manifest: DownloadManifest, client: JellyfinClient, keepSaved: Bool = false,
        batch: DownloadStore.Batch? = nil) async {
        let id = Download.id(manifest)
        lacksPictures.remove(id)
        let complete = await store.saveSidecars(
            manifest, client: client, preserveUserData: true, includeEmbeddedSubtitles: true, keepSaved: keepSaved, batch: batch,
            pictureSubtitles: { [weak self] in try await self?.pictureSubtitles(of: id, $0) }, images: Self.art)
        // What else didn't come is asked for again without Wi-Fi.
        if !complete { lacksPictures.remove(id) }
        if let at = index(id), downloads[at].manifest.addedAt == manifest.addedAt {
            downloads[at].manifest.detailsAt = complete && !lacksPictures.contains(id) ? .now : nil
            endDownloadNow(at)
            try? store.save(downloads[at].manifest)
            artworkRevisions[id, default: 0] += 1
            // Its details and subtitles were saved again.
            forgetStored(id)
        }
    }
    /// Picture subtitles are 20 to 60 MB a track, and a film can have thirty: under Wi-Fi Only they wait for Wi-Fi.
    private func mayFetchPictures(_ id: String) -> Bool {
        guard let network, isKeptToWiFi(id) else { return true }
        let now = network.look()
        let isFree = now?.isFree == true
        // With no VPN on, the system's word on Wi-Fi counts: without internet that isn't the network it names first.
        // With one, none begins that would run on in an app about to be suspended.
        let isAllowed = now?.hasVPN == false ? isFree || wifiPathAvailable : isFree && mayCarry
        if !isAllowed { lacksPictures.insert(id) }
        return isAllowed
    }
    /// One track, or nil while it waits for Wi-Fi. Its server can take minutes to begin, and Wi-Fi be gone by then: the
    /// system holds it back, or with a VPN on, which hides that from it, `stopPictures` does.
    private func pictureSubtitles(of id: String, _ fetch: @escaping DownloadStore.SubtitleFetch) async throws -> Data? {
        guard mayFetchPictures(id) else { return nil }
        guard let network else { return try await fetch(false) }
        let isKept = isKeptToWiFi(id)
        let isHeld = isKept && network.look()?.hasVPN == false
        let track = Task { try await fetch(isHeld) }
        pictureTracks[track] = (id, isHeld)
        defer { pictureTracks[track] = nil }
        do {
            return try await withTaskCancellationHandler {
                try await track.value
            } onCancel: {
                track.cancel()
            }
        } catch let error where track.isCancelled || isKept && error as? JellyfinError == .unreachable {
            lacksPictures.insert(id)
            return nil
        }
    }
    /// They are asked for again on Wi-Fi, or once the app is in front.
    private func stopPictures() {
        let hasVPN = network?.look()?.hasVPN != false
        for (track, (id, isHeld)) in pictureTracks where isKeptToWiFi(id) && (hasVPN || !isHeld) { track.cancel() }
    }
    public func toggleKeep(_ enabled: Bool, show: BaseItem, serverID: String, copies: [ItemCopy] = []) async {
        if !enabled {
            await setKeep(0, show: show, serverID: serverID)
        } else {
            let otherIDs = Set(copies.filter { $0.serverID != serverID }.map {
                Download.id(serverID: $0.serverID, itemID: $0.item.id)
            })
            var overrides = showCounts
            for id in otherIDs { overrides[personal(id)] = nil }
            showCounts = overrides
            let rules = ownedRules.filter { !otherIDs.contains($0.id) }
            let id = personal(Download.id(serverID: serverID, itemID: show.id))
            let count = DownloadRules.keepCount(for: id, shows: overrides, fallback: DownloadRules.nextCount(keepCount))
            saveRules(DownloadRules.keeping(rules, show: show, serverID: serverID, count: count))
            await refill()
        }
    }
    /// Older rules only recorded the owner on their episodes.
    private func owner(of rule: DownloadRule) -> String? {
        rule.ownerUserID ?? downloads.first { $0.manifest.ruleID == rule.id }?.manifest.ownerUserID
    }
    private func owns(_ rule: DownloadRule) -> Bool { owner(of: rule) == client(rule.serverID)?.userID }
    private var ownedRules: [DownloadRule] { store.rules().filter { owns($0) } }
    private func personal(_ id: String) -> String {
        guard let server = id.split(separator: "/").first, let user = client(String(server))?.userID else { return id }
        return "\(user)/\(id)"
    }
    private func saveRules(_ rules: [DownloadRule]) {
        let others = store.rules().filter { !owns($0) }
        store.saveRules(others + rules.map { rule in
            var rule = rule; rule.ownerUserID = client(rule.serverID)?.userID; return rule
        })
        rulesRevision += 1
    }
    private func updateRuleCounts() {
        let rules = ownedRules, overrides = showCounts
        var counts: [String: Int] = [:]
        for rule in rules { counts[rule.id] = overrides[personal(rule.id)] }
        saveRules(DownloadRules.counts(rules, shows: counts, default: keepCount))
        Task { await refill() }
    }
    /// A show's own Keep count, set on its page in Downloads; the setting stays the default for the rest.
    private var showCounts: [String: Int] {
        get { prefs.keepShowCounts }
        set { prefs.keepShowCounts = newValue }
    }
    /// What a show keeps from `serverID`: its rule's count, 0 when none.
    public func keepCount(show seriesID: String, serverID: String) -> Int {
        _ = rulesRevision
        let id = Download.id(serverID: serverID, itemID: seriesID)
        guard let rule = ownedRules.first(where: { $0.id == id }) else { return 0 }
        return DownloadRules.keepCount(for: personal(id), shows: showCounts, fallback: rule.count)
    }
    /// Settings › Downloads' Kept Shows: every show with a rule, whether or not it has a download yet.
    public var keptShows: [DownloadRule] {
        _ = rulesRevision
        return ownedRules.filter { $0.count > 0 }
    }
    public func setKeep(_ count: Int, show: BaseItem, serverID: String) async {
        let id = personal(DownloadRule(serverID: serverID, show: show).id)
        if count > 0 { showCounts[id] = count } else { showCounts[id] = nil; declined = declined.filter { !$0.hasPrefix(id + "/") } }
        saveRules(DownloadRules.keeping(ownedRules, show: show, serverID: serverID, count: count))
        await refill()
    }
    /// Whether Download Now helps it. What is here of one for home can't go on over cellular: the tap only took it from
    /// the system, and then it didn't go on by itself at home either.
    public func offersDownloadNow(_ download: Download) -> Bool {
        DownloadRules.offersDownloadNow(download.state)
            && (download.bytes == 0 || download.manifest.convertedBitrate != nil || !isForHome(download))
    }
    /// Download Now: this one may use cellular, past Wi-Fi Only, as the Mac's does past a hotspot.
    public func downloadNow(_ id: String) {
        guard let at = index(id), offersDownloadNow(downloads[at]) else { return }
        downloads[at].manifest.anyNetwork = true
        try? store.save(downloads[at].manifest)
        if tasks[id] != nil { stopTask(id, paused: false) } else { downloads[at].state = .queued; pump() }
        fetchPictures()
        onUserDownloadStart?([id])
    }
    /// Download Next: a title's, or a show's episodes that wait, come after what is coming in now and before all else
    /// that waits at their server.
    public func downloadNext(_ ids: [String]) {
        // One that converts would lose what it has, so it counts as coming in while its server is away too.
        let running = downloads.filter { $0.state.isActive || isLive($0) && DownloadRules.pauseLosesPart([$0]) }
        for manifest in downloads.putNext(Set(ids), after: Set(running.map(\.id))) { try? store.save(manifest) }
        // One that waits for room is weighed again: those after it may hold that.
        for at in downloads.indices where ids.contains(downloads[at].id) && downloads[at].state.isOutOfSpace {
            downloads[at].state = .queued
        }
        pump()
    }
    /// Remove All Downloads, and the shows kept with them: Settings › Downloads.
    public func removeAll() {
        for rule in ownedRules {
            let id = personal(rule.id)
            showCounts[id] = nil; declined = declined.filter { !$0.hasPrefix(id + "/") }
        }
        saveRules([])
        for d in visible { drop(d.id) }
    }
    /// Signed out of a server: its downloads go, and its shows' rules with them; with `userID`, that person's alone.
    /// Not `remove`, which would mark each episode declined and keep it from downloading again once signed back in.
    public func signedOut(serverID: String, userID: String? = nil) {
        func goes(_ server: String, _ owner: String?) -> Bool { server == serverID && (userID == nil || owner == userID) }
        // Not `saveRules`, which writes what it is given as the current person's: everybody's are in here.
        store.saveRules(store.rules().filter { !goes($0.serverID, owner(of: $0)) })
        rulesRevision += 1
        for d in downloads where goes(d.manifest.serverID, d.manifest.ownerUserID) { drop(d.id) }
        // "person/server/show", or "server/show" from before downloads knew whose they are.
        func stays(_ key: String) -> Bool {
            userID.map { !key.hasPrefix("\($0)/\(serverID)/") } ?? !key.split(separator: "/").prefix(2).contains(Substring(serverID))
        }
        showCounts = showCounts.filter { stays($0.key) }
        declined = declined.filter(stays)
        note(refusals.filter { said in
            userID.map { said != Download.id(serverID: serverID, itemID: $0) } ?? !said.hasPrefix("\(serverID)/")
        })
    }
    /// A kept show's episodes the person deleted or stopped, as "rule/episode": refill leaves their places empty rather
    /// than fetch them again. Turning the show's Keep off forgets them.
    private var declined: Set<String> {
        get { prefs.declinedKeepEpisodes }
        set { prefs.declinedKeepEpisodes = newValue }
    }
    /// Watched to the end while the app runs ("person/server/item"), and whether its last report has gone. An answer
    /// asked for before it had still has the episode as unwatched, and Keep Next fetched it again.
    @ObservationIgnored private var watchedHere: [String: Bool] = [:]
    public func refill() async {
        guard !refreshingRules else { return }
        refreshingRules = true
        let revision = rulesRevision
        defer {
            refreshingRules = false
            if rulesRevision != revision { Task { await refill() } }
        }
        for rule in ownedRules where rule.count > 0 {
            // From here on the server's answer has them, or `pendingChanges` while it is away.
            watchedHere = watchedHere.filter { !$0.value }
            // Before the ask and after it: what gets there meanwhile is in neither the answer nor what still waits.
            let waiting = pendingChanges()
            guard owns(rule), !away.contains(rule.serverID), let client = client(rule.serverID), let episodes = try? await client.episodes(seriesID: rule.show.id, files: true),
                self.client(rule.serverID)?.userID == client.userID else { continue }
            let count = keepCount(show: rule.show.id, serverID: rule.serverID)
            guard count > 0 else { continue }
            let declined = declined, key = personal(rule.id)
            var watched = DownloadRules.watched(waiting + pendingChanges(), on: rule.serverID)
            var blocked: Set<Download.ID> = []
            for episode in episodes {
                let id = Download.id(serverID: rule.serverID, itemID: episode.id)
                if watchedHere[personal(id)] != nil { watched.insert(id) }
                if declined.contains("\(key)/\(episode.id)") { blocked.insert(id) }
            }
            // Other accounts' files occupy the same folders, but this rule can only remove its owner's files.
            let held = downloads.filter { $0.manifest.serverID == rule.serverID }.map { d in
                let isOfThisShow = owns(d) && d.manifest.seriesID == rule.show.id
                return (d.id, ruleID: owns(d) ? d.manifest.ruleID : nil, episode: isOfThisShow ? storedItem(d) : nil)
            }
            let plan = DownloadRules.keepPlan(rule, count: count, episodes: episodes, held: held,
                blocked: blocked, watchedPending: watched, removeWatched: removeWatched)
            for id in plan.remove { drop(id) }
            add(items: plan.add, serverID: rule.serverID, ruleID: rule.id)
        }
    }
    /// Where a title stands, into its download's details: `watched` when that is its end. While it plays this is all, and
    /// the lists show it once the player has closed.
    @discardableResult func keepPlace(
        copy: PlayableCopy, user: String?, ticks: Int64, runtime: Int64, credits: Int64?
    ) -> (download: Download, watched: Bool)? {
        let id = Download.id(serverID: copy.serverID, itemID: copy.itemID)
        guard let download = downloads.first(where: { $0.id == id && owns($0, userID: user) }) else { return nil }
        let file = SavedFile(store: store, manifest: download.manifest)
        return file.saveStop(at: ticks, runtime: runtime, credits: credits).map { (download, $0) }
    }
    /// `user`: who pressed Play, no longer the one in use when Switch User closed the player. `report`: the player's
    /// last, which may still be on its way.
    public func playbackClosed(copy: PlayableCopy, user: String?, ticks: Int64, runtime: Int64, credits: Int64?,
        report: Task<Void, Never>? = nil) async {
        let kept = keepPlace(copy: copy, user: user, ticks: ticks, runtime: runtime, credits: credits)
        guard let (download, watched) = kept else {
            refillLater()
            return
        }
        let id = download.id
        let item = store.item(for: download.manifest)
        if watched {
            let mine = user.map { "\($0)/\(id)" } ?? id
            watchedHere[mine] = report == nil
            if let report { Task { await report.value; watchedHere[mine] = true } }
        }
        forgetStored(id)
        if DownloadRules.removesAfterPlaying(finished: watched, removeWatched: removeWatched) {
            drop(id)
            removedWatched = item
        }
        refillLater()
    }
    /// The next Play waits for this call (TouchPlayback closes the last player first): not for the rules' network calls too.
    private func refillLater() { Task { await refill() } }
    public func pause(_ id: String) { stopTask(id, paused: true) }
    public func pause(_ ids: [String], completion: @escaping @MainActor () -> Void) {
        stop(ids, paused: true, completion)
    }
    /// `paused`: nil leaves each as it is.
    private func stop(
        _ ids: [String], paused: Bool? = nil, goesOn: Bool = false, _ completion: @escaping @MainActor () -> Void
    ) {
        let pending = DispatchGroup()
        for id in ids {
            pending.enter()
            let paused = paused ?? index(id).map { downloads[$0].manifest.paused } ?? false
            stopTask(id, paused: paused, goesOn: goesOn) { pending.leave() }
        }
        pending.notify(queue: .main) { completion() }
    }
    public func resume(_ id: String) {
        guard let at = index(id), downloads[at].state != .done else { return }
        let wasStopped = downloads[at].state.isResumable
        // Nothing was asked for it yet, maybe because its server was away.
        if downloads[at].manifest.requestURL == nil { unheard.insert(downloads[at].manifest.serverID) }
        downloads[at].manifest.paused = false
        downloads[at].state = .queued
        try? store.save(downloads[at].manifest)
        pump()
        if wasStopped { onUserDownloadStart?([id]) }
    }
    /// The person's delete or stop: a kept show's episode isn't fetched again by its rule.
    public func remove(_ id: String) {
        if let m = visible.first(where: { $0.id == id })?.manifest, let ruleID = m.ruleID { declined.insert("\(personal(ruleID))/\(m.itemID)") }
        drop(id)
    }
    private func drop(_ id: String) {
        let task = tasks.removeValue(forKey: id)
        task?.cancel()
        guard let at = index(id) else { return }
        let removed = downloads.remove(at: at)
        if task == nil { letGo(savedPart(removed.manifest)) }
        store.remove(removed.manifest)
        rates[id] = nil
        speeds[id] = nil
        estimated[id] = nil
        lacksPictures.remove(id)
        artworkRevisions[id] = nil; storedItems[id] = nil
        if removed.manifest.guarded == true { savePart(nil, removed.manifest) }
        #if os(iOS)
        noticeBatch(of: removed.manifest)
        #endif
        // Asked anew: several deleted together would each be answered with the figure from before the first.
        if removed.bytes > 0 { freeAsked = nil }
        pump()
    }
    private func resumeURL(_ manifest: DownloadManifest) -> URL? { try? store.folder(manifest).appending(path: DownloadStore.resumeFile) }
    /// What a transfer can go on from; nil, and it starts over. The request is in it, with a login proxy's headers: those are
    /// kept in the Keychain and nowhere else, beside the sign-ins, so that what clears those clears it too. It is some 8 KB.
    private func savePart(_ part: Data?, _ manifest: DownloadManifest) {
        if manifest.guarded == true {
            let (service, account) = (CredentialStore.defaultService, Self.partKey(manifest))
            if let part, keychain.add(service: service, account: account, data: part) { return }
            keychain.delete(service: service, account: account)
        } else if let url = resumeURL(manifest) {
            if let part { try? part.write(to: url, options: .atomic) } else { try? FileManager.default.removeItem(at: url) }
        }
    }
    /// What is left of a file that has no task, for one to go on from. One of the app's own that can't be read isn't
    /// one: handed such a thing, URLSession closed the app (measured on a Mac).
    private func savedPart(_ manifest: DownloadManifest) -> Data? {
        let part =
            manifest.guarded == true
            ? try? keychain.read(service: CredentialStore.defaultService, account: Self.partKey(manifest)).get()
            : resumeURL(manifest).flatMap { try? Data(contentsOf: $0) }
        return manifest.byApp != true || part.map(DownloadPart.isReadable) == true ? part : nil
    }
    /// Without a slash, which every account's key has (`AccountStore.headersKey`): a server picks its own ID, and one that
    /// called itself "download" could name its sign-in into another's part.
    private static func partKey(_ manifest: DownloadManifest) -> String {
        "download \(Download.id(manifest).addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")"
    }
    /// Cancelled, a task takes along what the system has of its file. Without one that stays on the disk (measured on
    /// a Mac).
    private func letGo(_ part: Data?) { part.map(sessions.any.downloadTask(withResumeData:))?.cancel() }
    /// Goes on from `part`. Its request was made with the headers of that day, and with others by now its login proxy would
    /// refuse it every time: nil, and it starts over. So does one from a plain http address in the guarded pair, where
    /// that leads nowhere (`makeSessions`).
    private func resumed(
        _ part: Data, of manifest: DownloadManifest, guarded: Bool, in session: URLSession
    ) -> URLSessionDownloadTask? {
        // All of it was here as it was stopped, a moment before its end. Asked for the rest, the server said that there is
        // none (416), and the row that it can't be downloaded.
        let here = DownloadPart.bytes(part)
        if here > 0, here == manifest.total { return nil }
        if !DownloadPart.cutBack(part), manifest.byApp == true { return nil }
        let task = session.downloadTask(withResumeData: part)
        guard let made = task.originalRequest,
            guarded && made.url?.scheme != "https" || !Self.hasTodaysHeaders(made, of: manifest)
        else { return task }
        task.cancel()
        return nil
    }
    /// Whether the request of a transfer, or of a part, has its server's custom headers of today: none edited, added or,
    /// by their number, taken away since it was made.
    private static func hasTodaysHeaders(_ made: URLRequest, of manifest: DownloadManifest) -> Bool {
        let today = made.url.map(ServerAccess.headers) ?? []
        return today.count == manifest.headerCount ?? today.count
            && ServerAccess.prepared(made).allHTTPHeaderFields == made.allHTTPHeaderFields
    }
    /// `goesOn`: only to keep what is here of it (`goOn`), and nobody has to see that.
    private func stopTask(
        _ id: String, paused: Bool, preserveResume: Bool = true, goesOn: Bool = false,
        completion: @escaping @MainActor () -> Void = {}
    ) {
        guard let at = index(id), downloads[at].state != .done else { completion(); return }
        downloads[at].manifest.paused = paused; downloads[at].manifest.receivedBytes = downloads[at].bytes
        try? store.save(downloads[at].manifest)
        if !goesOn { downloads[at].state = paused ? .paused : .queued; rates[id] = nil }
        guard let task = tasks[id] else { completion(); return }
        let identity = ObjectIdentifier(task)
        if stopping[identity] != nil {
            // A second cancel can return without the resume data the first one is still collecting.
            stopping[identity]?.append(completion)
            return
        }
        stopping[identity] = [completion]
        let ended: @Sendable (Data?) -> Void = { [weak self, round] data in
            Task { @MainActor in
                let completions = self?.stopping.removeValue(forKey: identity) ?? [completion]
                defer { completions.forEach { $0() } }
                guard let self, self.tasks[id] === task else {
                    // Deleted meanwhile. One that is still here can have this part already, and go on from it.
                    if self?.index(id) == nil { self?.letGo(data) }
                    return
                }
                if preserveResume, let at = self.index(id), let data {
                    self.savePart(data, self.downloads[at].manifest)
                }
                if goesOn {
                    // Not once it was stopped for something else too, or the network is another.
                    if completions.count == 1, round == self.round, self.goOn(id, from: data) { return }
                    if let at = self.index(id), self.downloads[at].state.isActive { self.downloads[at].state = .queued }
                    self.rates[id] = nil
                }
                self.tasks[id] = nil; self.pump()
            }
        }
        // What starts over has no use for its part, and the system may clear that.
        if preserveResume { DownloadPart.cut(task, then: ended) } else { task.cancel(byProducingResumeData: ended) }
    }
    private func restartForNetworkPolicy() {
        for id in tasks.keys
        where !usesAnyNetwork(id) && (wifiTasks.contains(id) || carried.contains(id)) != wifiOnly {
            guard let at = index(id), !downloads[at].manifest.paused else { continue }
            stopTask(id, paused: false)
        }
        // One that waits for the app to carry it has no task.
        if waitsHere { pump() }
        // Nor has a picture subtitle: begun with Wi-Fi Only off, it went on over cellular when that was switched on.
        for (track, (id, _)) in pictureTracks where !mayFetchPictures(id) { track.cancel() }
        fetchPictures()
    }
    /// The picture subtitles that waited for Wi-Fi, as far as they may come now.
    private func fetchPictures() {
        // Asked first: a pass that may bring none of them still asks every server about all that is here.
        let waiting = lacksPictures
        if waiting.contains(where: mayFetchPictures) { Task { await update(servers: servers) } }
    }
    /// Background URLSession waits quietly and doesn't call taskIsWaitingForConnectivity.
    public func setDownloadWiFiAvailable(_ available: Bool) {
        guard wifiPathAvailable != available else { return }
        wifiPathAvailable = available
        for at in downloads.indices where wifiTasks.contains(downloads[at].id) && tasks[downloads[at].id] != nil {
            switch downloads[at].state {
            case let state where state.isActive && !available: downloads[at].state = .waiting(.wifi)
            case .waiting(.wifi) where available: downloads[at].state = .downloading
            default: break
            }
        }
        // A part whose address is out of reach waited for it, without a task.
        if available { pump() }
    }
    private func transferState(_ id: String) -> DownloadState {
        wifiTasks.contains(id) && !wifiPathAvailable ? .waiting(.wifi) : .downloading
    }
    private func isKeptToWiFi(_ id: String) -> Bool { wifiOnly && !usesAnyNetwork(id) }
    /// Download Now's, until all of it is here (`endDownloadNow`).
    private func usesAnyNetwork(_ id: String) -> Bool {
        index(id).map { downloads[$0].manifest.anyNetwork == true } ?? false
    }
    /// What is renewed later keeps to Wi-Fi Only again. The caller saves.
    private func endDownloadNow(_ at: Int) {
        guard downloads[at].state == .done, downloads[at].manifest.detailsAt != nil else { return }
        downloads[at].manifest.anyNetwork = nil
    }

    // MARK: What the app carries itself

    /// Whether the app carries this one, from `address`: what Wi-Fi Only holds back and a VPN would carry, as the
    /// system would go by the network the VPN was made on. nil while it can't start: that isn't known yet, or another
    /// comes first, or there is no Wi-Fi under the VPN: `now`, looked at as it starts and not as last reported.
    private func isCarriedHere(_ at: Int, from address: URL, on now: @autoclosure () -> NetworkUnderneath?) -> Bool? {
        let d = downloads[at]
        guard network != nil, isKeptToWiFi(d.id) else { return false }
        let isBehind = isBehindVPN(address, for: d.id)
        // Never the app and the system at one server: the numbers of their tasks say nothing of who comes first.
        if isBehind == false { return ownTasks.keys.contains { $0.hasPrefix("\(d.manifest.serverID)/") } ? nil : false }
        waitsHere = true
        // One at a time, with the app left too, and none passes one whose server is asked before it goes on.
        guard isBehind == true, mayCarry, asking[d.manifest.serverID] == nil,
            !downloads.contains(where: { isAhead($0, of: d) })
        else { return nil }
        guard let now = now() else {
            retryLater()
            return nil
        }
        guard now.isFree else {
            // Only the first of its server's says so, as with the system: Download Now is for that one, not a season.
            let isSaid = downloads[..<at].contains {
                $0.manifest.serverID == d.manifest.serverID && $0.state == .waiting(.wifi) && owns($0)
            }
            downloads[at].state = isSaid ? .queued : .waiting(.wifi)
            return nil
        }
        return true
    }
    /// nil until it is known, which `id` waits for.
    private func isBehindVPN(_ address: URL, for id: String) -> Bool? {
        guard let network, let key = RedirectPolicy.origin(address), let host = address.host()?.lowercased()
        else { return false }
        if let known = behindVPN[key] { return known }
        guard let now = network.look() else {
            retryLater()
            return nil
        }
        let remembered = prefs.hostsBehindVPN[host]
        if let known = VPNRule.carries(address, hasVPN: now.hasVPN, remembered: remembered) {
            behindVPN[key] = known
            return known
        }
        // As the app is left the system gets what the VPN didn't carry the last time, before the answer: what it is given
        // from the background it puts off. With a yes it is taken back.
        let meanwhile: Bool? = !inFront && remembered == false && now.isFree ? false : nil
        guard findingOut[key] == nil else { return meanwhile }
        findingOut[key] = id
        Task { [weak self, round] in
            let answer = await network.answers(address, remembered != false)
            guard let self, round == self.round else { return }
            findingOut[key] = nil
            behindVPN[key] = VPNRule.carries(address, answer: answer, on: now, remembered: remembered)
            if let answer { prefs.hostsBehindVPN[host] = answer }
            sortOut()
        }
        return meanwhile
    }
    /// Takes back what the system has and a VPN would carry, as a build before this one handed it over, or as the VPN
    /// was off then; and the other way round. By each one's own address: it can be another person's, with nobody signed
    /// in yet. Then what waits here is tried.
    private func sortOut() {
        for (id, task) in tasks where wifiTasks.contains(id) || carried.contains(id) {
            guard task.state != .completed, stopping[ObjectIdentifier(task)] == nil,
                let address = task.originalRequest?.url, let isBehind = isBehindVPN(address, for: id),
                isBehind != carried.contains(id)
            else { continue }
            stopTask(id, paused: false)
        }
        if waitsHere { pump() }
    }
    /// In front again, or kept running by the Live Activity: the network may be another by now.
    public func carryOn() {
        guard network != nil else { return }
        mayCarry = true
        askAnew()
        sortOut()
    }
    private func askAnew() { (behindVPN, findingOut, round) = ([:], [:], round + 1) }
    private var ownTasks: [String: URLSessionDownloadTask] {
        carried.reduce(into: [:]) { own, id in own[id] = tasks[id] }
    }
    /// Whether the app has something to carry, or asks before it does.
    public var isCarrying: Bool { !ownTasks.isEmpty || !findingOut.isEmpty || waitsHere && !asking.isEmpty }
    /// Before the app is suspended or closed. A transfer of its own would run on as the app wakes, over whatever
    /// network there is, before Kinofin has looked. What is here of each is kept, and none starts before `carryOn`.
    public func putDown(_ completion: @escaping @MainActor () -> Void = {}) {
        mayCarry = false
        stopPictures()
        guard !ownTasks.isEmpty else { return completion() }
        stop(Array(ownTasks.keys), completion)
    }
    /// The app's own time is over and the Live Activity still runs. iOS is said to suspend an app under one now and
    /// then, and tells it nothing as it is swiped away then: what is here by now is kept, and goes on. Not what would
    /// start over. `one`: that one alone.
    public func keepParts(of one: String? = nil, _ completion: @escaping @MainActor () -> Void = {}) {
        let own = ownTasks
        let kept = downloads.filter { d in
            one ?? d.id == d.id && own[d.id].map(DownloadPart.isLeft) == true && !DownloadRules.pauseLosesPart([d])
        }
        stop(kept.map(\.id), goesOn: true, completion)
    }
    /// By what its transfer has by now, not by what was last reported. Cut as its end came in, a film had no rest to ask
    /// for, or was in its place already, and all of it was loaded once more.
    private func isNearlyHere(_ id: String) -> Bool {
        guard let task = tasks[id], task.countOfBytesExpectedToReceive > 0 else { return false }
        return task.countOfBytesExpectedToReceive - task.countOfBytesReceived < keptEvery / 10
    }
    /// The app's own transfer again, from what was just kept of it. Not by way of the queue, where its row said Queued
    /// and had no time left for ten seconds, and where another person's would stay. False where something changed in that
    /// moment: then the queue has it.
    private func goOn(_ id: String, from part: Data?) -> Bool {
        guard let part, let at = index(id), network?.look()?.isFree == true,
            let task = resumed(
                part, of: downloads[at].manifest, guarded: downloads[at].manifest.guarded == true, in: madeOwn())
        else { return false }
        task.taskDescription = PhoneDownloadIdentity.description(downloads[at].manifest)
        tasks[id] = task
        task.resume()
        return true
    }
    /// The system reports a network. `wifi`: what it says of Wi-Fi, which counts with no VPN on.
    public func networkChanged(wifi: Bool) {
        let now = network?.look()
        let isFree = now?.isFree == true
        let isAnother = now != underneath
        underneath = now
        // What was found on the last one counts for nothing that starts below.
        if isAnother { askAnew() }
        if isFree {
            blink?.cancel()
            blink = nil
            for task in ownTasks.values { task.resume() }
        } else {
            // At once, whatever their rows say. Back in a moment, neither the rows nor the Live Activity have noticed.
            for task in ownTasks.values where task.state == .running { task.suspend() }
            stopPictures()
            if let network, blink == nil, !ownTasks.isEmpty {
                blink = Task { [weak self] in
                    do { try await Task.sleep(for: network.grace) } catch { return }
                    guard let self else { return }
                    blink = nil
                    stop(Array(ownTasks.keys)) {}
                }
            }
        }
        setDownloadWiFiAvailable(now?.hasVPN == true ? isFree : wifi)
        guard isAnother else { return }
        sortOut()
        if isFree { fetchPictures() }
    }

    func transferSession(for id: String, guarded: Bool = false) -> URLSession {
        let sessions: Sessions = guarded ? madeGuarded() : sessions
        return isKeptToWiFi(id) ? sessions.wifi : sessions.any
    }
    /// A fresh request in place of the task and its resume data.
    private func reissue(_ id: String) {
        guard let at = index(id) else { return }
        savePart(nil, downloads[at].manifest)
        stopTask(id, paused: false, preserveResume: false)
    }
    static var device: String {
        #if os(iOS)
        DeviceIdiom.current.name
        #else
        DeviceIdiom.phone.name
        #endif
    }
    private func index(_ id: String) -> Int? { downloads.firstIndex { $0.id == id } }
    private func server(_ id: String) -> SignedInServer? { servers.first { $0.id == id } }
    private func client(_ id: String) -> JellyfinClient? { server(id)?.client }
    /// `asked`: only this server's, now that it is known who is at the addresses in `heard`.
    private func pump(_ asked: String? = nil, heard: [URL: Answer] = [:]) {
        guard !restoring else { return }
        /// Servers whose next download has just found that they are away.
        var silent: Set<String> = []
        lazy var now = network?.look()
        for at in downloads.indices where asked == nil || downloads[at].manifest.serverID == asked {
            let d = downloads[at]
            // Another person's keeps its place until they use Kinofin again, whether or not anyone is on its server.
            guard owns(d), d.state.isPausable, tasks[d.id] == nil else { continue }
            // Signed out of its server: it says so rather than waiting in the queue for ever. One still in the list without
            // a sign-in is away, or still being asked at launch.
            if !servers.isEmpty, d.state == .queued, client(d.manifest.serverID)?.token == nil {
                downloads[at].state = client(d.manifest.serverID) == nil ? .stopped(.signIn) : .waiting(.unreachable); continue
            }
            guard let server = server(d.manifest.serverID), server.client.token != nil else { continue }
            let used = server.client.baseURL
            // Refused by its login proxy: only the person can put that right, and nothing is sent before they have.
            if ServerAccess.refusesHeaders(at: used) { downloads[at].state = .waiting(.unreachable); retryLater(); continue }
            func wait() -> DownloadWait? {
                let reserved = Download.reservedBytes(downloads.lazy.filter { self.tasks[$0.id] != nil })
                return room(reserved: reserved).wait(for: d.remainingBytes)
            }
            // Handed over together, a server that speaks HTTP/2 sends them side by side. It would convert them side by
            // side too, so over https those still go one at a time.
            let alone = d.manifest.convertedBitrate != nil && used.scheme != "http"
            if inFront || alone {
                if asking[server.id] != nil { continue }
                // Nor is a part handed to the system meanwhile: once the server is back it would go first.
                if inFront, silent.contains(server.id) {
                    if d.state == .queued { downloads[at].state = .waiting(.unreachable) }
                    continue
                }
                if downloads.contains(where: { isAhead($0, of: d) }) {
                    // Handed over with the others, it failed or didn't fit. Its server answers again, or there is room
                    // or Wi-Fi by now: it waits its turn.
                    if d.state == .waiting(.unreachable) || d.state == .waiting(.wifi) && wifiPathAvailable
                        || d.state.isOutOfSpace && wait() == nil { downloads[at].state = .queued }
                    continue
                }
            }
            // A download can leave its space wait as soon as it fits beside the transfers already started. Another app can
            // make the room, and what a deleted part held comes back a moment later.
            if let wait = wait() {
                downloads[at].state = .waiting(wait)
                // Only a deletion or the setting makes room under the limit, and each asks again itself.
                if wait != .limit { retryLater() }
                continue
            }
            // What is here goes on where it came from.
            let part = savedPart(d.manifest)
            let own = part == nil ? used : address(of: d, at: server) ?? used
            guard var byApp = isCarriedHere(at, from: own, on: now) else { continue }
            // The system waits for a server that is away. The app's own transfer fails, and at every try its row said
            // Downloading, with a Live Activity: in front it starts only once its server has answered. With the app
            // left it just tries: one lost question would end the activity, and with that all that is still to come.
            let mustAnswer = byApp && inFront
            guard let goesOn = part == nil ? false : goesOn(at, server, heard, mustAnswer: mustAnswer) else { continue }
            // One that began in the guarded pair ends there: those sessions take what the system trusts as well.
            func isGuarded(_ address: URL) -> Bool {
                ServerAccess.isGuarded(address) || d.manifest.guarded == true && address.scheme == "https"
            }
            // Nothing new goes to one that has yet to say who it is. A guarded server is asked after every failure too:
            // its proxy may be what refused.
            let isNew = unheard.contains(server.id) || mustAnswer
            if part == nil, heard[used] == nil, !isSending(used, of: server),
                isNew || isGuarded(used) && d.state == .waiting(.unreachable) {
                ask(d.id, at: used, of: server, heard); continue
            }
            if part == nil, heard[used] == .other || isNew && heard[used] == .nobody {
                // What has just answered in its server's place isn't asked for a file either, with the sign-in.
                silent.insert(server.id)
                downloads[at].state = .waiting(.unreachable); retryLater(); continue
            }
            func session(_ address: URL) -> URLSession {
                byApp ? madeOwn() : transferSession(for: d.id, guarded: isGuarded(address))
            }
            let again =
                goesOn ? part.flatMap { resumed($0, of: d.manifest, guarded: isGuarded(own), in: session(own)) } : nil
            if again == nil, own != used {
                guard let there = isCarriedHere(at, from: used, on: now) else { continue }
                byApp = there
            }
            do {
                if isKeptToWiFi(d.id), !byApp { wifiTasks.insert(d.id) } else { wifiTasks.remove(d.id) }
                if byApp { carried.insert(d.id) } else { carried.remove(d.id) }
                downloads[at].manifest.byApp = byApp ? true : nil
                let task: URLSessionDownloadTask
                if let again {
                    task = again
                    if isGuarded(own) {
                        // The system has it now, from the file too, as once its server's certificate is trusted. The
                        // app's own ends with the app, and goes on from the same part then.
                        savePart(nil, d.manifest)
                        downloads[at].manifest.guarded = true
                        if byApp { savePart(part, downloads[at].manifest) }
                    }
                    if downloads[at].manifest != d.manifest { try? store.save(downloads[at].manifest) }
                } else {
                    // Only the session restricts the network. A later Download Now can reuse these bytes.
                    let request = try Self.request(d.manifest, client: server.client)
                    letGo(part)
                    savePart(nil, d.manifest)
                    task = session(used).downloadTask(with: ServerAccess.prepared(request))
                    downloads[at].manifest.guarded = isGuarded(used) ? true : nil
                    downloads[at].manifest.headerCount = ServerAccess.headers(at: used).count
                    downloads[at].manifest.requestURL = request.url
                    keep(nil, at)
                }
                task.taskDescription = PhoneDownloadIdentity.description(d.manifest)
                tasks[d.id] = task
                downloads[at].state = .queued
                if downloads[at].manifest.requestURL == nil {
                    // Now its task has said where it is from. Not from here: a part again, and asked about there.
                    downloads[at].manifest.requestURL = task.originalRequest?.url
                    if address(of: downloads[at], at: server) != used { stopTask(d.id, paused: false); continue }
                }
                task.resume()
                if network != nil { log.starts(downloads[at], byApp: byApp, wifiOnly: isKeptToWiFi(d.id), on: now) }
            } catch { downloads[at].state = .stopped(.signIn) }
        }
        for server in servers where inFront && (asked == nil || server.id == asked) { putRight(server, heard) }
        showRunning()
        let own = ownTasks
        let tapped = downloads.filter { own[$0.id] != nil && $0.manifest.ruleID == nil }
        if inFront, !tapped.isEmpty { onCarry?(Set(tapped.map(\.id))) }
    }
    /// The system runs a server's downloads in the order it got them. What comes after another by now, and hasn't begun, is
    /// taken back, to be handed over behind it: in front, and only from a server that is there. With that away nobody could
    /// hand it over again, and nothing came in at home before Kinofin was opened.
    private func putRight(_ server: SignedInServer, _ heard: [URL: Answer]) {
        let late = late(at: server.id), used = server.client.baseURL
        guard let first = late.first, server.client.token != nil, !ServerAccess.refusesHeaders(at: used) else { return }
        if heard[used] == .itself || isSending(used, of: server) && !unheard.contains(server.id) {
            for id in late { stopTask(id, paused: false) }
        } else if heard[used] == nil {
            ask(first, at: used, of: server, heard)
        }
    }
    /// Those the system has before one that comes first by now, and all after them. One that converts would lose what it
    /// has, and goes on.
    private func late(at server: String) -> [String] {
        var late: [String] = [], last = [true: 0, false: 0]
        for d in downloads where d.manifest.serverID == server && d.state.isInLine && owns(d) && !isForHome(d)
            && !DownloadRules.pauseLosesPart([d]) {
            let line = isKeptToWiFi(d.id)
            if isLive(d), made(d) > last[line]! {
                last[line] = made(d)
            } else if isLive(d) || d.state == .queued && tasks[d.id]?.state != .completed {
                // It is handed over anew, behind all that the system has now.
                if isLive(d) { late.append(d.id) }
                last[line] = .max
            }
        }
        return late
    }
    /// Whether `other` keeps `d` waiting at their server. Download Now passes those that wait for Wi-Fi, and anything
    /// passes one that the system has for home.
    private func isAhead(_ other: Download, of d: Download) -> Bool {
        other.manifest.serverID == d.manifest.serverID && tasks[other.id] != nil
            && !(usesAnyNetwork(d.id) && wifiTasks.contains(other.id)) && !isForHome(other)
    }
    /// Whether its task runs or is in line, neither ended nor being stopped.
    private func isLive(_ download: Download) -> Bool {
        tasks[download.id].map { $0.state != .completed && stopping[ObjectIdentifier($0)] == nil } == true
    }
    /// Each session numbers its tasks as they are made.
    private func made(_ download: Download) -> Int { tasks[download.id]?.taskIdentifier ?? .max }
    /// Whether another download is coming in from there, for long enough to have a speed: nobody has to ask. As the app
    /// is left, the answer could come too late, with the app in the background.
    private func isSending(_ address: URL, of server: SignedInServer) -> Bool {
        downloads.contains {
            $0.manifest.serverID == server.id && rates[$0.id] != nil && speeds[$0.id]?.isMoving(at: .now) == true
                && self.address(of: $0, at: server) == address
        }
    }
    /// Each session runs a server's tasks in the order they were made, and goes on to the next by itself: the first is the
    /// one coming in, the others stay queued.
    private func showRunning() {
        let live = downloads.indices.filter { isLive(downloads[$0]) }
        let lines = Dictionary(grouping: live) { [downloads[$0].manifest.serverID, wifiTasks.contains(downloads[$0].id) ? "wifi" : "any"] }
        for line in lines.values where line.allSatisfy({ downloads[$0].state == .queued }) {
            if let first = line.min(by: { made(downloads[$0]) < made(downloads[$1]) }) { began(first) }
        }
    }
    private func began(_ at: Int) {
        let d = downloads[at]
        downloads[at].state = transferState(d.id)
        speeds[d.id] = DownloadSpeed(at: .now, bytes: d.bytes); estimated[d.id] = nil
        if rates[d.id] != nil { rates[d.id] = nil }
        watchForStalls()
    }
    private func watchForStalls() {
        guard watch == nil, inFront, !tasks.isEmpty else { return }
        watch = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            await self?.checkStalled()
            self?.watch = nil
            self?.watchForStalls()
        }
    }
    /// The system says nothing when a transfer's server goes, and asks for it again only after minutes. One that brings
    /// nothing says its server is away once it is, and is started again, from what it has, as soon as the server answers.
    func checkStalled(at now: Date = .now) async {
        // Suspended in the middle of its five seconds, the check goes on as the app wakes, before it is in front or without
        // ever being: whatever ran well meanwhile was cut, and given to the system again from the background.
        guard inFront else { return }
        for d in downloads where d.state == .downloading || d.state == .waiting(.unreachable) {
            guard let task = tasks[d.id], isLive(d), speeds[d.id]?.isMoving(at: now) != true,
                let server = server(d.manifest.serverID) else { continue }
            let own = address(of: d, at: server), used = server.client.baseURL
            let isThere = await Self.who(at: own, of: server) == .itself
            var answers = isThere
            if !isThere, own != used { answers = await Self.who(at: used, of: server) == .itself }
            guard let at = index(d.id), tasks[d.id] === task, isLive(d), downloads[at].state == d.state, downloads[at].bytes == d.bytes else { continue }
            if !answers {
                if rates[d.id] != nil { rates[d.id] = nil }
                if d.state == .downloading { downloads[at].state = .waiting(.unreachable) }
                noteBytes(at)
                log.ended(downloads[at], task, fromPart: isFromPart(at))
            } else if d.manifest.convertedBitrate == nil || (isThere ? d.state != .downloading : wifiPathAvailable) {
                // A converted file would lose what it has, and its server may only be slow at making it.
                // And nobody could start somebody else's again. Nor does it stand still when the app is only just back:
                // what the system brought meanwhile is told now.
                guard inFront, owns(d), d.state != .downloading || now >= returned + DownloadSpeed.window
                else { continue }
                stopTask(d.id, paused: false)
                // Nor does one that comes after it begin meanwhile.
                for id in late(at: server.id) { stopTask(id, paused: false) }
            }
        }
    }
    /// Who is at one of a server's addresses.
    private enum Answer { case itself, other, nobody }
    private static func who(at address: URL?, of server: SignedInServer, again: Bool = true) async -> Answer {
        guard let address else { return .nobody }
        do { return try await server.client.at(address).publicInfo().id == server.id ? .itself : .other } catch {
            // One question that is lost, or comes as the server restarts behind its proxy, doesn't cost what is here of
            // a large file (`SignedInAccounts.findAddress`).
            guard again, address != server.client.baseURL else {
                return error as? JellyfinError == .unreachable ? .nobody : .other
            }
            try? await Task.sleep(for: .seconds(1))
            return await who(at: address, of: server, again: false)
        }
    }
    /// Which of its server's addresses its file was asked for at; nil once the person has taken that one away. Not
    /// noted yet, its task will say.
    private func address(of download: Download, at server: SignedInServer) -> URL? {
        guard let asked = download.manifest.requestURL else { return server.client.baseURL }
        return server.addresses.first {
            guard let now = try? Self.request(download.manifest, client: server.client.at($0)).url else { return false }
            return RedirectPolicy.allows(from: asked, to: now) && asked.path == now.path
        }
    }
    /// From another address than the one its server is at now, and no Wi-Fi: it goes on once it is home (`goesOn`).
    private func isForHome(_ download: Download) -> Bool {
        guard !wifiPathAvailable, let server = server(download.manifest.serverID) else { return false }
        return address(of: download, at: server) != server.client.baseURL
    }
    /// Whether what is here of a file goes on (true) or all of it is fetched again (false); nil while it waits, or
    /// somebody is asked first. The part repeats the request it came from, sign-in included, wherever its server is by
    /// now, and the system puts whatever answers where the part was: a proxy's page while the server restarts, a Wi-Fi
    /// sign-in page, another machine on this network. So it goes on only at an address that is still its server's, once
    /// that has said who it is. The file is fetched again only where its server has answered, and over Wi-Fi: nobody
    /// was told that all of it would come over cellular.
    private func goesOn(_ at: Int, _ server: SignedInServer, _ heard: [URL: Answer], mustAnswer: Bool) -> Bool? {
        let d = downloads[at], used = server.client.baseURL
        func answer(_ address: URL) -> Answer? { isSending(address, of: server) ? .itself : heard[address] }
        var own = address(of: d, at: server)
        // Left away from home: the system gets it as it is and goes on at home without Kinofin, as with one begun there
        // (`inFront`). In front it waits without a task, so that at home its address is asked first.
        if !inFront, own != nil, isForHome(d) { return true }
        // The sign-in goes over plain http only while no https address answers (`ServerAddressSelection`).
        if used.scheme == "https", own?.scheme == "http" { own = nil }
        if let own {
            guard let said = answer(own) else { ask(d.id, at: own, of: server, heard); return nil }
            // No answer at the address in use does no harm: the system keeps the part and waits, with the app or
            // without it (measured).
            if said == .itself || said == .nobody && own == used && !mustAnswer { return true }
        }
        if own != used {
            guard wifiPathAvailable else { downloads[at].state = .waiting(.wifi); return nil }
            guard let said = answer(used) else { ask(d.id, at: used, of: server, heard); return nil }
            if said == .itself { return false }
        }
        downloads[at].state = .waiting(.unreachable)
        retryLater()
        return nil
    }
    private func ask(_ id: String, at address: URL, of server: SignedInServer, _ heard: [URL: Answer]) {
        guard asking[server.id] == nil else { return }
        asking[server.id] = id
        Task { [weak self] in
            let said = await Self.who(at: address, of: server)
            guard let self else { return }
            var heard = heard
            // Asked as the one in use, so only once, and another is by now: asked twice more before it costs the part.
            let inUse = self.server(server.id)?.client.baseURL
            if said == .itself || inUse == server.client.baseURL { heard[address] = said }
            let isBack = said == .itself && inUse == address && unheard.contains(server.id)
            if isBack { await renew(on: server) }
            asking[server.id] = nil
            // What lies beside the downloads added meanwhile comes too.
            if isBack, unheard.remove(server.id) != nil { Task { await update(servers: servers) } }
            pump(server.id, heard: heard)
        }
    }
    /// Copies to be converted, by what their server says of the files now: what this device knew of them can be old.
    private func renew(on server: SignedInServer) async {
        let waiting = downloads.filter {
            $0.manifest.serverID == server.id && $0.manifest.requestURL == nil && $0.state != .done && owns($0)
        }
        for manifest in await DownloadRules.renewed(waiting.map(\.manifest), client: server.client, prefs: prefs) {
            guard let at = index(Download.id(manifest)), downloads[at].manifest.addedAt == manifest.addedAt else { continue }
            (downloads[at].manifest.audioIndex, downloads[at].manifest.total) = (manifest.audioIndex, manifest.total)
            try? store.save(downloads[at].manifest)
        }
    }
    /// A refusal that passes (`JellyfinClient.stands`) is waited for.
    private func askWhetherItStands(
        _ failure: DownloadFailure, _ id: String, _ client: JellyfinClient, _ ended: URLSessionTask?, fromPart: Bool
    ) {
        guard let server = index(id).map({ downloads[$0].manifest.serverID }) else { return }
        asking[server] = id
        Task { [weak self] in
            let stands = await client.stands(failure == .gone ? 404 : failure == .forbidden ? 403 : 401, server: server)
            guard let self else { return }
            asking[server] = nil
            // Paused, removed or started again meanwhile.
            guard let at = index(id), tasks[id] == nil, downloads[at].state.isPausable else { pump(); return }
            downloads[at].state = stands ? .stopped(failure) : .waiting(.unreachable)
            log.ended(downloads[at], ended, fromPart: fromPart)
            guard stands else { retryLater(); return }
            #if os(iOS)
            noticeBatch(of: downloads[at].manifest)
            #endif
            pump()
        }
    }
    public static func request(_ manifest: DownloadManifest, client: JellyfinClient) throws -> URLRequest {
        var request: URLRequest
        if let bitrate = manifest.convertedBitrate {
            request = try client.convertedDownloadRequest(
                itemID: manifest.itemID, sourceID: manifest.sourceID, bitrate: bitrate, audioIndex: manifest.audioIndex)
        } else { request = try client.downloadRequest(sourceID: manifest.sourceID) }
        request.allowsCellularAccess = true
        request.allowsExpensiveNetworkAccess = true; request.allowsConstrainedNetworkAccess = true
        return request
    }
    private func receive(_ event: PhoneDownloadEvent) {
        switch event {
        case .leftovers(let launch):
            let unfinished = downloads.filter { $0.state != .done }.map { ($0.manifest, savedPart($0.manifest)) }
            DownloadPart.removeLeftovers(of: unfinished, before: launch)
        case .backgroundFinished(let id): finishedBackgroundEvents.insert(id); finishEvents()
        case .progress(let id, let task, let bytes, let total):
            guard tasks[id].map(ObjectIdentifier.init) == task, stopping[task] == nil,
                let at = index(id), !downloads[at].manifest.paused else { return }
            // Handed over together, these came side by side. In front it is one at a time: the one handed over last keeps
            // what it has and queues again. Not one that would lose it, nor another person's, nor while its server isn't
            // known, as when the system launches the app in the background: nothing could start it again.
            let new = downloads[at]
            if inFront, owns(new), client(new.manifest.serverID)?.token != nil, !DownloadRules.pauseLosesPart([new]),
                downloads.contains(where: { $0.state == .downloading && isAhead($0, of: new) && made($0) < made(new) }) {
                downloads[at].bytes = bytes
                stopTask(id, paused: false)
                return
            }
            if downloads[at].state == .queued { began(at) }
            // An observed write redraws its readers even when equal: change only what changed.
            var download = downloads[at]
            download.bytes = bytes
            download.state = transferState(id)
            if total > 0 { download.manifest.total = total }
            let isBack = downloads[at].state.isWaiting && download.state == .downloading
            if download != downloads[at] { downloads[at] = download }
            log.moves(download)
            // A crash, or iOS closing the app under its Live Activity, says nothing first: no more than this of a large
            // film is lost then.
            let isNew = bytes - (download.manifest.receivedBytes ?? 0)
            if carried.contains(id), isNew >= max(keptEvery, Int64((rates[id] ?? 0) * 300)), !isNearlyHere(id) {
                keepParts(of: id)
            }
            let now = Date.now
            speeds[id]?.add(bytes, at: now)
            if DownloadBeat.due(since: estimated[id], now: now, every: DownloadBeat.estimate), let rate = speeds[id]?.rate {
                estimated[id] = now
                if rates[id] != rate { rates[id] = rate }
            }
            // What was put next while its server was away can be handed over in its turn now.
            if isBack { pump(download.manifest.serverID) }
        case .waiting(let id, let task):
            // A late callback from a task already replaced (Download Now, a pause) says nothing of the new one.
            guard tasks[id].map(ObjectIdentifier.init) == task, stopping[task] == nil,
                let at = index(id), !downloads[at].manifest.paused else { return }
            // Made under Wi-Fi Only, which is off now: a fresh request may use cellular.
            if !wifiTasks.contains(id), tasks[id]?.originalRequest?.allowsCellularAccess == false { reissue(id); return }
            downloads[at].state = .waiting(isKeptToWiFi(id) ? .wifi : .unreachable)
        case .complete(let id, let task, let result):
            guard let at = index(id), tasks[id].map({ ObjectIdentifier($0) == task }) ?? true else { return }
            let ended = tasks.removeValue(forKey: id); rates[id] = nil
            switch result {
            case .success(let bytes):
                if owns(downloads[at]), downloads[at].state != .done, downloads[at].manifest.ruleID == nil {
                    manualCompletion = Completion(downloadID: id, eventID: UUID())
                }
                downloads[at].bytes = bytes; downloads[at].manifest.total = bytes
                downloads[at].state = .done
                endDownloadNow(at)
                try? store.save(downloads[at].manifest)
                // The app kept it while it went on from it (`pump`).
                if downloads[at].manifest.byApp == true, downloads[at].manifest.guarded == true {
                    savePart(nil, downloads[at].manifest)
                }
                #if os(iOS)
                postNotice(for: downloads[at])
                #endif
                pump()
            // Only one download per server runs, so the next one starts now rather than at the next tap.
            case .failure(let failure):
                let fromPart = isFromPart(at)
                // The answer is where the part was.
                keep(nil, at)
                // Refused for the sign-in it was made with, or for headers changed since, which resume data and a
                // queued task keep: once more with today's. The same ones refused again stop it.
                let signIn = "Authorization", made = ended?.originalRequest
                if !downloads[at].manifest.paused, let client = client(downloads[at].manifest.serverID),
                    let today = try? Self.request(downloads[at].manifest, client: client).value(forHTTPHeaderField: signIn),
                    failure == .signIn && made?.value(forHTTPHeaderField: signIn) != today
                        || made.map({ Self.hasTodaysHeaders($0, of: downloads[at].manifest) }) == false {
                    downloads[at].state = .queued
                } else if let client = client(downloads[at].manifest.serverID),
                    failure == .gone || failure == .forbidden || !ServerAccess.headers(at: client.baseURL).isEmpty {
                    askWhetherItStands(failure, id, client, ended, fromPart: fromPart)
                    return
                } else if downloads[at].manifest.guarded == true, servers.isEmpty {
                    // The system started the app for this, and nobody is signed in yet: whose no it is can't be asked.
                    // Its server is, once it is known.
                    downloads[at].state = .waiting(.unreachable)
                } else {
                    downloads[at].state = .stopped(failure)
                    #if os(iOS)
                    noticeBatch(of: downloads[at].manifest)
                    #endif
                }
                log.ended(downloads[at], ended, fromPart: fromPart)
                pump()
            }
        case .failed(let id, let task, let resume, let swipedAway):
            // A task from before this launch may not be known here.
            guard let at = index(id) else { return letGo(resume) }
            guard downloads[at].state != .done, tasks[id].map({ ObjectIdentifier($0) == task }) ?? true else { return }
            let ended = tasks.removeValue(forKey: id), fromPart = isFromPart(at)
            rates[id] = nil
            // The app's own went on from the part that is still saved.
            let hasMoved =
                carried.contains(id)
                && DownloadPart.bytes(resume) - DownloadPart.bytes(savedPart(downloads[at].manifest)) > 1_000_000
            keep(resume, at)
            // Ended by the person, not by its server: it can go on at once, or stays paused.
            if swipedAway || downloads[at].manifest.paused {
                downloads[at].state = downloads[at].manifest.paused ? .paused : .queued
                pump()
            } else {
                downloads[at].state = .waiting(.unreachable)
                log.ended(downloads[at], ended, fromPart: fromPart)
                showRunning()
                if hasMoved { goOnSoon(downloads[at].manifest.serverID) } else { retryLater() }
            }
        case .space(let id, let task, let resume, let needed, let free):
            guard let at = index(id) else { return letGo(resume) }
            guard tasks[id].map(ObjectIdentifier.init) == task, !downloads[at].manifest.paused else { return }
            let ended = tasks[id], fromPart = isFromPart(at)
            keep(resume, at)
            tasks[id] = nil; rates[id] = nil
            downloads[at].state = .waiting(.space(needed: needed, free: free))
            log.ended(downloads[at], ended, fromPart: fromPart)
            showRunning()
            retryLater()
        }
    }
    /// Whether its transfer went on from a part, until `keep`.
    private func isFromPart(_ at: Int) -> Bool { (downloads[at].manifest.receivedBytes ?? 0) > 0 }
    /// For the next launch, which said "0 KB" of a download with half its file here until bytes came again. Only written
    /// when it has moved, and not as `receivedBytes`: that says what it went on from.
    private func noteBytes(_ at: Int) {
        let (manifest, bytes) = (downloads[at].manifest, downloads[at].bytes)
        guard isLive(downloads[at]), bytes != manifest.seenBytes ?? manifest.receivedBytes ?? 0 else { return }
        downloads[at].manifest.seenBytes = bytes
        try? store.save(downloads[at].manifest)
    }
    /// What a transfer that ended can go on from; nil, and it starts over.
    private func keep(_ resume: Data?, _ at: Int) {
        savePart(resume, downloads[at].manifest)
        if resume == nil { downloads[at].bytes = 0 }
        (downloads[at].manifest.receivedBytes, downloads[at].manifest.seenBytes) = (downloads[at].bytes, nil)
        try? store.save(downloads[at].manifest)
    }
    #if os(iOS)
    /// A season's notice once its last episode stops or goes: the rest of it may be here already.
    private func noticeBatch(of manifest: DownloadManifest) {
        guard let batch = manifest.notificationBatch,
            let done = downloads.first(where: { $0.manifest.notificationBatch == batch && $0.state == .done }) else { return }
        postNotice(for: done)
    }
    private func postNotice(for download: Download) {
        guard owns(download), let item = store.item(for: download.manifest),
            let notice = DownloadNotice.finished(download, item: item, in: downloads,
                inBackground: UIApplication.shared.applicationState == .background),
            handledNotices.insert(notice.id).inserted else { return }
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = "Ready to watch offline"
        content.sound = .default
        // With previews hidden, iOS shows this in place of the title and body.
        content.categoryIdentifier = "download"
        UNUserNotificationCenter.current().setNotificationCategories([UNNotificationCategory(identifier: "download", actions: [],
            intentIdentifiers: [], hiddenPreviewsBodyPlaceholder: "Download finished", options: [])])
        content.userInfo = [DownloadNotice.linkKey: notice.link.url.absoluteString]
        let request = UNNotificationRequest(identifier: "download/\(notice.id)", content: content, trigger: nil)
        pendingNotices += 1
        Task {
            try? await UNUserNotificationCenter.current().add(request)
            pendingNotices -= 1
            finishEvents()
        }
    }
    #endif

    /// A dropped connection would otherwise wait for the next add, resume or sign-in to try again.
    private func retryLater() {
        retry?.cancel()
        retry = Task { [weak self, retryAfter] in
            do { try await Task.sleep(for: retryAfter) } catch { return }
            self?.pump()
        }
    }
    /// The line dropped under a transfer of the app's own, and is mostly back at once: each drop cost half a minute. As on
    /// the Mac (`Downloader.end`) only with something to show for it, so that a server that breaks off at once isn't asked
    /// every second; and only this server, not another that is away. The system goes on by itself with what it carries.
    private func goOnSoon(_ server: String) {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.pump(server)
        }
    }
    private static func art(_ item: BaseItem, _ series: BaseItem?) -> [ImageRef] {
        let page = series ?? item
        var images = [page.image(.primary, maxWidth: 360), page.image(.backdrop, maxWidth: 600), item.image(.primary, maxWidth: 360)].compactMap { $0 }
        #if os(iOS)
        if item.seasonID != nil, let season = EpisodeArtwork.season.reference(for: item, width: 360) { images.append(season) }
        #endif
        return images
    }
    private static func quieted(_ download: Download) -> Download {
        var quiet = download
        // One that is here keeps its size, which stays as it is.
        if download.state != .done { quiet.bytes = 0 }
        quiet.manifest.total = 0; quiet.manifest.receivedBytes = nil; quiet.manifest.detailsAt = nil
        quiet.manifest.seenBytes = nil
        return quiet
    }
    #if DEBUG
    public func freeze(_ downloads: [Download], rates: [String: Double] = [:]) { self.downloads = downloads; self.rates = rates }
    #endif
}

private enum PhoneDownloadIdentity {
    static func description(_ manifest: DownloadManifest) -> String {
        "\(Download.id(manifest))|\(manifest.addedAt.timeIntervalSinceReferenceDate)"
    }
    static func id(_ task: URLSessionTask) -> String? { task.taskDescription?.split(separator: "|").first.map(String.init) }
}

private enum PhoneDownloadEvent: Sendable {
    case progress(String, ObjectIdentifier, Int64, Int64), waiting(String, ObjectIdentifier), backgroundFinished(String)
    case failed(String, ObjectIdentifier, Data?, swipedAway: Bool)
    case complete(String, ObjectIdentifier, Result<Int64, DownloadFailure>)
    case space(String, ObjectIdentifier, Data?, Int64, Int64)
    /// Partial files from before this launch that nothing names can go: what ended while the app was away was heard.
    case leftovers(Date)
}

/// Temp download URLs live only for this callback. Move them synchronously, then publish on the main actor.
private class PhoneDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let store: DownloadStore
    private var stoppingForSpace: Set<ObjectIdentifier> = []
    /// The delegate queue runs one callback at a time, so this needs no lock.
    private var published: [ObjectIdentifier: Date] = [:]
    let receive: @Sendable (PhoneDownloadEvent) -> Void
    init(store: DownloadStore, receive: @escaping @Sendable (PhoneDownloadEvent) -> Void) { self.store = store; self.receive = receive }
    func urlSession(_ session: URLSession, downloadTask task: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = PhoneDownloadIdentity.id(task) else { return }
        // Decided here, before the hop to the main actor: at most one progress event a second per task.
        let now = Date.now
        guard DownloadBeat.due(since: published[ObjectIdentifier(task)], now: now, every: DownloadBeat.progress) else { return }
        published[ObjectIdentifier(task)] = now
        receive(.progress(id, ObjectIdentifier(task), totalBytesWritten, totalBytesExpectedToWrite))
        let free = store.volumeFree()
        let room = DownloadStore.availableSpace(free: free)
        if room < 0, stoppingForSpace.insert(ObjectIdentifier(task)).inserted {
            let receive = receive
            let needed = Download.remainingBytes(total: totalBytesExpectedToWrite, received: totalBytesWritten)
            DownloadPart.cut(task) { data in receive(.space(id, ObjectIdentifier(task), data, needed, max(room, 0))) }
        }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(RedirectPolicy.follow(task, to: request))
    }
    func urlSession(_ session: URLSession, taskIsWaitingForConnectivity task: URLSessionTask) {
        if let id = PhoneDownloadIdentity.id(task) { receive(.waiting(id, ObjectIdentifier(task))) }
    }
    func urlSession(_ session: URLSession, downloadTask task: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = PhoneDownloadIdentity.id(task), let manifest = manifest(of: task) else { return }
        do {
            let size = (try FileManager.default.attributesOfItem(atPath: location.path)[.size] as? NSNumber)?.int64Value ?? 0
            switch DownloadResponse.rejection(response: task.response as? HTTPURLResponse, bytes: size) {
            case .wait?: receive(.failed(id, ObjectIdentifier(task), nil, swipedAway: false)); return
            case .stop(let failure)?: throw failure
            case nil: break
            }
            let part = try store.partURL(manifest)
            guard (try? part.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true
            else { throw DownloadFailure.cantSave }
            try FileManager.default.removeItem(at: part)
            try FileManager.default.moveItem(at: location, to: part)
            try store.finish(manifest)
            receive(.complete(id, ObjectIdentifier(task), .success(size)))
        } catch {
            if Self.outOfSpace(error) {
                let needed = Download.remainingBytes(total: task.countOfBytesExpectedToReceive, received: 0)
                receive(.space(id, ObjectIdentifier(task), nil, needed, 0))
                return
            }
            receive(.complete(id, ObjectIdentifier(task), .failure(error as? DownloadFailure ?? .cantSave)))
        }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        published[ObjectIdentifier(task)] = nil
        stoppingForSpace.remove(ObjectIdentifier(task))
        guard let error, let id = PhoneDownloadIdentity.id(task), manifest(of: task) != nil else { return }
        if Self.isOurs(error) { return }
        if Self.outOfSpace(error) {
            let needed = Download.remainingBytes(total: task.countOfBytesExpectedToReceive, received: task.countOfBytesReceived)
            receive(.space(id, ObjectIdentifier(task), Self.part(error), needed, 0))
        } else {
            receive(.failed(id, ObjectIdentifier(task), Self.part(error),
                swipedAway: Self.cancelReason(error) == NSURLErrorCancelledReasonUserForceQuitApplication))
        }
    }
    /// A cancel of Kinofin's own gives the resume data to whoever asked. The system's says why, and keeps it in the error.
    static func isOurs(_ error: any Error) -> Bool { (error as NSError).code == NSURLErrorCancelled && cancelReason(error) == nil }
    /// Held here already, as in `DownloadPart.cut`.
    static func part(_ error: any Error) -> Data? {
        let part = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        if let part { DownloadPart.hold(part) }
        return part
    }
    private static func cancelReason(_ error: any Error) -> Int? {
        (error as NSError).userInfo[NSURLErrorBackgroundTaskCancelledReasonKey] as? Int
    }
    /// The download a task is for, as it is on disk; nil once it was removed or added again.
    private func manifest(of task: URLSessionTask) -> DownloadManifest? {
        // Not `scan`: it deletes a folder without its download.json, as one being added on the main actor is for a moment.
        let parts = PhoneDownloadIdentity.id(task)?.split(separator: "/").map(String.init) ?? []
        guard parts.count == 2, let manifest = store.manifest(serverID: parts[0], itemID: parts[1]),
            PhoneDownloadIdentity.description(manifest) == task.taskDescription else { return nil }
        return manifest
    }
    private static func outOfSpace(_ error: any Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain && error.code == NSFileWriteOutOfSpaceError { return true }
        if error.domain == NSPOSIXErrorDomain && error.code == Int(ENOSPC) { return true }
        return (error.userInfo[NSUnderlyingErrorKey] as? NSError).map { outOfSpace($0) } ?? false
    }
    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        if let id = session.configuration.identifier { receive(.backgroundFinished(id)) }
    }
}

/// The second pair's. Only these sessions ask about trust, as each question can wake the app, and that is also where a
/// redirect to another https host is stopped, before anything is sent to it.
private final class GuardedDownloadDelegate: PhoneDownloadDelegate, @unchecked Sendable {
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
