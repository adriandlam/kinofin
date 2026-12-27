import Foundation
@testable import KinofinKit
import KinofinModels
import KinofinTestSupport
import Synchronization
import Testing

private func movie(_ id: String, _ year: Int, genres: [String] = [], server: String = "s1") -> MergedItem {
    var m = BaseItem(id: id, name: "Title \(id)", serverID: server, type: "Movie")
    m.productionYear = year
    m.genres = genres
    m.providerIDs = ["Tmdb": id]
    return MergedItem(id: "tmdb:\(id)", copies: [ItemCopy(serverID: server, item: m)])
}

/// Every server's genres, once each whatever its case, in name order.
@Test func genresMergedAcrossServers() {
    #expect(GenreRules.merge([["Adventure", "Crime"], ["crime", "Animation", "Adventure"]]) == ["Adventure", "Animation", "Crime"])
}

/// Decades newest first, only those with five titles or more.
@Test func decadesNewestFirst() {
    let movies = (0..<6).map { movie("a\($0)", 2001 + $0) } + (0..<5).map { movie("b\($0)", 2012 + $0) }
        + (0..<4).map { movie("c\($0)", 1995 + $0) } + (0..<5).map { movie("d\($0)", 2020 + $0) }
    let decades = ExploreRules.decades(movies)
    #expect(decades.map(\.label) == ["2020s", "2010s", "2000s"])
    #expect(decades.map(\.start) == [2020, 2010, 2000])
    #expect(decades[2].items.count == 6)
}

/// A genre tile shows the newest title of that genre with a backdrop.
@Test func genreArt() {
    var withArt = movie("x", 2020, genres: ["Crime"])
    var item = withArt.copies[0].item
    item.backdropImageTags = ["t"]
    withArt = MergedItem(id: withArt.id, copies: [ItemCopy(serverID: "s1", item: item)])
    let tiles = ExploreRules.tiles(["Crime", "Music"], titles: [movie("y", 2021, genres: ["Crime"]), withArt])
    #expect(tiles.map(\.name) == ["Crime", "Music"])
    #expect(tiles[0].art?.id == withArt.id && tiles[1].art == nil)
}

@Test func genreAndYearsQuery() async throws {
    let transport = FakeTransport { _ in (200, Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8)) }
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: transport)
    _ = try await client.items(ItemQuery(types: ["Movie"], genres: ["Science Fiction"], years: [2000, 2001]))
    let q = transport.requests[0].url?.query(percentEncoded: false) ?? ""
    #expect(q.contains("genres=Science Fiction") && q.contains("years=2000,2001"))
    #expect(GridKind.genre("Crime").title == "Crime" && GridKind.decade(2000).title == "From the 2000s")
}
