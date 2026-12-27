// A season marked from the Mac's menus: its card and Undo, and where Play starts while that Undo waits for a server.
import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

@testable import KinofinUI

@MainActor @Suite struct EpisodesMarkMacTests {
    private static func episode(_ season: Int, _ number: Int, minutes: Int64 = 0) -> BaseItem {
        var item = BaseItem(id: "s\(season)e\(number)", name: "Episode \(number)", serverID: "s1", type: .episode)
        (item.seriesID, item.seriesName, item.parentIndexNumber, item.indexNumber, item.runTimeTicks) = ("show", "Harbour Lights", season, number, 50 * minute)
        item.userData = UserData(playbackPositionTicks: minutes * minute, lastPlayedDate: minutes > 0 ? Date(timeIntervalSince1970: 1_796_083_200) : nil)
        item.mediaSources = [MediaSource(id: "file-\(item.id)", container: "mkv", supportsDirectPlay: true, mediaStreams: [MediaStream(type: .video, index: 0, width: 1920, height: 1080)])]
        return item
    }
    private static let show: BaseItem = {
        var item = BaseItem(id: "show", name: "Harbour Lights", serverID: "s1", type: .series)
        item.providerIDs = ["Tvdb": "9"]
        return item
    }()
    private static let episodes = [episode(1, 1), episode(2, 1), episode(2, 2, minutes: 12)]

    private struct Page: Encodable {
        let items: [BaseItem]
        enum CodingKeys: String, CodingKey { case items = "Items", total = "TotalRecordCount" }
        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(items, forKey: .items)
            try container.encode(items.count, forKey: .total)
        }
    }

    @Test func aSeasonsCardUndoesItAndPlayGoesByIt() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let held = Locked<[String: UserData]>([:]), show = Self.show, episodes = Self.episodes
        let server = StateServer("s1", episodes.map { MergedItem(id: $0.id, copies: [ItemCopy(serverID: "s1", item: $0)]) }) { request in
            let path = request.url?.path ?? ""
            let now = episodes.map { item in
                var item = item
                item.userData = held.value[item.id] ?? item.userData
                return item
            }
            if path == "/Shows/show/Episodes" { return (200, json(Page(items: now))) }
            if let item = ([show] + now).first(where: { path == "/Items/\($0.id)" }) { return (200, json(item)) }
            // Nothing else is here, said as Jellyfin says it: 404 to every list is a proxy whose server is off.
            return (200, json(Page(items: [])))
        }
        let store = AccountStore(file: folder.appending(path: "accounts.json"), credentials: CredentialStore(keychain: FakeKeychain(), service: "t"))
        await store.add(Account(serverID: "s1", serverName: "Bristol", baseURL: URL(string: "https://bristol.example.com")!, userID: "u1", userName: "alex", primaryImageTag: nil), token: "T")
        let library = makeLibrary(accounts: store, identity: ClientIdentity(deviceID: "D1", deviceName: "Mac"), transport: server.transport,
            cache: HomeCache(file: folder.appending(path: "home.json")), imageCache: DiskImageCache(directory: folder.appending(path: "images")))
        library.remembers = Preferences(defaults: try #require(testDefaults(suiteName: "episodes-mark-mac-\(UUID())")))
        await library.loadAccounts()
        let page = library.detail(MergedItem(id: "show", copies: [ItemCopy(serverID: "s1", item: show)]))
        await page.load()
        let before = page.episodes
        #expect(page.season == 2 && page.nextEpisode?.id == before[2].id)

        // The page's menu, the Title menu and the command bar offer the season on screen; its tile, everything up to it.
        let mark = try #require(page.seasonMark)
        #expect(mark.title == "Mark Season 2 as Watched" && PageRules.mark(upTo: before[2], in: before)?.detail == "Up to S2, E2, 3 episodes")
        let entries = ItemMenuRule.entries(for: page.merged, copies: [], hasTrailer: false, omit: [], onPage: true, mark: mark)
        let rows = CommandBarModel.titleRows(Array(entries.joined()), item: page.merged, copies: [], next: nil, library: library, page: page)
        let row = try #require(rows.first { $0.title == mark.title })
        #expect(rows.firstIndex { $0.title == mark.title } == rows.firstIndex { $0.title == "Mark as Watched" }.map { $0 + 1 })

        row.run()
        await waitUntil { server.marks.count == 2 }
        let card = try #require(library.cards.cards.first)
        #expect(library.cards.cards.count == 1 && card.title == "Marked as Watched" && card.detail == "Season 2, 2 episodes" && card.action?.label == "Undo")
        #expect(page.episodes.map(\.isPlayed) == [false, true, true])
        await waitUntil { library.titles.waiting.isEmpty }

        // The server stops taking changes, and says what the marks left: Undo waits, and Play still starts where it was.
        held.value = server.states.value
        for id in ["s2e1", "s2e2"] { server.faults.value[id] = 503 }
        card.action?.run()
        // Told no, not still on its way: what waits is then all there is.
        await waitUntil { library.titles.waiting.count == 2 && library.titles.pending.count == 2 }
        #expect(page.episodes == before)
        await library.play(before[2])
        #expect(library.playing?.item.id == "s2e2" && library.playing?.start == .resume(12 * minute))
        library.playing = nil
        server.faults.value = [:]
        await library.titles.flush(excluding: [])
        #expect(server.states.value["s2e1"] == episodes[1].userData && server.states.value["s2e2"] == episodes[2].userData)

        // One episode refused, the other is marked: its card stays beside the bad news. With all of them refused, there is
        // nothing to undo.
        for (fault, titles) in [(["s2e1": 404], ["Marked as Watched", "Couldn’t Mark as Watched"]), (["": 401], ["Couldn’t Mark as Watched"])] {
            library.cards.cards.forEach(library.cards.dismiss)
            server.faults.value = fault
            await library.mark(try #require(page.seasonMark))
            #expect(library.cards.cards.map(\.title) == titles)
            server.faults.value = [:]
            if let undo = library.cards.cards.first?.action {
                undo.run()
                await waitUntil { server.states.value["s2e2"] == episodes[2].userData }
            }
        }
    }
}
