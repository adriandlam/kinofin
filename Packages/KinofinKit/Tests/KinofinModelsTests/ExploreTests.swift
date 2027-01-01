import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Synchronization
import Testing

private func exploreMovie(_ id: String, _ year: Int, genres: [String] = [], backdrop: Bool = false, added: TimeInterval = 0,
    server: String = "s1") -> BaseItem {
    var item = BaseItem(id: id, name: "Title \(id)", serverID: server, type: "Movie")
    item.productionYear = year; item.genres = genres; item.providerIDs = ["Tmdb": id]
    item.dateCreated = Date(timeIntervalSince1970: added)
    if backdrop { item.backdropImageTags = ["b"] }
    return item
}
private func merged(_ item: BaseItem) -> MergedItem { MergedItem(id: "tmdb:\(item.id)", copies: [ItemCopy(serverID: item.serverID, item: item)]) }
private func encoded(_ items: [BaseItem]) throws -> Any {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    return try items.map { try JSONSerialization.jsonObject(with: encoder.encode($0)) }
}
private func recommendations(_ rows: [(String, [BaseItem])]) throws -> [Recommendation] {
    let json = try rows.map { title, items in
        ["BaselineItemName": title, "RecommendationType": "SimilarToRecentlyPlayed", "Items": try encoded(items)] as [String: Any]
    }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode([Recommendation].self, from: JSONSerialization.data(withJSONObject: json))
}
/// `genresDown`: its genres don't answer. `through`: what its requests pass through (a gate, a count).
private func exploreServer(_ id: String = "s1", movies: [BaseItem], inFolder: Bool = false, genres: [String], because: [(String, [BaseItem])],
    genresDown: @escaping @Sendable () -> Bool = { false }, through: (FakeTransport) -> any HTTPTransport = { $0 }) throws
    -> SignedInServer {
    let page = try JSONSerialization.data(withJSONObject: ["Items": try encoded(movies), "TotalRecordCount": movies.count])
    let genrePage = try JSONSerialization.data(withJSONObject: [
        "Items": try encoded(genres.map { BaseItem(id: $0, name: $0, serverID: id, type: "Genre") }), "TotalRecordCount": genres.count])
    let rows = try JSONSerialization.data(withJSONObject: try because.map { title, items in
        ["BaselineItemName": title, "RecommendationType": "SimilarToRecentlyPlayed", "Items": try encoded(items)] as [String: Any]
    })
    var folder = BaseItem(id: "\(id)-movies", name: "Movies", serverID: id, type: "CollectionFolder")
    folder.collectionType = "movies"
    let views = try JSONSerialization.data(withJSONObject: ["Items": try encoded([folder]), "TotalRecordCount": 1])
    // `inFolder`: the library's top level is one folder, and the movies are found only by looking through it.
    let top = try JSONSerialization.data(withJSONObject: [
        "Items": try encoded([BaseItem(id: "\(id)-box", name: "Box", serverID: id, type: "Folder")]), "TotalRecordCount": 1])
    let transport = FakeTransport { request in
        switch request.url?.path {
        case "/UserViews": (200, views)
        case "/Genres": genresDown() ? (500, Data()) : (200, genrePage)
        case "/Movies/Recommendations": (200, rows)
        case "/Items": (200, inFolder && request.url?.query?.contains("recursive=false") == true ? top : page)
        default: (404, Data())
        }
    }
    return SignedInServer(id: id, name: id, client: JellyfinClient(baseURL: URL(string: "https://\(id).example.com")!,
        identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "token-\(id)", userID: "alex", transport: through(transport)))
}
private func exploreCache() -> HomeCache {
    HomeCache(file: FileManager.default.temporaryDirectory.appending(path: "explore-\(UUID().uuidString)/home.json"))
}
private func exploreDefaults() -> UserDefaults {
    let name = "explore-\(UUID().uuidString)"
    let defaults = testDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

@Suite struct ExploreRulesTests {
    @Test func decadesAreNewestFirstWithFiveTitlesOrMoreEachInTheListsOrder() {
        let movies = (0..<6).map { merged(exploreMovie("a\($0)", 2001 + $0)) } + (0..<4).map { merged(exploreMovie("c\($0)", 1995 + $0)) }
            + (0..<5).map { merged(exploreMovie("d\($0)", 2020 + $0)) }
        let decades = ExploreRules.decades(movies)
        #expect(decades.map(\.start) == [2020, 2000] && decades.map(\.label) == ["2020s", "2000s"])
        #expect(decades[1].items.map(\.id) == (0..<6).map { "tmdb:a\($0)" })
    }

    @Test func aGenreTileShowsItsNewestTitleWithABackdrop() {
        let tiles = ExploreRules.tiles(["Crime", "Music"], titles: [merged(exploreMovie("y", 2021, genres: ["crime"])),
            merged(exploreMovie("x", 2020, genres: ["Crime"], backdrop: true))])
        #expect(tiles.map(\.name) == ["Crime", "Music"] && tiles[0].art?.id == "tmdb:x" && tiles[1].art == nil)
    }

    @Test func twoGenresShowTwoTitlesWhereThereAreTwo() {
        let both = merged(exploreMovie("both", 2023, genres: ["Animation", "Comedy"], backdrop: true))
        let comedy = merged(exploreMovie("comedy", 2020, genres: ["Comedy"], backdrop: true))
        let names = ["Animation", "Comedy", "Family"]
        #expect(ExploreRules.tiles(names, titles: [both, comedy]).map(\.art?.id) == ["tmdb:both", "tmdb:comedy", nil])
        #expect(ExploreRules.tiles(names, titles: [both]).map(\.art?.id) == ["tmdb:both", "tmdb:both", nil])
        // The one with a choice leaves the other its only picture, whichever comes first.
        #expect(ExploreRules.tiles(["Comedy", "Animation"], titles: [both, comedy]).map(\.art?.id) == ["tmdb:comedy", "tmdb:both"])
    }

    /// The server that suggests a film knows its own copy only; the other's says it was watched.
    @Test func aSuggestedFilmWatchedOnTheOtherServerHasItsTick() throws {
        let one = try recommendations([("Low Tide", [exploreMovie("1", 2001)])])
        var watched = exploreMovie("1", 2001, server: "s2")
        watched.userData = UserData(played: true)
        let held = LibraryMerger.merge([[ItemCopy(serverID: "s1", item: exploreMovie("1", 2001))], [ItemCopy(serverID: "s2", item: watched)]])
        #expect(ExploreRules.because([("s1", one)], order: ["s1", "s2"], movies: held)[0].items[0].isPlayed)
    }

    @Test func aTitleTwoServersSuggestIsOneShelfAndThereAreAtMostTwo() throws {
        let one = try recommendations([("Low Tide", [exploreMovie("1", 2001)]), ("North Light", [exploreMovie("2", 2002)]),
            ("Glass Coast", [exploreMovie("3", 2003)])])
        let two = try recommendations([("Low Tide", [exploreMovie("1", 2001, server: "s2"), exploreMovie("4", 2004, server: "s2")])])
        let rows = ExploreRules.because([("s1", one), ("s2", two)], order: ["s1", "s2"])
        #expect(rows.map(\.title) == ["Low Tide", "North Light"])
        #expect(rows[0].items.count == 2 && rows[0].items.first { $0.id == "tmdb:1" }?.copies.count == 2)
    }

    @Test func decadesAndBecauseShelvesTakeTurnsAsOnTheMac() {
        #expect(ExploreRules.interleave(["2020s", "2010s", "2000s"], ["Low Tide"]) == ["2020s", "Low Tide", "2010s", "2000s"])
        #expect(ExploreRules.interleave([], ["Low Tide", "North Light"]) == ["Low Tide", "North Light"])
    }
}

@Suite struct ExplorePresentationTests {
    private let decades = [ExploreRules.Decade(label: "2020s", start: 2020, items: [merged(exploreMovie("a", 2021))]),
        ExploreRules.Decade(label: "2010s", start: 2010, items: [merged(exploreMovie("b", 2011))])]
    private let because = [ExploreRules.Because(title: "Low Tide", items: [merged(exploreMovie("c", 2019))])]

    @Test func theGenresComeFirstThenADecadeAndABecauseInTurnTitledAsTheirPages() {
        let values = ExplorePresentation(genres: [ExploreRules.GenreTile(name: "Drama", art: nil)], decades: decades, because: because,
            failed: false, allServersDown: false, servers: [], down: [])
        #expect(values.state == .ready && values.genres.map(\.name) == ["Drama"])
        #expect(values.shelves.map(\.title) == ["From the 2020s", "Because You Watched Low Tide", "From the 2010s"])
        #expect(values.shelves.map(\.kind) == [.decade(2020), .because("Low Tide"), .decade(2010)])
        let page = ExplorePresentation.becausePage(because[0], servers: [])
        #expect(page.title == "Low Tide" && ExplorePresentation.becauseSubtitle == "Because You Watched" && page.tiles?.map(\.title) == ["Title c"] && page.tiles?.first?.detail == "2019")
    }

    @Test func itLoadsInPlaceIsEmptyWithNothingAndSaysWhenTheServersCantBeReached() {
        #expect(ExplorePresentation(genres: nil, decades: [], because: [], failed: false, allServersDown: false, servers: [], down: []).state == .loading)
        #expect(ExplorePresentation(genres: [], decades: [], because: [], failed: false, allServersDown: false, servers: [], down: []).state == .empty)
        #expect(ExplorePresentation(genres: nil, decades: [], because: [], failed: true, allServersDown: false, servers: [], down: []).state == .unreachable)
        let held = ExplorePresentation(genres: [ExploreRules.GenreTile(name: "Drama", art: nil)], decades: [], because: [], failed: false,
            allServersDown: true, servers: [], down: [])
        #expect(held.state == .unreachable)
    }
}

@MainActor @Suite struct ExploreLibraryModelTests {
    /// Show Folders has the Movies grid hold folders: the decades and the tiles' art still come from every movie.
    @Test func withShowFoldersOnTheDecadesStillComeFromEveryMovie() async throws {
        let movies = (0..<5).map { exploreMovie("m\($0)", 2010 + $0, genres: ["Drama"], backdrop: $0 == 1, added: Double($0)) }
        let server = try exploreServer(movies: movies, inFolder: true, genres: ["Drama"], because: [])
        let library = LibraryBrowseModel(defaults: exploreDefaults(), cache: exploreCache())
        library.grid(.movies).showsFolders = true
        let model = ExploreLibraryModel()
        await model.load(servers: [server], failing: [], movies: library.grid(.movies))
        #expect(library.grid(.movies).all.map(\.representative.id) == ["s1-box"])
        #expect(model.decades.map(\.start) == [2010] && model.genres?.first?.art?.representative.id == "m1")
    }

    @Test func aLoadBringsTheGenresDecadesAndBecauseShelvesTogetherNewestAddedFirst() async throws {
        let movies = (0..<5).map { exploreMovie("m\($0)", 2010 + $0, genres: ["Drama"], backdrop: $0 == 1, added: Double($0)) }
        let server = try exploreServer(movies: movies, genres: ["Drama"], because: [("Low Tide", [movies[0]])])
        let library = LibraryBrowseModel(defaults: exploreDefaults(), cache: HomeCache(file: FileManager.default.temporaryDirectory
            .appending(path: "explore-\(UUID().uuidString).json")))
        let model = ExploreLibraryModel()
        #expect(model.mode == .library && model.genres == nil)
        await model.load(servers: [server], failing: [], movies: library.grid(.movies))
        #expect(model.genres?.map(\.name) == ["Drama"])
        // The newest added with a backdrop, whatever the grid's own sort.
        #expect(model.genres?.first?.art?.representative.id == "m1")
        #expect(model.decades.map(\.start) == [2010] && model.decades[0].items.map(\.representative.id) == ["m4", "m3", "m2", "m1", "m0"])
        #expect(model.becauseYouWatched.map(\.title) == ["Low Tide"])
        model.forget()
        #expect(model.genres == nil && model.decades.isEmpty && model.becauseYouWatched.isEmpty)
    }

    @Test func aServerSkippedAsDownIsAskedOnTheNextVisitAndBecauseShelvesKeepTheServersOrder() async throws {
        let one = try exploreServer("s1", movies: [exploreMovie("a", 2010, server: "s1")], genres: ["Comedy"],
            because: [("First", [exploreMovie("a", 2010, server: "s1")])])
        let two = try exploreServer("s2", movies: [exploreMovie("b", 2011, server: "s2")], genres: ["Drama"],
            because: [("Second", [exploreMovie("b", 2011, server: "s2")])])
        let movies = LibraryGridModel(kind: .movies, defaults: exploreDefaults())
        let model = ExploreLibraryModel()
        await model.load(servers: [one, two], failing: ["s1"], movies: movies)
        #expect(model.genres?.map(\.name) == ["Drama"])
        await model.load(servers: [one, two], failing: [], movies: movies)
        #expect(Set(model.genres?.map(\.name) ?? []) == ["Comedy", "Drama"])
        #expect(model.becauseYouWatched.map(\.title) == ["First", "Second"])
    }

    @Test func everyServerDownWithNothingHeldIsAFailure() async throws {
        let server = try exploreServer(movies: [], genres: [], because: [])
        let model = ExploreLibraryModel()
        await model.load(servers: [server], failing: ["s1"], movies: LibraryGridModel(kind: .movies, defaults: exploreDefaults()))
        #expect(model.failed && model.genres == nil)
    }

    /// Explore asks again only once what it holds is as old as a grid's list: every visit asked every server again.
    @Test func whatIsHeldIsAskedForAgainOnlyOnceItIsStale() async throws {
        var sent: FakeTransport?
        let server = try exploreServer(movies: [exploreMovie("a", 2010)], genres: ["Drama"], because: [], through: { sent = $0; return $0 })
        let transport = try #require(sent)
        func asked() -> Int { transport.requests.filter { $0.url?.path == "/Genres" }.count }
        let clock = Mutex(Date())
        let model = ExploreLibraryModel(now: { clock.withLock { $0 } })
        let movies = LibraryGridModel(kind: .movies, defaults: exploreDefaults(), cache: exploreCache())
        await model.load(servers: [server], failing: [], movies: movies)
        await model.load(servers: [server], failing: [], movies: movies)
        #expect(asked() == 1)
        clock.withLock { $0 += GridRules.freshFor + 1 }
        await model.load(servers: [server], failing: [], movies: movies)
        #expect(asked() == 2)
    }

    /// A film that has just come to a hidden library, and that one that shows has had for long, stood first in its
    /// decade, and in a long one it pushed the last that shows out of the row.
    @Test func aDecadeIsInTheOrderOfTheCopiesThatShow() async throws {
        let films = (0..<5).map { exploreMovie("m\($0)", 2010, added: 500 - TimeInterval($0) * 100) }
        let new = exploreMovie("m4", 2010, added: 900, server: "s2")
        let servers = [
            try exploreServer("s1", movies: films, genres: [], because: []),
            try exploreServer("s2", movies: [new], genres: [], because: []),
        ]
        let model = ExploreLibraryModel()
        let movies = LibraryGridModel(kind: .movies, defaults: exploreDefaults(), cache: exploreCache())
        await model.load(servers: servers, failing: [], movies: movies)
        func shown(_ visibility: LibraryVisibility) -> [String]? {
            model.shown(visibility, genres: []).decades.first?.items.map(\.title)
        }
        #expect(shown(LibraryVisibility()) == [4, 0, 1, 2, 3].map { "Title m\($0)" })
        let hidden = LibraryID(server: "s2", item: "s2-movies")
        let without = LibraryVisibility(hidden: [hidden], members: [hidden: ["m4"]])
        #expect(shown(without) == (0..<5).map { "Title m\($0)" })
    }

    /// The tiles need only the genres, and waited for the Because rows too. The shelves come together, also on a page that
    /// cuts them itself, for a hidden library: those rows pushed in between shelves already up.
    @Test(.timeLimit(.minutes(1))) func theTilesComeWithTheGenresAndTheShelvesTogether() async throws {
        var gate: GatedTransport?
        let films = (0..<5).map { exploreMovie("m\($0)", 2010, genres: ["Drama"]) }
        let server = try exploreServer(
            movies: films, genres: ["Drama"], because: [("Title m0", [films[1]])],
            through: {
                let gated = GatedTransport($0)
                gate = gated
                return gated
            })
        let held = try #require(gate)
        held.hold { $0.url?.path == "/Movies/Recommendations" }
        let model = ExploreLibraryModel()
        let hidden = LibraryID(server: "s1", item: "other")
        func shown() -> ExploreLibraryModel.Shown {
            model.shown(LibraryVisibility(hidden: [hidden], members: [hidden: []]), genres: ["Drama"])
        }
        let movies = LibraryGridModel(kind: .movies, defaults: exploreDefaults(), cache: exploreCache())
        let load = Task { await model.load(servers: [server], failing: [], movies: movies) }
        await waitUntil { model.genres != nil }
        #expect(shown().genres?.count == 1 && shown().decades.isEmpty && shown().because.isEmpty)
        #expect(model.decades.isEmpty && model.becauseYouWatched.isEmpty)
        held.open()
        await load.value
        #expect(shown().decades.count == 1 && shown().because.count == 1)
        #expect(model.decades.count == 1 && model.becauseYouWatched.count == 1)
    }

    /// A server that is asleep held the page up for ten seconds. The other's tiles and shelves come without it, and its
    /// own join them when it answers after all, also when a third has given an error since.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aServerThatIsAsleepHoldsUpNoPage(aThirdFails: Bool) async throws {
        var gate: GatedTransport?
        let film = exploreMovie("a", 2010)
        let awake = try exploreServer("s1", movies: [film], genres: ["Comedy"], because: [("First", [film])])
        let asleep = try exploreServer(
            "s2", movies: [film], genres: ["Drama"], because: [("Second", [film])],
            through: {
                let gated = GatedTransport($0)
                gate = gated
                return gated
            })
        let held = try #require(gate)
        held.hold { ["/Genres", "/Movies/Recommendations"].contains($0.url?.path) }
        let model = ExploreLibraryModel()
        let movies = LibraryGridModel(kind: .movies, defaults: exploreDefaults(), cache: exploreCache())
        let broken = try exploreServer("s3", movies: [], genres: [], because: [], genresDown: { true })
        let servers = [asleep, awake] + (aThirdFails ? [broken] : [])
        let load = Task { await model.load(servers: servers, failing: [], movies: movies) }
        await waitUntil { !model.becauseYouWatched.isEmpty }
        #expect(model.genres?.map(\.name) == ["Comedy"] && model.becauseYouWatched.map(\.title) == ["First"])
        held.open()
        await load.value
        #expect(model.genres?.map(\.name) == ["Comedy", "Drama"])
        #expect(model.becauseYouWatched.map(\.title) == ["Second", "First"])
    }

    /// A Movies list held is used as it is while it is asked for again: Explore waited on every page of the refresh.
    @Test func aHeldMoviesListIsNotWaitedOnWhileItIsAskedForAgain() async throws {
        var gate: GatedTransport?
        // A film for every genre: with none, its show's picture is asked for too.
        let film = exploreMovie("a", 2010, genres: ["Drama"], backdrop: true)
        let server = try exploreServer(movies: [film], genres: ["Drama"], because: [], through: {
            let gated = GatedTransport($0); gate = gated
            return gated
        })
        let held = try #require(gate)
        let clock = Mutex(Date())
        let movies = LibraryGridModel(kind: .movies, defaults: exploreDefaults(), cache: exploreCache(), now: { clock.withLock { $0 } })
        await movies.load(servers: [server], failing: [])
        clock.withLock { $0 += GridRules.freshFor + 1 }
        held.hold { $0.url?.path == "/Items" }
        let model = ExploreLibraryModel(now: { clock.withLock { $0 } })
        let load = Task { await model.load(servers: [server], failing: [], movies: movies) }
        await waitUntil { model.genres != nil }
        held.open()
        await load.value
    }

    /// A genre only shows have: its tile was grey, as pictures were looked for among the movies.
    @Test func aGenreOnlyShowsHaveTakesAShowsPicture() async throws {
        let film = exploreMovie("a", 2010, genres: ["Comedy"], backdrop: true)
        var show = BaseItem(id: "show", name: "Title show", serverID: "s1", type: "Series")
        show.genres = ["Drama"]; show.backdropImageTags = ["b"]
        let shows = try JSONSerialization.data(withJSONObject: ["Items": try encoded([show]), "TotalRecordCount": 1])
        var sent: FakeTransport?
        let server = try exploreServer(movies: [film], genres: ["Comedy", "Drama"], because: [], through: { base in
            sent = FakeTransport { request in
                request.url?.query()?.contains("includeItemTypes=Series") == true && request.url?.path == "/Items" ? (200, shows) : try base.handle(request)
            }
            return sent!
        })
        let model = ExploreLibraryModel()
        await model.load(servers: [server], failing: [], movies: LibraryGridModel(kind: .movies, defaults: exploreDefaults(), cache: exploreCache()))
        #expect(model.genres?.map(\.art?.title) == ["Title a", "Title show"])
        let asked = sent?.requests.filter { $0.url?.query()?.contains("includeItemTypes=Series") == true && $0.url?.path == "/Items" }
        #expect(asked?.count == 1 && asked?.first?.url?.query(percentEncoded: false)?.contains("genres=Drama") == true)
    }

    /// A server that doesn't answer its genres leaves the tiles held, and Explore asks again on its next visit: the
    /// tiles went blank, and stayed short of that server's for five minutes.
    @Test func aServerThatStopsAnsweringLeavesTheTilesHeldAndIsAskedAgain() async throws {
        let down = Mutex(false)
        var sent: FakeTransport?
        let server = try exploreServer(movies: [exploreMovie("a", 2010)], genres: ["Drama"], because: [],
            genresDown: { down.withLock { $0 } }, through: { sent = $0; return $0 })
        let transport = try #require(sent)
        func asked() -> Int { transport.requests.filter { $0.url?.path == "/Genres" }.count }
        let clock = Mutex(Date())
        let model = ExploreLibraryModel(now: { clock.withLock { $0 } })
        let movies = LibraryGridModel(kind: .movies, defaults: exploreDefaults(), cache: exploreCache())
        await model.load(servers: [server], failing: [], movies: movies)
        down.withLock { $0 = true }
        clock.withLock { $0 += GridRules.freshFor + 1 }
        await model.load(servers: [server], failing: [], movies: movies)
        #expect(model.genres?.count == 1, "the tiles held went blank")
        down.withLock { $0 = false }
        await model.load(servers: [server], failing: [], movies: movies)
        #expect(asked() == 3, "a load short of a server was held as fresh")
    }

    /// The two Because shelves are the same whichever server answers first: the Mac showed whichever came in first.
    @Test func theBecauseShelvesKeepTheServersOrderWhicheverAnswersFirst() async throws {
        for slow in ["s1", "s2"] {
            var gate: GatedTransport?
            func server(_ id: String, _ title: String) throws -> SignedInServer {
                let film = exploreMovie(id, 2010, server: id)
                return try exploreServer(id, movies: [film], genres: ["Drama"], because: [(title, [film])], through: {
                    guard id == slow else { return $0 }
                    let gated = GatedTransport($0); gate = gated
                    return gated
                })
            }
            let servers = [try server("s1", "First"), try server("s2", "Second")]
            let held = try #require(gate)
            held.hold { $0.url?.path == "/Movies/Recommendations" }
            let model = ExploreLibraryModel()
            let movies = LibraryGridModel(kind: .movies, defaults: exploreDefaults(), cache: exploreCache())
            let load = Task { await model.load(servers: servers, failing: [], movies: movies) }
            await held.untilHeld()
            // The other server's rows are in before this one's are let go.
            for _ in 0..<200 { await Task.yield() }
            held.open()
            await load.value
            #expect(model.becauseYouWatched.map(\.title) == ["First", "Second"], "\(slow) answered last")
        }
    }
}

