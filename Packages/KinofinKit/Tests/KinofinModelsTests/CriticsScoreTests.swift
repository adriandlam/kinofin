import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

@Test func criticScoresAppearInMetadataAndInformationWithDistinctWording() {
    var item = BaseItem(id: "movie", name: "Low Tide", serverID: "server", type: "Movie")
    item.criticRating = 91.5
    item.communityRating = 7.6
    let merged = MergedItem(id: "movie", copies: [ItemCopy(serverID: "server", item: item)])
    let page = PagePresentation(merged: merged, copies: [])
    #expect(page.metadata.line.badges.first == RatingBadge(critics: CriticsScore(91.5)!))
    #expect(page.metadata.critics?.accessibilityLabel == "Critics score 92 percent")
    #expect(page.facts.contains { $0.label == "Critics" && $0.value == "92%" })
    #expect(page.metadata.score != nil)
    #expect(CriticsScore(0)?.percentage == "0%")
    #expect(CriticsScore(100)?.percentage == "100%")
    #expect(CriticsScore(101) == nil)
    #expect(CriticsScore(.nan) == nil)
    item.criticRating = nil
    #expect(PageMetadata(item: item).line.badges.map(\.glyph) == [.star])
}

@Test func theLinesBadgesNameRottenTomatoesButNotWhoseTheScoreIs() {
    var item = BaseItem(id: "movie", name: "Low Tide", serverID: "server", type: "Movie")
    item.criticRating = 87; item.communityRating = 7.3
    let fresh = PageMetadata(item: item).badges
    #expect(fresh.map(\.glyph) == [.tomato, .star])
    #expect(fresh.map(\.value) == ["87%", "7.3"])
    #expect(fresh.map(\.accessibilityLabel) == ["Rotten Tomatoes, 87 percent", "Community rating, 7.3 out of 10"])
    item.criticRating = 60
    #expect(PageMetadata(item: item).badges.first?.glyph == .tomato)
    item.criticRating = 59.4
    #expect(PageMetadata(item: item).badges.first?.glyph == .splat)
    // A server can take the number from IMDb for a title it has a TMDB ID for, and doesn't say: its IDs name nobody.
    for ids in [["Imdb": "tt1"], ["Imdb": "tt1", "Tmdb": "1"]] {
        item.providerIDs = ids
        #expect(PageMetadata(item: item).badges.last?.glyph == .star)
        #expect(PageMetadata(item: item).badges.last?.accessibilityLabel == "Community rating, 7.3 out of 10")
    }
    item.criticRating = nil; item.communityRating = nil
    #expect(PageMetadata(item: item).badges.isEmpty)
}

@Test func informationNamesTheMovieTracksButLeavesOutTheCommunityScore() {
    var item = BaseItem(id: "movie", name: "Low Tide", serverID: "server", type: "Movie")
    item.people = [Person(id: "d", name: "Mara Ilves", type: "Director")]
    item.communityRating = 7.3
    item.mediaSources = [MediaSource(id: "s", container: "mkv", mediaStreams: [MediaStream(type: "Audio", index: 1, language: "eng"),
        MediaStream(type: "Subtitle", index: 2, language: "fra")])]
    let merged = MergedItem(id: "movie", copies: [ItemCopy(serverID: "server", item: item)])
    let copies = PageRules.copies([("server", item)], names: ["server": "Bristol"])
    let page = PagePresentation(merged: merged, copies: copies)
    #expect(page.facts == [PageFact("Director", "Mara Ilves"), PageFact("Audio", TrackLabels.language("eng")),
        PageFact("Subtitles", TrackLabels.language("fra"))])
    // Get Info still lists the tracks.
    #expect(page.info.map(\.label).contains("Audio") && page.info.map(\.label).contains("Subtitles"))
}

private func copy(_ server: String, type: ItemKind = .movie, critics: Float? = nil, tmdb: String? = nil) -> ItemCopy {
    var item = BaseItem(id: "\(server)-item", name: "Low Tide", serverID: server, type: type)
    (item.criticRating, item.communityRating) = (critics, 7.6)
    item.providerIDs = tmdb.map { ["Tmdb": $0] }
    return ItemCopy(serverID: server, item: item)
}

