import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Synchronization
import Observation
import Testing

private func gridItem(_ name: String, server: String = "s1", type: String = "Movie", year: Int? = nil, added: TimeInterval = 0,
    rating: Double? = nil, minutes: Int64? = nil, played: Bool = false, favorite: Bool = false) -> BaseItem {
    var item = BaseItem(id: "\(server)-\(name)", name: name, serverID: server, type: ItemKind(rawValue: type))
    item.productionYear = year; item.communityRating = rating
    item.runTimeTicks = minutes.map { $0 * 600_000_000 }
    item.dateCreated = Date(timeIntervalSince1970: added)
    item.providerIDs = ["Tmdb": name]
    item.userData = UserData(played: played, isFavorite: favorite)
    return item
}
private func merged(_ items: BaseItem...) -> MergedItem {
    LibraryMerger.merge([items.map { ItemCopy(serverID: $0.serverID, item: $0) }])[0]
}
private func gridDefaults() -> UserDefaults {
    let name = "grid-\(UUID().uuidString)"
    let defaults = testDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}
private func page(_ items: [BaseItem]) throws -> Data {
    // Dates as Jellyfin writes them.
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let json: [String: Any] = ["Items": try items.map { try JSONSerialization.jsonObject(with: encoder.encode($0)) }, "TotalRecordCount": items.count]
    return try JSONSerialization.data(withJSONObject: json)
}
/// A server with one Movies library holding `items`, or one that answers nothing.
private func gridServer(_ id: String, items: [BaseItem]? = nil) -> SignedInServer {
    let transport = FakeTransport { request in
        guard let items else { return (500, Data()) }
        var library = BaseItem(id: "\(id)-movies", name: "Movies", serverID: id, type: "CollectionFolder")
        library.collectionType = "movies"
        return (200, try page(request.url?.path == "/UserViews" ? [library] : items))
    }
    return SignedInServer(id: id, name: id, client: JellyfinClient(baseURL: URL(string: "https://\(id).example.com")!,
        identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "token-\(id)", userID: "alex", transport: transport))
}

@Suite struct RecentlyAddedGridTests {
    @Test func expandedGridKeepsEveryUniqueRecentPosterAndItsWatchState() throws {
        var movie = gridItem("Glass Coast", added: 10, minutes: 100)
        movie.userData = UserData(playbackPositionTicks: 25 * 600_000_000)
        let coast = merged(movie)
        let show = merged(gridItem("Harbour Lights", type: "Series", added: 20, played: true))
        let snapshot = HomeSnapshot(hero: [], continueWatching: [], nextUp: [], recentMovies: [coast, coast],
            recentShows: [show], savedAt: .now)
        let library = LibraryPresentation(snapshot: snapshot, servers: [], down: [])
        let recent = try #require(library.recent)
        let items = LibraryPresentation.recentItems(recent, choice: GridChoice())
        let posters = items.map { LibraryPoster($0, servers: [], down: []) }

        #expect(posters == recent)
        #expect(posters.map(\.title) == ["Harbour Lights", "Glass Coast"])
        #expect(posters.map(\.watched) == [true, false])
        #expect(posters.map(\.progress) == [0, 0.25])
        // With no server in reach, those that are downloaded.
        let here = LibraryPresentation(snapshot: snapshot, servers: [], down: ["s1"], saved: ["s1/\(movie.id)"], onlyDownloaded: true)
        #expect(here.recent?.map(\.title) == ["Glass Coast"])
    }

    @Test func sortAndFilterOperateOnTheRecentSet() {
        let movies = [merged(gridItem("Quiet Orbit", added: 3)), merged(gridItem("Glass Coast", added: 1, played: true)),
            merged(gridItem("The Cartographers", added: 2))]
        let posters = movies.map { LibraryPoster($0, servers: [], down: []) }
        let choice = GridChoice(sort: .title, ascending: true, filter: .unwatched)
        #expect(LibraryPresentation.recentItems(posters, choice: choice).map(\.title) == ["The Cartographers", "Quiet Orbit"])
    }

    @Test func theGridIsNamedTakesMoviesAndShowsAndWaitsForHome() {
        #expect(GridKind.recentlyAdded.title == "Recently Added")
        #expect(GridKind.recentlyAdded.types == ItemKind.moviesAndSeries)
        #expect(GridKind.recentlyAdded.memory == nil && GridKind.recentlyAdded.diskName == nil)
        let movies = [merged(gridItem("Quiet Orbit", added: 3)), merged(gridItem("Glass Coast", added: 1, played: true))]
        let posters = movies.map { LibraryPoster($0, servers: [], down: []) }
        let choice = GridChoice(sort: .title, ascending: true, filter: .unwatched)
        let values = LibraryGridPresentation(recent: posters, choice: choice, servers: [], down: [])
        #expect(values.kind == .recentlyAdded && values.loaded)
        #expect(values.posters.map(\.title) == ["Quiet Orbit"])
        // Home's snapshot not read yet: nothing to show, and not called loaded.
        let waiting = LibraryGridPresentation(recent: nil, choice: GridChoice(), servers: [], down: [])
        #expect(waiting.posters.isEmpty && !waiting.loaded)
    }
}

@Suite struct GridRulesTests {
    private let titles = [
        merged(gridItem("The Long Voyage", year: 2026, added: 3, rating: 7.1, minutes: 173)),
        merged(gridItem("Low Tide", year: 2025, added: 1, rating: 8.4, minutes: 98)),
        merged(gridItem("A Quiet Orbit", year: 2027, added: 2, rating: 6.0, minutes: 112)),
    ]

    @Test func eachSortOrdersBothWays() {
        func order(_ field: SortField, _ ascending: Bool) -> [String] { GridRules.sorted(titles, by: field, ascending: ascending).map(\.title) }
        #expect(order(.dateAdded, false) == ["The Long Voyage", "A Quiet Orbit", "Low Tide"])
        // Leading articles don't count, as in Jellyfin's sort names.
        #expect(order(.title, true) == ["The Long Voyage", "Low Tide", "A Quiet Orbit"])
        #expect(order(.year, true) == ["Low Tide", "The Long Voyage", "A Quiet Orbit"])
        #expect(order(.rating, false) == ["Low Tide", "The Long Voyage", "A Quiet Orbit"])
        #expect(order(.runtime, true) == ["Low Tide", "A Quiet Orbit", "The Long Voyage"])
        #expect(order(.runtime, false) == ["The Long Voyage", "A Quiet Orbit", "Low Tide"])
    }

    @Test func missingValuesGoAtOneEndAndTiesKeepTheirOrder() {
        let undated = [merged(gridItem("First", year: 2020)), merged(gridItem("Second")), merged(gridItem("Third", year: 2020))]
        #expect(GridRules.sorted(undated, by: .year, ascending: true).map(\.title) == ["Second", "First", "Third"])
        #expect(GridRules.sorted(undated, by: .year, ascending: false).map(\.title) == ["First", "Third", "Second"])
    }

    /// A list comes out as if any two of its titles had been put to `precedes`, and ties stay as they were. 40 small
    /// libraries, both ways by each field: names that tie, accents, articles, no sort name, values missing or the same.
    @Test(arguments: SortField.allCases) func aSortIsWhatPrecedesSaysOfEveryPair(field: SortField) {
        let names = [
            "The Harbour", "Harbour", "harbour", "Élite", "Elite", "A Quiet Orbit", "Orbit", "Zürich", "Zebra",
            "An Hour", "", "The ",
        ]
        // The same dice every time.
        var seed: UInt64 = 7
        func dice(_ sides: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(seed >> 33) % sides
        }
        func item(_ server: String) -> BaseItem {
            let name = names[dice(names.count)]
            var item = gridItem(
                name, server: server, year: dice(4) == 0 ? nil : 1990 + dice(6), added: Double(dice(9)),
                rating: dice(4) == 0 ? nil : Double(dice(6)) / 2, minutes: dice(4) == 0 ? nil : Int64(90 + dice(6)))
            if dice(4) == 0 { item.dateCreated = nil }
            if dice(2) == 0 { item.sortName = GridRules.sortName(name) }
            return item
        }
        for _ in 0..<40 {
            let titles = (0..<dice(60)).map { n in
                MergedItem(id: "\(n)", copies: (0...dice(3)).map { ItemCopy(serverID: "s\($0)", item: item("s\($0)")) })
            }
            for ascending in [true, false] {
                /// The first copy, with the day of whichever copy comes first that way.
                func stands(_ title: MergedItem) -> BaseItem {
                    var item = title.representative
                    item.dateCreated = ascending ? title.oldestAdded : title.newestAdded
                    return item
                }
                let expected = titles.enumerated().sorted { a, b in
                    let (one, other) = (stands(a.element), stands(b.element))
                    if GridRules.precedes(one, other, field, ascending) { return true }
                    return !GridRules.precedes(other, one, field, ascending) && a.offset < b.offset
                }
                let ids = GridRules.sorted(titles, by: field, ascending: ascending).map(\.id)
                #expect(ids == expected.map(\.element.id))
            }
        }
    }

