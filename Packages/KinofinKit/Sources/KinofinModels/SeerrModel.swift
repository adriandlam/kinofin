import Foundation
import KinofinKit
import Observation

/// Where a Seerr page stands: Discover's shelves, the Requests list.
public enum SeerrReach: Equatable, Sendable {
    case loading, notSetUp, down, ready
}

/// Why Seerr said no, in the Mac's words.
public struct RequestRefusal: Equatable, Sendable {
    public let title: String
    public let message: String
    public init(title: String, message: String) {
        self.title = title
        self.message = message
    }
}

/// The saved connection, Discover, Requests and the pages that carry a request between them.
@MainActor @Observable public final class SeerrModel {
    public let discoverBrowse = DiscoverBrowseModel()
    /// Rotten Tomatoes' scores from Seerr, for request pages and for library titles Jellyfin gave none.
    public let critics = SeerrCritics()
    /// Asks Trakt for a title's scores, when signed in there: Seerr is asked for the Tomatometer only after it had none.
    @ObservationIgnored public var traktScores: (@MainActor (TraktTitle) async -> TraktScores?)?
    @ObservationIgnored private var discoverAccount: SeerrClient?
    /// Nil until asked.
    public private(set) var hasSeerr: Bool?
    public private(set) var discover: [(String, [SeerrTitle])]?
    public private(set) var discoverFailed = false
    public private(set) var requests: [SeerrTitle]?
    public private(set) var requestsFailed = false
    /// Seerr answered and refused the saved key or sign-in: Requests says that, as "Can’t Reach Seerr" is untrue.
    public private(set) var requestsRefused: SeerrError?
    /// Requests whose title pages Seerr didn't give, and that the list had no earlier copy of: said under the list.
    public private(set) var requestsMissing = 0
    public private(set) var requestOptions: [SeerrMediaType: SeerrRequestOptions]?
    private(set) var requestOptionsError: SeerrError?
    /// What Seerr last said of a title on its own page, by the title's ID: the marks on a Trakt list's tiles.
    public private(set) var known: [String: SeerrTitle] = [:]
    /// The titles it needn't be asked for again, and the six it is being asked for.
    @ObservationIgnored private var asked: Set<String> = []
    @ObservationIgnored private var asking: Task<Bool, Never>?
    private var watchlistChecks: [String: SeerrStatus] = [:]
    fileprivate var requestedHere: Set<String> = []
    /// Requests withdrawn here: Discover and Search went on saying "Requested" from the lists they had.
    fileprivate var withdrawnHere: [String: Set<Int>] = [:]
    @ObservationIgnored private var watchlistRequestedAt: [String: ContinuousClock.Instant] = [:]
    public var requestsFilter = RequestsFilter.all
    public private(set) var userID: Int?
    public private(set) var accountID = UUID()
    public private(set) var changingAccount = false
    @ObservationIgnored private var discoverLoad = UUID()
    /// Which load counts. The one before asks for no more pages.
    @ObservationIgnored private var requestsLoad = UUID() { didSet { requestsPages?.cancel() } }
    @ObservationIgnored private var requestsPages: Task<(titles: [SeerrTitle], missing: Int, whole: Bool)?, Never>?
    /// When the last whole answer was asked for, until something outdates it.
    @ObservationIgnored private var requestsAsked: Date?
    /// Counts what an answer already on its way can't know of.
    @ObservationIgnored private var requestsOutdated = 0
    @ObservationIgnored package var now: () -> Date = Date.init
    @ObservationIgnored private var clientLoad = 0
    @ObservationIgnored private var appliedClient = 0
    /// The quality last requested: the next Request asks for it again while it's open.
    // ponytail: held for the session only; keep it in Preferences if it should outlive a relaunch.
    public internal(set) var lastQuality: RequestQuality?
    public private(set) var baseURL: URL?
    public private(set) var seerrAddress: URL?
    @ObservationIgnored private let storage: (accounts: AccountStore, prefs: Preferences, transport: any HTTPTransport)?
    @ObservationIgnored private let makeClient: (@MainActor () async -> SeerrClient?)?
    @ObservationIgnored private var pages: [String: RequestPageModel] = [:]
    @ObservationIgnored private var optionsLoad: Task<[SeerrMediaType: SeerrRequestOptions], any Error>?
    @ObservationIgnored private var optionsFailed: ContinuousClock.Instant?

    public nonisolated static let secretKey = "seerr"

    public enum Method: String, CaseIterable, Hashable, Sendable {
        case jellyfin = "Jellyfin Account", seerr = "Seerr Account", key = "API Key"
    }

    public enum Check: Equatable, Sendable {
        case notConfigured, missingCredential, checking, checked(ConnectionState)

