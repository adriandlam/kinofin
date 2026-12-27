import Foundation
@testable import KinofinKit
@testable import KinofinModels
import KinofinTestSupport
import Testing

// Both download engines as they are today, on the same servers: the Mac's (`Downloader`, KinofinKit) and the iPhone's
// (`TouchDownloads`, KinofinModels). Three parts:
// - the contract: what the two already agree on, each test run against both;
// - the differences: one test for each known one, asserting each engine's behaviour as it is and naming the
//   difference. Neither is the right one here: a later step that merges one changes that one assertion on purpose;
// - what the iPhone's engine makes of the folders in `Fixtures/downloads` (the Mac's half is in
//   KinofinKitTests/DownloadDiskCompatTests.swift), and the keys it keeps a show's choices under.

enum DownloadEngine: String, CaseIterable, Sendable { case mac, phone }

private let modified = "Wed, 02 Dec 2026 10:00:00 GMT"

private func pattern(_ count: Int) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 1) }) }

@MainActor private func eventually(
    // A limit only a failure reaches: with other builds running, ten seconds weren't enough for a transfer tried twice.
    _ what: String = "", within limit: Duration = .seconds(60), _ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation
) async {
    let end = ContinuousClock.now + limit
    while !condition() {
        guard ContinuousClock.now < end else {
            Issue.record("Timed out waiting \(what)", sourceLocation: sourceLocation)
            return
        }
        try? await Task.sleep(for: .milliseconds(5))
    }
}

/// One engine, signed in as "u" to each of `servers`, over a Downloads folder of its own.
@MainActor private final class Rig {
    let engine: DownloadEngine
    let store: DownloadStore
    private var mac: Downloader?
    private var phone: TouchDownloads?
    private let signedIn: [SignedInServer]

