import Foundation
import KinofinKit
@testable import KinofinModels
import KinofinTestSupport
import Observation
import Testing

@MainActor @Suite struct ServerHealthTests {
    @Test(arguments: [true, false])
    func addressSelectionGivesHTTPS1500MillisecondsAfterHTTPAnswers(httpsAnswers: Bool) async throws {
        let account = addressAccount
        let (answers, sendAnswer) = AsyncStream<String>.makeStream()
        let clock = RetryClock()
        let selection = Task {
            await ServerAddressSelection.firstAnswering(account, sleep: clock.sleep) { url in
                if url == account.baseURL { return account.serverID }
                var waiting = answers.makeAsyncIterator()
                return await waiting.next()
            }
        }
        defer { selection.cancel() }

        try #require(await eventually { await clock.waits == [.milliseconds(1500)] })
        if httpsAnswers {
            sendAnswer.yield(account.serverID)
        } else {
            await clock.tick()
        }
        #expect(await selection.value == (httpsAnswers ? account.addresses[1] : account.baseURL))
    }

    /// Its other address is silent until nobody wants its answer any more: the one that answers is taken at once.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func nobodyWaitsOnceNoHTTPSAddressIsLeftToAnswer(oneIsHTTPS: Bool) async {
        var account = addressAccount
        let (home, vpn) = (account.baseURL, URL(string: "http://vpn.example.invalid:8096")!)
        account.addresses = [vpn, home] + (oneIsHTTPS ? [account.addresses[1]] : [])
        let (clock, id) = (RetryClock(), account.serverID)
        let selected = await ServerAddressSelection.firstAnswering(account, sleep: clock.sleep) { url in
            if url == vpn { try? await Task.sleep(for: .seconds(3600)) }
            return url == home ? id : nil
        }
        #expect(selected == home)
        if !oneIsHTTPS { #expect(await clock.waits.isEmpty) }
    }

    @Test func addressSelectionRejectsAnotherServerEvenOverHTTPS() async {
        let account = addressAccount
        let selected = await ServerAddressSelection.firstAnswering(account) { url in
            url == account.baseURL ? account.serverID : "other"
        }
        #expect(selected == account.baseURL)
        #expect(await ServerAddressSelection.firstAnswering(account) { _ in "other" } == nil)
    }

    @Test func addressSelectionReturnsNilWhenNothingAnswers() async {
        #expect(await ServerAddressSelection.firstAnswering(addressAccount) { _ in nil } == nil)
    }

    private var addressAccount: Account {
        var account = Account(serverID: "one", serverName: "Home", baseURL: URL(string: "http://nas.local:8096")!,
            userID: "alex", userName: "Alex", primaryImageTag: nil)
        account.addresses.append(URL(string: "https://one.example.invalid")!)
        return account
    }

