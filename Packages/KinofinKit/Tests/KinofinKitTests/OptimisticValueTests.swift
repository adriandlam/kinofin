import Foundation
@testable import KinofinKit
import Testing

private let now = Date(timeIntervalSince1970: 1000)

@Suite struct OptimisticValueTests {
    @Test(arguments: [false, true]) func pausingAndPlayingChangeAtOnceAndAPushConfirmsThem(paused: Bool) {
        var state = OptimisticValue(!paused)
        state.set(paused, now: now)
        #expect(state.value == paused && state.isPending)
        #expect(state.confirmed == !paused)
        #expect(state.receive(paused, reportedAt: now, now: now.addingTimeInterval(1)) == .confirmed)
        #expect(state.value == paused && !state.isPending)
    }

    @Test func aContradictionWaitsForAReportAtLeastOneSecondAfterTheTap() {
        var volume = OptimisticValue(20)
        volume.set(40, now: now)
        #expect(volume.receive(30, reportedAt: now.addingTimeInterval(0.2), now: now.addingTimeInterval(0.2)) == nil)
        #expect(volume.value == 40 && volume.isPending)
        #expect(volume.receive(30, reportedAt: now.addingTimeInterval(1), now: now.addingTimeInterval(1)) == .reverted)
        #expect(volume.value == 30 && volume.confirmed == 30 && !volume.isPending)
    }

    @Test func aStaleOrUndatedDisagreementKeepsTheTapUntilItsOriginalDeadline() {
        let reports: [Date?] = [now.addingTimeInterval(-0.001), nil]
        for reportedAt in reports {
            var volume = OptimisticValue(20)
            volume.set(40, now: now)
            #expect(volume.pending?.requestedAt == now)
            #expect(volume.receive(30, reportedAt: reportedAt, now: now.addingTimeInterval(2.5)) == nil)
            #expect(volume.value == 40 && volume.confirmed == 30 && volume.isPending)
            #expect(volume.advance(now: now.addingTimeInterval(2.999)) == nil)
            #expect(volume.value == 40)
            #expect(volume.advance(now: now.addingTimeInterval(3)) == .reverted)
            #expect(volume.value == 30 && !volume.isPending)
        }
    }

    @Test func aPushBeforeTheLatestTapCannotRevertItsReplacement() {
        var volume = OptimisticValue(20)
        volume.set(40, now: now)
        volume.set(60, now: now.addingTimeInterval(2))
        #expect(volume.receive(40, reportedAt: now.addingTimeInterval(1), now: now.addingTimeInterval(2.5)) == nil)
        #expect(volume.value == 60 && volume.confirmed == 40 && volume.isPending)
        #expect(volume.advance(now: now.addingTimeInterval(5)) == .reverted)
        #expect(volume.value == 40)
    }

    @Test func aSeekStaysPendingUntilThePositionPushAgrees() {
        var position = OptimisticValue(Int64(100_000_000))
        position.set(700_000_000, now: now)
        #expect(position.advance(now: now.addingTimeInterval(2.999)) == nil)
        #expect(position.value == 700_000_000 && position.isPending)
        #expect(position.receive(700_000_000, reportedAt: now, now: now.addingTimeInterval(2.999)) == .confirmed)
        #expect(position.advance(now: now.addingTimeInterval(10)) == nil)
        #expect(position.value == 700_000_000)
    }

    @Test func noResponseRevertsAtThreeSecondsAndNeverEarlier() {
        var paused = OptimisticValue(false)
        paused.set(true, now: now)
        for elapsed in [0.0, 1.0, 2.999] {
            #expect(paused.advance(now: now.addingTimeInterval(elapsed)) == nil)
            #expect(paused.value && paused.isPending)
        }
        #expect(paused.advance(now: now.addingTimeInterval(3)) == .reverted)
        #expect(!paused.value && !paused.isPending)
        #expect(paused.advance(now: now.addingTimeInterval(4)) == nil)
    }

