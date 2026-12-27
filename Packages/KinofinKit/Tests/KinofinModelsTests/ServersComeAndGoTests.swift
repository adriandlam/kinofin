import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// A server that is back, or no longer in use, by the time what was asked before has its answer.
@MainActor @Suite final class ServersComeAndGoTests {
    private let folder = temporaryDirectory()
    deinit { try? FileManager.default.removeItem(at: folder) }
    private var cache: HomeCache { HomeCache(file: folder.appending(path: "home.json")) }

    private func server(_ id: String, _ transport: any HTTPTransport, user: String = "alex") -> SignedInServer {
        SignedInServer(
            id: id, name: id,
            client: JellyfinClient(
                baseURL: URL(string: "https://\(id).example.com")!,
                identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "t", userID: user,
                transport: transport))
    }
    private nonisolated static func list(_ names: [String], _ type: String, on server: String) -> (Int, Data) {
        let items = names.map { name in
            #"{"Id":"\#(name)","Name":"\#(name)","Type":"\#(type)","ServerId":"\#(server)","ProviderIds":{"Tmdb":"\#(name)"}}"#
        }
        return (200, Data(#"{"Items":[\#(items.joined(separator: ","))],"TotalRecordCount":\#(names.count)}"#.utf8))
    }

    /// A page asks its servers once more when one is there after all. One that Switch User took away counted as there, as it
    /// isn't failing, and the last person's page asked the next person's servers for its title.
    @Test func aServerNoLongerInUseIsNotThere() async throws {
        let gate = GatedTransport(FakeTransport { _ in (200, Data()) })
        let health = ServerHealth(fetch: { (try? await gate.send($0)) != nil })
        let home = HomeModel(
            cache: cache, health: health,
            fetch: { servers in servers.map { .init(serverID: $0.id, outcome: .home(HomeSnapshotBuilder.ServerHome())) }
            })
        let (bristol, leeds) = (server("bristol", gate), server("leeds", gate))
        await home.replaceServers([bristol])
        health.setForeground(true)
        defer { health.setForeground(false) }
        await health.check()
        #expect(await home.findOut(["bristol"]))
        #expect(await !home.findOut(["leeds"]))
        #expect(await home.findOut(["bristol", "leeds"]))

        gate.hold { $0.url?.host() == "bristol.example.com" }
        let asking = Task { await home.findOut(["bristol"]) }
        await gate.untilHeld()
        await home.replaceServers([leeds])
        gate.open()
        #expect(await !asking.value, "it went while it was being checked")
    }

    /// Alex's page is open at Switch User. A server that was away leaves with him, and one that isn't failing any more reads
    /// as one that is back: the page asked Robin's servers for Alex's film. A server Alex adds is still asked.
    @Test func aPageAsksNobodyElsesServers() async throws {
        let transport = FakeTransport { request in
            Self.list(["Low Tide"], "Movie", on: request.url?.host() == "bristol.example.com" ? "bristol" : "leeds")
        }
        func servers(_ user: String, _ ids: String...) -> [SignedInServer] {
            ids.map { server($0, transport, user: user) }
        }
        var film = BaseItem(id: "film", name: "Low Tide", serverID: "bristol", type: .movie)
        film.providerIDs = ["Tmdb": "Low Tide"]
        let page = TitlePageModel(MergedItem(serverID: "bristol", item: film))
        #expect(page.isFor(servers("alex", "bristol")) && page.isFor(servers("robin", "leeds")), "nobody has asked")
        await page.load(servers: servers("alex", "bristol"), down: [])
        var asked = transport.requests.count
        #expect(asked > 0)
        #expect(page.isFor(servers("alex", "leeds", "bristol")) && !page.isFor(servers("robin", "bristol", "leeds")))
        await page.load(servers: servers("robin", "bristol", "leeds"), down: [], force: true)
        #expect(transport.requests.count == asked)
        await page.load(servers: servers("alex", "bristol", "leeds"), down: [], force: true)
        asked = transport.requests.count { $0.url?.host() == "leeds.example.com" }
        #expect(asked > 0)
    }

    /// A list knows which servers gave it no answer though nothing said that they were away: its page finds out about those,
    /// and asks once more. One was back before the other's list was in, and stayed out until the next visit.
    @Test func aListKnowsWhoGaveItNoAnswer() async throws {
        let silent = Locked<Set<String>>(["leeds"])
        let transport = FakeTransport { request in
            let id = request.url?.host() == "bristol.example.com" ? "bristol" : "leeds"
            if silent.value.contains(id) { throw JellyfinError.unreachable }
            return Self.list([id == "bristol" ? "Low Tide" : "Glass Coast"], "Movie", on: id)
        }
        let servers = [server("bristol", transport), server("leeds", transport)]
        let grid = LibraryGridModel(
            kind: .movies, defaults: try #require(testDefaults(suiteName: "come-and-go-\(UUID())")), cache: cache)
        await grid.load(servers: servers, failing: [])
        #expect(grid.items.map(\.title) == ["Low Tide"] && grid.missed == ["leeds"])
        // Known to be away, there is nothing to find out.
        await grid.load(servers: servers, failing: ["leeds"], force: true)
        #expect(grid.missed.isEmpty)
        silent.value = ["bristol", "leeds"]
        await grid.load(servers: servers, failing: [], force: true)
        #expect(grid.failed && grid.missed == ["bristol", "leeds"])
        silent.value = []
        await grid.load(servers: servers, failing: [], force: true)
        #expect(grid.items.count == 2 && grid.missed.isEmpty)
    }

    /// A list that is being asked for without a server that was away: the server is back before another has answered, and the
    /// page asks again for its sake. That was taken for the same question, and its titles stayed out until the next visit.
    @Test(arguments: [true, false]) func aServerThatIsBackJoinsTheListUnderWay(isBack: Bool) async throws {
        let transport = FakeTransport { request in
            let id = request.url?.host() == "bristol.example.com" ? "bristol" : "leeds"
            return Self.list([id == "bristol" ? "Low Tide" : "Glass Coast"], "Movie", on: id)
        }
        func asked(_ id: String) -> Int {
            transport.requests.count { $0.url?.host() == "\(id).example.com" && $0.url?.path == "/Items" }
        }
        let gate = GatedTransport(transport)
        let servers = [server("bristol", gate), server("leeds", gate)]
        let grid = LibraryGridModel(
            kind: .movies, defaults: try #require(testDefaults(suiteName: "come-and-go-\(UUID())")), cache: cache)
        gate.hold { $0.url?.host() == "bristol.example.com" }
        // The other way round, a server lost meanwhile, there is nothing more to ask.
        let first = Task { await grid.load(servers: servers, failing: isBack ? ["leeds"] : []) }
        await gate.untilHeld()
        // Two ask: the page, and what Trakt's lists are matched with. Each goes by what is there when it comes back.
        let more = (1...2).map { _ in
            Task {
                await grid.load(servers: servers, failing: isBack ? [] : ["leeds"])
                return grid.items.map(\.title).sorted()
            }
        }
        for _ in 0..<50 { await Task.yield() }
        gate.open()
        await first.value
        for load in more { #expect(await load.value == ["Glass Coast", "Low Tide"]) }
        #expect(!grid.loading && !grid.partial)
        #expect(asked("leeds") == 1 && asked("bristol") == (isBack ? 2 : 1))
    }

    /// Nor does that second question go to anybody once Switch User has come: the servers it was given are the last person's.
    @Test func aListOfSomebodyElsesIsNotAskedForAgain() async throws {
        let transport = FakeTransport { _ in Self.list([], "Movie", on: "leeds") }
        let gate = GatedTransport(transport)
        let servers = [server("bristol", gate), server("leeds", gate)]
        let grid = LibraryGridModel(
            kind: .movies, defaults: try #require(testDefaults(suiteName: "come-and-go-\(UUID())")), cache: cache)
        gate.hold { _ in true }
        let first = Task { await grid.load(servers: servers, failing: ["leeds"]) }
        await gate.untilHeld()
        let second = Task { await grid.load(servers: servers, failing: []) }
        for _ in 0..<50 { await Task.yield() }
        grid.invalidate(forget: true)
        gate.open()
        await first.value
        await second.value
        #expect(!transport.requests.contains { $0.url?.host() == "leeds.example.com" } && !grid.loaded)
    }

    /// With a library hidden, Explore's genres are those of the other libraries. A server whose libraries didn't come was
    /// asked for none, which counted as its answer: its genres were missing for an hour. What is known stays meanwhile.
    @Test func theGenresOfAServerAreAskedForOnceItsLibrariesCome() async throws {
        let asked = Locked(0)
        let refused = Locked<Set<String>>(["/UserViews"])
        let bristol = FakeTransport { request in
            switch request.url?.path {
            case "/UserViews": Self.list(["private", "films"], "CollectionFolder", on: "bristol")
            case "/Genres": Self.list(["History"], "Genre", on: "bristol")
            default: Self.list([], "Movie", on: "bristol")
            }
        }
        let leeds = FakeTransport { request in
            let path = request.url?.path ?? ""
            asked.value += 1
            if refused.value.contains(path) { return (500, Data()) }
            return path == "/UserViews"
                ? Self.list(["films"], "CollectionFolder", on: "leeds") : Self.list(["Western"], "Genre", on: "leeds")
        }
        let model = TouchBrowsePreferences(
            defaults: try #require(testDefaults(suiteName: "come-and-go-\(UUID())")), cache: cache)
        let clock = Locked(Date(timeIntervalSince1970: 1_800_000_000))
        model.now = { clock.value }
        model.select("Alex")
        model.setLibrary(LibraryID(server: "bristol", item: "private"), shown: false)
        /// A new Home, and how much it asks Leeds.
        func home() async -> Int {
            asked.value = 0
            await model.loadVisibility(servers: [server("bristol", bristol), server("leeds", leeds)], skipping: [])
            return asked.value
        }
        #expect(await home() == 1 && model.visibleGenres == ["History"])
        refused.value = []
        #expect(await home() == 2 && model.visibleGenres == ["History", "Western"])
        #expect(await home() == 0)
        clock.value += 3_600
        refused.value = ["/Genres"]
        #expect(await home() == 2 && model.visibleGenres == ["History", "Western"])
        refused.value = []
        #expect(await home() == 2)
        #expect(await home() == 0)
    }
}
