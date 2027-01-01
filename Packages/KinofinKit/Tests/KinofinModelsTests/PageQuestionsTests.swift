import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// Says nothing until it is awake. Unlike what `GatedTransport` holds, its questions can be called off.
private struct Sleeper: HTTPTransport {
    let inner: any HTTPTransport
    let silent = SilentTransport()
    let awake = Locked(false)

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await (awake.value ? inner : silent).send(request)
    }
}

/// What a title's page asks its servers, and how often: what it will show, once.
@MainActor @Suite struct PageQuestionsTests {
    private static func item(_ id: String, _ type: ItemKind, on server: String, extras: Int? = 0) -> BaseItem {
        var item = BaseItem(id: "\(server)-\(id)", name: "The Long Voyage", serverID: server, type: type)
        (item.productionYear, item.providerIDs) = (2024, ["Tmdb": "1"])
        (item.localTrailerCount, item.specialFeatureCount) = (extras.map { _ in 0 }, extras)
        return item
    }
    private static func title(_ copies: BaseItem...) -> MergedItem {
        MergedItem(id: "title", copies: copies.map { ItemCopy(serverID: $0.serverID, item: $0) })
    }
    private nonisolated static func page(_ items: [BaseItem]) throws -> Data {
        let list = try items.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) }
        return try JSONSerialization.data(withJSONObject: ["Items": list, "TotalRecordCount": list.count] as [String: Any])
    }
    /// A server that has `items`, the episodes among them of its one show, and an extra for each title. A search by name finds
    /// the rest.
    private static func server(_ id: String, _ items: [BaseItem]) -> (server: SignedInServer, transport: FakeTransport) {
        let transport = FakeTransport { request in
            let path = request.url!.path
            if let item = items.first(where: { path == "/Items/\($0.id)" }) { return (200, try JSONEncoder().encode(item)) }
            if path.hasSuffix("/SpecialFeatures") {
                return (200, Data(#"[{"Id":"\#(id)-extra","Name":"Making Of","ServerId":"\#(id)","Type":"Video"}]"#.utf8))
            }
            if path.hasSuffix("/LocalTrailers") { return (200, Data("[]".utf8)) }
            let found = request.url?.query()?.contains("searchTerm") == true ? items.filter { $0.type != .episode } : []
            return (200, try page(path.hasSuffix("/Episodes") ? items.filter { $0.type == .episode } : found))
        }
        return (SignedInServer(id: id, name: id == "s1" ? "Bristol" : "Edinburgh", client: JellyfinClient(baseURL: URL(string: "https://\(id).example.com")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"), token: "token", userID: "alex", transport: transport)), transport)
    }

    /// The title, and a search by its name for a second version; of a show its episodes too, and the next one's files.
    @Test func aPageWithoutExtrasAsksForTheTitleAlone() async throws {
        let film = Self.item("film", .movie, on: "s1"), (bristol, asked) = Self.server("s1", [film])
        let page = TitlePageModel(Self.title(film))
        await page.load(servers: [bristol], down: [])
        #expect(page.loaded && page.extras.isEmpty)
        #expect(Set(asked.requests.map { $0.url!.path }) == ["/Items/s1-film", "/Items"] && asked.requests.count == 2)

        var episode = Self.item("episode", .episode, on: "s1")
        (episode.seriesID, episode.parentIndexNumber, episode.indexNumber) = ("s1-show", 1, 1)
        let show = Self.item("show", .series, on: "s1"), (leeds, heard) = Self.server("s1", [show, episode])
        let shown = TitlePageModel(Self.title(show))
        await shown.load(servers: [leeds], down: [])
        let next = TitlePageModel(try #require(shown.next))
        await next.load(servers: [leeds], down: [])
        #expect(heard.requests.map { $0.url!.path }.sorted() == ["/Items", "/Items/s1-episode", "/Items/s1-show", "/Shows/s1-show/Episodes"])
    }

    /// An episode knows its show by name and ID alone. The show's own answer says what to look for on the other
    /// servers, and was then asked for a second time.
    @Test(arguments: [true, false]) func aShowOpenedFromAnEpisodeIsAskedForOnce(searchingHeld: Bool) async throws {
        var episode = Self.item("episode", .episode, on: "s1")
        (episode.seriesID, episode.seriesName) = ("s1-show", "The Long Voyage")
        (episode.parentIndexNumber, episode.indexNumber) = (1, 1)
        let (bristol, asked) = Self.server("s1", [Self.item("show", .series, on: "s1"), episode])
        let (edinburgh, _) = Self.server("s2", [Self.item("show", .series, on: "s2")])
        let show = try #require(PageRules.show(from: Self.title(episode)))
        let page = await PageBuilder.title(
            show, servers: [bristol, edinburgh], down: [], searchingHeld: searchingHeld)
        #expect(page?.merged.copies.map(\.item.id) == ["s1-show", "s2-show"] && page?.episodes.count == 1)
        #expect(
            asked.requests.map { $0.url!.path }.sorted()
                == (searchingHeld ? ["/Items"] : []) + ["/Items/s1-show", "/Shows/s1-show/Episodes"])
    }

    /// Bristol and Edinburgh have the same film, and Edinburgh is asleep.
    private static func filmOnTwo() -> (servers: [SignedInServer], sleeper: Sleeper) {
        var mine = item("film", .movie, on: "s1")
        var theirs = item("film", .movie, on: "s2")
        mine.mediaSources = [MediaSource(id: mine.id, container: "mkv", supportsDirectPlay: true)]
        theirs.mediaSources = [MediaSource(id: theirs.id, container: "mkv", supportsDirectPlay: true)]
        let sleeper = Sleeper(inner: server("s2", [theirs]).transport)
        let slow = SignedInServer(
            id: "s2", name: "Edinburgh",
            client: JellyfinClient(
                baseURL: URL(string: "https://s2.example.com")!,
                identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"), token: "token", userID: "alex",
                transport: sleeper))
        return ([server("s1", [mine]).server, slow], sleeper)
    }

    /// One of a film's servers asleep held its page up for ten seconds, and its Download. They go on with the copy that
    /// came, as Play does. The page asks the other again once that has said who it is, and then waits for its copy.
    @Test func aFilmGoesOnWithoutAServerThatIsAsleep() async throws {
        let (servers, sleeper) = Self.filmOnTwo()
        let title = Self.title(Self.item("film", .movie, on: "s1"), Self.item("film", .movie, on: "s2"))
        let page = TitlePageModel(title)
        await page.load(servers: servers, down: [])
        #expect(page.loaded && page.answeringServers == ["s1"] && page.missed == ["s2"])
        let copy = await TouchDownloads(
            store: DownloadStore(root: try scratchFolder()), defaults: testDefaults(suiteName: "asleep-\(UUID())")!,
            configuration: .ephemeral
        )
        .downloadCopy(of: title, prefer: nil, excluding: [], servers: servers)
        #expect(copy?.serverID == "s1" && sleeper.silent.waitedOut == 0, "nobody waited until its time was up")

        sleeper.awake.value = true
        await page.load(servers: servers, down: [], force: true)
        #expect(page.answeringServers == ["s1", "s2"] && page.missed.isEmpty)
    }

    /// Its tile knows one copy, and the other server is still looking by name when the page has enough: that copy never came
    /// to the page. It is asked for once more, and waited for.
    @Test func aCopyFoundLateStillJoinsItsFilm() async throws {
        let (servers, sleeper) = Self.filmOnTwo()
        let page = TitlePageModel(Self.title(Self.item("film", .movie, on: "s1")))
        await page.load(servers: servers, down: [])
        #expect(page.loaded && page.answeringServers == ["s1"] && page.missed.isEmpty)
        #expect(page.isCutShort && page.silent.isEmpty, "nobody is said to be away: it may not have the film at all")

        sleeper.awake.value = true
        await page.load(servers: servers, down: [], force: true)
        #expect(page.answeringServers == ["s1", "s2"] && !page.isCutShort)
    }

    /// The first server says it has none, so only the second is asked; and one that says nothing is asked, as before.
    @Test func extrasComeFromTheServerThatCountsSome() async throws {
        for count in [2, nil] {
            let (mine, theirs) = (Self.item("film", .movie, on: "s1"), Self.item("film", .movie, on: "s2", extras: count))
            let (bristol, edinburgh) = (Self.server("s1", [mine]), Self.server("s2", [theirs]))
            let page = TitlePageModel(Self.title(mine, theirs))
            await page.load(servers: [bristol.server, edinburgh.server], down: [])
            await waitUntil { !page.extras.isEmpty }
            #expect(page.extras.map(\.id) == ["s2/s2-extra"])
            #expect(!bristol.transport.requests.contains { $0.url!.path.hasSuffix("/SpecialFeatures") })

            // Gone from the server since, they go from the page; away, it says nothing of them.
            await page.load(servers: [bristol.server, edinburgh.server], down: ["s1", "s2"], force: true)
            #expect(page.extras.count == 1)
            let bare = Self.server("s2", [Self.item("film", .movie, on: "s2")])
            await page.load(servers: [bristol.server, bare.server], down: [], force: true)
            #expect(page.extras.isEmpty)
        }
    }

    /// Every page asked each server for its playlists, and a show's page twice.
    @Test func thePlaylistsAreAskedForOnceForEveryTitle() async throws {
        let (clock, names) = (Locked(Date(timeIntervalSince1970: 1_800_000_000)), Locked(["friday": "Friday Films"]))
        let transport = FakeTransport { request in
            let path = request.url!.path.split(separator: "/").map(String.init)
            switch (path[0], request.httpMethod) {
            case ("Playlists", "POST") where path.count == 1:
                names.value["new"] = "Rainy Sunday"
                return (200, Data(#"{"Id":"new"}"#.utf8))
            case ("Playlists", "POST"): names.value[path[1]] = "Saturday Films"
            case ("Items", "DELETE"): names.value[path[1]] = nil
            default: return (200, try Self.page(names.value.map { BaseItem(id: $0.key, name: $0.value, serverID: "s1", type: .playlist) }))
            }
            return (204, Data())
        }
        let server = SignedInServer(id: "s1", name: "Bristol", client: JellyfinClient(baseURL: URL(string: "https://s1.example.com")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"), token: "token", userID: "alex", transport: transport))
        let library = LibraryBrowseModel(defaults: testDefaults(suiteName: "playlists-\(UUID().uuidString)")!, now: { clock.value })
        library.replaceServers([server])
        let film = Self.title(Self.item("film", .movie, on: "s1"))
        /// A page opens: its menu's playlists.
        func rows() async -> [String] {
            await library.loadPlaylistsOnce(failing: [], renewing: true)
            return library.playlistRows(for: film).map(\.title)
        }
        #expect(await rows() == ["Friday Films"])
        names.value["other"] = "Made on the TV"
        clock.value += 299
        #expect(await rows() == ["Friday Films"] && transport.requests.count == 1)
        clock.value += 1
        // A tile that comes into view has them all: Home's spotlight turns by itself, and asked for as long as it stood there.
        await library.loadPlaylistsOnce(failing: [])
        #expect(transport.requests.count == 1)
        #expect(await rows() == ["Friday Films", "Made on the TV"] && transport.requests.count == 2)

        // Made, renamed and deleted here, each is right in the next page's menu.
        #expect(await library.createPlaylist(named: "Rainy Sunday", with: film, failing: []))
        #expect(library.playlistRows(for: film).map(\.title) == ["Friday Films", "Made on the TV", "Rainy Sunday"])
        #expect(await library.rename(try #require(library.playlists.first { $0.item.id == "friday" }), to: "Saturday Films", failing: []))
        #expect(await library.delete(try #require(library.playlists.first { $0.item.id == "other" }), failing: []))
        #expect(await rows() == ["Rainy Sunday", "Saturday Films"])
        // Each of the three changes, and the lists asked for after it, which nobody waited for.
        await waitUntil { transport.requests.count == 8 }

        // The next person is offered none of them, before their own have come.
        library.replaceServers([SignedInServer(id: "s1", name: "Bristol", client: JellyfinClient(baseURL: URL(string: "https://s1.example.com")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"), token: "token", userID: "robin", transport: transport))])
        #expect(library.playlistRows(for: film).isEmpty)
        let before = transport.requests.count
        #expect(await rows().count == 2 && transport.requests.count == before + 1)
    }

    /// Making, renaming and deleting a playlist waited for every server's lists: with one asleep the page of a deleted
    /// one stayed open for ten seconds. The list says at once what the playlist's own server has done.
    @Test func aPlaylistsChangeWaitsForNoOtherServer() async throws {
        let lists = try Self.page([BaseItem(id: "friday", name: "Friday Films", serverID: "s1", type: .playlist)])
        let bristol = FakeTransport { request in
            guard request.httpMethod == "POST", request.url!.path == "/Playlists" else { return (200, lists) }
            return (200, Data(#"{"Id":"weekends"}"#.utf8))
        }
        let library = LibraryBrowseModel(defaults: testDefaults(suiteName: "playlists-\(UUID().uuidString)")!)
        library.replaceServers(
            [("s1", bristol as any HTTPTransport), ("s2", SilentTransport())].map { id, transport in
                SignedInServer(
                    id: id, name: id,
                    client: JellyfinClient(
                        baseURL: URL(string: "https://\(id).example.com")!,
                        identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"), token: "token",
                        userID: "alex", transport: transport))
            })
        let film = Self.title(Self.item("film", .movie, on: "s1"), Self.item("film", .movie, on: "s2"))
        func names() -> [String] { library.playlists.map(\.item.name) }
        await library.loadPlaylists(failing: ["s2"])
        #expect(names() == ["Friday Films"])

        let began = ContinuousClock.now
        #expect(await library.createPlaylist(named: "Long Weekends", with: film, failing: []))
        #expect(names() == ["Friday Films", "Long Weekends"])
        #expect(await library.rename(try #require(library.playlists.first), to: "Slow Sundays", failing: []))
        #expect(names() == ["Long Weekends", "Slow Sundays"])
        #expect(await library.delete(try #require(library.playlists.last), failing: []))
        #expect(names() == ["Long Weekends"])
        #expect(ContinuousClock.now - began < .seconds(8), "a change waited for the server that is asleep")
    }

    /// Bristol has Friday Films, Edinburgh Rainy Sunday, and both have the film.
    @MainActor private final class TwoServers {
        let clock = Locked(Date(timeIntervalSince1970: 1_800_000_000))
        /// Edinburgh gives no answer.
        let silent = Locked(false)
        let asked = Locked(["s1": 0, "s2": 0])
        let bristol: GatedTransport
        let library: LibraryBrowseModel
        private let film = PageQuestionsTests.title(PageQuestionsTests.item("film", .movie, on: "s1"), PageQuestionsTests.item("film", .movie, on: "s2"))
        var rows: [String] { library.playlistRows(for: film).map(\.title) }

        init() {
            bristol = GatedTransport(FakeTransport { [asked] request in
                asked.value["s1", default: 0] += 1
                let theirs = request.value(forHTTPHeaderField: "Authorization")?.contains("robin") == true
                return (200, try PageQuestionsTests.page([BaseItem(id: "p", name: theirs ? "Late Shows" : "Friday Films", serverID: "s1", type: .playlist)]))
            })
            library = LibraryBrowseModel(defaults: testDefaults(suiteName: "playlists-\(UUID().uuidString)")!, now: { [clock] in clock.value })
            use("alex")
        }
        func use(_ person: String) {
            let edinburgh = FakeTransport { [silent, asked] _ in
                asked.value["s2", default: 0] += 1
                return silent.value ? (500, Data()) : (200, try PageQuestionsTests.page([BaseItem(id: "p", name: "Rainy Sunday", serverID: "s2", type: .playlist)]))
            }
            library.replaceServers([("s1", bristol as any HTTPTransport), ("s2", edinburgh)].map { id, transport in
                SignedInServer(id: id, name: id, client: JellyfinClient(baseURL: URL(string: "https://\(id).example.com")!,
                    identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"), token: person, userID: person, transport: transport))
            })
        }
        /// The page is open, and `away` are the servers that haven't answered, or do no longer.
        func page(away: Set<String> = []) async { await library.loadPlaylistsOnce(failing: away, renewing: true) }
    }

    /// Edinburgh says who it is a moment after the launch, or comes back with the page open. Within half a minute of the last
    /// question it was turned away, and nothing asked it after that.
    @Test func aServerThatIsBackBringsItsPlaylistsAtOnce() async {
        let two = TwoServers()
        await two.library.loadPlaylistsOnce(failing: ["s2"])
        two.clock.value += 40
        await two.page(away: ["s2"])
        #expect(two.rows == ["Friday Films"] && two.asked.value == ["s1": 1, "s2": 0], "nothing new to be had while it is away")
        await two.page()
        two.clock.value += 3
        await two.page()
        #expect(two.rows == ["Friday Films", "Rainy Sunday"] && two.asked.value == ["s1": 2, "s2": 1])

        // Asked for nothing, it is asked again after half a minute; known to be away since, as soon as it is back.
        two.clock.value += GridRules.freshFor
        two.silent.value = true
        for _ in 0..<2 { await two.page() }
        #expect(two.rows == ["Friday Films", "Rainy Sunday"] && two.asked.value["s2"] == 2)
        await two.page(away: ["s2"])
        two.silent.value = false
        await two.page()
        await two.page()
        #expect(two.asked.value["s2"] == 3)
    }

    /// The answer comes while the question that left it out is still under way. One that asks them all is enough for every tile.
    /// And the next person's page doesn't wait for the last one's.
    @Test func aQuestionUnderWayKeepsNoServerOut() async {
        let two = TwoServers()
        two.bristol.hold { _ in true }
        let tile = Task { await two.library.loadPlaylistsOnce(failing: ["s2"]) }
        await two.bristol.untilHeld()
        let page = Task { await two.page() }, another = Task { await two.page() }
        let tiles = Task { await two.library.loadPlaylistsOnce(failing: []) }
        await two.bristol.untilHeld(2)
        two.bristol.open()
        for task in [tile, page, another, tiles] { await task.value }
        #expect(two.rows == ["Friday Films", "Rainy Sunday"] && two.asked.value == ["s1": 2, "s2": 1])

        two.clock.value += GridRules.freshFor
        two.bristol.hold { $0.value(forHTTPHeaderField: "Authorization")?.contains("alex") == true }
        let last = Task { await two.page() }
        await two.bristol.untilHeld()
        two.use("robin")
        let next = Task { await two.page() }
        await waitUntil { two.rows == ["Late Shows", "Rainy Sunday"] }
        two.bristol.open()
        for task in [last, next] { await task.value }
        #expect(two.rows == ["Late Shows", "Rainy Sunday"])
    }
}
