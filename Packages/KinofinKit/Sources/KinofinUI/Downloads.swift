import AppKit
import KinofinKit
import KinofinModels
import SwiftUI

// `DownloadOffer`, what the menus offer for a title's download, is KinofinModels' (`ItemMenuRule`), shared with iOS.

/// The words for the download copy menu and its cards.
enum DownloadText {
    /// "58 GB from edinburgh, about 10 min": the time only where playback has seen what that server streams at.
    static func copyLine(_ copy: PlayableCopy, linkSpeed: Int?) -> String {
        guard let bytes = copy.source.size, bytes > 0 else { return "from \(copy.serverName)" }
        let line = "\(DownloadManifest.size(bytes)) from \(copy.serverName)"
        guard let linkSpeed, linkSpeed > 0 else { return line }
        return "\(line), about \(RequestsRules.span(Double(bytes) * 8 / Double(linkSpeed)))"
    }
}

extension LibraryModel {
    /// The downloads to show. Those from a server only somebody else here is on keep their files and their place in the
    /// queue until that person is chosen again; from one nobody is on any more, they are still here to remove.
    var shownDownloads: [Download] { downloads.downloads.filter { session.others(on: $0.manifest.serverID) == nil } }

    /// The download of any of the title's copies: one per title.
    func download(of item: MergedItem) -> Download? {
        downloads.downloads.first { d in
            item.copies.contains { $0.serverID == d.manifest.serverID && $0.item.id == d.manifest.itemID }
        }
    }

    // MARK: Playing them

    /// The downloads that play, of those `wanted`: all here, and not deleted in Finder since. The disk is asked only about
    /// these: a title's page asked it about every download, ten times whenever it was drawn.
    private func playable(_ wanted: (SavedFile) -> Bool) -> [SavedFile] {
        downloads.downloads.compactMap { download in
            guard download.state == .done else { return nil }
            let file = SavedFile(store: downloadStore, manifest: download.manifest)
            return wanted(file) && session.others(on: download.manifest.serverID) == nil && file.isThere ? file : nil
        }
    }

    /// The download `copy` means, for the player.
    func savedFile(_ copy: PlayableCopy) -> SavedFile? {
        playable { $0.matches(copy) }.first.map { SavedFile(store: downloadStore, manifest: $0.manifest, among: shownDownloads.filter { $0.state == .done }) }
    }

    /// The title's downloads as their files are, which play whatever their servers say. Where it was left stays as the
    /// title has it.
    func savedCopies(of item: MergedItem) -> [(serverID: String, item: BaseItem)] {
        func copy(_ file: SavedFile) -> ItemCopy? {
            item.copies.first { $0.serverID == file.manifest.serverID && $0.item.id == file.manifest.itemID }
        }
        return playable { copy($0) != nil }.compactMap { file in
            guard let copy = copy(file), var saved = file.item else { return nil }
            saved.userData = copy.item.userData ?? saved.userData
            return (copy.serverID, saved)
        }
    }

    /// `copies`, and the downloads of the title they don't have.
    func withSaved(_ copies: [PlayableCopy], of item: MergedItem) -> [PlayableCopy] {
        copies + self.copies(savedCopies(of: item).filter { saved in !copies.contains { $0.serverID == saved.serverID && $0.itemID == saved.item.id } })
    }

    /// A title by a server's ID for it: as the server has it, else as it was saved with its download.
    func title(_ itemID: String, on serverID: String) async -> BaseItem? {
        guard let client = client(for: serverID) else { return nil }
        let ask = Task { try? await client.item(id: itemID) }
        guard let file = playable({ $0.manifest.serverID == serverID && [$0.manifest.itemID, $0.manifest.seriesID].contains(itemID) }).first
        else { return await ask.value }
        let saved = file.manifest.itemID == itemID ? file.item : downloadStore.series(for: file.manifest)
        if failingIDs.contains(serverID), saved != nil { return saved }
        return (await ask.value(within: savedWait) ?? nil) ?? saved
    }

    /// Finished, from the servers signed in to.
    var finished: [Download] { shownDownloads.filter { $0.state == .done && client(for: $0.manifest.serverID) != nil } }

    /// What is here, a show's episodes as the one show: the Downloads page's last row.
    var onThisMac: [MergedItem] {
        DownloadRow.rows(finished, item: item(of:), server: serverName, rates: [:]).first?.1.map(\.item) ?? []
    }

