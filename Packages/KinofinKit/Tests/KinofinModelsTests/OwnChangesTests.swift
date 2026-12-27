import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// Half a second after a save its server tells every device of the person, the one that made it too, and Home was asked for
/// a second time. What was done here is asked for once; anything another device did is still asked for.
@MainActor @Suite struct OwnChangesTests {
    private static func title(_ id: String, _ type: ItemKind = .movie, season: Int? = nil) -> MergedItem {
        MergedItem(id: id, copies: ["s1", "s2"].map { server in
            var item = BaseItem(id: id, name: id, serverID: server, type: type)
            (item.parentIndexNumber, item.indexNumber, item.userData) = (season, season.map { _ in 1 }, UserData())
            return ItemCopy(serverID: server, item: item)
        })
    }

    /// Home over Bristol and Edinburgh, which give each title the same ID.
    @MainActor private struct Setup {
        let bristol: StateServer
        let gate: GatedTransport
        let servers: [SignedInServer]
        let home: HomeModel
        let folder: URL
        /// Each time Bristol was asked for Home.
        let asks: Locked<Int>
        /// Home's answers are held back.
        let holding: Locked<Bool>

        init(_ titles: [MergedItem]) async throws {
            let edinburgh = StateServer("s2", titles) { _ in (204, Data()) }
            bristol = StateServer("s1", titles) { _ in (204, Data()) }
            gate = GatedTransport(bristol.transport)
            servers = [("s1", gate as any HTTPTransport), ("s2", edinburgh.transport)].map { Self.server($0, "alex", $1) }
            folder = try scratchFolder()
            let (asks, holding) = (Locked(0), Locked(false))
            (self.asks, self.holding) = (asks, holding)
            home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), fetch: { servers in
                if servers.contains(where: { $0.id == "s1" }) { asks.value += 1 }
                while holding.value { try? await Task.sleep(for: .milliseconds(5)) }
                return []
            })
            await home.replaceServers(servers)
        }
        static func server(_ id: String, _ user: String, _ transport: any HTTPTransport) -> SignedInServer {
            SignedInServer(id: id, name: id == "s1" ? "Bristol" : "Edinburgh", client: JellyfinClient(baseURL: URL(string: "https://\(id).example.com")!,
                identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"), token: "token", userID: user, transport: transport))
        }
        /// A server's word of what changed, heard as the app hears it, half a second after the last save landed. Not after
        /// now: behind the rest of the suite five seconds could have passed.
        func hear(_ titles: Set<String>, folders: Set<String> = ["folder"], from server: String = "s1", after seconds: Double = 0.5) async {
            let heard = (home.titles.landed.values.map(\.at).max() ?? .now) + seconds
            if !home.titles.isOwn(titles, folders: folders, from: server, at: heard) { await home.titlesChanged() }
        }
        /// Home was asked `count` times, and is.
        func settled(_ count: Int) async {
            await waitUntil { asks.value >= count && !home.isRefreshing }
            #expect(asks.value == count)
        }
        func clean() { try? FileManager.default.removeItem(at: folder) }
    }

    @Test func whatIsDoneHereIsAskedForOnce() async throws {
        let film = Self.title("film"), setup = try await Setup([film]), home = setup.home
        defer { setup.clean() }
        #expect(await home.markWatched(film, true))
        await setup.settled(1)
        await setup.hear(["film"])
        await setup.hear(["film"], from: "s2")
        await setup.settled(1)

        // The player closed: its last report, then Home.
        await home.titles.wait(nil, itemID: "film", server: setup.servers[0])
        await home.refresh()
        await setup.hear(["film"])
        await setup.settled(2)

        // A favourite shows on every list by itself. A show made one is named with the folder it is in.
        await home.change(film, favorite: true)
        await setup.hear(["film"])
        await home.change(Self.title("show", .series), favorite: true)
        await setup.hear([], folders: ["show", "folder"])
        await setup.settled(2)
    }

    /// Its episodes go one after another, and Jellyfin 12 tells of the first while the last are still on their way.
    @Test func aSeasonIsAskedForOnce() async throws {
        let episodes = ["one", "two", "three"].map { Self.title($0, .episode, season: 1) }, setup = try await Setup(episodes)
        defer { setup.clean() }
        setup.gate.hold { $0.url?.path == "/UserPlayedItems/three" }
        let marking = Task { await setup.home.mark(EpisodesMark(title: "", detail: "", played: true, episodes: episodes)) }
        await setup.gate.untilHeld()
        await setup.hear(["one", "two"], folders: ["season"])
        #expect(setup.asks.value == 0)
        setup.gate.open()
        await marking.value
        await setup.hear(["three"], folders: ["season"])
        await setup.settled(1)
    }

    @Test func whatAnotherDeviceDoesIsAskedFor() async throws {
        let film = Self.title("film"), setup = try await Setup([film])
        defer { setup.clean() }
        await setup.home.markWatched(film, true)
        await setup.settled(1)
        await setup.hear(["film", "other"])
        await setup.settled(2)
        await setup.hear([], folders: [])
        await setup.settled(3)
        await setup.hear([], folders: ["another show", "folder"])
        await setup.settled(4)
        await setup.hear(["film"], after: 6)
        await setup.settled(5)

        // The same ID on a server nothing was saved on.
        await setup.home.titles.wait(nil, itemID: "second", server: setup.servers[0])
        await setup.home.refresh()
        await setup.hear(["second"], from: "s2")
        await setup.settled(7)
    }

    /// The Mac waits three seconds for the last report, and Home may be under way when it lands: what it was asked before has
    /// the old place, and only the server's word brings the new one.
    @Test func aReportThatLandsAfterHomeWasAskedIsAskedForAgain() async throws {
        let setup = try await Setup([Self.title("film")]), home = setup.home
        defer { setup.clean() }
        setup.holding.value = true
        let early = Task { await home.refresh() }
        await waitUntil { setup.asks.value == 1 }
        await home.titles.wait(nil, itemID: "film", server: setup.servers[0])
        let closed = Task { await home.refresh() }
        let word = Task { await setup.hear(["film"]) }
        await Task.yield()
        setup.holding.value = false
        for task in [early, closed, word] { await task.value }
        await setup.settled(2)
        await setup.hear(["film"])
        await setup.settled(2)
    }

    /// Refused, or waiting for a server that is away, a mark hasn't landed: a word of the title is another device's.
    @Test func aMarkThatDidNotLandIsNoneOfOurs() async throws {
        for fault in [400, 0] {
            let film = Self.title("film"), setup = try await Setup([film])
            defer { setup.clean() }
            setup.bristol.faults.value["film"] = fault
            let sent = await setup.home.markWatched(film, true)
            #expect(sent == (fault == 0), "one that waits counts as sent, and Home is asked")
            let before = sent ? 1 : 0
            await setup.settled(before)
            await setup.hear(["film"])
            await setup.settled(before + 1)
        }
    }

    /// The lists the Mac saved are told once it is on its server, not while it waits.
    @Test func whatWaitedIsToldOnceItHasGone() async throws {
        let film = Self.title("film"), setup = try await Setup([film]), titles = setup.home.titles
        defer { setup.clean() }
        var told = 0
        titles.onFlushed = { told += 1 }
        setup.bristol.faults.value["film"] = 0
        await setup.home.markWatched(film, true)
        await setup.settled(1)
        #expect(told == 0 && !titles.waiting.isEmpty)
        setup.bristol.faults.value["film"] = nil
        for _ in 0..<2 { await setup.home.refresh() }
        #expect(told == 1 && titles.waiting.isEmpty)
    }

    @Test func theNextPersonHearsOfTheirOwn() async throws {
        let film = Self.title("film"), setup = try await Setup([film])
        defer { setup.clean() }
        await setup.home.markWatched(film, true)
        await setup.settled(1)
        await setup.home.replaceServers([Setup.server("s1", "robin", setup.gate)])
        await setup.hear(["film"])
        await setup.settled(2)
    }
}