    @Test func muteVolumeAndTracksEachHoldTheirOwnPendingValue() {
        var mute = OptimisticValue(false)
        var volume = OptimisticValue(20)
        var audio = OptimisticValue(1)
        var subtitle = OptimisticValue<Int?>(3)
        mute.set(true, now: now)
        volume.set(40, now: now)
        audio.set(2, now: now)
        subtitle.set(nil, now: now)
        #expect(mute.value && volume.value == 40 && audio.value == 2 && subtitle.value == nil)
        #expect(subtitle.isPending, "subtitles off is a pending value, not the absence of one")
        #expect(volume.receive(40, reportedAt: now, now: now.addingTimeInterval(1)) == .confirmed)
        #expect(mute.isPending && audio.isPending && subtitle.isPending)
        #expect(mute.receive(false, reportedAt: now.addingTimeInterval(1), now: now.addingTimeInterval(1)) == .reverted)
        #expect(audio.receive(2, reportedAt: now, now: now.addingTimeInterval(1)) == .confirmed)
        #expect(subtitle.receive(nil, reportedAt: now, now: now.addingTimeInterval(1)) == .confirmed)
        subtitle.set(5, now: now.addingTimeInterval(2))
        #expect(subtitle.receive(2, reportedAt: now.addingTimeInterval(3), now: now.addingTimeInterval(3)) == .reverted)
        #expect(subtitle.value == 2)
    }

    @Test func aNewTapReplacesThePendingValueAndRestartsItsDeadline() {
        var volume = OptimisticValue(20)
        volume.set(40, now: now)
        volume.set(60, now: now.addingTimeInterval(2))
        #expect(volume.advance(now: now.addingTimeInterval(3)) == nil)
        #expect(volume.value == 60 && volume.confirmed == 20)
        #expect(volume.advance(now: now.addingTimeInterval(5)) == .reverted)
        #expect(volume.value == 20)
    }

    @Test func anAgreeingPushAfterTheDeadlineConfirmsBeforeAdvanceRuns() {
        var mute = OptimisticValue(false)
        mute.set(true, now: now)
        #expect(mute.receive(true, reportedAt: nil, now: now.addingTimeInterval(4)) == .confirmed)
        #expect(mute.value && !mute.isPending)
    }

    @Test func reconnectingWithoutAPushKeepsTheLastKnownState() {
        var volume = OptimisticValue(40)
        #expect(volume.advance(now: now.addingTimeInterval(3600)) == nil)
        #expect(volume.value == 40 && !volume.isPending)
        #expect(volume.receive(50, reportedAt: now, now: now.addingTimeInterval(3601)) == nil)
        #expect(volume.value == 50)
    }

    @Test func aFieldCanDefineAgreementAndKeepsTheReportedValue() {
        var position = OptimisticValue(10)
        position.set(100, now: now)
        #expect(position.receive(104, reportedAt: nil, now: now, agrees: { abs($0 - $1) <= 5 }) == .confirmed)
        #expect(position.value == 104 && position.confirmed == 104 && !position.isPending)
        var volume = OptimisticValue(10)
        volume.set(100, now: now)
        #expect(volume.receive(104, reportedAt: now.addingTimeInterval(1), now: now.addingTimeInterval(1)) == .reverted)
    }

    @Test func anAgreeingPushAcknowledgesARequestAfterItReverted() {
        var volume = OptimisticValue(20)
        volume.set(40, now: now)
        #expect(volume.advance(now: now.addingTimeInterval(3)) == .reverted)
        #expect(volume.receive(40, reportedAt: now.addingTimeInterval(4), now: now.addingTimeInterval(4)) == .confirmed)
        #expect(volume.value == 40 && volume.unconfirmed == nil)
        #expect(volume.receive(40, reportedAt: now.addingTimeInterval(5), now: now.addingTimeInterval(5)) == nil)
    }

    @Test func settlingKeepsTheTapWithoutReportingARevertOrAwaitingConfirmation() {
        var subtitle = OptimisticValue<Int?>(3)
        subtitle.set(nil, now: now)
        subtitle.settle()
        #expect(subtitle.value == nil && subtitle.confirmed == nil && !subtitle.isPending)
        #expect(subtitle.unconfirmed == nil && subtitle.advance(now: now.addingTimeInterval(3)) == nil)
        #expect(subtitle.receive(2, reportedAt: now.addingTimeInterval(4), now: now.addingTimeInterval(4)) == nil)
        #expect(subtitle.value == 2)
    }
}
