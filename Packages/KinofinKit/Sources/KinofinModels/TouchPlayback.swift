import Foundation
import KinofinKit
import Observation
import QuartzCore
#if os(iOS)
import os
import UIKit
#endif

/// What plays on the phone: Play with This iPhone chosen finds the title's copies, picks one for this screen and
/// link, and opens the player on it. One at a time; a new Play closes the last.
@MainActor @Observable public final class TouchPlayback {
    public private(set) var player: TouchPlayerModel?
    /// The title a Play is still finding a copy of. The player opens on it at once, loading, rather than after the
    /// fetch; nil again once the player has its model or nothing could be played. With it the last `problem` is over: a
    /// title sent to this iPad waited behind that one's alert until somebody closed it.
    public private(set) var preparing: String? { didSet { if preparing != nil, problem != nil { problem = nil } } }
    public enum Phase: Equatable {
        case idle, preparing(String), playing(UUID)
    }

    public var phase: Phase {
        if let preparing { return .preparing(preparing) }
        if let player { return .playing(player.id) }
        return .idle
    }
    /// Why the last Play found nothing to play, or the player gave up.
    public var problem: String? { didSet { (retry, offersDiagnostics, problems) = (nil, false, problems &+ 1) } }
    /// Which one it is: two titles can fail in the same words.
    public private(set) var problems = 0
    /// Opens the title whose player gave up again, where it stopped, or the one whose server gave no answer.
    public private(set) var retry: (@MainActor () -> Void)?
    /// Share Diagnostics beside `retry`: trying the same title again has failed too.
    public private(set) var offersDiagnostics = false
    @ObservationIgnored private var failures = RepeatedFailure()
    /// Makes `retry` from the player giving up: by the time anyone taps it, that player is gone.
    @ObservationIgnored private var replay: ((TouchPlayerModel) -> @MainActor () -> Void)?
    public internal(set) var moving = false
    public internal(set) var movingTo: RemoteTarget.ID?
    public internal(set) var moveIssue: String?
    /// Each Play has its own from the moment it is chosen: the last one plays.
    @ObservationIgnored private var ticket = 0 { didSet { sent = nil } }
    /// What another device sent last, while its title is looked for (`receive`). Gone once something is started or closed
    /// here: that came later.
    @ObservationIgnored var sent: UUID?
    /// The title whose card came up last, with its copies as its Play finds them. Good for a minute, as a page's are.
    @ObservationIgnored private var ahead: (of: ItemCopy, at: ContinuousClock.Instant, found: Task<Found, Never>)?
    private typealias Found = (
        title: MergedItem, details: [(serverID: String, item: BaseItem)], servers: [SignedInServer]
    )
    /// The title on the card, open already and out of sight (`openAhead`). It goes as the card does.
    @ObservationIgnored private var ready: TouchPlayerModel?
    /// The channels not given back yet. Each is somebody's tuner, and outlives its player by its Close.
    private var held: [LivePlayback] = []
    /// The servers a TV channel is held on, also while it closes: this device's socket there has to outlive that, or the
    /// server closes the channel a second time, for somebody else who watches it.
    public var channelServers: Set<String> { Set(held.map(\.serverID)) }
    /// The servers as they are now, for a channel still held (`LivePlayback.follow`).
    public func follow(_ servers: [SignedInServer]) { for live in held { live.follow(servers) } }
    /// By server, the channel whose Stopped is on its way: nobody waited for it, and the next title's start goes after it.
    @ObservationIgnored private var leaving: [String: PlaybackReporter] = [:]
    /// Makes a title's player; a test gives it a player of its own.
    @ObservationIgnored var makeModel:
        @MainActor (PlayableCopy, BaseItem, JellyfinClient, PlaybackStart, Preferences) -> TouchPlayerModel = {
            TouchPlayerModel(copy: $0, item: $1, client: $2, start: $3, prefs: $4)
        }
    @ObservationIgnored public var scrobbler: ((BaseItem, String, String?, Bool) -> @MainActor (TraktScrobble.Action, Double) -> Void)?
    @ObservationIgnored public var reported: ((SignedInServer, PlayableCopy, StateChange.Kind?) async -> Void)?

    /// The servers as they are now, `finding` looked for at its other addresses first. A title plays for hours: what
    /// follows it is asked for where its server is by then, not where it was at Play.
    @ObservationIgnored package var currentServers: ((_ finding: String?) async -> [SignedInServer])?
    @ObservationIgnored public var pendingChanges: () -> [StateChange] = { [] }
    /// A playlist's or a collection's titles as its page shows them (`PageBuilder.titles`).
    @ObservationIgnored public var shown: @MainActor ([MergedItem]) -> [MergedItem] = { $0 }
    /// What the title's page has just been told (`HomeModel.answersForPlay`): the servers aren't asked for it twice.
    @ObservationIgnored public var known: @MainActor (_ title: MergedItem, _ down: Set<String>) -> [ItemCopy]? = { _, _ in nil }
    @ObservationIgnored public var whyItCantPlay: ((MergedItem) async -> (why: String, canRetry: Bool)?)?
    public var downloads: TouchDownloads?
    public let serverSpeed: ServerSpeed?
    /// Keeps the app running while the next title is found and opened, or this one moves to another device; what it
    /// returns lets go. A test counts them.
    @ObservationIgnored var staysAwake: @MainActor () -> @MainActor () -> Void = {
        #if os(iOS)
        let hold = BackgroundHold()
        return { hold.end() }
        #else
        return {}
        #endif
    }
    /// How `answers` waits; a test ends the wait itself.
    @ObservationIgnored var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    public init(serverSpeed: ServerSpeed? = nil) { self.serverSpeed = serverSpeed }