    init(
        _ engine: DownloadEngine, servers: [String: StubServer], root: URL = temporaryDirectory(),
        free: @escaping @Sendable () -> Int64 = { 1_000_000_000_000 }, retry: [Duration] = [.seconds(3_600)],
        there: Locked<Bool> = Locked(true)
    ) {
        self.engine = engine
        store = DownloadStore(root: root, freeSpace: free)
        signedIn = servers.sorted { $0.key < $1.key }.map { id, server in
            // It says who it is, which the iPhone's engine asks before a part goes on, and who is signed in, which a
            // refusal makes both ask. It knows nothing else.
            let itself = Data(#"{"Id":"\#(id)","ServerName":"\#(id)","Version":"12.4.0"}"#.utf8)
            return SignedInServer(
                id: id, name: id,
                client: JellyfinClient(
                    baseURL: server.baseURL, identity: ClientIdentity(deviceID: "D", deviceName: "Device"), token: "T", userID: "u",
                    transport: FakeTransport {
                        there.value && ["/System/Info/Public", "/Users/Me"].contains($0.url?.path) ? (200, itself) : (404, Data())
                    }))
        }
        switch engine {
        case .mac:
            let clients = Dictionary(uniqueKeysWithValues: signedIn.map { ($0.id, $0.client) })
            mac = Downloader(
                store: store, configuration: StubServer.configuration, freeSpace: free, retryDelays: retry, client: { clients[$0] })
        case .phone:
            let model = TouchDownloads(
                store: store, defaults: testDefaults(suiteName: "download-contract-\(UUID().uuidString)")!,
                configuration: StubServer.configuration, retryAfter: retry[0])
            model.servers = signedIn
            phone = model
        }
    }

    var downloads: [Download] { mac?.downloads ?? phone?.downloads ?? [] }
    func download(_ item: String, server: String = "s1") -> Download? { downloads.first { $0.id == "\(server)/\(item)" } }
    func state(_ item: String, server: String = "s1") -> DownloadState? { download(item, server: server)?.state }

    /// A file of `total` bytes, asked for as each platform's own code asks.
    func add(_ item: String, server: String = "s1", total: Int64) {
        switch engine {
        case .mac:
            mac?.add([DownloadManifest(itemID: item, serverID: server, sourceID: item, container: "mkv", total: total)])
        case .phone:
            var title = BaseItem(id: item, name: item, serverID: server, type: "Movie")
            title.mediaSources = [MediaSource(id: item, container: "mkv", supportsDirectPlay: true, size: total)]
            phone?.add(items: [title], serverID: server, copy: .original)
        }
    }

    func pause(_ item: String) { mac?.pause("s1/\(item)"); phone?.pause("s1/\(item)") }
    func resume(_ item: String) { mac?.resume("s1/\(item)"); phone?.resume("s1/\(item)") }

    /// The accounts were read again: what each app does once someone has signed in to a server again.
    func accountsReloaded() async {
        mac?.retryWaiting()
        await phone?.update(servers: signedIn)
    }

    /// Stops what still runs and takes the folder away.
    func end() {
        for download in downloads { mac?.remove(download.id); phone?.remove(download.id) }
        try? FileManager.default.removeItem(at: store.root)
    }
}

// MARK: The contract: what both engines do

@MainActor @Suite struct DownloadEngineContractTests {
    /// 400, 401, 403 and 404 each stop the download with their own reason, and the next one from that server starts.
    @Test(arguments: DownloadEngine.allCases) func theServersAnswerDecidesTheState(engine: DownloadEngine) async {
        let server = StubServer { request in
            let path = request.url?.path ?? ""
            let status = [400, 401, 403, 404].first { path.contains("answer\($0)") } ?? 500
            return .init(status: status, headers: ["Content-Length": "4"], body: Data("nope".utf8))
        }
        let rig = Rig(engine, servers: ["s1": server])
        defer { rig.end() }
        for status in [400, 401, 403, 404] { rig.add("answer\(status)", total: 10) }
        await eventually { rig.downloads.count == 4 && rig.downloads.allSatisfy(\.state.isStopped) }
        #expect(rig.downloads.map(\.state) == [.stopped(.cantDownload), .stopped(.signIn), .stopped(.forbidden), .stopped(.gone)])
        // What a 404 stopped keeps its folder: a server whose disk was offline for a moment costs nothing fetched.
        #expect(rig.store.scan().map(\.manifest.itemID).sorted() == ["answer400", "answer401", "answer403", "answer404"])
    }

    /// A proxy says 404 for every title while its server is off, and Jellyfin 403 outside an account's hours. The queue
    /// waits for the server and then goes on, where each title had ended as gone or not allowed.
    @Test(arguments: DownloadEngine.allCases, [403, 404])
    func aRefusalThatPassesIsWaitedFor(engine: DownloadEngine, status: Int) async throws {
        let file = pattern(1_000), there = Locked(false)
        let whole = StubServer.file(file, lastModified: modified)
        let server = StubServer { request in there.value ? whole(request) : .init(status: status) }
        let rig = Rig(engine, servers: ["s1": server], there: there)
        defer { rig.end() }
        for title in ["dune", "heat"] { rig.add(title, total: Int64(file.count)) }
        // The Mac's goes on to the next title at once: refused with the server still away, that one waits too.
        await eventually { rig.state("dune") == .waiting(.unreachable) && rig.state("heat") != .downloading }
        let ended = rig.downloads.filter(\.state.isStopped)
        #expect(ended.isEmpty)
        there.value = true
        await rig.accountsReloaded()
        await eventually { rig.downloads.count == 2 && rig.downloads.allSatisfy { $0.state == .done } }
        #expect(rig.downloads.map(\.state) == [.done, .done])
    }

