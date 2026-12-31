import Foundation
import KinofinKit

extension RemoteModel {
    /// The library may hold only a shelf summary; other players need its files before routing Play.
    /// Another player is sent a show's next episode, found as its page finds it (Home's snapshot, when there is one,
    /// knows what's Up Next): from every screen, not only Home. `picks`: tracks picked on the title's page. `playFrom`: the
    /// server whose own library it was opened from, for a Play here; another player chooses for itself. `mayBeOld`: the title is
    /// from a list nobody has looked at lately, so where it was left is asked for: another Kinofin starts where it is told.
    @discardableResult public func playFromLibrary(_ item: MergedItem, on target: RemoteTarget? = nil,
        explicit: PlayableCopy? = nil, startPositionTicks: Int64? = nil, home: HomeSnapshot? = nil, picks: TrackPicks? = nil,
        playFrom: String? = nil, mayBeOld: Bool = false) async -> PlayDisposition {
        guard let target = target ?? destinationTarget else {
            // This iPhone chosen, or the chosen device gone away: it plays here, rather than a tap doing nothing.
            playHere(item, explicit, startPositionTicks, picks, playFrom)
            return .phone
        }
        // The last press wins: one still asking what to start makes way for a later one, and what waits for a closed
        // device makes way for this one.
        let ticket = UUID()
        playTickets[target.id] = ticket
        if queuedPlay.pending?.deviceID == target.id { cancelQueuedPlay() }
        let theirs = Set(target.sessions.map(\.serverID)).subtracting(unreachable)
        let given = item.id
        var item = item
        var queue: [MergedItem] = []
        // Sent as itself, a playlist or a collection was one server's list from its start, hidden libraries and all.
        if ItemKind.playableLists.contains(item.representative.type) {
            // Of several servers the device may be signed in to one.
            let there = { @Sendable (title: MergedItem) in
                theirs.isEmpty || title.copies.contains { theirs.contains($0.serverID) }
            }
            let titles = await PageBuilder.titles(in: item, servers: servers, down: unreachable, until: there, shown: shown)
            guard playTickets[target.id] == ticket else { return .unavailable }
            guard let titles else { return cannotPlay(on: target) }
            guard let set = PageRules.playThrough(titles.filter(there), collection: item.representative.type == .boxSet) else {
                return cannotPlay(on: target, nothingIn: titles.isEmpty ? item.title : nil)
            }
            // Which of them a closed device has shows only as it opens. It can be just one from before the first, which
            // `rest` leaves out, as it does all the others after a show.
            item = set.first
            queue = target.sessions.isEmpty ? titles.filter { $0.id != set.first.id } : set.rest ?? []
        }
        // No next episode, or none known because its servers didn't answer: the show itself is sent, and the
        // player it goes to finds where to start.
        if item.representative.type == .series, explicit == nil,
            let next = await PageBuilder.nextEpisode(
                of: item, servers: servers, down: disconnectedServerIDs, home: home, pending: pendingChanges
            ).episode {
            item = next
        }
        // Tracks go with the copy they were picked on; to a device that isn't signed in to its server, or when that one is
        // away, with the best one it has.
        var copy = explicit ?? picks.flatMap { theirs.isEmpty || theirs.contains($0.copy.serverID) ? $0.copy : nil }
        // A show's episode has just been asked for.
        let isOld = mayBeOld && item.id == given
        // A channel goes by its ID: there are no files to choose from, and its details are the list's.
        if target.kind == .other || picks != nil || isOld, copy == nil, item.representative.type != .channel {
            let found = await PageBuilder.details(item, servers: servers, skipping: disconnectedServerIDs,
                until: { (theirs.isEmpty || theirs.contains($0.serverID)) && PageBuilder.plays($0) })
            item = PageRules.answered(item, found: found)
            if picks != nil {
                let held = PageRules.copies(item.copies.filter { theirs.contains($0.serverID) }.map { ($0.serverID, $0.item) }, names: servers.names)
                copy = SessionClient.bestCopy(held, for: target)
            }
        }
        guard playTickets[target.id] == ticket else { return .unavailable }
        let current = targets.first { $0.id == target.deviceID }?.target ?? target
        // Without one of the tracks, a copy nobody picked isn't named: the device chooses its own.
        let tracks = copy.flatMap { picks?.moved(to: $0) }
        copy = explicit ?? tracks?.copy
        return play(item, explicit: copy, anyCopy: explicit == nil, audioStreamIndex: tracks?.audio, subtitleStreamIndex: tracks?.subtitle,
            startPositionTicks: startPositionTicks, queue: queue, on: current)
    }
}
