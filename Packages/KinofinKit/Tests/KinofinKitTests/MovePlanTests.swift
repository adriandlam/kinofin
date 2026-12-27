import Foundation
@testable import KinofinKit
import Testing

private let now = Date(timeIntervalSince1970: 1000)
private let item = MergedItem(id: "title", copies: [ItemCopy(
    serverID: "server", item: BaseItem(id: "movie", name: "Movie", serverID: "server", type: "Movie"))])

private func plan() throws -> MovePlan {
    try #require(MovePlan(source: .target(deviceID: "mac"), destination: .target(deviceID: "tv"), item: item))
}

@Suite struct MovePlanTests {
    @Test func movingPausesThenPlaysThenMessagesAndStopsOnlyAfterConfirmation() throws {
        var move = try plan()
        #expect(move.step == .pauseSource)
        move.update(.destinationPlaying, now: now, extrapolatedPositionTicks: 0)
        #expect(move.step == .pauseSource)
        move.performed(now: now)
        #expect(move.step == .waitForSource(until: now.addingTimeInterval(1.5)))
        move.update(.sourcePaused(positionTicks: 100_000_000), now: now.addingTimeInterval(1), extrapolatedPositionTicks: 999)
        #expect(move.step == .playDestination(startPositionTicks: 80_000_000))
        #expect(move.item == item)
        move.performed(now: now.addingTimeInterval(1.1))
        #expect(move.step == .waitForDestination(until: now.addingTimeInterval(11.1)))
        move.update(.sourcePaused(positionTicks: 100_000_000), now: now.addingTimeInterval(2), extrapolatedPositionTicks: 999)
        #expect(move.step == .waitForDestination(until: now.addingTimeInterval(11.1)))
        move.update(.destinationPlaying, now: now.addingTimeInterval(2.1), extrapolatedPositionTicks: 999)
        #expect(move.step == .messageSource)
        move.performed(now: now.addingTimeInterval(2.2))
        #expect(move.step == .stopSource)
        move.performed(now: now.addingTimeInterval(2.3))
        #expect(move.step == .finished)
        move.update(.destinationPlaying, now: now.addingTimeInterval(10), extrapolatedPositionTicks: 999)
        move.performed(now: now.addingTimeInterval(10))
        #expect(move.step == .finished)
    }

    @Test func resolvingTheTitleWhilePausedDoesNotRestartTheWait() throws {
        var move = try plan()
        move.performed(now: now)
        let resolved = MergedItem(id: "resolved", copies: item.copies)
        move.item = resolved
        #expect(move.item == resolved)
        #expect(move.step == .waitForSource(until: now.addingTimeInterval(1.5)))
    }

    @Test func aMissingPausePushUsesTheExtrapolatedPositionAtOneAndAHalfSeconds() throws {
        var move = try plan()
        move.performed(now: now)
        move.update(now: now.addingTimeInterval(1.499), extrapolatedPositionTicks: 120_000_000)
        #expect(move.step == .waitForSource(until: now.addingTimeInterval(1.5)))
        move.update(now: now.addingTimeInterval(1.5), extrapolatedPositionTicks: 135_000_000)
        #expect(move.step == .playDestination(startPositionTicks: 115_000_000))
    }

    @Test(arguments: [1.5, 2.0]) func aPauseConfirmationBeatsTheDeadlineAndTheExtrapolatedPosition(elapsed: Double) throws {
        var move = try plan()
        move.performed(now: now)
        move.update(
            .sourcePaused(positionTicks: 100_000_000), now: now.addingTimeInterval(elapsed),
            extrapolatedPositionTicks: 135_000_000)
        #expect(move.step == .playDestination(startPositionTicks: 80_000_000))
    }

    @Test(arguments: [10.0, 11.0])
    func aPlayingDestinationBeatsTheDeadlineBeforeTheWaitWasAdvanced(elapsed: Double) throws {
        var move = try plan()
        move.performed(now: now)
        move.update(.sourcePaused(positionTicks: 100_000_000), now: now.addingTimeInterval(1), extrapolatedPositionTicks: 0)
        let playedAt = now.addingTimeInterval(1)
        move.performed(now: playedAt)
        move.update(.destinationPlaying, now: playedAt.addingTimeInterval(elapsed), extrapolatedPositionTicks: 0)
        #expect(move.step == .messageSource)
        move.performed(now: playedAt.addingTimeInterval(elapsed))
        #expect(move.step == .stopSource)
    }