    /// Continue Watching with no server. An episode deleted in the Finder leaves its show's place there to the next one.
    var savedUnderWay: [MergedItem] {
        let here = finished.filter {
            item(of: $0).userData?.playbackPositionTicks ?? 0 == 0
                || SavedFile(store: downloadStore, manifest: $0.manifest).isThere
        }
        return SavedFile.underWay(here, item: item(of:)).map(savedTitle)
    }
    func savedTitle(_ download: Download) -> MergedItem {
        MergedItem(id: download.id, copies: [ItemCopy(serverID: download.manifest.serverID, item: item(of: download))])
    }

    /// Where a title stopped, into its download's own details, whether the file played or its server's stream.
    func noteStop(_ copy: PlayableCopy, at ticks: Int64, runtime: Int64, credits: Int64?) {
        guard let download = downloads.download(Download.id(serverID: copy.serverID, itemID: copy.itemID)) else { return }
        SavedFile(store: downloadStore, manifest: download.manifest).saveStop(at: ticks, runtime: runtime, credits: credits)
        forgetSaved(download.id)
    }

    /// What was watched on other devices, into the downloads' details, as on iPhone and iPad. Never from a list saved
    /// yesterday: it is written down, and an old mark would be back for good.
    func learnDownloads() async {
        let learned = await SavedFile.learnStates(
            of: finished, store: downloadStore, held: { item(of: $0) }, waiting: titles.pending,
            client: { client(for: $0) },
            titles: { heldForSearch(saved: false) ?? [] }, project: { homeModel.projectWatched($0, server: $1) }
        ) { Set(finished.map(\.id)) }
        for id in learned { forgetSaved(id) }
    }

    /// Marked watched or not, or made a favourite or not, there too.
    func saveChange(server: String, itemID: String, _ kind: StateChange.Kind, includesEpisodes: Bool, at: Date) {
        for download in downloads.downloads where download.manifest.serverID == server
            && (download.manifest.itemID == itemID || (includesEpisodes && download.manifest.seriesID == itemID)) {
            SavedFile(store: downloadStore, manifest: download.manifest).saveChange(kind, at: at)
            forgetSaved(download.id)
        }
        guard case .played(false) = kind else { return }
        let id = Download.id(serverID: server, itemID: itemID)
        forgetElsewhere { $0 == id || includesEpisodes && $1 == itemID && $0.hasPrefix("\(server)/") }
    }

    /// Their own server's word counts again: it has heard by now, or they were marked as unwatched.
    func forgetElsewhere(_ gone: (_ id: Download.ID, _ show: String) -> Bool) {
        let noted = remembers?.watchedElsewhere ?? [:], left = noted.filter { !gone($0.key, $0.value) }
        if left.count < noted.count { remembers?.watchedElsewhere = left }
    }

    /// Its details were written: read again by whatever shows them.
    private func forgetSaved(_ id: Download.ID) {
        downloadItems[id] = nil
        savedRevision += 1
    }

    /// What the title's menus offer; nil for what has no file (a show, a collection) or a server that refuses.
    func downloadOffer(_ item: MergedItem) -> DownloadOffer? {
        DownloadRules.offer(item, downloads: downloads.downloads, forbiddenServers: downloads.forbiddenServers) {
            downloads.rests($0)
        }
    }

    /// Use the preferred server when it answers and allows downloads.
    func downloadable(_ copies: [PlayableCopy], playFrom: String? = nil) -> [PlayableCopy] {
        let forbidden = downloads.forbiddenServers
        let allowed = copies.filter { !forbidden.contains($0.serverID) }
        let setting = playFrom ?? CopyRule.playFrom(remembers ?? .shared)
        return CopyRule.downloadCopies(allowed, prefer: CopyRule.playFromServer(setting), down: failingIDs)
    }

    /// What Download adds while none of the title's servers is in reach; nil while one is, which is asked instead.
    func queuedCopy(_ item: MergedItem) -> PlayableCopy? {
        let away = unreachableIDs.union(homeModel.signedOutIDs).union(downloads.forbiddenServers)
        return item.copies.allSatisfy { away.contains($0.serverID) } ? queued(item) : nil
    }
    private func queued(_ item: MergedItem) -> PlayableCopy? {
        CopyRule.queued(
            item, picked: loadedDetail(item)?.model.selected, saved: homeModel.titlePages.saved, names: accounts.names,
            display: display(), excluding: homeModel.signedOutIDs.union(downloads.forbiddenServers),
            prefer: CopyRule.playFromServer(remembers ?? .shared))?.copy
    }

