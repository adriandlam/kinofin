import Foundation
import KinofinKit
import Observation

/// Search, on the Mac (the toolbar's field and the command bar) and the iPhone: `search` for the library's own
/// results, and Seerr asked beside it, its group joining once it answers rather than holding the library's back.
/// Recent searches, and Request in one tap.
@MainActor @Observable public final class LibrarySearchModel {
    public let search: SearchModel
    public private(set) var recent: [String]
    /// What Seerr found that the library hasn't, for the term it was asked.
    public private(set) var seerrFound: (term: String, titles: [SeerrTitle])?
    /// The term Seerr has answered for, or been waited on long enough for.
    public private(set) var seerrSettled: String?
    public private(set) var hasSeerr = false
    public private(set) var sending: Set<String> = []
    public private(set) var sent: Set<String> = []
    @ObservationIgnored private var personID = UUID()
    @ObservationIgnored private var person: String?
    /// How long No Results waits on Seerr once the library has answered.
    public static let seerrWait: Duration = .milliseconds(1500)
    @ObservationIgnored private let project: @MainActor (MergedItem) -> MergedItem
    @ObservationIgnored private var memory: RecentSearches
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let servers: @MainActor () -> (servers: [SignedInServer], failing: Set<String>)
    @ObservationIgnored private let seerr: @MainActor () async -> SeerrClient?
    @ObservationIgnored private var seerrTask: Task<Void, Never>?
    @ObservationIgnored private let visibility: @MainActor () -> LibraryVisibility
    @ObservationIgnored private let clips: @MainActor (String) -> Bool
    @ObservationIgnored private let people: Bool
    @ObservationIgnored private let renew: (@MainActor ([MergedItem]) async -> Void)?
    /// The quality last requested: the next Request asks for it again while it's open.

    /// `renewing`: the lists `held` gives, while they are an earlier launch's: asked for again from the first letter typed, and
    /// nil once they are the servers' own (`SearchBuilder.library`). `renew`: asks for those titles of them alone.
    public init(defaults: UserDefaults = .standard, held: @escaping @MainActor () -> [MergedItem]? = { nil },
        renewing: @escaping @MainActor () -> Task<Void, Never>? = { nil },
        renew: (@MainActor ([MergedItem]) async -> Void)? = nil,
        servers: @escaping @MainActor () -> (servers: [SignedInServer], failing: Set<String>),
        project: @escaping @MainActor (MergedItem) -> MergedItem = { $0 },
        seerr: @escaping @MainActor () async -> SeerrClient? = { nil },
        visibility: @escaping @MainActor () -> LibraryVisibility = { LibraryVisibility() },
        clips: @escaping @MainActor (String) -> Bool = { _ in true }, people: Bool = true
    ) {
        self.defaults = defaults
        self.visibility = visibility
        self.clips = clips
        self.people = people
        self.renew = renew
        memory = RecentSearches(defaults: defaults)
        recent = memory.read()
        self.servers = servers
        self.project = project
        self.seerr = seerr
        weak var model: LibrarySearchModel?
        search = SearchModel(held: { _ = renewing(); return held().map { visibility().items($0) } }, project: project) { term in
            guard let model else { return SearchResults() }
            return await model.find(term, held: held, renewal: renewing())
        }
        model = self
    }

    private func find(_ term: String, held: @escaping @MainActor () -> [MergedItem]?, renewal: Task<Void, Never>?) async -> SearchResults {
        let (servers, failing) = servers()
        askSeerr(term)
        let results = await SearchBuilder.library(term, servers: servers, failing: failing, clips: clips,
            people: people, visibility: visibility(), held: { held() ?? [] }, renewal: renewal, renew: renew,
            late: { [weak self] in self?.search.show($0, for: term) })
        // No Results is said once Seerr has answered, or after a while without it.
        Task { [weak self] in
            try? await Task.sleep(for: Self.seerrWait)
            guard let self, self.search.term == term, self.seerrSettled != term else { return }
            self.seerrSettled = term
        }
        return results
    }

    private func askSeerr(_ term: String) {
        seerrTask?.cancel()
        seerrTask = Task { [weak self] in
            guard let self else { return }
            let client = await self.seerr()
            guard !Task.isCancelled else { return }
            self.hasSeerr = client != nil
            guard let client else {
                self.seerrSettled = term
                return
            }
            let found = try? await client.search(term)
            guard !Task.isCancelled else { return }
            // Kept only when Seerr answered: down, it found nothing because it wasn't asked.
            if let found { self.seerrFound = (term, SearchBuilder.notInLibrary(found)) }
            self.seerrSettled = term
        }
    }

