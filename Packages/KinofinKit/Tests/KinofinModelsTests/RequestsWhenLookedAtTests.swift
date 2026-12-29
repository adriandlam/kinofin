import Foundation
import KinofinKit
import KinofinTestSupport
import Synchronization
import Testing

@testable import KinofinModels

/// Home's Watchlist row, the Watchlist's page and Trakt's lists mark each title with what became of its request. They ask
/// Seerr as they are looked at, and each whole answer is a question for each title requested.
@MainActor @Suite struct RequestsWhenLookedAtTests {
    private let household = Household()
    private let server: FakeTransport
    private let gate: GatedTransport
    private let seerr: SeerrModel

    init() {
        let server = FakeTransport { [household] in household.answer($0) }
        let gate = GatedTransport(server)
        let client = SeerrClient(
            baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("key"), transport: gate)
        (self.server, self.gate, seerr) = (server, gate, SeerrModel(client: { client }))
    }

    private func look() async { await seerr.loadRequests(unlessFresh: true) }
    /// How often the list has been asked for.
    private var asked: Int { server.requests.count { $0.httpMethod == "GET" && $0.url!.path.hasSuffix("/request") } }
    private func mark(_ film: Int) -> SeerrStatus? { seerr.watchlistStatuses["movie/\(film)"] }
    private func page(_ film: Int) -> RequestPageModel {
        seerr.page(
            SeerrTitle(
                tmdbID: film, mediaType: .movie, title: "Film \(film)", year: nil, posterPath: nil, backdropPath: nil,
                overview: nil, status: .notRequested, download: nil))
    }

    /// Who the person is, their list and forty pages were 42 questions at each return to Home.
    @Test func comingBackWithinFiveMinutesAsksNothing() async {
        var time = Date(timeIntervalSince1970: 1_796_000_000)
        seerr.now = { time }
        await look()
        #expect(server.requests.count == 42 && mark(805) == .searching)
        time += GridRules.freshFor - 1
        await look()
        #expect(server.requests.count == 42 && mark(805) == .searching)
        time += 1
        await look()
        #expect(server.requests.count == 84)
        // Requests itself, a pull there and Try Again always ask, and their answer is Home's too.
        await seerr.loadRequests()
        #expect(server.requests.count == 126)
        await look()
        #expect(server.requests.count == 126)
    }

    /// With each title in the library there is nothing to mark: 42 questions at every launch and five minutes later.
    @Test func aListWhollyInTheLibraryAsksOnlyWhoThePersonIs() async {
        await seerr.loadMarks(owned: true)
        #expect(server.requests.count == 1 && seerr.userID == 9 && seerr.requests == nil)
        await seerr.loadMarks(owned: true)
        #expect(server.requests.count == 1)
        // A title no server has joins it.
        await seerr.loadMarks(owned: false)
        #expect(server.requests.count == 43 && mark(805) == .searching)
        // What a page shows: one still loading may yet hold such a title.
        func page(_ owned: [Bool]?) -> HomeShelfPage {
            let item = MergedItem(serverID: "s", item: BaseItem(id: "m", name: "Film", serverID: "s", type: "Movie"))
            let film = TraktTitle(kind: .movie, title: "Film", year: nil, ids: TraktIDs(trakt: 805, tmdb: 805))
            let entries = owned?.map { WatchlistEntry(title: film, owned: $0 ? item : nil) }
            return HomeShelfPage(listID: 1, title: "List", entries: entries, servers: [])
        }
        #expect(page([true]).isOwned && page([]).isOwned && !page([true, false]).isOwned && !page(nil).isOwned)
    }

    /// Back on Home while what `sends` sends is still on its way to Seerr.
    private func look(while method: String, _ sends: @escaping @MainActor () async -> Bool) async {
        gate.hold { $0.httpMethod == method }
        let sent = Task { await sends() }
        await gate.untilHeld()
        await look()
        gate.open()
        #expect(await sent.value)
    }

    /// A film requested from Home, or its request cancelled, would keep its old mark for five minutes. What Seerr says
    /// while that is on its way is no answer to keep.
    @Test func whatIsRequestedOrCancelledHereIsAskedForAtTheNextLook() async {
        await look()
        let film = page(900)
        await film.load()
        household.change { $0.down = ["900"] }
        await look(while: "POST") { await film.request(.hd) }
        #expect(asked == 2 && mark(900) == nil)
        // The film's own page, read again after its request, hasn't come: Home asks all the same.
        await waitUntil { film.failed }
        household.change { $0.down = [] }
        await look()
        #expect(asked == 3 && mark(900) == .searching)
        await film.load()
        await look()
        #expect(asked == 3)

        await look(while: "DELETE") { await film.cancel() }
        #expect(asked == 4)
        await look()
        #expect(asked == 5 && mark(900) == nil)
        await look()
        #expect(asked == 5)
    }

