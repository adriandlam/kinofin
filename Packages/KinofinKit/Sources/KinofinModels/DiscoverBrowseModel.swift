import Foundation
import KinofinKit
import Observation

public struct DiscoverShelf: Identifiable, Hashable, Sendable {
    public let name: String
    public let feed: SeerrDiscoverQuery.Feed
    public var id: SeerrDiscoverQuery.Feed { feed }

    public init(_ name: String, _ feed: SeerrDiscoverQuery.Feed) {
        self.name = name
        self.feed = feed
    }

    /// Discover's rows in order: the person's Watchlist, Trending, then the movies, then the TV shows.
    public static let standard: [Self] = [
        Self("Watchlist", .watchlist),
        Self("Trending", .trending),
        Self("Popular Movies", .catalog(.movie)),
        Self("Upcoming Movies", .upcoming(.movie)),
        Self("Popular TV Shows", .catalog(.tv)),
        Self("Upcoming TV Shows", .upcoming(.tv)),
    ]

    /// The group the row sits under (Movies, then TV Shows); nil for Watchlist and Trending, which come first.
    public var group: SeerrMediaType? {
        switch feed {
        case .catalog(let type, _), .upcoming(let type), .recommendations(let type, _): type
        case .trending, .watchlist: nil
        }
    }

    /// Movies, then TV Shows: the order of Discover's groups, and of its genres wherever both appear.
    public static let groups: [SeerrMediaType] = [.movie, .tv]
}

public enum DiscoverDirectories {
    // Seerr has no list of studios or networks: its own Discover page has these IDs and logos written in, as here.
    public static let studios = [
        SeerrDiscoverCategory(id: 33, name: "Universal Pictures", logoPath: "/8lvHyhjr8oUKOOy2dKXoALWKdp0.png"),
        SeerrDiscoverCategory(id: 174, name: "Warner Bros. Pictures", logoPath: "/ky0xOc5OrhzkZ1N6KyUxacfQsCk.png"),
        SeerrDiscoverCategory(id: 2, name: "Walt Disney Pictures", logoPath: "/wdrCwmRnLFJhEoH8GSfymY85KHT.png"),
        SeerrDiscoverCategory(id: 4, name: "Paramount Pictures", logoPath: "/fycMZt242LVjagMByZOLUGbCvv3.png"),
        SeerrDiscoverCategory(id: 3, name: "Pixar", logoPath: "/1TjvGVDMYsj6JBxOAkUHpPEwLf7.png"),
        SeerrDiscoverCategory(id: 41077, name: "A24", logoPath: "/1ZXsGaFPgrgS6ZZGS37AqD5uU12.png"),
        SeerrDiscoverCategory(id: 420, name: "Marvel Studios", logoPath: "/hUzeosd33nzE5MCNsZxCGEKTXaQ.png"),
        SeerrDiscoverCategory(id: 127928, name: "20th Century Studios", logoPath: "/h0rjX5vjW5r8yEnUBStFarjcLT4.png"),
    ]

    public static let networks = [
        SeerrDiscoverCategory(id: 49, name: "HBO", logoPath: "/tuomPhY2UtuPTqqFnKMVHvSb724.png"),
        SeerrDiscoverCategory(id: 213, name: "Netflix", logoPath: "/wwemzKWzjKYJFfCeiB57q3r4Bcm.png"),
        SeerrDiscoverCategory(id: 2552, name: "Apple TV", logoPath: "/4KAy34EHvRM25Ih8wb82AuGU7zJ.png"),
        SeerrDiscoverCategory(id: 1024, name: "Prime Video", logoPath: "/ifhbNuuVnlwYy5oXA5VIb2YR8AZ.png"),
        SeerrDiscoverCategory(id: 2739, name: "Disney+", logoPath: "/gJ8VX6JSu3ciXHuC2dDGAo2lvwM.png"),
        SeerrDiscoverCategory(id: 453, name: "Hulu", logoPath: "/pqUTCleNUiTLAVlelGxUgWn1ELh.png"),
        SeerrDiscoverCategory(id: 174, name: "AMC", logoPath: "/pmvRmATOCaDykE6JrVoeYxlFHw3.png"),
        SeerrDiscoverCategory(id: 4, name: "BBC One", logoPath: "/mVn7xESaTNmjBUyUtGNvDQd3CT1.png"),
        SeerrDiscoverCategory(id: 6, name: "NBC", logoPath: "/o3OedEP0f9mfZr33jz2BfXOUK5.png"),
        SeerrDiscoverCategory(id: 2, name: "ABC", logoPath: "/ndAvF4JLsliGreX87jAc9GdjmJY.png"),
    ]
}

