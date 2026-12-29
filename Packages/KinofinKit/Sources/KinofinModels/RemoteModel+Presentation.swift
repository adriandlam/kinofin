import Foundation
import KinofinKit

extension RemoteModel {
    public func presentation(for target: RemoteTarget, at date: Date, watched: Bool? = nil) -> NowPlayingPresentation {
        if let move, target.id == move.source.id || target.id == move.destination.id {
            let metadata = metadata(for: move.source, resolved: playingItems[move.source.id] ?? move.item)
            return NowPlayingPresentation(
                target: move.source, targets: targets, position: move.positionTicks, paused: true, playing: true,
                volume: state(for: move.source)?.volume.value ?? move.source.playState?.volumeLevel,
                controls: move.source.controls, step: seekStep, issue: presentationIssue(for: move.destination),
                chip: move.destination, isMoving: true, picture: metadata.picture, chapters: metadata.item?.chapters ?? [])
        }
        if let starting = startingPresentation(on: target, at: date) { return starting }
        let state = state(for: target)
        let metadata = metadata(for: target, resolved: playingItems[target.id])
        let position = position(for: target, at: date)
        let copy = NowPlayingVersion.copy(for: target, in: playingItems[target.id], serverNames: Dictionary(uniqueKeysWithValues: servers.map { ($0.id, $0.name) }))
        return NowPlayingPresentation(
            target: target, targets: targets, position: position,
            paused: state?.paused.value ?? target.playState?.isPaused ?? true,
            playing: state?.playing.value ?? (target.nowPlayingItem != nil),
            volume: state?.volume.value, controls: target.controls, step: seekStep,
            issue: presentationIssue(for: target), picture: metadata.picture, chapters: metadata.item?.chapters ?? [],
            pill: contextualPill(for: target, item: metadata.item, position: position, at: date),
            version: NowPlayingVersion.caption(copy: copy, audioIndex: target.playState?.audioStreamIndex),
            menuHeader: NowPlayingVersion.menuHeader(copy: copy, playMethod: target.playState?.playMethod),
            audioIndex: state?.audio.value, subtitleIndex: state?.subtitle.value, preferredLanguages: preferredTrackLanguages, hasEpisodes: metadata.item?.type == .episode, watched: watched)
    }

    public func episodesSource(for target: RemoteTarget) -> EpisodesSource? {
        guard let session = target.servingSession, let playing = session.session.nowPlayingItem,
            let server = servers.first(where: { $0.id == session.serverID }) else { return nil }
        let item = playingItems[target.id]?.copies.first { $0.serverID == server.id && $0.item.id == playing.id }?.item
        return EpisodesSource(serverID: server.id, itemID: playing.id, season: playing.parentIndexNumber ?? EpisodesPresentation.unknownSeason, client: server.client, item: item)
    }

    private func metadata(for target: RemoteTarget, resolved: MergedItem?) -> (item: BaseItem?, picture: URLRequest?) {
        guard let session = target.servingSession, let playing = session.session.nowPlayingItem,
            let item = resolved?.copies.first(where: { $0.serverID == session.serverID && $0.item.id == playing.id })?.item
        else { return (nil, nil) }
        return (item, picture(for: item, on: session.serverID))
    }

    func picture(for item: BaseItem, on serverID: String) -> URLRequest? {
        guard let ref = NowPlayingExtras.picture(for: item, hideSpoilers: hideSpoilers),
            let server = servers.first(where: { $0.id == serverID }), let token = server.client.token
        else { return nil }
        var request = URLRequest(url: ref.url(baseURL: server.client.baseURL))
        request.setValue(server.client.identity.authorization(token: token), forHTTPHeaderField: "Authorization")
        return request
    }
}
