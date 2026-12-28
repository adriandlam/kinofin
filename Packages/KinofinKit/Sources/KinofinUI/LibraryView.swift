import KinofinKit
import KinofinModels
import SwiftUI

/// The window once someone is signed in: the glass sidebar and the page it picks, corner cards at the bottom right.
struct LibraryView: View {
    let app: AppModel
    let library: LibraryModel
    @State private var playlistName = ""
    @State private var newPlaylistName = ""
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        @Bindable var library = library
        @Bindable var search = library.search
        // Three statements: as one chain it took the compiler 12 s in every build of this file, not half a second.
        let window = NavigationSplitView {
            SidebarView(app: app)
                .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
        } detail: {
            // SwiftUI pops the stack the moment the sidebar's selection changes, which rebuilt the old row's page in
            // the click. With a row just chosen the pop is left to its page, a turn later; with results just up or
            // gone, there is nothing to pop.
            NavigationStack(path: Binding(get: { library.path }, set: { if library.chosen == nil, !library.searchSwapped { library.path = $0 } })) {
                page.toolbar { ToolbarSpacer(.flexible) }.navigationDestination(for: LibraryModel.Route.self) { route in
                    Group {
                        switch route {
                        case .grid(let kind): GridPage(model: library.grid(kind))
                        case .item(let item) where item.representative.type == .series: ShowView(model: library.detail(item))
                        case .partialShow(let item, let title): ShowView(model: library.detail(item, partialShow: title))
                        case .item(let item): MovieView(model: library.detail(item))
                        case .request(let title): RequestPage(model: library.seerr.page(title)).id(library.seerr.accountID)
                        case .requests: RequestsView(model: library.seerr)
                        case .traktList(let list): TraktListPage(list: list)
                        case .playlist(let key): if let model = library.playlist(key) { PlaylistView(model: model) }
                        // Over whatever page the field was typed on; a result opened from them pushes over them,
                        // so Back returns to the results, and Back again to that page.
                        case .search: SearchView(model: library.librarySearch)
                        }
                    }
                    // Search to the trailing edge, on every page: with no window title to fill the bar, macOS lays
                    // a page's items out from the leading one, and the field sat beside Back.
                    .toolbar { ToolbarSpacer(.flexible) }
                }
            }
            .sheet(item: $library.requestSeasons) { SeasonsSheet(selection: $0) }
            .sheet(item: $library.inspected) { InfoSheet(item: $0) }
        }
        // On the split view, so the field is the window's: on the stack it was in no toolbar at all.
        .modifier(SearchField(model: search))
        // The library sleeps under the player: its keys, menus and Return don't reach it.
        .disabled(library.playing != nil && !library.playerMinimized)
        .overlay {
            if let request = library.playing, let server = library.detailServers.first(where: { $0.id == request.copy.serverID }) {
                let file = library.playingFile
                let away = !library.homeModel.online || library.failingIDs.contains(request.copy.serverID)
                PlayerView(
                    model: PlayerModel(
                        copy: file?.asSaved(request.copy) ?? request.copy, client: server.client, start: request.start, title: request.item.name,
                        item: request.item, alternatives: request.copies.filter { $0 != request.copy }, saved: file,
                        tried: request.tried, unattended: library.unattended,
                        sleepTimer: library.sleepTimer, quality: library.quality, queue: library.queue?.map(\.representative),
                        tracks: (request.audio, request.subtitle),
                        scrobble: library.trakt.scrobbler(for: request.item, serverID: request.copy.serverID, userID: server.client.userID,
                            offline: file != nil && away),
                        reported: { [servers = library.detailServers] in
                            await library.reportWaits(
                                $0, item: request.item, copy: request.copy, copies: request.copies, servers: servers)
                        },
                        ended: { [servers = library.detailServers] in
                            library.playbackEnded([request.copy] + request.copies, finished: $0, servers: servers)
                        },
                        closed: { library.noteStop(request.copy, at: $0, runtime: $1, credits: $2) })
                ) {
                    library.closePlayer()
                } playNext: { episode, fromStart, unattended in
                    library.playNext(episode, after: request, fromStart: fromStart, unattended: unattended)
                } fallBack: {
                    library.fallBack(to: $0, from: request)
                }
                .id(request.id)
                .opacity(library.playerMinimized ? 0 : 1)
                .allowsHitTesting(!library.playerMinimized)
                .transition(.opacity)
            }
        }
        .animation(Motion.easeOut(0.25), value: library.playing?.id)
        // The bar's items, not .windowToolbar: that hides the whole title bar, close, minimise and zoom with it, and the
        // player fades those with its controls.
        .toolbar(library.playing == nil || library.playerMinimized ? .automatic : .hidden, for: .automatic)
        // The pages run under the toolbar: no title, no bar, no divider (canvas).
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .overlay {
            CornerCardsView(cards: library.cards, diagnostics: { await app.diagnosticsText() })
                .allowsHitTesting(!library.cards.cards.isEmpty)
        }
        // Over everything, the player too.
        .overlay {
            ZStack {
                if let bar = library.commandBar {
                    CommandBar(model: bar) { library.commandBar = nil }
                        .transition(.opacity)
                }
            }
            .animation(Motion.easeOut(0.2), value: library.commandBar == nil)
        }
        let watched = window.overlay(alignment: .bottomLeading) {
            if app.options.runsScrollTest, let count = app.options.syntheticCount {
                ScrollTestRunner(library: library, expected: count)
            }
        }
        .environment(library)
        .modifier(WindowPictures(library: library))
        .environment(\.signInAgain) { account in
            // Its headers and its certificate are in Settings › Servers, as behind the sidebar's row.
            if library.health.trouble[account.serverID] != nil {
                app.settingsPane = .servers
                return openSettings()
            }
            Task { await app.signInAgain(to: account) }
        }
        .task { await library.trakt.start() }
        .task(id: library.session.serversRevision) { await library.trakt.refreshPluginChecks(force: false) }
        .task(id: [AnyHashable(library.trakt.watchlist), AnyHashable(library.trakt.signInSession),
            AnyHashable(library.trakt.confirmedWatchlist), AnyHashable(GridRules.accountIDs(library.detailServers)),
            AnyHashable(library.failingIDs)]) {
            await library.matchTraktShelf()
        }
        .onChange(of: library.seerr.baseURL) { old, _ in
            if old != nil { Task { await library.seerrReplaced() } }
        }
        .onChange(of: library.sidebarRows) { _, rows in
            if case .playlist = library.sidebar {
                if !rows.contains(.playlists) { library.go(to: .home) }
            } else if !rows.contains(library.sidebar) {
                library.go(to: .home)
            }
        }
        // A server that isn't answering is asked again every 30 s while the app is in front, and every server when
        // it comes to the front, the Mac wakes or the network changes (addresses are raced again then).
        .task {
            library.health.setForeground(NSApplication.shared.isActive)
            await library.health.check()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            library.health.setForeground(false)
        }
        .task(id: library.session.serversRevision) { await library.sessionChanged() }
        .task(id: [AnyHashable(library.session.serversRevision), AnyHashable(library.browse.values.hiddenLibraries),
            AnyHashable(library.homeModel.failingIDs), AnyHashable(library.homeModel.revision)]) {
            await library.browse.loadVisibility(servers: library.detailServers, skipping: library.homeModel.failingIDs)
        }
        .task {
            var watch = NetworkWatch()
            for await state in networkStates() {
                library.homeModel.online = state.up
                library.downloads.isMeteredUnderVPN = state.isMeteredUnderVPN
                let step = watch.step(state)
                if step != .nothing {
                    library.session.askAgain()
                    library.seerr.askAgain()
                    library.downloads.retryWaiting()
                    await library.health.check()
                    await library.refreshHome()
                } else if !state.up {
                    // Nothing else asks until something fails: the pages went on as if the servers were there.
                    await library.health.check()
                }
            }
        }
        // The lid closed mid-film: woken, the Mac would play on aloud, in whatever room it is by then.
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)) { _ in
            library.activePlayer?.setPlaying(false)
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            library.downloads.retryWaiting()
            Task {
                await library.health.check()
                await library.woke()
            }
        }
        .onChange(of: library.downloads.gone.count) { library.showGoneDownloads() }
        // Download from a tile whose title is on more than one server: which copy is the person's to say.
        watched.confirmationDialog(
            "Download Which Copy?",
            isPresented: Binding(get: { library.choosingDownload != nil }, set: { if !$0 { library.choosingDownload = nil } }),
            presenting: library.choosingDownload
        ) { choice in
            ForEach(choice.copies) { copy in
                Button("\(copy.quality), \(DownloadText.copyLine(copy, linkSpeed: Preferences.shared.streamRate(for: copy.serverID)))") {
                    library.startDownload(choice.item, copy: copy)
                }
            }
        } message: { choice in
            Text(DownloadRules.name(choice.item.representative))
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            library.health.setForeground(true)
            // Room may have been made in Finder for a download that waits for it.
            library.downloads.retryWaiting()
            Task { await library.health.check() }
            Task { await library.becameActive() }
        }
        .modifier(TitleMenuQuestion(library: library))
        .alert(
            "New Playlist", isPresented: Binding(get: { library.newPlaylistFor != nil }, set: { if !$0 { library.newPlaylistFor = nil } })
        ) {
            TextField("Name", text: $playlistName)
            Button("Create") {
                library.confirmNewPlaylist(named: playlistName)
                playlistName = ""
            }
            .disabled(PlaylistRules.newName(playlistName) == nil)
            Button("Cancel", role: .cancel) { playlistName = "" }
        } message: {
            if let item = library.newPlaylistFor { Text("\(item.title) will be its first item.") }
        }
        .alert(
            "Rename Playlist", isPresented: Binding(get: { library.renamingPlaylist != nil }, set: { if !$0 { library.renamingPlaylist = nil } }),
            presenting: library.renamingPlaylist
        ) { playlist in
            TextField("Name", text: $newPlaylistName)
            Button("Rename") { [newPlaylistName] in Task { await library.renamePlaylist(playlist, to: newPlaylistName) } }
                .disabled(newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: library.renamingPlaylist) { _, playlist in if let playlist { newPlaylistName = playlist.item.name } }
        .sheet(item: Binding(get: { app.sheetInSettings ? nil : app.sheet.map(SheetBox.init) }, set: { if $0 == nil { app.sheet = nil } })) { box in
            FirstRunView(model: box.model, accounts: app.accounts) { app.sheet = nil }
                .environment(\.images, library.images)
        }
    }

    @ViewBuilder private var page: some View {
        switch library.sidebar {
        case .home: HomeView()
        case .movies, .shows, .collections, .favorites:
            if let kind = library.gridKind(for: library.sidebar) { GridPage(model: library.grid(kind)) }
        // Its model is made anew when the person changes or a server goes: the page that stayed asked for nothing.
        case .explore: ExploreView(model: library.explore).id(ObjectIdentifier(library.explore))
        case .genres: GenresView(model: library.explore)
        case .libraries: LibrariesView()
        case .watchlist: WatchlistView()
        case .playlists: PlaylistsView()
        case .playlist(let key):
            if let model = library.playlist(key) {
                PlaylistView(model: model)
            } else {
                // Scrolls as the pages do, or the toolbar draws its own band over it.
                ScrollView { ProgressView().centeredInPage(taken: 0) }.background(Palette.window)
            }
        case .downloads: DownloadsView()
        }
    }
}