    /// Paused, it stays paused and shows no fewer bytes than had arrived; resumed, it ends with the whole file, byte
    /// for byte.
    @Test(arguments: DownloadEngine.allCases) func pausedItWaitsAndResumedItFinishes(engine: DownloadEngine) async throws {
        let file = pattern(1_000_000)
        let hold = Locked(true)
        let server = StubServer(handler: StubServer.file(file, lastModified: modified, chunk: 16 * 1024, hold: hold))
        let rig = Rig(engine, servers: ["s1": server])
        defer { rig.end() }
        rig.add("dune", total: Int64(file.count))
        await eventually { server.requests.count == 1 && rig.state("dune")?.isActive == true }
        let before = rig.download("dune")?.bytes ?? 0
        rig.pause("dune")
        await eventually { rig.state("dune") == .paused }
        #expect((rig.download("dune")?.bytes ?? 0) >= before)
        #expect(rig.store.scan().first?.manifest.paused == true)
        hold.value = false
        rig.resume("dune")
        await eventually { rig.state("dune") == .done }
        let done = try #require(rig.download("dune"))
        #expect(done.bytes == Int64(file.count))
        #expect(try Data(contentsOf: rig.store.fileURL(done.manifest)) == file)
        #expect(rig.store.scan().first?.done == true)
    }

    /// One download at a time from each server; two servers run side by side.
    @Test(arguments: DownloadEngine.allCases) func oneAtATimeFromEachServer(engine: DownloadEngine) async {
        let file = pattern(400_000)
        let hold = Locked(true)
        let slow = StubServer.file(file, lastModified: modified, chunk: 16 * 1024, hold: hold)
        let s1 = StubServer("s1", handler: slow), s2 = StubServer("s2", handler: slow)
        let rig = Rig(engine, servers: ["s1": s1, "s2": s2])
        defer { rig.end() }
        rig.add("a", total: Int64(file.count))
        rig.add("b", total: Int64(file.count))
        rig.add("c", server: "s2", total: Int64(file.count))
        await eventually { s1.requests.count == 1 && s2.requests.count == 1 }
        #expect(rig.downloads.map(\.state.isActive) == [true, false, true] && rig.state("b") == .queued)
        hold.value = false
        await eventually { rig.downloads.allSatisfy { $0.state == .done } }
        #expect(s1.requests.count == 2 && s2.requests.count == 1)
    }

    /// An ID from a server that could leave the Downloads folder is never joined to a path: nothing is listed and
    /// nothing is written.
    @Test(arguments: DownloadEngine.allCases) func unsafeIDsNeverBecomeAFolder(engine: DownloadEngine) async {
        let server = StubServer { _ in .init(body: Data(count: 10)) }
        let rig = Rig(engine, servers: ["s1": server])
        defer { rig.end() }
        // A name nothing else in the temporary folder has, so a folder there can only be this test's.
        let name = "escaped-\(UUID().uuidString)"
        rig.add("../\(name)", total: 10)
        rig.add("..", total: 10)
        #expect(rig.downloads.isEmpty && rig.store.scan().isEmpty)
        let outside = FileManager.default.fileExists(atPath: rig.store.root.deletingLastPathComponent().appending(path: name).path)
        #expect(!outside)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(server.requests.isEmpty)
    }

    /// A redirect to another host isn't followed: the token never leaves its server.
    @Test(arguments: DownloadEngine.allCases) func aRedirectToAnotherHostIsRefused(engine: DownloadEngine) async {
        let elsewhere = StubServer("elsewhere") { _ in .init(body: Data(count: 10)) }
        let server = StubServer { _ in .init(status: 302, headers: ["Location": "https://\(elsewhere.host)/file"]) }
        let rig = Rig(engine, servers: ["s1": server])
        defer { rig.end() }
        rig.add("dune", total: 10)
        await eventually { rig.state("dune") == .stopped(.cantDownload) }
        #expect(elsewhere.requests.isEmpty)
    }

