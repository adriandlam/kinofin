import Foundation
import KinofinKit
@testable import KinofinModels
import KinofinTestSupport
import Testing

@MainActor @Suite struct BrowsePreferencesTests {
    private let hiddenID = LibraryID(server: "north", item: "private")

    @Test func homeCombinesBuiltInAndPinnedRowsInSavedOrder() throws {
        let library = HomePin(.library(hiddenID), title: "Private")
        let collection = HomePin(.collection(.init(server: "north", item: "box")), title: "Voyages")
        let genre = HomePin(.genre("Drama"), title: "Drama")
        var preferences = BrowsePreferences()
        preferences.home = HomeRows(entries: [
            .init(row: .pin(library)), .init(row: .builtIn(.movies)), .init(row: .pin(collection)),
            .init(row: .builtIn(.watchlist), enabled: false), .init(row: .pin(genre), enabled: false),
            .init(row: .pin(library))
        ])
        let movie = merged(copy("movie"))
        let show = merged(copy("show", type: "Series"))
        let pinItem = merged(copy("pin", server: "south"))
        let home = HomePresentation(snapshot: snapshot(movies: [movie], shows: [show]), watchlist: [], servers: [],
            allServersDown: false, targets: [], preferences: preferences,
            pinned: [library.id: [movie], collection.id: [pinItem], genre.id: [show]])
        #expect(home.shelves.map(\.row) == [.pin(library), .builtIn(.movies), .pin(collection), .builtIn(.shows)])
        #expect(preferences.home.enabledPins == [library, collection])
        #expect(preferences.home.entries.count == HomeShelfKind.allCases.count + 3)
        #expect(try JSONDecoder().decode(BrowsePreferences.self, from: JSONEncoder().encode(preferences)) == preferences)
        let withServerDown = HomePresentation(snapshot: snapshot(movies: [movie]), watchlist: [], servers: [],
            allServersDown: false, targets: [], down: ["north"], preferences: preferences, pinned: [library.id: [movie]])
        #expect(withServerDown.shelves.map(\.row) == [.builtIn(.movies)])
    }

    @Test func aSwitchIsStillReadWhileItsRowIsTakenAway() {
        let pin = HomePin(.genre("Drama"), title: "Drama")
        var rows = HomeRows(entries: HomeRows.defaults + [.init(row: .pin(pin))])
        rows[enabled: .pin(pin.id)] = false
        #expect(rows.enabledPins.isEmpty && rows != HomeRows())
        rows = HomeRows()
        rows[enabled: .pin(pin.id)] = true
        #expect(!rows[enabled: .pin(pin.id)] && rows == HomeRows())
    }

    @Test func twoPinnedRowsOfOneNameSayTheirServer() {
        func library(_ server: String, _ title: String) -> HomeRow {
            .pin(HomePin(.library(LibraryID(server: server, item: "\(server)-\(title)")), title: title))
        }
        let rows = HomeRows(entries: [library("north", "Films"), library("south", "films"), library("south", "Shows"),
            .pin(HomePin(.genre("Films"), title: "Films"))].map { .init(row: $0) })
        let named = rows.named(servers: ["north": "Bristol", "south": "Edinburgh"])
        #expect(named.entries.prefix(4).map(\.row.title) == ["Films (Bristol)", "films (Edinburgh)", "Shows", "Films"])
        #expect(named.entries.map(\.id) == rows.entries.map(\.id))
    }

    /// Without Trakt there is no watchlist to list; its row waits where it was for the day there is.
    @Test func watchlistIsListedOnlyWithTrakt() {
        var rows = HomeRows()
        #expect(rows.listed(watchlist: true).count == 4)
        #expect(rows.listed(watchlist: false).map(\.row) == [.builtIn(.upNext), .builtIn(.movies), .builtIn(.shows)])
        rows.reorder([.builtIn(.shows), .builtIn(.upNext), .builtIn(.movies)])
        #expect(rows.entries.map(\.row) == [.builtIn(.shows), .builtIn(.watchlist), .builtIn(.upNext), .builtIn(.movies)])
    }

    @Test func homeRowsKeepTraktPinsInSavedOrderAndHideThemWithoutListData() throws {
        let pin = HomePin(.traktList(101), title: "Friday Films")
        let row = HomeRow.pin(pin)
        var preferences = BrowsePreferences()
        preferences.home = HomeRows(entries: [.init(row: row), .init(row: .builtIn(.movies))])
        let restored = try JSONDecoder().decode(BrowsePreferences.self, from: JSONEncoder().encode(preferences))
        #expect(restored.home.enabledPins == [pin])

        var movie = copy("movie").item
        movie.providerIDs = ["Tmdb": "1001"]
        let owned = merged(ItemCopy(serverID: "north", item: movie))
        let unowned = TraktTitle(kind: .show, title: "Harbour Lights", year: 2024, ids: .init(trakt: 2, slug: "harbour-lights"))
        let listed = TraktTitle(kind: .movie, title: "The Long Voyage", year: 2026, ids: .init(tmdb: 1001))
        let entries = WatchlistShelf.entries([listed, unowned], held: [owned])
        let home = HomePresentation(snapshot: snapshot(movies: [owned]), watchlist: [], servers: [], allServersDown: false,
            targets: [], preferences: restored, traktLists: [101: entries])
        #expect(home.shelves.map(\.row) == [row, .builtIn(.movies)])
        #expect(home.shelves.first?.tiles?.map(\.item) == [owned, nil])
        let grid = HomeShelfPage(listID: 101, title: pin.title, entries: entries, servers: [])
        #expect(grid.tiles?.map(\.item) == [owned, nil])
        #expect(grid.tiles?.last?.watchlist?.webURL.absoluteString == "https://trakt.tv/shows/harbour-lights")

        let signedOut = HomePresentation(snapshot: snapshot(movies: [owned]), watchlist: [], servers: [], allServersDown: false,
            targets: [], preferences: restored)
        #expect(signedOut.shelves.map(\.row) == [.builtIn(.movies)])

    }

