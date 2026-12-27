import Foundation
import Testing

@testable import KinofinKit

private func item(_ id: String, _ name: String, _ type: String, server: String, tmdb: String? = nil) -> ItemCopy {
    var m = BaseItem(id: id, name: name, serverID: server, type: ItemKind(rawValue: type))
    m.providerIDs = tmdb.map { ["Tmdb": $0] }
    return ItemCopy(serverID: server, item: m)
}

/// Each server's hits, merged: one tile per title, movies and shows together as Top Results in the servers' order.
@Test func groupsByType() {
    let a = [item("a1", "Daredevil", "Series", server: "s1", tmdb: "61889"), item("a2", "Daredevil", "Episode", server: "s1"), item("a3", "Dare Me", "Movie", server: "s1", tmdb: "7")]
    let b = [item("b1", "Daredevil", "Series", server: "s2", tmdb: "61889")]
    let people = [[item("p1", "Dare Wright", "Person", server: "s1")], [item("p9", "Dare Wright", "Person", server: "s2")]]
    let results = SearchGrouping.group([a, b], people: people)
    #expect(results.top.map(\.title) == ["Daredevil", "Dare Me"])
    #expect(results.top[0].copies.count == 2)
    #expect(results.episodes.map { $0.copies[0].item.id } == ["a2"])
    #expect(results.people.count == 1 && results.people[0].copies.count == 2)
}

/// A collection on two servers is one tile, as in Library's Collections; a playlist is its own server's, so two of one
/// name are two.
@Test func collectionsAndPlaylistsHaveGroupsOfTheirOwn() {
    func playlist(_ id: String, server: String) -> ItemCopy {
        var list = BaseItem(id: id, name: "Harbour Nights", serverID: server, type: .playlist)
        list.productionYear = 2024
        return ItemCopy(serverID: server, item: list)
    }
    let results = SearchGrouping.group([
        [item("b1", "Harbour Collection", "BoxSet", server: "s1"), playlist("p1", server: "s1")],
        [item("b9", "Harbour Collection", "BoxSet", server: "s2"), playlist("p9", server: "s2")],
    ], people: [])
    #expect(results.groups == [.collections, .playlists])
    #expect(results.collections.map { $0.copies.map(\.item.id) } == [["b1", "b9"]])
    #expect(results.playlists.map { $0.copies.map(\.item.id) } == [["p1"], ["p9"]])
    #expect(Set(results.playlists.map(\.id)).count == 2)
}

@Test func emptyGroupsHidden() {
    let results = SearchGrouping.group([[item("a3", "Dare Me", "Movie", server: "s1", tmdb: "7")]], people: [])
    #expect(results.groups == [.top])
    #expect(SearchGrouping.group([], people: []).isEmpty)
}

private func title(_ id: String, _ name: String) -> MergedItem {
    MergedItem(id: id, copies: [ItemCopy(serverID: "s1", item: BaseItem(id: id, name: name, serverID: "s1", type: "Movie"))])
}

/// A search is forgiven its punctuation, spacing and accents: Jellyfin matches the letters as typed, so "tide water"
/// missed "Tide-Water" and "northofnowhere" missed "North of Nowhere". What the library already holds is searched
/// here by its letters alone, with no server asked, and the best match comes first.
@Test func searchForgivesPunctuationAndSpacing() {
    #expect(SearchMatch.squash("North of Nowhere: Part II") == "northofnowherepartii")
    #expect(SearchMatch.squash("Café Société") == "cafesociete")
    let held = [
        title("1", "North of Nowhere"), title("2", "Tide-Water"), title("3", "The Tide"), title("4", "Café Société"), title("5", "Low Tide"),
        title("6", "Tide"),
    ]
    func local(_ term: String) -> [String] { SearchMatch.local(term: term, in: held).map(\.title) }
    #expect(local("tide water") == ["Tide-Water"])
    #expect(local("northof") == ["North of Nowhere"])
    #expect(local("cafe societe") == ["Café Société"])
    // Best first: the name itself, one that starts with the text, one with a word that does, one that only holds it.
    // Equals go by name, so the order is the same whoever found them.
    #expect(local("tide") == ["Tide", "Tide-Water", "Low Tide", "The Tide"])
    #expect(SearchMatch.score("Riptide", term: "tide") == 1 && SearchMatch.score("Low Tide", term: "tide") == 2)
    // One or two letters are looked for at the start of a word only: anywhere, half the library answers.
    #expect(local("ti") == ["Tide", "Tide-Water", "Low Tide", "The Tide"])
    #expect(local("de") == [])
    // What the servers found and what was held make one list, a tile per title.
    let found = [held[4], title("9", "Tidelands")]
    #expect(
        SearchMatch.merged(found: found, held: held, term: "tide").map(\.title) == ["Tide", "Tide-Water", "Tidelands", "Low Tide", "The Tide"])
}

