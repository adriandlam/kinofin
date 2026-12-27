import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// Home's spotlight asks for the page of the title it turns to and the next, so that one opens whole. The titles go
/// round and a page is old after a minute, so a Home left open asked its servers for the same five for ever
/// (2026-12-24).
@MainActor @Suite struct SpotlightPagesTests {
    private let clock = Locked(Date(timeIntervalSinceReferenceDate: 0))
    private let answers = Locked(true)

    private func film(_ n: Int, on servers: [String] = ["s1"]) -> MergedItem {
        MergedItem(id: "film\(n)", copies: servers.map { server in
            var item = BaseItem(id: "film\(n)", name: "Film \(n)", serverID: server, type: "Movie")
            item.providerIDs = ["Tmdb": "\(n)"]
            return ItemCopy(serverID: server, item: item)
        })
    }
    private func home(_ films: Range<Int> = 0..<5) -> HomeSnapshot {
        HomeSnapshot(hero: films.map { film($0) }, continueWatching: [], nextUp: [], recentMovies: [], recentShows: [], savedAt: .now)
    }
    private func transport() -> FakeTransport {
        FakeTransport { [answers] request in
            guard answers.value else { throw JellyfinError.unreachable }
            guard let path = request.url?.path, path.hasPrefix("/Items/film"), let id = path.split(separator: "/").last else {
                return (200, Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8))
            }
            return (200, try JSONEncoder().encode(BaseItem(id: String(id), name: "Film", serverID: "s1", type: "Movie")))
        }
    }
    private func server(_ transport: FakeTransport, _ id: String = "s1", user: String = "alex") -> SignedInServer {
        SignedInServer(id: id, name: "Bristol", client: JellyfinClient(baseURL: URL(string: "https://\(id).example.com")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "token", userID: user, transport: transport))
    }
    private func cache() -> TitlePageCache { TitlePageCache(now: { [clock] in clock.value }) }
    private func pages(_ transport: FakeTransport) -> [String] {
        transport.requests.compactMap { $0.url?.path }.filter { $0.hasPrefix("/Items/film") && $0.split(separator: "/").count == 2 }
    }

    /// What `TouchPrefetch.title` does as the spotlight turns, and eight seconds on. True when it asked.
    @discardableResult private func turn(_ cache: TitlePageCache, to item: MergedItem, home: HomeSnapshot, servers: [SignedInServer],
        down: Set<String> = [], once: Bool = true) async -> Bool {
        defer { clock.value += 8 }
        guard let page = cache.pageAhead(item, home: home, servers: servers, down: down, once: once) else { return false }
        await page.prefetch(servers: servers, down: down)
        if once { cache.note(page, for: item, home: home, servers: servers, down: down) }
        return true
    }

    @Test func aHomeLeftOpenAsksForEachPageOnce() async {
        let transport = transport(), servers = [server(transport)], cache = cache(), home = home()
        for _ in 0..<3 {
            for film in home.hero { await turn(cache, to: film, home: home, servers: servers) }
            clock.value += PageBuilder.freshFor
        }
        #expect(pages(transport).sorted() == (0..<5).map { "/Items/film\($0)" })
    }

    @Test func aPageNoServerGaveIsAskedForAtTheNextRound() async {
        let transport = transport(), servers = [server(transport)], cache = cache(), home = home()
        answers.value = false
        #expect(await turn(cache, to: film(0), home: home, servers: servers))
        clock.value += PageBuilder.freshFor
        answers.value = true
        #expect(await turn(cache, to: film(0), home: home, servers: servers))
        clock.value += PageBuilder.freshFor
        #expect(await !turn(cache, to: film(0), home: home, servers: servers))
    }

    /// Nothing is held back that somebody else, other servers or another list would need.
    @Test func whatAnotherHomeWarmedDoesNotCount() async {
        let transport = transport(), alex = [server(transport)], cache = cache(), home = home()
        func again(_ item: MergedItem, _ home: HomeSnapshot, _ servers: [SignedInServer], down: Set<String> = []) async -> Bool {
            clock.value += PageBuilder.freshFor
            return await turn(cache, to: item, home: home, servers: servers, down: down)
        }
        #expect(await again(film(0), home, alex))
        #expect(await !again(film(0), home, alex))
        #expect(await again(film(0), home, [server(transport, user: "sam")]))
        #expect(await again(film(0), home, alex + [server(transport, "s2")]))
        #expect(await again(film(0), self.home(0..<4), alex))
        // One of its two servers was away, and is back: its copy is asked for then.
        let both = alex + [server(transport, "s2")], shared = film(0, on: ["s1", "s2"])
        #expect(await again(shared, home, both, down: ["s2"]))
        #expect(await !again(shared, home, both, down: ["s2"]))
        #expect(await again(shared, home, both))
        cache.forgetWhole()
        #expect(await again(film(0), home, alex))
        cache.reset()
        #expect(await again(film(0), home, alex))
    }

    /// Switch User while a page is on its way: that answer was the last person's.
    @Test func aPageThatComesAfterSwitchUserIsNotedForWhoeverAsked() async throws {
        let transport = transport(), alex = [server(transport)], sam = [server(transport, user: "sam")], cache = cache(), home = home()
        let page = try #require(cache.pageAhead(film(0), home: home, servers: alex, down: [], once: true))
        cache.reset()
        await page.prefetch(servers: alex, down: [])
        cache.note(page, for: film(0), home: home, servers: alex, down: [])
        #expect(await turn(cache, to: film(0), home: home, servers: sam))
    }

    /// A finger on a title asks as it always did: marks and places are new when its page opens.
    @Test func aPressAsksForAPageOlderThanAMinute() async {
        let transport = transport(), servers = [server(transport)], cache = cache(), home = home()
        #expect(await turn(cache, to: film(0), home: home, servers: servers))
        #expect(await !turn(cache, to: film(0), home: home, servers: servers, once: false))
        clock.value += PageBuilder.freshFor
        #expect(await turn(cache, to: film(0), home: home, servers: servers, once: false))
        #expect(pages(transport).count == 2)
    }

    @Test func theAppInFrontAgainOrSomethingPlayedAsksOnceMore() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let transport = transport(), servers = [server(transport)], home = home()
        let model = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")))
        /// A turn of the spotlight, the page held by now over a minute old.
        func again() async -> Bool {
            model.titlePages.held(film(0))?.expire()
            return await turn(model.titlePages, to: film(0), home: home, servers: servers)
        }
        #expect(await again())
        #expect(await !again())
        await model.setActive(true)
        #expect(await again())
        #expect(await !again())
        model.titlePages.expire()
        #expect(await again())
    }
}
