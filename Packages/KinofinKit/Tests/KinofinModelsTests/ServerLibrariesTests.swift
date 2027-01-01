import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit
@testable import KinofinModels

private func library(
    _ name: String, _ kind: CollectionKind?, on server: String = "bristol", type: ItemKind = .collectionFolder
) -> BaseItem {
    var item = BaseItem(id: "\(server)-\(name)", name: name, serverID: server, type: type)
    item.collectionType = kind
    return item
}
private func copy(_ item: BaseItem) -> ItemCopy { ItemCopy(serverID: item.serverID, item: item) }
private func id(_ library: BaseItem) -> LibraryID { LibraryID(server: library.serverID, item: library.id) }

private func clip(_ name: String, _ type: ItemKind = .video, seconds: Int64? = 200, year: Int? = nil) -> BaseItem {
    var item = BaseItem(id: name, name: name, serverID: "bristol", type: type)
    item.runTimeTicks = seconds.map { $0 * 10_000_000 }
    item.productionYear = year
    return item
}
private func merged(_ item: BaseItem) -> MergedItem { MergedItem(serverID: item.serverID, item: item) }

private func answer(_ items: [BaseItem]) throws -> (Int, Data) {
    let json: [String: Any] = [
        "Items": try items.map { try JSONSerialization.jsonObject(with: JellyfinJSON.encoder.encode($0)) },
        "TotalRecordCount": items.count,
    ]
    return (200, try JSONSerialization.data(withJSONObject: json))
}
private func asked(_ request: URLRequest, _ name: String) -> String? {
    URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
}
/// `name`: "Bristol"; its ID is that in small letters.
private func server(_ name: String, _ transport: any HTTPTransport = FakeTransport { _ in (500, Data()) })
    -> SignedInServer
{
    SignedInServer(
        id: name.lowercased(), name: name,
        client: JellyfinClient(
            baseURL: URL(string: "https://\(name.lowercased()).example.com")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "t", userID: "alex",
            transport: transport))
}
/// Answers with its libraries, and with what `held` says a library or folder has, of the types asked for.
private func server(_ name: String, libraries: [BaseItem], held: [String: [BaseItem]] = [:]) -> (
    SignedInServer, FakeTransport
) {
    let transport = FakeTransport { request in
        if request.url?.path == "/UserViews" { return try answer(libraries) }
        guard request.url?.path == "/Items" else { return (200, Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8)) }
        let types = asked(request, "includeItemTypes")?.components(separatedBy: ",") ?? []
        return try answer((held[asked(request, "parentId") ?? ""] ?? []).filter { types.contains($0.type.rawValue) })
    }
    return (server(name, transport), transport)
}

private let films = library("Movies", .movies)
private let television = library("TV Shows", .tvShows)

@Suite struct ServerLibrariesTests {
    private func page(_ libraries: [BaseItem], servers: [String] = ["Bristol"], hidden: Set<LibraryID> = [])
        -> ServerLibraries
    {
        ServerLibraries(
            libraries.map(copy), servers: servers.map { server($0) }, visibility: LibraryVisibility(hidden: hidden))
    }

