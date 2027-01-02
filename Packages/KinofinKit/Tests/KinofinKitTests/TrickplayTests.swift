import CoreGraphics
import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

private let item = """
    {"Id":"m1","ServerId":"s","Name":"Night Ferry","Type":"Movie","Trickplay":{"m1":{
      "320":{"Width":320,"Height":180,"TileWidth":10,"TileHeight":10,"ThumbnailCount":642,"Interval":10000,"Bandwidth":1},
      "480":{"Width":480,"Height":270,"TileWidth":10,"TileHeight":10,"ThumbnailCount":642,"Interval":10000,"Bandwidth":1}}}}
    """

/// The timeline's scene thumbnails: the server's trickplay, the smallest width at least 320 for this copy.
@Test func trickplayPicksAWidthAndFindsTheFrame() async throws {
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1",
        transport: FakeTransport { request in
            let query = request.url?.query ?? ""
            return request.url?.path == "/Items/m1" && query.contains("fields=Trickplay") ? (200, Data(item.utf8)) : (404, Data())
        })
    let trickplay = try #require(try await client.trickplay(itemID: "m1", sourceID: "m1"))
    #expect(trickplay.width == 320 && trickplay.interval == 10000)
    // 20m34s is thumbnail 123: sheet 1, the 24th on it, row 2, column 3.
    let frame = try #require(trickplay.frame(at: 1234))
    #expect(frame.sheet == 1 && frame.rect == CGRect(x: 960, y: 360, width: 320, height: 180))
    // Past the last thumbnail, the last one.
    #expect(trickplay.frame(at: 999_999)?.sheet == 6)
    #expect(try await client.trickplay(itemID: "m1", sourceID: "other") == nil)
}

/// A title asked for by itself brings its thumbnails along. A list of them that can't be read doesn't cost the title,
/// and on disk they aren't kept with it.
@Test func aWholeTitleBringsItsThumbnails() async throws {
    let odd = item.replacing(#""Width":320"#, with: #""Width":"wide""#)
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!,
        identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T", userID: "u1",
        transport: FakeTransport { (200, Data(($0.url?.path == "/Items/m1" ? item : odd).utf8)) })
    let whole = try await client.item(id: "m1")
    #expect(whole.name == "Night Ferry" && whole.previews?.copy("m1")?.width == 320)
    #expect(whole.previews?.copy("other") == nil)
    let unread = try await client.item(id: "m2")
    #expect(unread.name == "Night Ferry" && unread.previews == nil)
    let saved = try JSONDecoder().decode(BaseItem.self, from: JSONEncoder().encode(whole))
    #expect(saved.name == "Night Ferry" && saved.previews == nil)
}
