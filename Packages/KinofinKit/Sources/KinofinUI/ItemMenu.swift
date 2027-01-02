import AppKit
import KinofinKit
import KinofinModels
import SwiftUI
import UniformTypeIdentifiers

// `ItemMenuEntry` and the rule of which entries a title has live in KinofinModels (`ItemMenuRule`), shared with iOS.

/// A title's menu (boards `Movies`, `Movie`): the same on a tile's right-click and behind a page's ⋯, in groups, each
/// entry only when it applies.
enum ItemMenu {
    /// The entry's name on a menu's button: with "…" when choosing it asks first.
    static func menuTitle(_ entry: ItemMenuEntry) -> String { ItemMenuRule.title(entry) + (entry.asksFirst ? "…" : "") }

    @MainActor static func choose(_ entry: ItemMenuEntry, library: LibraryModel, item: MergedItem? = nil, run: @escaping @MainActor () -> Void) {
        guard entry.asksFirst else { run(); return }
        let name = ItemMenuRule.title(entry)
        let words: DestructiveWords
        if entry == .removeFromPlaylist, let item {
            words = .removeFromPlaylist(item.representative.name)
        } else {
            words = DestructiveWords(title: name + "?", message: "", button: name)
        }
        library.titleMenuQuestion = (words, run)
    }

    /// Its keys; an entry and its opposite (Play and Resume, Watched and Unwatched) share them.
    static func shortcut(_ entry: ItemMenuEntry) -> KeyboardShortcut? {
        switch entry {
        case .play, .resume: KeyboardShortcut("p")
        case .markWatched, .markUnwatched: KeyboardShortcut("u", modifiers: [.command, .shift])
        case .addFavorite, .removeFavorite: KeyboardShortcut("l")
        case .getInfo: KeyboardShortcut("i")
        default: nil
        }
    }

    /// What a page's Play, heart and download glyph already do: its ⋯ leaves these out.
    static let pageButtons: Set<ItemMenuEntry> = [
        .play, .shuffle, .resume, .playFrom([]), .addFavorite, .removeFavorite, .download([]), .pauseDownload,
        .resumeDownload, .stopDownload, .removeDownload, .showInFinder, .downloadNow, .downloadNext,
    ]

    /// What starts a title: nothing does while its servers are away and it isn't on this Mac.
    static let plays: Set<ItemMenuEntry> = [.play, .shuffle, .resume, .playFromBeginning, .playFrom([]), .openWith]
}

extension ItemMenu {
    /// What an entry does: the menus' items and the command bar's rows both run this. `open` opens a web page (a
    /// trailer, Open in Jellyfin); `playlistEntry`, the entry Remove from Playlist takes out; `page`, the title's own when
    /// it is chosen there, whose Play knows what was picked under it; `onShow`, an episode's on its show's page; `playFrom`,
    /// the server whose own library it is chosen in.
    @MainActor static func run(
        _ entry: ItemMenuEntry, item: MergedItem, copies: [PlayableCopy], library: LibraryModel, open: (URL) -> Void,
        playlistEntry: PlaylistEntryAction? = nil, extras: [MergedItem] = [], preferDownload: Bool = false, page: TitlePage? = nil,
        onShow: Bool = false, playFrom: String? = nil
    ) {
        switch entry {
        case .play, .resume, .playFromBeginning:
            let fromStart = entry == .playFromBeginning
            Task {
                if let page { return await page.play(fromStart: fromStart) }
                await library.play(item, fromStart: fromStart, preferDownload: preferDownload,
                    page: onShow ? library.detail(item).model : nil, playFrom: playFrom)
            }
        case .shuffle: Task { await library.shuffle(item, playFrom: page == nil ? playFrom : library.openedFrom) }
        case .trailer:
            switch ItemMenuRule.trailer(for: item, extras: extras) {
            case .local(let trailer): Task { await library.play(trailer) }
            case .web(let url): open(url)
            case nil: break
            }
        case .markWatched, .markUnwatched: Task { await library.setPlayed(item, entry == .markWatched) }
        case .markEpisodes(let mark): Task { await library.mark(mark) }
        case .addFavorite, .removeFavorite: Task { await library.setFavorite(item, entry == .addFavorite) }
        case .forgetTracks: library.remembers?.forgetTracks(forShows: ItemMenuRule.showKeys(item))
        case .removeFromPlaylist: if let playlistEntry { Task { await playlistEntry.remove() } }
        case .addToWatchlist, .removeFromWatchlist: Task { await library.setTraktWatchlist(item, entry == .addToWatchlist) }
        case .goToShow: library.open(item)
        case .getInfo: library.getInfo(item)
        case .openInJellyfin: if let url = webURL(item, copies: copies, library: library) { open(url) }
        // One copy at once; none known yet asks the servers first. Several are a list of their own.
        case .download(let copies):
            let copies = downloadCopies(item, copies: copies, library: library)
            if copies.count == 1 { library.startDownload(item, copy: copies[0]) } else { Task { await library.startDownload(item) } }
        case .pauseDownload, .resumeDownload, .stopDownload, .removeDownload, .showInFinder, .downloadNow, .downloadNext:
            if let download = library.download(of: item) { library.perform(entry, on: download) }
        case .playFrom, .openWith, .addToPlaylist, .rateOnTrakt: break
        }
    }

