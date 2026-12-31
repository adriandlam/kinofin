import Foundation
import KinofinTestSupport
import Network
import Testing

@testable import KinofinKit
@testable import KinofinModels

/// Wi-Fi Only with a VPN on, which the system judges by the network it was made on. What the VPN would carry comes
/// through the app itself: over Wi-Fi alone, and only while Kinofin runs. Who carries what is in `VPNRuleTests`.
@MainActor @Suite final class WiFiOnlyVPNTests {
    private let folder = temporaryDirectory()
    private let defaults = testDefaults(suiteName: "kinofin-tests-vpn-\(UUID())")!
    /// What the iPhone is on; nil, it can't be told.
    private let network = Locked<NetworkUnderneath?>(NetworkUnderneath(type: .wifi, hasVPN: true))
    /// Whether Bristol answers through the VPN, only without it, or not at all; and the addresses asked.
    private let answer = Locked<Bool?>(true)
    private let asked = Locked<[String]>([])
    /// Of each question, whether the VPN was to have longer to answer.
    private let patience = Locked<[Bool]>([])
    /// The answer is still on its way.
    private let isAsking = Locked(false)
    /// Who is at Bristol's address; nil, nobody.
    private let who = Locked<String?>("bristol")
    /// Holds a film back after its first piece.
    private let hold = Locked(true)
    private let api: FakeTransport
    private let files: StubServer
    private nonisolated static let file = Data((0..<1_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 1) })

    init() {
        let who = who
        api = FakeTransport { request in
            guard let id = who.value else { throw JellyfinError.unreachable }
            return request.url?.path == "/System/Info/Public"
                ? (200, Data(#"{"Id":"\#(id)","ServerName":"Bristol","Version":"12.4.0"}"#.utf8)) : (404, Data())
        }
        files = StubServer(
            handler: StubServer.file(
                Self.file, lastModified: "Wed, 02 Dec 2026 10:00:00 GMT", chunk: 16 * 1024, hold: hold))
    }
    deinit { try? FileManager.default.removeItem(at: folder) }

    /// Kinofin opened, not in front yet as far as the app has said. `grace`: how long Wi-Fi can be gone.
    private func opened(
        as user: String? = "alex", grace: Duration = .seconds(3_600), retryAfter: Duration = .seconds(3_600),
        keychain: FakeKeychain = FakeKeychain()
    ) -> TouchDownloads {
        var asks = DownloadNetwork()
        asks.look = { [network] in network.value }
        asks.answers = { [asked, patience, isAsking, answer] address, patiently in
            asked.value.append(address.host() ?? "")
            patience.value.append(patiently)
            while isAsking.value { try? await Task.sleep(for: .milliseconds(5)) }
            return answer.value
        }
        asks.grace = grace
        let phone = TouchDownloads(
            store: DownloadStore(root: folder, freeSpace: { 112_000_000_000 }), defaults: defaults,
            configuration: StubServer.configuration, retryAfter: retryAfter, keychain: keychain, network: asks)
        if let user { phone.servers = [bristol(as: user)] }
        return phone
    }
    /// The film in pieces this large, `pause` apart or, without one, held back after the first (`hold`).
    private func comes(in chunk: Int, pause: Duration = .zero) {
        files.answer(
            StubServer.file(
                Self.file, lastModified: "Wed, 02 Dec 2026 10:00:00 GMT", chunk: chunk, pause: pause,
                hold: pause == .zero ? hold : nil))
    }
    /// Where each request for a film began.
    private var starts: [Int] {
        files.requests.map { $0.value(forHTTPHeaderField: "Range").flatMap { Int($0.dropFirst(6).dropLast()) } ?? 0 }
    }
    private func bristol(
        as user: String = "alex", id: String = "bristol", at address: URL? = nil, api other: (any HTTPTransport)? = nil
    ) -> SignedInServer {
        SignedInServer(
            id: id, name: "Bristol",
            client: JellyfinClient(
                baseURL: address ?? files.baseURL, identity: ClientIdentity(deviceID: "d", deviceName: "Phone"),
                token: "t", userID: user, transport: other ?? api))
    }
    private nonisolated static func film(_ id: String) -> BaseItem {
        var film = BaseItem(id: id, name: "Far Shore", serverID: "bristol", type: .movie)
        film.mediaSources = [MediaSource(id: id, container: "mp4", supportsDirectPlay: true, size: 2_100_000_000)]
        return film
    }
    /// The first of these is coming in, held back after its first piece.
    private func begun(
        _ ids: String..., grace: Duration = .seconds(3_600), retryAfter: Duration = .seconds(3_600), rule: String? = nil
    ) async -> TouchDownloads {
        let phone = opened(grace: grace, retryAfter: retryAfter)
        phone.inFront = true
        phone.add(items: ids.map(Self.film), serverID: "bristol", copy: .original, ruleID: rule)
        await waitUntil { phone.downloads[0].bytes > 0 }
        return phone
    }
    /// Added in an earlier run of Kinofin, which hadn't begun it when it was closed.
    private func leftFromBefore(_ id: String) async {
        weak var closed: TouchDownloads?
        do {
            let phone = opened()
            phone.add(items: [Self.film(id)], serverID: "bristol", copy: .original)
            closed = phone
        }
        await waitUntil { closed == nil }
        asked.value = []
    }
    /// The iPhone moves to another network, and its VPN stays on.
    private func moves(_ phone: TouchDownloads, to type: NWInterface.InterfaceType, isMetered: Bool = false) {
        network.value = NetworkUnderneath(type: type, isMetered: isMetered, hasVPN: true)
        // The system still says what it recorded for the VPN.
        phone.networkChanged(wifi: true)
    }
    private func isPutDown(_ phone: TouchDownloads) async {
        await withCheckedContinuation { done in phone.putDown { done.resume() } }
    }

    private func films(in session: URLSession?) async -> [String] {
        (await session?.allTasks ?? []).filter { [.running, .suspended].contains($0.state) }
            .compactMap { $0.taskDescription?.split { "/|".contains($0) }.dropFirst().first.map(String.init) }.sorted()
    }
    private func inApp(_ phone: TouchDownloads) async -> [String] { await films(in: phone.ownSession) }
    /// What the system has: for Wi-Fi alone, and for any network.
    private func withSystem(_ phone: TouchDownloads) async -> [String] {
        await films(in: phone.transferSession(for: "bristol/another"))
    }
    private func states(_ phone: TouchDownloads) -> [DownloadState] { phone.downloads.map(\.state) }
    /// Nobody is being asked, and nothing is on its way from one to the other.
    private func settled(_ phone: TouchDownloads) async { await waitUntil { phone.downloadTaskIDs.isEmpty } }
    /// Of each time a film was asked for, whether that was for the rest of it.
    private var ranges: [Bool] { files.requests.map { $0.value(forHTTPHeaderField: "Range") != nil } }
    private func areWhole(_ phone: TouchDownloads) async throws {
        hold.value = false
        await waitUntil { phone.downloads.allSatisfy { $0.state == .done } }
        for download in phone.downloads {
            #expect(try Data(contentsOf: phone.store.fileURL(download.manifest)) == Self.file)
        }
    }
    private func part(of phone: TouchDownloads) throws -> URL {
        try phone.store.folder(phone.downloads[0].manifest).appending(path: DownloadStore.resumeFile)
    }
    private func partialFile(of phone: TouchDownloads) throws -> URL {
        let part = String(decoding: try Data(contentsOf: part(of: phone)), as: UTF8.self)
        let name = try #require(part.firstMatch(of: /CFNetworkDownload_\w+\.tmp/)?.output)
        return FileManager.default.temporaryDirectory.appending(path: String(name))
    }

    // MARK: Who carries it

    /// While nobody has said whether the VPN would carry it, it neither starts nor is handed over, and then it comes
    /// through the app: one after another, with the app left too.
    @Test(arguments: [true, nil]) func whatAVPNWouldCarryNeverGoesToTheSystem(said: Bool?) async throws {
        (answer.value, isAsking.value) = (said, true)
        let phone = opened()
        phone.inFront = true
        phone.add(items: ["a", "b"].map(Self.film), serverID: "bristol", copy: .original)
        await waitUntil { asked.value == [files.host] }
        phone.inFront = false
        #expect(await withSystem(phone) == [] && files.requests.isEmpty)
        // On its way as far as the Live Activity goes.
        #expect(phone.downloadTaskIDs == ["bristol/a"] && phone.isCarrying)
        isAsking.value = false
        await waitUntil { phone.downloads[0].bytes > 0 }
        #expect(await inApp(phone) == ["a"])
        #expect(await withSystem(phone) == [])
        #expect(states(phone) == [.downloading, .queued])
        try await areWhole(phone)
        #expect(ranges == [false, false] && phone.ownSession?.configuration.allowsExpensiveNetworkAccess == true)
        #expect(Preferences(defaults: defaults).hostsBehindVPN == (said == nil ? [:] : [files.host: true]))
    }

    /// As it always was, and nobody asks anything.
    @Test func withoutAVPNTheSystemHasAll() async {
        network.value = NetworkUnderneath(type: .wifi)
        let phone = opened()
        var activities = 0
        phone.onCarry = { _ in activities += 1 }
        phone.inFront = true
        phone.add(items: ["a", "b"].map(Self.film), serverID: "bristol", copy: .original)
        await waitUntil { phone.downloads[0].bytes > 0 }
        #expect(await withSystem(phone) == ["a"])
        phone.inFront = false
        phone.putDown()
        #expect(await withSystem(phone) == ["a", "b"])
        phone.networkChanged(wifi: true)
        #expect(await withSystem(phone) == ["a", "b"])
        phone.inFront = true
        #expect(asked.value.isEmpty && phone.ownSession == nil && activities == 0 && !phone.isCarrying)
        #expect(Preferences(defaults: defaults).hostsBehindVPN.isEmpty)
    }

    /// Its VPN is off and nobody answers. Handed over now, it would come over cellular once the VPN is back.
    @Test(arguments: [true, false]) func aServerLastReachedThroughAVPNWaitsForTheApp(wasBehind: Bool) async throws {
        network.value = NetworkUnderneath(type: .wifi)
        (answer.value, who.value) = (nil, nil)
        Preferences(defaults: defaults).hostsBehindVPN = [files.host: wasBehind]
        let phone = opened()
        phone.add(items: [Self.film("a")], serverID: "bristol", copy: .original)
        phone.inFront = false
        await waitUntil { wasBehind ? !asked.value.isEmpty && phone.downloadTaskIDs.isEmpty : !files.requests.isEmpty }
        #expect(await withSystem(phone) == (wasBehind ? [] : ["a"]))
        #expect(asked.value == (wasBehind ? [files.host] : []))
        (answer.value, who.value) = (wasBehind, "bristol")
        network.value?.hasVPN = wasBehind
        phone.inFront = true
        try await areWhole(phone)
    }

    /// A crash says nothing first, nor does iOS closing the app under its Live Activity: a large film is kept piece by
    /// piece as it comes, and goes on each time from there. Its row says nothing of that, and one of somebody who no longer
    /// uses Kinofin goes on as well.
    @Test(arguments: ["alex", "robin"]) func aLargeFilmIsKeptPieceByPiece(user: String) async throws {
        // Ten seconds of it: in two, with the main actor busy, all of it was here before the first piece was kept.
        comes(in: 10_000, pause: .milliseconds(100))
        let phone = opened()
        phone.keptEvery = 300_000
        phone.inFront = true
        phone.add(items: [Self.film("a")], serverID: "bristol", copy: .original)
        await waitUntil { phone.downloads[0].bytes > 0 }
        phone.servers = [bristol(as: user)]
        let rows = Task {
            var seen: [DownloadState] = []
            for await state in Observations({ phone.downloads[0].state }) where seen.last != state {
                seen.append(state)
                if state == .done { break }
            }
            return seen
        }
        try await areWhole(phone)
        #expect(await rows.value == [.downloading, .done])
        #expect(starts.count >= 2 && zip(starts, starts.dropFirst()).allSatisfy { $1 - $0 >= 300_000 }, "\(starts)")
    }

    /// Not with hardly any of it still to come: there would be no rest to ask for, or it would be in its place already.
    @Test func aLargeFilmsEndIsLeftToCome() async throws {
        comes(in: Self.file.count - 20_000)
        let phone = opened()
        phone.keptEvery = 300_000
        phone.inFront = true
        phone.add(items: [Self.film("a")], serverID: "bristol", copy: .original)
        await waitUntil { phone.downloads[0].bytes > 300_000 }
        try await areWhole(phone)
        #expect(ranges == [false])
    }

    /// Paused in the moment before its transfer ends, with all of it here. Its server had no rest to give, and the row said
    /// that it can't be downloaded.
    @Test func pausedAtItsVeryEndItStillComes() async throws {
        comes(in: Self.file.count)
        let phone = await begun("a")
        phone.pause("bristol/a")
        await settled(phone)
        phone.resume("bristol/a")
        try await areWhole(phone)
        #expect(ranges == [false, false])
    }

    /// Each film by itself: a smaller copy is never cut, as it would start over, and past its first gigabyte it had what
    /// came from another server cut every second.
    @Test func aSmallerCopyLeavesTheOthersAlone() async throws {
        let edinburgh = StubServer("edinburgh") { _ in .init(body: Self.file, chunk: 50_000, pause: .milliseconds(100)) }
        let phone = opened()
        phone.keptEvery = 300_000
        let itself = FakeTransport { _ in
            (200, Data(#"{"Id":"edinburgh","ServerName":"Edinburgh","Version":"12.4.0"}"#.utf8))
        }
        phone.servers = [bristol(), bristol(id: "edinburgh", at: edinburgh.baseURL, api: itself)]
        phone.inFront = true
        phone.add(items: [Self.film("a")], serverID: "bristol", copy: .original)
        await waitUntil { phone.downloads[0].bytes > 0 }
        phone.add(items: [Self.film("b")], serverID: "edinburgh", copy: .smaller)
        await waitUntil { phone.downloads.last?.state == .done }
        #expect(phone.downloads.last?.manifest.convertedBitrate != nil && files.requests.count == 1)
        try await areWhole(phone)
        #expect(files.requests.count == 1 && edinburgh.requests.count == 1)
    }

    /// The Live Activity is all that keeps the app going once it is left. Apple allows one for what somebody tapped for,
    /// and none for what a kept show brings. One that nobody tapped for just now ends without a Cancel of theirs, and
    /// pauses nothing until somebody has tapped for another.
    @Test(arguments: [true, false]) func whatTheAppCarriesAsksForALiveActivity(isTapped: Bool) async {
        let phone = opened()
        var carried: Set<String> = []
        phone.onCarry = { carried.formUnion($0) }
        phone.inFront = true
        phone.add(
            items: [Self.film("a")], serverID: "bristol", copy: .original, ruleID: isTapped ? nil : "bristol/show")
        await waitUntil { phone.downloads[0].bytes > 0 }
        #expect(carried == (isTapped ? ["bristol/a"] : []))
        var activity = DownloadActivity(isAskedFor: false)
        func pauses() -> [String] { activity.update(phone.visible, restarting: []) { _ in nil }.pausableIDs }
        #expect(pauses() == [])
        activity.includeUserStarts(["bristol/b"])
        #expect(pauses() == ["bristol/a"])
    }

    /// Its server is off, where a transfer of the app's own only fails. Every try said Downloading, with a Live
    /// Activity: none begins before its server has answered, and then it goes on with what is here.
    @Test(arguments: [true, false]) func aServerThatIsOffIsWaitedFor(hasPart: Bool) async throws {
        let retry = Duration.milliseconds(20)
        let phone = hasPart ? await begun("a", retryAfter: retry) : opened(retryAfter: retry)
        if hasPart { await isPutDown(phone) }
        who.value = nil
        var activities = 0
        phone.onCarry = { _ in activities += 1 }
        phone.inFront = true
        if !hasPart { phone.add(items: [Self.film("a")], serverID: "bristol", copy: .original) }
        await waitUntil { states(phone) == [.waiting(.unreachable)] }
        func questions() -> Int { api.requests.count { $0.url?.path == "/System/Info/Public" } }
        let before = questions()
        var saysSo = true
        await waitUntil {
            saysSo = saysSo && states(phone) == [.waiting(.unreachable)]
            return questions() >= before + 4
        }
        #expect(saysSo && activities == 0 && ranges == (hasPart ? [false] : []))
        who.value = "bristol"
        try await areWhole(phone)
        #expect(activities > 0 && ranges == (hasPart ? [false, true] : [false]))
    }

    /// The line drops on the way: the rest is asked for a second later, as on the Mac, not after half a minute. Where little
    /// had come, or nothing comes by then, the server is waited for as one that is away, whatever the others do.
    @Test func aLineThatDroppedOnTheWayGoesOnASecondLater() async throws {
        let film = Data((0..<4_500_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 1) })
        /// Each answer in turn breaks off after so many bytes; those after them are whole.
        func dropping(after sent: Int...) -> StubServer {
            let serve = StubServer.file(film, lastModified: "Wed, 02 Dec 2026 10:00:00 GMT", chunk: 1_100_000)
            let left = Locked(sent)
            return StubServer { request in
                var reply = serve(request)
                guard !left.value.isEmpty else { return reply }
                let sent = left.value.removeFirst()
                // The pause: what came just before the line dropped is not always handed on.
                (reply.body, reply.error, reply.pause) = (
                    Data(reply.body.prefix(sent)), URLError(.networkConnectionLost), .milliseconds(500)
                )
                return reply
            }
        }
        let servers = [
            "bristol": dropping(after: 1_100_000, 1_100_000, 1_100_000), "cardiff": dropping(after: 10_000),
            "leeds": dropping(after: 1_100_000, 10_000),
        ]
        let phone = opened(as: nil)
        phone.servers = servers.sorted { $0.key < $1.key }.map { id, server in
            bristol(
                id: id, at: server.baseURL,
                api: FakeTransport { _ in
                    (200, Data(#"{"Id":"\#(id)","ServerName":"\#(id)","Version":"12.4.0"}"#.utf8))
                })
        }
        phone.inFront = true
        for id in servers.keys { phone.add(items: [Self.film("a")], serverID: id, copy: .original) }
        func download(_ id: String) -> Download? { phone.downloads.first { $0.manifest.serverID == id } }
        await waitUntil { download("bristol")?.state == .done }
        func asked(_ id: String) -> [String?] {
            servers[id]?.requests.map { $0.value(forHTTPHeaderField: "Range") } ?? []
        }
        #expect(asked("bristol") == [nil, "bytes=1100000-", "bytes=2200000-", "bytes=3300000-"])
        let whole = try #require(download("bristol")).manifest
        #expect(try Data(contentsOf: phone.store.fileURL(whole)) == film)
        #expect(asked("cardiff") == [nil] && asked("leeds") == [nil, "bytes=1100000-"])
        #expect(["cardiff", "leeds"].allSatisfy { download($0)?.state == .waiting(.unreachable) })
    }

    // MARK: Taken back

    /// Handed over before the VPN was on. Somebody else uses Kinofin by now: the films don't come over cellular either.
    @Test(arguments: [true, false]) func whatTheSystemHasIsTakenBack(byReturning: Bool) async throws {
        network.value = NetworkUnderneath(type: .wifi)
        let phone = await begun("a", "b")
        phone.inFront = false
        #expect(await withSystem(phone) == ["a", "b"])
        phone.servers = [bristol(as: "robin")]
        network.value?.hasVPN = true
        if byReturning { phone.inFront = true } else { phone.networkChanged(wifi: true) }
        await settled(phone)
        #expect(await withSystem(phone) == [])
        #expect(await inApp(phone) == [])
        // Alex is back.
        phone.inFront = true
        await phone.update(servers: [bristol()])
        await waitUntil { phone.isCarrying && phone.downloads[0].state == .downloading }
        #expect(await inApp(phone) == ["a"])
        try await areWhole(phone)
    }

    /// Build 27 handed it over, and iOS says so as Kinofin is opened after the update, before anybody is signed in.
    @Test func soItIsAtLaunch() async throws {
        await leftFromBefore("a")
        let phone = opened(as: nil)
        let manifest = phone.downloads[0].manifest
        // There before the launch has asked the system what it has.
        let task = phone.transferSession(for: "bristol/a").downloadTask(
            with: try TouchDownloads.request(manifest, client: bristol().client))
        task.taskDescription = "bristol/a|\(manifest.addedAt.timeIntervalSinceReferenceDate)"
        task.resume()
        await waitUntil { ![.running, .suspended].contains(task.state) }
        await settled(phone)
        #expect(await withSystem(phone) == [] && phone.downloads[0].manifest.requestURL?.host() == files.host)
        // Opened, not only woken by iOS.
        phone.inFront = true
        await phone.update(servers: [bristol()])
        await waitUntil { phone.isCarrying && phone.downloads[0].state == .downloading }
        try await areWhole(phone)
    }

    /// What was found on one network says nothing of the next, and nothing is handed over on the strength of it.
    @Test func anotherNetworkIsAskedAboutFirst() async throws {
        answer.value = false
        files.answer { _ in .init(status: 503) }
        let phone = opened()
        phone.inFront = true
        moves(phone, to: .wifi, isMetered: true)
        phone.add(items: [Self.film("a")], serverID: "bristol", copy: .original)
        await waitUntil { phone.downloads.first?.state == .waiting(.unreachable) && files.requests.count == 1 }
        files.answer(StubServer.file(Self.file, lastModified: "Wed, 02 Dec 2026 10:00:00 GMT"))
        (answer.value, isAsking.value) = (true, true)
        moves(phone, to: .wifi)
        #expect(await withSystem(phone) == [] && files.requests.count == 1)
        isAsking.value = false
        try await areWhole(phone)
        #expect(await withSystem(phone) == [] && phone.downloads[0].manifest.byApp == true)
    }

    /// The VPN is off again and its server answers without: the system gets the rest, and goes on with Kinofin closed.
    @Test func withTheVPNOffTheSystemGetsTheRest() async throws {
        let phone = await begun("a")
        (network.value, answer.value) = (NetworkUnderneath(type: .wifi), false)
        phone.networkChanged(wifi: true)
        await waitUntil { !phone.isCarrying && phone.downloads[0].state == .downloading }
        #expect(await withSystem(phone) == ["a"])
        #expect(await inApp(phone) == [])
        #expect(phone.downloads[0].manifest.byApp == nil)
        try await areWhole(phone)
    }

    /// At home the VPN doesn't carry it, and the system has it. Off Wi-Fi it may, once it is awake: with no answer yet
    /// nothing is left to the system, and at home it has the rest again. The VPN had time to wake when it was first
    /// asked, and after that nobody waits for it so long.
    @Test func offWiFiNoAnswerLeavesTheSystemNothing() async throws {
        answer.value = false
        let phone = await begun("a")
        #expect(await withSystem(phone) == ["a"])
        answer.value = nil
        moves(phone, to: .cellular)
        await settled(phone)
        #expect(await withSystem(phone) == [])
        #expect(await inApp(phone) == [] && states(phone) == [.waiting(.wifi)])
        answer.value = false
        moves(phone, to: .wifi)
        await waitUntil { phone.downloads[0].state == .downloading }
        #expect(await withSystem(phone) == ["a"])
        #expect(patience.value == [true, false, false])
        try await areWhole(phone)
    }

    // MARK: Wi-Fi goes

    /// The first of a server's says it for all, as with the system: Download Now is for that one alone. With Wi-Fi Only
    /// off nothing waits for Wi-Fi any more, and none of them says so.
    @Test func theFirstSaysWhatAllWaitFor() async throws {
        let phone = opened()
        phone.inFront = true
        moves(phone, to: .cellular)
        phone.add(items: ["a", "b", "c"].map(Self.film), serverID: "bristol", copy: .original)
        await waitUntil { states(phone) == [.waiting(.wifi), .queued, .queued] }
        phone.downloadNext(["bristol/c"])
        #expect(phone.downloads.map(\.manifest.itemID) == ["c", "a", "b"])
        #expect(states(phone) == [.waiting(.wifi), .queued, .queued])
        #expect(phone.downloads.filter(phone.offersDownloadNow).map(\.id) == ["bristol/c"])
        phone.wifiOnly = false
        await waitUntil { phone.downloads[0].bytes > 0 }
        #expect(states(phone) == [.downloading, .queued, .queued])
        try await areWhole(phone)
    }

    /// From one access point to another: nothing is asked for twice, and neither row nor Live Activity notices.
    @Test func aMomentWithoutWiFiCostsNothing() async throws {
        let phone = await begun("a")
        moves(phone, to: .cellular)
        #expect(await phone.ownSession?.allTasks.map(\.state) == [.suspended])
        #expect(states(phone) == [.downloading])
        // The same report again, as they come.
        phone.networkChanged(wifi: true)
        moves(phone, to: .wifi)
        #expect(await phone.ownSession?.allTasks.map(\.state) == [.running])
        try await areWhole(phone)
        #expect(ranges == [false])
    }

    /// Gone for good it stops, also one whose server was away a moment ago: its row said so, and its transfer went on.
    /// So it is on a hotspot, or in Low Data Mode.
    @Test(arguments: [false, true], [NWInterface.InterfaceType.cellular, .wifi])
    func withoutWiFiItStopsAndGoesOnFromThere(isAway: Bool, network: NWInterface.InterfaceType) async throws {
        let phone = await begun("a", grace: .milliseconds(20))
        if isAway {
            who.value = nil
            await phone.checkStalled(at: .now.addingTimeInterval(DownloadSpeed.window + 1))
            #expect(states(phone) == [.waiting(.unreachable)])
            who.value = "bristol"
        }
        moves(phone, to: network, isMetered: true)
        await waitUntil { !phone.isCarrying && states(phone) == [.waiting(.wifi)] }
        #expect(await inApp(phone) == [])
        #expect(await withSystem(phone) == [])
        #expect(phone.offersDownloadNow(phone.downloads[0]))
        moves(phone, to: .wifi)
        try await areWhole(phone)
        #expect(ranges == [false, true])
    }

    /// The same over a real connection, with more of the film on its way: suspended, nothing more comes in, and its
    /// part is there all the same. macOS clears one now and then with the disk nearly full, and it rightly starts over:
    /// not three times in a row.
    @Test func aRealConnectionStopsToo() async throws {
        var wentOn = false
        for _ in 0..<3 where !wentOn { wentOn = try await goesOnOverARealConnection() }
        #expect(wentOn)
    }
    private func goesOnOverARealConnection() async throws -> Bool {
        let film = SecureStubServer.File(patternOf: 24_000_000)
        // Ten seconds until it is cut: still on its way when the test looks, however busy this Mac is.
        let slow = SecureStubServer.File(patternOf: film.count, pace: 0.1)
        let server = try await SecureStubServer.guarded { .file($0.value("Range") == nil ? slow : film) }
        let phone = opened(as: nil)
        phone.servers = [bristol(at: server.url)]
        phone.inFront = true
        phone.add(items: [Self.film("a")], serverID: "bristol", copy: .original)
        defer { phone.remove("bristol/a") }
        await waitUntil { phone.downloads.first?.bytes ?? 0 > 0 }
        moves(phone, to: .cellular)
        let task = try #require(await phone.ownSession?.allTasks.first)
        // What had come in by then is still counted.
        try await Task.sleep(for: .milliseconds(200))
        let received = task.countOfBytesReceived
        try await Task.sleep(for: .milliseconds(400))
        #expect(task.countOfBytesReceived == received && received < film.count)
        await isPutDown(phone)
        moves(phone, to: .wifi)
        phone.inFront = true
        await waitUntil { phone.downloads[0].state == .done }
        #expect(try Data(contentsOf: phone.store.fileURL(phone.downloads[0].manifest)) == film.read(0..<film.count))
        return server.requests.map { $0.value("Range") != nil } == [false, true]
    }

    /// Nothing starts on what was last reported, which was Wi-Fi: only on a look of its own.
    @Test func anUnknownNetworkStartsNothing() async throws {
        let phone = opened(retryAfter: .milliseconds(20))
        phone.inFront = true
        phone.networkChanged(wifi: true)
        isAsking.value = true
        phone.add(items: [Self.film("a")], serverID: "bristol", copy: .original)
        await waitUntil { !asked.value.isEmpty }
        network.value = nil
        isAsking.value = false
        await settled(phone)
        phone.inFront = false
        #expect(await inApp(phone) == [] && files.requests.isEmpty)
        #expect(await withSystem(phone) == [])
        // It looks again by itself.
        network.value = NetworkUnderneath(type: .wifi, hasVPN: true)
        try await areWhole(phone)
    }

    // MARK: The app is left

    /// iOS is about to suspend it: what is here is kept by the time that is done, and nothing starts before the app is
    /// in front again.
    @Test func leftItIsPutDown() async throws {
        let phone = await begun("a", "b")
        phone.inFront = false
        #expect(phone.isCarrying)
        await isPutDown(phone)
        #expect(await inApp(phone) == [] && !phone.isCarrying)
        // URLSession marked it for the system to clear when room is short.
        #expect(try partialFile(of: phone).resourceValues(forKeys: [.isPurgeableKey]).isPurgeable == false)
        moves(phone, to: .cellular)
        moves(phone, to: .wifi)
        await phone.update(servers: [bristol()])
        await settled(phone)
        #expect(await inApp(phone) == [] && files.requests.count == 1)
        #expect(await withSystem(phone) == [])
        phone.inFront = true
        try await areWhole(phone)
        #expect(ranges == [false, true, false])
    }

    /// The app's own time ends under the Live Activity, and nobody knows whether iOS suspends it all the same: what is
    /// here is kept by then, and goes on from there at once, though its server says nothing just then. What that sends
    /// only as a whole would start over, and is left alone.
    @Test(arguments: [true, false]) func underTheLiveActivityWhatIsHereIsKept(isLeft: Bool) async throws {
        if !isLeft { files.answer { [hold] _ in .init(body: Self.file, chunk: 16 * 1024, hold: hold) } }
        let phone = await begun("a", "b")
        who.value = nil
        phone.inFront = false
        await withCheckedContinuation { done in phone.keepParts { done.resume() } }
        #expect(try FileManager.default.fileExists(atPath: part(of: phone).path) == isLeft)
        #expect(states(phone) == [.downloading, .queued])
        #expect(await inApp(phone) == ["a"])
        #expect(await withSystem(phone) == [])
        try await areWhole(phone)
        #expect(ranges == (isLeft ? [false, true, false] : [false, false]))
    }

    /// A no takes the VPN's whole time to answer, two seconds or five. Left before that is over, the system has what the
    /// VPN didn't carry the last time: what it is given later, from the background, it puts off. A yes takes it back. Off
    /// Wi-Fi it is given nothing.
    @Test(arguments: [(.wifi, ["a", "b"]), (.cellular, [])] as [(NWInterface.InterfaceType, [String])])
    func leftBeforeTheAnswer(type: NWInterface.InterfaceType, handedOver: [String]) async {
        network.value = NetworkUnderneath(type: type, isMetered: type == .cellular, hasVPN: true)
        Preferences(defaults: defaults).hostsBehindVPN = [files.host: false]
        isAsking.value = true
        let phone = opened()
        phone.inFront = true
        phone.add(items: ["a", "b"].map(Self.film), serverID: "bristol", copy: .original)
        await waitUntil { !asked.value.isEmpty }
        #expect(await withSystem(phone) == [])
        phone.inFront = false
        #expect(await withSystem(phone) == handedOver)
        isAsking.value = false
        await settled(phone)
        #expect(await withSystem(phone) == [])
        #expect(await inApp(phone) == (type == .wifi ? ["a"] : []))
    }

    /// Kinofin is woken for something else, and nobody has opened it.
    @Test func aLaunchInTheBackgroundStartsNothing() async throws {
        await leftFromBefore("a")
        let phone = opened()
        await phone.update(servers: [bristol()])
        await waitUntil { !asked.value.isEmpty && phone.downloadTaskIDs.isEmpty }
        #expect(await inApp(phone) == [] && files.requests.isEmpty)
        #expect(await withSystem(phone) == [])
        #expect(phone.downloads[0].state == .queued)
        phone.inFront = true
        try await areWhole(phone)
    }

    /// The app goes on from its part, writes on into the same file, and is killed: the part counts less than the file
    /// has. Without a part that can be read, all of it is asked for again.
    @Test(arguments: [true, false]) func afterACrashItGoesOnFromWhatItsPartCounts(isReadable: Bool) async throws {
        let first = await begun("a")
        await isPutDown(first)
        let file = try FileHandle(forWritingTo: partialFile(of: first))
        try file.seekToEnd()
        try file.write(contentsOf: Data(repeating: 0, count: 300_000))
        try file.close()
        if !isReadable { try Data("unreadable".utf8).write(to: part(of: first)) }
        let again = opened()
        again.inFront = true
        try await areWhole(again)
        #expect(ranges == [false, isReadable])
    }

    /// Behind a login proxy the part has its headers, and is in the Keychain alone: there while the app goes on from
    /// it, and gone with the last byte.
    @Test func aLoginProxysPartStaysInTheKeychain() async throws {
        ServerAccess.setHeaders([ServerHeader(name: "CF-Access-Client-Id", value: "9f2c")], at: files.baseURL)
        defer { ServerAccess.setHeaders([], at: files.baseURL) }
        let keychain = FakeKeychain()
        let phone = opened(keychain: keychain)
        phone.inFront = true
        phone.add(items: [Self.film("a")], serverID: "bristol", copy: .original)
        await waitUntil { phone.downloads.first?.bytes ?? 0 > 0 }
        await isPutDown(phone)
        #expect(!FileManager.default.fileExists(atPath: try part(of: phone).path))
        phone.inFront = true
        await waitUntil { files.requests.count == 2 && phone.downloads[0].state == .downloading }
        #expect(await inApp(phone) == ["a"] && phone.guardedSessions == nil && ranges == [false, true])
        #expect(keychain.items.count == 1)
        try await areWhole(phone)
        #expect(keychain.items.isEmpty)
    }

    // MARK: Any network

    /// Download Now, or Wi-Fi Only switched off, takes what is here along to the system, which may use cellular now.
    @Test(arguments: [true, false]) func aHalfDoneOneTakesItsPartAlong(byDownloadNow: Bool) async throws {
        let phone = await begun("a", grace: .milliseconds(20))
        moves(phone, to: .cellular, isMetered: true)
        await waitUntil { !phone.isCarrying && states(phone) == [.waiting(.wifi)] }
        if byDownloadNow { phone.downloadNow("bristol/a") } else { phone.wifiOnly = false }
        await waitUntil { files.requests.count == 2 && phone.downloads[0].state == .downloading }
        #expect(await inApp(phone) == [] && phone.transferSession(for: "bristol/a").configuration.allowsCellularAccess)
        #expect(await films(in: phone.transferSession(for: "bristol/a")) == ["a"])
        try await areWhole(phone)
        #expect(ranges == [false, true])
    }

    /// Switched off while it comes in over Wi-Fi.
    @Test func withWiFiOnlyOffTheSystemHasIt() async throws {
        let phone = await begun("a")
        phone.wifiOnly = false
        await waitUntil { !phone.isCarrying && phone.downloads[0].state == .downloading }
        #expect(await films(in: phone.transferSession(for: "bristol/a")) == ["a"])
        try await areWhole(phone)
    }

    // MARK: Beside the film

    /// A film with a text subtitle and two that are pictures, and a server that has all three.
    private func subtitled() throws -> (film: BaseItem, api: FakeTransport) {
        var film = Self.film("a")
        film.mediaSources?[0].mediaStreams = [(2, "subrip"), (3, "PGSSUB"), (4, "PGSSUB")].map { index, codec in
            MediaStream(type: .subtitle, index: index, codec: codec, language: "eng")
        }
        let page = try JellyfinJSON.encoder.encode(film)
        let api = FakeTransport { request in
            let path = request.url?.path ?? ""
            return path == "/Items/a"
                ? (200, page) : path.contains("/Subtitles/") ? (200, Data("1\n".utf8)) : (404, Data())
        }
        return (film, api)
    }

    /// A PGS track is 20 to 60 MB: with or without a VPN it waits for Wi-Fi, and comes by itself then. The rest of what
    /// lies beside the film is small, and none of it is asked for again and again meanwhile. The system holds the track
    /// to Wi-Fi, as that can be there without the internet; but not with a VPN on, where it could refuse one at home.
    @Test(arguments: [true, false]) func pictureSubtitlesWaitForWiFi(hasVPN: Bool) async throws {
        network.value = NetworkUnderneath(type: .cellular, isMetered: true, hasVPN: hasVPN)
        let (film, api) = try subtitled()
        let phone = opened(as: nil)
        phone.servers = [bristol(api: api)]
        phone.inFront = true
        // With a VPN on, the system can still speak of the Wi-Fi that was made on.
        phone.networkChanged(wifi: hasVPN)
        phone.add(items: [film], serverID: "bristol", copy: .original)
        let folder = try phone.store.folder(phone.downloads[0].manifest).appending(path: "subs")
        func saved() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        }
        await waitUntil { phone.artworkRevisions["bristol/a"] == 1 }
        #expect(saved() == ["2.eng.srt"])
        #expect(phone.downloads[0].manifest.wantsDetails)
        func details() -> Int { api.requests.count { $0.url?.path == "/Items/a" } }
        await phone.update(servers: phone.servers)
        #expect(details() == 1)
        // Nor is anything else asked at a return to the app, by itself: the round that the app begins asks it all.
        let before = api.requests.count
        (phone.inFront, phone.inFront) = (false, true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(api.requests.count == before)

        network.value = NetworkUnderneath(type: .wifi, hasVPN: hasVPN)
        phone.networkChanged(wifi: true)
        await waitUntil { !phone.downloads[0].manifest.wantsDetails }
        #expect(saved() == ["2.eng.srt", "3.eng.sup", "4.eng.sup"])
        for request in api.requests where request.url?.path.contains("/Subtitles/") == true {
            let isHeld = request.url?.pathExtension == "sup" && !hasVPN
            #expect(request.allowsCellularAccess != isHeld && request.allowsExpensiveNetworkAccess != isHeld)
            #expect(request.allowsConstrainedNetworkAccess != isHeld)
        }
    }

    /// Download Now is a yes to cellular for them as well, and so is Wi-Fi Only switched off.
    @Test(arguments: [true, false]) func pictureSubtitlesComeWithTheirFilm(byDownloadNow: Bool) async throws {
        network.value = NetworkUnderneath(type: .cellular, isMetered: true, hasVPN: true)
        let (film, api) = try subtitled()
        let phone = opened(as: nil)
        phone.servers = [bristol(api: api)]
        phone.inFront = true
        phone.networkChanged(wifi: false)
        phone.add(items: [film], serverID: "bristol", copy: .original)
        await waitUntil { states(phone) == [.waiting(.wifi)] && phone.artworkRevisions["bristol/a"] == 1 }
        #expect(phone.downloads[0].manifest.wantsDetails)
        if byDownloadNow { phone.downloadNow("bristol/a") } else { phone.wifiOnly = false }
        await waitUntil { !phone.downloads[0].manifest.wantsDetails }
        #expect(api.requests.count { $0.url?.pathExtension == "sup" } == 2)
    }

    /// Whoever sees cellular used switches Wi-Fi Only on: one that began without it stops, as its film does.
    @Test(arguments: [true, false]) func wifiOnlySwitchedOnStopsAPictureSubtitle(hasVPN: Bool) async throws {
        network.value = NetworkUnderneath(type: .cellular, isMetered: true, hasVPN: hasVPN)
        let (film, api) = try subtitled()
        let server = SlowPictures(api)
        let phone = opened(as: nil)
        phone.wifiOnly = false
        phone.servers = [bristol(api: server)]
        phone.inFront = true
        phone.networkChanged(wifi: false)
        phone.add(items: [film], serverID: "bristol", copy: .original)
        await waitUntil { server.begun.value == 1 }
        phone.wifiOnly = true
        await waitUntil { phone.artworkRevisions["bristol/a"] == 1 }
        #expect(server.silent.calledOff == 1 && server.begun.value == 1 && phone.downloads[0].manifest.wantsDetails)
        server.isSlow.value = false
        network.value = NetworkUnderneath(type: .wifi, hasVPN: hasVPN)
        phone.networkChanged(wifi: true)
        await waitUntil { !phone.downloads[0].manifest.wantsDetails }
        #expect(server.begun.value == 3)
    }

    /// Its server can take minutes to begin one, and Wi-Fi be gone by then, or the app about to be suspended. With a
    /// VPN on nothing but Kinofin stops it then. It comes on Wi-Fi, or once Kinofin is opened. Without one it goes on,
    /// as ever.
    @Test(arguments: [(true, true), (true, false), (false, false)])
    func aPictureSubtitleOnItsWayStopsToo(hasVPN: Bool, byLeavingWiFi: Bool) async throws {
        network.value = NetworkUnderneath(type: .wifi, hasVPN: hasVPN)
        let (film, api) = try subtitled()
        let server = SlowPictures(api)
        let phone = opened(as: nil)
        phone.servers = [bristol(api: server)]
        phone.inFront = true
        phone.networkChanged(wifi: true)
        phone.add(items: [film], serverID: "bristol", copy: .original)
        await waitUntil { server.begun.value == 1 }
        if byLeavingWiFi { moves(phone, to: .cellular) } else { phone.putDown() }
        guard hasVPN else {
            try await Task.sleep(for: .milliseconds(200))
            return #expect(server.silent.calledOff == 0)
        }
        await waitUntil { phone.artworkRevisions["bristol/a"] == 1 }
        // Nor does the next one begin.
        #expect(server.silent.calledOff == 1 && server.begun.value == 1 && phone.downloads[0].manifest.wantsDetails)
        server.isSlow.value = false
        if byLeavingWiFi {
            moves(phone, to: .wifi)
        } else {
            phone.inFront = true
        }
        await waitUntil { !phone.downloads[0].manifest.wantsDetails }
        #expect(server.begun.value == 3)
    }
}

/// Works on a picture subtitle for as long as it is slow, and gives everything else at once.
private final class SlowPictures: HTTPTransport {
    let silent = SilentTransport()
    let isSlow = Locked(true)
    let begun = Locked(0)
    private let api: FakeTransport

    init(_ api: FakeTransport) { self.api = api }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard request.url?.pathExtension == "sup" else { return try await api.send(request) }
        begun.value += 1
        return try await isSlow.value ? silent.send(request) : api.send(request)
    }
}
