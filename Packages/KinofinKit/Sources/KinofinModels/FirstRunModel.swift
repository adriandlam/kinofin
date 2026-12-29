import Foundation
import KinofinKit
import Observation

/// First run's steps and what each holds. The Add Server sheet runs the same model.
@MainActor @Observable public final class FirstRunModel {
    public enum Step: Hashable, Sendable { case welcome, chooseServer, enterAddress, username, password, quickConnect, signedIn, awayAddress }

    public enum AddressState: Equatable {
        case idle, checking
        case found(PublicSystemInfo)
        case failed(String)
    }

    /// The steps that led here; the last is the one showing.
    public private(set) var path: [Step]
    public var step: Step { path[path.count - 1] }
    /// The path as a stack shows it. Signing in starts the path over, and a stack given that alone turned back to its first
    /// page before Signed In came: Signed In goes on top of the pages that led to it.
    public var shownPath: [Step] { path.first == .signedIn ? signedInFrom + path : path }
    private var signedInFrom: [Step] = []
    /// True when the last move went forward, so the next step arrives from the trailing side.
    public private(set) var forward = true

    // Choose a Server
    public private(set) var discovered: [DiscoveredServer] = []
    public private(set) var searching = false
    public var selectedServer: DiscoveredServer? {
        didSet {
            if selectedServer != oldValue { forgetAccess() }
            if selectedServer != nil, !address.isEmpty { address = "" }
        }
    }
    /// Servers already signed in to: the list leaves them off.
    public var excludedServerIDs: Set<String> = []
    /// The address step opens by itself once, when nothing answered on this network.
    private var openedAddressForYou = false

    // Enter an Address
    public var address = "" {
        didSet {
            guard address != oldValue else { return }
            if !address.isEmpty { selectedServer = nil }
            if case .failed = addressState { addressState = .idle }
            forgetAccess()
        }
    }
    public private(set) var addressState: AddressState = .idle

    // A login proxy in front of the server, or a certificate nobody vouches for
    /// Where something else answered in Jellyfin's place, over https: the Custom Headers form shows until the address is
    /// changed, also while it is asked again. An address is always asked without them first.
    private var blocked: URL?
    /// On the pages that ask an address, and Sign In on a server that is here already: on any other a header half typed
    /// held back a Continue that has nothing to do with it.
    public var needsHeaders: Bool { blocked != nil && [.enterAddress, .awayAddress, .username].contains(step) }
    public var headers = HeaderForm()
    /// Everywhere they will go: a server's headers are the same at all of its https addresses.
    public var headerAddresses: [URL] {
        let known = signedInAccount?.httpsAddresses ?? []
        return known + [blocked].compactMap { $0 }.filter { !known.contains($0) }
    }
    /// The certificate to ask about, until it is answered.
    public var question: CertificateQuestion?
    /// Takes back what was typed and trusted on the way: nothing stays of a server nobody signs in to.
    @ObservationIgnored private var undo: [@Sendable () -> Void] = []

    // The server chosen, and how to sign in to it
    /// The account Sign In was opened for (`signIn(to:)`).
    @ObservationIgnored private var saved: Account?
    public private(set) var serverURL: URL?
    public private(set) var serverInfo: PublicSystemInfo?
    public private(set) var publicUsers: [PublicUser] = []
    public private(set) var quickConnectAvailable = false
    /// The SSO plugin's provider, when the server's login page offers one Kinofin can sign in with.
    public private(set) var sso: (label: String, path: String)?
    /// Quick Connect reached through Sign In with SSO.
    public private(set) var viaSSO = false
    /// The sign-in window, and how many pages Quick Connect still opens in it by itself, each once the one before is
    /// closed: the provider's sign-in, then the code's.
    private var window: (any SignInPage)?
    private var pagesLeft = 0

    // Sign In
    // Only typing takes the reason away. A field also writes back what it holds, at any time, and what was wrong with a
    // password was gone before anybody could read it.
    public var username = "" { didSet { if username != oldValue { error = nil } } }
    public var password = "" { didSet { if password != oldValue, !password.isEmpty { error = nil } } }
    public private(set) var signingIn = false
    /// The sign-in under way was started by Sign In with SSO, so the spinner belongs in that button.
    public private(set) var signingInWithSSO = false
    public private(set) var quickConnectCode: String?
    public private(set) var signedInName: String?
    public private(set) var signedInAccount: Account?
    /// Set once Signed In's away-from-home address is checked and kept.
    public private(set) var awayAdded = false
    public var error: String?
    /// Why the address or the sign-in was refused, whichever the page is on.
    public var refusal: String? { if case .failed(let reason) = addressState { reason } else { error } }
    /// Under those words, Share Diagnostics: it has failed again, with nothing gone right since. The local network refused
    /// has a button of its own.
    public var offersDiagnostics: Bool { refusal != nil && failedAgain && !needsLocalNetwork }
    private var failedAgain = false
    @ObservationIgnored private var failures = RepeatedFailure()
    private nonisolated static let log = KinofinLog(category: "servers")