    /// The list was read before the request, and its last page came after.
    @Test func anAnswerFromBeforeARequestIsNotKept() async {
        await page(900).load()
        gate.hold { $0.url!.path.hasSuffix("/movie/820") }
        let slow = Task { await look() }
        await gate.untilHeld()
        #expect(await page(900).request(.hd))
        gate.open()
        await slow.value
        #expect(asked == 1 && mark(805) == .searching && mark(900) == nil)
        await look()
        #expect(asked == 2 && mark(900) == .searching)
    }

    /// The same for what is requested from the Watchlist's page or by itself, and for a mark that is only this visit's:
    /// somebody else's request.
    @Test func theWatchlistsOwnRequestsAreAskedForAtTheNextLook() async {
        let requests = WatchlistRequests(
            seerr: seerr, defaults: testDefaults(suiteName: "kinofin-tests-looked-\(UUID())")!
        ) { ("alex", 1) }
        func film(_ id: Int) -> TraktTitle {
            TraktTitle(kind: .movie, title: "Film \(id)", year: nil, ids: TraktIDs(trakt: id, tmdb: id))
        }
        await look()
        await look(while: "POST") { await requests.requestManually([film(900)]).isEmpty }
        #expect(asked == 2 && mark(900) == .requested)
        await look()
        #expect(asked == 3 && mark(900) == .searching)

        household.change { $0.others = [901] }
        #expect(await requests.requestManually([film(901)]).isEmpty)
        #expect(mark(901) == .searching)
        await look()
        #expect(asked == 4 && mark(901) == nil)

        // Taken, and not on Seerr's list yet.
        household.change { $0.unlisted = [902] }
        #expect(await requests.requestManually([film(902)]).isEmpty)
        await look()
        await look()
        #expect(asked == 6 && mark(902) == .requested)
    }

    /// A film's own page and Home's mark would contradict each other: Downloading there, Requested here.
    @Test func aPageThatSaysOtherwiseIsAskedAboutAtTheNextLook() async {
        await look()
        await page(805).load()
        // Somebody else's request is on no list of the person's.
        household.change { $0.others = [901] }
        await page(901).load()
        await look()
        #expect(asked == 1)
        household.change { $0.downloading = [805] }
        await page(805).load()
        await look()
        #expect(asked == 2 && mark(805) == .downloading)
        // Requested elsewhere, on Seerr's own site.
        household.change { $0.requested.insert(900) }
        await page(900).load()
        await look()
        #expect(asked == 3 && mark(900) == .searching)
    }

    @Test func anAnswerWithAPageMissingIsAskedForAgain() async {
        household.change { $0.down = ["805"] }
        await look()
        #expect(seerr.requestsMissing == 1)
        household.change { $0.down = [] }
        await look()
        #expect(asked == 2 && seerr.requestsMissing == 0 && mark(805) == .searching)
        // An earlier copy stands in for the page: counted as missing nowhere, and as old as it is.
        household.change { $0.down = ["805"] }
        await seerr.loadRequests()
        #expect(asked == 3 && seerr.requestsMissing == 0)
        await look()
        #expect(asked == 4)
        household.change { $0.down = ["request"] }
        await seerr.loadRequests()
        household.change { $0.down = [] }
        await look()
        #expect(asked == 6 && !seerr.requestsFailed)
    }

    /// Asleep or restarting, Seerr has taken nothing back: the list and every mark on the Watchlist stay, and the next
    /// look asks again. They went, and "Can’t Reach Seerr" stood in the list's place. A refused key is another matter.
    @Test func aSeerrAwayForAMomentTakesNothingFromTheScreen() async {
        let requests = WatchlistRequests(
            seerr: seerr, defaults: testDefaults(suiteName: "kinofin-tests-looked-\(UUID())")!
        ) { ("alex", 1) }
        await look()
        household.change { $0.others = [901, 902] }
        func film(_ id: Int) -> TraktTitle {
            TraktTitle(kind: .movie, title: "Film \(id)", year: nil, ids: TraktIDs(trakt: id, tmdb: id))
        }
        #expect(await requests.requestManually([film(901)]).isEmpty)
        household.change { $0.down = ["me"] }
        await seerr.loadRequests()
        #expect(seerr.requestsReach == .ready && seerr.requests?.count == 40)
        #expect(mark(805) == .searching && mark(901) == .searching)
        household.change { $0.down = [] }
        await look()
        #expect(asked == 2 && !seerr.requestsFailed && mark(901) == nil)
        #expect(await requests.requestManually([film(902)]).isEmpty)
        #expect(mark(902) == .searching)
        household.change { $0.refuses = true }
        await seerr.loadRequests()
        #expect(seerr.requests == nil && seerr.requestsReach == .down && seerr.requestsRefused == .keyRejected)
        #expect(mark(805) == nil && mark(902) == nil)
    }

