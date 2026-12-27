import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Synchronization
import Testing

/// Trakt's ratings on iPhone and iPad (owner, 2026-12-17: "Possible to pull ratings from trakt too?").
@MainActor @Suite struct TraktScoresTests {
    private func model(signedIn: Bool = true, _ transport: FakeTransport) -> TraktModel {
        let token = TraktToken(accessToken: "a", refreshToken: "r", expiresAt: .distantFuture, username: "alex")
        let secret = signedIn ? String(data: try! JSONEncoder().encode(token), encoding: .utf8)! : nil
        return TraktModel(app: TraktApp(clientID: "app", redirectURI: "kinofin://trakt"), secret: { secret }, setSecret: { _ in },
            transport: transport, servers: { [] }, defaults: testDefaults(suiteName: "trakt-scores-\(UUID())")!,
            queueFolder: FileManager.default.temporaryDirectory.appending(path: "trakt-scores-\(UUID())"))
    }

    private func movie(critics: Float? = nil, ids: [String: String] = ["Imdb": "tt603", "Tmdb": "603"]) -> MergedItem {
        var item = BaseItem(id: "m", name: "Low Tide", serverID: "a", type: "Movie")
        (item.criticRating, item.communityRating, item.providerIDs) = (critics, 7.6, ids)
        return MergedItem(id: "m", copies: [ItemCopy(serverID: "a", item: item)])
    }

    private let answer = Fixture.data("trakt-title-ratings.json")

    @Test func aTitleIsAskedForOnceASessionAndForgottenOnSignOut() async {
        let answer = answer
        let transport = FakeTransport { _ in (200, answer) }
        let trakt = model(transport)
        async let first = trakt.loadScores(movie())
        async let second = trakt.loadScores(movie())
        #expect(await [first?.critics, second?.critics] == [85, 85])
        // Home knew it by its TMDB id alone, as a Request page does: the same title, the same answer.
        await trakt.loadScores(movie(ids: ["Tmdb": "603"]))
        #expect(trakt.scores(TraktTitle(kind: .movie, title: "Low Tide", year: nil, ids: TraktIDs(tmdb: 603)))?.trakt?.percent == "77%")
        #expect(trakt.scores(TraktTitle(kind: .show, title: "Low Tide", year: nil, ids: TraktIDs(tmdb: 603))) == nil)
        #expect(transport.requests.map { $0.url?.path } == ["/movies/tt603/ratings"])
        await trakt.signOut()
        #expect(trakt.scores(movie()) == nil)
        await trakt.loadScores(movie())
        #expect(transport.requests.filter { $0.url?.path.hasSuffix("/ratings") == true }.count == 1)
    }

    @Test func nothingIsAskedWhenSignedOut() async {
        let transport = FakeTransport { _ in (200, Data("{}".utf8)) }
        #expect(await model(signedIn: false, transport).loadScores(movie()) == nil && transport.requests.isEmpty)
    }

    @Test func aFailedAskIsTriedAgainAndNoneIsKept() async {
        let status = Mutex(500)
        let transport = FakeTransport { _ in (status.withLock { $0 }, Data("{}".utf8)) }
        let trakt = model(transport)
        #expect(await trakt.loadScores(movie()) == nil)
        status.withLock { $0 = 200 }
        #expect(await trakt.loadScores(movie()) == TraktScores())
        await trakt.loadScores(movie())
        #expect(transport.requests.count == 2)
    }

    /// Any copy's Tomatometer, then Trakt's, then Seerr's, on the page and Home's hero alike; Trakt's own score is in
    /// the page's Information.
    @Test func theTomatometersOrder() async {
        let scores = TraktScores(trakt: TraktScore(rating: 7.7158, votes: 9), critics: 85)
        #expect(CriticsRules.score(movie(critics: 92), trakt: scores, seerr: 41)?.percent == 92)
        #expect(CriticsRules.score(movie(), trakt: scores, seerr: 41)?.percent == 85)
        #expect(CriticsRules.score(movie(), trakt: TraktScores(), seerr: 41)?.percent == 41)
        let page = PagePresentation(merged: movie(), copies: [], trakt: scores, mine: 8, seerrCritics: 41)
        #expect(page.metadata.line.badges.map(\.value) == ["85%", "7.6", "4/5"])
        #expect(page.metadata.badges.map(\.glyph) == [.tomato, .star, .mine])
        #expect(page.metadata.badges.last?.accessibilityLabel == "Your Trakt rating: 4 of 5 stars")
        #expect(page.facts.contains { $0.label == "Trakt Rating" && $0.value == "77%" })
        #expect(Set(page.metadata.badges.map(\.id)).count == 3)
        #expect(page.facts == [CriticsScore(85)!.fact, PageFact("Trakt Rating", "77%")])
        #expect(PagePresentation(merged: movie(), copies: [], trakt: TraktScores()).facts.isEmpty)
        #expect(HomeHero(item: movie(), servers: [], trakt: scores, seerrCritics: 41).line.badges.map(\.value) == ["85%", "7.6"])
    }

