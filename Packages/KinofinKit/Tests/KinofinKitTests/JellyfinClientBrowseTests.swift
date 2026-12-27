import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit

private func client(_ fixture: String) -> (JellyfinClient, FakeTransport) {
    let transport = FakeTransport { _ in (200, Fixture.data(fixture)) }
    let c = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!,
        identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), token: "T", userID: "u1", transport: transport)
    return (c, transport)
}

private let fields = "ProviderIds,Overview,Genres,DateCreated,DateLastMediaAdded,PrimaryImageAspectRatio,RemoteTrailers"

private func query(_ request: URLRequest) -> [String: String] {
    let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
    return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
}

@Test func viewsRequest() async throws {
    let (c, t) = client("views.json")
    let views = try await c.views()
    #expect(views.map(\.collectionType) == ["movies", "tvshows"])
    #expect(t.requests[0].url?.path == "/UserViews" && query(t.requests[0])["userId"] == "u1")
}

@Test func resumeRequest() async throws {
    let (c, t) = client("resume.json")
    _ = try await c.resume(limit: 12)
    let q = query(t.requests[0])
    #expect(t.requests[0].url?.path == "/UserItems/Resume")
    #expect(q["userId"] == "u1" && q["mediaTypes"] == "Video" && q["limit"] == "12")
    #expect(q["enableUserData"] == "true")
    #expect(q["fields"] == fields)
    #expect(q["enableImageTypes"] == "Primary,Backdrop,Logo,Thumb")
}

@Test func nextUpRequest() async throws {
    let (c, t) = client("nextup.json")
    let items = try await c.nextUp(limit: 12)
    #expect(t.requests[0].url?.path == "/Shows/NextUp" && query(t.requests[0])["userId"] == "u1")
    #expect(items.first?.seriesName == "Harbour Lights" && items.first?.indexNumber == 2)
}

@Test func latestRequest() async throws {
    let (c, t) = client("latest-movies.json")
    let items = try await c.latest(parentID: "v1", limit: 20)
    let q = query(t.requests[0])
    #expect(t.requests[0].url?.path == "/Items/Latest" && q["parentId"] == "v1" && q["limit"] == "20")
    #expect(items.count == 1 && items[0].dateCreated != nil)
    // Both ways: asked for neither, the server leaves the watched ones out by itself.
    #expect(Set(t.requests.map { query($0)["isPlayed"] }) == ["true", "false"])
}

/// The unwatched ones asked for end at a day; a watched one from long before it isn't the next newest.
@Test func latestLeavesOutTheWatchedFromBeforeWhereAFullListEnds() async throws {
    @Sendable func film(_ id: String, _ day: String) -> String {
        #"{"Id":"\#(id)","Name":"\#(id)","ServerId":"s1","Type":"Movie","DateCreated":"2026-\#(day)T00:00:00Z"}"#
    }
    let c = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"),
        token: "T", userID: "u1",
        transport: FakeTransport { request in
            let films = query(request)["isPlayed"] == "true" ? [film("seen", "11-20"), film("old", "01-05")] : [film("new", "12-01"), film("newer", "11-10")]
            return (200, Data("[\(films.joined(separator: ","))]".utf8))
        })
    #expect(try await c.latest(parentID: "v1", limit: 2).map(\.id) == ["new", "newer", "seen"])
    #expect(try await c.latest(parentID: "v1", limit: 3).map(\.id) == ["new", "newer", "seen", "old"])
}

@Test func itemsByIDsRequest() async throws {
    let (c, t) = client("items-movies.json")
    _ = try await c.items(ids: ["t1", "t2"])
    let q = query(t.requests[0])
    #expect(t.requests[0].url?.path == "/Items" && q["ids"] == "t1,t2" && q["userId"] == "u1")
    #expect(q["recursive"] == "true")
    #expect(q["fields"] == fields)
}

@Test func itemsQuery() async throws {
    let (c, t) = client("items-movies.json")
    let page = try await c.items(ItemQuery(types: ["Movie"], sortBy: .title, ascending: true, filter: .unwatched))
    let q = query(t.requests[0])
    #expect(t.requests[0].url?.path == "/Items")
    #expect(q["includeItemTypes"] == "Movie" && q["recursive"] == "true")
    #expect(q["sortBy"] == "SortName" && q["sortOrder"] == "Ascending" && q["filters"] == "IsUnplayed")
    #expect(q["startIndex"] == "0" && q["limit"] == "200")
    #expect(page.totalRecordCount == 2 && page.items.count == 2)
    #expect(page.items[1].userData?.isFavorite == true)
}

/// A server reads a + as a space, so one in a genre's name found nothing.
@Test func aPlusInAGenreIsEncoded() async throws {
    let (c, t) = client("items-movies.json")
    _ = try await c.items(ItemQuery(types: ["Movie"], genres: ["Rock + Roll"]))
    #expect(t.requests[0].url?.query(percentEncoded: true)?.contains("genres=Rock%20%2B%20Roll") == true)
}

