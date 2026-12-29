#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI
import UIKit

/// Mark as Watched and Unwatched, undone the system's way: a shake on iPhone ("Undo Mark as Watched"), ⌘Z on an iPad's
/// keyboard. Redo comes back under the same name.
@MainActor enum TitleUndo {
    static func setPlayed(_ item: MergedItem, _ played: Bool, home: HomeModel, undo: UndoManager?, name: String? = nil) {
        let name = name ?? ItemMenuRule.title(played ? .markWatched : .markUnwatched)
        let undoing = undo.map { $0.isUndoing || $0.isRedoing } ?? false
        if let undo, undoing {
            register(item, played, home: home, undo: undo, name: name)
        }
        Task { [weak undo] in
            guard await home.markWatched(item, played), let undo else { return }
            // Only where the opposite mark puts back what was there (`TitleStateLog.canUndo`), as on the Mac.
            if !undoing, TitleStateLog.canUndo(item, marking: played) {
                register(item, played, home: home, undo: undo, name: name)
            }
        }
    }

    /// A season, or everything up to an episode, whose Undo puts every place back too. There to undo at once: sending them
    /// all takes a while. `undoing`: a mark made then.
    static func mark(_ mark: EpisodesMark, undoing made: Date? = nil, home: HomeModel, undo: UndoManager?) {
        let now = Date()
        if let undo {
            register(mark.title, home: home, undo: undo) { [weak undo] home in
                Self.mark(mark, undoing: made == nil ? now : nil, home: home, undo: undo)
            }
        }
        Task { await home.mark(mark, at: now, undoing: made) }
    }

    private static func register(_ item: MergedItem, _ played: Bool, home: HomeModel, undo: UndoManager, name: String) {
        register(name, home: home, undo: undo) { [weak undo] home in setPlayed(item, !played, home: home, undo: undo, name: name) }
    }

    private static func register(_ name: String, home: HomeModel, undo: UndoManager, opposite: @escaping @MainActor (HomeModel) -> Void) {
        let people = GridRules.accountIDs(home.servers)
        undo.registerUndo(withTarget: home) { home in
            // Somebody else is in use by now: it would change what they have watched.
            if GridRules.accountIDs(home.servers) == people { opposite(home) }
        }
        undo.setActionName(name)
        ShakeTaker.shared.takeShakes()
    }
}

/// The system asks "Undo Mark as Watched?" of a shake only where something is the first responder, and on a page without
/// a text field nothing is. This view is, once there is something to undo, and leaves a field in use alone. An iPad's ⌘Z
/// needs none.
private final class ShakeTaker: UIView {
    static let shared = ShakeTaker()
    override var canBecomeFirstResponder: Bool { true }
    /// Nothing where the on-screen keyboard would be, as in the player (`PlayerKeys`): iOS 27.2 showed it with every
    /// menu.
    override var inputView: UIView? { nothing }
    private let nothing = UIView()

    func takeShakes() {
        guard UIDevice.current.userInterfaceIdiom == .phone,
            let window = UIApplication.shared.connectedScenes.lazy.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first,
            !Self.isTyping(in: window) else { return }
        window.insertSubview(self, at: 0)
        becomeFirstResponder()
    }

    private static func isTyping(in view: UIView) -> Bool { view.isFirstResponder || view.subviews.contains(where: isTyping) }
}

/// The preview keeps the artwork's corner radius as the system lifts it from the shelf.
/// A held title's preview: its picture, title, one line of facts and three of description, the same on every screen.
extension ItemMenuPreview {
    init(request: URLRequest?, item: MergedItem, title: String, landscape: Bool = false) {
        let base = item.representative
        // A show's runtime is one episode's: left out, as Home's spotlight does.
        let length = base.type == .series ? nil : base.runTimeTicks.map(EpisodeLabels.runtime)
        self.init(request: request, symbol: PlaylistRules.symbol(for: item), landscape: landscape, title: title, overview: base.overview,
            metadata: MetadataLine([base.genres?.first, base.productionYear.map(String.init), length]))
    }
}