    var ownerName: String? { prefs.ownerName }

    private let prefs: Preferences
    private let identity: ClientIdentity
    private let transport: any HTTPTransport
    /// Both apps search. Without it, as in some tests, the address step comes first.
    private let discover: ServerDiscovery.Search?
    private let sleep: @Sendable (Duration) async -> Void
    private let signedIn: @MainActor (Account, String) async -> Void
    private let addAddress: @MainActor (URL, String) async -> Void
    private let finish: @MainActor () -> Void

    public init(
        start: Step, identity: ClientIdentity, transport: any HTTPTransport, prefs: Preferences,
        discover: ServerDiscovery.Search?,
        sleep: @escaping @Sendable (Duration) async -> Void,
        signedIn: @escaping @MainActor (Account, String) async -> Void,
        addAddress: @escaping @MainActor (URL, String) async -> Void = { _, _ in },
        finish: @escaping @MainActor () -> Void,
        openSignInPage: @escaping @MainActor (URL) -> any SignInPage
    ) {
        path = [start]
        self.prefs = prefs
        self.identity = identity
        self.transport = transport
        self.discover = discover
        self.sleep = sleep
        self.signedIn = signedIn
        self.addAddress = addAddress
        self.finish = finish
        self.openSignInPage = openSignInPage
    }

    deinit { undo.reversed().forEach { $0() } }

    // MARK: Moving

    public var canGoBack: Bool { path.count > 1 && step != .signedIn }

    public var canContinue: Bool {
        if needsHeaders, !headers.isReady { return false }
        return switch step {
        case .welcome, .signedIn: true
        case .chooseServer: selectedServer != nil && addressState != .checking
        case .enterAddress, .awayAddress: !address.trimmingCharacters(in: .whitespaces).isEmpty && addressState != .checking
        case .username: !username.trimmingCharacters(in: .whitespaces).isEmpty
        case .password: !signingIn
        case .quickConnect: false
        }
    }

    /// Settings enters both credentials on the same page. Jellyfin also accepts accounts with no password.
    public var canSubmitCredentials: Bool { step == .username && canContinue && !signingIn && addressState != .checking }

    public func submitCredentials() async {
        guard canSubmitCredentials else { return }
        // Opened on a server that hasn't answered: asked again, and nothing is sent until it has said who it is.
        if case .failed = addressState { await checkServer() }
        guard case .found = addressState else { return }
        await signIn()
    }

    public func go(to next: Step) {
        // A double tap opened the page twice, and Back from the second Quick Connect took the first one's code away.
        guard next != step else { return }
        clearFailures()
        forward = true
        path.append(next)
    }

    public func back() {
        guard canGoBack else { return }
        clearFailures()
        forward = false
        if step == .password { password = "" }
        // Another server may be chosen next: it is never sent what was typed for this one.
        if step == .username { (username, password) = ("", "") }
        if step == .quickConnect {
            viaSSO = false
            pagesLeft = 0
            quickConnectCode = nil
        }
        path.removeLast()
    }

    /// What failed belongs to the page it happened on.
    private func clearFailures() {
        error = nil
        if case .failed = addressState { addressState = .idle }
    }

    public func next() async {
        guard canContinue else { return }
        switch step {
        case .welcome: go(to: discover == nil ? .enterAddress : .chooseServer)
        case .chooseServer:
            if let selectedServer {
                // As if typed: a server can be told to name an address without its port.
                let addresses = [selectedServer.address, selectedServer.fallback].compactMap { $0 }
                    .flatMap { (try? ServerAddress.toTry($0.absoluteString)) ?? [$0] }
                await check(addresses, reaching: selectedServer.id)
            }
        case .enterAddress:
            do {
                await check(try ServerAddress.toTry(address))
            } catch {
                refuse(AddressFailure(.invalidAddress))
            }
        case .username: go(to: .password)
        case .password: await signIn()
        case .quickConnect: break
        case .signedIn: finish()
        case .awayAddress: await checkAwayAddress()
        }
    }

    /// Settings already has the server: Sign In shows at once, with no address page behind it, and the server is asked
    /// meanwhile (`checkServer`). `name`: who signs in, when that is known.
    public func signIn(to account: Account, as name: String = "") {
        reset()
        saved = account
        serverURL = account.baseURL
        serverInfo = PublicSystemInfo(id: account.serverID, serverName: account.serverName, version: "")
        username = name
        path = [.username]
    }