    /// "Sign In to <server> Again", then signed in and the accounts read again: it goes on by itself.
    @Test(arguments: DownloadEngine.allCases) func signedInAgainItGoesOn(engine: DownloadEngine) async {
        let file = pattern(100_000)
        let server = StubServer { _ in .init(status: 401, headers: ["Content-Length": "4"], body: Data("nope".utf8)) }
        let rig = Rig(engine, servers: ["s1": server])
        defer { rig.end() }
        rig.add("dune", total: Int64(file.count))
        await eventually { rig.state("dune") == .stopped(.signIn) }
        server.answer(StubServer.file(file, lastModified: modified))
        await rig.accountsReloaded()
        await eventually { rig.state("dune") == .done }
    }
}

// MARK: The differences: each engine as it is today

@MainActor @Suite struct DownloadEngineDifferenceTests {
    /// DIFFERS: no account for the download's server. The Mac's engine waits as if the server couldn't be reached
    /// (`waiting(.unreachable)`, tried again on a timer). The iPhone's stops and says to sign in (`stopped(.signIn)`).
    @Test(arguments: [(DownloadEngine.mac, DownloadState.waiting(.unreachable)), (.phone, .stopped(.signIn))])
    func aDownloadWhoseServerHasNoAccount(engine: DownloadEngine, state: DownloadState) async {
        let server = StubServer { _ in .init(body: Data(count: 10)) }
        let rig = Rig(engine, servers: ["s1": server])
        defer { rig.end() }
        rig.add("dune", server: "s9", total: 10)
        await eventually { rig.state("dune", server: "s9") == state }
        #expect(rig.state("dune", server: "s9") == state && server.requests.isEmpty)
    }

    /// DIFFERS: a file that ends short of the size the server gave. The Mac's engine throws it away and fetches it
    /// once more before giving up (two requests). The iPhone's gives up at once (one request). Both end at
    /// `stopped(.cantDownload)` with no finished file.
    @Test(arguments: [(DownloadEngine.mac, 2), (.phone, 1)])
    func aFileThatEndsShort(engine: DownloadEngine, requests: Int) async throws {
        let server = StubServer { _ in .init(headers: ["Content-Length": "100"], body: Data(count: 50)) }
        let rig = Rig(engine, servers: ["s1": server])
        defer { rig.end() }
        rig.add("dune", total: 100)
        await eventually { rig.state("dune") == .stopped(.cantDownload) }
        #expect(server.requests.count == requests)
        let manifest = try #require(rig.download("dune")?.manifest)
        #expect(!FileManager.default.fileExists(atPath: try rig.store.fileURL(manifest).path))
    }

    /// DIFFERS: how soon a dropped connection is tried again. The Mac's engine backs off, each failure in a row waiting
    /// longer than the last (1, 5, then 30 minutes as shipped). The iPhone's has one wait (30 seconds as shipped) however
    /// many times it has failed. Here both get short waits: the Mac's second is long enough to see, the iPhone's is the
    /// same every time.
    @Test(arguments: DownloadEngine.allCases) func howSoonADroppedConnectionIsTriedAgain(engine: DownloadEngine) async {
        let file = pattern(10_000)
        let asked = Locked<[ContinuousClock.Instant]>([])
        let serve = StubServer.file(file, lastModified: modified)
        let server = StubServer { request in
            asked.value.append(.now)
            return asked.value.count <= 2 ? .init(error: URLError(.networkConnectionLost)) : serve(request)
        }
        // The iPhone's engine takes one wait. It is long here so the test needs no upper bound on real time, which a
        // busy machine would break.
        let rig = Rig(
            engine, servers: ["s1": server],
            retry: engine == .mac ? [.milliseconds(100), .milliseconds(1_500)] : [.milliseconds(1_500)])
        defer { rig.end() }
        rig.add("dune", total: Int64(file.count))
        await eventually { rig.state("dune") == .done }
        let times = asked.value
        #expect(times.count == 3)
        guard times.count == 3 else { return }
        switch engine {
        // The second failure waited the second, longer delay.
        case .mac: #expect(times[2] - times[1] >= .milliseconds(1_400))
        // Its one delay, both times.
        case .phone: #expect(times[1] - times[0] >= .milliseconds(1_400) && times[2] - times[1] >= .milliseconds(1_400))
        }
    }

