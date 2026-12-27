import Foundation
import KinofinKit

/// Open and speculative title pages share a small, account-scoped LRU, on every device.
@MainActor public final class TitlePageCache {
    private let capacity: Int
    private let droppingStale: Bool
    private let now: @Sendable () -> Date
    /// What the downloads saved, given to each page made from here on.
    public var saved: SavedTitles?
    /// The page a view holds of a title, for `learn` and for Play (`HomeModel.answersForPlay`). The Mac's are in a
    /// cache of their own, one for each person.
    public lazy var onScreen: @MainActor (MergedItem) -> TitlePageModel? = { [weak self] in self?.held($0) }
    private var learning: Task<Void, Never>?
    private struct Entry {
        /// The id of the title last asked for by, kept apart from the page: reading it observes nothing.
        var id: String
        /// That title's copies, as "server/item". An id names one title only within one merged list: two titles
        /// without provider IDs can share a guessed one across lists, so the id alone would hand back the other's page.
        var copies: Set<String>
        let page: TitlePageModel
        let created: Date
    }
    private var pages: [Entry] = []
    /// The spotlight's titles whose pages came whole: whose servers were asked, which of them were away, the list that
    /// goes round and the title.
    private var whole: Set<[String]> = []
    /// Every page made and still held by someone. A view keeps the page it was given after the list above let it go.
    private let made = NSHashTable<TitlePageModel>.weakObjects()

    /// `droppingStale`: on iPhone and iPad a page a minute old goes when the cache is next asked, and a title opened
    /// again starts from its tile: its view holds the page it was given. The Mac's views ask for the page each time
    /// they draw, so there a page stays until thirty newer ones push it out, and asks the servers again in place.
    public init(capacity: Int = 30, droppingStale: Bool = true, now: @escaping @Sendable () -> Date = { Date() }) {
        self.capacity = max(1, capacity)
        self.droppingStale = droppingStale
        self.now = now
    }

    private static func keys(_ item: MergedItem) -> Set<String> { Set(item.copies.map { "\($0.serverID)/\($0.item.id)" }) }

    /// By id and a shared copy first: the scan reads the observed state of every page ahead of the match, so a view
    /// asking while it draws was drawn again whenever one of those pages loaded.
    private func index(of item: MergedItem) -> Int? {
        let keys = Self.keys(item)
        return pages.firstIndex { $0.id == item.id && !$0.copies.isDisjoint(with: keys) } ?? pages.firstIndex { entry in
            let page = entry.page
            return page.item.type == item.representative.type && item.copies.contains { incoming in
                page.merged.copies.contains { $0.serverID == incoming.serverID && $0.item.id == incoming.item.id }
            }
        }
    }

    /// The title's page if one is held, without making one or counting as a use of it.
    public func held(_ item: MergedItem) -> TitlePageModel? { index(of: item).map { pages[$0].page } }

    /// Something played, or was marked watched: every page asks its servers again the next time it is wanted, the one
    /// on screen now. On every device the player's end comes here once its last report has landed.
    public func expire() {
        whole = []
        for page in made.allObjects { page.expire() }
    }

    /// These servers have their sign-in only now. A page opened in the first seconds of a launch waits for its own servers
    /// alone (`SignedInAccounts.start(for:)`): made without one of these it asks again, or its copy there was missing for a
    /// minute.
    public func expire(without servers: Set<String>) {
        for page in made.allObjects where page.loaded && !servers.isSubset(of: page.answeringServers) { page.expire() }
    }

    /// The server knows a newer place for these: it was told one, as it is every ten seconds while a title plays here, or says
    /// so itself. A page asked before then answers no Play. Opened beside Picture in Picture, it sent the title back to where it
    /// had been. What it shows stays.
    public func played(_ items: Set<String>, on server: String) {
        for page in made.allObjects where page.merged.copies.contains(where: { $0.serverID == server && items.contains($0.item.id) }) {
            page.plays += 1
        }
    }

