import Foundation
import Observation
import Testing

@testable import KinofinModels

@MainActor @Observable private final class ConfirmationState {
    var ready = false
}

@MainActor @Test func confirmationReturnsForAnImmediateValueALaterChangeAndATimeout() async {
    let immediate = await PlaybackConfirmation.wait(until: .now) { true }
    #expect(immediate == true)

    let state = ConfirmationState()
    let (reads, observed) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let change = Task {
        for await _ in reads {
            state.ready = true
            return
        }
    }
    defer { observed.finish(); change.cancel() }
    // A deadline far off: it returns on the change, and 2 s ran out in a full test run that kept the main actor busy.
    let later = await PlaybackConfirmation.wait(until: .now.addingTimeInterval(60)) {
        if state.ready { return true }
        observed.yield(())
        return nil
    }
    #expect(later == true)

    state.ready = false
    let deadline = Date.now.addingTimeInterval(0.02)
    let expired = await PlaybackConfirmation.wait(until: deadline) { state.ready ? true : nil }
    #expect(expired == nil && Date.now >= deadline)
}