        public var status: ConnectionState? {
            switch self {
            case .notConfigured, .checking: nil
            case .missingCredential: .signedOut
            case .checked(let status): status
            }
        }
    }

    public init(accounts: AccountStore, transport: any HTTPTransport, prefs: Preferences = .shared) {
        storage = (accounts, prefs, transport)
        seerrAddress = prefs.seerrAddress
        makeClient = nil
    }

    package init(client: @escaping @MainActor () async -> SeerrClient?) {
        storage = nil
        makeClient = client
    }

    private func savedCredential() async -> SeerrCredential? {
        guard let storage, let stored = await storage.accounts.secret(for: Self.secretKey) else { return nil }
        return SeerrCredential(stored: stored)
    }

    private func savedClient() async -> SeerrClient? {
        if let makeClient { return await makeClient() }
        guard let storage, let address = seerrAddress, let credential = await savedCredential() else { return nil }
        return client(at: address, credential, storage.transport)
    }

    private func client(at address: URL, _ credential: SeerrCredential, _ transport: any HTTPTransport) -> SeerrClient {
        SeerrClient(baseURL: address, credential: credential, transport: transport, isThere: { [weak self] in
            address.scheme == "https" ? true : await self?.isThere(address) ?? false
        })
    }

    /// The app was left, or is on another network: another machine may have Seerr's plain http address by now. The key
    /// goes there again once it has said it is that Seerr, as with Jellyfin's servers (`SignedInAccounts.askAgain`).
    public func askAgain() { answer = nil }

    @ObservationIgnored private var answer: Task<Bool, Never>?

    private func isThere(_ address: URL) async -> Bool {
        guard let storage, let known = storage.prefs.seerrID else { return true }
        let asked = answer ?? Task { [transport = storage.transport] in
            await SeerrClient.id(at: address, transport: transport) == known
        }
        answer = asked
        if await asked.value { return true }
        // It may only be away: the next request asks again.
        if answer == asked { answer = nil }
        return false
    }

    public func usesAPIKey() async -> Bool {
        if case .apiKey = await savedCredential() { return true }
        return false
    }

    /// Sign in (or take the key), check the credential against this address and save both together.
    /// An empty key can reuse a saved API key for the same address.
    public func connectSeerr(address: String, method: Method, name: String, password: String, key: String) async -> String? {
        guard let addresses = try? ServerAddress.toTry(address, usualPort: 5055) else {
            return SeerrError.invalidAddress.message
        }
        guard let storage else { return SeerrError.unreachable.message }
        func attempt(again: Bool = false) async -> String? {
            do {
                let url: URL
                do {
                    url = try await SeerrClient.answering(
                        addresses, transport: storage.transport, patience: ServerAddress.patience)
                } catch SeerrError.server(let status) where HTTPStatus.isTemporary(status) {
                    throw SeerrError.server(status: status)
                } catch SeerrError.server(status: 300..<400), SeerrError.server(status: 407), SeerrError.keyRejected,
                    SeerrError.permissionDenied {
                    // Its status page wants no key, so no key is to blame: something in front of it wants a sign-in.
                    return ServerAccessWords.seerrBehindProxy
                } catch SeerrError.server {
                    return "No Seerr at this address."
                }
                guard !Task.isCancelled else { return "Cancelled" }
                let credential: SeerrCredential
                switch method {
                case .jellyfin:
                    credential = try await SeerrClient.signIn(baseURL: url, with: .jellyfin(username: name, password: password),
                        transport: storage.transport)
                case .seerr:
                    credential = try await SeerrClient.signIn(baseURL: url, with: .seerr(email: name, password: password),
                        transport: storage.transport)
                case .key:
                    if !key.isEmpty { credential = .apiKey(key) }
                    else if url == seerrAddress, await isThere(url), let saved = await savedCredential(), case .apiKey = saved {
                        credential = saved
                    }
                    else { throw SeerrError.keyRejected }
                }
                try await SeerrClient(baseURL: url, credential: credential, transport: storage.transport).me()
                let id = url.scheme == "http" ? await SeerrClient.id(at: url, transport: storage.transport) : nil
                guard !Task.isCancelled else { return "Cancelled" }
                await storage.accounts.setSecret(credential.stored, for: Self.secretKey)
                storage.prefs.seerrAddress = url
                storage.prefs.seerrID = id
                askAgain()
                seerrAddress = url
                return nil
            } catch SeerrError.keyRejected {
                // Without its "Check it in Settings › Integrations": this is that page.
                return "Seerr didn’t accept the API key."
            } catch let error as SeerrError where error != .unreachable {
                return error.message
            } catch {
                // The server form's question and words. Allowed only while Kinofin was looking, Seerr is asked once more.
                let why = await storage.transport.whyUnreachable(addresses[0])
                if why == nil, !again { return await attempt(again: true) }
                // Not its own words, which send people to the page they are on.
                return FirstRunModel.addressFailure(why ?? .localNetworkDenied, onlyHTTPS: !addresses.contains { $0.scheme == "http" },
                    service: "Seerr", port: 5055)
            }
        }
        return await replaceAccount { await attempt() }
    }