@Test func favoritesFilterAndDateSort() async throws {
    let (c, t) = client("items-movies.json")
    _ = try await c.items(ItemQuery(types: ["Series"], filter: .favorites))
    let q = query(t.requests[0])
    #expect(q["filters"] == "IsFavorite" && q["sortBy"] == "DateCreated" && q["sortOrder"] == "Descending")
}

@Test func decodesMovie() async throws {
    let (c, t) = client("item-movie.json")
    let movie = try await c.item(id: "m1")
    #expect(t.requests[0].url?.path == "/Items/m1")
    #expect(movie.providerIDs?["Tmdb"] == "1")
    #expect(movie.userData?.playbackPositionTicks == 12_000_000_000)
    #expect(movie.mediaSources?.count == 1 && movie.mediaSources?[0].container == "mkv")
    #expect(movie.mediaSources?[0].mediaStreams.count == 4)
    #expect(movie.mediaSources?[0].mediaStreams[0].videoRangeType == "DOVIWithHDR10")
    #expect(movie.people?.first?.role == "Penelope")
    #expect(movie.genres == ["Adventure", "Drama"] && movie.officialRating == "14A")
    #expect(movie.studios?.map(\.name) == ["North Coast Pictures"])
    let encoded = try JellyfinJSON.encoder.encode(movie)
    #expect(try JellyfinJSON.decoder.decode(BaseItem.self, from: encoded).studios == movie.studios)
    let created = try #require(movie.dateCreated)
    #expect(abs(created.timeIntervalSince1970 - 1_796_072_651.123) < 0.01)
}

@Test func seasonsAndEpisodes() async throws {
    let (c, t) = client("seasons.json")
    let seasons = try await c.seasons(seriesID: "series1")
    #expect(t.requests[0].url?.path == "/Shows/series1/Seasons")
    #expect(seasons.map(\.indexNumber) == [1, 2] && seasons[0].userData?.unplayedItemCount == 7)
    let (c2, t2) = client("episodes.json")
    let episodes = try await c2.episodes(seriesID: "series1", seasonID: "season1")
    #expect(t2.requests[0].url?.path == "/Shows/series1/Episodes" && query(t2.requests[0])["seasonId"] == "season1")
    // Episodes with no file, for someone whose server shows missing ones: Play aimed at one and couldn't play it.
    #expect(query(t2.requests[0])["isMissing"] == "false")
    #expect(episodes.map(\.userData?.played) == [true, false])
}