    /// These were watched or marked, here or on another device: with no server their pages would stand where the last visit
    /// left them. So those kept are asked for again, one after another; an episode's is its show's.
    public func learn(_ titles: Set<MergedItem>, servers: [SignedInServer], down: Set<String>) {
        guard let saved, !titles.isEmpty else { return }
        learning = Task(priority: .utility) { [weak self, learning] in
            await learning?.value
            var asked: Set<String> = []
            for title in titles.map({ PageRules.show(from: $0) ?? $0 }) where asked.insert(title.id).inserted {
                guard !Task.isCancelled, let kept = saved.kept(title) else { continue }
                // The page on screen has asked by itself.
                if let page = self?.onScreen(title), page.loading || page.isFresh { continue }
                let holders = servers.filter { server in kept.copies.contains { $0.serverID == server.id } }
                _ = await PageBuilder.title(kept, servers: holders, down: down, saved: saved, searchingHeld: false)
            }
        }
    }

    /// `last`: the page its view has. That one stays while it knows each of the title's copies. A server that is back
    /// brings one it doesn't, which an episode's page never looks for: a new page then takes over what was chosen on it.
    public func page(_ item: MergedItem, home: HomeSnapshot?, opening: Bool = true, after last: TitlePageModel? = nil) -> TitlePageModel {
        let last = last.flatMap { $0.merged.sharesCopy(with: item) ? $0 : nil }
        if let last {
            if Self.keys(item).isSubset(of: Self.keys(last.merged)) { return last }
            pages.removeAll { $0.page === last }
        }
        let date = now()
        if droppingStale {
            pages.removeAll { entry in
                let page = entry.page
                return !page.loading && !page.isFresh && (page.loaded || date.timeIntervalSince(entry.created) >= PageBuilder.freshFor)
            }
        }
        var entry = index(of: item).map { pages.remove(at: $0) }
            ?? Entry(id: item.id, copies: [], page: TitlePageModel(item, home: home, now: now, saved: saved), created: date)
        entry.id = item.id
        entry.copies = Self.keys(item)
        pages.append(entry)
        let page = entry.page
        made.add(page)
        if pages.count > capacity { pages.removeFirst() }
        if let last { (page.selected, page.picks) = (last.selected, last.picks) }
        if opening { page.open(item, using: home) }
        return page
    }

    /// The page to ask for before its title is opened; nil when it is here already, or on its way. `once`: for Home's
    /// spotlight, which comes round to each of its titles every forty seconds, while a page is old after a minute: a
    /// Home left open asked for the same five for as long as it stood there (2026-12-24). A title whose page has come
    /// whole isn't asked for by it again. Pressed or opened, it asks its servers as every other does.
    public func pageAhead(_ item: MergedItem, home: HomeSnapshot?, servers: [SignedInServer], down: Set<String>,
        once: Bool = false) -> TitlePageModel? {
        if once, whole.contains(Self.turn(item, home, servers, down)) { return nil }
        let page = page(item, home: home, opening: false)
        if once { note(page, for: item, home: home, servers: servers, down: down) }
        return page.loading || page.isFresh ? nil : page
    }

    /// The spotlight's page has been asked for. One a server gave no answer for is asked for again at the next round.
    public func note(_ page: TitlePageModel, for item: MergedItem, home: HomeSnapshot?, servers: [SignedInServer], down: Set<String>) {
        if page.isFresh, page.failed.isSubset(of: down) { whole.insert(Self.turn(item, home, servers, down)) }
    }

    private static func turn(_ item: MergedItem, _ home: HomeSnapshot?, _ servers: [SignedInServer], _ down: Set<String>) -> [String] {
        GridRules.accountIDs(servers) + down.sorted() + (home?.hero.map(\.id) ?? []) + keys(item).sorted()
    }

    /// The app is in front again: the spotlight's pages are asked for once more.
    public func forgetWhole() { whole = [] }

    public func reset() {
        learning?.cancel()
        whole = []
        for page in pages.map(\.page) { page.cancelPrefetch() }
        pages.removeAll()
    }
}

public enum TitlePrefetchRules {
    public static let maxConcurrent = 2

    public static func allows(lowPower: Bool, constrained: Bool, connected: Bool) -> Bool {
        connected && !lowPower && !constrained
    }
}