    /// Two hundred titles took 6,600 reads: every comparison read both titles, most of them twice.
    @Test func aSortReadsEachTitlesKeyOnce() {
        let titles = (0..<200).map { merged(gridItem("\($0)", year: 1950 + $0 * 37 % 80)) }
        var reads = 0
        let sorted = GridRules.sorted(titles, ascending: true) { item in
            reads += 1
            return item.productionYear
        }
        #expect(reads == titles.count)
        #expect(sorted.map(\.id) == GridRules.sorted(titles, by: .year, ascending: true).map(\.id))
    }

    @Test func twoServersListsInterleaveAndOneTitleOnBothIsOneTile() {
        let s1 = [gridItem("Glass Coast", added: 9), gridItem("North Light", added: 5)]
        let s2 = [gridItem("Glass Coast", server: "s2", added: 9), gridItem("Salt Road", server: "s2", added: 7), gridItem("Kestrel", server: "s2", added: 1)]
        let sources = ["s1", "s2"].map { server in
            GridSource(key: "\(server)#0", server: server, client: gridServer(server).client, query: ItemQuery(types: ["Movie"]))
        }
        let pages = ["s1#0": [0: s1], "s2#0": [0: s2]]
        let items = GridRules.merged(pages, sources: sources, by: .dateAdded, ascending: false)
        #expect(items.map(\.title) == ["Glass Coast", "Salt Road", "North Light", "Kestrel"])
        #expect(items[0].copies.map(\.serverID) == ["s1", "s2"])
    }

    @Test func pagesGrowWithTheListUpToTheCap() {
        #expect([-1, 0, 200].allSatisfy { GridRules.pages(total: $0, after: 200).isEmpty })
        #expect(GridRules.pages(total: 201, after: 200) == [200..<201])
        #expect(GridRules.pages(total: 1_500, after: 200) == [200..<400, 400..<800, 800..<1_500])
        for total in [450, 1_050, 19_508, Int.max] {
            let pages = GridRules.pages(total: total, after: 200)
            #expect(
                zip(pages, pages.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound }
                    && pages.allSatisfy { $0.count <= 2_000 })
            #expect(pages.first?.lowerBound == 200 && pages.last?.upperBound == min(total, GridRules.maxTitles))
        }
        #expect(GridRules.pages(total: 19_508, after: 200).count == 13)
    }

    @Test func allUnwatchedAndFavoritesCutTheList() {
        let items = [merged(gridItem("Watched", played: true)), merged(gridItem("Loved", favorite: true)), merged(gridItem("Plain"))]
        func kept(_ filter: ItemFilter) -> [String] {
            items.filter { GridRules.keeps($0, kind: .movies, filter: filter, availableOn: nil, favoriteFilter: .all) }.map(\.title)
        }
        #expect(kept(.all) == ["Watched", "Loved", "Plain"])
        #expect(kept(.unwatched) == ["Loved", "Plain"])
        #expect(kept(.favorites) == ["Loved"])
    }

    @Test func sortChoicesFollowTheLibraryKind() {
        let item = titles[0]
        for kind: GridKind in [.movies, .shows, .collection(item), .genre("Drama"), .decade(2020), .person(item)] {
            let choices = GridSortChoices(kind: kind)
            #expect(choices.filters.map(\.0) == [.all, .unwatched, .favorites], "\(kind)")
            #expect(choices.favoriteFilters.isEmpty, "\(kind)")
        }
        for kind: GridKind in [.collections, .folders(.movies), .folder(item)] {
            let choices = GridSortChoices(kind: kind)
            #expect(choices.filters.isEmpty && choices.favoriteFilters.isEmpty, "\(kind)")
        }
        let favorites = GridSortChoices(kind: .favorites)
        #expect(favorites.filters.isEmpty && favorites.favoriteFilters.map(\.0) == [.all, .movies, .shows])
        #expect(GridSortChoices(kind: .favorites, fixedFavorites: true).favoriteFilters.isEmpty)
        #expect(GridSortChoices.sorts.map(\.1) == ["Date Added", "Title", "Year", "Rating", "Runtime"])
        #expect(GridSortChoices.orders.map(\.1) == ["Ascending", "Descending"])

        let servers = [(id: "s1", name: "Home"), (id: "s2", name: "Cabin")]
        #expect(GridSortChoices(kind: .favorites, servers: servers).servers.map(\.1) == ["All Servers", "Home", "Cabin"])
        #expect(GridSortChoices(kind: .movies, servers: [servers[0]]).servers.isEmpty)
        let stale = GridSortChoices(kind: .movies, servers: [servers[0]], availableOn: "s2")
        #expect(stale.servers.map(\.0) == [nil, "s1"])
    }

    /// Title kept Date Added's Descending, and a library sorted by name began with Z.
    @Test func aSortPickedStartsItsNaturalWayAndTurnsRoundPickedAgain() {
        var choice = GridChoice()
        choice.pick(.title)
        #expect(choice == GridChoice(sort: .title, ascending: true))
        choice.pick(.title)
        #expect(choice == GridChoice(sort: .title, ascending: false))
        for field in SortField.allCases where field != .title {
            choice.ascending = true
            choice.pick(field)
            #expect(choice == GridChoice(sort: field, ascending: false), "\(field)")
        }
    }

    /// Favorites › Movies was called Movies, as Library's own page is.
    @Test func favoritesPagesSayFavorite() {
        func title(_ filter: FavoriteFilter) -> String {
            LibraryGridPresentation(kind: .favorites, choice: GridChoice(favoriteFilter: filter), items: [], servers: [], down: []).title
        }
        #expect(FavoriteFilter.allCases.map(title) == ["Favorites", "Favorite Movies", "Favorite TV Shows"])
    }

    @Test func availableOnKeepsWhatThatServerHasEvenWithTheOtherDown() {
        let both = merged(gridItem("Both"), gridItem("Both", server: "s2"))
        let onlyDown = merged(gridItem("Only Down", server: "s2"))
        let onlyUp = merged(gridItem("Only Up"))
        let items = [both, onlyDown, onlyUp]
        func kept(_ server: String?) -> [String] {
            items.filter { GridRules.keeps($0, kind: .movies, filter: .all, availableOn: server, favoriteFilter: .all) }.map(\.title)
        }
        #expect(kept(nil) == ["Both", "Only Down", "Only Up"])
        #expect(kept("s1") == ["Both", "Only Up"])
        // A server that is down still lists what it was last seen to hold; the grid dims it rather than drops it.
        #expect(kept("s2") == ["Both", "Only Down"])
        let poster = LibraryPoster(onlyDown, servers: [gridServer("s1"), gridServer("s2")], down: ["s2"])
        #expect(poster.dimmed)
    }

    @Test func genreFiltersMoviesAndShowsByAnyCopysGenreWhateverItsCase() throws {
        var drama = gridItem("Quiet Orbit"); drama.genres = ["Drama"]
        var other = gridItem("Quiet Orbit", server: "s2"); other.genres = ["science fiction"]
        var comedy = gridItem("Low Tide"); comedy.genres = ["Comedy", "drama"]
        let items = [merged(drama, other), merged(comedy), merged(gridItem("Plain"))]
        #expect(GridRules.genres(items) == ["Comedy", "Drama", "science fiction"])
        func kept(_ genre: String?) -> [String] {
            items.filter { GridRules.keeps($0, kind: .movies, filter: .all, availableOn: nil, favoriteFilter: .all, genre: genre) }.map(\.title)
        }
        #expect(kept(nil) == ["Quiet Orbit", "Low Tide", "Plain"])
        #expect(kept("Drama") == ["Quiet Orbit", "Low Tide"])
        #expect(kept("Science Fiction") == ["Quiet Orbit"])
        #expect(GridRules.hasGenre(.movies) && GridRules.hasGenre(.shows) && !GridRules.hasGenre(.favorites) && !GridRules.hasGenre(.collections))
        let values = LibraryGridPresentation(kind: .movies, choice: GridChoice(genre: "Western"), items: [], servers: [], down: [])
        #expect(values.genre == "Western" && values.emptyTitle == "Nothing in Western")
        // What both sort menus offer: the chosen genre stays while the grid reloads, and Favorites has none to pick.
        func offered(_ kind: GridKind, _ genres: [String], _ genre: String? = nil) -> [String] {
            GridSortChoices(kind: kind, genres: genres, genre: genre).genres.map(\.1)
        }
        #expect(offered(.movies, ["Comedy", "Drama"]) == ["All Genres", "Comedy", "Drama"])
        #expect(offered(.shows, [], "Drama") == ["All Genres", "Drama"])
        #expect(offered(.movies, []).isEmpty && offered(.favorites, ["Drama"]).isEmpty)
        // Choices saved before the filter came still read.
        let old = Data(#"{"sort":"title","ascending":true,"filter":"all","favoriteFilter":"all"}"#.utf8)
        #expect(try JSONDecoder().decode(GridChoice.self, from: old).genre == nil)
    }

    @Test func favoritesCutsByMoviesOrShowsAndOnlyKeepsFavorites() {
        let items = [merged(gridItem("Film", favorite: true)), merged(gridItem("Series", type: "Series", favorite: true)), merged(gridItem("Not", favorite: false))]
        func kept(_ filter: FavoriteFilter) -> [String] {
            items.filter { GridRules.keeps($0, kind: .favorites, filter: .all, availableOn: nil, favoriteFilter: filter) }.map(\.title)
        }
        #expect(kept(.all) == ["Film", "Series"])
        #expect(kept(.movies) == ["Film"])
        #expect(kept(.shows) == ["Series"])
    }

    @Test func aPosterReadsItsTitleYearAndWatchedState() {
        let watched = LibraryPoster(merged(gridItem("Signal Hill", year: 2021, played: true)), servers: [], down: [])
        #expect(watched.accessibilityLabel == "Signal Hill, 2021, Watched")
        #expect(watched.detail == "2021" && watched.watched)
        // A show's ChildCount counts Specials as a season: its year, as the Mac's poster, and VoiceOver reads what's shown.
        var show = gridItem("Field Notes", type: "Series", year: 2019); show.childCount = 4
        let poster = LibraryPoster(merged(show), servers: [], down: [])
        #expect(poster.detail == "2019" && poster.accessibilityLabel == "Field Notes, 2019")
    }

    @Test func theTileMenuOffersTheOtherWayForWatchedAndFavorite() {
        func state(_ item: MergedItem) -> [ItemMenuEntry] {
            TouchItemMenu.groups(for: item, place: .tile).first { $0.kind == .state }?.entries.filter { TouchItemMenu.stateChange($0) != nil } ?? []
        }
        let plain = merged(gridItem("Plain"))
        #expect(state(plain) == [.markWatched, .addFavorite])
        let both = merged(gridItem("Both", played: true, favorite: true))
        #expect(state(both) == [.markUnwatched, .removeFavorite])
        #expect(TouchItemMenu.groups(for: merged(gridItem("Kids", type: "Folder")), place: .tile).isEmpty)
        #expect(TouchItemMenu.stateChange(.markWatched)! == (nil, true))
        #expect(TouchItemMenu.stateChange(.removeFavorite)! == (false, nil))
        #expect(TouchItemMenu.stateChange(.getInfo) == nil)
        // Applied as Home queues it, to every copy: the grid's tile turns the same way.
        let copies = merged(gridItem("Both"), gridItem("Both", server: "s2"))
        let changes = copies.copies.map { StateChange(kind: .played(true), itemID: $0.item.id, serverID: $0.serverID) }
        let shown = PageRules.applying(changes, to: copies)
        #expect(shown.isPlayed && shown.copies.allSatisfy { $0.item.userData?.played == true })
        #expect(state(shown).first == .markUnwatched)
    }

    @Test func foldersComeFirstInNameOrderWithTheirCounts() {
        var kids = gridItem("Kids", type: "Folder"); kids.recursiveItemCount = 64
        var docs = gridItem("Documentaries", type: "Folder"); docs.recursiveItemCount = 112
        let values = LibraryGridPresentation(kind: .movies, choice: GridChoice(), items: [merged(kids), merged(gridItem("Film")), merged(docs)],
            servers: [], down: [])
        #expect(values.folders.map(\.title) == ["Documentaries", "Kids"])
        #expect(values.folders.map(GridRules.folderCount) == [112, 64])
        #expect(values.posters.map(\.title) == ["Film"])
    }
}