struct ItemMenuPreview: View {
    let request: URLRequest?
    var symbol: String? = nil
    var landscape = false
    var title = ""
    var detail: String? = nil
    var overview: String? = nil
    /// Hide Spoilers: the still under its blur and eye, as on the tile, and no synopsis. Under a poster, `overview` "" does
    /// the second alone.
    var hidden = false
    var store: DownloadStore? = nil
    var localItem: BaseItem? = nil
    var metadata: MetadataLine? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            picture
                // Less where the largest text needs the room: the system shrinks a tall card, and cut the words.
                .frame(idealHeight: landscape ? 180 : 300, maxHeight: landscape ? 180 : 300)
                .spoilerHidden(hidden)
                .clipped()
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                if detail == nil, let metadata, metadata.parts.count > 2 {
                    FactRun(parts: metadata.parts).font(.subheadline).foregroundStyle(.secondary)
                } else if let detail = detail ?? metadata?.text, !detail.isEmpty {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                if !hidden, let overview, !overview.isEmpty {
                    Text(overview).font(.subheadline).lineLimit(3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(12)
        }
        .frame(idealWidth: landscape ? 320 : 220, maxWidth: landscape ? 320 : 220)
        .background(Color(.secondarySystemBackground))
        .clipShape(.rect(cornerRadius: Artwork.cornerRadius))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var picture: some View {
        if let store {
            DownloadArtwork(item: localItem, title: title, landscape: landscape, store: store)
        } else {
            // Larger than the tile, so its cover may have to come first: until then the card shows the tile's.
            HomePicture(request: request, keepsUntilReplaced: true, artwork: .thumbnail(title: title), fallbackSymbol: symbol)
        }
    }
}

/// A title's touch-and-hold menu, the same on every tile that shows a library item (`TouchItemMenu`, place `.tile`):
/// play, what the person keeps about it, then what takes away, each entry only when it applies.
struct ItemContextMenu: ViewModifier {
    let item: MergedItem?
    var targets: [RemoteTarget] = []
    /// Play and Resume, here or on a device; the host may say where it went (Home's "Playing on").
    let play: @MainActor (MergedItem, RemoteTarget?) -> Void
    /// Play from Beginning, from the start; by default where Play would play.
    var playFromStart: (@MainActor (MergedItem) -> Void)? = nil
    /// This device in Play On, on a page where the copy or tracks may have been chosen.
    var playHere: (@MainActor (MergedItem) -> Void)? = nil
    /// Go to Show, and Open where a tap plays.
    var open: (@MainActor (MergedItem) -> Void)? = nil
    /// Continue Watching, whose tap plays: Open goes to the title's page instead.
    var offersOpen = false
    /// An episode's Go to Show, off on its own show's page.
    var opensShow = true
    /// A playlist's own row: Remove from Playlist; true once the server has taken it out.
    var removeFromPlaylist: (@MainActor () async -> Bool)? = nil
    var preview: ItemMenuPreview? = nil
    /// A Trakt Watchlist title no server has: its menu is Remove from Trakt Watchlist alone.
    var watchlistTitle: TraktTitle? = nil
    /// An episode's, on its show's page: everything up to it. Asked for only once the menu opens.
    var mark: (@MainActor () -> EpisodesMark?)? = nil

    @Environment(HomeModel.self) private var home: HomeModel?
    @Environment(LibraryBrowseModel.self) private var library: LibraryBrowseModel?
    @Environment(\.playNotices) private var playNotices
    @Environment(\.openURL) private var openURL
    @State private var naming: MergedItem?
    @State private var failure: MenuFailure?
    @State private var removed = 0
    @State private var storageWarning: DownloadStorageWarning?
    @State private var retryDownload: (() -> Void)?
    @State private var question: DestructiveQuestion?

    func body(content: Content) -> some View {
        // Not a Group: a tile has to be one view for certain, or a lazy grid or list makes them all to count them.
        ZStack {
            if let card = previewCard {
                content.holdHaptic().contextMenu { menu } preview: {
                    card.onTapGesture {
                        if let item, let open { open(item) }
                        else if let watchlistTitle { openURL(watchlistTitle.webURL) }
                    }
                }
            } else {
                content.holdHaptic().contextMenu { menu }
            }
        }
        // The prompts exist only while one is up. Attached to every tile of a grid they were built for each
        // tile scrolled in (a profile on the phone showed them, and the menu's entries, in every tile's body).
        .background {
            if naming != nil || storageWarning != nil || question != nil || failure != nil || retryDownload != nil {
                Color.clear
                    .newPlaylistAlert(for: $naming) { name, item in
                        guard let library else { return }
                        Task {
                            let made = await library.createPlaylist(named: name, with: item, failing: home?.failingIDs ?? [])
                            if made { playNotices?.show(PlayNotice(.added, to: name)) } else { failure = .playlist }
                        }
                    }
                    .downloadStorageAlert($storageWarning)
                    .retryTitleDownload($retryDownload)
                    .asksFirst($question)
                    // Said in words too: a buzz alone is missed with haptics off, and an iPad has none.
                    .alert(failure?.title ?? "", isPresented: Binding(presence: $failure),
                        presenting: failure) { _ in Button("OK", role: .cancel) {} } message: { Text($0.message) }
            }
        }
        .task(id: item?.id) {
            // Add to Playlist lists the playlists, asked for once a launch.
            guard let item, ItemMenuRule.playlistTypes.contains(item.representative.type) else { return }
            await library?.loadPlaylistsOnce(failing: home?.failingIDs ?? [])
        }
        // The menu plays its own feedback on a choice; only what came of it later buzzes.
        .touchHaptic(.error, trigger: failure) { _, new in new != nil }
        .touchHaptic(.error, trigger: retryDownload != nil) { _, new in new }
        // A confirmed Remove Download warns, as Downloads does.
        .touchHaptic(.warning, trigger: removed)
    }

    /// The entries are their own view, so what they read (watched state, downloads, Trakt, playlists) redraws the
    /// menu and not the tile under it.
    private var menu: ItemMenuItems {
        ItemMenuItems(item: item, targets: targets, play: play, playFromStart: playFromStart, playHere: playHere,
            open: open, offersOpen: offersOpen,
            opensShow: opensShow, removeFromPlaylist: removeFromPlaylist, hasPreview: preview != nil, watchlistTitle: watchlistTitle, mark: mark,
            naming: $naming, failure: $failure, removed: $removed, storageWarning: $storageWarning,
            retryDownload: $retryDownload, question: $question)
    }

    private var previewCard: ItemMenuPreview? {
        guard var preview else { return nil }
        if let base = item?.representative {
            preview.metadata = preview.metadata ?? MetadataLine([
                base.genres?.first, base.productionYear.map(String.init),
                base.type == .series ? nil : base.runTimeTicks.map(EpisodeLabels.runtime),
            ])
            preview.overview = preview.overview ?? base.overview
        }
        return preview
    }
}

struct RemoveFromContinueWatchingButton: View {
    let item: MergedItem
    @Environment(HomeModel.self) private var home: HomeModel?

    var body: some View {
        Button(TouchItemMenu.removeFromContinueWatchingTitle, systemImage: "minus.circle") {
            Task { await home?.removeFromContinueWatching(item) }
        }
    }
}

/// Every Play On menu's devices: named, and greyed when one can't be sent a title, as the Play On sheet has them.
struct PlayOnTargets: View {
    @Environment(RemoteModel.self) private var remote: RemoteModel?
    let targets: [RemoteTarget]
    let play: @MainActor (RemoteTarget) -> Void

    var body: some View {
        ForEach(targets) { target in
            Button(remote.map { DeviceSheetPresentation.name(for: target, among: $0.devices) } ?? target.name,
                systemImage: DestinationPresentation.glyph(for: target.kind)) { play(target) }
                .disabled(!target.takesTitles)
        }
    }
}

/// What the touch-and-hold menu lists and does; `ItemContextMenu` holds what outlives the menu (its prompts).
struct ItemMenuItems: View {
    let item: MergedItem?
    var targets: [RemoteTarget] = []
    let play: @MainActor (MergedItem, RemoteTarget?) -> Void
    var playFromStart: (@MainActor (MergedItem) -> Void)? = nil
    var playHere: (@MainActor (MergedItem) -> Void)? = nil
    var open: (@MainActor (MergedItem) -> Void)? = nil
    var offersOpen = false
    var opensShow = true
    var removeFromPlaylist: (@MainActor () async -> Bool)? = nil
    var hasPreview = false
    var watchlistTitle: TraktTitle? = nil
    var mark: (@MainActor () -> EpisodesMark?)? = nil
    @Binding var naming: MergedItem?
    @Binding var failure: MenuFailure?
    @Binding var removed: Int
    @Binding var storageWarning: DownloadStorageWarning?
    @Binding var retryDownload: (() -> Void)?
    @Binding var question: DestructiveQuestion?

    // The app supplies Home to all live menus, including the player. Galleries have no server actions.
    @Environment(HomeModel.self) private var home: HomeModel?
    @Environment(TraktModel.self) private var trakt: TraktModel?
    @Environment(TouchDownloads.self) private var downloads: TouchDownloads?
    @Environment(LibraryBrowseModel.self) private var library: LibraryBrowseModel?
    @Environment(RemoteModel.self) private var remote: RemoteModel?
    @Environment(\.playNotices) private var playNotices
    @Environment(\.playFrom) private var playFrom
    @Environment(\.undoManager) private var undo

    var body: some View { items }

    private func facts(_ item: MergedItem) -> TouchItemMenu.Facts {
        var facts = TouchItemMenu.Facts(inPlaylist: removeFromPlaylist != nil, watchlisted: trakt?.onWatchlist(item),
            download: downloads?.downloadOffer(item), opensShow: opensShow && open != nil, mark: mark?(),
            // Not one still being asked at launch: nothing says yet that it is away.
            away: Reachability.dimmed(item, down: home.map { $0.failingIDs.subtracting($0.health.pending) } ?? [], saved: downloads?.savedIDs ?? []))
        facts.underWay = PageRules.resumes(item, home: home?.projectedSnapshot)
        // With its servers away it is queued by its file's details kept here: without them there is nothing to offer.
        if facts.away, facts.download == .available, queuedCopy(item) == nil { facts.download = nil }
        return facts
    }

    @ViewBuilder private var items: some View {
        if let item {
            let item = home?.projectWatched(item) ?? item
            let groups = TouchItemMenu.groups(for: item, place: .tile, facts: facts(item))
            ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                Section {
                    if group.kind == .play {
                        // Not where the tile is already on its own page (a title page's episodes): there `open` plays.
                        // Nor beside Go to Show, which opens the same page and says which.
                        if offersOpen || hasPreview, opensShow, let open, !groups.contains(where: { $0.entries.contains(.goToShow) }) {
                            Button("Open", systemImage: TouchItemMenu.openSymbol) { open(item) }
                        }
                        // The most used first (guidelines, context menus): Play On after the plays, not before them.
                        let slot = TouchItemMenu.playOnSlot(in: group.entries)
                        ForEach(group.entries.prefix(slot), id: \.self) { entry($0, item: item) }
                        if !targets.isEmpty, !group.entries.isEmpty {
                            Menu("Play On", systemImage: "play.tv") {
                                // This device first, as the title page's Play menu lists it, whichever device is chosen.
                                if let remote, let here = remote.deviceRows(source: nil,
                                    idiom: DeviceIdiom.current).first(where: { $0.destination == .phone }) {
                                    Button(here.name, systemImage: here.glyph) {
                                        if let playHere { playHere(item) } else { remote.playHere(item, nil, nil, nil, playFrom) }
                                    }
                                }
                                PlayOnTargets(targets: targets) { play(item, $0) }
                            }
                        }
                        ForEach(group.entries.dropFirst(slot), id: \.self) { entry($0, item: item) }
                        if TouchItemMenu.resumeCopy(for: item) != nil {
                            RemoveFromContinueWatchingButton(item: item)
                        }
                    } else {
                        ForEach(group.entries, id: \.self) { entry($0, item: item) }
                    }
                }
            }
        } else if let watchlistTitle, trakt?.signedIn == true {
            Button(ItemMenuRule.title(.removeFromWatchlist), systemImage: TouchItemMenu.symbol(.removeFromWatchlist)) {
                Task { if let reason = await trakt?.setWatchlist(watchlistTitle, false) { failure = .trakt(reason) } }
            }
        }
    }

    @ViewBuilder private func entry(_ entry: ItemMenuEntry, item: MergedItem) -> some View {
        let title = TouchItemMenu.title(entry)
        if entry == .addToPlaylist {
            AddToPlaylistMenu(rows: library?.playlistRows(for: item) ?? [], newPlaylist: { naming = item }) { row in
                Task {
                    let done = await library?.add(row) ?? .failed
                    playNotices?.show(PlayNotice(done, to: row.title))
                    if done == .failed { failure = .playlist }
                }
            }
        } else {
            // Stop Download is red here as in Downloads; the shared isDestructive (the Mac's) leaves it plain.
            Button(title, systemImage: TouchItemMenu.symbol(entry), role: entry.isDestructive || entry == .stopDownload ? .destructive : nil) { run(entry, item: item) }
                // The system takes any checkmark symbol in a menu for a chosen row: VoiceOver said "selected, Mark as Watched".
                .accessibilityRemoveTraits(.isSelected)
        }
    }

    private func run(_ entry: ItemMenuEntry, item: MergedItem) {
        runTitleMenuEntry(entry, item: item, home: home, trakt: trakt, downloads: downloads, undo: undo, question: $question,
            play: { fromBeginning in
                if fromBeginning { start(item) } else { play(item, nil) }
            }, download: { Task { await download(item) } }, openShow: { open?($0) },
            removeFromPlaylist: removeFromPlaylist, didRemove: { removed += 1 },
            traktFailed: { if let reason = $0 { failure = .trakt(reason) } },
            playlistRemovalFailed: { failure = .playlistRemove })
    }

    private func start(_ item: MergedItem) {
        if let playFromStart { return playFromStart(item) }
        if let remote { playNotices?.show(remote.playNotice(for: nil)) }
        Task { await remote?.playFromLibrary(item, startPositionTicks: 0, playFrom: playFrom) }
    }

    private func queuedCopy(_ item: MergedItem) -> (item: BaseItem, serverID: String, source: MediaSource)? {
        guard let home else { return nil }
        return downloads?.queuedCopy(of: item, saved: home.titlePages.saved, signedOut: home.signedOutIDs,
            prefer: CopyRule.playFromServer())
    }

    private func download(_ item: MergedItem) async {
        guard let downloads, let home else { return }
        let servers = home.servers
        let found = await downloads.downloadCopy(of: item, prefer: CopyRule.playFromServer(),
            excluding: home.failingIDs.union(downloads.forbiddenServers), servers: servers)
        guard let copy = found ?? queuedCopy(item) else {
            retryDownload = { Task { await download(item) } }
            return
        }
        downloads.startChecked([copy.item], serverID: copy.serverID, asked: servers, source: copy.source,
            away: found == nil, warning: $storageWarning)
        if storageWarning == nil, let issue = downloads.issue { failure = .download(issue, title: downloads.issueTitle) }
    }
}

/// The tile and page supply the playback destination, download picker and presentation callbacks they know about.
@MainActor func runTitleMenuEntry(
    _ entry: ItemMenuEntry, item: MergedItem, home: HomeModel?, trakt: TraktModel?, downloads: TouchDownloads?,
    undo: UndoManager?, question: Binding<DestructiveQuestion?>, play: @escaping @MainActor (Bool) -> Void,
    download: @escaping @MainActor () -> Void, openShow: @escaping @MainActor (MergedItem) -> Void = { _ in },
    openWeb: @escaping @MainActor () -> Void = {}, trailer: @escaping @MainActor () -> Void = {},
    tracksChanged: @escaping @MainActor () -> Void = {}, removeFromPlaylist: (@MainActor () async -> Bool)? = nil,
    didRemove: @escaping @MainActor () -> Void, traktFailed: @escaping @MainActor (TraktChangeFailure?) -> Void,
    playlistRemovalFailed: @escaping @MainActor () -> Void = {}
) {
    var words: DestructiveWords?
    let action: @MainActor () -> Void
    switch entry {
    case .play, .resume, .playFromBeginning: action = { play(entry == .playFromBeginning) }
    case .addFavorite, .removeFavorite:
        action = { Task { await home?.change(item, favorite: entry == .addFavorite) } }
    case .markWatched, .markUnwatched:
        guard let home else { return }
        // Undoable by a shake, named for what it did; the page shows each way at once.
        action = { TitleUndo.setPlayed(item, entry == .markWatched, home: home, undo: undo) }
    case .markEpisodes(let mark):
        guard let home else { return }
        action = { TitleUndo.mark(mark, home: home, undo: undo) }
    case .addToWatchlist, .removeFromWatchlist:
        action = { Task { traktFailed(await trakt?.setWatchlist(item, entry == .addToWatchlist)) } }
    case .download: action = download
    case .downloadNext: action = { if let downloads { downloads.downloadNext(downloads.held(item).map(\.id)) } }
    case .removeDownload, .stopDownload:
        guard let downloads else { return }
        // Every server's copy: one left behind would keep the title downloaded.
        let found = downloads.held(item)
        guard !found.isEmpty else { return }
        let name = item.representative.name
        words = entry == .removeDownload && found.contains { $0.state == .done }
            ? .delete(name, device: DeviceIdiom.current.name) : .stop(name)
        action = {
            didRemove()
            for row in found { downloads.remove(row.id) }
        }
    case .removeFromPlaylist:
        guard let removeFromPlaylist else { return }
        words = .removeFromPlaylist(item.representative.name)
        action = {
            didRemove()
            Task { if !(await removeFromPlaylist()) { playlistRemovalFailed() } }
        }
    case .forgetTracks:
        action = {
            Preferences.shared.forgetTracks(forShows: ItemMenuRule.showKeys(item))
            tracksChanged()
        }
    case .goToShow: action = { if let show = PageRules.show(from: item) { openShow(show) } }
    case .openInJellyfin: action = openWeb
    case .trailer: action = trailer
    default: return
    }

    DestructiveQuestion.perform(entry, question: question, words: words, action: action)
}

/// A menu action that failed once the menu had closed: an alert, as the title page's.
struct MenuFailure: Equatable {
    let title: String
    let message: String
    static let playlist = MenuFailure(title: PagePresentation.playlistFailure, message: PagePresentation.playlistFailureMessage)
    static let playlistRemove = MenuFailure(title: "Couldn’t Remove from Playlist", message: PagePresentation.playlistRefusedMessage)
    static func trakt(_ reason: TraktChangeFailure) -> MenuFailure {
        MenuFailure(title: TraktChangeFailure.title, message: reason.message)
    }
    static func download(_ issue: String, title: String) -> MenuFailure {
        MenuFailure(title: title, message: issue)
    }
}

/// Add to Playlist's one submenu: New Playlist… first, then the playlists on a server that has the title.
struct AddToPlaylistMenu: View {
    let rows: [PagePlaylistRow]
    let newPlaylist: @MainActor () -> Void
    let add: @MainActor (PagePlaylistRow) -> Void
    var body: some View {
        Menu(TouchItemMenu.title(.addToPlaylist), systemImage: TouchItemMenu.symbol(.addToPlaylist)) {
            Section { Button("New Playlist…", systemImage: "plus", action: newPlaylist) }
            Section { ForEach(rows) { row in Button(row.title) { add(row) } } }
        }
    }
}

extension PlayNotice {
    /// What came of Add to Playlist, at the foot of the page, which shows nothing of it itself. A failure has its alert.
    init?(_ done: PlaylistAdd, to playlist: String) {
        guard done != .failed else { return nil }
        text = done.words(playlist.trimmingCharacters(in: .whitespacesAndNewlines)); symbol = "text.badge.checkmark"
    }
    /// Remove When Watched took a download as its player closed.
    init(removed item: BaseItem) { text = "Removed \(DownloadRules.name(item))"; symbol = "trash" }
}

/// New Playlist…: the system's alert with a text field; Create stays off until there's a name.
private struct NewPlaylistAlert: ViewModifier {
    @Binding var item: MergedItem?
    let create: @MainActor (String, MergedItem) -> Void
    @State private var name = ""
    func body(content: Content) -> some View {
        content.alert("New Playlist", isPresented: Binding(presence: $item)) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) { name = "" }
            Button("Create") {
                if let item { create(name, item) }
                name = ""
            }
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            if let item { Text("\(item.title) will be its first item.") }
        }
    }
}

