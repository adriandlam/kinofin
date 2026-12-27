import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// The Mac's launch: a list it saved in the last day does until its page is opened, unless Home has just named something
/// that list lacks.
@MainActor @Suite struct LaunchListsTests {
    private static func film(_ id: String, on server: String = "s1", added: Double = 0) -> BaseItem {
        var film = BaseItem(id: "\(server)-\(id)", name: "Title \(id)", serverID: server, type: .movie)
        (film.productionYear, film.providerIDs, film.genres) = (2021, ["Tmdb": id], ["Drama"])
        // Without one Explore looks for its genre's picture among the shows.
        film.backdropImageTags = ["b"]
        film.dateCreated = Date(timeIntervalSince1970: added)
        return film
    }
    private static func titles(_ copies: BaseItem...) -> [MergedItem] {
        LibraryMerger.merge([copies.map { ItemCopy(serverID: $0.serverID, item: $0) }])
    }

    /// The servers, what this Mac keeps between two launches, and the clock.
    @MainActor private final class Mac {
        let films = Locked(["s1": (0..<5).map { film("\($0)", added: Double($0)) }, "s2": [film("0", on: "s2")]])
        let asked = Locked<[String]>([])
        let clock = Locked(Date(timeIntervalSince1970: 1_800_000_000))
        let folder: URL
        let defaults: UserDefaults
        init() throws {
            folder = try scratchFolder()
            defaults = try #require(testDefaults(suiteName: "launch-lists-\(UUID().uuidString)"))
        }
        deinit { try? FileManager.default.removeItem(at: folder) }

        /// `asked`: "list", or the path of anything else but the libraries.
        func server(_ id: String = "s1", user: String = "alex", behind gate: (FakeTransport) -> any HTTPTransport = { $0 }) -> SignedInServer {
            let transport = FakeTransport { [films, asked] request in
                let path = request.url!.path
                var library = BaseItem(id: "\(id)-movies", name: "Movies", serverID: id, type: .collectionFolder)
                library.collectionType = .movies
                if path != "/UserViews" { asked.value.append(path == "/Items" ? "list" : path) }
                let items = switch path {
                case "/UserViews": [library]
                case "/Genres": [BaseItem(id: "drama", name: "Drama", serverID: id, type: "Genre")]
                case "/Movies/Recommendations": [BaseItem]()
                default: films.value[id] ?? []
                }
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                let list = try items.map { try JSONSerialization.jsonObject(with: encoder.encode($0)) }
                if path == "/Movies/Recommendations" { return (200, Data("[]".utf8)) }
                return (200, try JSONSerialization.data(withJSONObject: ["Items": list, "TotalRecordCount": list.count] as [String: Any]))
            }
            return SignedInServer(id: id, name: id, client: JellyfinClient(baseURL: URL(string: "https://\(id).example.com")!,
                identity: ClientIdentity(deviceID: "mac", deviceName: "Mac"), token: "token", userID: user, transport: gate(transport)))
        }
        /// The app opens: nothing is held in memory.
        func launch() -> (movies: LibraryGridModel, explore: ExploreLibraryModel) {
            asked.value = []
            let now: @Sendable () -> Date = { [clock] in clock.value }
            let cache = HomeCache(file: folder.appending(path: "home.json"))
            return (LibraryGridModel(kind: .movies, defaults: defaults, cache: cache, now: now), ExploreLibraryModel(now: now))
        }
        /// It was open before, and saved the list as the servers had it.
        func openedBefore(_ servers: [SignedInServer]) async {
            let movies = launch().movies
            await movies.load(servers: servers, failing: [])
            await movies.saved()
        }
    }

    @Test func aListSavedTodayDoesUntilItsPageIsOpened() async throws {
        let mac = try Mac(), servers = [mac.server()]
        await mac.openedBefore(servers)
        mac.clock.value += 3600
        let movies = mac.launch().movies
        await movies.load(servers: servers, failing: [], holding: Self.titles(Self.film("4"), Self.film("3")))
        #expect(mac.asked.value.isEmpty && movies.loaded && movies.isSaved && movies.all.count == 5)

        // Opened, it asks: once.
        mac.films.value["s1"]?.append(Self.film("5", added: 5))
        await movies.load(servers: servers, failing: [])
        await movies.load(servers: servers, failing: [])
        #expect(mac.asked.value == ["list"] && !movies.isSaved && movies.all.count == 6)
    }

    @Test func aListThatLacksWhatHomeNamesIsAskedFor() async throws {
        let mac = try Mac(), servers = [mac.server(), mac.server("s2")]
        await mac.openedBefore(servers)
        // A film added since; and one that is new on the second server only.
        for new in [Self.film("5"), Self.film("1", on: "s2")] {
            mac.films.value[new.serverID]?.append(new)
            let movies = mac.launch().movies
            await movies.load(servers: servers, failing: [], holding: Self.titles(Self.film("4"), new))
            #expect(mac.asked.value == ["list", "list"])
            #expect(movies.all.contains { $0.copies.contains { $0.item.id == new.id } })
            await movies.saved()
        }
    }

