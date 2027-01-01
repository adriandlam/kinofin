import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing
import os

/// Where the titles of a Trakt list stand in Seerr (`SeerrModel.learn`).
@MainActor @Suite struct SeerrTitlesTests {
    /// Titles that no server has, as Trakt lists them.
    private func list(_ count: Int) -> [WatchlistEntry] {
        (1...count).map {
            WatchlistEntry(title: TraktTitle(kind: .movie, title: "Film \($0)", year: 2027, ids: TraktIDs(tmdb: $0)))
        }
    }

    private func model(_ transport: any HTTPTransport) -> SeerrModel {
        let client = SeerrClient(
            baseURL: URL(string: "https://seerr.example.com")!, credential: .apiKey("key"), transport: transport)
        return SeerrModel(client: { client })
    }

    nonisolated private static func page(_ request: URLRequest, requested: Bool = true) -> (Int, Data) {
        let media = #","mediaInfo":{"status":2,"requests":[{"id":7,"status":2,"requestedBy":{"id":9}}]}"#
        return (200, Data(#"{"id":\#(request.url!.lastPathComponent),"title":"Film"\#(requested ? media : "")}"#.utf8))
    }

    @Test func twoListsAtOnceShareTheSixAndTheirTitles() async throws {
        let seerr = FakeTransport { Self.page($0) }
        let gate = GatedTransport(seerr)
        let model = model(gate)
        gate.hold { _ in true }
        let home = Task { await model.learn(list(10)) }
        let page = Task { await model.learn(list(14)) }
        await waitUntil { gate.held >= 6 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(gate.held == 6)
        // Left with its six on their way: they aren't asked for again.
        home.cancel()
        gate.open()
        await home.value
        await page.value
        #expect(model.known.count == 14 && seerr.requests.count == 14)
    }

    /// The lists on the Mac's Home are asked for in one go: a title in two of them left twice with the same six.
    @Test func aTitleInSeveralListsIsAskedForOnce() async {
        let seerr = FakeTransport { Self.page($0) }
        let model = model(seerr)
        await model.learn(list(3) + list(3) + list(6))
        #expect(seerr.requests.count == 6 && model.known.count == 6)
    }

    /// The title added on the iPhone since is the last of the list; the others have their marks from the last time.
    @Test func theTitleWithoutAMarkIsAskedForFirst() async {
        let seerr = FakeTransport { Self.page($0) }
        var entries = list(20)
        for n in 0..<19 { entries[n].seerr = entries[n].title.seerrTitle }
        await model(seerr).learn(entries)
        #expect(seerr.requests.prefix(6).contains { $0.url?.lastPathComponent == "20" })
    }

    /// Seerr has no page for a title that TMDB has dropped. Six of those must not pass for a Seerr that is away.
    @Test func pagesSeerrDoesNotGiveHoldNoOtherBackAndAreAskedForAgain() async {
        let seerr = FakeTransport { request in
            Int(request.url!.lastPathComponent)! <= 6 ? (500, Data()) : Self.page(request)
        }
        let model = model(seerr)
        await model.learn(list(14))
        #expect(model.known.count == 8 && seerr.requests.count == 14)
        await model.learn(list(14))
        #expect(seerr.requests.count == 20)
        // Refresh asks for each anew, and none loses its mark meanwhile.
        model.askTitlesAgain()
        #expect(model.known.count == 8)
        await model.learn(list(14))
        #expect(seerr.requests.count == 34)
    }

    /// Each six would wait ten seconds for a Seerr that isn't there: a hundred for a watchlist of sixty. A proxy that
    /// says "too many requests", or that Seerr is off, was asked for every title all the same.
    @Test(arguments: [nil, 429, 502]) func whileSeerrIsAwayOnlySixWaitForIt(status: Int?) async {
        let away = OSAllocatedUnfairLock(initialState: true)
        let seerr = FakeTransport { request in
            guard away.withLock({ $0 }) else { return Self.page(request) }
            guard let status else { throw JellyfinError.unreachable }
            return (status, Data())
        }
        let model = model(seerr)
        await model.learn(list(14))
        #expect(model.known.isEmpty && seerr.requests.count == 6)
        away.withLock { $0 = false }
        await model.learn(list(14))
        #expect(model.known.count == 14 && seerr.requests.count == 20)
    }

    /// The tile isn't asked for again, so what its page read has to reach it: it said Requested until the next launch.
    @Test func aRequestWithdrawnOnTheTitlesPageIsOffItsTile() async {
        let gone = OSAllocatedUnfairLock(initialState: false)
        let seerr = FakeTransport { request in
            let path = request.url!.path
            if request.httpMethod == "DELETE" {
                gone.withLock { $0 = true }
                return (204, Data())
            }
            if path.hasSuffix("/auth/me") { return (200, Data(#"{"permissions":2,"id":9}"#.utf8)) }
            if path.contains("/service/") { return (200, Data("[]".utf8)) }
            return Self.page(request, requested: !gone.withLock { $0 })
        }
        let model = model(seerr)
        await model.learn(list(1))
        #expect(model.known["movie/1"]?.status == .requested)
        let page = model.page(model.known["movie/1"]!)
        await page.load()
        #expect(await page.cancel())
        await waitUntil { model.known["movie/1"]?.status == .notRequested }
        let asked = seerr.requests.count
        await model.learn(list(1))
        #expect(seerr.requests.count == asked)
    }

    @Test func nothingOfTheSeerrLeftBehindStays() async {
        let gate = GatedTransport(FakeTransport { Self.page($0) })
        let model = model(gate)
        await model.learn(list(1))
        #expect(model.known.count == 1)
        gate.hold { _ in true }
        let late = Task { await model.learn(list(8)) }
        await waitUntil { gate.held >= 6 }
        await model.disconnectSeerr()
        gate.open()
        await late.value
        #expect(model.known.isEmpty)
    }
}
