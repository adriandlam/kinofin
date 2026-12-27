import KinofinKit
import KinofinModels
import Testing

private func episode(_ season: Int, _ number: Int, played: Bool = false) -> BaseItem {
    var item = BaseItem(id: "s\(season)e\(number)", name: "E\(number)", serverID: "s1", type: "Episode")
    (item.parentIndexNumber, item.indexNumber) = (season, number)
    item.userData = UserData(played: played)
    return item
}

@Test func spoilersAfterNext() {
    let (e6, e7, e8) = (episode(4, 6, played: true), episode(4, 7), episode(4, 8))
    #expect(Spoilers.hidden(e8, next: e7, on: true))
    #expect(Spoilers.hidden(episode(5, 1), next: e7, on: true))
    #expect(!Spoilers.hidden(e7, next: e7, on: true))
    #expect(!Spoilers.hidden(e6, next: e7, on: true))
    // Already watched further on: nothing left to spoil.
    #expect(!Spoilers.hidden(episode(4, 9, played: true), next: e7, on: true))
    var begun = e8
    begun.userData?.playbackPositionTicks = 600_000_000
    #expect(!Spoilers.hidden(begun, next: e7, on: true))
    #expect(!Spoilers.hidden(e8, next: e7, on: false))
    #expect(!Spoilers.hidden(e8, next: nil, on: true))
}

@Test func spoilerSynopsis() {
    #expect(Spoilers.synopsis(for: episode(4, 8), next: episode(4, 7)) == "Synopsis hidden until you watch E7")
    #expect(Spoilers.synopsis(for: episode(5, 1), next: episode(4, 7)) == "Synopsis hidden until you watch S4, E7")
}

private func merged(_ item: BaseItem) -> MergedItem { MergedItem(id: item.id, copies: [ItemCopy(serverID: "s1", item: item)]) }

/// What to watch first: the episode before it, over a season's end and a gap; for a special the last of the seasons.
@Test func aHiddenEpisodeNamesTheOneBeforeIt() {
    let show = [episode(0, 1), episode(1, 1, played: true), episode(1, 2), episode(1, 3), episode(1, 5), episode(2, 1)].map(merged)
    let gate = Spoilers.gates(next: show[2], in: show.reversed())
    #expect(show.map { gate($0)?.id } == ["s2e1", nil, nil, "s1e2", "s1e3", "s1e5"])
    // Watched out of order, the one before holds nothing back.
    let skipped = [episode(1, 1), episode(1, 2, played: true), episode(1, 3)].map(merged)
    #expect(Spoilers.gates(next: skipped[0], in: skipped)(skipped[2]) == nil)
    #expect(Spoilers.gates(next: nil, in: show)(show[5]) == nil)
}

/// Each show's own next episode, on whichever server it is.
@Test func aLooseListJudgesEachShowByItsOwn() {
    func of(_ show: String, _ item: BaseItem) -> MergedItem {
        var item = item
        item.seriesID = show
        return MergedItem(id: show + item.id, copies: [ItemCopy(serverID: "s1", item: item)])
    }
    let list = [of("a", episode(1, 3)), of("a", episode(1, 1, played: true)), of("a", episode(1, 2)), of("b", episode(2, 1))]
    let next = Spoilers.next(among: list)
    #expect(list.map { next($0)?.id } == ["s1e2", "s1e2", "s1e2", "s2e1"])
    #expect(next(merged(episode(1, 1))) == nil)
}

/// Searched once for every episode, a show or playlist this long took minutes here and froze its page on an iPhone.
@Test(.timeLimit(.minutes(1))) func aVeryLongShowIsGoneThroughOnce() {
    let show = (1...6_000).map { number in
        var item = episode(1, number)
        item.seriesID = "long"
        return merged(item)
    }
    let gate = Spoilers.gates(next: show[0], in: show)
    #expect(show.compactMap { gate($0) }.count == 5_999)
    let next = Spoilers.next(among: show)
    #expect(show.allSatisfy { next($0)?.id == "s1e1" })
}