@Suite struct GridChoiceMemoryTests {
    @Test func eachLibraryKeepsItsOwnChoice() {
        let defaults = gridDefaults()
        let memory = GridChoiceMemory(defaults: defaults)
        let movies = GridChoice(sort: .title, ascending: true, filter: .unwatched, availableOn: "s2")
        memory.write(movies, for: .movies)
        #expect(memory.read(.movies) == movies)
        #expect(memory.read(.shows) == GridChoice())
        // Another launch reads the same.
        #expect(GridChoiceMemory(defaults: defaults).read(.movies) == movies)
    }

    /// The Mac kept each library's sort under a key of its own before its grids were these. It is adopted the first
    /// time that grid is read, and gone from the old key: a person's sort survives the update, and is kept once.
    @Test func theMacsSavedSortIsAdoptedOnce() {
        let defaults = gridDefaults()
        let old = Preferences.Key.sorts.rawValue
        defaults.set(["movies": "title+", "shows": "rating-"], forKey: old)
        let memory = GridChoiceMemory(defaults: defaults)
        #expect(memory.read(.movies) == GridChoice(sort: .title, ascending: true))
        #expect(defaults.dictionary(forKey: old)?.keys.sorted() == ["shows"])
        // Kept where the grids keep their choices: another launch reads it there, and a change since is what stays.
        #expect(GridChoiceMemory(defaults: defaults).read(.movies) == GridChoice(sort: .title, ascending: true))
        memory.write(GridChoice(sort: .year, ascending: false, filter: .unwatched), for: .movies)
        #expect(memory.read(.movies) == GridChoice(sort: .year, ascending: false, filter: .unwatched))
        #expect(memory.read(.shows) == GridChoice(sort: .rating, ascending: false))
        #expect(defaults.object(forKey: old) == nil)
    }

    /// A grid with a choice of its own already keeps it: the old key is only cleared.
    @Test func aChoiceAlreadyKeptWinsOverTheOldKey() {
        let defaults = gridDefaults()
        let memory = GridChoiceMemory(defaults: defaults)
        memory.write(GridChoice(sort: .runtime, ascending: true), for: .movies)
        defaults.set(["movies": "title-"], forKey: Preferences.Key.sorts.rawValue)
        #expect(memory.read(.movies) == GridChoice(sort: .runtime, ascending: true))
        #expect(defaults.object(forKey: Preferences.Key.sorts.rawValue) == nil)
    }

    @Test func gridsWithAnOrderOfTheirOwnRememberNothing() {
        let memory = GridChoiceMemory(defaults: gridDefaults())
        memory.write(GridChoice(sort: .rating, ascending: false), for: .collections)
        #expect(memory.read(.collections) == GridChoice(sort: .title, ascending: true))
    }
}

