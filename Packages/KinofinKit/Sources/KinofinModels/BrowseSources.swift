import Foundation
import KinofinKit

public enum BrowseSources {
    public static let previewCount = 20

    /// `late`: as in `byServer`.
    public static func libraries(
        servers: [SignedInServer], skipping down: Set<String>,
        late: @escaping @MainActor ([String: [BrowseLibrary]]) -> Void = { _ in }
    ) async -> [String: [BrowseLibrary]] {
        await byServer(servers, skipping: down, late: late) { server in
            try? await server.client.views().filter(\.isLibrary).map {
                BrowseLibrary(id: LibraryID(server: server.id, item: $0.id), name: $0.name, kind: $0.collectionType)
            }
        }
    }

    /// Every server's answer by its ID, asked side by side; one that gives none isn't in it. A server that is asleep
    /// takes ten seconds over that, so once another has answered and it has had a moment, `late` is told what is in, and
    /// again as more come.
    static func byServer<Answer: Sendable>(
        _ servers: [SignedInServer], skipping down: Set<String>, late: @escaping @MainActor ([String: Answer]) -> Void,
        ask: @escaping @Sendable (SignedInServer) async -> Answer?
    ) async -> [String: Answer] {
        let servers = servers.filter { !down.contains($0.id) }
        @Sendable func named(_ found: [(place: Int, answer: Answer?)]) -> [String: Answer] {
            found.reduce(into: [:]) { $0[servers[$1.place].id] = $1.answer }
        }
        return named(
            await answers(
                to: servers.map { server in { @Sendable in await ask(server) } }, patience: PageBuilder.patience,
                enough: { $0 != nil }, late: { late(named($0)) }))
    }

    /// `whole`: every one of them answered.
    public static func genres(
        libraries: [BrowseLibrary]? = nil, servers: [SignedInServer], skipping down: Set<String>
    ) async -> (names: [String], whole: Bool) {
        await withTaskGroup(of: [String]?.self) { group in
            for server in servers where !down.contains(server.id) {
                let parents: [String?] = libraries.map { $0.filter { $0.id.server == server.id }.map { Optional($0.id.item) } } ?? [nil]
                for parent in parents {
                    group.addTask { try? await server.client.genres(types: ItemKind.moviesAndSeries, parentID: parent) }
                }
            }
            let found = await group.reduce(into: [[String]?]()) { $0.append($1) }
            return (GenreRules.merge(found.compactMap(\.self)), !found.contains { $0 == nil })
        }
    }

