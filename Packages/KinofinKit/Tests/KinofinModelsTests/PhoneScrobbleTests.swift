import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

@MainActor @Suite struct PhoneScrobbleTests {
    private func model(transport: FakeTransport, folder: URL, defaults: UserDefaults = testDefaults(suiteName: "scrobble-\(UUID())")!,
        servers: [SignedInServer] = []) -> TraktModel {
        let token = TraktToken(accessToken: "a", refreshToken: "r", expiresAt: .distantFuture, username: "phone-test")
        let secret = String(data: try! JSONEncoder().encode(token), encoding: .utf8)!
        return TraktModel(app: TraktApp(clientID: "app", redirectURI: "kinofin://trakt"), secret: { secret }, setSecret: { _ in },
            transport: transport, servers: { servers }, defaults: defaults, queueFolder: folder)
    }
    private var movie: BaseItem {
        var item = BaseItem(id: "movie", name: "Movie", serverID: "s", type: "Movie")
        item.providerIDs = ["Tmdb": "42"]
        return item
    }
    @Test func playerScrobblesArriveInOrder() async {
        let transport = FakeTransport { _ in (201, Data()) }
        let defaults = testDefaults(suiteName: "scrobble-\(UUID())")!
        let prefs = Preferences(defaults: defaults)
        prefs.recordTraktPluginCheck(serverID: "linked", userID: "alex", linked: true, checkedAt: Date())
        prefs.recordTraktPluginCheck(serverID: "linked", userID: "alex", linked: nil, checkedAt: Date())
        let trakt = model(transport: transport, folder: FileManager.default.temporaryDirectory.appending(path: "scrobble-\(UUID())"), defaults: defaults)
        await trakt.load()
        let linkedPlay = trakt.scrobbler(for: movie, serverID: "linked", userID: "alex", offline: true)
        linkedPlay(.stop, 30)
        let scrobble = trakt.scrobbler(for: movie, serverID: "s", userID: "alex")
        scrobble(.start, 10)
        prefs.recordTraktPluginCheck(serverID: "s", userID: "alex", linked: true, checkedAt: Date())
        scrobble(.pause, 20)
        trakt.scrobbler(for: movie, serverID: "s", userID: "alex")(.start, 0)
        scrobble(.stop, 50)
        await waitUntil { transport.requests.count == 3 }
        #expect(transport.requests.compactMap { $0.url?.path } == ["/scrobble/start", "/scrobble/pause", "/scrobble/stop"])
    }

    @Test func pluginChecksPersistPerServerAndUserAndKeepTheLastKnownOfflineAnswer() async {
        let defaults = testDefaults(suiteName: "scrobble-\(UUID())")!
        let checks = TraktPluginChecks(prefs: Preferences(defaults: defaults))
        let now = Date()
        let admin = FakeTransport { request in
            let json = request.url?.path == "/Plugins"
                ? #"[{"Name":"Trakt","Status":"Active","Id":"plugin"}]"#
                : #"{"TraktUsers":[{"LinkedMbUserId":"aabb"}]}"#
            return (200, Data(json.utf8))
        }
        let denied = FakeTransport { _ in (403, Data()) }
        func client(_ transport: FakeTransport, user: String) -> JellyfinClient {
            JellyfinClient(baseURL: URL(string: "https://jellyfin.example.com")!,
                identity: ClientIdentity(deviceID: "D", deviceName: "iPhone"), token: "T", userID: user, transport: transport)
        }
        let first = client(admin, user: "AA-BB")
        let other = client(admin, user: "ccddee")
        let folder = FileManager.default.temporaryDirectory.appending(path: "scrobble-\(UUID())")
        let transport = FakeTransport { _ in (200, Data("[]".utf8)) }
        let servers = [SignedInServer(id: "first", name: "Home", client: first),
            SignedInServer(id: "second", name: "Home", client: other)]
        let trakt = model(transport: transport, folder: folder, defaults: defaults, servers: servers)
        trakt.now = { now }
        await trakt.start()
        #expect(!checks.scrobbles(serverID: "first", userID: "aabb"))
        #expect(checks.scrobbles(serverID: "first", userID: "ccddee"))
        #expect(checks.scrobbles(serverID: "second", userID: "ccddee"))

        let nextLaunch = model(transport: transport, folder: folder, defaults: defaults, servers: servers)
        nextLaunch.now = { now.addingTimeInterval(60) }
        await nextLaunch.start()
        #expect(admin.requests.count == 4)
        await nextLaunch.refreshPluginChecks()
        #expect(admin.requests.count == 8)

        let deniedClient = client(denied, user: "aabb")
        await checks.refresh(servers: ["first": deniedClient], now: now.addingTimeInterval(60), force: true)
        #expect(checks.scrobbles(serverID: "first", userID: "aabb"))
        #expect(!checks.scrobbles(serverID: "first", userID: "aabb", offline: true))
        #expect(checks.scrobbles(serverID: "second", userID: "ccddee", offline: true))

        await checks.refresh(servers: ["first": deniedClient], now: now.addingTimeInterval(120), force: false)
        #expect(denied.requests.count == 1)
        await checks.refresh(servers: ["first": deniedClient], now: now.addingTimeInterval(86_460), force: false)
        #expect(denied.requests.count == 2)
    }

