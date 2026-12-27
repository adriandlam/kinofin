import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

@Test func discoverRunsWatchlistTrendingThenMoviesThenTVShows() {
    #expect(DiscoverShelf.standard.map(\.name) == ["Watchlist", "Trending", "Popular Movies", "Upcoming Movies",
        "Popular TV Shows", "Upcoming TV Shows"])
    #expect(DiscoverShelf.standard.map(\.group) == [nil, nil, .movie, .movie, .tv, .tv])
    // Movie genres before TV genres wherever both appear.
    #expect(DiscoverShelf.groups == [.movie, .tv])
}

/// The tile is the logo alone, so one without a logo is only words.
@Test func everyStudioAndNetworkHasALogo() {
    for company in DiscoverDirectories.studios + DiscoverDirectories.networks {
        #expect(company.logoURL != nil, "\(company.name)")
    }
}

@Test func discoverPagingRetriesOnlyTheFailedPageAndKeepsTheFirstShelfPage() {
    var pager = DiscoverPaging()
    let movie = sample(.movie, 3)
    let tv = sample(.tv, 3)
    #expect(pager.begin() == 1)
    #expect(pager.begin() == nil)
    pager.finish(1, with: SeerrDiscoverPage(titles: [movie, movie], number: 1, totalPages: 3))
    #expect(pager.titles.map(\.id) == [movie.id] && pager.firstPageCount == 1)

    #expect(pager.begin() == 2)
    pager.finish(2, with: nil)
    #expect(pager.failed && pager.titles.map(\.id) == [movie.id])
    #expect(pager.begin() == nil)
    #expect(pager.begin(retry: true) == 2)
    pager.finish(2, with: SeerrDiscoverPage(titles: [movie, tv, tv], number: 2, totalPages: 3))
    #expect(pager.titles.map(\.id) == [movie.id, tv.id] && pager.firstPageCount == 1)

    #expect(pager.begin() == 3)
    pager.finish(3, with: SeerrDiscoverPage(titles: [], number: 3, totalPages: 3))
    #expect(pager.begin() == nil && pager.nextPage == nil)
}

@Test func discoverPagingRefreshKeepsExistingTitlesUntilPageOneSucceeds() {
    var pager = DiscoverPaging()
    let first = sample(.movie, 3)
    let replacement = sample(.movie, 4)
    #expect(pager.begin() == 1)
    pager.finish(1, with: SeerrDiscoverPage(titles: [first], number: 1, totalPages: 2))
    #expect(pager.begin(refresh: true) == 1)
    pager.finish(1, with: nil)
    #expect(pager.titles == [first])
    #expect(pager.begin(refresh: true) == 1)
    pager.finish(1, with: SeerrDiscoverPage(titles: [replacement], number: 1, totalPages: 1))
    #expect(pager.titles == [replacement] && pager.nextPage == nil)
}

/// Discover sent the person to an address that was right.
@MainActor @Test func discoverKnowsARefusedKeyFromASeerrThatIsAway() async {
    let status = Locked(401)
    let client = SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("key"),
        transport: FakeTransport { _ in (status.value, Data()) })
    let browse = DiscoverBrowseModel()
    func genres(_ type: SeerrMediaType) -> SeerrError? {
        if case .failed(let failure) = browse.genres[type] { failure } else { nil }
    }
    await browse.loadShelves(client: client, refresh: true)
    #expect(DiscoverShelf.standard.allSatisfy { browse.page(SeerrDiscoverQuery($0.feed)).failure == .keyRejected })
    #expect(genres(.movie) == .keyRejected && genres(.tv) == .keyRejected)
    status.value = 503
    await browse.loadShelves(client: client, refresh: true)
    #expect(browse.page(SeerrDiscoverQuery(.trending)).failure == .server(status: 503))
    #expect(genres(.movie) == .server(status: 503))
    // Whose cure is Settings, and whose isn't.
    #expect(SeerrError.keyRejected.refusesSignIn && SeerrError.sessionRejected.refusesSignIn)
    #expect(!SeerrError.server(status: 503).refusesSignIn && !SeerrError.unreachable.refusesSignIn)
}

private func sample(_ type: SeerrMediaType, _ id: Int) -> SeerrTitle {
    SeerrTitle(tmdbID: id, mediaType: type, title: "Sample", year: nil, posterPath: nil, backdropPath: nil,
        overview: nil, status: .notRequested, download: nil)
}
