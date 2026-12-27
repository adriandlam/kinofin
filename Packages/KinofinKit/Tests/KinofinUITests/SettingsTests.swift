import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

/// Each pane renders with real rows: Servers with two servers signed in, the rest from their defaults.
@MainActor @Test func paneSnapshots() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (app, _) = try await signedIn(folder)
    var server = Account(
        serverID: "s3", serverName: "home", baseURL: URL(string: "https://jellyfin.example.com")!, userID: "u1", userName: "alex",
        primaryImageTag: nil)
    server.addresses.append(URL(string: "http://192.168.1.20:8096")!)
    let panes: [(String, AnyView)] = [
        ("general", AnyView(GeneralPane(app: app, checksForUpdates: .constant(true)))), ("servers", AnyView(ServersPane(app: app))),
        ("playback", AnyView(PlaybackPane(hasMPV: true))), ("languages", AnyView(LanguagesPane())),
        ("subtitles", AnyView(SubtitlesPane(app: app))),
        ("integrations", AnyView(IntegrationsPane(app: app))), ("seerr-sheet", AnyView(SeerrSheet(app: app))),
        ("server-details", AnyView(ServerDetailsSheet(app: app, account: server))),
    ]
    for (name, pane) in panes {
        let rep = try await renderWindow(
            pane.frame(width: 680).preferredColorScheme(.dark).transaction { $0.animation = nil }, size: CGSize(width: 680, height: 760),
            name: "settings-\(name)", appearance: .darkAqua)
        #expect(hasContent(rep), "\(name)")
    }
}

/// A server's row says how it is, in a word beside a dot. A check that just failed reads Not Reachable here at once
/// (the sidebar waits 30 s to be sure before it warns), and a refused sign-in is the thing to act on first.
@MainActor @Test func aServersRowSaysHowItIs() {
    let account = Account(
        serverID: "s1", serverName: "home", baseURL: URL(string: "https://jellyfin.example.com")!, userID: "u1", userName: "alex",
        primaryImageTag: nil)
    #expect(ServersPane.status(account, signedOut: [], notAnswering: []) == .connected)
    #expect(ServersPane.status(account, signedOut: [], notAnswering: ["s1"]) == .notReachable)
    #expect(ServersPane.status(account, signedOut: [account], notAnswering: ["s1"]) == .signedOut)
    #expect(ServersPane.status(account, signedOut: [], refusing: [account], notAnswering: ["s1"]) == .refused)
    #expect([ConnectionState.connected, .notReachable, .signedOut].map(\.title) == ["Connected", "Not Reachable", "Signed Out"])
}

/// The pane asks the servers how they are when it opens: what it showed was only what Home last learned.
@MainActor @Test func theServersPaneChecksWhenItOpens() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = FakeTransport { try homeServer.handle($0) }
    let (app, _) = try await signedIn(folder, server: server)
    let before = server.requests.count
    _ = try await renderWindow(
        ServersPane(app: app).frame(width: 680).preferredColorScheme(.dark), size: CGSize(width: 680, height: 400), name: "settings-servers-open",
        appearance: .darkAqua, until: { _ in server.requests.count > before })
    #expect(server.requests.count > before)
}

/// A renamed server is renamed everywhere in Kinofin, and nothing is sent to the server.
@MainActor @Test func renameReachesTheLibrary() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let (_, library) = try await signedIn(folder)
    let server = try #require(library.accounts.first?.serverID)
    await library.rename(server: server, to: "Bristol")
    #expect(library.accounts.first?.serverName == "Bristol")
}

/// Sign Out's confirmation says, as Loupe's does, what stays: the library on the server. What goes is every title
/// from it, not only Home's.
@MainActor @Test func signOutSaysWhatStays() {
    #expect(
        ServerDetailsSheet.signOutMessage(serverName: "edinburgh")
            == "Your library stays on edinburgh. Its titles leave Kinofin until you sign in again.")
}

/// Settings › Playback › Player says what each choice does, and what mpv gives up.
@Test func playerSettingNotes() {
    #expect(PlaybackPane.engineNote(.automatic) == "Plays with mpv when the server would otherwise convert a file at a loss, and never when that would cost HDR.")
    #expect(PlaybackPane.engineNote(.avPlayer) == "Always plays with AVPlayer, with Picture in Picture and AirPlay.")
    #expect(PlaybackPane.engineNote(.mpv) == "Always plays with mpv. Picture in Picture and AirPlay video aren’t available with mpv.")
}
