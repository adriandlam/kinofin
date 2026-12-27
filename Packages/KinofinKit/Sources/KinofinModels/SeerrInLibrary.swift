import Foundation
import KinofinKit

/// A Seerr title the library already has opens the library's own page: Play, heart, download. Found as the Mac's
/// `libraryItem(for:)` finds it: by name on every answering server, matched by TMDB number, merged.
@MainActor public final class SeerrInLibrary {
    public static let shared = SeerrInLibrary()
    /// What was found, for the session. A miss isn't kept: the servers may answer next time.
    private var found: [[String]: MergedItem] = [:]

    public init() {}

    public static func looks(_ title: SeerrTitle) -> Bool { title.status == .available || title.isPartiallyAvailable }

    /// The library's copies of the title among what a server's search returned.
    nonisolated public static func matching(_ items: [BaseItem], tmdbID: Int) -> [BaseItem] {
        items.filter { item in item.providerIDs?.contains { $0.key.lowercased() == "tmdb" && $0.value == String(tmdbID) } == true }
    }

    /// Remembered at once, so a second tap opens it with nothing to wait for.
    public func remembered(_ title: SeerrTitle, servers: [SignedInServer]) -> MergedItem? {
        found[GridRules.accountIDs(servers) + [title.id]]
    }

    public func item(for title: SeerrTitle, servers: [SignedInServer], down: Set<String>, held: [MergedItem] = []) async -> MergedItem? {
        let key = GridRules.accountIDs(servers) + [title.id]
        if let item = found[key] { return item }
        let asked = servers.filter { !down.contains($0.id) }
        // Once a server has it the others get a moment more: one that was asleep held the page up for 20 seconds.
        let lists = await answers(
            to: asked.map { server in { @Sendable in await Self.copies(of: title, on: server, held: held) } },
            patience: PageBuilder.patience, enough: { !$0.isEmpty })
        let item = LibraryMerger.merge(lists.map(\.answer)).first
        // Without a late one's answer it isn't kept: the next tap finds its copy too.
        if let item, lists.count == asked.count { found[key] = item }
        return item
    }

    /// Not on the main thread: `held` can be tens of thousands of titles.
    nonisolated private static func copies(of title: SeerrTitle, on server: SignedInServer, held: [MergedItem]) async
        -> [ItemCopy]
    {
        let type: ItemKind = title.mediaType == .movie ? .movie : .series
        func copies(_ items: [BaseItem]) -> [ItemCopy] {
            matching(items.filter { $0.type == type }, tmdbID: title.tmdbID).map {
                ItemCopy(serverID: server.id, item: $0)
            }
        }
        let present = held.flatMap { copies($0.copies.filter { $0.serverID == server.id }.map(\.item)) }
        if !present.isEmpty { return present }
        if let ids = title.jellyfinItemIDs, let byID = try? await server.client.items(ids: ids) {
            let found = copies(byID)
            if !found.isEmpty { return found }
        }
        let page = try? await server.client.items(ItemQuery(types: [type], limit: 20, searchTerm: title.title))
        return copies(page?.items ?? [])
    }
}
