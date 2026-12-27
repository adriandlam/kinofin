#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI
import UIKit

struct RemoteTitlePage: View {
    let item: MergedItem
    var partialShow: SeerrTitle? = nil
    /// The episode or season that opened its show: the page starts at it.
    var from: MergedItem? = nil
    /// The server whose own library it was opened from. Of this visit: the page's model is every visit's.
    var server: String? = nil
    @Environment(HomeModel.self) private var home
    var body: some View {
        RemoteTitleContent(model: home.titlePages.page(item, home: home.snapshot), partialShow: partialShow, from: from, server: server)
    }
}

private struct RemoteTitleContent: View {
    let partialShow: SeerrTitle?
    let from: MergedItem?
    let server: String?
    @State private var initialSeason: Int?
    @Environment(SeerrModel.self) private var seerr
    @State private var requestSent = 0
    /// A confirmed Stop or Remove Download warns, as Downloads does.
    @State private var removed = 0
    @Environment(TouchDownloads.self) private var downloads
    @Environment(TouchPlayback.self) private var playback
    @Environment(HomeModel.self) private var home
    @Environment(RemoteModel.self) private var remote
    @Environment(\.playNotices) private var playNotices
    @Environment(TraktModel.self) private var trakt
    @Environment(TouchBrowsePreferences.self) private var browsePreferences: TouchBrowsePreferences?
    @Environment(LibraryBrowseModel.self) private var library
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.undoManager) private var undo
    @AppStorage(Preferences.Key.hideSpoilers.rawValue) private var hideSpoilers = Preferences.Default.hideSpoilers
    @AppStorage(Preferences.Key.copyRule.rawValue) private var previousCopyRule: String?
    @AppStorage(Preferences.Key.playFrom.rawValue) private var savedPlayFrom: String?
    private var playFrom: String {
        let setting = Preferences.savedPlayFrom(savedPlayFrom, previousCopyRule: previousCopyRule)
        return server.flatMap { down.union(model.silent).contains($0) ? nil : $0 } ?? setting
    }
    @State private var model: TitlePageModel
    /// A show's: the page of the episode Play starts, which knows its files and holds what is picked for it. Held here, as
    /// `model` is: the cache lets go of one a minute old.
    @State private var upNext: TitlePageModel?
    @State private var downloadLoading = false
    @State private var retryDownload: (() -> Void)?
    @State private var storageWarning: DownloadStorageWarning?
    @State private var downloadIssue: String?
    @State private var tracksRevision = 0
    @State private var playlistFailed = false
    @State private var traktFailure: TraktChangeFailure?
    @State private var traktFailures = 0
    @State private var related: [MergedItem] = []
    /// The server and title they were found for.
    @State private var relatedTo: [String] = []
    /// More Like This's place has been in view: its searches run from then on, not on every page opened.
    @State private var relatedWanted = false
    @State private var warmedSeason = false
    @State private var question: DestructiveQuestion?

    init(model: TitlePageModel, partialShow: SeerrTitle?, from: MergedItem?, server: String?) {
        self.partialShow = partialShow
        self.from = from
        self.server = server
        _initialSeason = State(initialValue: from.map(PageRules.season))
        _model = State(initialValue: model)
    }
    private var down: Set<String> { home.failingIDs }
    private var hasCopiesOnMultipleServers: Bool {
        Set(model.merged.copies.map(\.serverID)).union(model.answeringServers).count > 1
    }
    private var speedClients: [String: JellyfinClient] {
        TouchPlayback.speedClients(home.servers, answering: model.answeringServers.subtracting(down))
    }
    private var showKeys: [String] { ItemMenuRule.showKeys(model.merged) }
    private var speeds: [String: Int] { playback.serverSpeed?.rates(for: speedClients) ?? [:] }
    private var presentation: PagePresentation {
        _ = tracksRevision
        let setting = playFrom
        let mode: CopyChoice.Mode = setting == CopyRule.automatic && remote.destinationDevice == nil ? .automatic(speeds: speeds) : .bestPicture
        return model.presentation(servers: home.servers, playlists: library.playlistRows(for: model.merged), destination: remote.destinationDevice.map { DeviceSheetPresentation.name(for: $0, among: remote.devices) },
            down: down, display: .current(), idiom: DeviceIdiom.current, hideSpoilers: hideSpoilers, remembersTracks: Preferences.shared.remembersTracks(forShows: showKeys),
            prefer: CopyRule.playFromServer(setting), mode: mode, speeds: speeds,
            episodeArtwork: browsePreferences?.values.episodeArtwork ?? .still, initialSeason: initialSeason,
            // Trakt's scores, and Seerr's Tomatometer where neither a copy nor Trakt has one, once the task below has asked.
            trakt: trakt.scores(model.merged), mine: trakt.rating(model.merged), seerrCritics: seerr.critics.score(for: model.merged, item: model.item),
            // A download plays here, not on another device.
            saved: remote.destinationDevice == nil
                ? Set(downloads.quiet.filter { $0.state == .done }.map(\.id)) : [],
            online: home.online, signedOut: home.signedOutIDs, refusing: home.refusedIDs, project: home.projectWatched)
    }

    /// The page of the title Play starts: this one, or a show's next episode's once it is there.
    private func playing(in values: PagePresentation) -> TitlePageModel? {
        guard values.isShow else { return model }
        return upNext.flatMap { page in values.resumeItem.map(page.merged.sharesCopy) == true ? page : nil }
    }
    /// The copy that would play: here, as Play chooses it; on another device, the one picked, else the best it could be sent.
    private func copy(for page: TitlePageModel) -> PlayableCopy? {
        guard let target = remote.destinationDevice else {
            return playback.copy(for: page, servers: home.servers, down: down, speeds: speeds, display: .current(), playFrom: server)
        }
        let copies = page.copies(names: home.servers.names, answeringOnly: true)
        return page.selected ?? page.picks?.listed(in: copies) ?? SessionClient.bestCopy(copies, for: target)
    }
    private func copyRows(for page: TitlePageModel, destination: String?) -> [PageSourceRow] {
        PageSourceRow.rows(page.copies(names: home.servers.names), selected: page.selected, destination: destination ?? DeviceIdiom.current.thisDevice,
            down: down.union(page.failed), loaded: page.loaded, speeds: speeds)
    }

    var body: some View {
        let page = presentation
        let playing = playing(in: page)
        let playingCopy = playing.flatMap(copy)
        let startsHere = playing?.loaded == true && remote.destinationDevice == nil ? playingCopy : nil
        let tracks = playing.flatMap { title in
            PageTracks(of: title, playing: playingCopy, among: copyRows(for: title, destination: page.destinationName),
                elsewhere: remote.destinationDevice != nil)
        }
        let values = page.playing(tracks?.copy)
        let firstSeasonArtwork = firstSeasonArtwork(in: values)
        let visibleRelated = browsePreferences?.visibility.items(related) ?? related
        let matchedDownloads = downloads.forTitle(model.merged, prefer: downloadServerID)
        let active = downloads.titleProgress(matchedDownloads, isShow: model.item.type == .series)
        let pending = matchedDownloads.filter { $0.state != .done }
        let visibleDownloadIDs = titleDownloadIDs
        let seasonCompletion = values.isShow ? downloads.manualCompletion.flatMap {
            visibleDownloadIDs.contains($0.downloadID) ? $0 : nil
        } : nil
        TitlePageView(values: values, targets: remote.devices.map(\.target), action: act,
            playOn: { target in Task { await play(on: target) } }, retry: { await reload() },
            devices: remote.deviceRows(source: nil, idiom: DeviceIdiom.current),
            chooseDevice: { destination in
                // The choice stays, so Play keeps saying where it plays.
                remote.select(destination)
                Task { await play() }
            },
            tracks: tracks,
            tracksLoading: !values.loaded || values.isShow && values.resumeItem != nil && playing?.loaded != true,
            // Nothing to offer once every server has refused downloads.
            download: downloads.downloadOffer(model.merged) == nil ? nil : { size in
                AnyView(singleDownloadButton(size))
            }, seasonDownloads: model.item.type == .series && !showServers.isEmpty ? seasonDownloads(for: values.season) : nil,
            keepingEpisodes: showServers.contains { downloads.keepCount(show: $0.item.id, serverID: $0.serverID) > 0 },
            downloaded: values.isShow ? model.holdsAll(model.episodes, in: downloads.savedIDs)
                : downloads.downloadOffer(model.merged) == .existing(.done),
            downloadLoading: downloadLoading,
            queuesDownload: !values.isShow && values.downNote != nil && queuedCopy() != nil,
            downloadQueued: pending.allSatisfy {
                $0.state == .queued || $0.state == .startingOver
                    || ($0.state == .downloading && ($0.bytes == 0 || $0.manifest.total <= 0))
            },
            seasonCompletion: seasonCompletion,
            activeDownloadCount: pending.count, activeDownload: active,
            toggleDownload: {
                if active?.stopped == true { for row in pending { downloads.resume(row.id) } }
                else { for row in pending where row.state.isPausable { downloads.pause(row.id) } }
            }, pauseWords: DownloadRules.pauseLosesPart(pending) ? .pauseConverted(model.item.name, episodes: values.isShow ? pending.count : 0) : nil,
            downloadNext: DownloadRules.offersDownloadNext(Set(pending.map(\.id)), in: downloads.quiet)
                ? { downloads.downloadNext(pending.map(\.id)) } : nil,
            stopDownload: { removed += 1; for row in pending { downloads.remove(row.id) } },
            trakt: trakt.canRate(model.merged) ? PageTraktRating(rating: trakt.rating(model.merged)) : nil,
            rate: { rating in
                let item = model.merged
                Task { reportTraktFailure(await trakt.rate(item, rating)) }
            },
            menuGroups: menuGroups(for: values),
            markUpTo: { PageRules.mark(upTo: $0, in: model.episodes.map(home.projectWatched)) },
            personPage: { AnyView(LibraryDestinationView(destination: .item($0))) },
            related: visibleRelated.map { LibraryPoster(home.projectWatched($0), servers: home.servers, down: down, saved: downloads.savedIDs) },
            relatedPlay: { playNotices.play($0, on: $1, remote: remote) },
            relatedPage: { AnyView(LibraryDestinationView(destination: .item($0))) },
            relatedWanted: { relatedWanted = true },
            requestMoreSeasons: partialShow.map { show in { AnyView(RemoteSeasonsSheet(page: seerr.page(show)) { requestSent += 1 }) } },
            episodesFailed: model.episodesFailed, opensAtEpisodes: from != nil,
            episodeAnchor: from.flatMap { from in values.episodes.first { $0.merged.sharesCopy(with: from) }?.id })
            .touchHaptic(.success, trigger: requestSent)
            .touchHaptic(.warning, trigger: removed)
            .traktFailureAlert(traktFailure, trigger: traktFailures)
            .downloadCompletionFeedback(downloads.manualCompletion, visible: visibleDownloadIDs, active: active == nil)
            .asksFirst($question)
            .downloadStorageAlert($storageWarning)
            .retryTitleDownload($retryDownload)
            // Started, but this iPhone couldn't save it: say so, as Downloads does.
            .alert(downloadIssue == DownloadRules.nothingToDownload ? TouchDownloads.cantStart : downloads.issueTitle,
                isPresented: Binding(presence: $downloadIssue)) {
                Button("OK", role: .cancel) {}
            } message: { Text(downloadIssue ?? "") }
            .alert(PagePresentation.playlistFailure, isPresented: $playlistFailed) { Button("OK", role: .cancel) {} }
                message: { Text(PagePresentation.playlistFailureMessage) }
            // Each failure alert buzzes, as the tile menu's do.
            .touchHaptic(.error, trigger: playlistFailed) { _, new in new }
            .touchHaptic(.error, trigger: retryDownload != nil) { _, new in new }
            .touchHaptic(.error, trigger: downloadIssue) { _, new in new != nil }
            .task(id: relatedWanted ? model.similarSource.map { [$0.serverID, $0.item.id] } : nil) {
                // Run again each time the page comes back, it keeps what it found: the shelf gone, the page jumped up,
                // and a server gives them in another order each time.
                guard relatedWanted, let source = model.similarSource, relatedTo != [source.serverID, source.item.id] else { return }
                related = []
                let items = await TitlePageModel.similar(to: source, servers: home.servers, down: down,
                    held: library.heldForSearch(home: home.snapshot) ?? [])
                if !Task.isCancelled { related = items; relatedTo = items.isEmpty ? [] : [source.serverID, source.item.id] }
            }
            .task(id: [AnyHashable(hasCopiesOnMultipleServers), AnyHashable(speedClients.mapValues(\.baseURL))]) {
                if hasCopiesOnMultipleServers { playback.serverSpeed?.start(speedClients) }
            }
            // What Play would start is opened while the page stands. A second on, so that looking through pages opens none.
            .task(id: opensFirst(playing) ? playingCopy.map { [AnyHashable($0), playing?.merged.resumeTicks] } : nil) {
                guard let playing, let playingCopy, opensFirst(playing),
                    (try? await Task.sleep(for: .seconds(1))) != nil
                else { return }
                await playback.openFirst(
                    playingCopy, of: home.projectWatched(playing.merged), servers: home.servers, fit: Self.fit)
            }
            .task(id: startsHere) {
                guard let playing, let startsHere, downloads.local(startsHere) == nil,
                    let client = home.servers.first(where: { $0.id == startsHere.serverID })?.client,
                    await playback.waitsForLine()
                else { return }
                await FilmIndex.hold(startsHere, of: playing.merged, from: client)
            }
            .task(id: playing?.loaded == true ? playingCopy : nil) {
                guard let playingCopy, downloads.local(playingCopy) == nil else { return }
                await playing?.wakeDisk(of: playingCopy, servers: home.servers)
            }
            .task(id: firstSeasonArtwork, priority: .utility) {
                let requests = firstSeasonArtwork
                guard !requests.isEmpty, !warmedSeason, !Task.isCancelled else { return }
                warmedSeason = true
                await TouchPrefetch.shared.pictures(requests)
            }
            // Once the page knows its copies: Trakt's scores while signed in there, then, for a movie or show with no
            // Tomatometer yet, Seerr's, once a session. Nothing waits on them; the badges land in the ratings row the page
            // already keeps.
            .task(id: model.loaded ? TraktRules.ids(model.merged) : nil) {
                guard model.loaded else { return }
                await seerr.critics.load(for: model.merged, item: model.item, trakt: await trakt.loadScores(model.merged),
                    client: await seerr.client())
            }
            // Again when something has played, or was marked watched: at once on screen, on the way back underneath.
            // And when a server has a new client, which it gets a moment after it is back: asked with the last one, it
            // stayed grey.
            .task(id: [model.expiries, library.revision]) {
                if let initialSeason {
                    model.season = initialSeason
                    self.initialSeason = nil
                }
                await home.load(model)
            }
            // The show's own answer says nothing of its episodes' files. Asked for after it, so the page waits for nothing more.
            .task(id: values.isShow && values.loaded ? [values.resumeItem?.copies.map { [$0.serverID, $0.item.id] }.joined().sorted(), down.sorted()] : nil) {
                // Not for a page Switch User left open: the servers are the next person's.
                guard values.isShow, values.loaded, model.isFor(home.servers), let next = values.resumeItem
                else { return }
                let page = home.titlePages.page(next, home: home.snapshot, opening: false, after: upNext)
                upNext = page
                await home.load(page)
            }
            // Opened before any server had answered, it asks once one has; and again when the servers change under it.
            .task(id: [down, ["\(library.revision)"]]) { await library.loadPlaylistsOnce(failing: down, renewing: true) }
            .onChange(of: down) { old, new in
                guard model.asksAgain(away: old, now: new) else { return }
                Task { await model.load(servers: home.servers, down: down, force: true) }
            }
    }
    /// Not for another device, with tracks picked for this once, in the background, or where bytes or the battery are saved.
    private func opensFirst(_ page: TitlePageModel?) -> Bool {
        page?.loaded == true && page?.picks == nil && remote.destinationDevice == nil && scenePhase != .background
            && TouchPrefetch.shared.allowed
    }
    /// As large as the player will show it: an iPhone's turns on its side.
    private static func fit(_ picture: CALayer) {
        guard let screen = UIScreen.current else { return }
        let size = screen.bounds.size
        picture.contentsScale = screen.scale
        picture.frame.size =
            UIDevice.current.userInterfaceIdiom == .phone
            ? CGSize(width: max(size.width, size.height), height: min(size.width, size.height)) : size
    }
    private func firstSeasonArtwork(in values: PagePresentation) -> [URLRequest] {
        guard TouchPrefetch.shared.allowed, model.loaded else { return [] }
        return Array(values.episodes.lazy.compactMap(\.row.picture).prefix(ImageLoader.laterAtOnce))
    }

    /// More's entries, by the rule every tile's menu follows.
    private func menuGroups(for values: PagePresentation) -> [ItemMenuGroup] {
        let item = values.isShow ? values.merged.updatingUserData { $0.played = values.watched } : values.merged
        return TouchItemMenu.groups(for: item, place: .page, facts: TouchItemMenu.Facts(
            watchlisted: trakt.onWatchlist(item), download: downloads.downloadOffer(item),
            remembersTracks: Preferences.shared.remembersTracks(forShows: showKeys),
            hasTrailer: values.trailer != nil || model.extras.contains { $0.representative.type == .trailer }, hasWeb: values.web != nil,
            showsFavoriteButton: true, showsDownloadButton: true, mark: values.seasonMark,
            away: Reachability.dimmed(item, down: down, saved: downloads.savedIDs)))
    }

    private var titleDownloadIDs: [String] {
        downloads.quiet.filter { download in
            model.merged.copies.contains { copy in
                copy.serverID == download.manifest.serverID &&
                    copy.item.id == (model.item.type == .series ? download.manifest.seriesID : download.manifest.itemID)
            }
        }.map(\.id)
    }

    private var excludedServers: Set<String> { down.union(downloads.forbiddenServers) }
    private var preferredServer: String? { CopyRule.playFromServer(playFrom) }
    private var downloadServerID: String {
        CopyRule.downloadServer(model.merged, picked: model.selected?.serverID, prefer: preferredServer, down: excludedServers)
    }

    @ViewBuilder private func singleDownloadButton(_ size: CGFloat) -> some View {
        if downloads.downloadOffer(model.merged) == .existing(.done) {
            Menu {
                // What is on this iPhone: "Downloaded, 1080p, 2.1 GB", as the running download's menu says how far.
                // The menu's own header, not a dimmed button.
                if let done = downloads.quiet.first(where: { d in
                    d.state == .done
                        && model.merged.copies.contains {
                            $0.serverID == d.manifest.serverID && $0.item.id == d.manifest.itemID
                        }
                }) {
                    Section(DownloadRules.downloadedHeader(source: downloads.item(done)?.mediaSources?.first, bytes: done.bytes)) { removeDownloadButton }
                } else {
                    removeDownloadButton
                }
            } label: {
                TitleDownloadLabel(size: size)
            }
            .menuIndicator(.hidden)
            .accessibilityLabel("Downloaded")
        } else {
            TitleDownloadButton(symbolSize: size, storage: titleStorage, loading: downloadLoading, start: { startTitleDownload($0) },
                serverChoices: { quality in
                    model.item.type == .series ? [] : DownloadRules.serverChoices(model.merged.copies,
                        names: home.servers.names,
                        excluding: excludedServers, copy: quality, picked: model.selected)
                },
                startFrom: { startTitleDownload($1, from: $0) })
        }
    }

    private var removeDownloadButton: some View {
        Button(TouchItemMenu.title(.removeDownload), systemImage: TouchItemMenu.symbol(.removeDownload), role: .destructive) {
            act(.menu(.removeDownload))
        }
    }

    /// What Download adds while none of the title's servers answers, to wait for its own.
    private func queuedCopy(besides others: Set<String> = []) -> (item: BaseItem, serverID: String, source: MediaSource)? {
        downloads.queuedCopy(of: model.merged, picked: model.selected, saved: home.titlePages.saved,
            signedOut: home.signedOutIDs.union(others), prefer: preferredServer)
    }

    private var titleStorage: DownloadRules.Storage? {
        // With one of its servers there Download takes that one's, whichever was picked.
        if model.merged.copies.allSatisfy({ excludedServers.contains($0.serverID) }) {
            return queuedCopy().map { downloads.storage(items: [$0.item], serverID: $0.serverID, source: $0.source) }
        }
        guard !excludedServers.contains(downloadServerID),
            let item = model.merged.copies.first(where: { $0.serverID == downloadServerID })?.item,
            let source = model.selected?.source ?? item.mediaSources?.first else { return nil }
        return downloads.storage(items: [item], serverID: downloadServerID, source: source)
    }

    /// `server`: the one chosen in Download From; else the best copy, as before.
    private func startTitleDownload(_ override: DownloadRules.Copy?, from choice: DownloadRules.ServerChoice? = nil) {
        let server = choice?.serverID
        guard !downloadLoading else { return }
        downloadLoading = true
        let others = server.map { chosen in Set(model.merged.copies.map(\.serverID).filter { $0 != chosen }) } ?? []
        let picked = model.selected.flatMap { now in choice.map { $0.serverID == now.serverID && $0.itemID == now.itemID } ?? true ? now : nil }
        let servers = home.servers
        Task {
            defer { downloadLoading = false }
            let found = await downloads.downloadCopy(of: model.merged, picked: picked, prefer: server ?? preferredServer, itemID: choice?.itemID,
                excluding: excludedServers.union(others), servers: servers)
            guard let copy = found ?? queuedCopy(besides: others) else {
                retryDownload = { startTitleDownload(override, from: choice) }
                return
            }
            downloads.startChecked([copy.item], serverID: copy.serverID, asked: servers, source: copy.source,
                override: override, away: found == nil, warning: $storageWarning)
            noteDownloadIssue()
        }
    }

    private var showServers: [ItemCopy] {
        model.merged.copies.filter { !downloads.forbiddenServers.contains($0.serverID)
            || downloads.keepCount(show: $0.item.id, serverID: $0.serverID) > 0 }
    }

    private func seasonDownloads(for season: Int?) -> TitleSeasonDownloadMenu {
        // One row per server, though it holds the show twice.
        var seen = Set<String>()
        let choices = showServers.filter { seen.insert($0.serverID).inserted }.map { copy in
            DownloadSeasonChoice(id: copy.serverID, name: home.servers.first { $0.id == copy.serverID }?.name ?? copy.serverID,
                disabled: false)
        }
        let episodes = model.episodes.filter { $0.representative.parentIndexNumber == season }
        let covered = coveredEpisodeIDs
        let seasonChoices = choices.compactMap { server -> DownloadSeasonChoice? in
            let ids = episodes.flatMap(\.copies).filter { $0.serverID == server.id }
                .map { Download.id(serverID: server.id, itemID: $0.item.id) }
            guard !ids.isEmpty, !downloads.forbiddenServers.contains(server.id) else { return nil }
            return DownloadSeasonChoice(id: server.id, name: server.name,
                disabled: !model.answeringServers.contains(server.id) || DownloadRules.seasonDisabled(episodeIDs: ids, existingIDs: covered))
        }
        // Download Seasons' servers: the one this title downloads from first.
        let lists = choices.filter { !excludedServers.contains($0.id) && model.answeringServers.contains($0.id) }.map { server in
            DownloadSeasonServer(id: server.id, name: server.name,
                picks: DownloadRules.seasonPicks(model.episodes, serverID: server.id, covered: covered))
        }.filter { !$0.picks.isEmpty }
        let first = downloadServerID
        return TitleSeasonDownloadMenu(season: season, seasonServers: seasonChoices, keepServers: choices,
            nextCount: DownloadRules.nextCount(downloads.keepCount), keeping: { id in
                guard let show = showServers.first(where: { $0.serverID == id }) else { return 0 }
                return downloads.keepCount(show: show.item.id, serverID: id)
            }, download: { id in
                if let season { startSeasonDownload(season, serverID: id) }
            }, keep: { id, enabled in
                guard let show = showServers.first(where: { $0.serverID == id }) else { return }
                Task { await downloads.toggleKeep(enabled, show: show.item, serverID: id, copies: model.merged.copies) }
            }, seasonHeld: model.holdsAll(episodes, in: Set(downloads.quiet.map(\.id))),
            seasonLists: lists.filter { $0.id == first } + lists.filter { $0.id != first },
            downloadSeasons: { await startSeasonsDownload($0, serverID: $1, warning: $2) })
    }

    /// Every chosen season at once, so one storage check covers the total. Nil once started; else why not, which keeps
    /// the list open: the server didn't answer, nothing was left to download, it can't fit (`warning` says so), or
    /// this iPhone couldn't save it (`TouchDownloads.issue`).
    private func startSeasonsDownload(_ seasons: [Int], serverID: String, warning: Binding<DownloadStorageWarning?>) async -> String? {
        let servers = home.servers
        guard let show = showServers.first(where: { $0.serverID == serverID }),
            let server = servers.first(where: { $0.id == serverID }),
            let items = await PageBuilder.files(of: Set(seasons), in: model.merged, on: server, page: model.episodes,
                here: { Set(downloads.quiet.map(\.id)) }) else { return DownloadRules.checkConnection }
        guard !items.isEmpty else { return DownloadRules.nothingToDownload }
        downloads.startChecked(items, serverID: serverID, asked: servers, seasonBatchTitle: show.item.name,
            warning: warning)
        if warning.wrappedValue != nil { return "Not Enough Storage" }
        return downloads.issue
    }

    private var coveredEpisodeIDs: Set<String> {
        DownloadRules.coveredEpisodeIDs(model.episodes, existingIDs: Set(downloads.quiet.map(\.id)))
    }

    private func startSeasonDownload(_ season: Int, serverID: String) {
        guard !downloadLoading else { return }
        downloadLoading = true
        Task {
            defer { downloadLoading = false }
            let problem = await startSeasonsDownload([season], serverID: serverID, warning: $storageWarning)
            if problem == DownloadRules.checkConnection {
                retryDownload = { startSeasonDownload(season, serverID: serverID) }
            } else if storageWarning == nil {
                // The storage alert says its own.
                downloadIssue = problem
            }
        }
    }

    /// A download that couldn't be saved says why, unless the storage alert already does.
    private func noteDownloadIssue() {
        if storageWarning == nil, let issue = downloads.issue { downloadIssue = issue }
    }
    private func reload() async {
        if down.isEmpty { await home.refresh() } else { await home.askAway() }
        await home.load(model, force: true)
    }
    private func play(on target: RemoteTarget? = nil, fromBeginning: Bool = false) async {
        let destination = target ?? remote.destinationTarget
        let waits = !model.loaded && model.isFor(home.servers)
        if waits {
            // As from a tile, the player is up at once and finds the rest itself. Only the page has a show's first
            // episode.
            if destination == nil, !fromBeginning || model.item.type != .series {
                return await send(home.projectWatched(model.merged), to: nil, start: fromBeginning ? 0 : nil)
            }
            playNotices?.show(remote.playNotice(for: target))
            await model.load(servers: home.servers, down: down)
        }
        // Switch User since: dropped without a word, as on the Mac.
        guard model.isFor(home.servers) else { return }
        let item: MergedItem?
        if model.item.type == .series {
            // With its servers away, the next one downloaded here: another device can't play those.
            let episodes = PageRules.playable(model.episodes, away: down.union(model.silent), saved: destination == nil ? downloads.savedIDs : [])
            item = PageRules.next(in: episodes.map(home.projectWatched), fromBeginning: fromBeginning)
                ?? (fromBeginning || !model.episodes.isEmpty ? nil : model.next.map(home.projectWatched))
        } else { item = home.projectWatched(model.merged) }
        // Tapped before the page knew what to play: once it does, it plays, or says it can't.
        guard let item else { return await playback.cannotPlay(home.projectWatched(model.merged)) }
        await send(item, to: destination, start: fromBeginning ? 0 : nil, said: waits)
    }
    /// `said`: where it plays, already, while the page was on its way.
    private func send(_ item: MergedItem, to target: RemoteTarget?, start: Int64? = nil, said: Bool = false) async {
        if !said { playNotices?.show(remote.playNotice(for: target)) }
        let page = page(of: item)
        let sent = await remote.playFromLibrary(item, on: target, explicit: page?.selected, startPositionTicks: start, picks: page?.picks,
            playFrom: server)
        if sent == .phone { page?.takePicks(prefs: .shared) } else if sent != .unavailable { page?.picks = nil }
    }
    /// What was picked under Play goes with the title it is about, however that one is started, and with no other.
    private func page(of item: MergedItem) -> TitlePageModel? {
        [model, upNext].compactMap(\.self).first { $0.merged.sharesCopy(with: item) }
    }
    private func act(_ action: TitlePageAction) {
        switch action {
        case .season(let season): model.season = season
        case .play: Task { await play() }
        case .source(let id):
            guard let page = playing(in: presentation) else { return }
            page.select(copyRows(for: page, destination: nil).first { $0.id == id }?.copy) { copy(for: page) }
        case .audio(let index):
            if let page = playing(in: presentation), let copy = copy(for: page) { page.pick(audio: index, of: copy) }
        case .subtitle(let index):
            if let page = playing(in: presentation), let copy = copy(for: page) { page.pick(subtitle: index, of: copy) }
        case .episode(let id):
            if let episode = model.episodes.first(where: { $0.id == id }) {
                let target = remote.destinationTarget
                Task { await send(episode, to: target) }
            }
        case .episodeOn(let id, let target):
            if let episode = model.episodes.first(where: { $0.id == id }) { Task { await send(episode, to: target) } }
        case .episodeHere(let id):
            if let episode = model.episodes.first(where: { $0.id == id }) {
                let page = page(of: episode)
                remote.playHere(episode, page?.selected, nil, page?.picks, server)
                page?.takePicks(prefs: .shared)
            }
        case .episodeFromStart(let id):
            if let episode = model.episodes.first(where: { $0.id == id }) {
                let target = remote.destinationTarget
                Task { await send(episode, to: target, start: 0) }
            }
        case .newPlaylist(let name):
            let item = model.merged
            Task {
                if await library.createPlaylist(named: name, with: item, failing: down) {
                    playNotices?.show(PlayNotice(.added, to: name))
                } else { playlistFailed = true }
            }
        case .extra(let id):
            if let item = model.extras.first(where: { $0.id == id }) {
                let target = remote.destinationTarget
                Task { await send(item, to: target) }
            }
        case .playlist(let id):
            if let row = library.playlistRows(for: model.merged).first(where: { $0.id == id })?.adding(model.selected) {
                Task {
                    let done = await library.add(row)
                    playNotices?.show(PlayNotice(done, to: row.title))
                    playlistFailed = done == .failed
                }
            }
        case .favorite: change(favorite: !home.projectWatched(model.merged).isFavorite)
        case .menu(let entry):
            runTitleMenuEntry(entry, item: model.merged, home: home, trakt: trakt, downloads: downloads, undo: undo,
                question: $question, play: { fromBeginning in Task { await play(fromBeginning: fromBeginning) } },
                download: { startTitleDownload(nil) }, openWeb: { if let url = presentation.web { openURL(url) } },
                trailer: playTrailer, tracksChanged: { tracksRevision += 1 }, didRemove: { removed += 1 },
                traktFailed: reportTraktFailure)
        }
    }
    private func playTrailer() {
        if let trailer = model.extras.first(where: { $0.representative.type == .trailer }) {
            let target = remote.destinationTarget
            Task { await send(trailer, to: target) }
        }
        else if let url = presentation.trailer { openURL(url) }
    }

    private func reportTraktFailure(_ failure: TraktChangeFailure?) {
        guard let failure else { return }
        traktFailure = failure
        traktFailures += 1
    }

    private func change(favorite: Bool) {
        let title = model.merged
        Task { await home.change(title, favorite: favorite) }
    }
}

extension View {
    /// A Trakt rating or watchlist change that wasn't saved: the error buzz, then an alert that says so.
    func traktFailureAlert(_ failure: TraktChangeFailure?, trigger: Int) -> some View {
        modifier(TraktFailureAlert(failure: failure, trigger: trigger))
    }
}

private struct TraktFailureAlert: ViewModifier {
    let failure: TraktChangeFailure?
    let trigger: Int
    @State private var showing = false
    func body(content: Content) -> some View {
        content
            .touchHaptic(.error, trigger: trigger)
            .onChange(of: trigger) { _, _ in showing = true }
            .alert(TraktChangeFailure.title, isPresented: $showing, presenting: failure) { _ in
                Button("OK", role: .cancel) {}
            } message: { Text($0.message) }
    }
}
#endif
