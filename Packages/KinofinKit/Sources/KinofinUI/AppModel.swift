import AppKit
import Foundation
import KinofinKit
import KinofinModels
import Observation

/// Asked before the app quits, which SwiftUI has no word for: a title still playing, or closed a moment ago, says where
/// it stopped first.
/// ⌘Q, the Dock, a log-out and the window closing all ask from the run loop. `terminate` called inside a Task would
/// hang here: the main queue that has to answer is still running that Task.
public final class AppDelegate: NSObject, NSApplicationDelegate {
    public weak var app: AppModel?

    /// The test app has the released one's icon: this tells the two apart in the Dock.
    public func applicationDidFinishLaunching(_ notification: Notification) {
        if KinofinInfo.isTestApp { NSApp.dockTile.badgeLabel = "Dev" }
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let library = app?.library, library.hasMoreToReport else { return .terminateNow }
        Task {
            await library.finishPlaying()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

/// What the window shows: nothing while the saved accounts load, first run with none, else the library.
@MainActor @Observable public final class AppModel {
    public enum Phase: Equatable { case launching, firstRun, library }

    public private(set) var phase: Phase = .launching
    public let accounts: AccountStore
    /// Who is signed in, as whom on each server and at which address: the iPhone's own.
    let session: SignedInAccounts
    let seerr: SeerrModel
    var identity: ClientIdentity { session.identity }
    /// Other devices' control of this Mac; nil where nothing may open sockets (tests, the synthetic library).
    var remote: RemoteControl?
    /// nil where nothing may reach iCloud (tests, the synthetic library).
    private var settingsSync: SettingsSync?
    let transport: any HTTPTransport
    /// Artwork's own connections: a screen of posters on their way never holds up a page's own questions. nil shares
    /// `transport`.
    let imageTransport: (any HTTPTransport)?
    /// Set while first run shows.
    private(set) var firstRun: FirstRunModel?
    /// Set once someone is signed in.
    private(set) var library: LibraryModel?
    /// The Add Server sheet, and signing in again to a server that refused the saved sign-in.
    var sheet: FirstRunModel?
    /// The sheet belongs to the Settings window (Add Server… there), not the library's.
    var sheetInSettings = false
    /// The Settings pane on show; the sidebar's red row opens Servers.
    public var settingsPane: SettingsPane = .general
    private let homeCache: HomeCache
    private let imageCache: DiskImageCache

    public init(
        accounts: AccountStore, identity: ClientIdentity, transport: any HTTPTransport,
        discover: @escaping ServerDiscovery.Search = {
            await ServerDiscovery.discover(timeout: $0, heard: $1)
        },
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
        homeCache: HomeCache = HomeCache(), imageCache: DiskImageCache = DiskImageCache(), pages: PageStore? = nil,
        imageTransport: (any HTTPTransport)? = nil, options: LaunchOptions = .none, traktApp: TraktApp? = nil,
        prefs: Preferences = .shared
    ) {
        session = SignedInAccounts(
            accounts: accounts, identity: identity, transport: transport, prefs: prefs, discover: discover, sleep: sleep)
        self.prefs = prefs
        seerr = SeerrModel(accounts: accounts, transport: transport)
        self.traktApp = traktApp
        self.imageTransport = imageTransport
        self.options = options
        self.homeCache = homeCache
        self.imageCache = imageCache
        self.accounts = accounts
        self.transport = transport
        session.onSignOut = { [weak self] gone, nobodyLeft in
            for person in gone { await self?.library?.trakt.signOut(person) }
            if nobodyLeft { await self?.seerr.disconnectSeerr() }
        }
        session.pages = pages
    }

    public let options: LaunchOptions
    /// Where the person in use and the library's own choices are kept between launches.
    private let prefs: Preferences
    /// The Trakt app in Info.plist (local.mk's TRAKT_CLIENT_ID); nil when this build has none.
    let traktApp: TraktApp?
    /// Signed in before `start()` reads the accounts: the synthetic library's one.
    private var preset: (Account, String)?

    /// The app as it runs: the login keychain, the accounts file and the network. With `-KinofinLibrary
    /// synthetic:<count>`, invented movies from memory instead, and nothing written outside a temporary folder.
    public static func live(options: LaunchOptions = LaunchOptions()) -> AppModel {
        guard let count = options.syntheticCount else {
            let app = AppModel(
                accounts: AccountStore(credentials: CredentialStore(keychain: LoginKeychain())),
                identity: .load(), transport: URLSessionTransport(), pages: PageStore(), imageTransport: URLSessionTransport(),
                options: options, traktApp: .fromBundle())
            app.remote = RemoteControl(open: URLSessionSocket.open)
            let sync = SettingsSync.live()
            sync.onChange = { [weak app] in app?.library?.browse.reload() }
            sync.refresh()
            app.settingsSync = sync
            return app
        }
        let synthetic = SyntheticLibrary(count: count)
        let folder = URL.temporaryDirectory.appending(path: "kinofin-synthetic-\(UUID().uuidString)")
        let app = AppModel(
            accounts: AccountStore(
                file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: MemoryKeychain())),
            identity: ClientIdentity(deviceID: "synthetic", deviceName: "Mac"), transport: synthetic.transport,
            homeCache: HomeCache(file: folder.appending(path: "home.json")),
            imageCache: DiskImageCache(directory: folder.appending(path: "images")), options: options)
        app.preset = (SyntheticLibrary.account, "synthetic")
        return app
    }

    /// The window and a link or a shortcut can each be first to start the app: they share one start.
    private var starting: Task<Void, Never>?

    public func start() async {
        if starting == nil { starting = Task { await begin() } }
        await starting?.value
    }

    /// A kinofin:// link (`KinofinLink`): once signed in, its title's page, or the title playing. `trusted`: run by the
    /// person through Shortcuts or Siri. A link from anywhere else only opens the page, play links too: any web page can
    /// open a kinofin:// URL, and must not start playback unasked (commit security review, 2026-12-05).
    public func open(_ url: URL, trusted: Bool = false) async {
        guard let link = KinofinLink(url: url) else { return }
        await start()
        await library?.follow(link, trusted: trusted)
    }

    private func begin() async {
        guard phase == .launching else { return }
        if let (account, token) = preset {
            preset = nil
            await accounts.add(account, token: token)
        }
        await session.load()
        if session.phase == .signedIn {
            // Read before the library shows: the sidebar's Requests row and Explore's switch are there from the first
            // frame, not a moment after it.
            _ = await seerr.client()
            enterLibrary()
            await library?.trakt.load()
            // The window is up. A link or a shortcut that started the app waits for its server to say who it is.
            await session.start()
        } else if let known = await accounts.accounts().first {
            await showSignIn(for: known)
        } else {
            showFirstRun()
        }
    }

    /// Servers already added whose sign-ins are all gone (the keychain won't give back what a build signed another
    /// way saved): first run opens on the first one's sign-in with the name filled in, not on Welcome and finding
    /// the server again. The others are added again from Settings.
    private func showSignIn(for account: Account) async {
        let model = makeFirstRun(from: .enterAddress) { [weak self] in self?.enterLibrary() }
        model.address = account.baseURL.absoluteString
        model.username = account.userName
        library = nil
        firstRun = model
        phase = .firstRun
        // On to the sign-in step if the server answers; if not, its address is there to try again or change.
        await model.next()
    }

    private func showFirstRun() {
        library = nil
        // It would still name the channels held, and keep their sockets.
        remote?.library = nil
        remote?.sync([])
        firstRun = makeFirstRun(from: .welcome) { [weak self] in self?.enterLibrary() }
        phase = .firstRun
    }

    /// First run's Cancel after Add Another Server: the servers already signed in are enough.
    func leaveFirstRun() {
        session.endFirstRun()
        enterLibrary()
    }

    func enterLibrary() {
        if library == nil {
            library = LibraryModel(
                accounts: accounts, identity: identity, transport: transport, cache: homeCache, imageCache: imageCache,
                imageTransport: imageTransport, traktApp: traktApp, seerr: seerr, session: session)
            library?.settingsSync = settingsSync
            library?.remembers = prefs
            remote?.library = library
            library?.onSocketsChange = { [weak self] in self?.syncRemote() }
            if seerr.hasSeerr == nil { Task { await seerr.client() } }
        }
        if options.runsScrollTest { library?.sidebar = .movies }
        phase = .library
        firstRun = nil
    }

    /// Settings › Servers › Add Server…: first run's steps in a sheet, from the servers found on
    /// this network minus those already added.
    func addServer(inSettings: Bool = false) async {
        sheetInSettings = inSettings
        sheet = makeFirstRun(from: .chooseServer) { [weak self] in self?.closeSheet() }
    }

    /// A server that refused its saved sign-in: the sheet on Sign In, with the person's name filled in.
    func signInAgain(to account: Account, inSettings: Bool = false) async {
        await signIn(to: account, as: account.userName, newPerson: false, inSettings: inSettings)
    }

    /// Add User…: the sheet on Sign In on a server already added, for another person on it. Once they are in, the app
    /// switches to them; everyone else stays signed in.
    func addUser(to serverID: String, inSettings: Bool = false) async {
        guard let account = session.savedAccounts.first(where: { $0.serverID == serverID }) else { return }
        await signIn(to: account, as: "", newPerson: true, inSettings: inSettings)
    }

    private func signIn(to account: Account, as name: String, newPerson: Bool, inSettings: Bool) async {
        sheetInSettings = inSettings
        let model = makeFirstRun(from: .username, newPerson: newPerson) { [weak self] in self?.closeSheet() }
        model.signIn(to: account, as: name)
        sheet = model
        await model.checkServer()
    }

    /// Settings › Servers › Details' Add Address…, checked as the iPhone's is.
    func awayAddress(for account: Account) -> FirstRunModel {
        let model = makeFirstRun(from: .signedIn) {}
        model.addAwayAddress(for: account)
        return model
    }

    /// The remote's sockets, one per signed-in server while Settings allows it. Otherwise only where a TV channel is held:
    /// without one, a server never learns that this Mac died, and its tuner stays taken until it starts again.
    func syncRemote() {
        // A socket that closes while the device signs out can end Jellyfin itself (`SignedInAccounts.signOut`), and the
        // one for a channel alone would go as its Close arrives.
        guard signingOut == 0 else { return }
        let (clients, held) = (library?.remoteClients ?? [], library?.channelServers ?? [])
        let isAllowed = prefs.remoteControl
        remote?.sync(isAllowed ? clients : clients.filter { held.contains($0.serverID) }, takesCommands: isAllowed)
    }

    /// How many Sign Outs are under way.
    @ObservationIgnored private var signingOut = 0

    /// Settings' name for this Mac, now: the servers see it on the next request, the remote's sockets reopen with it.
    func applyDeviceName() {
        // Only the live app's identity comes from the defaults; tests and the synthetic library keep the one given.
        guard remote != nil else { return }
        let renamed = ClientIdentity.load()
        guard renamed != identity else { return }
        Task {
            await session.applyIdentity(renamed)
            await library?.sessionChanged()
            syncRemote()
        }
    }

    /// ⌘R: the page on screen, asked for again. Off while the player covers it.
    func refresh() {
        guard canRefresh else { return }
        Task { await library?.refreshPage() }
    }

    var canRefresh: Bool {
        guard phase == .library, let library, library.playing == nil || library.playerMinimized else { return false }
        return library.canRefreshPage
    }

    /// Go › Back: the page under this one.
    public func goBack() {
        guard canGoBack else { return }
        library?.path.removeLast()
    }

    public var canGoBack: Bool { phase == .library && library?.playing == nil && !(library?.path.isEmpty ?? true) }

    /// ⌘K: the command bar, or closed again.
    public func toggleCommandBar() {
        library?.toggleCommandBar(app: self)
    }

    /// ⌘F: the toolbar's search field, open and focused.
    public func focusSearch() {
        library?.search.focus()
    }

    /// The Go menu: the sidebar's rows as they are on screen.
    public var goTitles: [String] { library?.sidebarRows.map(\.title) ?? [] }

    public func go(toRow index: Int) {
        guard let library, library.sidebarRows.indices.contains(index) else { return }
        library.choose(library.sidebarRows[index])
    }

    var canOpenRequests: Bool {
        guard let library, library.hasSeerr else { return false }
        return phase == .library && (library.playing == nil || library.playerMinimized)
    }
    func openRequests() { library?.openRequests() }

    /// View › Show Folders: Movies or TV Shows by their folders on disk.
    public var canShowFolders: Bool { phase == .library && library?.playing == nil && library?.canShowFolders == true }
    public var showsFolders: Bool { library?.showsFolders ?? false }
    public func toggleFolders() { library?.toggleFolders() }

    public var canAddServer: Bool { phase == .library && sheet == nil }

    public func showAddServer() {
        Task { await addServer() }
    }

    func closeSheet() {
        sheet = nil
        sheetInSettings = false
        Task { await library?.sessionChanged() }
    }

    /// The artwork kept on disk, and the pages kept for reading with no server, in bytes, for Settings › General.
    func artworkCacheSize() async -> Int {
        let pages = await session.pages?.byteCount() ?? 0
        return await imageCache.byteCount() + pages
    }

    /// Clear: every saved image, on disk and in memory, and the kept pages; they load again as they're shown.
    func clearArtwork() async {
        await imageCache.removeAll()
        await session.pages?.removeAll()
        library?.images.memory.removeAll()
    }

    /// Forgets the account and its token. The last one gone, first run returns and nothing of the library stays.
    func signOut(_ account: Account) async {
        signingOut += 1
        // The title playing with it closes first, and its server hears where it stopped while the sign-in still works.
        var plays = false
        if let player = library?.activePlayer, player.copy.serverID == account.serverID,
            player.client.userID == account.userID
        {
            plays = true
            library?.closePlayer()
        }
        // So does a TV channel closed before, or that something else has taken the place of: refused, its Close leaves the
        // tuner taken until the server starts again.
        if plays || library?.channelServers.contains(account.serverID) == true { await library?.lastReports() }
        // So does the title opened ahead, which can be another server's: a conversion ends with it.
        _ = await library?.dropAhead(on: account.serverID)?.value(within: .seconds(2))
        await session.signOut([account])
        signingOut -= 1
        syncRemote()
        // The grids' saved lists hold that server's titles.
        homeCache.clearLists()
        if session.servers.isEmpty {
            // A hidden library still being listed writes nothing after this.
            library?.browse.select(nil)
            homeCache.clear()
            library?.images.memory.removeAll()
            // Before the pictures go: until then the sidebar would show a person without a name.
            showFirstRun()
            await imageCache.removeAll()
        } else {
            homeCache.makeListsFolder()
            await library?.sessionChanged()
        }
    }

    /// First run's steps from `step`; also the Add Server sheet's, which starts on the server list.
    func makeFirstRun(from step: FirstRunModel.Step, newPerson: Bool = false, finish: @escaping @MainActor () -> Void) -> FirstRunModel {
        session.makeFirstRun(from: step, newPerson: newPerson, openSignInPage: { SystemSignInPage($0) }, finish: finish)
    }
}
