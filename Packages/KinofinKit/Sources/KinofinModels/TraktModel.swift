import Foundation
import KinofinKit
import Observation

/// Trakt sign-in, title ratings and lists, and playback scrobbling on every device.
@MainActor @Observable public final class TraktModel {
    /// The Trakt app this build was made with; nil when local.mk gave it none.
    public let app: TraktApp?
    public private(set) var token: TraktToken?
    public private(set) var ratings: [TraktRating] = []
    private let titleScores = TraktScoreStore()
    /// The person's watchlist, movies and shows in their order; nil until Trakt has answered, and once signed out.
    public private(set) var watchlist: [TraktTitle]?
    public private(set) var watchlistFailed = false
    /// Requests may act only on what Trakt confirmed, while the shelf can show the person's tap immediately.
    public private(set) var confirmedWatchlist: [TraktTitle]?
    public private(set) var watchlistRevision = 0
    public var watchlistEligible: Bool {
        confirmedWatchlist != nil && !watchlistFailed && !watchlistRefreshing && pendingRemovals == 0
    }
    private var watchlistRefreshing = false
    private var pendingRemovals = 0
    public var signInSession: Int { listsSession }
    @ObservationIgnored public var onConfirmedWatchlist: (([TraktTitle]) -> Void)?
    @ObservationIgnored public var onSignOut: (() -> Void)?
    @ObservationIgnored private var watchlistLoad = 0
    public private(set) var lists: [TraktList]?
    public private(set) var listsFailed = false
    public private(set) var listItems: [Int: [TraktTitle]] = [:]
    public private(set) var failedLists: Set<Int> = []
    @ObservationIgnored private var listsRequest: Task<Void, Never>?
    @ObservationIgnored private var itemRequests: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var listsSession = 0

    @ObservationIgnored private let secret: @MainActor () async -> String?
    @ObservationIgnored private let setSecret: @MainActor (String?) async -> Void
    @ObservationIgnored private let transport: any HTTPTransport
    @ObservationIgnored private let servers: @MainActor () -> [SignedInServer]
    @ObservationIgnored private let queueFolder: URL
    @ObservationIgnored private let pluginChecks: TraktPluginChecks
    /// Everybody's sign-in, by person, in one Keychain entry: whoever uses Kinofin next has theirs at once.
    @ObservationIgnored private var held: [String: StoredToken] = [:]
    /// Who uses Kinofin; empty until it is known.
    @ObservationIgnored private var person: String
    /// The queues of sessions that ended by themselves, somebody else chosen or the sign-in refused: what was playing
    /// is still theirs, and its end waits there for them.
    @ObservationIgnored private var left: [Int: URL] = [:]
    @ObservationIgnored private var loading: Task<Void, Never>?
    /// When Trakt last sent the watchlist.
    public private(set) var refreshedAt: Date?
    @ObservationIgnored private var refreshing: Task<TraktToken, any Error>?
    @ObservationIgnored public var now: () -> Date = Date.init
    private nonisolated static let log = KinofinLog(category: "trakt")

    public init(app: TraktApp?, secret: @escaping @MainActor () async -> String?, setSecret: @escaping @MainActor (String?) async -> Void,
        transport: any HTTPTransport, servers: @escaping @MainActor () -> [SignedInServer], defaults: UserDefaults = .standard,
        queueFolder: URL = HomeCache().folder, person: String? = nil) {
        self.app = app
        self.person = person ?? ""
        self.secret = secret
        self.setSecret = setSecret
        self.transport = transport
        self.servers = servers
        self.queueFolder = queueFolder
        pluginChecks = TraktPluginChecks(prefs: Preferences(defaults: defaults))
    }

    public var state: TraktState { TraktRules.state(hasApp: app != nil, token: token) }
    public var signedIn: Bool { token != nil }

    /// Launch and Home/foreground refreshes share the same freshness check.
    public func start() async {
        await load()
        guard signedIn, !watchlistRefreshing, refreshedAt.map({ now().timeIntervalSince($0) >= 300 }) ?? true else { return }
        async let checks: Void = refreshPluginChecks(force: false)
        await refresh()
        await checks
    }

    /// The saved sign-ins, from the Keychain, once a launch.
    public func load() async {
        let work = loading ?? Task {
            guard app != nil, let stored = await secret() else { return }
            let data = Data(stored.utf8)
            if let people = try? JSONDecoder().decode([String: StoredToken].self, from: data) {
                held = people
            } else if let everybodys = try? JSONDecoder().decode(StoredToken.self, from: data) {
                held = ["": everybodys]
            }
            await useHeld()
        }
        loading = work
        await work.value
    }

