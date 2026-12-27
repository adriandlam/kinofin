import Foundation
import KinofinKit
import KinofinModels
import SwiftUI

/// A title's page as the Mac draws it: the shared `TitlePageModel`, read through this library. It holds nothing.
/// What the servers said is the model's; here it passes through the library's `titles` (a watched or favourite
/// change made here shows at once, and a load on its way, asked for before the change, doesn't take it back off),
/// and Play picks the copy this Mac would play.
@MainActor struct TitlePage {
    let model: TitlePageModel
    let library: LibraryModel
    var partialShow: SeerrTitle?

    var requestMoreSeasons: CommandAction? {
        guard let partialShow, library.hasSeerr else { return nil }
        return CommandAction(id: "request-seasons", title: "Request More Seasons…", symbol: "plus") { [library] in
            Task { await library.requestMoreSeasons(partialShow) }
        }
    }

    /// Which page this is: a view asks for its load again when the library hands it another.
    var id: ObjectIdentifier { ObjectIdentifier(model) }
    /// The title with each server's latest state: refreshed on every load, so Resume starts where the last session
    /// ended.
    var merged: MergedItem { shown(model.merged) }
    var item: BaseItem { library.titles.shown(model.item, server: model.item.serverID) }
    /// A show's episodes in order, one tile per episode however many servers hold it.
    var episodes: [MergedItem] { model.episodes.map(shown) }
    /// As `library.shown`, and without a position just taken off Continue Watching: Play here goes back to the start.
    private func shown(_ item: MergedItem) -> MergedItem { library.homeModel.projectWatched(item).overlaying(library.waiting) }
    /// A movie's or show's trailers and special features, from the first server with any; empty when none has.
    var extras: [MergedItem] { model.extras }
    var loaded: Bool { model.loaded }
    var isFresh: Bool { model.isFresh }
    var season: Int? {
        get { model.season }
        nonmutating set { model.season = newValue }
    }
    /// The copies Play chooses between: those on the servers that answered, and what is on this Mac.
    var copies: [PlayableCopy] {
        library.withSaved(model.copies(names: library.accounts.names, answeringOnly: true), of: merged)
    }
    /// The copy picked from the menu, else the one whose tracks were, else the one this Mac would play.
    var selected: PlayableCopy? {
        get { model.selected ?? library.playbackCopy(copies, picks: model.picks, playFrom: library.openedFrom) }
        nonmutating set { choose(newValue) }
    }
    var selection: Binding<PlayableCopy?> { Binding(get: { selected }, set: { selected = $0 }) }

    /// The page of what Play starts: this one, or a show's next episode's. Not of a page Switch User left open: the next
    /// person's servers would be asked for the episode.
    var playing: TitlePage? {
        guard isShow else { return self }
        return model.isFor(library.detailServers) ? nextEpisode.map { library.detail($0) } : nil
    }

    /// `selected` with the tracks it plays with.
    private var played: PlayableCopy? {
        selected.map { library.asPlayed($0, audio: model.picks?.on($0).audio, onlyFile: !model.answeringServers.contains($0.serverID)) }
    }
    private var prefs: Preferences { library.remembers ?? .shared }
    /// The line under Play: nil with nothing to choose.
    var tracks: PageTracks? {
        let speeds = Dictionary(uniqueKeysWithValues: Set(merged.copies.map(\.serverID)).compactMap { id in
            prefs.streamRate(for: id).map { (id, $0) }
        })
        let rows = PageSourceRow.rows(library.withSaved(model.copies(names: library.accounts.names), of: merged), selected: model.selected,
            destination: DeviceIdiom.current.thisDevice, down: library.failingIDs.union(model.failed), loaded: loaded, speeds: speeds)
        return PageTracks(of: model, playing: played, among: rows, prefs: prefs)
    }
    /// The file the page tells of: the one Play opens, else what is known of it here.
    var described: PlayableCopy? {
        selected ?? model.describedCopy(names: library.accounts.names, down: library.failingIDs, display: library.display())
    }
    /// A copy, or Automatic, from the line's menu.
    func choose(_ copy: PlayableCopy?) { model.select(copy) { played } }
    /// An audio track or subtitles (-1 for Off) from the line's menu.
    func pick(audio: Int? = nil, subtitle: Int? = nil) {
        if let played { model.pick(audio: audio, subtitle: subtitle, of: played) }
    }

    /// The backdrop across the top of a title's page and the logo over it, at the widths they are asked for: the
    /// page and what fetches it ahead ask for the same files.
    nonisolated static let backdropWidth = 2560
    nonisolated static let logoWidth = 720
    nonisolated static func art(_ item: MergedItem) -> [ImageRef] {
        [item.image(.backdrop, maxWidth: backdropWidth), item.image(.logo, maxWidth: logoWidth)].compactMap { $0 }
    }

    /// Asked unless it is fresh: its tile was pointed at a moment ago (`PageBuilder.freshFor`). The pointer resting
    /// on a tile and the click that follows share one fetch, and it runs on when the page that asked has gone.
    func load() async {
        await library.ready(for: model.merged)
        await model.load(servers: library.detailServers, down: library.failingIDs, extrasFirst: true, searchingHeld: false)
        // One gave no answer, or none did. Once more if it is there after all, as on the iPhone: it may have the better
        // copy, or the page would say it couldn't load. Behind another app nobody finds out, and the page waits for
        // `becameActive`.
        guard library.health.foreground else { return }
        if await library.homeModel.asksAgain(model) { await reload() }
    }