    @Test func aProbeChecksThePublicEndpointAndKeepsTheLastSuccessWhileDown() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let probes = Probes(answering: ["one"], hold: true)
        let health = ServerHealth(fetch: probes.fetch)
        let home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), health: health, fetch: { _ in [] })
        await home.replaceServers([server("one")])
        health.setForeground(true)
        defer { health.setForeground(false) }

        let check = Task { await health.check() }
        try #require(await eventually { health.checking == ["one"] })
        #expect(health.lastReached.isEmpty && health.connecting)
        await probes.resume()
        await check.value
        let request = try #require(await probes.requests.first)
        #expect(request.url?.path() == "/jellyfin/System/Info/Public")
        #expect(request.httpMethod == "GET" && request.timeoutInterval == 3)
        #expect(request.allHTTPHeaderFields?.isEmpty != false)
        let reached = try #require(health.lastReached["one"])
        #expect(health.down.isEmpty && health.checking.isEmpty && !health.connecting)

        await probes.setAnswering([])
        await health.check()
        #expect(health.down == ["one"])
        #expect(health.checking.isEmpty && health.lastReached["one"] == reached)

        // Asked again, it is away until it answers: a library page opened meanwhile has the downloads, as Home does.
        await probes.holdNext()
        let again = Task { await health.check() }
        try #require(await eventually { health.connecting })
        #expect(home.isOffline && home.onlyDownloaded(nil) == true)
        await probes.resume()
        await again.value

        await probes.setAnswering(["one"])
        await health.check()
        #expect(health.down.isEmpty && health.checking.isEmpty)
        #expect(try #require(health.lastReached["one"]) >= reached)
    }

    /// What an open grid reads of the servers. It was drawn again for each of them at every return to Kinofin.
    @Test func aCheckOfServersThatAreThereTellsNobodyOfAChange() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let probes = Probes(answering: ["one", "two"])
        let shelves = Shelves(failing: [])
        let health = ServerHealth(fetch: probes.fetch)
        let home = HomeModel(
            cache: HomeCache(file: folder.appending(path: "home.json")), health: health,
            fetch: { await shelves.fetch($0) })
        await home.replaceServers([server("one"), server("two")])
        health.setForeground(true)
        defer { health.setForeground(false) }
        await health.check()

        let changes = Locked(0)
        withObservationTracking {
            _ = (home.onlyDownloaded(false), home.failingIDs)
        } onChange: {
            changes.value += 1
        }
        await health.check()
        await home.refresh()
        #expect(changes.value == 0 && home.onlyDownloaded(false) == false)
        await probes.setAnswering(["one"])
        await health.check()
        #expect(changes.value == 1 && home.failingIDs == ["two"])
    }

    @Test func lastReachedOutlivesALaunchButNotTheServer() async throws {
        let name = "server-health-\(UUID().uuidString)"
        let defaults = try #require(testDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let first = ServerHealth(fetch: { _ in true }, defaults: defaults)
        first.replaceServers([server("one"), server("two")])
        first.setForeground(true)
        await first.check()
        first.setForeground(false)
        let reached = try #require(first.lastReached["one"])

        let next = ServerHealth(fetch: { _ in false }, defaults: defaults)
        next.replaceServers([server("one"), server("two")])
        #expect(next.lastReached["one"] == reached)
        next.replaceServers([server("two")])
        #expect(next.lastReached["one"] == nil)
        #expect(ServerHealth(fetch: { _ in false }, defaults: defaults).lastReached.keys.sorted() == ["two"])
    }

    @Test func lastReachedReadsAsPeopleSayIt() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(PageRules.reached(now, now: now) == "just now")
        #expect(PageRules.reached(now - 59, now: now) == "just now")
        // A clock set back never says "in 5 min."
        #expect(PageRules.reached(now + 300, now: now) == "just now")
        #expect(PageRules.reached(now - 300, now: now) == "5 min ago")
        #expect(PageRules.reached(now - 7200, now: now) == "2 hr ago")
    }

    @Test func retryChecksOnlyDownServersAndStopsWhenHealthyOrBackgrounded() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let probes = Probes(answering: ["one", "two"])
        let clock = RetryClock()
        let health = ServerHealth(fetch: probes.fetch, sleep: clock.sleep)
        let home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), health: health, fetch: { _ in [] })
        await home.replaceServers([server("one"), server("two")])
        health.setForeground(true)
        defer { health.setForeground(false) }

        await health.check()
        #expect(await clock.waits.isEmpty)
        await probes.setAnswering(["one"])
        await health.check()
        try #require(await eventually { await clock.waits == [.seconds(30)] })

        health.setForeground(false)
        try #require(await eventually { await clock.cancellations == 1 })
        await health.check()
        #expect(await probes.requests.count == 4)

        health.setForeground(true)
        try #require(await eventually { await clock.waits.count == 2 })
        await clock.tick()
        try #require(await eventually { await clock.waits.count == 3 })
        #expect(await probes.requests.dropFirst(4).map { $0.url?.host() } == ["two.example.invalid"])
        #expect(health.down == ["two"])

        await probes.setAnswering(["one", "two"])
        await clock.tick()
        try #require(await eventually { health.down.isEmpty })
        #expect(await probes.requests.dropFirst(4).map { $0.url?.host() } == ["two.example.invalid", "two.example.invalid"])
        #expect(await clock.waits == [.seconds(30), .seconds(30), .seconds(30)])
    }

    @Test func aServerThatWentAwayIsAskedFourTimesSoonBesideTheCheckEveryHalfMinute() async throws {
        let probes = Probes(answering: ["one"])
        let clock = RetryClock()
        // Two says no at once and three a moment later: it is the first no that starts them, and only that one.
        let health = ServerHealth(
            fetch: { request in
                if request.url?.host() == "three.example.invalid" { try? await Task.sleep(for: .milliseconds(50)) }
                return await probes.fetch(request)
            }, sleep: clock.sleep)
        health.replaceServers([server("one"), server("two"), server("three")])
        health.setForeground(true)
        defer { health.setForeground(false) }
        await health.check()
        try #require(await eventually { await clock.waits == [.seconds(30)] })
        #expect(await clock.soon == [2])

        // One is there and lets the account have nothing: Home asks it again after each check, so it isn't asked soon.
        health.refusing = ["one"]
        for turn in 1...4 {
            try #require(await eventually { await clock.soon.count == turn })
            await clock.tickSoon()
            try #require(await eventually { await probes.requests.count == 3 + 2 * turn && health.checking.isEmpty })
        }
        #expect(await clock.soon == [2, 4, 8, 16])
        #expect(await probes.requests.filter { $0.url?.host() == "one.example.invalid" }.count == 1)
        // The one every half minute went on by itself.
        #expect(await clock.waits == [.seconds(30)])
        #expect(await clock.cancellations == 0)

        // Back in the front, it starts anew; behind, nothing is asked.
        await health.check()
        try #require(await eventually { await clock.soon == [2, 4, 8, 16, 2] })
        let asked = await probes.requests.count
        health.setForeground(false)
        await clock.tickSoon()
        try await Task.sleep(for: .milliseconds(20))
        #expect(await probes.requests.count == asked)
        #expect(await clock.soon.count == 5)
    }

    /// Home asks a server that is back again: one that answers now and then would have it asked every few seconds.
    @Test func aServerThatComesAndGoesIsAskedSoonOnce() async throws {
        let probes = Probes(answering: ["one"])
        let clock = RetryClock()
        let health = ServerHealth(fetch: probes.fetch, sleep: clock.sleep)
        health.replaceServers([server("one")])
        health.setForeground(true)
        defer { health.setForeground(false) }
        await health.check()
        #expect(await clock.soon.isEmpty)

        for turn in 1...3 {
            await probes.setAnswering([])
            health.recordHome(checked: ["one"], failed: ["one"])
            try #require(await eventually { await clock.waits.count == turn })
            if turn == 1 { try #require(await eventually { await clock.soon == [2] }) }
            await probes.setAnswering(["one"])
            await clock.tick()
            try #require(await eventually { health.down.isEmpty })
        }
        #expect(await clock.soon == [2])
    }

    @Test func homeAndProbeFailuresMergeAndRecoveryRefreshesOnlyTheRecoveredServer() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let probes = Probes(answering: ["one"])
        let clock = RetryClock()
        let shelves = Shelves(failing: ["one"])
        let health = ServerHealth(fetch: probes.fetch, sleep: clock.sleep)
        let home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), health: health,
            fetch: { await shelves.fetch($0) })
        await home.replaceServers([server("one"), server("two")])
        health.setForeground(true)
        defer { health.setForeground(false) }

        await home.refresh()
        #expect(home.unreachableIDs == ["one"])
        try #require(await eventually { await clock.waits == [.seconds(30)] })
        #expect(home.snapshot?.recentMovies.map(\.title) == ["two"])

        await shelves.setFailing([])
        await health.check()
        #expect(await shelves.requests.map { $0.sorted() }.sorted { $0[0] < $1[0] } == [["one"], ["one"], ["two"]])
        #expect(home.failingIDs == ["two"] && health.down == ["two"])
        #expect(Set(home.snapshot?.recentMovies.map(\.title) ?? []) == ["one", "two"])

        // Two is known to be down: Home doesn't wait for it, and asks at once whether it is back.
        let asked = await (shelves.requests.count, probes.requests.count)
        await home.refresh()
        try #require(await eventually { health.checking.isEmpty })
        #expect(home.unreachableIDs == ["two"])
        #expect(await shelves.requests.dropFirst(asked.0) == [["one"]])
        #expect(await probes.requests.dropFirst(asked.1).map { $0.url?.host() } == ["two.example.invalid"])
        await probes.setAnswering(["one", "two"])
        await health.check()
        #expect(home.failingIDs.isEmpty)
        #expect(await shelves.requests.last == ["two"])
        #expect(Set(home.snapshot?.recentMovies.map(\.title) ?? []) == ["one", "two"])
    }

    /// Outside the account's hours a server answers its check and refuses the rest: nothing asked it again until the next
    /// full refresh, and its titles stayed away with Kinofin open.
    @Test func aServerThatRefusedHomeIsAskedAgainUntilItLetsTheAccountIn() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelves = Shelves(failing: ["one"], as: .refused)
        let clock = RetryClock()
        let health = ServerHealth(fetch: Probes(answering: ["one", "two"]).fetch, sleep: clock.sleep)
        let home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), health: health,
            fetch: { await shelves.fetch($0) })
        await home.replaceServers([server("one"), server("two")])
        health.setForeground(true)
        defer { health.setForeground(false) }
        await home.refresh()
        #expect(home.refusedIDs == ["one"] && health.down.isEmpty)
        try #require(await eventually { await clock.waits.count == 1 })
        let asked = await shelves.requests.count
        await clock.tick()
        try #require(await eventually { await (shelves.requests.count, clock.waits.count) == (asked + 1, 2) })
        #expect(home.refusedIDs == ["one"])
        await shelves.setFailing([])
        await clock.tick()
        try #require(await eventually { home.refusedIDs.isEmpty })
        #expect(await shelves.requests.dropFirst(asked) == [["one"], ["one"]])
        #expect(Set(home.snapshot?.recentMovies.map(\.title) ?? []) == ["one", "two"])
    }

    /// Behind a login proxy, a server that was away refuses Home before its check is back. Home then asks that check
    /// whose refusal it is, and the check of a server that is back waited for Home in its turn: the refresh never
    /// ended, and no other one began until Kinofin was quit.
    @Test func aRefusalThatComesBeforeItsCheckEndsTheRefresh() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // An address no other test asks at: the headers are the whole app's.
        let guarded = server("guarded")
        ServerAccess.setHeaders([ServerHeader(name: "X-Login", value: "secret")], at: guarded.client.baseURL)
        defer { ServerAccess.setHeaders([], at: guarded.client.baseURL) }
        let probes = Probes(answering: [])
        let shelves = Shelves(failing: ["guarded"], as: .needsSignIn)
        let health = ServerHealth(fetch: probes.fetch)
        let home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), health: health,
            fetch: { await shelves.fetch($0) })
        await home.replaceServers([guarded])
        health.setForeground(true)
        defer { health.setForeground(false) }
        await health.check()
        try #require(health.down == ["guarded"])

        await probes.setAnswering(["guarded"])
        await probes.holdNext()
        Task { await home.refresh() }
        await waitUntil { home.signedOutIDs == ["guarded"] }
        #expect(home.isRefreshing)
        await probes.resume()
        await waitUntil { !home.isRefreshing }
        #expect(health.down.isEmpty && home.signedOutIDs == ["guarded"])
        #expect(await shelves.requests == [["guarded"]])
    }

    /// Asked again every 30 seconds, one that goes on refusing counts all through the check that tells whose refusal it is.
    /// It left the list for that moment, and an open grid took it for a server that is back and asked for its whole list.
    @Test func aServerThatGoesOnRefusingIsNeverBack() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let guarded = server("guarded-hours")
        ServerAccess.setHeaders([ServerHeader(name: "X-Login", value: "secret")], at: guarded.client.baseURL)
        defer { ServerAccess.setHeaders([], at: guarded.client.baseURL) }
        let probes = Probes(answering: ["guarded-hours"])
        let shelves = Shelves(failing: ["guarded-hours"], as: .refused)
        let clock = RetryClock()
        let health = ServerHealth(fetch: probes.fetch, sleep: clock.sleep)
        let home = HomeModel(
            cache: HomeCache(file: folder.appending(path: "home.json")), health: health,
            fetch: { await shelves.fetch($0) })
        await home.replaceServers([guarded])
        health.setForeground(true)
        defer { health.setForeground(false) }
        await home.refresh()
        try #require(home.failingIDs == ["guarded-hours"] && health.down.isEmpty)
        try #require(await eventually { await clock.waits.count == 1 })

        // The quiet check answers, Home is refused once more, and whose refusal it is is being asked.
        await clock.tick()
        try #require(await eventually { await shelves.requests.count == 2 && !home.isRefreshing })
        await probes.holdNext()
        let again = Task { await home.refresh() }
        try #require(await eventually { await shelves.requests.count == 3 && health.checking == ["guarded-hours"] })
        #expect(home.failingIDs == ["guarded-hours"], "counted as back while it was checked")
        await probes.resume()
        await again.value
        #expect(home.failingIDs == ["guarded-hours"] && !home.isRefreshing)
        // It is still asked again by itself, and once it lets the account in it is back.
        await shelves.setFailing([])
        #expect(
            await eventually {
                await clock.tick()
                return home.failingIDs.isEmpty
            })
    }

    /// A page whose question was lost asks once more when its server turns out to be there, also with no network at that
    /// moment: it may be back a second later. Not for one that is away, nor in the background, where no check is made.
    @Test func whoGaveNoAnswerIsFoundOut() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let probes = Probes(answering: ["one"])
        let shelves = Shelves(failing: [])
        let health = ServerHealth(fetch: probes.fetch)
        let home = HomeModel(
            cache: HomeCache(file: folder.appending(path: "home.json")), health: health,
            fetch: { await shelves.fetch($0) })
        await home.replaceServers([server("one"), server("two")])
        #expect(await !home.findOut(["one"]), "in the background")
        health.setForeground(true)
        defer { health.setForeground(false) }
        #expect(await !home.findOut([]))
        #expect(await home.findOut(["one"]))
        home.online = false
        #expect(await home.findOut(["one"]))
        #expect(await !home.findOut(["two"]))
        #expect(home.failingIDs == ["two"])
        #expect(await home.findOut(["one", "two"]))
    }

    /// A server that is up but missed Home is asked for its titles once more, and only once: it may miss that too.
    @Test func aServerThatMissedHomeButAnswersIsAskedForHomeOnceMore() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shelves = Shelves(failing: [])
        let health = ServerHealth(fetch: Probes(answering: ["one"]).fetch)
        let home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), health: health,
            fetch: { await shelves.fetch($0) })
        await home.replaceServers([server("one")])
        health.setForeground(true)
        defer { health.setForeground(false) }
        await health.check()
        let before = await shelves.requests.count
        await shelves.setFailing(["one"])
        await home.refresh()
        try #require(await eventually { await shelves.requests.count == before + 2 && health.checking.isEmpty && !home.isRefreshing })
        await health.check()
        #expect(await shelves.requests.count == before + 2 && health.down.isEmpty)
    }

    /// Back from another app, the phone's Wi-Fi is often still waking: the first question to a server that is fine is lost,
    /// and Play was grey for the 30 seconds until the next. It is asked once more before it counts as away, over plain http
    /// too, whose sign-in is held back until it has answered.
    @Test(arguments: ["https", "http"], [true, false])
    func aServerThatJustAnsweredIsAskedOnceMoreBeforeItIsAway(scheme: String, back: Bool) async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain()))
        await store.add(Account(serverID: "one", serverName: "Home", baseURL: URL(string: "\(scheme)://nas.local:8096")!, userID: "alex",
            userName: "Alex", primaryImageTag: nil), token: "secret")
        let missing = Locked(0)
        let transport = FakeTransport { _ in
            if missing.value > 0 { missing.value -= 1; throw JellyfinError.unreachable }
            return (200, try JSONEncoder().encode(PublicSystemInfo(id: "one", serverName: "Home", version: "12")))
        }
        let clock = RetryClock()
        let accounts = SignedInAccounts(accounts: store, identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"),
            transport: transport, discover: nil, sleep: { try? await clock.sleep($0) })
        await accounts.start()
        let health = ServerHealth(accounts: accounts)
        health.replaceServers(accounts.servers)
        health.setForeground(true)
        defer { health.setForeground(false) }
        await health.check()
        try #require(health.down.isEmpty)

        missing.value = back ? 1 : 2
        let asked = transport.requests.count
        let check = Task { await health.check() }
        try #require(await eventually { await clock.waits == [.seconds(1)] || !health.down.isEmpty })
        #expect(health.down.isEmpty, "grey after one lost answer")
        await clock.tick()
        await check.value
        #expect(health.down == (back ? [] : ["one"]) && transport.requests.count == asked + 2)
        // Away already: one question tells.
        guard !back else { return }
        missing.value = 1
        await health.check()
        #expect(health.down == ["one"] && transport.requests.count == asked + 3)
    }

    private func server(_ id: String) -> SignedInServer {
        .init(id: id, name: id, client: JellyfinClient(baseURL: URL(string: "https://\(id).example.invalid/jellyfin")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "session", userID: "alex",
            transport: FakeTransport { _ in (500, Data()) }))
    }

    private func eventually(_ condition: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return false
    }
}

