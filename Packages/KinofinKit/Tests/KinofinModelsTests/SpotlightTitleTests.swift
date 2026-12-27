import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

private func spotlightMovie(_ id: String, server: String = "server") -> MergedItem {
    var movie = BaseItem(id: id, name: "  Low Tide  ", serverID: server, type: "Movie")
    movie.overview = "First line.\n\nSecond line.\nThird line."
    movie.productionYear = 2025
    movie.providerIDs = ["Tmdb": id]
    return MergedItem(id: id, copies: [ItemCopy(serverID: server, item: movie)])
}

@Test func spotlightTitlesAreCappedAndTheirRoutesAreBoundToTheCurrentUser() throws {
    let users = ["server": "morgan", "other": "morgan"]
    let main = spotlightMovie("one/?")
    let duplicate = spotlightMovie("one/?", server: "other")
    let entries = SpotlightTitle.entries([[main, duplicate], (0...SpotlightTitle.cap).map { spotlightMovie(String($0)) }], users: users)
    #expect(entries.count == 2_500)
    #expect(entries.filter { $0.copy.item.id == "one/?" }.count == 1)
    let entry = try #require(entries.first)
    #expect(entry.title == "Low Tide" && entry.year == 2025 && entry.kind == "Movie")
    #expect(entry.overview == "First line. Second line.")
    #expect(SpotlightTitle.link(for: entry.id, users: users)?.itemID == "one/?")
    #expect(SpotlightTitle.link(for: entry.id, users: ["server": "someone else"]) == nil)
}

/// A phone's index holds what earlier builds put there: what a title is found by reads as it did, whatever copies are
/// compared by.
@Test func whatAnEarlierBuildIndexedStillOpensItsTitle() throws {
    let users = ["server": "morgan"], earlier = "kinofin://item/server/one%2F%3F?user=morgan"
    #expect(SpotlightTitle.entries([[spotlightMovie("one/?")]], users: users).map(\.id) == [earlier])
    let link = try #require(SpotlightTitle.link(for: earlier, users: users))
    #expect(link == KinofinLink(action: .open, serverID: "server", itemID: "one/?"))
}

@Test func aFreshCompleteLibraryRefreshRemovesOldCopiesFromOtherSearchSources() {
    let deleted = spotlightMovie("deleted")
    let kept = spotlightMovie("kept")
    let coverage = ["Movie": Set([SpotlightTitle.copyID(kept.copies[0])])]
    let entries = SpotlightTitle.entries([[deleted, kept]], users: ["server": "morgan"], inventory: coverage)
    #expect(entries.map { $0.copy.item.id } == ["kept"])
    #expect(SpotlightTitle.entries([[kept]], users: [:]).isEmpty)
    #expect(SpotlightTitle.entries([[kept]], users: ["server": "morgan"], inventory: ["Movie": []],
        local: [deleted]).map { $0.copy.item.id } == ["deleted"])
}

/// Hidden in Settings, a library's titles leave the iPhone's own search too. One that was downloaded went on standing
/// there with its name and picture.
@Test func aHiddenLibrarysTitlesLeaveSystemSearchDownloadedOrNot() throws {
    let library = LibraryID(server: "server", item: "private")
    let visibility = LibraryVisibility(hidden: [library], members: [library: ["hidden"]])
    let titles = [spotlightMovie("hidden"), spotlightMovie("shown")]
    for (lists, local) in [([titles], []), ([], titles), ([titles], titles)] {
        let entries = SpotlightTitle.entries(lists, users: ["server": "morgan"], local: local, visibility: visibility)
        #expect(entries.map { $0.copy.item.id } == ["shown"])
    }
    // Nor does Siri name them: the search it does on the servers is the iPhone's, which these tests don't build.
    let line = try lines(in: "../../Sources/KinofinTouch", skipping: nil) {
        $0.contains("remote.shown(LibraryMerger.merge(copies))")
    }
    #expect(line.count == 1)
}

@Test func aDownloadWhoseIDsChangedSinceIsIndexedOnce() {
    let frozen = spotlightMovie("same")
    var renamed = frozen.copies[0].item
    renamed.providerIDs = ["Tmdb": "changed"]
    let live = MergedItem(id: "same", copies: [ItemCopy(serverID: "server", item: renamed)])
    let entries = SpotlightTitle.entries([[live]], users: ["server": "morgan"], local: [frozen])
    #expect(entries.count == 1)
    #expect(Set(entries.map(\.id)).count == entries.count)
}

/// Every launch emptied the iPhone's search and gave it the whole library again: seconds of work, for what it had held.
@Test func theNextLaunchSendsOnlyWhatChangedSince() throws {
    let folder = try scratchFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "search.json"), day: TimeInterval = 86_400
    let start = Date(timeIntervalSince1970: 1_800_000_000), users = ["server": "morgan"]
    func entries(_ items: [MergedItem]) -> [SpotlightTitle] { SpotlightTitle.entries([items], users: users) }
    let all = entries(["a", "b", "c"].map { spotlightMovie($0) })
    var indexed = SpotlightIndexed(scope: ["server/morgan"], now: start)
    #expect(indexed.changes(to: all, whole: true, covers: false).wanted == all)
    for entry in all { indexed.sent(entry, cover: entry.id != all[2].id) }
    indexed.token = "one"
    indexed.save(in: file)

    func left(_ token: String? = "one", scope: [String] = ["server/morgan"], after: TimeInterval = 60)
        -> SpotlightIndexed?
    {
        SpotlightIndexed.left(in: file, token: token.map { Data($0.utf8) }, scope: scope, now: start + after)
    }
    let next = try #require(left())
    #expect(next == indexed && !next.looksForCovers(now: start + 60) && next.looksForCovers(now: start + 2 * day))
    let same = next.changes(to: all, whole: true, covers: false)
    #expect(same.gone.isEmpty && same.wanted.isEmpty)

    // One film's words changed, one is gone, one is new. Home's titles alone, right after the launch, take none out.
    var film = spotlightMovie("a").copies[0].item
    film.overview = "Another line."
    let changed = entries([
        MergedItem(id: "a", copies: [ItemCopy(serverID: "server", item: film)]), spotlightMovie("b"),
        spotlightMovie("d"),
    ])
    let now = next.changes(to: changed, whole: true, covers: false)
    #expect(now.wanted.map(\.copy.item.id) == ["a", "d"] && now.gone == [all[2].id])
    #expect(next.changes(to: changed, whole: false, covers: false).gone.isEmpty)
    // Its cover hadn't come: looked for again, and not sent without.
    #expect(next.changes(to: all, whole: true, covers: true).wanted.map(\.copy.item.id) == ["c"])
    #expect(
        next.needs(all[2], cover: true) && !next.needs(all[2], cover: false) && next.needs(changed[0], cover: false))

    // All is sent again: the system emptied its index, the app ended half way, other people, a week later.
    #expect(
        left(nil) == nil && left("two") == nil && left(scope: ["server/robin"]) == nil && left(after: 8 * day) == nil)
    #expect(left(after: -day) == nil)
}
