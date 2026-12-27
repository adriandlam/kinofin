import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// Download Season and Download Seasons take from every entry a server has of the show. The first alone was asked, so a
/// season in the second was left out.
@MainActor @Suite struct SeasonFilesTests {
    nonisolated private static func episode(_ id: String, _ season: Int, _ number: Int, file: Bool = true) -> BaseItem {
        var item = BaseItem(id: id, name: id, serverID: "bristol", type: .episode)
        (item.seriesName, item.parentIndexNumber, item.indexNumber) = ("Harbour Lights", season, number)
        item.providerIDs = ["Tvdb": "\(season)0\(number)"]
        item.mediaSources = file ? [MediaSource(id: id, container: "mkv", size: 1_000)] : []
        return item
    }
    /// Season 1 and the first of season 2 in one entry, the whole of season 2 in the other.
    private static let entries = [
        "old": [episode("old-1", 1, 1), episode("old-2", 2, 1)],
        "new": [episode("new-1", 2, 1), episode("new-2", 2, 2)],
    ]
    private let show = MergedItem(id: "show", copies: ["old", "new"].map {
        let item = BaseItem(id: $0, name: "Harbour Lights", serverID: "bristol", type: .series)
        return ItemCopy(serverID: "bristol", item: item)
    })
    private func files(
        _ seasons: Set<Int>, from entries: [String: [BaseItem]] = entries, page: [MergedItem] = [],
        here: Set<Download.ID> = []
    ) async -> [BaseItem]? {
        let transport = FakeTransport { request in
            guard let list = entries[request.url!.pathComponents[2]] else { throw JellyfinError.unreachable }
            let items = try list.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) }
            let page: [String: Any] = ["Items": items, "TotalRecordCount": items.count]
            return (200, try JSONSerialization.data(withJSONObject: page))
        }
        let bristol = SignedInServer(id: "bristol", name: "Bristol", client: JellyfinClient(
            baseURL: URL(string: "https://bristol.example.com")!,
            identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "t", userID: "alex",
            transport: transport))
        return await PageBuilder.files(of: seasons, in: show, on: bristol, page: page, here: { here })
    }

    @Test func aSeasonInTheSecondEntryIsFetched() async {
        let both = await files([1, 2])
        // The episode both have comes once; each keeps the ID of the show it is in.
        #expect(both?.map(\.id) == ["old-1", "old-2", "new-2"] && both?.map(\.seriesID) == ["old", "old", "new"])
        #expect(await files([2])?.map(\.id) == ["old-2", "new-2"])
        // Without a file in the first entry, it comes from the second.
        var entries = Self.entries
        entries["old"] = [Self.episode("old-1", 1, 1), Self.episode("old-2", 2, 1, file: false)]
        #expect(await files([2], from: entries)?.map(\.id) == ["new-1", "new-2"])
        // Half a season isn't fetched without a word.
        entries["new"] = nil
        #expect(await files([1, 2], from: entries) == nil)
    }

    @Test func whatIsHereIsLeftOutWhicheverEntryOrServerItCameFrom() async {
        #expect(await files([2], here: ["bristol/new-1"])?.map(\.id) == ["new-2"])
        let page = MergedItem(id: "episode", copies: [("bristol", "old-2"), ("leeds", "theirs")].map { server, id in
            ItemCopy(serverID: server, item: Self.episode(id, 2, 1))
        })
        #expect(await files([2], page: [page], here: ["leeds/theirs"])?.map(\.id) == ["new-2"])
        #expect(await files([2], here: ["bristol/old-2", "bristol/new-2"])?.isEmpty == true)
    }

    @Test func anEpisodeBothEntriesHaveIsCountedOnce() {
        let page = LibraryMerger.merge(["old", "new"].map { entry in
            Self.entries[entry]!.map { ItemCopy(serverID: "bristol", item: $0) }
        })
        #expect(DownloadRules.seasonPicks(page, serverID: "bristol", covered: []).map(\.episodes) == [1, 2])
    }
}