@Suite struct CopyRuleTests {
    private func copy(_ server: String, width: Int, height: Int) -> PlayableCopy {
        PlayableCopy(serverID: server, serverName: server, itemID: "m", source: MediaSource(id: "\(server)-m", container: "mkv",
            mediaStreams: [MediaStream(type: "Video", index: 0, codec: "h264", width: width, height: height)]))
    }

    @Test func aTitleOnTwoServersPlaysThePreferredServersCopyWhenItAnswers() {
        let copies = [copy("bristol", width: 3840, height: 2160), copy("edinburgh", width: 1920, height: 1080)]
        let display = DisplayCapabilities(supportsHDR: true, maxHeight: 2160)
        #expect(CopyChoice.defaultCopy(copies, display: display, unreachable: [], prefer: CopyRule.preferred("best"))?.serverID == "bristol")
        #expect(CopyChoice.defaultCopy(copies, display: display, unreachable: [], prefer: CopyRule.preferred("edinburgh"))?.serverID == "edinburgh")
        #expect(CopyChoice.defaultCopy(copies, display: display, unreachable: ["edinburgh"], prefer: "edinburgh")?.serverID == "bristol")
    }

    @Test func aDownloadComesFromThePickedCopyElseThePreferredServerElseTheFirstThatAnswers() {
        let item = MergedItem(id: "m", copies: [ItemCopy(serverID: "bristol", item: exploreMovie("m", 2020, server: "bristol")),
            ItemCopy(serverID: "edinburgh", item: exploreMovie("m", 2020, server: "edinburgh"))])
        #expect(CopyRule.downloadServer(item, picked: nil, prefer: nil, down: []) == "bristol")
        #expect(CopyRule.downloadServer(item, picked: nil, prefer: "edinburgh", down: []) == "edinburgh")
        #expect(CopyRule.downloadServer(item, picked: nil, prefer: "edinburgh", down: ["edinburgh"]) == "bristol")
        #expect(CopyRule.downloadServer(item, picked: "bristol", prefer: "edinburgh", down: []) == "bristol")
        #expect(CopyRule.ordered(item.copies, prefer: "edinburgh").map(\.serverID) == ["edinburgh", "bristol"])
    }