@MainActor @Suite struct LibraryGridModelTests {
    @Test func traktListsReuseTheCurrentLibraryAndClearItWhenServersChange() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var item = gridItem("Glass Coast")
        item.providerIDs = ["Tmdb": "123"]
        let library = LibraryBrowseModel(defaults: gridDefaults(), cache: HomeCache(file: folder.appending(path: "home.json")))
        library.replaceServers([gridServer("s1", items: [item])])
        await library.loadTraktLibrary(failing: [])
        let title = TraktTitle(kind: .movie, title: item.name, year: nil, ids: TraktIDs(trakt: 1, tmdb: 123))
        #expect(library.traktIndex?.entries([title]).first?.owned?.representative.id == item.id)
        library.replaceServers([])
        #expect(library.traktIndex == nil)
    }

    /// Home waits for `replaceServers` at launch, so the lists for system search are read after it, and only join it
    /// for the people they were read for.
    @Test func whatTheGridsShowedLastJoinsSystemSearchOnceItIsRead() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = HomeCache(file: folder.appending(path: "home.json"))
        cache.makeListsFolder()
        let here = [gridServer("s1")], elsewhere = [gridServer("s2")]
        for (name, title, servers) in [("touch-movies-titles", "Low Tide", elsewhere), ("touch-movies", "Glass Coast", here), ("touch-shows-titles", "Harbour Lights", here)] {
            cache.saveList(GridSnapshot(items: [merged(gridItem(title))], servers: GridRules.accountIDs(servers), sort: .title, ascending: true, savedAt: .now), as: name)
        }
        func titles(_ library: LibraryBrowseModel) -> [String] { library.spotlightLists.flatMap { $0 }.map(\.representative.name) }

        let library = LibraryBrowseModel(defaults: gridDefaults(), cache: cache)
        library.replaceServers(here)
        #expect(library.spotlightLists.isEmpty)
        let raised = library.spotlightRevision
        await library.readingSaved?.value
        #expect(titles(library) == ["Glass Coast", "Harbour Lights"] && library.spotlightRevision == raised + 1)

        // Switch User: the last person's leave at once, and what was still being read for them never comes.
        library.replaceServers(elsewhere)
        #expect(library.spotlightLists.isEmpty)
        let late = library.readingSaved
        library.replaceServers([])
        await late?.value
        await library.readingSaved?.value
        #expect(library.spotlightLists.isEmpty)
    }

    /// The first searches after a launch knew Home's newest alone, with the whole library saved on the phone: every other film
    /// waited for the servers. What only the saved lists have is asked for once: it shows as it is now, or goes.
    @Test func theFirstSearchesOfALaunchFindWhatWasSaved() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Since that launch High Tide has gone from the server, and Low Tide has been watched.
        let transport = FakeTransport { request in
            (200, try page(request.url?.query?.contains("ids=") == true ? [gridItem("Low Tide", played: true)] : []))
        }
        func asked() -> [String] {
            transport.requests.compactMap { URLComponents(url: $0.url!, resolvingAgainstBaseURL: false)?.queryItems }
                .compactMap { query in query.first { $0.name == "ids" }?.value }
        }
        let gate = GatedTransport(transport)
        let server = SignedInServer(
            id: "s1", name: "s1",
            client: JellyfinClient(
                baseURL: URL(string: "https://s1.example.com")!,
                identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "token", userID: "alex",
                transport: gate))
        let saved = ["Low Tide", "High Tide", "Glass Coast"].map { merged(gridItem($0)) }
        let cache = HomeCache(file: folder.appending(path: "home.json"))
        cache.makeListsFolder()
        cache.saveList(
            GridSnapshot(
                items: saved, servers: GridRules.accountIDs([server]), sort: .title, ascending: true, savedAt: .now),
            as: "touch-movies-titles")
        let library = LibraryBrowseModel(defaults: gridDefaults(), cache: cache)
        library.replaceServers([server])
        await library.readingSaved?.value
        #expect(library.heldForSearch(home: nil) == nil, "only a text being typed goes by an earlier launch")
        // Away, it is asked nothing, and its films stay.
        await library.renew(saved, failing: ["s1"])

        let model = LibrarySearchModel(
            defaults: gridDefaults(), held: { library.heldWhileTyping(home: nil) },
            renew: { await library.renew($0, failing: []) }, servers: { ([server], []) })
        gate.hold { _ in true }
        let raised = library.spotlightRevision
        model.search.text = "tide"
        await waitUntil { model.results?.top.isEmpty == false }
        #expect(model.results?.top.map(\.title) == ["High Tide", "Low Tide"] && transport.requests.isEmpty)
        gate.open()
        await model.search.settled()
        #expect(model.results?.top.map(\.title) == ["Low Tide"] && model.results?.top.first?.isPlayed == true)
        // The system's search still had it, and a tap there led nowhere.
        #expect(library.spotlightRevision == raised + 1)
        #expect(!library.spotlightLists.joined().contains { $0.title == "High Tide" })
        #expect(asked().map { Set($0.split(separator: ",")) } == [["s1-High Tide", "s1-Low Tide"]])
        model.search.text = "low tide"
        await model.search.settled()
        #expect(model.results?.top.map(\.title) == ["Low Tide"] && asked().count == 1)
    }

    /// Movies opened after a launch stands there with the list the launch has read by then, and asks its servers as ever. A list
    /// of folders is no list of titles, and one in another order waits for the servers.
    @Test func aGridOpensWithTheListTheLaunchHasRead() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = HomeCache(file: folder.appending(path: "home.json"))
        cache.makeListsFolder()
        let here = [gridServer("s1", items: [gridItem("Glass Coast"), gridItem("Low Tide")])]
        for (name, title, sort) in [
            ("touch-movies-titles", "Glass Coast", SortField.dateAdded), ("touch-shows", "Harbour Lights", .dateAdded),
            ("touch-collections", "Coast", .title),
        ] {
            cache.saveList(
                GridSnapshot(
                    items: [merged(gridItem(title))], servers: GridRules.accountIDs(here), sort: sort, ascending: false,
                    savedAt: .now), as: name)
        }
        let library = LibraryBrowseModel(defaults: gridDefaults(), cache: cache)
        library.replaceServers(here)
        await library.readingSaved?.value
        // What shows now was read before.
        cache.clearLists()
        let movies = library.grid(.movies), raised = library.spotlightRevision
        #expect(movies.loaded && movies.isSaved && movies.all.map(\.title) == ["Glass Coast"])
        #expect(
            !library.grid(.shows).loaded && !library.grid(.collections).loaded && library.spotlightRevision == raised)
        await movies.load(servers: here, failing: [])
        #expect(!movies.isSaved && Set(movies.all.map(\.title)) == ["Glass Coast", "Low Tide"])

        // Switch User before a grid was opened: the last person's list goes with them.
        cache.makeListsFolder()
        cache.saveList(
            GridSnapshot(
                items: [merged(gridItem("Glass Coast"))], servers: GridRules.accountIDs(here), sort: .dateAdded,
                ascending: false, savedAt: .now), as: "touch-movies-titles")
        let next = LibraryBrowseModel(defaults: gridDefaults(), cache: cache)
        next.replaceServers(here)
        await next.readingSaved?.value
        next.replaceServers([gridServer("s2")])
        #expect(next.grid(.movies).all.isEmpty && !next.grid(.movies).loaded)
    }

    /// A genre's page and a decade's open with the titles Movies and TV Shows had last, newest first, before any server is
    /// asked. Never with a part of them: with TV Shows not opened yet, or kept by folder, a genre waits for the servers.
    @Test func aGenreAndADecadeOpenWithTheTitlesHeld() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = HomeCache(file: folder.appending(path: "home.json"))
        cache.makeListsFolder()
        let servers = [gridServer("s1")]
        func title(_ name: String, _ genre: String, type: String = "Movie", year: Int = 2024, added: TimeInterval = 0)
            -> MergedItem
        {
            var item = gridItem(name, type: type, year: year, added: added)
            item.genres = [genre]
            return merged(item)
        }
        func save(_ items: [MergedItem], as name: String) {
            let accounts = GridRules.accountIDs(servers)
            let list = GridSnapshot(items: items, servers: accounts, sort: .title, ascending: true, savedAt: .now)
            cache.saveList(list, as: name)
        }
        func titles(_ kind: GridKind) async -> [String] {
            let library = LibraryBrowseModel(defaults: gridDefaults(), cache: cache)
            library.replaceServers(servers)
            await library.readingSaved?.value
            let grid = library.grid(kind)
            #expect(!grid.loaded)
            return grid.items.map(\.title)
        }
        save(
            [
                title("Glass Coast", "Drama", added: 1), title("Low Tide", "Crime", added: 2),
                title("North Light", "Drama", year: 1999, added: 3),
            ], as: "touch-movies-titles")
        #expect(await titles(.genre("Drama")) == [])
        #expect(await titles(.decade(2020)) == ["Low Tide", "Glass Coast"])
        save([title("Harbour Lights", "drama", type: "Series", added: 2)], as: "touch-shows-titles")
        #expect(await titles(.genre("Drama")) == ["North Light", "Harbour Lights", "Glass Coast"])
        #expect(await titles(.decade(1990)) == ["North Light"])
        #expect(await titles(.person(title("Actor", "", type: "Person"))) == [])
        save([title("Series", "", type: "Folder")], as: "touch-shows-titles")
        #expect(await titles(.genre("Drama")) == [])
    }

    @Test func aChangeOfChoiceIsKeptAndCutsAtOnce() {
        let defaults = gridDefaults()
        let model = LibraryGridModel(kind: .movies, defaults: defaults)
        model.seed([merged(gridItem("B", year: 2020, added: 2, played: true)), merged(gridItem("A", year: 2021, added: 1))])
        #expect(model.items.map(\.title) == ["B", "A"])
        model.choice.sort = .title; model.choice.ascending = true
        #expect(model.items.map(\.title) == ["A", "B"])
        model.choice.filter = .unwatched
        #expect(model.items.map(\.title) == ["A"])
        #expect(LibraryGridModel(kind: .movies, defaults: defaults).choice == model.choice)
        #expect(LibraryGridModel(kind: .shows, defaults: defaults).choice == GridChoice())
    }

    @Test func oneServerDownLeavesTheOthersTitles() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let up = gridServer("s1", items: [gridItem("Glass Coast", added: 2), gridItem("North Light", added: 1, played: true)])
        let model = LibraryGridModel(kind: .movies, defaults: gridDefaults(), cache: HomeCache(file: folder.appending(path: "home.json")))
        await model.load(servers: [up, gridServer("s2")], failing: ["s2"])
        #expect(model.loaded && !model.failed && model.partial)
        // The grid says titles may be missing, in one line.
        #expect(LibraryGridPresentation(kind: .movies, choice: GridChoice(), items: model.items, servers: [], down: [],
            partial: model.partial).note == EmptyStateWords.incomplete)
        await model.load(servers: [up], failing: [], force: true)
        #expect(!model.partial)
        #expect(model.items.map(\.title) == ["Glass Coast", "North Light"])
        model.choice.filter = .unwatched
        #expect(model.items.map(\.title) == ["Glass Coast"])
        model.choice.filter = .all; model.choice.availableOn = "s2"
        #expect(model.items.isEmpty)
    }

    /// One server off for a week kept a film added to the other out of Movies: any answer but every server's was thrown
    /// away. Its own titles stay as they were last seen, it isn't asked while known to be away, and the page says so.
    @Test func aServerThatIsAwayKeepsItsTitlesWhileTheOthersUpdate() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let films = Locked([gridItem("Glass Coast", added: 2)])
        let asked = Locked(0)
        func server(_ id: String, _ answer: @escaping @Sendable () throws -> [BaseItem]) -> SignedInServer {
            SignedInServer(id: id, name: id, client: JellyfinClient(baseURL: URL(string: "https://\(id).example.com")!,
                identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "t", userID: "alex",
                transport: FakeTransport { _ in (200, try page(answer())) }))
        }
        let servers = [server("s1") { films.value }, server("s2") {
            asked.value += 1
            return [gridItem("North Light", server: "s2", added: 3), gridItem("Glass Coast", server: "s2", added: 1)]
        }]
        let model = LibraryGridModel(kind: .movies, defaults: gridDefaults(), cache: HomeCache(file: folder.appending(path: "home.json")))
        await model.load(servers: servers, failing: [])
        #expect(model.items.map(\.title) == ["North Light", "Glass Coast"] && !model.partial)
        films.value = [gridItem("Kestrel", added: 4), gridItem("Glass Coast", added: 2)]
        await model.load(servers: servers, failing: ["s2"])
        #expect(model.items.map(\.title) == ["Kestrel", "North Light", "Glass Coast"] && model.partial && asked.value == 1)
        #expect(model.items.last?.copies.map(\.serverID) == ["s1", "s2"])
        // By title now, with the server still away: its titles are sorted in too.
        model.choice = GridChoice(sort: .title, ascending: true)
        await model.load(servers: servers, failing: ["s2"])
        #expect(model.items.map(\.title) == ["Glass Coast", "Kestrel", "North Light"])
        // Back: whole again, and asked at once however lately the others were.
        await model.load(servers: servers, failing: [])
        #expect(model.items.count == 3 && !model.partial && asked.value == 2)
    }

    @Test func theSameListAgainLeavesTheGridAlone() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = gridServer("s1", items: [gridItem("Glass Coast", added: 2), gridItem("North Light", added: 1)])
        let model = LibraryGridModel(kind: .movies, defaults: gridDefaults(), cache: HomeCache(file: folder.appending(path: "home.json")))
        await model.load(servers: [server], failing: [])
        let changed = Mutex(false)
        withObservationTracking { _ = model.all } onChange: { changed.withLock { $0 = true } }
        await model.load(servers: [server], failing: [], force: true)
        #expect(model.all.count == 2 && !changed.withLock { $0 })
    }

    /// A film left half way had its bar on its page, and none in Movies or its playlist for five minutes.
    @Test func whatPlayedIsAskedForAgainByTheGridsAndTheOpenedPlaylists() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let position = Locked(Int64(0))
        let server = SignedInServer(id: "s1", name: "s1", client: JellyfinClient(baseURL: URL(string: "https://s1.example.com")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "t", userID: "alex", transport: FakeTransport { _ in
                var film = gridItem("Glass Coast", minutes: 100)
                film.userData = UserData(playbackPositionTicks: position.value); film.playlistItemID = "entry"
                return (200, try page([film]))
            }))
        let library = LibraryBrowseModel(defaults: gridDefaults(), cache: HomeCache(file: folder.appending(path: "home.json")))
        library.replaceServers([server])
        let grid = library.grid(.movies)
        let playlist = library.playlist(ItemCopy(serverID: "s1", item: gridItem("Friday", type: "Playlist")))
        await grid.load(servers: [server], failing: [])
        await playlist.load(servers: [server])
        position.value = 30 * 600_000_000
        await grid.load(servers: [server], failing: [])
        #expect(grid.all.first?.resumeTicks == nil)
        await library.played()
        #expect(playlist.entries.first?.item.resumeTicks == position.value)
        await grid.load(servers: [server], failing: [])
        #expect(grid.all.first?.resumeTicks == position.value)
    }

    @Test func everyServerDownIsAFailureNotAnEmptyLibrary() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = LibraryGridModel(kind: .movies, defaults: gridDefaults(), cache: HomeCache(file: folder.appending(path: "home.json")))
        await model.load(servers: [gridServer("s1"), gridServer("s2")], failing: [])
        #expect(model.failed && model.items.isEmpty)
    }

    /// With no server in reach a page is what is downloaded: of its list, and in Movies and TV Shows also what the list
    /// lacks, as it was never opened or is older than the download (owner, 2026-12-24).
    @Test func withNoServerAPageIsWhatIsDownloaded() {
        func names(_ kind: GridKind, _ list: [MergedItem], _ files: [BaseItem]) -> [String] {
            let model = LibraryGridModel(kind: kind, defaults: gridDefaults())
            model.seed(list)
            model.choice = GridChoice(sort: .title, ascending: true)
            return model.projectedItems({ $0 }, downloaded: files.map { merged($0) }).map(\.title)
        }
        let episodes = ["One", "Two"].map { name in
            var episode = gridItem(name, type: "Episode")
            (episode.seriesID, episode.seriesName) = ("s1-Harbour Lights", "Harbour Lights")
            return episode
        }
        let films = [merged(gridItem("Badlands"), gridItem("Badlands", server: "s2")), merged(gridItem("Cargo"))]
        let files = [gridItem("Badlands", server: "s2"), gridItem("Arrival")] + episodes
        #expect(names(.movies, films, files) == ["Arrival", "Badlands"])
        #expect(names(.movies, [], files) == ["Arrival", "Badlands"])
        #expect(names(.shows, [], files) == ["Harbour Lights"])
        #expect(names(.shows, [merged(gridItem("Harbour Lights", type: "Series")), merged(gridItem("Low Tide", type: "Series"))], files) == ["Harbour Lights"])
        #expect(names(.genre("Drama"), films, files) == ["Badlands"])
        #expect(names(.collections, [merged(gridItem("Fleet", type: "BoxSet"))], files).isEmpty)
    }

    /// The lists on disk are from before what was changed here last, and the downloads have it. Favorites has the film made
    /// one since and not the one taken out, and in Movies each looks as it is, which its page goes by.
    @Test func withNoServerADownloadIsMarkedAsItWasLast() throws {
        func film(
            _ name: String, server: String = "s1", favorite: Bool, at ticks: Int64 = 0, on day: Double = 0
        ) -> BaseItem {
            var film = gridItem(name, server: server)
            film.userData = UserData(
                playbackPositionTicks: ticks, isFavorite: favorite, lastPlayedDate: Date(timeIntervalSince1970: day))
            return film
        }
        func shown(_ kind: GridKind, _ list: [MergedItem]) -> [MergedItem] {
            let model = LibraryGridModel(kind: kind, defaults: gridDefaults())
            model.seed(list)
            model.choice = GridChoice(sort: .title, ascending: true)
            let files = [film("Arrival", favorite: true, at: 9, on: 2), film("Badlands", favorite: false)]
            return model.projectedItems({ $0 }, downloaded: files.map { merged($0) })
        }
        let badlands = merged(film("Badlands", favorite: true))
        #expect(shown(.favorites, [badlands]).map(\.title) == ["Arrival"])
        #expect(shown(.favorites, []).map(\.title) == ["Arrival"])
        let movies = shown(.movies, [merged(film("Arrival", favorite: false, at: 4, on: 1)), badlands])
        #expect(movies.map(\.isFavorite) == [true, false] && movies[0].resumeTicks == 9)
        // The list came after the film was last played here, on another device since. And another server's copy, which may
        // have a heart of its own, stays as it was.
        let both = merged(
            film("Arrival", favorite: false, at: 4, on: 3),
            film("Arrival", server: "s2", favorite: false, at: 2, on: 1))
        let title = try #require(shown(.movies, [both]).first)
        #expect(title.isFavorite && title.copies.map { $0.item.userData?.playbackPositionTicks } == [4, 2])
        #expect(title.copies.map { $0.item.userData?.isFavorite } == [true, false])
    }

    /// Available On is kept between launches: a grid made once that server isn't in use any more (signed out of, or
    /// another person's) had nothing in it.
    @Test func aServerThatLeavesTakesItsAvailableOnWithIt() async {
        let defaults = gridDefaults()
        LibraryGridModel(kind: .movies, defaults: defaults).choice.availableOn = "s2"
        let movies = LibraryBrowseModel(defaults: defaults).grid(.movies)
        #expect(movies.choice.availableOn == "s2")
        await movies.load(servers: [gridServer("s1")], failing: [])
        #expect(movies.choice.availableOn == nil)
    }
}

