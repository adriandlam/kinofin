import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// iPhone and iPad keep one library while the app runs, whoever uses it. What was asked for one person and ends once
/// another has been chosen stays with the first: they can be on one server, and the next may be shown less of it.
@MainActor @Suite struct SwitchUserLibraryTests {
    private static let film = MergedItem(
        id: "film",
        copies: [
            ItemCopy(serverID: "s1", item: BaseItem(id: "film", name: "The Long Voyage", serverID: "s1", type: .movie))
        ])

    private nonisolated static func asked(_ request: URLRequest, for type: ItemKind) -> Bool {
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return query.contains(URLQueryItem(name: "includeItemTypes", value: type.rawValue))
    }

    /// One server that Alex and Robin are on. Each is shown one title of every kind, named after them, and they share a
    /// playlist in which each sees something else.
    private func library(_ folder: URL) -> (LibraryBrowseModel, FakeTransport, GatedTransport) {
        let server = FakeTransport { request in
            guard request.httpMethod == "GET" else { return (200, Data(#"{"Id":"new"}"#.utf8)) }
            let who = request.value(forHTTPHeaderField: "Authorization")?.contains("robin") == true ? "robin" : "alex"
            let type = [ItemKind.playlist, .series].first { Self.asked(request, for: $0) } ?? .movie
            let id = type == .playlist ? "friday" : "\(who)-\(type.rawValue)"
            return (
                200,
                Data(
                    #"""
                    {"Items":[{"Id":"\#(id)","Name":"\#(who)","ServerId":"s1","Type":"\#(type.rawValue)","PlaylistItemId":"\#(who)"}],"TotalRecordCount":1}
                    """#.utf8)
            )
        }
        let library = LibraryBrowseModel(
            defaults: testDefaults(suiteName: "switch-user-\(UUID())")!,
            cache: HomeCache(file: folder.appending(path: "home.json")))
        for kind in [GridKind.movies, .shows] { library.grid(kind).showsFolders = false }
        return (library, server, GatedTransport(server))
    }

    private func signedIn(_ person: String, _ transport: GatedTransport) -> [SignedInServer] {
        [
            SignedInServer(
                id: "s1", name: "Bristol",
                client: JellyfinClient(
                    baseURL: URL(string: "https://bristol.example.com")!,
                    identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"), token: person, userID: person,
                    transport: transport))
        ]
    }

    /// Each of these ends by asking for the lists, or for the playlist's page, with the sign-in it began with. Add to
    /// Playlist then offered the last person's until the lists were asked for again.
    @Test(arguments: ["create", "rename", "delete", "add"]) func aPlaylistStillBeingChangedStaysWithItsPerson(
        _ change: String
    ) async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (library, _, gate) = library(folder)
        library.replaceServers(signedIn("alex", gate))
        await library.loadPlaylistsOnce(failing: [])
        let list = try #require(library.playlists.first)
        let row = try #require(library.playlistRows(for: Self.film).first)
        gate.hold { $0.httpMethod != "GET" }
        let changing = Task {
            switch change {
            case "create": await library.createPlaylist(named: "Rainy Sunday", with: Self.film, failing: [])
            case "rename": await library.rename(list, to: "Rainy Sunday", failing: [])
            case "delete": await library.delete(list, failing: [])
            default: await library.add(row) == .added
            }
        }
        await gate.untilHeld()

        library.replaceServers(signedIn("robin", gate))
        let page = library.playlist(list)
        await page.load(servers: library.servers)
        gate.open()
        #expect(await changing.value)
        #expect(library.playlists.isEmpty && !library.playlistsLoaded)
        #expect(page.entries.map(\.item.title) == ["robin"])
        await library.loadPlaylistsOnce(failing: [], renewing: true)
        #expect(library.playlists.map(\.item.name) == ["robin"])
    }

    /// The Trakt match looks through Movies, then TV Shows. With another person chosen in between, their Search found
    /// the last one's shows.
    @Test func aTraktMatchUnderWayAsksForNoShowsAfterTheSwitch() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (library, server, gate) = library(folder)
        library.replaceServers(signedIn("alex", gate))
        gate.hold { Self.asked($0, for: .movie) }
        let matching = Task { await library.loadTraktLibrary(failing: []) }
        await gate.untilHeld()
        library.replaceServers(signedIn("robin", gate))
        gate.open()
        await matching.value
        #expect(!server.requests.contains { Self.asked($0, for: .series) })
        #expect(library.heldForSearch(home: nil) == nil && library.traktIndex == nil)

        await library.loadTraktLibrary(failing: [])
        #expect(library.heldForSearch(home: nil)?.map(\.title) == ["robin", "robin"])
    }

    /// The list this device saved is read before the servers are asked, and the person can change in that time.
    @Test func aListStillBeingReadIsNotAskedForAfterTheSwitch() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (library, server, gate) = library(folder)
        library.replaceServers(signedIn("alex", gate))
        let shows = library.grid(.shows)
        let loading = Task.immediate { await shows.load(servers: library.servers, failing: []) }
        library.replaceServers(signedIn("robin", gate))
        await loading.value
        #expect(server.requests.isEmpty && shows.all.isEmpty)
        await shows.load(servers: library.servers, failing: [])
        #expect(shows.all.map(\.title) == ["robin"])
    }
}