    /// Somebody else uses Kinofin now: what they watch goes to their Trakt account, or to none, and never to the one
    /// before. That one stays signed in for when its person is back.
    public func follow(_ person: String?) async {
        let person = person ?? ""
        guard person != self.person else { return }
        if !self.person.isEmpty {
            if token != nil { left[listsSession] = queueURL }
            forget()
        }
        self.person = person
        await useHeld()
    }

    private func useHeld() async {
        // One sign-in served everybody until 2026-12-24: it stays with the first person seen since.
        let everybodys = person.isEmpty ? nil : held.removeValue(forKey: "")
        if held[person] == nil { held[person] = everybodys }
        if token == nil, let mine = held[person] {
            queueID = mine.queueID
            token = mine.token
            restorePending()
        }
        if everybodys != nil { await write() }
    }

    private func save(_ token: TraktToken?) async {
        if let token { self.token = token } else { forget() }
        held[person] = token.map { StoredToken(token: $0, queueID: queueID) }
        await write()
    }

    private func write() async {
        await setSecret(held.isEmpty ? nil : (try? JSONEncoder().encode(held)).map { String(decoding: $0, as: UTF8.self) })
    }

    private func forget() {
        token = nil
        refreshedAt = nil
        refreshing = nil
        watchlistFailed = false
        watchlistRefreshing = false
        pendingRemovals = 0
        watchlist = nil
        confirmedWatchlist = nil
        ratings = []
        pending = []
        clearLists()
        onSignOut?()
    }

    /// The sign-in page in the system's web sheet (`authenticate` shows it and returns where Trakt sent the person
    /// back to), then the code traded for a token. nil when signed in; else what to say, empty when they closed it.
    public func signIn(authenticate: (URL, String) async throws -> URL) async -> String? {
        guard let app else { return nil }
        await load()
        let session = listsSession
        let pkce = PKCE()
        let state = UUID().uuidString
        let callback: URL
        do {
            callback = try await authenticate(TraktClient.authorizeURL(app: app, challenge: pkce.challenge, state: state), app.callbackScheme)
        } catch {
            return ""
        }
        let code: String
        switch TraktRules.code(from: callback, state: state) {
        case .success(let found): code = found
        case .failure(let refusal): return refusal.message
        }
        do {
            var token = try await TraktClient(app: app, transport: transport).exchange(code: code, verifier: pkce.verifier)
            titleScores.forget()
            token.username = try? await TraktClient(app: app, token: token.accessToken, transport: transport).username()
            guard listsSession == session, !signedIn else { return "" }
            queueID = UUID().uuidString
            self.token = token
            restorePending()
            await save(token)
        } catch {
            return TraktRules.exchangeFailure(error)
        }
        await refreshPluginChecks()
        await refresh()
        return nil
    }

    public func signOut() async {
        if let token {
            revoke(token)
            pending = []
            savePending()
        }
        await save(nil)
    }

    /// Anybody here, not only whoever uses Kinofin now, as `signedIn`.
    func isSignedIn(_ person: String) -> Bool { held[person] != nil }

    /// Somebody signed out of every server, whoever uses Kinofin by now.
    public func signOut(_ person: String) async {
        await load()
        guard person != self.person else { return await signOut() }
        guard let theirs = held.removeValue(forKey: person) else { return }
        revoke(theirs.token)
        try? FileManager.default.removeItem(at: queueURL(for: theirs.token.username ?? theirs.queueID))
        await write()
    }

    /// Ended on Trakt too; not waited for, so signing out never hangs on Trakt.
    private func revoke(_ token: TraktToken) {
        guard let app else { return }
        Task { [transport] in try? await TraktClient(app: app, transport: transport).revoke(token.accessToken) }
    }

