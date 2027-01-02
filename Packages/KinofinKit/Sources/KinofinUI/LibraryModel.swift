import Foundation
import IOKit.pwr_mgt
import KinofinKit
import KinofinModels
import Observation
import Synchronization
import SwiftUI

/// The library across every signed-in server: Home's shelves and which servers aren't answering.
@MainActor @Observable final class LibraryModel {
    /// Who is signed in, as whom on each server and at which address: the iPhone's own.
    let session: SignedInAccounts
    /// Which servers aren't answering, by its own checks while the app is in front: the iPhone's own.
    let health: ServerHealth
    /// The sign-in of whoever is using Kinofin on each of their servers: what every page and request goes by.
    var accounts: [Account] { session.savedAccounts }
    /// Everyone signed in, on every server: Switch User's people, and Settings' rows on the servers in use.
    var allAccounts: [Account] { session.allAccounts }
    /// Home, the iPhone's own: what it last showed until the servers answer, asked again by `refreshHome`. Made with
    /// the library, once `self` can be named: its clock is this library's, which tests move.
    @ObservationIgnored private(set) lazy var homeModel: HomeModel = {
        // ponytail: what was removed from Continue Watching was kept a folder down while the Mac had a second Home;
        // copied up once so it stays removed. Goes when no Mac has run a build that old.
        let resets = "resume-resets.plist"
        try? FileManager.default.copyItem(at: cache.folder.appending(path: "continue-watching/\(resets)"), to: cache.folder.appending(path: resets))
        // A server back: Home asks it alone, the Mac's playlists and keep rules follow as after any refresh, and what
        // waits for it downloads. Not from one that refuses the account for now: it comes here again every 30 seconds.
        let model = HomeModel(
            cache: cache, now: { [weak self] in MainActor.assumeIsolated { self?.now() ?? Date() } }, health: health, titles: titles,
            recovered: { [weak self] id in
                await self?.refreshHome(only: id)
                if self?.homeModel.refusedIDs.contains(id) == false { self?.downloads.retryWaiting(only: id) }
            })
        model.hidden = { [weak self] in self?.browse.values.hiddenLibraries ?? [] }
        return model
    }()
    /// What Home shows, with the changes made here and the positions waiting for a server on it.
    var home: HomeSnapshot? { homeModel.projectedSnapshot }
    /// Servers that count as down: `health` says which. One still being asked at launch isn't said to be.
    var unreachable: [Account] { accounts.filter { health.down.subtracting(health.pending).contains($0.serverID) } }
    /// Servers that answer, and let the account have nothing just now.
    var refusing: [Account] { accounts.filter { homeModel.refusedIDs.contains($0.serverID) } }
    /// The same servers by ID; pages don't wait on them.
    var failingIDs: Set<String> { health.down }
    /// Servers none of whose addresses answered with their ID: whatever sits at them gets no token.
    private var unverifiedIDs: Set<String> { session.unverified }
    /// The clock freshness is judged by; tests move it.
    var now: () -> Date = Date.init
    /// Servers that refused the saved sign-in at the last refresh.
    var needsSignIn: [Account] { accounts.filter { homeModel.signedOutIDs.contains($0.serverID) } }

    let store: AccountStore
    /// Who this Mac is to the servers; a new name in Settings replaces it.
    var identity: ClientIdentity { session.identity }
    /// What the main display shows, for the copy Play picks; tests set one.
    @ObservationIgnored var display: @MainActor () -> DisplayCapabilities = { .current() }
    let transport: any HTTPTransport
    let images: ImageLoader
    let cards = CornerCards()
    var seerr: SeerrModel
    var requestSeasons: RequestSeasonsSelection?

    /// A library title's Tomatometer: any copy's, else Trakt's, else Seerr's, once `loadCritics` has asked.
    func criticsScore(_ merged: MergedItem, item: BaseItem? = nil) -> CriticsScore? {
        CriticsRules.score(merged, item: item, trakt: trakt.scores(merged), seerr: seerr.critics.score(for: merged, item: item))
    }

    /// Asks for it, once, where no copy has one: Trakt, then Seerr. For a title's opened page and Home's hero.
    func loadCritics(_ merged: MergedItem, item: BaseItem? = nil) async {
        guard CriticsRules.jellyfin(merged, item: item) == nil, await trakt.loadScores(merged)?.critics == nil,
            let key = CriticsRules.seerrKey(merged, item: item), !seerr.critics.asked(key.type, tmdbID: key.tmdbID) else { return }
        await seerr.critics.load(for: merged, item: item, client: await seerr.client())
    }
    /// Seerr is set up: Explore gets Discover and Search gets its Seerr group.
    var hasSeerr: Bool { seerr.hasSeerr == true }
    /// Home's first shelf, as Home measures it: its hero and that shelf share the window, and a movie's page keeps
    /// the hero that height, so a click on the hero moves nothing. 0 until Home has been laid out.
    var homeShelfHeight: CGFloat = 0
    var sidebar: SidebarItem = .home {
        didSet {
            guard sidebar != oldValue else { return }
            path = []
            // Going somewhere from the sidebar ends the search.
            models.search?.search.text = ""
        }
    }
    /// A page pushed over the sidebar's: a title's, or a grid (a collection, a genre, a decade).
    enum Route: Hashable {
        case item(MergedItem)
        // The request belongs to this visit, not every later visit to the cached library page.
        case partialShow(MergedItem, SeerrTitle)

        var titleItem: MergedItem? {
            switch self {
            case .item(let item), .partialShow(let item, _): item
            default: nil
            }
        }
        case grid(GridKind)
        /// A title not in the library, from Seerr.
        case request(SeerrTitle)
        case requests
        case traktList(TraktList)
        case playlist(String)
        /// Search's results, over whatever page was up when the field was typed in.
        case search
    }

    /// The pages pushed over the sidebar's page.
    var path: [Route] = [] {
        didSet {
            // Back from the results ends the search: the field empties with them.
            if oldValue.contains(.search), !path.contains(.search) { models.search?.search.text = "" }
            // Results up or gone unlight or relight the sidebar's row, and SwiftUI empties the stack when the row's
            // selection changes: that pop took the results, and the page they were typed over, as they came up.
            if oldValue.contains(.search) != path.contains(.search) {
                searchSwapped = true
                DispatchQueue.main.async { [weak self] in self?.searchSwapped = false }
            }
        }
    }
    /// The turn results came up or went: the stack's own writes in it are SwiftUI's pop for the row's selection.
    @ObservationIgnored private(set) var searchSwapped = false

    /// The search field's text changed. Results come up over whatever page is showing, and typing more brings them
    /// back over a page opened from them. Emptied, they go and what was under them is there again. Never animated:
    /// a page sliding in under the first letter typed would make the field feel slow.
    private func showResults(for term: String) {
        // A turn later, as a sidebar row's page: the letter typed draws before the page under it is built.
        DispatchQueue.main.async { [weak self] in self?.swapResults(for: term) }
    }

    private func swapResults(for term: String) {
        let wanted: [Route] = term.isEmpty ? path.filter { $0 != .search } : Array(path.prefix { $0 != .search }) + [.search]
        guard wanted != path else { return }
        var plain = Transaction()
        plain.disablesAnimations = true
        withTransaction(plain) { path = wanted }
    }
    let cache: HomeCache
    /// Watched and favourite: every change goes through it, and every list is read through its `project`. It keeps
    /// what waits for a server that's down, positions too.
    let titles: TitleStateLog
    /// What waits, as last read: its positions show over what the servers last said.
    var waiting: [StateChange] { titles.waiting }
    /// Each server's address, for the image loader, which runs off the main actor.
    private let directory = ServerDirectory()
    /// `Downloads/` beside the cache: Application Support's in the app, a test's own folder in a test,
    /// which may say how full its disk is.
    @ObservationIgnored var downloadStore: DownloadStore
    /// Made on first use: it reads the folders and resumes what was left unfinished. A test sets its own first.
    @ObservationIgnored lazy var downloads = Downloader(
        store: downloadStore, limit: (remembers ?? .shared).downloadLimit,
        renewed: { [weak self] in await DownloadRules.renewed($0, client: $1, prefs: self?.remembers ?? .shared) }
    ) { [weak self] in self?.client(for: $0) }
    /// Each download's title, read from its folder once.
    @ObservationIgnored var downloadItems: [Download.ID: BaseItem] = [:]
    /// Moves on when one's saved details change, for what draws from `downloadItems`.
    var savedRevision = 0
    @ObservationIgnored var retryingDetails = false
    /// Download from a tile whose copies are on more than one server: the person picks one.
    var choosingDownload: (item: MergedItem, copies: [PlayableCopy])?
    /// The keep rules, show by show, as kept beside the downloads: everybody's.
    var rules: [DownloadRule]
    var keptShows: [DownloadRule] { rules.filter { $0.count > 0 && owns($0) } }
    /// Watched to the end since launch, as download IDs in that order. An answer Keep Next asked for before the last
    /// report had gone still has the episode as unwatched, and it was fetched again.
    @ObservationIgnored var watchedHere: [Download.ID] = []
    /// Downloads taken off the list while their Undo card shows, by card: deleted when it closes, back on Undo.
    @ObservationIgnored var removing: [CornerCard.ID: [Download]] = [:]

    /// `imageTransport` is the artwork's own connections; nil shares `transport`'s.
    init(
        accounts: AccountStore, identity: ClientIdentity, transport: any HTTPTransport, cache: HomeCache,
        imageCache: DiskImageCache, imageTransport: (any HTTPTransport)? = nil, traktApp: TraktApp? = nil, seerr: SeerrModel,
        session: SignedInAccounts
    ) {
        self.seerr = seerr
        self.traktApp = traktApp
        store = accounts
        self.session = session
        let health = ServerHealth(accounts: session)
        self.health = health
        self.transport = transport
        self.cache = cache
        titles = TitleStateLog(folder: cache.folder)
        downloadStore = DownloadStore(root: cache.folder.appending(path: "Downloads"))
        rules = downloadStore.rules()
        let directory = directory
        images = ImageLoader(
            cache: imageCache, transport: imageTransport ?? transport, baseURL: { directory.url(for: $0) },
            saved: { [downloadStore] in downloadStore.image($0) })
        matchedTraktShelf = cache.loadWatchlist()
        cache.makeListsFolder()
        browse = TouchBrowsePreferences(defaults: unsaved, cache: cache)
        homeModel.titlePages.saved = savedTitles(pages: session.pages)
        homeModel.titlePages.onScreen = { [weak self] in self?.models.pages?.held($0) }
        titles.onChangeSaved = { [weak self] in
            self?.saveChange(server: $0, itemID: $1, $2, includesEpisodes: $3, at: $4)
        }
        titles.onFlushed = { [weak self] in self?.outdateLists() }
        self.seerr.traktScores = { [weak self] in await self?.trakt.loadScores($0) }
    }

    /// Who is signed in, read again.
    func loadAccounts() async {
        await session.reload()
        await followSession()
    }

    /// The accounts read, and each server asked who it is: the window shows before that, and what is opened or played in
    /// that moment waits for it here. `item`: for a title's own servers alone.
    /// `preferred`: the server it is to play from.
    func ready(for item: MergedItem? = nil, preferring preferred: String? = nil) async {
        if accounts.isEmpty { await loadAccounts() }
        if let item { return await session.start(for: item.copies.map(\.serverID), preferring: preferred) }
        if !session.pending.isEmpty { await session.start() }
    }

    /// `session` has read the accounts again by itself (a sign-in, an address that answered, this Mac renamed): Home
    /// asks again with them.
    func sessionChanged() async {
        let renewed = followPerson()
        // A refresh already under way is let finish, or each address that answers at launch would start it over. Not one
        // for the last person: it is dropped, and Home, search and every mark were still theirs for as long as it took.
        if !renewed { await homeModel.settled() }
        if followed != session.serversRevision { await refreshHome() }
        if renewed { Task { await warmUp() } }
    }