/// A title is "tmdb:121" in a list with both its copies and goes by its IMDb ID in one without the copy that has a TMDB
/// ID: it is one tile, and stays where it is when the slower server answers.
@Test func aTitleUnderAnotherIDInAnotherListIsStillOneTile() {
    let mine = item("a1", "Low Tide", "Movie", server: "s1"), theirs = item("b1", "Low Tide", "Movie", server: "s2", tmdb: "121")
    let whole = MergedItem(id: "tmdb:121", copies: [mine, theirs]), part = MergedItem(id: "imdb:tt1", copies: [mine])
    #expect(SearchMatch.local(term: "low", in: [whole, part]).count == 1)
    let shown = SearchMatch.merged(found: [part], held: [whole], term: "low")
    #expect(shown == [part])
    #expect(SearchMatch.merged(found: [title("9", "Low"), whole], held: [], shown: shown, term: "low").map(\.title) == ["Low Tide", "Low"])
}

/// A film each server holds, listed from one server and then the other: the lists share its ID but no copy, and it stood
/// there twice, also once the server that was away had answered with both.
@Test func aTitleWithOneCopyInEachListIsStillOneTile() {
    let mine = item("a1", "Low Tide", "Movie", server: "s1", tmdb: "121"), theirs = item("b1", "Low Tide", "Movie", server: "s2", tmdb: "121")
    let found = MergedItem(id: "tmdb:121", copies: [mine]), held = MergedItem(id: "tmdb:121", copies: [theirs])
    #expect(SearchMatch.merged(found: [found], held: [held], term: "low") == [found])
    let whole = MergedItem(id: "tmdb:121", copies: [mine, theirs])
    #expect(SearchMatch.merged(found: [whole], held: [held], shown: [found, held], term: "low") == [whole])
}

/// Search folded every name held, twice, and put every match in order, at each letter typed. It now looks once over plain
/// names and orders only the best forty: here it is held against the long way, on libraries and texts made by chance.
@Test func theQuickSearchFindsWhatTheLongOneDid() {
    func score(_ name: String, _ text: String) -> Int {
        let term = SearchMatch.squash(text)
        let words = SearchMatch.words(name)
        let whole = words.joined()
        guard !term.isEmpty, whole.contains(term) else { return 0 }
        if whole == term { return 4 }
        if whole.hasPrefix(term) { return 3 }
        return words.indices.contains { words[$0...].joined().hasPrefix(term) } ? 2 : 1
    }
    func ranked(_ items: [MergedItem], _ term: String) -> [MergedItem] {
        items.map { ($0, score($0.title, term)) }
            .sorted { a, b in
                if a.1 != b.1 { return a.1 > b.1 }
                let names = a.0.title.localizedStandardCompare(b.0.title)
                if names != .orderedSame { return names == .orderedAscending }
                return (a.0.year ?? 0, a.0.id) > (b.0.year ?? 0, b.0.id)
            }
            .map(\.0)
    }
    func once(_ items: [MergedItem]) -> [MergedItem] {
        var seen = Set<[String]>()
        return items.filter { item in
            let keys = item.copies.map { [$0.serverID, $0.item.id] } + [[item.id]]
            defer { seen.formUnion(keys) }
            return seen.isDisjoint(with: keys)
        }
    }
    func merged(_ found: [MergedItem], _ held: [MergedItem], _ term: String) -> [MergedItem] {
        let least = SearchMatch.squash(term).count < 3 ? 2 : 1
        let local = once(ranked(held.filter { score($0.title, term) >= least }, term))
        return Array(ranked(once(found + local), term).prefix(40))
    }
    let words = [
        "The", "the", "Tide", "tide-water", "Low", "Lo", "Harbour", "II", "2", "2049", "Café", "Société", "Cafe\u{301}",
        "ﬁre", "Straße",
        "İstanbul", "東京", "物語", "Война", "мир", "’s", "'s", "&", ":", "-", "  ", "\r\n", "🎬", "N°5", "É", "e", "l",
        "WALL·E", "½",
    ]
    var dice = SystemRandomNumberGenerator()
    for _ in 0..<60 {
        let names = (0..<40).map { _ in
            (0..<Int.random(in: 0...5, using: &dice)).map { _ in words.randomElement(using: &dice)! }.joined(
                separator: Bool.random() ? " " : "")
        }
        /// Two servers, titles in two lists under two IDs, the same name in two years.
        func some(_ count: Int) -> [MergedItem] {
            (0..<count).map { _ in
                let copies = (1...Int.random(in: 1...2, using: &dice)).map { server in
                    var item = BaseItem(
                        id: "\(Int.random(in: 0..<200, using: &dice))", name: names.randomElement(using: &dice)!,
                        serverID: "s\(server)", type: .movie)
                    item.productionYear = [nil, 1999, 2024].randomElement(using: &dice)!
                    return ItemCopy(serverID: "s\(server)", item: item)
                }
                return MergedItem(
                    id: "\(Bool.random() ? "tmdb" : "imdb"):\(Int.random(in: 0..<200, using: &dice))", copies: copies)
            }
        }
        let held = some([0, 10, 150, 400].randomElement(using: &dice)!)
        for _ in 0..<12 {
            let word = Array(Bool.random() ? names.randomElement(using: &dice)! : words.randomElement(using: &dice)!)
            let term = String(word.dropFirst(Bool.random() ? 0 : 1).prefix(Int.random(in: 0...6, using: &dice)))
            for name in names {
                #expect(SearchMatch.score(name, term: term) == score(name, term), "\(name) for \(term)")
            }
            let found = some(Int.random(in: 0...3, using: &dice))
            #expect(
                SearchMatch.merged(found: found, held: held, term: term) == merged(found, held, term), "for \(term)")
        }
    }
}