    /// Rate's list: stars out of five as on iPhone, half a star a point, with Trakt's own words. The rating given has
    /// the check, and Remove Rating comes last.
    @MainActor static func ratings(_ mine: Int?, rate: @escaping @MainActor (Int?) -> Void) -> [CommandAction] {
        let ratings = (1...10).reversed().map { n in
            CommandAction(
                id: "\(n)", title: "\(TraktRules.stars(forRating: n).formatted())  \(TraktRating.word(n))", symbol: "",
                checked: mine == n
            ) { rate(n) }
        }
        let remove = CommandAction(id: "remove-rating", title: "Remove Rating", symbol: "star.slash") { rate(nil) }
        return mine == nil ? ratings : ratings + [remove]
    }

    /// The same for a title that isn't in the library: its request page's.
    @MainActor static func ratings(_ title: TraktTitle, library: LibraryModel) -> [CommandAction] {
        ratings(library.trakt.rating(title)) { n in Task { await library.rateOnTrakt(title, n) } }
    }

    /// An entry's own list, for its submenu and its page in the bar: Play From's copies, Open With's apps (each app's
    /// path its id), Add to Playlist's New Playlist… then playlists, Rate on Trakt's 10 to 1 then Remove Rating, and
    /// Download's copies. Empty for the rest.
    @MainActor static func choices(_ entry: ItemMenuEntry, item: MergedItem, copies: [PlayableCopy], library: LibraryModel) -> [CommandAction] {
        switch entry {
        case .playFrom(let copies):
            return copies.map { copy in
                CommandAction(id: copy.id, title: "\(copy.quality) \(copy.serverName)", symbol: "") {
                    // The tracks chosen under Play go along to the copy chosen here.
                    let picks = library.loadedDetail(item)?.model.takePicks(prefs: library.remembers ?? .shared)
                    library.play(item.representative, copy: copy, from: .resume(item.resumeTicks), copies: copies,
                        items: item.copies, picks: picks, fresh: true)
                }
            }
        case .openWith:
            return NSWorkspace.shared.urlsForApplications(toOpen: .movie).map { app in
                CommandAction(id: app.path, title: FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: ""), symbol: "") {
                    guard let t = target(item, copies: copies, library: library),
                        let url = library.client(for: t.serverID)?.streamURL(itemID: t.itemID, sourceID: t.sourceID)
                    else { return }
                    NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
                }
            }
        case .addToPlaylist:
            let new = CommandAction(id: "new-playlist", title: "New Playlist…", symbol: "") { library.newPlaylistFor = item }
            return [new] + library.playlists(for: item).map { playlist in
                CommandAction(id: playlist.playlistID, title: playlist.title, symbol: "") { Task { await library.add(item, to: playlist) } }
            }
        case .rateOnTrakt:
            return ratings(library.trakt.rating(item)) { n in Task { await library.rateOnTrakt(item, n) } }
        case .download(let copies):
            return downloadCopies(item, copies: copies, library: library).map { copy in
                CommandAction(
                    id: copy.id, title: copy.quality, detail: DownloadText.copyLine(copy, linkSpeed: Preferences.shared.streamRate(for: copy.serverID)), symbol: ""
                ) { library.startDownload(item, copy: copy) }
            }
        default: return []
        }
    }

    /// What Download may fetch: the copies given, or the page's when a tile knows none; none from a server that said no.
    @MainActor static func downloadCopies(_ item: MergedItem, copies: [PlayableCopy], library: LibraryModel) -> [PlayableCopy] {
        library.downloadable(copies.isEmpty ? library.loadedDetail(item)?.copies ?? [] : copies)
    }

    /// Open With gives another app the server's address: no use where only this Mac can ask (`ServerAccess`).
    @MainActor static func withheld(_ item: MergedItem, copies: [PlayableCopy], library: LibraryModel) -> Set<ItemMenuEntry> {
        let client = target(item, copies: copies, library: library).flatMap { library.client(for: $0.serverID) }
        return client.map { ServerAccess.isGuarded($0.baseURL) } == true ? [.openWith] : []
    }

    /// The copy a page picked, or the first one on a server that answers.
    @MainActor static func target(_ item: MergedItem, copies: [PlayableCopy], library: LibraryModel) -> (serverID: String, itemID: String, sourceID: String?)? {
        if let copy = copies.first { return (copy.serverID, copy.itemID, copy.source.id) }
        let copy = item.copies.first { !library.failingIDs.contains($0.serverID) } ?? item.copies.first
        return copy.map { ($0.serverID, $0.item.id, nil) }
    }

    @MainActor static func webURL(_ item: MergedItem, copies: [PlayableCopy], library: LibraryModel) -> URL? {
        target(item, copies: copies, library: library).flatMap { t in library.client(for: t.serverID)?.webURL(itemID: t.itemID, serverID: t.serverID) }
    }
}

