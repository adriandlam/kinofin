import Foundation
import KinofinKit
import KinofinModels
import Testing

private let second: Int64 = 10_000_000
private let epoch = Date(timeIntervalSince1970: 1_800_000_000)
private let intro = MediaSegment(kind: .intro, start: 30, end: 90)

private func skipped(_ kind: MediaSegment.Kind = .intro) -> RemoteSkipState {
    var state = RemoteSkipState()
    let segment = MediaSegment(kind: kind, start: 30, end: 90)
    state.receive(position: 40 * second, segments: [segment], now: epoch)
    state.receive(position: 90 * second, segments: [segment], now: epoch.addingTimeInterval(1))
    return state
}

@Suite struct NowPlayingSkippedIntroTests {
    @Test func aTargetJumpOffersTheIntroOrRecapBackWithoutACommandFromThePhone() {
        for kind in [MediaSegment.Kind.intro, .recap] {
            let state = skipped(kind)
            let pill = state.pill(position: 91 * second, now: epoch.addingTimeInterval(2))
            #expect(pill?.title == (kind == .intro ? "Intro skipped" : "Recap skipped"))
            #expect(pill?.watchLabel == (kind == .intro ? "Watch Intro" : "Watch Recap"))
            #expect(pill?.command == .seek(ticks: 30 * second))
        }
    }

    @Test func aKeyframeWithinTwoSecondsOnEitherSideOfTheEndCounts() {
        for seconds in [88, 89, 90, 91, 92] {
            var state = RemoteSkipState()
            state.receive(position: 40 * second, segments: [intro], now: epoch)
            state.receive(position: Int64(seconds) * second, segments: [intro], now: epoch.addingTimeInterval(1))
            #expect(state.pill(position: Int64(seconds) * second, now: epoch.addingTimeInterval(1)) != nil)
        }
    }

    @Test func thePhonesSkipOrScrubDoesNotClaimTheTargetSkippedByItself() {
        var state = RemoteSkipState()
        state.receive(position: 40 * second, segments: [intro], now: epoch)
        state.sentSeek(now: epoch)
        state.receive(position: 90 * second, segments: [intro], now: epoch.addingTimeInterval(3))
        #expect(state.notice == nil)
        var outside = RemoteSkipState()
        outside.receive(position: 10 * second, segments: [intro], now: epoch)
        outside.receive(position: 90 * second, segments: [intro], now: epoch.addingTimeInterval(1))
        #expect(outside.notice == nil)
    }

    @Test func ordinaryProgressAndALandingFarPastTheEndAreNotSkips() {
        var state = RemoteSkipState()
        state.receive(position: 88 * second, segments: [intro], now: epoch)
        state.receive(position: 91 * second, segments: [intro], now: epoch.addingTimeInterval(3))
        #expect(state.notice == nil)
        state = RemoteSkipState()
        state.receive(position: 40 * second, segments: [intro], now: epoch)
        state.receive(position: 93 * second, segments: [intro], now: epoch.addingTimeInterval(1))
        #expect(state.notice == nil)
    }

    /// Both players go up to twice the speed, and then gain up to ten seconds more between two reports.
    @Test(arguments: [1.25, 1.5, 1.75, 2]) func aFasterPlayerThatReachesTheEndSkippedNothing(speed: Double) {
        var state = RemoteSkipState()
        let start = Int64((90 - 10 * speed) * Double(second))
        state.receive(position: start, segments: [intro], now: epoch, reportedAt: epoch)
        let next = epoch.addingTimeInterval(10)
        state.receive(position: 90 * second, segments: [intro], now: next, reportedAt: next)
        #expect(state.notice == nil)
    }

    /// The first list after a return: the server has moved the place on by nine seconds since the report it names.
    @Test func lookingAgainAsTheIntroEndsIsNoSkip() {
        var state = RemoteSkipState()
        state.receive(position: 61 * second, segments: [intro], now: epoch, reportedAt: epoch)
        let report = epoch.addingTimeInterval(20)
        state.receive(position: 90 * second, segments: [intro], now: report.addingTimeInterval(9), reportedAt: report)
        #expect(state.notice == nil)
    }

    /// Players report every ten seconds, so what is skipped mostly began after the last report.
    @Test func aSkipIsNoticedThoughTheLastReportCameBeforeTheSegment() {
        var state = RemoteSkipState()
        state.receive(position: 25 * second, segments: [intro], now: epoch, reportedAt: epoch)
        let skipped = epoch.addingTimeInterval(6)
        state.receive(position: 90 * second, segments: [intro], now: skipped, reportedAt: skipped)
        #expect(state.notice?.segment == intro)
    }

    @Test func theNoticeEndsAtEightSecondsOrThirtySecondsPastTheSegment() {
        let state = skipped()
        #expect(state.pill(position: 95 * second, now: epoch.addingTimeInterval(8.999)) != nil)
        #expect(state.pill(position: 95 * second, now: epoch.addingTimeInterval(9)) == nil)
        #expect(state.pill(position: 120 * second - 1, now: epoch.addingTimeInterval(2)) != nil)
        #expect(state.pill(position: 120 * second, now: epoch.addingTimeInterval(2)) == nil)
    }

    @Test func leavingTheNoticeWindowDoesNotBringItBackOnReturning() {
        var state = skipped()
        state.receive(position: 121 * second, segments: [intro], now: epoch.addingTimeInterval(2))
        state.receive(position: 95 * second, segments: [intro], now: epoch.addingTimeInterval(3))
        #expect(state.pill(position: 95 * second, now: epoch.addingTimeInterval(3)) == nil)
    }

    @Test func watchSendsOneSeekAndSuppressesSkipForThisPassOnly() {
        var state = skipped()
        #expect(state.watch(position: 90 * second, now: epoch.addingTimeInterval(2)) == .seek(ticks: 30 * second))
        #expect(state.watch(position: 90 * second, now: epoch.addingTimeInterval(2)) == nil)
        #expect(state.suppresses(.intro(endTicks: 90 * second)))
        state.receive(position: 90 * second, segments: [intro], now: epoch.addingTimeInterval(2.1))
        #expect(state.suppresses(.intro(endTicks: 90 * second)))
        state.receive(position: 30 * second, segments: [intro], now: epoch.addingTimeInterval(2.2))
        #expect(state.suppresses(.intro(endTicks: 90 * second)))
        state.receive(position: 91 * second, segments: [intro], now: epoch.addingTimeInterval(70))
        #expect(!state.suppresses(.intro(endTicks: 90 * second)))
    }
}
