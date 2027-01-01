import Foundation
import KinofinKit

/// Several episodes marked in one go: a season, or an episode and all before it (`PageRules.mark`).
public struct EpisodesMark: Hashable, Sendable {
    public let title: String
    /// What it reaches, for the Mac's card: "Season 2, 10 episodes".
    public let detail: String
    public let played: Bool
    /// As the page shows them, places and dates too: what Undo goes back to.
    public let episodes: [MergedItem]

    /// Not every episode's every fact, each time a menu draws.
    public func hash(into hasher: inout Hasher) { hasher.combine(title); hasher.combine(detail) }
}

/// One entry of a title's menu, on the Mac and the phone alike.
public enum ItemMenuEntry: Hashable, Sendable {
    case play, shuffle, resume, playFromBeginning, playFrom([PlayableCopy]), trailer, openWith
    case markWatched, markUnwatched, markEpisodes(EpisodesMark), addFavorite, removeFavorite, forgetTracks, addToPlaylist, removeFromPlaylist
    case addToWatchlist, removeFromWatchlist, rateOnTrakt
    case goToShow, getInfo, openInJellyfin
    case download([PlayableCopy]), pauseDownload, resumeDownload, stopDownload, removeDownload, showInFinder, downloadNow
    case downloadNext

    /// The entry without its copies or episodes, for leaving one out.
    public var base: ItemMenuEntry {
        if case .markEpisodes = self { return .markEpisodes(EpisodesMark(title: "", detail: "", played: true, episodes: [])) }
        if case .playFrom = self { return .playFrom([]) }
        if case .download = self { return .download([]) }
        return self
    }

    /// Takes something away the person made: listed last, in red.
    public var isDestructive: Bool { self == .removeFromPlaylist || self == .removeDownload }

    public var asksFirst: Bool {
        switch self {
        case .forgetTracks, .stopDownload, .removeDownload, .removeFromPlaylist: true
        default: false
        }
    }
}

/// What the menus offer for a title's download: Download, or what can be done with the one there is.
public enum DownloadOffer: Hashable, Sendable {
    case available
    /// `next`: Download Next does something for it (`DownloadRules.offersDownloadNext`).
    case existing(DownloadState, next: Bool = false)
}

/// The rules both apps' title menus are built from: each entry's name, and which entries a title has.
public enum ItemMenuRule {
    /// The entry's name in every menu: right-click, ⋯ and the menu bar's Title menu.
    public static func title(_ entry: ItemMenuEntry) -> String {
        switch entry {
        case .play: "Play"
        case .shuffle: "Shuffle"
        case .resume: "Resume"
        case .playFromBeginning: "Play from Beginning"
        case .playFrom: "Play From"
        case .trailer: "Watch Trailer"
        case .openWith: "Open With"
        case .markWatched: "Mark as Watched"
        case .markUnwatched: "Mark as Unwatched"
        case .markEpisodes(let mark): mark.title
        case .addFavorite: "Add to Favorites"
        case .removeFavorite: "Remove from Favorites"
        case .forgetTracks: "Forget Track Choices for This Show"
        case .addToPlaylist: "Add to Playlist"
        case .removeFromPlaylist: "Remove from Playlist"
        case .addToWatchlist: "Add to Watchlist"
        case .removeFromWatchlist: "Remove from Watchlist"
        case .rateOnTrakt: "Rate"
        case .goToShow: "Go to Show"
        case .getInfo: "Get Info"
        case .openInJellyfin: "Open in Jellyfin"
        case .download: "Download"
        case .pauseDownload: "Pause Download"
        case .resumeDownload: "Resume Download"
        case .stopDownload: "Stop Download"
        case .removeDownload: "Remove Download"
        case .showInFinder: "Show in Finder"
        case .downloadNow: "Download Now"
        case .downloadNext: "Download Next"
        }
    }

    public enum Trailer: Equatable, Sendable {
        case local(MergedItem)
        case web(URL)
    }

    public static func trailer(for item: MergedItem, extras: [MergedItem]) -> Trailer? {
        if let local = extras.first(where: { $0.representative.type == .trailer }) { return .local(local) }
        return trailerURL(item).map(Trailer.web)
    }