/// A grid, drawn again for what it reads itself and not each time the window is: with `@AppStorage` in it, SwiftUI takes
/// every copy of the view for a new one, and worked through the whole library at each step of a download.
struct GridPage: View {
    let model: LibraryGridModel
    var body: some View { LibraryGridView(model: model) }
}

/// Where the window's pictures come from, and the servers that are away, which are asked for none. Apart from the body,
/// which the compiler can take no more of, and which every step of a download would run again for the last of these.
private struct WindowPictures: ViewModifier {
    let library: LibraryModel

    func body(content: Content) -> some View {
        content
            .environment(\.images, library.images)
            .environment(\.downServers, library.unreachableIDs)
            .environment(\.downloadedIDs, library.downloadedIDs)
            .onChange(of: library.homeModel.awayAddresses, initial: true) { _, away in library.images.setAway(away) }
    }
}

/// The question a title's menu asks first. A context menu closes before the alert opens, so the window presents it.
private struct TitleMenuQuestion: ViewModifier {
    let library: LibraryModel

    func body(content: Content) -> some View {
        content.alert(
            library.titleMenuQuestion?.words.title ?? "",
            isPresented: Binding(get: { library.titleMenuQuestion != nil }, set: { if !$0 { library.titleMenuQuestion = nil } }),
            presenting: library.titleMenuQuestion
        ) { question in
            Button(question.words.button, role: .destructive, action: question.run)
            Button("Cancel", role: .cancel) {}
        } message: { question in
            if !question.words.message.isEmpty { Text(question.words.message) }
        }
    }
}

/// `sheet(item:)` wants an identity; the model is one.
struct SheetBox: Identifiable {
    let model: FirstRunModel
    var id: ObjectIdentifier { ObjectIdentifier(model) }
}

/// The frame counter in the corner and the run itself; prints the report and quits with its verdict.
private struct ScrollTestRunner: View {
    let library: LibraryModel
    let expected: Int
    @State private var meter = FrameMeter()

    var body: some View {
        FrameCounterView(meter: meter).frame(width: 190, height: 24).padding(12)
            .task {
                let run = await ScrollTest.run(library: library, expected: expected, meter: meter)
                print(ScrollTest.report(run))
                exit(ScrollTest.passes(run) ? 0 : 1)
            }
    }
}