    /// A client with a live token, refreshed in its last hour; a refusal signs out.
    private func client() async throws -> TraktClient {
        guard let app, let old = token else { throw TraktError.unauthorized }
        let (session, person) = (listsSession, person)
        var live = old
        if old.expiresAt.timeIntervalSince(now()) < 3600 {
            let task = refreshing ?? Task { [transport] in
                do {
                    var fresh = try await TraktClient(app: app, transport: transport).refresh(old.refreshToken)
                    fresh.username = old.username
                    // Trakt has ended the old one: its person needs the new one, whoever was chosen meanwhile.
                    guard let mine = self.held[person], mine.token.refreshToken == old.refreshToken else {
                        throw TraktError.unauthorized
                    }
                    self.held[person] = StoredToken(token: fresh, queueID: mine.queueID)
                    if self.person == person { self.token = fresh }
                    await self.write()
                    return fresh
                } catch TraktError.unauthorized, TraktError.server(status: 400) {
                    if self.listsSession == session, self.token?.refreshToken == old.refreshToken {
                        self.left[session] = self.queueURL
                        await self.save(nil)
                    }
                    throw TraktError.unauthorized
                } catch {
                    guard old.expiresAt > self.now() else { throw error }
                    return old
                }
            }
            refreshing = task
            defer { if refreshing == task { refreshing = nil } }
            let fresh = try await task.value
            guard listsSession == session, fresh.expiresAt > now() else { throw TraktError.unauthorized }
            live = fresh
        }
        return TraktClient(app: app, token: live.accessToken, transport: transport)
    }

    /// Trakt refused a sign-in that hadn't run out: taken back on trakt.tv, most likely. Renewing it tells, and signs
    /// out if so; what waited is kept for when its person signs in again.
    private func refused(_ error: any Error, session: Int) async {
        guard (error as? TraktError) == .unauthorized, listsSession == session, token != nil else { return }
        token?.expiresAt = now()
        _ = try? await client()
    }

    /// A person's refresh or retry always asks Trakt, even when the previous sync was recent.
    public func refresh() async {
        guard signedIn else { return }
        let session = listsSession
        watchlistLoad += 1
        let load = watchlistLoad
        watchlistRefreshing = true
        watchlistRevision += 1
        let revision = watchlistRevision
        async let customLists: Void = refreshLists()
        guard let client = try? await client(), listsSession == session else {
            if signedIn, listsSession == session, watchlistLoad == load {
                watchlistFailed = true
                watchlistRefreshing = false
                watchlistRevision += 1
            }
            return
        }
        await flush(client, session: session)
        guard listsSession == session else { return }
        async let rated = try? client.ratings()
        var answered: [TraktTitle]?
        do { answered = try await client.watchlist() } catch { await refused(error, session: session) }
        // Signed out, or out and in as someone else, while Trakt answered: nothing of that account comes back.
        guard signedIn, listsSession == session else { return }
        if watchlistLoad == load {
            let current = watchlistRevision == revision
            watchlistRefreshing = false
            watchlistRevision += 1
            if answered == nil { watchlistFailed = true }
            if current, let answered {
                refreshedAt = now()
                watchlistFailed = false
                watchlist = answered
                confirmedWatchlist = answered
                onConfirmedWatchlist?(answered)
            }
        }
        if let rates = await rated, signedIn, listsSession == session { ratings = rates }
        if let held = token, held.username == nil, let username = try? await client.username(),
            listsSession == session, var live = token, live.username == nil {
            live.username = username
            token = live
            restorePending()
            await save(live)
        }
        await customLists
    }

    public var listPins: [HomePin] {
        guard signedIn else { return [] }
        return (lists ?? []).map { HomePin(.traktList($0.id), title: $0.name) }
    }

    /// The lists that are rows of Home.
    public func lists(in rows: HomeRows) -> [TraktList] {
        guard signedIn else { return [] }
        let pins = Set(rows.enabledPins.map(\.id))
        return (lists ?? []).filter { pins.contains(.traktList($0.id)) }
    }

    public func refreshLists() async {
        guard signedIn else { return }
        if let listsRequest { return await listsRequest.value }
        let session = listsSession
        let task = Task { [weak self] in
            guard let self else { return }
            let found = try? await self.client().lists()
            guard self.listsSession == session else { return }
            self.listsRequest = nil
            self.listsFailed = found == nil
            if let found {
                self.lists = found
                let ids = Set(found.map(\.id))
                self.listItems = self.listItems.filter { ids.contains($0.key) }
                self.failedLists.formIntersection(ids)
            }
        }
        listsRequest = task
        await task.value
    }

    public func loadList(_ id: Int, force: Bool = false) async {
        guard signedIn, lists?.contains(where: { $0.id == id }) == true else { return }
        if let request = itemRequests[id] { return await request.value }
        guard force || listItems[id] == nil else { return }
        let session = listsSession
        let task = Task { [weak self] in
            guard let self else { return }
            let found = try? await self.client().listItems(id)
            guard self.listsSession == session else { return }
            self.itemRequests[id] = nil
            guard self.lists?.contains(where: { $0.id == id }) == true else { return }
            if let found {
                self.listItems[id] = found
                self.failedLists.remove(id)
            } else {
                self.failedLists.insert(id)
            }
        }
        itemRequests[id] = task
        await task.value
    }