    @Test func hiddenLibrariesFilterHomeAndLibraryAndSearchButKeepVisibleCopiesAndContinueWatching() throws {
        let secret = merged(copy("secret"))
        let shared = merged(copy("same-private"), copy("same-public", server: "south"))
        let episode = merged(copy("episode", type: "Episode", series: "hidden-show"))
        let publicEpisode = merged(copy("episode", type: "Episode", series: "hidden-show", server: "south"))
        let show = merged(copy("hidden-show", type: "Series"))
        let visibility = LibraryVisibility(hidden: [hiddenID], members: [hiddenID: ["secret", "same-private", "hidden-show"]])
        let homeSnapshot = snapshot(movies: [secret, shared], shows: [show], watching: [episode])
        let watchlist = WatchlistEntry(title: TraktTitle(kind: .movie, title: secret.title, year: nil, ids: TraktIDs(trakt: 1)), owned: secret)
        let hiddenPin = HomePin(.library(hiddenID), title: "Private")
        var preferences = BrowsePreferences()
        preferences.home.entries.append(.init(row: .pin(hiddenPin)))
        let home = HomePresentation(snapshot: homeSnapshot, watchlist: [watchlist], servers: [], allServersDown: false,
            targets: [], preferences: preferences, visibility: visibility, pinned: [hiddenPin.id: [shared]])
        #expect(home.hero?.map(\.id) == [shared.id])
        #expect(home.shelves.map(\.row) == [.builtIn(.upNext), .builtIn(.movies)])
        #expect(home.shelves.first?.tiles?.first?.item == episode)
        #expect(home.shelves.last?.tiles?.first?.item?.copies.map(\.serverID) == ["south"])

        let recent = LibraryPresentation(snapshot: homeSnapshot, servers: [], down: [], visibility: visibility)
        #expect(recent.recent?.map(\.id) == [shared.id])
        let grid = LibraryGridModel(kind: .movies)
        grid.seed([secret, shared])
        #expect(grid.projectedItems({ $0 }, visibility: visibility).first?.copies == [shared.copies[1]])

        var found = SearchResults()
        found.top = [secret, show, shared]
        found.episodes = [episode, publicEpisode]
        let search = visibility.search(found)
        #expect(search.top.map(\.id) == [shared.id])
        #expect(search.episodes == [publicEpisode])
        #expect(LibraryVisibility(hidden: [hiddenID]).items([secret, shared]).first?.copies == [shared.copies[1]])
    }

    /// The Mac's shelves (`HomeContents`) and the iPhone's tiles are the same rows with the same titles; a list still
    /// loading holds its place on the Mac.
    @Test func bothAppsDrawTheSameRows() {
        let pin = HomePin(.genre("Drama"), title: "Drama")
        var preferences = BrowsePreferences()
        preferences.home = HomeRows(entries: [.init(row: .pin(pin)), .init(row: .builtIn(.shows)), .init(row: .builtIn(.upNext), enabled: false)])
        preferences.hideWatchedRecentlyAdded = true
        let home = snapshot(movies: [merged(copy("seen", played: true)), merged(copy("secret")), merged(copy("new"))],
            shows: [merged(copy("show", type: "Series"))], watching: [merged(copy("started"))])
        let visibility = LibraryVisibility(hidden: [hiddenID], members: [hiddenID: ["secret"]])
        let pinned = [pin.id: [merged(copy("secret")), merged(copy("drama"))]]
        let mac = HomeContents(snapshot: home, watchlist: [], servers: [], preferences: preferences, visibility: visibility, pinned: pinned)
        let phone = HomePresentation(snapshot: home, watchlist: [], servers: [], allServersDown: false, targets: [], preferences: preferences,
            visibility: visibility, pinned: pinned)
        let titles = mac.rows.map { row -> [String] in if case .items(let items)? = row.titles { items.map(\.id) } else { [] } }
        #expect(titles == [["drama"], ["show"], ["new"]])
        #expect(phone.shelves.map(\.row) == mac.rows.map(\.row) && phone.shelves.map { $0.tiles?.map(\.id) ?? [] } == titles)

        let loading = HomeContents(snapshot: home, watchlist: nil, servers: [])
        #expect(loading.rows.map(\.row) == [.builtIn(.upNext), .builtIn(.watchlist), .builtIn(.movies), .builtIn(.shows)])
        #expect(loading.rows[1].titles == nil && !loading.isEmpty)
    }