    @Test func theChoiceIsTheMacsInTitleCaseAndOnlyWithASecondServer() {
        #expect(!CopyRule.shown(servers: 1) && CopyRule.shown(servers: 2))
        #expect(CopyRule.options(servers: [("bristol", "Bristol"), ("edinburgh", "Edinburgh")]).map(\.title) == ["The Best Copy", "Bristol", "Edinburgh"])
        #expect(CopyRule.options(servers: [("bristol", "Bristol")]).first?.tag == "best")
        #expect(CopyRule.header(servers: 2) == "When a Title Is on Both Servers")
        #expect(CopyRule.header(servers: 3) == "When a Title Is on More Than One Server")
        #expect(CopyRule.footer(.phone) == "The Best Copy plays the highest quality your iPhone can play as is.")
    }

    @Test func downloadsUseThePlayFromServerAndKeepAutomaticCopyChoices() {
        let defaults = exploreDefaults()
        let prefs = Preferences(defaults: defaults)
        let copies = ["bristol", "edinburgh"].map {
            PlayableCopy(serverID: $0, serverName: $0, itemID: "movie", source: MediaSource(id: $0, container: "mkv"))
        }
        func offered() -> [PlayableCopy] {
            CopyRule.downloadCopies(copies, prefer: CopyRule.playFromServer(prefs), down: [])
        }
        #expect(offered() == copies)
        defaults.set("bristol", forKey: Preferences.Key.copyRule.rawValue)
        #expect(offered() == [copies[0]])
        defaults.set("edinburgh", forKey: Preferences.Key.playFrom.rawValue)
        #expect(offered() == [copies[1]])
        #expect(CopyRule.downloadCopies(copies, prefer: CopyRule.playFromServer(prefs), down: ["edinburgh"]) == copies)
        defaults.set(CopyRule.automatic, forKey: Preferences.Key.playFrom.rawValue)
        #expect(CopyRule.playFromServer(prefs) == nil && offered() == copies)
    }