private actor Probes {
    private var answering: Set<String>
    private var hold: Bool
    private let gate = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private(set) var requests: [URLRequest] = []

    init(answering: Set<String>, hold: Bool = false) {
        self.answering = answering
        self.hold = hold
    }

    func setAnswering(_ ids: Set<String>) { answering = ids }
    func holdNext() { hold = true }
    func resume() { gate.continuation.yield() }

    func fetch(_ request: URLRequest) async -> Bool {
        requests.append(request)
        if hold {
            hold = false
            var waiting = gate.stream.makeAsyncIterator()
            _ = await waiting.next()
        }
        let id = request.url?.host()?.split(separator: ".").first.map(String.init) ?? ""
        return answering.contains(id)
    }
}

private actor RetryClock {
    private(set) var waits: [Duration] = []
    /// The four waits after a server went away, apart from the one every 30 seconds that goes on beside them.
    private(set) var soon: [Int64] = []
    private var wakeSoon: AsyncStream<Void>.Continuation?
    private(set) var cancellations = 0
    private var wake: AsyncStream<Void>.Continuation?

    func sleep(_ duration: Duration) async throws {
        let isSoon = [2, 4, 8, 16].map { Duration.seconds($0) }.contains(duration)
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        if isSoon {
            wakeSoon = continuation
            soon.append(duration.components.seconds)
        } else {
            wake = continuation
            waits.append(duration)
        }
        var waiting = stream.makeAsyncIterator()
        if await waiting.next() == nil, !isSoon { cancellations += 1 }
        try Task.checkCancellation()
    }

    func tick() { wake?.yield() }
    func tickSoon() { wakeSoon?.yield() }
}

private actor Shelves {
    private var failing: Set<String>
    private let outcome: HomeSnapshotBuilder.Outcome
    private(set) var requests: [[String]] = []

    init(failing: Set<String>, as outcome: HomeSnapshotBuilder.Outcome = .unreachable) {
        (self.failing, self.outcome) = (failing, outcome)
    }
    func setFailing(_ ids: Set<String>) { failing = ids }

    func fetch(_ servers: [HomeSnapshotBuilder.Server]) -> [HomeSnapshotBuilder.Result] {
        requests.append(servers.map(\.id))
        return servers.map { server in
            if failing.contains(server.id) { return .init(serverID: server.id, outcome: outcome) }
            var part = HomeSnapshotBuilder.ServerHome()
            part.movies = [BaseItem(id: server.id, name: server.id, serverID: server.id, type: "Movie")]
            return .init(serverID: server.id, outcome: .home(part))
        }
    }
}
