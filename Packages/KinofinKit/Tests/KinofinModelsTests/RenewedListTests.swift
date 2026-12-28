import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit
@testable import KinofinModels

/// A server with films, which answers what a list asks and what `JellyfinClient.renewed` asks as Jellyfin 10.11 and 12.4
/// do (compared with both, 2026-12-26).
private final class Films: Sendable {
    let films: Locked<[BaseItem]>
    let saved = Locked<[String: Date]>([:])
    let limits = Locked<[Int]>([])
    let wholes = Locked(0)
    /// How often the whole list was asked for: its first page. The rest are its other pages and the small questions.
    var whole: Int { wholes.value }
    /// It gives no answer.
    let isSilent = Locked(false)

    init(_ count: Int) {
        films = Locked(
            (0..<count).map { n in
                var film = BaseItem(id: "film-\(n)", name: "Film \(n)", serverID: "s1", type: .movie)
                film.dateCreated = Date(timeIntervalSince1970: Double(1_700_000_000 - n * 60))
                film.userData = UserData(
                    played: n % 3 == 0, isFavorite: n % 50 == 0, lastPlayedDate: n % 3 == 0 ? film.dateCreated : nil)
                return film
            })
    }

    func change(_ n: Int, _ change: (inout BaseItem) -> Void) { change(&films.value[n]) }

    var server: SignedInServer { server("s1") }
    func server(_ id: String) -> SignedInServer {
        let transport = FakeTransport { [self] request in
            let q = Dictionary(
                (URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []).map {
                    ($0.name, $0.value ?? "")
                },
                uniquingKeysWith: { a, _ in a })
            var list = films.value
            switch q["filters"] {
            case "IsUnplayed": list = list.filter { $0.userData?.marked != true }
            case "IsResumable": list = list.filter { ($0.userData?.playbackPositionTicks ?? 0) > 0 }
            case "IsFavorite": list = list.filter { $0.userData?.isFavorite == true }
            default: break
            }
            if let since = q["minDateLastSaved"].flatMap({ try? Date($0, strategy: .iso8601) }) {
                let saved = saved.value
                list = list.filter { saved[$0.id].map { $0 >= since } ?? false }
            }
            if q["sortBy"] == "DatePlayed" {
                list.sort {
                    ($0.userData?.lastPlayedDate ?? .distantPast) > ($1.userData?.lastPlayedDate ?? .distantPast)
                }
            } else {
                list.sort { $0.dateCreated! > $1.dateCreated! }
            }
            let limit = Int(q["limit"]!)!
            let start = Int(q["startIndex"]!)!
            limits.value.append(limit)
            // The questions for what was saved and for the hearts come with a page's limit too.
            if start == 0, limit == 200, q["minDateLastSaved"] == nil, q["filters"] == nil { wholes.value += 1 }
            if isSilent.value { throw JellyfinError.unreachable }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let items = try list.dropFirst(start).prefix(limit).map {
                try JSONSerialization.jsonObject(with: encoder.encode($0))
            }
            return (200, try JSONSerialization.data(withJSONObject: ["Items": items, "TotalRecordCount": list.count]))
        }
        return SignedInServer(
            id: id, name: id == "s1" ? "Bristol" : "Edinburgh",
            client: JellyfinClient(
                baseURL: URL(string: "https://\(id).example.com")!,
                identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"),
                token: "t", userID: "alex", transport: transport))
    }
}

@MainActor @Suite struct RenewedListTests {
    private let cache = Self.emptyCache()
    private let clock = Locked(Date(timeIntervalSince1970: 1_800_000_000))

    private static func emptyCache() -> HomeCache {
        HomeCache(
            file: FileManager.default.temporaryDirectory.appending(path: "renewed-\(UUID().uuidString)/home.json"))
    }
    /// `cache`: another's than the test's own begins with no list, whatever a grid before it has saved by then.
    private func grid(_ cache: HomeCache? = nil) -> LibraryGridModel {
        LibraryGridModel(
            kind: .movies, defaults: testDefaults(suiteName: "renewed-\(UUID().uuidString)")!,
            cache: cache ?? self.cache,
            now: { [clock] in clock.value })
    }
    private func film(_ n: Int, in grid: LibraryGridModel) -> BaseItem? {
        grid.all.first { $0.representative.id == "film-\(n)" }?.representative
    }

    /// Every visit more than five minutes after the last one fetched all of Movies again: 98 questions and 18 seconds for
    /// 19,508 films, for what is nearly always nothing.
    @Test func aLaterVisitAsksOnlyForWhatHasChanged() async throws {
        let films = Films(900)
        let server = films.server
        let grid = grid()
        await grid.load(servers: [server], failing: [])
        #expect(grid.all.count == 900 && films.whole == 1)

        clock.value += 600
        let shown = grid.all
        let asked = films.limits.value.count
        await grid.load(servers: [server], failing: [])
        #expect(films.whole == 1 && films.limits.value.count == asked + 5 && grid.all == shown)

        // On other devices meanwhile: one watched, one left part way, a heart given and one taken, a new film, a new name.
        clock.value += 600
        let now = clock.value
        films.change(700) { $0.userData = UserData(played: true, lastPlayedDate: now) }
        films.change(701) { $0.userData = UserData(playbackPositionTicks: 9, lastPlayedDate: now) }
        films.change(702) { $0.userData?.isFavorite = true }
        films.change(50) { $0.userData?.isFavorite = false }
        films.change(703) { $0.name = "Glass Coast" }
        var new = BaseItem(id: "film-900", name: "New", serverID: "s1", type: .movie)
        (new.dateCreated, new.userData) = (now, UserData())
        films.films.value.append(new)
        films.saved.value = ["film-703": now, "film-900": now]
        await grid.load(servers: [server], failing: [])
        #expect(films.whole == 1, "asked for whole all the same")
        #expect(grid.all.first?.representative.name == "New" && grid.all.count == 901)
        #expect(
            film(700, in: grid)?.userData?.played == true && film(701, in: grid)?.userData?.playbackPositionTicks == 9)
        #expect(film(702, in: grid)?.userData?.isFavorite == true && film(50, in: grid)?.userData?.isFavorite == false)
        #expect(film(703, in: grid)?.name == "Glass Coast" && !grid.partial && grid.completeTitleLoad)

