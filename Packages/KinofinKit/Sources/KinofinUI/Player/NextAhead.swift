import AVFoundation
import KinofinKit
import KinofinModels
import SwiftUI

/// The title on the Up Next card, open already and out of sight, for its Play to take over. One at a time, and it goes
/// with the card.
@MainActor final class NextAhead {
    /// What its Play will ask for, its player, and what the library gave that one for the way.
    fileprivate var next:
        (
            request: LibraryModel.PlayRequest, player: PlayerModel, queue: [MergedItem]?, quality: Quality?,
            timer: SleepTimer?
        )?
    /// Never where bytes cost, as on the iPhone.
    var isLineFree: @Sendable () -> Bool = { NetworkUnderneath.look()?.isFree == true }
    /// A test's engines, in place of mpv.
    var mpv: (@MainActor (MPVMedia) -> any PlaybackEngine)?
}

extension LibraryModel {
    /// The player for what the window shows: the one that has it open, else a new one.
    func player(for request: PlayRequest, on server: SignedInServer) -> PlayerModel {
        if let next = ahead.next, next.request.id == request.id { return next.player }
        return makePlayer(for: request, on: server, file: playingFile, queue: queue)
    }

    private func makePlayer(
        for request: PlayRequest, on server: SignedInServer, file: SavedFile?, queue: [MergedItem]?
    ) -> PlayerModel {
        let away = !homeModel.online || failingIDs.contains(request.copy.serverID)
        return PlayerModel(
            copy: file?.asSaved(request.copy) ?? request.copy, client: server.client, start: request.start,
            title: request.item.name,
            item: request.item, alternatives: request.copies.filter { $0 != request.copy }, saved: file,
            prefs: remembers ?? .shared, tried: request.tried, unattended: unattended,
            sleepTimer: sleepTimer, quality: quality, queue: queue?.map(\.representative),
            tracks: (request.audio, request.subtitle),
            scrobble: trakt.scrobbler(
                for: request.item, serverID: request.copy.serverID, userID: server.client.userID,
                offline: file != nil && away),
            reported: { [self, servers = detailServers] in
                await reportWaits($0, item: request.item, copy: request.copy, copies: request.copies, servers: servers)
            },
            ended: { [self, servers = detailServers] in
                playbackEnded([request.copy] + request.copies, finished: $0, servers: servers)
            },
            closed: { [self] in noteStop(request.copy, at: $0, runtime: $1, credits: $2) },
            mpv: ahead.mpv ?? Engines.mpv)
    }

    /// The Up Next card is up: what `next`'s Play will ask for is fetched, and once the title in `player` has loaded to
    /// its end, or far enough, `next` is opened beside it. It goes with the card, after three minutes, when a TV has the
    /// picture, and when anything is no longer as it was.
    func openAhead(_ next: BaseItem, beside player: PlayerModel) async {
        // As `playNext` will.
        var rest = queue ?? []
        let queued = rest.firstIndex { $0.copies.contains { $0.item.id == next.id } }.map { rest.remove(at: $0) }
        let title = queued ?? MergedItem(serverID: player.copy.serverID, item: next)
        await prefetch(title, plays: true)
        // An MP4's index too, unless the player beside this one is there first.
        Task { await detail(title).holdIndex() }
        let until = ContinuousClock.now + .seconds(180)
        let wanted = { [weak self, weak player] in
            guard let self, let player, activePlayer === player, player.player?.isExternalPlaybackActive != true,
                .now < until
            else { return false }
            return player.session.upNext?.id == next.id || player.session.findsNext
        }
        while wanted(), !player.leavesLineFree { try? await Task.sleep(for: .milliseconds(250)) }
        // With Play pressed by now it opens by itself, and what follows a download waits for no server.
        guard player.saved == nil, await Task.detached(operation: ahead.isLineFree).value, wanted(),
            !player.session.findsNext, !player.session.asksStillWatching,
            let request = request(for: title, fromStart: queued != nil && queueFromStart),
            let server = detailServers.first(where: { $0.id == request.copy.serverID })
        else { return }
        let queue = queued == nil ? nil : rest
        let opened = makePlayer(for: request, on: server, file: nil, queue: queue)
        // The card was gone and is back: the one opened for it before goes.
        dropAhead()
        ahead.next = (request, opened, queue, quality, sleepTimer)
        await opened.openAhead(beside: player, while: wanted)
        while ahead.next?.player === opened, playing?.id != request.id, wanted(), stands(opened) {
            try? await Task.sleep(for: .seconds(1))
        }
        if ahead.next?.player === opened { dropAhead() }
    }

    /// Open as Play would open it now, with its server there and signed in to.
    private func stands(_ player: PlayerModel) -> Bool {
        let (server, client) = (player.copy.serverID, client(for: player.copy.serverID))
        return player.isOpenAhead && !failingIDs.contains(server) && client?.baseURL == player.client.baseURL
            && client?.token == player.client.token
    }

    /// What `play` makes of `title`, from what its page was told just now. nil without that, and for one that is on this
    /// Mac, which opens at once anyway.
    private func request(for title: MergedItem, fromStart: Bool) -> PlayRequest? {
        guard savedCopies(of: title).isEmpty, let told = loadedDetail(title)?.model.answers(down: failingIDs)
        else { return nil }
        let found = told.map { (serverID: $0.serverID, item: $0.item) }
        let (all, fresh) = (copies(found), PageRules.answered(title, found: found))
        guard let copy = playbackCopy(all, playFrom: playsFrom),
            let item = PlayerPolicy.item(for: copy, in: fresh.copies)
        else { return nil }
        let changes = titles.pending
        let resume = PlayerPolicy.resume(
            in: PageRules.applying(changes, to: fresh).overlaying(changes), explicit: nil, fromBeginning: fromStart)
        return PlayRequest(item: item, copy: copy, start: .resume(resume), copies: all, items: fresh.copies)
    }

    /// The one opened ahead, when `request` asks for the very same: Play goes by what it finds itself, as ever. The title
    /// before it ends here, sound and all, and tells its server so before this one says anything.
    func openedAhead(_ request: PlayRequest) -> PlayRequest? {
        guard let next = ahead.next, let last = activePlayer, stands(next.player), next.queue == queue,
            next.quality == quality, next.timer == sleepTimer, savedFile(request.copy) == nil
        else { return nil }
        var same = request
        same.id = next.request.id
        guard same == next.request else { return nil }
        Task.immediate { await last.stop() }
        next.player.follow(last)
        next.player.session.unattended = unattended
        return same
    }

    /// Not wanted any more, unless it is what plays by now. `server`: only one from there. Ends once its server knows.
    @discardableResult func dropAhead(on server: String? = nil) -> Task<Void, Never>? {
        guard let next = ahead.next, next.request.id != playing?.id,
            server == nil || next.player.copy.serverID == server
        else { return nil }
        ahead.next = nil
        // One that was shown is its window's to stop.
        return next.player.engine == nil ? stop(next.player) : nil
    }
}