    /// Whether the server Sign In opened on is still itself, who signs in there, and how.
    public func checkServer() async {
        guard let serverURL, let serverInfo else { return }
        await check([serverURL], reaching: serverInfo.id)
    }

    // MARK: Away from home

    /// Signed in at an address that answers only on this network: Signed In offers the one for away from home.
    public var needsAwayAddress: Bool {
        guard step == .signedIn || step == .awayAddress, let serverURL else { return false }
        return ServerAddress.isLocalNetwork(serverURL) && !awayAdded
    }

    /// Settings already has the account; the existing away-address check still verifies the server ID.
    public func addAwayAddress(for account: Account) {
        reset()
        serverURL = account.baseURL
        serverInfo = PublicSystemInfo(id: account.serverID, serverName: account.serverName, version: "")
        signedInAccount = account
        signedInName = account.userName
        // Its proxy most likely stands in front of this address too.
        headers = HeaderForm(saved: account.headers)
        // Settings' sheet opens on this step alone: there is no first-run page under it to go back to.
        forward = true
        path = [.awayAddress]
    }

    public func addAwayAddress() {
        address = ""
        addressState = .idle
        go(to: .awayAddress)
    }

    /// The same server, by its ID, at another address: kept beside the first. The sign-in already works there.
    private func checkAwayAddress() async {
        guard let serverInfo else { return }
        sendHeaders()
        addressState = .checking
        do {
            let url = try await Self.address(address, reaching: serverInfo.id, identity: identity, transport: transport)
            await addAddress(url, serverInfo.id)
            keepAccess()
            gotThrough()
            awayAdded = true
            addressState = .idle
            back()
        } catch let failure as AddressFailure {
            refuse(failure)
        } catch {
            addressState = .idle
        }
    }

    /// Why an address, or a sign-in, came to nothing: the words for the person, and what the log says of it (`logLine`).
    public struct AddressFailure: Error, Equatable {
        public internal(set) var message: String
        var kind: String
        /// The one that answered, or all of them when none did.
        var asked: [URL] = []
        var status: Int?
        /// Where something that isn't Jellyfin answered over https: headers may get past it.
        var blocked: URL?
        var question: CertificateQuestion?
    }

    private func refuse(_ failure: AddressFailure) {
        note(failure)
        // Whatever was typed: who can't get in tries one address after another. A certificate to ask about counts by
        // itself: a typing mistake put right can end there, and Trust lets the person in.
        if failure.message != Self.localNetworkRefused {
            failedAgain = failures.failed([failure.question == nil ? "address" : "certificate"])
        }
        // The form goes under the address it is for: from the list, on to the address step with that one in the field.
        if let url = failure.blocked, step == .chooseServer {
            go(to: .enterAddress)
            // The same server: a certificate trusted on the way stays trusted.
            let trusted = undo
            undo = []
            address = url.absoluteString
            undo = trusted
        }
        addressState = .failed(failure.message)
        if let url = failure.blocked { blocked = url }
        question = failure.question
        // Sign In is on a server that was fine before. If the person trusted its certificate, it may have another by
        // now. If everybody did, this is most likely not the server at all, and nobody is asked to trust it.
        guard step == .username, let shown = question else { return }
        if saved?.mayTrust(shown.certificate, at: shown.url) == true {
            question = CertificateQuestion(url: shown.url, certificate: shown.certificate, again: true)
        } else {
            question = nil
            // One that ran out is most likely its own after all, and what `failure` says of it helps.
            guard !shown.certificate.hasRunOut else { return }
            addressState = .failed(EmptyStateWords.blocked(serverInfo?.serverName ?? "", .untrustedCertificate))
        }
    }

    // MARK: For the report

    private func note(_ failure: AddressFailure) {
        let line = Self.logLine(place, failure, typed: try? ServerAddress(userInput: address).baseURL)
        Self.log.error("\(line, privacy: .public)")
    }

    /// A line in the log each time somebody doesn't get to their server, as nothing else tells us. Never the address, a
    /// name, or a word of what answered: a path can be a tunnel's secret, and a login page can say whose it is.
    nonisolated static func logLine(_ place: String, _ failure: AddressFailure, typed: URL?) -> String {
        var facts = [failure.kind] + Set(failure.asked.compactMap(\.scheme)).sorted()
        if let typed {
            facts.append(typed.port == nil ? "port guessed" : "port typed")
            facts.append(typed.path().isEmpty ? "no path" : "path typed")
        }
        if let status = failure.status { facts.append("status \(status)") }
        return "\(place): " + facts.joined(separator: ", ")
    }