@MainActor @Suite struct LibraryWordsTests {
    private let servers = [gridServer("s1"), gridServer("s2")]

    @Test func aCollectionSaysNothingWhileItLoadsAndTitlesWhenItHoldsMoreThanMovies() {
        let item = merged(gridItem("Fleet", type: "BoxSet"))
        #expect(LibraryGridPresentation(kind: .collection(item), choice: GridChoice(), items: [], servers: [], down: [], loaded: false).collectionFacts.isEmpty)
        let movies = LibraryGridPresentation(kind: .collection(item), choice: GridChoice(),
            items: [merged(gridItem("A", year: 2019)), merged(gridItem("B", year: 2026))], servers: [], down: [])
        #expect(movies.collectionFacts.first == "2 Movies")
        let mixed = LibraryGridPresentation(kind: .collection(item), choice: GridChoice(),
            items: [merged(gridItem("A", year: 2019)), merged(gridItem("Show", type: "Series", year: 2020))], servers: [], down: [])
        #expect(mixed.collectionFacts.first == "2 Titles")
    }

    /// Few collections have a wide picture of their own: without one the page opened with an empty third of a screen.
    @Test func aCollectionWithoutAPictureShowsOneOfItsTitles() {
        func backdrop(_ box: BaseItem, _ items: [MergedItem], loaded: Bool = true) -> String? {
            LibraryGridPresentation(kind: .collection(merged(box)), choice: GridChoice(), items: items, servers: servers, down: [],
                loaded: loaded).backdrop?.url?.path
        }
        var box = gridItem("Fleet", type: "BoxSet"), film = gridItem("B")
        film.backdropImageTags = ["wide"]
        let items = [merged(gridItem("A")), merged(film)]
        #expect(backdrop(box, items) == "/Items/s1-B/Images/Backdrop")
        // Not one that a later page of titles would replace.
        #expect(backdrop(box, items, loaded: false) == nil)
        box.backdropImageTags = ["own"]
        #expect(backdrop(box, items) == "/Items/s1-Fleet/Images/Backdrop")
    }