    /// Movies and TV Shows have all of it already. Music is none of theirs, and no reason for a page.
    @Test func aServerWithOneLibraryOfFilmsAndOneOfShowsGetsNoRow() {
        #expect(!page([]).isOffered)
        #expect(
            !page([
                films, television, library("Music", .music), library("Collections", .boxSets),
                library("Playlists", .playlists),
            ]).isOffered)
        #expect(
            !page(
                [
                    films, television, library("Movies", .movies, on: "edinburgh"),
                    library("Series", .tvShows, on: "edinburgh"),
                ],
                servers: ["Bristol", "Edinburgh"]
            ).isOffered)
    }

    @Test(arguments: [
        ("Anime", CollectionKind.tvShows), ("Kids", nil), ("Home Videos", .homeVideos), ("Concerts", .musicVideos),
    ])
    func anyOtherLibraryBringsTheRow(name: String, kind: CollectionKind?) {
        #expect(page([films, television, library(name, kind)]).isOffered)
        #expect(
            !page([films, television, library(name, kind)], hidden: [id(library(name, kind))]).isOffered,
            "Hidden, it brings nothing")
    }

    @Test func librariesKeepTheServersNamesAndOrder() {
        let own = [
            library("Kids", nil), films, library("Collections", .boxSets),
            library("Live TV", "livetv", type: .userView),
            library("Folders", "folders", type: .userView), library("Anime", .tvShows), television,
        ]
        let libraries = page(own)
        #expect(libraries.sections.map(\.title) == [nil])
        #expect(libraries.sections[0].libraries.map(\.item.name) == ["Kids", "Movies", "Anime", "TV Shows"])
        #expect(
            libraries.note == nil,
            "Collections and playlists have pages of their own, and nothing is wrong with Live TV")
    }

    @Test func twoServersLibrariesOfOneNameStayTwo() {
        let shows = library("Kids", .tvShows, on: "edinburgh")
        let libraries = page([shows, library("Kids", nil)], servers: ["Bristol", "Edinburgh"])
        #expect(libraries.sections.map(\.title) == ["Bristol", "Edinburgh"])
        #expect(libraries.sections.map { $0.libraries.map(\.serverID) } == [["bristol"], ["edinburgh"]])
        // Each opens its own server's, and remembers its own sort.
        let grids = libraries.sections.map { GridKind.library($0.libraries[0]) }
        #expect(Set(grids.map(\.memory)).count == 2)
        #expect(
            page([shows, library("Kids", nil)], servers: ["Bristol", "Edinburgh"], hidden: [id(shows)]).sections.map(
                \.id) == ["bristol"])
    }

    @Test func whatKinofinCannotPlayIsNamedOnceInOneLine() {
        let audiobooks = library("Audiobooks", .books)
        let own = [films, library("Music", .music), audiobooks, library("Music", .music, on: "edinburgh")]
        let libraries = page(own, servers: ["Bristol", "Edinburgh"])
        #expect(libraries.note == "Not shown: Music and Audiobooks. Kinofin plays video only.")
        #expect(libraries.sections.flatMap(\.libraries).map(\.item.name) == ["Movies"])
        #expect(
            page(own, servers: ["Bristol", "Edinburgh"], hidden: [id(audiobooks)]).note
                == "Not shown: Music. Kinofin plays video only.")
        let listed = own.map { BrowseLibrary(id: id($0), name: $0.name, kind: $0.collectionType) }
        #expect(ServerLibraries.note(listed) == libraries.note)
    }

    /// Settings hides what shows somewhere, Collections and Playlists too.
    /// A list saved before kinds were kept is whole.
    @Test func settingsListsWhatCanBeHidden() throws {
        func listed(_ kind: CollectionKind?) -> BrowseLibrary {
            BrowseLibrary(id: LibraryID(server: "bristol", item: "1"), name: "One", kind: kind)
        }
        let kinds: [CollectionKind?] = [
            .movies, .tvShows, nil, .homeVideos, .musicVideos, .boxSets, .playlists, .music, .books, .photos, "livetv",
        ]
        #expect(
            kinds.filter { listed($0).canHide } == [
                .movies, .tvShows, nil, .homeVideos, .musicVideos, .boxSets, .playlists,
            ])
        #expect(kinds.filter { listed($0).canPin } == [.movies, .tvShows, nil, .homeVideos, .musicVideos, .boxSets])
        let old = Data(#"[{"id":{"server":"bristol","item":"1"},"name":"One"}]"#.utf8)
        #expect(try JSONDecoder().decode([BrowseLibrary].self, from: old) == [listed(nil)])
    }

    @Test func theRowIsTheLastOfItsGroupAndMovesAndHidesLikeTheOthers() {
        let group = LibraryLink.Group.catalog
        #expect(group.rows(hasSeerr: true, hasTrakt: true) == [.movies, .shows, .collections, .genres])
        #expect(
            group.rows(hasSeerr: true, hasTrakt: true, hasLibraries: true) == [
                .movies, .shows, .collections, .genres, .libraries,
            ])
        #expect(
            group.rows(hasSeerr: true, hasTrakt: true, hasLibraries: true, order: ["libraries", "shows"]).prefix(2) == [
                .libraries, .shows,
            ])
        #expect(
            !group.rows(hasSeerr: true, hasTrakt: true, hasLibraries: true, hidden: ["libraries"]).contains(.libraries))
        // An order saved before the row was there leaves it in its own place.
        #expect(
            group.rows(hasSeerr: true, hasTrakt: true, hasLibraries: true, order: ["genres", "movies"]).last
                == .libraries)
        #expect(LibraryDestination.link(.libraries) == .libraries)
    }

    @Test func itsRowStandsAfterTVShows() {
        let group = LibraryLink.Group.catalog
        func rows(order: [String] = [], hidden: Set<String> = []) -> [LibraryLink.Kind] {
            group.rows(hasSeerr: true, hasTrakt: true, hasLiveTV: true, order: order, hidden: hidden)
        }
        #expect(!group.rows(hasSeerr: true, hasTrakt: true, hasLibraries: true).contains(.liveTV))
        #expect(rows() == [.movies, .shows, .liveTV, .collections, .genres])
        // An order saved before there was one names every other row.
        #expect(rows(order: ["genres", "shows", "movies", "collections"]).last == .liveTV)
        #expect(rows(hidden: ["liveTV"]) == [.movies, .shows, .collections, .genres])
        #expect(LibraryDestination.link(.liveTV) == .liveTV && LibraryDestination.link(.playlists) == .playlists)
        #expect(LibraryDestination.item(merged(clip("Harbour News", .channel))) == .liveTV)
    }
}

