import Foundation

/// How Kinofin speaks for the person: Seerr's API key, or the session a sign-in started.
public enum SeerrCredential: Sendable, Equatable {
    case apiKey(String)
    /// Seerr's `connect.sid` cookie.
    case session(String)

    /// One string for the Keychain. One without a prefix, saved before sign-in existed, is an API key.
    public var stored: String {
        switch self {
        case .apiKey(let key): "key:" + key
        case .session(let cookie): "session:" + cookie
        }
    }

    public init(stored: String) {
        if stored.hasPrefix("session:") {
            self = .session(String(stored.dropFirst("session:".count)))
        } else {
            self = .apiKey(stored.hasPrefix("key:") ? String(stored.dropFirst("key:".count)) : stored)
        }
    }
}

/// Seerr (Jellyseerr/Overseerr): search, discovery, a title's page, requests. Every call carries the API key in
/// `X-Api-Key`, or the signed-in session as its cookie; the key's owner, or the one signed in, is the one requesting.
public struct SeerrClient: Sendable {
    public let baseURL: URL
    private let credential: SeerrCredential
    private let transport: any HTTPTransport
    private let now: @Sendable () -> Date
    /// Whether Seerr is still at the address, asked before the key or the session goes there (`SeerrModel.askAgain`).
    private let isThere: @Sendable () async -> Bool

    public init(
        baseURL: URL, credential: SeerrCredential, transport: any HTTPTransport, now: @escaping @Sendable () -> Date = Date.init,
        isThere: @escaping @Sendable () async -> Bool = { true }
    ) {
        self.baseURL = baseURL
        self.credential = credential
        self.transport = transport
        self.now = now
        self.isThere = isThere
    }

    /// What tells this Seerr from any other, asked without a key: the public half of the key pair each one makes for its
    /// push messages.
    public static func id(at baseURL: URL, transport: any HTTPTransport) async -> String? {
        struct Settings: Decodable { let vapidPublic: String }
        let anyone = SeerrClient(baseURL: baseURL, credential: .apiKey(""), transport: transport)
        let settings: Settings? = try? await anyone.get("/settings/public")
        return settings?.vapidPublic
    }

    public func usesSameAccount(as other: Self) -> Bool {
        baseURL == other.baseURL && credential == other.credential
    }

    public enum SignIn: Sendable {
        /// The Jellyfin account Seerr signs in through.
        case jellyfin(username: String, password: String)
        /// An account made in Seerr itself.
        case seerr(email: String, password: String)
    }

    /// The first of `addresses` where Seerr answers. Its status page is asked, which wants no key, so no key or password
    /// goes anywhere before that, and that question may follow a proxy from http to https on the same host. All are asked
    /// side by side: a firewall that drops what it doesn't know held https for ten seconds, with Seerr's own port next on
    /// the list. Each still goes before those after it while it answers within `patience`.
    public static func answering(_ addresses: [URL], transport: any HTTPTransport, patience: Duration) async throws -> URL {
        let said = await answers(
            to: addresses.map { typed in { @Sendable in await answer(at: typed, transport: transport) } },
            patience: patience, first: true, enough: { $0.seerr != nil }
        ).map(\.answer)
        if let found = said.lazy.compactMap(\.seerr).first { return found }
        throw said.lazy.map(\.failure).first { $0 != .unreachable } ?? .unreachable
    }

    /// Where Seerr is for one address, or the first thing said against it.
    private static func answer(at typed: URL, transport: any HTTPTransport) async -> (seerr: URL?, failure: SeerrError) {
        var (seerr, failure): (URL?, SeerrError) = (nil, .unreachable)
        // Copied from the browser, it ends in the page that was open, so its host is asked too. First as typed: a few
        // serve Seerr under a path.
        var host = URLComponents(url: typed, resolvingAgainstBaseURL: false)
        host?.path = ""
        for url in typed.path().isEmpty ? [typed] : [typed, host?.url ?? typed] where seerr == nil {
            do {
                do {
                    _ = try await SeerrClient(baseURL: url, credential: .apiKey(""), transport: transport).status()
                    seerr = url
                } catch SeerrError.server(status: 300..<400) {
                    guard let (_, answer) = try? await transport.send(URLRequest(url: try Self.url(url, "/status"))),
                        let secure = RedirectPolicy.secure(url, answer: answer) else { throw SeerrError.server(status: 300) }
                    _ = try await SeerrClient(baseURL: secure, credential: .apiKey(""), transport: transport).status()
                    seerr = secure
                }
            } catch SeerrError.unreachable {
                // Silence says the least, and the host alone is as silent.
                break
            } catch let error as SeerrError where failure == .unreachable {
                failure = error
            } catch {}
        }
        return (seerr, failure)
    }