    public func checkSeerr() async -> Check {
        guard !changingAccount else { return .checking }
        guard let storage, let address = seerrAddress else { return .notConfigured }
        let saved = await savedCredential()
        guard !changingAccount, address == seerrAddress else { return .checking }
        guard let credential = saved else { return .missingCredential }
        let usesSession = if case .session = credential { true } else { false }
        do {
            try await client(at: address, credential, storage.transport).me()
            // Connected before Kinofin kept which Seerr it is, or while it didn't say. It has just taken the key: it is theirs.
            if address.scheme == "http", storage.prefs.seerrID == nil {
                let id = await SeerrClient.id(at: address, transport: storage.transport)
                if address == seerrAddress, !changingAccount { storage.prefs.seerrID = id }
            }
            return .checked(.connected)
        } catch {
            return .checked(ConnectionState.seerrFailure(error as? SeerrError ?? .unreachable, signedIn: usesSession))
        }
    }

    /// Seerr as saved now: Settings may have changed it since.
    public func client() async -> SeerrClient? {
        guard !changingAccount else { return nil }
        return await resolveClient()
    }

    private func resolveClient() async -> SeerrClient? {
        clientLoad += 1
        let load = clientLoad
        let client = await savedClient()
        guard load > appliedClient else { return changingAccount ? nil : discoverAccount }
        appliedClient = load
        if let old = discoverAccount {
            if client?.usesSameAccount(as: old) != true { resetAccount() }
        } else if client != nil {
            // A page can exist before the first client lookup and must survive that lookup.
            accountID = UUID()
        }
        discoverAccount = client
        (hasSeerr, baseURL) = (client != nil, client?.baseURL)
        return client
    }

    func replaceAccount(_ save: () async -> String?) async -> String? {
        guard !changingAccount else { return "Seerr is already connecting." }
        changingAccount = true
        appliedClient = clientLoad
        let problem = await save()
        _ = await resolveClient()
        changingAccount = false
        return problem
    }

    /// Stop using the old session as soon as Disconnect is tapped, even while the Keychain update is in flight.
    public func disconnectSeerr() async {
        guard !changingAccount else { return }
        changingAccount = true
        appliedClient = clientLoad
        resetAccount()
        (discoverAccount, hasSeerr, baseURL) = (nil, false, nil)
        seerrAddress = nil
        storage?.prefs.seerrAddress = nil
        storage?.prefs.seerrID = nil
        await storage?.accounts.setSecret(nil, for: Self.secretKey)
        changingAccount = false
    }

    private func resetAccount() {
        discoverBrowse.forget()
        critics.forget()
        accountID = UUID(); userID = nil; lastQuality = nil
        optionsLoad?.cancel()
        requestsPages?.cancel()
        for page in pages.values { page.invalidate() }
        (requestOptions, optionsLoad, optionsFailed) = (nil, nil, nil)
        requestOptionsError = nil
        (discover, requests, requestedHere, withdrawnHere, pages) = (nil, nil, [], [:], [:])
        (known, asked, asking) = ([:], [], nil)
        watchlistRequestedAt = [:]
        watchlistChecks = [:]
        discoverFailed = false; requestsFailed = false; requestsMissing = 0
    }

    public var shownRequests: [SeerrTitle] { (requests ?? []).map(shown) }

    public func canCancel(_ title: SeerrTitle) -> Bool {
        !changingAccount && !RequestRules.open(title.status) && !RequestRules.cancellable(title, userID: userID).isEmpty
    }

    public var discoverReach: SeerrReach { reach(loaded: discover != nil, failed: discoverFailed) }
    public var requestsReach: SeerrReach { reach(loaded: requests != nil, failed: requestsFailed) }

    private func reach(loaded: Bool, failed: Bool) -> SeerrReach {
        switch hasSeerr {
        case nil: .loading
        case false: .notSetUp
        case true: loaded ? .ready : failed ? .down : .loading
        }
    }

