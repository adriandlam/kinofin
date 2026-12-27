import Foundation
import KinofinKit
import Testing

@testable import KinofinModels

/// Keep Next with what a show holds beside single episodes of its seasons: a file of two, and specials.
@Suite struct KeepNextEpisodesTests {
    private let rule = DownloadRule(
        serverID: "bristol", show: BaseItem(id: "show", name: "Harbour Lights", serverID: "bristol", type: .series))

    /// `watched` and `left`: when it was, to its end or part way.
    private func episode(
        _ season: Int, _ number: Int, through end: Int? = nil, id: String? = nil, watched: Double? = nil,
        left: Double? = nil
    ) -> BaseItem {
        let id = id ?? "s\(season)e\(number)"
        var item = BaseItem(id: id, name: id, serverID: "bristol", type: .episode)
        (item.parentIndexNumber, item.indexNumber, item.indexNumberEnd) = (season, number, end)
        item.userData = UserData(
            playbackPositionTicks: left == nil ? 0 : 9, played: watched != nil,
            lastPlayedDate: (watched ?? left).map(Date.init(timeIntervalSince1970:)))
        item.mediaSources = [MediaSource(id: id, container: "mkv")]
        return item
    }
    private func plan(_ episodes: [BaseItem], held: [BaseItem] = []) -> (add: [String], remove: [String]) {
        let plan = DownloadRules.keepPlan(
            rule, count: 3, episodes: episodes, held: held.map { ("bristol/\($0.id)", rule.id, $0) }, blocked: [],
            watchedPending: [], removeWatched: true)
        return (plan.add.map(\.id), plan.remove)
    }

    /// S1 E1 and E2 were one file. Its server has another in that place: with E1 alone in it, watched, the old one still
    /// holds the only E2 there is. `old` and `new`: the last episode in each; nil, one.
    @Test(
        arguments: [(2, nil, false), (3, 2, false), (2, 2, true), (nil, 2, true), (nil, nil, true)]
            as [(Int?, Int?, Bool)])
    func aFileOfTwoGoesOnceBothAreWatched(old: Int?, new: Int?, goes: Bool) {
        let watched = plan(
            [episode(1, 1, through: new, id: "new", watched: 1), episode(1, 4)],
            held: [episode(1, 1, through: old, id: "old")])
        #expect(watched.remove == (goes ? ["bristol/old"] : []) && watched.add == ["s1e4"])
    }

    /// S1 E1 watched, S3 E1 left part way, and a special after both. Watched, it ends that older place, and Play is back at
    /// S1 E2. Left part way itself, also one seen before and started again, Play goes on with it: a special isn't fetched,
    /// and what is kept stays at S3 E1. It went back to season 1, also with nothing there ever marked.
    @Test(arguments: [(3, nil), (nil, 3), (3, 3)] as [(Double?, Double?)], [1, nil])
    func aSpecialCountsAsItDoesForPlay(special: (watched: Double?, left: Double?), first: Double?) {
        let episodes =
            [episode(0, 1, watched: special.watched, left: special.left), episode(1, 1, watched: first)]
            + (2...4).map { episode(1, $0) } + [episode(3, 1, left: 2), episode(3, 2)]
        let play = PageRules.next(in: episodes.map { MergedItem(serverID: "bristol", item: $0) })?.representative.id
        if special.left == nil {
            let next = first == nil ? ["s1e1", "s1e2", "s1e3"] : ["s1e2", "s1e3", "s1e4"]
            #expect(plan(episodes).add == next && play == next[0])
        } else {
            #expect(plan(episodes).add == ["s3e1", "s3e2"] && play == "s0e1")
        }
    }
}
