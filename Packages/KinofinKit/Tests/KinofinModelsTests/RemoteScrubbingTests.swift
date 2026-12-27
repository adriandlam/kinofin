import KinofinKit
import KinofinModels
import Testing

private let second: Int64 = 10_000_000

@Suite struct SlowScrubTests {
    @Test func fullSpeedMatchesRelativeScrubbing() {
        var drag = ScrubDrag(position: 20 * second)
        drag.move(travel: 60, distanceBelowTrack: 0, width: 300, duration: 200 * second)
        #expect(drag.position == ScrubPosition.ticks(start: 20 * second, travel: 60, width: 300, duration: 200 * second))
        #expect(drag.rate == .full)
    }

    @Test func droppingIntoHalfSpeedOnlyScalesMovementAfterTheChange() {
        var drag = ScrubDrag(position: 0)
        drag.move(travel: 50, distanceBelowTrack: 0, width: 100, duration: 100 * second)
        drag.move(travel: 50, distanceBelowTrack: 100, width: 100, duration: 100 * second)
        #expect(drag.position == 50 * second && drag.rate == .half)
        drag.move(travel: 100, distanceBelowTrack: 100, width: 100, duration: 100 * second)
        #expect(drag.position == 75 * second)
    }

    @Test func quarterSpeedAndReturningToFullNeverJumpAtABandChange() {
        var drag = ScrubDrag(position: 10 * second)
        drag.move(travel: 40, distanceBelowTrack: 141, width: 100, duration: 100 * second)
        #expect(drag.position == 20 * second && drag.rate == .quarter)
        drag.move(travel: 40, distanceBelowTrack: 0, width: 100, duration: 100 * second)
        #expect(drag.position == 20 * second)
        drag.move(travel: 50, distanceBelowTrack: 0, width: 100, duration: 100 * second)
        #expect(drag.position == 30 * second)
    }

    @Test func endsClampAndReversingMovesAwayWithoutDeadTravel() {
        var drag = ScrubDrag(position: 50 * second)
        drag.move(travel: 200, distanceBelowTrack: 0, width: 100, duration: 100 * second)
        #expect(drag.position == 100 * second)
        drag.move(travel: 190, distanceBelowTrack: 0, width: 100, duration: 100 * second)
        #expect(drag.position == 90 * second)
        drag.move(travel: -200, distanceBelowTrack: 0, width: 100, duration: 100 * second)
        #expect(drag.position == 0)
    }

    @Test func bandsAndTheirLabelsMatchTheDistanceBelowTheTrack() {
        #expect(ScrubRate(distanceBelowTrack: 60) == .full)
        #expect(ScrubRate(distanceBelowTrack: 61) == .half)
        #expect(ScrubRate(distanceBelowTrack: 140) == .half)
        #expect(ScrubRate(distanceBelowTrack: 141) == .quarter)
        #expect(ScrubRate.full.label == nil && ScrubRate.full.announcement == "Full-Speed Scrubbing")
        #expect(ScrubRate.half.label == "Half-Speed Scrubbing")
        #expect(ScrubRate.quarter.label == "Quarter-Speed Scrubbing")
    }

    @Test func changingBandWithoutTravelKeepsEvenAnExtremeExactPosition() {
        var drag = ScrubDrag(position: Int64.max - 1)
        drag.move(travel: 0, distanceBelowTrack: 100, width: 300, duration: Int64.max)
        #expect(drag.position == Int64.max - 1 && drag.rate == .half)
    }

    @Test func invalidTracksAndUnknownDurationsDoNotMoveTheThumb() {
        var drag = ScrubDrag(position: 50 * second)
        for duration in [nil, 0, -1] as [Int64?] {
            drag.move(travel: 50, distanceBelowTrack: 0, width: 100, duration: duration)
            #expect(drag.position == 50 * second)
        }
        drag.move(travel: 50, distanceBelowTrack: 0, width: 0, duration: 100 * second)
        #expect(drag.position == 50 * second)
    }
}

@Suite struct NowPlayingScrubPreviewTests {
    @Test func theChapterAtTheThumbIncludesItsStartAndDoesNotBorrowAnEarlierName() {
        let chapters = [Chapter(startPositionTicks: 20 * second, name: "Harbour"), Chapter(startPositionTicks: 40 * second)]
        #expect(ScrubPreview.chapter(at: 10 * second, in: chapters) == nil)
        #expect(ScrubPreview.chapter(at: 20 * second, in: chapters) == "Harbour")
        #expect(ScrubPreview.chapter(at: 39 * second, in: chapters) == "Harbour")
        #expect(ScrubPreview.chapter(at: 40 * second, in: chapters) == nil)
        #expect(ScrubPreview.chapter(at: 0, in: []) == nil)
    }

    @Test func aPendingFrameKeepsTheLastOneAndReleaseRestoresThePicture() {
        #expect(ScrubPreview.picture(dragging: true, frameAvailable: true, lastFrameAvailable: true) == .frame)
        #expect(ScrubPreview.picture(dragging: true, frameAvailable: false, lastFrameAvailable: true) == .lastFrame)
        #expect(ScrubPreview.picture(dragging: true, frameAvailable: false, lastFrameAvailable: false) == .picture)
        #expect(ScrubPreview.picture(dragging: false, frameAvailable: true, lastFrameAvailable: true) == .picture)
    }
}
