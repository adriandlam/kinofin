import Foundation
import KinofinKit
import Observation

// ponytail: the shared AppModel replaces this once the Mac player branch lets that file move.
@MainActor @Observable public final class SignedInAccounts {
    public enum Phase: Equatable, Sendable { case launching, firstRun, signedIn }

    public private(set) var phase: Phase = .launching
    /// The servers in use: those of the person using Kinofin, and nobody else's.
    public private(set) var servers: [SignedInServer] = []
    public private(set) var serversRevision = 0
    /// Their sign-in on each.
    public private(set) var savedAccounts: [Account] = []
    public private(set) var approvalPeople: [String: FirstRunPerson] = [:]
    /// Everyone signed in, on every server, with a token: Switch User's people.
    public private(set) var allAccounts: [Account] = []
    private var switchUserPictures: [String: URLRequest] = [:]

    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var starting: Task<Void, Never>?
    /// A saved sign-in couldn't be read at launch: the first run's welcome says so, once.
    @ObservationIgnored private var lostSignIn = false
    @ObservationIgnored private var loadID = UUID()
    /// Servers whose address in use hasn't answered with their ID: whatever sits at it gets no token.
    public private(set) var unverified: Set<String> = []
    /// Those of them whose first check since they came into use isn't back: nothing says yet that they are away.
    public private(set) var pending: Set<String> = [] { didSet { if pending != oldValue { pendingSince = .now } } }
    @ObservationIgnored private var pendingSince = ContinuousClock.now
    /// Those of them that have answered at one of their addresses: there, while it is settled which one to use.
    @ObservationIgnored private var answering: Set<String> = []
    /// What stood in the way of each server in use when none of its addresses answered, where the person gave it
    /// headers or trusted its certificate: only they can say what to do about it, so its row in Settings offers that.
    public private(set) var trouble: [String: (url: URL, what: ServerTrouble)] = [:]
    /// The address each server last answered at as itself, since launch.
    @ObservationIgnored private var answered: [String: URL] = [:]
    /// The checks under way: the launch's and `ServerHealth`'s ask a server once between them.
    @ObservationIgnored private var checks: [String: Task<Bool, Never>] = [:]
    /// Servers in use over plain http that have yet to say again who they are (`askAgain`), and the asking under way.
    @ObservationIgnored private var unsure: Set<String> = []
    @ObservationIgnored private var asking: [String: Task<Void, Never>] = [:]
    private let accounts: AccountStore
    private let prefs: Preferences
    public private(set) var identity: ClientIdentity
    private let transport: any HTTPTransport
    private let discover: ServerDiscovery.Search?
    private let sleep: @Sendable (Duration) async -> Void

    public init(
        accounts: AccountStore, identity: ClientIdentity, transport: any HTTPTransport,
        prefs: Preferences = .shared, discover: ServerDiscovery.Search?,
        sleep: @escaping @Sendable (Duration) async -> Void
    ) {
        self.accounts = accounts
        self.prefs = prefs
        self.identity = identity
        self.transport = transport
        self.discover = discover
        self.sleep = sleep
    }

    /// Keychain entries beside the servers' tokens: Trakt's sign-in.
    public func secret(for key: String) async -> String? { await accounts.secret(for: key) }
    public func setSecret(_ value: String?, for key: String) async { await accounts.setSecret(value, for: key) }

    /// Everyone signed in, once each however many servers they are on and whatever their name there.
    public var people: [SwitchUserPerson] {
        SwitchUserPerson.people(allAccounts, current: currentPerson, pictures: switchUserPictures)
    }

    /// Who the app is being used as: the person last chosen in Switch User or signed in, else the first signed in.
    public private(set) var currentPerson: String?
    /// Counts Switch User's choices, for the one tap each gives: somebody signing in or out has a tap of its own.
    public private(set) var switches = 0