    @Test func playFromKeepsExplicitLegacyChoicesAndDefaultsToAutomatic() {
        let defaults = exploreDefaults()
        let prefs = Preferences(defaults: defaults)
        #expect(CopyRule.playFrom(prefs) == CopyRule.automatic)
        #expect(prefs.copyRule == CopyRule.best)
        defaults.set(CopyRule.best, forKey: Preferences.Key.copyRule.rawValue)
        #expect(CopyRule.playFrom(prefs) == CopyRule.best)
        defaults.set("edinburgh", forKey: Preferences.Key.copyRule.rawValue)
        #expect(CopyRule.playFromServer(CopyRule.playFrom(prefs)) == "edinburgh")
        defaults.set(CopyRule.automatic, forKey: Preferences.Key.playFrom.rawValue)
        #expect(CopyRule.playFrom(prefs) == CopyRule.automatic)
        #expect(prefs.copyRule == "edinburgh")
        #expect(CopyRule.playFromOptions(servers: [("bristol", "Bristol"), ("edinburgh", "Edinburgh")]).map(\.title)
            == ["Automatic", "Best Picture", "Bristol", "Edinburgh"])
    }
}

@Suite struct SignedOutServerTests {
    private let accounts = [Account(serverID: "bristol", serverName: "Bristol", baseURL: URL(string: "https://bristol.example.com")!,
            userID: "alex", userName: "Alex", primaryImageTag: nil),
        Account(serverID: "edinburgh", serverName: "Edinburgh", baseURL: URL(string: "https://edinburgh.example.com")!,
            userID: "alex", userName: "Alex", primaryImageTag: nil)]

