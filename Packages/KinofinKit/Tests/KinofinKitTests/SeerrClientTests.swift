import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

private let now = ISO8601DateFormatter().date(from: "2026-12-01T19:00:00Z")!

private func seerr(_ transport: any HTTPTransport) -> SeerrClient {
    SeerrClient(baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("K"), transport: transport, now: { now })
}

@Test func decodesSearch() async throws {
    let client = seerr(FakeTransport { _ in (200, Fixture.data("seerr-search.json")) })
    let titles = try await client.search("fleet")
    // People aren't titles: Seerr's search finds them too, but nothing here can request a person.
    #expect(titles.map(\.title) == ["The Paper Fleet", "Signal Hill", "Low Tide", "Quiet Orbit"])
    #expect(titles[0].tmdbID == 603 && titles[0].mediaType == .movie && titles[0].year == 2019)
    #expect(titles[1].mediaType == .tv && titles[1].year == 2021)
    #expect(titles[0].posterURL?.absoluteString == "https://image.tmdb.org/t/p/w500/fleet.jpg")
    #expect(titles[3].posterURL == nil)
}

/// Seerr answers 400 to punctuation that isn't encoded: a title was found until its colon was typed.
@Test func searchEncodesPunctuation() async throws {
    let transport = FakeTransport { _ in (200, Fixture.data("seerr-search.json")) }
    _ = try await seerr(transport).search("Mamma Mia! (it's, a+b/c?)")
    #expect(transport.requests.first?.url?.query(percentEncoded: true) == "query=Mamma%20Mia%21%20%28it%27s%2C%20a%2Bb%2Fc%3F%29&page=1")
}

/// Each state Seerr can report, as the Requests page and the tiles name it.
@Test func mapsStatuses() async throws {
    let search = try await seerr(FakeTransport { _ in (200, Fixture.data("seerr-search.json")) }).search("x")
    #expect(search[0].status == .notRequested)
    #expect(search[1].status == .available)
    #expect(search[2].status == .downloading)
    #expect(search[2].download?.fraction == 0.75)
    #expect(search[2].download?.finishes == ISO8601DateFormatter().date(from: "2026-12-01T20:15:00Z"))
    #expect(search[3].status == .comingSoon(ISO8601DateFormatter().date(from: "2027-06-01T00:00:00Z")))
    let trending = try await seerr(FakeTransport { _ in (200, Fixture.data("seerr-trending.json")) }).discover(SeerrDiscoverQuery(.trending), page: 1).titles
    #expect(trending.map(\.status) == [.notRequested, .needsApproval, .declined, .searching])
}

@Test func requestBody() async throws {
    let transport = FakeTransport { _ in (201, Data("{}".utf8)) }
    try await seerr(transport).request(SeerrRequest(mediaType: .movie, mediaID: 603, is4k: true))
    let sent = try #require(transport.requests.first)
    #expect(sent.httpMethod == "POST" && sent.url?.path == "/api/v1/request")
    let body = try #require(sent.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary })
    #expect(body == ["mediaType": "movie", "mediaId": 603, "is4k": true] as NSDictionary)
    let tv = FakeTransport { _ in (201, Data("{}".utf8)) }
    try await seerr(tv).request(SeerrRequest(mediaType: .tv, mediaID: 1399, is4k: false, seasons: [1, 2]))
    let tvBody = try #require(tv.requests.first?.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary })
    #expect(tvBody == ["mediaType": "tv", "mediaId": 1399, "is4k": false, "seasons": [1, 2]] as NSDictionary)
}

@Test func keyHeader() async throws {
    let transport = FakeTransport { _ in (200, Fixture.data("seerr-status.json")) }
    let version = try await seerr(transport).status()
    #expect(version == "2.7.3")
    #expect(transport.requests.first?.value(forHTTPHeaderField: "X-Api-Key") == "K")
    #expect(transport.requests.first?.url?.absoluteString == "https://seerr.example.com/api/v1/status")
}

/// Seerr down or the key refused: each its own error, so Settings can say which.
@Test func seerrDown() async throws {
    await #expect(throws: SeerrError.unreachable) {
        try await seerr(FakeTransport { _ in throw JellyfinError.unreachable }).status()
    }
    await #expect(throws: SeerrError.keyRejected) {
        try await seerr(FakeTransport { _ in (403, Data()) }).status()
    }
}