    /// Switch User: `person` on the servers they are signed in to, and no other server. Nobody is signed out.
    public func switchUser(to person: String) async {
        guard let chosen = allAccounts.first(where: { $0.belongs(to: person) })?.person, chosen != currentPerson else { return }
        prefs.currentPerson = chosen
        switches += 1
        await loadAccounts()
    }

    /// Somebody else's sign-in on a server the person using Kinofin isn't on; nil for their own servers, and for one
    /// nobody here is signed in to.
    public func others(on server: String) -> Account? {
        servers.contains { $0.id == server } ? nil : allAccounts.first { $0.serverID == server }
    }

    /// Why a title on such a server can't be opened.
    public func elsewhere(_ server: String) -> String? {
        guard let person = currentPerson, let account = others(on: server) else { return nil }
        return "This title is on \(account.serverName), where \(person) isn’t signed in. Switch to \(account.person ?? account.userName) to open it."
    }

    /// Who is signed in, from this device alone: the first frame draws with it and never waits for a server.
    public func load() async {
        let work = loading ?? Task {
            await loadAccounts()
            lostSignIn = await accounts.lostSavedSignIn()
            phase = servers.isEmpty ? .firstRun : .signedIn
        }
        loading = work
        await work.value
    }

    /// `load`, then every server asked once: what sends a request as soon as the app starts (a link, Siri) waits here.
    public func start() async {
        let work = starting ?? Task {
            await load()
            await checkUnverified()
        }
        starting = work
        await work.value
        // Another person's servers, in use only since.
        if !pending.isEmpty { await checkUnverified() }
    }

    /// `start`, for a title: over once one of its `servers` has said who it is and the rest have had
    /// `PageBuilder.patience` since a server last did, not since the tap. One that is asleep held up every title opened
    /// or played in the first seconds of a launch, those it doesn't have too. One that has answered is waited for:
    /// which of its addresses to use can take that patience alone (`ServerAddressSelection`).
    /// `preferred`: it is to play from there, so only that one is waited for, if it is among them.
    public func start(for servers: some Sequence<String>, preferring preferred: String? = nil) async {
        await load()
        var own = Set(servers).intersection(self.servers.map(\.id))
        if let preferred, own.contains(preferred) { own = [preferred] }
        guard !pending.isDisjoint(with: own) else { return }
        Task { await start() }
        while !pending.isDisjoint(with: own), !Task.isCancelled,
            own.isSubset(of: unverified) || !answering.isDisjoint(with: own)
                || .now - pendingSince < PageBuilder.patience * Waits.pace
        { await sleep(.milliseconds(20)) }
    }

    /// Every server that has yet to say who it is, asked at once.
    package func checkUnverified() async {
        await withTaskGroup(of: Void.self) { group in
            for server in unverified { group.addTask { _ = await self.checkAddress(server: server) } }
        }
    }

    /// The app was left, or is on another network: another machine may have a server's plain http address by now. What
    /// is sent there next waits until the server has said again who it is, once for all of it; what is on screen stays.
    public func askAgain() {
        // Those of people not in use too: they are asked once somebody is chosen again.
        for account in allAccounts where account.baseURL.scheme != "https" && !unverified.contains(account.serverID) {
            unsure.insert(account.serverID)
            // Asked on the network before this one.
            checks[account.serverID]?.cancel()
            asking.removeValue(forKey: account.serverID)?.cancel()
        }
    }

    /// Whether `account`'s server is still at the address a client was made for. Without an answer the sign-in is only
    /// held back, and the next request asks again: in the background, where nothing checks, the remote finds its server
    /// back.
    private func isThere(_ account: Account) async -> Bool {
        let id = account.serverID
        while unsure.contains(id) {
            let ask = asking[id] ?? Task { [transport] in
                let found = await ServerAddressSelection.firstAnswering(account) {
                    await ServerHealth.serverID(ServerHealth.request($0), transport: transport)
                }
                guard !Task.isCancelled else { return }
                asking[id] = nil
                if found == account.baseURL { unsure.remove(id) }
            }
            asking[id] = ask
            await ask.value
            if !ask.isCancelled, unsure.contains(id) { return false }
        }
        return answered[id] == account.baseURL
    }

