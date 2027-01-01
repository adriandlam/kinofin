import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// Recently Added from what servers answer once a show has several new episodes (10.11.11 and 12.4, shortened): it
/// comes as the show, or from Jellyfin 12 as the season, dated when the server first saw that one.
@Suite struct RecentlyAddedTests {
    /// Harbour Lights has two new episodes, Night Ferry one. Quay Street, all watched, came a month before, and its
    /// server has gone through its folder afresh since.
    @Test(arguments: [10, 12]) func aShowStandsWhereItsNewestEpisodeDoes(jellyfin: Int) async throws {
        let isOld = jellyfin == 10
        let one = isOld ? #","ChildCount":0"# : ""
        let two = isOld ? #","ChildCount":2"# : ""
        let watched = #","UserData":{"PlaybackPositionTicks":0,"Played":true,"IsFavorite":false}"#
        let shows = [
            "lights": item("lights", "Harbour Lights", "Series", "06-01", newest: "12-23", two),
            "ferry": item("ferry", "Night Ferry", "Series", "06-01", newest: "12-10"),
            "quay": item("quay", "Quay Street", "Series", "12-20", newest: "11-20", two + watched),
        ]
        func season(_ show: String, _ day: String, _ rest: String = "") -> String {
            item("\(show)-2", "Season 2", "Season", day, newest: "none", #","SeriesId":"\#(show)""# + rest)
        }
        let latest = [
            "shows/false": [
                isOld ? shows["lights"]! : season("lights", "11-05"),
                item("e4", "Slack Water", "Episode", "12-10", #","SeriesId":"ferry""# + one),
            ],
            "shows/true": [isOld ? shows["quay"]! : season("quay", "12-20", watched)],
            "films/false": [item("tide", "Low Tide", "Movie", "12-15", one)],
            "films/true": [item("voyage", "The Long Voyage", "Movie", "12-01", one + watched)],
        ]
        let home = try await home(latest, shows: shows)
        #expect(home.recentShows.map(\.title) == ["Harbour Lights", "Night Ferry", "Quay Street"])
        let library = try #require(LibraryPresentation(snapshot: home, servers: [], down: []).recent)
        #expect(
            library.map(\.title) == ["Harbour Lights", "Low Tide", "Night Ferry", "The Long Voyage", "Quay Street"])
        // How many episodes are new is no number of seasons, and 0 for a film no empty collection, which has no tick.
        #expect(HomeHero(item: home.recentShows[0], servers: []).metadata == "2019")
        #expect(library.filter(\.watched).map(\.title) == ["The Long Voyage", "Quay Street"])
    }

    /// The watched ones go back as far as a full list of the others does, by the day each show's newest episode came.
    /// With Jellyfin 12, whose seasons don't say theirs, one watched long ago came back, and one watched today went with
    /// all that stood behind it. `seasons`: every show has several new episodes.
    @Test(arguments: [(10, false), (12, false), (12, true)])
    func theWatchedGoBackNoFurtherThanAFullList(jellyfin: Int, seasons: Bool) async throws {
        var shows: [String: String] = [:]
        func new(_ name: String, _ day: String, several: Bool) -> String {
            let show = item(name, name, "Series", "01-05", newest: day)
            let of = #","SeriesId":"\#(name)""#
            shows[name] = show
            guard several else { return item("\(name)-e", "Pilot", "Episode", day, of) }
            return jellyfin == 10 ? show : item("\(name)-s", "Season 1", "Season", "01-05", newest: "none", of)
        }
        // Twenty, back to the 10th.
        let unwatched = (10..<30).reversed().map { new("New \($0)", "12-\($0)", several: seasons) }
        let watched = [
            new("Today", "12-30", several: true), new("March", "03-03", several: seasons),
            new("Before Christmas", "12-20", several: true), new("February", "02-02", several: true),
        ]
        let full = try await home(["shows/false": unwatched, "shows/true": watched], shows: shows)
        let names = (10..<30).reversed().map { "New \($0)" }
        #expect(full.recentShows.count == 22 && full.recentShows.first?.title == "Today")
        #expect(full.recentShows.map(\.title).filter { !names.contains($0) } == ["Today", "Before Christmas"])
        // One short of a full list, it is all there is.
        let short = try await home(["shows/false": Array(unwatched.dropLast()), "shows/true": watched], shows: shows)
        #expect(short.recentShows.map(\.title).suffix(2) == ["March", "February"] && short.recentShows.count == 23)
    }

    /// Library went by the first server's copy: a film that server has had for a year was missing from what is new on
    /// the day it came to another, where Home had it first.
    @Test func aTitleIsAsNewAsItsNewestCopy() {
        func film(_ name: String, _ days: Double...) -> MergedItem {
            let copies = days.enumerated().map { server, day in
                var item = BaseItem(id: name, name: name, serverID: "s\(server)", type: .movie)
                item.dateCreated = Date(timeIntervalSince1970: day * 86_400)
                return ItemCopy(serverID: "s\(server)", item: item)
            }
            return MergedItem(id: name, copies: copies)
        }
        let home = HomeSnapshot(
            hero: [], continueWatching: [], nextUp: [],
            recentMovies: [film("Low Tide", 1, 365), film("Slack Water", 360)], recentShows: [], savedAt: .now)
        let shelf = LibraryPresentation(snapshot: home, servers: [], down: []).recent ?? []
        #expect(shelf.map(\.title) == ["Low Tide", "Slack Water"])
        let page = LibraryPresentation.recentItems(shelf, choice: GridChoice())
        #expect(page.map(\.title) == ["Low Tide", "Slack Water"])
        // Oldest first it is the older one: at the front either way, as where two servers' own lists are merged.
        let oldest = LibraryPresentation.recentItems(shelf, choice: GridChoice(ascending: true))
        #expect(oldest.map(\.title) == ["Low Tide", "Slack Water"])
    }

    /// Jellyfin 10.10 is late in noting a show's newest episode: the order of its list says the rest. A show it saw
    /// before there was an episode has the year 1, which would put it last. The day another show gives itself is no
    /// such word: with its newest episode watched, one from long ago is what put it here.
    @Test func aShowIsAtLeastAsNewAsWhatFollowsIt() async throws {
        let list = [
            item("behind", "Harbour Lights", "Series", "05-01", newest: "06-01"),
            item("e4", "Slack Water", "Episode", "12-10"),
            item("last", "Quay Street", "Series", "05-01", newest: "06-01"),
            item("none", "Night Ferry", "Series", "04-01", newest: "none"),
            item("watched", "The Weather House", "Series", "03-01", newest: "12-24"),
        ]
        let client = client { _, query in query["isPlayed"] == "true" ? [] : list }
        let days = try await client.latest(parentID: "shows", limit: 20).map(\.dateCreated)
        let expected = ["12-10", "12-10", "06-01", "04-01", "12-24"]
        #expect(days == expected.map { ISO8601DateFormatter().date(from: "2026-\($0)T10:00:00Z") })
    }

    /// Home from a server with a library "shows" and one "films": `latest` by library and whether it was watched, and
    /// `shows` by their IDs.
    private func home(_ latest: [String: [String]], shows: [String: String]) async throws -> HomeSnapshot {
        let client = client { path, query in
            switch path {
            case "/UserViews":
                [("shows", "tvshows"), ("films", "movies")].map { id, kind in
                    #"{"Id":"\#(id)","Name":"\#(id)","ServerId":"x","Type":"CollectionFolder","#
                        + #""CollectionType":"\#(kind)"}"#
                }
            case "/Items/Latest": latest["\(query["parentId"] ?? "")/\(query["isPlayed"] ?? "")"] ?? []
            default: (query["ids"] ?? "").split(separator: ",").compactMap { shows[String($0)] }
            }
        }
        var builder = HomeSnapshotBuilder()
        let answers = await HomeSnapshotBuilder.fetch([.init(id: "s1", client: client)])
        let combined = builder.combine(answers, servers: ["s1"], silent: [], previous: nil)
        return try #require(combined)
    }
    /// `answer`: what a list has, by its path and query.
    private func client(_ answer: @escaping @Sendable (String, [String: String]) -> [String]) -> JellyfinClient {
        JellyfinClient(
            baseURL: URL(string: "https://s1.example.com")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "t", userID: "alex",
            transport: FakeTransport { request in
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let path = request.url!.path
                let list = answer(path, Dictionary(query.map { ($0.name, $0.value ?? "") }) { $1 })
                let items = "[\(list.joined(separator: ","))]"
                // Latest is a bare list.
                let body = path == "/Items/Latest" ? items : #"{"Items":\#(items),"TotalRecordCount":\#(list.count)}"#
                return (200, Data(body.utf8))
            })
    }
    /// `newest`: when a show's newest episode came. A season has "none", which the server writes as the year 1.
    private func item(
        _ id: String, _ name: String, _ type: String, _ day: String, newest: String? = nil, _ rest: String = ""
    ) -> String {
        let last = newest.map { $0 == "none" ? "0001-01-01T00" : "2026-\($0)T10" }
        return #"{"Id":"\#(id)","Name":"\#(name)","ServerId":"x","Type":"\#(type)","ProductionYear":2019,"#
            + #""BackdropImageTags":["b"],"DateCreated":"2026-\#(day)T10:00:00.0000000Z""#
            + (last.map { #","DateLastMediaAdded":"\#($0):00:00.0000000Z""# } ?? "") + rest + "}"
    }
}