    /// The Mac's own things that go by who is signed in, brought in line with `session` once each time it has read
    /// the accounts.
    private func followSession() async {
        guard followed != session.serversRevision else { return }
        followed = session.serversRevision
        followPerson()
        // Set up before the owner's face was blue: the first person signed in is the owner.
        if Preferences.shared.ownerName == nil, let first = allAccounts.first { Preferences.shared.ownerName = first.userName }
        directory.set(Dictionary(allAccounts.map { ($0.serverID, $0.baseURL) }, uniquingKeysWith: { a, _ in a }))
        // Downloads that found no signed-in server at launch go on now, not a minute later.
        downloads.retryWaiting()
        let back = detailServers.signedIn(since: homeModel.servers)
        await homeModel.replaceServers(detailServers)
        if !back.isEmpty {
            models.pages?.expire(without: back)
            Task { await loadShownPage() }
        }
        // As Home has done with the list it saved: Trakt may not be there to match this one again.
        matchedTraktShelf = matchedTraktShelf?.owned(on: Set(detailServers.map(\.id)))
        for live in held { live.follow(detailServers) }
        onSocketsChange?()
    }
    /// `session.serversRevision` as last followed.
    @ObservationIgnored private var followed = 0
    /// `currentPerson` as last followed, and what was made for them.
    @ObservationIgnored private var followedPerson: String?
    @ObservationIgnored private var followedModels: PersonModels?

    /// Somebody else uses the app now, or a server was signed out of. The pages pushed, the command bar's results and the
    /// copies to choose from were the last person's, with their watched marks, or that server's, and so was the film
    /// playing: its place is saved as theirs, where what follows it would have played on as the new one. The cards too:
    /// Try Again would play their film on, and save its place, as the new person. Whether what was made for them went.
    @discardableResult private func followPerson() -> Bool {
        browse.select(currentPerson)
        let renewed = followedModels.map { $0 !== models } ?? false
        followedModels = models
        if renewed { (path, commandBar, choosingDownload) = ([], nil, nil) }
        guard currentPerson != followedPerson else { return renewed }
        defer { followedPerson = currentPerson }
        let switched = followedPerson != nil
        Task {
            await trakt.follow(currentPerson)
            if switched { await trakt.start() }
        }
        guard switched else { return renewed }
        closePlayer()
        for card in cards.cards { cards.dismiss(card) }
        failures.worked()
        return renewed
    }

    // MARK: People

    /// Everyone signed in, once each however many servers they are on: a person is their name, as their face's
    /// colour is, since each server gives them another ID.
    var people: [String] { session.people.map(\.name) }

    /// Who the app is being used as (`SignedInAccounts.currentPerson`).
    var currentPerson: String? { session.currentPerson }

    /// Each account's picture, for those the server has one for.
    private(set) var faces: [String: CGImage] = [:]

    func face(of person: String) -> CGImage? {
        allAccounts.lazy.filter { $0.belongs(to: person) }.compactMap { self.faces[$0.id] }.first
    }

    func loadFaces() async {
        for account in allAccounts where faces[account.id] == nil {
            guard let ref = account.face(maxWidth: 96), let image = await images.image(ref) else { continue }
            faces[account.id] = image
        }
    }

    /// Switch User: Home, the grids, Explore and the playlists start again as `person`, on their own servers.
    func switchUser(to person: String) async {
        await session.switchUser(to: person)
        await sessionChanged()
    }

    /// Everything made for the people in use: the grids, the titles' pages, Explore, what the search found. Another
    /// person on a server starts with none of it, and so does the same one once signed out of a server: what is added
    /// here can't be left showing the last person's titles, or that server's.
    @MainActor private final class PersonModels {
        /// Who they were made for: the account last in use on each server (server ID → user ID), and whose they are.
        var people: [String: String] = [:]
        /// Kept while the window lives, so going back to a grid shows it as it was left.
        var grids: [GridKind: LibraryGridModel] = [:]
        var scrolls: [GridKind: GridScroll] = [:]
        /// Kept like the grids, so going back to Explore shows it as it was.
        var search: LibrarySearchModel?
        var explore: ExploreLibraryModel?
        /// And for which Seerr account: another one starts with none of the last one's titles, nor its refusal.
        var discover: (account: UUID, model: SeerrDiscover)?
        /// The thirty titles' pages last used, so Back shows a page at once.
        var pages: TitlePageCache?
        /// What the rows added to Home show.
        let added = AddedRows()
        /// Every server's playlists and their pages: the iPhone's own.
        let playlists = LibraryPlaylists()
        /// The channels and what is on them: the iPhone's own too.
        let liveTV = LiveTVModel()
        /// Seerr titles found in the library, by `SeerrTitle.id`: the pointer resting on a tile finds its title ahead, and
        /// the click opens it with nothing to wait for.
        let inLibrary = SeerrInLibrary()
        var warmed = false
    }
    @MainActor @Observable fileprivate final class AddedRows {
        var titles: [HomePin.Source: [MergedItem]] = [:]
        var lists: [Int: [WatchlistEntry]] = [:]
        /// What each was last asked for: Home showing again asks nothing.
        @ObservationIgnored var titlesFor: HomePinLoad?
        @ObservationIgnored var listsFor: [AnyHashable]?
    }
    @ObservationIgnored private var made = PersonModels()
    private var models: PersonModels {
        // Read from the accounts, so a view that took a model from here is drawn again when the person changes.
        var people = Dictionary(accounts.map { ($0.serverID, $0.userID) }, uniquingKeysWith: { a, _ in a })
        people[""] = currentPerson
        // A server added keeps them.
        if made.people.contains(where: { server, user in people[server] != user }) { made = PersonModels() }
        made.people = people
        return made
    }

    /// The toolbar's field, as typed in, and what Return opens.
    var search: SearchModel { librarySearch.search }

    /// The toolbar's search: every server's results, and Seerr's beside them.
    var librarySearch: LibrarySearchModel {
        if let model = models.search { return model }
        let model = makeSearch()
        model.search.open = { [weak self] in self?.open($0) }
        model.search.termChanged = { [weak self] in self?.showResults(for: $0) }
        models.search = model
        return model
    }

    /// A search of this library, the iPhone's own: the toolbar's field has one and the command bar another, which shows no
    /// `people`.
    func makeSearch(people: Bool = true) -> LibrarySearchModel {
        LibrarySearchModel(defaults: remembers?.defaults ?? unsaved, held: { [weak self] in self?.heldForSearch() },
            renewing: { [weak self] in self?.renewSavedLists() },
            servers: { [weak self] in (self?.detailServers ?? [], self?.failingIDs ?? []) },
            project: { [weak self] in self?.shown($0) ?? $0 },
            seerr: { [weak self] in
                guard let self, let client = await seerr.client() else { return nil }
                // ⌘K's Request rows, ready when a found title opens.
                if seerr.requestOptions == nil { Task { await self.seerr.loadRequestOptions() } }
                return client
            }, visibility: { [weak self] in self?.visibility ?? LibraryVisibility() },
            clips: { [weak self] in self?.homeModel.mayHaveClips($0) ?? true }, people: people)
    }

    /// Every movie and show the grids hold: what a genre's or a decade's grid is cut from before any server answers.
    private var heldTitles: [MergedItem] { [GridKind.movies, .shows].flatMap { everything(in: grid($0)) } }

    /// What a search field looks through as it is typed in: the grids' lists and Home's newest, as on the iPhone; nil
    /// while none are held, when the servers' answer is all there is. `saved` false: without the lists this Mac had saved
    /// and hasn't asked for since.
    func heldForSearch(saved: Bool = true) -> [MergedItem]? {
        func list(_ kind: GridKind) -> [MergedItem]? { saved || !grid(kind).isSaved ? grid(kind).all : nil }
        return LibrarySearchModel.held(movies: list(.movies), shows: list(.shows), home: homeModel.snapshot)
    }

    /// The first search of a launch opens Movies and TV Shows as their pages do: a film deleted since this Mac saved its list
    /// was found all day. nil once they are the servers' own, and with no server to ask.
    private func renewSavedLists() -> Task<Void, Never>? {
        let saved = [GridKind.movies, .shows].map(grid).filter(\.isSaved)
        guard !saved.isEmpty, detailServers.contains(where: { !failingIDs.contains($0.id) }) else { return nil }
        return Task { for grid in saved { await load(grid) } }
    }

    /// Something was watched or marked here: the lists this Mac saved have it as it was. An episode is in no film's, nor a film
    /// in the shows'; nil, what waited for its server has gone, and can be either.
    private func outdateLists(_ type: ItemKind? = nil) {
        // No grid has a channel in it.
        if type == .channel { return }
        let spared: GridKind? = switch type {
        case .movie?: .shows
        case .series?, .season?, .episode?: .movies
        default: nil
        }
        for kind in [GridKind.movies, .shows, .collections, .favorites] where kind != spared { grid(kind).outdate() }
    }

    /// A sidebar row chosen: its page from the top, and the search over. The row already chosen too: with results up
    /// no row is lit, and each of them leads out.
    func go(to item: SidebarItem) {
        if sidebar == item {
            path = []
            models.search?.search.text = ""
        } else {
            sidebar = item
        }
    }

    func openRequests() {
        guard hasSeerr, playing == nil || playerMinimized else { return }
        guard path.last != .requests else { return }
        if sidebar != .explore || !path.isEmpty { go(to: .explore) }
        explore.mode = .discover
        path.append(.requests)
    }

    /// The row just chosen, lit before its page is built (owner, 2026-12-05: the highlight "moves just a little later
    /// than expected").
    private(set) var chosen: SidebarItem?

    /// A row chosen by click, ⌘1–⌘7 or ⌘K: the row lights now and its page swaps in a turn later, so the selection
    /// never waits on building the page.
    func choose(_ item: SidebarItem) {
        chosen = item
        DispatchQueue.main.async { [weak self] in
            // The row's glide goes to the render server before the main thread builds the page.
            CATransaction.flush()
            self?.go(to: item)
            self?.chosen = nil
        }
    }

    nonisolated static let log = KinofinLog(category: "library")

    /// A Seerr title: the library's own page when it's there (with Play), else its request page.
    func openSeerr(_ title: SeerrTitle) async {
        // Partly in the library too: the Requests list files such a show under what's still on its way.
        if SeerrInLibrary.looks(title), let found = await libraryItem(for: title) {
            if title.isPartiallyAvailable {
                detail(found).model.opened = nil
                path.append(.partialShow(found, title))
            } else {
                open(found)
            }
        } else if case .request(let page)? = path.last, page.id == title.id {
            // Go to Movie on that very page: a second one over it didn't say that nothing was found.
            cards.show(
                CornerCard(
                    symbol: "exclamationmark.triangle.fill", symbolColor: Palette.red,
                    title: "Can’t Open \(title.title)",
                    detail: "It isn’t on a server you’re signed in to, or Kinofin can’t reach the server."))
        } else {
            path.append(.request(title))
        }
    }

    /// The library's copies of a TMDB title, found by name on every answering server and matched by TMDB ID.
    func libraryItem(for title: SeerrTitle) async -> MergedItem? {
        await models.inLibrary.item(for: title, servers: detailServers, down: failingIDs)
    }

    // MARK: Playlists

    /// Every server's video playlists by name: the sidebar's Playlists. Each lives on one server.
    var playlists: [ItemCopy] { models.playlists.all.filter(visibility.shows) }
    /// False again when the lists are made anew for another person: their page went by its own flag, and said there were
    /// none.
    var playlistsLoaded: Bool { models.playlists.loaded }
    /// No server answered for them: not the same as none.
    var playlistsFailed: Bool { models.playlists.failed }
    /// New Playlist…'s title, while the playlist's name is asked for.
    var newPlaylistFor: MergedItem?
    /// Rename…'s playlist, while its new name is asked for.
    var renamingPlaylist: ItemCopy?
    var titleMenuQuestion: (words: DestructiveWords, run: @MainActor () -> Void)?

    /// A playlist's sidebar key: its server and ID.
    nonisolated static func key(_ playlist: ItemCopy) -> String { PlaylistRules.key(playlist) }

    /// Its name, with its server's after it only when another server has a playlist of that name.
    func playlistTitle(_ playlist: ItemCopy) -> String {
        PlaylistRules.title(playlist, among: playlists,
            names: accounts.names)
    }

    /// The playlists a title can go in: those on a server that has a copy of it.
    func playlists(for item: MergedItem) -> [PagePlaylistRow] {
        models.playlists.rows(for: item, servers: detailServers)
    }

    func playlist(_ key: String) -> LibraryPlaylistModel? { models.playlists.page(key: key) }

    /// The key of a playlist that may not be listed: Search can find one made since. Its page is held from here on.
    private func heldKey(_ playlist: ItemCopy) -> String {
        _ = models.playlists.page(playlist)
        return Self.key(playlist)
    }

    /// Every answering server's playlists; one that doesn't answer keeps those it had.
    func loadPlaylists() async {
        await models.playlists.load(servers: detailServers, failing: failingIDs)
        leaveAPlaylistGone()
    }

