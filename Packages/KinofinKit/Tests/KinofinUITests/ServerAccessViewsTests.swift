import AVFoundation
import AppKit
import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import SwiftUI
import Testing

@testable import KinofinUI

private let header = ServerHeader(name: "CF-Access-Client-Id", value: "9f2c-a-long-secret")

/// The form a login proxy's answer brings up, in first run's window and in the Add Server sheet.
@MainActor @Test func theHeadersFormRenders() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    var routes = standardRoutes
    routes["/System/Info/Public"] = (302, Data())
    let app = makeApp(server(routes), folder: folder)
    await app.start()
    let model = try #require(app.firstRun)
    model.go(to: .enterAddress)
    model.address = "form.example.org"
    await model.next()
    #expect(model.needsHeaders && model.refusal == ServerAccessWords.mayNeedHeaders)
    model.headers.rows[0].name = "CF-Access-Client-Id: 9f2c.access CF-Access-Client-Secret: a-long-secret"
    #expect(model.headers.rows.count == 2)
    let size = CGSize(width: 1440, height: 900)
    let pages: [(String, CGSize?, AnyView)] = [
        ("first-run-headers", size, AnyView(FirstRunView(model: model).frame(width: size.width, height: size.height))),
        (
            "add-server-headers", nil,
            AnyView(FirstRunView(model: model, cancel: {}).background(Color(nsColor: .windowBackgroundColor)))
        ),
    ]
    for (name, size, page) in pages {
        #expect(
            hasContent(
                try await renderWindow(
                    page.environment(\.colorScheme, .dark).transaction { $0.animation = nil }, size: size, name: name,
                    appearance: .darkAqua)))
    }
}

/// Cloudflare's two lines, pasted into either field and before what is there. AppKit's field goes on showing all that
/// was pasted for as long as the cursor is in it, the secret too, and on its way out sends that once more.
@MainActor @Test(arguments: [0, 1]) func pastedHeadersShowAsTheyAreSent(place: Int) async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = URL(string: "https://pasted.example.org")!
    let model = makeApp(server(standardRoutes), folder: folder).awayAddress(
        for: Account(
            serverID: "s1", serverName: "Bristol", baseURL: url, userID: "u1", userName: "alex", primaryImageTag: nil))
    let (host, window) = offscreen(
        Form { CustomHeadersSection(form: Bindable(model).headers, addresses: [url]) }.formStyle(.grouped),
        size: CGSize(width: 460, height: 400))
    func fields() -> [NSTextField] {
        host.layoutSubtreeIfNeeded()
        return descendants(of: host).compactMap { $0 as? NSTextField }.filter(\.isEditable)
    }
    await waitUntil { fields().count == 2 }
    for (id, secret) in [("12ab.access", "34cd"), ("99.access", "77")] {
        let field = fields()[place]
        #expect(window.makeFirstResponder(field))
        let cursor = try #require(field.currentEditor() as? NSTextView)
        cursor.insertText(
            "CF-Access-Client-Id: \(id) CF-Access-Client-Secret: \(secret)",
            replacementRange: NSRange(location: 0, length: 0))
        let shown = ["CF-Access-Client-Id", id, "CF-Access-Client-Secret", secret]
        await waitUntil { fields().map(\.stringValue) == shown }
        #expect(model.headers.headers.map(\.value) == [id, secret])
    }
}