private func ratingsClient(_ asked: @escaping @Sendable (String) -> Void = { _ in }) -> SeerrClient {
    SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("K"), transport: FakeTransport { request in
        let path = request.url?.path ?? ""
        asked(path)
        return switch path {
        case "/api/v1/movie/603/ratings": (200, Fixture.data("seerr-movie-ratings.json"))
        case "/api/v1/tv/1399/ratings": (200, Fixture.data("seerr-tv-ratings.json"))
        default: (404, Data())
        }
    })
}

/// The owner's "Missing rotten tomatoes for most movies?": Jellyfin's score on any copy counts, the page's own item
/// first, then each copy in order.
@Test func anyCopysTomatometerCounts() {
    let merged = MergedItem(id: "movie", copies: [copy("a"), copy("b", critics: 91.5), copy("c", critics: 40)])
    #expect(CriticsRules.jellyfin(merged) == 91.5)
    #expect(CriticsRules.score(merged, seerr: 12)?.percent == 92)
    var loaded = merged.representative
    loaded.criticRating = 77
    #expect(CriticsRules.jellyfin(merged, item: loaded) == 77)
    let page = PagePresentation(merged: merged, copies: [])
    #expect(page.metadata.critics?.percent == 92 && page.metadata.line.badges.map(\.glyph) == [.tomato, .star])
    // Information's Critics fact follows the same value.
    #expect(page.facts.contains { $0.label == "Critics" && $0.value == "92%" })
    #expect(PagePresentation(merged: MergedItem(id: "movie", copies: [copy("a")]), copies: []).metadata.critics == nil)
}

/// Seerr fills the gap by the title's TMDB id, for a movie or a show: never an episode, a title with a score of its
/// own, or one without a TMDB id.
@Test func seerrIsAskedOnlyForATitleThatNeedsIt() {
    let movie = MergedItem(id: "m", copies: [copy("a"), copy("b", tmdb: "603")])
    #expect(CriticsRules.seerrKey(movie)?.type == .movie && CriticsRules.seerrKey(movie)?.tmdbID == 603)
    let show = MergedItem(id: "s", copies: [copy("a", type: .series, tmdb: "1399")])
    #expect(CriticsRules.seerrKey(show)?.type == .tv && CriticsRules.seerrKey(show)?.tmdbID == 1399)
    #expect(CriticsRules.seerrKey(MergedItem(id: "e", copies: [copy("a", type: .episode, tmdb: "603")])) == nil)
    #expect(CriticsRules.seerrKey(MergedItem(id: "m", copies: [copy("a", critics: 80, tmdb: "603")])) == nil)
    #expect(CriticsRules.seerrKey(MergedItem(id: "m", copies: [copy("a")])) == nil)
    #expect(CriticsRules.seerrKey(MergedItem(id: "m", copies: [copy("a", tmdb: "not a number")])) == nil)
    // Seerr's score shows only where no copy has one.
    #expect(CriticsRules.score(movie, seerr: 88)?.percent == 88 && CriticsRules.score(movie) == nil)
}

/// Asked once a session per title, "none" kept too; nothing is asked without Seerr or without a TMDB id.
@MainActor @Test func seerrsTomatometerIsAskedOnceAndKept() async {
    let asked = Paths()
    let client = ratingsClient { asked.add($0) }
    let critics = SeerrCritics()
    let movie = MergedItem(id: "m", copies: [copy("a", tmdb: "603")])
    let unknown = MergedItem(id: "u", copies: [copy("a", tmdb: "999")])
    #expect(critics.score(for: movie) == nil && !critics.asked(.movie, tmdbID: 603))
    // Without Seerr, or without a TMDB id, or with a copy's own score: no request.
    await critics.load(for: movie, client: nil)
    await critics.load(for: MergedItem(id: "n", copies: [copy("a")]), client: client)
    await critics.load(for: MergedItem(id: "o", copies: [copy("a", critics: 70, tmdb: "603")]), client: client)
    #expect(asked.all.isEmpty)
    // Two askers at once share one request.
    async let first: Void = critics.load(for: movie, client: client)
    async let second: Void = critics.load(for: movie, client: client)
    _ = await (first, second)
    await critics.load(for: movie, client: client)
    #expect(critics.score(for: movie) == 88 && asked.all == ["/api/v1/movie/603/ratings"])
    await critics.load(for: unknown, client: client)
    await critics.load(for: unknown, client: client)
    #expect(critics.score(for: unknown) == nil && critics.asked(.movie, tmdbID: 999))
    #expect(asked.all == ["/api/v1/movie/603/ratings", "/api/v1/movie/999/ratings"])
    #expect(await critics.load(.tv, tmdbID: 1399, client: client) == 41)
    // Another Seerr: what the last one said goes.
    critics.forget()
    #expect(critics.score(for: movie) == nil && !critics.asked(.movie, tmdbID: 999))
}

