import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

private let baseURL = URL(string: "https://seerr.example.com/requests")!

@Test func discoverDecodesPagesAndSkipsPeople() async throws {
    let transport = FakeTransport { _ in (200, Fixture.data("seerr-discover-page.json")) }
    let client = SeerrClient(baseURL: baseURL, credential: .apiKey("key"), transport: transport)
    let mixed = try await client.discover(SeerrDiscoverQuery(.trending), page: 2)
    #expect(mixed.number == 2 && mixed.totalPages == 3)
    #expect(mixed.titles.map(\.id) == ["movie/603", "tv/603"])
    #expect(mixed.titles.last?.status == .available)
    await #expect(throws: SeerrError.server(status: 200)) {
        try await client.discover(SeerrDiscoverQuery(.trending), page: 1)
    }

    var tvOnly = SeerrDiscoverQuery(.trending)
    tvOnly.mediaType = .tv
    tvOnly.trendingThisWeek = true
    let filtered = try await client.discover(tvOnly, page: 2)
    #expect(filtered.titles.map(\.id) == ["tv/603", "tv/9"])
    let sent = try #require(transport.requests.last?.url)
    #expect(sent.path == "/requests/api/v1/discover/trending")
    #expect(sent.query() == "page=2&mediaType=tv&timeWindow=week")
}

@Test func discoverSortAndFiltersAreSentToTheCatalog() async throws {
    let transport = FakeTransport { _ in (200, Fixture.data("seerr-discover-page.json")) }
    let client = SeerrClient(baseURL: baseURL, credential: .apiKey("key"), transport: transport)
    var movies = SeerrDiscoverQuery(.catalog(.movie, .genre(12)))
    movies.sort = .releaseDate
    movies.originalLanguage = "fr"
    movies.provider = SeerrDiscoverCategory(id: 8, name: "Netflix")
    movies.region = "CA"

    var television = SeerrDiscoverQuery(.catalog(.tv, .company(49)))
    television.sort = .releaseDate
    var studios = SeerrDiscoverQuery(.catalog(.movie, .company(3)))
    studios.sort = .rating
    for query in [movies, television, studios, SeerrDiscoverQuery(.catalog(.movie)), SeerrDiscoverQuery(.upcoming(.tv))] {
        _ = try await client.discover(query, page: 2)
    }
    let urls = transport.requests.compactMap(\.url)
    #expect(urls.map(\.path) == [
        "/requests/api/v1/discover/movies", "/requests/api/v1/discover/tv", "/requests/api/v1/discover/movies",
        "/requests/api/v1/discover/movies", "/requests/api/v1/discover/tv/upcoming",
    ])
    #expect(urls.compactMap { $0.query() } == [
        "page=2&sortBy=primary_release_date.desc&genre=12&language=fr&watchProviders=8&watchRegion=CA",
        "page=2&sortBy=first_air_date.desc&network=49",
        "page=2&sortBy=vote_average.desc&studio=3",
        "page=2&sortBy=popularity.desc",
        "page=2",
    ])
}

@Test func discoverGenresKeepsArtworkOnTMDBAndFallsBackToPlainGenres() async throws {
    let transport = FakeTransport { request in
        if request.url?.path.hasSuffix("genreslider/tv") == true { return (404, Data()) }
        return (200, Fixture.data("seerr-discover-genres.json"))
    }
    let client = SeerrClient(baseURL: baseURL, credential: .apiKey("key"), transport: transport)
    let genres = try await client.discoverGenres(.movie)
    #expect(genres.map(\.id) == [12, 16, 99])
    #expect(genres[0].backdropURL?.absoluteString == "https://image.tmdb.org/t/p/w780/ridge.jpg")
    #expect(genres[1].backdropURL == nil && genres[2].backdropURL == nil)
    _ = try await client.discoverGenres(.tv)
    #expect(transport.requests.last?.url?.path == "/requests/api/v1/genres/tv")
}

@Test func discoverRecommendationsUseTypeAndOmitTheCurrentTitle() async throws {
    let transport = FakeTransport { _ in (200, Fixture.data("seerr-discover-page.json")) }
    let client = SeerrClient(baseURL: baseURL, credential: .apiKey("key"), transport: transport)
    let movies = try await client.discover(SeerrDiscoverQuery(.recommendations(.movie, 601)), page: 2)
    let shows = try await client.discover(SeerrDiscoverQuery(.recommendations(.tv, 603)), page: 2)
    #expect(movies.titles.map(\.id) == ["movie/603", "movie/9"])
    #expect(shows.titles.map(\.id) == ["tv/9"])
    #expect(transport.requests.compactMap { $0.url?.path } == [
        "/requests/api/v1/movie/601/recommendations", "/requests/api/v1/tv/603/recommendations",
    ])
}

@Test func discoverWatchlistResolvesTMDBIDsUsingTheJellyfinSession() async throws {
    let transport = FakeTransport { request in
        switch request.url?.lastPathComponent {
        case "watchlist": (200, Fixture.data("seerr-discover-watchlist.json"))
        case "603": (200, Fixture.data("seerr-movie.json"))
        default: (404, Data())
        }
    }
    let client = SeerrClient(baseURL: baseURL, credential: .session("jellyfin-session"), transport: transport)
    let page = try await client.discover(SeerrDiscoverQuery(.watchlist), page: 1)
    #expect(page.totalPages == 2)
    #expect(page.titles.map(\.id) == ["movie/603", "tv/605"])
    #expect(page.titles.first?.posterURL != nil)
    #expect(page.titles.last?.status == .available)
    #expect(transport.requests.allSatisfy { $0.value(forHTTPHeaderField: "Cookie") == "connect.sid=jellyfin-session" })
}