    @Test func seerrIsAskedOnlyWhenTraktHadNone() async {
        let transport = FakeTransport { _ in (200, Fixture.data("seerr-movie-ratings.json")) }
        let client = SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("K"), transport: transport)
        let critics = SeerrCritics()
        await critics.load(for: movie(), trakt: TraktScores(critics: 85), client: client)
        #expect(transport.requests.isEmpty)
        await critics.load(for: movie(), trakt: TraktScores(), client: client)
        #expect(critics.score(for: movie()) == 88)
    }

    /// A title not in the library: Trakt is asked beside the page, and Seerr's ratings only when it had none.
    @Test(arguments: [85, nil] as [Int?]) func aRequestPageAsksTraktFirst(critics: Int?) async throws {
        let transport = FakeTransport { request in
            let path = request.url!.path
            if path.hasSuffix("/ratings") { return (200, Fixture.data("seerr-movie-ratings.json")) }
            return path.hasSuffix("/movie/603") ? (200, Fixture.data("seerr-movie.json")) : (404, Data())
        }
        let client = SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("key"), transport: transport)
        let seerr = SeerrModel(client: { client })
        var asked: [TraktTitle] = []
        seerr.traktScores = { asked.append($0); return TraktScores(critics: critics) }
        let page = seerr.page(SeerrTitle(tmdbID: 603, mediaType: .movie, title: "The Paper Fleet", year: 2019, posterPath: nil,
            backdropPath: nil, overview: nil, status: .notRequested, download: nil))
        await page.load()
        await waitUntil { !asked.isEmpty && (critics != nil || page.title.criticsScore != nil) }
        #expect(asked.map(\.ids) == [TraktIDs(tmdb: 603)])
        #expect(page.title.criticsScore == (critics == nil ? 88 : nil))
        #expect(transport.requests.contains { $0.url!.path.hasSuffix("/ratings") } == (critics == nil))
        func values(_ scores: TraktScores?, mine: Int? = nil) -> RequestPagePresentation {
            RequestPagePresentation(title: page.title, choices: [], options: nil, canRequest: true, trakt: scores, mine: mine)
        }
        let scores = TraktScores(trakt: TraktScore(rating: 7.7158, votes: 9), critics: critics)
        #expect(values(scores, mine: 7).line.badges.map(\.value) == [critics == nil ? "88%" : "85%", "7.4", "3.5/5"])
        #expect(values(scores).trakt?.fact == PageFact("Trakt Rating", "77%"))
        #expect(values(scores) != values(nil) && values(scores) != values(scores, mine: 7))
    }

    /// The person's own rating (owner, 2026-12-17: "seeing our ratings inside the kinofin app"): shown, changed and taken
    /// away with Rate on Trakt, and gone once signed out.
    @Test func theirOwnRatingFollowsRateOnTrakt() async {
        let trakt = model(FakeTransport { _ in (200, Data("[]".utf8)) })
        await trakt.load()
        func badges() -> [String] {
            PagePresentation(merged: movie(), copies: [], trakt: trakt.scores(movie()), mine: trakt.rating(movie())).metadata.badges.map(\.value)
        }
        #expect(badges() == ["7.6"])
        await trakt.rate(movie(), 8)
        #expect(badges() == ["7.6", "4/5"])
        await trakt.rate(movie(), 2)
        #expect(badges() == ["7.6", "1/5"])
        await trakt.rate(movie(), nil)
        #expect(badges() == ["7.6"])
        await trakt.rate(movie(), 10)
        #expect(badges() == ["7.6", "5/5"])
        await trakt.signOut()
        #expect(badges() == ["7.6"])
    }
}
