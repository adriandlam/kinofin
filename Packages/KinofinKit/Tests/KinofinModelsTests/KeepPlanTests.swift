import Foundation
import KinofinKit
import KinofinModels
import Testing

private struct KeepPlanCase: Sendable {
    var count: Int
    var pending: Bool = false
    var declined: Set<String> = []
    var undo: Set<String> = []
    var heldThird: Bool = false
    var removeWatched: Bool = false
    var unordered: Bool = false
    var add: [String]
    var remove: [String] = []
}

@Test(arguments: [
    KeepPlanCase(count: 0, pending: true, removeWatched: true, add: []),
    KeepPlanCase(count: 3, add: ["3", "4"]),
    KeepPlanCase(count: 3, pending: true, add: ["3", "4", "5"]),
    KeepPlanCase(count: 3, pending: true, removeWatched: true, unordered: true, add: ["3", "4", "5"], remove: ["s/1", "s/2"]),
    KeepPlanCase(count: 4, pending: true, declined: ["s/4"], undo: ["s/5"], heldThird: true, unordered: true, add: ["6"]),
    KeepPlanCase(count: 6, pending: true, declined: ["s/4"], undo: ["s/5"], heldThird: true, add: ["6", "7"]),
])
private func selectsKeepAdditionsAndRemovals(_ row: KeepPlanCase) {
    let show = BaseItem(id: "show", name: "Harbour Lights", serverID: "s", type: .series)
    let rule = DownloadRule(serverID: "s", show: show)
    let order = row.unordered ? [7, 0, 5, 3, 1, 6, 4, 2, 9, 10, 8] : Array(0...10)
    let episodes = order.map { number in
        let id = String(number)
        var item = BaseItem(id: id, name: id, serverID: "s", type: .episode)
        item.parentIndexNumber = number == 0 ? 0 : number >= 6 ? 2 : 1
        item.indexNumber = number >= 6 ? number - 5 : number
        item.userData = UserData(played: [1, 8, 9].contains(number))
        if number != 10 { item.mediaSources = [MediaSource(id: id, container: "mp4")] }
        return item
    }
    var held: [(id: Download.ID, ruleID: String?, episode: BaseItem?)] = [
        ("s/1", rule.id, nil), ("s/2", rule.id, nil), ("s/8", nil, nil), ("s/9", "s/other", nil),
    ]
    if row.heldThird { held.append(("s/3", nil, nil)) }
    let plan = DownloadRules.keepPlan(rule, count: row.count, episodes: episodes, held: held,
        blocked: row.declined.union(row.undo), watchedPending: row.pending ? ["s/2"] : [], removeWatched: row.removeWatched)
    #expect(plan.add.map(\.id) == row.add)
    #expect(plan.remove == row.remove)
}

/// Three seasons of four, by IDs such as "s3e1". `left`: stopped part way, after those watched.
private func harbourLights(watched: Set<String>, left: String? = nil, replaced: String? = nil) -> [BaseItem] {
    (1...3).flatMap { season in
        (1...4).map { number in
            let place = "s\(season)e\(number)"
            let id = place == replaced ? "better" : place
            var item = BaseItem(id: id, name: place, serverID: "s", type: .episode)
            (item.parentIndexNumber, item.indexNumber) = (season, number)
            item.userData = UserData(
                playbackPositionTicks: place == left ? 9 : 0, played: watched.contains(place),
                lastPlayedDate: Date(timeIntervalSince1970: place == left ? 2 : watched.contains(place) ? 1 : 0))
            item.mediaSources = [MediaSource(id: id, container: "mp4")]
            return item
        }
    }
}
private let harbourLightsRule = DownloadRule(
    serverID: "s", show: BaseItem(id: "show", name: "Harbour Lights", serverID: "s", type: .series))

/// What Play goes on with comes. Seasons 1 and 2, seen elsewhere and never marked as watched, don't, also with nothing left
/// after the last episode watched. `waiting`: watched here, its server not told yet.
@Test(
    arguments: [
        (["s3e1"], [], nil, ["s3e2", "s3e3", "s3e4"]),
        // Its server still has the place it was at before its end.
        (["s3e1"], ["s3e2"], "s3e2", ["s3e3", "s3e4"]),
        (["s1e2"], [], nil, ["s1e3", "s1e4", "s2e1"]),
        // Up to date with the show, and once more with three skipped on the way.
        (["s3e1", "s3e2", "s3e3", "s3e4"], [], nil, []),
        (["s2e2", "s2e4", "s3e3", "s3e4"], [], nil, ["s2e3", "s3e1", "s3e2"]),
        // The one Play resumes, with another watched out of order, with nothing left after that, and with none watched.
        (["s1e1", "s3e2"], [], "s1e2", ["s1e2", "s3e3", "s3e4"]),
        (["s3e4"], [], "s1e1", ["s1e1"]),
        ([], [], "s3e1", ["s3e1", "s3e2", "s3e3"]),
        ([], [], nil, ["s1e1", "s1e2", "s1e3"]),
    ] as [(Set<String>, Set<String>, String?, [String])])
func goesOnAsPlayDoes(watched: Set<String>, waiting: Set<String>, left: String?, comes: [String]) {
    let plan = DownloadRules.keepPlan(
        harbourLightsRule, count: 3, episodes: harbourLights(watched: watched, left: left), held: [], blocked: [],
        watchedPending: Set(waiting.map { "s/\($0)" }), removeWatched: false)
    #expect(plan.add.map(\.id) == comes)
}

/// A better file in S1 E2's place is a new item on the server, and comes as one: the pages and Play know only that one. What
/// is here of the old one goes as well once the episode is watched, unless the person downloaded it themselves.
@Test(arguments: [true, false]) func aReplacedFileComesBesideTheOldOne(byTheRule: Bool) {
    func plan(watched: Set<String>) -> (add: [BaseItem], remove: [Download.ID]) {
        DownloadRules.keepPlan(
            harbourLightsRule, count: 3, episodes: harbourLights(watched: watched, replaced: "s1e2"),
            held: [("s/s1e2", byTheRule ? harbourLightsRule.id : nil, harbourLights(watched: [])[1])],
            blocked: [], watchedPending: [], removeWatched: true)
    }
    let waiting = plan(watched: ["s1e1"])
    #expect(waiting.add.map(\.id) == ["better", "s1e3", "s1e4"] && waiting.remove.isEmpty)
    #expect(plan(watched: ["s1e1", "s1e2"]).remove == (byTheRule ? ["s/s1e2"] : []))
}

/// Nor does one go that wasn't replaced: a second copy the server still has, which would be fetched again each time, or one
/// it couldn't number, with another such one watched.
@Test func onlyAReplacedFileGoesWithTheOneInItsPlace() {
    func removed(_ old: BaseItem, watching episodes: BaseItem...) -> [Download.ID] {
        DownloadRules.keepPlan(
            harbourLightsRule, count: 3, episodes: episodes, held: [("s/\(old.id)", harbourLightsRule.id, old)],
            blocked: [], watchedPending: [], removeWatched: true
        ).remove
    }
    var old = harbourLights(watched: [])[0]
    var better = harbourLights(watched: ["s1e1"], replaced: "s1e1")[0]
    #expect(removed(old, watching: better) == ["s/s1e1"])
    #expect(removed(old, watching: better, old).isEmpty)
    (old.indexNumber, better.indexNumber) = (nil, nil)
    #expect(removed(old, watching: better).isEmpty)
}
