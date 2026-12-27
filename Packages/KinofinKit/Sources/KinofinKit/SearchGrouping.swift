import Foundation

/// What a search found across every server, a tile per title.
public struct SearchResults: Equatable, Sendable {
    public enum Group: Equatable, Sendable { case top, episodes, videos, collections, playlists, people, notInLibrary }

    /// Movies and shows together, in the servers' order (board `Search`: Top Results).
    public var top: [MergedItem] = []
    public var episodes: [MergedItem] = []
    /// Home and music videos.
    public var videos: [MergedItem] = []
    public var collections: [MergedItem] = []
    /// Video playlists, each its own server's.
    public var playlists: [MergedItem] = []
    /// A person on two servers is one, named by each server's own ID.
    public var people: [MergedItem] = []
    /// Seerr's titles that aren't in the library yet; empty without Seerr or while it's down.
    public var notInLibrary: [SeerrTitle] = []
    /// A server answered the search: false when every one was down or failed, so nothing found means nothing was asked.
    /// Both apps then say they can't reach them, not No Results.
    public var answered = true
    /// Every server was asked and answered: false when one was skipped as down or didn't answer, so a title may be missing.
    public var complete = true

    public init() {}

    /// The groups with something in them, in the page's order.
    public var groups: [Group] {
        [(Group.top, top.isEmpty), (.episodes, episodes.isEmpty), (.videos, videos.isEmpty),
            (.collections, collections.isEmpty), (.playlists, playlists.isEmpty), (.people, people.isEmpty),
            (.notInLibrary, notInLibrary.isEmpty)]
            .filter { !$0.1 }.map(\.0)
    }

    public var isEmpty: Bool { groups.isEmpty }
}

public enum SearchGrouping {
    /// Each server's hits (titles, then people), merged and sorted into groups.
    public static func group(_ items: [[ItemCopy]], people: [[ItemCopy]]) -> SearchResults {
        let merged = LibraryMerger.merge(items)
        var results = SearchResults()
        results.top = merged.filter { ItemKind.moviesAndSeries.contains($0.representative.type) }
        results.episodes = merged.filter { $0.representative.type == .episode }
        results.videos = merged.filter { ItemKind.clips.contains($0.representative.type) }
        results.collections = merged.filter { $0.representative.type == .boxSet }
        results.playlists = merged.filter { $0.representative.type == .playlist }
        results.people = LibraryMerger.merge(people)
        return results
    }
}

/// A search forgiven its punctuation, spacing and accents (the servers match the letters as typed), and answered from
/// the lists already held, so titles show as they are typed.
public enum SearchMatch {
    /// A name's words, by letters and digits, case and accents dropped.
    static func words(_ text: String) -> [String] {
        CommandRanking.fold(text).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// A name's letters and digits alone: "Tide-Water: Part II" is "tidewaterpartii".
    public static func squash(_ text: String) -> String { words(text).joined() }

    /// The text typed, its letters and digits taken once for all the names it is looked for in.
    private struct Term {
        let letters: String
        let bytes: [UInt8]

        init(_ text: String) {
            letters = squash(text)
            bytes = Array(letters.utf8)
        }
    }

    /// 4 when the name is the text, 3 when it starts with it, 2 when a word of it does, 1 when it only holds it, else
    /// 0; by letters and digits alone.
    public static func score(_ name: String, term: String) -> Int { score(name, Term(term)) }

    private static func score(_ name: String, _ term: Term) -> Int {
        if let plain = plainScore(name, term.bytes) { return plain }
        let words = words(name)
        let whole = words.joined()
        guard !term.bytes.isEmpty, whole.contains(term.letters) else { return 0 }
        if whole == term.letters { return 4 }
        if whole.hasPrefix(term.letters) { return 3 }
        return words.indices.contains { words[$0...].joined().hasPrefix(term.letters) } ? 2 : 1
    }

    /// The same for a name in plain ASCII, as most are, in one look over its bytes; nil for any other. To fold a name and
    /// take it apart costs two microseconds, and each letter typed does it for every title held.
    private static func plainScore(_ name: String, _ term: [UInt8]) -> Int? {
        /// Lowercase; nil for what is neither letter nor digit.
        func letter(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 0x30...0x39, 0x61...0x7a: byte
            case 0x41...0x5a: byte | 0x20
            default: nil
            }
        }
        return name.utf8.withContiguousStorageIfAvailable { name -> Int? in
            guard name.allSatisfy({ $0 < 0x80 }) else { return nil }
            guard let first = term.first else { return 0 }
            var best = 0
            var (isFirst, startsWord) = (true, true)
            for start in name.indices {
                guard let here = letter(name[start]) else {
                    startsWord = true
                    continue
                }
                defer { (isFirst, startsWord) = (false, false) }
                guard here == first, best == 0 || startsWord else { continue }
                var (at, met) = (start + 1, 1)
                while met < term.count, at < name.count {
                    if let next = letter(name[at]) {
                        guard next == term[met] else { break }
                        met += 1
                    }
                    at += 1
                }
                guard met == term.count else { continue }
                if isFirst { return name[at...].contains { letter($0) != nil } ? 3 : 4 }
                if startsWord { return 2 }
                best = 1
            }
            return best
        } ?? nil
    }