    /// Download from a tile, which knows no copies: one is downloaded at once; from several the person picks. Never
    /// a guess between copies, but with no server to say which there are.
    func startDownload(_ item: MergedItem) async {
        await ready(for: item)
        let (page, asked) = (detail(item), detailServers)
        await page.load()
        // Switch User since: what the last person asked for is dropped without a word, as on iPhone and iPad.
        guard page.merged.copies.allSatisfy({ detailServers.hasSamePerson(as: asked, on: $0.serverID) }),
            download(of: page.merged) == nil
        else { return }
        let copies = downloadable(page.copies)
        if copies.count == 1 {
            startDownload(page.merged, copy: copies[0])
        } else if copies.count > 1 {
            choosingDownload = (page.merged, copies)
        } else if let copy = queued(page.merged) {
            startDownload(page.merged, copy: copy, away: true)
        } else {
            cards.show(
                CornerCard(
                    symbol: "exclamationmark.circle.fill", symbolColor: .orange, title: TouchDownloads.cantStart,
                    detail: awayNote(page.merged) ?? DownloadRules.checkConnection))
        }
    }

    /// Download the copy at the chosen quality. Stop on the card takes it back. `away`: with no server in reach
    /// (`queuedCopy`), it waits for its own.
    func startDownload(_ item: MergedItem, copy: PlayableCopy, away: Bool = false) {
        // Its page can be from before its server went.
        let away = away || unreachableIDs.contains(copy.serverID)
        // The page's item, when it has been fetched: the tile's lacks the full details item.json keeps.
        let item = loadedDetail(item)?.merged ?? item
        takeBack([Download.id(serverID: copy.serverID, itemID: copy.itemID)])
        // One copy per title. A second Download (a slow tile clicked twice) would also bring a card whose Stop deletes
        // the first.
        guard download(of: item) == nil else { return }
        let base = item.copies.first { $0.serverID == copy.serverID }?.item ?? item.representative
        var manifest = DownloadRules.manifest(
            item: base, serverID: copy.serverID, source: copy.source, quality: downloadQuality, prefs: remembers ?? .shared)
        manifest.itemID = copy.itemID
        manifest.sourceID = copy.source.id ?? copy.itemID
        let wait = downloads.add([manifest], away: away)
        let id = Download.id(manifest)
        guard downloads.download(id) != nil else { return }
        // Nothing is asked of a server that is away: `retryDetails` brings the rest once it is back.
        keepBeside([(manifest, base)], client: away ? nil : client(for: copy.serverID))
        let name = DownloadRules.name(base)
        let stop = CornerCard.Action(label: "Stop") { [weak self] in self?.removeDownload(id) }
        if let wait {
            // Without room there is something to do; a server that is away comes back by itself.
            let away = wait == .unreachable
            cards.show(
                CornerCard(
                    symbol: away ? "arrow.down.circle.fill" : "externaldrive.fill",
                    symbolColor: away ? .secondary : .orange, title: "Waiting to Download \(name)",
                    detail: DownloadRules.waitingLine(wait, server: copy.serverName), action: stop))
        } else {
            cards.show(
                CornerCard(
                    symbol: "arrow.down.circle.fill", symbolColor: .accentColor, title: "Downloading \(name)",
                    detail: manifest.total > 0 ? DownloadManifest.size(manifest.total) : "", action: stop))
        }
    }

    /// Beside each new download: its item at once (the pages and the Downloads page name it from there), then the rest
    /// of what its pages need, one download after another.
    func keepBeside(_ added: [(DownloadManifest, BaseItem)], client: JellyfinClient?) {
        for (m, item) in added {
            downloadStore.saveItem(item, for: m)
            downloadItems[Download.id(m)] = item
        }
        guard let client else { return }
        // A season's episodes share their show and its pictures: asked for once, as on iPhone and iPad.
        let together = DownloadStore.Batch()
        Task { for (m, _) in added { await saveDetails(m, client: client, batch: together) } }
    }

    private func saveDetails(
        _ manifest: DownloadManifest, client: JellyfinClient, keepSaved: Bool = false, batch: DownloadStore.Batch? = nil
    ) async {
        let complete = await downloadStore.saveSidecars(
            manifest, client: client, preserveUserData: true, includeEmbeddedSubtitles: true, keepSaved: keepSaved,
            batch: batch, images: Self.savedArt)
        if downloads.noteDetails(manifest, complete: complete) { forgetSaved(Download.id(manifest)) }
    }

