import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

private let app = TraktApp(clientID: "CID", redirectURI: "kinofin://trakt")!

private func body(_ request: URLRequest) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:]
}

/// A build without a client ID (or with Xcode's unexpanded placeholder) has no Trakt app.
@Test func appNeedsAClientID() {
    #expect(TraktApp(clientID: nil, redirectURI: "kinofin://trakt") == nil)
    #expect(TraktApp(clientID: "", redirectURI: "kinofin://trakt") == nil)
    #expect(TraktApp(clientID: "$(TRAKT_CLIENT_ID)", redirectURI: "kinofin://trakt") == nil)
    #expect(TraktApp(clientID: "CID", redirectURI: "")?.redirectURI == "kinofin://trakt")
    #expect(app.callbackScheme == "kinofin")
}

/// Back through the website, which passes the answer on: the sheet still waits on the app's own scheme.
@Test func aReturnThroughTheWebsiteReachesTheApp() throws {
    let app = try #require(TraktApp(clientID: "CID", redirectURI: "https://kinofin.com/trakt"))
    #expect(app.callbackScheme == "kinofin")
    let page = TraktClient.authorizeURL(app: app, challenge: "CH", state: "ST")
    #expect(URLComponents(url: page, resolvingAgainstBaseURL: false)?.queryItems?
        .first { $0.name == "redirect_uri" }?.value == "https://kinofin.com/trakt")
}

/// RFC 7636's own example: the challenge is the verifier's SHA-256, base64url without padding.
@Test func pkceChallenge() {
    #expect(PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    let pkce = PKCE()
    #expect((43...128).contains(pkce.verifier.count) && pkce.challenge == PKCE.challenge(for: pkce.verifier))
}

@Test func authorizeURLAsksForTheCodeWithAChallenge() throws {
    let url = TraktClient.authorizeURL(app: app, challenge: "CH", state: "ST")
    let c = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
    #expect(c.host == "auth.trakt.tv" && c.path == "/oauth/authorize")
    let q = Dictionary(uniqueKeysWithValues: (c.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    #expect(q == [
        "response_type": "code", "client_id": "CID", "redirect_uri": "kinofin://trakt", "state": "ST",
        "code_challenge": "CH", "code_challenge_method": "S256",
    ])
}