    @MainActor public static func collections(servers: [SignedInServer], skipping down: Set<String>,
        visibility: LibraryVisibility) async -> [HomePin] {
        let query = GridRules.query(kind: .collections, sort: .title, ascending: true)
        let sources = servers.filter { !down.contains($0.id) }.map {
            GridSource(key: $0.id, server: $0.id, client: $0.client, query: query)
        }
        let batch = await GridBuilder.pages(sources: sources, base: query, isCurrent: { !Task.isCancelled })
        return sources.flatMap { source in
            (batch.pages[source.key] ?? [:]).sorted { $0.key < $1.key }.flatMap(\.value)
                .filter { visibility.shows(ItemCopy(serverID: source.server, item: $0)) }
                .map { HomePin(.collection(LibraryID(server: source.server, item: $0.id)), title: $0.name) }
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// What the rows added to Home show: the newest of each. Their own pages are Library's. One server that is asleep held
    /// all of them up for ten seconds: `late` is told what is in once the rest have had `PageBuilder.patience`.
    /// `isWhole`: every server asked has answered for each row. `libraries`: every server's, as it last told Home.
    @MainActor public static func titles(
        of pins: [HomePin], servers: [SignedInServer], skipping down: Set<String>, visibility: LibraryVisibility,
        libraries: [ItemCopy] = [],
        late: (@MainActor ([HomePin.Source: [MergedItem]]) -> Void)? = nil
    ) async -> (rows: [HomePin.Source: [MergedItem]], isWhole: Bool) {
        let shown = pins.filter(visibility.shows)
        /// A genre is all of a server's. With a library hidden there each of the others is asked instead: what had just
        /// come to the hidden one stood in the row until the list of what to hide was read again.
        func queries(_ pin: HomePin, on server: String) -> [ItemQuery] {
            guard let query = pin.libraryQuery else { return [] }
            guard pin.id.location == nil, visibility.hidden.contains(where: { $0.server == server }) else {
                return [query]
            }
            return libraries.filter {
                $0.serverID == server && ServerLibraries.plays($0.item.collectionType)
                    && visibility.shows(LibraryID(server: server, item: $0.item.id))
            }.map { library in
                var query = query
                query.parentID = library.item.id
                return query
            }
        }
        let questions = shown.flatMap { pin in
            servers.filter {
                !down.contains($0.id) && visibility.canShowTitles(of: $0.id)
                    && (pin.id.location?.server ?? $0.id) == $0.id
            }
            .flatMap { server in queries(pin, on: server.id).map { (pin: pin.id, query: $0, server: server) } }
        }
        func rows(_ found: [(place: Int, answer: [ItemCopy]?)]) -> [HomePin.Source: [MergedItem]] {
            // In the order of the servers: it says whose copy of a title comes first.
            Dictionary(grouping: found.sorted { $0.place < $1.place }) { questions[$0.place].pin }.mapValues {
                let merged = LibraryMerger.merge($0.compactMap(\.answer))
                return Array(GridRules.sorted(merged, by: .dateAdded, ascending: false).prefix(previewCount))
            }
        }
        let found = await answers(
            to: questions.map { question in
                { @Sendable in await newest(question.query, on: question.server, visibility: visibility) }
            }, patience: PageBuilder.patience, enough: { $0 != nil }, late: { late?(rows($0)) })
        return (rows(found), found.allSatisfy { $0.answer != nil })
    }

    /// nil when the server didn't answer.
    private static func newest(
        _ query: ItemQuery, on server: SignedInServer, visibility: LibraryVisibility
    ) async -> [ItemCopy]? {
        var query = query
        var items: [ItemCopy] = []
        query.limit = previewCount
        while !Task.isCancelled {
            guard let page = try? await server.client.items(query) else { return nil }
            items += page.items.map { ItemCopy(serverID: server.id, item: $0) }.filter(visibility.shows)
            query.startIndex += page.sent
            if page.items.isEmpty || query.startIndex >= page.totalRecordCount { break }
            if items.count >= previewCount { break }
            // The rest is mostly hidden: 3,000 such titles were 150 questions.
            query.limit = 200
        }
        return items
    }
}

/// What Home's added rows are asked for: any change in it asks for them again. Trakt's lists are asked for apart.
public struct HomePinLoad: Equatable, Sendable {
    public let person: String?
    public let accounts: [String]
    let pins: [HomePin]
    let down: Set<String>
    let revision: Int
    let visibility: LibraryVisibility
    /// Only a genre's row needs them, and only with a library hidden.
    let libraries: [ItemCopy]

    @MainActor public init(person: String?, preferences: TouchBrowsePreferences, home: HomeModel) {
        self.person = person
        accounts = GridRules.accountIDs(home.servers)
        pins = preferences.values.home.enabledPins.filter { !$0.id.isTraktList }
        down = home.failingIDs
        revision = home.revision
        visibility = preferences.visibility
        libraries = visibility.hidden.isEmpty ? [] : home.libraries
    }

    /// `late`: as in `BrowseSources.titles`. What is on screen is kept by `early`.
    @MainActor public func titles(
        servers: [SignedInServer], late: @escaping @MainActor ([HomePin.Source: [MergedItem]]) -> Void
    ) async -> (rows: [HomePin.Source: [MergedItem]], isWhole: Bool) {
        await BrowseSources.titles(
            of: pins, servers: servers, skipping: down, visibility: visibility, libraries: libraries, late: late)
    }

    /// The rows until every server has answered: one on screen keeps its `old` titles. One that shows none takes what
    /// is in, also when an earlier server had nothing for it or the library its titles came from was just hidden.
    public func early(
        _ rows: [HomePin.Source: [MergedItem]], over old: [HomePin.Source: [MergedItem]]
    ) -> [HomePin.Source: [MergedItem]] {
        rows.merging(old) { visibility.items($1, skipping: down).isEmpty ? $0 : $1 }
    }
}