    private func clearLists() {
        listsSession += 1
        titleScores.forget()
        listsRequest?.cancel()
        listsRequest = nil
        for request in itemRequests.values { request.cancel() }
        itemRequests = [:]
        lists = nil
        listsFailed = false
        listItems = [:]
        failedLists = []
    }

    /// Whether the title is on the watchlist; nil when Trakt can't take it (not signed in, an episode, no IDs) or the
    /// list hasn't loaded, as then nobody knows.
    public func onWatchlist(_ item: MergedItem) -> Bool? {
        guard signedIn, let kind = TraktRules.kind(item), let watchlist else { return nil }
        let ids = TraktRules.ids(item)
        guard !ids.isEmpty else { return nil }
        return watchlist.contains { $0.kind == kind && $0.ids.matches(ids) }
    }

    /// Whether a title that isn't in the library (a Request page's) is on the watchlist; nil when Trakt can't take it.
    public func onWatchlist(_ title: TraktTitle) -> Bool? {
        guard signedIn, !title.ids.isEmpty, let watchlist else { return nil }
        return watchlist.contains { $0.kind == title.kind && $0.ids.matches(title.ids) }
    }

    /// Adds a library title to the watchlist or takes it off.
    @discardableResult public func setWatchlist(_ item: MergedItem, _ on: Bool) async -> TraktChangeFailure? {
        guard let kind = TraktRules.kind(item) else { return .refused }
        return await setWatchlist(TraktTitle(kind: kind, title: item.title, year: item.year, ids: TraktRules.ids(item)), on)
    }

    /// Shown at once, put back if Trakt refuses. Nil once Trakt has it. A list that never loaded isn't edited (it
    /// would become this one title): the change goes to Trakt, then the list is asked for.
    @discardableResult public func setWatchlist(_ title: TraktTitle, _ on: Bool) async -> TraktChangeFailure? {
        guard signedIn else { return .signedOut }
        let old = watchlist
        let session = listsSession
        if !on {
            pendingRemovals += 1
            watchlistRevision += 1
        }
        defer {
            if !on, listsSession == session {
                pendingRemovals -= 1
                watchlistRevision += 1
            }
        }
        let same = { (other: TraktTitle) in other.kind == title.kind && other.ids.matches(title.ids) }
        if var list = old {
            list.removeAll(where: same)
            if on { list.append(title) }
            watchlist = list
        }
        do {
            let client = try await client()
            guard listsSession == session else { throw TraktError.unauthorized }
            try await client.setWatchlist(on, kind: title.kind, ids: title.ids)
            guard signedIn, listsSession == session else { return .signedOut }
            if var confirmed = confirmedWatchlist {
                let existing = confirmed.first(where: same)
                confirmed.removeAll(where: same)
                if on { confirmed.append(existing ?? title) }
                confirmedWatchlist = confirmed
                watchlistRevision += 1
                if !watchlistFailed { onConfirmedWatchlist?(confirmed) }
            }
            if old == nil { await refresh() }
            return nil
        } catch {
            // Only this title goes back, where it was: other changes made meanwhile stand. Not into another account's.
            if signedIn, listsSession == session, var list = watchlist, let old {
                list.removeAll(where: same)
                if let at = old.firstIndex(where: same) { list.insert(old[at], at: min(at, list.count)) }
                watchlist = list
            }
            return TraktRules.changeFailure(error, signedIn: signedIn && listsSession == session)
        }
    }

    /// The person's rating of a movie or show, 1 to 10; nil when Trakt can't take one (not signed in, an episode).
    public func rating(_ item: MergedItem) -> Int? { TraktRules.rating(item, in: ratings) }

    /// The person's rating of a title that isn't in the library.
    public func rating(_ title: TraktTitle) -> Int? {
        ratings.first { $0.kind == title.kind && $0.ids.matches(title.ids) }?.rating
    }

    /// Rate on Trakt is offered: signed in, and a movie or a show with outside IDs.
    public func canRate(_ item: MergedItem) -> Bool { signedIn && TraktRules.kind(item) != nil && !TraktRules.ids(item).isEmpty }