/// A login proxy that no longer takes the headers: Home, the account row and Settings › Servers say so, and Details has
/// them to edit.
@MainActor @Test func aBlockedServerIsSaidWhereItIsLookedFor() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = URL(string: "https://blocked.example.org")!
    ServerAccess.setHeaders([header], at: url)
    defer { ServerAccess.setHeaders([], at: url) }
    let app = makeApp(FakeTransport { _ in (302, Data()) }, folder: folder)
    let account = Account(
        serverID: "s1", serverName: "Bristol", baseURL: url, userID: "u1", userName: "alex", primaryImageTag: nil)
    await app.accounts.add(account, token: "T1")
    await app.start()
    let library = try #require(app.library)
    library.health.setForeground(true)
    await library.refreshHome()
    await library.health.check()
    #expect(library.health.trouble == ["s1": .loginPage])
    #expect(library.homeModel.blankPage() == .blocked(id: "s1", name: "Bristol", .blocked))
    let line = AccountRow.serversLine(
        servers: library.accounts, down: library.unreachable, signedOut: library.needsSignIn,
        trouble: library.health.trouble)
    #expect(line.text == "Bristol: \(ConnectionState.blocked.title)" && line.status == .blocked)
    // In Try Again's place in the line over a list and on a title's page.
    let help = library.help(with: "Can’t reach Bristol, so some titles may be missing.", signIn: nil)
    #expect(help?.account.serverID == "s1" && help?.action == "Edit Headers…")
    // Another app couldn't open an address that only this Mac can ask.
    let film = BaseItem(id: "film", name: "The Long Voyage", serverID: "s1", type: "Movie")
    let tile = MergedItem(id: "film", copies: [ItemCopy(serverID: "s1", item: film)])
    #expect(ItemMenu.withheld(tile, copies: [], library: library) == [.openWith])
    let pages: [(String, CGSize?, AnyView)] = [
        ("home-blocked", CGSize(width: 1440, height: 900), AnyView(RootView(app: app).frame(width: 1440, height: 900))),
        ("settings-servers-blocked", CGSize(width: 680, height: 400), AnyView(ServersPane(app: app).frame(width: 680))),
        (
            "settings-server-headers", nil,
            AnyView(ServerDetailsSheet(app: app, account: account).background(Color(nsColor: .windowBackgroundColor)))
        ),
    ]
    for (name, size, page) in pages {
        #expect(
            hasContent(
                try await renderWindow(
                    page.preferredColorScheme(.dark).transaction { $0.animation = nil }, size: size, name: name,
                    appearance: .darkAqua)))
    }
}

/// Neither player can ask such a server itself: the film and the picked subtitle beside it come through the relay, whichever
/// of them it is.
@MainActor @Test(arguments: [EngineSetting.avPlayer, .mpv])
func theMacsPlayersAskTheRelay(engine: EngineSetting) async throws {
    let url = URL(string: "https://relayed-\(engine.rawValue.lowercased()).example.org")!
    ServerAccess.setHeaders([header], at: url)
    defer { ServerAccess.setHeaders([], at: url) }
    let info = Data(
        #"""
        {"MediaSources":[{"Id":"m1","Container":"mp4","SupportsDirectPlay":true,"MediaStreams":[
        {"Type":"Video","Index":0,"Codec":"h264"},{"Type":"Audio","Index":1,"Codec":"aac"},
        {"Type":"Subtitle","Index":2,"Codec":"subrip","IsExternal":true,
        "DeliveryUrl":"/Videos/i1/m1/Subtitles/2/0/Stream.srt"}]}],"PlaySessionId":"ps"}
        """#.utf8)
    let client = JellyfinClient(
        baseURL: url, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T", userID: "u1",
        transport: FakeTransport { $0.url?.path.hasSuffix("/PlaybackInfo") == true ? (200, info) : (204, Data()) })
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "relayed-\(UUID())")))
    prefs.engineSetting = engine
    prefs.subtitlesOn = true
    var fetched: [URL] = []
    let tracks = [
        MediaStream(type: "Video", index: 0, codec: "h264"),
        MediaStream(type: "Audio", index: 1, codec: "aac", language: "eng"),
        MediaStream(type: "Subtitle", index: 2, codec: "subrip", language: "eng"),
    ]
    let model = PlayerModel(
        copy: PlayableCopy(
            serverID: "s1", serverName: "Bristol", itemID: "i1",
            source: MediaSource(id: "m1", container: "mp4", mediaStreams: tracks)),
        client: client, start: .resume(nil), prefs: prefs,
        makePlayer: {
            fetched.append($0)
            return AVPlayer()
        },
        mpv: {
            fetched += [$0.url] + $0.sidecars.values
            return FakeEngine()
        })
    await model.start()
    #expect(fetched.count == (engine == .mpv ? 2 : 1) && fetched.allSatisfy(ServerRelay.made))
    // A TV would ask for the picture itself, at an address only this Mac has.
    #expect(!model.airPlaysVideo)
    await model.stop()
}