/// The code is traded with the verifier and no client secret; the token lasts from Trakt's own clock.
@Test func exchangeSendsNoSecret() async throws {
    let transport = FakeTransport { _ in
        (200, Data(#"{"access_token":"A","refresh_token":"R","expires_in":604800,"created_at":1800000000,"token_type":"bearer","scope":"public"}"#.utf8))
    }
    let token = try await TraktClient(app: app, transport: transport).exchange(code: "C", verifier: "V")
    #expect(token == TraktToken(accessToken: "A", refreshToken: "R", expiresAt: Date(timeIntervalSince1970: 1_800_604_800)))
    let request = try #require(transport.requests.first)
    #expect(request.url?.absoluteString == "https://auth.trakt.tv/oauth/token" && request.httpMethod == "POST")
    let sent = body(request)
    #expect(sent["code"] as? String == "C" && sent["code_verifier"] as? String == "V" && sent["grant_type"] as? String == "authorization_code")
    #expect(sent["client_id"] as? String == "CID" && sent["redirect_uri"] as? String == "kinofin://trakt")
    #expect(sent["client_secret"] == nil)
}

@Test func refreshAndRevoke() async throws {
    let transport = FakeTransport { request in
        request.url?.path == "/oauth/revoke"
            ? (200, Data())
            : (200, Data(#"{"access_token":"A2","refresh_token":"R2","expires_in":10,"created_at":1}"#.utf8))
    }
    let client = TraktClient(app: app, transport: transport)
    #expect(try await client.refresh("R").refreshToken == "R2")
    try await client.revoke("A2")
    let (refresh, revoke) = (body(transport.requests[0]), body(transport.requests[1]))
    #expect(refresh["grant_type"] as? String == "refresh_token" && refresh["refresh_token"] as? String == "R" && refresh["client_secret"] == nil)
    #expect(revoke["token"] as? String == "A2" && revoke["client_id"] as? String == "CID" && revoke["client_secret"] == nil)
}

/// Trakt answers a library's own User-Agent with 403: every request names Kinofin, the API version and the app.
@Test func everyRequestCarriesTraktsHeaders() async throws {
    let transport = FakeTransport { _ in (200, Data(#"{"user":{"username":"alex"}}"#.utf8)) }
    #expect(try await TraktClient(app: app, token: "A", transport: transport).username() == "alex")
    let request = try #require(transport.requests.first)
    #expect(request.value(forHTTPHeaderField: "trakt-api-version") == "2")
    #expect(request.value(forHTTPHeaderField: "trakt-api-key") == "CID")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer A")
    #expect(request.value(forHTTPHeaderField: "User-Agent") == "Kinofin/\(KinofinInfo.version)")
    #expect(request.url?.path == "/users/settings")
}

@Test func idsFromJellyfin() {
    let ids = TraktIDs(providerIDs: ["Tmdb": "603", "Imdb": "tt0133093", "Tvdb": "", "Zap2It": "x"])
    #expect(ids == TraktIDs(imdb: "tt0133093", tmdb: 603))
    #expect(TraktIDs(providerIDs: nil).isEmpty)
    #expect(ids.matches(TraktIDs(trakt: 1, imdb: "tt0133093")) && !ids.matches(TraktIDs(tmdb: 604)))
}

/// A movie by its IDs, an episode by its show's IDs and its season and number; a percentage of the way through.
@Test func scrobbleBodies() async throws {
    let transport = FakeTransport { _ in (201, Data("{}".utf8)) }
    let client = TraktClient(app: app, token: "A", transport: transport)
    try await client.scrobble(TraktScrobble(action: .start, target: .movie(TraktIDs(tmdb: 603)), progress: 12.5))
    try await client.scrobble(TraktScrobble(action: .stop, target: .episode(show: TraktIDs(tvdb: 81189), season: 2, number: 3), progress: 91))
    #expect(transport.requests.map { $0.url?.path } == ["/scrobble/start", "/scrobble/stop"])
    let movie = body(transport.requests[0])
    #expect(movie["app_version"] as? String == KinofinInfo.version)
    #expect((movie["movie"] as? [String: Any])?["ids"] as? [String: Int] == ["tmdb": 603] && movie["progress"] as? Double == 12.5)
    let episode = body(transport.requests[1])
    #expect((episode["show"] as? [String: Any])?["ids"] as? [String: Int] == ["tvdb": 81189])
    #expect(episode["episode"] as? [String: Int] == ["season": 2, "number": 3])
}

/// 409 is Trakt saying it already has this scrobble: done, not a failure. Not reached is `unreachable`, which waits.
@Test func scrobbleConflictIsDone() async throws {
    let target = TraktScrobble.Target.movie(TraktIDs(tmdb: 1))
    try await TraktClient(app: app, token: "A", transport: FakeTransport { _ in (409, Data()) })
        .scrobble(TraktScrobble(action: .stop, target: target, progress: 95))
    await #expect(throws: TraktError.unreachable) {
        try await TraktClient(app: app, token: "A", transport: FakeTransport { _ in throw JellyfinError.unreachable })
            .scrobble(TraktScrobble(action: .stop, target: target, progress: 95))
    }
    await #expect(throws: TraktError.unauthorized) {
        try await TraktClient(app: app, token: "A", transport: FakeTransport { _ in (401, Data()) }).username()
    }
}

@Test func watchlistReadsMoviesAndShows() async throws {
    let json = """
        [{"rank":1,"type":"movie","movie":{"title":"The Long Voyage","year":2026,"ids":{"trakt":1,"slug":"the-long-voyage","imdb":"tt100","tmdb":1001},
          "images":{"poster":["media.trakt.tv/images/movies/000/000/001/posters/medium/abc.jpg.webp"]}}},
         {"rank":2,"type":"show","show":{"title":"Harbour Lights","year":2024,"ids":{"trakt":2,"slug":"harbour-lights","tvdb":2001}}},
         {"rank":3,"type":"episode","episode":{"title":"Fog Bank","season":4,"number":3,"ids":{"trakt":9}}}]
        """
    let transport = FakeTransport { _ in (200, Data(json.utf8)) }
    let list = try await TraktClient(app: app, token: "A", transport: transport).watchlist()
    #expect(list.map(\.title) == ["The Long Voyage", "Harbour Lights"])
    #expect(list[0].kind == .movie && list[0].ids.tmdb == 1001 && list[1].kind == .show && list[1].ids.tvdb == 2001)
    #expect(list[0].posterURL?.absoluteString == "https://media.trakt.tv/images/movies/000/000/001/posters/medium/abc.jpg.webp")
    #expect(list[0].webURL.absoluteString == "https://trakt.tv/movies/the-long-voyage")
    #expect(transport.requests.first?.url?.path == "/sync/watchlist")
}

@Test func traktListsAndItemsUseAuthenticatedPaging() async throws {
    let transport = FakeTransport(headers: ["X-Pagination-Page-Count": "2"]) { request in
        let page = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
            .queryItems?.first { $0.name == "page" }?.value
        switch (request.url?.path, page) {
        case ("/users/me/lists", "1"): return (200, Fixture.data("trakt-lists.json"))
        case ("/users/me/lists/101/items/movie,show", "2"): return (200, Fixture.data("trakt-list-items.json"))
        default: return (200, Data("[]".utf8))
        }
    }
    let client = TraktClient(app: app, token: "A", transport: transport)
    let lists = try await client.lists()
    #expect(lists.map(\.name) == ["Friday Films", "Weekend Watch"])
    #expect(lists.map(\.id) == [101, 102])
    #expect(lists.first?.ids.slug == "friday-films")
    #expect(lists.map(\.itemCount) == [3, 0])
    let items = try await client.listItems(101)
    #expect(items.map(\.title) == ["The Long Voyage", "Harbour Lights"])
    #expect(items.map(\.kind) == [.movie, .show])
    #expect(items.first?.ids.tmdb == 1001 && items.last?.ids.tvdb == 2001)
    #expect(items.first?.posterURL?.scheme == "https")
    let requests = transport.requests
    #expect(requests.map { $0.url?.path } == [
        "/users/me/lists", "/users/me/lists", "/users/me/lists/101/items/movie,show", "/users/me/lists/101/items/movie,show",
    ])
    #expect(requests.allSatisfy {
        $0.httpMethod == "GET" && $0.value(forHTTPHeaderField: "Authorization") == "Bearer A"
            && $0.value(forHTTPHeaderField: "trakt-api-version") == "2" && $0.value(forHTTPHeaderField: "trakt-api-key") == "CID"
    })
    #expect(requests.last?.url?.query?.contains("extended=images") == true)
}

/// One after another, a list of 850 titles took nine round trips. The page that comes last keeps its place.
@Test func aLongListsPagesAreAskedForSideBySide() async throws {
    let trakt = FakeTransport(headers: ["X-Pagination-Page-Count": "9"]) { request in
        let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems
        let page = query?.first { $0.name == "page" }?.value ?? ""
        let film = #"{"title":"Page \#(page)","year":2026,"ids":{"trakt":\#(page)}}"#
        return (200, Data(#"[{"type":"movie","movie":\#(film)}]"#.utf8))
    }
    let gate = GatedTransport(trakt)
    let client = TraktClient(app: app, token: "A", transport: gate)
    gate.hold { $0.url?.query?.contains("page=1&") != true }
    async let list = client.watchlist()
    await gate.untilHeld(6)
    #expect(gate.held == 6, "Trakt isn't asked for all of them at once either")
    gate.open()
    #expect(try await list.map(\.title) == (1...9).map { "Page \($0)" })
}

@Test func traktListsReportAuthorizationAndDecodingErrors() async {
    let client = TraktClient(app: app, token: "A", transport: FakeTransport { request in
        request.url?.path == "/users/me/lists" ? (401, Data()) : (200, Data("{}".utf8))
    })
    await #expect(throws: TraktError.unauthorized) { try await client.lists() }
    await #expect(throws: TraktError.decoding) { try await client.listItems(101) }
}

@Test func watchlistAndRatingChanges() async throws {
    let transport = FakeTransport { _ in (201, Data(#"{"added":{"movies":1}}"#.utf8)) }
    let client = TraktClient(app: app, token: "A", transport: transport)
    try await client.setWatchlist(true, kind: .movie, ids: TraktIDs(tmdb: 1001))
    try await client.setWatchlist(false, kind: .show, ids: TraktIDs(tvdb: 2001))
    try await client.rate(kind: .movie, ids: TraktIDs(tmdb: 1001), rating: 8)
    try await client.rate(kind: .show, ids: TraktIDs(tvdb: 2001), rating: nil)
    #expect(transport.requests.map { $0.url?.path } == ["/sync/watchlist", "/sync/watchlist/remove", "/sync/ratings", "/sync/ratings/remove"])
    #expect((body(transport.requests[0])["movies"] as? [[String: Any]])?.first?["ids"] as? [String: Int] == ["tmdb": 1001])
    #expect((body(transport.requests[1])["shows"] as? [[String: Any]])?.first?["ids"] as? [String: Int] == ["tvdb": 2001])
    #expect((body(transport.requests[2])["movies"] as? [[String: Any]])?.first?["rating"] as? Int == 8)
}

@Test func ratingsAndScore() async throws {
    let transport = FakeTransport(headers: ["X-Pagination-Page-Count": "2"]) { request in
        let isFirst = request.url?.query?.contains("page=1") == true
        return switch request.url?.path {
        case "/sync/ratings/movies":
            (200, Data(#"[{"rating":8,"type":"movie","movie":{"ids":{"trakt":\#(isFirst ? 1 : 3)}}}]"#.utf8))
        case "/sync/ratings/shows":
            (200, Data((isFirst ? "[]" : #"[{"rating":9,"type":"show","show":{"ids":{"trakt":2,"tvdb":2001}}}]"#).utf8))
        default: (200, Fixture.data("trakt-title-ratings.json"))
        }
    }
    let client = TraktClient(app: app, token: "A", transport: transport)
    // Every page: from February 2027 Trakt sends 100 at a time, asked for a page or not. No episode's: a person with a
    // thousand of them had ten pages more read at each start.
    #expect(
        try await client.ratings() == [
            TraktRating(kind: .movie, ids: TraktIDs(trakt: 1), rating: 8),
            TraktRating(kind: .movie, ids: TraktIDs(trakt: 3), rating: 8),
            TraktRating(kind: .show, ids: TraktIDs(trakt: 2, tvdb: 2001), rating: 9),
        ])
    #expect(try await client.score(kind: .movie, ids: TraktIDs(imdb: "tt100", tmdb: 1001))
        == TraktScores(trakt: TraktScore(rating: 7.7158, votes: 16964), critics: 85))
    // A valid IMDb ID needs no search.
    #expect(
        transport.requests.compactMap(\.url).map { "\($0.path)?\($0.query ?? "")" }.sorted() == [
            "/movies/tt100/ratings?extended=all", "/sync/ratings/movies?page=1&limit=100",
            "/sync/ratings/movies?page=2&limit=100", "/sync/ratings/shows?page=1&limit=100",
            "/sync/ratings/shows?page=2&limit=100",
        ])
}

/// Any part can be missing and any rating null, out of range, or nobody's.
@Test(arguments: [
    (#"{"trakt":{"rating":7.7,"votes":10}}"#, TraktScores(trakt: TraktScore(rating: 7.7, votes: 10))),
    (#"{"rotten_tomatoes":{"link":null,"rating":41,"state":"rotten"}}"#, TraktScores(critics: 41)),
    (#"{"trakt":{"rating":null,"votes":null},"rotten_tomatoes":{"rating":null},"mal":{"rating":null}}"#, TraktScores()),
    (#"{"trakt":{"rating":0,"votes":0},"rotten_tomatoes":{"rating":250}}"#, TraktScores()),
    ("{}", TraktScores()),
])
func titleRatingsWithPartsMissing(json: String, expected: TraktScores) async throws {
    let client = TraktClient(app: app, token: "A", transport: FakeTransport { _ in (200, Data(json.utf8)) })
    #expect(try await client.score(kind: .show, ids: TraktIDs(imdb: "tt100")) == expected)
}

/// Without an IMDb ID Trakt can use, or with one it doesn't have, the other IDs find the Trakt ID first. A ratings call
/// that fails then leaves the search's own rating.
@Test func titleRatingsThroughTheSearch() async throws {
    func ask(_ kind: TraktKind, _ ids: TraktIDs, search: String, ratings: Int = 200) async throws -> (TraktScores, [String]) {
        let transport = FakeTransport { request in
            let path = request.url!.path
            if path.hasPrefix("/search/") { return (200, Data(search.utf8)) }
            return path.contains("/tt") ? (404, Data()) : (ratings, Fixture.data("trakt-title-ratings.json"))
        }
        let found = try await TraktClient(app: app, token: "A", transport: transport).score(kind: kind, ids: ids)
        return (found, transport.requests.map { $0.url!.path })
    }
    let movie = #"[{"type":"movie","movie":{"title":"T","ids":{"trakt":7,"tmdb":1001},"rating":8.1234,"votes":4321}}]"#
    let show = #"[{"type":"show","show":{"title":"T","ids":{"trakt":8,"tvdb":2001}}}]"#
    let whole = TraktScores(trakt: TraktScore(rating: 7.7158, votes: 16964), critics: 85)
    #expect(try await ask(.movie, TraktIDs(imdb: "../users", tmdb: 1001), search: movie) == (whole, ["/search/tmdb/1001", "/movies/7/ratings"]))
    #expect(try await ask(.show, TraktIDs(tmdb: 1, tvdb: 2001), search: show) == (whole, ["/search/tvdb/2001", "/shows/8/ratings"]))
    #expect(try await ask(.movie, TraktIDs(imdb: "tt404", tmdb: 1001), search: movie)
        == (whole, ["/movies/tt404/ratings", "/search/tmdb/1001", "/movies/7/ratings"]))
    #expect(try await ask(.movie, TraktIDs(tmdb: 1001), search: movie, ratings: 500).0 == TraktScores(trakt: TraktScore(rating: 8.1234, votes: 4321)))
    await #expect(throws: TraktError.server(status: 500)) { try await ask(.show, TraktIDs(tvdb: 2001), search: show, ratings: 500) }
    #expect(try await ask(.movie, TraktIDs(tmdb: 1001), search: "[]") == (TraktScores(), ["/search/tmdb/1001"]))
    #expect(try await ask(.movie, TraktIDs(imdb: "../users"), search: movie) == (TraktScores(), []))
}

@Test func jellyfinTraktPluginMatchesTheCurrentUser() async {
    let active = (200, #"[{"name":"trakt","status":"active","id":"plugin","Version":"26.0.0.0"},{"Name":"TMDb"}]"#)
    func client(_ plugins: (Int, String), _ config: (Int, String) = (200, "")) -> JellyfinClient {
        JellyfinClient(
            baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
            token: "T", userID: "deadbeef000011112222333344445555", transport: FakeTransport { request in
                let response = switch request.url?.path {
                case "/Plugins": plugins
                case "/Plugins/plugin/Configuration": config
                default: (404, "")
                }
                return (response.0, Data(response.1.utf8))
            })
    }
    #expect(await client(active, (200, #"{"traktUsers":[{"linkedMbUserId":"DEADBEEF-0000-1111-2222-333344445555","Unrelated":null}]}"#))
        .traktPluginScrobbles() == true)
    #expect(await client(active, (200, #"{"TraktUsers":[null,{}, {"LinkedMbUserId":"deadbeef000011112222333344445555"}]}"#))
        .traktPluginScrobbles() == true)
    #expect(await client(active, (200, #"{"TraktUsers":[{"LinkedMbUserId":"other"}]}"#)).traktPluginScrobbles() == false)
    #expect(await client(active, (200, #"{"TraktUsers":[]}"#)).traktPluginScrobbles() == false)
    #expect(await client(active, (200, #"{"TraktUsers":[{"LinkedMbUserId":123}]}"#)).traktPluginScrobbles() == nil)
    #expect(await client(active, (200, #"{"TraktUsers":[{"LinkedMbUserId":""}]}"#)).traktPluginScrobbles() == nil)
    #expect(await client(active, (200, "{}")).traktPluginScrobbles() == nil)
    #expect(await client(active, (401, "")).traktPluginScrobbles() == nil)
    #expect(await client(active, (403, "")).traktPluginScrobbles() == nil)
    #expect(await client((200, #"[{"Name":"Trakt","Status":"Active"}]"#)).traktPluginScrobbles() == nil)
    #expect(await client((200, #"[{"Name":"Trakt","Id":"plugin"}]"#)).traktPluginScrobbles() == nil)
    #expect(await client((200, #"[{"Name":"Trakt","Status":"Disabled"},{"Name":"TMDb"}]"#)).traktPluginScrobbles() == false)
    #expect(await client((200, #"[{"Name":"TMDb"}]"#)).traktPluginScrobbles() == false)
    #expect(await client((200, "<html>")).traktPluginScrobbles() == nil)
    #expect(await client((401, "")).traktPluginScrobbles() == nil)
    #expect(await client((403, "")).traktPluginScrobbles() == nil)
}

/// Only an IMDb ID of IMDb's shape reaches a URL path: anything else from the server's metadata is dropped.
@Test func anIMDbIDMustLookLikeOne() {
    #expect(TraktClient.imdb("tt0111161") == "tt0111161")
    #expect(TraktClient.imdb("tt12/../../users/me") == nil)
    #expect(TraktClient.imdb("tt") == nil && TraktClient.imdb("0111161") == nil && TraktClient.imdb(nil) == nil)
    #expect(TraktClient.imdb("tt１２") == nil)
}
