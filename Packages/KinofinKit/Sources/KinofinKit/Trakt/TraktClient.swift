import Foundation

/// Trakt's API: sign-in (PKCE, no secret), scrobbling, lists, the watchlist and ratings. Every request names Kinofin in its
/// User-Agent (Trakt answers a library's default one with 403) and carries the API version and the app's client ID.
public struct TraktClient: Sendable {
    public let app: TraktApp
    /// The signed-in person's access token; nil for sign-in itself.
    public let token: String?
    private let transport: any HTTPTransport

    static let api = URL(string: "https://api.trakt.tv")!
    static let auth = URL(string: "https://auth.trakt.tv")!

    public init(app: TraktApp, token: String? = nil, transport: any HTTPTransport) {
        self.app = app
        self.token = token
        self.transport = transport
    }

    // MARK: Sign-in

    /// The page that asks the person to let Kinofin in. auth.trakt.tv, not trakt.tv: the old address puts its own
    /// challenge in place of ours, and the verifier then never matches.
    public static func authorizeURL(app: TraktApp, challenge: String, state: String) -> URL {
        var c = URLComponents(string: "https://auth.trakt.tv/oauth/authorize")!
        c.queryItems = [
            URLQueryItem(name: "response_type", value: "code"), URLQueryItem(name: "client_id", value: app.clientID),
            URLQueryItem(name: "redirect_uri", value: app.redirectURI), URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge), URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        return c.url!
    }

    public func exchange(code: String, verifier: String) async throws -> TraktToken {
        try await token([
            "code": code, "code_verifier": verifier, "grant_type": "authorization_code", "client_id": app.clientID,
            "redirect_uri": app.redirectURI,
        ])
    }

    /// A refresh token works once: the pair that comes back replaces the old one.
    public func refresh(_ refreshToken: String) async throws -> TraktToken {
        try await token([
            "refresh_token": refreshToken, "grant_type": "refresh_token", "client_id": app.clientID,
            "redirect_uri": app.redirectURI,
        ])
    }

    public func revoke(_ accessToken: String) async throws {
        _ = try await exchange("POST", "/oauth/revoke", body: ["token": accessToken, "client_id": app.clientID])
    }

    private func token(_ body: [String: String]) async throws -> TraktToken {
        struct Raw: Decodable {
            let accessToken: String
            let refreshToken: String
            let expiresIn: Double
            let createdAt: Double
        }
        let raw: Raw = try await decode(exchange("POST", "/oauth/token", body: body))
        // Trakt's clock, not this Mac's: a Mac set wrong neither refreshes early forever nor never.
        return TraktToken(
            accessToken: raw.accessToken, refreshToken: raw.refreshToken, expiresAt: Date(timeIntervalSince1970: raw.createdAt + raw.expiresIn))
    }

    public func username() async throws -> String {
        struct Settings: Decodable {
            struct User: Decodable { let username: String }
            let user: User
        }
        let settings: Settings = try await decode(exchange("GET", "/users/settings"))
        return settings.user.username
    }

    // MARK: Scrobbling

    /// Trakt's 409 means it already has this one (the same stop sent twice): done.
    public func scrobble(_ scrobble: TraktScrobble) async throws {
        struct Episode: Encodable { let season: Int, number: Int }
        struct Item: Encodable { let ids: TraktIDs }
        struct Body: Encodable {
            var movie: Item?
            var show: Item?
            var episode: Episode?
            let progress: Double
            let appVersion = KinofinInfo.version
        }
        var body = Body(progress: (scrobble.progress * 100).rounded() / 100)
        switch scrobble.target {
        case .movie(let ids): body.movie = Item(ids: ids)
        case .episode(let show, let season, let number):
            body.show = Item(ids: show)
            body.episode = Episode(season: season, number: number)
        }
        do {
            _ = try await exchange("POST", "/scrobble/\(scrobble.action.rawValue)", body: body)
        } catch TraktError.server(status: 409) {}
    }

    // MARK: Watchlist and ratings

    /// The person's watchlist, movies and shows, in their order; seasons and episodes on it are left out.
    public func watchlist() async throws -> [TraktTitle] {
        let rows: [Row] = try await pages("/sync/watchlist", query: Self.images)
        return rows.compactMap(\.title)
    }

    public func lists() async throws -> [TraktList] {
        try await pages("/users/me/lists")
    }

