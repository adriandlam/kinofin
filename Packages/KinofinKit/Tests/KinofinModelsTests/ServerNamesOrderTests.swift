import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// Home said "Can’t reach Leeds and Bath" while Search asked to check that Bath and Leeds are on.
@MainActor @Test func everyPageNamesTheServersInTheAccountsOrder() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let home = HomeModel(
        cache: HomeCache(file: folder.appending(path: "home.json")),
        fetch: { servers in servers.map { .init(serverID: $0.id, outcome: .unreachable) } })
    await home.replaceServers(
        [("a", "Leeds"), ("b", "Bath"), ("c", "Leeds")].map { id, name in
            SignedInServer(
                id: id, name: name,
                client: JellyfinClient(
                    baseURL: URL(string: "https://\(id).example.com")!,
                    identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "t", userID: "alex",
                    transport: FakeTransport { _ in (500, Data()) }))
        })
    await home.refresh()
    #expect(home.awayLine?.text == "Can’t reach Leeds and Bath")
    #expect(home.blankPage() == .unreachable(["Leeds", "Bath"]) && home.serverNames == ["Leeds", "Bath"])
}
