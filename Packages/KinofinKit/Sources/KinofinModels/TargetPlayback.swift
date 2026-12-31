import Foundation
import KinofinKit

/// Resolve an incoming server ID using the same merge and page rules as a local Play; retain the sent item as fallback.
public enum TargetPlayback {
    @MainActor public static func resolve(
        _ request: RemotePlay, from serverID: String, servers: [SignedInServer], down: Set<String> = [],
        savedEpisodes: SavedTitles? = nil
    ) async throws -> (item: MergedItem, explicit: PlayableCopy?, picks: TrackPicks?)? {
        guard let id = request.itemID, let server = servers.first(where: { $0.id == serverID }) else { return nil }
        let item = try await server.client.item(id: id)
        let sent = MergedItem(serverID: serverID, item: item)
        // A TV channel has one copy, no tracks to name before it opens, and no other server's to look for.
        if item.type == .channel { return (sent, nil, nil) }
        let named = request.mediaSourceID.flatMap { wanted in item.mediaSources?.first { $0.id == wanted } }
            .map { PlayableCopy(serverID: serverID, serverName: server.name, itemID: id, source: $0) }
        let picks = request.isPicked
            ? named.map { TrackPicks(copy: $0, audio: request.audioStreamIndex, subtitle: request.subtitleStreamIndex) } : nil
        // jellyfin-web sends its Version menu's value with every Play, a title's only file included: one file was no
        // pick, and obeying it would play the 1080p copy over the 4K HDR one.
        if let named, (item.mediaSources?.count ?? 0) > 1 { return (sent, named, picks) }
        // An episode's other copies come with its show's. A missing version uses the usual default-copy rule.
        if item.type == .episode, let seriesID = item.seriesID, let show = try? await server.client.item(id: seriesID) {
            let showItem = MergedItem(serverID: serverID, item: show)
            let page = await PageBuilder.title(showItem, servers: servers, down: down, saved: savedEpisodes, forPlay: true)
            let episode = page?.episodes.first {
                $0.copies.contains { $0.serverID == serverID && $0.item.id == id }
            }
            return (episode ?? sent, nil, picks)
        }
        return (sent, nil, picks)
    }

    /// A Play's audio and subtitle numbers are streams in the sender's file: they hold only for the copy it named,
    /// not another server's or another version's, where the same number is another track.
    public static func takesTracks(
        _ copy: PlayableCopy, of request: RemotePlay, from serverID: String, explicit: PlayableCopy? = nil,
        honorTracksOnDefaultCopy: Bool = true
    ) -> Bool {
        (honorTracksOnDefaultCopy || explicit?.id == copy.id) && copy.serverID == serverID
            && copy.itemID == request.itemID && (request.mediaSourceID == nil || copy.source.id == request.mediaSourceID)
    }
}

extension TouchPlayback {
    /// `down`: the servers known to be away. Asked for their copies all the same, one of them held an episode up for ten
    /// seconds, and the device that sent it took this one for silent.
    public func receive(_ request: RemotePlay, from serverID: String, servers: [SignedInServer], down: Set<String> = [],
        display: DisplayCapabilities, prefs: Preferences = .shared) async {
        // The one it came through is there, whatever its last check said.
        let down = down.subtracting([serverID])
        let (mine, showing) = (UUID(), player)
        sent = mine
        // As on the Mac: finding it can take seconds, and neither Up Next nor the end of what plays may call it off then.
        showing?.session.findsNext = true
        // Not found, or dropped as the app left the screen: what plays goes on.
        defer { if sent == mine { showing?.session.findsNext = false } }
        do {
            let resolved = try await TargetPlayback.resolve(request, from: serverID, servers: servers, down: down)
            guard sent == mine, !Task.isCancelled else { return }
            guard let resolved else {
                problem = "Can’t play what was sent. The sending server is unavailable."
                return
            }
            await play(resolved.item, explicit: resolved.explicit, start: .resume(request.startPositionTicks ?? 0),
                servers: servers, down: down, display: display, prefs: prefs, picks: resolved.picks)
            guard !Task.isCancelled else { return }
            if resolved.picks == nil, let player, TargetPlayback.takesTracks(player.copy, of: request, from: serverID) {
                player.requestedTracks = (request.audioStreamIndex, request.subtitleStreamIndex)
            }
        } catch {
            // Replaced by a newer Play or a Stop: nothing went wrong.
            guard sent == mine, !Task.isCancelled, !(error is CancellationError) else { return }
            problem = "Can’t play what was sent. The sending server didn’t answer."
        }
    }
}
