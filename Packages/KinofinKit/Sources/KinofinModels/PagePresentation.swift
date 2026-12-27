import Foundation
import KinofinKit

public struct PageMetadata: Equatable, Sendable {
    /// Who a music video is by, first in its line.
    public let artist: String?
    public let genre: String?
    public let year: Int?
    public let length: String?
    public let rating: String?
    public let score: String?
    public let critics: CriticsScore?
    /// The person's own Trakt rating, 1 to 10, on a title's page (owner, 2026-12-17: "seeing our ratings inside the
    /// kinofin app").
    public let mine: Int?
    /// `merged`: the title's copies, any of which may have the Tomatometer `item` lacks; `trakt` and `seerrCritics`,
    /// theirs when none does (`CriticsRules`). Home's hero and the title's page pass them all, so their lines agree.
    public init(item: BaseItem, seasons: Int? = nil, merged: MergedItem? = nil, trakt: TraktScores? = nil, mine: Int? = nil,
        seerrCritics: Int? = nil) {
        artist = item.type == .musicVideo ? item.artists?.formatted(.list(type: .and)) : nil
        genre = item.genres?.first; year = item.productionYear; rating = item.officialRating
        if let seasons { length = seasons == 1 ? "1 Season" : "\(seasons) Seasons" }
        else { length = item.type == .series ? nil : item.runTimeTicks.map(EpisodeLabels.runtime) }
        if let merged { critics = CriticsRules.score(merged, item: item, trakt: trakt, seerr: seerrCritics) }
        else { critics = item.criticRating.flatMap(CriticsScore.init) }
        score = item.communityRating.map { $0.formatted(.number.precision(.fractionLength(1))) }
        self.mine = mine
    }

    /// iPhone and iPad: the line's rating badges, the Tomatometer, the audience score, then the person's own, each only
    /// when it exists. Trakt's score is in Information (owner, 2026-12-17: "Ratings look confusing now theres so many").
    public var badges: [RatingBadge] {
        [critics.map { RatingBadge(critics: $0) }, score.map { RatingBadge(score: $0, source: nil) },
            mine.map { RatingBadge(mine: $0) }].compactMap { $0 }
    }
}

/// One rating in the title page's line: a glyph, then its value.
public struct RatingBadge: Equatable, Identifiable, Sendable {
    public enum Glyph: Sendable {
        /// Rotten Tomatoes at 60% and above.
        case tomato
        /// Rotten Tomatoes below 60%.
        case splat
        /// The audience score. Its source is left for VoiceOver.
        case star
        /// The person's own Trakt rating: Trakt's heart in red, then its stars, "4/5".
        case mine
    }
    public let glyph: Glyph
    public let value: String
    public let accessibilityLabel: String
    public var id: String {
        switch glyph {
        case .tomato, .splat: "critics"
        case .star: "score"
        case .mine: "mine"
        }
    }

    /// Jellyfin's `criticRating` is Rotten Tomatoes' Tomatometer, from the OMDb provider.
    public init(critics: CriticsScore) {
        glyph = critics.percent >= 60 ? .tomato : .splat
        value = critics.percentage
        accessibilityLabel = "Rotten Tomatoes, \(critics.percent) percent"
    }
    /// `source`: nil for a server's community rating, which doesn't say whose it is: TMDB's, IMDb's or a file's own.
    public init(score: String, source: String?) {
        glyph = .star
        value = score
        accessibilityLabel = "\(source ?? "Community rating"), \(score) out of 10"
    }
    /// `mine`: 1 to 10, said in the stars Rate on Trakt and Information use on iPhone and iPad.
    public init(mine: Int) {
        glyph = .mine
        value = "\(TraktRules.stars(forRating: mine).formatted())/5"
        accessibilityLabel = "Your Trakt rating: \(TraktRules.starCount(mine))"
    }
}

public struct CriticsScore: Equatable, Sendable {
    public let percent: Int
    public init?(_ value: Float) {
        guard (0...100).contains(value) else { return nil }
        percent = Int(value.rounded())
    }