    private typealias Hit = (item: MergedItem, score: Int)

    /// Best match first. Equals go by name, then the newer, so the order is the same whoever found them: titles shown
    /// at once from the held lists stay where they are when the servers answer.
    private static func isBefore(_ a: Hit, _ b: Hit) -> Bool {
        if a.score != b.score { return a.score > b.score }
        let names = a.item.title.localizedStandardCompare(b.item.title)
        if names != .orderedSame { return names == .orderedAscending }
        return (a.item.year ?? 0, a.item.id) > (b.item.year ?? 0, b.item.id)
    }

    public static func ranked(_ items: [MergedItem], term: String) -> [MergedItem] {
        let term = Term(term)
        return items.map { Hit($0, score($0.title, term)) }.sorted(by: isBefore).map(\.item)
    }

    /// The first `count` of `hits`. Two names cost a microsecond to compare, and "the" is in a third of a library: only
    /// those that belong there are put in order.
    private static func first(_ count: Int, of hits: [Hit]) -> [Hit] {
        guard hits.count > count else { return hits.sorted(by: isBefore) }
        var best: [Hit] = []
        for hit in hits {
            if best.count == count {
                guard isBefore(hit, best[count - 1]) else { continue }
                best.removeLast()
            }
            var (low, high) = (0, best.count)
            while low < high {
                let middle = (low + high) / 2
                if isBefore(hit, best[middle]) { high = middle } else { low = middle + 1 }
            }
            best.insert(hit, at: low)
        }
        return best
    }

    /// The titles of `held` that answer `term`, best first. One or two letters are looked for at the start of a word
    /// only: anywhere, half the library answers.
    public static func local(term: String, in held: [MergedItem], limit: Int = 40) -> [MergedItem] {
        let term = Term(term)
        let least = term.letters.count < 3 ? 2 : 1
        let hits: [Hit] = held.compactMap { item in
            let score = score(item.title, term)
            return score >= least ? (item, score) : nil
        }
        // A title in two lists is dropped here: twice as many are looked at, and all of them where that isn't enough.
        let some = min(limit, hits.count) * 2
        var best = once(first(some, of: hits).map(\.item))
        if best.count < limit, some < hits.count { best = once(first(hits.count, of: hits).map(\.item)) }
        return Array(best.prefix(limit))
    }

    /// What the servers found and what was held, a tile per title, best first. `shown`: the titles on screen already,
    /// which stay where they are: what a slower server adds comes after them, not under a finger.
    public static func merged(found: [MergedItem], held: [MergedItem], shown: [MergedItem] = [], term: String,
        limit: Int = 40) -> [MergedItem] {
        // Those the servers found too are dropped again, each of their copies one held title at most.
        let enough = limit + found.reduce(0) { $0 + $1.copies.count + 1 }
        let best = ranked(once(found + local(term: term, in: held, limit: enough)), term: term).prefix(limit)
        let kept = once(shown.compactMap { shown in best.first { $0.sharesCopy(with: shown) } })
        return kept + best.filter { item in !kept.contains { $0.id == item.id } }
    }

    /// The first of each title. Its ID can differ from list to list (one without the copy that has a TMDB ID goes by
    /// another), so a title is known by its copies too; and two lists with a copy each, from two servers, share only the ID.
    private static func once(_ items: [MergedItem]) -> [MergedItem] {
        var seen = Set<[String]>()
        return items.filter { item in
            let keys = item.copies.map { [$0.serverID, $0.item.id] } + [[item.id]]
            defer { seen.formUnion(keys) }
            return seen.isDisjoint(with: keys)
        }
    }
}

extension JellyfinClient {
    /// Movies, shows and episodes whose name matches.
    public func search(term: String) async throws -> [BaseItem] {
        try await items(ItemQuery(types: ItemKind.titlesAndEpisodes, sortBy: .title, ascending: true, limit: 40, searchTerm: term)).items
    }

    /// Collections, then video playlists, then home and music videos whose name matches. Each kind alone, as Library
    /// asks for them: asked for both at once, a server also lists the collections whose films this person may not see.
    /// Videos apart from `search`, whose forty a music video library could fill before a film. `clips`: false where the
    /// server has no library for them.
    public func lists(term: String, clips: Bool = true) async throws -> [BaseItem] {
        var query = ItemQuery(types: [.boxSet], sortBy: .title, ascending: true, limit: 12, searchTerm: term)
        let clip = ItemQuery(types: [.video, .musicVideo], sortBy: .title, ascending: true, limit: 12, searchTerm: term)
        async let videos = clips ? items(clip).items : []
        // An empty one has no tick, and an empty playlist no Play.
        query.includeCounts = true
        async let collections = items(query).items
        async let playlists = playlists(includeCounts: true, term: term)
        return try await collections + playlists + videos
    }

    public func people(term: String) async throws -> [BaseItem] {
        let page: ItemPage = try await send(
            "GET", "/Persons",
            query: [
                URLQueryItem(name: "userId", value: userID), URLQueryItem(name: "searchTerm", value: term),
                URLQueryItem(name: "limit", value: "12"), URLQueryItem(name: "enableImageTypes", value: "Primary"),
            ])
        return page.items
    }
}
