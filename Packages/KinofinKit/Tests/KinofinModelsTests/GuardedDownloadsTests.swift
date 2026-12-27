import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit
@testable import KinofinModels

private let header = ServerHeader(name: "CF-Access-Client-Id", value: "9f2c-a-long-secret")

/// The iPhone's downloads from a server that needs a header or shows a certificate of its own.
@MainActor @Suite struct GuardedDownloadsTests {
    private nonisolated static let film = SecureStubServer.File(patternOf: 24_000_000)
    /// It takes ten seconds: a pause comes while it is on its way, however busy this Mac is.
    private nonisolated static let slowFilm = SecureStubServer.File(patternOf: film.count, pace: 0.1)

    private nonisolated static let itself = #"{"Id":"s1","ServerName":"Bristol","Version":"12.4.0"}"#

    /// The two questions a download turns on: for the film, and who is there. Where a test says how the login proxy refuses,
    /// only these are: with what is saved beside the film refused too, it would be chance which hears the first no.
    private nonisolated static func isDecisive(_ request: SecureStubServer.Request) -> Bool {
        request.path.hasSuffix("/Download") || request.path == "/System/Info/Public"
    }

    /// A Jellyfin with one film. `slowly`: the first time it is asked for. `refusal`: how its login proxy says no to another
    /// header, where that isn't its page.
    private func jellyfin(
        needs header: ServerHeader? = nil, slowly: Bool = false, refusal: String? = nil
    ) async throws -> SecureStubServer {
        let slow = Locked(slowly)
        return try await .guarded(needs: refusal == nil ? header : nil) { request in
            if let refusal, let header, request.value(header.name) != header.value, Self.isDecisive(request) {
                return .status(refusal)
            }
            guard request.path.hasSuffix("/Download") else { return .status("200 OK", body: Self.itself) }
            defer { slow.value = false }
            return .file(slow.value ? Self.slowFilm : Self.film)
        }
    }
    private let keychain = FakeKeychain()
    private func store() throws -> DownloadStore {
        DownloadStore(root: try scratchFolder(), freeSpace: { 1_000_000_000_000 })
    }
    /// Kinofin as it starts, over the downloads of its last run.
    private func phone(_ store: DownloadStore, _ configuration: URLSessionConfiguration = .ephemeral) -> TouchDownloads
    {
        TouchDownloads(
            store: store, defaults: testDefaults(suiteName: "guarded-downloads-\(UUID())")!,
            configuration: configuration, retryAfter: .milliseconds(20), keychain: keychain)
    }
    private func signedIn(
        _ url: URL, _ transport: any HTTPTransport = URLSessionTransport(timeout: 5)
    ) -> [SignedInServer] {
        [
            SignedInServer(
                id: "s1", name: "Bristol",
                client: JellyfinClient(
                    baseURL: url, identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "T1",
                    userID: "u1", transport: transport))
        ]
    }
    private func add(to phone: TouchDownloads) throws -> DownloadManifest {
        var film = BaseItem(id: "film", name: "The Long Voyage", serverID: "s1", type: "Movie")
        film.mediaSources = [
            MediaSource(id: "film", container: "mkv", supportsDirectPlay: true, size: Int64(Self.film.count))
        ]
        phone.add(items: [film], serverID: "s1", copy: .original)
        return try #require(phone.downloads.first?.manifest)
    }
    /// Paused with some of it here.
    private func pause(_ phone: TouchDownloads) async {
        await waitUntil { (phone.downloads.first?.bytes ?? 0) > 0 }
        await withCheckedContinuation { done in phone.pause(["s1/film"]) { done.resume() } }
    }
    /// iOS has it now, with the headers of this moment. What the last run left is looked through before anything goes.
    private func isHandedOver(_ phone: TouchDownloads) async {
        await waitUntil { phone.downloads.first?.state == .downloading }
    }
    private func asked(_ server: SecureStubServer) -> [SecureStubServer.Request] {
        server.requests.filter { $0.path.hasSuffix("/Download") }
    }
    /// Whether nothing asks for the film, nor who is there, while it could have ten times. Its details are asked for once,
    /// when they like.
    private func isQuiet(_ server: SecureStubServer) async throws -> Bool {
        try await server.isLeftAlone(for: .milliseconds(20)) { Self.isDecisive($0) }
    }
    /// Whether the film goes on from where it was; `run` says of each time it was asked for whether that was for the rest.
    /// With little free space macOS clears a half away now and then, every few minutes, and the film rightly starts over.
    /// That isn't three times in a row.
    private func goesOn(_ run: () async throws -> [Bool]) async throws -> Bool {
        for _ in 0..<3 { if try await run() == [false, true] { return true } }
        return false
    }