    /// Every server's channels and what is on them.
    var liveTV: LiveTVModel { models.liveTV }

    /// A server that takes the right to watch away takes its view too: Home, asked again, has the row go.
    func loadLiveTV(force: Bool = false) async {
        let refused = await liveTV.load(servers: homeModel.liveTVServers, failing: failingIDs, force: force)
        if refused { await refreshHome() }
    }

    /// The playlist on screen is gone (deleted in Jellyfin's web app): Home rather than an empty page.
    private func leaveAPlaylistGone() {
        if case .playlist(let key) = sidebar, !models.playlists.all.contains(where: { Self.key($0) == key }) { sidebar = .home }
    }

    /// The title's copy on the playlist's server goes in at the end; a corner card says so.
    func add(_ item: MergedItem, to row: PagePlaylistRow) async {
        guard let playlist = models.playlists.all.first(where: { Self.key($0) == row.id }) else { return }
        // Said on the click, as Mark as Watched is; put right if it was in there already, or the server says no.
        let card = CornerCard(title: PlaylistAdd.added.words(playlist.item.name), detail: item.title)
        cards.show(card)
        // Somebody else may be using the Mac by the time the server answers. What it said to this, and to each change of a
        // playlist below, is for the person who asked: the card names their playlist.
        let person = currentPerson
        let done = await models.playlists.add(row, servers: detailServers)
        guard done != .added, person == currentPerson else { return }
        cards.dismiss(card)
        if done == .failed { return playlistFailed(done.words(playlist.item.name), detail: PagePresentation.playlistRefusedMessage) }
        cards.show(CornerCard(title: done.words(playlist.item.name), detail: item.title))
    }

    /// New Playlist…'s Create: the name and the title taken now, before the alert clears its field on closing.
    @discardableResult func confirmNewPlaylist(named name: String) -> Task<Void, Never>? {
        guard let item = newPlaylistFor, let name = PlaylistRules.newName(name) else { return nil }
        newPlaylistFor = nil
        return Task { await createPlaylist(named: name, with: item) }
    }

    /// New Playlist…: one named `name` holding the title, on the first answering server that has it.
    func createPlaylist(named name: String, with item: MergedItem) async {
        guard let name = PlaylistRules.newName(name), let copy = PlaylistRules.home(for: item, failing: failingIDs), client(for: copy.serverID) != nil else { return }
        // The card and the sidebar's row on the click; every server's playlists, asked for after, correct the row.
        let card = CornerCard(title: "Added to \(name)", detail: item.title)
        cards.show(card)
        let person = currentPerson
        let made = await models.playlists.create(named: name, with: item, servers: detailServers, failing: failingIDs) { [weak self] row, made in
            // Its row chosen while the server made it: the made playlist's page, not Home once the lists are asked for.
            if self?.sidebar == .playlist(Self.key(row)) { self?.sidebar = .playlist(Self.key(made)) }
        }
        guard person == currentPerson else { return }
        leaveAPlaylistGone()
        if !made {
            cards.dismiss(card)
            playlistFailed("Couldn’t Make \(name)", server: copy.serverID)
        }
    }

    /// Rename…: the new name at once, on its page and in the sidebar.
    func renamePlaylist(_ playlist: ItemCopy, to name: String) async {
        let person = currentPerson
        guard await !models.playlists.rename(playlist, to: name, servers: detailServers, failing: failingIDs),
            person == currentPerson
        else { return }
        playlistFailed("Couldn’t Rename \(playlist.item.name)", detail: PagePresentation.playlistRefusedMessage)
    }

    /// Delete Playlist, once asked: its page goes with it.
    func deletePlaylist(_ playlist: ItemCopy) async {
        let person = currentPerson
        let gone = await models.playlists.delete(playlist, servers: detailServers, failing: failingIDs)
        guard person == currentPerson else { return }
        guard gone else {
            return playlistFailed("Couldn’t Delete \(playlist.item.name)", detail: PagePresentation.playlistRefusedMessage)
        }
        path.removeAll { $0 == .playlist(Self.key(playlist)) }
        leaveAPlaylistGone()
    }

    func askToDelete(_ playlist: ItemCopy) {
        titleMenuQuestion = (.deletePlaylist(playlist.item.name), { [weak self] in Task { await self?.deletePlaylist(playlist) } })
    }

    func playlistFailed(_ title: String, server: String) {
        let name = accounts.first { $0.serverID == server }?.serverName ?? server
        playlistFailed(title, detail: "\(name) didn’t answer.")
    }

    func playlistFailed(_ title: String, detail: String) {
        cards.show(CornerCard(symbol: "exclamationmark.triangle.fill", symbolColor: Palette.red, title: title, detail: detail))
    }

    /// The Trakt app this build was made with, if any.
    let traktApp: TraktApp?
    private var matchedTraktShelf: [WatchlistEntry]?
    var traktShelf: [WatchlistEntry]? { matchedTraktShelf.map(shown) ?? (trakt.watchlistFailed ? [] : nil) }
    /// Trakt's titles as every list shows them: without those only a hidden library has, the changes made here on them.
    func shown(_ entries: [WatchlistEntry]) -> [WatchlistEntry] {
        visibility.entries(entries).map { entry in
            var entry = entry
            entry.owned = entry.owned.map(shown)
            return entry
        }
    }
    @ObservationIgnored private var traktModel: TraktModel?
    var trakt: TraktModel {
        if let traktModel { return traktModel }
        let model = TraktModel(app: traktApp,
            secret: { [store] in await store.secret(for: TraktRules.secretKey) },
            setSecret: { [store] in await store.setSecret($0, for: TraktRules.secretKey) },
            transport: transport, servers: { [weak self] in self?.detailServers ?? [] }, queueFolder: cache.folder,
            person: currentPerson)
        model.onSignOut = { [weak self] in
            self?.matchedTraktShelf = nil
            self?.models.added.lists = [:]
            self?.cache.saveWatchlist(nil)
        }
        model.offlineSeries = { [weak self] serverID, seriesID in
            guard let self, let episode = downloads.downloads.first(where: {
                $0.state == .done && $0.manifest.serverID == serverID && $0.manifest.seriesID == seriesID
            }) else { return nil }
            return downloadStore.series(for: episode.manifest)
        }
        traktModel = model
        return model
    }

    func matchTraktShelf() async {
        guard let titles = trakt.watchlist else { return }
        let session = trakt.signInSession
        func isCurrent() -> Bool { !Task.isCancelled && trakt.signInSession == session && trakt.watchlist == titles }
        guard let entries = await traktEntries(titles), isCurrent() else { return }
        // Shown before Seerr is asked: a title just added waited for the pages of all the others. Each keeps its mark
        // from the last time meanwhile.
        let marks = (matchedTraktShelf ?? []).compactMap(\.seerr).map { ($0.id, $0) }
        matchedTraktShelf = entries.marked(Dictionary(marks) { first, _ in first })
        await seerr.learn(matchedTraktShelf ?? [])
        guard isCurrent() else { return }
        // Without Seerr the marks go, or another Seerr connected later would have them.
        matchedTraktShelf = hasSeerr ? matchedTraktShelf?.marked(seerr.known) : entries
        if trakt.confirmedWatchlist == titles { cache.saveWatchlist(matchedTraktShelf) }
    }

    /// Another Seerr, or none: what the last one said of these titles goes, and the new one is asked.
    func seerrReplaced() async {
        matchedTraktShelf = matchedTraktShelf?.map { entry in
            var entry = entry
            entry.seerr = nil
            return entry
        }
        await matchTraktShelf()
    }

    func traktEntries(_ titles: [TraktTitle]) async -> [WatchlistEntry]? {
        if titles.isEmpty { return [] }
        await ready()
        let servers = detailServers
        let session = trakt.signInSession
        let accountIDs = GridRules.accountIDs(servers)
        func isCurrent() -> Bool {
            trakt.signInSession == session && GridRules.accountIDs(detailServers) == accountIDs
        }
        guard let index = await KinofinModels.WatchlistShelf.match(trakt, servers: servers, needed: true, isCurrent: isCurrent, search: { servers in
            guard !servers.isEmpty else { return .init([]) }
            var held: [MergedItem] = []
            for kind in [GridKind.movies, .shows] {
                let grid = grid(kind)
                if grid.showsFolders == true {
                    // ponytail: asked for at each match while Show Folders is on; keep them for `GridRules.freshFor`,
                    // as the iPhone's `traktFolderMatches` does, if that shows.
                    held += shown(await GridBuilder.titles(kind, servers: servers, failing: failingIDs).items)
                } else {
                    await load(grid)
                    // A hidden library's too, or a title in it would read as one no server has.
                    held += shown(grid.all)
                }
            }
            return .init(held)
        }) else { return nil }
        return index.entries(titles)
    }

    func onTraktWatchlist(_ item: MergedItem) -> Bool? {
        if let on = trakt.onWatchlist(item) { return on }
        guard trakt.signedIn, let shelf = matchedTraktShelf, let kind = TraktRules.kind(item) else { return nil }
        let ids = TraktRules.ids(item)
        guard !ids.isEmpty else { return nil }
        return shelf.contains { $0.title.kind == kind && $0.title.ids.matches(ids) }
    }

    func setTraktWatchlist(_ item: MergedItem, _ on: Bool) async {
        guard let kind = TraktRules.kind(item) else { return }
        await setTraktWatchlist(TraktTitle(kind: kind, title: item.title, year: item.year, ids: TraktRules.ids(item)), on)
    }

    func setTraktWatchlist(_ title: TraktTitle, _ on: Bool) async {
        if let failure = await trakt.setWatchlist(title, on) {
            showTraktFailure(failure)
        } else {
            cards.show(CornerCard(symbol: "bookmark", title: on ? "Added to Watchlist" : "Removed from Watchlist", detail: title.title))
        }
    }

    func rateOnTrakt(_ item: MergedItem, _ rating: Int?) async {
        if let failure = await trakt.rate(item, rating) { showTraktFailure(failure) }
    }

    func rateOnTrakt(_ title: TraktTitle, _ rating: Int?) async {
        if let failure = await trakt.rate(title, rating) { showTraktFailure(failure) }
    }

    private func showTraktFailure(_ failure: TraktChangeFailure) {
        cards.show(CornerCard(symbol: "exclamationmark.triangle.fill", symbolColor: Palette.red,
            title: TraktChangeFailure.title, detail: failure.message))
    }

    func traktFacts(_ item: MergedItem) -> MetadataRow.TraktFacts? {
        guard trakt.signedIn, TraktRules.kind(item) != nil else { return nil }
        return MetadataRow.TraktFacts(score: trakt.scores(item)?.trakt, mine: trakt.rating(item))
    }

    /// Explore's Library side and which side shows: the iPhone's own.
    var explore: ExploreLibraryModel {
        if let model = models.explore { return model }
        let model = ExploreLibraryModel(now: { [weak self] in MainActor.assumeIsolated { self?.now() ?? Date() } })
        models.explore = model
        return model
    }

    /// Explore's genres, decades and Because You Watched rows, from every server and the Movies grid's own list.
    func loadExplore(force: Bool = false, holding named: [MergedItem]? = nil) async {
        await ready()
        await explore.load(servers: detailServers, failing: failingIDs, movies: grid(.movies), force: force, holding: named)
    }

    var discover: SeerrDiscover {
        if let (account, model) = models.discover, account == seerr.accountID { return model }
        let model = SeerrDiscover { [weak self] in await self?.seerr.client() }
        models.discover = (seerr.accountID, model)
        return model
    }

    func grid(_ kind: GridKind) -> LibraryGridModel {
        if let grid = models.grids[kind] { return grid }
        let grid = LibraryGridModel(kind: kind, defaults: remembers?.defaults ?? unsaved, cache: cache,
            now: { [weak self] in MainActor.assumeIsolated { self?.now() ?? Date() } })
        models.grids[kind] = grid
        return grid
    }
    /// Where a library with nothing to remember by (a test) keeps its grids' choices: nowhere.
    @ObservationIgnored private let unsaved = UnsavedDefaults()

    /// Where the grid's page is scrolled: kept like the grid, so going back to it shows it as it was left.
    func scroll(_ kind: GridKind) -> GridScroll {
        if let scroll = models.scrolls[kind] { return scroll }
        let scroll = GridScroll()
        models.scrolls[kind] = scroll
        return scroll
    }

