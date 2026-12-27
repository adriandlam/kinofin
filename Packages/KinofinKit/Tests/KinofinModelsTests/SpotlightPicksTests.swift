import Foundation
import KinofinKit
import KinofinModels
import Testing

struct SpotlightPicksTests {
    private func item(_ id: String, played: Bool = false, backdrop: Bool = true) -> MergedItem {
        var base = BaseItem(id: id, name: id, serverID: "s1", type: "Movie")
        if backdrop { base.backdropImageTags = ["b"] }
        if played { base.userData = UserData(played: true) }
        return MergedItem(id: id, copies: [ItemCopy(serverID: "s1", item: base)])
    }

    @Test func twoNewestThenThreeUnstartedThatChangeByDay() {
        // Watched on the other server alone, it is no less watched.
        let elsewhere = MergedItem(id: "elsewhere", copies: item("elsewhere").copies
            + [ItemCopy(serverID: "s2", item: item("elsewhere", played: true).representative)])
        let recent = (1...12).map { item("m\($0)") } + [item("seen", played: true), item("bare", backdrop: false), elsewhere]
        let snapshot = HomeSnapshot(hero: Array(recent.prefix(5)), continueWatching: [], nextUp: [], recentMovies: recent,
            recentShows: [], savedAt: .now)
        let today = SpotlightPicks.daily(snapshot, day: 100).map(\.id)
        #expect(today.count == 5 && Array(today.prefix(2)) == ["m1", "m2"])
        #expect(!today.contains("seen") && !today.contains("bare") && Set(today).count == 5)
        #expect(SpotlightPicks.daily(snapshot, day: 100).map(\.id) == today)
        let week = (101...107).map { SpotlightPicks.daily(snapshot, day: $0).map(\.id) }
        #expect(week.contains { $0 != today } && !week.joined().contains("elsewhere"))
    }
}