    /// DIFFERS: whose remaining bytes are spoken for on the disk. The Mac's engine counts every download on its way,
    /// a paused one included, so a second file that only fits without it waits for space. The iPhone's counts only
    /// the transfers running now, so the same file starts.
    @Test(arguments: DownloadEngine.allCases) func whatAPausedDownloadReservesOnTheDisk(engine: DownloadEngine) async {
        let file = pattern(1_000_000)
        let hold = Locked(true)
        let s1 = StubServer("s1", handler: StubServer.file(file, lastModified: modified, chunk: 16 * 1024, hold: hold))
        let s2 = StubServer("s2", handler: StubServer.file(file, lastModified: modified))
        // Room for one of the two beyond the 20 GB kept free, not for both.
        let rig = Rig(engine, servers: ["s1": s1, "s2": s2], free: { 20_000_000_000 + 1_200_000 })
        defer { rig.end() }
        rig.add("held", total: Int64(file.count))
        await eventually { s1.requests.count == 1 && rig.state("held")?.isActive == true }
        rig.pause("held")
        await eventually { rig.state("held") == .paused }
        rig.add("next", server: "s2", total: Int64(file.count))
        switch engine {
        case .mac:
            await eventually { rig.state("next", server: "s2")?.isOutOfSpace == true }
            try? await Task.sleep(for: .milliseconds(50))
            #expect(rig.state("next", server: "s2")?.isOutOfSpace == true && s2.requests.isEmpty)
        case .phone:
            await eventually { rig.state("next", server: "s2") == .done }
            #expect(s2.requests.count == 1)
        }
    }

    /// DIFFERS: the speed behind "Ready in". The same transfer, fast for twenty seconds then slow for twenty: the Mac's
    /// figure is the average since the bytes began; the iPhone's is the last fifteen seconds. Both say nothing for the
    /// first ten.
    @Test func theSpeedBehindTheTimeLeft() {
        let fast: Int64 = 10_000_000, slow: Int64 = 1_000_000
        func bytes(at second: Int) -> Int64 { second <= 20 ? Int64(second) * fast : 20 * fast + Int64(second - 20) * slow }

        let began = ContinuousClock.now
        #expect(Downloader.rate(from: (began, 0), bytes: bytes(at: 9), now: began + .seconds(9)) == nil)
        #expect(Downloader.rate(from: (began, 0), bytes: bytes(at: 40), now: began + .seconds(40)) == 5_500_000)

        let start = Date(timeIntervalSinceReferenceDate: 0)
        var speed = DownloadSpeed(at: start, bytes: 0)
        for second in 1...9 { speed.add(bytes(at: second), at: start.addingTimeInterval(Double(second))) }
        #expect(speed.rate == nil)
        for second in 10...40 { speed.add(bytes(at: second), at: start.addingTimeInterval(Double(second))) }
        #expect(speed.rate == 1_000_000)
    }
}

// MARK: What the iPhone's engine makes of the folders on disk

@MainActor @Suite struct PhoneDownloadDiskCompatTests {
    private func engine(_ root: URL) -> TouchDownloads {
        TouchDownloads(
            store: DownloadStore(root: root, freeSpace: { 1_000_000_000_000 }),
            defaults: testDefaults(suiteName: "download-disk-\(UUID().uuidString)")!, configuration: .ephemeral)
    }

    private func server(_ id: String = "s1", user: String) -> SignedInServer {
        SignedInServer(
            id: id, name: "Home",
            client: JellyfinClient(
                baseURL: URL(string: "https://home.invalid")!, identity: ClientIdentity(deviceID: "d", deviceName: "Phone"),
                token: "secret", userID: user, transport: FakeTransport { _ in (404, Data()) }))
    }