    /// `playFrom`: the server whose own library it was opened from. It plays from there while it can, and so does what
    /// follows it, whatever Settings say. `ticket`: the one it has already, its title having been looked for first. `told`:
    /// what the servers said of the title while its card was up.
    public func play(
        _ merged: MergedItem, explicit: PlayableCopy?, start: PlaybackStart, servers: [SignedInServer], down: Set<String>,
        display: DisplayCapabilities, prefs: Preferences = .shared, preferDownload: Bool = false,
        tried: Set<PlayableCopy.ID> = [], queue: [ItemCopy]? = nil, picks: TrackPicks? = nil, playFrom: String? = nil,
        ticket given: Int? = nil, told: [(serverID: String, item: BaseItem)]? = nil
    ) async {
        let speedDeadline = ContinuousClock.now + .milliseconds(1500)
        if given == nil { ticket &+= 1 }
        let ticket = ticket
        // The servers as they are by then, none left out: whether one is back is what trying again asks.
        let again: @MainActor () -> Void = { [weak self, merged, queue] in
            self?.tryAgain(merged, finding: explicit?.serverID ?? merged.copies.first?.serverID, else: servers) { servers, ticket in
                await self?.play(merged, explicit: explicit, start: start, servers: servers, down: [], display: display, prefs: prefs,
                    preferDownload: preferDownload, tried: tried, queue: queue, picks: picks, playFrom: playFrom, ticket: ticket)
            }
        }
        preparing = merged.title
        // Whatever ends this Play without a player (nothing to play, closed while loading, a newer Play) stops the wait.
        defer { if ticket == self.ticket, player == nil { preparing = nil } }
        // Another title than the one opened ahead, or that one from another file or place: it goes.
        let ready = ready.flatMap { ready in merged.copies.contains { $0.item.id == ready.item.id } ? ready : nil }
        if ready != nil { self.ready = nil }
        ready?.isTaken = true
        defer { if let ready, player !== ready { Task { await ready.stop() } } }
        let last = ready == nil ? nil : player?.reporter
        await close(invalidate: false, handsOver: ready != nil)
        guard ticket == self.ticket else { return }
        if merged.representative.type == .channel {
            guard let copy = merged.copies.first, let server = servers.first(where: { $0.id == copy.serverID }),
                server.client.token != nil
            else { return await cannotPlay(merged, prefs: prefs, again: again) }
            let model = channel(merged, copy, on: server, named: servers.names[server.id] ?? "", prefs: prefs)
            if let last = last ?? leaving[server.id] { model.reporter.follow(last) }
            replay = { _ in again }
            player = model
            preparing = nil
            return
        }
        let asked = merged.id
        var merged = merged
        var queue = queue
        var down = down
        // A playlist or collection is a folder with no files: it plays its first unwatched entry (a show among them
        // then resolves below), then the rest, in order, as the Mac's does.
        if ItemKind.playableLists.contains(merged.representative.type) {
            let titles = await PageBuilder.titles(in: merged, servers: servers, down: down, shown: shown)
            guard ticket == self.ticket, !Task.isCancelled else { return }
            guard let titles else { return await cannotPlay(merged, prefs: prefs, again: again) }
            // Nothing is wrong, and trying again won't help.
            guard let set = PageRules.playThrough(titles, collection: merged.representative.type == .boxSet)
            else { problem = EmptyStateWords.nothingToPlay(in: merged.title); return }
            merged = set.first
            queue = set.rest?.map { $0.copies[0] }
        }
        // A show plays its next episode, as its page's Play does.
        if merged.representative.type == .series {
            // Its server away, a downloaded show plays on from what is here.
            let next = await PageBuilder.nextEpisode(of: merged, servers: servers, down: down,
                saved: downloads.map { downloads in SavedTitles(store: downloads.store) { downloads.finished } },
                pending: { pendingChanges() })
            guard ticket == self.ticket, !Task.isCancelled else { return }
            // None, or not known because its servers didn't answer: either way nothing plays, and it says so.
            guard let episode = next.episode else { return await cannotPlay(merged, prefs: prefs, again: again) }
            // No server gave it: none is waited for again, for the episode.
            if case .here = next { down.formUnion(servers.map(\.id)) }
            merged = episode
        }
        let saved = saved(merged)
        // Tracks were picked on one copy: that one is waited for, as one picked by hand is.
        let wanted = explicit ?? picks.flatMap { down.contains($0.copy.serverID) ? nil : $0.copy }
        let fromDownload = preferDownload && !saved.isEmpty
        // Only the title chosen itself, as its page has it with the copy that was picked. One found here, tried again or
        // following another asks; and one that is on this device, which plays though its server went away since.
        let known = known(merged, down)
        let knows = known?.contains { copy in wanted.map { $0.serverID == copy.serverID && $0.itemID == copy.item.id } ?? true } == true
        var fetched: [(serverID: String, item: BaseItem)]
        if let known, knows, merged.id == asked, given == nil, tried.isEmpty, saved.isEmpty {
            fetched = known.map { ($0.serverID, $0.item) }
        } else if let told, !told.isEmpty, merged.id == asked {
            fetched = told
        } else {
            // From Downloads too: the file plays, from where the title was left on any device.
            fetched = await Self.answers(within: saved.isEmpty ? nil : .seconds(3), sleep: sleep) { [merged, down] in
                await PageBuilder.details(merged, servers: servers,
                    skipping: down, until: CopyRule.enough(for: merged, explicit: wanted, setting: playFrom ?? CopyRule.playFrom(prefs), down: down))
            }
        }
        // Unless the download knows a newer one, from another server that has the title too (`TouchDownloads.learnStates`).
        for at in fetched.indices {
            guard let mine = saved.first(where: { $0.serverID == fetched[at].serverID && $0.item.id == fetched[at].item.id })?.item.userData,
                let date = mine.lastPlayedDate, date > fetched[at].item.userData?.lastPlayedDate ?? .distantPast else { continue }
            var data = fetched[at].item.userData ?? UserData()
            (data.playbackPositionTicks, data.lastPlayedDate) = (mine.playbackPositionTicks, date)
            fetched[at].item.userData = data
        }
        let found = fetched + saved.filter { saved in !fetched.contains { $0.serverID == saved.serverID && $0.item.id == saved.item.id } }
        guard ticket == self.ticket, !Task.isCancelled else { return }
        let names = servers.names
        let copies = PageRules.copies(fromDownload ? saved : fetched + saved, names: names)
        let candidates = copies.filter { !down.contains($0.serverID) || downloads?.local($0) != nil }
        let streamServers = Set(candidates.map(\.serverID))
        let setting = CopyRule.playFrom(prefs, openedFrom: playFrom, among: streamServers,
            saved: Set(candidates.filter { downloads?.local($0) != nil }.map(\.serverID)))
        var speeds: [String: Int] = [:]
        if let serverSpeed, explicit == nil, !fromDownload, setting == CopyRule.automatic, candidates.count > 1 {
            let answered = streamServers.intersection(fetched.map(\.serverID))
            let clients = Self.speedClients(servers, answering: answered)
            if streamServers.count > 1 {
                serverSpeed.start(clients)
                speeds = await serverSpeed.rates(for: clients, waitingUntil: speedDeadline)
                guard ticket == self.ticket, !Task.isCancelled else { return }
            } else {
                speeds = serverSpeed.rates(for: clients)
            }
        }
        let chosen = choose(explicit == nil ? candidates : copies, explicit: explicit, picks: picks, setting: setting, speeds: speeds, display: display, prefs: prefs)
        let fresh = PageRules.answered(merged, found: found)
        guard let copy = chosen, let server = servers.first(where: { $0.id == copy.serverID }),
            let item = PlayerPolicy.item(for: copy, in: fresh.copies) ?? PlayerPolicy.item(for: copy, in: merged.copies)
        else { return await cannotPlay(merged, prefs: prefs, again: again) }
        let client = server.client
        // The items just fetched hold the latest resume point; the shelf's can predate the last session.
        let position: PlaybackStart = if case .resume(let ticks) = start {
                resumed(found.isEmpty ? merged : fresh, explicit: ticks)
        } else {
            start
        }
        var file = downloads.flatMap { downloads in downloads.local(copy).map { SavedFile(store: downloads.store, manifest: $0) } }
        if let saved = file, !fromDownload, fetched.contains(where: { $0.serverID == copy.serverID && $0.item.id == copy.itemID }),
            !saved.plays(copy, audio: picks?.on(copy).audio, answering: true, rate: speeds[copy.serverID] ?? prefs.streamRate(for: copy.serverID), display: display, prefs: prefs) {
            // It was downloaded so as not to come over cellular.
            #if os(iOS)
            let cellular = await isOnCellularNetwork()
            guard ticket == self.ticket, !Task.isCancelled else { return }
            if !cellular { file = nil }
            #else
            file = nil
            #endif
        }
        let taken = file == nil && picks == nil && ready?.opens(copy, at: position, on: client) == true
        let model = (taken ? ready : nil) ?? makeModel(file?.asSaved(copy) ?? copy, item, client, position, prefs)
        // The one before is still telling its server where it stopped (`close`). Sooner than that, this one's start was ended
        // with it.
        if let last = last ?? leaving[copy.serverID] { model.reporter.follow(last) }
        model.localManifest = file?.manifest
        if let picks {
            model.requestedTracks = picks.on(model.copy)
            picks.remember(for: item, on: model.copy, in: prefs)
        }
        model.serverSpeed = serverSpeed
        if model.localManifest == nil, let rate = speeds[copy.serverID], let bitrate = copy.source.bitrate,
            bitrate > LinkSpeed.start(rate) {
            model.automaticBitrateLimit = LinkSpeed.start(rate)
        }
        if let downloads { model.localStore = downloads.store }
        model.localDownloads = downloads
        model.closed = { [weak downloads, weak model] ticks, runtime, credits in
            await downloads?.playbackClosed(
                copy: copy, user: client.userID, ticks: ticks, runtime: runtime, credits: credits,
                report: model?.reporter.boundary)
        }
        model.reporter.took = { [weak downloads, weak model] ticks in
            guard let model else { return }
            // What the server made of the same report: it knows of no credits.
            downloads?.keepPlace(
                copy: copy, user: client.userID, ticks: ticks, runtime: PlaybackClock.ticks(model.duration),
                credits: nil)
        }
        let title = fresh.copies.isEmpty ? merged : fresh
        model.moveItem = title
        model.queue = queue?.map(\.item)
        model.clients = Self.speedClients(servers, answering: Set(servers.map(\.id)))
        // Only reachable copies, and never one this Play has already tried: a fallback can't go back to one. A download's
        // are the other downloads: a stream only takes its place when the person picks it.
        model.alternatives = Self.alternatives(to: copy, in: candidates).filter {
            !tried.contains($0.id) && (downloads?.local($0) != nil
                || (model.localManifest == nil && CopyChoice.streamsSmoothly($0, speed: speeds[$0.serverID]) != false))
        }
        let networkDown = serverSpeed.map { $0.path == nil } ?? false
        let offline = model.localManifest != nil && (down.contains(copy.serverID) || networkDown)
        if let scrobbler { model.scrobble = scrobbler(item, copy.serverID, client.userID, offline) }
        model.reporter.reported = { [weak self] waiting in await self?.reported?(server, copy, waiting) }
        model.session.currentClient = { [weak self] finding in
            await self?.currentServers?(finding ? copy.serverID : nil).first { $0.id == copy.serverID }?.client
        }
        model.session.onPlayed = { [weak self] in self?.failures.worked() }
        // On this device, or its server answers: with the phone's own connection gone none does, and the title waits for its
        // own. The first that does is put where the player looks first.
        model.session.otherPlays = { [weak self, weak model] in
            for (place, other) in (model?.alternatives ?? []).enumerated() where other.serverID != copy.serverID {
                if self?.downloads?.local(other) == nil {
                    let servers = await self?.currentServers?(other.serverID) ?? servers
                    guard let client = servers.first(where: { $0.id == other.serverID })?.client, client.token != nil,
                        await Self.answers(within: .seconds(3), { try? await client.publicInfo().id }) == other.serverID
                    else { continue }
                }
                model?.alternatives.swapAt(0, place)
                return true
            }
            return false
        }
        // Asked for while the card is up, as on the Mac: at the switch the title, then a speed test of up to five seconds,
        // followed one another. What follows a download waits for no server.
        model.session.onUpNext = { [weak self, weak model] episode in
            guard let self, let model, model.localManifest == nil else { return }
            let source = queue?.first { $0.item.id == episode.id } ?? ItemCopy(serverID: copy.serverID, item: episode)
            // As the player asks: AVPlayer waits for no test.
            let testsSpeed = model.engineKind == .mpv && model.quality == .original
            let found = Task { () -> Found in
                let servers = await self.currentServers?(source.serverID) ?? servers
                let next = await Self.everyCopy(of: source, playing: title, servers: servers, down: down)
                let enough = CopyRule.enough(
                    for: next, explicit: nil, setting: playFrom ?? CopyRule.playFrom(prefs), down: down)
                let details = await PageBuilder.details(next, servers: servers, skipping: down, until: enough)
                if testsSpeed {
                    let clients = Self.speedClients(servers, answering: Set(details.map(\.serverID)))
                    let copies = PageRules.copies(details, names: [:])
                    // Nothing to choose between, and it starts untested: every card had loaded 1.5 MB for it.
                    let carried =
                        copies.count == 1 && self.saved(next).isEmpty
                        && clients[copies[0].serverID].map {
                            self.serverSpeed?.carries(copies[0].source.bitrate, from: copies[0].serverID, $0) == true
                        } == true
                    if !carried { self.serverSpeed?.start(clients) }
                }
                return (next, details, servers)
            }
            ahead = (source, .now, found)
            // Then the title itself, beside the one playing. It goes with the card, unless its Play has taken it by then.
            Task {
                let wanted = { @MainActor [weak self, weak model] in
                    guard let self, let model, self.player === model else { return false }
                    #if os(iOS)
                    // In the background iOS takes a player's decoder away, and nobody puts this one's back.
                    if UIApplication.shared.applicationState == .background { return false }
                    #endif
                    return !model.airPlayVideo && (model.session.upNext?.id == episode.id || model.session.findsNext)
                }
                guard
                    let next = await self.next(
                        await found.value, after: model, down: down, playFrom: playFrom, display: display,
                        prefs: prefs, while: wanted)
                else { return }
                await self.hold(next, beside: model, while: wanted)
            }
        }
        model.playEpisode = { [weak self, weak model] episode, fromStart, unattended in
            guard let self, let model else { return }
            let timer = model.session.sleepTimer
            // The playlist's next entry keeps the rest of it queued; any other episode (the show's next, one picked
            // in the panel) follows its show.
            let queued = queue?.firstIndex { $0.item.id == episode.id }
            let rest = queued.flatMap { at in queue.map { Array($0[(at + 1)...]) } }
            let source = queued.flatMap { at in queue?[at] } ?? ItemCopy(serverID: copy.serverID, item: episode)
            // A downloaded title played without its server: what follows it doesn't wait for one either.
            let finding = model.localManifest == nil ? source.serverID : nil
            // The next one's own download, when there is one, plays rather than a better stream.
            let downloaded = model.localManifest == nil ? nil : self.downloads?.finished.first {
                $0.manifest.serverID == source.serverID && $0.manifest.itemID == source.item.id
            }.flatMap { self.downloads?.item($0) }.flatMap { PageRules.copies([(source.serverID, $0)], names: names).first }
            let staysHere = preferDownload || (downloaded != nil && fetched.isEmpty)
            // A download's server that was down at Play has listed the show since: the rest of it streams from there. When
            // no server answered this Play, none is asked about the next one's download.
            let down = model.knowsShow ? down.subtracting([copy.serverID])
                : downloaded != nil && fetched.isEmpty ? down.union(servers.map(\.id)) : down
            let ahead = self.ahead.flatMap { ahead in
                downloaded == nil && ahead.of.serverID == source.serverID && ahead.of.item.id == source.item.id
                    && .now - ahead.at < .seconds(PageBuilder.freshFor) ? ahead.found : nil
            }
            // The last pick is the one that plays, and none once the player closed.
            self.ticket &+= 1
            let ticket = self.ticket
            model.session.findsNext = true
            let letGo = self.staysAwake()
            Task {
                defer { letGo() }
                let servers = await self.currentServers?(finding) ?? servers
                let found = await ahead?.value
                let next =
                    if let found, !found.details.isEmpty {
                        found.title
                    } else {
                        await Self.answers(within: downloaded == nil ? nil : .seconds(3), sleep: self.sleep) {
                            await Self.everyCopy(of: source, playing: title, servers: servers, down: down)
                        }
                    }
                guard ticket == self.ticket else { return }
                // As they are by now. A timer that ran out meanwhile goes along, so the title opens paused.
                let (quality, timer) = (model.manualQuality, model.session.asleep ? timer : model.session.sleepTimer)
                await self.play(next, explicit: downloaded, start: .resume(fromStart ? 0 : nil), servers: servers, down: down, display: display, prefs: prefs,
                    preferDownload: staysHere, queue: rest, playFrom: playFrom, ticket: ticket, told: found?.details)
                // Only onto the episode itself: a title the person started meanwhile keeps its own timer and quality.
                guard let player = self.player, next.copies.contains(where: { $0.item.id == player.item.id }) else { return }
                player.session.unattended = unattended
                player.inherit(quality: quality, timer: timer)
                _ = await player.waitUntilPlaying(until: .now + 30) { self.player === player && player.error == nil }
            }
        }
        model.fallback = { [weak self, weak model] other, ticks, reason, tracks in
            model?.session.findsNext = true
            Task {
                let finding = self?.downloads?.local(other) == nil ? other.serverID : nil
                let servers = await self?.currentServers?(finding) ?? servers
                guard ticket == self?.ticket else { return }
                // Nobody pressed Play: a pause holds, and so do the quality and the sleep timer.
                let (quality, timer, plays) = (model?.manualQuality, model?.session.sleepTimer, model?.playsOn ?? true)
                await self?.play(title, explicit: other, start: .exact(ticks), servers: servers, down: down, display: display, prefs: prefs,
                    preferDownload: preferDownload, tried: tried.union([copy.id, other.id]), queue: queue, playFrom: playFrom)
                guard let player = self?.player, title.copies.contains(where: { $0.item.id == player.item.id }) else { return }
                player.requestedTracks = tracks
                player.inherit(quality: quality, timer: timer, plays: plays)
                player.showNotice("Playing from \(other.serverName). \(reason)", for: .seconds(5))
            }
        }
        replay = { [weak self] failed in
            let (ticks, quality, limit) = (PlaybackClock.ticks(failed.time), failed.manualQuality, failed.automaticBitrateLimit)
            let tracks = failed.streams.isEmpty ? failed.requestedTracks : (failed.audioIndex, failed.subtitleIndex ?? -1)
            let timer = failed.session.sleepTimer
            return {
                self?.tryAgain(title, finding: self?.downloads?.local(copy) == nil ? copy.serverID : nil, else: servers) { servers, ticket in
                    await self?.play(title, explicit: copy, start: .exact(ticks), servers: servers, down: down, display: display, prefs: prefs,
                        preferDownload: preferDownload, queue: queue, playFrom: playFrom, ticket: ticket)
                    guard let player = self?.player, player.copy.id == copy.id else { return }
                    player.requestedTracks = tracks
                    player.automaticBitrateLimit = limit
                    player.inherit(quality: quality, timer: timer?.ranOut == true ? nil : timer)
                }
            }
        }
        player = model
        preparing = nil
    }

