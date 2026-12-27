import Foundation

public struct SeerrDiscoverQuery: Hashable, Sendable {
    public enum Feed: Hashable, Sendable {
        case trending, watchlist
        case catalog(SeerrMediaType, Category? = nil)
        case upcoming(SeerrMediaType)
        case recommendations(SeerrMediaType, Int)
    }

    public enum Category: Hashable, Sendable {
        case genre(Int), company(Int)
    }

    public enum Sort: String, CaseIterable, Sendable {
        case popularity, releaseDate, rating

        func parameter(for type: SeerrMediaType) -> String {
            switch self {
            case .popularity: "popularity.desc"
            case .releaseDate: type == .movie ? "primary_release_date.desc" : "first_air_date.desc"
            case .rating: "vote_average.desc"
            }
        }
    }

    public let feed: Feed
    public var sort = Sort.popularity
    public var mediaType: SeerrMediaType?
    public var trendingThisWeek = false
    public var originalLanguage: String?
    public var provider: SeerrDiscoverCategory?
    public var region: String?

    public init(_ feed: Feed) { self.feed = feed }

    public var catalogType: SeerrMediaType? {
        if case .catalog(let type, _) = feed { return type }
        return nil
    }

    func request(page: Int) -> (path: String, type: SeerrMediaType?, query: [URLQueryItem]) {
        var parameters = [URLQueryItem(name: "page", value: String(page))]
        switch feed {
        case .trending:
            if let mediaType { parameters.append(URLQueryItem(name: "mediaType", value: mediaType.rawValue)) }
            if trendingThisWeek { parameters.append(URLQueryItem(name: "timeWindow", value: "week")) }
            return ("/discover/trending", mediaType, parameters)
        case .catalog(let type, let category):
            parameters.append(URLQueryItem(name: "sortBy", value: sort.parameter(for: type)))
            switch category {
            case .genre(let id): parameters.append(URLQueryItem(name: "genre", value: String(id)))
            case .company(let id): parameters.append(URLQueryItem(name: type == .movie ? "studio" : "network", value: String(id)))
            case nil: break
            }
            if let originalLanguage { parameters.append(URLQueryItem(name: "language", value: originalLanguage)) }
            if let provider, let region {
                parameters.append(URLQueryItem(name: "watchProviders", value: String(provider.id)))
                parameters.append(URLQueryItem(name: "watchRegion", value: region))
            }
            return ("/discover/\(type == .movie ? "movies" : "tv")", type, parameters)
        case .upcoming(let type):
            return ("/discover/\(type == .movie ? "movies" : "tv")/upcoming", type, parameters)
        case .recommendations(let type, let id):
            return ("/\(type.rawValue)/\(id)/recommendations", type, parameters)
        case .watchlist:
            return ("/discover/watchlist", nil, parameters)
        }
    }
}

public struct SeerrDiscoverPage: Sendable {
    public let titles: [SeerrTitle]
    public let number: Int
    public let totalPages: Int

    public init(titles: [SeerrTitle], number: Int, totalPages: Int) {
        self.titles = titles
        self.number = number
        self.totalPages = totalPages
    }
}

public struct SeerrDiscoverCategory: Decodable, Identifiable, Hashable, Sendable {
    public let id: Int
    public let name: String
    public var backdrops: [String]?
    public var logoPath: String?

    public init(id: Int, name: String, backdrops: [String]? = nil, logoPath: String? = nil) {
        self.id = id
        self.name = name
        self.backdrops = backdrops
        self.logoPath = logoPath
    }

    public var backdropURL: URL? { SeerrTitle.image(backdrops?.first, width: "w780") }
    /// In white and light grey, by TMDB's own filter, as on Seerr's Discover page: most of the logos are black, which
    /// a dark tile hides.
    public var logoURL: URL? { SeerrTitle.image(logoPath, width: "w300_filter(duotone,ffffff,bababa)") }
}

public struct SeerrDiscoverLanguage: Decodable, Identifiable, Sendable {
    public let id: String
    public let name: String

    enum CodingKeys: String, CodingKey { case id = "iso_639_1", name = "english_name" }
}

struct SeerrRawDiscoverPage<Item: Decodable>: Decodable {
    // Some Seerr versions omit the page number or total. The requested page still works on those versions.
    let page: Int?
    let totalPages: Int?
    let results: [Item]

    func pageNumber(requested: Int) throws -> Int {
        let number = page ?? requested
        // Older servers return page one for an empty watchlist.
        guard number == requested || results.isEmpty else { throw SeerrError.server(status: 200) }
        return requested
    }

    func lastPage(requested: Int, limit: Int) -> Int {
        if results.isEmpty, page != requested { return requested }
        // TMDB caps discover endpoints at 500 even when the total reported is higher.
        return min(totalPages ?? requested, limit)
    }
}

struct SeerrWatchlistEntry: Decodable {
    let tmdbId: Int?
    let mediaType: String?
    let type: String?
    let title: String?
    let media: RawMedia?
}
