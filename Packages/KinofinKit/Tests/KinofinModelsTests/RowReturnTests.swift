import KinofinKit
import Testing

@testable import KinofinModels

/// A row goes back to its start for a new first title, and not from under somebody who is looking through it.
@MainActor @Test func aRowInUseStaysWhereItIs() async {
    // Its two minutes, at a 200th of their length.
    await Waits.$pace.withValue(0.005) {
        let row = RowReturn()
        #expect(await row.isDue(for: "Harbour Light") == false)
        #expect(await row.isDue(for: nil) == false)
        // Nobody has touched it.
        row.isAway = true
        #expect(await row.isDue(for: "Winter Ferry"))
        row.use()
        let began = ContinuousClock.now
        #expect(await row.isDue(for: "Winter Ferry") == false)
        #expect(await row.isDue(for: "Quiet Orbit"))
        #expect(ContinuousClock.now - began >= .milliseconds(500))

        // A page opened over it meanwhile: it asks again once it is back. The two minutes whole: beside all the other
        // tests the short ones were over before the page came.
        row.use()
        let covered = Task { await Waits.$pace.withValue(1) { await row.isDue(for: "Salt Road") } }
        try? await Task.sleep(for: .milliseconds(20))
        covered.cancel()
        #expect(await covered.value == false)
        #expect(await row.isDue(for: "Salt Road"))

        // VoiceOver switched on while it waits: looked at as it was to begin with, the row moved under it.
        row.use()
        let start = ContinuousClock.now
        let moves = await row.isDue(for: "Tin Lantern") { ContinuousClock.now - start >= .milliseconds(500) }
        #expect(!moves)
    }
}

/// At its start a new first title is in sight at once, however lately the row was moved: none of the two minutes.
@MainActor @Test func aRowAtItsStartWaitsForNothing() async {
    let row = RowReturn()
    #expect(await row.isDue(for: "Harbour Light") == false)
    row.use()
    let began = ContinuousClock.now
    #expect(await row.isDue(for: "Winter Ferry"))
    #expect(ContinuousClock.now - began < .seconds(60))
}