    /// A TV channel's player. A channel has one copy, no place to go on from and nothing after it, and neither Trakt nor
    /// Continue Watching hears of it.
    private func channel(
        _ title: MergedItem, _ copy: ItemCopy, on server: SignedInServer, named name: String, prefs: Preferences
    ) -> TouchPlayerModel {
        let model = makeModel(.channel(copy, serverName: name), copy.item, server.client, .exact(0), prefs)
        model.moveItem = title
        model.session.currentClient = { [weak self] finding in
            await self?.currentServers?(finding ? server.id : nil).first { $0.id == server.id }?.client
        }
        model.session.onPlayed = { [weak self] in self?.failures.worked() }
        if let live = model.live {
            live.staysAwake = staysAwake
            live.onHolds = { [weak self, unowned live] in
                self?.held.removeAll { $0 === live }
                if live.holds { self?.held.append(live) }
            }
        }
        return model
    }

    /// What Play on an open title page would start (`copy(for:)`), opened out of sight, silent and paused, for that Play to
    /// take over: from the tap to the picture it was two seconds at 60 ms and thirteen at 400. It goes with the page, after
    /// three minutes, and when anything else plays; never where bytes cost. `fit` gives the picture its size, which it has
    /// nowhere to get yet.
    public func openFirst(
        _ copy: PlayableCopy, of title: MergedItem, servers: [SignedInServer], prefs: Preferences = .shared,
        fit: @escaping @MainActor (CALayer) -> Void
    ) async {
        // Apple's player would load the whole film, so it opens none here (`openOutOfSight`), and its films need no asking.
        guard TouchEngineChoice.isForMPV(copy.source, audio: nil) else { return }
        let until = ContinuousClock.now + .seconds(180)
        let wanted = { @MainActor [weak self] in
            guard let self, !Task.isCancelled, self.player == nil, self.preparing == nil else { return false }
            #if os(iOS)
            if UIApplication.shared.applicationState == .background { return false }
            #endif
            return .now < until
        }
        #if os(iOS)
        guard await Task.detached(operation: { NetworkUnderneath.look()?.isFree == true }).value else { return }
        #endif
        guard wanted(), saved(title).isEmpty, await Self.hasRoom(), wanted(),
            let client = servers.first(where: { $0.id == copy.serverID })?.client,
            let item = PlayerPolicy.item(for: copy, in: title.copies)
        else { return }
        let first = makeModel(copy, item, client, resumed(title), prefs)
        first.serverSpeed = serverSpeed
        await hold(first, fit: fit, while: wanted)
    }