@Test func seerrUntrustedCertificate() async {
    let transport = FakeTransport { _ in throw JellyfinError.untrustedCertificate }
    let client = seerr(transport)
    await #expect(throws: SeerrError.untrustedCertificate) { try await client.status() }
    await #expect(throws: SeerrError.untrustedCertificate) {
        try await SeerrClient.signIn(
            baseURL: client.baseURL, with: .seerr(email: "a@example.com", password: "pw"), transport: transport)
    }
}

@Test func requestsList() async throws {
    let transport = FakeTransport { _ in (200, Fixture.data("seerr-requests.json")) }
    let requests = try await seerr(transport).requests()
    #expect(requests.map(\.tmdbID) == [812, 900])
    #expect(requests[0].status == .downloading && requests[0].is4k)
    #expect(transport.requests.first?.url?.query() == "take=100&sort=added")
    let movie = try await seerr(FakeTransport { _ in (200, Fixture.data("seerr-movie.json")) }).title(.movie, tmdbID: 603)
    #expect(movie.title == "The Paper Fleet" && movie.runtime == 118 && movie.backdropURL != nil)
}

/// Signing in with a Jellyfin account: Seerr's session cookie is the credential; the password goes nowhere else.
@Test func signsInWithJellyfin() async throws {
    let transport = FakeTransport(headers: ["Set-Cookie": "connect.sid=s%3Aabc.def; Path=/; Expires=Thu, 31 Dec 2026 00:00:00 GMT; HttpOnly"]) { _ in
        (200, Data(#"{"id":1,"displayName":"morgan"}"#.utf8))
    }
    let base = URL(string: "https://seerr.example.com")!
    let credential = try await SeerrClient.signIn(baseURL: base, with: .jellyfin(username: "morgan", password: "pw"), transport: transport)
    #expect(credential == .session("s%3Aabc.def"))
    let sent = try #require(transport.requests.first)
    #expect(sent.httpMethod == "POST" && sent.url?.path == "/api/v1/auth/jellyfin" && !sent.httpShouldHandleCookies)
    let body = try #require(try JSONSerialization.jsonObject(with: sent.httpBody ?? Data()) as? [String: String])
    #expect(body == ["username": "morgan", "password": "pw"])
    // A Seerr account signs in with its email.
    _ = try await SeerrClient.signIn(baseURL: base, with: .seerr(email: "a@example.com", password: "pw"), transport: transport)
    #expect(transport.requests.last?.url?.path == "/api/v1/auth/local")
    // The session rides along as the cookie, not as a key.
    let client = SeerrClient(baseURL: base, credential: credential, transport: transport)
    _ = try? await client.search("x")
    let search = try #require(transport.requests.last)
    #expect(search.value(forHTTPHeaderField: "Cookie") == "connect.sid=s%3Aabc.def" && search.value(forHTTPHeaderField: "X-Api-Key") == nil)
}

@Test func refusedSignIn() async throws {
    let transport = FakeTransport { _ in (401, Data(#"{"message":"Unauthorized"}"#.utf8)) }
    await #expect(throws: SeerrError.signInRefused) {
        try await SeerrClient.signIn(
            baseURL: URL(string: "https://seerr.example.com")!, with: .jellyfin(username: "a", password: "wrong"), transport: transport)
    }
}

@Test func seerrSeparatesExpiredSessionsFromRequestPermissionsAndQuota() async throws {
    let address = try #require(URL(string: "https://seerr.example.com"))
    let session = SeerrClient(baseURL: address, credential: .session("expired"), transport: FakeTransport { _ in (401, Data()) })
    await #expect(throws: SeerrError.sessionRejected) { try await session.me() }

    let quota = FakeTransport { _ in (403, Data(#"{"message":"Request quota exceeded"}"#.utf8)) }
    await #expect(throws: SeerrError.quotaReached) {
        try await seerr(quota).request(.init(mediaType: .movie, mediaID: 7, is4k: false))
    }
    let forbidden = FakeTransport { _ in (401, Data(#"{"message":"You do not have permission to delete this request."}"#.utf8)) }
    await #expect(throws: SeerrError.permissionDenied) { try await seerr(forbidden).cancel(requestID: 7) }
}

/// Seerr's /status answers anyone; /auth/me needs a working key or session, so Connect checks that.
@Test func checkNeedsAWorkingCredential() async throws {
    let transport = FakeTransport { request in
        request.url?.path == "/api/v1/auth/me" ? (403, Data()) : (200, Data(#"{"version":"2.7.3"}"#.utf8))
    }
    await #expect(throws: SeerrError.keyRejected) { try await seerr(transport).me() }
    // Saved as one Keychain string; a plain one, from before sign-in existed, is an API key.
    #expect(SeerrCredential(stored: "abc") == .apiKey("abc"))
    #expect(SeerrCredential(stored: SeerrCredential.session("x").stored) == .session("x"))
    #expect(SeerrCredential(stored: SeerrCredential.apiKey("k").stored) == .apiKey("k"))
}

/// Seerr keeps 4K beside 1080p (status4k, downloadStatus4k): a title only requested in 4K is requested, not new, and
/// one in the library in either is in the library.
@Test func fourKStatus() async throws {
    func title(_ media: String) async throws -> SeerrTitle {
        let body = #"{"id":603,"title":"The Paper Fleet","mediaInfo":"# + media + "}"
        return try await seerr(FakeTransport { _ in (200, Data(body.utf8)) }).title(.movie, tmdbID: 603)
    }
    let pending4k = try await title(#"{"tmdbId":603,"status":1,"status4k":2,"requests":[{"id":7,"status":2,"is4k":true}]}"#)
    #expect(pending4k.status == .requested)
    let downloading4k = try await title(
        #"{"tmdbId":603,"status":1,"status4k":3,"downloadStatus4k":[{"estimatedCompletionTime":"2026-12-01T20:15:00.000Z","size":10,"sizeLeft":5}]}"#)
    #expect(downloading4k.status == .downloading && downloading4k.download?.fraction == 0.5)
    let hdIn = try await title(#"{"tmdbId":603,"status":5,"status4k":2,"requests":[{"id":7,"status":2,"is4k":true}]}"#)
    #expect(hdIn.status == .available)
}

// MARK: What Request can ask for

private func services(permissions: Int, failing: String? = nil) -> FakeTransport {
    FakeTransport { request in
        let path = request.url?.path ?? ""
        if path == failing { return (500, Data()) }
        if path == "/api/v1/auth/me" { return (200, Data(#"{"id":2,"permissions":\#(permissions)}"#.utf8)) }
        return Fixture.seerrServices(request) ?? (404, Data())
    }
}

/// Seerr's own servers, not a fixed list: 1080p and 4K where a default server of each is set up, each with its
/// profiles and the one it uses unless told otherwise (owner, 2026-12-06: "we load the profiles available no?").
@Test func requestOptionsComeFromSeerrsServers() async throws {
    let transport = FakeTransport { Fixture.seerrServices($0) ?? (404, Data()) }
    let options = try await seerr(transport).requestOptions()
    let movie = try #require(options[.movie])
    #expect(movie.hd?.serverID == 0 && movie.hd?.profileID == 4 && movie.hd?.profileName == "HD-1080p")
    #expect(movie.hd?.profiles.map(\.name) == ["Any", "HD-1080p", "HD - 720p/1080p"])
    #expect(movie.uhd?.serverID == 1 && movie.uhd?.profileName == "Ultra-HD")
    #expect(movie.choosesProfile)
    // No 4K Sonarr: a show has no 4K to offer.
    let tv = try #require(options[.tv])
    #expect(tv.hd?.profileName == "HD-1080p" && tv.uhd == nil)
    #expect(transport.requests.allSatisfy { $0.httpMethod == "GET" && $0.url?.host() == "seerr.example.com" })
}

/// Sonarr's profiles don't wait for Radarr's: one after the other, the menu came a round trip later.
@Test func bothServicesProfilesAreAskedForTogether() async throws {
    let gate = GatedTransport(FakeTransport { Fixture.seerrServices($0) ?? (404, Data()) })
    // "/api/v1/service/radarr/0": two of Radarr's, one of Sonarr's.
    gate.hold { $0.url?.path.split(separator: "/").count == 5 }
    let options = Task { try await seerr(gate).requestOptions() }
    await gate.untilHeld(3)
    #expect(gate.held == 3)
    gate.open()
    #expect(try await options.value.count == 2)
}

/// 4K only for someone who may request it, and server and profile only for someone who may choose them, by Seerr's
/// own permission bits (server/lib/permissions.ts).
@Test func requestOptionsFollowPermissions() async throws {
    let plain = try await seerr(services(permissions: 32)).requestOptions()
    #expect(plain[.movie]?.hd != nil && plain[.movie]?.uhd == nil && plain[.movie]?.choosesProfile == false)
    let fourKMovies = try await seerr(services(permissions: 32 | 2048)).requestOptions()
    #expect(fourKMovies[.movie]?.uhd != nil)
    let advanced = try await seerr(services(permissions: 32 | 8192)).requestOptions()
    #expect(advanced[.movie]?.choosesProfile == true && advanced[.movie]?.uhd == nil)

    #expect(SeerrPermissions(rawValue: 4096).mayRequest4K(.tv) && !SeerrPermissions(rawValue: 4096).mayRequest4K(.movie))
    #expect(SeerrPermissions(rawValue: 1024).mayRequest4K(.movie) && SeerrPermissions(rawValue: 1024).mayRequest4K(.tv))
    #expect(SeerrPermissions(rawValue: 16).mayChooseProfile && !SeerrPermissions(rawValue: 32).mayChooseProfile)
    #expect(SeerrPermissions(rawValue: 2).mayRequest4K(.movie) && SeerrPermissions(rawValue: 2).mayChooseProfile)
}

@Test(arguments: [true, false]) func requestOptionsIncludeNonDefaultsOnlyWithAdvancedPermission(advanced: Bool) async throws {
    let transport = FakeTransport { request in
        switch request.url?.path {
        case "/api/v1/auth/me":
            (200, Data(#"{"id":2,"permissions":\#(advanced ? 32 | 8192 : 32)}"#.utf8))
        case "/api/v1/service/radarr":
            (200, Data(#"[{"id":0,"isDefault":true,"is4k":false},{"id":2,"name":"Radarr Edinburgh","isDefault":false,"is4k":false}]"#.utf8))
        case "/api/v1/service/radarr/2":
            (200, Data(#"{"profiles":[{"id":7,"name":"HD-1080p"}]}"#.utf8))
        default: Fixture.seerrServices(request) ?? (404, Data())
        }
    }
    let options = try await seerr(transport).requestOptions()
    let movie = try #require(options[.movie])
    #expect(movie.hd?.serverID == 0)
    #expect(movie.additionalHD.map(\.serverID) == (advanced ? [2] : []))
    #expect(movie.additionalHD.first?.profiles.first?.id == (advanced ? 7 : nil))
    #expect(transport.requests.contains { $0.url?.path == "/api/v1/service/radarr/2" } == advanced)
}

/// A server whose Radarr doesn't answer keeps its quality, without profile names; Seerr's server list failing fails
/// the whole, so Request falls back to what it did before.
@Test func requestOptionsSurviveADownRadarr() async throws {
    let options = try await seerr(services(permissions: 2, failing: "/api/v1/service/radarr/1")).requestOptions()
    #expect(options[.movie]?.uhd?.serverID == 1 && options[.movie]?.uhd?.profiles == [] && options[.movie]?.uhd?.profileName == nil)
    await #expect(throws: SeerrError.server(status: 500)) {
        try await seerr(services(permissions: 2, failing: "/api/v1/service/radarr")).requestOptions()
    }
}

/// A chosen server and profile ride along with the request; without them Seerr uses its defaults.
@Test func requestCarriesServerAndProfile() async throws {
    let transport = FakeTransport { _ in (201, Data("{}".utf8)) }
    var request = SeerrRequest(mediaType: .movie, mediaID: 603, is4k: true)
    (request.serverID, request.profileID) = (1, 5)
    try await seerr(transport).request(request)
    let body = try #require(transport.requests.first?.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary })
    #expect(body == ["mediaType": "movie", "mediaId": 603, "is4k": true, "serverId": 1, "profileId": 5] as NSDictionary)
}

/// Each quality's own state, for Request's choices: 1080p requested leaves 4K to ask for.
@Test func eachQualityKeepsItsOwnState() async throws {
    let body = #"{"id":603,"title":"The Paper Fleet","mediaInfo":{"tmdbId":603,"status":2,"status4k":1,"requests":[{"id":7,"status":2,"is4k":false}]}}"#
    let title = try await seerr(FakeTransport { _ in (200, Data(body.utf8)) }).title(.movie, tmdbID: 603)
    #expect(title.status == .requested && title.hdStatus == .requested && title.uhdStatus == .notRequested)
}

/// Cancel Request's candidates: open requests (pending, approved, and one Radarr or Sonarr didn't take) with who made
/// them, never a declined or finished one.
/// A partly available season (4) can't be asked for again, as an available one (5) can't.
@Test func openRequestsKeepTheirMakerAndPartlyAvailableSeasonsAreTaken() async throws {
    let body = #"""
        {"id":887,"name":"Harbour Lights","mediaInfo":{"status":4,"seasons":[{"seasonNumber":1,"status":5},
        {"seasonNumber":2,"status":4},{"seasonNumber":3,"status":2}],"requests":[{"id":1,"status":1,"requestedBy":{"id":9}},
        {"id":2,"status":2,"requestedBy":{"id":4}},{"id":3,"status":3,"requestedBy":{"id":9}},
        {"id":4,"status":5,"requestedBy":{"id":9}},{"id":5,"status":4,"requestedBy":{"id":9}}]}}
        """#
    let show = try await seerr(FakeTransport { _ in (200, Data(body.utf8)) }).title(.tv, tmdbID: 887)
    #expect(show.openRequests?.map(\.id) == [1, 2, 5] && show.openRequests?.map(\.requestedBy) == [9, 4, 9])
    #expect(show.requestIDs == [1, 2, 3, 4, 5])
    #expect(show.librarySeasons == [1, 2] && show.requestedSeasons == [3])
}

/// Every episode downloading counts, and "Ready in" is the last one's.
@Test func severalDownloadsReadAsOne() async throws {
    let body = """
        {"id":887,"name":"Harbour Lights","mediaInfo":{"status":3,"downloadStatus":[
          {"estimatedCompletionTime":"1970-01-01T00:16:40Z","size":100,"sizeLeft":0},
          {"estimatedCompletionTime":"1970-01-01T00:33:20Z","size":300,"sizeLeft":200},
          {}
        ]}}
        """
    let show = try await seerr(FakeTransport { _ in (200, Data(body.utf8)) }).title(.tv, tmdbID: 887)
    #expect(show.status == .downloading)
    #expect(show.download == SeerrDownload(finishes: Date(timeIntervalSince1970: 2_000), fraction: 0.5, size: 400))
}

/// Paused once nothing of it moves: what is here already doesn't count as moving, one that runs does.
@Test func aDownloadIsPausedOnceNothingOfItMoves() async throws {
    func download(_ parts: String...) async throws -> SeerrDownload? {
        let list = parts.joined(separator: ",")
        let body = #"{"id":887,"name":"Harbour Lights","mediaInfo":{"status":3,"downloadStatus":[\#(list)]}}"#
        return try await seerr(FakeTransport { _ in (200, Data(body.utf8)) }).title(.tv, tmdbID: 887).download
    }
    let here = #"{"size":100,"sizeLeft":0,"status":"completed"}"#
    let waits = #"{"size":300,"sizeLeft":300,"status":"paused"}"#
    let runs = #"{"size":200,"sizeLeft":100,"status":"downloading"}"#
    let paused = SeerrDownload(finishes: nil, fraction: 0.25, size: 400, paused: true)
    #expect(try await download(here, waits) == paused)
    #expect(try await download(runs, waits)?.paused == nil)
    #expect(try await download(here)?.paused == nil)
    // Nothing known of it.
    #expect(try await download("{}") == SeerrDownload(finishes: nil, fraction: 0))
}

/// A show's Studio is its network, as on its library page; a movie's its production companies.
@Test func aShowsStudioIsItsNetwork() {
    #expect(SeerrClient.studios(.tv, companies: ["Left Bank Pictures"], networks: ["Netflix"]) == ["Netflix"])
    #expect(SeerrClient.studios(.tv, companies: ["Left Bank Pictures"], networks: []) == ["Left Bank Pictures"])
    #expect(SeerrClient.studios(.movie, companies: [], networks: nil) == nil)
    #expect(SeerrClient.studios(.movie, companies: ["A24"], networks: ["HBO"]) == ["A24"])
}

/// Only the person's own requests, when Seerr says who they are.
@Test func requestsAskForOnePersonsOwn() async throws {
    let transport = FakeTransport { _ in (200, Data(#"{"pageInfo":{"pages":1},"results":[]}"#.utf8)) }
    _ = try await seerr(transport).requests(requestedBy: 9)
    _ = try await seerr(transport).requests()
    let queries = transport.requests.map { URLComponents(url: $0.url!, resolvingAgainstBaseURL: false)?.queryItems ?? [] }
    #expect(queries[0].contains(URLQueryItem(name: "requestedBy", value: "9")))
    #expect(!queries[1].contains { $0.name == "requestedBy" })
}

@Test func seerrTVRetainsPartialAvailabilityAndJellyfinIDsAlongsideDisplayStatus() async throws {
    let region = Locale.current.region?.identifier
    let data = Data(#"""
        {"id":887,"name":"Harbour Lights","networks":[{"name":"Example TV"}],
         "contentRatings":{"results":[{"iso_3166_1":"\#(region ?? "CA")","rating":"TV-14"}]},
         "mediaInfo":{"status":4,"status4k":5,"jellyfinMediaId":"hd-item","jellyfinMediaId4k":"uhd-item"}}
        """#.utf8)
    let transport = FakeTransport { _ in (200, data) }
    let client = SeerrClient(baseURL: URL(string: "https://requests.example.com")!, credential: .apiKey("key"), transport: transport)
    let show = try await client.title(.tv, tmdbID: 887)
    #expect(show.status == .available && show.isPartiallyAvailable)
    #expect(show.partiallyAvailableHD == true && show.partiallyAvailableUHD != true)
    #expect(show.jellyfinItemIDs == ["hd-item", "uhd-item"])
    #expect(show.studios == ["Example TV"] && show.ageRating == region.map { _ in "TV-14" })
    let requested = show.with(status: .requested)
    #expect(requested.isPartiallyAvailable)
    #expect(requested.studios == show.studios && requested.ageRating == show.ageRating)
}

/// Rotten Tomatoes' score for a title not in the library (owner, 2026-12-17: "don't see ratings on details page with
/// requests of stuff not in our library"): a movie's and a show's, by their own paths; a title Rotten Tomatoes
/// doesn't have, a 404 or Seerr down is simply no score, never an error.
@Test func criticsScoreIsBestEffort() async throws {
    let transport = FakeTransport { request in
        switch request.url?.path ?? "" {
        case "/api/v1/movie/603/ratings": (200, Fixture.data("seerr-movie-ratings.json"))
        case "/api/v1/tv/1399/ratings": (200, Fixture.data("seerr-tv-ratings.json"))
        case "/api/v1/movie/604/ratings": (200, Fixture.data("seerr-ratings-none.json"))
        case "/api/v1/movie/605/ratings": (200, Data(#"{"criticsScore":null}"#.utf8))
        case "/api/v1/movie/606/ratings": (200, Data(#"{"criticsScore":250}"#.utf8))
        default: (404, Data(#"{"status":404,"message":"Rotten Tomatoes ratings not found."}"#.utf8))
        }
    }
    let client = seerr(transport)
    #expect(await client.criticsScore(.movie, tmdbID: 603) == 88)
    #expect(await client.criticsScore(.tv, tmdbID: 1399) == 41)
    #expect(await client.criticsScore(.movie, tmdbID: 604) == nil)
    #expect(await client.criticsScore(.movie, tmdbID: 605) == nil)
    #expect(await client.criticsScore(.movie, tmdbID: 606) == nil)
    #expect(await client.criticsScore(.movie, tmdbID: 999) == nil)
    #expect(transport.requests.first?.httpMethod == "GET")
    #expect(await seerr(FakeTransport { _ in throw JellyfinError.unreachable }).criticsScore(.tv, tmdbID: 1399) == nil)
    #expect(await seerr(FakeTransport { _ in (200, Data("[]".utf8)) }).criticsScore(.tv, tmdbID: 1399) == nil)
}