    /// Discover's shelves; what was shown stays when a refresh can't reach Seerr.
    public func loadDiscover() async {
        let ticket = UUID(); discoverLoad = ticket
        discoverFailed = false
        guard let seerr = await client(), discoverLoad == ticket else { return }
        let account = accountID
        // Trending keeps a title Upcoming Movies has too; the Mac's `DiscoverRules.shelves` still shows both.
        let shelves = try? await DiscoverRules.shelves(seerr)
        guard account == accountID, discoverLoad == ticket else { return }
        if let shelves { discover = ShelvesOnce.apply(shelves) { $0.id } } else { discoverFailed = true }
    }

    /// Who the person is, their requests, and a page for each title of them. `unlessFresh`: what only marks its titles
    /// with them (Home's Watchlist, its page, Trakt's lists) looks each time it comes back, and asks nothing while the
    /// last whole answer is under five minutes old.
    public func loadRequests(unlessFresh: Bool = false) async {
        if unlessFresh, requests != nil, let requestsAsked,
            now().timeIntervalSince(requestsAsked) < GridRules.freshFor
        {
            return
        }
        let ticket = UUID(); requestsLoad = ticket
        requestsFailed = false; requestsRefused = nil
        guard let seerr = await client(), requestsLoad == ticket else { return }
        let account = accountID
        let (asked, outdated) = (now(), requestsOutdated)
        // Only the person's own: a request manager's key would bring the whole household's.
        let me: Int?
        var refused: SeerrError?
        do { me = try await seerr.requestUser().id } catch {
            me = nil
            if let error = error as? SeerrError, error.refusesSignIn { refused = error }
        }
        // Cancelled as its page is left (a title opened from Home's Watchlist): no answer, so what was known stays.
        guard account == accountID, requestsLoad == ticket, !Task.isCancelled else { return }
        guard let me else {
            // Away for a moment, Seerr has taken nothing back: the list and the marks on the Watchlist stay.
            if refused != nil { (requests, watchlistChecks) = (nil, [:]) }
            (requestsFailed, requestsRefused, requestsAsked) = (true, refused, nil)
            return
        }
        userID = me
        // The next visit may follow a cancellation by someone whose request never appears in this list.
        watchlistChecks = [:]
        let known = requests ?? []
        let pages = Task { await RequestsRules.titles(seerr, known: known, requestedBy: me) }
        requestsPages = pages
        let found = await withTaskCancellationHandler {
            await pages.value
        } onCancel: {
            pages.cancel()
        }
        guard account == accountID, requestsLoad == ticket, !Task.isCancelled else { return }
        requestsMissing = found?.missing ?? 0
        requestsAsked = nil
        if let titles = found?.titles {
            let loaded = Set(titles.map(\.id))
            let stillArriving = (requests ?? []).filter {
                !loaded.contains($0.id) && watchlistRequestJustSent($0.id)
            }
            requests = stillArriving + titles
            // With a page missing, or a request Seerr has yet to list, the next look asks again.
            if found?.whole == true, stillArriving.isEmpty, outdated == requestsOutdated { requestsAsked = asked }
        } else {
            requestsFailed = true
        }
    }

    /// The requests, for a page that marks Trakt's titles with them. With each title in the library (`owned`) there is
    /// nothing to mark, and the list with a page for each request was up to 102 questions for nothing: only who the
    /// person is gets asked then, once. The Watchlist's automatic requests go by that.
    public func loadMarks(owned: Bool) async {
        guard owned else { return await loadRequests(unlessFresh: true) }
        guard userID == nil, let seerr = await client() else { return }
        let account = accountID
        guard let me = try? await seerr.requestUser().id, account == accountID else { return }
        userID = me
    }

    /// Something the last answer can't know of has happened: the next look asks again.
    public func outdateRequests() {
        requestsAsked = nil
        requestsOutdated += 1
    }

    /// A request withdrawn from the Requests list leaves it at once, before Seerr's list says so.
    fileprivate func forgetRequest(_ id: String) {
        requestsLoad = UUID()
        requests?.removeAll { $0.id == id }
        watchlistChecks[id] = nil
        watchlistRequestedAt[id] = nil
    }

