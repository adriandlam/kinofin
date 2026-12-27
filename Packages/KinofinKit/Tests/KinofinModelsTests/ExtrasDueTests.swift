import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// On iPhone and iPad a page is in before its extras. Lost on their way, they were missing for as long as the page
/// counted as fresh, and from an open one until it was pulled.
@MainActor @Suite struct ExtrasDueTests {
    /// `fails`: their server failed them. Else they are only on their way: the page was fetched for Home's spotlight,
    /// which was scrolled out of view, and is opened before they come.
    @Test(arguments: [true, false]) func extrasThatDidNotComeAreAskedForAtTheNextOpening(fails: Bool) async throws {
        let gives = Locked(!fails)
        let server = FakeTransport { request in
            switch request.url!.lastPathComponent {
            case "film":
                return (
                    200,
                    Data(
                        #"{"Id":"film","Name":"The Long Voyage","ServerId":"s1","Type":"Movie","SpecialFeatureCount":1}"#
                            .utf8)
                )
            case "SpecialFeatures" where gives.value:
                return (200, Data(#"[{"Id":"extra","Name":"Making Of","ServerId":"s1","Type":"Video"}]"#.utf8))
            case "SpecialFeatures": return (500, Data())
            case "LocalTrailers": return (200, Data("[]".utf8))
            default: return (200, Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8))
            }
        }
        let gate = GatedTransport(server)
        let servers = [
            SignedInServer(
                id: "s1", name: "Bristol",
                client: JellyfinClient(
                    baseURL: URL(string: "https://bristol.example.com")!,
                    identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"), token: "token", userID: "alex",
                    transport: gate))
        ]
        let film = MergedItem(
            id: "film",
            copies: [
                ItemCopy(
                    serverID: "s1", item: BaseItem(id: "film", name: "The Long Voyage", serverID: "s1", type: .movie))
            ])
        let cache = TitlePageCache()
        let ahead = try #require(cache.pageAhead(film, home: nil, servers: servers, down: []))
        gate.hold { $0.url!.lastPathComponent == "SpecialFeatures" }
        let fetching = Task { await ahead.prefetch(servers: servers, down: []) }
        await gate.untilHeld()
        fetching.cancel()
        #expect(ahead.loaded && ahead.isFresh && ahead.extras.isEmpty)
        let page = cache.page(film, home: nil)
        var isOpen = false
        let opening = Task {
            await page.load(servers: servers, down: [])
            isOpen = true
        }
        await waitUntil { isOpen }
        gate.open()
        await opening.value
        await page.joining?.value
        #expect(server.requests.filter { $0.url!.lastPathComponent == "SpecialFeatures" }.count == 1)
        #expect(page.extras.isEmpty == fails)

        // Opened within the minute, it asks for them and for nothing else, once; not a server that is away.
        gives.value = true
        /// What the page asks as it opens.
        func opened(down: Set<String> = []) async -> [String] {
            let before = server.requests.count
            await page.load(servers: servers, down: down)
            await page.joining?.value
            return server.requests.dropFirst(before).map { $0.url!.lastPathComponent }.sorted()
        }
        #expect(await opened(down: ["s1"]).isEmpty)
        #expect(await opened() == (fails ? ["LocalTrailers", "SpecialFeatures"] : []))
        #expect(page.extras.map(\.title) == ["Making Of"])
        #expect(await opened().isEmpty)
        // Play goes by what the page was told, with or without them.
        #expect(page.answersForPlay(down: []) != nil)
    }
}