    /// Seerr's titles for what the results show; none while it hasn't answered for that, or couldn't.
    public var notInLibrary: [SeerrTitle]? {
        guard let seerrFound, seerrFound.term == search.shownTerm, !search.term.isEmpty else { return nil }
        return seerrFound.titles
    }

    public var seerrHasSettled: Bool { seerrSettled == search.term }

    /// Nothing answers the text, in the library or on Seerr: said once Seerr has answered, or been waited on long
    /// enough.
    public var nothingFound: Bool {
        search.nothingFound && (!hasSeerr || seerrHasSettled) && notInLibrary?.isEmpty != false
    }

    /// Nothing was found because no server answered: Can't Reach Your Servers, not No Results.
    public var unreachable: Bool { nothingFound && results?.answered == false }

    /// The movies and shows the grids already hold, and Home's newest, for a search to answer from as it is typed; nil
    /// while none are.
    public static func held(movies: [MergedItem]?, shows: [MergedItem]?, home: HomeSnapshot?) -> [MergedItem]? {
        var seen = Set<String>()
        let lists = [movies, shows].compactMap(\.self) + [home?.recentMovies ?? [], home?.recentShows ?? []]
        let held = lists.joined().filter { ItemKind.moviesAndSeries.contains($0.representative.type) && seen.insert($0.id).inserted }
        return held.isEmpty ? nil : held
    }

    /// Kept once a search has led somewhere: Return, a result or an action.
    public func remember(_ term: String? = nil) { recent = memory.add(term ?? search.term) }

    public func removeRecent(_ term: String) { recent = memory.remove(term) }

    /// Switch User: the next person's Recent, not the last one's.
    public func switchPerson(_ person: String?) {
        guard self.person != person?.lowercased() else { return }
        self.person = person?.lowercased()
        personID = UUID(); seerrTask?.cancel()
        search.text = ""
        seerrFound = nil; seerrSettled = nil; sent = []; sending = []
        memory = RecentSearches(defaults: defaults, person: person)
        recent = memory.read()
    }

    public func clearRecent() {
        memory.clear()
        recent = []
    }

    @discardableResult public func request(_ title: SeerrTitle, send: @MainActor () async -> Bool) async -> Bool {
        // Only one at a time; an earlier Request since cancelled can be asked again (the page refuses a live one).
        guard !sending.contains(title.id) else { return false }
        let personID = personID
        sending.insert(title.id)
        defer { if self.personID == personID { sending.remove(title.id) } }
        guard await send(), self.personID == personID else { return false }
        markSent(title)
        return true
    }

    /// Requested elsewhere (a show's seasons sheet): its row says so.
    public func markSent(_ title: SeerrTitle) {
        sent.insert(title.id)
        remember()
    }

    public var results: SearchResults? {
        search.results.map { visibility().search($0) }
    }

    /// `down`: servers not answering, whose titles dim. `shown`: a Seerr title as this phone last saw it, so one
    /// requested on its page says so here too.
    public func presentation(servers: [SignedInServer], down: Set<String> = [],
        shown: @MainActor (SeerrTitle) -> SeerrTitle = { $0 }, episodeArtwork: EpisodeArtwork = .still,
        hideSpoilers: Bool = false, known: [MergedItem] = [], saved: Set<String> = []) -> SearchPresentation {
        let results = results
        return SearchPresentation(term: search.text, results: results, nothingFound: !search.searching && results?.isEmpty == true, recent: recent,
            seerr: notInLibrary?.map(shown), hasSeerr: hasSeerr, seerrSettled: seerrHasSettled,
            sending: sending, sent: sent.filter { id in Self.stillSent(id, in: notInLibrary, shown: shown) }, servers: servers, down: down,
            episodeArtwork: episodeArtwork, hideSpoilers: hideSpoilers, known: known, saved: saved)
    }

    /// A Request made here stands only while the title as last seen agrees: cancelled since, Seerr's own word wins.
    public static func stillSent(_ id: String, in found: [SeerrTitle]?, shown: @MainActor (SeerrTitle) -> SeerrTitle) -> Bool {
        guard let title = found?.first(where: { $0.id == id }) else { return true }
        return !RequestRules.open(shown(title).status)
    }
}
