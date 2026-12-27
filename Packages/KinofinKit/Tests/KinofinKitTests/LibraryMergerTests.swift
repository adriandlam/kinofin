import Foundation
import Testing

@testable import KinofinKit

private func item(
    _ id: String, server: String, name: String = "The Long Voyage", year: Int? = 2026, ids: [String: String]? = nil,
    played: Bool = false, position: Int64 = 0, lastPlayed: Date? = nil, favorite: Bool = false
) -> ItemCopy {
    var i = BaseItem(id: id, name: name, serverID: server, type: "Movie")
    i.productionYear = year
    i.providerIDs = ids
    i.userData = UserData(playbackPositionTicks: position, played: played, isFavorite: favorite, lastPlayedDate: lastPlayed)
    return ItemCopy(serverID: server, item: i)
}

private let minute: Int64 = 600_000_000

@Test func mergesByTMDB() {
    let merged = LibraryMerger.merge([
        [item("a", server: "s1", ids: ["Tmdb": "603"])], [item("b", server: "s2", ids: ["tmdb": "603"])],
    ])
    #expect(merged.count == 1)
    #expect(merged[0].id == "tmdb:603" && merged[0].copies.map(\.serverID) == ["s1", "s2"])
    #expect(merged[0].title == "The Long Voyage" && merged[0].year == 2026)
}

@Test func keyOrder() {
    #expect(LibraryMerger.key(for: item("a", server: "s", ids: ["Imdb": "tt1", "Tmdb": "5", "Tvdb": "9"]).item) == "tmdb:5")
    #expect(LibraryMerger.key(for: item("a", server: "s", ids: ["Imdb": "tt1", "Tvdb": "9"]).item) == "imdb:tt1")
    #expect(LibraryMerger.key(for: item("a", server: "s", ids: ["Tvdb": "9"]).item) == "tvdb:9")
    #expect(LibraryMerger.key(for: item("a", server: "s", name: "Dune", year: 2021).item) == "title:dune|2021")
    #expect(LibraryMerger.key(for: item("a", server: "s", ids: ["Tmdb": ""]).item) == "title:the long voyage|2026")
}

@Test func remakesStayApart() {
    let merged = LibraryMerger.merge([
        [item("a", server: "s1", name: "Dune", year: 1984)], [item("b", server: "s2", name: "Dune", year: 2021)],
    ])
    #expect(merged.count == 2)
}

@Test func noIDNoYearNeverMerges() {
    let a = item("a", server: "s1", name: "Home Video", year: nil)
    let b = item("b", server: "s2", name: "Home Video", year: nil)
    #expect(LibraryMerger.key(for: a.item) == nil)
    let merged = LibraryMerger.merge([[a], [b]])
    #expect(merged.map(\.id) == ["s1:a", "s2:b"])
}

@Test func watchedIfAnyCopy() {
    let merged = LibraryMerger.merge([
        [item("a", server: "s1", ids: ["Tmdb": "1"])], [item("b", server: "s2", ids: ["Tmdb": "1"], played: true)],
    ])
    #expect(merged[0].isPlayed)
    #expect(!merged[0].isFavorite)
}

/// Jellyfin 12 keeps a title watched while it is seen again; the ones before took the mark off as it began.
@Test(arguments: [true, false]) func aTitleStartedAgainIsUnderWayUntilItsPlaceIsGone(kept: Bool) throws {
    let json = #"{"PlaybackPositionTicks":2400000000,"Played":\#(kept),"IsFavorite":false,"LastPlayedDate":"2026-12-22T15:20:49.74256Z"}"#
    var data = try JellyfinJSON.decoder.decode(UserData.self, from: Data(json.utf8))
    var film = BaseItem(id: "a", name: "The Long Voyage", serverID: "s1", type: "Movie")
    film.userData = data
    let again = MergedItem(id: "a", copies: [ItemCopy(serverID: "s1", item: film)])
    #expect(!data.played && !again.isPlayed && again.resumeTicks == 4 * minute)
    data.playbackPositionTicks = 0
    #expect(data.played == kept)
    data.playbackPositionTicks = 4 * minute
    data.played = true
    #expect(data.played && data.playbackPositionTicks == 0)
}

/// Watched on one server and started again on the other: the newest play says which it is.
@Test func aTitleStartedAgainOnAnotherServerIsUnderWay() {
    let early = Date(timeIntervalSince1970: 1_793_500_000)
    let late = Date(timeIntervalSince1970: 1_795_000_000)
    func title(watched: Date, started: Date) -> MergedItem {
        LibraryMerger.merge([
            [item("a", server: "s1", ids: ["Tmdb": "1"], played: true, lastPlayed: watched)],
            [item("b", server: "s2", ids: ["Tmdb": "1"], position: 40 * minute, lastPlayed: started)],
        ])[0]
    }
    #expect(!title(watched: early, started: late).isPlayed && title(watched: early, started: late).resumeTicks == 40 * minute)
    #expect(title(watched: late, started: early).isPlayed)
}