    /// `newPerson`: Add User, whose first sign-in is somebody's of their own even when it was in another's Home.
    public func makeFirstRun(
        from step: FirstRunModel.Step, newPerson: Bool = false, openSignInPage: @escaping @MainActor (URL) -> any SignInPage,
        finish: @escaping @MainActor () -> Void
    ) -> FirstRunModel {
        let made = MadeFirstRun()
        made.newPerson = newPerson
        let model = FirstRunModel(
            start: step, identity: identity, transport: transport, prefs: prefs, discover: discover, sleep: sleep,
            signedIn: { [weak self] account, token in
                guard let self else { return }
                var account = account
                let saved = await self.accounts.accounts()
                // Another person on a server already here takes the name it was given.
                if let other = saved.first(where: { $0.serverID == account.serverID && $0.id != account.id }) {
                    account.serverName = other.serverName
                }
                let was = saved.first { $0.id == account.id }?.person
                let person = self.whose(account, was: was, newPerson: made.newPerson)
                account.person = person
                // Not for somebody who is here and has signed in to another server: that worked.
                let addsNobody =
                    made.newPerson && self.allAccounts.contains { $0.id == account.id && $0.belongs(to: person) }
                made.newPerson = false
                // Signed in, but only until the app quits: Signed In says so rather than look like any other.
                if await self.accounts.add(account, token: token) == .memoryOnly { made.model?.error = FirstRunPresentation.signInNotSaved }
                // It has just answered there. Anyone else on the server may be using another of its addresses.
                self.answered[account.serverID] = account.baseURL
                if self.trouble[account.serverID] != nil { self.trouble[account.serverID] = nil }
                // Whoever signs in is who uses the app next, and whose the next server added here is.
                self.prefs.currentPerson = account.person
                await self.loadAccounts()
                made.model?.excludedServerIDs = Set(self.savedAccounts.map(\.serverID))
                if self.unverified.contains(account.serverID) { _ = await self.checkAddress(server: account.serverID) }
                // Last, for Signed In to say: the page before it would show it as a refusal.
                if addsNobody, made.model?.error == nil { made.model?.error = FirstRunPresentation.alreadyHere(person) }
            }, addAddress: { [weak self] url, id in await self?.addAddress(url, toServer: id) },
            finish: { [weak self] in
                if let self, !self.servers.isEmpty { self.phase = .signedIn }
                finish()
            }, openSignInPage: openSignInPage)
        made.model = model
        // One that is only somebody else's here can be added too.
        model.excludedServerIDs = Set(savedAccounts.map(\.serverID))
        if step == .welcome, lostSignIn {
            lostSignIn = false
            model.error = FirstRunPresentation.lostSignIn
        }
        return model
    }

    /// Whose a new sign-in is. A server the person using Kinofin isn't on yet becomes theirs, whatever their name
    /// there: many people have another on each. A name that is a person here is that person, and signing in again
    /// (`was`) leaves it whose it was.
    private func whose(_ account: Account, was: String?, newPerson: Bool) -> String {
        let known = allAccounts.first { $0.belongs(to: account.userName) }?.person
        if newPerson { return known ?? account.userName }
        let mine = savedAccounts.first { $0.serverID == account.serverID }
        if mine?.id == account.id, let was { return was }
        return known ?? was ?? (mine == nil ? currentPerson : nil) ?? account.userName
    }

    /// First run's Cancel, once a server is signed in (after Add Another Server): back to the app.
    public func endFirstRun() {
        if !servers.isEmpty { phase = .signedIn }
    }

    /// The accounts read again: the Mac's library asks when it has none yet.
    public func reload() async {
        guard phase != .launching else { return await start() }
        await loadAccounts()
        await checkUnverified()
    }