    /// Every page of every server for the grid, as the people in use, unless the list it holds is the one wanted
    /// and still fresh. `force`: Try Again after no server answered. `holding`: `LibraryGridModel.load`.
    func load(_ grid: LibraryGridModel, force: Bool = false, holding named: [MergedItem]? = nil) async {
        // The library learns its accounts on its first refresh; a grid opened first (the scroll test) asks itself.
        await ready()
        if grid.all.isEmpty, !grid.loaded { grid.seed(GridRules.cut(grid.kind, from: heldTitles, by: grid.choice)) }
        await grid.load(servers: detailServers, failing: failingIDs, force: force, holding: named)
    }

    /// The same for the page on screen: once more, not for ever, when one that didn't answer is there after all, before the
    /// others' lists were in. Not once Switch User has come, as each person's grids are their own.
    func loadPage(_ grid: LibraryGridModel, force: Bool = false) async {
        await load(grid, force: force)
        guard await homeModel.findOut(grid.missed), !Task.isCancelled, self.grid(grid.kind) === grid else { return }
        await load(grid, force: true)
    }

    /// What the grid's page shows: its list with the watched and favourite changes made here on it, cut to its
    /// filter, its folders first. `onlyDownloaded`: `HomeModel.onlyDownloaded`.
    func items(in grid: LibraryGridModel, onlyDownloaded: Bool = false) -> [MergedItem] {
        let cut = grid.projectedItems({ self.titles.shown($0) }, adding: titles.newFavorites,
            downloaded: onlyDownloaded ? finished.map(savedTitle) : nil, visibility: visibility)
        let folders = GridRules.folders(cut)
        return folders.isEmpty ? cut : folders + cut.filter { !GridRules.isFolder($0) }
    }

    /// Every title the grid has to show, whatever its filter.
    func everything(in grid: LibraryGridModel) -> [MergedItem] { shown(visibility.items(grid.all)) }

    /// A list as the servers sent it, with what `titles` holds on it: the changes made here, and the positions
    /// waiting for a server that's down over what it last said.
    func shown(_ list: [MergedItem]) -> [MergedItem] { titles.shown(list) }

    func shown(_ item: MergedItem) -> MergedItem { titles.shown(item) }

    /// The title whose page `item` opens: itself, or for an episode or a season its show. nil for what opens a grid
    /// (a collection, a person, a folder) or a playlist.
    static func page(for item: MergedItem) -> MergedItem? {
        if case .title(let page, _) = LibraryDestination.item(item) { page } else { nil }
    }

    /// What a click on `item` opens: `LibraryDestination` says, as on iPhone and iPad, and this is where it is on
    /// the Mac's path.
    func open(_ item: MergedItem) {
        switch LibraryDestination.item(item) {
        case .grid(let kind): path.append(.grid(kind))
        case .playlist(let playlist): path.append(.playlist(heldKey(playlist)))
        // An episode, or a season, opens its show's page on its season, the row at the episode.
        case .title(let page, let from):
            let detail = detail(page)
            if let from { detail.season = PageRules.season(from) }
            detail.model.opened = from
            path.append(.item(page))
        case .liveTV: go(to: .liveTV)
        // No title leads there.
        case .favorites, .playlists, .watchlist, .traktList, .genres, .libraries, .downloads, .discover, .requests,
            .request:
            break
        }
    }

    /// What a click on `item` would ask for, asked now. The pointer resting on a tile calls this. A click that opens
    /// a grid (a collection, a person, a folder): the grid and its first posters. One that opens a page: the page,
    /// and the backdrop and logo across the top of it, so it opens whole. One that plays (Continue
    /// Watching, an episode's still): the title's own copies, which are what Play asks for.
    func prefetch(_ item: MergedItem, plays: Bool = false) async {
        if !plays, case .grid(let kind) = LibraryDestination.item(item) { return await warm(grid(kind)) }
        guard let page = plays ? item : Self.page(for: item), !page.copies.isEmpty else { return }
        if !plays { await images.prefetch(TitlePage.art(page)) }
        let model = detail(page)
        await model.load()
        // An episode's show is known by its ID alone until its page has loaded.
        if !plays { await images.prefetch(TitlePage.art(model.merged)) }
    }

    /// For a title that plays without its page being open: what the page would have asked and read before Play. For as long
    /// as its task runs.
    func readAhead(_ item: MergedItem) async {
        await prefetch(item, plays: true)
        await detail(item).holdIndex()
    }

    /// Movies and TV Shows (or their folders), there once Home is up, with the posters at the top of each: their
    /// grids, Explore and the filters cut from them then open with nothing to wait for. Collections, Favorites,
    /// Explore and Requests follow in their own task, so what Home does next never waits on them. Each list comes from the
    /// one this Mac saved, when Home names nothing that one lacks, and from the servers otherwise.
    func warmUp() async {
        guard !models.warmed else { return }
        models.warmed = true
        let home = homeModel.snapshot
        Task { await warmRest(movies: home?.recentMovies ?? []) }
        await warm(grid(.movies), holding: home?.recentMovies ?? [])
        await warm(grid(.shows), holding: home?.recentShows ?? [])
    }

    private func warm(_ grid: LibraryGridModel, holding named: [MergedItem]? = nil) async {
        await load(grid, holding: named)
        await images.prefetch(items(in: grid).prefix(LibraryGridView.firstScreen).compactMap(LibraryGridView.poster))
    }

    private func warmRest(movies: [MergedItem]) async {
        async let collections: Void = warm(grid(.collections), holding: [])
        async let favorites: Void = warm(grid(.favorites), holding: [])
        _ = await (collections, favorites)
        await loadExplore(holding: movies)
        if hasSeerr { await seerr.loadRequests() }
    }

    /// See All, or a genre: the grid pushed over the page.
    func show(_ kind: GridKind) {
        path.append(.grid(kind))
    }

    /// The server whose own library is up, or the title up was opened from, there or in a folder or a collection of it:
    /// it plays from that server while it can, whatever Settings say. Not a title ⌘K opened over it, which comes with
    /// every server's copies.
    var openedFrom: String? {
        let title = path.last?.titleItem
        for route in (title == nil ? path[...] : path.dropLast()).reversed() {
            guard case .grid(let kind) = route else { return nil }
            guard let server = kind.libraryServer else { continue }
            return title?.copies.contains { $0.serverID != server } == true ? nil : server
        }
        return nil
    }

    /// The title's page as already fetched (its tile pointed at, its page visited), without asking for it.
    func loadedDetail(_ item: MergedItem) -> TitlePage? {
        models.pages?.held(item).flatMap { $0.loaded ? TitlePage(model: $0, library: self) : nil }
    }

    /// What was saved beside the downloads, which is all Play goes by; with `pages`, the pages kept for reading too.
    private func savedTitles(pages: PageStore? = nil) -> SavedTitles {
        SavedTitles(store: downloadStore, downloads: { [weak self] in self?.downloads.downloads ?? [] }, pages: pages,
            person: { [weak session] in session?.userID(on: $0) })
    }

    /// The title's page, the one already held when there is one: the shared model, as this library reads it.
    func detail(_ item: MergedItem, partialShow: SeerrTitle? = nil) -> TitlePage {
        let models = models
        let pages = models.pages ?? {
            let pages = TitlePageCache(droppingStale: false, now: { [weak self] in MainActor.assumeIsolated { self?.now() ?? Date() } })
            // Until the servers answer, and while they are away, what this Mac has of a title draws its page.
            pages.saved = savedTitles(pages: session.pages)
            models.pages = pages
            return pages
        }()
        return TitlePage(model: pages.page(item, home: homeModel.snapshot), library: self, partialShow: partialShow)
    }

    /// Adds the title to Favorites, or takes it out, on every server that has it.
    func setFavorite(_ merged: MergedItem, _ on: Bool) async {
        await change(merged, .favorite(on))
    }

    /// Marks the title watched or not on every server that has it; a corner card says so, with Undo where Undo can
    /// put back what was there.
    func setPlayed(_ merged: MergedItem, _ played: Bool) async {
        let undo = TitleStateLog.canUndo(merged, marking: played) ? undo { await $0.change(merged, .played(!played)) } : nil
        let card = CornerCard(title: played ? "Marked as Watched" : "Marked as Unwatched", detail: merged.title, action: undo)
        cards.show(card)
        if case .refused = await change(merged, .played(played)) { cards.dismiss(card) }
    }

    /// The same for a season, or everything up to an episode: one card for all of it, and Undo puts every place back too.
    func mark(_ mark: EpisodesMark) async {
        let made = Date(), theirs = Self.ids(mark.episodes)
        let noted = (remembers?.watchedElsewhere ?? [:]).filter { theirs.contains($0.key) }
        let card = CornerCard(title: mark.played ? "Marked as Watched" : "Marked as Unwatched", detail: mark.detail,
            action: undo {
                // Watched on another server only, and still unknown to theirs.
                $0.remembers?.watchedElsewhere.merge(noted) { $1 }
                await $0.change(mark, undoing: made)
            })
        cards.show(card)
        // One episode refused, the rest are marked, and only this card has their places.
        if case .refused = await change(mark, at: made), titles.project(mark.episodes) == mark.episodes { cards.dismiss(card) }
    }

    @discardableResult private func change(_ mark: EpisodesMark, at: Date = Date(), undoing made: Date? = nil) async -> TitleStateLog.Outcome {
        let outcome = said(await titles.change(mark, at: at, undoing: made, away: failingIDs))
        outdateLists(.episode)
        if !mark.played, made == nil {
            // Only the copies it changes are sent: `saveChange` hears nothing of one its server never had as watched.
            let unwatched = Self.ids(titles.project(mark.episodes).filter { !$0.isPlayed })
            forgetElsewhere { id, _ in unwatched.contains(id) }
        }
        await titlesChanged(HomeSnapshotBuilder.Changed.marking(mark.episodes.flatMap(\.copies)))
        return outcome
    }

    /// Their downloads' IDs, whether or not there are any.
    private static func ids(_ titles: [MergedItem]) -> Set<Download.ID> {
        Set(titles.flatMap(\.copies).map { Download.id(serverID: $0.serverID, itemID: $0.item.id) })
    }

    /// Nothing once somebody else is in use: it would change what they have watched.
    private func undo(_ change: @escaping @MainActor (LibraryModel) async -> Void) -> CornerCard.Action {
        let people = GridRules.accountIDs(titles.servers)
        return CornerCard.Action(label: "Undo") { [weak self] in
            guard let self, GridRules.accountIDs(self.titles.servers) == people else { return }
            Task { await change(self) }
        }
    }

    /// Shown everywhere at once by `titles`, which sends it to every copy.
    @discardableResult private func change(_ merged: MergedItem, _ kind: StateChange.Kind) async -> TitleStateLog.Outcome {
        let outcome = said(await titles.change(merged, kind, skipping: failingIDs, away: failingIDs))
        outdateLists(merged.representative.type)
        // A favourite changes nothing else on screen.
        guard case .played = kind else { return outcome }
        await titlesChanged(HomeSnapshotBuilder.Changed.marking(merged.copies))
        homeModel.titlePages.learn([merged], servers: homeModel.servers, down: failingIDs)
        return outcome
    }

    /// What a server didn't take is said in a corner card, in the words the iPhone's alert uses.
    private func said(_ outcome: TitleStateLog.Outcome) -> TitleStateLog.Outcome {
        if case .refused(let failure?) = outcome {
            cards.show(CornerCard(symbol: "exclamationmark.triangle.fill", symbolColor: Palette.red, title: failure.title, detail: failure.message))
        }
        return outcome
    }

    /// The pages and Home, after a mark here or on another device. What is Up Next only the servers know: asked again,
    /// after a refresh already under way, which was asked before they had it. `changes`: `HomeModel.refresh`'s.
    func titlesChanged(_ changes: [String: HomeSnapshotBuilder.Changed] = [:]) async {
        await refreshPages()
        await homeModel.settled()
        await refreshHome(about: changes)
    }

    /// What the servers hold has changed (something played, or was marked): every page asks again when next wanted,
    /// the open one now. A show marked watched shows it on each episode.
    private func refreshPages() async {
        models.pages?.expire()
        await loadShownPage()
    }
    private func loadShownPage() async {
        if let top = path.last?.titleItem { await detail(top).load() }
    }