@Test func resumeUsesLatestPlayed() {
    let early = Date(timeIntervalSince1970: 1_793_500_000)
    let late = Date(timeIntervalSince1970: 1_795_000_000)
    let merged = LibraryMerger.merge([
        [item("a", server: "s1", ids: ["Tmdb": "1"], position: 10 * minute, lastPlayed: early)],
        [item("b", server: "s2", ids: ["Tmdb": "1"], position: 40 * minute, lastPlayed: late)],
    ])
    #expect(merged[0].resumeTicks == 40 * minute)
    let none = LibraryMerger.merge([[item("c", server: "s1", ids: ["Tmdb": "2"])]])
    #expect(none[0].resumeTicks == nil)
}

@Test func aCopyFinishedAfterAnOlderPartWayOneResumesNothing() {
    let early = Date(timeIntervalSince1970: 1_793_500_000)
    let late = Date(timeIntervalSince1970: 1_795_000_000)
    let merged = LibraryMerger.merge([
        [item("a", server: "s1", ids: ["Tmdb": "1"], position: 10 * minute, lastPlayed: early)],
        [item("b", server: "s2", ids: ["Tmdb": "1"], played: true, lastPlayed: late)],
    ])[0]
    #expect(merged.resumeTicks == nil)
    // Undated: a copy never played doesn't hide another's resume point, whichever comes first.
    let undated = LibraryMerger.merge([[item("c", server: "s1", ids: ["Tmdb": "2"])], [item("d", server: "s2", ids: ["Tmdb": "2"], position: 5 * minute)]])[0]
    #expect(undated.resumeTicks == 5 * minute)
}

@Test func oneServersItemInTwoListsIsOneCopy() {
    let lists = [[item("a", server: "s1", ids: ["Tmdb": "1"])], [item("a", server: "s1", ids: ["Tmdb": "1"]), item("b", server: "s2", ids: ["Tmdb": "1"])]]
    #expect(LibraryMerger.merge(lists)[0].copies.map(\.serverID) == ["s1", "s2"])
    // Without a key of its own: still one entry, one copy.
    let bare = [[item("x", server: "s1", year: nil)], [item("x", server: "s1", year: nil)]]
    #expect(LibraryMerger.merge(bare).map(\.copies.count) == [1])
}

@Test func keepsFirstAppearanceOrder() {
    let merged = LibraryMerger.merge([
        [item("a", server: "s1", ids: ["Tmdb": "1"]), item("b", server: "s1", ids: ["Tmdb": "2"])],
        [item("c", server: "s2", ids: ["Tmdb": "3"]), item("d", server: "s2", ids: ["Tmdb": "1"])],
    ])
    #expect(merged.map(\.id) == ["tmdb:1", "tmdb:2", "tmdb:3"])
    #expect(merged[0].representative.id == "a")
}

@Test func mergedItemRoundTrips() throws {
    let merged = LibraryMerger.merge([[item("a", server: "s1", ids: ["Tmdb": "1"], lastPlayed: Date(timeIntervalSince1970: 1_795_000_000))]])
    let data = try JellyfinJSON.encoder.encode(merged)
    #expect(try JellyfinJSON.decoder.decode([MergedItem].self, from: data) == merged)
}

@Test func showAndMovieWithOneNumberStayApart() {
    var show = BaseItem(id: "s", name: "Harbour Lights", serverID: "s1", type: "Series")
    show.providerIDs = ["Tmdb": "7"]
    var movie = BaseItem(id: "m", name: "Harbour Lights", serverID: "s1", type: "Movie")
    movie.providerIDs = ["Tmdb": "7"]
    let merged = LibraryMerger.merge([[ItemCopy(serverID: "s1", item: show), ItemCopy(serverID: "s1", item: movie)]])
    #expect(merged.map(\.id) == ["series/tmdb:7", "tmdb:7"])
}

@Test func episodesMergeByShowAndNumber() {
    func episode(_ id: String, server: String) -> ItemCopy {
        var e = BaseItem(id: id, name: "The Second Tide", serverID: server, type: "Episode")
        e.seriesName = "Harbour Lights"
        e.parentIndexNumber = 1
        e.indexNumber = 2
        return ItemCopy(serverID: server, item: e)
    }
    #expect(LibraryMerger.key(for: episode("e", server: "s1").item) == "episode:harbour lights|1|2")
    let merged = LibraryMerger.merge([[episode("a", server: "s1")], [episode("b", server: "s2")]])
    #expect(merged.count == 1 && merged[0].copies.count == 2)
}