    /// Returns once nothing plays or is about to: a film in Picture in Picture needs the line for itself, and a page or
    /// Home stands behind it. false: the page went first.
    public func waitsForLine() async -> Bool {
        while player != nil || preparing != nil {
            guard (try? await Task.sleep(for: .seconds(1))) != nil else { return false }
        }
        return !Task.isCancelled
    }

    /// Opens `next` out of sight and keeps it while `wanted`. Its Play takes it over, there or still on its way.
    private func hold(
        _ next: TouchPlayerModel, beside model: TouchPlayerModel? = nil, fit: (@MainActor (CALayer) -> Void)? = nil,
        while wanted: @escaping @MainActor () -> Bool
    ) async {
        // The card was gone and is back: the one opened for it before goes.
        if let last = ready { Task { await last.stop() } }
        ready = next
        if await next.openAhead(beside: model, fit: fit, while: wanted) {
            while ready === next, wanted() { try? await Task.sleep(for: .seconds(1)) }
        }
        guard ready === next else { return }
        ready = nil
        await next.stop()
    }

    /// Two players at once, or one that nobody has asked for yet: an old phone has the memory, but not under everything else
    /// it may hold. Not on cellular, whose bytes are counted.
    private static func hasRoom() async -> Bool {
        #if os(iOS)
        guard UIApplication.shared.applicationState == .active, os_proc_available_memory() > 600 << 20
        else { return false }
        return await !isOnCellularNetwork()
        #else
        true
        #endif
    }