    public var percentage: String { "\(percent)%" }
    public var accessibilityLabel: String { "Critics score \(percent) percent" }
    public var fact: PageFact { PageFact("Critics", percentage, accessibilityLabel: accessibilityLabel) }
}

extension TraktScore {
    /// Trakt's community score in a title's Information, beside the critics'.
    public var fact: PageFact { PageFact("Trakt Rating", percent) }
}

/// The Mac's one audience star (owner, 2026-12-17: the row is Rotten Tomatoes, TMDB and the own rating; Trakt's
/// community score goes in the TMDB star's hover text, the Mac having no Information section). Jellyfin's community
/// rating when it has one, Trakt's under it on hover; else Trakt's own score out of 10, named Trakt on hover and for
/// VoiceOver, so a title TMDB hasn't scored still shows one while signed in to Trakt.
public struct AudienceStar: Equatable, Sendable {
    public let score: Double
    public let hover: String
    public let accessibilityLabel: String

    /// `help`: what `score` is, "Community rating"; Seerr's, "Community rating from TMDB".
    public init?(score: Double?, help: String, trakt: TraktScore?) {
        let traktLine = trakt.map { "Trakt rating \($0.percent), from \($0.votes.formatted()) people" }
        if let score {
            self.score = score
            hover = help + (traktLine.map { "\n" + $0 } ?? "")
            accessibilityLabel = "Rated \(Self.text(score)) out of 10"
        } else if let trakt, let traktLine {
            self.score = trakt.rating
            hover = traktLine
            accessibilityLabel = "Trakt rating \(Self.text(trakt.rating)) out of 10"
        } else {
            return nil
        }
    }

    /// "7.3": the score to one decimal, as the row prints it.
    public var text: String { Self.text(score) }
    private static func text(_ score: Double) -> String { score.formatted(.number.precision(.fractionLength(1))) }
}

public struct PageSourceRow: Equatable, Identifiable, Sendable {
    public let copy: PlayableCopy?
    public let title: String
    public let detail: String
    public let warning: String?
    public let selected: Bool
    public let disabled: Bool
    public var id: String { copy?.id ?? "automatic" }
    public var quality: String { copy?.quality ?? "Automatic" }
    public init(copy: PlayableCopy?, destination: String, selected: PlayableCopy?, down: Set<String>, automaticAvailable: Bool = true,
        warning: String? = nil) {
        self.copy = copy
        title = copy?.touchQuality ?? "Automatic"
        detail = copy.map { [$0.serverName, $0.source.size.map { DownloadManifest.size($0) }]
            .compactMap { $0 }.joined(separator: ", ") } ?? "Best for \(destination)"
        self.warning = warning
        self.selected = copy?.id == selected?.id
        disabled = copy.map { down.contains($0.serverID) || $0.source.id == nil } ?? !automaticAvailable
    }

    static func warning(_ copy: PlayableCopy, speeds: [String: Int]) -> String? {
        CopyChoice.streamsSmoothly(copy, speed: speeds[copy.serverID]) == false ? CopyRule.bufferWarning : nil
    }

    /// Automatic, then every copy, those on a server in `down` dimmed.
    public static func rows(_ copies: [PlayableCopy], selected: PlayableCopy?, destination: String, down: Set<String>, loaded: Bool,
        speeds: [String: Int]) -> [PageSourceRow] {
        let automatic = !loaded || copies.contains { !down.contains($0.serverID) && $0.source.id != nil }
        return [PageSourceRow(copy: nil, destination: destination, selected: selected, down: down, automaticAvailable: automatic)]
            + copies.map { PageSourceRow(copy: $0, destination: destination, selected: selected, down: down, warning: warning($0, speeds: speeds)) }
    }
}

public extension PlayableCopy {
    var touchQuality: String { source.touchQuality }
}