/// One server reads TMDB, another TheTVDB or an older Jellyfin: they can have any one of the IDs in common, and the
/// title was listed twice unless it was the first each had.
@Test func anyIDInCommonMakesOneTitle() {
    let film = item("a", server: "s1", ids: ["Tmdb": "603", "Imdb": "tt0133093"])
    let same = item("b", server: "s2", name: "Die lange Reise", year: 2027, ids: ["Imdb": "tt0133093"])
    #expect(LibraryMerger.merge([[film], [same]]).map(\.copies.count) == [2])
    // The better ID names it, whichever server is first.
    #expect(LibraryMerger.merge([[film], [same]]).map(\.id) == ["tmdb:603"] && LibraryMerger.merge([[same], [film]]).map(\.id) == ["tmdb:603"])
    // Through a third server's copy, which has both.
    let bridge = item("c", server: "s3", ids: ["Imdb": "tt0133093", "Tvdb": "9"])
    let last = item("d", server: "s4", ids: ["Tvdb": "9"])
    #expect(LibraryMerger.merge([[film], [bridge], [last]]).map(\.copies.count) == [3])
}

/// A wrong merge plays and marks the wrong title, so what an ID tells apart stays apart.
@Test func anIDInCommonNeverJoinsWhatAnotherTellsApart() {
    func count(_ a: ItemCopy, _ b: ItemCopy) -> Int { LibraryMerger.merge([[a], [b]]).count }
    // TMDB has a mini-series and the series after it; TheTVDB has one entry for both.
    #expect(count(item("a", server: "s1", ids: ["Tmdb": "1", "Tvdb": "9"]), item("b", server: "s2", ids: ["Tmdb": "2", "Tvdb": "9"])) == 2)
    // A two-part episode is one number on IMDb and two on TheTVDB: each part finds its own.
    func part(_ id: String, server: String, ids: [String: String]) -> ItemCopy {
        var e = BaseItem(id: id, name: id, serverID: server, type: "Episode")
        e.providerIDs = ids
        return ItemCopy(serverID: server, item: e)
    }
    let new = [part("1", server: "s1", ids: ["Tmdb": "1", "Imdb": "tt1", "Tvdb": "10"]), part("2", server: "s1", ids: ["Tmdb": "2", "Imdb": "tt1", "Tvdb": "11"])]
    let old = [part("3", server: "s2", ids: ["Imdb": "tt1", "Tvdb": "10"]), part("4", server: "s2", ids: ["Imdb": "tt1", "Tvdb": "11"])]
    #expect(LibraryMerger.merge([new, old]).map { $0.copies.map(\.item.id) } == [["1", "3"], ["2", "4"]])
    // Two films of one name and year, each server with an ID the other hasn't: nothing says they are one.
    #expect(count(item("a", server: "s1", ids: ["Tmdb": "1"]), item("b", server: "s2", ids: ["Tvdb": "9"])) == 2)
    #expect(count(item("a", server: "s1", ids: ["Tmdb": "1"]), item("b", server: "s2")) == 2)
}

/// Jellyfin 12.2 gives an episode a TMDB ID, 10.11 doesn't, and one its season lists on both was two rows. With no ID in
/// common it goes by show, season and number, and by the day it aired: two shows can have one name.
@Test func anEpisodeWithNoIDInCommonGoesByItsNumberAndTheDayItAired() {
    let aired = Date(timeIntervalSince1970: 1_704_240_000)
    func episode(_ id: String, server: String, ids: [String: String]?, aired: Date?) -> ItemCopy {
        var e = BaseItem(id: id, name: "Episode 1", serverID: server, type: "Episode")
        (e.seriesName, e.parentIndexNumber, e.indexNumber) = ("Harbour Lights", 2, 1)
        (e.providerIDs, e.premiereDate) = (ids, aired)
        return ItemCopy(serverID: server, item: e)
    }
    func count(_ a: ItemCopy, _ b: ItemCopy) -> Int { LibraryMerger.merge([[a], [b]]).count }
    let new = episode("a", server: "s1", ids: ["Tmdb": "5"], aired: aired)
    #expect(count(new, episode("b", server: "s2", ids: nil, aired: aired)) == 1)
    // Another server's midnight.
    #expect(count(new, episode("b", server: "s2", ids: ["Tvdb": "7"], aired: aired.addingTimeInterval(-10 * 3600))) == 1)
    // The other country's show of that name, nine days later; and one that doesn't say when.
    #expect(count(new, episode("b", server: "s2", ids: ["Tvdb": "8"], aired: aired.addingTimeInterval(9 * 86_400))) == 2)
    #expect(count(episode("a", server: "s1", ids: nil, aired: aired), episode("b", server: "s2", ids: nil, aired: aired.addingTimeInterval(9 * 86_400))) == 2)
    #expect(count(new, episode("b", server: "s2", ids: ["Tvdb": "8"], aired: nil)) == 2)
    // On one server they are two shows, whatever they share.
    #expect(count(new, episode("b", server: "s1", ids: nil, aired: aired)) == 2)
}
