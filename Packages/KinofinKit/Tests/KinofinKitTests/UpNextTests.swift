import KinofinKit
import Testing

private func episode(_ id: String, _ season: Int?, _ number: Int?) -> BaseItem {
    var item = BaseItem(id: id, name: id, serverID: "s1", type: "Episode")
    (item.parentIndexNumber, item.indexNumber) = (season, number)
    return item
}

@Test func startsAtOutroOrThirtyBeforeEnd() {
    #expect(UpNext.start(duration: 3000, outroStart: 2900) == 2900)
    #expect(UpNext.start(duration: 3000, outroStart: nil) == 2970)
}

@Test func nextEpisodeOrder() {
    let all = [episode("s2e1", 2, 1), episode("s1e10", 1, 10), episode("sp1", 0, 1), episode("s1e9", 1, 9), episode("sp2", 0, 2)]
    #expect(UpNext.next(after: all[3], in: all)?.id == "s1e10")
    #expect(UpNext.next(after: all[1], in: all)?.id == "s2e1")
    // The last episode of the last season: nothing comes next.
    #expect(UpNext.next(after: all[0], in: all) == nil)
    // A special leads to the next special, never back into the seasons.
    #expect(UpNext.next(after: all[2], in: all)?.id == "sp2")
    #expect(UpNext.next(after: all[4], in: all) == nil)
}

/// Of only the downloaded episodes the next one is offered, never a later one as if none were between.
@Test func aGapInTheDownloadsLeadsNowhere() {
    let all = [episode("s1e1", 1, 1), episode("s1e2", 1, 2), episode("s1e4", 1, 4), episode("s2e1", 2, 1), episode("s3e2", 3, 2)]
    func next(_ at: Int) -> String? { UpNext.next(after: all[at], in: all, directly: true)?.id }
    #expect(next(0) == "s1e2" && next(1) == nil && next(2) == "s2e1" && next(3) == nil)
    // A file with episodes 1 to 3 leads to the fourth.
    var three = all[0]
    three.indexNumberEnd = 3
    #expect(UpNext.next(after: three, in: [three, all[2]], directly: true)?.id == "s1e4")
}

/// Without known credits the card still shows 30 s before the end, but its countdown ends with the episode instead of
/// cutting the last 22 s.
@Test func countdownEndsWithTheEpisode() {
    #expect(UpNext.countdownStart(duration: 3000, outroStart: nil, countdown: 8) == 2992)
    #expect(UpNext.countdownStart(duration: 3000, outroStart: 2900, countdown: 8) == 2900)
}

/// Only credits that run to the end are Up Next's: credits mid-episode (a false detection, or a scene after them)
/// are skipped like any other segment, and the rest of the episode plays.
@Test func onlyClosingCreditsAreUpNexts() {
    let middle = SegmentPlan([MediaSegment(kind: .outro, start: 1200, end: 1290)], duration: 3000, skipIntros: true, skipCredits: true)
    #expect(middle.outroStart == nil)
    let closing = SegmentPlan([MediaSegment(kind: .outro, start: 2900, end: 3000)], duration: 3000, skipIntros: true, skipCredits: true)
    #expect(closing.outroStart == 2900)
    #expect(SegmentPlan.closes(end: 2985, duration: 3000) && !SegmentPlan.closes(end: 1290, duration: 3000))
}