    /// What a quit or a server going away kept from coming, asked for again: at launch, and when a server returns.
    func retryDetails() async {
        guard !retryingDetails else { return }
        retryingDetails = true
        defer { retryingDetails = false }
        for manifest in downloads.downloads.map(\.manifest) where manifest.wantsDetails && !failingIDs.contains(manifest.serverID) {
            // As the one it came for, like on iPhone and iPad. A library closed to somebody else answers that there is
            // nothing, which counted as all there is, and the episode was without its subtitles for a day.
            guard let client = client(for: manifest.serverID), (manifest.ownerUserID ?? client.userID) == client.userID
            else { continue }
            await saveDetails(manifest, client: client, keepSaved: true)
        }
    }

    /// The pictures kept beside a download, at the widths the pages draw them: the Downloads page's poster (an
    /// episode's show's), the still on offline Home and on a show's page, and the page's backdrop and logo.
    static func savedArt(_ item: BaseItem, series: BaseItem?) -> [ImageRef] {
        let poster = Int(RequestTile.width * 2)
        let page = series ?? item
        return [
            item.seriesPoster(maxWidth: poster) ?? item.image(.primary, maxWidth: poster),
            StillTile.still(item, width: Int(EpisodeTile.width * 2)),
        ].compactMap { $0 } + TitlePage.art(MergedItem(serverID: page.serverID, item: page))
    }

    var downloadedIDs: Set<String> { Download.savedIDs(downloads.downloads) }

    /// Stops it if it runs and deletes its folder. If whoever uses Kinofin keeps its show, that doesn't bring it again for
    /// them. Somebody else who keeps the show has said nothing, and gets it again.
    func removeDownload(_ id: Download.ID, rememberDeclined: Bool = true) {
        if rememberDeclined, let manifest = downloads.download(id)?.manifest,
            let rule = rules.first(where: { $0.id == manifest.ruleID && owns($0) })
        {
            // "person/server/show/episode", as on iPhone and iPad.
            let key = [client(for: rule.serverID)?.userID, rule.id, manifest.itemID].compactMap(\.self)
            remembers?.declinedKeepEpisodes.insert(key.joined(separator: "/"))
        }
        downloads.remove(id)
        downloadItems[id] = nil
    }

    /// The title a download is of, from its folder.
    func item(of download: Download) -> BaseItem {
        _ = savedRevision
        if let item = downloadItems[download.id] { return item }
        let item =
            downloadStore.item(for: download.manifest)
            ?? BaseItem(id: download.manifest.itemID, name: "Untitled", serverID: download.manifest.serverID, type: .movie)
        downloadItems[download.id] = item
        return item
    }

    func serverName(_ serverID: String) -> String {
        allAccounts.first { $0.serverID == serverID }?.serverName ?? serverID
    }

    /// The finished file in Finder, or the folder of one still on its way.
    func showInFinder(_ download: Download) {
        guard let folder = try? downloadStore.folder(download.manifest), let file = try? downloadStore.fileURL(download.manifest)
        else { return }
        if FileManager.default.fileExists(atPath: file.path) {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        } else {
            NSWorkspace.shared.open(folder)
        }
    }

    /// The servers no longer have these: a card for each, once.
    func showGoneDownloads() {
        for manifest in downloads.gone {
            let item = downloadItems[Download.id(manifest)] ?? downloadStore.item(for: manifest)
            cards.show(
                CornerCard(
                    symbol: "exclamationmark.circle.fill", symbolColor: .orange,
                    title: DownloadRules.goneTitle(server: serverName(manifest.serverID)), detail: item.map(DownloadRules.name) ?? ""))
        }
        downloads.gone = []
    }
}

// MARK: Episodes

extension LibraryModel {
    /// Settings › Downloads › Remove Watched Downloads: off unless the person turned it on (owner, 2026-12-06).
    var removesWatched: Bool { remembers?.removeWatchedDownloads == true }

    private var downloadQuality: DownloadRules.Copy {
        (remembers ?? .shared).downloadQuality
    }

