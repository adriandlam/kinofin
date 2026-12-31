import Foundation
import KinofinKit

public struct GridSource: Sendable {
    public let key: String
    public let server: String
    public let client: JellyfinClient
    public let query: ItemQuery
    public init(key: String, server: String, client: JellyfinClient, query: ItemQuery) {
        self.key = key; self.server = server; self.client = client; self.query = query
    }
}

public struct GridPageBatch: Sendable {
    /// By where in its list each begins.
    public var pages: [String: [Int: [BaseItem]]]
    var incompleteSources: Set<String> = []
    /// Lists with a page that didn't answer: a hole, not the whole list, so not to be kept as it.
    var failedSources: Set<String> = []
    /// The page that has just come was the last of its list.
    var listIsWhole = false
}

public enum GridBuilder {
    /// Every list a grid is made of, in the servers' order. A folder view first asks each answering server for its
    /// libraries; nil when none said: the servers are away, not empty.
    /// `missed`: servers asked for their libraries that didn't answer, or known to be away and so not asked, so the
    /// grid lacks them.
    static func sourcesAndMisses(kind: GridKind, query: ItemQuery, servers: [SignedInServer], failing: Set<String>) async
        -> (sources: [GridSource], missed: Set<String>)? {
        let clients = servers.map { ($0.id, $0.client) }
        // With every server away all are asked, or Try Again would do nothing.
        let away = clients.allSatisfy { failing.contains($0.0) } ? [] : failing
        var libraries: [String: [BaseItem]] = [:]
        var missed = Set<String>()
        if case .folders(let type) = kind {
            missed = away
            await withTaskGroup(of: (String, [BaseItem]?).self) { group in
                for (server, client) in clients where !away.contains(server) {
                    group.addTask { (server, try? await client.views().filter { $0.collectionType == type || $0.isMixedLibrary }) }
                }
                for await (server, views) in group { if let views { libraries[server] = views } else { missed.insert(server) } }
            }
            if libraries.isEmpty { return nil }
        }
        let sources = clients.flatMap { server, client -> [GridSource] in
            let queries: [ItemQuery]
            if case .folders(let type) = kind {
                queries = (libraries[server] ?? []).map { library in
                    var q = query
                    q.parentID = library.id
                    // Beside a mixed library's folders, only the titles this list is for.
                    if library.isMixedLibrary { q.types = [.folder, type == .movies ? .movie : .series] }
                    return q
                }
            } else {
                queries = GridRules.queries(for: server, kind: kind, base: query)
            }
            return queries.enumerated().map { GridSource(key: "\(server)#\($0.offset)", server: server, client: client, query: $0.element) }
        }
        let asked = sources.filter { !away.contains($0.server) }
        // A collection or a person only on servers that are away: those are asked after all.
        return asked.isEmpty ? (sources, missed) : (asked, missed.union(sources.map(\.server).filter(away.contains)))
    }

    /// Every movie or show, asked for apart from its grid: what looks through the whole library (Trakt's lists,
    /// Explore) while Show Folders has that grid hold folders, and Play on a collection. `whole`: every server and page
    /// answered.
    @MainActor public static func titles(
        _ kind: GridKind, by field: SortField = .title, servers: [SignedInServer], failing: Set<String>
    ) async -> (items: [MergedItem], whole: Bool) {
        let query = GridRules.query(kind: kind, sort: field, ascending: true)
        guard let (sources, missed) = await sourcesAndMisses(kind: kind, query: query, servers: servers, failing: failing) else { return ([], false) }
        let batch = await pages(sources: sources, base: query)
        let whole = failing.isEmpty && missed.isEmpty && batch.incompleteSources.isEmpty
            && batch.failedSources.isEmpty && sources.allSatisfy { batch.pages[$0.key] != nil }
        return (GridRules.merged(batch.pages, sources: sources, by: query.sortBy, ascending: query.ascending), whole)
    }

