import Foundation
import KinofinKit
@testable import KinofinModels
import KinofinTestSupport
import Testing

/// What is left of a download repeats the request it came from, address and sign-in included. A server has several
/// addresses, one can be removed, and another machine can have it on the next network.
@MainActor @Suite struct PartAddressTests {
    private nonisolated static let film = Data((0..<1_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 1) })
    /// The server at a host, where it isn't Bristol ("s"): empty for nobody, "lost" when one question doesn't arrive,
    /// "502" when a proxy answers one in its place.
    private let there: Locked<[String: String]>
    private let api: FakeTransport

    init() {
        let there = Locked<[String: String]>([:])
        self.there = there
        api = FakeTransport { request in
            let host = request.url?.host() ?? "", id = there.value[host] ?? "s"
            if ["lost", "502"].contains(id) { there.value[host] = nil }
            if id.isEmpty || id == "lost" { throw JellyfinError.unreachable }
            if id == "502" { return (502, Data()) }
            return request.url?.path.hasSuffix("/System/Info/Public") == true
                ? (200, Data(#"{"Id":"\#(id)","ServerName":"Home","Version":"12.4.0"}"#.utf8)) : (404, Data())
        }
    }
    /// The hosts asked who they are, in order.
    private var asked: [String] {
        api.requests.filter { $0.url?.path.hasSuffix("/System/Info/Public") == true }.compactMap { $0.url?.host() }
    }
    private func files(hold: Locked<Bool>? = nil) -> @Sendable (URLRequest) -> StubServer.Reply {
        StubServer.file(Self.film, lastModified: "Wed, 02 Dec 2026 10:00:00 GMT", chunk: 16 * 1024, hold: hold)
    }
    /// A file its server makes as it sends it: nothing of it can be asked for again.
    private func conversion(hold: Locked<Bool>? = nil) -> @Sendable (URLRequest) -> StubServer.Reply {
        { _ in .init(body: Self.film, chunk: 16 * 1024, hold: hold) }
    }
    private func plain(_ server: StubServer) -> URL { URL(string: "http://\(server.host)")! }
    /// A server with these addresses, used at the first.
    private func signedIn(
        to id: String = "s", at addresses: URL..., through gate: GatedTransport? = nil
    ) -> SignedInServer {
        let phone = ClientIdentity(deviceID: "d", deviceName: "Phone")
        let client = JellyfinClient(baseURL: addresses[0], identity: phone, token: "t", transport: gate ?? api)
        return SignedInServer(id: id, name: id == "s" ? "Bristol" : "Leeds", client: client, addresses: addresses)
    }
    private func film(_ id: String = "film", on server: String = "s") -> BaseItem {
        var item = BaseItem(id: id, name: "Concert", serverID: server, type: .movie)
        item.runTimeTicks = 2_800 * PlaybackClock.tick
        item.mediaSources = [MediaSource(id: id, container: "mp4", supportsDirectPlay: true, size: 2_100_000_000)]
        return item
    }
    private func phone(_ store: DownloadStore) -> TouchDownloads {
        TouchDownloads(store: store, defaults: testDefaults(suiteName: "kinofin-tests-address-\(UUID())")!,
            configuration: StubServer.configuration, retryAfter: .seconds(3_600))
    }
    /// A film coming in from each of `servers`, whose body stops after its first piece.
    private func begun(
        at servers: SignedInServer..., copy: DownloadRules.Copy = .original, wifiOnly: Bool = true
    ) async -> TouchDownloads {
        let model = phone(DownloadStore(root: temporaryDirectory(), freeSpace: { 112_000_000_000 }))
        model.wifiOnly = wifiOnly
        model.servers = servers
        for server in servers { model.add(items: [film(on: server.id)], serverID: server.id, copy: copy) }
        await waitUntil { model.downloads.allSatisfy { $0.bytes > 0 } }
        return model
    }
    /// Paused with part of it here, and the app opened again. `noted`: with the address it came from, which older
    /// builds didn't save.
    private func paused(_ model: TouchDownloads, noted: Bool = true) async throws -> TouchDownloads {
        await withCheckedContinuation { done in model.pause(model.downloads.map(\.id)) { done.resume() } }
        if !noted {
            var manifest = model.downloads[0].manifest
            manifest.requestURL = nil
            try model.store.save(manifest)
        }
        #expect((model.store.scan().first?.manifest.requestURL != nil) == noted)
        return phone(model.store)
    }
    private func hasPart(_ model: TouchDownloads) throws -> Bool {
        let part = try model.store.folder(model.downloads[0].manifest).appending(path: DownloadStore.resumeFile)
        return FileManager.default.fileExists(atPath: part.path)
    }
    /// What the system has of the file: its part names it.
    private func partialFile(_ model: TouchDownloads) throws -> URL {
        let part = try model.store.folder(model.downloads[0].manifest).appending(path: DownloadStore.resumeFile)
        let text = String(decoding: try Data(contentsOf: part), as: UTF8.self)
        let name = try #require(text.firstMatch(of: /CFNetworkDownload_\w+\.tmp/)?.output)
        let file = FileManager.default.temporaryDirectory.appending(path: String(name))
        try #require(FileManager.default.fileExists(atPath: file.path))
        return file
    }
    private func isGone(_ file: URL) async {
        await waitUntil { !FileManager.default.fileExists(atPath: file.path) }
    }
    private func finished(_ model: TouchDownloads) async throws {
        await waitUntil { model.downloads[0].state == .done }
        #expect(try Data(contentsOf: model.store.fileURL(model.downloads[0].manifest)) == Self.film)
    }
    /// The requests for a film there: whether each asked only for the rest.
    private func ranges(_ server: StubServer) -> [Bool] {
        server.requests.map { $0.value(forHTTPHeaderField: "Range") != nil }
    }
    private var afterAStandstill: Date { .now.addingTimeInterval(DownloadSpeed.window + 1) }

    /// From where it was at the same address, however that is written; from the start, and without a word to the old
    /// one, at any other once the old one was taken away.
    @Test(arguments: [
        ("", true), (":443", true), (":8920", false), ("/jellyfin", false), ("another", false),
    ], [true, false])
    func aPartGoesOnOnlyWhereItCameFrom(now: (String, Bool), noted: Bool) async throws {
        let hold = Locked(true), isAnother = now.0 == "another"
        let old = StubServer("home", handler: files(hold: hold)), other = StubServer("away", handler: files())
        let model = try await paused(begun(at: signedIn(at: old.baseURL)), noted: noted)
        hold.value = false
        let address = isAnother ? other.baseURL : URL(string: old.baseURL.absoluteString + now.0)!
        await model.update(servers: [signedIn(at: address)])
        model.resume(model.downloads[0].id)
        try await finished(model)
        #expect(ranges(old) == (isAnother ? [false] : [false, now.1]))
        #expect(ranges(other) == (isAnother ? [false] : []))
        #expect(asked.contains(old.host) == !isAnother)
    }

    /// Two good addresses, and the other one answered first this time. The one it came from is still the person's, and
    /// one question that got lost on the way there, or came while a proxy restarted it, doesn't change that.
    @Test(arguments: [(true, nil), (true, "lost"), (true, "502"), (false, nil)])
    func itGoesOnWhereItCameFromWithAnotherAddressInUse(noted: Bool, said: String?) async throws {
        let hold = Locked(true)
        let first = StubServer("first", handler: files(hold: hold)), second = StubServer("second", handler: files())
        let model = try await paused(begun(at: signedIn(at: first.baseURL)), noted: noted)
        hold.value = false
        there.value[first.host] = said
        await model.update(servers: [signedIn(at: second.baseURL, first.baseURL)])
        model.resume(model.downloads[0].id)
        try await finished(model)
        #expect(ranges(first) == [false, true])
        #expect(ranges(second) == [])
    }

    /// The first address was in use when it was asked, so only once, and another is by the time its answer is due.
    @Test(arguments: ["lost", "502"]) func theAddressInUseChangesWhileItIsAsked(said: String) async throws {
        let hold = Locked(true), gate = GatedTransport(api)
        let first = StubServer("first", handler: files(hold: hold)), second = StubServer("second", handler: files())
        let model = try await paused(begun(at: signedIn(at: first.baseURL)))
        hold.value = false
        gate.hold { $0.url?.path.hasSuffix("/System/Info/Public") == true }
        await model.update(servers: [signedIn(at: first.baseURL, second.baseURL, through: gate)])
        model.resume(model.downloads[0].id)
        await gate.untilHeld()
        await model.update(servers: [signedIn(at: second.baseURL, first.baseURL, through: gate)])
        there.value = [first.host: said]
        gate.open()
        try await finished(model)
        #expect(ranges(first) == [false, true])
        #expect(ranges(second) == [])
    }

    /// As the app is left, a film coming in says that its server is there, and nobody asks: at that address, no other.
    /// Here another machine has the address the part is from.
    @Test func aFilmComingInSpeaksForItsOwnAddress() async throws {
        let hold = Locked(true)
        let first = StubServer("first", handler: files(hold: Locked(true)))
        let second = StubServer("second", handler: files(hold: hold))
        let model = try await paused(begun(at: signedIn(at: first.baseURL)))
        there.value = [first.host: "cabin"]
        await model.update(servers: [signedIn(at: second.baseURL, first.baseURL)])
        model.add(items: [film("another")], serverID: "s")
        await waitUntil { model.downloads[1].bytes > 0 }
        model.resume(model.downloads[0].id)
        model.freeze(model.downloads, rates: [model.downloads[1].id: 100_000])
        model.inFront = false
        await waitUntil { ranges(second).count == 2 }
        hold.value = false
        try await finished(model)
        #expect(ranges(first) == [false])
        #expect(ranges(second) == [false, false])
        #expect(asked == [first.host])
    }

    /// Its own address is still one of its server's, but out of reach, or would have the sign-in in the clear while the
    /// server answers over https: over Wi-Fi the film is fetched again, and nothing of the first try stays on the disk.
    /// From there on it is from there.
    @Test(arguments: [true, false]) func itIsFetchedAgainWhereItsServerAnswers(outOfReach: Bool) async throws {
        let hold = Locked(true)
        let home = StubServer("home", handler: files(hold: Locked(true)))
        let away = StubServer("away", handler: files(hold: hold))
        let own = outOfReach ? home.baseURL : plain(home), servers = [signedIn(at: away.baseURL, own)]
        var model = try await paused(begun(at: signedIn(at: own)))
        if outOfReach { there.value = [home.host: ""] }
        let left = try partialFile(model)
        await model.update(servers: servers)
        model.resume(model.downloads[0].id)
        await waitUntil { ranges(away) == [false] && model.downloads[0].bytes > 0 }
        await isGone(left)
        model = try await paused(model)
        hold.value = false
        await model.update(servers: servers)
        model.resume(model.downloads[0].id)
        try await finished(model)
        #expect(ranges(home) == [false])
        #expect(ranges(away) == [false, true])
    }

    /// Away from home its server answers over cellular. Nobody is asked there for all of it again, whatever Wi-Fi Only
    /// says and Download Now too, and at home it goes on from where it was.
    @Test(arguments: [(true, true), (true, false), (false, true)])
    func withoutWiFiWhatIsLeftWaits(wifiOnly: Bool, noted: Bool) async throws {
        let hold = Locked(true)
        let home = StubServer("home", handler: files(hold: hold)), away = StubServer("away", handler: files())
        let model = try await paused(begun(at: signedIn(at: plain(home))), noted: noted)
        hold.value = false
        let id = model.downloads[0].id, bytes = model.downloads[0].bytes
        func waits(_ wait: DownloadWait) async throws {
            await waitUntil { model.downloads[0].state == .waiting(wait) && model.downloadTaskIDs.isEmpty }
            #expect(try hasPart(model) && model.downloads[0].bytes == bytes && ranges(away).isEmpty)
        }
        model.wifiOnly = wifiOnly
        model.setDownloadWiFiAvailable(false)
        await model.update(servers: [signedIn(at: away.baseURL, plain(home))])
        model.resume(id)
        try await waits(.wifi)
        #expect(!model.offersDownloadNow(model.downloads[0]))
        model.downloadNow(id)
        try await waits(.wifi)

        // Home again. The address used outside is still in use for a moment, and doesn't answer there.
        there.value = [away.host: ""]
        model.setDownloadWiFiAvailable(true)
        try await waits(.unreachable)
        await model.update(servers: [signedIn(at: plain(home), away.baseURL)])
        try await finished(model)
        #expect(ranges(home) == [false, true])
        #expect(ranges(away) == [])
    }

    /// As the app is left away from home, the system gets what waits there, and what stood still: at home it goes on
    /// without Kinofin. Not at an address the person has taken away.
    @Test(arguments: ["waited", "stood still", "taken away"])
    func leftAwayFromHomeItGoesOnAtHome(it: String) async throws {
        let hold = Locked(true), stoodStill = it == "stood still"
        let home = StubServer("home", handler: files(hold: hold)), away = StubServer("away", handler: files())
        let own = stoodStill ? home.baseURL : plain(home)
        var model = await begun(at: signedIn(at: own), wifiOnly: !stoodStill)
        if !stoodStill { model = try await paused(model) }
        there.value = [home.host: ""]
        model.setDownloadWiFiAvailable(false)
        await model.update(servers: [it == "taken away" ? signedIn(at: away.baseURL) : signedIn(at: away.baseURL, own)])
        if stoodStill { await model.checkStalled(at: afterAStandstill) } else { model.resume(model.downloads[0].id) }
        await waitUntil { model.downloads[0].state == .waiting(.wifi) && model.downloadTaskIDs.isEmpty }
        #expect(ranges(home) == [false])

        hold.value = false
        model.inFront = false
        if it == "taken away" {
            try await Task.sleep(for: .milliseconds(200))
            #expect(try model.downloads[0].state == .waiting(.wifi) && hasPart(model) && ranges(home) == [false])
        } else {
            try await finished(model)
            #expect(ranges(home) == [false, true])
        }
        #expect(ranges(away) == [])
    }

    /// It waits without a task, which would take the file along when the download is deleted.
    @Test func deletedWhileItWaitsItLeavesNothingBehind() async throws {
        let home = StubServer("home", handler: files(hold: Locked(true))), away = StubServer("away", handler: files())
        let model = try await paused(begun(at: signedIn(at: plain(home))))
        model.setDownloadWiFiAvailable(false)
        await model.update(servers: [signedIn(at: away.baseURL, plain(home))])
        model.resume(model.downloads[0].id)
        await waitUntil { model.downloads[0].state == .waiting(.wifi) }
        let left = try partialFile(model)
        model.remove(model.downloads[0].id)
        await isGone(left)
    }

    /// What waits for Wi-Fi holds nobody up, and once there is Wi-Fi it waits its turn like any other.
    @Test func whatWaitsForWiFiLetsTheNextOneGo() async throws {
        let hold = Locked(true)
        let home = StubServer("home", handler: files(hold: Locked(true)))
        let away = StubServer("away", handler: files(hold: hold))
        let model = try await paused(begun(at: signedIn(at: plain(home))))
        model.setDownloadWiFiAvailable(false)
        await model.update(servers: [signedIn(at: away.baseURL, plain(home))])
        model.wifiOnly = false
        model.resume(model.downloads[0].id)
        await waitUntil { model.downloads[0].state == .waiting(.wifi) }
        model.add(items: [film("another")], serverID: "s")
        await waitUntil { model.downloads[1].bytes > 0 }
        model.setDownloadWiFiAvailable(true)
        #expect(model.downloads[0].state == .queued && model.downloads[1].state == .downloading)
        hold.value = false
        try await finished(model)
        #expect(ranges(home) == [false])
        #expect(ranges(away) == [false, false])
    }

    /// Nor does what the system has for home, once Kinofin is in front again.
    @Test func whatIsLeftForHomeLetsTheNextOneGo() async throws {
        let home = StubServer("home", handler: files(hold: Locked(true))), away = StubServer("away", handler: files())
        let model = try await paused(begun(at: signedIn(at: plain(home))))
        model.wifiOnly = false
        model.setDownloadWiFiAvailable(false)
        await model.update(servers: [signedIn(at: away.baseURL, plain(home))])
        model.resume(model.downloads[0].id)
        await waitUntil { model.downloads[0].state == .waiting(.wifi) }
        model.inFront = false
        await waitUntil { ranges(home) == [false, true] }
        model.inFront = true
        model.add(items: [film("another")], serverID: "s")
        await waitUntil { ranges(away) == [false] }
        // Not only once this one had stood still for so long that it was stopped.
        #expect(model.downloads[0].state == .downloading)
    }

    /// Something else answers for both of two servers. Each is asked once until the next try: an answer about one that
    /// had the other asked again would keep both at it without a pause.
    @Test func twoServersThatAreAwayAreAskedOnceEach() async throws {
        let bristol = StubServer("bristol", handler: files(hold: Locked(true)))
        let leeds = StubServer("leeds", handler: files(hold: Locked(true)))
        let servers = [signedIn(at: bristol.baseURL), signedIn(to: "t", at: leeds.baseURL)]
        let model = try await paused(begun(at: servers[0], servers[1]))
        there.value = [bristol.host: "cabin", leeds.host: "cabin"]
        await model.update(servers: servers)
        model.downloads.map(\.id).forEach(model.resume)
        await waitUntil { model.downloads.allSatisfy { $0.state == .waiting(.unreachable) } }
        try await Task.sleep(for: .milliseconds(200))
        #expect(asked.sorted() == [bristol.host, leeds.host])
    }

    /// Begun at home and left with it running: nothing more comes from there, and its server answers at its other
    /// address. Over Wi-Fi it is fetched again there. Over cellular an original keeps what it has and says what it
    /// waits for, and a Smaller one, of which nothing can be kept, is left as it is.
    @Test(arguments: [DownloadRules.Copy.original, .smaller], [true, false])
    func aDownloadThatStandsStillStartsOverWhereItsServerIsNow(copy: DownloadRules.Copy, onWiFi: Bool) async throws {
        let serve = copy == .original ? files : conversion
        let home = StubServer("home", handler: serve(Locked(true))), away = StubServer("away", handler: serve(nil))
        let model = await begun(at: signedIn(at: home.baseURL), copy: copy, wifiOnly: false)
        model.setDownloadWiFiAvailable(onWiFi)
        await model.update(servers: [signedIn(at: away.baseURL)])
        await model.checkStalled(at: afterAStandstill)
        if !onWiFi {
            if copy == .original {
                await waitUntil { model.downloads[0].state == .waiting(.wifi) }
            } else {
                #expect(model.downloads[0].state == .downloading && model.downloadTaskIDs.isEmpty)
            }
            #expect(ranges(away).isEmpty)
            model.setDownloadWiFiAvailable(true)
            if copy == .smaller { await model.checkStalled(at: afterAStandstill) }
        }
        try await finished(model)
        #expect(ranges(home) == [false])
        #expect(ranges(away) == [false])
    }

    /// Its server may only be slow at making it, and a Smaller one started again has lost what it had: neither at the
    /// address in use nor at another that is still its server's.
    @Test(arguments: [true, false]) func aConversionThatTakesItsTimeIsLeftAlone(inUse: Bool) async throws {
        let own = StubServer("own", handler: conversion(hold: Locked(true)))
        let other = StubServer("other", handler: conversion())
        let model = await begun(at: signedIn(at: plain(own)), copy: .smaller)
        if !inUse { await model.update(servers: [signedIn(at: other.baseURL, plain(own))]) }
        await model.checkStalled(at: afterAStandstill)
        #expect(model.downloads[0].state == .downloading && model.downloadTaskIDs.isEmpty)
        #expect(ranges(own) == [false])
        #expect(ranges(other) == [])
        model.remove(model.downloads[0].id)
    }
}
