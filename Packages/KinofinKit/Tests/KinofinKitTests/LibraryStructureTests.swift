import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit

private func client(_ answer: @escaping @Sendable (URLRequest) -> (Int, Data)) -> (JellyfinClient, FakeTransport) {
    let transport = FakeTransport { answer($0) }
    let c = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!,
        identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), token: "T", userID: "u1", transport: transport)
    return (c, transport)
}

private func query(_ request: URLRequest) -> [String: String] {
    let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
    return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
}

private let playlistsJSON = Data(
    """
    {"Items":[
      {"Id":"p1","Name":"Rainy Sundays","ServerId":"s1","Type":"Playlist","MediaType":"Video"},
      {"Id":"p2","Name":"Road Trip Songs","ServerId":"s1","Type":"Playlist","MediaType":"Audio"}
    ],"TotalRecordCount":2}
    """.utf8)

/// The user's playlists by name; music ones are left out (music is not planned).
@Test func playlistsRequest() async throws {
    let (c, t) = client { _ in (200, playlistsJSON) }
    let lists = try await c.playlists()
    #expect(lists.map(\.name) == ["Rainy Sundays"])
    let q = query(t.requests[0])
    #expect(t.requests[0].url?.path == "/Items" && q["includeItemTypes"] == "Playlist" && q["recursive"] == "true")
    #expect(q["sortBy"] == "SortName" && q["sortOrder"] == "Ascending" && q["userId"] == "u1")
}

/// A playlist's items in its own order, each with the entry ID that removing it takes.
@Test func playlistItemsRequest() async throws {
    let body = Data(
        #"{"Items":[{"Id":"m1","Name":"The Long Voyage","ServerId":"s1","Type":"Movie","PlaylistItemId":"e1"}],"TotalRecordCount":1}"#.utf8)
    let (c, t) = client { _ in (200, body) }
    let items = try await c.playlistItems(playlistID: "p1")
    #expect(items.map(\.playlistItemID) == ["e1"])
    #expect(t.requests[0].url?.path == "/Playlists/p1/Items" && query(t.requests[0])["userId"] == "u1")
}

@Test func createPlaylistRequest() async throws {
    let (c, t) = client { _ in (200, Data(#"{"Id":"p9"}"#.utf8)) }
    let id = try await c.createPlaylist(name: "Rainy Sundays", itemIDs: ["m1"])
    #expect(id == "p9")
    let request = t.requests[0]
    #expect(request.httpMethod == "POST" && request.url?.path == "/Playlists")
    let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
    #expect(body["Name"] as? String == "Rainy Sundays" && body["Ids"] as? [String] == ["m1"])
    #expect(body["UserId"] as? String == "u1" && body["MediaType"] as? String == "Video")
    // Left out, the server shows it to everybody there.
    #expect(body["IsPublic"] as? Bool == false)
}

@Test func addAndRemovePlaylistItems() async throws {
    let (c, t) = client { _ in (204, Data()) }
    try await c.addToPlaylist(playlistID: "p1", itemIDs: ["m1", "m2"])
    try await c.removeFromPlaylist(playlistID: "p1", entryIDs: ["e1"])
    #expect(t.requests[0].httpMethod == "POST" && t.requests[0].url?.path == "/Playlists/p1/Items")
    #expect(query(t.requests[0])["ids"] == "m1,m2" && query(t.requests[0])["userId"] == "u1")
    #expect(t.requests[1].httpMethod == "DELETE" && t.requests[1].url?.path == "/Playlists/p1/Items")
    #expect(query(t.requests[1])["entryIds"] == "e1")
}

/// A folder's own children, whatever their kind: not every title beneath it.
@Test func folderChildrenQuery() async throws {
    let (c, t) = client { _ in (200, Fixture.data("items-movies.json")) }
    _ = try await c.items(ItemQuery(parentID: "v1", types: [], sortBy: .title, ascending: true, recursive: false))
    let q = query(t.requests[0])
    #expect(q["parentId"] == "v1" && q["recursive"] == "false" && q["includeItemTypes"] == nil)
}

/// A user's picture is not an item's: Jellyfin serves it at /UserImage.
@Test func userImageURL() {
    let ref = ImageRef(serverID: "s1", itemID: "u1", kind: .user, tag: "p1", maxWidth: 64)
    let url = ref.url(baseURL: URL(string: "https://jellyfin.example.com/jf")!)
    let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    #expect(url.path == "/jf/UserImage")
    #expect(q.contains(URLQueryItem(name: "userId", value: "u1")) && q.contains(URLQueryItem(name: "tag", value: "p1")))
    let account = Account(
        serverID: "s1", serverName: "home", baseURL: URL(string: "https://a.example.com")!, userID: "u1", userName: "alex",
        primaryImageTag: "p1")
    #expect(account.face(maxWidth: 64) == ref)
}

/// Folders have no IDs or year: the same name on two servers is one folder, as a hand-made collection is.
@Test func foldersMergeByName() {
    let a = ItemCopy(serverID: "s1", item: BaseItem(id: "f1", name: "Kids", serverID: "s1", type: "Folder"))
    let b = ItemCopy(serverID: "s2", item: BaseItem(id: "f7", name: "kids", serverID: "s2", type: "Folder"))
    #expect(LibraryMerger.merge([[a], [b]]).map(\.copies.count) == [2])
}