    /// After each of the player's Progress and Stopped reports: `kind` is where the session got to
    /// when the report couldn't reach `copy`'s server, which waits for it and shows at once; nil, the report landed
    /// and nothing waits. Finished, the title's other copies are marked watched.
    /// `servers`: as they were when it started. What it leaves is for the people in use then, not for whoever is now.
    func reportWaits(
        _ kind: StateChange.Kind?, item: BaseItem, copy: PlayableCopy, copies: [PlayableCopy], servers: [SignedInServer]
    ) async {
        let wasFinished = waiting.contains { change in
            guard change.itemID == copy.itemID, change.serverID == copy.serverID, case .progress(_, _, true) = change.kind else { return false }
            return true
        }
        guard let server = servers.first(where: { $0.id == copy.serverID }) else { return }
        await titles.wait(kind, itemID: copy.itemID, server: server)
        models.pages?.played([copy.itemID], on: copy.serverID)
        outdateLists(item.type)
        guard case .progress(_, _, true)? = kind, !wasFinished else { return }
        var others: [ItemCopy] = []
        for other in copies where other.serverID != copy.serverID || other.itemID != copy.itemID {
            guard !others.contains(where: { $0.serverID == other.serverID && $0.item.id == other.itemID }) else { continue }
            others.append(ItemCopy(serverID: other.serverID, item: BaseItem(id: other.itemID, name: item.name, serverID: other.serverID, type: item.type)))
        }
        await titles.deliver(.played(true), to: others, on: servers)
    }

    /// What Play starts; the player shows while it is set.
    struct PlayRequest: Identifiable, Equatable {
        var id = UUID()
        let item: BaseItem
        let copy: PlayableCopy
        let start: PlaybackStart
        /// Every copy of the title, for the player to fall back on.
        var copies: [PlayableCopy] = []
        /// The title as each server has it, for whichever of them plays.
        var items: [ItemCopy] = []
        /// The copies that gave way to this one: each is tried once, as on the iPhone.
        var tried: Set<PlayableCopy.ID> = []
        /// Tracks picked before Play, on the title's page or on the device that sent it, as the file that plays numbers them.
        var audio: Int?
        var subtitle: Int?
        /// Its server didn't answer, or it was played from Downloads: the copy's file plays, whatever it is.
        var onlyFile = false
    }

    var playing: PlayRequest? {
        didSet {
            if playing?.id != oldValue?.id {
                playerMinimized = false
                playingFile = playing.flatMap(file)
                // The one that makes way ends now, not once its picture has faded out: a channel gives its tuner back
                // before the next one asks for it, and the server hears that it stopped before the next one starts.
                if playing != nil, let last = activePlayer { stop(last) }
                // What couldn't play before is old news.
                if playing != nil { for card in cards.cards where card.sharesDiagnostics { cards.dismiss(card) } }
                dropAhead()
            }
            // A download from the server being streamed from waits until playback stops: the stream comes first.
            let streaming = playingFile == nil ? playing?.copy.serverID : nil
            if downloads.streamingServer != streaming { downloads.streamingServer = streaming }
        }
    }
    /// The download playing in place of its server's stream: settled once, as the title starts.
    private(set) var playingFile: SavedFile?

    private func file(for request: PlayRequest) -> SavedFile? {
        file(for: request.copy, audio: request.audio, onlyFile: request.onlyFile)
    }
    private func file(for copy: PlayableCopy, audio: Int?, onlyFile: Bool) -> SavedFile? {
        guard let file = savedFile(copy) else { return nil }
        let answering = !onlyFile && !failingIDs.contains(copy.serverID)
        return file.plays(copy, audio: audio, answering: answering, rate: (remembers ?? .shared).streamRate(for: copy.serverID),
            display: display())
            ? file : nil
    }
    /// `copy` with the tracks it would play with: a download in its stream's place has its own.
    func asPlayed(_ copy: PlayableCopy, audio: Int?, onlyFile: Bool) -> PlayableCopy {
        file(for: copy, audio: audio, onlyFile: onlyFile)?.asSaved(copy) ?? copy
    }
    /// The player left for Picture in Picture: the library is back while the floating window plays. Home asks again, as
    /// on the iPhone: what was added under the player was only noted.
    var playerMinimized = false {
        didSet { if playerMinimized, !oldValue { Task { await refreshHome(unlessFresh: true) } } }
    }

    /// `fresh`: picked by hand, it takes over nothing of a title that played on in Picture in Picture. `picks`: the tracks
    /// chosen before Play, which are the defaults from now on, as ones chosen in the player are.
    func play(
        _ item: BaseItem, copy: PlayableCopy, from start: PlaybackStart, copies: [PlayableCopy] = [],
        items: [ItemCopy] = [], picks: TrackPicks? = nil, fresh: Bool = false, onlyFile: Bool = false
    ) {
        // As the copy's own server has it: asked for another's show, it knew no next episode.
        let item = PlayerPolicy.item(for: copy, in: items) ?? item
        _ = nextPlayTicket()
        // Signed out of since the copy was found: with no player to show, the window stayed off behind it. A download
        // outlives its sign-in, but where it stops has nowhere to go.
        guard client(for: copy.serverID) != nil else {
            Task { await cannotPlay(MergedItem(serverID: copy.serverID, item: item)) }
            return
        }
        if fresh { (queue, sleepTimer, quality, playsFrom) = (nil, nil, nil, nil) }
        var request = PlayRequest(item: item, copy: copy, start: start, copies: copies, items: items, onlyFile: onlyFile)
        if let picks {
            request.audio = picks.on(copy).audio
            let opened = file(for: request)?.asSaved(copy) ?? copy
            (request.audio, request.subtitle) = picks.on(opened)
            picks.remember(for: item, on: opened, in: remembers ?? .shared)
        }
        playing = openedAhead(request) ?? request
    }

    /// Every copy of `merged` on every server that answers, each with its full item (media sources, people). A shelf
    /// lists a title only from the servers it came from, so a movie or show is also looked up by name on the others
    /// and kept where its IDs match. Servers that are down aren't waited on, unless `skipping` names others.
    func details(_ merged: MergedItem, skipping: Set<String>? = nil,
        until enough: (@Sendable (ItemCopy) -> Bool)? = nil) async -> [(serverID: String, item: BaseItem)] {
        await PageBuilder.details(merged, servers: detailServers, skipping: skipping ?? failingIDs, until: enough)
    }

    /// Whether `page` came whole while Play waited: with more than one server, a moment. One that doesn't answer keeps
    /// the page waiting, not Play.
    func loaded(_ page: TitlePage) async -> Bool {
        guard detailServers.count > 1 else { await page.load(); return true }
        return await Task { await page.load() }.value(within: PageBuilder.patience) != nil
    }

    /// A show's episodes, for Play and Shuffle: its page's, or, when that is still waiting for a server, those of the
    /// servers that answer. `here`: none did, and these are on this Mac.
    private func episodesToPlay(_ show: MergedItem) async -> (episodes: [MergedItem], here: Bool) {
        let (page, saved) = (detail(show), savedTitles())
        // Its page waits ten seconds for a server that is off: a show that is on this Mac plays without it, as on the
        // iPhone.
        if page.isFresh || !saved.holds(page.merged), await loaded(page) { return (page.playable, false) }
        let title = await PageBuilder.title(
            page.merged, servers: detailServers, down: failingIDs, saved: saved, forPlay: true)
        return (shown(title?.episodes ?? []), title?.isHere == true)
    }

    /// The copies Play chooses between, from `details`.
    func copies(_ details: [(serverID: String, item: BaseItem)]) -> [PlayableCopy] {
        PageRules.copies(details, names: accounts.names)
    }

    var detailServers: [SignedInServer] { session.servers }

    /// Nothing plays from these now, as on the iPhone (`HomeModel.unreachableIDs`).
    var unreachableIDs: Set<String> { Set((unreachable + refusing).map(\.serverID)) }

    /// `picks`: tracks picked on one of them, which plays while its server is there. `playFrom`: as `play` is told.
    func playbackCopy(_ copies: [PlayableCopy], picks: TrackPicks? = nil, playFrom: String? = nil) -> PlayableCopy? {
        let prefs = remembers ?? .shared
        // One that is here plays with its server away.
        let local = Set(copies.filter { savedFile($0) != nil }.map(\.id))
        let copies = copies.filter { local.contains($0.id) || !unreachableIDs.contains($0.serverID) }
        let remembered = Dictionary(uniqueKeysWithValues: Set(copies.map(\.serverID)).compactMap { id in
            prefs.streamRate(for: id).map { (id, $0) }
        })
        return CopyRule.playbackCopy(copies, explicit: picks?.listed(in: copies), display: display(), unreachable: [],
            setting: CopyRule.playFrom(prefs, openedFrom: playFrom, among: copies.map(\.serverID),
                saved: Set(copies.filter { local.contains($0.id) }.map(\.serverID))),
            speeds: remembered, remembered: remembered, local: local)
    }

    /// Details' Remove, beside each of a server's addresses.
    func removeAddress(_ url: URL, server: String) async {
        await session.removeAddress(url, fromServer: server)
        await refreshHome()
    }

    /// Settings › Servers › Details' Name, in Kinofin only.
    func rename(server: String, to name: String) async {
        await session.rename(server: server, to: name)
        // Home's cards and pages name servers from the accounts; the copies they hold carry the name too.
        await refreshHome()
    }

    /// Why none of a title's copies plays, in the words of every other page. Not while a server is still being asked at
    /// launch: the Mac has no "Connecting…" line, and the page only flashed red. Nor when it is on this Mac; `playing`:
    /// what Play would start, a show's next episode.
    func awayNote(_ item: MergedItem, playing: MergedItem? = nil) -> String? {
        let ids = item.copies.map(\.serverID)
        guard health.pending.isDisjoint(with: ids), let note = homeModel.awayNote(ids) else { return nil }
        return savedCopies(of: playing ?? item).contains { client(for: $0.serverID) != nil } ? nil : note
    }

    /// Plays `merged` from its default copy, from where the server says it was left: Continue Watching, an episode's
    /// still, Home's hero. A show plays its next episode.
    /// The command bar while it's open.
    var commandBar: CommandBarModel?
    /// The player on screen, for the command bar's track and copy choices.
    @ObservationIgnored weak var activePlayer: PlayerModel? {
        didSet {
            // The last one on this server may still be telling it that it stopped, which ends whatever plays there by
            // then. One from another server may have been on for a moment since.
            let before = closing + [oldValue].compactMap(\.self)
            if let activePlayer, let last = before.last(where: { $0.copy.serverID == activePlayer.copy.serverID }) {
                activePlayer.follow(last)
            }
            guard let live = activePlayer?.live else { return }
            live.onHolds = { [weak self, unowned live] in
                self?.held.removeAll { $0 === live }
                if live.holds { self?.held.append(live) }
                self?.waitForSleep()
                self?.onSocketsChange?()
            }
        }
    }
    /// The TV channels not given back yet. Each is somebody's tuner, and outlives its player by its Close.
    @ObservationIgnored private var held: [LivePlayback] = []
    /// The servers one is held on, as `TouchPlayback.channelServers`.
    var channelServers: Set<String> { Set(held.map(\.serverID)) }
    /// Only while a channel is held: a film doesn't keep the Mac from sleeping for a moment.
    @ObservationIgnored private var sleepHold: SleepHold?

    private func waitForSleep() {
        if held.isEmpty {
            sleepHold = nil
        } else if sleepHold == nil {
            sleepHold = SleepHold { [weak self] in await self?.leaveChannels() }
        }
    }

    /// The Mac goes to sleep: it does once this ends. Asleep before the Close was out, it left the tuner taken until it woke.
    func leaveChannels() async {
        activePlayer?.leaveChannel()
        await lastReports()
    }
    /// The title on the Up Next card, open already and out of sight.
    @ObservationIgnored let ahead = NextAhead()

    func toggleCommandBar(app: AppModel? = nil) {
        commandBar = commandBar == nil ? CommandBarModel(library: self, app: app) : nil
    }

    /// Get Info: the inspector at the window's right, on this title.
    var inspected: MergedItem?

    func getInfo(_ item: MergedItem) {
        inspected = item
    }