/// A title's extras: its own trailers first, then the special features, each asked for as the person sees them.
@Test func extrasRequest() async throws {
    let t = FakeTransport { request in
        let path = request.url?.path ?? ""
        if path == "/Items/m1/LocalTrailers" { return (200, Data(#"[{"Id":"t1","Name":"Trailer","ServerId":"s1","Type":"Trailer","RunTimeTicks":1500000000}]"#.utf8)) }
        if path == "/Items/m1/SpecialFeatures" { return (200, Data(#"[{"Id":"x1","Name":"Making Of","ServerId":"s1","Type":"Video","ExtraType":"BehindTheScenes"}]"#.utf8)) }
        return (404, Data())
    }
    let c = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"),
        token: "T", userID: "u1", transport: t)
    let extras = try await c.extras(itemID: "m1")
    #expect(extras.map(\.id) == ["t1", "x1"] && extras[0].runTimeTicks == 1_500_000_000)
    #expect(t.requests.allSatisfy { query($0)["userId"] == "u1" })
}

@Test func similarItemsRequestUsesTheSelectedItemAndRequestsMergeFields() async throws {
    let (c, t) = client("items-similar.json")
    let items = try await c.similarItems(id: "this-copy", limit: 8)
    #expect(items.map(\.id) == ["related-1", "related-2"])
    #expect(items.first?.providerIDs?["Tmdb"] == "121")
    let request = try #require(t.requests.first)
    #expect(request.httpMethod == "GET")
    #expect(request.url?.path == "/Items/this-copy/Similar")
    #expect(query(request)["userId"] == "u1")
    #expect(query(request)["limit"] == "8")
    #expect(query(request)["fields"]?.contains("ProviderIds") == true)
}

@Test func jellyfinDecodesOptionalCriticRatingAsAFloat() async throws {
    let (c, _) = client("items-similar.json")
    let items = try await c.similarItems(id: "this-copy")
    #expect(items.first?.criticRating == 91.5)
    #expect(items.last?.criticRating == nil)
}

/// One item without a name (Jellyfin leaves empty values out) hid the 200 titles of its page, and a whole shelf of Home.
@Test func anItemThatCannotBeReadIsSkippedNotItsWholePage() async throws {
    let entries = #"[{"Id":"m1","Name":"Tidewater","ServerId":"s1","Type":"Movie"},{"Id":"m2","ServerId":"s1","Type":"Movie"}]"#
    func client(_ json: String) -> JellyfinClient {
        JellyfinClient(
            baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"),
            token: "T", userID: "u1", transport: FakeTransport { _ in (200, Data(json.utf8)) })
    }
    let page = try await client(#"{"Items":\#(entries),"TotalRecordCount":2}"#).items(ItemQuery(types: [.movie]))
    #expect(page.items.map(\.id) == ["m1"] && page.totalRecordCount == 2)
    #expect(try await client(entries).latest(parentID: "v1", limit: 20).map(\.id) == ["m1"])
    // Nothing readable is not an empty library.
    await #expect(throws: JellyfinError.decoding) { try await client(#"[{"Id":"m2"}]"#).latest(parentID: "v1", limit: 20) }
}

/// Collections are searched for alone: asked for with anything else, a server lists one whose films the person may not
/// see. A music playlist is left out, as Library leaves it out.
@Test func collectionsAndPlaylistsAreSearchedForApart() async throws {
    let transport = FakeTransport { request in
        let boxes = #"{"Items":[{"Id":"b1","Name":"Friday Films","ServerId":"x","Type":"BoxSet"}],"TotalRecordCount":1}"#
        let lists = #"{"Items":[{"Id":"p1","Name":"Friday","ServerId":"x","Type":"Playlist","MediaType":"Video"},{"Id":"p2","Name":"Friday Songs","ServerId":"x","Type":"Playlist","MediaType":"Audio"}],"TotalRecordCount":2}"#
        return (200, Data((query(request)["includeItemTypes"] == "BoxSet" ? boxes : lists).utf8))
    }
    let c = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"),
        token: "T", userID: "u1", transport: transport)
    #expect(try await c.lists(term: "fri", clips: false).map(\.id) == ["b1", "p1"])
    #expect(Set(transport.requests.map { query($0)["includeItemTypes"] }) == ["BoxSet", "Playlist"])
    #expect(transport.requests.allSatisfy { query($0)["searchTerm"] == "fri" })
}

/// A busy server gets a minute for what takes it long, where ten seconds read as unreachable: a person's titles, Next
/// Up after a restart. A typed search, and the rest, keep the ten.
@Test func whatTakesAServerLongMayTakeAMinute() async throws {
    let transport = FakeTransport { request in
        (200, request.url?.path == "/Items/Latest" ? Data("[]".utf8) : Fixture.data(request.url?.path == "/Items/m1" ? "item-movie.json" : "items-movies.json"))
    }
    let c = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"),
        token: "T", userID: "u1", transport: transport)
    var person = ItemQuery(types: [.movie])
    person.personIDs = ["p1"]
    _ = try await c.items(person)
    _ = try await c.nextUp(limit: 20)
    _ = try await c.latest(parentID: "v1", limit: 20)
    _ = try await c.episodes(seriesID: "t1")
    _ = try await c.items(ItemQuery(types: [.movie], searchTerm: "har"))
    _ = try await c.item(id: "m1")
    // On connections of their own, or a title opened meanwhile waits behind them.
    #expect(transport.patient.map(\.url?.path) == ["/Items", "/Shows/NextUp", "/Items/Latest", "/Items/Latest", "/Shows/t1/Episodes"])
    #expect(transport.patient.allSatisfy { $0.timeoutInterval == 60 })
    #expect(transport.requests.suffix(2).map(\.url?.path) == ["/Items", "/Items/m1"])
}

/// The minute is for a server that is there: one that is off is found out by a question any server answers at once, and
/// one that answers that is waited for. The question never waits behind the slow requests: four of them held every
/// connection an iPhone opens to a server, it timed out there, and a busy server was taken for one that is off.
@Test func aServerThatIsOffDoesNotGetTheMinute() async throws {
    let busy = FakeTransport { request in
        guard request.url?.path == "/System/Info/Public" else { throw JellyfinError.unreachable }
        return (503, Data())
    }
    func client(there: Bool) -> JellyfinClient {
        JellyfinClient(
            baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"),
            token: "T", userID: "u1", transport: there ? busy : FakeTransport { _ in throw JellyfinError.unreachable })
    }
    await #expect(throws: JellyfinError.unreachable) {
        try await client(there: false).whileReachable(quiet: .zero) { try await Task.sleep(for: .seconds(60)); return Data() }
    }
    let late = try await client(there: true).whileReachable(quiet: .zero) { try await Task.sleep(for: .milliseconds(300)); return Data("late".utf8) }
    #expect(late == Data("late".utf8))
    #expect(busy.requests.count == 1 && busy.patient.isEmpty)
}