    /// Signs in and hands back the session. The password goes to Seerr only; the session is what's kept.
    public static func signIn(baseURL: URL, with account: SignIn, transport: any HTTPTransport) async throws -> SeerrCredential {
        let (path, body): (String, [String: String]) =
            switch account {
            case .jellyfin(let username, let password): ("/auth/jellyfin", ["username": username, "password": password])
            case .seerr(let email, let password): ("/auth/local", ["email": email, "password": password])
            }
        var request = URLRequest(url: try url(baseURL, path))
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.httpBody = try JSONEncoder().encode(body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let response: HTTPURLResponse
        do {
            (_, response) = try await transport.send(request)
        } catch {
            throw transportError(error)
        }
        switch response.statusCode {
        case 200..<300: break
        case 401, 403: throw path == "/auth/local" ? SeerrError.emailSignInRefused : SeerrError.signInRefused
        default: throw SeerrError.server(status: response.statusCode)
        }
        let cookies = HTTPCookie.cookies(
            withResponseHeaderFields: response.allHeaderFields as? [String: String] ?? [:], for: request.url!)
        guard let session = cookies.first(where: { $0.name == "connect.sid" })?.value else {
            throw SeerrError.server(status: response.statusCode)
        }
        return .session(session)
    }

    /// Who Seerr takes the credential for: proof it works. (`/status` answers anyone.)
    public func me() async throws {
        _ = try await exchange("GET", "/auth/me")
    }

    public struct RequestUser: Decodable, Sendable {
        public let id: Int?
        let permissions: Int?
    }

    public func requestUser() async throws -> RequestUser { try await get("/auth/me") }

    /// Seerr's version: proof the address and the key work.
    public func status() async throws -> String {
        struct Status: Decodable { let version: String }
        let status: Status = try await get("/status")
        return status.version
    }

    /// Movies and shows by name; people are left out.
    public func search(_ query: String) async throws -> [SeerrTitle] {
        let page: RawPage = try await get("/search", query: [URLQueryItem(name: "query", value: query), URLQueryItem(name: "page", value: "1")])
        return page.results.compactMap(title)
    }

    public func discover(_ selection: SeerrDiscoverQuery, page: Int) async throws -> SeerrDiscoverPage {
        let request = selection.request(page: page)
        if selection.feed == .watchlist {
            let raw: SeerrRawDiscoverPage<SeerrWatchlistEntry> = try await get(request.path, query: request.query)
            let number = try raw.pageNumber(requested: page)
            return SeerrDiscoverPage(titles: try await watchlistTitles(raw.results), number: number,
                totalPages: raw.lastPage(requested: page, limit: .max))
        }
        let raw: SeerrRawDiscoverPage<RawTitle> = try await get(request.path, query: request.query)
        let titles = raw.results.compactMap { item -> SeerrTitle? in
            let type = item.mediaType == nil ? request.type : item.mediaType.flatMap(SeerrMediaType.init)
            guard request.type == nil || type == request.type else { return nil }
            if case .recommendations(_, let source) = selection.feed, item.id == source { return nil }
            return title(item, type: type)
        }
        return SeerrDiscoverPage(titles: titles, number: try raw.pageNumber(requested: page), totalPages: raw.lastPage(requested: page, limit: 500))
    }

    public func discoverGenres(_ type: SeerrMediaType) async throws -> [SeerrDiscoverCategory] {
        if let withArt: [SeerrDiscoverCategory] = try? await get("/discover/genreslider/\(type.rawValue)"), !withArt.isEmpty {
            return withArt
        }
        return try await get("/genres/\(type.rawValue)")
    }

    public func discoverLanguages() async throws -> [SeerrDiscoverLanguage] {
        try await get("/languages")
    }

    public func discoverProviders(_ type: SeerrMediaType, region: String) async throws -> [SeerrDiscoverCategory] {
        try await get("/watchproviders/\(type == .movie ? "movies" : "tv")", query: [URLQueryItem(name: "watchRegion", value: region)])
    }

    /// The watchlist gives IDs, with richer media state only on Seerr-native entries.
    private func watchlistTitles(_ entries: [SeerrWatchlistEntry]) async throws -> [SeerrTitle] {
        let seeds = entries.compactMap { entry -> (SeerrMediaType, Int, SeerrTitle?)? in
            let kind = entry.mediaType ?? entry.type
            guard let type = kind == "show" ? .tv : kind.flatMap(SeerrMediaType.init), let id = entry.tmdbId, id > 0 else { return nil }
            let (status, download) = Self.status(entry.media, release: nil, now: now())
            let fallback = entry.title.flatMap { name in
                name.isEmpty ? nil : SeerrTitle(tmdbID: id, mediaType: type, title: name, year: nil, posterPath: nil,
                    backdropPath: nil, overview: nil, status: status, download: download)
            }
            return (type, id, fallback)
        }
        return try await withThrowingTaskGroup(of: (Int, SeerrTitle?).self) { group in
            for (index, seed) in seeds.enumerated() {
                let (type, id, fallback) = seed
                group.addTask {
                    // The answer first, then the pair: in one, the released app loses it (`ReleaseBuildTests`).
                    let found: SeerrTitle?
                    do {
                        found = try await title(type, tmdbID: id)
                    } catch SeerrError.server(status: 404) {
                        found = fallback
                    } catch {
                        guard let fallback else { throw error }
                        found = fallback
                    }
                    return (index, found)
                }
            }
            var titles = Array<SeerrTitle?>(repeating: nil, count: seeds.count)
            for try await (index, title) in group { titles[index] = title }
            return titles.compactMap(\.self)
        }
    }

    /// A movie's or a show's own page.
    public func title(_ type: SeerrMediaType, tmdbID: Int) async throws -> SeerrTitle {
        let raw: RawTitle = try await get("/\(type.rawValue)/\(tmdbID)")
        guard let page = title(raw, type: type) else { throw SeerrError.server(status: 200) }
        return page
    }

    /// Rotten Tomatoes' Tomatometer for a movie or a show, percent, from Seerr's ratings call. Nil when Seerr has
    /// none, the title isn't on Rotten Tomatoes (a 404), or Seerr doesn't answer: a missing score is never an error.
    public func criticsScore(_ type: SeerrMediaType, tmdbID: Int) async -> Int? {
        struct Ratings: Decodable { let criticsScore: Double? }
        let ratings: Ratings? = try? await get("/\(type.rawValue)/\(tmdbID)/ratings")
        return ratings?.criticsScore.flatMap { (0...100).contains($0) ? Int($0.rounded()) : nil }
    }

    /// Seerr's default 1080p and 4K servers, plus the destinations advanced requesters can pick. A server whose
    /// Radarr or Sonarr doesn't answer keeps its quality without its profiles.
    public func requestOptions() async throws -> [SeerrMediaType: SeerrRequestOptions] {
        try await requestOptions(for: requestUser())
    }

    public func requestOptions(for account: RequestUser) async throws -> [SeerrMediaType: SeerrRequestOptions] {
        async let movies = requestOptions(.movie, from: "radarr", for: account)
        async let shows = requestOptions(.tv, from: "sonarr", for: account)
        return try await [.movie: movies, .tv: shows]
    }

    private func requestOptions(_ type: SeerrMediaType, from kind: String, for account: RequestUser) async throws
        -> SeerrRequestOptions
    {
        let permissions = SeerrPermissions(rawValue: account.permissions ?? 0)
        let list: [RawServer] = try await get("/service/\(kind)")
        let allowed = list.filter { $0.is4k ? permissions.mayRequest4K(type) : permissions.mayRequest(type) }
        let hd = allowed.first { $0.isDefault && !$0.is4k }?.id
        let uhd = allowed.first { $0.isDefault && $0.is4k }?.id
        let loaded = await withTaskGroup(of: SeerrQualityServer.self) { group in
            for raw in allowed where permissions.mayChooseProfile || raw.id == hd || raw.id == uhd {
                group.addTask {
                    struct Details: Decodable { let profiles: [SeerrProfile] }
                    let details: Details? = try? await get("/service/\(kind)/\(raw.id)")
                    return SeerrQualityServer(
                        serverID: raw.id, profileID: raw.activeProfileId ?? -1, profiles: details?.profiles ?? [],
                        name: raw.name, profilesLoaded: details != nil)
                }
            }
            var found: [Int: SeerrQualityServer] = [:]
            for await server in group { found[server.serverID] = server }
            return found
        }
        var options = SeerrRequestOptions(
            hd: hd.flatMap { loaded[$0] }, uhd: uhd.flatMap { loaded[$0] },
            choosesProfile: permissions.mayChooseProfile,
            additionalHD: allowed.filter { !$0.is4k && $0.id != hd }.compactMap { loaded[$0.id] },
            additionalUHD: allowed.filter { $0.is4k && $0.id != uhd }.compactMap { loaded[$0.id] })
        options.userID = account.id
        return options
    }

    public func request(_ request: SeerrRequest) async throws {
        let (_, response) = try await response("POST", "/request", body: try JSONEncoder().encode(request))
        if response.statusCode == 202, request.mediaType == .tv { throw SeerrError.noSeasonsAvailable }
    }

    public func cancel(requestID: Int) async throws {
        _ = try await exchange("DELETE", "/request/\(requestID)")
    }

    /// The newest hundred requests; `requestedBy`, only that person's (Seerr gives a request manager everyone's).
    public func requests(requestedBy: Int? = nil) async throws -> [SeerrRequestItem] {
        let query = [URLQueryItem(name: "take", value: "100"), URLQueryItem(name: "sort", value: "added")]
            + (requestedBy.map { [URLQueryItem(name: "requestedBy", value: String($0))] } ?? [])
        let page: RawRequestPage = try await get("/request", query: query)
        return page.results.compactMap { raw in
            guard let media = raw.media, let tmdbID = media.tmdbId, let type = media.mediaType.flatMap(SeerrMediaType.init) else { return nil }
            // This request's own state, on its own quality's side, stands in for the title's.
            let is4k = raw.is4k ?? false
            let (status, download) = Self.side(
                is4k ? media.status4k : media.status, is4k ? media.downloadStatus4k : media.downloadStatus,
                requests: [RawRequestState(id: raw.id, status: raw.status)], release: nil, now: now())
            // What `side` leaves out for a title partly in the library: that this request still waits, and what is
            // downloading for it.
            let downloads = (is4k ? media.downloadStatus4k : media.downloadStatus) ?? []
            let inProgress = downloads.isEmpty ? nil : Self.combinedDownload(downloads)
            return SeerrRequestItem(
                id: raw.id, tmdbID: tmdbID, mediaType: type, is4k: raw.is4k ?? false, status: status, download: download,
                createdAt: SeerrDates.instant(raw.createdAt), pending: raw.status == 1, inProgress: inProgress)
        }
    }

    // MARK: Status

    /// Seerr's media status (1 unknown, 2 pending, 3 processing, 4 partly available, 5 available) with its requests'
    /// (1 pending approval, 2 approved, 3 declined) and the downloader's progress.
    /// A title's state over both qualities: in the library in either, it's in the library; otherwise whichever is
    /// further along (a 4K-only request reads as requested, not new).
    static func status(_ media: RawMedia?, release: Date?, now: Date) -> (SeerrStatus, SeerrDownload?) {
        guard let media else { return (.notRequested, nil) }
        let (hd, uhd) = sides(media, release: release, now: now)
        if hd.0 == .available || uhd.0 == .available { return (.available, nil) }
        return rank(uhd.0) > rank(hd.0) ? uhd : hd
    }

    /// 1080p's state and 4K's, each on its own.
    static func sides(_ media: RawMedia, release: Date?, now: Date) -> ((SeerrStatus, SeerrDownload?), (SeerrStatus, SeerrDownload?)) {
        let requests = media.requests ?? []
        return (
            side(media.status, media.downloadStatus, requests: requests.filter { $0.is4k != true }, release: release, now: now),
            side(media.status4k, media.downloadStatus4k, requests: requests.filter { $0.is4k == true }, release: release, now: now)
        )
    }

    private static func rank(_ status: SeerrStatus) -> Int {
        switch status {
        case .notRequested: 0
        case .declined: 1
        case .available: 2
        case .requested: 3
        case .needsApproval: 4
        case .comingSoon: 5
        case .searching: 6
        case .downloading: 7
        }
    }

    /// One quality's state: its media status, its downloads and the requests for it.
    static func side(
        _ status: Int?, _ downloads: [RawDownload]?, requests: [RawRequestState], release: Date?, now: Date
    ) -> (SeerrStatus, SeerrDownload?) {
        guard let status else { return (.notRequested, nil) }
        let declined = !requests.isEmpty && requests.allSatisfy { $0.status == 3 }
        switch status {
        case 4, 5:
            return (.available, nil)
        case 3:
            // A show fetches several episodes at once: the bar and the time are the whole lot's, not the first's.
            if let downloads, !downloads.isEmpty {
                return (.downloading, combinedDownload(downloads))
            }
            if let release, release > now { return (.comingSoon(release), nil) }
            return (.searching, nil)
        case 2:
            if declined { return (.declined, nil) }
            return (requests.contains { $0.status == 1 } ? .needsApproval : .requested, nil)
        default:
            return (declined ? .declined : .notRequested, nil)
        }
    }

    /// A title page's Studio: a show's networks, as Jellyfin names a show's studio; a movie's production companies.
    /// The other list stands in when the first is missing or empty.
    public static func studios(_ type: SeerrMediaType, companies: [String]?, networks: [String]?) -> [String]? {
        let (first, other) = type == .tv ? (networks, companies) : (companies, networks)
        return first.flatMap { $0.isEmpty ? nil : $0 } ?? other
    }

    /// Several downloads as one: the share done of their total size (those whose size is known), the last to finish.
    static func combinedDownload(_ parts: [RawDownload]) -> SeerrDownload {
        let sized = parts.compactMap { part in part.size.map { (size: $0, left: part.sizeLeft ?? $0) } }
        let size = sized.map(\.size).reduce(0, +)
        let fraction = size > 0 ? 1 - sized.map(\.left).reduce(0, +) / size : 0
        // An episode that is here already doesn't make the paused rest a download that runs.
        let coming = parts.filter { $0.sizeLeft != 0 }
        let paused = !coming.isEmpty && coming.allSatisfy { $0.status == "paused" }
        return SeerrDownload(
            finishes: parts.compactMap { SeerrDates.instant($0.estimatedCompletionTime) }.max(),
            fraction: min(max(fraction, 0), 1), size: size > 0 ? size : nil, paused: paused ? true : nil)
    }

    private func title(_ raw: RawTitle) -> SeerrTitle? {
        title(raw, type: raw.mediaType.flatMap(SeerrMediaType.init))
    }

    private func title(_ raw: RawTitle, type: SeerrMediaType?) -> SeerrTitle? {
        guard let type, let name = raw.title ?? raw.name else { return nil }
        let released = SeerrDates.day(raw.releaseDate ?? raw.firstAirDate)
        let (status, download) = Self.status(raw.mediaInfo, release: released, now: now())
        let year = released.map { Calendar(identifier: .gregorian).dateComponents(in: .gmt, from: $0).year ?? 0 }
        var title = SeerrTitle(
            tmdbID: raw.id, mediaType: type, title: name, year: year, posterPath: raw.posterPath, backdropPath: raw.backdropPath,
            overview: raw.overview, status: status, download: download)
        title.runtime = raw.runtime
        title.seasons = (raw.seasons ?? []).map(\.seasonNumber).filter { $0 > 0 }
        let counts = (raw.seasons ?? []).compactMap { season in season.episodeCount.map { (season.seasonNumber, $0) } }
        title.seasonEpisodes = counts.isEmpty ? nil : Dictionary(counts, uniquingKeysWith: { a, _ in a })
        title.tagline = raw.tagline.flatMap { $0.isEmpty ? nil : $0 }
        title.genres = (raw.genres ?? []).map(\.name)
        title.language = raw.originalLanguage
        title.released = released
        title.cast = (raw.credits?.cast ?? []).prefix(12).map { SeerrPerson(name: $0.name, role: $0.character, photoPath: $0.profilePath) }
        let crew = raw.credits?.crew ?? []
        title.directors = crew.filter { $0.job == "Director" }.map(\.name)
        title.studios = Self.studios(type, companies: raw.productionCompanies?.map(\.name), networks: raw.networks?.map(\.name))
        title.ageRating = (type == .movie ? raw.releases : raw.contentRatings)?.rating(in: Locale.current.region?.identifier)
        // 4 is one Radarr or Sonarr didn't take: Seerr refuses a second, so it has to be withdrawn to ask again.
        title.openRequests = (raw.mediaInfo?.requests ?? []).filter { [1, 2, 4].contains($0.status) }
            .map { SeerrOpenRequest(id: $0.id, requestedBy: $0.requestedBy?.id) }
        title.writers = Array(crew.filter { ["Screenplay", "Writer"].contains($0.job ?? "") }.map(\.name).prefix(3))
        title.trailerURL = (raw.relatedVideos ?? []).filter { $0.type == "Trailer" }.lazy
            .compactMap { $0.url.flatMap(URL.init(string:)) }
            .first { ["http", "https"].contains($0.scheme?.lowercased() ?? "") }
        title.requestIDs = (raw.mediaInfo?.requests ?? []).map(\.id)
        title.addedAt = SeerrDates.instant(raw.mediaInfo?.mediaAddedAt)
        if let media = raw.mediaInfo {
            let (hd, uhd) = Self.sides(media, release: released, now: now())
            (title.hdStatus, title.uhdStatus) = (hd.0, uhd.0)
            title.partiallyAvailableHD = media.status == 4 ? true : nil
            title.partiallyAvailableUHD = media.status4k == 4 ? true : nil
            let ids = [media.jellyfinMediaId, media.jellyfinMediaId4k].compactMap { $0 }.filter { !$0.isEmpty }
            title.jellyfinItemIDs = ids.isEmpty ? nil : ids
        }
        title.rating = raw.voteAverage.flatMap { $0 > 0 ? $0 : nil }
        if type == .tv, let seasons = raw.mediaInfo?.seasons {
            // 5 available, 4 partly (Seerr takes no new request for either); 2 and 3 asked for and on their way.
            title.librarySeasons = seasons.filter { [4, 5].contains($0.status ?? 0) }.map(\.seasonNumber)
            title.requestedSeasons = seasons.filter { [2, 3].contains($0.status ?? 0) }.map(\.seasonNumber)
            title.librarySeasons4K = seasons.filter { [4, 5].contains($0.status4k ?? 0) }.map(\.seasonNumber)
            title.requestedSeasons4K = seasons.filter { [2, 3].contains($0.status4k ?? 0) }.map(\.seasonNumber)
        }
        return title
    }

    // MARK: Transport

    private func get<T: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        let data = try await exchange("GET", path, query: query)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw SeerrError.server(status: 200)
        }
    }

    private static func url(_ baseURL: URL, _ path: String, query: [URLQueryItem] = []) throws -> URL {
        guard var c = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
            ["http", "https"].contains(c.scheme?.lowercased() ?? ""), c.host != nil
        else { throw SeerrError.unreachable }
        c.percentEncodedPath = ServerAddress.appendingPath("/api/v1" + path, to: c.percentEncodedPath)
        c.percentEncodedQueryItems = query.isEmpty ? nil : ServerAddress.encoded(query)
        guard let url = c.url else { throw SeerrError.unreachable }
        return url
    }

    private func exchange(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil) async throws -> Data {
        try await response(method, path, query: query, body: body).0
    }

    private func response(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil)
        async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: try Self.url(baseURL, path, query: query))
        request.httpMethod = method
        // The session is sent as given, never mixed with what the system's cookie store holds.
        request.httpShouldHandleCookies = false
        switch credential {
        case .apiKey(let key): request.setValue(key, forHTTPHeaderField: "X-Api-Key")
        case .session(let cookie): request.setValue("connect.sid=" + cookie, forHTTPHeaderField: "Cookie")
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        guard await isThere() else { throw SeerrError.unreachable }
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch {
            throw Self.transportError(error)
        }
        switch response.statusCode {
        case 200..<300: return (data, response)
        case 401, 403: throw refusal(status: response.statusCode, method: method, data: data)
        default: throw SeerrError.server(status: response.statusCode)
        }
    }

    private static func transportError(_ error: any Error) -> SeerrError {
        (error as? JellyfinError) == .untrustedCertificate ? .untrustedCertificate : .unreachable
    }

    private func refusal(status: Int, method: String, data: Data) -> SeerrError {
        struct Reply: Decodable { let message: String }
        if method != "GET" {
            let message = (try? JSONDecoder().decode(Reply.self, from: data))?.message ?? ""
            if status == 403, message.localizedCaseInsensitiveContains("blocklist") || message.localizedCaseInsensitiveContains("blacklist") {
                return .blocklisted
            }
            if message.localizedCaseInsensitiveContains("quota") || message.localizedCaseInsensitiveContains("request limit") {
                return .quotaReached
            }
            if status == 403 || message.localizedCaseInsensitiveContains("permission") {
                return .permissionDenied
            }
        }
        if case .session = credential { return .sessionRejected }
        return .keyRejected
    }
}