    /// Paused, Kinofin quit, opened and resumed: the file is whole, and went on from where it was. In between only the
    /// Keychain has the header.
    @Test func aFilmComesInTwoRuns() async throws {
        #expect(try await goesOn(inTwoRuns))
    }
    private func inTwoRuns() async throws -> [Bool] {
        let server = try await jellyfin(needs: header, slowly: true)
        let store = try store()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let first = phone(store)
        await first.update(servers: signedIn(server.url))
        let manifest = try add(to: first)
        await pause(first)
        #expect(first.guardedSessions != nil && first.downloads.first?.manifest.guarded == true)

        #expect(keychain.items.count == 1 && keychain.items.values.first?.range(of: Data(header.value.utf8)) != nil)
        // Beside the sign-ins: what clears those after the app was deleted clears it too.
        #expect(keychain.items.keys.first?.hasPrefix("\(CredentialStore.defaultService)|") == true)
        let kept = try FileManager.default.subpathsOfDirectory(atPath: store.root.path)
        #expect(kept.contains { $0.hasSuffix("download.json") } && !kept.contains { $0.hasSuffix("resume.data") })
        #expect(
            kept.allSatisfy {
                (try? Data(contentsOf: store.root.appending(path: $0)))?.range(of: Data(header.name.utf8)) == nil
            })