    /// Its own paused partial: the bytes shown are the manifest's count (the part itself is empty), it stays paused,
    /// and it belongs to the person who started it: someone else signed in to that server doesn't see it.
    @Test func itsOwnPartialShowsTheBytesTheManifestCounts() throws {
        let root = try Fixture.downloads("phone-partial")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = engine(root)
        #expect(model.downloads.map(\.id) == ["s1/s4e7"])
        #expect(model.downloads[0].bytes == 2_048 && model.downloads[0].state == .paused && model.downloads[0].manifest.total == 4_096)
        model.servers = [server(user: "u1")]
        #expect(model.visible.map(\.id) == ["s1/s4e7"] && model.used == 2_048)
        model.servers = [server(user: "someone-else")]
        #expect(model.visible.isEmpty)
        // Its resume data is still where the next resume looks for it.
        #expect(FileManager.default.fileExists(atPath: try model.store.folder(model.downloads[0].manifest).appending(path: "resume.data").path))
    }

    @Test func itsOwnFinishedFileIsDoneForItsOwner() throws {
        let root = try Fixture.downloads("phone-finished")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = engine(root)
        #expect(model.downloads.map(\.state) == [.done] && model.downloads[0].bytes == 4_096)
        model.servers = [server(user: "u1")]
        #expect(model.finished.map(\.id) == ["s1/s4e7"])
        #expect(model.finished(ownedBy: ["s1": "u1"]).count == 1 && model.finished(ownedBy: ["s1": "someone-else"]).isEmpty)
    }

    /// The Mac writes no owner. Today the iPhone's engine reads such a download (its bytes are the part's own) and
    /// lists it only while nobody is signed in to its server: signed in, a download with no owner is hidden. Pointing
    /// the Mac at this engine unchanged would hide every download already on a Mac.
    @Test(arguments: [("mac-partial", Int64(1_024), false), ("mac-finished", 4_096, true)])
    func aMacDownloadIsReadAndHiddenOnceSignedIn(fixture: String, bytes: Int64, done: Bool) throws {
        let root = try Fixture.downloads(fixture)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = engine(root)
        #expect(model.downloads.map(\.id) == ["s1/dune"] && model.downloads[0].bytes == bytes)
        #expect((model.downloads[0].state == .done) == done && model.downloads[0].manifest.ownerUserID == nil)
        #expect(model.visible.map(\.id) == ["s1/dune"])
        model.servers = [server(user: "u1")]
        #expect(model.visible.isEmpty && model.finished.isEmpty)
    }

    /// The keys a show's choices are kept under in UserDefaults, as the iPhone writes them: the person first, then
    /// the server and the show ("user/server/show"), an episode after that. DIFFERS from the Mac, which writes
    /// "server/show" with no person (`keepChoicesAreKeyedByServerAndShow` in KinofinUITests/RuleTests.swift).
    @Test func keepChoicesAreKeyedByPersonServerAndShow() async throws {
        let root = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = try #require(testDefaults(suiteName: "download-keys-\(UUID().uuidString)"))
        let prefs = Preferences(defaults: defaults)
        let model = TouchDownloads(
            store: DownloadStore(root: root, freeSpace: { 1_000_000_000_000 }), defaults: defaults, configuration: .ephemeral)
        model.servers = [server(user: "u1")]
        let show = BaseItem(id: "show", name: "Harbour Lights", serverID: "s1", type: "Series")
        await model.setKeep(5, show: show, serverID: "s1")
        #expect(prefs.keepShowCounts == ["u1/s1/show": 5])
        #expect(model.store.rules().map(\.ownerUserID) == ["u1"] && model.store.rules().map(\.id) == ["s1/show"])

        // A kept episode the person removes is declined under the show's key.
        func episode(_ id: String) -> BaseItem {
            var episode = BaseItem(id: id, name: id, serverID: "s1", type: "Episode")
            episode.seriesID = "show"
            episode.runTimeTicks = 2_800 * PlaybackClock.tick
            episode.mediaSources = [MediaSource(id: id, container: "mp4", supportsDirectPlay: true, size: 4_096)]
            return episode
        }
        model.add(items: [episode("s4e7")], serverID: "s1", ruleID: "s1/show")
        model.remove("s1/s4e7")
        #expect(prefs.declinedKeepEpisodes == ["u1/s1/show/s4e7"])
    }
}