/// Home asks for the libraries at each refresh and keeps them, so the page asks for nothing.
@MainActor @Suite struct HomeLibrariesTests {
    /// Jellyfin lists the view for who may watch, once there is a tuner. A server that is away keeps its row.
    @Test func liveTVComesFromTheViews() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let views = Locked("livetv-views.json")
        let bristol = server(
            "Bristol",
            FakeTransport { request in
                if views.value.isEmpty { throw JellyfinError.unreachable }
                guard request.url?.path == "/UserViews" else { return try answer([]) }
                return (200, Fixture.data(views.value))
            })
        let home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")))
        await home.replaceServers([bristol, server("Edinburgh", libraries: [films]).0])
        #expect(home.liveTVServers.isEmpty)
        await home.refresh()
        #expect(home.liveTVServers.map(\.id) == ["bristol"])
        views.value = ""
        await home.refresh()
        #expect(home.failingIDs == ["bristol"] && home.liveTVServers.map(\.id) == ["bristol"])
        views.value = "livetv-views-no-live-tv.json"
        await home.refresh()
        #expect(home.liveTVServers.isEmpty)
    }

    @Test func homeKeepsTheLibrariesOfAServerThatIsAwayAndForgetsASignedOutOnes() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = HomeCache(file: folder.appending(path: "home.json"))
        let away = Locked(false)
        let (bristol, asks) = server(
            "Bristol",
            libraries: [films, television, library("Trailers", nil, type: "Channel"), library("Anime", .tvShows)])
        let edinburgh = server(
            "Edinburgh",
            FakeTransport { request in
                if away.value { throw JellyfinError.unreachable }
                return try answer(
                    request.url?.path == "/UserViews"
                        ? [library("Anime", nil, on: "edinburgh"), library("Music", .music, on: "edinburgh")] : [])
            })
        let home = HomeModel(cache: cache)
        await home.replaceServers([bristol, edinburgh])
        #expect(!home.serverLibraries(visibility: LibraryVisibility()).isOffered && home.mayHaveClips("bristol"))
        await home.refresh()
        let page = home.serverLibraries(visibility: LibraryVisibility())
        #expect(
            page.sections.map { $0.libraries.map(\.item.name) } == [["Movies", "TV Shows", "Anime"], ["Anime"]]
                && page.isOffered)
        #expect(page.note == "Not shown: Music. Kinofin plays video only.")
        #expect(asks.requests.filter { $0.url?.path == "/UserViews" }.count == 1, "No request of the page's own")
        #expect(!home.mayHaveClips("bristol") && home.mayHaveClips("edinburgh"))

        away.value = true
        await home.refresh()
        #expect(home.failingIDs == ["edinburgh"] && home.serverLibraries(visibility: LibraryVisibility()) == page)
        // Opened again with that server still away.
        let next = HomeModel(cache: cache)
        await next.replaceServers([bristol, edinburgh])
        #expect(next.serverLibraries(visibility: LibraryVisibility()) == page)
        await next.refresh()
        #expect(next.serverLibraries(visibility: LibraryVisibility()) == page)

        await next.replaceServers([bristol])
        #expect(Set(next.libraries.map(\.serverID)) == ["bristol"])
        #expect(next.serverLibraries(visibility: LibraryVisibility()).sections.map(\.title) == [nil])
    }

    /// A row on Home keeps a library's ID and name. Its page is the one Libraries opens, or stands in till Home knows
    /// it.
    @Test func anAddedLibrarysPageIsTheLibrarysOwn() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")))
        let clips = library("Home Videos", .homeVideos)
        #expect(home.grid(library: id(clips), title: "Home Videos").title == "Home Videos")
        await home.replaceServers([server("Bristol", libraries: [films, clips]).0])
        await home.refresh()
        #expect(home.grid(library: id(clips), title: "Old Name") == .library(copy(clips)))
    }

    /// The same library is the same page, whatever else the server says of it that day.
    @Test func aNewPictureOnTheServerOpensNoSecondPage() {
        var today = library("Anime", .tvShows)
        today.imageTags = ["Primary": "new"]
        today.recursiveItemCount = 40
        #expect(today.asLibrary == library("Anime", .tvShows).asLibrary && today.asLibrary.collectionType == .tvShows)
    }
}