    @Test func aPersonsOrAGenresEmptyGridSaysTitles() {
        let person = merged(gridItem("Ines Varga", type: "Person"))
        #expect(LibraryGridPresentation(kind: .person(person), choice: GridChoice(), items: [], servers: [], down: []).emptyTitle == "No Titles")
        #expect(LibraryGridPresentation(kind: .genre("Drama"), choice: GridChoice(availableOn: "s2"), items: [], servers: [], down: []).emptyTitle
            == "No Titles on This Server")
        #expect(LibraryGridPresentation(kind: .movies, choice: GridChoice(), items: [], servers: [], down: []).emptyTitle == "No Movies")
    }

    /// What a grid with nothing in it says, by what narrowed it: the Mac's page and the iPhone's read these.
    @Test func anEmptyGridSaysWhyByItsFilter() {
        func words(_ kind: GridKind, _ choice: GridChoice = GridChoice()) -> String {
            LibraryGridPresentation(kind: kind, choice: choice, items: [], servers: [], down: []).emptyTitle
        }
        #expect(words(.movies) == "No Movies" && words(.collections) == "No Collections")
        #expect(words(.shows, GridChoice(availableOn: "s2")) == "No TV Shows on This Server")
        #expect(words(.movies, GridChoice(filter: .unwatched)) == "Nothing Unwatched")
        #expect(words(.movies, GridChoice(filter: .unwatched, availableOn: "s2")) == "Nothing Unwatched")
        #expect(words(.movies, GridChoice(filter: .favorites)) == "No Favorites")
        #expect(words(.favorites) == "No Favorites" && words(.favorites, GridChoice(favoriteFilter: .shows)) == "No Favorites")
        #expect(words(.shows, GridChoice(genre: "Drama")) == "Nothing in Drama")
        #expect(words(.folder(merged(gridItem("Kids", type: "Folder")))) == "No Titles")
    }

    @Test func aPosterOnAServerThatsDownSaysSo() {
        let poster = LibraryPoster(merged(gridItem("Signal Hill", year: 2021)), servers: [], down: ["s1"])
        #expect(poster.dimmed && poster.accessibilityLabel == "Signal Hill, 2021, Server Unavailable")
    }

    @Test func aNarrowedGridNamesEveryChoiceUnderItsTitle() {
        let choice = GridChoice(filter: .unwatched, availableOn: "s2", genre: "Drama")
        let values = LibraryGridPresentation(kind: .movies, choice: choice, items: [], servers: servers, down: [])
        #expect(values.subtitle == "0 Items, Unwatched, Drama, s2")
        #expect(choice.narrows && !GridChoice().narrows)
        let film = merged(gridItem("A"))
        for kind: GridKind in [.movies, .shows, .genre("Drama"), .person(merged(gridItem("Actor", type: "Person")))] {
            let page = LibraryGridPresentation(kind: kind, choice: GridChoice(), items: [film], servers: servers, down: [])
            #expect(page.subtitle == "1 Item")
        }
        let loading = LibraryGridPresentation(kind: .movies, choice: choice, items: [film], servers: servers, down: [], loaded: false)
        #expect(loading.subtitle == "Unwatched, Drama, s2")
        let failed = LibraryGridPresentation(kind: .movies, choice: GridChoice(), items: [], servers: servers, down: [], failed: true)
        #expect(failed.subtitle.isEmpty)
    }

    @Test func aPageOfDownloadsSaysSoAndAnEmptyOneWhoIsAway() {
        func page(_ items: [MergedItem], loaded: Bool, failed: Bool = false) -> LibraryGridPresentation {
            LibraryGridPresentation(kind: .movies, choice: GridChoice(), items: items, servers: servers, down: ["s1", "s2"],
                loaded: loaded, failed: failed, partial: true, onlyDownloaded: true)
        }
        let film = merged(gridItem("A"))
        #expect(page([film], loaded: true).subtitle == "1 Item, Downloaded")
        #expect(page([film], loaded: false, failed: true).subtitle == "1 Item, Downloaded", "a list that was never asked for")
        #expect(page([], loaded: true).failed, "it said “No Movies”")
        #expect(!page([], loaded: false).failed, "the saved list is still being read")
    }

    @Test func aCollectionSortsAndFiltersItsMembersWithoutRepeatingTheCount() {
        let model = LibraryGridModel(kind: .collection(merged(gridItem("Fleet", type: "BoxSet"))), defaults: gridDefaults())
        model.seed([merged(gridItem("B", played: true)), merged(gridItem("A", server: "s2", favorite: true))])
        model.choice = GridChoice(sort: .title, ascending: true)
        #expect(model.items.map(\.title) == ["A", "B"])
        model.choice.ascending = false
        #expect(model.items.map(\.title) == ["B", "A"])
        model.choice.filter = .unwatched
        #expect(model.items.map(\.title) == ["A"])
        model.choice.filter = .favorites
        model.choice.availableOn = "s1"
        #expect(model.items.isEmpty)
        model.choice.availableOn = "s2"
        let page = LibraryGridPresentation(kind: model.kind, choice: model.choice, items: model.items, servers: servers, down: [])
        #expect(page.subtitle == "Favorites, s2" && page.collectionFacts == ["1 Movie"])
    }

    @Test func aPlaylistRowNamesItsServerOnlyWhereThatTellsTwoApart() {
        var list = gridItem("Rainy Sunday", type: "Playlist"); list.childCount = 6
        let copy = ItemCopy(serverID: "s1", item: list)
        #expect(LibraryPlaylistRow(copy, among: [copy], servers: [gridServer("s1")]).detail == "6 Items")
        #expect(LibraryPlaylistRow(copy, among: [copy], servers: servers).detail == "6 Items, s1")
    }

    @Test func aPlaylistIsRenamedAtOnceAndBackIfRefusedAndDeletedFromTheList() async throws {
        let list = ItemCopy(serverID: "s1", item: gridItem("Rainy Sunday", type: "Playlist"))
        let transport = FakeTransport { request in
            if request.httpMethod == "POST" || request.httpMethod == "DELETE" { return (204, Data()) }
            return (200, try page([list.item]))
        }
        let server = SignedInServer(id: "s1", name: "s1", client: JellyfinClient(baseURL: URL(string: "https://s1.example.com")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "t", userID: "alex", transport: transport))
        let library = LibraryBrowseModel(defaults: gridDefaults())
        library.replaceServers([server])
        #expect(await library.rename(list, to: "  Cozy Night ", failing: []))
        #expect(library.playlist(list).playlist.item.name == "Cozy Night")
        let rename = try #require(transport.requests.first { $0.httpMethod == "POST" })
        #expect(rename.url?.path == "/Playlists/s1-Rainy Sunday")
        #expect(try JSONSerialization.jsonObject(with: rename.httpBody ?? Data()) as? [String: String] == ["Name": "Cozy Night"])
        // Refused: the old name comes back.
        let refusing = SignedInServer(id: "s1", name: "s1", client: JellyfinClient(baseURL: URL(string: "https://s1.example.com")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "t", userID: "alex",
            transport: FakeTransport { _ in (500, Data()) }))
        let model = LibraryPlaylistModel(list)
        #expect(!(await model.rename(to: "Other", servers: [refusing])) && model.playlist.item.name == "Rainy Sunday")
        #expect(await library.delete(list, failing: []))
        #expect(transport.requests.contains { $0.httpMethod == "DELETE" && $0.url?.path == "/Items/s1-Rainy Sunday" })
    }

    @Test func aPlaylistsEpisodesAfterTheOneYoureOnKeepTheirStillsHidden() {
        func episode(_ number: Int, played: Bool = false) -> BaseItem {
            var item = gridItem("E\(number)", type: "Episode", played: played)
            (item.seriesID, item.parentIndexNumber, item.indexNumber) = ("show", 1, number)
            return item
        }
        let entries = [episode(1, played: true), episode(3), episode(5), gridItem("Film")].map { PlaylistEntry(id: $0.id, item: merged($0)) }
        let values = LibraryPlaylistPresentation(playlist: ItemCopy(serverID: "s1", item: gridItem("Mix", type: "Playlist")), entries: entries, servers: [])
        // Home knows E2 is next: E3 and E5 stay hidden; the watched E1 and the movie don't.
        #expect(values.spoilerRows(on: true, known: [merged(episode(2))]) == ["s1-E3", "s1-E5"])
        // Without Home, the playlist's own first unwatched is where you are.
        #expect(values.spoilerRows(on: true, known: []) == ["s1-E5"])
        #expect(values.spoilerRows(on: false, known: []).isEmpty)
        // A poster gives nothing away: only the words stay back.
        let posters = LibraryPlaylistPresentation(
            playlist: values.playlist, entries: entries, servers: [], episodeArtwork: .show)
        #expect(posters.spoilerRows(on: true, known: []).isEmpty && posters.rowsAhead(on: true, known: []) == ["s1-E5"])
    }

    @Test func playlistEntriesNameTheShowAndTheKindInWords() {
        func entry(_ item: BaseItem) -> LibraryPlaylistEntry {
            LibraryPlaylistEntry(PlaylistEntry(id: item.id, item: merged(item)), servers: [])
        }
        var episode = gridItem("The Nest", type: "Episode")
        (episode.seriesName, episode.parentIndexNumber, episode.indexNumber) = ("Field Notes", 2, 3)
        #expect(entry(episode).title == "Field Notes" && entry(episode).detail == "S2, E3 The Nest")
        var season = gridItem("Season 2", type: "Season"); season.seriesName = "Field Notes"
        #expect(entry(season).title == "Field Notes" && entry(season).detail == "Season 2")
        #expect(entry(gridItem("Field Notes", type: "Series", year: 2008)).detail == "TV Show, 2008")
        #expect(entry(gridItem("Far Shore", year: 2025)).detail == "Movie, 2025")
        #expect(entry(gridItem("Northbound", type: "MusicVideo", year: 2019)).detail == "Music Video, 2019")
    }

    @Test func aShowInAPlaylistAddsNoEpisodesLengthAsItsOwn() {
        let show = PlaylistEntry(id: "show", item: merged(gridItem("Field Notes", type: "Series", year: 2008, minutes: 47)))
        let film = PlaylistEntry(id: "film", item: merged(gridItem("Far Shore", year: 2025, minutes: 100)))
        let values = LibraryPlaylistPresentation(playlist: ItemCopy(serverID: "s1", item: gridItem("Mix", type: "Playlist")),
            entries: [show, film], servers: [])
        #expect(values.rows[0].runtime.isEmpty && !values.rows[1].runtime.isEmpty)
        #expect(values.summary == "2 Items, \(values.rows[1].runtime)")
        #expect(LibraryWords.totalRuntime([show.item, film.item]) == LibraryWords.totalRuntime([film.item]))
    }

    @Test func aPlaylistLoadingSaysItsOwnCountNotZero() {
        var list = gridItem("Rainy Sunday", type: "Playlist"); list.childCount = 6
        let copy = ItemCopy(serverID: "s1", item: list)
        #expect(LibraryPlaylistPresentation(playlist: copy, entries: [], servers: [], loaded: false).summary == "6 Items")
        list.childCount = nil
        #expect(LibraryPlaylistPresentation(playlist: ItemCopy(serverID: "s1", item: list), entries: [], servers: [], loaded: false).summary.isEmpty)
        #expect(LibraryPlaylistPresentation(playlist: copy, entries: [], servers: []).summary == "0 Items")
    }

    @Test func favoriteMoviesStaysMoviesWithNoFilterToChange() {
        let library = LibraryBrowseModel(defaults: gridDefaults())
        let movies = library.favoriteGrid(.movies)
        #expect(movies.fixedFavoriteFilter == .movies && movies.choice.favoriteFilter == .movies)
        #expect(library.favoriteGrid(.movies) === movies)
        #expect(library.favoriteGrid(.all).fixedFavoriteFilter == nil && library.favoriteGrid(.all).choice.favoriteFilter == .all)
    }

    @Test func addToPlaylistAsksAgainAfterHalfAMinuteWhileAServerHasntAnswered() async {
        let clock = TestClock()
        let library = LibraryBrowseModel(defaults: gridDefaults(), now: { clock.now })
        let transport = FakeTransport { _ in (500, Data()) }
        let server = SignedInServer(id: "s1", name: "s1", client: JellyfinClient(baseURL: URL(string: "https://s1.example.com")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "t", userID: "alex", transport: transport))
        library.replaceServers([server])
        await library.loadPlaylistsOnce(failing: [])
        #expect(library.playlistsFailed && transport.requests.count == 1)
        await library.loadPlaylistsOnce(failing: [])
        #expect(transport.requests.count == 1)
        clock.now += 31
        await library.loadPlaylistsOnce(failing: [])
        #expect(transport.requests.count == 2)
    }
}