    private var place: String {
        switch step {
        case .awayAddress: "Address away from home"
        case .username, .password: "Sign-in"
        case .quickConnect: "Quick Connect"
        default: path.first == .welcome ? "First run" : "Add Server"
        }
    }

    /// The next failure is a first one again.
    private func gotThrough() {
        failures.worked()
        failedAgain = false
    }

    // MARK: Login proxies and certificates

    /// The certificate is the server's own, the person says: that one passes here from now on, and the address is asked
    /// again.
    public func trust(_ question: CertificateQuestion) async {
        gotThrough()
        self.question = nil
        tryOut(at: question.url) { ServerAccess.tryOut(question.certificate.fingerprint, at: question.url) }
        if step == .username { await checkServer() } else { await next() }
    }

    /// What the form holds goes to the address that asked for it and to no other.
    private func sendHeaders() {
        guard needsHeaders, let blocked else { return }
        tryOut(at: blocked) { ServerAccess.setHeaders(headers.headers, at: blocked) }
    }

    private func tryOut(at url: URL, _ change: () -> Void) {
        let headers = ServerAccess.headers(at: url)
        undo.append {
            ServerAccess.setHeaders(headers, at: url)
            ServerAccess.tryOut(nil, at: url)
        }
        change()
    }

    /// The server is somebody's now, and the accounts keep what it needs.
    private func keepAccess() {
        undo = []
        (blocked, headers) = (nil, HeaderForm())
    }

    /// Another address. What was typed stays in the form, for when the address had a typing mistake in it.
    private func forgetAccess() {
        undo.reversed().forEach { $0() }
        undo = []
        (blocked, question) = (nil, nil)
    }

    /// Another address typed for a server already signed in to. It is returned only when it answers as that server,
    /// so the sign-in never goes elsewhere. What was left out of it is guessed as in first run (`ServerAddress.toTry`).
    /// Throws `AddressFailure` with words for the person, or `CancellationError`.
    public static func address(
        _ input: String, reaching serverID: String, identity: ClientIdentity, transport: any HTTPTransport
    ) async throws -> URL {
        guard let addresses = try? ServerAddress.toTry(input) else { throw AddressFailure(.invalidAddress) }
        return try await find(at: addresses, reaching: serverID, identity: identity, transport: transport).url
    }

    /// Not a `do` and a `catch` that each return: optimised, Swift 6.4 can lose what the first gave (swiftlang/swift#93118).
    private static func answer(of client: JellyfinClient) async -> Result<(url: URL, info: PublicSystemInfo), any Error>
    {
        let asked = Task { try await client.identified() }
        return await withTaskCancellationHandler {
            await asked.result
        } onCancel: {
            asked.cancel()
        }
    }

    /// The first of `addresses` that answers as a server Kinofin can use, and as `serverID` when that is known.
    private static func find(
        at addresses: [URL], reaching serverID: String?, identity: ClientIdentity, transport: any HTTPTransport
    ) async throws -> (url: URL, info: PublicSystemInfo) {
        DiagnosticsReport.hide(addresses)
        var why: Unreachable?
        // Asked again only when the person allowed the local network while Kinofin was looking into the silence.
        for _ in 0..<2 where why == nil {
            var failure: AddressFailure?
            // Side by side: a firewall that drops what it doesn't know held https for ten seconds, with Jellyfin's own port
            // next on the list. Each still goes before those after it while it answers within `patience`.
            let said = await answers(
                to: addresses.map { url in
                    { @Sendable in
                        await answer(of: JellyfinClient(baseURL: url, identity: identity, transport: transport))
                    }
                }, patience: ServerAddress.patience, first: true,
                enough: { (try? $0.get()).map { serverID == nil || $0.info.id == serverID } == true })
            try Task.checkCancellation()
            for (_, answer) in said {
                do {
                    let found = try answer.get()
                    if serverID == nil || found.info.id == serverID { return found }
                    failure =
                        failure
                        ?? AddressFailure(
                            message: "That address reaches a different server.", kind: "differentServer",
                            asked: [found.url]
                        )
                } catch let refusal as JellyfinClient.Refusal {
                    switch refusal.error {
                    // Silence says the least: the next address may answer, and why is asked once none has.
                    case .unreachable: break
                    // Jellyfin itself, so no other address says more.
                    case .unsupportedVersion: throw Self.failure(refusal)
                    // Jellyfin is there and only busy, or off: that says more than what another port's page showed.
                    case .server(let status) where HTTPStatus.isTemporary(status): failure = Self.failure(refusal)
                    default: failure = failure ?? Self.failure(refusal)
                    }
                }
            }
            if let failure { throw failure }
            why = await transport.whyUnreachable(addresses[0])
            try Task.checkCancellation()
        }
        let silence = why ?? .localNetworkDenied
        let onlyHTTPS = addresses.allSatisfy { $0.scheme == "https" }
        throw AddressFailure(message: addressFailure(silence, onlyHTTPS: onlyHTTPS), kind: "\(silence)", asked: addresses)
    }