/// One server query. The request owns its slot until it finishes, and only a failed page can be retried.
public struct DiscoverPaging: Sendable {
    public private(set) var titles: [SeerrTitle] = []
    public private(set) var nextPage: Int? = 1
    public private(set) var pending: Int?
    /// Why the last page asked for didn't come.
    public private(set) var failure: SeerrError?
    public var failed: Bool { failure != nil }
    public private(set) var loaded = false
    public private(set) var firstPageCount = 0

    public init() {}

    public mutating func begin(retry: Bool = false, refresh: Bool = false) -> Int? {
        guard pending == nil, refresh || !failed || retry, let number = refresh ? 1 : nextPage else { return nil }
        pending = number
        failure = nil
        return number
    }

    public mutating func finish(_ number: Int, with result: SeerrDiscoverPage?, failure: SeerrError? = nil) {
        guard pending == number else { return }
        pending = nil
        guard let result, result.number == number else {
            self.failure = failure ?? .unreachable
            return
        }
        if number == 1 { titles = [] }
        var seen = Set(titles.map(\.id))
        titles.append(contentsOf: result.titles.filter { seen.insert($0.id).inserted })
        if number == 1 { firstPageCount = titles.count }
        loaded = true
        nextPage = number < result.totalPages ? number + 1 : nil
    }
}

@MainActor @Observable public final class DiscoverBrowseModel {
    public enum Genres {
        case loading, loaded([SeerrDiscoverCategory]), failed(SeerrError)
    }

    private var results: [SeerrDiscoverQuery: DiscoverPaging] = [:]
    public private(set) var genres: [SeerrMediaType: Genres] = [:]
    @ObservationIgnored private var genreLoads: Set<SeerrMediaType> = []
    @ObservationIgnored private var generation = 0

    public init() {}

    public func page(_ query: SeerrDiscoverQuery) -> DiscoverPaging { results[query] ?? DiscoverPaging() }

    public func forget() {
        generation += 1
        results = [:]
        genres = [:]
        genreLoads = []
    }

    public func load(_ query: SeerrDiscoverQuery, client: SeerrClient?, first: Bool = false,
        retry: Bool = false, refresh: Bool = false) async {
        var current = page(query)
        guard !first || !current.loaded || refresh, let number = current.begin(retry: retry, refresh: refresh) else { return }
        let started = generation
        results[query] = current
        // A grid can disappear or change filters while the page is in flight. Keep its result in the query's cache.
        let result = await Task { try await client?.discover(query, page: number) }.result
        guard generation == started else { return }
        current.finish(number, with: try? result.get(), failure: Self.failure(result))
        results[query] = current
    }

    public func loadGenres(_ type: SeerrMediaType, client: SeerrClient?, refresh: Bool = false) async {
        guard (!genreLoads.contains(type)), genres[type] == nil || refresh else { return }
        genreLoads.insert(type)
        let started = generation
        if genres[type] == nil { genres[type] = .loading }
        let result = await Task { try await client?.discoverGenres(type) }.result
        guard generation == started else { return }
        genreLoads.remove(type)
        if let found = try? result.get() {
            genres[type] = .loaded(found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
        } else if case .loaded = genres[type] {
            // Keep the last list visible when a refresh fails.
        } else {
            genres[type] = .failed(Self.failure(result) ?? .unreachable)
        }
    }

    private static func failure<Answer>(_ result: Result<Answer, any Error>) -> SeerrError? {
        if case .failure(let error) = result { error as? SeerrError } else { nil }
    }

    public func loadShelves(client: SeerrClient, refresh: Bool) async {
        await withTaskGroup(of: Void.self) { group in
            for shelf in DiscoverShelf.standard {
                let query = SeerrDiscoverQuery(shelf.feed)
                group.addTask { await self.load(query, client: client, first: true, retry: true, refresh: refresh) }
            }
            for type in DiscoverShelf.groups {
                group.addTask { await self.loadGenres(type, client: client, refresh: refresh) }
            }
        }
    }
}