    /// Whether whoever uses Kinofin keeps it, as on iPhone and iPad. Somebody else's is out of sight and does nothing, also
    /// once they are signed out: it would fetch a show for a person who never asked, and is there again when they sign in.
    /// One from an older build names nobody, and is everybody's on its server.
    func owns(_ rule: DownloadRule) -> Bool {
        rule.ownerUserID.map { $0 == client(for: rule.serverID)?.userID } ?? (session.others(on: rule.serverID) == nil)
    }

    /// Their keep rule for the show, from whichever of its servers it keeps from.
    func rule(for show: MergedItem) -> DownloadRule? {
        rules.first { rule in
            owns(rule) && show.copies.contains { $0.serverID == rule.serverID && $0.item.id == rule.show.id }
        }
    }

    /// Keep the next episodes from `serverID`, or with nil no longer: one rule a show. What it downloaded stays.
    func keepNext(_ show: MergedItem, serverID: String?) async {
        if let old = rule(for: show) {
            // Not by its ID, which somebody else's rule for the show has too.
            rules.removeAll { $0 == old }
            if serverID == nil { clearKeepChoices(for: old.id) }
            else if old.serverID != serverID { remembers?.keepShowCounts[old.id] = nil }
        }
        if let serverID, let copy = show.copies.first(where: { $0.serverID == serverID }) {
            let prefs = remembers ?? .shared
            let id = Download.id(serverID: serverID, itemID: copy.item.id)
            let count = DownloadRules.keepCount(for: id, shows: prefs.keepShowCounts, fallback: DownloadRules.nextCount(prefs.keepDownloads))
            var rule = DownloadRule(serverID: serverID, show: copy.item, count: count)
            rule.ownerUserID = client(for: serverID)?.userID
            rules.append(rule)
        }
        downloadStore.saveRules(rules)
        if let rule = rule(for: show) { await evaluateRules([rule], announce: true) }
    }

    func setKeepCount(_ count: Int) async {
        rules = DownloadRules.counts(rules, shows: (remembers ?? .shared).keepShowCounts, default: count)
        downloadStore.saveRules(rules)
        await evaluateRules()
    }

    /// Each rule against what its server says now: the next unwatched episodes come, and with Remove Watched
    /// Downloads on, the rule's own episodes that were watched anywhere go, behind one Undo card. A server that doesn't
    /// answer is left for the next time: at launch, on a network change, and after playing.
    func evaluateRules(_ only: [DownloadRule]? = nil, announce: Bool = false) async {
        var watched: [Download] = []
        for rule in only ?? rules {
            // Before the ask and after it: what gets there meanwhile is in neither the answer nor what still waits.
            let (before, ended) = (waiting, watchedHere.count)
            let count = DownloadRules.keepCount(for: rule.id, shows: (remembers ?? .shared).keepShowCounts, fallback: rule.count)
            // After Switch User, the episodes the next person had watched were removed.
            guard count > 0, owns(rule), let client = client(for: rule.serverID),
                let episodes = try? await client.episodes(seriesID: rule.show.id, files: true),
                rules.contains(rule), self.client(for: rule.serverID)?.userID == client.userID
            else { continue }
            // Not one waiting on its Undo card: Undo would bring it back beside a second.
            var blocked = Set(removing.values.joined().map(\.id))
            let declined = remembers?.declinedKeepEpisodes ?? []
            for episode in episodes {
                // The Mac's builds up to 27 didn't write down who removed it: it stays away for everybody.
                let key = "\(rule.id)/\(episode.id)"
                guard declined.contains(key) || declined.contains("\(client.userID ?? "")/\(key)") else { continue }
                blocked.insert(Download.id(serverID: rule.serverID, itemID: episode.id))
            }
            let heard = episodes.filter { $0.userData?.played == true }
                .map { Download.id(serverID: rule.serverID, itemID: $0.id) }
            forgetElsewhere { id, _ in heard.contains(id) }
            let unheard = DownloadRules.watched(before + waiting, on: rule.serverID).union(watchedHere[ended...])
                .union((remembers?.watchedElsewhere ?? [:]).keys)
            // ponytail: one per title is checked on the rule's server only; an episode downloaded from the other server
            // comes again. Check the show page's merged episodes if both servers hold the show.
            let held = hereOrComing.filter { $0.manifest.serverID == rule.serverID }.map { d in
                // Somebody else can keep the show as well: what came for them stays.
                let isTheirs = (d.manifest.ownerUserID ?? client.userID) == client.userID
                return (
                    d.id, ruleID: isTheirs ? d.manifest.ruleID : nil,
                    episode: d.manifest.seriesID == rule.show.id ? item(of: d) : nil
                )
            }
            let plan = DownloadRules.keepPlan(rule, count: count, episodes: episodes, held: held,
                blocked: blocked, watchedPending: unheard, removeWatched: removesWatched)
            downloadEpisodes(
                DownloadRules.stamped(plan.add, seriesID: rule.show.id), serverID: rule.serverID, ruleID: rule.id,
                name: rule.show.name, card: announce)
            watched += plan.remove.compactMap { downloads.download($0) }
        }
        removeWithUndo(watched)
    }