private final class TestClock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
}

@MainActor @Test func aPageThatDidNotAnswerLeavesTheGridToBeAskedAgain() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = FakeTransport { request in
        let start = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "startIndex" }?.value
        guard start == nil || start == "0" else { return (500, Data()) }
        // One page answered of two: the server says 300 titles.
        var json = try JSONSerialization.jsonObject(with: page([gridItem("Glass Coast")])) as! [String: Any]
        json["TotalRecordCount"] = 300
        return (200, try JSONSerialization.data(withJSONObject: json))
    }
    let server = SignedInServer(id: "s1", name: "s1", client: JellyfinClient(baseURL: URL(string: "https://s1.example.com")!,
        identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "t", userID: "alex", transport: transport))
    let model = LibraryGridModel(kind: .movies, defaults: gridDefaults(), cache: HomeCache(file: folder.appending(path: "home.json")))
    await model.load(servers: [server], failing: [])
    #expect(model.items.map(\.title) == ["Glass Coast"])
    let firstPages = { transport.requests.filter { $0.url?.query?.contains("startIndex=0") ?? false }.count }
    let asked = firstPages()
    await model.load(servers: [server], failing: [])
    #expect(firstPages() > asked)
}

/// One page that fails takes only its own titles along. A long list is drawn less and less often, and what stood there
/// at the last time was all that stayed: of twelve hundred titles two hundred that had come were missing too.
@MainActor @Test func aFailedPageTakesOnlyItsOwnTitlesAlong() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let limit = GridRules.query(kind: .movies, sort: .title, ascending: true).limit
    let transport = FakeTransport { request in
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let start = query.first { $0.name == "startIndex" }?.value.flatMap(Int.init) ?? 0
        let count = query.first { $0.name == "limit" }?.value.flatMap(Int.init) ?? 0
        // The server can't read one of these films, whatever else is asked for with it.
        guard !(start..<start + count).contains(limit * 2) else { return (500, Data()) }
        let films = try page((0..<count).map { gridItem("Film \(start + $0)") })
        var json = try #require(JSONSerialization.jsonObject(with: films) as? [String: Any])
        json["TotalRecordCount"] = limit * 6
        return (200, try JSONSerialization.data(withJSONObject: json))
    }
    let client = JellyfinClient(
        baseURL: URL(string: "https://s1.example.com")!,
        identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "t", userID: "alex",
        transport: transport)
    let cache = HomeCache(file: folder.appending(path: "home.json"))
    let model = LibraryGridModel(kind: .movies, defaults: gridDefaults(), cache: cache)
    await model.load(servers: [SignedInServer(id: "s1", name: "s1", client: client)], failing: [])
    #expect(model.items.count == limit * 5 && model.partial)
}

/// A server that fails in the middle of a refresh keeps the titles on screen, so the rest of its pages is no use to anybody.
@MainActor @Test func aRefreshAsksAFailingServerForNoMore() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let failing = Locked(false)
    let transport = FakeTransport { request in
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let start = query.first { $0.name == "startIndex" }?.value.flatMap(Int.init) ?? 0
        let count = query.first { $0.name == "limit" }?.value.flatMap(Int.init) ?? 0
        guard failing.value else { return (200, try page([gridItem("Old Film")])) }
        guard start == 0 else { return (503, Data()) }
        let films = try page((0..<count).map { gridItem("Film \($0)") })
        var json = try #require(JSONSerialization.jsonObject(with: films) as? [String: Any])
        json["TotalRecordCount"] = 20_000
        return (200, try JSONSerialization.data(withJSONObject: json))
    }
    let client = JellyfinClient(
        baseURL: URL(string: "https://s1.example.com")!,
        identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "t", userID: "alex",
        transport: transport)
    let servers = [SignedInServer(id: "s1", name: "s1", client: client)]
    let cache = HomeCache(file: folder.appending(path: "home.json"))
    let model = LibraryGridModel(kind: .movies, defaults: gridDefaults(), cache: cache)
    await model.load(servers: servers, failing: [])
    #expect(model.all.map(\.title) == ["Old Film"])

    failing.value = true
    let before = transport.requests.count
    await model.load(servers: servers, failing: [], force: true)
    // The pages on the way as the first small one fails: 113 before.
    #expect(transport.requests.count - before <= 18)
    #expect(model.all.map(\.title) == ["Old Film"] && model.partial && !model.failed)

    failing.value = false
    await model.load(servers: servers, failing: [])
    #expect(!model.partial)
}

