import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

@MainActor @Suite struct SavedFavoriteTests {
    /// A favourite its server has, or will get, is in the download's own details, as a mark is: opened again with no
    /// server, the menu offered to add what had been added. One the server refuses isn't.
    @Test func aDownloadKeepsItsFavoriteForWhenNoServerAnswers() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        // Its server's clock is ahead, so it was played later than now: that says nothing about a favourite.
        let place = UserData(
            playbackPositionTicks: 600 * PlaybackClock.tick, lastPlayedDate: Date(timeIntervalSince1970: 4_000_000_000))
        var film = BaseItem(id: "film", name: "The Long Voyage", serverID: "s1", type: .movie)
        film.mediaSources = [MediaSource(id: "film", container: "mkv", size: 1)]
        film.userData = place
        let store = DownloadStore(root: folder.appending(path: "Downloads"), freeSpace: { 112_000_000_000 })
        func downloads() -> TouchDownloads {
            TouchDownloads(
                store: store, defaults: testDefaults(suiteName: "saved-favorite-\(UUID())")!, configuration: .ephemeral,
                keychain: FakeKeychain())
        }
        let held = downloads()
        held.add(items: [film], serverID: "s1")

        // 204 takes it, 503 is a server that is away and 403 one that refuses.
        let says = Locked(204)
        let transport = FakeTransport { request in
            if request.url!.path.hasPrefix("/UserFavoriteItems/") { return (says.value, Data()) }
            return (200, Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8))
        }
        let home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), fetch: { _ in [] })
        // As the app sets it up.
        home.onChangeSaved = { held.saveChange(server: $0, itemID: $1, $2, includesEpisodes: $3, at: $4) }
        await home.replaceServers([
            SignedInServer(
                id: "s1", name: "Bristol",
                client: JellyfinClient(
                    baseURL: URL(string: "https://bristol.example.com")!,
                    identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"), token: "token", userID: "alex",
                    transport: transport))
        ])
        /// What the next launch knows of it with no server.
        func reopened() -> UserData? {
            let later = downloads()
            return later.downloads.first.flatMap(later.item)?.userData
        }
        let title = MergedItem(id: "film", copies: [ItemCopy(serverID: "s1", item: film)])
        for (status, on) in [(204, true), (204, false), (503, true), (503, false)] {
            says.value = status
            await home.change(title, favorite: on)
            #expect(reopened()?.isFavorite == on && held.downloads.first.flatMap(held.item)?.userData?.isFavorite == on)
        }
        #expect(home.pendingTitleChanges().map(\.kind) == [.favorite(false)])
        #expect(
            reopened()?.playbackPositionTicks == place.playbackPositionTicks
                && reopened()?.lastPlayedDate == place.lastPlayedDate)
        says.value = 403
        await home.change(title, favorite: true)
        #expect(reopened()?.isFavorite == false)
    }
}