    /// The title on the card as its Play will open it, once the one playing has loaded to its end: until then the line is
    /// its own. nil where that isn't worth it, or can't be: on cellular; with nobody left to watch it; and a title that is
    /// on this device, which opens at once anyway.
    private func next(
        _ found: Found, after model: TouchPlayerModel, down: Set<String>, playFrom: String?,
        display: DisplayCapabilities, prefs: Preferences, while wanted: @escaping @MainActor () -> Bool
    ) async -> TouchPlayerModel? {
        while wanted(), !model.leavesLineFree { try? await Task.sleep(for: .milliseconds(250)) }
        guard wanted(), !model.asksStillWatching, saved(found.title).isEmpty, await Self.hasRoom() else { return nil }
        let copies = PageRules.copies(found.details, names: found.servers.names).filter { !down.contains($0.serverID) }
        let on = Set(copies.map(\.serverID))
        let setting = CopyRule.playFrom(prefs, openedFrom: playFrom, among: on, saved: [])
        let speeds =
            setting == CopyRule.automatic && copies.count > 1
            ? serverSpeed?.rates(for: Self.speedClients(found.servers, answering: on)) ?? [:] : [:]
        let fresh = PageRules.answered(found.title, found: found.details)
        guard
            let copy = choose(
                copies, explicit: nil, picks: nil, setting: setting, speeds: speeds, display: display, prefs: prefs),
            let client = found.servers.first(where: { $0.id == copy.serverID })?.client,
            let item = PlayerPolicy.item(for: copy, in: fresh.copies)
        else { return nil }
        let next = makeModel(copy, item, client, resumed(fresh), prefs)
        next.serverSpeed = serverSpeed
        next.inherit(quality: model.manualQuality, timer: nil)
        return next
    }