    /// For as long as its page stands: what Play here starts, unless it is on this Mac.
    func holdIndex() async {
        guard let playing, let copy = playing.selected, library.savedFile(copy) == nil,
            let client = library.client(for: copy.serverID)
        else { return }
        await FilmIndex.hold(copy, of: playing.merged, from: client, prefs: prefs)
    }

    /// What Play asks for, asked as the featured title comes up on Home: a film's copies; a show's next episode, and
    /// that one's copies. Once: with the window left open on Home, a show was asked for again each time it came round.
    /// `pointedAt`: the pointer is on it, so what is over a minute old is asked for again, as a tile's is, and Play
    /// starts in the click.
    func warmPlay(pointedAt: Bool = false) async {
        guard ItemKind.moviesAndSeries.contains(model.item.type) else { return }
        if isShow, pointedAt || playing == nil { await load() }
        // By who has answered, not by its copies: a download is one, and Play then waited for the server.
        if let playing, pointedAt || playing.model.answeringServers.isEmpty { await playing.load() }
    }

    /// Asked for again whatever its age: Try Again, beside a server that didn't answer.
    func reload() async {
        await model.load(
            servers: library.detailServers, down: library.failingIDs, force: true, extrasFirst: true, searchingHeld: false)
    }

    var isShow: Bool { model.item.type == .series }

    var seasons: [Int] { PageRules.seasons(model.episodes) }

    var shownEpisodes: [MergedItem] { PageRules.shownEpisodes(episodes, season: season) }

    /// The servers nothing plays from: those away now, and those that gave this page no answer.
    var away: Set<String> { library.unreachableIDs.union(model.silent) }
    /// The episodes that can start: with a server away, the others' and what is on this Mac.
    var playable: [MergedItem] { PageRules.playable(episodes, away: away, saved: library.downloadedIDs) }

    /// The one Play starts, nil when none can.
    var nextEpisode: MergedItem? { PageRules.next(in: playable) }

    /// The season on screen, marked in one go.
    var seasonMark: EpisodesMark? { PageRules.mark(season: season, in: episodes) }

    /// Play is offered while the page is still on its way (a click waits for it) and once there is something to
    /// play. Dimmed only when the servers have answered and nothing can.
    var offersPlay: Bool { PageRules.offersPlay(loaded: loaded, isShow: isShow, next: nextEpisode, selected: selected) }

    /// Why Play is dimmed with every server in reach, in the iPhone's words; `failed` when asking again may help.
    var emptyNote: (text: String, failed: Bool)? {
        guard loaded, !offersPlay, library.awayNote(merged, playing: nextEpisode) == nil else { return nil }
        if isShow, model.episodesFailed { return ("Couldn’t Load Episodes", true) }
        if merged.copies.contains(where: { model.failed.contains($0.serverID) }) { return ("Couldn’t load this title", true) }
        return PageRules.nothingToPlay(isShow: isShow, empty: isShow ? episodes.isEmpty : copies.isEmpty).map { ($0, false) }
    }

    /// Play's click, and Play from Beginning's (`fromStart`): a tile's Play, with what was chosen under this one. A page
    /// asked for within the minute starts at once, an older one is asked again: the title may have been watched on
    /// elsewhere. A film's page still on its way is waited for, as its servers are asked already.
    func play(fromStart: Bool = false) async {
        if !loaded, !isShow { _ = await library.loaded(self) }
        // Switch User since: dropped without a word, as a Play that waits for its copies is.
        guard model.isFor(library.detailServers) else { return }
        await library.play(merged, fromStart: fromStart, page: model)
    }

    /// Not for what is on this Mac.
    func wakeDisk() async {
        guard let copy = selected, library.savedFile(copy) == nil else { return }
        await model.wakeDisk(of: copy, servers: library.detailServers)
    }

    /// The episode Play's title and the watch bar are about: the next one; with nothing to play, where the show was left.
    private var aimedAt: MergedItem? { nextEpisode ?? left }
    /// Where the show was left, though that one may not start now: what Hide Spoilers goes by. Before the episodes arrive,
    /// the one Home's Continue Watching already says is part way through, so Play's title doesn't change when they land.
    var left: MergedItem? { PageRules.next(in: episodes) ?? (loaded ? nil : model.next.map(shown)) }

    var resumeItem: MergedItem? { isShow ? aimedAt : merged }

    /// The show's Play: "Resume S4, E7", or "Play S4, E8".
    var showPlayTitle: String { PageRules.showPlayTitle(aimedAt) }

    /// A movie's Play: "Resume" once started.
    var moviePlayTitle: String { PageRules.moviePlayTitle(merged) }

    /// The watch bar under a started title's actions, the download bar's twin (canvas Show board): what resumes, the
    /// time left in the copy that plays, and how far in.
    var watchBar: PageWatchBar? { PageRules.watchBar(started: resumeItem, isShow: isShow, playing: playing?.played) }
}