    /// `queue`: what plays after it, in order (a playlist's rest, Shuffle's order); empty, nothing after it, and the
    /// player closes at its end; nil, no queue, and a show's next episode follows. `continuing`: Up Next
    /// playing on through what was already going, which keeps the sleep timer and the Quality pick. Anything else is a fresh start: a
    /// title picked by hand while another played on in Picture in Picture took over its queue and timer.
    /// `startTicks`: where to start instead of the title's resume point (a remote's Play). `preferDownload`: pressed in
    /// Downloads, so its file plays; the servers are asked only where it was left. `page`: its own, when Play was pressed
    /// there: the copy and tracks chosen under it go along, for a show those of its next episode. `picks`: tracks another
    /// device sent with it. `playFrom`: the server whose own library it is pressed in, which its page knows (`openedFrom`).
    /// `here`: no server answered for its show a moment ago, so none is waited for again.
    func play(
        _ merged: MergedItem, fromStart: Bool = false, startTicks: Int64? = nil, queue: [MergedItem]? = nil,
        continuing: Bool = false, preferDownload: Bool = false, page: TitlePageModel? = nil, picks: TrackPicks? = nil,
        playFrom: String? = nil, here: Bool = false
    ) async {
        let playFrom = playFrom ?? (page == nil ? nil : openedFrom)
        if merged.representative.type == .playlist { return await playPlaylist(heldKey(merged.copies[0])) }
        if merged.representative.type == .boxSet {
            let ticket = nextPlayTicket()
            let films = GridRules.sorted(await collectionTitles(merged), by: .year, ascending: true)
            // A later Play, or a Stop, while its list loaded: that one wins.
            guard ticket == playTicket else { return }
            guard let set = PageRules.playThrough(films, collection: true) else { return await cannotPlay(merged) }
            return await play(set.first, fromStart: fromStart, queue: set.rest, playFrom: playFrom)
        }
        // A channel has one copy, no place to go on from and nothing after it: nothing is asked before it opens.
        if merged.representative.type == .channel, let copy = merged.copies.first {
            let ticket = nextPlayTicket()
            await ready(for: merged, preferring: copy.serverID)
            guard ticket == playTicket else { return }
            let name = accounts.names[copy.serverID] ?? ""
            return play(copy.item, copy: .channel(copy, serverName: name), from: .exact(0), fresh: true)
        }
        let ticket = nextPlayTicket()
        let timer = sleepTimer
        await ready(for: merged, preferring: page?.selected?.serverID ?? playFrom ?? CopyRule.playFromServer())
        if merged.representative.type == .series {
            let (episodes, here) = await episodesToPlay(merged)
            guard ticket == playTicket else { return }
            let next = PageRules.next(in: episodes, fromBeginning: fromStart)
            guard let next else { return await cannotPlay(merged) }
            return await play(
                next, fromStart: fromStart, startTicks: startTicks, queue: queue, continuing: continuing,
                preferDownload: preferDownload, page: page == nil ? nil : detail(next).model, playFrom: playFrom,
                here: here)
        }
        let (picked, picks) = (page?.selected, page?.takePicks(prefs: remembers ?? .shared) ?? picks)
        // A page can show what it saved, but only the server can play: never one that's down, or whose address
        // failed the ID check. A page fetched a moment ago (its tile pointed at, or open) already has every copy:
        // nothing more is asked, and the player opens at once.
        // A title on this Mac doesn't wait for a server that doesn't answer.
        let saved = savedCopies(of: merged)
        let found: [(serverID: String, item: BaseItem)]
        // For a file from Downloads: where the title was left on any device, not only on this one.
        var left: [(serverID: String, item: BaseItem)] = []
        if here {
            found = []
        } else if preferDownload, !saved.isEmpty {
            found = []
            left = await Task { await details(merged) }.value(within: savedWait) ?? []
        } else if let page = loadedDetail(merged), let told = homeModel.answersForPlay(merged, down: failingIDs),
            !page.copies.isEmpty
        {
            found = told.map { (serverID: $0.serverID, item: $0.item) }
        } else {
            let away = unreachableIDs.union(unverifiedIDs)
            // The copy the tracks were chosen on is waited for, as one chosen itself is.
            let wanted = picked ?? picks.flatMap { away.contains($0.copy.serverID) ? nil : $0.copy }
            let asked = Task {
                await details(merged, skipping: away,
                    until: CopyRule.enough(for: merged, explicit: wanted, setting: playFrom ?? CopyRule.playFrom(), down: away))
            }
            found = saved.isEmpty ? await asked.value : await asked.value(within: savedWait) ?? []
        }
        // A later Play, or a Stop, while this one was finding its copies: that one wins.
        guard ticket == playTicket else { return }
        let all = withSaved(copies(found), of: merged)
        let known = found + left
        let fresh = PageRules.answered(merged, found: known + saved.filter { saved in
            !known.contains { $0.serverID == saved.serverID && $0.item.id == saved.item.id }
        })
        let chosen = picked.map { CopyRule.listed($0, in: all) } ?? playbackCopy(all, picks: picks, playFrom: playFrom)
        guard let copy = chosen, let item = PlayerPolicy.item(for: copy, in: fresh.copies)
        else {
            // What was found, and never which title: one without IDs is known by its name, and the report has the log.
            let seen = found.map { "\($0.item.type.rawValue) with \($0.item.mediaSources?.count ?? -1) files" }
            let copies = seen.isEmpty ? "no copy came" : seen.joined(separator: ", ")
            Self.log.error("Nothing to play: \(copies, privacy: .public)")
            return await cannotPlay(merged)
        }
        // The shelf's resume point can predate the last session; the items just fetched can't.
        let changes = titles.pending
        let resume = PlayerPolicy.resume(in: PageRules.applying(changes, to: fresh).overlaying(changes), explicit: startTicks, fromBeginning: fromStart)
        // Only now that it plays: what was playing kept its own while this one was looked for.
        (self.queue, queueFromStart, playsFrom) = (queue, fromStart, playFrom)
        if !continuing {
            (sleepTimer, quality) = (nil, nil)
        } else if activePlayer?.session.asleep == true {
            // The timer ran out in that time: it goes along, so the title opens paused.
            sleepTimer = timer
        }
        play(item, copy: copy, from: .resume(resume), copies: all, items: fresh.copies, picks: picks,
            onlyFile: !found.contains { $0.serverID == copy.serverID && $0.item.id == copy.itemID })
        guard picked == nil else { return }
        // A copy on a server that's down: another plays, and a card says so. A file here plays from no server.
        if playingFile == nil, let down = merged.copies.first(where: { unreachableIDs.contains($0.serverID) && $0.serverID != copy.serverID }) {
            let why = homeModel.awayNote([down.serverID]) ?? "Can’t reach \(accounts.names[down.serverID] ?? down.serverID)"
            cards.show(CornerCard(symbol: "server.rack", title: "Playing from \(copy.serverName)", detail: "\(why)."))
        }
    }

    /// Bumped by every Play and by closing the player: a Play whose lookups land after a later one, or after a Stop,
    /// sets nothing (2026-12-05).
    @ObservationIgnored private var playTicket = 0
    /// With the file here, how long Play and a link wait for a server, as on the iPhone.
    @ObservationIgnored var savedWait: Duration = .seconds(3)
    private func nextPlayTicket() -> Int {
        playTicket &+= 1
        // What plays now makes way for it: its end, or a stream that fails, must not close the player and call it off.
        activePlayer?.session.findsNext = true
        return playTicket
    }

    // MARK: Remote control

    /// A Play from another device, in `serverID`'s IDs. The title is found on every server and its
    /// copy chosen here, for this Mac's display, so a Play sent through the 1080p server still plays the 4K HDR copy.
    /// A copy the sender named is played exactly, with the tracks named with it. Nothing found merges: the item as
    /// sent plays. No start sent is the beginning, as Jellyfin's own players take it.
    func playRemote(_ request: RemotePlay, from serverID: String) async {
        let ticket = nextPlayTicket()
        let resolved = try? await TargetPlayback.resolve(request, from: serverID, servers: detailServers,
            down: failingIDs, savedEpisodes: savedTitles())
        guard ticket == playTicket else { return }
        guard let resolved else {
            activePlayer?.session.findsNext = false
            return cards.show(
                CornerCard(
                    symbol: "exclamationmark.triangle.fill", symbolColor: Palette.red, title: "Can’t Play What Was Sent",
                    detail: "The server it came through didn’t answer."))
        }
        let start = request.startPositionTicks ?? 0
        if let copy = resolved.explicit {
            let item = resolved.item.representative
            if let picks = resolved.picks {
                return play(item, copy: copy, from: .resume(start), copies: copies([(serverID, item)]), picks: picks, fresh: true)
            }
            let tracks = TargetPlayback.takesTracks(copy, of: request, from: serverID, explicit: resolved.explicit,
                honorTracksOnDefaultCopy: false)
            (queue, sleepTimer, quality, playsFrom) = (nil, nil, nil, nil)
            playing = PlayRequest(
                item: item, copy: copy, start: .resume(start), copies: copies([(serverID, item)]),
                audio: tracks ? request.audioStreamIndex : nil, subtitle: tracks ? request.subtitleStreamIndex : nil)
            return
        }
        await play(resolved.item, startTicks: start, picks: resolved.picks)
    }

    /// DisplayContent: the title's page, from `serverID`'s ID.
    func showRemote(_ itemID: String, from serverID: String) async {
        guard let item = await title(KinofinLink(action: .open, serverID: serverID, itemID: itemID)) else { return }
        open(item)
    }

    /// The servers the remote's sockets may go to: never one whose address failed the ID check, which would get the
    /// token.
    var remoteClients: [(serverID: String, client: JellyfinClient)] {
        accounts.filter { !unverifiedIDs.contains($0.serverID) }.compactMap { account in
            client(for: account.serverID).map { (account.serverID, $0) }
        }
    }

    /// Told each time the library has the servers as `session` now has them, their addresses checked, and as a TV channel
    /// is opened or given back.
    @ObservationIgnored var onSocketsChange: (() -> Void)?

    /// The player closes: what it queued and timed goes with it, and the servers' new resume points are fetched once
    /// its last report has landed.
    func closePlayer() {
        // A Play still finding its copies is called off too.
        playTicket &+= 1
        guard playing != nil else { return }
        unattended = 0
        sleepTimer = nil
        quality = nil
        queue = nil
        withAnimation(Motion.easeOut(Motion.fade)) { playing = nil }
        // Gone from ⌘K and the remote at once: the closed one lives on until its last report lands.
        let stopping = activePlayer.map { stop($0) }
        activePlayer = nil
        Task { await afterPlayback { await stopping?.value } }
    }

    /// Players that closed, or made way for the next title, whose server or Trakt doesn't know yet where they stopped.
    @ObservationIgnored private var closing: [PlayerModel] = []
    var hasMoreToReport: Bool { activePlayer != nil || !closing.isEmpty || !held.isEmpty }

    @discardableResult func stop(_ player: PlayerModel) -> Task<Void, Never> {
        if player === activePlayer { dropAhead() }
        closing.append(player)
        let stopping = Task.immediate { await player.stop() }
        Task {
            await stopping.value
            await trakt.lastScrobble?.value
            closing.removeAll { $0 === player }
        }
        return stopping
    }

    /// Quitting while a title plays, or just after it closed: the player closes, and the app stays until its server and
    /// Trakt know where it stopped. Not for longer than `limit`: a server that went away doesn't hold up ⌘Q.
    func finishPlaying(within limit: Duration? = nil) async {
        if let activePlayer { stop(activePlayer) }
        await lastReports(within: limit)
    }

    /// As `finishPlaying`, with what plays now left alone.
    func lastReports(within limit: Duration? = nil) async {
        let (players, channels) = (closing, held)
        _ = await Task {
            for player in players { await player.stop() }
            for channel in channels { await channel.closing?.value }
            await trakt.lastScrobble?.value
        }.value(within: limit ?? reportPatience)
    }

    /// A channel's first opening takes 3 to 6 seconds, and only its answer says what to close. A server that is away gives
    /// none.
    var reportPatience: Duration {
        held.allSatisfy { failingIDs.contains($0.serverID) } ? .seconds(2) : channelPatience
    }
    /// Real time, which a whole test suite running at once can use up: tests give more.
    @ObservationIgnored var channelPatience: Duration = .seconds(10)

    /// A kinofin:// link: its title's page, or the title playing from where it was left.
    func follow(_ link: KinofinLink, trusted: Bool = false) async {
        await ready()
        guard let merged = await title(link) else {
            var why = session.elsewhere(link.serverID)
            if why == nil { why = await homeModel.whyItCantPlay(on: [link.serverID]) }
            return cards.show(
                CornerCard(
                    symbol: "exclamationmark.triangle.fill", symbolColor: Palette.red, title: "Can’t Open This Link",
                    detail: why ?? "Its title isn’t on a server you’re signed in to, or Kinofin can’t reach the server."))
        }
        switch link.allowed(trusted: trusted).action {
        case .play: await play(merged)
        case .open:
            // Asked twice (a shortcut run again), the page is already up.
            if let top = path.last?.titleItem, let page = Self.page(for: merged), top.sharesCopy(with: page) { return }
            open(merged)
        }
    }