    /// What is here, or on its way for whoever uses Kinofin. What waits for somebody else to come back is neither
    /// (`Downloader.rests`): a season or a kept show asks for it again, and it comes for them.
    private var hereOrComing: [Download] { downloads.downloads.filter { !downloads.rests($0) } }

    var hereOrComingIDs: Set<Download.ID> { Set(hereOrComing.map(\.id)) }

    /// Download Season: each episode of `season` that `serverID` has a file of, but those already here from either
    /// server, checked as a whole against the 20 GB free rule.
    func downloadSeason(_ show: MergedItem, season: Int, serverID: String) async {
        let name = "\(show.representative.name) \(season == 0 ? "Specials" : "Season \(season)")"
        let asked = detailServers
        let found: [BaseItem]? =
            if let server = asked.first(where: { $0.id == serverID }) {
                await PageBuilder.files(
                    of: [season], in: show, on: server, page: detail(show).episodes,
                    here: { hereOrComingIDs })
            } else { nil }
        // Switch User since: dropped as in `startDownload`, and the next person isn't told that it didn't work either.
        guard detailServers.hasSamePerson(as: asked, on: serverID) else { return }
        guard let episodes = found else {
            return cards.show(
                CornerCard(
                    symbol: "exclamationmark.circle.fill", symbolColor: .orange, title: "Can’t Reach \(serverName(serverID))",
                    detail: name))
        }
        guard !episodes.isEmpty else {
            return cards.show(
                CornerCard(
                    symbol: "exclamationmark.circle.fill", symbolColor: .orange, title: TouchDownloads.cantStart,
                    detail: DownloadRules.nothingToDownload))
        }
        takeBack(Set(episodes.map { Download.id(serverID: serverID, itemID: $0.id) }))
        let here = hereOrComing
        let ids = Set(here.map(\.id))
        let fresh = episodes.filter { !ids.contains(Download.id(serverID: serverID, itemID: $0.id)) }
        // Keep Next can have the first of them in line already.
        let rules = Set(show.copies.map { Download.id(serverID: $0.serverID, itemID: $0.item.id) })
        let kept = here.filter {
            $0.manifest.ruleID.map(rules.contains) == true && item(of: $0).parentIndexNumber ?? 0 <= season
        }
        downloads.putWithSeason(Set(kept.map(\.id)))
        downloadEpisodes(fresh, serverID: serverID, ruleID: nil, name: name, card: true)
    }

    /// Episodes of one server's show, each its first file, into their folders as one set; `card`: one card names
    /// them, "Downloading Harbour Lights Season 4" with "10 Episodes, 20 GB", or says why they wait.
    private func downloadEpisodes(
        _ episodes: [BaseItem], serverID: String, ruleID: String?, name: String, card: Bool
    ) {
        let added: [(DownloadManifest, BaseItem)] = episodes.compactMap { e in
            guard let source = e.mediaSources?.first else { return nil }
            var m = DownloadRules.manifest(
                item: e, serverID: serverID, source: source, quality: downloadQuality, ruleID: ruleID, prefs: remembers ?? .shared)
            if ruleID != nil { m.ownerUserID = client(for: serverID)?.userID }
            return (m, e)
        }
        guard !added.isEmpty else { return }
        let wait = downloads.add(added.map(\.0))
        keepBeside(added.filter { downloads.download(Download.id($0.0)) != nil }, client: client(for: serverID))
        guard card else { return }
        let total = added.map(\.0.total).sizeSum()
        if let wait {
            cards.show(
                CornerCard(
                    symbol: "externaldrive.fill", symbolColor: .orange, title: "Waiting to Download \(name)",
                    detail: DownloadRules.waitingLine(wait, server: serverName(serverID))))
        } else {
            let count = "\(added.count) \(added.count == 1 ? "Episode" : "Episodes")"
            cards.show(
                CornerCard(
                    symbol: "arrow.down.circle.fill", symbolColor: .accentColor, title: "Downloading \(name)",
                    detail: total > 0 ? "\(count), \(DownloadManifest.size(total))" : count))
        }
    }

