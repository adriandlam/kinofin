import Foundation
import KinofinKit
import KinofinModels
import Testing

@testable import KinofinUI

private func copy(_ server: String, _ height: Int) -> PlayableCopy {
    PlayableCopy(
        serverID: server, serverName: server == "s1" ? "home" : "edinburgh", itemID: "m-\(server)",
        source: MediaSource(id: "ms-\(server)", container: "mkv", supportsDirectPlay: true, mediaStreams: [MediaStream(type: "Video", index: 0, width: height * 16 / 9, height: height)]))
}

private func merged(_ type: String, position: Int64 = 0) -> MergedItem {
    var item = BaseItem(id: "m1", name: "The Long Voyage", serverID: "s1", type: ItemKind(rawValue: type))
    item.userData = UserData(playbackPositionTicks: position)
    return MergedItem(id: "m1", copies: [ItemCopy(serverID: "s1", item: item)])
}

/// The Title menu's and a right-click's: nothing about a file, a page or having watched it.
@Test func aChannelsMenu() {
    func menu(omit: Set<ItemMenuEntry>) -> [[ItemMenuEntry]] {
        ItemMenuRule.entries(for: merged("TvChannel"), copies: [], hasTrailer: false, omit: omit, watchlisted: false)
    }
    #expect(menu(omit: []) == [[.play], [.addFavorite]])
    // Its server is away: nothing starts it.
    #expect(menu(omit: ItemMenu.plays) == [[.addFavorite]])
}

/// The page's ⋯ leaves out what its Play and heart already do.
@Test func ellipsisOmitsButtons() {
    let copies = [copy("s1", 1080), copy("s2", 2160)]
    let menu = ItemMenuRule.entries(for: merged("Movie", position: 600_000_000), copies: copies, hasTrailer: true, omit: ItemMenu.pageButtons)
    #expect(menu == [[.playFromBeginning, .trailer, .openWith], [.markWatched, .addToPlaylist], [.getInfo, .openInJellyfin]])
}