    /// Where the titles that no server has stand in Seerr, from their pages: each asked for once, and six at a time
    /// whoever asks, as in `RequestsRules.titles`. A watchlist of sixty was sixty pages at one moment, at each launch
    /// and twice as a title was added.
    public func learn(_ entries: [WatchlistEntry]) async {
        guard let client = await client() else { return }
        let account = accountID
        // Those with no mark from last time first: the title just added on the iPhone is the last of the list. One that
        // is in several lists on Home counts once.
        var seen: Set<String> = []
        var left = entries.filter { $0.owned == nil }.sorted { $0.seerr == nil && $1.seerr != nil }
            .compactMap(\.title.seerrTitle).filter { seen.insert($0.id).inserted }
        while !Task.isCancelled, account == accountID {
            if let asking {
                _ = await asking.value
                continue
            }
            left.removeAll { asked.contains($0.id) }
            // ponytail: each six waits for its slowest. A window that slides, as there, if long lists get marks late.
            let six = left.prefix(6)
            guard !six.isEmpty else { return }
            left.removeFirst(six.count)
            // Not the caller's task: the Mac's starts over when Trakt has taken a title just added, and asked for its
            // page a second time.
            let task = Task {
                // Each page, and whether Seerr answered at all: it has none (500) for a title that TMDB dropped. A
                // proxy's "too many requests", or "Seerr is off", is no answer: it was asked for all sixty.
                let pages = await withTaskGroup(of: (SeerrTitle?, Bool).self) { group in
                    for title in six {
                        group.addTask {
                            do {
                                let page = try await client.title(title.mediaType, tmdbID: title.tmdbID)
                                return (page, true)
                            } catch SeerrError.server(let status) {
                                return (nil, status == 500 || !HTTPStatus.isTemporary(status))
                            } catch { return (nil, false) }
                        }
                    }
                    var pages: [(SeerrTitle?, Bool)] = []
                    for await page in group { pages.append(page) }
                    return pages
                }
                guard account == accountID else { return false }
                asking = nil
                for case (let page?, _) in pages { hold(page) }
                return pages.contains(where: \.1)
            }
            asking = task
            // Seerr is away: each six more would take their ten seconds to say the same. The next to ask tries again.
            guard await task.value else { return }
        }
    }

    fileprivate func hold(_ page: SeerrTitle) {
        known[page.id] = page
        asked.insert(page.id)
    }

    /// Refresh, or a night asleep: what is known stays until its title has been asked for again.
    public func askTitlesAgain() { asked = [] }

    public var profilesSettled: Bool { requestOptions != nil || optionsFailed != nil }

    /// Try Again in Request's menu: a tap asks at once, without the half minute's wait.
    public func retryRequestOptions() async {
        optionsFailed = nil
        await loadRequestOptions()
    }

    /// What Request may ask for, once a session; a failed load is tried again after half a minute, as on the Mac.
    @discardableResult public func loadRequestOptions(refresh: Bool = false) async -> [SeerrMediaType: SeerrRequestOptions]? {
        guard let seerr = await client() else { return nil }
        if !refresh {
            guard optionsFailed.map({ $0.duration(to: .now) > .seconds(30) }) ?? true else { return nil }
            if let requestOptions { return requestOptions }
        }
        let account = accountID
        let load = optionsLoad ?? Task { [weak self] in
            let user = try await seerr.requestUser()
            guard self?.accountID == account else { throw CancellationError() }
            self?.userID = user.id
            return try await seerr.requestOptions(for: user)
        }
        optionsLoad = load
        let result = await load.result
        guard accountID == account else { return nil }
        guard optionsLoad == load else { return requestOptions }
        let options = try? result.get()
        if case .failure(let error) = result { requestOptionsError = error as? SeerrError ?? .unreachable }
        else { requestOptionsError = nil }
        (requestOptions, optionsLoad, optionsFailed) = (options, nil, options == nil ? .now : nil)
        return options
    }

    func recordWatchlistRequest(_ title: SeerrTitle) {
        watchlistRequestedAt[title.id] = .now
        pages[title.id]?.showWatchlistRequest(title)
        requests = [title] + (requests ?? []).filter { $0.id != title.id }
    }

    /// A request found during confirmation can belong to somebody else. Keep it off the person's Requests page.
    func recordWatchlistCheck(_ title: SeerrTitle) {
        watchlistChecks[title.id] = title.status == .notRequested ? .requested : title.status
        outdateRequests()
    }

    func watchlistRequestJustSent(_ id: String) -> Bool {
        watchlistRequestedAt[id].map { $0.duration(to: .now) < .seconds(5) } == true
            && requests?.contains { $0.id == id } == true
    }

    public var watchlistStatuses: [String: SeerrStatus] {
        (requests ?? []).reduce(into: watchlistChecks) { $0[$1.id] = $1.status }
    }

    /// A title just requested here stays requested while Seerr's lists catch up.
    public func shown(_ title: SeerrTitle) -> SeerrTitle {
        let requested = requestedHere.contains(title.id) || watchlistRequestJustSent(title.id)
        // As its page has it: somebody else's request can be left. Not one asked for since, elsewhere.
        if !requested, let gone = withdrawnHere[title.id], title.status != .available, let page = pages[title.id]?.title
        {
            let named = title.openRequests ?? []
            // Discover's names none and can be newer than the page, which has a say only while nobody asks for it.
            if named.isEmpty ? page.status == .notRequested : named.allSatisfy({ gone.contains($0.id) }) {
                return title.standing(as: page)
            }
        }
        return RequestRules.shown(title, page: pages[title.id]?.title, requestedHere: requested ? .requested : nil)
    }