@MainActor @Suite struct LibraryPageTests {
    private func defaults() -> UserDefaults { testDefaults(suiteName: "libraries-\(UUID().uuidString)")! }

    @Test func aLibrarysPageHasWhatThatLibraryHoldsOfEveryKindKinofinPlays() async {
        let kids = library("Kids", nil)
        let song = BaseItem(id: "song", name: "Song", serverID: "bristol", type: "Audio")
        let film = BaseItem(id: "film", name: "Low Tide", serverID: "bristol", type: .movie)
        let show = BaseItem(id: "show", name: "Harbour Lights", serverID: "bristol", type: .series)
        let (bristol, asks) = server(
            "Bristol", libraries: [kids], held: [kids.id: [film, show, clip("Beach Day"), song]])
        let (edinburgh, others) = server("Edinburgh", libraries: [], held: [kids.id: [film]])
        let grid = LibraryGridModel(kind: .library(copy(kids)), defaults: defaults())
        await grid.load(servers: [bristol, edinburgh], failing: [])
        #expect(
            Set(grid.items.map(\.title)) == ["Low Tide", "Harbour Lights", "Beach Day"] && grid.loaded && !grid.failed)
        #expect(others.requests.isEmpty, "Another server has none of it")
        #expect(asks.requests.allSatisfy { asked($0, "parentId") == kids.id && asked($0, "recursive") == "true" })
    }

    @Test func aLibraryWhoseServerIsAwayCannotBeReachedAndIsNotEmpty() async {
        let grid = LibraryGridModel(kind: .library(copy(library("Kids", nil))), defaults: defaults())
        await grid.load(servers: [server("Bristol")], failing: ["bristol"])
        #expect(grid.failed && grid.items.isEmpty)
    }

    /// Home videos are kept by folder, everything else by title, and each library remembers what was chosen on it.
    @Test func showFoldersIsEachLibrarysOwn() async {
        let clips = library("Home Videos", .homeVideos)
        let anime = library("Anime", .tvShows)
        let trip = BaseItem(id: "trip", name: "2024", serverID: "bristol", type: .folder)
        let album = BaseItem(id: "album", name: "Weddings", serverID: "bristol", type: .photoAlbum)
        let photo = BaseItem(id: "photo", name: "IMG 1", serverID: "bristol", type: "Photo")
        let (bristol, asks) = server(
            "Bristol", libraries: [clips, anime],
            held: [clips.id: [clip("Birthday"), photo, album, trip], album.id: [photo, clip("Vows")]])
        let kept = defaults()
        let grid = LibraryGridModel(kind: .library(copy(clips)), defaults: kept)
        #expect(
            grid.showsFolders == true
                && LibraryGridModel(kind: .library(copy(anime)), defaults: kept).showsFolders == false)
        await grid.load(servers: [bristol], failing: [])
        #expect(asks.requests.last.flatMap { asked($0, "recursive") } == "false")
        #expect(Set(grid.items.map(\.title)) == ["2024", "Weddings", "Birthday"], "No photo")
        // An album opens as a folder does, with its videos.
        #expect(LibraryDestination.item(merged(album)) == .grid(.folder(merged(album))))
        let inside = LibraryGridModel(kind: .folder(merged(album)), defaults: kept)
        await inside.load(servers: [bristol], failing: [])
        #expect(inside.items.map(\.title) == ["Vows"])

        grid.showsFolders = false
        #expect(grid.query.recursive && grid.query.types == ItemKind.libraryTitles)
        grid.choice.sort = .title
        let again = LibraryGridModel(kind: .library(copy(clips)), defaults: kept)
        #expect(again.showsFolders == false && again.choice.sort == .title)
        #expect(LibraryGridModel(kind: .library(copy(anime)), defaults: kept).choice == GridChoice())
        #expect(
            LibraryGridModel(kind: .movies, defaults: kept).showsFolders == false
                && Preferences(defaults: kept).folderViews.isEmpty)
        // Libraries a server shows as one are no folder on its disk.
        #expect(
            LibraryGridModel(kind: .library(copy(library("All Videos", .homeVideos, type: .userView))), defaults: kept)
                .showsFolders == nil)
    }

    /// Movies and TV Shows by folder have a mixed library's folders too, and beside them their own kind of title alone.
    @Test func showFoldersListsAMixedLibrarysFolders() async {
        let kids = library("Kids", nil)
        let held = [
            BaseItem(id: "folder", name: "Holidays", serverID: "bristol", type: .folder),
            BaseItem(id: "film", name: "Low Tide", serverID: "bristol", type: .movie),
            BaseItem(id: "show", name: "Harbour Lights", serverID: "bristol", type: .series),
        ]
        let (bristol, _) = server("Bristol", libraries: [kids], held: [kids.id: held])
        for (kind, title) in [(GridKind.movies, "Low Tide"), (.shows, "Harbour Lights")] {
            let grid = LibraryGridModel(kind: kind, defaults: defaults())
            grid.showsFolders = true
            await grid.load(servers: [bristol], failing: [])
            #expect(Set(grid.items.map(\.title)) == ["Holidays", title])
        }
    }

    /// A choice saved by today's builds, which know no folders in it, still loads.
    @Test func anOldChoiceStillLoads() throws {
        var saved = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(GridChoice(sort: .title, genre: "Drama")))
                as? [String: Any])
        saved.removeValue(forKey: "folders")
        let old = try JSONDecoder().decode(GridChoice.self, from: JSONSerialization.data(withJSONObject: saved))
        #expect(old == GridChoice(sort: .title, genre: "Drama"))
    }

    /// Known for a library before its titles are, so tiles don't change shape as they arrive.
    @Test func onlyAPageOfVideosHasWideTiles() {
        func page(_ kind: GridKind, _ items: [BaseItem]) -> LibraryGridPresentation {
            LibraryGridPresentation(kind: kind, choice: GridChoice(), items: items.map(merged), servers: [], down: [])
        }
        let trip = BaseItem(id: "trip", name: "2024", serverID: "bristol", type: .folder)
        let film = BaseItem(id: "m", name: "Low Tide", serverID: "bristol", type: .movie)
        #expect(page(.library(copy(library("Home Videos", .homeVideos))), []).landscape)
        #expect(page(.library(copy(library("Concerts", .musicVideos))), []).landscape)
        #expect(page(.folder(merged(trip)), [trip, clip("Beach Day")]).landscape)
        #expect(!page(.folder(merged(trip)), [trip]).landscape && !page(.folder(merged(trip)), []).landscape)
        #expect(
            !page(.library(copy(library("Kids", nil))), [film, clip("Beach Day")]).landscape
                && !page(.movies, [film]).landscape)
    }

    @Test func aVideosTileSaysWhoseItIsAndHowLong() {
        var song = clip("Slow Harbour", .musicVideo, seconds: 243, year: 2021)
        #expect(LibraryWords.tileDetail(song) == "2021")
        song.artists = ["Ines Varga", "Kai Lund"]
        let poster = LibraryPoster(merged(song), servers: [], down: [])
        #expect(poster.detail == "Ines Varga and Kai Lund, 4 min")
        #expect(poster.accessibilityLabel == "Slow Harbour, Ines Varga and Kai Lund, 4 min")
        var started = clip("Grandparents’ Fiftieth", seconds: 4_200)
        started.userData = UserData(playbackPositionTicks: 1_800 * 10_000_000)
        let left = LibraryPoster(merged(started), servers: [], down: [])
        #expect(left.detail == "40 min left" && left.accessibilityLabel == "Grandparents’ Fiftieth, 40 min left")
        var film = BaseItem(id: "m", name: "Low Tide", serverID: "bristol", type: .movie)
        (film.productionYear, film.runTimeTicks) = (2025, 100 * 600_000_000)
        #expect(LibraryPoster(merged(film), servers: [], down: []).detail == "2025", "A film's tile is as it was")
    }

    @Test func anEmptyLibrarySaysWhatItHasNoneOf() {
        func words(_ kind: CollectionKind?, choice: GridChoice = GridChoice()) -> [String] {
            let page = LibraryGridPresentation(
                kind: .library(copy(library("Own", kind))), choice: choice, items: [], servers: [], down: [])
            return [page.emptyTitle, page.emptyDetail]
        }
        #expect(words(.homeVideos) == ["No Videos", "Kinofin shows videos, not photos."])
        #expect(words(.homeVideos, choice: GridChoice(filter: .unwatched)).last != EmptyStateWords.photos)
        #expect(words(.musicVideos) == ["No Videos", "Nothing on your servers belongs here yet."])
        #expect(words(.movies)[0] == "No Movies" && words(.tvShows)[0] == "No TV Shows" && words(nil)[0] == "No Titles")
    }

    /// Two servers can each have a "Kids": the page says whose it is. It is one server's, so Available On has no use.
    @Test func aLibrarysPageNamesItsServerWhereThereAreSeveral() {
        let kids = GridKind.library(copy(library("Kids", nil)))
        let items = [merged(clip("Beach Day"))]
        let servers = [server("Bristol"), server("Edinburgh")]
        #expect(
            LibraryGridPresentation(kind: kids, choice: GridChoice(), items: items, servers: servers, down: []).subtitle
                .hasSuffix("Bristol"))
        #expect(
            !LibraryGridPresentation(kind: kids, choice: GridChoice(), items: items, servers: [servers[0]], down: [])
                .subtitle.contains("Bristol"))
        #expect(GridSortChoices(kind: kids, servers: servers.map { ($0.id, $0.name) }).servers.isEmpty)
        #expect(!GridSortChoices(kind: .movies, servers: servers.map { ($0.id, $0.name) }).servers.isEmpty)
    }

    /// An added library of home videos had their frames cut to posters, and no length.
    @Test func aRowOfVideosOnHomeIsWide() throws {
        let pin = HomePin(.library(id(library("Home Videos", .homeVideos))), title: "Home Videos")
        #expect(pin.libraryQuery?.types == ItemKind.libraryTitles)
        var preferences = BrowsePreferences()
        preferences.home.entries.append(.init(row: .pin(pin)))
        func shelf(_ items: [BaseItem]) throws -> HomeShelf {
            let snapshot = HomeSnapshot(
                hero: [], continueWatching: [], nextUp: [], recentMovies: [], recentShows: [], savedAt: .now)
            return try #require(
                HomePresentation(
                    snapshot: snapshot, watchlist: [], servers: [], allServersDown: false, targets: [],
                    preferences: preferences, pinned: [pin.id: items.map(merged)]
                ).shelves.last)
        }
        let wide = try shelf([clip("Beach Day", year: 2024)])
        #expect(wide.landscape && wide.tiles?.first?.shelfLine == "2024, 3 min")
        // Among Continue Watching's others the time stays at the line's end.
        let under = HomeTile(item: merged(clip("Beach Day", year: 2024)), landscape: true, servers: [])
        #expect(under.detail == "2024" && under.trailing == "3 min")
        #expect(
            try !shelf([clip("Beach Day"), BaseItem(id: "m", name: "Low Tide", serverID: "bristol", type: .movie)])
                .landscape)
    }

    @Test func aWatchedVideosPageSaysSoAndItCanJoinAPlaylist() {
        var song = clip("Slow Harbour", .musicVideo)
        song.userData = UserData(played: true)
        #expect(PageRules.titleIsWatched(merged(song), episodes: [], loaded: true))
        #expect(ItemKind.playable.contains(.musicVideo) && ItemMenuRule.playlistTypes.contains(.musicVideo))
    }
}