    public func listItems(_ id: Int) async throws -> [TraktTitle] {
        let rows: [Row] = try await pages("/users/me/lists/\(id)/items/movie,show", query: Self.images)
        return rows.compactMap(\.title)
    }

    public func setWatchlist(_ on: Bool, kind: TraktKind, ids: TraktIDs) async throws {
        let data = try await exchange("POST", on ? "/sync/watchlist" : "/sync/watchlist/remove", body: [kind.plural: [Rated(ids: ids)]])
        guard on else { return }
        struct Reply: Decodable {
            let added: [String: Int]?
            let existing: [String: Int]?
        }
        let reply: Reply = try decode(data)
        guard (reply.added?[kind.plural] ?? 0) > 0 || (reply.existing?[kind.plural] ?? 0) > 0 else {
            throw TraktError.decoding
        }
    }

    /// Those of films and of shows, each asked for alone: all of them at once hold every rated episode too, a hundred to a
    /// page, and nothing here shows those.
    public func ratings() async throws -> [TraktRating] {
        async let films: [Row] = pages("/sync/ratings/movies")
        async let shows: [Row] = pages("/sync/ratings/shows")
        return try await (films + shows).compactMap { row in
            guard let kind = row.kind, let raw = row.movie ?? row.show, let rating = row.rating else { return nil }
            return TraktRating(kind: kind, ids: raw.ids, rating: rating)
        }
    }

    /// 1 to 10; nil takes the rating away.
    public func rate(kind: TraktKind, ids: TraktIDs, rating: Int?) async throws {
        _ = try await exchange(
            "POST", rating == nil ? "/sync/ratings/remove" : "/sync/ratings", body: [kind.plural: [Rated(ids: ids, rating: rating)]])
    }

    /// An IMDb ID as IMDb writes them ("tt" and digits), else nil: it comes from the server's metadata and goes into a
    /// URL path, where a "/" or ".." would reach another endpoint.
    public static func imdb(_ id: String?) -> String? {
        guard let id, id.hasPrefix("tt"), id.count > 2, id.dropFirst(2).allSatisfy(\.isASCII), id.dropFirst(2).allSatisfy(\.isNumber) else { return nil }
        return id
    }

    /// Trakt's community rating and Rotten Tomatoes' Tomatometer, from one ratings call: by the title's IMDb ID, else
    /// by the Trakt ID its other IDs find. Both nil when Trakt doesn't know the title (owner, 2026-12-17).
    public func score(kind: TraktKind, ids: TraktIDs) async throws -> TraktScores {
        if let imdb = Self.imdb(ids.imdb) {
            do {
                return try await scores(kind, imdb)
            } catch TraktError.server(status: 404) {}  // Trakt has no such IMDb ID: the title's others may find it.
        }
        let (tmdb, tvdb) = (("tmdb", ids.tmdb), ("tvdb", ids.tvdb))
        guard let (type, id) = (kind == .movie ? [tmdb, tvdb] : [tvdb, tmdb]).first(where: { $0.1 != nil }), let id else { return TraktScores() }
        let rows: [Row] = try await decode(
            exchange(
                "GET", "/search/\(type)/\(id)",
                query: [URLQueryItem(name: "type", value: kind.rawValue), URLQueryItem(name: "extended", value: "full")]))
        guard let raw = rows.lazy.compactMap({ $0.movie ?? $0.show }).first, let trakt = raw.ids.trakt else { return TraktScores() }
        do {
            return try await scores(kind, String(trakt))
        } catch {
            // The search already said what Trakt's own rating is.
            guard let score = TraktScore(raw.rating, votes: raw.votes) else { throw error }
            return TraktScores(trakt: score)
        }
    }

    /// `id`: a Trakt or IMDb ID. IMDb's, Metacritic's and the others' ratings in the answer aren't read.
    private func scores(_ kind: TraktKind, _ id: String) async throws -> TraktScores {
        struct Reply: Decodable {
            struct Part: Decodable {
                let rating: Double?
                let votes: Int?
            }
            let trakt: Part?
            let rottenTomatoes: Part?
        }
        let reply: Reply = try await decode(
            exchange("GET", "/\(kind.plural)/\(id)/ratings", query: [URLQueryItem(name: "extended", value: "all")]))
        return TraktScores(
            trakt: TraktScore(reply.trakt?.rating, votes: reply.trakt?.votes),
            critics: reply.rottenTomatoes?.rating.flatMap { (0...100).contains($0) ? Int($0.rounded()) : nil })
    }