    /// Nothing saved, over a day old, in another order, or another person's: the launch asks, as it did.
    @Test func onlyThisPersonsListOfTheLastDayWillDo() async throws {
        func asks(_ change: (Mac) -> Void = { _ in }, saved: Bool = true, user: String = "alex") async throws -> (Bool, Int) {
            let mac = try Mac()
            if saved { await mac.openedBefore([mac.server()]) }
            change(mac)
            let movies = mac.launch().movies
            await movies.load(servers: [mac.server(user: user)], failing: [], holding: [])
            return (mac.asked.value == ["list"], movies.all.count)
        }
        #expect(try await asks() == (false, 5))
        #expect(try await asks(saved: false) == (true, 5))
        #expect(try await asks { $0.clock.value += 86_400 } == (true, 5))
        #expect(try await asks { $0.launch().movies.choice.sort = .title } == (true, 5))
        #expect(try await asks({ $0.films.value["s1"] = [] }, user: "robin") == (true, 0))
    }

    /// A film watched or marked here is on its server, and in the list saved before it stood as it was: with the filter on
    /// Unwatched it was still there after a relaunch.
    @Test func aListOlderThanWhatWasWatchedHereIsAskedFor() async throws {
        let mac = try Mac(), servers = [mac.server()]
        await mac.openedBefore(servers)
        /// The app opens a minute later; whether it asked.
        func opens(_ change: (LibraryGridModel) async -> Void = { _ in }) async -> Bool {
            mac.clock.value += 60
            let movies = mac.launch().movies
            await movies.load(servers: servers, failing: [], holding: [])
            let asked = !mac.asked.value.isEmpty
            await change(movies)
            await movies.saved()
            return asked
        }
        #expect(await !opens { $0.outdate() })
        #expect(await opens())
        #expect(await !opens(), "asked for since, it has it")

        // Told twice, before its page was opened and while the answer was on its way: that one may be without it.
        var gate: GatedTransport?
        let slow = [mac.server { gate = GatedTransport($0); return gate! }]
        #expect(await !opens { movies in
            movies.outdate()
            gate?.hold { $0.url!.path == "/Items" }
            mac.clock.value += 1
            let opening = Task { await movies.load(servers: slow, failing: []) }
            await gate?.untilHeld()
            mac.clock.value += 1
            movies.outdate()
            mac.clock.value += 1
            gate?.open()
            await opening.value
        })
        #expect(await opens())
    }

    /// Explore keeps its own small questions at the launch, and is cut from the saved list. Opened, it asks for the list,
    /// and shows a film added since.
    @Test func exploreIsCutFromTheSavedListUntilItIsOpened() async throws {
        let mac = try Mac(), servers = [mac.server()]
        await mac.openedBefore(servers)
        let (movies, explore) = mac.launch()
        await movies.load(servers: servers, failing: [], holding: [])
        await explore.load(servers: servers, failing: [], movies: movies, holding: [])
        for _ in 0..<50 { await Task.yield() }
        #expect(mac.asked.value.contains("/Genres") && !mac.asked.value.contains("list"))
        #expect(explore.genres?.map(\.name) == ["Drama"] && explore.decades.first?.items.count == 5)

        mac.films.value["s1"]?.append(Self.film("5", added: 5))
        mac.asked.value = []
        await explore.load(servers: servers, failing: [], movies: movies)
        #expect(mac.asked.value == ["list"], "a list, and none of its own questions again")
        #expect(explore.decades.first?.items.first?.title == "Title 5")
        await explore.load(servers: servers, failing: [], movies: movies)
        #expect(mac.asked.value == ["list"])

        // Opened later than its own answers last, it asks for them too, and still follows the list.
        await movies.saved()
        let (list, later) = mac.launch()
        await list.load(servers: servers, failing: [], holding: [])
        await later.load(servers: servers, failing: [], movies: list, holding: [])
        mac.films.value["s1"]?.append(Self.film("6", added: 6))
        mac.clock.value += GridRules.freshFor
        await later.load(servers: servers, failing: [], movies: list)
        #expect(later.decades.first?.items.first?.title == "Title 6")
    }

    /// The iPhone's page: its shelves are up while the servers' films are still on their way, and follow them. Its own
    /// questions go out once, with a server away too.
    @Test(arguments: [[], ["s2"]] as [Set<String>])
    func onIPhoneExploreShowsBeforeTheServersFilmsAreIn(away: Set<String>) async throws {
        let mac = try Mac()
        var gate: GatedTransport?
        await mac.openedBefore([mac.server(), mac.server("s2")])
        let slow = mac.server {
            gate = GatedTransport($0)
            return gate!
        }
        let servers = [slow, mac.server("s2")]
        let (movies, explore) = mac.launch()
        mac.films.value["s1"]?.append(Self.film("5", added: 5))
        gate?.hold { $0.url!.path == "/Items" }
        let opening = Task {
            await explore.load(servers: servers, failing: away, movies: movies, holding: [])
            await explore.renew(from: movies, servers: servers, failing: away)
        }
        await gate?.untilHeld()
        #expect(explore.genres?.map(\.name) == ["Drama"] && explore.decades.first?.items.count == 5)
        gate?.open()
        await opening.value
        #expect(explore.decades.first?.items.first?.title == "Title 5")
        #expect(mac.asked.value.count { $0 == "/Genres" } == 2 - away.count)
        await explore.renew(from: movies, servers: servers, failing: away)
        #expect(mac.asked.value.count { $0 == "list" } == 2 - away.count, "once each")
    }
}