    /// The first trailer that is a web page. The URL is the server's metadata: anything else (a file, another app's
    /// scheme) is never handed to the system.
    public static func trailerURL(_ item: MergedItem) -> URL? {
        item.copies.lazy.compactMap { $0.item.remoteTrailers }.joined().lazy
            .compactMap { $0.url.flatMap(URL.init(string:)) }
            .first { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
    }

    /// What a playlist can hold: titles, not collections, people or folders.
    public static let playlistTypes: Set<ItemKind> = [.movie, .series, .season, .episode, .video, .musicVideo]

    /// A show's keys for what its episodes remember, on every server that holds it.
    public static func showKeys(_ item: MergedItem) -> [String] {
        item.copies.map { SubtitleSync.key(serverID: $0.serverID, seriesID: $0.item.id, itemID: $0.item.id) }
    }

    /// What can be done with a download in each state.
    public static func downloadEntries(_ offer: DownloadOffer, copies: [PlayableCopy]) -> [ItemMenuEntry] {
        switch offer {
        case .available: [.download(copies)]
        case .existing(.done, _): [.showInFinder, .removeDownload]
        case .existing(.paused, _): [.resumeDownload, .stopDownload]
        // What arrived of a file the server stopped is kept: Resume asks for the rest once the server has it again.
        case .existing(let state, _) where state.isStopped: [.resumeDownload, .removeDownload]
        case .existing(let state, let next):
            (DownloadRules.offersDownloadNow(state) ? [.downloadNow] : []) + (next ? [.downloadNext] : [])
                + [.pauseDownload, .stopDownload]
        }
    }

    /// The Mac's menu, in its groups. `remembersTracks`: a show whose episodes had tracks picked
    /// (`Preferences.tracks(forShow:)`). `underWay`: a show with an episode under way
    /// (`PageRules.resumes`). `inPlaylist`: the menu of a playlist's own entry, on its page. `watchlisted`: whether the
    /// title is on the Trakt watchlist; nil leaves Trakt out (not signed in, or a title Trakt can't take).
    /// `download`: what can be done about its download; nil, nothing (a show, a server that refuses). `mark`: the season on
    /// a show's page, or everything up to one of its episodes there.
    public static func entries(
        for item: MergedItem, copies: [PlayableCopy], hasTrailer: Bool, omit: Set<ItemMenuEntry>, remembersTracks: Bool = false,
        inPlaylist: Bool = false, watchlisted: Bool? = nil, download: DownloadOffer? = nil, underWay: Bool = false,
        onPage: Bool = false, mark: EpisodesMark? = nil
    ) -> [[ItemMenuEntry]] {
        let type = item.representative.type
        // A channel has no file, no page and nothing to have watched.
        if type == .channel {
            return [[.play], [item.isFavorite ? .removeFavorite : .addFavorite]]
                .map { $0.filter { !omit.contains($0) } }.filter { !$0.isEmpty }
        }
        var play: [ItemMenuEntry] = type == .series ? [underWay ? .resume : .play]
            : item.resumeTicks == nil ? [.play] : [.resume, .playFromBeginning]
        if type == .series {
            if onPage { play.append(.playFromBeginning) }
            play.append(.shuffle)
        }
        if copies.count > 1 { play.append(.playFrom(copies)) }
        if hasTrailer { play.append(.trailer) }
        if type != .series { play.append(.openWith) }
        // A collection has no file of its own to open: its films play in order, or shuffled.
        if type == .boxSet { play = [.play, .shuffle] }
        // Nor has a playlist, which plays once there is something in it.
        if type == .playlist { play = item.representative.childCount == 0 ? [] : [.play, .shuffle] }
        var state: [ItemMenuEntry] = [item.isPlayed ? .markUnwatched : .markWatched] + [mark.map(ItemMenuEntry.markEpisodes)].compactMap(\.self)
            + [item.isFavorite ? .removeFavorite : .addFavorite]
        if playlistTypes.contains(type) { state.append(.addToPlaylist) }
        if remembersTracks && type == .series { state.append(.forgetTracks) }
        // Copy Link and Share went (owner, 2026-12-05): Shortcuts has its own actions, and a link to a home server is
        // no use to anyone without an account on it, as Open in Jellyfin already is to the owner.
        let info: [ItemMenuEntry] = (type == .episode ? [.goToShow] : []) + [.getInfo, .openInJellyfin]
        let trakt: [ItemMenuEntry] = watchlisted.map { [$0 ? .removeFromWatchlist : .addToWatchlist, .rateOnTrakt] } ?? []
        let downloads = download.map { downloadEntries($0, copies: copies) } ?? []
        return [play, downloads, state, inPlaylist ? [.removeFromPlaylist] : [], trakt, info]
            .map { $0.filter { !omit.contains($0.base) } }
            .filter { !$0.isEmpty }
    }
}

/// One group of a phone's title menu, set apart from the next by a separator.
public struct ItemMenuGroup: Equatable, Sendable {
    /// Playing it; what the person keeps about it; the rarer facts and links (a page's More only); what takes away.
    public enum Kind: Sendable { case play, state, lists, info, destructive }
    public let kind: Kind
    public let entries: [ItemMenuEntry]
    public init(_ kind: Kind, _ entries: [ItemMenuEntry]) { self.kind = kind; self.entries = entries }
}

/// The phone's and iPad's title menu, built from the Mac's (`ItemMenuRule.entries`): the same entries under the same
/// conditions, grouped the iOS way. A touch-and-hold on a tile gets the frequent ones in at most three groups (play,
/// state, destructive); a page's More gets all of them, the rarer ones in a group of their own before the destructive.
public enum TouchItemMenu {
    public enum Place: Sendable { case tile, page }