    /// The hero is the newest of what is left: with the five newest titles in a hidden library there was none.
    @Test func theHeroIsNeverEmptiedByAHiddenLibrary() {
        let secrets = (1...5).map { merged(copy("secret-\($0)")) }
        var home = snapshot(movies: secrets + [merged(copy("left"))])
        home.hero = secrets
        let visibility = LibraryVisibility(hidden: [hiddenID], members: [hiddenID: Set(secrets.map(\.id))])
        #expect(HomeContents(snapshot: home, watchlist: [], servers: [], visibility: visibility).home?.hero.map(\.id) == ["left"])
        // One marked watched a moment ago stays until Home is read again, as it does with nothing hidden.
        let seen = merged(copy("seen", played: true))
        home.hero = [seen, secrets[0]]
        home.recentMovies = [seen] + home.recentMovies
        #expect(HomeContents(snapshot: home, watchlist: [], servers: [], visibility: visibility).home?.hero.map(\.id) == ["seen", "left"])
    }

    @Test func addRowOffersWhatHomeLacksAndTellsTwoOfANameApart() {
        let films = ["north", "south"].map { HomePin(.library(.init(server: $0, item: "films")), title: "Films") }
        let drama = HomePin(.genre("Drama"), title: "Drama")
        let list = HomePin(.traktList(1), title: "Friday Films")
        let rows = HomeRows(entries: [.init(row: .pin(films[0])), .init(row: .pin(drama))])
        let kinds = HomePinChoices.all(films + [drama, list], in: rows, servers: ["north": "Bristol", "south": "Edinburgh"])
        #expect(kinds.map(\.title) == ["Libraries", "Trakt Lists"])
        #expect(kinds.first?.choices.map(\.server) == ["Edinburgh"] && kinds.last?.choices.map(\.server) == [nil])
    }

    @Test func aPlaylistWithoutAPictureShowsItsSymbol() {
        var list = BaseItem(id: "list", name: "Rainy Evening", serverID: "north", type: .playlist)
        #expect(PlaylistRules.symbol(for: MergedItem(serverID: "north", item: list)) == "list.and.film")
        list.imageTags = ["Primary": "tag"]
        #expect(PlaylistRules.symbol(for: MergedItem(serverID: "north", item: list)) == nil)
        #expect(PlaylistRules.symbol(for: merged(copy("film"))) == nil)
    }

    @Test func watchedUsesJellyfinPlayedAndOnlyFiltersRecentlyAdded() {
        let movie = merged(copy("watched", played: true))
        let show = merged(copy("watched-show", type: "Series", played: true))
        let unwatchedShow = merged(copy("unwatched-show", type: "Series", played: false, unplayedCount: 0))
        let homeSnapshot = snapshot(movies: [movie], shows: [show, unwatchedShow])
        var preferences = BrowsePreferences()
        preferences.hideWatchedRecentlyAdded = true
        let watchlist = WatchlistEntry(title: TraktTitle(kind: .movie, title: movie.title, year: nil, ids: TraktIDs(trakt: 1)), owned: movie)
        let home = HomePresentation(snapshot: homeSnapshot, watchlist: [watchlist], servers: [], allServersDown: false,
            targets: [], preferences: preferences)
        #expect(home.hero?.map(\.id).contains(movie.id) == true)
        #expect(home.shelves.map(\.row) == [.builtIn(.watchlist), .builtIn(.shows)])
        #expect(home.shelves.last?.tiles?.map(\.id) == [unwatchedShow.id])
        let library = LibraryPresentation(snapshot: homeSnapshot, servers: [], down: [], hideWatched: true)
        #expect(library.recent?.map(\.id) == [unwatchedShow.id])
    }

    @Test func episodeArtUsesTheChosenItemAndOnlyStillsAreBlurred() throws {
        var episode = copy("episode", type: "Episode", series: "show").item
        episode.imageTags = ["Primary": "still-tag"]
        episode.seriesPrimaryImageTag = "show-tag"
        episode.seasonID = "season"
        episode.parentIndexNumber = 1
        episode.indexNumber = 3
        var next = copy("next", type: "Episode", series: "show").item
        next.parentIndexNumber = 1
        next.indexNumber = 2
        let client = server("north").client
        let rows = EpisodeArtwork.allCases.map {
            EpisodeRow(item: episode, current: next, position: nil, hideSpoilers: true, client: client, episodeArtwork: $0)
        }
        #expect(rows.compactMap { $0.picture?.url?.path } == ["/Items/episode/Images/Primary", "/Items/season/Images/Primary", "/Items/show/Images/Primary"])
        #expect(rows.map(\.hidden) == [true, false, false])
        // The card over its menu had the synopsis under a poster, which the tile keeps back.
        #expect(rows.map(\.menuSynopsis) == ["", "", ""])
        let shown = EpisodeRow(
            item: next, current: next, position: nil, hideSpoilers: true, client: client, episodeArtwork: .show)
        #expect(shown.menuSynopsis == nil)
        let seasonURL = try #require(rows[1].picture?.url)
        #expect(URLComponents(url: seasonURL, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "tag" } == false)
        episode.seasonID = nil
        #expect(EpisodeArtwork.season.reference(for: episode, width: 360)?.itemID == "show")
        #expect(EpisodeArtwork.show.reference(for: copy("movie").item, width: 360) == nil)
        let searchRow = SearchTitleRow(merged(ItemCopy(serverID: "north", item: episode)),
            servers: [server("north")], episodeArtwork: .show)
        #expect(searchRow.picture?.url?.path == "/Items/show/Images/Primary")
    }