    /// Another way to reach a server already here.
    public func addAddress(_ url: URL, toServer id: String) async {
        await accounts.addAddress(url, toServer: id)
        await loadAccounts()
        _ = await checkAddress(server: id)
    }

    /// One of a server's addresses, taken away in Settings; its last one stays.
    public func removeAddress(_ url: URL, fromServer id: String) async {
        await accounts.removeAddress(url, fromServer: id)
        await loadAccounts()
        _ = await checkAddress(server: id)
    }

    /// Settings › Servers › Custom Headers. They are kept whatever comes of it; nil when they work, or the server is away
    /// and can't say.
    public func setHeaders(_ headers: [ServerHeader], server id: String) async -> String? {
        let saved = await accounts.setHeaders(headers, forServer: id)
        await loadAccounts()
        _ = await checkAddress(server: id)
        // Asked at every address: at home another one can answer, and these are still wrong for the one behind the proxy.
        let addresses = savedAccounts.first { $0.serverID == id }?.httpsAddresses ?? []
        if !headers.isEmpty, addresses.contains(where: { ServerAccess.trouble(at: $0) == .loginPage }) {
            return ServerAccessWords.headersRefused
        }
        return saved == .keychain ? nil : ServerAccessWords.headersNotSaved
    }

    /// Review Certificate…: the one just shown, for the address it was shown at. Only tried out until the server has
    /// answered with it (`findAddress` keeps it then): it may be the Wi-Fi's, and a film opened before, its relay and a
    /// download iOS runs send the sign-in to whatever is trusted, asking nobody.
    public func trust(_ question: CertificateQuestion, server id: String) async {
        ServerAccess.tryOut(question.certificate.fingerprint, at: question.url)
        // One under way was turned away already.
        checks[id]?.cancel()
        _ = await checkAddress(server: id)
    }

    /// The question for a server whose certificate is no longer the one that was fine; nil for any other trouble.
    public func question(server id: String) -> CertificateQuestion? {
        guard let trouble = trouble[id], case .certificate(let certificate) = trouble.what else { return nil }
        return CertificateQuestion(url: trouble.url, certificate: certificate, again: true)
    }

    public func applyIdentity(_ identity: ClientIdentity) async {
        guard self.identity != identity else { return }
        self.identity = identity
        await loadAccounts()
    }

    public func rename(server: String, to name: String) async {
        await accounts.rename(server: server, to: name)
        await loadAccounts()
    }

    /// "Sign out of <server>?": everyone signed in there, so nobody else quietly takes over.
    func signOut(accountID: String) async {
        guard let account = savedAccounts.first(where: { $0.id == accountID }) else { return }
        await signOut(await accounts.accounts().filter { $0.serverID == account.serverID })
    }

    /// The Mac's Sign Out is one person's, from the row that names them.
    public func signOut(_ people: [Account]) async {
        // As they are now: a page may hold one from before its server got its headers, or another address.
        let people = await accounts.accounts().filter { known in people.contains { $0.id == known.id } }
        await Self.signOut(people, from: accounts, identity: identity, transport: transport,
            unverifiedServers: Set(people.filter { !hasAnswered($0) || unsure.contains($0.serverID) }.map(\.serverID)))
        await loadAccounts()
        for account in people { await pages?.forget(server: account.serverID, user: account.userID) }
        if allAccounts.isEmpty { await pages?.removeAll() }
        if servers.isEmpty { phase = .firstRun }
        let (gone, nobodyLeft) = leaving(people)
        for person in gone { RecentSearches(defaults: prefs.defaults, person: person).clear() }
        if nobodyLeft { prefs.forgetPeople() }
        await onSignOut?(gone, nobodyLeft)
    }