        // The next launch starts from this list and asks as little.
        await grid.saved()
        let later = self.grid()
        clock.value += 3600
        await later.load(servers: [server], failing: [])
        #expect(films.whole == 1 && later.all == grid.all)
    }

    /// A heart given and another taken on other devices leave their number as it was. With more of them than one answer
    /// held, both films were wrong for a week. `hearts`: more than are asked for, and the list is asked for whole.
    @Test(arguments: [300, 1_050]) func heartsChangedElsewhereShowHoweverManyThereAre(hearts: Int) async throws {
        let films = Films(1_100)
        let server = films.server
        for n in 0..<1_100 { films.change(n) { $0.userData?.isFavorite = n < hearts } }
        let grid = grid()
        await grid.load(servers: [server], failing: [])
        clock.value += 600
        films.change(5) { $0.userData?.isFavorite = false }
        films.change(1_090) { $0.userData?.isFavorite = true }
        await grid.load(servers: [server], failing: [])
        #expect(film(5, in: grid)?.userData?.isFavorite == false && film(1_090, in: grid)?.userData?.isFavorite == true)
        #expect(films.whole == (hearts > 1_000 ? 2 : 1))
    }

    /// What the small questions don't show makes the server's numbers differ from the list's: then it is asked for whole.
    @Test func aListTheServerCountsOtherwiseIsAskedForWhole() async throws {
        let changes: [(String, @Sendable (Films) -> Void)] = [
            ("deleted", { $0.films.value.remove(at: 400) }),
            ("marked unwatched", { $0.change(300) { $0.userData = UserData() } }),
            ("its place taken away", { $0.change(1) { $0.userData?.playbackPositionTicks = 0 } }),
        ]
        for (what, change) in changes {
            let films = Films(900)
            let server = films.server
            let grid = grid(Self.emptyCache())
            films.change(1) { $0.userData?.playbackPositionTicks = 5 }
            await grid.load(servers: [server], failing: [])
            change(films)
            clock.value += 600
            await grid.load(servers: [server], failing: [])
            #expect(films.whole == 2, "\(what)")
            #expect(Set(grid.all.map(\.representative)) == Set(films.films.value), "\(what)")
        }
    }

    /// Nobody knows yet that Edinburgh is away. It has had its ten seconds with the small questions: its whole list asked for
    /// as well, Bristol's new film came ten seconds later still.
    @Test func aServerThatSaysNothingIsNotAskedForItsWholeListToo() async throws {
        let (bristol, edinburgh) = (Films(500), Films(900))
        let servers = [bristol.server("s1"), edinburgh.server("s2")]
        let grid = grid()
        await grid.load(servers: servers, failing: [])
        #expect(grid.all.flatMap(\.copies).count == 1_400 && edinburgh.whole == 1)

        clock.value += 600
        edinburgh.isSilent.value = true
        var new = BaseItem(id: "new", name: "New", serverID: "s1", type: .movie)
        (new.dateCreated, new.userData) = (clock.value, UserData())
        bristol.films.value.append(new)
        bristol.saved.value = ["new": clock.value]
        await grid.load(servers: servers, failing: [])
        #expect(edinburgh.whole == 1 && bristol.whole == 1)
        #expect(grid.all.first?.representative.name == "New" && grid.all.flatMap(\.copies).count == 1_401)
        #expect(grid.missed == ["s2"] && grid.partial && !grid.failed)

        // Back, it is asked for all of it.
        edinburgh.isSilent.value = false
        await grid.load(servers: servers, failing: [], force: true)
        #expect(edinburgh.whole == 2 && grid.missed.isEmpty && !grid.partial)
    }

    /// Pulled down, or a week after the last time, the whole list comes; and a short one always does.
    @Test func theWholeListStillComesWhenAskedForAndOnceAWeek() async throws {
        let films = Films(900)
        let server = films.server
        let grid = grid()
        await grid.load(servers: [server], failing: [])
        await grid.load(servers: [server], failing: [], force: true)
        #expect(films.whole == 2)
        clock.value += 6 * 86_400
        await grid.load(servers: [server], failing: [])
        #expect(films.whole == 2)
        clock.value += 2 * 86_400
        await grid.load(servers: [server], failing: [])
        #expect(films.whole == 3)

        let few = Films(300)
        let small = self.grid(Self.emptyCache())
        await small.load(servers: [few.server], failing: [])
        clock.value += 600
        await small.load(servers: [few.server], failing: [])
        #expect(few.whole == 2 && few.limits.value.count == 4)
    }
}