    /// From Signed In: back to the servers on this network, as a fresh sign-in.
    public func addAnotherServer() {
        reset()
        forward = true
        path = [discover == nil ? .enterAddress : .chooseServer]
    }

    /// A public user's picture: straight to their password.
    public func choose(_ user: PublicUser) {
        username = user.name
        go(to: .password)
    }

    /// "Not you? Switch Account": back to the username, emptied.
    public func switchAccount() {
        username = ""
        back()
    }

    // MARK: Choose a Server

    /// Asks the network every 5 s while the step shows; with nothing found after the first 5 s, opens the address
    /// step once. A round the system refused found nothing out, so it doesn't count: its Local Network alert is most
    /// likely up. Refused twice running, the page says what to allow, and the search goes on for when it is. None of this
    /// is a failure for the report (`offersDiagnostics`): nobody asked for anything yet.
    public func runDiscovery(rounds: Int = .max) async {
        guard let discover else { return }
        var refused = 0
        // This search's own: since the last one Kinofin may be on another network. A server's first reply counts while
        // the page stays open: one on a cable and on Wi-Fi has two addresses, and they would take turns.
        var here: [DiscoveredServer] = []
        for round in 0..<rounds {
            guard step == .chooseServer, !Task.isCancelled else { break }
            searching = true
            let found = await discover(.seconds(2)) { [weak self] in self?.heard($0) }
            guard step == .chooseServer, !Task.isCancelled else { break }
            refused = found == nil ? refused + 1 : 0
            if refused > 1, addressState == .idle {
                addressState = .failed(Self.localNetworkRefused)
            } else if refused == 0, needsLocalNetwork {
                addressState = .idle
            }
            if let found {
                // One that is already here has no row, and says nothing about the others'.
                here = ServerDiscovery.unique(here + found.filter { !excludedServerIDs.contains($0.id) })
                // Back in the app, Wi-Fi can need a round longer than Kinofin, so nothing found at first leaves the
                // rows up. Nor do they change while one of them is asked, or its certificate asked about.
                if !here.isEmpty || round > 0, addressState != .checking, question == nil { list(here) }
            }
            await sleep(.seconds(3))
            guard step == .chooseServer, !Task.isCancelled else { break }
            if refused == 0, discovered.isEmpty, !openedAddressForYou {
                openedAddressForYou = true
                go(to: .enterAddress)
                break
            }
        }
        // Cancelled, as when the app is left: a search begun since then has the spinner now.
        if !Task.isCancelled { searching = false }
    }

    /// A server's row comes with its reply, at home a few milliseconds after the question: with the whole round waited
    /// for, it came 2.03 s after the page (measured; 0.01 now). This only adds. Which rows go, and what an address is by
    /// now, is known when the round is over.
    private func heard(_ server: DiscoveredServer) {
        guard step == .chooseServer, addressState != .checking, question == nil, !excludedServerIDs.contains(server.id),
            !discovered.contains(where: { $0.id == server.id })
        else { return }
        // It has answered, so Kinofin may ask.
        if needsLocalNetwork { addressState = .idle }
        discovered.append(server)
    }

    /// A row that is there already keeps its place, with the address it has now, and new ones come last, so that
    /// nothing moves under a finger. The one selected on the Mac goes along, or is selected no more.
    private func list(_ here: [DiscoveredServer]) {
        let kept = discovered.compactMap { row in here.first { $0.id == row.id } }
        discovered = ServerDiscovery.unique(kept + here)
        guard let selectedServer else { return }
        let row = discovered.first { $0.id == selectedServer.id }
        if row != selectedServer { self.selectedServer = row }
    }

    // MARK: The server

    private func client(token: String? = nil, userID: String? = nil) -> JellyfinClient? {
        serverURL.map { JellyfinClient(baseURL: $0, identity: identity, token: token, userID: userID, transport: transport) }
    }