    /// Who is on no server any more once `accounts` are signed out, and whether nobody is left. Sign Out goes by this, and
    /// so does its question.
    private func leaving(_ accounts: [Account]) -> (gone: Set<String>, nobodyLeft: Bool) {
        // Not one whose sign-in is lost (a new iPhone set up from a backup): nobody could sign that one out as well.
        let left = allAccounts.filter { one in !accounts.contains { $0.id == one.id } }
        let names = Set(accounts.map { $0.person ?? $0.userName })
        return (names.filter { name in !left.contains { $0.belongs(to: name) } }, left.isEmpty)
    }

    /// What Sign Out's question says of `onSignOut`: nil when nothing goes but the servers.
    public func alsoSignedOut(with accounts: [Account], trakt: TraktModel?, seerr: SeerrModel?) -> String? {
        let (gone, nobodyLeft) = leaving(accounts)
        return switch (gone.contains { trakt?.isSignedIn($0) == true }, nobodyLeft && seerr?.seerrAddress != nil) {
        case (true, true): String(localized: "This also signs out of Trakt and Seerr.")
        case (true, false): String(localized: "This also signs out of Trakt.")
        case (false, true): String(localized: "This also signs out of Seerr.")
        case (false, false): nil
        }
    }

    /// The pages kept on this device: each person's go with their sign-in.
    @ObservationIgnored public var pages: PageStore?
    /// Who the person using Kinofin is on a server, for what is kept there under their name.
    public func userID(on server: String) -> String? { servers.first { $0.id == server }?.client.userID }

    /// Who is on no server any more, and whether nobody is left. What they had beside Jellyfin goes with them: their Trakt,
    /// and the Seerr everybody shares with the last of them. Kept, the next person's films went into their Trakt history.
    @ObservationIgnored public var onSignOut: (@MainActor (_ gone: Set<String>, _ nobodyLeft: Bool) async -> Void)?

    private static func signOut(
        _ accounts: [Account], from store: AccountStore, identity: ClientIdentity, transport: any HTTPTransport,
        unverifiedServers: Set<String> = []
    ) async {
        // Ended on the server too: forgotten only here, the token went on working.
        var requests: [Task<Void, Never>] = []
        var connected: [Task<Void, Never>] = []
        for account in accounts {
            if let token = await store.token(for: account) {
                let request = Task {
                    var address = account.baseURL
                    // An unverified address may now belong to another server.
                    if unverifiedServers.contains(account.serverID) {
                        guard let verified = await ServerAddressSelection.firstAnswering(account, probe: {
                            await ServerHealth.serverID(ServerHealth.request($0), transport: transport)
                        }) else { return }
                        address = verified
                    }
                    let client = JellyfinClient(
                        baseURL: address, identity: identity, token: token, userID: account.userID, transport: transport)
                    try? await client.logout()
                }
                requests.append(request)
                if !unverifiedServers.contains(account.serverID) { connected.append(request) }
            }
            await store.remove(account)
        }
        // The server ends this device's session with it, and its sockets. One closed from here in the same moment can end
        // Jellyfin itself (10.10 to 12.4, jellyfin#18053), so ours go only after the answer. A server that is away never
        // gives one, and signing out mustn't hang on it.
        _ = await Task { [connected] in for request in connected { await request.value } }
            .value(within: .seconds(2) * Waits.pace, cancelling: false)
        let addresses = accounts.flatMap(\.addresses)
        guard addresses.contains(where: ServerAccess.isGuarded) else { return }
        Task { [requests] in
            for request in requests { await request.value }
            await store.forgetAccess(to: addresses)
        }
    }

    /// The servers as they are now, for a title that has played a while. `lost` is looked for at its other addresses
    /// when it no longer answers at the one in use: in the background nothing else does. One whose sign-in is held back
    /// is asked at its only address too, and has it back as soon as it answers.
    package func servers(finding lost: String?) async -> [SignedInServer] {
        guard let account = savedAccounts.first(where: { $0.serverID == lost }),
            account.addresses.count > 1 || unverified.contains(account.serverID)
        else { return servers }
        let there = unverified.contains(account.serverID)
            ? nil : await ServerHealth.serverID(ServerHealth.request(account.baseURL), transport: transport)
        if there != lost || unverified.contains(account.serverID) { _ = await checkAddress(server: account.serverID) }
        return servers
    }

