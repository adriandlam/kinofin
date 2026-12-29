import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

private func shelfServer() -> SignedInServer {
    SignedInServer(id: "s1", name: "Bristol", client: JellyfinClient(baseURL: URL(string: "https://s1.example.com")!,
        identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "token", userID: "alex",
        transport: FakeTransport { _ in (500, Data()) }))
}
private func shelfItem(_ name: String, type: String = "Movie", year: Int = 2026) -> MergedItem {
    var item = BaseItem(id: name, name: name, serverID: "s1", type: ItemKind(rawValue: type))
    item.productionYear = year
    item.imageTags = ["Primary": "poster"]
    return MergedItem(id: name, copies: [ItemCopy(serverID: "s1", item: item)])
}

@Suite struct HomeShelfPageTests {
    private func home(continueWatching: [MergedItem] = [], movies: [MergedItem] = [], watchlist: [WatchlistEntry] = [],
        loaded: Bool = true) -> HomePresentation {
        let snapshot = HomeSnapshot(hero: movies, continueWatching: continueWatching, nextUp: [], recentMovies: movies,
            recentShows: [], savedAt: Date(timeIntervalSince1970: 0))
        return HomePresentation(snapshot: loaded ? snapshot : nil, watchlist: watchlist, servers: [shelfServer()],
            allServersDown: false, targets: [])
    }

    @Test func aShelfsPageHasEveryTileInOrderUnderTheShelfsName() {
        let page = HomeShelfPage(kind: .movies, in: home(movies: [shelfItem("A Quiet Harbour"), shelfItem("Low Tide", year: 2024)]))
        #expect(page.title == "Recently Added Movies")
        #expect(page.tiles?.map(\.title) == ["A Quiet Harbour", "Low Tide"])
        #expect(page.tiles?.map(\.detail) == ["2026", "2024"])
        #expect(page.tiles?.allSatisfy { $0.picture?.url?.path().contains("Primary") == true } == true)
    }

    @Test func upNextShowsTheShowsPosterAndTheEpisodeWithItsTimeLeft() throws {
        var episode = BaseItem(id: "episode", name: "Don't Do Anything Rash", serverID: "s1", type: "Episode")
        episode.seriesName = "Harbour Lights"; episode.seriesID = "show"; episode.seriesPrimaryImageTag = "show-poster"
        episode.parentIndexNumber = 4; episode.indexNumber = 7; episode.imageTags = ["Primary": "still"]
        episode.runTimeTicks = 51 * 600_000_000; episode.userData = UserData(playbackPositionTicks: 30 * 600_000_000)
        let merged = MergedItem(id: "episode", copies: [ItemCopy(serverID: "s1", item: episode)])
        let tile = try #require(HomeShelfPage(kind: .upNext, in: home(continueWatching: [merged])).tiles?.first)
        // As on Home's tile: what it is leading, the time left against the trailing edge.
        #expect(tile.title == "Harbour Lights" && tile.detail == "S4, E7" && tile.trailing == "21 min left")
        let poster = try #require(tile.picture?.url?.path())
        #expect(poster.contains("/Items/show/Images/Primary"))
        #expect(tile.progress > 0.5 && tile.item?.id == "episode")
    }

    @Test func aWatchlistTitleNoServerHasKeepsItsTraktTitleSoItCanOpenThere() throws {
        let entry = WatchlistEntry(title: TraktTitle(kind: .movie, title: "A New Horizon", year: 2026, ids: TraktIDs(trakt: 2)))
        let tile = try #require(HomeShelfPage(kind: .watchlist, in: home(watchlist: [entry])).tiles?.first)
        #expect(tile.item == nil && tile.watchlist?.title == "A New Horizon")
        #expect(tile.detail == "2026")
    }

    @Test func aShelfStillLoadingHasNoTilesYetAndOneThatEmptiedSaysWhatFillsIt() {
        #expect(HomeShelfPage(kind: .movies, in: home(loaded: false)).tiles == nil)
        let gone = HomeShelfPage(kind: .upNext, in: home(movies: [shelfItem("Low Tide")]))
        #expect(gone.tiles == [])
        #expect(gone.emptyTitle == "Nothing in Continue Watching" && !gone.emptyDetail.isEmpty)
    }