    @Test func preferencesPersistSeparatelyForEachPersonAndResetOnlyHome() {
        let key = "kinofin-tests-browse-\(UUID())"
        let defaults = testDefaults(suiteName: key)!
        defer { defaults.removePersistentDomain(forName: key) }
        let first = TouchBrowsePreferences(defaults: defaults)
        first.select("Alex")
        first.values.home.entries.reverse()
        first.values.hideWatchedRecentlyAdded = true
        first.values.episodeArtwork = .show
        first.setLibrary(hiddenID, shown: false)
        first.select("Sam")
        #expect(first.values == BrowsePreferences())
        first.values.episodeArtwork = .season
        first.select("Alex")
        #expect(first.values.home.entries.first?.row == .builtIn(.shows))
        #expect(first.values.episodeArtwork == .show)
        #expect(first.visibility.hidden == [hiddenID])
        first.values.home = HomeRows()

        let reopened = TouchBrowsePreferences(defaults: defaults)
        reopened.select("Alex")
        #expect(reopened.values.home == HomeRows())
        #expect(reopened.values.hideWatchedRecentlyAdded)
        #expect(reopened.values.episodeArtwork == .show)
        #expect(reopened.values.hiddenLibraries == [hiddenID])
        reopened.select("Sam")
        #expect(reopened.values.episodeArtwork == .season)
    }

    @Test func hiddenMembershipLoadsEveryPageAndGenresOnlyFromVisibleLibraries() async {
        let key = "kinofin-tests-browse-\(UUID())"
        let defaults = testDefaults(suiteName: key)!
        defer { defaults.removePersistentDomain(forName: key) }
        let north = server("north") { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            switch request.url?.path {
            case "/UserViews":
                return (200, Data("""
                    {"Items":[{"Id":"private","Name":"Private","Type":"CollectionFolder","ServerId":"north"},
                    {"Id":"public","Name":"Public","Type":"CollectionFolder","ServerId":"north"}],"TotalRecordCount":2}
                    """.utf8))
            case "/Items":
                #expect(query.contains(URLQueryItem(name: "parentId", value: "private")))
                #expect(query.contains(URLQueryItem(name: "enableImages", value: "false")))
                #expect(query.first { $0.name == "includeItemTypes" }?.value?.components(separatedBy: ",").contains("Episode") == true)
                let id = query.contains(URLQueryItem(name: "startIndex", value: "0")) ? "one" : "two"
                return (200, Data("""
                    {"Items":[{"Id":"\(id)","Name":"\(id)","Type":"Episode","ServerId":"north"}],"TotalRecordCount":2}
                    """.utf8))
            case "/Genres":
                #expect(query.contains(URLQueryItem(name: "parentId", value: "public")))
                return (200, Data("""
                    {"Items":[{"Id":"genre","Name":"History","Type":"Genre","ServerId":"north"}],"TotalRecordCount":1}
                    """.utf8))
            default:
                Issue.record("Unexpected route")
                return (500, Data())
            }
        }
        let folder = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = TouchBrowsePreferences(defaults: defaults, cache: HomeCache(file: folder.appending(path: "home.json")))
        model.select("Alex")
        model.setLibrary(hiddenID, shown: false)
        await model.loadVisibility(servers: [north], skipping: [])
        #expect(model.libraries.map(\.name) == ["Private", "Public"])
        #expect(model.visibleGenres == ["History"])
        #expect(model.visibility.items([merged(copy("one", type: "Episode")), merged(copy("two", type: "Episode")), merged(copy("visible"))]).map(\.id) == ["visible"])

        let reopened = TouchBrowsePreferences(defaults: defaults)
        reopened.select("Alex")
        await reopened.loadLibraries(servers: [north], skipping: ["north"])
        #expect(reopened.libraries.map(\.name) == ["Private", "Public"])
    }