    /// The lists of films that needn't be asked for whole, by `GridSource.key`: `held` is the grid's own, from `since`, and
    /// each server says what changed of it (`JellyfinClient.renewed`). In the order they had, so an unchanged list stays as
    /// it is. A short one costs no more than the questions. `silent`: those whose server gave no answer, which it has had its
    /// ten seconds for.
    static func renewed(_ sources: [GridSource], base: ItemQuery, held: [MergedItem], since: Date) async -> (
        lists: [String: [BaseItem]], silent: Set<String>
    ) {
        guard base.types == [.movie], base.recursive, base.filter == .all else { return ([:], []) }
        return await withTaskGroup(of: (String, [BaseItem]?, Bool).self) { group in
            // Two libraries of one server: whose each title is, the grid doesn't know.
            for source in sources where sources.count(where: { $0.server == source.server }) == 1 {
                group.addTask {
                    let films = held.flatMap(\.copies).filter { $0.serverID == source.server }.map(\.item)
                    var now: [BaseItem]?
                    var isSilent = false
                    if films.count > GridRules.askedWhole {
                        do {
                            now = try await source.client.renewed(films, for: source.query, since: since)
                        } catch {
                            isSilent = error as? JellyfinError == .unreachable
                        }
                    }
                    let titles = now?.map { MergedItem(serverID: source.server, item: $0) }
                    return (
                        source.key,
                        titles.map {
                            GridRules.sorted($0, by: base.sortBy, ascending: base.ascending).map(\.representative)
                        },
                        isSilent
                    )
                }
            }
            var lists: [String: [BaseItem]] = [:]
            var silent: Set<String> = []
            for await (key, films, isSilent) in group {
                lists[key] = films
                if isSilent { silent.insert(key) }
            }
            return (lists, silent)
        }
    }

    /// `allOrNothing`: a server that fails to give one of its pages isn't asked for the rest, for a caller that keeps its
    /// old titles then.
    @MainActor public static func pages(
        sources found: [GridSource], base: ItemQuery, allOrNothing: Bool = false,
        isCurrent: @MainActor () -> Bool = { true }, receive: @MainActor (GridPageBatch) -> Void = { _ in }
    ) async -> GridPageBatch {
        let clients = Dictionary(found.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        let order = found.map(\.key)
        var pages: [String: [Int: [BaseItem]]] = [:]
        // The rest of each server's pages, a few at a time: the total is the server's word, not a promise. `again`: of one
        // that didn't come.
        typealias Page = (key: String, titles: Range<Int>, again: Bool)
        var queue: [Page] = []
        var inFlight: [String] = []
        var incomplete = Set<String>(), failed = Set<String>(), gone = Set<String>()
        await withTaskGroup(of: (Page, Result<ItemPage, any Error>).self) { group in
            func ask(_ page: Page) {
                guard let source = clients[page.key] else { return }
                if allOrNothing, failed.contains(where: { clients[$0]?.server == source.server }) { return }
                var q = source.query
                (q.startIndex, q.limit) = (page.titles.lowerBound, page.titles.count)
                // The first page says how many there are to ask for.
                q.wantsTotal = q.startIndex == 0
                inFlight.append(page.key)
                let client = source.client
                group.addTask { [q] in
                    // The answer first, then the pair: in one, the released app loses it (Swift 6.4's optimiser).
                    let answer: Result<ItemPage, any Error>
                    do { answer = .success(try await client.items(q)) } catch { answer = .failure(error) }
                    return (page, answer)
                }
            }
            for key in order { ask((key, 0..<base.limit, false)) }
            for await (asked, answer) in group {
                let (key, start) = (asked.key, asked.titles.lowerBound)
                inFlight.remove(at: inFlight.firstIndex(of: key)!)
                guard isCurrent() else { continue }
                switch answer {
                case .success(let page):
                    pages[key, default: [:]][start] = page.items
                    if start == 0 {
                        if page.totalRecordCount > GridRules.maxTitles { incomplete.insert(key) }
                        queue += GridRules.pages(total: page.totalRecordCount, after: base.limit).map {
                            (key, $0, false)
                        }
                    } else if page.items.isEmpty {
                        // Past the real end: the rest of this list's pages are empty too.
                        queue.removeAll { $0.key == key && $0.titles.lowerBound > start }
                    }
                    let isWhole = !failed.contains(key) && !inFlight.contains(key) && !queue.contains { $0.key == key }
                    receive(GridPageBatch(pages: pages, listIsWhole: isWhole))
                case .failure where start > 0 && !asked.again && !gone.contains(key):
                    // Lost on the way, or with a title in it that the server can't read: once more in small pages, so that
                    // only that one's goes missing.
                    queue += stride(from: start, to: asked.titles.upperBound, by: base.limit).map {
                        (key, $0..<min($0 + base.limit, asked.titles.upperBound), true)
                    }
                case .failure(let error):
                    // No answer twice: its server is away by now, and nothing is asked for a second time any more.
                    if error as? JellyfinError == .unreachable {
                        gone.insert(key)
                        queue.removeAll { $0.key == key && $0.again }
                    }
                    incomplete.insert(key)
                    failed.insert(key)
                }
                while inFlight.count < GridRules.pagesAtOnce, !queue.isEmpty { ask(queue.removeFirst()) }
            }
        }
        return GridPageBatch(pages: pages, incompleteSources: incomplete, failedSources: failed)
    }
}