    /// The title's page, kept while the app runs so its state carries between Discover, Search and Requests.
    public func page(_ title: SeerrTitle) -> RequestPageModel {
        if let page = pages[title.id] { return page }
        var title = shown(title)
        // A tile or a page from before another Seerr was connected has that one's request numbers, other titles' here:
        // Cancel Request would withdraw those. This one gives its own with its list and the title's page.
        let listed = requests?.first { $0.id == title.id }
        if listed?.openRequests != title.openRequests { title.openRequests = nil }
        let page = RequestPageModel(title: title, seerr: self)
        pages[title.id] = page
        return page
    }
}

/// A title not in the library: its page from Seerr, Request and Cancel Request.
@MainActor @Observable public final class RequestPageModel {
    public private(set) var title: SeerrTitle
    public private(set) var loaded = false
    /// The last load failed: the page says why, offers Try Again, and Request waits.
    public private(set) var loadFailure: SeerrError?
    public var failed: Bool { loadFailure != nil }
    public private(set) var requesting = false
    /// The profile chosen for 1080p (false) and 4K (true), when the person may choose; else the server's own.
    public var profiles: [Bool: Int] = [:]
    /// Why Seerr said no, until read.
    public var refusal: RequestRefusal?
    @ObservationIgnored private weak var seerr: SeerrModel?
    @ObservationIgnored private var pageLoad = UUID()
    @ObservationIgnored private var asked = ContinuousClock.now
    /// An empty set tracks a movie copy until its quality status changes.
    @ObservationIgnored private var pendingSeasons: [Bool: Set<Int>] = [:]
    private var cancelling = false

    fileprivate func invalidate() { pageLoad = UUID(); seerr = nil }

    fileprivate func showWatchlistRequest(_ title: SeerrTitle) {
        pageLoad = UUID()
        (self.title, loaded, loadFailure) = (title, true, nil)
        Task { await load() }
    }

    init(title: SeerrTitle, seerr: SeerrModel) {
        self.title = title
        self.seerr = seerr
    }

    public var profilesSettled: Bool { seerr?.profilesSettled ?? true }
    public var options: SeerrRequestOptions? { seerr?.requestOptions?[title.mediaType] }
    private var requestableTitle: SeerrTitle { Self.remainingSeasonChoices(for: title) }

    public var choices: [RequestChoice] {
        RequestRules.choices(requestableTitle, options: options, profiles: profiles)
    }

    public var missingProfiles: Bool { RequestRules.missingProfiles(choices, options: options) }
    public var directQuality: RequestQuality? {
        guard let options else { return nil }
        return RequestRules.oneClick(requestableTitle, options: options)
    }
    public var menuLines: [RequestMenuLine] { RequestRules.menuLines(requestableTitle, options: options) }

    public static func remainingSeasonChoices(for title: SeerrTitle) -> SeerrTitle {
        guard title.isPartiallyAvailable else { return title }
        var requestable = title
        if title.partiallyAvailableHD == true && title.hdStatus == .available { requestable.hdStatus = .notRequested }
        if title.partiallyAvailableUHD == true && title.uhdStatus == .available { requestable.uhdStatus = .notRequested }
        return requestable
    }
    /// Not asked for yet, or a quality still open: 4K after 1080p. A cancel on its way does not hold it back: the
    /// page offers Request on the click, before Seerr answers the cancel.
    public var canRequest: Bool {
        guard !failed, !requesting, seerr?.changingAccount == false else { return false }
        return RequestRules.open(title.status) || ((options != nil || title.isPartiallyAvailable) && choices.contains(where: \.open))
    }
    /// The person's own open requests for it, which Cancel Request withdraws.
    public var cancellable: [Int] { RequestRules.cancellable(title, userID: seerr?.userID) }
    /// Cancel Request applies: asked for, with an open request of the person's own.
    public var canCancel: Bool { !failed && !requesting && !cancelling && seerr?.canCancel(title) == true }
    /// What the button itself asks for: the quality last requested while open, else the first open.
    public var defaultQuality: RequestQuality { RequestRules.defaultQuality(choices.filter(\.open), last: seerr?.lastQuality) }
    /// A show's Request asks which seasons first.
    public var asksSeasons: Bool { title.mediaType == .tv }

    /// On its way here: what Seerr says of it changes by itself.
    private var underWay: Bool {
        switch title.status {
        case .requested, .needsApproval, .searching, .downloading: true
        case .notRequested, .declined, .comingSoon, .available: false
        }
    }

