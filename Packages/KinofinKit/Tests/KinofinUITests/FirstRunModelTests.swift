import Foundation
import KinofinKit
import KinofinTestSupport
import Synchronization
import Testing

@testable import KinofinUI

@MainActor func makeApp(
    _ transport: any HTTPTransport, discovered: [DiscoveredServer] = [], folder: URL, keychain: FakeKeychain = FakeKeychain(),
    prefs: Preferences = .shared
) -> AppModel {
    AppModel(
        accounts: AccountStore(
            file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: keychain, service: "t")),
        identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), transport: transport,
        discover: { _, _ in discovered }, sleep: { _ in await Task.yield() },
        homeCache: HomeCache(file: folder.appending(path: "home.json")),
        imageCache: DiskImageCache(directory: folder.appending(path: "images")), prefs: prefs)
}

@MainActor @Test func appStartsInLibraryWhenSignedIn() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let keychain = FakeKeychain()
    let empty = makeApp(server(standardRoutes), folder: folder, keychain: keychain)
    await empty.start()
    #expect(empty.phase == .firstRun)
    await empty.accounts.add(
        Account(
            serverID: "s1", serverName: "Example", baseURL: URL(string: "https://jellyfin.example.com")!,
            userID: "u1", userName: "alex", primaryImageTag: nil), token: "T1")
    let again = makeApp(server(standardRoutes), folder: folder, keychain: keychain)
    await again.start()
    #expect(again.phase == .library && again.firstRun == nil)
}

/// Add Another Server isn't a one-way street: Cancel opens the library with the servers already signed in.
@MainActor @Test func cancelAfterAddAnotherServerOpensTheLibrary() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var routes = standardRoutes
    routes["/Users/AuthenticateByName"] = (200, Fixture.data("auth.json"))
    let app = makeApp(server(routes), folder: folder)
    await app.start()
    let model = try #require(app.firstRun)
    model.address = "https://jellyfin.example.com"
    model.go(to: .enterAddress)
    await model.next()
    model.username = "alex"
    await model.next()
    await model.next()
    try #require(model.step == .signedIn)
    model.addAnotherServer()
    #expect(app.phase == .firstRun && !model.canGoBack && !app.session.servers.isEmpty)
    app.leaveFirstRun()
    #expect(app.phase == .library && app.firstRun == nil && app.session.servers.count == 1)
}

/// Sign-ins the keychain won't give back (a build signed another way saved them): the servers are still known, so
/// launch opens on the first one's sign-in with the name filled in, not on Welcome and finding the server again.
@MainActor @Test func lostSignInsOpenOnTheirServer() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let account = Account(
        serverID: "s1", serverName: "Example", baseURL: URL(string: "https://jellyfin.example.com")!, userID: "u1",
        userName: "alex", primaryImageTag: nil)
    await makeApp(server(standardRoutes), folder: folder).accounts.add(account, token: "T1")

    // The same accounts file, a keychain with nothing in it.
    let app = makeApp(server(standardRoutes), folder: folder)
    await app.start()
    let model = try #require(app.firstRun)
    #expect(app.phase == .firstRun && model.step == .username && model.username == "alex" && model.canGoBack)

    // A server that doesn't answer: its address is there to try again or change.
    let away = makeApp(server([:]), folder: folder)
    await away.start()
    let stuck = try #require(away.firstRun)
    #expect(stuck.step == .enterAddress && stuck.address == "https://jellyfin.example.com")
}

@MainActor @Test func quickConnectPollsUntilApprovedEvenAfterAnUnreachableAnswer() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let polls = Mutex(0)
    var routes = standardRoutes
    routes["/QuickConnect/Initiate"] = (200, Fixture.data("quickconnect-initiate.json"))
    routes["/Users/AuthenticateWithQuickConnect"] = (200, Fixture.data("auth.json"))
    let fixed = routes
    let transport = FakeTransport { request in
        if request.url?.path == "/QuickConnect/Connect" {
            let n = polls.withLock { $0 += 1; return $0 }
            if n == 2 { throw JellyfinError.unreachable }
            return (200, Fixture.data(n >= 3 ? "quickconnect-state.json" : "quickconnect-initiate.json"))
        }
        return fixed[request.url?.path ?? ""] ?? (404, Data())
    }
    let app = makeApp(transport, folder: folder)
    await app.start()
    let model = try #require(app.firstRun)
    model.go(to: .enterAddress)
    model.address = "jellyfin.example.com"
    await model.next()
    await model.startQuickConnect()
    #expect(model.step == .signedIn)
    #expect(model.quickConnectCode == "123456")
    #expect(polls.withLock { $0 } == 3)
    #expect(await app.accounts.accounts().map(\.userName) == ["alex"])
    #expect(model.signedInName == "alex")
    await model.next()
    #expect(app.phase == .library)
}