/// With one question in a hundred lost, a list of 20,000 titles was whole in three loads of eight, and none of it was kept.
@MainActor @Test func aPageLostOnTheWayIsAskedForOnceMore() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    // Every page after the first is lost the first time its titles are asked for.
    let tried = Locked<Set<Int>>([]), away = Locked(false), total = Locked(1_050)
    let transport = FakeTransport { request in
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let start = query.first { $0.name == "startIndex" }?.value.flatMap(Int.init) ?? 0
        let count = query.first { $0.name == "limit" }?.value.flatMap(Int.init) ?? 0
        if start > 0, away.value || !tried.value.contains(start) {
            tried.value.formUnion(start..<start + count)
            throw JellyfinError.unreachable
        }
        let films = try page((start..<min(start + count, total.value)).map { gridItem("Film \($0)", year: $0) })
        var json = try #require(JSONSerialization.jsonObject(with: films) as? [String: Any])
        json["TotalRecordCount"] = total.value
        return (200, try JSONSerialization.data(withJSONObject: json))
    }
    let client = JellyfinClient(
        baseURL: URL(string: "https://s1.example.com")!,
        identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "t", userID: "alex",
        transport: transport)
    // Each with a folder of its own, or the second may begin with the list the first one saved.
    func grid(_ name: String) throws -> LibraryGridModel {
        let own = folder.appending(path: name)
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        return LibraryGridModel(
            kind: .movies, defaults: gridDefaults(), cache: HomeCache(file: own.appending(path: "library.json")))
    }
    let model = try grid("whole")
    await model.load(servers: [SignedInServer(id: "s1", name: "s1", client: client)], failing: [])
    #expect(model.all.map(\.title) == (0..<1_050).map { "Film \($0)" } && !model.partial)

    // Gone after the first page: each of the 8 others is asked for, and only the first of them once more in small ones.
    let before = transport.requests.count
    (away.value, total.value) = (true, 10_050)
    let cut = try grid("cut")
    await cut.load(servers: [SignedInServer(id: "s1", name: "s1", client: client)], failing: [])
    #expect(cut.all.count == 200 && cut.partial)
    #expect(transport.requests.count - before <= 20)
}

/// How often a grid's titles changed.
@MainActor private final class Draws {
    private(set) var total = 0
    func count(_ model: LibraryGridModel) {
        withObservationTracking { _ = model.items } onChange: {
            MainActor.assumeIsolated { self.total += 1 }
            Task { @MainActor in self.count(model) }
        }
    }
}

/// A long list is drawn less and less often as its pages land. Its last ones don't wait for a server that is slow to answer.
@MainActor @Test func aWholeListIsShownWhileAnotherServerIsStillSilent() async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let limit = GridRules.query(kind: .movies, sort: .title, ascending: true).limit
    let transport = GatedTransport(FakeTransport { request in
        guard request.url?.host() == "s1.example.com" else { return (200, try page([])) }
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ name: String) -> Int { query.first { $0.name == name }?.value.flatMap(Int.init) ?? 0 }
            // One film for each two hundred of the 8,200.
            let films = stride(from: value("startIndex"), to: value("startIndex") + value("limit"), by: limit).map {
                gridItem("Film \($0)")
            }
            var json = try JSONSerialization.jsonObject(with: page(films)) as! [String: Any]
        json["TotalRecordCount"] = limit * 41
        return (200, try JSONSerialization.data(withJSONObject: json))
    })
    transport.hold { $0.url?.host() == "s2.example.com" }
    let servers = ["s1", "s2"].map { id in
        SignedInServer(id: id, name: id, client: JellyfinClient(baseURL: URL(string: "https://\(id).example.com")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "t", userID: "alex", transport: transport))
    }
    let model = LibraryGridModel(kind: .movies, defaults: gridDefaults(), cache: HomeCache(file: folder.appending(path: "home.json")))
    let draws = Draws()
    draws.count(model)
    let load = Task { await model.load(servers: servers, failing: []) }
    await transport.untilHeld()
    // The last ones are too few more to be drawn for themselves.
    await waitUntil { model.items.count == 41 }
    #expect(transport.held == 1 && draws.total < 20)
    transport.open()
    await load.value
    #expect(model.items.count == 41)
}

/// Each server sorts by its own sort name, without accents: joined by their names, everything after "Élite" on one
/// server landed after the other's Z.
@Test func twoServersListsByTitleStayInOrderPastAnAccentedOne() {
    func titled(_ name: String, sort: String?, server: String) -> BaseItem {
        var item = gridItem(name, server: server)
        item.sortName = sort
        return item
    }
    let s1 = [titled("Brazil", sort: "brazil", server: "s1"), titled("Élite", sort: "elite", server: "s1"), titled("Heat", sort: "heat", server: "s1")]
    let s2 = [titled("Alien", sort: "alien", server: "s2"), titled("Casino", sort: "casino", server: "s2"), titled("Zodiac", sort: "zodiac", server: "s2")]
    let sources = ["s1", "s2"].map { server in
        GridSource(key: "\(server)#0", server: server, client: gridServer(server).client, query: ItemQuery(types: ["Movie"]))
    }
    let expected = ["Alien", "Brazil", "Casino", "Élite", "Heat", "Zodiac"]
    #expect(GridRules.merged(["s1#0": [0: s1], "s2#0": [0: s2]], sources: sources, by: .title, ascending: true).map(\.title) == expected)
    // A list saved before the sort names were asked for.
    let old = (s1 + s2).map { item in var item = item; item.sortName = nil; return merged(item) }
    #expect(GridRules.sorted(old, by: .title, ascending: true).map(\.title) == expected)
}

/// "Mixed Movies and Shows" comes with no type: a server with nothing else had no folders to show. Each view has its
/// own kind of title beside them.
@MainActor @Test(arguments: [(GridKind.movies, ["Glass Coast", "Kids"]), (.shows, ["Harbour Lights", "Kids"])])
func showFoldersListsAMixedLibrary(kind: GridKind, titles: [String]) async throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let transport = FakeTransport { request in
        if request.url?.path == "/UserViews" {
            return (200, try page([BaseItem(id: "mixed", name: "Everything", serverID: "s1", type: "CollectionFolder"),
                BaseItem(id: "channel", name: "Trailers", serverID: "s1", type: "Channel")]))
        }
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard query.contains(URLQueryItem(name: "parentId", value: "mixed")) else { return (400, Data()) }
        let types = query.first { $0.name == "includeItemTypes" }?.value?.components(separatedBy: ",")
        let held = [gridItem("Glass Coast"), gridItem("Harbour Lights", type: "Series"), gridItem("Kids", type: "Folder")]
        return (200, try page(held.filter { types?.contains($0.type.rawValue) != false }))
    }
    let server = SignedInServer(id: "s1", name: "s1", client: JellyfinClient(baseURL: URL(string: "https://s1.example.com")!,
        identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "t", userID: "alex", transport: transport))
    let model = LibraryGridModel(kind: kind, defaults: gridDefaults(), cache: HomeCache(file: folder.appending(path: "home.json")))
    model.showsFolders = true
    await model.load(servers: [server], failing: [])
    #expect(model.items.map(\.title) == titles)
}

/// On Jellyfin 10.11 each count is a database query of its own for every show in the grid; only a folder's row draws one.
@MainActor @Test func onlyAFolderViewAsksTheServerForCounts() {
    let shows = LibraryGridModel(kind: .shows, defaults: gridDefaults())
    #expect(!shows.query.includeCounts)
    shows.showsFolders = true
    #expect(shows.query.includeCounts)
}

@Test func anUnratedTitleSitsAtTheServersEndAndTheTwoListsStillInterleave() {
    let s1 = [gridItem("A", rating: 5), gridItem("B", rating: 7)]
    let s2 = [gridItem("Unrated", server: "s2"), gridItem("C", server: "s2", rating: 6)]
    let sources = ["s1", "s2"].map { server in
        GridSource(key: "\(server)#0", server: server, client: gridServer(server).client, query: ItemQuery(types: ["Movie"]))
    }
    let pages = ["s1#0": [0: s1], "s2#0": [0: s2]]
    #expect(GridRules.merged(pages, sources: sources, by: .rating, ascending: true).map(\.title)
        == ["Unrated", "A", "C", "B"])
}
