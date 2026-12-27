import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

private func segment(_ kind: MediaSegment.Kind, _ start: Double, _ end: Double) -> MediaSegment {
    MediaSegment(kind: kind, start: start, end: end)
}

@Test func decodesSegments() async throws {
    let transport = FakeTransport { request in
        request.url?.path == "/MediaSegments/e7" ? (200, Fixture.data("mediasegments.json")) : (404, Data())
    }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: transport)
    let segments = try await client.segments(itemID: "e7")
    #expect(segments == [segment(.intro, 10, 70), segment(.outro, 2900, 3000), segment(.unknown, 0, 5)])
}

@Test func introSkipsWhenOn() {
    var on = SegmentPlan([segment(.intro, 10, 70)], duration: 3000, skipIntros: true, skipCredits: true)
    #expect(on.action(at: 12) == .skip(to: 70, kind: .intro))
    var off = SegmentPlan([segment(.intro, 10, 70)], duration: 3000, skipIntros: false, skipCredits: true)
    #expect(off.action(at: 12) == .offer(to: 70, kind: .intro))
    #expect(off.action(at: 40) == .offer(to: 70, kind: .intro))
    #expect(off.action(at: 80) == nil)
    var credits = SegmentPlan([segment(.outro, 2900, 2990)], duration: 3000, skipIntros: true, skipCredits: false)
    #expect(credits.action(at: 2950) == .offer(to: 2990, kind: .outro))
}

@Test func recapIsOfferedNeverSkipped() {
    var plan = SegmentPlan(
        [
            segment(.recap, 0, 60), segment(.preview, 2950, 2990), segment(.commercial, 100, 130),
            segment(.unknown, 200, 230),
        ], duration: 3000, skipIntros: true, skipCredits: true)
    #expect(plan.action(at: 5) == .offer(to: 60, kind: .recap))
    #expect(plan.action(at: 2960) == .offer(to: 2990, kind: .preview))
    #expect(plan.action(at: 110) == .offer(to: 130, kind: .commercial))
    #expect(plan.action(at: 210) == nil)
}

/// Segments past the end, empty, overlapping: never seek past the last second, never loop, ignore the empty.
@Test func segmentEdgeCases() {
    var past = SegmentPlan([segment(.outro, 2900, 3100)], duration: 3000, skipIntros: true, skipCredits: true)
    #expect(past.action(at: 2901) == .skip(to: 2999, kind: .outro))
    var empty = SegmentPlan([segment(.intro, 40, 40)], duration: 3000, skipIntros: true, skipCredits: true)
    #expect(empty.action(at: 40) == nil)
    var overlap = SegmentPlan([segment(.intro, 10, 70), segment(.recap, 60, 90)], duration: 3000, skipIntros: true, skipCredits: true)
    #expect(overlap.action(at: 65) == .skip(to: 70, kind: .intro))
    // Still inside before the seek lands: skipped once only.
    #expect(overlap.action(at: 66) == .offer(to: 90, kind: .recap))
    var once = SegmentPlan([segment(.intro, 10, 70)], duration: 3000, skipIntros: true, skipCredits: true)
    #expect(once.action(at: 12) == .skip(to: 70, kind: .intro))
    #expect(once.action(at: 70) == nil)
    // Watching the intro after all: back inside it, it plays.
    #expect(once.action(at: 10) == nil)
}

/// An episode's chapter names give its intro and credits when the server has found none: only names that say it
/// outright, and only of a length such a thing has. A chapter runs until the next begins, the last to the end.
@Test func chapterNamesGiveSegments() {
    func chapter(_ seconds: Double, _ name: String?) -> Chapter { Chapter(startPositionTicks: Int64(seconds * 10_000_000), name: name) }
    let episode = [chapter(0, "Prologue"), chapter(95, "OP"), chapter(185, "Part A"), chapter(1290, " Ending "), chapter(1380, "Preview")]
    #expect(
        MediaSegment.named(episode, duration: 1420) == [
            MediaSegment(kind: .intro, start: 95, end: 185), MediaSegment(kind: .outro, start: 1290, end: 1380),
            MediaSegment(kind: .preview, start: 1380, end: 1420),
        ])
    // A name that only resembles one is a scene's title.
    #expect(MediaSegment.named([chapter(0, "Opening Night"), chapter(60, "The Ending Explained"), chapter(120, "End")], duration: 180).isEmpty)
    // "Opening" that runs a quarter of an hour is the first scene, not a title sequence.
    #expect(MediaSegment.named([chapter(0, "Opening"), chapter(900, "Chapter 2")], duration: 3000).isEmpty)
    #expect(MediaSegment.named([chapter(0, nil), chapter(60, "Chapter 2")], duration: 3000).isEmpty)
    #expect(MediaSegment.named([chapter(0, "Intro")], duration: 0).isEmpty)
}
