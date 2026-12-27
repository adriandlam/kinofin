import AppKit
import Foundation
@testable import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

@testable import KinofinUI

/// Help › Copy Diagnostics asks each server for its version, puts the report on the pasteboard, and a corner card
/// says so.
@MainActor @Test func copyDiagnosticsFillsThePasteboard() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = FakeTransport { request in
        request.url?.path == "/System/Info/Public" ? (200, Fixture.data("public-info.json")) : try homeServer.handle(request)
    }
    let (app, library) = try await signedIn(folder, server: server)
    let pasteboard = NSPasteboard(name: .init("kinofin-tests-\(UUID().uuidString)"))
    defer { pasteboard.releaseGlobally() }
    // The server's other address, the one away from home, named bare: it goes as well.
    await app.accounts.addAddress(URL(string: "http://away.example.net:8096")!, toServer: "s1")
    await library.loadAccounts()
    KinofinLog(category: "test").error("Item m9 didn't load: https://jellyfin.example.com/Items/m9?api_key=SECRET")
    KinofinLog(category: "test").error("away.example.net didn't answer")
    await app.copyDiagnostics(to: pasteboard)
    let text = try #require(pasteboard.string(forType: .string))
    #expect(text.contains("Server 1: Jellyfin 12.4.0, reachable"))
    #expect(text.contains("test: Item m9 didn't load: <server>/Items/m9\n"))
    #expect(text.contains("test: <server> didn't answer\n"))
    #expect(!text.contains("example.com") && !text.contains("example.net") && !text.contains("SECRET"))
    #expect(library.cards.cards.last?.title == "Diagnostics Copied")
}
