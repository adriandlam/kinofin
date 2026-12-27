import Foundation
import KinofinKit

/// A title as Shortcuts and Siri name it: what their Play and Open act on.
public struct TitleMatch: Equatable, Sendable {
    /// Its page's link; Play follows it as `.play`.
    public let link: KinofinLink
    public let name: String
    /// "Movie, 2026", "TV Show, 2024", an episode's "S4, E7".
    public let detail: String

    public init(link: KinofinLink, name: String, detail: String) {
        self.link = link
        self.name = name
        self.detail = detail
    }

    public init(_ copy: ItemCopy) {
        let item = copy.item
        let kind = [ItemKind.movie: "Movie", .series: "TV Show"][item.type]
        let detail =
            item.type == .episode
            ? Spoilers.number(item)
            : [kind, item.productionYear.map(String.init)].compactMap { $0 }.joined(separator: ", ")
        self.init(
            link: KinofinLink(action: .open, serverID: copy.serverID, itemID: item.id),
            name: item.type == .episode ? item.seriesName ?? item.name : item.name, detail: detail)
    }
}

extension TitleMatch {
    /// Movies and shows whose name matches, server by server, for Siri and Shortcuts, which wait only so long. All are
    /// asked side by side, and once one has found something the others get a moment more, as a search gives them: asked in
    /// turn, or all waited for, one that is asleep held the answer up for ten seconds.
    public static func copies(named name: String, on servers: [(String, JellyfinClient)]) async -> [[ItemCopy]] {
        let query = ItemQuery(
            types: ItemKind.moviesAndSeries, sortBy: .title, ascending: true, limit: 20, searchTerm: name)
        return await answers(
            to: servers.map { server, client in
                { @Sendable in
                    ((try? await client.items(query))?.items ?? []).map { ItemCopy(serverID: server, item: $0) }
                }
            }, patience: PageBuilder.patience
        ) { !$0.isEmpty }.map(\.answer)
    }
}
