import Foundation
import KinofinKit

public struct PageWatchBar: Equatable, Sendable {
    public var label: String?
    public var timeLeft: String
    public var fraction: Double
    public init(label: String?, timeLeft: String, fraction: Double) {
        self.label = label; self.timeLeft = timeLeft; self.fraction = fraction
    }
}

public enum PageRules {
    /// Why a title every server answered for has no Play.
    public static func nothingToPlay(isShow: Bool, empty: Bool) -> String? {
        empty ? (isShow ? "No episodes yet" : "No playable file") : nil
    }

    /// `online` false: this device has no network at all, so no server is named as the one at fault. `signedOut`: the
    /// servers that refused the session, by name: they answered, so "Can’t reach" is untrue and trying again no help.
    /// `refusing`: those that let the account have nothing just now.
    public static func downNote(servers: [String], down: [String: String], signedOut: [String: String] = [:],
        refusing: [String: String] = [:], online: Bool = true) -> String? {
        guard !servers.isEmpty, servers.allSatisfy({ down[$0] != nil || signedOut[$0] != nil || refusing[$0] != nil }) else { return nil }
        guard online else { return "You’re offline" }
        func unique(_ named: [String?]) -> [String] {
            var names: [String] = []
            for name in named.compactMap({ $0 }) where !names.contains(name) { names.append(name) }
            return names
        }
        let away = unique(servers.map { signedOut[$0] == nil && refusing[$0] == nil ? down[$0] : nil })
        let out = unique(servers.map { signedOut[$0] }), shut = unique(servers.map { refusing[$0] })
        var reasons: [String] = []
        if !away.isEmpty { reasons.append("Can’t reach \(away.formatted(.list(type: .and)))") }
        if !out.isEmpty { reasons.append("\(reasons.isEmpty ? "You" : "you")’re signed out of \(out.formatted(.list(type: .and)))") }
        if !shut.isEmpty { reasons.append(EmptyStateWords.refusing(shut, who: "you")) }
        let last = reasons.removeLast()
        return reasons.isEmpty ? last : "\(reasons.joined(separator: ", ")), and \(last)"
    }

    /// How long ago a server last answered: "just now" under a minute, then "5 min ago", "yesterday".
    public static func reached(_ date: Date, now: Date = .now) -> String {
        guard now.timeIntervalSince(date) >= 60 else { return "just now" }
        let words = RelativeDateTimeFormatter()
        words.unitsStyle = .short
        words.dateTimeStyle = .named
        // American short forms without their period, as in "4 min left"; other regions write "5 mins ago".
        words.locale = Locale(identifier: "en_US")
        return words.localizedString(for: date, relativeTo: now).replacing(".", with: "")
    }

    /// The episode Play aims at: the one part way through and played last; else the first unwatched after the last
    /// regular episode watched, so a special watched out of order doesn't send Play back to S1 E1 or on to the next
    /// special; else one missed before it; else the first. A half-watched episode left before the last one finished
    /// doesn't hold Play back.
    public static func next(in episodes: [MergedItem], fromBeginning: Bool = false) -> MergedItem? {
        if fromBeginning { return ordered(episodes).first }
        if let resuming = resuming(in: episodes) { return resuming }
        let all = ordered(episodes)
        let regular = regularEpisodes(all)
        let episodes = regular.isEmpty ? all : regular
        if let last = episodes.lastIndex(where: \.isPlayed), last + 1 < episodes.count {
            return episodes[episodes.index(after: last)...].first { !$0.isPlayed } ?? episodes.first
        }
        return episodes.first { !$0.isPlayed } ?? episodes.first
    }
    /// The one part way through and played last; nil once another was finished since.
    static func resuming(in episodes: [MergedItem]) -> MergedItem? {
        let resuming = episodes.filter { $0.resumeTicks != nil }
            .max { ($0.lastPlayed ?? .distantPast) < ($1.lastPlayed ?? .distantPast) }
        let finished = episodes.filter(\.isPlayed).compactMap(\.lastPlayed).max() ?? .distantPast
        return resuming.flatMap { ($0.lastPlayed ?? .distantFuture) >= finished ? $0 : nil }
    }