    /// At launch a server has yet to say who it is: asking it then kept "no answer" for a day, and with the plugin there
    /// every play went to Trakt twice.
    @Test func thePluginIsntAskedAboutOnAServerWithoutItsSignIn() async {
        let defaults = testDefaults(suiteName: "scrobble-\(UUID())")!
        let home = SignedInServer(id: "s", name: "Home", client: JellyfinClient(baseURL: URL(string: "http://nas.local:8096")!,
            identity: ClientIdentity(deviceID: "D", deviceName: "iPhone"), userID: "alex",
            transport: FakeTransport { _ in throw JellyfinError.unreachable }))
        let trakt = model(transport: FakeTransport { _ in (200, Data("[]".utf8)) },
            folder: FileManager.default.temporaryDirectory.appending(path: "scrobble-\(UUID())"), defaults: defaults, servers: [home])
        await trakt.start()
        #expect(trakt.signedIn && Preferences(defaults: defaults).traktPluginCheck(serverID: "s", userID: "alex") == nil)
    }

    @Test func aWatchedStopWaitsOnDiskAndFlushesWhenTraktReturns() async throws {
        let answers = FirstStopFails()
        let transport = FakeTransport(answers.handle)
        let folder = FileManager.default.temporaryDirectory.appending(path: "scrobble-\(UUID())")
        let trakt = model(transport: transport, folder: folder)
        await trakt.load()
        trakt.scrobbler(for: movie, serverID: "s", userID: nil, offline: true)(.stop, 95)
        let account = Data("phone-test".utf8).base64EncodedString()
        let file = folder.appending(path: "trakt-stops-\(account).json")
        await waitUntil { FileManager.default.fileExists(atPath: file.path) }
        let pending = try JSONDecoder().decode([TraktScrobble].self, from: Data(contentsOf: file))
        #expect(pending.count == 1 && pending[0].progress == 95)
        await trakt.refresh()
        #expect(try JSONDecoder().decode([TraktScrobble].self, from: Data(contentsOf: file)).isEmpty)
        #expect(transport.requests.filter { $0.url?.path == "/scrobble/stop" }.count == 2)
    }
}

private final class FirstStopFails: @unchecked Sendable {
    private let lock = NSLock()
    private var stops = 0
    func handle(_ request: URLRequest) -> (Int, Data) {
        lock.withLock {
            if request.url?.path == "/scrobble/stop" { stops += 1; return (stops == 1 ? 503 : 201, Data()) }
            return (200, Data("[]".utf8))
        }
    }
}
