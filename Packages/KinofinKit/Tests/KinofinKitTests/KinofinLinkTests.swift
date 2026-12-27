import Foundation
import KinofinKit
import Testing

/// kinofin://item/<server>/<item> opens a title, kinofin://play/<server>/<item> plays it; IDs survive the trip.
@Test func linksRoundTrip() throws {
    let open = KinofinLink(action: .open, serverID: "s1", itemID: "m1")
    #expect(open.url.absoluteString == "kinofin://item/s1/m1")
    #expect(KinofinLink(url: open.url) == open)
    let odd = KinofinLink(action: .play, serverID: "a b", itemID: "x/y")
    #expect(odd.url.absoluteString == "kinofin://play/a%20b/x%2Fy")
    #expect(KinofinLink(url: odd.url) == odd)
    // From a web page a play link only opens the page; the person's own shortcut plays.
    #expect(odd.allowed(trusted: true) == odd)
    #expect(odd.allowed(trusted: false) == KinofinLink(action: .open, serverID: "a b", itemID: "x/y"))
    for bad in ["kinofin://item/s1", "kinofin://watch/s1/m1", "https://item/s1/m1", "kinofin://item/s1/m1/extra", "kinofin://item//m1"] {
        #expect(KinofinLink(url: try #require(URL(string: bad))) == nil, "\(bad)")
    }
}

/// The lists in memory answer for a link, with the title's copies on every server. An ID is its server's own: another
/// server's title of the same ID is a different one.
@Test func aLinkFindsItsTitleInTheListsHeld() {
    func film(_ id: String, on server: String) -> ItemCopy {
        ItemCopy(serverID: server, item: BaseItem(id: id, name: "Film", serverID: server, type: "Movie"))
    }
    let other = MergedItem(id: "other", copies: [film("m1", on: "s2")])
    let both = MergedItem(id: "both", copies: [film("m7", on: "s2"), film("m1", on: "s1")])
    let link = KinofinLink(action: .open, serverID: "s1", itemID: "m1")
    #expect(link.title(in: [[other], [other, both]]) == both)
    #expect(link.title(in: [[other], []]) == nil)
}