    private func check(_ addresses: [URL], reaching serverID: String? = nil) async {
        sendHeaders()
        addressState = .checking
        do {
            let (url, info) = try await Self.find(
                at: addresses, reaching: serverID, identity: identity, transport: transport)
            let client = JellyfinClient(baseURL: url, identity: identity, transport: transport)
            // Both are shortcuts: a server that refuses either still signs in by name.
            async let users = try? client.publicUsers()
            async let quickConnect = try? client.quickConnectEnabled()
            async let disclaimer = try? client.loginDisclaimer()
            let (people, supportsQuickConnect, page) = await (users, quickConnect, disclaimer)
            try Task.checkCancellation()
            publicUsers = people ?? []
            quickConnectAvailable = supportsQuickConnect ?? false
            // Only jellyfin-plugin-sso's OpenID can do without Quick Connect.
            sso = page.flatMap(SSO.provider).flatMap { provider in
                SSO.signsInApps(path: provider.path) || quickConnectAvailable ? provider : nil
            }
            // Whatever it needed, it has: the form has done its work.
            blocked = nil
            gotThrough()
            serverURL = url
            serverInfo = info
            addressState = .found(info)
            if step != .username { go(to: .username) }
        } catch let failure as AddressFailure {
            refuse(failure)
        } catch {
            // Back cancelled the check: nothing failed.
            addressState = .idle
        }
    }

    /// The app is in front again, after the Local Network alert or a trip to Settings: an address that couldn't be asked
    /// for want of a network is asked once more.
    public func recheck() async {
        guard needsLocalNetwork || addressState == .failed(Self.offline) else { return }
        // The person tried once: what this finds takes the place of being offline, and is no second failure.
        if !needsLocalNetwork, !failedAgain { failures.worked() }
        if step == .username { await checkServer() } else { await next() }
    }

    /// The address failed because the person hasn't allowed Kinofin on the local network: the page offers Settings.
    public var needsLocalNetwork: Bool { addressState == .failed(Self.localNetworkRefused) }

    // What a failed address says, here for every page that checks one: what Kinofin found, and what to do about it.

    #if os(iOS)
        public nonisolated static let localNetworkRefused =
            "Kinofin isn’t allowed to use your local network. Turn on Local Network in Settings."
    #else
        public nonisolated static let localNetworkRefused =
            "Kinofin isn’t allowed to use your local network. "
            + "Turn it on in System Settings › Privacy & Security › Local Network."
    #endif
    static let offline = "You’re offline. \(EmptyStateWords.offline)"

    /// Something answered, but not a Jellyfin server Kinofin can use.
    private static func failure(_ refusal: JellyfinClient.Refusal) -> AddressFailure {
        let url = refusal.url
        var failure = AddressFailure(refusal.error, at: url, status: refusal.status)
        switch refusal.error {
        case .unsupportedVersion: break
        case .untrustedCertificate:
            failure.message = ServerAccessWords.untrustedAddress
            if case .certificate(let certificate) = ServerAccess.trouble(at: url) {
                failure.question = CertificateQuestion(url: url, certificate: certificate)
            }
        case .server(let status) where HTTPStatus.isTemporary(status):
            failure.message =
                "The server is there, but Jellyfin isn’t answering. Check that it’s running, then try again."
        // Jellyfin answers this first question for anybody, so whatever refuses it, or sends it off to sign in, stands
        // in front of it. A 404 or a page in place of the answer is another site.
        case let said where said != .notJellyfin && ServerAccess.trouble(at: url) == .loginPage:
            failure.blocked = url
            let refused = ServerAccess.refusesHeaders(at: url)
            failure.kind = refused ? "headersRefused" : "loginPage"
            failure.message = refused ? ServerAccessWords.headersRefused : ServerAccessWords.mayNeedHeaders
        default: failure.message = JellyfinError.notJellyfin.message
        }
        return failure
    }

    /// Nothing answered. `onlyHTTPS`: http wasn't tried, because the person typed https or it would have crossed the
    /// internet unasked, so the words say how to ask for it. `service`: Seerr's form says the same of Seerr.
    static func addressFailure(_ why: Unreachable, onlyHTTPS: Bool, service: String = "The server", port: Int = 8096) -> String {
        switch why {
        case .offline: offline
        case .localNetworkDenied: localNetworkRefused
        case .notFound: "Kinofin can’t find this address. Check the spelling, and that any VPN it needs is on."
        case .plainHTTP where onlyHTTPS: "This server doesn’t use https. Start its address with http:// instead."
        case .noAnswer where onlyHTTPS:
            "\(service) didn’t answer over https. Check that it’s on, and start its address with http:// if it has no certificate."
        case .plainHTTP, .noAnswer:
            "\(service) didn’t answer. Check that it’s on, that you’re on its network or VPN, and that the port is right, usually \(String(port))."
        }
    }

    /// The address under the sign-in titles: the host, and the port when there is one.
    public var serverLabel: String {
        FirstRunPresentation.serverLabel(serverURL)
    }

    /// The public user with the typed name, for the password step's picture.
    public var chosenUser: PublicUser? {
        publicUsers.first { $0.name.caseInsensitiveCompare(username) == .orderedSame }
    }

    // MARK: Signing in