    /// Requests opened on the Mac while Home still warmed it, or pulled again: the first load went through all its pages
    /// for nothing.
    @Test func aLoadThatWasOvertakenAsksForNoMorePages() async {
        func pages(_ films: Range<Int>) -> Int {
            server.requests.count {
                $0.url!.path.contains("/movie/") && films.contains(Int($0.url!.lastPathComponent)!)
            }
        }
        gate.hold { $0.url!.path.contains("/movie/8") }
        let overtaken = Task { await seerr.loadRequests() }
        await gate.untilHeld(6)
        household.change { $0.requested = Set(900..<940) }
        await seerr.loadRequests()
        gate.open()
        await overtaken.value
        #expect(pages(800..<840) == 6 && pages(900..<940) == 40)
        #expect(seerr.requests?.count == 40 && mark(905) == .searching && mark(805) == nil)
    }

    /// Cut off by opening a title, a look has learned nothing. Nor does an answer outlive its Seerr.
    @Test func aLookCutOffAndAnotherSeerrAskAtOnce() async {
        gate.hold { $0.url!.path.hasSuffix("/movie/820") }
        let cutOff = Task { await look() }
        await gate.untilHeld()
        cutOff.cancel()
        gate.open()
        await cutOff.value
        #expect(seerr.requests == nil)
        await look()
        #expect(asked == 2 && seerr.requests?.count == 40)
        await seerr.disconnectSeerr()
        #expect(seerr.requests == nil)
        await look()
        #expect(asked == 3 && seerr.requests?.count == 40)
    }
}

/// A Seerr where person 9 has requested forty films (800 to 839), each with a page of its own.
private final class Household: Sendable {
    struct State {
        var requested = Set(800..<840)
        /// Taken, and not on the list yet.
        var unlisted: Set<Int> = []
        /// Requested by somebody else.
        var others: Set<Int> = []
        var downloading: Set<Int> = []
        /// What answers with a 503: "805" a film's page, "request" the list.
        var down: Set<String> = []
        var refuses = false
    }
    private let state = Mutex(State())

    func change(_ change: (inout State) -> Void) { state.withLock { change(&$0) } }

    func answer(_ request: URLRequest) -> (Int, Data) {
        state.withLock { state in
            let path = request.url!.path
            let last = request.url!.lastPathComponent
            let film = Int(last) ?? 0
            func json(_ text: String) -> (Int, Data) { (200, Data(text.utf8)) }
            if request.httpMethod == "POST" {
                struct Body: Decodable { let mediaId: Int }
                state.requested.insert(try! JSONDecoder().decode(Body.self, from: request.httpBody!).mediaId)
                return (201, Data("{}".utf8))
            }
            if request.httpMethod == "DELETE" {
                // A request's ID is its film's.
                state.requested.remove(film)
                return (204, Data())
            }
            if state.refuses { return (401, Data()) }
            if state.down.contains(last) { return (503, Data()) }
            func media(_ film: Int) -> String {
                #""status":3,"downloadStatus":[\#(state.downloading.contains(film) ? #"{"size":8,"sizeLeft":2}"# : "")]"#
            }
            if path.hasSuffix("/auth/me") { return json(#"{"id":9,"permissions":2}"#) }
            if path.hasSuffix("/service/radarr") { return json(#"[{"id":1,"isDefault":true,"is4k":false}]"#) }
            if path.contains("/service/") { return json("[]") }
            if path.hasSuffix("/request") {
                let rows = state.requested.subtracting(state.unlisted).sorted().map {
                    #"{"id":\#($0),"status":2,"media":{"tmdbId":\#($0),"mediaType":"movie",\#(media($0))}}"#
                }
                return json(#"{"results":[\#(rows.joined(separator: ","))]}"#)
            }
            guard let person = state.requested.contains(film) ? 9 : state.others.contains(film) ? 4 : nil else {
                return json(#"{"id":\#(film),"title":"Film \#(film)"}"#)
            }
            return json(
                #"{"id":\#(film),"title":"Film \#(film)","mediaInfo":{\#(media(film)),"requests":[{"id":\#(film),"status":2,"requestedBy":{"id":\#(person)}}]}}"#
            )
        }
    }
}
