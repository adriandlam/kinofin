import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

private let film = Data(
    #"{"Items":[{"Id":"m","ServerId":"s","Name":"The Long Voyage","Type":"Movie"}],"TotalRecordCount":1}"#.utf8)

/// Siri and Shortcuts wait only so long: a server that is asleep, asked first, doesn't hold up a title another one has.
@Test func aServerThatIsAsleepDoesntHoldUpATitleSiriLooksFor() async throws {
    let asleep = SilentTransport()
    let started = ContinuousClock.now
    let found = await TitleMatch.copies(
        named: "voyage",
        on: [
            ("leeds", client(asleep)), ("bristol", client(FakeTransport { _ in (200, film) })),
        ])
    #expect(
        found.flatMap(\.self).map(\.serverID) == ["bristol"]
            && found.flatMap(\.self).map(\.item.name) == ["The Long Voyage"])
    #expect(asleep.calledOff == 1 && ContinuousClock.now - started < .seconds(8))
}

/// With nothing found yet there is nobody to go on with: a server that takes longer is waited for.
@Test func aSlowServerIsWaitedForWhileNobodyHasTheTitle() async throws {
    let slow = GatedTransport(FakeTransport { _ in (200, film) })
    slow.hold { _ in true }
    let finding = Task {
        await TitleMatch.copies(
            named: "voyage",
            on: [
                ("bristol", client(FakeTransport { _ in (200, Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8)) })),
                ("leeds", client(slow)),
            ])
    }
    await slow.untilHeld()
    try await Task.sleep(for: PageBuilder.patience + .milliseconds(300))
    slow.open()
    #expect(await finding.value.flatMap(\.self).map(\.serverID) == ["leeds"])
}

private func client(_ transport: any HTTPTransport) -> JellyfinClient {
    JellyfinClient(
        baseURL: URL(string: "https://server.invalid")!, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"),
        token: "t", userID: "u", transport: transport)
}