    /// 1 to 10, or nil to take the rating away: shown at once, put back if Trakt refuses.
    @discardableResult public func rate(_ item: MergedItem, _ rating: Int?) async -> TraktChangeFailure? {
        guard let kind = TraktRules.kind(item) else { return .refused }
        return await rate(kind: kind, ids: TraktRules.ids(item), rating)
    }

    /// A title that isn't in the library, rated as a library one is.
    @discardableResult public func rate(_ title: TraktTitle, _ rating: Int?) async -> TraktChangeFailure? {
        await rate(kind: title.kind, ids: title.ids, rating)
    }

    private func rate(kind: TraktKind, ids: TraktIDs, _ rating: Int?) async -> TraktChangeFailure? {
        guard signedIn else { return .signedOut }
        let same = { (other: TraktRating) in other.kind == kind && other.ids.matches(ids) }
        let old = ratings.filter(same)
        let session = listsSession
        ratings = TraktRules.rated(ratings, kind: kind, ids: ids, rating)
        do {
            let client = try await client()
            guard listsSession == session else { throw TraktError.unauthorized }
            try await client.rate(kind: kind, ids: ids, rating: rating)
            return listsSession == session ? nil : .signedOut
        } catch {
            // Only this title's rating goes back, and only into the account it was made in.
            if signedIn, listsSession == session { ratings = ratings.filter { !same($0) } + old }
            return TraktRules.changeFailure(error, signedIn: signedIn && listsSession == session)
        }
    }

    /// What Trakt said of a title, as known now: its community's score for the title's page, and the Tomatometer. Nil
    /// until asked, and when signed out.
    public func scores(_ item: MergedItem) -> TraktScores? {
        TraktRules.kind(item).flatMap { titleScores.scores($0, TraktRules.ids(item)) }
    }

    public func scores(_ title: TraktTitle) -> TraktScores? { titleScores.scores(title.kind, title.ids) }

    /// Asks Trakt for them, once a session, for an opened page or a hero title; only while signed in.
    @discardableResult public func loadScores(_ item: MergedItem) async -> TraktScores? {
        guard let kind = TraktRules.kind(item) else { return nil }
        return await loadScores(kind, TraktRules.ids(item))
    }

    @discardableResult public func loadScores(_ title: TraktTitle) async -> TraktScores? { await loadScores(title.kind, title.ids) }

    private func loadScores(_ kind: TraktKind, _ ids: TraktIDs) async -> TraktScores? {
        await load()
        return await titleScores.load(kind, ids) { [weak self] in try? await self?.client() }
    }

    public func refreshPluginChecks(force: Bool = true) async {
        guard signedIn else { return }
        // Not one that is away or still being asked at launch: its silence was kept for a day as the plugin's answer.
        let clients = Dictionary(
            servers().filter { $0.client.token != nil }.map { ($0.id, $0.client) }, uniquingKeysWith: { first, _ in first })
        await pluginChecks.refresh(servers: clients, now: now(), force: force)
    }

    @ObservationIgnored package private(set) var lastScrobble: Task<Void, Never>?
    @ObservationIgnored private var showIDs: [String: TraktIDs] = [:]
    /// A downloaded episode's show as saved with it (server ID, show ID): its IDs when the server can't be reached.
    @ObservationIgnored public var offlineSeries: @MainActor (String, String) -> BaseItem? = { _, _ in nil }
    @ObservationIgnored private(set) var pending: [TraktScrobble] = []
    // Before Trakt returns a username, a new sign-in has its own queue key saved beside its token in the Keychain.
    @ObservationIgnored private var queueID = ""
    private var queueURL: URL { queueURL(for: token?.username ?? queueID) }