    func checkAddress(server: String) async -> Bool {
        let check = checks[server] ?? Task { await findAddress(server: server) }
        checks[server] = check
        let found = await withTaskCancellationHandler { await check.value } onCancel: { check.cancel() }
        if checks[server] == check { checks[server] = nil }
        // Called off by another that waited for it (the app was left): this one still wants to know.
        return check.isCancelled && !Task.isCancelled ? await checkAddress(server: server) : found
    }

    private func findAddress(server: String) async -> Bool {
        guard let account = savedAccounts.first(where: { $0.serverID == server }) else { return false }
        var tried: [URL: String] = [:]
        func ask() async -> URL? {
            for url in account.addresses { tried[url] = ServerAccess.onTrial(at: url) }
            return await ServerAddressSelection.firstAnswering(account) { [self, transport] in
                let id = await ServerHealth.serverID(ServerHealth.request($0), transport: transport)
                if id == server { await MainActor.run { _ = answering.insert(server) } }
                return id
            }
        }
        defer { answering.remove(server) }
        var url = await ask()
        // It answered last time: one lost question doesn't make it away. The Wi-Fi or VPN of a phone coming back to the app
        // is often still waking, and Play stayed grey until the next check, 30 seconds later. Asked here, before its
        // sign-in is held back, not only in `ServerHealth`.
        if url == nil, answered[server] != nil, !Task.isCancelled {
            await sleep(.seconds(1))
            if !Task.isCancelled { url = await ask() }
        }
        guard !Task.isCancelled else { return false }
        // Another address added, or another person chosen, meanwhile: this answer is about the last one.
        guard savedAccounts.contains(account) else { return await findAddress(server: server) }
        answered[server] = url
        if url != nil { unsure.remove(server) }
        // It said so with a certificate that was only tried out (`trust`), which is its own then. Not with one that is
        // tried out only since it was asked.
        let proven = url.flatMap { tried[$0] == ServerAccess.onTrial(at: $0) ? tried[$0] : nil }
        // Written only when there is something to say: what shows it draws again.
        let trouble = url != nil ? nil : account.addresses.lazy.compactMap { Self.trouble(at: $0, of: account) }.first
        if trouble != nil || self.trouble[server] != nil { self.trouble[server] = trouble }
        if let url, url != account.baseURL { await accounts.use(url, forServer: server) }
        if let url, let proven {
            await accounts.trust(proven, at: url, ofServer: server)
        } else if let url, account.certificates != nil, ServerAccess.trusted(at: url) == nil {
            await accounts.dropCertificate(at: url)
        }
        // Its sign-in given or taken away, its certificate kept, or another address in use.
        if (url ?? account.baseURL) != account.baseURL || proven != nil
            || hasAnswered(account) == unverified.contains(server)
        {
            await loadAccounts()
        }
        pending.remove(server)
        return url != nil
    }

    /// Only what the person gave this server can have stopped working. Any other is no more than out of reach: a
    /// hotel's Wi-Fi answers every https address with its own certificate or sign-in page, and nobody may be led to
    /// trust that one, or to send it their headers.
    private static func trouble(at url: URL, of account: Account) -> (url: URL, what: ServerTrouble)? {
        guard let what = ServerAccess.trouble(at: url) else { return nil }
        let counts = switch what {
        case .certificate(let refused): account.mayTrust(refused, at: url)
        // Headers the Keychain has lost are asked for again. A page behind a certificate that is only tried out is most
        // likely the Wi-Fi's.
        case .loginPage:
            account.hasHeaders == true || ServerAccess.isGuarded(url) && ServerAccess.onTrial(at: url) == nil
        }
        return counts ? (url, what) : nil
    }