    private func signIn() async {
        guard let client = client() else { return }
        error = nil
        signingIn = true
        defer { signingIn = false }
        do {
            // Jellyfin has no name that starts or ends with a space, and nobody sees the one a paste brought along.
            let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
            await complete(try await client.authenticate(username: name, password: password))
        } catch where Task.isCancelled {
        } catch JellyfinError.unauthorized {
            signInFailed(AddressFailure(message: Self.wrongPassword, kind: "unauthorized", status: 401))
            password = ""
        } catch {
            signInFailed(Self.signInFailure(error))
        }
    }

    private static let wrongPassword = "The username or password is incorrect."

    /// Every sign-in that comes to nothing, whichever way it was tried.
    private func signInFailed(_ failure: AddressFailure) {
        var failure = failure
        failure.asked = [serverURL].compactMap { $0 }
        error = failure.message
        note(failure)
        // A wrong password is the person's to put right, and no report helps with it.
        failedAgain = failure.message != Self.wrongPassword && failures.failed(["sign-in"])
    }

    /// What every way of signing in says when it fails. Jellyfin answers 403, and no more, for an account that is
    /// disabled or locked, kept to the home network, or outside its hours.
    private static func signInFailure(_ error: any Error) -> AddressFailure {
        let known = error as? JellyfinError ?? .unreachable
        var failure = AddressFailure(known)
        if known == .server(status: 403) {
            failure.message =
                "This account can’t sign in right now. It may be locked, or not allowed from here. Ask the person who runs the server."
        }
        return failure
    }

    /// Shows the code and polls once a second until another device approves it, or the step is left.
    public func startQuickConnect() async {
        if step != .quickConnect { go(to: .quickConnect) }
        guard let client = client() else { return }
        do {
            var code = try await client.quickConnectInitiate()
            guard step == .quickConnect, !Task.isCancelled else { return }
            quickConnectCode = code.code
            defer { window?.close() }
            while step == .quickConnect, !Task.isCancelled {
                // A page opens a round after the one before is closed, in case the system is still putting that window
                // away.
                if window?.isOpen == false {
                    window = nil
                } else if window == nil, pagesLeft > 0 {
                    window = (pagesLeft == 2 ? ssoURL : quickConnectURL).map(openSignInPage)
                    pagesLeft -= 1
                }
                var approved = false
                do {
                    approved = try await client.quickConnectApproved(secret: code.secret)
                } catch JellyfinError.server(status: 404) {
                    // Jellyfin forgets a code after ten minutes: the page goes on with a new one.
                    code = try await client.quickConnectInitiate()
                    if step == .quickConnect { quickConnectCode = code.code }
                } catch where !Task.isCancelled && StateQueue.waits(error) {
                    // A poll lost to a timeout, a dropped connection (Safari in front, say) or a proxy's bad moment is
                    // asked again a second later.
                }
                if approved {
                    let session = try await client.authenticate(quickConnectSecret: code.secret)
                    if step == .quickConnect { await complete(session) }
                    return
                }
                await sleep(.seconds(1))
            }
        } catch where Task.isCancelled {
        } catch {
            signInFailed(Self.signInFailure(error))
        }
    }

    /// The provider's sign-in page, on the chosen server.
    public var ssoURL: URL? {
        guard let serverURL, let sso else { return nil }
        return URL(string: serverURL.absoluteString + sso.path)
    }

    /// Opens the provider's page using the platform's sign-in window, or a stand-in in tests.
    public var openSignInPage: @MainActor (URL) -> any SignInPage

    /// Sign In with Pocket ID (any provider of an SSO plugin). Where the server lets an app claim the sign-in, the
    /// provider's page opens in the system's sign-in window while Kinofin offers the server the sign-in's state ten
    /// times a second; once the person has signed in, the server trades it for this device's token and the window
    /// closes. Closing it stops. Everywhere else, Quick Connect finishes it in the same window.
    public func signInWithSSO() async {
        guard let sso, let client = client() else { return }
        error = nil
        (signingIn, signingInWithSSO) = (true, true)
        defer { (signingIn, signingInWithSSO) = (false, false) }
        do {
            guard SSO.signsInApps(path: sso.path), let start = try await client.startSingleSignOn(path: sso.path) else {
                return finishSSO(pages: 2)
            }
            let provider = String(sso.path.split(separator: "/").last ?? "")
            let window = openSignInPage(start.page)
            self.window = window
            defer { window.close() }
            // Ten minutes to sign in, by the clock: a lost check can take ten seconds.
            let started = ContinuousClock.now
            while window.isOpen, ContinuousClock.now < started + .seconds(600), !Task.isCancelled {
                if let session = try await client.claimSingleSignOn(provider: provider, state: start.state) {
                    await complete(session)
                    return
                }
                // The server's own page claims the sign-in too, 0.2 s after it at the earliest. Asking every 0.3 s lost
                // to it in 7 of 40 sign-ins (Jellyfin 10.11.11, a browser on the same Mac), every 0.1 s in none
                // (2026-12-21).
                await sleep(.milliseconds(100))
            }
            // Closed without a session: they changed their mind, or the browser is signed in and Kinofin isn't. After a
            // minute the server may have thrown the sign-in away instead, and then the browser isn't signed in either.
            if !Task.isCancelled, quickConnectAvailable,
                await client.singleSignOnIsSpent(provider: provider, state: start.state)
            {
                finishSSO(pages: ContinuousClock.now < started + .seconds(60) ? 1 : 2)
            }
        } catch where Task.isCancelled {
        } catch JellyfinError.server(status: 400) {
            signInFailed(AddressFailure(message: Self.ssoRefused, kind: "server", status: 400))
        } catch {
            signInFailed(Self.signInFailure(error))
        }
    }

