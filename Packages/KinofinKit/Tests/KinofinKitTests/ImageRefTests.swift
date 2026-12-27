import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit

@Test func imageURL() {
    let ref = ImageRef(serverID: "s1", itemID: "i1", kind: .backdrop, tag: "t", maxWidth: 1600)
    #expect(
        ref.url(baseURL: URL(string: "https://jellyfin.example.com")!).absoluteString
            == "https://jellyfin.example.com/Items/i1/Images/Backdrop?tag=t&maxWidth=1600&quality=90")
}

@Test func movieImages() throws {
    let movie = try JellyfinJSON.decoder.decode(BaseItem.self, from: Fixture.data("item-movie.json"))
    #expect(movie.image(.primary, maxWidth: 300) == ImageRef(serverID: "s1", itemID: "m1", kind: .primary, tag: "pt", maxWidth: 300))
    #expect(movie.image(.logo, maxWidth: 600)?.tag == "lt")
    #expect(movie.image(.backdrop, maxWidth: 1600)?.tag == "bt")
    #expect(movie.image(.thumb, maxWidth: 600) == nil)
}

@Test func episodeFallsBackToSeriesBackdrop() throws {
    struct Page: Decodable { let Items: [BaseItem] }
    let episode = try JellyfinJSON.decoder.decode(Page.self, from: Fixture.data("nextup.json")).Items[0]
    #expect(
        episode.image(.backdrop, maxWidth: 1600)
            == ImageRef(serverID: "s1", itemID: "series1", kind: .backdrop, tag: "sbt", maxWidth: 1600))
    #expect(episode.image(.logo, maxWidth: 600) == ImageRef(serverID: "s1", itemID: "series1", kind: .logo, tag: "slt", maxWidth: 600))
    #expect(episode.image(.primary, maxWidth: 400)?.tag == "ep2")
    #expect(episode.seriesPoster(maxWidth: 300) == ImageRef(serverID: "s1", itemID: "series1", kind: .primary, tag: "spt", maxWidth: 300))
}

/// An item ID from a server is one path segment: it can't climb the path or add a query.
@Test func itemIDIsOneSegment() {
    let ref = ImageRef(serverID: "s1", itemID: "../../System/Info?x=1", kind: .primary, tag: "t", maxWidth: 300)
    let url = ref.url(baseURL: URL(string: "https://jellyfin.example.com")!)
    let segments = url.path(percentEncoded: true).split(separator: "/", omittingEmptySubsequences: false)
    #expect(segments.count == 5 && segments[1] == "Items" && segments[3] == "Images" && !segments[2].contains("."))
    #expect(url.query()?.contains("x=1") != true)
}

/// A copy belongs to the server it was fetched from, whatever ServerId its JSON names.
@Test func copyTakesItsServer() {
    let item = BaseItem(id: "m1", name: "The Long Voyage", serverID: "s9", type: "Movie")
    #expect(ItemCopy(serverID: "s1", item: item).item.serverID == "s1")
}
