import Foundation
import KinofinKit
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

private func account(_ server: String, _ name: String, user: String = "alex") -> Account {
    Account(
        serverID: server, serverName: name, baseURL: URL(string: "https://\(server).example.com")!, userID: "u-\(user)",
        userName: user, primaryImageTag: nil)
}

/// The sidebar's account row says one thing about the servers: how many, or the one that needs something. A refused
/// sign-in is the thing to act on first.
@MainActor @Test func theAccountRowSaysHowTheServersAre() {
    let (home, away) = (account("s1", "home"), account("s2", "edinburgh"))
    #expect(AccountRow.serversLine(servers: [home], down: [], signedOut: []) == ("home", .connected))
    #expect(AccountRow.serversLine(servers: [home, away], down: [], signedOut: []) == ("2 servers", .connected))
    #expect(AccountRow.serversLine(servers: [home, away], down: [away], signedOut: []) == ("Can’t reach edinburgh", .notReachable))
    #expect(AccountRow.serversLine(servers: [home, away], down: [home, away], signedOut: []) == ("Can’t reach 2 servers", .notReachable))
    #expect(AccountRow.serversLine(servers: [home, away], down: [home], signedOut: [away]) == ("Signed out of edinburgh", .signedOut))
    #expect(AccountRow.serversLine(servers: [home, away], down: [], signedOut: [], refusing: [away]) == ("No access to edinburgh", .refused))
    // Two people on one server is one server.
    #expect(AccountRow.serversLine(servers: [home, account("s1", "home", user: "Robin")], down: [], signedOut: []) == ("home", .connected))
}

/// Every state of the row draws, in both appearances.
@MainActor @Test func theAccountRowRenders() throws {
    let rows = VStack(alignment: .leading, spacing: 4) {
        AccountRowContent(name: "alex", face: nil, line: "2 servers", status: .connected)
        AccountRowContent(name: "alex", face: nil, line: "Can’t reach edinburgh", status: .notReachable)
        AccountRowContent(name: "alex", face: nil, line: "Signed out of edinburgh", status: .signedOut)
    }
    try renderBoth(rows.frame(width: 220).padding(8), "account-row")
}

/// Add User… from Settings › Servers opens its sheet over Settings, not over the library window behind it.
@MainActor @Test func addUserFromSettingsStaysInSettings() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, _) = try await signedIn(folder)
    await app.addUser(to: try #require(app.library?.accounts.first?.serverID), inSettings: true)
    #expect(app.sheet != nil && app.sheetInSettings)
}