    /// The plugin's page signs in Jellyfin's website, never an app: the person authorizes a Quick Connect code in that
    /// same browser. `pages`: 2 to sign in first, 1 when the browser already is.
    private func finishSSO(pages: Int) {
        guard quickConnectAvailable else {
            return signInFailed(AddressFailure(message: Self.ssoNeedsQuickConnect, kind: "ssoNeedsQuickConnect"))
        }
        viaSSO = true
        pagesLeft = pages
        go(to: .quickConnect)
    }

    /// Authorize in Browser, after Sign In with SSO: the code's page again, in the same window. Its browser is signed
    /// in; on iOS, Safari isn't, as the two keep a website's data apart.
    public func authorizeInBrowser() {
        window?.close()
        pagesLeft = 0
        window = quickConnectURL.map(openSignInPage)
    }

    static let ssoNeedsQuickConnect =
        "Kinofin can’t use this sign-in while Quick Connect is turned off on the server. "
        + "Use a username and password, or ask the person who runs the server to turn it on."
    /// The provider turned the server down, most often because it only knows the server's public address: the plugin
    /// tells it to come back to the address Kinofin used.
    static let ssoRefused =
        "The server couldn’t start this sign-in. If you entered its home address, go back and enter the one you use away from home."

    /// The Quick Connect link: Jellyfin web 12.x opens it with the code filled in.
    public var quickConnectURL: URL? {
        guard let serverURL, let quickConnectCode else { return nil }
        return URL(string: serverURL.absoluteString + "/web/#/quickconnect?code=\(quickConnectCode)")
    }

    private func complete(_ session: Session) async {
        guard !Task.isCancelled, let serverURL, let serverInfo else { return }
        // Accounts are keyed by server ID: an answer naming another server's would overwrite that server's sign-in.
        guard session.serverID == serverInfo.id else {
            signInFailed(
                AddressFailure(
                    message: "This server’s sign-in didn’t match the server you chose.", kind: "differentServer"))
            password = ""
            return
        }
        // Before `signedIn`, which may still say that the Keychain refused: that is no failure to sign in.
        gotThrough()
        let user = publicUsers.first { $0.id == session.userID }
        let account = Account(
            serverID: serverInfo.id, serverName: serverInfo.serverName, baseURL: serverURL,
            userID: session.userID, userName: session.userName, primaryImageTag: user?.primaryImageTag ?? session.primaryImageTag)
        await signedIn(account, session.token)
        keepAccess()
        signedInName = session.userName
        signedInAccount = account
        if prefs.ownerName == nil { prefs.ownerName = session.userName }
        password = ""
        forward = true
        signedInFrom = path
        path = [.signedIn]
    }

    private func reset() {
        forgetAccess()
        headers = HeaderForm()
        awayAdded = false
        (signedInAccount, saved) = (nil, nil)
        discovered = []
        selectedServer = nil
        address = ""
        addressState = .idle
        serverURL = nil
        serverInfo = nil
        publicUsers = []
        quickConnectAvailable = false
        sso = nil
        viaSSO = false
        pagesLeft = 0
        username = ""
        password = ""
        quickConnectCode = nil
        error = nil
    }
}

extension FirstRunModel.AddressFailure {
    init(_ error: JellyfinError, at url: URL? = nil, status: Int? = nil) {
        // Its case's name alone: what some carry came from the server.
        self.init(
            message: error.message, kind: String("\(error)".prefix { $0 != "(" }), asked: [url].compactMap { $0 },
            status: status)
        switch error {
        case .server(let said): self.status = said
        case .unauthorized: self.status = 401
        default: break
        }
    }
}