    /// What Play does with a playlist or a collection: it starts at the first entry not yet watched, or at the start
    /// when all are, and plays on through what follows. nil: nothing in it.
    /// A collection plays on through its films only: a show in it is gone on with by itself, `rest` nil, as from its own Play.
    public static func playThrough(_ entries: [MergedItem], collection: Bool) -> (first: MergedItem, rest: [MergedItem]?)? {
        guard let at = entries.firstIndex(where: { !$0.isPlayed }) ?? entries.indices.first else { return nil }
        let rest = Array(entries[(at + 1)...])
        guard collection else { return (entries[at], rest) }
        return (entries[at], entries[at].representative.type == .series ? nil : rest.filter { $0.representative.type == .movie })
    }

    public static func tileProgress(_ item: MergedItem) -> Double {
        ScrubPosition.fraction(ticks: item.resumeTicks, duration: item.representative.runTimeTicks)
    }

    /// Never a playlist, nor a collection with nothing in it: a server calls an empty one watched.
    public static func tileIsWatched(_ item: MergedItem) -> Bool {
        item.isPlayed && item.representative.type != .playlist && item.representative.childCount != 0
    }

    public static func titleIsWatched(_ item: MergedItem, episodes: [MergedItem], loaded: Bool) -> Bool {
        switch item.representative.type {
        case .movie, .episode, .video, .musicVideo: return item.isPlayed
        case .series:
            if loaded, !episodes.isEmpty { return episodes.allSatisfy(\.isPlayed) }
            return item.isPlayed
        default: return false
        }
    }

    public static func ordered(_ episodes: [MergedItem]) -> [MergedItem] {
        func place(_ e: MergedItem) -> (Int, Int) {
            let season = e.representative.parentIndexNumber ?? 0
            return (season == 0 ? Int.max : season, e.representative.indexNumber ?? 0)
        }
        return episodes.sorted { place($0) < place($1) }
    }

    /// `named`: iOS's Get Info names a language as the track menu does ("English", not "eng"); the Mac keeps its own.
    public static func languages(_ copy: PlayableCopy?, type: StreamKind, named: Bool = false) -> String {
        var seen: [String] = []
        for stream in copy?.source.mediaStreams ?? [] where stream.type == type {
            // "und" is a file's way to say nothing: "Unknown" helps nobody.
            guard let code = stream.language, !code.isEmpty, code != "und" else { continue }
            let name =
                named ? TrackLabels.language(code) : Locale.current.localizedString(forLanguageCode: code) ?? code
            if !seen.contains(name) { seen.append(name) }
        }
        return seen.joined(separator: ", ")
    }