public extension MediaSource {
    /// The copy's name on iPhone and iPad, the same in Play's menu, Get Info, Playback Info, Downloads and Now Playing:
    /// "4K Dolby Vision" for a Dolby Vision file. The Mac keeps `quality`.
    var touchQuality: String {
        let range = mediaStreams.first { $0.type == .video }.flatMap(MediaWording.dynamicRange)
        let quality = CopyChoice.quality(self)
        return range?.hasPrefix("Dolby Vision") == true ? quality.replacingOccurrences(of: " HDR", with: "") + " Dolby Vision" : quality
    }
}

/// One copy in Get Info's picker: "4K HDR, Bristol" and what it says about that copy.
public struct PageInfoCopy: Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let info: [PageFact]
    public let warning: String?
}

public struct PageFact: Equatable, Identifiable, Sendable {
    public let label: String
    public let value: String
    public var id: String { label }
    public let accessibilityLabel: String?
    public init(_ label: String, _ value: String, accessibilityLabel: String? = nil) {
        self.label = label; self.value = value; self.accessibilityLabel = accessibilityLabel
    }
}

public struct PageEpisode: Equatable, Identifiable, Sendable {
    public let merged: MergedItem
    public let row: EpisodeRow
    public let detail: String
    public let synopsis: String
    /// What VoiceOver hears: the number, name and the time left or length, never "Now Playing" for the episode up next.
    public let accessibilityLabel: String
    /// Its servers are away and it isn't downloaded: the row reads, and starts nothing.
    public let dimmed: Bool
    public var id: String { merged.id }
    /// `gate`: with Hide Spoilers, the episode to watch before this one shows (`Spoilers.gates`).
    public init(_ item: MergedItem, next: MergedItem?, gate: BaseItem? = nil, servers: [SignedInServer],
        episodeArtwork: EpisodeArtwork = .still, dimmed: Bool = false) {
        merged = item
        self.dimmed = dimmed
        let base = item.representative
        row = EpisodeRow(item: item.updatingUserData { $0.played = item.isPlayed }.representative, current: next?.representative, position: item.resumeTicks, hideSpoilers: gate != nil,
            client: servers.first { $0.id == base.serverID }?.client, episodeArtwork: episodeArtwork)
        detail = PageRules.watchBar(started: item, isShow: false)?.timeLeft ?? base.runTimeTicks.map(EpisodeLabels.runtime) ?? ""
        synopsis = gate.map { Spoilers.touchSynopsis(for: base, next: $0) } ?? base.overview ?? ""
        accessibilityLabel = [base.indexNumber.map { "Episode \($0)" }, base.name, detail.isEmpty ? nil : detail,
            PageRules.tileIsWatched(item) ? "Watched" : nil, row.hidden ? "Hidden to avoid spoilers" : nil, dimmed ? "Server Unavailable" : nil]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

public struct PagePresentation: Equatable, Sendable {
    public let merged: MergedItem
    public let item: BaseItem
    public let metadata: PageMetadata
    public var reservesRatingsRow: Bool { item.type == .movie || isShow }
    public let backdrop: URLRequest?
    public let logo: URLRequest?
    public let mainTitle: String
    public let mainActionTitle: String
    public let destinationName: String?
    public let canPlay: Bool
    public let isShow: Bool
    public let watched: Bool
    /// False until the servers answered.
    public let loaded: Bool
    /// False while the page shows only what a list knew: the sections still to come keep their place as placeholders. One
    /// drawn from what this device kept has them before the servers answer; no list asks for the cast.
    public var isWhole: Bool { loaded || item.people != nil }
    public let sources: [PageSourceRow]
    /// Information names the languages of the movie copy Play would use. Get Info can inspect another copy.
    public let facts: [PageFact]
    public let info: [PageFact]
    /// Get Info's Copy picker, as the Mac's: every copy's details, when there are several. `infoCopyID`, the one
    /// `info` describes.
    public let infoCopies: [PageInfoCopy]
    public let infoCopyID: String?
    public let extras: [HomeTile]
    public let cast: [PageCast]
    public let seasons: [Int]
    public let season: Int?
    /// The season on screen, marked in one go.
    public let seasonMark: EpisodesMark?
    public let episodes: [PageEpisode]
    public let scrollID: String?
    public private(set) var watchBar: PageWatchBar?
    public let touchWatchCaption: CaptionFacts
    public let downNote: String?
    /// The server whose sign-in brings Play back, where one refused the session: Try Again can't.
    public let signIn: String?
    /// This device has a network: without one, Try Again has nothing to try.
    public let online: Bool
    /// Every server answered and there's still nothing to play: said plainly, with no Try Again.
    public let emptyNote: String?
    public let playlists: [PagePlaylistRow]
    /// An alert's title: a fragment, so title case and no full stop; its message says why and what to do.
    public static let playlistFailure = "Couldn’t Add to Playlist"
    public static let playlistFailureMessage = "The server didn’t answer. Check the connection and try again."
    /// Changing a playlist that is there: its server also refuses anyone but who made it.
    public static let playlistRefusedMessage = "The server didn’t answer, or the playlist belongs to someone else."
    public let resumeItem: MergedItem?
    public let trailer: URL?
    public let web: URL?

    public init(merged: MergedItem, item: BaseItem? = nil, copies: [PlayableCopy], episodes: [MergedItem] = [], extras: [MergedItem] = [],
        season: Int? = nil, loaded: Bool = true, playlists: [PagePlaylistRow] = [], destination: String? = nil, selected: PlayableCopy? = nil,
        automaticCopy: PlayableCopy? = nil, described: PlayableCopy? = nil, fallbackEpisode: MergedItem? = nil, servers: [SignedInServer] = [], down: Set<String> = [], unavailable: Set<String> = [], idiom: DeviceIdiom = .phone, hideSpoilers: Bool = true, remembersTracks: Bool = false,
        episodesFailed: Bool = false, speeds: [String: Int] = [:], episodeArtwork: EpisodeArtwork = .still, trakt: TraktScores? = nil, mine: Int? = nil, seerrCritics: Int? = nil,
        saved: Set<String> = [], online: Bool = true, signedOut: Set<String> = [],
        refusing: Set<String> = []
    ) {
        self.merged = merged; self.item = item ?? merged.representative; self.playlists = playlists; self.loaded = loaded
        let base = self.item
        isShow = base.type == .series
        watched = PageRules.titleIsWatched(merged, episodes: episodes, loaded: loaded)
        self.seasons = PageRules.seasons(episodes)
        // `PageRules.aimedAt`, with every mark as it is now. `left`: where the show was left, also when that one can't start.
        let away = down.union(unavailable)
        let left = PageRules.next(in: episodes) ?? (loaded ? nil : fallbackEpisode)
        let next = PageRules.next(in: PageRules.playable(episodes, away: away, saved: saved)) ?? left
        self.season = season ?? next.map(PageRules.season) ?? self.seasons.first
        seasonMark = PageRules.mark(season: self.season, in: episodes)
        let playing = isShow ? next : merged
        mainTitle = Self.mainTitle(item: merged, next: next, destination: destination)
        // Just the verb: the episode and the time left stand under the button, the device in its menu.
        mainActionTitle = playing?.resumeTicks == nil ? "Play" : "Resume"
        destinationName = destination
        // Specials aren't a season: the count matches Library's.
        let counted = self.seasons.filter { $0 > 0 }.count
        metadata = PageMetadata(item: base, seasons: isShow ? (counted > 0 ? counted : base.childCount) : nil, merged: merged, trakt: trakt, mine: mine, seerrCritics: seerrCritics)
        // With every server away, the copy on this device, a show's by its episodes: its pictures are here too.
        let here = Set(([merged] + episodes).flatMap(\.copies).filter { saved.contains(Download.id(serverID: $0.serverID, itemID: $0.item.id)) }.map(\.serverID))
        let pictureless = merged.copies.allSatisfy { down.contains($0.serverID) } ? down.subtracting(here) : down
        backdrop = Self.artwork(merged, kind: .backdrop, servers: servers, down: pictureless)
        logo = Self.artwork(merged, kind: .logo, servers: servers, down: pictureless)
        func warning(for copy: PlayableCopy) -> String? { PageSourceRow.warning(copy, speeds: speeds) }
        sources = PageSourceRow.rows(copies, selected: selected, destination: destination ?? idiom.thisDevice, down: down.union(unavailable),
            loaded: loaded, speeds: speeds)
        let names = servers.names
        // On this device, it plays with no server at all: nothing's wrong, and Play stays. `saved`: finished
        // downloads, by `Download.id`.
        let local = (playing ?? merged).copies.contains { saved.contains(Download.id(serverID: $0.serverID, itemID: $0.item.id)) }
        self.online = online
        let downText = local ? nil : PageRules.downNote(servers: (playing ?? merged).copies.map(\.serverID),
            down: names.filter { down.contains($0.key) }, signedOut: names.filter { signedOut.contains($0.key) },
            refusing: names.filter { refusing.contains($0.key) }, online: online)
        signIn = downText == nil || !online ? nil : (playing ?? merged).copies.map(\.serverID).first(where: signedOut.contains)
        let choice = selected ?? automaticCopy ?? copies.first { !down.contains($0.serverID) && !unavailable.contains($0.serverID) }
        let starts = next.flatMap { Reachability.dimmed($0, down: away, saved: saved) ? nil : $0 }
        canPlay = local || PageRules.offersPlay(loaded: loaded, isShow: isShow, next: starts, selected: choice) && downText == nil && (selected.map { !away.contains($0.serverID) } ?? true)
        // Try Again only helps when a request failed; a title every server answered for, with nothing in it, says so.
        let answered = !merged.copies.contains { unavailable.contains($0.serverID) || down.contains($0.serverID) }
            && !(selected.map { unavailable.contains($0.serverID) } ?? false)
        let stuck = loaded && !canPlay && downText == nil
        // Episodes that failed say so under the Episodes heading, with their own Try Again.
        let episodesSayIt = isShow && episodesFailed && answered
        let nothing = PageRules.nothingToPlay(isShow: isShow, empty: isShow ? episodes.isEmpty : copies.isEmpty)
        emptyNote = stuck && answered && !episodesSayIt ? nothing : nil
        downNote = downText ?? (stuck && emptyNote == nil && !episodesSayIt ? "Couldn’t load this title" : nil)
        facts = PageRules.about(base, copy: base.type == .movie ? choice ?? described : nil, named: true)
            + [metadata.critics?.fact, trakt?.trakt?.fact].compactMap { $0 }
        // Even a server that's away can have left file details on the page.
        let shown = choice ?? described ?? copies.first
        infoCopyID = shown?.id
        info = Self.info(base, copy: shown) + (shown == nil
            ? Self.generalInfo(merged, names: names, seasons: counted, episodes: isShow ? episodes.count : 0) : [])
        // Two copies one server holds at one quality are told apart by their size, as Play's menu does.
        let key = { (copy: PlayableCopy) in "\(copy.serverID)|\(copy.touchQuality)" }
        let clashing = Set(Dictionary(grouping: copies, by: key).filter { $0.value.count > 1 }.keys)
        infoCopies = copies.count > 1 ? copies.map { copy in
            // The picker names the version and the server, so the rows under it don't again.
            PageInfoCopy(id: copy.id, title: ([copy.touchQuality, copy.serverName]
                + (clashing.contains(key(copy)) ? [copy.source.size.map { DownloadManifest.size($0) }] : [])).compactMap { $0 }.joined(separator: ", "),
                info: Self.info(base, copy: copy).filter { !["Version", "Server"].contains($0.label) }, warning: warning(for: copy))
        } : []
        self.extras = extras.map { HomeTile(item: $0, landscape: true, servers: servers, episodeArtwork: episodeArtwork) }
        let actors = PageRules.cast(base)
        // Someone in two parts shows both, as the credits list them.
        let roles = Dictionary(grouping: actors, by: \.id).mapValues { person in
            person.compactMap(\.role).filter { !$0.isEmpty }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                .joined(separator: ", ")
        }
        cast = PageRules.people(actors, serverID: base.serverID).map {
            PageCast(person: $0, role: roles[$0.id] ?? "", servers: servers)
        }
        let gate = Spoilers.gates(next: hideSpoilers ? left : nil, in: episodes)
        self.episodes = PageRules.shownEpisodes(episodes, season: self.season).map {
            PageEpisode($0, next: left, gate: gate($0), servers: servers, episodeArtwork: episodeArtwork,
                dimmed: Reachability.dimmed($0, down: away, saved: saved))
        }
        scrollID = self.episodes.first { $0.id == next?.id }?.id ?? self.episodes.first { !$0.row.watched }?.id ?? self.episodes.first?.id
        let bar = PageRules.watchBar(started: playing, isShow: isShow)
        resumeItem = playing
        watchBar = bar
        // A show's says which episode Play starts, begun or not; a movie's bar only the time left, trailing as a show's.
        touchWatchCaption = CaptionFacts(isShow ? [next.map { Spoilers.number($0.representative) }, next?.title] : [])
        trailer = ItemMenuRule.trailerURL(merged)
        web = merged.copies.first.flatMap { copy in servers.first { $0.id == copy.serverID }?.client.webURL(itemID: copy.item.id, serverID: copy.serverID) }
        // More's entries are `TouchItemMenu`'s, the rule every tile's menu follows.
    }

    /// The page with the time left of the copy that plays, which it learns after the rest.
    public func playing(_ copy: PlayableCopy?) -> Self {
        var values = self
        values.watchBar = PageRules.watchBar(started: resumeItem, isShow: isShow, playing: copy)
        return values
    }

    public static func artwork(_ item: MergedItem, kind: ImageKind, servers: [SignedInServer], down: Set<String>) -> URLRequest? {
        HomeWords.picture(item: item, kind: kind, servers: servers, width: kind == .logo ? 720 : 1600, down: down)
    }

    public var mainAccessibilityLabel: String { [mainTitle, watchBar?.timeLeft].compactMap { $0 }.joined(separator: ", ") }

    /// The phone's Play: "Play" or "Resume", never truncated. What plays and how much is left sit under it in the watch
    /// bar; VoiceOver hears all of it in `mainAccessibilityLabel`.
    public var playLabel: String { mainActionTitle }

    /// Get Info's summary, above the file and individual tracks.
    public static func info(_ base: BaseItem, copy: PlayableCopy?) -> [PageFact] {
        let titleFacts = [PageFact("Title", base.name), PageFact("Year", base.productionYear.map(String.init) ?? "")]
        let factRows = PageRules.about(base, copy: copy, named: true)
        return titleFacts.filter { !$0.value.isEmpty } + (copy.map { copy in
            [PageFact("Version", copy.touchQuality), PageFact("Server", copy.serverName)] + factRows
        } ?? factRows)
    }
    public var watchLeading: String { watchBar.map { $0.label ?? $0.timeLeft } ?? "" }
    public var watchTrailing: String { watchBar?.timeLeft ?? "" }

    public static func mainTitle(item: MergedItem, next: MergedItem?, destination: String?) -> String {
        let show = item.representative.type == .series
        let title = show ? PageRules.showPlayTitle(next) : PageRules.moviePlayTitle(item)
        guard let destination else { return title }
        return title + " on \(destination)"
    }
}

public struct PageCast: Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let role: String
    public let picture: URLRequest?
    /// What their page of titles is asked for by.
    public let person: MergedItem
    public var accessibilityLabel: String { PersonPresentation.faceLabel(name: title, role: role) }
    public init(person: MergedItem, role: String, servers: [SignedInServer]) {
        id = person.id; title = person.title; self.role = role; self.person = person
        picture = HomeWords.picture(item: person, kind: .primary, servers: servers, width: 300)
    }
}
