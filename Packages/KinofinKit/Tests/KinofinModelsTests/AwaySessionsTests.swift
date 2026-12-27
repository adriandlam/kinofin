import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// The device names Siri is given: iOS asked four times as the app opened, and so was every server.
@MainActor @Suite struct AwaySessionsTests {
    private let clock = Locked(Date(timeIntervalSince1970: 1_800_000_000))
    private let away = Locked(false)

    /// `off`: gives no answer while `away`.
    private func server(_ id: String, user: String = "alex", off: Bool = false) -> (SignedInServer, FakeTransport) {
        let transport = FakeTransport { [away] _ in
            if off, away.value { throw JellyfinError.unreachable }
            return (200, Data(#"[{"Id":"\#(id)-tv","DeviceId":"tv-\#(id)","DeviceName":"\#(user)’s TV","UserId":"\#(user)","Client":"Kinofin"}]"#.utf8))
        }
        return (SignedInServer(id: id, name: id, client: JellyfinClient(baseURL: URL(string: "https://\(id).example.com")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"), token: "token", userID: user, transport: transport)), transport)
    }

    @Test func askedFourTimesAtOnceEachServerAnswersOnce() async {
        let (bristol, leeds) = (server("bristol"), server("leeds"))
        let devices = AwaySessions(now: { [clock] in clock.value })
        async let one = devices.sessions([bristol.0, leeds.0])
        async let two = devices.sessions([bristol.0, leeds.0])
        async let three = devices.sessions([bristol.0, leeds.0])
        let found = await [one, two, three, devices.sessions([bristol.0, leeds.0])]
        #expect(found.allSatisfy { $0.map(\.serverID) == ["bristol", "leeds"] })
        clock.value += 9
        #expect(await devices.sessions([bristol.0, leeds.0]).count == 2)
        #expect(bristol.1.requests.count == 1 && leeds.1.requests.count == 1)
        // A device opened since is there a minute later.
        clock.value += 60
        _ = await devices.sessions([bristol.0, leeds.0])
        #expect(bristol.1.requests.count == 2 && leeds.1.requests.count == 2)
    }

    @Test func aServerThatGaveNoAnswerAndAnotherPersonAreAskedAgain() async {
        let (bristol, leeds) = (server("bristol"), server("leeds", off: true))
        let devices = AwaySessions(now: { [clock] in clock.value })
        away.value = true
        #expect(await devices.sessions([bristol.0, leeds.0]).map(\.serverID) == ["bristol"])
        away.value = false
        #expect(await devices.sessions([bristol.0, leeds.0]).map(\.serverID) == ["bristol", "leeds"])

        let (robins, asked) = server("bristol", user: "robin")
        #expect(await devices.sessions([robins]).first?.userID == "robin" && asked.requests.count == 1)
        devices.forget()
        _ = await devices.sessions([robins])
        #expect(asked.requests.count == 2)
    }
}