    /// The cast row's: the actors, then the guest stars, which Jellyfin lists as a kind of their own.
    public static func cast(_ item: BaseItem) -> [Person] {
        [PersonKind.actor, .guestStar].flatMap { kind in (item.people ?? []).filter { $0.type == kind } }
    }
    public static func people(_ cast: [Person], serverID: String) -> [MergedItem] {
        var seen: Set<String> = []
        return cast.filter { seen.insert($0.id).inserted }.map { person in
            var base = BaseItem(id: person.id, name: person.name, serverID: serverID, type: .person)
            base.imageTags = person.primaryImageTag.map { ["Primary": $0] }
            return MergedItem(id: person.id, copies: [ItemCopy(serverID: serverID, item: base)])
        }
    }
    public static func merged(_ merged: MergedItem, found: [ItemCopy], down: Set<String>) -> MergedItem {
        guard !found.isEmpty else { return merged }
        let answered = Set(found.map(\.serverID))
        let kept = merged.copies.filter { !answered.contains($0.serverID) && down.contains($0.serverID) }
        return MergedItem(id: merged.id, copies: found + kept)
    }
    /// `merged` as Play found it: what each server sent, and for one that didn't answer in time what the tile had, which
    /// may be all that says where it was left.
    public static func answered(_ merged: MergedItem, found: [(serverID: String, item: BaseItem)]) -> MergedItem {
        Self.merged(merged, found: found.map { ItemCopy(serverID: $0.serverID, item: $0.item) }, down: Set(merged.copies.map(\.serverID)))
    }
    public static func copies(_ details: [(serverID: String, item: BaseItem)], names: [String: String]) -> [PlayableCopy] {
        details.flatMap { serverID, item in
            (item.mediaSources ?? []).map { PlayableCopy(serverID: serverID, serverName: names[serverID] ?? serverID, itemID: item.id, source: $0) }
        }
    }
    /// An episode with no season number has an entry too: left out, it was nowhere on the page, and unwatched it kept
    /// the show from reading as watched with nothing to say why.
    public static func seasons(_ episodes: [MergedItem]) -> [Int] { EpisodesPresentation.orderedSeasons(episodes.map(season)) }
    /// An episode's, or a season's own.
    public static func season(_ item: MergedItem) -> Int {
        let base = item.representative
        return base.type == .season ? base.indexNumber ?? EpisodesPresentation.unknownSeason : EpisodesPresentation.season(base)
    }
    public static func shownEpisodes(_ episodes: [MergedItem], season: Int?) -> [MergedItem] {
        episodes.filter { Self.season($0) == season }
    }
    public static func offersPlay(loaded: Bool, isShow: Bool, next: MergedItem?, selected: PlayableCopy?) -> Bool {
        !loaded || (isShow ? next != nil : selected != nil)
    }
    public static func showPlayTitle(_ next: MergedItem?) -> String {
        guard let next else { return "Play" }
        return "\(next.resumeTicks == nil ? "Play" : "Resume") \(Spoilers.number(next.representative))"
    }
    public static func moviePlayTitle(_ merged: MergedItem) -> String { merged.resumeTicks == nil ? "Play" : "Resume" }
    /// How long the copy that plays is: another cut can be half an hour longer, and the title has the first one's.
    static func runtime(of item: MergedItem, playing copy: PlayableCopy?) -> Int64? {
        copy?.source.runTimeTicks ?? copy.flatMap { PlayerPolicy.item(for: $0, in: item.copies) }?.runTimeTicks
            ?? item.representative.runTimeTicks
    }
    public static func watchBar(started: MergedItem?, isShow: Bool, playing copy: PlayableCopy? = nil) -> PageWatchBar? {
        guard let started, let ticks = started.resumeTicks, let runtime = runtime(of: started, playing: copy),
            runtime > 0 else { return nil }
        return PageWatchBar(label: isShow ? started.representative.name : nil,
            timeLeft: HomeWords.timeLeft(ticks: max(runtime - ticks, 0)), fraction: min(max(Double(ticks) / Double(runtime), 0), 1))
    }
    /// The episode a show's page stands at: what Play starts, and with nothing to play the one it would. Before there are
    /// any, the one Home knows is under way.
    public static func aimedAt(_ merged: MergedItem, episodes: [MergedItem], loaded: Bool, home: HomeSnapshot?, away: Set<String> = [],
        saved: Set<String> = []) -> MergedItem? {
        next(in: playable(episodes, away: away, saved: saved)) ?? next(in: episodes) ?? (loaded ? nil : underWay(merged, home: home))
    }
    /// The episodes that can start with the servers in `away` gone: the others' and the downloads. `saved`: the finished
    /// downloads as `Download.savedIDs` has them, none for Play on another device.
    public static func playable(_ episodes: [MergedItem], away: Set<String>, saved: Set<String>) -> [MergedItem] {
        away.isEmpty ? episodes : episodes.filter { !Reachability.dimmed($0, down: away, saved: saved) }
    }
    /// Play goes on where the title was left: its own place, or a show's episode under way.
    public static func resumes(_ merged: MergedItem, home: HomeSnapshot?) -> Bool {
        merged.resumeTicks != nil || merged.representative.type == .series && underWay(merged, home: home) != nil
    }
    static func underWay(_ merged: MergedItem, home: HomeSnapshot?) -> MergedItem? {
        let shows = Set(merged.copies.map { "\($0.serverID)/\($0.item.id)" })
        return home?.continueWatching.first { episode in
            episode.resumeTicks != nil && episode.copies.contains { shows.contains("\($0.serverID)/\($0.item.seriesID ?? "")") }
        }
    }