    /// Where a title goes on, with what this device still has to tell its server.
    private func resumed(_ title: MergedItem, explicit: Int64? = nil) -> PlaybackStart {
        let changes = pendingChanges()
        return .resume(
            PlayerPolicy.resume(in: PageRules.applying(changes, to: title).overlaying(changes), explicit: explicit))
    }

    /// What is on this device of a title, each as its file is.
    private func saved(_ merged: MergedItem) -> [(serverID: String, item: BaseItem)] {
        guard let downloads else { return [] }
        return downloads.held(merged).filter { $0.state == .done }.compactMap { d in downloads.item(d).map { (d.manifest.serverID, $0) } }
    }

    /// The copy Play opens, of those it found: the one picked, else the one tracks were picked on, else the best for this
    /// screen and link.
    private func choose(_ copies: [PlayableCopy], explicit: PlayableCopy?, picks: TrackPicks?, setting: String, speeds: [String: Int],
        display: DisplayCapabilities, prefs: Preferences) -> PlayableCopy? {
        let remembered = Dictionary(uniqueKeysWithValues: Set(copies.map(\.serverID)).compactMap { id in
            prefs.streamRate(for: id).map { (id, $0) }
        })
        return CopyRule.playbackCopy(copies, explicit: explicit ?? picks?.listed(in: copies), display: display, unreachable: [],
            setting: setting, speeds: speeds, remembered: remembered,
            local: Set(copies.filter { downloads?.local($0) != nil }.map(\.id)))
    }