    /// While the page is in front: how much has arrived and the time left stood still until it was opened again. Each
    /// minute, as often as Seerr asks Radarr and Sonarr, and at once after a longer time away.
    public func follow(every pause: Duration = .seconds(60)) async {
        while true {
            do { try await Task.sleep(until: asked + pause, clock: .continuous) } catch { return }
            // Asked meanwhile, as the page opened or for what was done on it.
            guard asked + pause <= .now else { continue }
            asked = .now
            if underWay, !requesting, !cancelling { await load(quietly: true) }
        }
    }

    /// The full page, fetched each time it opens so its state is Seerr's latest; what Request may ask for alongside.
    /// `quietly`: nobody asked, so without an answer the page stays as it is.
    public func load(quietly: Bool = false) async {
        let ticket = UUID(); pageLoad = ticket
        asked = .now
        guard let seerr, let client = await seerr.client() else {
            guard pageLoad == ticket, !quietly else { return }
            (loadFailure, loaded) = (.unreachable, true)
            return
        }
        guard pageLoad == ticket else { return }
        loadCritics(seerr, client)
        async let options = seerr.loadRequestOptions()
        do {
            let full = try await client.title(title.mediaType, tmdbID: title.tmdbID)
            guard pageLoad == ticket else { return }
            // For the Watchlist's tile, which Seerr isn't asked about again: a request withdrawn here goes from it too.
            seerr.hold(full)
            var current = full
            for (is4k, seasons) in pendingSeasons {
                let state = is4k ? full.uhdStatus : full.hdStatus
                let partlyAvailable = is4k ? full.partiallyAvailableUHD : full.partiallyAvailableHD
                let requested = (is4k ? full.requestedSeasons4K : full.requestedSeasons) ?? []
                let inLibrary = (is4k ? full.librarySeasons4K : full.librarySeasons) ?? []
                let stillPending = seasons.subtracting(requested).subtracting(inLibrary)
                let finished = state == .declined || (state == .available && partlyAvailable != true)
                if state != .notRequested && (stillPending.isEmpty || finished) {
                    pendingSeasons[is4k] = nil
                    continue
                }
                // Seerr can still say the copy or these seasons are open after accepting the POST.
                if is4k {
                    if state == .notRequested { current.uhdStatus = .requested }
                    if !stillPending.isEmpty { current.requestedSeasons4K = requested + stillPending.sorted() }
                } else {
                    if state == .notRequested { current.hdStatus = .requested }
                    if !stillPending.isEmpty { current.requestedSeasons = requested + stillPending.sorted() }
                }
            }
            if !pendingSeasons.isEmpty || requesting {
                current = RequestRules.shown(current, page: title, requestedHere: .requested)
            } else if full.status == .notRequested {
                seerr.requestedHere.remove(title.id)
                current = seerr.shown(current)
            }
            // Seerr's page doesn't carry the Tomatometer: what its ratings call said stays.
            current.criticsScore = seerr.critics.score(full.mediaType, tmdbID: full.tmdbID) ?? title.criticsScore
            title = current
            loadFailure = nil
            // Home's mark would go on saying something else than this page. A title only others have requested has none,
            // and asking brings none.
            let mark = seerr.watchlistStatuses[full.id]
            if mark != full.status, mark != nil || seerr.canCancel(full) { seerr.outdateRequests() }
        } catch {
            guard pageLoad == ticket, !quietly else { return }
            loadFailure = error as? SeerrError ?? .unreachable
        }
        // Not once Radarr and Sonarr have answered too: only Request's menu needs them, and waits by itself
        // (`profilesSettled`). The page stood without its overview and cast for 6 s while Radarr's disk woke, and for 20
        // with both switched off.
        loaded = true
        _ = await options
    }

    /// The Tomatometer, asked for beside the page and never waited for: its badge lands when Trakt, else Seerr,
    /// answers.
    private func loadCritics(_ seerr: SeerrModel, _ client: SeerrClient) {
        let (type, id, trakt) = (title.mediaType, title.tmdbID, TraktRules.title(title))
        Task { [weak self] in
            guard await seerr.traktScores?(trakt)?.critics == nil else { return }
            let score = await seerr.critics.load(type, tmdbID: id, client: client)
            if let self, let score, self.title.criticsScore != score { self.title.criticsScore = score }
        }
    }

    /// Request's menu Try Again: the profiles asked for at once.
    public func retryOptions() async { await seerr?.retryRequestOptions() }

