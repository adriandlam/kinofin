import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit

private func query(_ request: URLRequest) -> [String: String] {
    Dictionary(
        (URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []).map {
            ($0.name, $0.value ?? "")
        },
        uniquingKeysWith: { first, _ in first })
}
private func client(_ transport: FakeTransport) -> JellyfinClient {
    JellyfinClient(
        baseURL: URL(string: "https://bristol.example.com")!,
        identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"),
        token: "T", userID: "u1", transport: transport)
}
private let empty = Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8)

/// A server set to group films into collections listed "The Fleet Collection" in Movies, and its films nowhere.
@Test func everyListAsksForTheFilmsAndNotTheCollectionsTheyAreIn() async throws {
    let transport = FakeTransport { _ in (200, empty) }
    _ = try await client(transport).items(ItemQuery(types: [.movie]))
    #expect(query(transport.requests[0])["collapseBoxSetItems"] == "false")
}

/// Home and music videos are looked for apart from films and shows, and not at all where the server has no library of
/// them.
@Test func aSearchForVideosIsARequestOfItsOwn() async throws {
    let transport = FakeTransport { request in
        query(request)["includeItemTypes"] == "Video,MusicVideo"
            ? (
                200,
                Data(
                    #"{"Items":[{"Id":"v1","Name":"Friday Ferry","ServerId":"x","Type":"Video"}],"TotalRecordCount":1}"#
                        .utf8)
            ) : (200, empty)
    }
    let bristol = client(transport)
    #expect(try await bristol.lists(term: "fri").map(\.id) == ["v1"])
    #expect(
        Set(transport.requests.map { query($0)["includeItemTypes"] }) == ["BoxSet", "Playlist", "Video,MusicVideo"])
    #expect(
        transport.requests.first { query($0)["includeItemTypes"] == "Video,MusicVideo" }.map(query)?["limit"] == "12")
    #expect(try await bristol.lists(term: "fri", clips: false).isEmpty && transport.requests.count == 5)
}

@Test func videosAreAGroupOfTheirOwnAfterEpisodes() {
    func copy(_ id: String, _ type: ItemKind) -> ItemCopy {
        ItemCopy(serverID: "s1", item: BaseItem(id: id, name: id, serverID: "s1", type: type))
    }
    let results = SearchGrouping.group(
        [
            [
                copy("box", .boxSet), copy("song", .musicVideo), copy("clip", .video), copy("e", .episode),
                copy("m", .movie),
            ]
        ], people: [])
    #expect(results.groups == [.top, .episodes, .videos, .collections])
    #expect(results.videos.map(\.title) == ["song", "clip"] && results.top.map(\.title) == ["m"])
}

/// A film's backdrop is a picture of its own; a video has only a frame of itself, and showed its folder's or nothing.
@Test func aVideosOwnFrameIsItsBackdrop() {
    var item = BaseItem(id: "v1", name: "Beach Day", serverID: "s1", type: .video)
    (item.parentBackdropItemID, item.parentBackdropImageTags) = ("folder", ["f"])
    #expect(item.image(.backdrop, maxWidth: 800)?.itemID == "folder")
    item.imageTags = ["Primary": "frame"]
    #expect(
        item.image(.backdrop, maxWidth: 800)
            == ImageRef(serverID: "s1", itemID: "v1", kind: .primary, tag: "frame", maxWidth: 800))
    item.backdropImageTags = ["own"]
    #expect(item.image(.backdrop, maxWidth: 800)?.tag == "own")
    var film = BaseItem(id: "m1", name: "Low Tide", serverID: "s1", type: .movie)
    film.imageTags = ["Primary": "poster"]
    #expect(film.image(.backdrop, maxWidth: 800) == nil)
}

/// Home's file from before libraries were kept in it still opens Home.
@Test func aHomeSavedBeforeItKeptLibrariesStillLoads() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "home.json")
    let cache = HomeCache(file: file)
    var snapshot = HomeSnapshot(
        hero: [], continueWatching: [], nextUp: [], recentMovies: [], recentShows: [],
        savedAt: Date(timeIntervalSince1970: 0))
    snapshot.libraries = [
        ItemCopy(serverID: "s1", item: BaseItem(id: "kids", name: "Kids", serverID: "s1", type: .collectionFolder))
    ]
    cache.save(snapshot)
    #expect(cache.load() == snapshot)
    var saved = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    #expect(saved.removeValue(forKey: "libraries") != nil)
    try JSONSerialization.data(withJSONObject: saved).write(to: file)
    let old = try #require(cache.load())
    #expect(old.libraries == nil && old.savedAt == snapshot.savedAt)
}
