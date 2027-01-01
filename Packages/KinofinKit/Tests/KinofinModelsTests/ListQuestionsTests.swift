import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// What a list asks its server to count, and that whoever goes by the total still gets one.
@MainActor @Suite struct ListQuestionsTests {
    private static let library = LibraryID(server: "s1", item: "movies")

    private nonisolated static func query(_ request: URLRequest) -> [String: String] {
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
    }

    /// A library of `count` films, answered as Jellyfin does: asked for no total, it says how many it sent.
    private func server(films count: Int) -> (server: SignedInServer, lists: () -> [(start: Int, counted: Bool)]) {
        let transport = FakeTransport { request in
            if request.url!.path == "/UserViews" {
                return (200, Data(#"{"Items":[{"Id":"movies","Name":"Movies","Type":"CollectionFolder","ServerId":"s1","CollectionType":"movies"}],"TotalRecordCount":1}"#.utf8))
            }
            guard request.url!.path == "/Items" else { return (200, Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8)) }
            let asked = Self.query(request), start = asked["startIndex"].flatMap(Int.init) ?? 0, limit = asked["limit"].flatMap(Int.init) ?? count
            let films = (start..<max(start, min(start + limit, count))).map { #"{"Id":"f\#($0)","Name":"Film \#($0)","Type":"Movie","ServerId":"s1"}"# }
            let total = asked["enableTotalRecordCount"] == "false" ? films.count : count
            return (200, Data(#"{"Items":[\#(films.joined(separator: ","))],"TotalRecordCount":\#(total)}"#.utf8))
        }
        let client = JellyfinClient(baseURL: URL(string: "https://s1.example.com")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"), token: "token", userID: "alex", transport: transport)
        return (SignedInServer(id: "s1", name: "Bristol", client: client), {
            transport.requests.filter { $0.url!.path == "/Items" }.map {
                let asked = Self.query($0)
                return (asked["startIndex"].flatMap(Int.init) ?? 0, asked["enableTotalRecordCount"] != "false")
            }.sorted { $0.0 < $1.0 }
        })
    }

    @Test func aGridAsksForTheTotalOnce() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (server, lists) = server(films: 1_050)
        let grid = LibraryGridModel(kind: .movies, defaults: try #require(testDefaults(suiteName: "lists-\(UUID().uuidString)")),
            cache: HomeCache(file: folder.appending(path: "home.json")))
        await grid.load(servers: [server], failing: [])
        #expect(grid.all.count == 1_050)
        #expect(lists().map(\.start) == [0, 200, 400, 800] && lists().map(\.counted) == [true, false, false, false])
    }

    @Test func aSearchAsksForNoTotal() async throws {
        let (server, lists) = server(films: 3)
        #expect(try await server.client.search(term: "Film").count == 3)
        #expect(try await server.client.playlists(term: "Film").count == 3)
        #expect(lists().allSatisfy { !$0.counted })
        _ = try await server.client.playlists()
        #expect(lists().contains { $0.counted })
    }

    /// For the total of Next Up, Jellyfin 10 looks up the next episode of every show ever watched. Asked for none, it
    /// says 0.
    @Test func whatIsUnderWayAndWhatIsNextAskForNoTotal() async throws {
        let episode = #"{"Id":"e1","Name":"Pilot","Type":"Episode","ServerId":"s1"}"#
        let transport = FakeTransport { _ in (200, Data(#"{"Items":[\#(episode)],"TotalRecordCount":0}"#.utf8)) }
        let client = JellyfinClient(
            baseURL: URL(string: "https://s1.example.com")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"), token: "token", userID: "alex",
            transport: transport)
        #expect(try await client.resume(limit: 20).map(\.id) == ["e1"])
        #expect(try await client.nextUp(limit: 20).map(\.id) == ["e1"])
        #expect(transport.requests.map(\.url?.path) == ["/UserItems/Resume", "/Shows/NextUp"])
        #expect(transport.requests.allSatisfy { Self.query($0)["enableTotalRecordCount"] == "false" })
    }

    /// These two go from page to page by the total: without one a hidden library ended at its first page, and what was on the
    /// others showed. Each page is one more wait for who just hid a library, so there are few.
    @Test func aHiddenLibraryAndAPinnedRowAreReadToTheirEnd() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (server, lists) = server(films: 1_050)
        let preferences = TouchBrowsePreferences(defaults: try #require(testDefaults(suiteName: "lists-\(UUID().uuidString)")),
            cache: HomeCache(file: folder.appending(path: "home.json")))
        preferences.select("Alex")
        preferences.setLibrary(Self.library, shown: false)
        await preferences.loadVisibility(servers: [server], skipping: [])
        func film(_ number: Int) -> ItemCopy { ItemCopy(serverID: "s1", item: BaseItem(id: "f\(number)", name: "Film", serverID: "s1", type: .movie)) }
        #expect([0, 500, 1_049].allSatisfy { !preferences.visibility.shows(film($0)) } && preferences.visibility.shows(film(1_050)))
        #expect(lists().map(\.start) == [0, 500] && lists().allSatisfy { $0.counted })

        // The row's first twenty are a hidden library's.
        let hidden = LibraryID(server: "s1", item: "private")
        let visibility = LibraryVisibility(hidden: [hidden], members: [hidden: Set((0..<20).map { "f\($0)" })])
        let box = HomePin(.collection(LibraryID(server: "s1", item: "box")), title: "Voyages")
        let rows = await BrowseSources.titles(of: [box], servers: [server], skipping: [], visibility: visibility).rows
        #expect(rows[box.id]?.first?.representative.id == "f20")
    }

    /// Twenty at a time, a row most of which is in a hidden library took 53 questions here, one after the other.
    @Test func aRowThatIsMostlyHiddenIsReadInFewQuestions() async throws {
        let (server, lists) = server(films: 1_050)
        let hidden = LibraryID(server: "s1", item: "private")
        let visibility = LibraryVisibility(hidden: [hidden], members: [hidden: Set((0..<1_045).map { "f\($0)" })])
        let box = HomePin(.collection(LibraryID(server: "s1", item: "box")), title: "Voyages")
        let rows = await BrowseSources.titles(of: [box], servers: [server], skipping: [], visibility: visibility).rows
        #expect(rows[box.id]?.count == 5)
        #expect(lists().map(\.start) == [0, 20, 220, 420, 620, 820, 1_020])
    }
}