    /// An episode's or a season's show, with its logo, backdrop and poster taken from the episode, so its page opens
    /// with its logo rather than its name in words and a swap.
    public static func show(from episode: MergedItem) -> MergedItem? {
        guard ItemKind.seriesChildren.contains(episode.representative.type) else { return nil }
        let copies = episode.copies.compactMap { copy -> ItemCopy? in
            guard let id = copy.item.seriesID else { return nil }
            var show = BaseItem(id: id, name: copy.item.seriesName ?? copy.item.name, serverID: copy.serverID, type: .series)
            if copy.item.parentLogoItemID == id { show.parentLogoItemID = id; show.parentLogoImageTag = copy.item.parentLogoImageTag }
            if copy.item.parentBackdropItemID == id {
                show.parentBackdropItemID = id; show.parentBackdropImageTags = copy.item.parentBackdropImageTags
            }
            show.imageTags = copy.item.seriesPrimaryImageTag.map { ["Primary": $0] }
            return ItemCopy(serverID: copy.serverID, item: show)
        }
        guard let first = copies.first else { return nil }
        return MergedItem(id: "series/" + (LibraryMerger.key(for: first.item) ?? first.item.id), copies: copies)
    }

    public static func about(_ item: BaseItem, copy: PlayableCopy?, named: Bool = false) -> [PageFact] {
        [directors(item), PageFact("Audio", languages(copy, type: .audio, named: named)),
            PageFact("Subtitles", languages(copy, type: .subtitle, named: named))]
            .filter { !$0.value.isEmpty }
    }
    public static func directors(_ item: BaseItem) -> PageFact {
        let directors = (item.people ?? []).filter { $0.type == .director }.map(\.name)
        return PageFact(directors.count > 1 ? "Directors" : "Director", directors.formatted(.list(type: .and)))
    }
    public static func roles(_ cast: [Person]) -> [String: String] {
        Dictionary(cast.map { ($0.id, $0.role ?? "") }) { first, _ in first }
    }

    public static func regularEpisodes(_ episodes: [MergedItem]) -> [MergedItem] {
        episodes.filter { ($0.representative.parentIndexNumber ?? 0) != 0 }
    }

    /// A season of a show marked in one go: watched, or unwatched once all of it is. nil where the show's own mark says the
    /// same (one season), and for the episodes the server couldn't number. `episodes`: the whole show's, as its page has them.
    public static func mark(season: Int?, in episodes: [MergedItem]) -> EpisodesMark? {
        guard let season, season != EpisodesPresentation.unknownSeason, seasons(episodes).count > 1 else { return nil }
        let theirs = shownEpisodes(episodes, season: season), name = EpisodesPresentation.seasonLabel(season)
        guard !theirs.isEmpty else { return nil }
        let played = !theirs.allSatisfy(\.isPlayed)
        return EpisodesMark(title: played ? String(localized: "Mark \(name) as Watched") : String(localized: "Mark \(name) as Unwatched"),
            detail: "\(name), \(episodeCount(theirs))", played: played, episodes: theirs)
    }

    /// An episode and every regular one before it, watched: for somebody who saw them elsewhere. nil when none before it is
    /// unwatched, and for a special, which has no place among them.
    public static func mark(upTo episode: MergedItem, in episodes: [MergedItem]) -> EpisodesMark? {
        let regular = ordered(regularEpisodes(episodes))
        guard let at = regular.firstIndex(where: episode.sharesCopy), regular[..<at].contains(where: { !$0.isPlayed }) else { return nil }
        let theirs = Array(regular[...at])
        let last = Spoilers.number(regular[at].representative)
        return EpisodesMark(title: String(localized: "Mark as Watched Up to Here"),
            detail: String(localized: "Up to \(last), \(episodeCount(theirs))"), played: true, episodes: theirs)
    }

    private static func episodeCount(_ episodes: [MergedItem]) -> String {
        episodes.count == 1 ? String(localized: "1 episode") : String(localized: "\(episodes.count) episodes")
    }

}