    /// The player closed, or went on to the next episode, once its last report had gone. Watched through with Remove
    /// Watched Downloads on, the title's download goes behind an Undo card; and the rules look again, as what is next
    /// may have moved. `servers`: those of whoever watched it, when Switch User closed the player and somebody else uses
    /// Kinofin by now.
    func playbackEnded(_ copies: [PlayableCopy], finished: Bool, servers: [SignedInServer]? = nil) {
        if finished {
            let servers = servers ?? detailServers
            func id(_ copy: PlayableCopy) -> Download.ID { Download.id(serverID: copy.serverID, itemID: copy.itemID) }
            let playedIDs = Set(copies.map(id))
            // What came for somebody else who keeps the show stays, as in `evaluateRules`: they haven't watched it.
            let played = downloads.downloads.filter { d in
                let user = servers.first { $0.id == d.manifest.serverID }?.client.userID
                return playedIDs.contains(d.id) && (d.manifest.ownerUserID ?? user) == user
            }
            // For a rule that is asking now, which is the next person's after a switch.
            watchedHere += copies.filter { detailServers.hasSamePerson(as: servers, on: $0.serverID) }.map(id)
            // The last report went to the server that played it. No other is told, and it holds across a relaunch.
            for other in played where other.manifest.serverID != copies[0].serverID {
                remembers?.watchedElsewhere[other.id] = other.manifest.seriesID
            }
            if DownloadRules.removesAfterPlaying(finished: finished, removeWatched: removesWatched) { removeWithUndo(played) }
        }
        if !rules.isEmpty { Task { await evaluateRules() } }
    }

    /// Off the list at once, deleted when the card closes; Undo puts them back, a rule's episode as one of its own so
    /// the rule never takes it again. A quit before the card closes keeps the files.
    func removeWithUndo(_ list: [Download]) {
        let taken = list.compactMap { downloads.detach($0.id) }
        guard let first = taken.first else { return }
        let bytes = taken.reduce(0) { $0 + $1.bytes }
        var card = CornerCard(
            symbol: "trash.circle.fill", symbolColor: .secondary,
            title: taken.count == 1 ? "Removed \(DownloadRules.name(item(of: first)))" : "Removed \(taken.count) Downloads",
            detail: DownloadManifest.size(bytes))
        let id = card.id
        card.action = CornerCard.Action(label: "Undo") { [weak self] in
            for download in self?.removing.removeValue(forKey: id) ?? [] { self?.restore(download) }
        }
        card.closed = { [weak self] in
            for download in self?.removing.removeValue(forKey: id) ?? [] {
                self?.downloadStore.remove(download.manifest)
                self?.downloadItems[download.id] = nil
            }
        }
        removing[id] = taken
        cards.show(card)
    }

    /// Undo's: back on the list, a rule's episode as one of its own.
    private func restore(_ download: Download) {
        var download = download
        download.manifest.ruleID = nil
        downloads.attach(download)
    }

    /// Downloaded again while its Undo card shows: back as Undo brings it, never a fresh one in the folder the card
    /// deletes when it closes.
    func takeBack(_ ids: Set<Download.ID>) {
        for (card, list) in removing where list.contains(where: { ids.contains($0.id) }) {
            removing[card] = list.filter { !ids.contains($0.id) }
            for download in list where ids.contains(download.id) { restore(download) }
        }
    }

    /// Settings' Remove All: every download shown, and their rules, which would otherwise fetch theirs again.
    func removeAllDownloads() {
        for download in shownDownloads { removeDownload(download.id, rememberDeclined: false) }
        let ended = rules.filter(owns)
        rules.removeAll(where: owns)
        for rule in ended { clearKeepChoices(for: rule.id) }
        downloadStore.saveRules(rules)
    }

    private func clearKeepChoices(for ruleID: String) {
        // Somebody else who keeps the show would have the episodes back that were deleted from it.
        guard let remembers, !rules.contains(where: { $0.id == ruleID }) else { return }
        remembers.keepShowCounts[ruleID] = nil
        remembers.declinedKeepEpisodes = remembers.declinedKeepEpisodes.filter { !"/\($0)".contains("/\(ruleID)/") }
    }
}
