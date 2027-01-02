import AppKit
import KinofinKit
import KinofinModels
import Observation

/// Something the command bar can do here: Resume, Mark as Watched, a subtitle in the player.
struct CommandAction: Identifiable, Equatable {
    let id: String
    var title: String
    var detail: String?
    let symbol: String
    var shortcut: String?
    /// Other words typing finds it by: "pip", "cc".
    var keywords: [String] = []
    /// The track playing, in a page of tracks.
    var checked = false
    /// Red, as a menu's destructive item: the answer to a question.
    var destructive = false
    /// What it opens in the bar instead of running: Change Subtitles' tracks, a question's answer.
    var list: CommandList?
    /// Run, it opens the Settings window: on the pane `run` chose.
    var opensSettings = false
    /// A picture in the symbol's place, as a title's row has: a Seerr title's backdrop.
    var art: URL?
    var run: @MainActor () -> Void = {}

    static func == (a: CommandAction, b: CommandAction) -> Bool { a.id == b.id }

    /// Asks first, in the bar, as a Mac's "Sign Out…" does in a dialog: the row opens the question, whose one answer
    /// is `action` in red. Return twice does it, never once, and Esc steps back.
    static func confirming(_ action: CommandAction, question: String, answerTitle: String? = nil) -> CommandAction {
        var answer = action
        if let answerTitle { answer.title = answerTitle }
        answer.destructive = true
        return CommandAction(
            id: action.id, title: action.title + "…", detail: action.detail, symbol: action.symbol, keywords: action.keywords,
            list: CommandList(title: question, isQuestion: true) { [answer] })
    }
}

extension MenuCommand {
    fileprivate func row(
        _ id: String, keywords: [String] = [], checked: Bool = false, run: @escaping @MainActor () -> Void
    ) -> CommandAction {
        CommandAction(id: id, title: title, symbol: symbol ?? "", shortcut: shortcut.map { KeyLabel.text($0.key, $0.modifiers) },
            keywords: keywords, checked: checked, run: run)
    }
}

/// The rows a row opens in the bar, pushed in as a page of their own.
struct CommandList {
    /// The page's heading, and what its rows are called when typing finds one from the main list: "Subtitles".
    let title: String
    /// A question: its title is the field's, and its answer is never found from the main list.
    var isQuestion = false
    /// False: typing in the main list never finds its rows, for a list slow to make (Open With's apps).
    var flattens = true
    /// The field's words while it is open, for a list named for a title ("Search the paper fleet" read wrong); "Search
    /// subtitles" when nil.
    var prompt: String?
    let rows: @MainActor () -> [CommandAction]
}

enum CommandRow: Identifiable, Equatable {
    case action(CommandAction)
    case title(MergedItem)
    case goTo(SidebarItem, shortcut: String)
    case openSettings
    case showAll(String)

    var id: String {
        switch self {
        case .action(let action): "action/\(action.id)"
        case .title(let item): "title/\(item.id)"
        case .goTo(let item, _): "go/\(item.title)"
        case .openSettings: "settings"
        case .showAll: "all"
        }
    }

    /// What typing matches.
    var name: String {
        switch self {
        // A list's detail is what it has chosen ("English"), not its name: typing "english" finds the track.
        case .action(let action):
            ([action.title, action.list == nil ? action.detail : nil].compactMap { $0 } + action.keywords).joined(separator: " ")
        case .title(let item): item.title
        case .goTo(let item, _): item.title
        case .openSettings: "Settings"
        case .showAll(let term): term
        }
    }
}

struct CommandSection: Identifiable {
    let title: String?
    let rows: [CommandRow]
    var id: String { title ?? rows.first?.id ?? "" }
}