@MainActor @Suite struct VideoSearchTests {
    private func search(
        _ server: SignedInServer, visibility: LibraryVisibility = LibraryVisibility(), clips: Bool = true
    ) async -> LibrarySearchModel {
        let model = LibrarySearchModel(
            defaults: testDefaults(suiteName: "video-search-\(UUID().uuidString)")!, servers: { ([server], []) },
            visibility: { visibility }, clips: { _ in clips })
        model.search.text = "harbour"
        await model.search.settled()
        return model
    }
    private var transport: FakeTransport {
        FakeTransport { request in
            guard request.url?.path == "/Items", asked(request, "includeItemTypes") == "Video,MusicVideo" else {
                return try answer([])
            }
            var song = clip("Slow Harbour", .musicVideo, year: 2021)
            song.artists = ["Ines Varga"]
            return try answer([clip("Harbour Festival", year: 2024), song])
        }
    }

    @Test func aSearchShowsHomeAndMusicVideosUnderAHeadingOfTheirOwn() async throws {
        let model = await search(server("Bristol", transport))
        #expect(model.results?.groups == [.videos] && model.search.best?.title == "Harbour Festival")
        guard case .results(let sections) = model.presentation(servers: []).content,
            case .episodes(let rows)? = sections.first?.rows
        else {
            Issue.record("No results")
            return
        }
        #expect(sections.map(\.title) == ["Videos"])
        #expect(
            rows.map(\.title) == ["Harbour Festival", "Slow Harbour"] && rows.map(\.detail) == ["2024", "Ines Varga"])
        #expect(
            rows.map(\.accessibilityLabel) == [
                "Harbour Festival, Video, 2024", "Slow Harbour, Music Video, Ines Varga",
            ])
    }

    @Test func aVideoThatStillMatchesStaysWhileTypingGoesOnAndAFilmIsTheBestMatch() async {
        var found = SearchResults()
        found.videos = [merged(clip("Harbour Festival")), merged(clip("Slow Harbour"))]
        found.top = [merged(BaseItem(id: "m", name: "Harbour", serverID: "bristol", type: .movie))]
        let model = SearchModel(
            held: { [] },
            search: { [found] term in
                if term != "harbour" { try? await Task.sleep(for: .seconds(60)) }
                return found
            })
        model.text = "harbour"
        await model.settled()
        #expect(model.best?.title == "Harbour")
        model.text = "harbour f"
        await waitUntil { model.shownTerm == "harbour f" }
        #expect(model.results?.videos.map(\.title) == ["Harbour Festival"] && model.best?.title == "Harbour Festival")
        model.text = ""
    }

    @Test func aHiddenLibrarysVideosAreNotFoundAndAServerWithoutAnyIsNotAsked() async {
        let hidden = LibraryID(server: "bristol", item: "private")
        let without = await search(
            server("Bristol", transport),
            visibility: LibraryVisibility(hidden: [hidden], members: [hidden: ["Harbour Festival"]]))
        #expect(without.results?.videos.map(\.title) == ["Slow Harbour"])
        let asks = transport
        let films = await search(server("Bristol", asks), clips: false)
        #expect(films.results?.isEmpty == true)
        #expect(!asks.requests.contains { asked($0, "includeItemTypes") == "Video,MusicVideo" })
    }
}