/// The menu's items for one title. `copies` is what its page knows; a tile has none, so it offers no Play From.
struct ItemMenuContent: View {
    let item: MergedItem
    var copies: [PlayableCopy] = []
    var omit: Set<ItemMenuEntry> = []
    var continuesWatching = false
    var page: TitlePage?
    /// The menu bar's Title menu keeps its shape: what can't be done now is dimmed there, and left out of the others.
    var inMenuBar = false
    /// An episode's, on its show's page: everything up to it. Asked for only once the menu opens.
    var mark: (@MainActor () -> EpisodesMark?)?
    @Environment(LibraryModel.self) private var library
    @Environment(\.openURL) private var openURL
    /// Set on a playlist's page: the entry this menu is for.
    @Environment(\.playlistEntry) private var playlistEntry
    @Environment(\.playsDownloads) private var playsDownloads

    var body: some View {
        let away = Reachability.dimmed(item, down: library.unreachableIDs, saved: library.downloadedIDs)
        let offer = library.downloadOffer(item)
        // Nothing starts it, and Download can't add it by a file nothing here knows (`CopyRule.queued`).
        let unknown = away && offer == .available && library.queuedCopy(item) == nil
        let idle = (away ? ItemMenu.plays : []).union(unknown ? [.download([])] : [])
        let groups = ItemMenuRule.entries(
            for: item, copies: copies, hasTrailer: ItemMenuRule.trailer(for: item, extras: page?.extras ?? []) != nil,
            omit: omit.union(ItemMenu.withheld(item, copies: copies, library: library)).union(inMenuBar ? [] : idle),
            remembersTracks: library.remembers?.remembersTracks(forShows: ItemMenuRule.showKeys(item)) == true, inPlaylist: playlistEntry != nil,
            watchlisted: library.onTraktWatchlist(item), download: offer,
            underWay: PageRules.resumes(item, home: library.homeModel.projectedSnapshot), onPage: page != nil,
            mark: page?.seasonMark ?? mark?())
        ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
            if index > 0 { Divider() }
            ForEach(group, id: \.self) { entry(for: $0).disabled(idle.contains($0.base)) }
            if group.contains(.addToPlaylist), let request = page?.requestMoreSeasons {
                Button(request.title, action: request.run)
            }
            let resume = continuesWatching ? item : page?.resumeItem
            if (continuesWatching ? index == 0 : group.contains(.markWatched) || group.contains(.markUnwatched)),
                let resume, TouchItemMenu.resumeCopy(for: resume) != nil {
                Button(TouchItemMenu.removeFromContinueWatchingTitle) {
                    Task { await library.removeFromContinueWatching(resume) }
                }
            }
        }
    }

    @ViewBuilder private func entry(for entry: ItemMenuEntry) -> some View {
        let title = ItemMenuRule.title(entry)
        switch entry {
        case .playFrom, .addToPlaylist:
            Menu(title) {
                ForEach(ItemMenu.choices(entry, item: item, copies: copies, library: library)) { choice in
                    Button(choice.title) { choice.run() }
                    // New Playlist… stands apart from the list it changes.
                    if choice.id == "new-playlist" { Divider() }
                }
            }
        case .rateOnTrakt: RatingMenu(ratings: ItemMenu.choices(entry, item: item, copies: copies, library: library))
        // Every app that plays movies, opening the file straight from the server (Plezy's external player).
        case .openWith:
            Menu(title) {
                ForEach(ItemMenu.choices(entry, item: item, copies: copies, library: library)) { app in
                    Button {
                        app.run()
                    } label: {
                        Label { Text(app.title) } icon: { Image(nsImage: NSWorkspace.shared.icon(forFile: app.id)) }
                    }
                }
            }
        case .download(let copies): DownloadCopiesMenu(item: item, copies: library.downloadable(copies))
        default:
            Button(ItemMenu.menuTitle(entry)) {
                ItemMenu.choose(entry, library: library, item: item) { [weak library] in
                    guard let library else { return }
                    ItemMenu.run(entry, item: item, copies: copies, library: library, open: { openURL($0) },
                        playlistEntry: playlistEntry, extras: page?.extras ?? [], preferDownload: playsDownloads, page: page,
                        onShow: mark != nil,
                        // A tile on a title's page (More Like This) isn't of the library that page was opened from.
                        playFrom: library.path.last?.titleItem == nil ? library.openedFrom : nil)
                }
            }
            .keyboardShortcut(ItemMenu.shortcut(entry))
        }
    }
}

/// A page's ⋯: the title's menu without what the page's own buttons do.
struct MoreButton: View {
    let page: TitlePage

    var body: some View {
        Menu {
            ItemMenuContent(item: page.merged, copies: page.copies, omit: ItemMenu.pageButtons, page: page)
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(GlassCapsuleStyle(circle: true))
        .help("More")
        .accessibilityLabel("More")
    }
}

/// A title as one entry of a playlist on screen, for its menu's Remove from Playlist.
struct PlaylistEntryAction {
    let remove: @MainActor () async -> Void
}

extension EnvironmentValues {
    @Entry var playlistEntry: PlaylistEntryAction? = nil
    /// The Downloads page: a menu's Play there is of the file.
    @Entry var playsDownloads = false
}

/// Rate and its list. Remove Rating stands apart from the ratings.
struct RatingMenu: View {
    let ratings: [CommandAction]

    var body: some View {
        Menu(ItemMenuRule.title(.rateOnTrakt)) {
            ForEach(ratings) { rating in
                if rating.id == "remove-rating" {
                    Divider()
                    Button(rating.title) { rating.run() }
                } else {
                    Toggle(rating.title, isOn: Binding(get: { rating.checked }, set: { _ in rating.run() }))
                }
            }
        }
    }
}
