import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// Watched marks made with no connection: over what was watched with none, undone, and with no room left to keep them.
@MainActor @Suite struct OfflineMarksTests {
    private static let minute = 60 * PlaybackClock.tick
    /// The server's last play, then the one it never heard of, a day later.
    private static let known = Date(timeIntervalSince1970: 1_796_083_200)
    private static let unheard = known + 86_400
    /// Marked a minute ago, so that a mark dated by its server as it gets there has another time.
    private static let made = Date(timeIntervalSince1970: (Date.now.timeIntervalSince1970 - 60).rounded())

    private static func title(_ id: String, season: Int? = nil, servers: [String], _ state: UserData) -> MergedItem {
        MergedItem(id: id, copies: servers.map { server in
            var item = BaseItem(id: "\(server)-\(id)", name: id, serverID: server, type: season == nil ? .movie : .episode)
            (item.parentIndexNumber, item.indexNumber, item.runTimeTicks, item.userData) = (season, season.map { _ in 1 }, 50 * minute, state)
            return ItemCopy(serverID: server, item: item)
        })
    }

    /// Signed in to Bristol, which has no answer for anybody here until `flush`, and to Edinburgh.
    @MainActor private struct Setup {
        let titles: [MergedItem]
        let bristol: StateServer
        let edinburgh: StateServer
        /// What Bristol is asked can be held back here.
        let gate: GatedTransport
        let servers: [SignedInServer]
        let folder: URL
        let log: TitleStateLog
        var kept: URL { folder.appending(path: "title-state") }