    /// Every new Home comes by here, and asked each server for its libraries and each library that shows for its
    /// genres: with eight of them nine questions more, just as a film ends. An hour does, unless a server comes or
    /// goes. A question that failed is no answer, nor is an empty list: that is what is left when the libraries didn't
    /// come.
    @Test func theGenresAreAskedForOnceAnHour() async throws {
        let key = "kinofin-tests-browse-\(UUID())"
        let defaults = testDefaults(suiteName: key)!
        defer { defaults.removePersistentDomain(forName: key) }
        let folder = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let asked = Locked<[String]>([])
        let names = Locked<[String]?>(nil)
        let north = server("north") { request in
            func list(_ names: [String], _ type: String = "CollectionFolder") -> (Int, Data) {
                let items = names.map { #"{"Id":"\#($0)","Name":"\#($0)","Type":"\#(type)","ServerId":"north"}"# }
                    .joined(separator: ",")
                return (200, Data(#"{"Items":[\#(items)],"TotalRecordCount":\#(names.count)}"#.utf8))
            }
            let path = request.url?.path ?? ""
            if path != "/Items" { asked.value.append(path) }
            switch path {
            case "/UserViews":
                return list(["private", "public"])
            case "/Genres":
                return names.value.map { list($0, "Genre") } ?? (500, Data())
            default: return list([])
            }
        }
        let cache = HomeCache(file: folder.appending(path: "home.json"))
        let model = TouchBrowsePreferences(defaults: defaults, cache: cache)
        let clock = Locked(Date(timeIntervalSince1970: 1_800_000_000))
        model.now = { clock.value }
        model.select("Alex")
        model.setLibrary(hiddenID, shown: false)
        /// What a new Home asks beside the hidden library's own list.
        func home(away: Set<String> = []) async -> [String] {
            asked.value = []
            await model.loadVisibility(servers: [north], skipping: away)
            return asked.value
        }
        let both = ["/UserViews", "/Genres"]
        for answer in [nil, [], ["History"]] {
            #expect(await home() == both)
            names.value = answer
            #expect(await home() == both)
        }
        #expect(model.visibleGenres == ["History"])
        #expect(await home().isEmpty)
        clock.value += 3_599
        #expect(await home().isEmpty)
        clock.value += 1
        #expect(await home() == both)
        #expect(await home(away: ["south"]) == both)
        #expect(await home(away: ["south"]).isEmpty)
        #expect(await home() == both)
        // Another library hidden, or shown again: at once.
        model.setLibrary(LibraryID(server: "south", item: "films"), shown: false)
        #expect(await home() == both)
    }

    /// At every launch the whole server was blank until the hidden library had been listed again, and stayed so when
    /// the server was off.
    @Test func aHiddenLibrarysTitlesAreKnownFromTheLastLaunch() async throws {
        try await withHiddenLibrary(["secret"]) { north, model in
            await model().loadVisibility(servers: [north.server], skipping: [])
            north.failing.value = true
            let next = model()
            let titles = [merged(copy("secret")), merged(copy("visible"))]
            #expect(next.visibility.items(titles).map(\.id) == ["visible"])
            await next.loadVisibility(servers: [north.server], skipping: [])
            #expect(next.visibility.items(titles).map(\.id) == ["visible"])
            // Their account on that server can see other titles: until those are listed the server is held back.
            next.select("Sam")
            next.setLibrary(hiddenID, shown: false)
            #expect(next.visibility.items(titles).isEmpty)
        }
    }

    /// Each refreshed Home calls off the last look at the hidden libraries. A large one never got to its end.
    @Test func aRefreshedHomeLetsTheListingGoOn() async throws {
        try await withHiddenLibrary(["one", "two", "three"]) { north, model in
            let preferences = model()
            north.gate.hold { $0.url?.path == "/Items" }
            let look = Task { await preferences.loadVisibility(servers: [north.server], skipping: []) }
            await north.gate.untilHeld()
            look.cancel()
            north.gate.open()
            await look.value
            #expect(preferences.visibility.items([merged(copy("one")), merged(copy("three")), merged(copy("visible"))]).map(\.id) == ["visible"])
        }
    }

    /// A server slow to list its hidden library, while films keep coming to another: each film put one more listing in
    /// line. One waits, and whoever asks meanwhile shares it.
    @Test func atMostOneListingWaits() async throws {
        try await withHiddenLibrary(["one"]) { north, model in
            let preferences = model()
            north.gate.hold { $0.url?.path == "/Items" }
            let first = Task { await preferences.loadVisibility(servers: [north.server], skipping: []) }
            await north.gate.untilHeld()
            let others = (0..<5).map { _ in
                Task.immediate { await preferences.loadVisibility(servers: [north.server], skipping: []) }
            }
            north.gate.open()
            for look in [first] + others { await look.value }
            #expect(north.pages == 2)
        }
    }

    /// Listed today, a large library costs one request each time: its newest titles, and more only while there are new
    /// ones. After a day it is read to the end, for what came with an older date.
    @Test func aListedLibraryIsOnlyToppedUp() async throws {
        try await withHiddenLibrary(["c", "b", "a"]) { north, model in
            let preferences = model()
            await preferences.loadVisibility(servers: [north.server], skipping: [])
            #expect(north.pages == 3)
            await preferences.loadVisibility(servers: [north.server], skipping: [])
            #expect(north.pages == 4)
            north.titles.value = ["e", "d", "c", "b", "a", "dated back"]
            await preferences.loadVisibility(servers: [north.server], skipping: [])
            #expect(north.pages == 7)
            @MainActor func shown(_ preferences: TouchBrowsePreferences) -> [String] {
                preferences.visibility.items((north.titles.value + ["visible"]).map { merged(copy($0)) }).map(\.id)
            }
            #expect(shown(preferences) == ["dated back", "visible"])

            var saved = try #require(north.cache.loadList("hidden", as: [String: [LibraryID: HiddenMembers]].self))
            saved["Alex"]?[hiddenID]?.listedAt = .now - 90_000
            north.cache.saveList(saved, as: "hidden")
            let tomorrow = model()
            await tomorrow.loadVisibility(servers: [north.server], skipping: [])
            #expect(north.pages == 13 && shown(tomorrow) == ["visible"])
        }
    }

    /// Renaming a library on the server gives it another ID. The old one can't be listed any more, nor shown again in
    /// Settings, so its server stayed blank for good. Only the server's refusal says that: a busy one, whose list of
    /// libraries leaves this one out (the person's My Media does), still has it.
    @Test func aHiddenLibraryRenamedOnTheServerHoldsNothingBack() async throws {
        try await withHiddenLibrary(["secret"]) { north, model in
            let preferences = model()
            await preferences.loadVisibility(servers: [north.server], skipping: [])
            north.id.value = "renamed"
            for (refusal, shown) in [(503, ["visible"]), (400, ["secret", "visible"])] {
                north.refusal.value = refusal
                await preferences.loadVisibility(servers: [north.server], skipping: [])
                #expect(preferences.visibility.items([merged(copy("secret")), merged(copy("visible"))]).map(\.id) == shown)
            }
        }
    }

    /// A server whose library `private` is hidden and holds `titles`, newest first, one to a page. `model`: the app
    /// opened again, as Alex.
    private func withHiddenLibrary(
        _ titles: [String], _ body: @MainActor (HiddenLibraryServer, () -> TouchBrowsePreferences) async throws -> Void
    ) async throws {
        let key = "kinofin-tests-browse-\(UUID())"
        let defaults = testDefaults(suiteName: key)!
        defer { defaults.removePersistentDomain(forName: key) }
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = HiddenLibraryServer(titles: titles, cache: HomeCache(file: folder.appending(path: "home.json")))
        try await body(server) {
            let model = TouchBrowsePreferences(defaults: defaults, cache: server.cache)
            model.select("Alex")
            if model.values.hiddenLibraries.isEmpty { model.setLibrary(hiddenID, shown: false) }
            return model
        }
    }

    @Test func pinnedQueriesPageNewestFirstAndSkipUnavailableServers() async {
        let north = server("north") { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(query.contains(URLQueryItem(name: "sortBy", value: "DateCreated")))
            #expect(query.contains(URLQueryItem(name: "sortOrder", value: "Descending")))
            #expect(query.contains(URLQueryItem(name: "parentId", value: "box")))
            let first = query.contains(URLQueryItem(name: "startIndex", value: "0"))
            return (200, Data("""
                {"Items":[{"Id":"\(first ? "new" : "old")","Name":"\(first ? "New" : "Old")","Type":"Movie",
                "ServerId":"north","DateCreated":"\(first ? "2026" : "2025")-01-01T00:00:00Z"}],"TotalRecordCount":2}
                """.utf8))
        }
        let south = server("south") { _ in Issue.record("A skipped server was contacted"); return (500, Data()) }
        let box = HomePin(.collection(.init(server: "north", item: "box")), title: "Voyages")
        let found = await BrowseSources.titles(
            of: [box], servers: [north, south], skipping: ["south"], visibility: LibraryVisibility())
        #expect(found.rows[box.id]?.map(\.title) == ["New", "Old"] && found.isWhole)
        #expect(HomePin(.genre("Drama"), title: "Drama").libraryQuery?.genres == ["Drama"])
        let library = HomePin(.library(hiddenID), title: "Private").libraryQuery
        #expect(library?.parentID == "private" && library?.types.contains(.boxSet) == true)
        let unavailable = await BrowseSources.titles(
            of: [box], servers: [north, south], skipping: ["north"], visibility: LibraryVisibility())
        #expect(unavailable.rows.isEmpty)
        // One that failed: its row is asked for again as Home comes back.
        let failed = await BrowseSources.titles(
            of: [box], servers: [server("north")], skipping: [], visibility: LibraryVisibility())
        #expect(failed.rows[box.id]?.isEmpty == true && !failed.isWhole)
    }

    /// Until what a server's hidden libraries hold is known, none of its titles may show: a genre's row read ten pages of
    /// twenty there, and threw them all away.
    /// Once they are known, the libraries that show are asked and not the whole server: a film that had just come to
    /// the hidden one, which nobody knew of yet, stood in the row.
    @Test func aServerWhoseHiddenTitlesAreUnknownIsNotAskedForAGenre() async {
        let hidden = LibraryID(server: "north", item: "private")
        let north = server("north") { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let titles = query.contains(URLQueryItem(name: "parentId", value: "films")) ? ["old"] : ["new", "old"]
            let items = titles.map { #"{"Id":"\#($0)","Name":"\#($0)","Type":"Movie","ServerId":"north"}"# }
            let page = #"{"Items":[\#(items.joined(separator: ","))],"TotalRecordCount":\#(items.count)}"#
            return (200, Data(page.utf8))
        }
        let drama = HomePin(.genre("Drama"), title: "Drama")
        let libraries = ["films", "private"].map { id in
            var library = BaseItem(id: id, name: id, serverID: "north", type: "CollectionFolder")
            library.collectionType = "movies"
            return ItemCopy(serverID: "north", item: library)
        }
        func titles(_ visibility: LibraryVisibility) async -> [String]? {
            await BrowseSources.titles(
                of: [drama], servers: [north], skipping: [], visibility: visibility, libraries: libraries
            ).rows[drama.id]?.map(\.title)
        }
        #expect(await titles(LibraryVisibility(hidden: [hidden])) == nil)
        #expect(await titles(LibraryVisibility(hidden: [hidden], members: [hidden: []])) == ["old"])
        #expect(await titles(LibraryVisibility())?.sorted() == ["new", "old"])
    }

    /// One server that is asleep held every row added to Home up for ten seconds. The other's titles come without it, and
    /// its own join them when it answers after all.
    @Test(.timeLimit(.minutes(1))) func aServerThatIsAsleepHoldsUpNoAddedRow() async {
        func films(_ id: String) -> FakeTransport {
            let film = #"{"Id":"\#(id)","Name":"\#(id)","Type":"Movie","ServerId":"\#(id)"}"#
            return FakeTransport { _ in (200, Data(#"{"Items":[\#(film)],"TotalRecordCount":1}"#.utf8)) }
        }
        func server(_ id: String, _ transport: any HTTPTransport) -> SignedInServer {
            SignedInServer(
                id: id, name: id,
                client: JellyfinClient(
                    baseURL: URL(string: "https://\(id).example.com")!,
                    identity: ClientIdentity(deviceID: "d", deviceName: "Mac"), token: "t", userID: "u", transport: transport))
        }
        let asleep = GatedTransport(films("south"))
        asleep.hold { _ in true }
        let genre = HomePin(.genre("Drama"), title: "Drama")
        let box = HomePin(.collection(.init(server: "south", item: "box")), title: "Voyages")
        var early: [[HomePin.Source: [String]]] = []
        let rows = await BrowseSources.titles(
            of: [genre, box], servers: [server("south", asleep), server("north", films("north"))], skipping: [],
            visibility: LibraryVisibility()
        ) {
            early.append($0.mapValues { $0.map(\.title) })
            asleep.open()
        }.rows
        #expect(early.first == [genre.id: ["north"]])
        #expect(Set(rows[genre.id]?.map(\.title) ?? []) == ["north", "south"] && rows[box.id]?.map(\.title) == ["south"])
    }

    /// An added row that shows nothing went on waiting for the server that is asleep: the first to answer had none for
    /// it, or all its titles are in a library just hidden. One on screen stays as it is until all have answered.
    @Test func anAddedRowThatShowsNothingTakesWhatIsIn() async throws {
        try await withHiddenLibrary(["secret"]) { north, model in
            let preferences = model()
            await preferences.loadVisibility(servers: [north.server], skipping: [])
            let load = HomePinLoad(person: "Alex", preferences: preferences, home: HomeModel(cache: north.cache))
            let anime = HomePin.Source.genre("Anime")
            @MainActor func row(after old: [String]) -> [String]? {
                let kept = old.map { merged(copy($0)) }
                return load.early([anime: [merged(copy("new"))]], over: [anime: kept])[anime]?.map(\.id)
            }
            #expect(row(after: []) == ["new"] && row(after: ["secret"]) == ["new"])
            #expect(row(after: ["secret", "old"]) == ["secret", "old"])
        }
    }

    /// Add Row said Loading… for each question in turn, ten seconds apiece with a server that is asleep. All of them go
    /// out at once, the libraries too: a server may have come since they were last read.
    @Test(.timeLimit(.minutes(1))) func whatCanBeAddedToHomeIsAskedAtOnce() async throws {
        let key = "kinofin-tests-browse-\(UUID())"
        let defaults = try #require(testDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        func transport(_ id: String) -> FakeTransport {
            FakeTransport { request in
                let item =
                    switch request.url?.path {
                    case "/UserViews":
                        #""Id":"films","Name":"Films \#(id)","Type":"CollectionFolder","CollectionType":"movies""#
                    case "/Genres": #""Id":"g","Name":"Drama","Type":"Genre""#
                    default: #""Id":"box","Name":"Voyages","Type":"BoxSet""#
                    }
                return (200, Data(#"{"Items":[{\#(item),"ServerId":"\#(id)"}],"TotalRecordCount":1}"#.utf8))
            }
        }
        func server(_ id: String, _ transport: any HTTPTransport) -> SignedInServer {
            SignedInServer(
                id: id, name: id,
                client: JellyfinClient(
                    baseURL: URL(string: "https://\(id).example.com")!,
                    identity: ClientIdentity(deviceID: "d", deviceName: "Mac"), token: "t", userID: "u", transport: transport))
        }
        let north = server("north", transport("north"))
        let asleep = GatedTransport(transport("south"))
        asleep.hold { _ in true }
        let model = TouchBrowsePreferences(defaults: defaults)
        model.select("Alex")
        await model.loadLibraries(servers: [north], skipping: [])
        let asking = Task { await model.pinOptions(servers: [north, server("south", asleep)], skipping: []) }
        await asleep.untilHeld(3)
        #expect(asleep.held == 3)
        asleep.open()
        #expect(await asking.value.map(\.title) == ["Films north", "Films south", "Voyages", "Voyages", "Drama"])
    }

    /// The oldest has no name. Asked for again, alone, it read as a server that failed, and the row was empty.
    @Test func aPinnedRowKeepsTheTitlesBeforeOneThatCannotBeRead() async {
        let entries = [#"{"Id":"new","Name":"New","Type":"Movie","ServerId":"north"}"#, #"{"Id":"nameless","Type":"Movie","ServerId":"north"}"#]
        let north = server("north") { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let start = query.first { $0.name == "startIndex" }?.value.flatMap(Int.init) ?? 0
            return (200, Data(#"{"Items":[\#(entries.dropFirst(start).joined(separator: ","))],"TotalRecordCount":2}"#.utf8))
        }
        let box = HomePin(.collection(.init(server: "north", item: "box")), title: "Voyages")
        let found = await BrowseSources.titles(
            of: [box], servers: [north], skipping: [], visibility: LibraryVisibility())
        #expect(found.rows[box.id]?.map(\.title) == ["New"])
    }

    private func snapshot(movies: [MergedItem], shows: [MergedItem] = [], watching: [MergedItem] = []) -> HomeSnapshot {
        HomeSnapshot(hero: movies + shows, continueWatching: watching, nextUp: [], recentMovies: movies, recentShows: shows, savedAt: .now)
    }

    private func copy(_ id: String, type: String = "Movie", series: String? = nil, server: String = "north",
        played: Bool = false, unplayedCount: Int? = nil) -> ItemCopy {
        var item = BaseItem(id: id, name: id, serverID: server, type: ItemKind(rawValue: type))
        item.seriesID = series
        item.userData = UserData(played: played, unplayedItemCount: unplayedCount)
        return ItemCopy(serverID: server, item: item)
    }

    private func merged(_ copies: ItemCopy...) -> MergedItem { MergedItem(id: copies[0].item.id, copies: copies) }

    private func server(_ id: String, respond: @escaping @Sendable (URLRequest) throws -> (Int, Data) = { _ in (500, Data()) }) -> SignedInServer {
        SignedInServer(id: id, name: id, client: JellyfinClient(baseURL: URL(string: "https://\(id).invalid")!,
            identity: ClientIdentity(deviceID: "test", deviceName: "Test"), token: "fixture", userID: "alex",
            transport: FakeTransport(respond)))
    }
}

/// The server `north`, whose library `private` lists one title to a page, newest first.
private final class HiddenLibraryServer: Sendable {
    let titles: Locked<[String]>
    let id = Locked("private")
    let failing = Locked(false)
    /// Jellyfin's answer for a library it no longer has.
    let refusal = Locked(400)
    let cache: HomeCache
    let gate: GatedTransport
    let server: SignedInServer
    private let sent: FakeTransport
    /// How many pages of the library were asked for.
    var pages: Int { sent.requests.count { $0.url?.path == "/Items" } }

    init(titles list: [String], cache: HomeCache) {
        let titles = Locked(list), id = id, failing = failing, refusal = refusal
        self.titles = titles
        self.cache = cache
        sent = FakeTransport { request in
            guard !failing.value else { throw JellyfinError.unreachable }
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
            switch request.url?.path {
            case "/UserViews":
                return (200, Data(#"{"Items":[{"Id":"\#(id.value)","Name":"Private","Type":"CollectionFolder","ServerId":"north"}],"TotalRecordCount":1}"#.utf8))
            case "/Items":
                guard value("parentId") == id.value else { return (refusal.value, Data()) }
                #expect(value("sortBy") == "DateCreated" && value("sortOrder") == "Descending")
                let start = value("startIndex").flatMap(Int.init) ?? 0
                let page = titles.value.dropFirst(start).prefix(1).map { #"{"Id":"\#($0)","Name":"\#($0)","Type":"Movie","ServerId":"north"}"# }
                return (200, Data(#"{"Items":[\#(page.joined())],"TotalRecordCount":\#(titles.value.count)}"#.utf8))
            default: return (200, Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8))
            }
        }
        gate = GatedTransport(sent)
        server = SignedInServer(id: "north", name: "north", client: JellyfinClient(baseURL: URL(string: "https://north.invalid")!,
            identity: ClientIdentity(deviceID: "test", deviceName: "Test"), token: "fixture", userID: "alex", transport: gate))
    }
}
