import KinofinKit
import KinofinModels
import Observation

/// Explore's Discover side on the Mac. Its Library side is the shared `ExploreLibraryModel`.
@MainActor @Observable final class SeerrDiscover {
    /// Seerr's Trending and Upcoming Movies; nil until they load, empty when Seerr has nothing for either.
    private(set) var shelves: [(String, [SeerrTitle])]?
    /// Why the last ask brought nothing.
    private(set) var failure: SeerrError?
    private let seerr: @MainActor () async -> SeerrClient?

    init(seerr: @escaping @MainActor () async -> SeerrClient?) {
        self.seerr = seerr
    }

    /// Try Again and Refresh: what is there stays until Seerr answers, and when it doesn't.
    func retry() async {
        guard let seerr = await seerr() else { return }
        do { (shelves, failure) = (try await DiscoverRules.shelves(seerr), nil) } catch {
            // Cut off by leaving the page, it has no answer to show there the next time.
            if !Task.isCancelled { failure = error as? SeerrError ?? .unreachable }
        }
    }

    func load() async {
        if shelves == nil { await retry() }
    }
}
