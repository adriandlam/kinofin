import Foundation
import KinofinKit

extension TouchPlayback {
    /// Phone endpoints run through the same ordered move plan as target-to-target moves.
    public func move(to target: RemoteTarget, remote: RemoteModel) async {
        guard remote.isActive, !moving, let model = player else { return }
        let item = Self.moving(model.moveItem ?? MergedItem(id: model.item.id, copies: [ItemCopy(serverID: model.copy.serverID, item: model.item)]),
            playing: model.copy)
        guard var plan = MovePlan(source: .phone, destination: .target(deviceID: target.id), item: item) else { return }
        moving = true; movingTo = target.id; moveIssue = nil
        // Paused here, iOS stops a locked iPhone's app within seconds: the film played there and stood still here, and
        // nothing said so.
        let letGo = staysAwake()
        defer { moving = false; movingTo = nil; letGo() }
        // Asked before pausing: a device that can't take it never stops what plays here.
        guard let found = SessionClient.playRoute(to: target, item: item, unreachable: remote.disconnectedServerIDs),
            remote.servers.contains(where: { $0.id == found.destination.serverID })
        else { moveIssue = "\(target.name) can’t play this title."; return }
        let wasPlaying = model.showsPlaying
        /// The move didn't happen: what was playing here plays on.
        func failed(_ issue: String) {
            guard player === model else { return }
            moveIssue = issue
            if wasPlaying { model.resumeAfterMove() }
        }
        let position = model.pauseForMove()
        plan.performed(now: .now)
        plan.update(.sourcePaused(positionTicks: position), now: .now, extrapolatedPositionTicks: 0)
        guard case .playDestination(let ticks) = plan.step,
            var route = SessionClient.playRoute(to: target, item: item, unreachable: remote.disconnectedServerIDs, startPositionTicks: ticks),
            let server = remote.servers.first(where: { $0.id == route.destination.serverID })
        else { failed("\(target.name) can’t play this title."); return }
        route.play.mediaSourceID = nil
        route.play.audioStreamIndex = nil
        route.play.subtitleStreamIndex = nil
        let requested = Date()
        do { try await server.client.play(sessionID: route.destination.session.id, play: route.play) }
        catch {
            failed("\(target.name) didn’t respond.")
            return
        }
        plan.performed(now: .now)
        guard case .waitForDestination(let deadline) = plan.step else { return }
        let confirmed = await remote.waitForConfirmedPlayback(
            deviceID: target.id, server: server.id, item: item, since: requested, paused: false, until: deadline,
            while: { player === model })
        guard !Task.isCancelled, player === model else { return }
        plan.update(confirmed == nil ? nil : .destinationPlaying, now: .now, extrapolatedPositionTicks: 0)
        guard plan.step == .messageSource else { failed("\(target.name) didn’t respond."); return }
        model.showNotice("Now playing on \(target.name)", for: .seconds(5))
        plan.performed(now: .now)
        await close()
        plan.performed(now: .now)
        remote.select(.target(deviceID: target.id))
    }

    public func pull(
        from source: RemoteTarget, remote: RemoteModel, display: DisplayCapabilities, prefs: Preferences = .shared
    ) async {
        guard remote.isActive, !moving else { return }
        // Each is said: Now Playing stays open until the move is done, and would otherwise wait on nothing.
        guard let item = remote.playingItems[source.id],
            let route = SessionClient.commandRoute(to: source, control: .playPause, unreachable: remote.disconnectedServerIDs),
            let server = remote.servers.first(where: { $0.id == route.serverID }),
            var plan = MovePlan(source: .target(deviceID: source.id), destination: .phone, item: item)
        else { moveIssue = "Playback can’t move from \(source.name)."; return }
        moving = true; moveIssue = nil
        // Paused there and not yet playing here, as in `move`.
        let letGo = staysAwake()
        defer { moving = false; letGo() }
        let requested = Date()
        do { try await server.client.pause(source, sessionID: route.session.id) }
        catch { moveIssue = "\(source.name) didn’t respond."; return }
        plan.performed(now: .now)
        guard case .waitForSource(let sourceDeadline) = plan.step else { return }
        let paused = await remote.waitForConfirmedPlayback(
            deviceID: source.id, server: server.id, item: item, since: requested, paused: true, until: sourceDeadline)
        guard !Task.isCancelled else { return }
        plan.update(paused?.playState?.positionTicks.map { .sourcePaused(positionTicks: $0) }, now: .now,
            extrapolatedPositionTicks: remote.position(for: source, at: .now) ?? 0)
        guard case .playDestination(let ticks) = plan.step else { moveIssue = "\(source.name) didn’t respond."; return }
        // MovePlan already rewound two seconds.
        await play(item, explicit: nil, start: .exact(ticks),
            servers: remote.servers, down: remote.disconnectedServerIDs, display: display, prefs: prefs)
        guard let local = player else { moveIssue = "This \(TouchDownloads.device) couldn’t start playback."; return }
        // Chosen here from now on, whatever becomes of the rest: the next Play went to the source again.
        remote.select(.phone)
        // Not called off with this move: the player was left on its spinner, with nobody to start it again.
        Task { await local.start() }
        plan.performed(now: .now)
        guard case .waitForDestination(let deadline) = plan.step else { return }
        // Also behind the lock screen, where the remote rests.
        let confirmed = await local.waitUntilPlaying(until: deadline) { player === local && local.error == nil }
        // Closed here by the person, or it can't play and says why itself: nothing to say.
        guard !Task.isCancelled, player === local, local.error == nil else { return }
        plan.update(confirmed ? .destinationPlaying : nil, now: .now, extrapolatedPositionTicks: 0)
        guard plan.step == .messageSource else {
            await close(); moveIssue = "This \(TouchDownloads.device) didn’t respond."; return
        }
        try? await server.client.message(sessionID: route.session.id, header: KinofinInfo.clientName,
            text: "Now playing on \(server.client.identity.deviceName)")
        plan.performed(now: .now)
        // Resting, it hasn't heard what the source did meanwhile.
        if !remote.isActive { await remote.refreshSessions(of: server.id) }
        // Nothing on there any more, or another title: left alone.
        guard let current = remote.targets.first(where: { $0.id == source.id })?.target.servingSession,
            let playing = current.session.nowPlayingItem,
            let currentServer = remote.servers.first(where: { $0.id == current.serverID }),
            item.copies.contains(where: { $0.serverID == current.serverID && $0.item.id == playing.id })
        else { return }
        do { try await currentServer.client.stop(sessionID: current.session.id) }
        catch { moveIssue = "Playback moved, but \(source.name) couldn’t be stopped." }
        plan.performed(now: .now)
    }
}