/// Home's hero line and the title page's line read one value, so they never disagree (owner, 2026-12-12).
@MainActor @Test func theHerosLineAndThePagesLineAgree() async {
    let critics = SeerrCritics()
    let fromSeerr = MergedItem(id: "m", copies: [copy("a", tmdb: "603")])
    let fromACopy = MergedItem(id: "c", copies: [copy("a", tmdb: "603"), copy("b", critics: 64)])
    for item in [fromSeerr, fromACopy] {
        #expect(HomeHero(item: item, servers: [], seerrCritics: critics.score(for: item)).line.badges
            == PagePresentation(merged: item, copies: [], seerrCritics: critics.score(for: item)).metadata.line.badges)
    }
    #expect(HomeHero(item: fromSeerr, servers: []).line.badges.map(\.glyph) == [.star])
    await critics.load(for: fromSeerr, client: ratingsClient())
    await critics.load(for: fromACopy, client: ratingsClient())
    let hero = HomeHero(item: fromSeerr, servers: [], seerrCritics: critics.score(for: fromSeerr))
    let page = PagePresentation(merged: fromSeerr, copies: [], seerrCritics: critics.score(for: fromSeerr))
    #expect(hero.line.badges.map(\.value) == ["88%", "7.6"] && hero.line.badges == page.metadata.line.badges)
    #expect(page.facts.contains { $0.label == "Critics" && $0.value == "88%" })
    // A copy's own score stands, on both.
    #expect(critics.score(for: fromACopy) == nil)
    #expect(HomeHero(item: fromACopy, servers: []).line.badges.first?.value == "64%")
    #expect(PagePresentation(merged: fromACopy, copies: []).metadata.line.badges.first?.value == "64%")
    // Home's own presentation passes the store's value through to its hero.
    let home = HomePresentation(snapshot: nil, watchlist: [], servers: [], allServersDown: false, targets: [],
        critics: { critics.score(for: $0) })
    #expect(home.hero == nil)
}

/// Trakt and Seerr are asked for the scores the spotlight shows. With Show Spotlight off, each start asked for five and showed none.
@Test func onlyASpotlightOnScreenAsksForScores() {
    let titles = [
        MergedItem(id: "m", copies: [copy("a", tmdb: "603")]), MergedItem(id: "c", copies: [copy("b", critics: 64)]),
    ]
    let home = HomePresentation(
        snapshot: HomeSnapshot(
            hero: titles, continueWatching: [], nextUp: [], recentMovies: [], recentShows: [], savedAt: .distantPast),
        watchlist: [], servers: [], allServersDown: false, targets: [])
    #expect(home.hero?.count == 2)
    #expect(home.unscored(spotlight: true).map(\.id) == ["m"])
    #expect(home.unscored(spotlight: false).isEmpty)
}

private final class Paths: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []
    func add(_ path: String) { lock.withLock { paths.append(path) } }
    var all: [String] { lock.withLock { paths } }
}

/// The Mac's star: TMDB's score with Trakt's on hover; Trakt's own, named Trakt, when TMDB has none; nothing without
/// either.
@Test func theMacsStarFallsBackToTraktsScoreWhenTMDBHasNone() {
    let trakt = TraktScore(rating: 8.14, votes: 12_345)
    let both = AudienceStar(score: 7.3, help: "Community rating from TMDB", trakt: trakt)
    #expect(both?.text == "7.3" && both?.accessibilityLabel == "Rated 7.3 out of 10")
    #expect(both?.hover == "Community rating from TMDB\nTrakt rating 81%, from 12,345 people")
    let traktOnly = AudienceStar(score: nil, help: "Community rating from TMDB", trakt: trakt)
    #expect(traktOnly?.text == "8.1" && traktOnly?.hover == "Trakt rating 81%, from 12,345 people")
    #expect(traktOnly?.accessibilityLabel == "Trakt rating 8.1 out of 10")
    #expect(AudienceStar(score: 7.3, help: "Community rating", trakt: nil)?.hover == "Community rating")
    #expect(AudienceStar(score: nil, help: "Community rating", trakt: nil) == nil)
}
