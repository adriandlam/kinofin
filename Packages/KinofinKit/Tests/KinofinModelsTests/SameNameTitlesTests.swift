import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

/// Films of one name and year without an ID: a page holds what a grid shows as one title, and so does all that is done
/// from it. Marked on one page, both were watched; Delete and Play could take the other.
@MainActor @Suite struct SameNameTitlesTests {
    private func film(_ id: String, ids: [String: String]? = nil) -> BaseItem {
        var item = BaseItem(id: id, name: "Concert", serverID: "", type: .movie)
        (item.productionYear, item.providerIDs) = (2025, ids)
        return item
    }

    /// Its search finds every one of `films`, and each is there whole by its ID.
    private func server(_ id: String, _ films: [BaseItem]) -> (server: SignedInServer, state: StateServer) {
        let state = StateServer(id, films.map { MergedItem(serverID: id, item: $0) }) { request in
            if let film = films.first(where: { request.url?.path == "/Items/\($0.id)" }) {
                return (200, try JSONEncoder().encode(film))
            }
            let found = try films.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) }
            let page: [String: Any] = ["Items": found, "TotalRecordCount": found.count]
            return (200, try JSONSerialization.data(withJSONObject: page))
        }
        let client = JellyfinClient(
            baseURL: URL(string: "https://\(id).example.com")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"), token: "t", userID: "alex",
            transport: state.transport)
        return (SignedInServer(id: id, name: id, client: client), state)
    }

    @Test func aMarkOnOnePageLeavesTheOtherFilmOfThatNameAlone() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let bristol = server("bristol", [film("evening"), film("matinee")])
        let page = TitlePageModel(MergedItem(serverID: "bristol", item: film("matinee")))
        await page.load(servers: [bristol.server], down: [])
        #expect(page.merged.copies.map(\.item.id) == ["matinee"])

        let home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), fetch: { _ in [] })
        await home.replaceServers([bristol.server])
        await home.change(page.merged, played: true)
        #expect(bristol.state.marks == ["POST matinee"])
    }

    /// Two of them on another server: one is this title there, as in a grid. Sharing an ID, they are two files of one
    /// film.
    @Test func onlyAnIDMakesTwoOfOneServerCopiesOfOneTitle() async {
        func found(ids: [String: String]?) async -> [String] {
            let bristol = server("bristol", [film("mine", ids: ids)])
            let leeds = server("leeds", [film("first", ids: ids), film("second", ids: ids)])
            return await PageBuilder.details(
                MergedItem(serverID: "bristol", item: film("mine", ids: ids)), servers: [bristol.server, leeds.server],
                skipping: [], searchingHeld: true
            ).map(\.item.id)
        }
        #expect(await found(ids: nil) == ["mine", "first"])
        #expect(await found(ids: ["Tmdb": "7"]) == ["mine", "first", "second"])
    }
}