    /// What a link names. The lists in memory hold most titles, and one of theirs opens as its tile does: at once, its
    /// copies on the other servers along. Asked for first, its page came an answer later (0.41 s at 400 ms, measured), and
    /// with its server asleep not at all, though another had the film.
    func title(_ link: KinofinLink) async -> MergedItem? {
        let lists = [GridKind.movies, .shows].map { grid($0).all } + (homeModel.snapshot?.shelves ?? [])
        if let held = link.title(in: lists) { return held }
        return await title(link.itemID, on: link.serverID).map { MergedItem(serverID: link.serverID, item: $0) }
    }

    /// The player gave up: a card says why, and its Try Again plays the title on from where it stopped. What closing the
    /// player lets go of (the queue, the timer, the quality) is kept for that.
    func playerFailed(_ player: PlayerModel, _ error: String) {
        let copies = playing.map { [$0.copy] + $0.copies } ?? []
        let (queue, quality, timer) = (queue, quality, sleepTimer)
        let (place, audio, subtitle) = (player.place, player.audioIndex, player.subtitleIndex ?? -1)
        cards.show(
            CornerCard(
                symbol: "exclamationmark.triangle.fill", symbolColor: Palette.red,
                title: player.title.isEmpty ? "Can’t Play" : "Can’t Play \(player.title)", detail: error,
                action: playing.map { request in
                    .init(label: "Try Again") { [weak self] in
                        guard let self else { return }
                        (self.queue, self.quality, sleepTimer) = (queue, quality, timer?.ranOut == true ? nil : timer)
                        play(request.item, copy: request.copy, from: place, copies: request.copies,
                            items: request.items, onlyFile: request.onlyFile)
                        playing?.audio = audio
                        playing?.subtitle = subtitle
                    }
                },
                sharesDiagnostics: failures.failed(Set(copies.map { "\($0.serverID)/\($0.itemID)" }))))
    }

    /// What couldn't play, until something does: whether its card has Share Diagnostics too.
    @ObservationIgnored var failures = RepeatedFailure()

    private func cannotPlay(_ item: MergedItem) async {
        let ticket = playTicket
        // A server away or signed out of has a copy: nothing else said so where someone pressed Play.
        var why = await homeModel.whyItCantPlay(on: item.copies.map(\.serverID))
        if let gone = item.copies.first?.serverID, client(for: gone) == nil {
            why = session.elsewhere(gone) ?? "It’s from a server you’re not signed in to. Sign in there to play it."
        }
        // Its servers were asked meanwhile, for seconds perhaps: a newer Play needs no card about this one.
        guard ticket == playTicket else { return }
        // Nothing is wrong with a collection that is only empty.
        let isEmpty = why == nil && item.representative.type == .boxSet
        // No player wrote it, and the note there is about the title before, as on the iPhone. One still playing, in
        // Picture in Picture, keeps its.
        if playing == nil, !isEmpty {
            DiagnosticsReport.note(LastPlayback(failure: PlaybackFailure.noCopy), in: remembers?.defaults ?? unsaved)
        }
        // What was playing goes on, or closes for the stream that failed meanwhile. Not before: closing it calls this off.
        activePlayer?.session.findsNext = false
        cards.show(
            CornerCard(
                symbol: "exclamationmark.triangle.fill", symbolColor: Palette.red, title: "Can’t Play \(item.title)",
                detail: why
                    ?? (isEmpty ? "There’s nothing in it to play." : "No copy of it can be played on this Mac.")))
    }

    /// Another copy plays on from where this one was, with its tracks: no default knows a commentary, and one picked just
    /// now, which made this copy lose its HDR, isn't remembered before it plays.
    func fallBack(to other: PlayerModel.Fallback, from request: PlayRequest) {
        cards.show(CornerCard(symbol: "server.rack", title: "Playing from \(other.copy.serverName)", detail: other.reason))
        play(request.item, copy: other.copy, from: other.start, copies: request.copies, items: request.items)
        playing?.tried = request.tried.union([request.copy.id])
        playing?.audio = other.tracks.audio
        playing?.subtitle = other.tracks.subtitle
    }

    /// After the player closes: the servers have a new resume point, and Home and the open page show it.
    /// `reported` returns once the player's last report has landed. Asked sooner, a server answered with where things
    /// stood before, and an episode just finished stayed in Continue Watching (2026-12-02).
    func afterPlayback(reported: (@MainActor () async -> Void)? = nil) async {
        if let reported { _ = await Task { await reported() }.value(within: Self.reportWait) }
        // Where it stopped is only on the servers now.
        for grid in models.grids.values { grid.invalidate(forget: false) }
        async let pages: Void = refreshPages()
        async let home: Void = refreshHome()
        async let grid: Void = loadShownGrid()
        async let playlists: Void = models.playlists.loadPages(servers: detailServers)
        async let found: Void = path.contains(.search) ? search.retry() : ()
        _ = await (pages, home, grid, playlists, found)
    }

    /// Episodes in a row that Up Next's countdown started with nobody touching anything (the player's Still
    /// watching?). Closing the player starts the count again.
    @ObservationIgnored var unattended = 0
    /// The player's sleep timer, kept for the next title Up Next plays; closing the player ends it.
    @ObservationIgnored var sleepTimer: SleepTimer?
    /// The player's Quality pick, kept the same way; nil follows Settings.
    @ObservationIgnored var quality: Quality?
    /// The titles still to play after the one playing, in their order (Shuffle's, a playlist's); nil when there's no
    /// queue. Up Next plays from it, and closing the player ends it.
    @ObservationIgnored var queue: [MergedItem]?
    /// Shuffle plays each from its beginning; a playlist resumes where each was left.
    @ObservationIgnored var queueFromStart = false
    /// The server whose own library it was started in: what follows it plays from there too.
    @ObservationIgnored private(set) var playsFrom: String?

    /// A collection's titles, whatever its grid's filter: its page's. That waits ten seconds for a server that is off.
    /// So one that several hold is looked for as on the iPhone, unless its page has just come: Play goes on without it.
    private func collectionTitles(_ collection: MergedItem) async -> [MergedItem] {
        await ready(for: collection)
        let members = grid(.collection(collection))
        let there = Set(collection.copies.map(\.serverID)).subtracting(failingIDs)
        if there.count > 1, !members.isFresh(servers: detailServers, failing: failingIDs),
            let found = await PageBuilder.titles(
                in: collection, servers: detailServers, down: failingIDs,
                shown: { self.shown(self.visibility.items($0)) })
        {
            return found
        }
        await load(members)
        return everything(in: members)
    }

    /// Shuffle: a show's episodes (with `season`, that season's; without, every season but the specials) or a
    /// collection's films, in a random order, each once, from its beginning. `playFrom`: as `play` is told.
    func shuffle(_ merged: MergedItem, playFrom: String? = nil) async {
        if merged.representative.type == .playlist { return await playPlaylist(heldKey(merged.copies[0]), shuffled: true) }
        let titles: [MergedItem]
        var here = false
        if merged.representative.type == .boxSet {
            // ponytail: a show in a collection is left out; shuffling its episodes in too waits until it's wanted.
            titles = await collectionTitles(merged).filter { [ItemKind.movie, .episode].contains($0.representative.type) }
        } else {
            // Every season but the specials; a season alone isn't offered (owner, 2026-12-05).
            let found = await episodesToPlay(merged)
            (titles, here) = (PageRules.regularEpisodes(found.episodes), found.here)
        }
        var order = titles.shuffled()
        guard !order.isEmpty else { return await cannotPlay(merged) }
        let first = order.removeFirst()
        await play(first, fromStart: true, queue: order, playFrom: playFrom, here: here)
    }

    /// What the player asks for next: Up Next's title, or an episode picked in it. One of the queue's leaves the queue
    /// only as it plays (`play`): picked twice while it was looked for, or not found, it took the rest with it.
    func playNext(_ episode: BaseItem, after request: PlayRequest, fromStart: Bool, unattended: Int) {
        // Not once another has taken over: asked for again then, the title now playing had left the queue already.
        guard playing?.id == request.id else { return }
        self.unattended = unattended
        var rest = queue ?? []
        let at = rest.firstIndex { $0.copies.contains { $0.item.id == episode.id } }
        let queued = at.map { rest.remove(at: $0) }
        // At once: the file's end can be the very next thing, and must find this one looked for.
        Task.immediate { [rest] in
            await play(
                queued ?? MergedItem(serverID: request.copy.serverID, item: episode),
                fromStart: fromStart || queued != nil && queueFromStart, queue: queued == nil ? nil : rest,
                continuing: true, preferDownload: request.onlyFile, playFrom: playsFrom)
        }
    }

    /// Where each library's sort is kept between launches; nil keeps nothing (tests).
    @ObservationIgnored var remembers: Preferences? {
        didSet {
            browse = TouchBrowsePreferences(defaults: remembers?.defaults ?? unsaved, sync: settingsSync, cache: cache)
            browse.select(currentPerson)
        }
    }

    @ObservationIgnored var settingsSync: SettingsSync?
    /// Home's rows, the hidden libraries and the sidebar's rows as whoever is using Kinofin has them: the iPhone's own.
    private(set) var browse: TouchBrowsePreferences
    /// What every list here leaves out. Continue Watching keeps what was started, as on the iPhone.
    var visibility: LibraryVisibility { browse.visibility }
    /// The Libraries page, by the iPhone's rule.
    var libraries: ServerLibraries { homeModel.serverLibraries(visibility: visibility) }

    /// Home's rows and what is in them, by the iPhone's rule.
    var homeContents: HomeContents {
        let added = models.added
        return HomeContents(snapshot: home, watchlist: traktShelf ?? (trakt.signedIn ? nil : []), servers: detailServers,
            down: homeModel.failingIDs.subtracting(health.pending), preferences: browse.values, visibility: visibility,
            pinned: added.titles.mapValues { shown($0) }, traktLists: trakt.signedIn ? added.lists.mapValues { shown($0) } : [:])
    }

    /// What the rows added to Home are asked for.
    var addedRowsLoad: HomePinLoad { HomePinLoad(person: currentPerson, preferences: browse, home: homeModel) }

    func loadAddedRows(_ load: HomePinLoad) async {
        let added = models.added
        guard added.titlesFor != load else { return }
        let found = await load.titles(servers: detailServers) { added.titles = load.early($0, over: added.titles) }
        guard !Task.isCancelled else { return }
        // One whose server failed is asked for again as Home comes back.
        (added.titles, added.titlesFor) = (found.rows, found.isWhole ? load : nil)
    }

    /// The same for the Trakt lists among them, asked for again whenever the Watchlist has been: Refresh, or back on Home
    /// after five minutes. A film swapped for another leaves the list's name and count as they were.
    var addedListsLoad: [AnyHashable] {
        [AnyHashable(trakt.lists(in: browse.values.home)), AnyHashable(trakt.signInSession), AnyHashable(GridRules.accountIDs(detailServers)),
            AnyHashable(failingIDs), AnyHashable(trakt.refreshedAt),
        ]
    }

    func loadAddedLists(_ load: [AnyHashable]) async {
        let added = models.added
        guard added.listsFor != load else { return }
        var (whole, all) = (true, [WatchlistEntry]())
        for list in trakt.lists(in: browse.values.home) {
            await trakt.loadList(list.id, force: true)
            // Shown as last heard, and asked for again as Home comes back.
            if trakt.failedLists.contains(list.id) { whole = false }
            guard let titles = trakt.listItems[list.id], let entries = await traktEntries(titles) else { whole = false; continue }
            guard !Task.isCancelled else { return }
            added.lists[list.id] = entries
            all += entries
        }
        await seerr.learn(all)
        if whole, !Task.isCancelled { added.listsFor = load }
    }

    /// See All on a row added to Home: the page that shows the rest of it.
    func showAll(of pin: HomePin) {
        func item(_ id: LibraryID, _ type: ItemKind) -> MergedItem {
            MergedItem(serverID: id.server, item: BaseItem(id: id.item, name: pin.title, serverID: id.server, type: type))
        }
        switch pin.id {
        case .genre(let name): show(.genre(name))
        case .traktList(let id): if let list = trakt.lists?.first(where: { $0.id == id }) { path.append(.traktList(list)) }
        case .library(let id): show(homeModel.grid(library: id, title: pin.title))
        case .collection(let id):
            // The one Collections holds, with every server's copy; the row keeps only an ID and a name.
            let held = grid(.collections).all.first { $0.copies.contains { $0.serverID == id.server && $0.item.id == id.item } }
            show(.collection(held ?? item(id, .boxSet)))
        }
    }