    // MARK: Transport

    private struct Rated: Encodable {
        let ids: TraktIDs
        var rating: Int?
    }

    /// A row of a list, watchlist, ratings or search answer.
    private struct Row: Decodable {
        struct Title: Decodable {
            struct Images: Decodable { let poster: [String]? }
            let title: String?
            let year: Int?
            let ids: TraktIDs
            let images: Images?
            let rating: Double?
            let votes: Int?
        }
        let type: String
        let movie: Title?
        let show: Title?
        let rating: Int?

        var kind: TraktKind? { TraktKind(rawValue: type) }

        var title: TraktTitle? {
            guard let kind, let raw = movie ?? show else { return nil }
            // Trakt sends its image addresses without a scheme.
            let poster = raw.images?.poster?.first.flatMap { URL(string: $0.hasPrefix("http") ? $0 : "https://" + $0) }
            return TraktTitle(kind: kind, title: raw.title ?? "", year: raw.year, ids: raw.ids, posterURL: poster)
        }
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        do {
            return try Self.decoder.decode(T.self, from: data)
        } catch {
            throw TraktError.decoding
        }
    }

    private static let images = [URLQueryItem(name: "extended", value: "images")]

    /// The whole list, in its order. Its first page says how many there are, and the others are asked for side by side: one
    /// after another, a thousand titles took ten round trips.
    private func pages<T: Decodable & Sendable>(_ path: String, query: [URLQueryItem] = []) async throws -> [T] {
        @Sendable func page(_ number: Int) async throws -> (rows: [T], count: Int) {
            try Task.checkCancellation()
            let part = [URLQueryItem(name: "page", value: String(number)), URLQueryItem(name: "limit", value: "100")]
            let (data, response) = try await response(
                "GET", path, query: query + part, body: Optional<[String: String]>.none)
            let count = response.value(forHTTPHeaderField: "X-Pagination-Page-Count").flatMap(Int.init)
            return (try decode(data), count ?? 1)
        }
        let first = try await page(1)
        guard first.count > 1 else { return first.rows }
        return try await withThrowingTaskGroup(of: (Int, [T]).self) { group in
            var pages = [1: first.rows]
            for number in 2...first.count {
                if number > 1 + Self.pagesAtOnce, let (came, rows) = try await group.next() { pages[came] = rows }
                group.addTask { (number, try await page(number).rows) }
            }
            for try await (came, rows) in group { pages[came] = rows }
            return pages.sorted { $0.key < $1.key }.flatMap(\.value)
        }
    }
    private static let pagesAtOnce = 6

    private func exchange(_ method: String, _ path: String, query: [URLQueryItem] = []) async throws -> Data {
        try await exchange(method, path, query: query, body: Optional<[String: String]>.none)
    }

    private func exchange(_ method: String, _ path: String, query: [URLQueryItem] = [], body: (some Encodable)?) async throws -> Data {
        try await response(method, path, query: query, body: body).0
    }

    private func response(_ method: String, _ path: String, query: [URLQueryItem], body: (some Encodable)?) async throws
        -> (Data, HTTPURLResponse) {
        // Sign-in's token and revoke live on auth.trakt.tv (developer.trakt.tv/docs/authentication-oauth, checked
        // 2026-12-05); refreshing on the old host risks a refusal, a sign-out, and a free account's one app slot.
        let host = path.hasPrefix("/oauth/") ? Self.auth : Self.api
        var c = URLComponents(url: host.appending(path: path), resolvingAgainstBaseURL: false)!
        c.queryItems = query.isEmpty ? nil : query
        var request = URLRequest(url: c.url!)
        request.httpMethod = method
        request.setValue(KinofinInfo.agent, forHTTPHeaderField: "User-Agent")
        request.setValue("2", forHTTPHeaderField: "trakt-api-version")
        request.setValue(app.clientID, forHTTPHeaderField: "trakt-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpBody = try Self.encoder.encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch {
            throw TraktError.unreachable
        }
        switch response.statusCode {
        case 200..<300: return (data, response)
        // Not 403: Cloudflare in front of Trakt answers one to a VPN or an office network, whoever is signed in.
        case 401: throw TraktError.unauthorized
        default: throw TraktError.server(status: response.statusCode)
        }
    }
}