    @Test func theMoveNeverRewindsPastTheBeginning() throws {
        for position in [Int64.min, 0, 10_000_000, 20_000_000] {
            var move = try plan()
            move.performed(now: now)
            move.update(.sourcePaused(positionTicks: position), now: now.addingTimeInterval(1), extrapolatedPositionTicks: 999)
            #expect(move.step == .playDestination(startPositionTicks: 0))
        }
    }

    @Test func anUnconfirmedDestinationLeavesTheSourcePausedAndNeverSendsStop() throws {
        var move = try plan()
        move.performed(now: now)
        move.update(.sourcePaused(positionTicks: 100_000_000), now: now.addingTimeInterval(1), extrapolatedPositionTicks: 0)
        move.performed(now: now.addingTimeInterval(2))
        move.update(now: now.addingTimeInterval(11.999), extrapolatedPositionTicks: 0)
        #expect(move.step == .waitForDestination(until: now.addingTimeInterval(12)))
        move.update(now: now.addingTimeInterval(12), extrapolatedPositionTicks: 0)
        #expect(move.step == .failed(.destinationUnconfirmed))
        move.update(.destinationPlaying, now: now.addingTimeInterval(13), extrapolatedPositionTicks: 0)
        move.performed(now: now.addingTimeInterval(13))
        #expect(move.step == .failed(.destinationUnconfirmed))
    }

    @Test func aFailedPauseOrPlayEndsTheMoveWithoutStoppingTheSource() throws {
        var move = try plan()
        move.performed(now: now, succeeded: false)
        #expect(move.step == .failed(.sourcePauseFailed))
        move = try plan()
        move.performed(now: now)
        move.update(now: now.addingTimeInterval(1.5), extrapolatedPositionTicks: 100_000_000)
        move.performed(now: now.addingTimeInterval(2), succeeded: false)
        #expect(move.step == .failed(.destinationPlayFailed))
    }

    @Test func aFailedNoteStillStopsTheSourceButAFailedStopIsReported() throws {
        var move = try plan()
        move.performed(now: now)
        move.update(.sourcePaused(positionTicks: 100_000_000), now: now.addingTimeInterval(1), extrapolatedPositionTicks: 0)
        move.performed(now: now.addingTimeInterval(1))
        move.update(.destinationPlaying, now: now.addingTimeInterval(2), extrapolatedPositionTicks: 0)
        move.performed(now: now.addingTimeInterval(2), succeeded: false)
        #expect(move.step == .stopSource)
        move.performed(now: now.addingTimeInterval(2), succeeded: false)
        #expect(move.step == .failed(.sourceStopFailed))
    }

    /// Here the title has to open, and its player says when it can't. Closed after three seconds, or thirty, one the
    /// server converts never played, nor one whose question about HDR waited for its answer.
    @Test func aTitleMovedHereHasTimeToOpen() throws {
        var move = try #require(MovePlan(source: .target(deviceID: "tv"), destination: .phone, item: item))
        move.performed(now: now)
        move.update(.sourcePaused(positionTicks: 100_000_000), now: now, extrapolatedPositionTicks: 0)
        move.performed(now: now)
        #expect(move.step == .waitForDestination(until: now.addingTimeInterval(3_600)))
    }

    @Test func thePhoneCanBeEitherEndpointAndMovingToTheSameEndpointDoesNothing() throws {
        let toPhone = try #require(MovePlan(source: .target(deviceID: "mac"), destination: .phone, item: item))
        let fromPhone = try #require(MovePlan(source: .phone, destination: .target(deviceID: "tv"), item: item))
        #expect(toPhone.destination == .phone && fromPhone.source == .phone)
        #expect(toPhone.step == .pauseSource && fromPhone.step == .pauseSource)
        #expect(MovePlan(source: .phone, destination: .phone, item: item) == nil)
    }
}