    /// What the menu can't see on the title itself. `watchlisted`: nil when Trakt can't take the title (signed out, an
    /// episode, no outside IDs). `download`: nil when there's no file to fetch or the server refuses. `opensShow`: an
    /// episode's Go to Show, where its show isn't already the page. `hasWeb`: Open in Jellyfin has an address.
    public struct Facts: Equatable, Sendable {
        public var inPlaylist = false
        public var watchlisted: Bool?
        public var download: DownloadOffer?
        public var remembersTracks = false
        public var hasTrailer = false
        public var hasWeb = true
        public var opensShow = false
        public var showsFavoriteButton = false
        public var showsDownloadButton = false
        /// A show with an episode under way (`PageRules.resumes`).
        public var underWay = false
        /// Beside Mark as Watched: the season on a show's page, or everything up to one of its episodes there.
        public var mark: EpisodesMark?
        /// Its servers are away and it isn't downloaded: nothing here starts it.
        public var away = false
        public init(inPlaylist: Bool = false, watchlisted: Bool? = nil, download: DownloadOffer? = nil, remembersTracks: Bool = false,
            hasTrailer: Bool = false, hasWeb: Bool = true, opensShow: Bool = false,
            showsFavoriteButton: Bool = false, showsDownloadButton: Bool = false, mark: EpisodesMark? = nil, away: Bool = false) {
            self.inPlaylist = inPlaylist; self.watchlisted = watchlisted; self.download = download
            self.remembersTracks = remembersTracks; self.hasTrailer = hasTrailer; self.hasWeb = hasWeb; self.opensShow = opensShow
            self.showsFavoriteButton = showsFavoriteButton; self.showsDownloadButton = showsDownloadButton; self.mark = mark; self.away = away
        }
    }

    public static let removeFromContinueWatchingTitle = "Remove from Continue Watching"

    /// Only the copy that supplied the displayed resume point is cleared.
    public static func resumeCopy(for item: MergedItem) -> ItemCopy? {
        guard ItemKind.playable.contains(item.representative.type) else { return nil }
        return item.copies.filter { ($0.item.userData?.playbackPositionTicks ?? 0) > 0 }
            .max { ($0.item.userData?.lastPlayedDate ?? .distantPast) < ($1.item.userData?.lastPlayedDate ?? .distantPast) }
    }

    /// The entries alone, group by group.
    public static func entries(for item: MergedItem, place: Place, facts: Facts = Facts()) -> [[ItemMenuEntry]] {
        groups(for: item, place: place, facts: facts).map(\.entries)
    }

    /// The groups, in order, the destructive last; none empty but a tile's play group. A folder has none.
    public static func groups(for item: MergedItem, place: Place, facts: Facts = Facts()) -> [ItemMenuGroup] {
        guard !GridRules.isFolder(item) else { return [] }
        let type = item.representative.type
        // No Shuffle on the phone or iPad: the owner found it of no use. The Mac keeps it.
        let mac = Set(ItemMenuRule.entries(for: item, copies: [], hasTrailer: facts.hasTrailer, omit: [.openWith, .shuffle],
            remembersTracks: facts.remembersTracks, inPlaylist: facts.inPlaylist, watchlisted: facts.watchlisted,
            download: facts.download, underWay: facts.underWay, onPage: place == .page, mark: facts.mark).joined())
        func kept(_ entries: [ItemMenuEntry]) -> [ItemMenuEntry] { entries.filter(mac.contains) }

        var play: [ItemMenuEntry] = facts.away ? [] : kept([.play, .resume, .playFromBeginning])
        if place == .page {
            // The page's own Play button plays or resumes; a show's More starts it over from its first episode.
            play.removeAll { $0 == .play || $0 == .resume }
            play += kept([.trailer])
        }
        if facts.opensShow && type == .episode { play.append(.goToShow) }

        // A page's More reads top to bottom as watch, what you made of it, where you keep it, then the rare ones
        // (owner, 2026-12-14). A tile's hold menu keeps its three groups.
        let marks = kept([.markWatched, .markUnwatched] + [facts.mark.map(ItemMenuEntry.markEpisodes)].compactMap(\.self))
        var state = marks + (place == .page ? kept([.rateOnTrakt]) : [])
        var lists = kept([.addFavorite, .removeFavorite, .addToWatchlist, .removeFromWatchlist, .addToPlaylist])
        if place == .page && facts.showsFavoriteButton {
            lists.removeAll { $0 == .addFavorite || $0 == .removeFavorite }
        }
        if place == .tile || !facts.showsDownloadButton { lists += kept([.download([])]) }
        if place == .tile {
            state = marks + kept([.addFavorite, .removeFavorite, .addToWatchlist, .removeFromWatchlist, .addToPlaylist])
                + kept([.download([]), .downloadNext])
            lists = []
        }

        let info = place == .page ? kept([.getInfo]) + (facts.hasWeb ? kept([.openInJellyfin]) : []) + kept([.forgetTracks]) : []
        // A tile's download coming in, queued or paused can be stopped from its menu too; the page has its own button.
        let destructive = kept([.removeFromPlaylist, .removeDownload]) + (place == .tile ? kept([.stopDownload]) : [])
        return [ItemMenuGroup(.play, play), ItemMenuGroup(.state, state), ItemMenuGroup(.lists, lists), ItemMenuGroup(.info, info),
                ItemMenuGroup(.destructive, destructive)]
            // A tile's Open stands in the play group: an empty playlist keeps it.
            .filter { !$0.entries.isEmpty || $0.kind == .play && place == .tile }
    }

