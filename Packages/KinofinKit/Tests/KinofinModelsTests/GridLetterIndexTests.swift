import KinofinKit
import KinofinModels
import Testing

@Test func alphabetJumpUsesFirstTitleInDisplayedOrderAndTheNamesSortRules() {
    let items = ["8 Bells", "An Atlas", "The Atlantic", "A Beach", "Beneath the Tide", "Élan"].enumerated().map { index, name in
        let id = String(index)
        return MergedItem(id: id, copies: [ItemCopy(serverID: "s", item: BaseItem(id: id, name: name, serverID: "s", type: "Movie"))])
    }
    let posters = (items + Array(repeating: items[5], count: 55)).map { LibraryPoster($0, servers: [], down: []) }
    let entries = GridLetterIndex.entries(kind: .movies, sort: .title, posters: posters)
    #expect(entries.map(\.letter) == ["#", "A", "B", "E"])
    #expect(entries.map(\.firstID) == ["0", "1", "3", "5"])
    #expect(GridLetterIndex.entries(kind: .movies, sort: .title, posters: Array(posters.prefix(60))).isEmpty)
    #expect(GridLetterIndex.entries(kind: .movies, sort: .year, posters: posters).isEmpty)
    #expect(GridLetterIndex.entries(kind: .favorites, sort: .title, posters: posters).isEmpty)
    #expect(GridLetterIndex.entries(kind: .collections, sort: .title, posters: posters.reversed()).map(\.firstID) == ["5", "4", "2", "0"])
}

/// The letters are the server's sort names', so the strip matches the order the grid is in, and a title in another
/// script goes under "#": one entry for each first character couldn't be read or picked.
@Test func theStripFollowsTheServersSortNamesAndKeepsToAToZ() {
    func posters(_ titles: [(name: String, sort: String?)]) -> [LibraryPoster] {
        (titles + Array(repeating: titles[titles.count - 1], count: 60)).enumerated().map { index, title in
            var item = BaseItem(id: String(index), name: title.name, serverID: "s", type: "Movie")
            item.sortName = title.sort
            return LibraryPoster(MergedItem(id: String(index), copies: [ItemCopy(serverID: "s", item: item)]), servers: [], down: [])
        }
    }
    let entries = GridLetterIndex.entries(kind: .movies, sort: .title, posters: posters([
        ("Alien", "alien"), ("Tidewater", "bay trilogy 1"), ("東京物語", nil), ("生きる", nil), ("羅生門", nil),
    ]))
    #expect(entries.map(\.letter) == ["A", "B", "#"] && entries.map(\.firstID) == ["0", "1", "2"])
    #expect(GridLetterIndex.entries(kind: .movies, sort: .title, posters: posters([("東京物語", nil), ("生きる", nil)])).isEmpty)
}