    /// A server still scanning, or an account with no movie or TV library, left a black page with no words. A Home someone
    /// bared in Edit Home, or by hiding its libraries, says nothing; one still loading neither.
    @Test func aHomeWithNothingFromAnyServerSaysSo() {
        #expect(home().isEmpty && !home(loaded: false).isEmpty)
        #expect(!home(movies: [shelfItem("Low Tide")]).isEmpty)
        let hidden = HomePresentation(snapshot: HomeSnapshot(hero: [], continueWatching: [], nextUp: [], recentMovies: [shelfItem("Low Tide")],
            recentShows: [], savedAt: .now), watchlist: [], servers: [], allServersDown: false, targets: [],
            visibility: LibraryVisibility(hidden: [LibraryID(server: "s1", item: "movies")]))
        #expect(!hidden.isEmpty && hidden.shelves.isEmpty)
        #expect(EmptyStateWords.home(servers: 1) == "Your server may still be scanning, or this account may not have a movie or TV library.")
        #expect(EmptyStateWords.home(servers: 2).hasPrefix("Your servers may"))
    }
}

@Suite struct GuidelinesWordingTests {
    @Test func unreachableSaysWhatToCheckAndNamesTheServersInGoodGrammar() {
        #expect(EmptyStateWords.unreachable() == "Check this iPhone’s connection, or that your servers are on.")
        #expect(EmptyStateWords.unreachable(serverNames: ["Bristol"]) == "Check this iPhone’s connection, or that Bristol is on.")
        #expect(EmptyStateWords.unreachable(serverNames: ["Bristol", "Edinburgh"])
            == "Check this iPhone’s connection, or that Bristol and Edinburgh are on.")
        #expect(EmptyStateWords.unreachable(serverNames: ["Bristol", "Edinburgh", "Den"], device: "iPad")
            == "Check this iPad’s connection, or that Bristol, Edinburgh and Den are on.")
    }

    @Test func anEmptyGridSaysWhyByWhatNarrowedIt() {
        let plain = LibraryGridPresentation(kind: .movies, choice: GridChoice(), items: [], servers: [], down: [])
        let genre = LibraryGridPresentation(kind: .movies, choice: GridChoice(genre: "Western"), items: [], servers: [], down: [])
        let favorites = LibraryGridPresentation(kind: .favorites, choice: GridChoice(), items: [], servers: [], down: [])
        #expect(plain.emptyDetail == "Nothing on your servers belongs here yet.")
        #expect(genre.emptyDetail == "Try another filter or genre from the sort menu.")
        #expect(favorites.emptyDetail.contains("heart"))
        let server = LibraryGridPresentation(kind: .collections, choice: GridChoice(availableOn: "bristol"), items: [], servers: [], down: [])
        #expect(server.emptyDetail == "Choose All Servers from the sort menu.")
        let hidden = LibraryGridPresentation(
            kind: .shows, choice: GridChoice(), items: [], servers: [], down: [], hidden: true)
        #expect(hidden.emptyDetail == "Their library is hidden in Settings.")
        // A favorite show in a hidden library says nothing of movies.
        let movies = LibraryGridPresentation(
            kind: .favorites, choice: GridChoice(favoriteFilter: .movies), items: [], servers: [], down: [],
            hidden: true)
        #expect(movies.emptyDetail == favorites.emptyDetail)
        let library = LibraryID(server: "bristol", item: "shows")
        let show = MergedItem(
            serverID: "bristol", item: BaseItem(id: "lights", name: "Lights", serverID: "bristol", type: "Series"))
        #expect(LibraryVisibility(hidden: [library], members: [library: ["lights"]]).hidesAll([show]))
        #expect(!LibraryVisibility(hidden: [library], members: [library: []]).hidesAll([show]))
        #expect(!LibraryVisibility(hidden: [library]).hidesAll([show]), "not known yet")
    }

    @Test func alertTitlesAreTitleCaseFragmentsWithAMessage() {
        #expect(PagePresentation.playlistFailure == "Couldn’t Add to Playlist")
        #expect(PagePresentation.playlistFailureMessage.hasSuffix("."))
        #expect(!NowPlayingPresentation.idleDetail.isEmpty)
        #expect(EmptyStateWords.unreachable(device: "iPad") == "Check this iPad’s connection, or that your servers are on.")
    }
}