    /// The copy Play would open from a title's page, chosen as Play chooses, with the tracks of the file that plays: a
    /// smaller download has its own, numbered otherwise than its server's. nil until the page knows its copies. `playFrom`:
    /// as `play` is told.
    public func copy(for page: TitlePageModel, servers: [SignedInServer], down: Set<String>, speeds: [String: Int],
        display: DisplayCapabilities, prefs: Preferences = .shared, playFrom: String? = nil) -> PlayableCopy? {
        let answered = page.merged.copies.filter { page.answeringServers.contains($0.serverID) && !down.contains($0.serverID) }
        let here = PageRules.copies(saved(page.merged), names: servers.names)
        let copies = PageRules.copies(answered.map { ($0.serverID, $0.item) }, names: servers.names) + here
        let setting = CopyRule.playFrom(prefs, openedFrom: playFrom, among: copies.map(\.serverID), saved: Set(here.map(\.serverID)))
        guard let copy = choose(copies, explicit: page.selected, picks: page.picks, setting: setting, speeds: speeds, display: display, prefs: prefs)
        else { return nil }
        return downloads?.local(copy) == nil ? copy : here.first { $0.id == copy.id } ?? copy
    }

    public static func speedClients(_ servers: [SignedInServer], answering: Set<String>) -> [String: JellyfinClient] {
        Dictionary(servers.filter { answering.contains($0.id) }.map { ($0.id, $0.client) }, uniquingKeysWith: { first, _ in first })
    }

    /// `ask`'s answer, given up on after `limit`: then with what has come by then. A title on this device plays without
    /// its servers, so one that doesn't answer isn't waited out.
    private static func answers<Answer: Sendable>(
        within limit: Duration?, sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        _ ask: @escaping @Sendable () async -> Answer
    ) async -> Answer {
        let asking = Task { await ask() }
        let timer = limit.map { limit in Task { try await sleep(limit); asking.cancel() } }
        defer { timer?.cancel() }
        return await asking.value
    }

    /// The player can't go on. Whoever shows it closes it; `problem` says why, and `retry` opens it again. False while
    /// another title is looked for: that one takes its place, and closing now would call it off.
    @discardableResult public func gaveUp(_ error: String) -> Bool {
        guard player?.session.findsNext != true else { return false }
        problem = error
        if let player, let title = player.moveItem, let replay { offer(replay(player), of: title) }
        return true
    }

    /// Play or Try Again was tapped: the player opens at once, loading, while the title's servers are looked for. A newer
    /// Play, or closing it, meanwhile wins: a film whose server was slow to say who it is closed the one tapped after it.
    public func open(
        _ title: MergedItem, finding servers: @escaping @MainActor () async -> [SignedInServer],
        play: @escaping @MainActor ([SignedInServer], Int) async -> Void
    ) {
        ticket &+= 1
        let ticket = ticket
        preparing = title.title
        Task {
            let servers = await servers()
            if ticket == self.ticket { await play(servers, ticket) }
        }
    }
    private func tryAgain(
        _ title: MergedItem, finding lost: String?, else servers: [SignedInServer],
        play: @escaping @MainActor ([SignedInServer], Int) async -> Void
    ) {
        open(title, finding: { [currentServers] in await currentServers?(lost) ?? servers }, play: play)
    }

    /// Try Again, with Share Diagnostics once that has failed too.
    private func offer(_ again: @escaping @MainActor () -> Void, of title: MergedItem) {
        retry = again
        offersDiagnostics = failures.failed(Set(title.copies.map { "\($0.serverID)/\($0.item.id)" }))
    }

    /// The share sheet closed on `shared`. Another title's problem that came meanwhile stays, and its alert follows.
    public func finish(_ shared: Int) { if problems == shared { problem = nil } }

    /// Somebody else uses the app now. What played ends with its place saved as the last person's, and what couldn't
    /// play was theirs: trying it again would play it, and save its place, as the new one.
    public func forget() async {
        problem = nil
        failures.worked()
        await close()
    }

    /// A failed move's words, once they have been read.
    public func clearMoveIssue() { moveIssue = nil }

