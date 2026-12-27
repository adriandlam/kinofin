import KinofinModels
import KinofinTestSupport
import Testing

private let start = ContinuousClock.now
private func at(_ seconds: Double) -> ContinuousClock.Instant { start.advanced(by: .seconds(seconds)) }

@Test func aTitleStaysItsDwellThenTheNextComes() {
    var timer = SpotlightTimer(count: 3, at: at(0))
    #expect(timer.progress(at: at(4)) == 0.5)
    let early = timer.tick(at: at(7.9))
    #expect(!early)
    #expect(timer.index == 0)
    let due = timer.tick(at: at(8))
    #expect(due)
    #expect(timer.index == 1)
    #expect(timer.progress(at: at(8)) == 0)
    #expect(timer.deadline == at(16))
}

@Test func afterTheLastComesTheFirst() {
    var timer = SpotlightTimer(count: 2, index: 1, at: at(0))
    let moved = timer.tick(at: at(8))
    #expect(moved)
    #expect(timer.index == 0)
}

@Test func oneTitleNeverMoves() {
    var timer = SpotlightTimer(count: 1, at: at(0))
    #expect(!timer.isRunning)
    #expect(timer.deadline == nil)
    let moved = timer.tick(at: at(60))
    #expect(!moved)
}

@Test func aHoldStopsTheClockAndItGoesOnWhereItWas() {
    var timer = SpotlightTimer(count: 3, at: at(0))
    timer.hold(.offscreen, true, at: at(3))
    #expect(timer.deadline == nil)
    let moved = timer.tick(at: at(20))
    #expect(!moved)
    #expect(timer.progress(at: at(20)) == 3.0 / 8)
    timer.hold(.offscreen, false, at: at(20))
    #expect(timer.deadline == at(25))
}

@Test func theClockWaitsForEveryHoldToGo() {
    var timer = SpotlightTimer(count: 3, at: at(0))
    timer.hold(.background, true, at: at(2))
    timer.hold(.hidden, true, at: at(3))
    timer.hold(.background, false, at: at(4))
    #expect(!timer.isRunning)
    timer.hold(.hidden, false, at: at(5))
    #expect(timer.deadline == at(11))
}

/// The last of several changes in one frame isn't passed on, so the task that waits was started while the clock was held, or
/// for an earlier deadline.
@MainActor @Test(arguments: [true, false]) func aStartItsTaskNeverHeardOfStillTurnsTheTitle(held: Bool) async throws {
    @MainActor final class Clock { var timer = SpotlightTimer(count: 3, at: .now - .milliseconds(7_500)) }
    let clock = Clock()
    clock.timer.hold(.offscreen, held, at: .now)
    let task = Task { await SpotlightTimer.wait(for: { clock.timer.deadline }) { clock.timer.tick(at: .now) } }
    try await Task.sleep(for: .milliseconds(50))
    // In one frame.
    clock.timer.hold(.offscreen, true, at: .now)
    clock.timer.hold(.offscreen, false, at: .now)
    await waitUntil { clock.timer.index == 1 }
    task.cancel()
}

@Test func aFingerLetGoStartsTheTitleOver() {
    var timer = SpotlightTimer(count: 3, at: at(0))
    timer.hold(.touch, true, at: at(5))
    #expect(timer.progress(at: at(6)) == 5.0 / 8)
    timer.hold(.touch, false, at: at(9))
    #expect(timer.progress(at: at(9)) == 0)
    #expect(timer.deadline == at(17))
}

@Test func aSwipeToAnotherTitleStartsItsTimeOver() {
    var timer = SpotlightTimer(count: 3, at: at(0))
    timer.hold(.touch, true, at: at(5))
    timer.show(2, at: at(6))
    #expect(timer.index == 2)
    #expect(!timer.isRunning)
    timer.hold(.touch, false, at: at(7))
    #expect(timer.deadline == at(15))
}

@Test func reduceMotionNeverAdvances() {
    var timer = SpotlightTimer(count: 3, at: at(0))
    timer.hold(.reduceMotion, true, at: at(0))
    timer.hold(.touch, true, at: at(1))
    timer.hold(.touch, false, at: at(2))
    let moved = timer.tick(at: at(100))
    #expect(!moved)
    #expect(timer.index == 0)
}

@Test func fewerTitlesKeepTheCurrentOneInRange() {
    var timer = SpotlightTimer(count: 4, index: 3, at: at(0))
    timer.update(count: 2, at: at(1))
    #expect(timer.index == 1)
    #expect(timer.deadline == at(9))
}

@Test func virtualSpotlightPagesWrapBothWaysIncludingTwoTitles() {
    #expect((-4...4).map { SpotlightTimer.index(at: $0, count: 3) } == [2, 0, 1, 2, 0, 1, 2, 0, 1])
    #expect((-3...3).map { SpotlightTimer.index(at: $0, count: 2) } == [1, 0, 1, 0, 1, 0, 1])
    #expect(SpotlightTimer.index(at: Int.min, count: 2) == 0)
    #expect(SpotlightTimer.index(at: -1, count: 1) == 0)
    #expect(SpotlightTimer.index(at: -1, count: 0) == 0)
}

@Test func liftingThePressDoesNotRestartTheClockWhilePagingSettles() {
    var timer = SpotlightTimer(count: 2, at: at(0))
    timer.hold(.press, true, at: at(2))
    timer.hold(.touch, true, at: at(3))
    timer.hold(.press, false, at: at(4))
    #expect(timer.deadline == nil)
    timer.hold(.touch, false, at: at(5))
    #expect(timer.deadline == at(13))
}
