import Foundation
import KinofinKit

/// A search across every server, grouped as both apps show it: Top Results, Episodes, People; Seerr's Not in Your
/// Library is asked for beside it (`LibrarySearchModel`).
public enum SearchBuilder {
    /// Every answering server's titles and people, merged into one tile per title, in the servers' order. `held`: the
    /// lists already held, read once the servers have answered, for what their own search missed for its punctuation or
    /// spacing. `renewal`: those are an earlier launch's, and being asked for again: a title on them alone may be gone from
    /// its server since, or no longer this person's to see, so it is looked at once more when they are in. `renew`: the same,
    /// asking only for the titles found on those lists alone. `late`: what is in so far, once one has answered and the rest
    /// have had a moment, and again as each of them answers: a server that is slow or doesn't answer held every result back.
    /// `clips`: whether a server may have home or music videos to find. `people` false: nothing will show any.
    @MainActor public static func library(_ term: String, servers: [SignedInServer], failing: Set<String>,
        clips: @MainActor (String) -> Bool = { _ in true }, people: Bool = true,
        visibility: LibraryVisibility = LibraryVisibility(),
        held: @escaping @MainActor () -> [MergedItem], renewal: Task<Void, Never>? = nil,
        renew: (@MainActor ([MergedItem]) async -> Void)? = nil,
        late: @escaping @MainActor (SearchResults) -> Void = { _ in }) async -> SearchResults {
        typealias Hits = (titles: [BaseItem]?, lists: [BaseItem]?, people: [BaseItem]?)
        let asked = servers.filter { !failing.contains($0.id) }
        var shown: [MergedItem] = []
        var onLists: [MergedItem] = []
        func results(_ found: [(place: Int, answer: Hits)]) async -> SearchResults {
            func copies(_ hits: (Hits) -> [BaseItem]?) -> [[ItemCopy]] {
                found.map { place, answer in (hits(answer) ?? []).map { ItemCopy(serverID: asked[place].id, item: $0) } }
            }
            var results = SearchGrouping.group(copies { ($0.titles ?? []) + ($0.lists ?? []) }, people: copies(\.people))
            results.answered = found.contains { $0.answer.titles != nil }
            // Lists and people as titles: a search of any that failed may have missed some.
            results.complete = asked.count == servers.count
                && found.allSatisfy { $0.answer.titles != nil && $0.answer.lists != nil && $0.answer.people != nil }
            results = visibility.search(results)
            let (top, before) = (results.top, shown)
            let held = visibility.items(held())
            results.top = await SearchModel.offMain { SearchMatch.merged(found: top, held: held, shown: before, term: term) }
            shown = results.top
            onLists = shown.filter { title in !top.contains(where: title.sharesCopy) }
            return results
        }
        let found = await answers(
            to: asked.map { server in
                { @Sendable [clips = clips(server.id)] in
                    async let found = try? await server.client.search(term: term)
                    async let lists = try? await server.client.lists(term: term, clips: clips)
                    async let named = people ? try? await server.client.people(term: term) : []
                    return (titles: await found, lists: await lists, people: await named)
                }
            }, patience: PageBuilder.patience, enough: { $0.titles != nil }, late: { late(await results($0)) })
        let now = await results(found)
        guard renewal != nil || renew != nil, !onLists.isEmpty, now.answered else { return now }
        late(now)
        await renewal?.value
        await renew?(onLists)
        return await results(found)
    }

    /// What Seerr found that the library can't play yet; nothing when Seerr is absent or didn't answer.
    public static func notInLibrary(_ found: [SeerrTitle]?) -> [SeerrTitle] {
        (found ?? []).filter { $0.status != .available }
    }
}