    /// Asks Seerr once per copy: true once it has them. A refusal is kept to be said. `target` is the menu's pick: a
    /// profile on the quality's default server, kept for the page's next Request, or one of Seerr's other servers,
    /// which is not.
    @discardableResult public func request(_ quality: RequestQuality, to target: RequestTarget? = nil, seasons: [Int]? = nil) async -> Bool {
        guard canRequest, let seerr else { return false }
        requesting = true
        defer { requesting = false }
        // Before it is sent too: Home can ask while it is on its way.
        seerr.outdateRequests()
        defer { seerr.outdateRequests() }
        guard let client = await seerr.client(), self.seerr === seerr else { return false }
        if title.mediaType == .movie && !choices.contains(where: { $0.quality == quality && $0.open }) { return false }
        if quality == .both {
            profiles = [:]
        } else if target?.server == nil {
            profiles[quality == .uhd] = target?.profile
        }
        seerr.lastQuality = quality
        pageLoad = UUID()
        let newlyRequestedHere = seerr.requestedHere.insert(title.id).inserted
        // "1080p and 4K" is two requests: one can go through before the other is refused.
        var sent = 0
        var asking4K = false
        do {
            for (is4k, request) in RequestRules.requests(title, quality: quality, seasons: seasons, options: options, profiles: profiles, target: target) {
                asking4K = is4k
                try await client.request(request)
                guard self.seerr === seerr else { return false }
                sent += 1
                pendingSeasons[is4k, default: []].formUnion(request.seasons ?? [])
                if is4k { title.uhdStatus = .requested } else { title.hdStatus = .requested }
            }
            markRequested(seasons, hd: quality != .uhd, uhd: quality != .hd)
            return true
        } catch {
            guard self.seerr === seerr else { return false }
            let message = (error as? SeerrError)?.message ?? SeerrError.unreachable.message
            if sent > 0 {
                // 1080p goes first: what went through is 1080p.
                markRequested(seasons, hd: true, uhd: false)
                refusal = RequestRefusal(title: asking4K ? "Couldn’t Request 4K" : "Couldn’t Request 1080p", message: message)
            } else {
                // Somebody asked for it meanwhile: the page and its poster say so now, not another Request.
                if error as? SeerrError == .server(status: 409) {
                    Task { await load() }
                } else if newlyRequestedHere {
                    seerr.requestedHere.remove(title.id)
                }
                refusal = RequestRefusal(title: "Couldn’t Request", message: message)
            }
            return false
        }
    }

    private func markRequested(_ seasons: [Int]?, hd: Bool, uhd: Bool) {
        if RequestRules.open(title.status) { title = title.with(status: .requested) }
        if let seasons {
            if hd { title.requestedSeasons = (title.requestedSeasons ?? []) + seasons }
            if uhd { title.requestedSeasons4K = (title.requestedSeasons4K ?? []) + seasons }
        }
        // Seerr's own record of it: the request's ID, so Cancel Request can show.
        Task { await load() }
    }

    /// Cancelled on the tap; put back if Seerr says no.
    @discardableResult public func cancel() async -> Bool {
        guard let seerr, let client = await seerr.client(), canCancel else { return false }
        cancelling = true
        defer { cancelling = false }
        seerr.outdateRequests()
        defer { seerr.outdateRequests() }
        pageLoad = UUID()
        let (before, ids) = (title, cancellable)
        let mine = seerr.requestedHere.remove(title.id)
        title = title.with(status: .notRequested)
        var withdrawn = 0
        do {
            for id in ids {
                // Gone already, withdrawn on Seerr's own page: that is what was asked for.
                do { try await client.cancel(requestID: id) } catch SeerrError.server(status: 404) {}
                guard self.seerr === seerr else { return false }
                withdrawn += 1
            }
            // Both qualities and the seasons open again; Seerr's page says what anyone else still has asked for.
            pendingSeasons = [:]
            seerr.withdrawnHere[title.id, default: []].formUnion(ids)
            seerr.forgetRequest(title.id)
            title.openRequests = title.openRequests?.filter { !ids.contains($0.id) }
            (title.hdStatus, title.uhdStatus, title.requestedSeasons, title.requestedSeasons4K) = (.notRequested, .notRequested, nil, nil)
            Task { await load() }
            return true
        } catch {
            guard self.seerr === seerr else { return false }
            title = before
            if let mine { seerr.requestedHere.insert(mine) }
            // Some went before the refusal: Seerr's page is the truth now.
            if withdrawn > 0 { Task { await load() } }
            refusal = RequestRefusal(title: "Couldn’t Cancel", message: (error as? SeerrError)?.message ?? SeerrError.unreachable.message)
            return false
        }
    }

    /// Seerr's own page for the title.
    public var seerrURL: URL? {
        seerr?.baseURL?.appending(path: "\(title.mediaType.rawValue)/\(title.tmdbID)")
    }
}