    /// The sidebar's rows as they are on screen, which the Go menu and the command bar follow.
    var sidebarRows: [SidebarItem] {
        [.home, .explore] + sidebarRows(in: .catalog) + sidebarRows(in: .personal) + [.downloads]
    }

    func sidebarRows(in group: LibraryLink.Group) -> [SidebarItem] {
        libraryKinds(in: group).compactMap(SidebarItem.init)
    }

    private func libraryKinds(in group: LibraryLink.Group) -> [LibraryLink.Kind] {
        group.rows(hasSeerr: false, hasTrakt: trakt.signedIn, hasLibraries: libraries.isOffered,
            hasLiveTV: !homeModel.liveTVServers.isEmpty,
            order: browse.sidebarOrder, hidden: browse.hiddenSidebarRows)
    }

    func moveSidebarRows(in group: LibraryLink.Group, from: IndexSet, to: Int) {
        browse.setSidebarOrder(LibraryLink.moving(libraryKinds(in: group), in: group, from: from, to: to, saved: browse.sidebarOrder))
    }

    /// The grid a sidebar row shows. Movies' and TV Shows' hold their folders while Show Folders is on
    /// (`LibraryGridModel.showsFolders`).
    func gridKind(for row: SidebarItem) -> GridKind? {
        switch row {
        case .movies: .movies
        case .shows: .shows
        case .collections: .collections
        case .favorites: .favorites
        default: nil
        }
    }

    /// Back in the app: Home, and the page or grid on screen, asked again if they have gone stale meanwhile. The page
    /// asked as the Mac woke behind another app got no answer: the network wasn't up yet.
    func becameActive() async {
        async let page: Void = loadShownPage()
        // Beside Home, as on iPhone and iPad: an open Favorites waited for all of Home and for the playlists. Not with
        // a mark still to be sent: Home does that first, and the list would come without it.
        async let grid: Void = waiting.isEmpty ? loadShownGrid() : ()
        await refreshHome(unlessFresh: true)
        await grid
        // Lost as the network woke, its question is asked again. A list that came is fresh, and nothing is asked.
        await loadShownGrid()
        await page
    }
    /// Awake again. Asleep, this Mac wasn't told what was watched elsewhere, or added: Play on a show's open page would
    /// start the episode already seen on the TV.
    func woke() async {
        seerr.askTitlesAgain()
        await titlesChanged()
        await loadShownGrid()
    }
    /// For an open page, as `homeModel.failingIDs` changes (`HomeModel.isBack`). `server`: the one a playlist lives on.
    func isBack(after old: Set<String>, on server: String? = nil) -> Bool {
        homeModel.isBack(after: old, among: detailServers.filter { server == nil || $0.id == server })
    }
    private func loadShownGrid() async {
        let shown: GridKind? = if case .grid(let kind)? = path.last { kind } else if path.isEmpty { gridKind(for: sidebar) } else { nil }
        if let shown { await loadPage(grid(shown)) }
    }

    /// The grid View › Show Folders is about: a library's whose page is open, or under the page that is, else the
    /// sidebar's.
    private var gridWithFolders: LibraryGridModel? {
        let library = path.last { if case .grid(.library) = $0 { true } else { false } }
        if case .grid(let kind)? = library { return grid(kind) }
        return gridKind(for: sidebar).map(grid)
    }

    /// View › Show Folders answers on Movies, TV Shows and a library's page: the grids that have the choice.
    var canShowFolders: Bool { gridWithFolders?.showsFolders != nil }
    var showsFolders: Bool { gridWithFolders?.showsFolders ?? false }

    /// Movies, TV Shows or a library, whichever is up, by folders or by title; kept between launches.
    func toggleFolders() {
        guard let grid = gridWithFolders, let shown = grid.showsFolders else { return }
        grid.showsFolders = !shown
        // A folder's page belongs to the folder view.
        path = Array(path.prefix((path.lastIndex(of: .grid(grid.kind)) ?? -1) + 1))
    }

    /// How long Home waits for that report: a server that went away never answers it.
    nonisolated static let reportWait: Duration = .seconds(3)

    /// The server as the person in use on it.
    func client(for serverID: String) -> JellyfinClient? {
        session.servers.first { $0.id == serverID }?.client
    }

    /// Asks every server at once; one that fails leaves the others' shelves whole: `HomeModel.refresh`, the iPhone's
    /// own, which one refresh in flight answers every caller with.
    /// `unlessFresh`: Home's page showing again. Asked within `HomeSnapshotBuilder.freshFor` with every server
    /// answering, it shows what it has: Home, Movies and back cost five requests each time. A change made here always
    /// asks. `only`: a server that is back, asked alone. `about`: a mark, which asks for no more than what it changed.
    func refreshHome(
        unlessFresh: Bool = false, only recovered: String? = nil,
        about changes: [String: HomeSnapshotBuilder.Changed] = [:]
    ) async {
        // Read here when nothing has yet: a library asked for Home before anything else.
        await session.load()
        await followSession()
        Task { await loadFaces() }
        let refreshed = await homeModel.refresh(unlessFresh: unlessFresh, only: recovered, about: changes)
        // At launch the servers that hadn't said who they are were left out: Home asks again with them.
        if !session.pending.isEmpty { await session.start() }
        if followed != session.serversRevision { return await refreshHome() }
        guard refreshed else {
            // No server has said who it is, so none was asked. The playlists' page, open as the person changed, says so
            // rather than wait for good.
            if !playlistsLoaded, detailServers.allSatisfy({ failingIDs.contains($0.id) }) { await loadPlaylists() }
            return
        }
        // The Mac's own, after the refresh this call started. Not the caller's task, as the refresh isn't: Home's
        // view torn down at launch would cancel the playlists' requests.
        await Task {
            await loadPlaylists()
            await learnDownloads()
            let clients = Dictionary(detailServers.filter { !failingIDs.contains($0.id) }.map { ($0.id, $0.client) },
                uniquingKeysWith: { first, _ in first })
            Task { await downloads.learnRefusals(clients) }
            // Keep rules look again with each refresh: at launch, on a network change, after playing.
            if !rules.isEmpty { Task { await evaluateRules() } }
            Task { await retryDetails() }
        }.value
    }

    /// Counts Refresh, for the pages that hold something of their own (`TraktListPage`, `LibraryGridView`), once the
    /// servers have been asked.
    private(set) var refreshes = 0
    /// Downloads are this Mac's: there is nobody to ask.
    var canRefreshPage: Bool { !path.isEmpty || sidebar != .downloads }

    /// View › Refresh: what a pull does on iPhone and iPad. The servers that are away say first whether they are back,
    /// or the page would still leave them out.
    func refreshPage() async {
        let away = !failingIDs.isEmpty
        if away {
            await health.check()
            await refreshHome()
        }
        refreshes += 1
        seerr.askTitlesAgain()
        switch path.last {
        case .item(let item)?, .partialShow(let item, _)?: await detail(item).reload()
        case .grid(let kind)?: await loadPage(grid(kind), force: true)
        case .request(let title)?: await seerr.page(title).load()
        case .requests?: await seerr.loadRequests()
        case .playlist(let key)?: await playlist(key)?.load(servers: detailServers)
        case .search?: await search.retry()
        case .traktList?: break
        case nil:
            switch sidebar {
            case .home:
                async let watchlist: Void = trakt.refresh()
                if !away { await refreshHome() }
                await watchlist
                await seerr.learn(matchedTraktShelf ?? [])
            case .libraries: if !away { await refreshHome() }
            case .movies, .shows, .collections, .favorites:
                if let kind = gridKind(for: sidebar) { await loadPage(grid(kind), force: true) }
            case .explore where explore.mode == .discover: await discover.retry()
            case .explore, .genres: await loadExplore(force: true)
            case .watchlist:
                await trakt.refresh()
                await seerr.learn(matchedTraktShelf ?? [])
            case .playlists: await loadPlaylists()
            case .liveTV: await loadLiveTV(force: true)
            case .playlist(let key): await playlist(key)?.load(servers: detailServers)
            case .downloads: break
            }
        }
    }

    func removeFromContinueWatching(_ item: MergedItem) async {
        if let copy = TouchItemMenu.resumeCopy(for: item) {
            // Else Home had it back the next time it opened with no connection.
            saveChange(server: copy.serverID, itemID: copy.item.id, .played(false), includesEpisodes: false, at: now())
        }
        await homeModel.removeFromContinueWatching(item)
        outdateLists(item.representative.type)
    }
}


/// Kept in memory only: what a library made without `remembers` gives its grids, which always keep their choices
/// somewhere.
private final class UnsavedDefaults: UserDefaults {
    private var held: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { held[key] }
    override func set(_ value: Any?, forKey key: String) { held[key] = value }
    override func removeObject(forKey key: String) { held[key] = nil }
}

/// Server ID → address, readable from any thread.
final class ServerDirectory: Sendable {
    private let urls = Mutex<[String: URL]>([:])

    func url(for serverID: String) -> URL? { urls.withLock { $0[serverID] } }
    func set(_ map: [String: URL]) { urls.withLock { $0 = map } }
}

/// The fixed sidebar destinations, plus a shortcut to a specific playlist.
enum SidebarItem: Hashable, CaseIterable {
    case home, explore, movies, shows, collections, genres, libraries, watchlist, favorites, playlists, downloads
    case liveTV
    case playlist(String)

    static let allCases: [SidebarItem] = [
        .home, .explore, .movies, .shows, .liveTV, .collections, .genres, .libraries, .watchlist, .favorites,
        .playlists, .downloads,
    ]

    init?(_ kind: LibraryLink.Kind) {
        guard let item = Self.allCases.first(where: { $0.key == kind.rawValue }) else { return nil }
        self = item
    }

    private var libraryLink: LibraryLink? { LibraryLink.Kind(rawValue: key).map(LibraryLink.init) }

    var title: String {
        switch self {
        case .home: "Home"
        case .explore: "Explore"
        case .playlist: "Playlist"
        default: libraryLink?.title ?? ""
        }
    }

    var symbol: String {
        switch self {
        case .home: "house"
        case .explore: "safari"
        case .playlist: "list.and.film"
        default: libraryLink?.symbol ?? ""
        }
    }

    /// What the saved order knows a row by.
    var key: String {
        switch self {
        case .home: "home"
        case .explore: "explore"
        case .movies: "movies"
        case .shows: "shows"
        case .liveTV: "liveTV"
        case .collections: "collections"
        case .genres: "genres"
        case .libraries: "libraries"
        case .watchlist: "watchlist"
        case .favorites: "favorites"
        case .playlists: "playlists"
        case .downloads: "downloads"
        case .playlist(let key): "playlist:\(key)"
        }
    }
}

/// Holds the Mac's sleep until `finish` has ended; the system waits 30 seconds at most. The workspace's own notice holds
/// it only until its observers return, and a Close needs the server's answers.
@MainActor final class SleepHold {
    private let finish: @MainActor () async -> Void
    private var connection: io_connect_t = 0
    private var port: IONotificationPortRef?
    private var notifier: io_object_t = 0

    init(finish: @escaping @MainActor () async -> Void) {
        self.finish = finish
        connection = IORegisterForSystemPower(
            Unmanaged.passUnretained(self).toOpaque(), &port,
            { context, _, message, change in
                guard let context else { return }
                let hold = Unmanaged<SleepHold>.fromOpaque(context).takeUnretainedValue()
                let change = Int(bitPattern: change)
                MainActor.assumeIsolated { hold.hear(message, change) }
            }, &notifier)
        if let port { IONotificationPortSetDispatchQueue(port, .main) }
    }

    isolated deinit {
        IODeregisterForSystemPower(&notifier)
        IOServiceClose(connection)
        if let port { IONotificationPortDestroy(port) }
    }

    /// Each of the two waits for its answer. Their names are C macros that Swift doesn't have.
    private func hear(_ message: UInt32, _ change: Int) {
        switch message {
        // kIOMessageCanSystemSleep: left alone for a while. It may.
        case 0xE000_0270: IOAllowPowerChange(connection, change)
        // kIOMessageSystemWillSleep.
        case 0xE000_0280:
            Task {
                await finish()
                IOAllowPowerChange(connection, change)
            }
        default: break
        }
    }
}