    private func hasAnswered(_ account: Account) -> Bool {
        !account.mustAnswerFirst || answered[account.serverID] == account.baseURL
    }

    private func loadAccounts() async {
        let ticket = UUID(); loadID = ticket
        var found: [SignedInServer] = []
        var inUse: [Account] = []
        var people: [String: FirstRunPerson] = [:]
        var all: [(Account, String)] = []
        var signedOut: [Account] = []
        await accounts.loadHeaders()
        for account in await accounts.accounts() {
            guard let token = await accounts.token(for: account) else { signedOut.append(account); continue }
            all.append((account, token))
        }
        guard loadID == ticket else { return }
        let saved = all.map(\.0) + signedOut
        // Signed out, they are gone from the list, and this run's log may still name where they were.
        DiagnosticsReport.hide(saved.flatMap { [$0.baseURL] + $0.addresses })
        if saved.contains(where: { $0.person == nil }) {
            await accounts.setPeople(SwitchUserPerson.settle(saved, choices: prefs.activeUsers))
            return await loadAccounts()
        }
        // Nobody chosen, or nobody by that name any more: the first who signed in.
        let person = (all.first { $0.0.belongs(to: prefs.currentPerson ?? "") } ?? all.first)?.0.person
        // Their sign-in on each server: the newest, should a server have made their name anew.
        let theirs = Dictionary(all.compactMap { $0.0.belongs(to: person ?? "") ? ($0.0.serverID, $0.0.id) : nil }, uniquingKeysWith: { $1 })
        var pictures: [String: URLRequest] = [:]
        for (account, token) in all {
            // A different server may now be at the old LAN address. It gets no token, even for portraits.
            let verified = hasAnswered(account)
            var picture = account.face(maxWidth: 128).map { URLRequest(url: $0.url(baseURL: account.baseURL)) }
            picture?.setValue(identity.authorization(token: verified ? token : nil), forHTTPHeaderField: "Authorization")
            if let picture, pictures[account.id] == nil { pictures[account.id] = picture }
            guard theirs[account.serverID] == account.id else { continue }
            inUse.append(account)
            if people[account.serverID] == nil { people[account.serverID] = FirstRunPerson(id: account.userID, name: account.userName, picture: picture) }
            found.append(SignedInServer(id: account.serverID, name: account.serverName, client: JellyfinClient(
                baseURL: account.baseURL, identity: identity, token: verified ? token : nil, userID: account.userID,
                transport: verified ? transport : NoAnswer(),
                isThere: { [weak self, plain = account.baseURL.scheme != "https"] in
                    plain ? await self?.isThere(account) ?? true : ServerAccess.onTrial(at: account.baseURL) == nil
                }), addresses: account.addresses))
        }
        // The servers stay in the order they were first signed in to, whoever is in use: the Mac's order.
        let order = all.map(\.0.serverID)
        inUse.sort { (order.firstIndex(of: $0.serverID) ?? 0) < (order.firstIndex(of: $1.serverID) ?? 0) }
        found.sort { (order.firstIndex(of: $0.id) ?? 0) < (order.firstIndex(of: $1.id) ?? 0) }
        let before = Set(savedAccounts.map(\.serverID))
        savedAccounts = inUse
        currentPerson = person
        unverified = Set(inUse.filter { !hasAnswered($0) }.map(\.serverID))
        pending = unverified.filter { pending.contains($0) || !before.contains($0) }
        allAccounts = all.map(\.0)
        switchUserPictures = pictures
        servers = found
        approvalPeople = people
        serversRevision += 1
    }
}

extension Account {
    /// Over plain http anything can sit at an address, and of several only one may answer here: it says who it is
    /// before it gets the sign-in. One https address has its certificate to say so, but not one trusted by hand, which
    /// nobody vouches for.
    var mustAnswerFirst: Bool {
        addresses.count > 1 || baseURL.scheme != "https" || ServerAccess.trusted(at: baseURL) != nil
    }