    /// The player closed: the picture goes, then the last report. Closed while still loading, the Play is dropped.
    /// `handsOver`: the next one is open already and plays on from here.
    public func close(invalidate: Bool = true, handsOver: Bool = false) async {
        moveIssue = nil
        ahead = nil
        if invalidate { ticket &+= 1; preparing = nil }
        if let ready { Task { await ready.stop() } }
        ready = nil
        guard let player else { return }
        self.player = nil
        // Its card said already where things stand: nothing is waited for but the sound.
        if handsOver { return await player.stop(waits: false, handsOver: true) }
        // Whoever closed it by hand is shown where things stand next, which the server knows once it has the report. For
        // the title that follows a download it isn't waited for: that server may be out of reach.
        await player.stop(waits: invalidate || player.localManifest == nil)
        // A channel's isn't waited for at all.
        if player.isLive, let stopped = player.reporter.boundary {
            let (server, reporter) = (player.copy.serverID, player.reporter)
            leaving[server] = reporter
            Task {
                await stopped.value
                if leaving[server] === reporter { leaving[server] = nil }
            }
        }
    }

    /// Before a sign-out: closes what plays from `server` (nil: from any), and ends once every channel there is given
    /// back. Signed out sooner, its Close would be refused, and the tuner stay taken until the server starts again. nil
    /// when nothing needs the sign-in. `plays`: false for somebody other than the person here, whose title plays on.
    public func closing(on server: String? = nil, plays: Bool = true) -> Task<Void, Never>? {
        let plays = plays && player.map { server == nil || $0.copy.serverID == server } == true
        guard plays || held.contains(where: { server == nil || $0.serverID == server }) else { return nil }
        return Task {
            if plays { await close() }
            for live in held where server == nil || live.serverID == server { await live.closing?.value }
        }
    }

    #if DEBUG
    /// Galleries only.
    public func show(_ player: TouchPlayerModel) { self.player = player }
    public func prepare(_ title: String) { preparing = title }
    public func fail(_ why: String, again: Bool) {
        problem = why
        (retry, offersDiagnostics) = ({}, again)
    }
    #endif

    /// What a copy can fall back to: never another listing of the same file, which would only open it again.
    public nonisolated static func alternatives(to copy: PlayableCopy, in copies: [PlayableCopy]) -> [PlayableCopy] {
        copies.filter { $0.id != copy.id }
    }

    /// The item a move sends: the copy playing first, so the other device plays the same file; the others stay as
    /// the way to a server the other device has and this one's doesn't.
    public nonisolated static func moving(_ item: MergedItem, playing copy: PlayableCopy) -> MergedItem {
        let playing: (ItemCopy) -> Bool = { $0.serverID == copy.serverID && $0.item.id == copy.itemID }
        return MergedItem(id: item.id, copies: item.copies.filter(playing) + item.copies.filter { !playing($0) })
    }

    /// An episode with its copies on every server holding its show, so Next plays the best copy as Play does. The
    /// show's other servers come from the copies of the title playing, when it is the same show.
    static func everyCopy(of episode: ItemCopy, playing: MergedItem, servers: [SignedInServer], down: Set<String>) async -> MergedItem {
        let sameShow = episode.item.seriesID != nil
            && playing.copies.contains { $0.serverID == episode.serverID && $0.item.seriesID == episode.item.seriesID }
        let shows = sameShow ? playing.copies.filter { $0.serverID != episode.serverID && !down.contains($0.serverID) }
            .compactMap { copy in copy.item.seriesID.map { (serverID: copy.serverID, id: $0) } } : []
        guard !shows.isEmpty else { return MergedItem(id: episode.item.id, copies: [episode]) }
        // A server whose episodes didn't come adds no copy: Next plays the episode from the server it is on.
        return sameEpisode(episode, in: await PageBuilder.episodesByShow(of: shows, servers: servers,
            patience: PageBuilder.patience, having: true).lists)
    }

    /// The episode's copies among other servers' episode lists: the same season and number.
    public nonisolated static func sameEpisode(_ episode: ItemCopy, in lists: [String: [ItemCopy]]) -> MergedItem {
        guard let number = episode.item.indexNumber else { return MergedItem(id: episode.item.id, copies: [episode]) }
        let season = episode.item.parentIndexNumber
        let others = lists.keys.sorted().flatMap { lists[$0] ?? [] }.filter {
            $0.serverID != episode.serverID && $0.item.indexNumber == number && $0.item.parentIndexNumber == season
        }
        return MergedItem(id: episode.item.id, copies: [episode] + others)
    }

    /// Says so, with the reason its page gives when its servers are away or have signed this person out.
    public func cannotPlay(
        _ item: MergedItem, prefs: Preferences = .shared, again: (@MainActor () -> Void)? = nil
    ) async {
        let ticket = ticket
        let why = await whyItCantPlay?(item)
        // Closed, or a newer Play, meanwhile.
        guard ticket == self.ticket else { return }
        // No player wrote it, and the note there is about the title before. One still playing, in Picture in Picture,
        // keeps its.
        if player == nil { DiagnosticsReport.note(LastPlayback(failure: PlaybackFailure.noCopy), in: prefs.defaults) }
        problem = ["“\(item.title)” can’t be played right now.", why?.why].compactMap { $0 }.joined(separator: " ")
        if why?.canRetry == true, let again { offer(again, of: item) }
    }
}

#if os(iOS)
/// iOS suspends an app that has left the screen as soon as nothing plays, as between two episodes on a locked iPhone.
@MainActor private final class BackgroundHold {
    private var id = UIBackgroundTaskIdentifier.invalid

    init() { id = UIApplication.shared.beginBackgroundTask(withName: "Next Title") { [weak self] in self?.end() } }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
#endif