        /// Two seasons of one episode, for the second to have a mark of its own, and a film.
        init(_ state: UserData = UserData(), on ids: [String] = ["s1"], full: Bool = false) throws {
            titles = [title("one", season: 1, servers: ids, UserData()), title("two", season: 2, servers: ids, state), title("film", servers: ids, state)]
            bristol = StateServer("s1", titles)
            edinburgh = StateServer("s2", titles) { ($0.url!.path.hasPrefix("/UserFavoriteItems/") ? 204 : 404, Data()) }
            gate = GatedTransport(bristol.transport)
            let transports: [(String, String, any HTTPTransport)] = [("s1", "Bristol", gate), ("s2", "Edinburgh", edinburgh.transport)]
            servers = transports.map { id, name, transport in
                SignedInServer(id: id, name: name, client: JellyfinClient(baseURL: URL(string: "https://\(id).example.com")!,
                    identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"), token: "token-\(id)", userID: "alex", transport: transport))
            }
            folder = try scratchFolder()
            log = TitleStateLog(folder: folder)
            log.replaceServers(servers)
            // As on a full disk, nothing can be written where the queues are kept.
            if full { try Data().write(to: kept) }
        }
        /// Season 2, as its page shows it now, in one mark.
        func season() throws -> EpisodesMark { try #require(PageRules.mark(season: 2, in: titles[..<2].map(log.shown))) }
        func reach(_ kind: StateChange.Kind, _ id: String = "s1-two") async { await log.wait(kind, itemID: id, server: servers[0]) }
        /// The disk has no room from here on, or has again.
        func fill(_ full: Bool) throws {
            try FileManager.default.setAttributes([.posixPermissions: full ? 0o500 : 0o700], ofItemAtPath: kept.path)
        }
        func clean() {
            try? fill(false)
            try? FileManager.default.removeItem(at: folder)
        }
    }

    // MARK: Undone

    /// An episode played to the middle, or to its end, with no connection, its season marked and the mark undone. Its server
    /// gets that place, whatever it knew before, and also when the mark had got there already.
    @Test(arguments: [false, true], [false, true])
    func undoGivesBackWhatWasWatchedOffline(finished: Bool, markSent: Bool) async throws {
        for known in [UserData(playbackPositionTicks: 10 * Self.minute, lastPlayedDate: Self.known), UserData()] {
            let setup = try Setup(known), log = setup.log
            defer { setup.clean() }
            await setup.reach(.progress(ticks: finished ? 0 : 25 * Self.minute, at: Self.unheard, finished: finished))
            let before = log.shown(setup.titles[1]), mark = try setup.season()
            #expect(mark.played == !finished && before.representative.userData?.lastPlayedDate == Self.unheard)
            #expect(await log.change(mark, at: Self.made, away: ["s1"]) == .sent)
            if markSent { await log.flush(excluding: []) }
            #expect(await log.change(mark, undoing: Self.made, away: ["s1"]) == .sent)
            #expect(log.shown(setup.titles[1]) == before, "over the server's old answer")
            await log.flush(excluding: [])
            #expect(setup.bristol.states.value["s1-two"] == before.representative.userData && log.waiting.isEmpty)
            #expect(log.shown(setup.titles[1]) == before)
        }
    }

    /// Watched on another device since that place was reached: Undo never puts the older one over it.
    @Test func undoLeavesALaterPlayElsewhere() async throws {
        let setup = try Setup(UserData(playbackPositionTicks: 10 * Self.minute, lastPlayedDate: Self.known))
        defer { setup.clean() }
        await setup.reach(.progress(ticks: 25 * Self.minute, at: Self.unheard, finished: false))
        let mark = try setup.season()
        await setup.log.change(mark, at: Self.made, away: ["s1"])
        await setup.log.change(mark, undoing: Self.made, away: ["s1"])
        let later = UserData(playbackPositionTicks: 40 * Self.minute, lastPlayedDate: Self.unheard + 3_600)
        setup.bristol.states.value["s1-two"] = later
        await setup.log.flush(excluding: [])
        #expect(setup.bristol.states.value["s1-two"] == later && setup.log.waiting.isEmpty)
    }

    /// Marked over a place its server never heard of, a title carries the mark's own time, as one never played does. The
    /// server gave it the day the mark got there, and took a place reached in between for an older one.
    @Test(arguments: [true, false]) func aPlaceReachedSinceTheMarkOutlastsIt(season: Bool) async throws {
        let setup = try Setup(), id = season ? "s1-two" : "s1-film"
        defer { setup.clean() }
        await setup.reach(.progress(ticks: 25 * Self.minute, at: Self.unheard, finished: false), id)
        if season {
            await setup.log.change(try setup.season(), at: Self.made, away: ["s1"])
        } else {
            await setup.log.change(setup.log.shown(setup.titles[2]), .played(true), skipping: ["s1"], away: ["s1"])
        }
        let marked = Date.now
        await setup.reach(.progress(ticks: 30 * Self.minute, at: marked, finished: false), id)
        // The connection is back a while later.
        try await Task.sleep(for: .seconds(2))
        await setup.log.flush(excluding: [])
        #expect(setup.bristol.marks == ["POST \(id)"] && setup.log.waiting.isEmpty)
        #expect(setup.bristol.states.value[id]?.playbackPositionTicks == 30 * Self.minute)
    }

    // MARK: Refused

    /// Its server answers again and has signed this account out: the mark is refused, and the place it was made over still
    /// waits, for the next sign-in. It was gone with the mark, and no word said so.
    @Test(arguments: [true, false]) func aRefusedMarkLeavesThePlaceWaiting(season: Bool) async throws {
        let setup = try Setup(UserData(playbackPositionTicks: 10 * Self.minute, lastPlayedDate: Self.known)), log = setup.log
        let (at, id) = season ? (1, "s1-two") : (2, "s1-film")
        defer { setup.clean() }
        await setup.reach(.progress(ticks: 25 * Self.minute, at: Self.unheard, finished: false), id)
        let before = log.shown(setup.titles[at])
        setup.bristol.faults.value[""] = 401
        let outcome = season ? await log.change(try setup.season(), at: Self.made) : await log.change(before, .played(true))
        #expect(Self.told(outcome) == Self.failure && log.shown(setup.titles[at]) == before)
        setup.bristol.faults.value = [:]
        await log.flush(excluding: [])
        #expect(setup.bristol.states.value[id] == before.representative.userData && log.waiting.isEmpty)
    }

    // MARK: No room to keep them

    /// What the person is told of a change that didn't get through, "" when nothing is; nil, it did or it waits.
    private static func told(_ outcome: TitleStateLog.Outcome) -> String? {
        if case .refused(let failure) = outcome { failure.map { "\($0.title): \($0.message)" } ?? "" } else { nil }
    }
    private static let failure = "Couldn’t Mark as Watched: Bristol didn’t save the change."

    /// Neither sent nor kept, a mark was shown until the app quit, and was then gone without a word. It is said to have
    /// failed and taken back, and never goes after all; a server in reach has its own.
    @Test func aMarkThatCantBeKeptIsSaidToHaveFailed() async throws {
        let setup = try Setup(on: ["s1", "s2"], full: true), log = setup.log
        defer { setup.clean() }
        let mark = try setup.season(), film = setup.titles[2]
        #expect(await Self.told(log.change(mark, at: Self.made, away: ["s1"])) == Self.failure)
        #expect(await Self.told(log.change(film, .played(true), skipping: ["s1"], away: ["s1"])) == Self.failure)
        #expect(await Self.told(log.change(film, .favorite(true), skipping: ["s1"])) == "")
        for title in setup.titles[1...] {
            let shown = log.shown(title)
            #expect(shown.copies[0] == title.copies[0] && shown.copies[1].item.userData?.played == true)
        }
        #expect(log.shown(film).copies[1].item.userData?.isFavorite == true)
        #expect(setup.edinburgh.marks == ["POST s2-two", "POST s2-film"])
        await log.flush(excluding: [])
        #expect(setup.bristol.transport.requests.isEmpty)
    }

    /// What was kept while there was room still waits, also the place that such a mark would have replaced.
    @Test func whatWasKeptBeforeStillGoes() async throws {
        let setup = try Setup(), log = setup.log
        defer { setup.clean() }
        await setup.reach(.progress(ticks: 25 * Self.minute, at: Self.unheard, finished: false))
        #expect(await log.change(setup.titles[2], .played(true), skipping: ["s1"], away: ["s1"]) == .sent)
        let before = setup.titles.map(log.shown), mark = try setup.season()
        try setup.fill(true)
        #expect(await Self.told(log.change(mark, at: Self.made, away: ["s1"])) == Self.failure)
        #expect(setup.titles.map(log.shown) == before)
        await log.flush(excluding: [])
        #expect(setup.bristol.marks == ["POST s1-film"])
        #expect(setup.bristol.states.value["s1-two"] == before[1].representative.userData)
    }

    /// Marked as Bristol goes quiet, and undone before that is known, with one episode on its way and one still to be sent:
    /// nothing can be kept, and the person is told of the Undo. Once Bristol answers it gets no mark, only the place reached
    /// before. It got the marks that were undone.
    @Test(arguments: [true, false]) func aMarkUndoneAtOnceNeverGoes(many: Bool) async throws {
        let setup = try Setup(UserData(playbackPositionTicks: 10 * Self.minute, lastPlayedDate: Self.known)), log = setup.log
        let (at, id) = many ? (1, "s1-two") : (2, "s1-film")
        defer { setup.clean() }
        await setup.reach(.progress(ticks: 25 * Self.minute, at: Self.unheard, finished: false), id)
        let before = log.shown(setup.titles[at])
        let mark = try #require(PageRules.mark(upTo: setup.titles[1], in: setup.titles[..<2].map(log.shown)))
        let states = setup.bristol.states.value.merging([id: try #require(before.representative.userData)]) { $1 }
        try setup.fill(true)
        setup.bristol.faults.value[""] = 0
        setup.gate.hold { _ in true }
        let marking = Task { many ? await log.change(mark, at: Self.made) : await log.change(before, .played(true)) }
        await setup.gate.untilHeld()
        let undoing = Task { many ? await log.change(mark, undoing: Self.made) : await log.change(before, .played(false)) }
        // Until it has taken the mark's place in the queue.
        for _ in 0..<2_000 {
            guard await log.queue(setup.servers[0]).pending.contains(where: { $0.kind == .played(true) }) else { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        setup.gate.open()
        _ = await marking.value
        #expect(Self.told(await undoing.value) == "Couldn’t Mark as Unwatched: Bristol didn’t save the change.")
        #expect(log.shown(setup.titles[at]) == before)

        try setup.fill(false)
        setup.bristol.faults.value = [:]
        await log.flush(excluding: [])
        #expect(setup.bristol.states.value == states && log.waiting.isEmpty)
    }

    /// What was watched, not marked, has nobody to tell: it is kept for as long as the app runs.
    @Test func whatWasWatchedIsKeptWhileTheAppRuns() async throws {
        let setup = try Setup(full: true)
        defer { setup.clean() }
        await setup.log.deliver(.played(true), to: setup.titles[2].copies, on: setup.servers, skipping: ["s1"])
        await setup.log.flush(excluding: [])
        #expect(setup.bristol.marks == ["POST s1-film"])
    }
}
