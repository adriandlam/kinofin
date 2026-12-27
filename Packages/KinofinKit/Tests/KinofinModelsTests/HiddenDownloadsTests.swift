import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

/// Downloaded Only, with a library of Bristol's hidden: what is downloaded from it alone isn't there. It was counted, and
/// drawn faded, for the copy on Edinburgh, which can't play with no server in reach.
@MainActor @Test func downloadedOnlyLeavesOutWhatOnlyAHiddenLibraryHas() throws {
    func item(_ name: String, _ server: String, _ type: ItemKind = .movie) -> BaseItem {
        var item = BaseItem(id: "\(server)-\(name)", name: name, serverID: server, type: type)
        (item.providerIDs, item.productionYear) = (["Tmdb": name], 2024)
        return item
    }
    func merged(_ items: BaseItem...) -> MergedItem { MergedItem(id: items[0].name, copies: items.map { ItemCopy(serverID: $0.serverID, item: $0) }) }
    func episode(_ server: String) -> MergedItem {
        var episode = item("Low Water", server, .episode)
        (episode.seriesID, episode.seriesName) = ("\(server)-Harbour Lights", "Harbour Lights")
        return merged(episode)
    }
    let hidden = LibraryID(server: "bristol", item: "private")
    let visibility = LibraryVisibility(hidden: [hidden], members: [hidden: ["bristol-Glass Coast", "bristol-Harbour Lights"]])
    let films = [merged(item("Glass Coast", "bristol"), item("Glass Coast", "edinburgh")), merged(item("Paper Fleet", "bristol"))]
    let shows = [merged(item("Harbour Lights", "bristol", .series), item("Harbour Lights", "edinburgh", .series))]
    func shown(_ kind: GridKind, _ list: [MergedItem], _ downloads: [MergedItem]) throws -> [[String]] {
        let grid = LibraryGridModel(kind: kind, defaults: try #require(testDefaults(suiteName: "hidden-downloads-\(UUID())")))
        grid.seed(list)
        return grid.projectedItems({ $0 }, downloaded: downloads, visibility: visibility).map { $0.copies.map(\.item.id) }
    }
    let bristols = [merged(item("Glass Coast", "bristol")), merged(item("Paper Fleet", "bristol")), episode("bristol")]
    #expect(try shown(.movies, films, bristols) == [["bristol-Paper Fleet"]])
    #expect(try shown(.shows, shows, bristols).isEmpty)
    // Never opened, so with no list of its own.
    #expect(try shown(.movies, [], bristols) == [["bristol-Paper Fleet"]] && shown(.shows, [], bristols).isEmpty)
    // Downloaded from Edinburgh, which isn't hidden: that copy.
    #expect(try shown(.movies, films, [merged(item("Glass Coast", "edinburgh"))]) == [["edinburgh-Glass Coast"]])
    #expect(try shown(.shows, shows, [episode("edinburgh")]) == [["edinburgh-Harbour Lights"]])
}