    private func queueURL(for account: String) -> URL {
        let key = Data(account.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_")
        return queueFolder.appending(path: "trakt-stops-\(key).json")
    }

    private func restorePending() {
        let file = JSONFile<[TraktScrobble]>(queueURL)
        pending = file.load() ?? []
        if token?.username != nil { adoptQueue(at: queueURL(for: queueID), into: file) }
        adoptQueue(at: queueFolder.appending(path: "trakt-queue.json"), into: file)
    }

    private func adoptQueue(at source: URL, into file: JSONFile<[TraktScrobble]>) {
        guard source != queueURL, let old = JSONFile<[TraktScrobble]>(source).load() else { return }
        // A retry after saving but before removing the source must not append the same batch again.
        let merged = pending.suffix(old.count).elementsEqual(old) ? pending : pending + old
        guard file.save(merged) else { return }
        pending = merged
        do {
            try FileManager.default.removeItem(at: source)
        } catch {
            Self.log.error("Couldn’t remove a migrated Trakt queue")
        }
    }
    /// Chooses who scrobbles for this play, then sends the player's events in order.
    public func scrobbler(for item: BaseItem, serverID: String, userID: String?, offline: Bool = false)
        -> @MainActor (TraktScrobble.Action, Double) -> Void {
        guard pluginChecks.scrobbles(serverID: serverID, userID: userID, offline: offline) else { return { _, _ in } }
        let session = listsSession
        return { [weak self] action, progress in
            self?.scrobble(item, serverID: serverID, action, progress: progress, session: session)
        }
    }

    private func scrobble(_ item: BaseItem, serverID: String, _ action: TraktScrobble.Action, progress: Double, session: Int) {
        func isTheirs() -> Bool { listsSession == session ? signedIn : left[session] != nil }
        guard isTheirs() else { return }
        let previous = lastScrobble
        lastScrobble = Task {
            await previous?.value
            guard isTheirs(), let target = await target(item, serverID: serverID) else { return }
            await send(TraktScrobble(action: action, target: target, progress: progress), session: session)
        }
    }

    /// A movie by its IDs; an episode by its show's IDs, season and number.
    private func target(_ item: BaseItem, serverID: String) async -> TraktScrobble.Target? {
        switch item.type {
        case .movie:
            let ids = TraktIDs(providerIDs: item.providerIDs)
            return ids.isEmpty ? nil : .movie(ids)
        case .episode:
            guard let season = item.parentIndexNumber, let number = item.indexNumber, let seriesID = item.seriesID else { return nil }
            let key = "\(serverID)/\(seriesID)"
            if showIDs[key] == nil, let show = try? await servers().first(where: { $0.id == serverID })?.client.item(id: seriesID) {
                showIDs[key] = TraktIDs(providerIDs: show.providerIDs)
            }
            // Watched from Downloads on a plane: the show saved with the episode, so the stop can wait for Trakt.
            if showIDs[key] == nil, let show = offlineSeries(serverID, seriesID) {
                showIDs[key] = TraktIDs(providerIDs: show.providerIDs)
            }
            guard let show = showIDs[key], !show.isEmpty else { return nil }
            return .episode(show: show, season: season, number: number)
        default:
            return nil
        }
    }

    private func send(_ scrobble: TraktScrobble, session: Int) async {
        guard listsSession == session, let client = try? await client(), listsSession == session else {
            return keep(scrobble, session: session)
        }
        do {
            try await client.scrobble(scrobble)
            await flush(client, session: session)
        } catch let error as TraktError where error.waits {
            keep(scrobble, session: session)
            await refused(error, session: session)
        } catch {
            Self.log.error("Couldn’t send a Trakt scrobble")
        }
    }

    /// Not sent: a watched stop waits, with whoever watched it.
    private func keep(_ scrobble: TraktScrobble, session: Int) {
        guard scrobble.waits else { return }
        if listsSession == session, signedIn {
            pending.append(scrobble)
            savePending()
        } else if let queue = left[session] {
            let file = JSONFile<[TraktScrobble]>(queue)
            file.save((file.load() ?? []) + [scrobble])
        }
    }

    /// The stops that waited, in order, until one still can't get through.
    @ObservationIgnored private var flushingSession: Int?

    private func flush(_ client: TraktClient, session: Int) async {
        guard listsSession == session, flushingSession != session else { return }
        flushingSession = session
        defer { if flushingSession == session { flushingSession = nil } }
        while let first = pending.first {
            do {
                try await client.scrobble(first)
            } catch let error as TraktError where error.waits {
                break
            } catch {
                Self.log.error("Trakt refused a queued scrobble")
            }
            guard listsSession == session else { return }
            if pending.first == first { pending.removeFirst() }
            savePending()
        }
    }

    private func savePending() {
        JSONFile(queueURL).save(pending)
    }
}

private struct QueueIdentity: Codable {
    let queueID: String
}

private struct StoredToken: Codable {
    let token: TraktToken
    let queueID: String

    init(token: TraktToken, queueID: String) { (self.token, self.queueID) = (token, queueID) }

    init(from decoder: any Decoder) throws {
        token = try TraktToken(from: decoder)
        queueID = (try? QueueIdentity(from: decoder))?.queueID ?? "signed-out"
    }

    func encode(to encoder: any Encoder) throws {
        try token.encode(to: encoder)
        try QueueIdentity(queueID: queueID).encode(to: encoder)
    }
}
