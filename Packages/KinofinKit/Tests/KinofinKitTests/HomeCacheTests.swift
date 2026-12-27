import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit

@Test func homeRoundTrip() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let cache = HomeCache(file: folder.appending(path: "Kinofin/home.json"))
    var movie = BaseItem(id: "m1", name: "The Long Voyage", serverID: "s1", type: "Movie")
    movie.dateCreated = Date(timeIntervalSince1970: 1_796_072_651)
    let item = MergedItem(id: "tmdb:1", copies: [ItemCopy(serverID: "s1", item: movie)])
    let snapshot = HomeSnapshot(
        hero: [item], continueWatching: [], nextUp: [], recentMovies: [item], recentShows: [],
        savedAt: Date(timeIntervalSince1970: 1_796_000_000))
    cache.save(snapshot)
    #expect(cache.load() == snapshot)
}

@Test func corruptHomeIsNil() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "home.json")
    try Data("garbage".utf8).write(to: file)
    #expect(HomeCache(file: file).load() == nil)
    #expect(HomeCache(file: folder.appending(path: "missing.json")).load() == nil)
}

/// The grids' lists live beside Home's, in their own folder: kept between launches, gone with the library on the last
/// sign-out, and a list still being written after that is not written at all.
@Test func listsRoundTripAndClearRemovesThem() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let cache = HomeCache(file: folder.appending(path: "Kinofin/home.json"))
    cache.saveList(["a", "b"], as: "movies")
    #expect(cache.loadList("movies", as: [String].self) == nil, "a list was saved with no lists folder")
    cache.makeListsFolder()
    cache.saveList(["a", "b"], as: "movies")
    #expect(cache.loadList("movies", as: [String].self) == ["a", "b"])
    try Data().write(to: cache.folder.appending(path: "state-queue.json"))
    cache.clear()
    #expect(cache.loadList("movies", as: [String].self) == nil)
    cache.saveList(["c"], as: "movies")
    #expect(cache.loadList("movies", as: [String].self) == nil)
    #expect(FileManager.default.fileExists(atPath: cache.folder.appending(path: "state-queue.json").path))
}