/// ⌘K (board `CommandBar`): one field over everything. With nothing typed it offers what the open page or the player
/// can do, Continue Watching and Go To; typing narrows those at once and adds the servers' titles as they answer.
@MainActor @Observable final class CommandBarModel {
    /// The row whose list is open, pushed over the main list; nil in the main list.
    private(set) var opened: CommandAction?
    /// What was typed in the main list, back when the page closes.
    private var mainQuery = ""
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            // A page's typing narrows its tracks; the servers' search stays the main list's.
            if opened == nil { search.text = query }
            selection = 0
        }
    }
    /// The highlighted row, an index into `rows`.
    var selection = 0
    /// Titles answer as they are typed, from the lists already held, as in the toolbar's search.
    private let finder: LibrarySearchModel
    var search: SearchModel { finder.search }
    private let library: LibraryModel
    /// For the rows that open a sheet or Settings; nil in tests that need none.
    private weak var app: AppModel?

    init(library: LibraryModel, app: AppModel? = nil) {
        self.library = library
        self.app = app
        finder = library.makeSearch(people: false)
    }

    var sections: [CommandSection] {
        let results = query.isEmpty ? SearchResults() : finder.results ?? SearchResults()
        // Kept while a title's choices are open: the search's results stay those of the main list's text.
        let seerr = (finder.notInLibrary ?? []).map { Self.seerrRow(library.seerr.shown($0), library: library) }
        let page = self.page
        let (actions, typed) = here(page)
        // A row for anywhere that the page has too (Poster Size on a grid) is the page's.
        let global = typed + global.filter { row in !actions.contains { $0.id == row.id } }
        // The open list as it is now, not as it was opened: a player that closed or moved on to the next episode
        // leaves none of its tracks to run.
        let current = opened.map { opened in
            (actions + global + seerr).first { $0.id == opened.id }
                ?? CommandAction(
                    id: opened.id, title: opened.title, symbol: "",
                    list: opened.list.map { CommandList(title: $0.title, isQuestion: $0.isQuestion) { [] } })
        }
        return Self.sections(
            query: query, pageTitle: pageTitle(page), actions: actions, global: global,
            continueWatching: Array((library.home?.continueWatching ?? []).prefix(3)),
            // Typed, a row for each pane says where Settings opens; the plain one would be a second gear beside them.
            goTo: query.isEmpty || app == nil ? goTo : goTo.filter { $0 != .openSettings },
            titles: results.top + results.episodes + results.videos,
            lists: [("Collections", results.collections), ("Playlists", results.playlists)],
            seerr: seerr, opened: current)
    }

    /// The field's placeholder: a question is asked there.
    var placeholder: String {
        guard let list = opened?.list else { return "Search titles and commands" }
        return list.isQuestion ? list.title : list.prompt ?? "Search \(list.title.lowercased())"
    }

    /// Opens a row's list, with the one checked highlighted.
    func open(_ action: CommandAction) {
        guard action.list != nil else { return }
        if opened == nil { mainQuery = query }
        opened = action
        query = ""
        selection = rows.firstIndex { if case .action(let a) = $0 { a.checked } else { false } } ?? 0
    }

    /// Back to the main list, as it was, on the row that opened the list; false there, where Escape closes the bar.
    func back() -> Bool {
        guard let from = opened else { return false }
        opened = nil
        query = mainQuery
        selection = rows.firstIndex { $0 == .action(from) } ?? 0
        return true
    }

    var rows: [CommandRow] { sections.flatMap(\.rows) }

    func move(_ by: Int) {
        let count = rows.count
        guard count > 0 else { return }
        selection = min(max(selection + by, 0), count - 1)
    }

    /// `global`: rows for anywhere, offered only once something is typed. `seerr`: what Seerr found that the library
    /// hasn't. `opened`: the row whose list is open.
    static func sections(
        query: String, pageTitle: String?, actions: [CommandAction], global: [CommandAction] = [], continueWatching: [MergedItem],
        goTo: [CommandRow], titles: [MergedItem], lists: [(title: String, items: [MergedItem])] = [],
        seerr: [CommandAction] = [], opened: CommandAction? = nil
    ) -> [CommandSection] {
        let term = query.trimmingCharacters(in: .whitespaces)
        if let list = opened?.list {
            let rows = list.rows().map(CommandRow.action)
            let shown = term.isEmpty ? rows : CommandRanking.rank(term, rows.map(\.name)).map { rows[$0] }
            // A question's heading is the field's placeholder: said once.
            return [CommandSection(title: list.isQuestion ? nil : list.title, rows: shown)].filter { !$0.rows.isEmpty }
        }
        let continued = CommandSection(title: HomeShelfKind.upNext.title, rows: continueWatching.map(CommandRow.title))
        guard !term.isEmpty else {
            return [
                // Eight at most: the rest are found by typing.
                CommandSection(title: pageTitle, rows: actions.prefix(8).map(CommandRow.action)),
                continued,
                CommandSection(title: "Go To", rows: goTo),
            ].filter { !$0.rows.isEmpty }
        }
        let findsShelf = !CommandRanking.rank(term, [HomeShelfKind.upNext.title, "Up Next"]).isEmpty
        let here = (actions + global).map(CommandRow.action) + (findsShelf ? [] : continued.rows) + goTo
        // A list's rows are found by their own names ("french"), or with the list's ("subtitles fr"), and run at once.
        // The list's name alone ("sub") finds only the row that opens it, not every track; a question's answer never.
        let inner = (actions + global).flatMap { parent -> [CommandAction] in
            guard let list = parent.list, !list.isQuestion, list.flattens, CommandRanking.rank(term, [list.title]).isEmpty else { return [] }
            return list.rows().map { child in
                CommandAction(
                    id: "\(parent.id)/\(child.id)", title: list.title, detail: child.title, symbol: parent.symbol,
                    shortcut: child.shortcut, keywords: child.keywords, checked: child.checked, run: child.run)
            }
        }
        let matched =
            CommandRanking.rank(term, here.map(\.name)).map { here[$0] }
            + CommandRanking.rank(term, inner.map { CommandRow.action($0).name }).map { CommandRow.action(inner[$0]) }
        let shown = Set((matched + (findsShelf ? continued.rows : [])).map(\.id))
        let more = titles.map(CommandRow.title).filter { !shown.contains($0.id) }
        return ([
            CommandSection(title: nil, rows: matched),
            findsShelf ? continued : CommandSection(title: nil, rows: []),
            CommandSection(title: "Titles", rows: more),
        ] + lists.map { CommandSection(title: $0.title, rows: $0.items.map(CommandRow.title)) } + [
            CommandSection(title: "Not in Your Library", rows: seerr.map(CommandRow.action)),
            CommandSection(title: nil, rows: [.showAll(term)]),
        ]).filter { !$0.rows.isEmpty }
    }

    // MARK: What's here

    private var goTo: [CommandRow] {
        library.sidebarRows.enumerated().map { index, row in
            .goTo(row, shortcut: AppCommands.sidebarShortcut(at: index).map { KeyLabel.text($0.key, $0.modifiers) } ?? "")
        } + [.openSettings]
    }

    /// The player's title while it plays on screen; otherwise the open page's.
    private func pageTitle(_ page: (title: String, rows: [CommandAction])?) -> String? {
        if let player = library.activePlayer, !library.playerMinimized || page == nil { return player.title }
        return page?.title
    }

    /// What the open page or the player offers with nothing typed, and what more it offers once something is.
    /// Minimised to Picture in Picture, the window shows the library: a page open there comes first, as its Title menu
    /// does, and the player's rows follow it.
    var here: (shown: [CommandAction], typed: [CommandAction]) { here(page) }

    private func here(_ page: (title: String, rows: [CommandAction])?) -> (shown: [CommandAction], typed: [CommandAction]) {
        let actions = page?.rows ?? []
        guard let player = library.activePlayer else { return (actions, []) }
        let playing = playerActions(player)
        guard library.playerMinimized else { return playing }
        return (actions + playing.shown, playing.typed)
    }

    /// The open page's name and its own rows: a title's menu, a grid's controls, the Downloads page's; nil for a page
    /// with none (Home).
    private var page: (title: String, rows: [CommandAction])? {
        switch library.path.last {
        case .item(let opened)?: return (opened.title, titleActions(opened))
        case .partialShow(let opened, let title)?: return (opened.title, titleActions(opened, partialShow: title))
        case .requests?: return ("Requests", library.hasSeerr ? [requestsFilter] : [])
        case .request(let title)?: return (title.title, requestActions(library.seerr.page(title)))
        case .grid(let kind)?:
            // A collection's page has its Title menu, as a title's does, before its grid's controls.
            let menu = if case .collection(let box) = kind { menuRows(box, copies: [], next: nil) } else { [CommandAction]() }
            return (kind.title, menu + gridActions(library.grid(kind)))
        case nil: break
        default: return nil
        }
        let sidebar = library.sidebar
        let rows: [CommandAction]
        var title = sidebar.title
        switch sidebar {
        case .movies, .shows, .collections, .favorites:
            guard let kind = library.gridKind(for: sidebar) else { return nil }
            rows = gridActions(library.grid(kind))
        case .downloads: rows = downloadActions
        case .explore: rows = exploreActions
        case .playlist(let key):
            guard let playlist = library.playlists.first(where: { LibraryModel.key($0) == key }) else { return nil }
            title = library.playlistTitle(playlist)
            rows = [("play", "Play", "play.fill", false), ("shuffle", "Shuffle", "shuffle", true)].map { id, name, symbol, shuffled in
                CommandAction(id: id, title: name, symbol: symbol) { [library] in Task { await library.playPlaylist(key, shuffled: shuffled) } }
            } + [
                CommandAction(id: "rename-playlist", title: "Rename…", symbol: "pencil", keywords: ["name"]) { [library] in library.renamingPlaylist = playlist },
                .confirming(
                    CommandAction(id: "delete-playlist", title: "Delete Playlist", symbol: "trash", keywords: ["remove"]) { [library] in
                        Task { await library.deletePlaylist(playlist) }
                    }, question: DestructiveWords.deletePlaylist(playlist.item.name).title),
            ]
        case .home, .liveTV, .genres, .libraries, .watchlist, .playlists: return nil
        }
        return rows.isEmpty ? nil : (title, rows)
    }

    /// The open page's menu, as its ⋯ and the Title menu have it, Play and the heart included.
    private func titleActions(_ opened: MergedItem, partialShow: SeerrTitle? = nil) -> [CommandAction] {
        let page = library.detail(opened, partialShow: partialShow)
        var rows = menuRows(page.merged, copies: page.copies, next: page.isShow ? page.nextEpisode : nil, extras: page.extras, page: page)
        if let resume = page.resumeItem, TouchItemMenu.resumeCopy(for: resume) != nil {
            rows.append(CommandAction(id: "remove-resume", title: TouchItemMenu.removeFromContinueWatchingTitle,
                symbol: "minus.circle") { [library] in Task { await library.removeFromContinueWatching(resume) } })
        }
        if let request = page.requestMoreSeasons { rows.append(request) }
        return rows
    }

    /// The Title menu's rows for `item`, as `ItemMenuContent` lists them.
    private func menuRows(_ item: MergedItem, copies: [PlayableCopy], next: MergedItem?, extras: [MergedItem] = [], page: TitlePage? = nil) -> [CommandAction] {
        let entries = ItemMenuRule.entries(
            for: item, copies: copies, hasTrailer: ItemMenuRule.trailer(for: item, extras: extras) != nil,
            omit: ItemMenu.withheld(item, copies: copies, library: library),
            remembersTracks: library.remembers?.remembersTracks(forShows: ItemMenuRule.showKeys(item)) == true,
            watchlisted: library.onTraktWatchlist(item), download: library.downloadOffer(item), onPage: true, mark: page?.seasonMark)
        return Self.titleRows(Array(entries.joined()), item: item, copies: copies, next: next, library: library, extras: extras, page: page)
    }

    /// A title's menu entries as rows, each with the menu's name and key. Play From, Open With, Add to Playlist, Rate on
    /// Trakt and Download from several copies open their lists; what loses something asks first. `next`: a show's
    /// next episode, which its Play plays and which gets a Mark as Watched of its own after Play.
    static func titleRows(_ entries: [ItemMenuEntry], item: MergedItem, copies: [PlayableCopy], next: MergedItem?, library: LibraryModel,
        extras: [MergedItem] = [], page: TitlePage? = nil) -> [CommandAction] {
        var rows: [CommandAction] = entries.map { entry in
            let title = ItemMenuRule.title(entry)
            let keywords: [String] =
                switch entry {
                case .play, .resume: ["start", "watch"]
                case .shuffle: ["random"]
                case .playFromBeginning: ["restart", "start over"]
                case .playFrom: ["copy", "server", "version", "source", "quality"]
                case .trailer: ["preview", "teaser"]
                case .openWith: ["iina", "vlc", "external", "app"]
                case .markWatched, .markUnwatched, .markEpisodes: ["seen", "played"]
                case .addFavorite: ["like", "love", "star"]
                case .removeFavorite: ["like", "love", "star"]
                case .forgetTracks: ["subtitles", "audio", "reset"]
                case .addToPlaylist: ["list"]
                case .removeFromPlaylist: ["list"]
                case .addToWatchlist, .removeFromWatchlist: ["trakt", "watch later"]
                case .rateOnTrakt: ["rating", "score"]
                case .goToShow: ["series"]
                case .getInfo: ["details", "metadata"]
                case .openInJellyfin: ["web", "browser"]
                case .download: ["offline", "save"]
                case .pauseDownload: ["download"]
                case .resumeDownload: ["download"]
                case .stopDownload: ["download", "cancel"]
                case .removeDownload: ["download", "delete"]
                case .showInFinder: ["download", "file", "reveal"]
                case .downloadNow: ["cellular", "hotspot"]
                case .downloadNext: ["queue", "first"]
                }
            var row = CommandAction(
                id: "\(entry.base)", title: title, symbol: TouchItemMenu.symbol(entry), shortcut: ItemMenu.shortcut(entry).map { KeyLabel.text($0.key, $0.modifiers) },
                keywords: keywords
            ) { ItemMenu.run(entry, item: item, copies: copies, library: library, open: { NSWorkspace.shared.open($0) }, extras: extras, page: page) }
            switch entry {
            case .play, .resume:
                row.detail = next.map { Spoilers.number($0.representative) } ?? TimeLeft.left(item)
                // A show's Play resumes its next episode where it stopped: said so.
                if next?.resumeTicks != nil { row.title = ItemMenuRule.title(.resume) }
            case .playFrom, .addToPlaylist, .rateOnTrakt, .openWith:
                row.list = CommandList(title: title, flattens: entry != .openWith) { ItemMenu.choices(entry, item: item, copies: copies, library: library) }
                row.detail = entry == .rateOnTrakt ? library.trakt.rating(item).map { "\(RatingBadge(mine: $0).value)  \(TraktRating.word($0))" } : nil
            case .download:
                let choices = ItemMenu.choices(entry, item: item, copies: copies, library: library)
                if choices.count > 1 { row.list = CommandList(title: title) { choices } }
            default: break
            }
            return entry.asksFirst ? .confirming(row, question: title + "?") : row
        }
        if let next {
            let number = Spoilers.number(next.representative)
            let mark = CommandAction(id: "watched-next", title: "Mark \(number) as Watched", symbol: "checkmark.circle", keywords: ["seen", "played"]) {
                Task { await library.setPlayed(next, true) }
            }
            rows.insert(mark, at: min(1, rows.count))
        }
        return rows
    }

    /// Off, then each subtitle; the one showing checked.
    private func subtitleActions(_ player: PlayerModel) -> [CommandAction] {
        let subtitles = player.streams.filter { $0.type == .subtitle }
        let off = CommandAction(id: "sub-off", title: "Off", symbol: "", checked: player.subtitleIndex == nil) { player.select(subtitle: nil) }
        return [off] + subtitles.map { stream in
            CommandAction(
                id: "sub-\(stream.index)", title: TrackLabels.label(stream, among: subtitles), symbol: "",
                checked: player.subtitleIndex == stream.index
            ) { player.select(subtitle: stream.index) }
        }
    }

    private func audioActions(_ player: PlayerModel) -> [CommandAction] {
        let audio = player.streams.filter { $0.type == .audio }
        return audio.map { stream in
            CommandAction(
                id: "audio-\(stream.index)", title: TrackLabels.label(stream, among: audio), symbol: "", checked: player.audioIndex == stream.index
            ) { player.select(audio: stream.index) }
        }
    }

    /// A row whose choices open in the bar, the one chosen beside it.
    nonisolated static func choosing(
        _ id: String, _ title: String, list: String, symbol: String, keywords: [String] = [], detail: String? = nil,
        _ rows: [CommandAction]
    ) -> CommandAction {
        CommandAction(
            id: id, title: title, detail: detail ?? rows.first(where: \.checked)?.title, symbol: symbol, keywords: keywords,
            list: CommandList(title: list) { rows })
    }

    /// Change Subtitles, and Change Audio when there is a choice: a row each, its tracks a list of their own, the one
    /// playing beside it.
    nonisolated static func trackLists(subtitles: [CommandAction], audio: [CommandAction]) -> [CommandAction] {
        [
            ("subtitles", "Subtitles", "captions.bubble", ["captions", "cc", "subs"], subtitles),
            ("audio", "Audio", "speaker.wave.2", ["language", "dub", "track"], audio.count > 1 ? audio : []),
        ]
        .filter { !$0.4.isEmpty }
        .map { id, title, symbol, keywords, tracks in choosing(id, "Change \(title)", list: title, symbol: symbol, keywords: keywords, tracks) }
    }

    /// What is happening now, first: the Skip button's, Up Next's, the skipped pill's.
    static func moments(offer: SegmentAction?, upNext: BaseItem?, skipped: MediaSegment.Kind?, player: PlayerModel) -> [CommandAction] {
        var list: [CommandAction] = []
        if case .offer(_, let kind)? = offer {
            list.append(CommandAction(id: "skip", title: SkipButton.title(kind), symbol: "forward.end", keywords: ["skip"]) { player.session.takeOffer() })
        }
        if let upNext {
            let episode = upNext.type == .episode
            list.append(
                CommandAction(
                    id: "play-next", title: episode ? "Play Next Episode" : "Play Next", detail: episode ? Spoilers.number(upNext) : upNext.name,
                    symbol: "play.fill", keywords: ["up next"]
                ) { player.session.play() })
        }
        if let skipped {
            list.append(
                CommandAction(id: "watch-skipped", title: skipped == .outro ? "Watch Credits" : "Watch Intro", symbol: "backward.end") {
                    player.session.watchSkipped()
                })
        }
        return list
    }

    /// A Playback menu entry as a row: its name, its key (none minimised, where the menu is off), a symbol and the
    /// other words it is found by. Nil when there is nothing for it to act on, where the menu greys it.
    private static func row(_ entry: PlayerAction.Entry, _ focus: PlayerFocus, keys: Bool) -> CommandAction? {
        guard focus.allows(entry.action) else { return nil }
        let (symbol, keywords): (String, [String]) =
            switch entry.action {
            case .toggle: (focus.playing ? "pause.fill" : "play.fill", ["resume", "play"])
            case .seek(let seconds): (seconds < 0 ? "gobackward" : "goforward", ["seek", "rewind", "jump"])
            case .chapter(let direction): (direction < 0 ? "backward.end" : "forward.end", ["scene"])
            case .speed(let steps): (steps < 0 ? "tortoise" : "hare", ["speed", "rate"])
            case .normalSpeed: ("gauge.with.needle", ["rate", "1x"])
            case .volume(let change): (change > 0 ? "speaker.plus" : "speaker.minus", ["sound", change > 0 ? "louder" : "quieter"])
            case .mute: (focus.muted ? "speaker.wave.2" : "speaker.slash", ["sound", "silence"])
            case .pictureInPicture: (focus.pictureInPicture ? "pip.exit" : "pip.enter", ["pip", "mini", "float", "popout"])
            case .fullScreen: ("arrow.up.left.and.arrow.down.right", ["fullscreen", "fs", "maximize"])
            case .toggleSubtitles, .cycleSubtitles: ("captions.bubble", ["captions", "cc", "subs"])
            case .cycleAudio: ("speaker.wave.2", ["language", "dub"])
            case .subtitleDelay: ("captions.bubble", ["sync", "delay", "offset"])
            case .audioDelay: ("speaker.wave.2", ["sync", "delay", "offset", "lip"])
            case .info: ("info.circle", ["stats", "codec", "details"])
            case .escape: ("xmark", ["stop", "quit", "exit", "leave"])
            // In Zoom's own list, where rows go without symbols.
            default: ("", ["zoom", "crop", "aspect"])
            }
        // Esc puts a panel away or leaves full screen first; the bar's Close Player closes.
        let action = entry.action == .escape ? PlayerAction.close : entry.action
        return CommandAction(
            id: "\(entry.action)", title: entry.title, symbol: symbol, shortcut: keys ? KeyLabel.text(entry.key, entry.modifiers) : nil,
            keywords: keywords, checked: entry.action == .fill && focus.fills
        ) { focus.perform(action) }
    }

    /// In the player, with nothing typed: what is happening now, Pause, the tracks, Quality, Picture in Picture, Speed,
    /// Sleep Timer and Full Screen. Typed, the rest of the Playback menu, View's zoom, and each other copy.
    private func playerActions(_ player: PlayerModel) -> (shown: [CommandAction], typed: [CommandAction]) {
        var shown = Self.moments(offer: player.session.offer, upNext: player.session.upNext, skipped: player.session.skipped, player: player)
        // A channel's are only in its stream: its one row was subtitles' Off.
        let tracks =
            player.isLive ? [] : Self.trackLists(subtitles: subtitleActions(player), audio: audioActions(player))
        var typed: [CommandAction] = []
        if let request = library.playing, !player.alternatives.isEmpty {
            let library = library
            let copies = player.alternatives.map { copy in
                CommandAction(id: "copy-\(copy.id)", title: "\(copy.quality) \(copy.serverName)", symbol: "") {
                    library.play(request.item, copy: copy, from: .resume(Int64(player.time * 10_000_000)),
                        copies: request.copies, items: request.items)
                }
            }
            typed.append(Self.choosing("copies", "Play From", list: "Play From", symbol: "server.rack", keywords: ["copy", "server", "version", "source"], copies))
        }
        // The rest needs the player on screen: the Playback menu's own.
        guard let focus = player.focus?() else { return (shown + tracks, typed) }
        // Minimised, the menu is off and its keys are the library's: none shown. Its window is hidden, so nothing that
        // acts on that is offered: Full Screen filled the library's window.
        let minimized = library.playerMinimized
        let keys = !minimized
        let menu = PlayerAction.menu(
            step: focus.step, bigStep: focus.bigStep, playing: focus.playing, muted: focus.muted, subtitles: focus.subtitlesShown,
            pictureInPicture: focus.pictureInPicture
        )
        .filter { !minimized || ![.fullScreen, .info].contains($0.action) }
        .map { ($0.action, Self.row($0, focus, keys: keys)) }
        func entry(_ action: PlayerAction) -> [CommandAction] { menu.first { $0.0 == action }?.1.map { [$0] } ?? [] }

        let quality = focus.qualityRows.map { row in
            CommandAction(id: row.title, title: row.title, symbol: "", checked: row.quality == focus.quality) { focus.perform(.quality(row.quality)) }
        }
        let speeds = PlayerSessionRules.speeds.map { speed in
            let label = speed == 1 ? "Normal" : PlaybackClock.speedLabel(speed)
            return CommandAction(id: label, title: label, symbol: "", checked: player.speed == speed) {
                player.setSpeed(speed)
                player.say(PlaybackClock.speedLabel(speed))
            }
        }
        let sleep = [CommandAction(id: "off", title: "Off", symbol: "", checked: focus.sleep == nil) { focus.perform(.sleep(nil)) }]
            + SleepTimer.choices(live: player.isLive).map { choice in
                let title = choice.title(movie: focus.movie)
                return CommandAction(id: title, title: title, symbol: "", checked: focus.sleep == choice) { focus.perform(.sleep(choice)) }
            }
        shown += entry(.toggle) + tracks
        if !quality.isEmpty {
            shown.append(
                Self.choosing(
                    "quality", "Change Quality", list: "Quality", symbol: "4k.tv",
                    keywords: ["bitrate", "resolution", "mbps", "hd", "4k", "sdr", "stream"], quality))
        }
        shown += entry(.pictureInPicture)
        if !player.isLive {
            shown.append(
                Self.choosing(
                    "speed", "Change Speed", list: "Speed", symbol: "gauge.with.needle",
                    keywords: ["rate", "faster", "slower"], speeds))
        }
        shown.append(
            Self.choosing("sleep", "Sleep Timer", list: "Sleep Timer", symbol: "moon.zzz", keywords: ["bedtime"], detail: focus.sleepLabel ?? "Off", sleep))
        shown += entry(.fullScreen)

        let headline: [PlayerAction] = [.toggle, .pictureInPicture, .fullScreen]
        typed = menu.filter { !headline.contains($0.0) }.compactMap(\.1) + typed
        // As the menu, whose Previous and Next Episode have no key.
        if let previous = focus.playPreviousEpisode {
            typed.append(CommandAction(id: "previous-episode", title: "Previous Episode", symbol: "backward.end", keywords: ["last"], run: previous))
        }
        if let next = focus.playNextEpisode {
            typed.append(CommandAction(id: "next-episode", title: focus.nextTitle, symbol: "forward.end", keywords: ["skip"], run: next))
        }
        if !focus.chapterList.isEmpty {
            let chapters = focus.chapterList.enumerated().map { index, chapter in
                CommandAction(
                    id: "\(index)", title: chapter.name, detail: PlaybackClock.text(chapter.start), symbol: "",
                    checked: index == focus.currentChapter) { focus.perform(.to(chapter.start)) }
            }
            typed.append(Self.choosing("chapters", "Chapters", list: "Chapters", symbol: "list.bullet", chapters))
        }
        if player.subtitleOffset != 0 {
            typed.append(CommandAction(id: "subtitle-sync-reset", title: "Reset Subtitle Delay", symbol: "captions.bubble", keywords: ["sync"]) {
                player.resetSubtitleOffset()
            })
        }
        if focus.engine == .mpv, player.audioOffset != 0 {
            typed.append(CommandAction(id: "audio-sync-reset", title: "Reset Audio Delay", symbol: "speaker.wave.2", keywords: ["sync"]) {
                player.resetAudioOffset()
            })
        }
        if !minimized {
            let zoom = PlayerAction.zoomMenu.compactMap { Self.row($0, focus, keys: keys) }
            typed.append(
                Self.choosing(
                    "zoom", "Zoom", list: "Zoom", symbol: "plus.magnifyingglass", keywords: ["crop", "aspect", "fill", "size"],
                    detail: focus.fills ? "Fill Screen" : focus.zoom.formatted(.percent.precision(.fractionLength(0))), zoom))
        }
        typed.append(MenuCommand.floatOnTop.row("float", keywords: ["always on top", "pin"], checked: focus.floatOnTop) {
            focus.perform(.floatOnTop)
        })
        if focus.allows(.reduceLoudSounds) {
            typed.append(MenuCommand.reduceLoudSounds.row("reduce-loud", keywords: ["night", "dynamic", "compress"],
                checked: focus.reduceLoudSounds) { focus.perform(.reduceLoudSounds) })
        }
        if focus.allows(.switchEngine) {
            typed.append(MenuCommand.switchEngine(from: focus.engine).row("engine", keywords: ["mpv", "avplayer", "engine", "player"]) {
                focus.perform(.switchEngine)
            })
        }
        if !player.episodes.isEmpty, !minimized {
            typed.append(CommandAction(id: "episodes", title: "Show Episodes", symbol: "play.rectangle.on.rectangle", keywords: ["season"]) {
                focus.perform(.episodes)
            })
        }
        if player.session.upNext != nil {
            typed.append(CommandAction(id: "cancel-up-next", title: "Cancel Up Next", symbol: "xmark") { player.session.cancelUpNext() })
        }
        return (shown, typed)
    }

    /// A grid's title line, and View's Show Folders and Poster Size: the filter, the sort and the servers.
    private func gridActions(_ grid: LibraryGridModel) -> [CommandAction] {
        var rows: [CommandAction] = []
        let choices = GridSortChoices(kind: grid.kind, fixedFavorites: grid.fixedFavoriteFilter != nil,
            servers: library.accounts.map { ($0.serverID, $0.serverName) }, availableOn: grid.choice.availableOn, genres: grid.genres, genre: grid.choice.genre)
        let filter = ["show", "unwatched", "favorites", "movies", "tv shows"]
        let filterTitle = GridSortChoices.filterTitle
        if !choices.favoriteFilters.isEmpty {
            rows.append(Self.choosing("filter", filterTitle, list: filterTitle, symbol: "line.3.horizontal.decrease", keywords: filter,
                choices.favoriteFilters.map { choice, name in
                    CommandAction(id: name, title: name, symbol: "", checked: grid.choice.favoriteFilter == choice) { grid.choice.favoriteFilter = choice }
                }))
        } else if !choices.filters.isEmpty {
            rows.append(Self.choosing("filter", filterTitle, list: filterTitle, symbol: "line.3.horizontal.decrease", keywords: filter, choices.filters.map { choice, name in
                CommandAction(id: name, title: name, symbol: "", checked: grid.choice.filter == choice) { grid.choice.filter = choice }
            }))
        }
        let sort = GridSortChoices.sortTitle
        rows.append(Self.choosing("sort", sort, list: sort, symbol: "arrow.up.arrow.down", keywords: ["order"], GridSortChoices.sorts.map { field, name in
            CommandAction(id: name, title: name, symbol: "", checked: grid.choice.sort == field) { grid.choice.pick(field) }
        }))
        let order = GridSortChoices.orderTitle
        rows.append(Self.choosing("order", order, list: order, symbol: "arrow.up.and.down.text.horizontal", keywords: ["reverse"], GridSortChoices.orders.map { ascending, name in
            CommandAction(id: name, title: name, symbol: "", checked: grid.choice.ascending == ascending) { grid.choice.ascending = ascending }
        }))
        if !choices.genres.isEmpty {
            let genre = GridSortChoices.genreTitle
            rows.append(Self.choosing("genre", genre, list: genre, symbol: "theatermasks", keywords: ["filter", "category"], choices.genres.map { value, name in
                CommandAction(id: name, title: name, symbol: "", checked: grid.choice.genre == value) { grid.choice.genre = value }
            }))
        }
        if !choices.servers.isEmpty {
            let servers = GridSortChoices.serversTitle
            rows.append(Self.choosing("available-on", servers, list: servers, symbol: "server.rack", keywords: ["server"], choices.servers.map { id, name in
                CommandAction(id: name, title: name, symbol: "", checked: grid.choice.availableOn == id) { grid.choice.availableOn = id }
            }))
        }
        if let folders { rows.append(folders) }
        rows.append(Self.posterSize)
        return rows
    }

    /// View › Show Folders, which answers anywhere under Movies or TV Shows.
    private var folders: CommandAction? {
        guard library.canShowFolders else { return nil }
        return MenuCommand.showFolders.row("folders", keywords: ["disk", "files"], checked: library.showsFolders) { [library] in
            library.toggleFolders()
        }
    }

    /// View › Poster Size: the grids' density.
    static var posterSize: CommandAction {
        let command = MenuCommand.posterSize
        return choosing("poster-size", command.title, list: command.title, symbol: command.symbol ?? "", keywords: ["bigger", "smaller", "density"], SettingsChoices.namedPosterSizes.map { name, size in
            CommandAction(id: name, title: name, symbol: "", checked: Preferences.shared.posterSize == size) {
                // A turn later, as View's: the bar closes first, and the grid is laid out again after.
                DispatchQueue.main.async { UserDefaults.standard.set(size, forKey: Preferences.Key.posterSize.rawValue) }
            }
        })
    }

    /// File › Downloads.
    private var downloadCommands: [CommandAction] {
        let library = library
        var rows: [CommandAction] = []
        if library.canPauseAll {
            rows.append(MenuCommand.pauseAll.row("pause-all", keywords: ["downloads"]) { library.pauseAll() })
        }
        if library.canResumeAll {
            rows.append(MenuCommand.resumeAll.row("resume-all", keywords: ["downloads"]) { library.resumeAll() })
        }
        if !library.shownDownloads.isEmpty {
            rows.append(MenuCommand.showDownloads.row("show-in-finder", keywords: ["downloads", "files", "reveal"]) {
                library.showDownloadsInFinder()
            })
        }
        return rows
    }

    /// The Downloads page's: its size menu's Pause All, Resume All and Show in Finder, keep rules turned off show by
    /// show, and Settings' Remove All, which asks first.
    private var downloadActions: [CommandAction] {
        let library = library
        var rows = downloadCommands
        if !library.keptShows.isEmpty {
            let title = DownloadRules.stopKeepingTitle
            rows.append(CommandAction(id: "stop-keeping", title: title, symbol: "minus.circle", keywords: ["downloads", "rule"], list: CommandList(title: title) {
                library.keptShows.map { rule in
                    CommandAction(id: rule.id, title: rule.show.name, symbol: "") {
                        Task { await library.keepNext(DownloadsView.show(rule), serverID: nil) }
                    }
                }
            }))
        }
        if !library.shownDownloads.isEmpty {
            let removeAll = CommandAction(id: "remove-all", title: "Remove All Downloads", symbol: "trash", keywords: ["delete"]) { library.removeAllDownloads() }
            rows.append(.confirming(removeAll, question: "Remove All Downloads?"))
        }
        return rows
    }

    /// A title Seerr found: Return opens its choices, each quality to request it in and its page. A movie is asked
    /// for at once, as a tile's Request is; a show opens its page to choose the seasons. One asked for already opens
    /// its page, saying how far along it is.
    static func seerrRow(_ title: SeerrTitle, library: LibraryModel) -> CommandAction {
        let open = CommandAction(id: "open", title: "Open Page", symbol: "") { library.path.append(.request(title)) }
        var row = CommandAction(
            id: "seerr-\(title.id)", title: title.title, symbol: title.mediaType == .movie ? "film" : "tv", art: title.stillURL ?? title.posterURL,
            run: open.run)
        guard [.notRequested, .declined].contains(title.status) else {
            row.detail = RequestRules.statusLabel(title.status) ?? "Requested"
            return row
        }
        row.detail = title.year.map(String.init)
        row.list = CommandList(title: title.title, flattens: false, prompt: "Search") {
            // What Seerr has, as Request's choices offer it: never a 4K there's no server for.
            let page = library.seerr.page(title)
            return page.picks.filter(\.open).map { pick in
                CommandAction(id: pick.id, title: Self.requestTitle(pick), detail: Self.requestDetail(pick), symbol: "") {
                    if title.mediaType == .tv { library.path.append(.request(title)) }
                    Task { await library.askForRequest(page, pick: pick) }
                }
            } + [open]
        }
        return row
    }

    /// "Request HD-1080p", or "Request in 4K" for a quality without profiles to choose.
    private static func requestTitle(_ pick: RequestPick) -> String {
        pick.profileID == nil ? "Request in \(pick.title)" : "Request \(pick.title)"
    }

    /// A profile's server, and Default for Seerr's own: "Bristol, Default".
    private static func requestDetail(_ pick: RequestPick) -> String? {
        pick.profileID == nil ? pick.detail : [pick.group ?? pick.quality.title, pick.detail].compactMap { $0 }.joined(separator: ", ")
    }

    /// A request page's own: Request in the quality chosen, the trailer, Trakt's Watchlist and Rate, Seerr's page, and
    /// Cancel Request, which asks first.
    private func requestActions(_ page: RequestPageModel) -> [CommandAction] {
        let library = library
        var rows: [CommandAction] = []
        let title = page.title
        if SeerrInLibrary.looks(title) {
            let way = RequestPagePresentation.way(to: title)
            rows.append(
                CommandAction(id: "go-to-title", title: way.title, symbol: way.symbol, keywords: ["play", "library"]) {
                    Task { await library.openSeerr(title) }
                })
        }
        if page.canRequest {
            rows.append(
                Self.choosing(
                    "request", "Request", list: "Request", symbol: "plus", keywords: [SeerrModel.secretKey, "download", "add", "hd", "uhd"],
                    page.picks.filter(\.open).map { pick in
                        CommandAction(id: pick.id, title: pick.title, detail: Self.requestDetail(pick), symbol: "", checked: page.firstPick == pick) {
                            Task { await library.askForRequest(page, pick: pick) }
                        }
                    }))
        }
        if let trailer = title.trailerURL {
            rows.append(CommandAction(id: "trailer", title: "Watch Trailer", symbol: "film", keywords: ["preview", "teaser"]) { NSWorkspace.shared.open(trailer) })
        }
        let onTrakt = TraktRules.title(title)
        for entry in TraktRules.requestEntries(watchlisted: library.trakt.onWatchlist(onTrakt)) {
            var row = CommandAction(
                id: "\(entry.base)", title: ItemMenuRule.title(entry), symbol: TouchItemMenu.symbol(entry),
                keywords: ["trakt"]
            ) { Task { await library.setTraktWatchlist(onTrakt, entry == .addToWatchlist) } }
            if entry == .rateOnTrakt {
                row.list = CommandList(title: row.title) { ItemMenu.ratings(onTrakt, library: library) }
            }
            rows.append(row)
        }
        if let url = page.seerrURL {
            rows.append(CommandAction(id: "open-in-seerr", title: "Open in Seerr", symbol: "arrow.up.forward.square", keywords: ["web", "browser"]) { NSWorkspace.shared.open(url) })
        }
        if page.canCancel {
            let cancel = CommandAction(id: "cancel-request", title: "Cancel Request", symbol: "xmark", keywords: [SeerrModel.secretKey, "remove"]) { Task { await library.cancelRequest(page) } }
            rows.append(.confirming(cancel, question: DestructiveWords.cancelRequest(title.title).title))
        }
        return rows
    }

    /// Explore's switch, with Seerr set up.
    private var exploreActions: [CommandAction] {
        guard library.hasSeerr else { return [] }
        let explore = library.explore
        let discover = explore.mode == .discover
        return [
            CommandAction(
                id: "explore-mode", title: discover ? "Show Library" : "Show Discover", symbol: discover ? "books.vertical" : "sparkles",
                keywords: ["explore", SeerrModel.secretKey, "library", "discover"]
            ) { explore.mode = discover ? .library : .discover }
        ]
    }

    private var requestsFilter: CommandAction {
        let requests = library.seerr
        return Self.choosing("filter", "Show", list: "Show", symbol: "line.3.horizontal.decrease", keywords: ["filter", "movies", "tv shows"], RequestsFilter.allCases.map { choice in
            CommandAction(id: choice.title, title: choice.title, symbol: "", checked: requests.requestsFilter == choice) { requests.requestsFilter = choice }
        })
    }

    /// Rows for anywhere, found by typing: Go's Back, who is using the app, servers, Poster Size, the window, each
    /// playlist, each library, Trakt and each Settings pane, which Settings opens on.
    private var global: [CommandAction] {
        let library = library
        var rows: [CommandAction] = []
        if library.hasSeerr {
            rows.append(MenuCommand.requests.row("requests", keywords: [SeerrModel.secretKey]) { library.openRequests() })
        }
        if let app, app.canGoBack {
            rows.append(MenuCommand.back.row("back", keywords: ["previous"]) { app.goBack() })
        }
        if let app, app.canRefresh {
            rows.append(MenuCommand.refresh.row("refresh", keywords: ["reload", "update"]) { app.refresh() })
        }
        let people = library.people
        if people.count > 1 {
            let command = MenuCommand.switchUser
            rows.append(Self.choosing("switch-user", command.title, list: command.title, symbol: command.symbol ?? "", keywords: ["profile", "account", "person"], people.map { name in
                CommandAction(id: name, title: name, symbol: "", checked: name == library.currentPerson) {
                    if name != library.currentPerson { Task { await library.switchUser(to: name) } }
                }
            }))
        }
        if let app, app.sheet == nil {
            let servers = ServersPane.servers(library.accounts)
            if servers.count == 1, let server = servers.first {
                rows.append(CommandAction(id: "add-user", title: "Add User…", symbol: "person.badge.plus", keywords: ["profile", "account", "sign in"]) {
                    Task { await app.addUser(to: server.id) }
                })
            } else if servers.count > 1 {
                rows.append(CommandAction(id: "add-user", title: "Add User", symbol: "person.badge.plus", keywords: ["profile", "account", "sign in"], list: CommandList(title: "Add User") {
                    servers.map { server in CommandAction(id: server.id, title: "\(server.name)…", symbol: "") { Task { await app.addUser(to: server.id) } } }
                }))
            }
            if app.canAddServer {
                rows.append(MenuCommand.addServer.row("add-server", keywords: ["jellyfin", "connect"]) { app.showAddServer() })
            }
        }
        if let app {
            var editHome = MenuCommand.editHome.row("edit-home", keywords: ["rows", "shelves", "arrange", "reorder", "customize"]) { app.settingsPane = .home }
            editHome.opensSettings = true
            rows.append(editHome)
            // A turn later: the bar has closed, and the toolbar's field can take the keys.
            rows.append(MenuCommand.search.row("search", keywords: ["find"]) {
                DispatchQueue.main.async { app.focusSearch() }
            })
            rows.append(MenuCommand.copyDiagnostics.row("copy-diagnostics", keywords: ["help", "bug", "log", "report"]) {
                Task { await app.copyDiagnostics() }
            })
            // The rest of the Help menu.
            rows.append(MenuCommand.help.row("help", keywords: ["guide", "manual", "documentation"]) {
                NSWorkspace.shared.open(KinofinInfo.helpURL)
            })
            rows.append(MenuCommand.sendFeedback.row("send-feedback", keywords: ["help", "mail", "contact", "support"]) {
                Task { await app.sendFeedback() }
            })
            rows.append(MenuCommand.reportBug.row("report-bug", keywords: ["help", "issue", "problem"]) {
                NSWorkspace.shared.open(KinofinInfo.reportBugURL)
            })
            rows.append(MenuCommand.privacy.row("privacy", keywords: ["help", "data", "tracking"]) {
                NSWorkspace.shared.open(KinofinInfo.privacyURL)
            })
            rows.append(
                MenuCommand.acknowledgements.row("acknowledgements", keywords: ["help", "licenses", "licences", "credits", "open source"]) {
                    AcknowledgementsWindow.show()
                })
            rows.append(MenuCommand.supportKinofin.row("support-kinofin", keywords: ["sponsor", "donate", "tip"]) {
                NSWorkspace.shared.open(KinofinInfo.sponsorURL)
            })
        }
        rows.append(Self.posterSize)
        // Away from their page they say what they are for: a downloaded title has a Show in Finder of its own.
        rows += downloadCommands.map { row in
            var row = row
            row.detail = SidebarItem.downloads.title
            return row
        }
        // The player on screen has a Full Screen of its own, and no sidebar.
        if library.activePlayer == nil || library.playerMinimized {
            if let folders { rows.append(folders) }
            let full = NSApp?.mainWindow?.styleMask.contains(.fullScreen) == true
            let fullScreen = full ? MenuCommand.exitFullScreen : .enterFullScreen
            rows.append(fullScreen.row("window-full-screen", keywords: ["fullscreen", "maximize", "window"]) {
                // A turn later, as the menu's: the bar has closed and the window is the key one again.
                DispatchQueue.main.async { NSApp?.mainWindow?.toggleFullScreen(nil) }
            })
            rows.append(MenuCommand.sidebar.row("sidebar", keywords: ["show", "hide"]) {
                DispatchQueue.main.async { NSApp?.sendAction(#selector(NSSplitViewController.toggleSidebar(_:)), to: nil, from: nil) }
            })
        }
        // Each playlist's Play and Shuffle, as its sidebar row's menu: not again on its own page, which has them.
        for playlist in library.playlists {
            let key = LibraryModel.key(playlist)
            if library.path.isEmpty, library.sidebar == .playlist(key) { continue }
            let name = library.playlistTitle(playlist)
            rows += [("Play", "play.fill", false), ("Shuffle", "shuffle", true)].map { verb, symbol, shuffled in
                CommandAction(id: "playlist-\(verb.lowercased())-\(key)", title: "\(verb) Playlist", detail: name, symbol: symbol) {
                    Task { await library.playPlaylist(key, shuffled: shuffled) }
                }
            }
        }
        // Each library, where the sidebar has a row for them.
        let libraries = library.libraries
        if libraries.isOffered {
            for section in libraries.sections {
                rows += section.libraries.map { copy in
                    CommandAction(id: "library-\(copy.serverID)-\(copy.item.id)", title: copy.item.name,
                        detail: section.title ?? "Library", symbol: ServerLibraries.symbol(copy.item.collectionType),
                        keywords: ["library"]) { library.show(.library(copy)) }
                }
            }
        }
        let trakt = library.trakt
        if trakt.signedIn {
            let words = DestructiveWords.signOutOfTrakt
            let signOut = CommandAction(
                id: "trakt-sign-out", title: String(words.title.dropLast()), detail: trakt.token?.username, symbol: "rectangle.portrait.and.arrow.right"
            ) { Task { await trakt.signOut() } }
            rows.append(.confirming(signOut, question: words.title, answerTitle: words.button))
        }
        if let app {
            rows += SettingsPane.allCases.map { pane in
                var row = CommandAction(
                    id: "settings-\(pane.rawValue)", title: "Settings", detail: pane.title, symbol: pane.symbol, keywords: pane.keywords
                ) { app.settingsPane = pane }
                row.opensSettings = true
                return row
            }
        }
        return rows
    }

    // MARK: Running a row

    /// Return runs the row; ⌘Return plays a title instead of opening it. An episode always plays, as Up Next's does.
    func run(_ row: CommandRow, play: Bool, openSettings: () -> Void) {
        switch row {
        case .action(let action) where action.list != nil:
            open(action)
            return
        case .action(let action):
            // Someone is there, as for a key: the bar's own rows (a speed, Skip Intro) skip the player's `perform`.
            library.activePlayer?.session.noteInput()
            action.run()
            if action.opensSettings { openSettings() }
        case .title(let item) where play || item.representative.type == .episode:
            Task { await library.play(item) }
        case .title(let item): library.open(item)
        case .goTo(let item, _): library.choose(item)
        case .openSettings: openSettings()
        case .showAll(let term):
            library.path = []
            library.search.text = term
        }
        library.commandBar = nil
    }
}