    /// Where a tile's Play On ▸ goes in the play group: after Resume or Play and Play from Beginning, which are used
    /// most, and before the rest (Go to Show).
    public static func playOnSlot(in entries: [ItemMenuEntry]) -> Int {
        let playing: Set<ItemMenuEntry> = [.play, .resume, .playFromBeginning]
        return (entries.lastIndex { playing.contains($0) } ?? -1) + 1
    }

    /// Open's, on a tile: the title's page, its picture over its words. The circled i is Get Info's.
    public static let openSymbol = "text.below.photo"

    /// The system's symbol for each entry, wherever it is listed: the iPhone's menus and the Mac's command bar.
    public static func symbol(_ entry: ItemMenuEntry) -> String {
        switch entry {
        case .play, .resume: "play.fill"
        case .playFromBeginning: "arrow.counterclockwise"
        case .shuffle: "shuffle"
        case .trailer: "film"
        case .goToShow: "rectangle.stack"
        case .markWatched: "checkmark.circle"
        // Undoing the watched mark: an empty circle read as a radio button, not an action.
        case .markUnwatched: "arrow.uturn.backward.circle"
        case .markEpisodes(let mark): symbol(mark.played ? .markWatched : .markUnwatched)
        case .addFavorite: "heart"
        case .removeFavorite: "heart.slash"
        case .addToPlaylist: "text.badge.plus"
        case .removeFromPlaylist: "text.badge.minus"
        case .addToWatchlist: "bookmark"
        case .removeFromWatchlist: "bookmark.slash"
        case .rateOnTrakt: "star"
        case .forgetTracks: "captions.bubble"
        case .getInfo: "info.circle"
        case .openInJellyfin: "arrow.up.forward.square"
        case .download: "arrow.down.circle"
        case .removeDownload: "trash"
        case .stopDownload: "xmark"
        case .downloadNow: "arrow.down.circle"
        // Music's own for Play Next.
        case .downloadNext: "text.line.first.and.arrowtriangle.forward"
        case .pauseDownload: "pause.circle"
        case .resumeDownload: "arrow.down.circle"
        case .playFrom: "server.rack"
        case .openWith: "arrow.up.forward.app"
        case .showInFinder: "folder"
        }
    }

    /// The phone's name: Show in Finder and Open With have no place here, and Download asks nothing more.
    /// The Mac's words, but a download is deleted, as Downloads and its question say.
    /// Forget Track Choices shows only on the show's own page: "for This Show" repeats it, and wraps a phone's row.
    public static func title(_ entry: ItemMenuEntry) -> String {
        switch entry {
        case .removeDownload: "Delete Download"
        case .forgetTracks: "Forget Track Choices"
        default: ItemMenuRule.title(entry)
        }
    }

    /// What a menu-chosen state change sets: Watched or Favorite, on or off; nil for the rest.
    public static func stateChange(_ entry: ItemMenuEntry) -> (favorite: Bool?, played: Bool?)? {
        switch entry {
        case .markWatched: (nil, true)
        case .markUnwatched: (nil, false)
        case .addFavorite: (true, nil)
        case .removeFavorite: (false, nil)
        default: nil
        }
    }
}