        // The next run has these sessions from the start: what iOS finished meanwhile is told to them.
        let second = phone(store)
        #expect(second.guardedSessions != nil)
        await second.update(servers: signedIn(server.url))
        second.resume("s1/film")
        await waitUntil { second.downloads.first?.state == .done }
        #expect(try Data(contentsOf: store.fileURL(manifest)) == Self.film.read(0..<Self.film.count))
        #expect(server.requests.allSatisfy { $0.value(header.name) == header.value })
        #expect(keychain.items.isEmpty)
        return asked(server).map { $0.value("Range") != nil }
    }

    /// Its server's certificate was trusted since, or needs no trust any more: what is here goes along, in the sessions that
    /// take either. What came over plain http can't go on in those, and starts over.
    @Test(
        arguments: [("https", nil, "ab12"), ("https", "ab12", nil), ("http", nil, "ab12")]
            as [(String, String?, String?)])
    func aPartOutlivesItsServersCertificate(scheme: String, before: String?, after: String?) async throws {
        let film = Self.film.read(0..<1_000_000)
        func run() async throws -> [Bool] {
            let hold = Locked(true)
            let server = StubServer(
                handler: StubServer.file(
                    film, lastModified: "Wed, 02 Dec 2026 10:00:00 GMT", chunk: 16 * 1024, hold: hold))
            let who = FakeTransport { _ in (200, Data(Self.itself.utf8)) }
            let store = try store()
            defer {
                ServerAccess.trust(nil, at: server.baseURL)
                try? FileManager.default.removeItem(at: store.root)
            }
            ServerAccess.trust(before, at: server.baseURL)
            let phone = phone(store, StubServer.configuration)
            phone.servers = signedIn(URL(string: "\(scheme)://\(server.host)")!, who)
            let manifest = try add(to: phone)
            await pause(phone)

            ServerAccess.trust(after, at: server.baseURL)
            phone.servers = signedIn(server.baseURL, who)
            hold.value = false
            phone.resume("s1/film")
            await waitUntil { phone.downloads.first?.state == .done }
            #expect(try Data(contentsOf: store.fileURL(manifest)) == film)
            #expect(phone.downloads.first?.manifest.guarded == true)
            #expect(
                !FileManager.default.fileExists(atPath: try store.folder(manifest).appending(path: "resume.data").path))
            return server.requests.map { $0.value(forHTTPHeaderField: "Range") != nil }
        }
        guard scheme == "https" else { return #expect(try await run() == [false, false]) }
        #expect(try await goesOn(run) && keychain.items.isEmpty)
    }

    /// The headers were edited while it was paused, or taken away: the old ones are in its part, and aren't sent again.
    @Test(arguments: ["new", nil] as [String?]) func aPartMadeWithOtherHeadersStartsOver(today: String?) async throws {
        let server = try await jellyfin(slowly: true)
        let store = try store()
        defer { try? FileManager.default.removeItem(at: store.root) }
        ServerAccess.setHeaders([header], at: server.url)
        let phone = phone(store)
        await phone.update(servers: signedIn(server.url))
        _ = try add(to: phone)
        await pause(phone)
        #expect(keychain.items.count == 1)
        ServerAccess.setHeaders(today.map { [ServerHeader(name: header.name, value: $0)] } ?? [], at: server.url)
        phone.resume("s1/film")
        await waitUntil { phone.downloads.first?.state == .done }
        #expect(asked(server).map { $0.value(header.name) } == [header.value, today])
        #expect(asked(server).allSatisfy { $0.value("Range") == nil })
    }

    /// They were edited after iOS was given the download, which then asks with the old ones, whenever its turn comes. It is
    /// those that the proxy refuses, so it asks once more with today's.
    @Test(arguments: ["302 Found", "401 Unauthorized", "403 Forbidden"])
    func aDownloadInLineTakesTodaysHeaders(refusal: String) async throws {
        let server = try await jellyfin(needs: header, refusal: refusal)
        let store = try store()
        defer { try? FileManager.default.removeItem(at: store.root) }
        ServerAccess.setHeaders([ServerHeader(name: header.name, value: "old")], at: server.url)
        let phone = phone(store)
        phone.servers = signedIn(server.url)
        _ = try add(to: phone)
        await isHandedOver(phone)
        ServerAccess.setHeaders([header], at: server.url)
        await waitUntil { phone.downloads.first?.state == .done }
        #expect(asked(server).map { $0.value(header.name) } == ["old", header.value])
    }

    /// The header was taken away after that, and it is the header that is refused: it asks once more without.
    @Test func aDownloadInLineLeavesOutAHeaderTakenAway() async throws {
        let server = try await SecureStubServer.guarded { request in
            if request.value(header.name) != nil, Self.isDecisive(request) { return .status("403 Forbidden") }
            return request.path.hasSuffix("/Download") ? .file(Self.film) : .status("200 OK", body: Self.itself)
        }
        let store = try store()
        defer { try? FileManager.default.removeItem(at: store.root) }
        ServerAccess.setHeaders([header], at: server.url)
        let phone = phone(store)
        phone.servers = signedIn(server.url)
        _ = try add(to: phone)
        await isHandedOver(phone)
        ServerAccess.setHeaders([], at: server.url)
        await waitUntil { phone.downloads.first?.state == .done }
        #expect(asked(server).map { $0.value(header.name) } == [header.value, nil])
    }

    /// iOS starts Kinofin in the background to say that the proxy refused, before anybody is signed in: whose no it is can't
    /// be asked yet. It waits, as it does in front, and goes on once its server is known and lets it in.
    @Test(arguments: ["302 Found", "401 Unauthorized", "403 Forbidden"])
    func aRefusalBeforeItsServerIsKnownWaits(refusal: String) async throws {
        let server = try await jellyfin(needs: header, refusal: refusal)
        let store = try store()
        defer { try? FileManager.default.removeItem(at: store.root) }
        ServerAccess.setHeaders([ServerHeader(name: header.name, value: "old")], at: server.url)
        let phone = phone(store)
        phone.servers = signedIn(server.url)
        _ = try add(to: phone)
        await isHandedOver(phone)
        phone.servers = []
        await waitUntil { phone.downloads.first?.state == .waiting(.unreachable) }
        ServerAccess.setHeaders([header], at: server.url)
        await phone.update(servers: signedIn(server.url))
        await waitUntil { phone.downloads.first?.state == .done }
        #expect(asked(server).count == 2)
    }

    /// One removed while it is paused leaves nothing in the Keychain.
    @Test func aRemovedDownloadTakesItsPartAlong() async throws {
        let server = try await jellyfin(needs: header, slowly: true)
        let store = try store()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let phone = phone(store)
        await phone.update(servers: signedIn(server.url))
        _ = try add(to: phone)
        await waitUntil { (phone.downloads.first?.bytes ?? 0) > 0 }
        // Before its server is known, as when the app starts and gets back what was swiped away with it.
        phone.servers = []
        await pause(phone)
        #expect(keychain.items.count == 1)
        phone.remove("s1/film")
        #expect(keychain.items.isEmpty)
    }

    @Test func aCertificateAloneIsEnough() async throws {
        let server = try await jellyfin()
        let store = try store()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let phone = phone(store)
        await phone.update(servers: signedIn(server.url))
        let manifest = try add(to: phone)
        await waitUntil { phone.downloads.first?.state == .done }
        #expect(try Data(contentsOf: store.fileURL(manifest)) == Self.film.read(0..<Self.film.count))
        // A redirect to plain http asks nobody, so in these sessions it leads nowhere.
        let ways = try #require(phone.guardedSessions?.any.configuration.connectionProxyDictionary)
        #expect(
            ways[kCFNetworkProxiesHTTPProxy as String] as? String == "127.0.0.1"
                && ways[kCFNetworkProxiesHTTPPort as String] as? Int == 9)
        #expect(phone.transferSession(for: "another").configuration.connectionProxyDictionary?.isEmpty != false)
    }

    /// The proxy no longer takes the header. The download waits, and sends nothing more until the header is put right.
    @Test func aRefusedHeaderWaitsForTheRightOne() async throws {
        let server = try await jellyfin(needs: header)
        let store = try store()
        defer { try? FileManager.default.removeItem(at: store.root) }
        ServerAccess.setHeaders([ServerHeader(name: header.name, value: "old")], at: server.url)
        let phone = phone(store)
        await phone.update(servers: signedIn(server.url))
        _ = try add(to: phone)
        await waitUntil {
            ServerAccess.refusesHeaders(at: server.url) && phone.downloads.first?.state == .waiting(.unreachable)
        }
        #expect(try await isQuiet(server) && phone.downloads.first?.state == .waiting(.unreachable))

        ServerAccess.setHeaders([header], at: server.url)
        await waitUntil { phone.downloads.first?.state == .done }
    }

    /// A login proxy says no in Jellyfin's words. That can be put right, so it is waited for; Jellyfin's own no ends it, and
    /// the same thing isn't asked for again and again.
    @Test(arguments: [
        (302, nil), (401, nil), (403, nil), (407, nil), (401, DownloadFailure.signIn), (403, .forbidden),
    ]) func aRefusalIsTheProxysOrJellyfins(status: Int, jellyfins: DownloadFailure?) async throws {
        let server = try await SecureStubServer.guarded { request in
            let isRefused = jellyfins == nil ? Self.isDecisive(request) : request.path.hasSuffix("/Download")
            return isRefused ? .status("\(status) No") : .status("200 OK", body: Self.itself)
        }
        let store = try store()
        defer { try? FileManager.default.removeItem(at: store.root) }
        ServerAccess.setHeaders([header], at: server.url)
        let phone = phone(store)
        await phone.update(servers: signedIn(server.url))
        _ = try add(to: phone)
        let end = jellyfins.map(DownloadState.stopped) ?? .waiting(.unreachable)
        await waitUntil {
            phone.downloads.first?.state == end && ServerAccess.refusesHeaders(at: server.url) == (jellyfins == nil)
        }
        #expect(try await isQuiet(server) && phone.downloads.first?.state == end && asked(server).count == 1)
    }

    /// Most servers need neither: their downloads never see the second pair of sessions, and their files say nothing new.
    @Test func anOrdinaryServersDownloadsAreAsBefore() async throws {
        let film = Data(repeating: 7, count: 200_000)
        let server = StubServer(handler: StubServer.file(film, lastModified: "Wed, 02 Dec 2026 10:00:00 GMT"))
        let store = try store()
        defer { try? FileManager.default.removeItem(at: store.root) }
        let phone = TouchDownloads(
            store: store, defaults: testDefaults(suiteName: "guarded-downloads-\(UUID())")!,
            configuration: StubServer.configuration)
        phone.servers = signedIn(server.baseURL)
        phone.backgroundEvents(TouchDownloads.sessionID) {}
        let manifest = try add(to: phone)
        await waitUntil { phone.downloads.first?.state == .done }
        #expect(phone.guardedSessions == nil && server.requests.count == 1)
        #expect(
            !String(
                decoding: try Data(contentsOf: store.folder(manifest).appending(path: "download.json")), as: UTF8.self
            )
            .contains("guarded"))
        // iOS starts the app for the second pair, whose last download was removed meanwhile: it is there to answer.
        phone.backgroundEvents(TouchDownloads.guardedSessionID) {}
        #expect(phone.guardedSessions != nil)
    }
}