extension View {
    func retryTitleDownload(_ retry: Binding<(() -> Void)?>) -> some View {
        alert(TouchDownloads.cantStart, item: retry) { tryAgain in
            Button("Try Again", action: tryAgain)
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Check the connection and try again.") }
    }

    func newPlaylistAlert(for item: Binding<MergedItem?>, create: @escaping @MainActor (String, MergedItem) -> Void) -> some View {
        modifier(NewPlaylistAlert(item: item, create: create))
    }

    /// The title's touch-and-hold menu; see `ItemContextMenu`.
    func itemMenu(_ item: MergedItem?, targets: [RemoteTarget] = [], play: @escaping @MainActor (MergedItem, RemoteTarget?) -> Void,
        playFromStart: (@MainActor (MergedItem) -> Void)? = nil, playHere: (@MainActor (MergedItem) -> Void)? = nil,
        open: (@MainActor (MergedItem) -> Void)? = nil, offersOpen: Bool = false,
        opensShow: Bool = true, removeFromPlaylist: (@MainActor () async -> Bool)? = nil, preview: ItemMenuPreview? = nil,
        watchlistTitle: TraktTitle? = nil, mark: (@MainActor () -> EpisodesMark?)? = nil) -> some View {
        modifier(ItemContextMenu(item: item, targets: targets, play: play, playFromStart: playFromStart, playHere: playHere,
            open: open, offersOpen: offersOpen,
            opensShow: opensShow, removeFromPlaylist: removeFromPlaylist, preview: preview, watchlistTitle: watchlistTitle, mark: mark))
    }
}
extension View {
    func watchedFailureAlert(_ home: HomeModel?, active: Bool = true) -> some View {
        let issue = home?.watchedIssue
        return alert(home?.watchedIssueTitle ?? "", isPresented: Binding(
            get: { active && issue != nil }, set: { if !$0 && active { home?.watchedIssue = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(issue ?? "")
        }
        // A failure in an alert buzzes, as Seerr's refusals do; only where this alert is the one shown.
        .touchHaptic(.error, trigger: issue) { _, new in active && new != nil }
    }
}

#endif