    @Test func aServerWhoseSessionEndedSaysSignedOutAndKeepsWhereToSignInAgain() {
        let rows = SettingsServerPresentation.rows(accounts: accounts, disconnected: [], signedOut: ["edinburgh"])
        #expect(rows.map(\.status) == [.connected, .signedOut])
        #expect(!rows[0].signedOut && rows[1].signedOut && !rows[1].connected)
        #expect(rows[1].baseURL.absoluteString == "https://edinburgh.example.com" && rows[1].user == "Alex")
        #expect(SettingsServerPresentation.rows(accounts: accounts, disconnected: ["edinburgh"]).map(\.status) == [.connected, .notReachable])
        // It answers and lets the account have nothing just now: Home said so while Settings said Not Reachable.
        let shut = SettingsServerPresentation.rows(accounts: accounts, disconnected: ["edinburgh"], refusing: ["edinburgh"])
        #expect(shut.map(\.status) == [.connected, .refused] && ConnectionState.refused.title == "No Access")
    }

    @MainActor @Test func homeRemembersWhichServersRefusedTheSession() async {
        let model = HomeModel(cache: HomeCache(file: FileManager.default.temporaryDirectory.appending(path: "home-\(UUID().uuidString).json")),
            fetch: { _ in [.init(serverID: "s1", outcome: .needsSignIn), .init(serverID: "s2", outcome: .unreachable)] })
        let servers = ["s1", "s2"].map { id in
            SignedInServer(id: id, name: id, client: JellyfinClient(baseURL: URL(string: "https://\(id).example.com")!,
                identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "t", userID: "alex",
                transport: FakeTransport { _ in (500, Data()) }))
        }
        await model.replaceServers(servers)
        await model.refresh()
        #expect(model.signedOutIDs == ["s1"] && model.failingIDs == ["s1", "s2"])
        await model.replaceServers(servers)
        #expect(model.signedOutIDs.isEmpty)
    }
}

@Suite struct PlayOnOrderTests {
    @Test func playOnFollowsThePlaysAndComesBeforeGoToShow() {
        #expect(TouchItemMenu.playOnSlot(in: [.resume, .playFromBeginning, .goToShow]) == 2)
        #expect(TouchItemMenu.playOnSlot(in: [.play]) == 1)
        #expect(TouchItemMenu.playOnSlot(in: [.goToShow]) == 0)
        var episode = BaseItem(id: "e", name: "E", serverID: "s1", type: "Episode")
        episode.userData = UserData(playbackPositionTicks: 600_000_000)
        let entries = TouchItemMenu.entries(for: MergedItem(id: "e", copies: [ItemCopy(serverID: "s1", item: episode)]), place: .tile,
            facts: TouchItemMenu.Facts(opensShow: true))[0]
        #expect(Array(entries.prefix(TouchItemMenu.playOnSlot(in: entries))) == [.resume, .playFromBeginning])
    }
}