    /// Whether the person may be asked about a certificate refused at `url`: where they trusted one by hand, as it may
    /// have another by now, or trusted this very one before the server showed one that everybody trusts.
    func mayTrust(_ refused: ServerCertificate, at url: URL) -> Bool {
        ServerAccess.trusted(at: url) != nil
            || certificates?[url.absoluteString]?.fingerprint == refused.fingerprint
    }

    /// The only ones custom headers are ever sent to.
    public var httpsAddresses: [URL] { addresses.filter { $0.scheme == "https" } }
    /// The server's custom headers, the same at each of them.
    public var headers: [ServerHeader] {
        httpsAddresses.lazy.map(ServerAccess.headers).first { !$0.isEmpty } ?? []
    }
}

/// For a server that hasn't said who it is: nothing is sent to whatever sits at its address, and each request fails as it
/// would with the server away.
private struct NoAnswer: HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { throw JellyfinError.unreachable }
}

/// A row of Switch User: a person, the servers they're signed in to, whether the app is theirs now.
public struct SwitchUserPerson: Identifiable, Equatable, Sendable {
    public let name: String
    public var id: String { name.lowercased() }
    /// "Bristol and Edinburgh".
    public let servers: String
    public let current: Bool
    public let picture: URLRequest?
    /// Their face, wherever it is shown.
    public var face: FirstRunPerson { FirstRunPerson(id: id, name: name, picture: picture) }

    public init(name: String, servers: String, current: Bool, picture: URLRequest? = nil) {
        (self.name, self.servers, self.current, self.picture) = (name, servers, current, picture)
    }

    /// Each person once, in the order first signed in; their servers in the order Settings lists those.
    public static func people(_ accounts: [Account], current: String?, pictures: [String: URLRequest] = [:]) -> [Self] {
        let order = accounts.map(\.serverID)
        return accounts.reduce(into: []) { people, account in
            let name = account.person ?? account.userName
            guard !people.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return }
            let theirs = accounts.filter { $0.belongs(to: name) }
                .sorted { order.firstIndex(of: $0.serverID)! < order.firstIndex(of: $1.serverID)! }
            people.append(Self(name: name, servers: FirstRunPresentation.serverNames(theirs.map(\.serverName)),
                current: current.map(account.belongs) ?? false, picture: theirs.lazy.compactMap { pictures[$0.id] }.first))
        }
    }

    /// Whose each sign-in is (account ID → person), for an accounts.json of builds up to 23, which doesn't say. Those
    /// had one account in use on every server (`choices`, else the first signed in), whoever was chosen, and no server
    /// may leave somebody's Home because their name there is another. So every name is the first person's, those in use
    /// asked first, but for one on a server they are on already: that is somebody else.
    static func settle(_ accounts: [Account], choices: [String: String]) -> [String: String] {
        var inUse: [String: String] = [:]
        for account in accounts where inUse[account.serverID] == nil || choices[account.serverID] == account.userID {
            inUse[account.serverID] = account.id
        }
        var people: [String: String] = [:]
        var firsts: Set<String> = []
        for account in accounts.prefix(1) + accounts.filter({ inUse[$0.serverID] == $0.id }) + accounts where people[account.id] == nil {
            let theirs = accounts.filter { $0.userName.caseInsensitiveCompare(account.userName) == .orderedSame }
            let servers = Set(theirs.map(\.serverID))
            let isFirst = firsts.isDisjoint(with: servers)
            for one in theirs { people[one.id] = isFirst ? accounts[0].userName : theirs[0].userName }
            if isFirst { firsts.formUnion(servers) }
        }
        return people
    }
}

/// The first run a sign-in belongs to, for its closure to speak to once the model exists.
@MainActor private final class MadeFirstRun {
    weak var model: FirstRunModel?
    var newPerson = false
}
