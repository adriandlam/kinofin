import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

/// A season, or everything up to an episode, marked in one go and undone: what is offered, and what each server is left with.
@MainActor @Suite struct EpisodesMarkTests {
    private static let day = Date(timeIntervalSince1970: 1_796_083_200)
    /// When the marks here are made: Undo is told, as whoever offers it tells it.
    private static let made = Date()
    /// Watched, `minutes` in, on a day of that week.
    private static func state(_ played: Bool = false, at minutes: Int64 = 0, day number: Double? = nil) -> UserData {
        UserData(playbackPositionTicks: minutes * 60 * PlaybackClock.tick, played: played, lastPlayedDate: number.map { day + $0 * 86_400 })
    }
    /// An episode as Bristol has it, then Edinburgh.
    private static func episode(_ season: Int?, _ number: Int, _ states: UserData...) -> MergedItem {
        MergedItem(id: "\(season ?? -1)x\(number)", copies: zip(["s1", "s2"], states).map { server, state in
            var item = BaseItem(id: "\(server)-\(season ?? -1)x\(number)", name: "Episode \(number)", serverID: server, type: .episode)
            (item.parentIndexNumber, item.indexNumber, item.runTimeTicks, item.userData) = (season, number, 50 * 60 * PlaybackClock.tick, state)
            return ItemCopy(serverID: server, item: item)
        })
    }
    /// Season 1 watched. Of season 2, one is watched on one server only, one half watched on Bristol and watched on
    /// Edinburgh, one never begun, and one watched before and begun again (Jellyfin 12 keeps the tick).
    private static let show = [
        episode(1, 1, state(true, day: 0), state(true, day: 0)), episode(1, 2, state(true, day: 0), state(true, day: 1)),
        episode(2, 1, state(true, day: 1), state()), episode(2, 2, state(at: 12, day: 3), state(true, day: 2)),
        episode(2, 3, state(), state()), episode(2, 4, state(true, at: 5, day: 2)),
    ]
    private static let season = Array(show[2...])

    private static func server(_ id: String, _ transport: any HTTPTransport) -> SignedInServer {
        SignedInServer(id: id, name: id == "s1" ? "Bristol" : "Edinburgh", client: JellyfinClient(baseURL: URL(string: "https://\(id).example.com")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"), token: "token-\(id)", userID: "alex", transport: transport))
    }
    /// Signed in to both, with a folder of its own for what waits.
    @MainActor private struct Setup {
        let bristol: StateServer
        let edinburgh: StateServer
        let gate: GatedTransport
        let servers: [SignedInServer]
        let folder: URL
        let log: TitleStateLog

        init(_ titles: [MergedItem]) throws {
            (bristol, edinburgh) = (StateServer("s1", titles), StateServer("s2", titles))
            gate = GatedTransport(bristol.transport)
            servers = [EpisodesMarkTests.server("s1", gate), EpisodesMarkTests.server("s2", edinburgh.transport)]
            folder = try scratchFolder()
            log = TitleStateLog(folder: folder)
            log.replaceServers(servers)
        }
        /// The app quit and opened again.
        func relaunched() -> TitleStateLog {
            let log = TitleStateLog(folder: folder)
            log.replaceServers(servers)
            return log
        }
        /// Each server's states are what `titles` say.
        func holds(_ titles: [MergedItem]) -> Bool {
            [("s1", bristol), ("s2", edinburgh)].allSatisfy { id, server in
                titles.flatMap(\.copies).filter { $0.serverID == id }.allSatisfy { server.states.value[$0.item.id] == $0.item.userData }
            }
        }
        /// The titles as a page asked now would get them.
        func answer(_ titles: [MergedItem]) -> [MergedItem] {
            titles.map { title in
                MergedItem(id: title.id, copies: title.copies.map { copy in
                    var item = copy.item
                    item.userData = (copy.serverID == "s1" ? bristol : edinburgh).states.value[item.id]
                    return ItemCopy(serverID: copy.serverID, item: item)
                })
            }
        }
    }

    // MARK: What is offered

    @Test func aSeasonIsOfferedWhereItSaysMoreThanTheShow() throws {
        let show = [Self.episode(0, 1, Self.state()), Self.episode(nil, 1, Self.state())] + Self.show
        let first = try #require(PageRules.mark(season: 1, in: show)), second = try #require(PageRules.mark(season: 2, in: show))
        #expect(first.title == "Mark Season 1 as Unwatched" && !first.played && first.detail == "Season 1, 2 episodes")
        #expect(second.title == "Mark Season 2 as Watched" && second.played && second.episodes == Self.season)
        let specials = try #require(PageRules.mark(season: 0, in: show))
        #expect(specials.title == "Mark Specials as Watched" && specials.detail == "Specials, 1 episode")
        #expect(PageRules.mark(season: EpisodesPresentation.unknownSeason, in: show) == nil && PageRules.mark(season: nil, in: show) == nil)
        #expect(PageRules.mark(season: 3, in: show) == nil && PageRules.mark(season: 2, in: Self.season) == nil, "one season: the show's own mark says it")
        #expect(PagePresentation(merged: MergedItem(id: "show", copies: [ItemCopy(serverID: "s1", item: BaseItem(id: "show", name: "Harbour Lights", serverID: "s1", type: .series))]),
            copies: [], episodes: show, season: 2).seasonMark == second)
    }

    @Test func upToHereIsOfferedWhereAnEarlierOneIsUnwatched() throws {
        let special = Self.episode(0, 1, Self.state())
        let show = [Self.episode(1, 1, Self.state(true)), Self.episode(1, 2, Self.state()), Self.episode(1, 3, Self.state(true)), Self.episode(2, 1, Self.state())]
        #expect(PageRules.mark(upTo: show[0], in: [special] + show) == nil && PageRules.mark(upTo: show[1], in: [special] + show) == nil)
        #expect(PageRules.mark(upTo: special, in: [special] + show) == nil)
        let mark = try #require(PageRules.mark(upTo: show[3], in: ([special] + show).reversed()))
        #expect(mark.title == "Mark as Watched Up to Here" && mark.detail == "Up to S2, E1, 4 episodes" && mark.played)
        #expect(mark.episodes == show, "in order, and no special")
        #expect(PageRules.mark(upTo: show[2], in: show)?.episodes == Array(show[...2]))
    }

    @Test func itStandsUnderMarkAsWatched() throws {
        let mark = try #require(PageRules.mark(season: 2, in: Self.show))
        let facts = TouchItemMenu.Facts(showsFavoriteButton: true, mark: mark)
        let series = MergedItem(id: "show", copies: [ItemCopy(serverID: "s1", item: BaseItem(id: "show", name: "Harbour Lights", serverID: "s1", type: .series))])
        #expect(TouchItemMenu.groups(for: series, place: .page, facts: facts).first { $0.kind == .state }?.entries == [.markWatched, .markEpisodes(mark)])
        #expect(TouchItemMenu.entries(for: Self.season[2], place: .tile, facts: facts)[1].prefix(3) == [.markWatched, .markEpisodes(mark), .addFavorite])
        let mac = ItemMenuRule.entries(for: series, copies: [], hasTrailer: false, omit: [], onPage: true, mark: mark)
        #expect(mac.contains([.markWatched, .markEpisodes(mark), .addFavorite, .addToPlaylist]))
        #expect(TouchItemMenu.title(.markEpisodes(mark)) == "Mark Season 2 as Watched" && TouchItemMenu.symbol(.markEpisodes(mark)) == "checkmark.circle")
        #expect(!ItemMenuEntry.markEpisodes(mark).asksFirst && ItemMenuEntry.markEpisodes(mark).base != .markWatched)
    }

    // MARK: Marked, and undone

    /// Each copy that isn't watched is marked by itself, as a single episode is, so the server's Trakt plugin hears of each
    /// once. Undo puts back every tick, place and date, on both servers.
    @Test func aSeasonIsMarkedAndUndoneOnEveryServer() async throws {
        let setup = try Setup(Self.show), log = setup.log
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        let mark = try #require(PageRules.mark(season: 2, in: Self.show))
        var saved: [String: StateChange.Kind] = [:]
        log.onChangeSaved = { _, id, kind, episodes, _ in saved[id] = kind; #expect(!episodes) }
        #expect(await log.change(mark, at: Self.made) == .sent)
        #expect(setup.bristol.marks == ["POST s1-2x2", "POST s1-2x3", "POST s1-2x4"] && setup.edinburgh.marks == ["POST s2-2x1", "POST s2-2x3"])
        #expect(setup.answer(Self.season).flatMap(\.copies).allSatisfy { $0.item.userData?.played == true })
        #expect(Self.show.map(log.project).allSatisfy { $0.isPlayed && $0.resumeTicks == nil } && log.waiting.isEmpty)
        #expect(saved.count == 5 && saved.values.allSatisfy { $0 == .played(true) })

        saved = [:]
        #expect(await log.change(mark, undoing: Self.made) == .sent)
        #expect(setup.holds(Self.show))
        // The one watched before keeps its tick: only its place comes back.
        #expect(setup.bristol.marks.dropFirst(3) == ["DELETE s1-2x2", "DELETE s1-2x3"] && setup.edinburgh.marks.dropFirst(2) == ["DELETE s2-2x1", "DELETE s2-2x3"])
        let bodies = (setup.bristol.transport.requests + setup.edinburgh.transport.requests).compactMap(\.httpBody)
        #expect(!bodies.contains { String(decoding: $0, as: UTF8.self).contains("\"Played\"") }, "ticked behind the plugin's back")
        #expect(Self.show.map(log.project) == Self.show && setup.answer(Self.show).map(log.project) == Self.show)
        #expect(PageRules.next(in: Self.show.map(log.project)) == PageRules.next(in: Self.show))
        #expect(saved["s1-2x2"] == .restored(try #require(Self.season[1].copies[0].item.userData), at: Self.made))
    }

    /// Unwatched, a season loses its dates on the server. Undo gives them back with the tick, so Trakt has each on its day.
    @Test func anUnwatchedSeasonGetsItsDaysBack() async throws {
        let setup = try Setup(Self.show), log = setup.log
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        let mark = try #require(PageRules.mark(season: 1, in: Self.show))
        #expect(await log.change(mark, at: Self.made) == .sent)
        #expect(setup.answer(Array(Self.show[..<2])).flatMap(\.copies).allSatisfy { $0.item.userData == UserData() })
        #expect(await log.change(mark, undoing: Self.made) == .sent)
        #expect(setup.holds(Self.show) && Self.show.map(log.project) == Self.show)
        let dates = setup.edinburgh.transport.requests.compactMap { $0.url?.query(percentEncoded: false) }.filter { $0.contains("datePlayed") }
        #expect(dates == ["userId=alex&datePlayed=2026-12-01T00:00:00Z", "userId=alex&datePlayed=2026-12-02T00:00:00Z"])
    }

    /// Every list is cut again for each change of the marks: as often for a season of forty as for one of two.
    @Test func aLongSeasonIsDrawnOnce() async throws {
        func redraws(_ count: Int) async throws -> Int {
            let episodes = (1...count).map { Self.episode(2, $0, Self.state(), Self.state()) }
            let setup = try Setup(episodes), before = setup.log.revision
            defer { try? FileManager.default.removeItem(at: setup.folder) }
            let mark = try #require(PageRules.mark(season: 2, in: episodes + [Self.show[0]]))
            await setup.log.change(mark, at: Self.made)
            return setup.log.revision - before
        }
        let (long, short) = (try await redraws(40), try await redraws(2))
        #expect(long == short)
    }

    /// Undo pressed while the season is still being sent shows at once and is the last word. What wasn't sent never is.
    @Test func anUndoDoesntWaitForTheMark() async throws {
        let setup = try Setup(Self.show), log = setup.log
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        let mark = try #require(PageRules.mark(season: 2, in: Self.show))
        setup.gate.hold { $0.httpMethod == "POST" }
        let marking = Task { await log.change(mark, at: Self.made) }
        await setup.gate.untilHeld()
        #expect(Self.season.map(log.project).allSatisfy { $0.isPlayed })
        let undoing = Task { await log.change(mark, undoing: Self.made) }
        await waitUntil { setup.relaunched().waiting.count { if case .restored = $0.kind { true } else { false } } == 5 }
        #expect(Self.show.map(log.project) == Self.show, "Undo waited for the servers")
        setup.gate.open()
        #expect(await [marking.value, undoing.value] == [.sent, .sent])
        #expect(setup.bristol.marks == ["POST s1-2x2", "DELETE s1-2x2"] && setup.edinburgh.marks.isEmpty)
        #expect(setup.holds(Self.show) && log.waiting.isEmpty)
    }

    /// Marked again while its Undo is on its way, and refused: the title is what the Undo left, not what the first mark did.
    @Test func aRefusedMarkFallsBackToTheUndoBeforeIt() async throws {
        let setup = try Setup(Self.show), log = setup.log, bristol = setup.bristol
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        let mark = try #require(PageRules.mark(season: 2, in: Self.show))
        #expect(await log.change(mark, at: Self.made) == .sent)
        setup.gate.hold { $0.httpMethod == "DELETE" }
        let undoing = Task { await log.change(mark, undoing: Self.made) }
        await setup.gate.untilHeld()
        let again = Task { await log.change(mark) }
        await waitUntil { log.project(Self.season[1]).isPlayed }
        setup.gate.open()
        setup.gate.hold { request in
            if request.httpMethod == "POST", request.url!.path == "/UserPlayedItems/s1-2x2" { bristol.faults.value = ["s1-2x2": 404] }
            return false
        }
        #expect(await undoing.value == .sent)
        guard case .refused = await again.value else { Issue.record("the refusal wasn't reported"); return }
        #expect(bristol.states.value["s1-2x2"] == Self.season[1].copies[0].item.userData)
        #expect(log.project(Self.season[1]).copies[0] == Self.season[1].copies[0])
    }

    /// Undone before its turn came, behind another mark still on its way, no server hears of it.
    @Test func aMarkUndoneBeforeItsTurnIsNeverSent() async throws {
        let setup = try Setup(Self.show), log = setup.log
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        let mark = try #require(PageRules.mark(season: 2, in: Self.show))
        setup.gate.hold { $0.httpMethod == "DELETE" }
        let first = Task { await log.change(Self.show[0], .played(false)) }
        await setup.gate.untilHeld()
        let marking = Task { await log.change(mark, at: Self.made) }
        await waitUntil { log.project(Self.season[2]).isPlayed }
        let undoing = Task { await log.change(mark, undoing: Self.made) }
        await waitUntil { !log.project(Self.season[2]).isPlayed }
        setup.gate.open()
        #expect(await [first.value, marking.value, undoing.value] == [.sent, .sent, .sent])
        #expect(setup.bristol.marks == ["DELETE s1-1x1"] && setup.edinburgh.marks == ["DELETE s2-1x1"])
        #expect(Self.season.map(log.project) == Self.season && log.waiting.isEmpty)
    }

    // MARK: Without a server

    /// A server that is away gets the marks, or their undo, when it answers, after the app was quit too. Until then its
    /// places show, and Play starts there though the server says there are none.
    @Test func whatIsMarkedOfflineAndUndoneGoesLater() async throws {
        let setup = try Setup(Self.show), log = setup.log
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        let mark = try #require(PageRules.mark(season: 2, in: Self.show))
        #expect(await log.change(mark, at: Self.made, away: ["s1"]) == .sent)
        #expect(setup.bristol.transport.requests.isEmpty && Self.show.map(setup.relaunched().project).allSatisfy(\.isPlayed))
        await log.flush(excluding: [])
        #expect(setup.bristol.marks.count == 3 && log.waiting.isEmpty)

        setup.bristol.faults.value[""] = 0
        let asked = setup.bristol.transport.requests.count
        #expect(await log.change(mark, undoing: Self.made) == .sent)
        #expect(setup.bristol.transport.requests.count == asked + 1, "asked once, not once an episode")
        let relaunched = setup.relaunched()
        #expect(relaunched.waiting.count == 3 && setup.answer(Self.show).map(relaunched.project) == Self.show)
        let answer = try #require(setup.answer(Self.season).first { $0.id == "2x2" })
        #expect(answer.resumeTicks == nil)
        #expect(PageRules.applying(relaunched.pending, to: answer).overlaying(relaunched.pending).resumeTicks == Self.season[1].resumeTicks)

        setup.bristol.faults.value = [:]
        await relaunched.flush(excluding: [])
        #expect(setup.holds(Self.show) && relaunched.waiting.isEmpty)
        #expect(setup.answer(Self.show).map(relaunched.project) == Self.show)
    }

    /// A page kept for reading has a show's marks from its last visit. Watched on the TV since, an episode marked from it
    /// keeps its own day, and Trakt hears of it once. Undo takes back the others', also of one only begun there.
    @Test func aMarkFromAnOldPageLeavesTheDaysAlone() async throws {
        let setup = try Setup(Self.show), log = setup.log
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        let kept = [Self.show[0]] + (1...3).map { Self.episode(2, $0, Self.state()) }
        let mark = try #require(PageRules.mark(season: 2, in: kept))
        #expect(await log.change(mark, at: Self.made, away: ["s1"]) == .sent)
        let watched = Self.state(true, day: 4)
        let begun = Self.state(at: 12, day: 5)
        setup.bristol.states.value.merge(["s1-2x1": watched, "s1-2x2": begun, "s1-2x3": UserData()]) { $1 }
        await log.flush(excluding: [])
        #expect(setup.bristol.marks == ["POST s1-2x2", "POST s1-2x3"] && log.waiting.isEmpty)
        #expect(setup.bristol.states.value["s1-2x1"] == watched)
        for id in ["s1-2x2", "s1-2x3"] {
            let now = try #require(setup.bristol.states.value[id])
            #expect(now.played && abs((now.lastPlayedDate ?? .distantPast).timeIntervalSince(Self.made)) < 1)
        }
        #expect(await log.change(mark, undoing: Self.made) == .sent)
        #expect(setup.bristol.states.value["s1-2x1"] == watched)
        #expect(["s1-2x2", "s1-2x3"].allSatisfy { setup.bristol.states.value[$0] == UserData() })
    }

    /// Finished on the TV while a phone with no connection still held an undo: the TV's is the newer word.
    @Test func aLaterPlayWinsOverAnUndoThatWaited() async throws {
        let setup = try Setup(Self.show), log = setup.log
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        let mark = try #require(PageRules.mark(season: 2, in: Self.show))
        await log.change(mark, at: Self.made, away: ["s1"])
        await log.change(mark, undoing: Self.made, away: ["s1"])
        let watched = UserData(played: true, lastPlayedDate: Date(timeIntervalSince1970: (Date.now + 86_400).timeIntervalSince1970.rounded()))
        setup.bristol.states.value["s1-2x2"] = watched
        let answer = try #require(setup.answer(Self.season).first { $0.id == "2x2" })
        #expect(log.project(answer) == answer)
        await log.flush(excluding: [])
        #expect(setup.bristol.states.value["s1-2x2"] == watched && setup.bristol.marks.isEmpty && log.waiting.isEmpty)
        #expect(setup.bristol.states.value["s1-2x4"] == Self.season[3].copies[0].item.userData)
    }

    /// Played between the mark and its Undo, seconds later: to its end and halfway on the TV, and here with no connection.
    /// That is the newer word on each; the others go back.
    @Test func whatWasPlayedSinceTheMarkStays() async throws {
        let setup = try Setup(Self.show), log = setup.log
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        let mark = try #require(PageRules.mark(season: 2, in: Self.show))
        #expect(await log.change(mark, at: Self.made) == .sent)
        let place = 900 * PlaybackClock.tick, since = Date(timeIntervalSince1970: (Self.made.timeIntervalSince1970 + 2).rounded())
        let finished = UserData(played: true, lastPlayedDate: since), begun = UserData(playbackPositionTicks: place, lastPlayedDate: since)
        setup.bristol.states.value["s1-2x3"] = finished
        setup.bristol.states.value["s1-2x2"] = begun
        await log.wait(.progress(ticks: place, at: since, finished: false), itemID: "s1-2x4", server: setup.servers[0])
        #expect(await log.change(mark, undoing: Self.made) == .sent)
        #expect(setup.bristol.states.value["s1-2x3"] == finished && setup.bristol.states.value["s1-2x2"] == begun)
        #expect(setup.edinburgh.states.value["s2-2x1"] == UserData() && setup.edinburgh.states.value["s2-2x3"] == UserData())
        let answer = setup.answer(Self.season)
        #expect(answer.map(log.project) == answer, "shown as it was before, though it was played")
        await log.flush(excluding: [])
        #expect(setup.bristol.states.value["s1-2x4"]?.playbackPositionTicks == place && log.waiting.isEmpty)
    }

    /// One server refuses one episode: the alert says so, that one goes back, and the rest stay marked.
    @Test func aRefusedEpisodeIsTakenBackAlone() async throws {
        let setup = try Setup(Self.show), log = setup.log
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        setup.bristol.faults.value = ["s1-2x4": 404]
        let mark = try #require(PageRules.mark(season: 2, in: Self.show))
        guard case .refused(let failure?) = await log.change(mark, at: Self.made) else { Issue.record("the refusal wasn't reported"); return }
        #expect(failure.title == "Couldn’t Mark as Watched" && failure.message == "Bristol didn’t save the change.")
        #expect(Self.season.map(log.project).map(\.isPlayed) == [true, true, true, false] && log.waiting.isEmpty)
        #expect(log.project(Self.season[3]) == Self.season[3])
    }

    /// Marked watched and then begun again, all without a connection: once both are sent the server has the place too, not
    /// the mark alone. The first had no date, and gets the mark's: the time the mark reached the server is after the play.
    @Test func aPlaceReachedAfterAMarkOutlastsIt() async throws {
        let setup = try Setup(Self.show), log = setup.log
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        let place = 900 * PlaybackClock.tick
        await log.change(try #require(PageRules.mark(season: 2, in: Self.show)), at: .now - 10, away: ["s1"])
        for id in ["s1-2x3", "s1-2x4"] {
            await log.wait(.progress(ticks: place, at: .now - 5, finished: false), itemID: id, server: setup.servers[0])
        }
        await log.flush(excluding: [])
        #expect(["s1-2x3", "s1-2x4"].allSatisfy { setup.bristol.states.value[$0]?.playbackPositionTicks == place })
        #expect(log.waiting.isEmpty && Self.show[4...].allSatisfy { log.project($0).copies[0].item.userData?.playbackPositionTicks == place })
    }

    /// A show's own mark carries no time: its server would put it on every episode, over the days they were watched on.
    @Test func onlyATitleWithoutADayGetsTheMarks() async throws {
        let show = MergedItem(id: "show", copies: [ItemCopy(serverID: "s1", item: BaseItem(id: "show", name: "Harbour Lights", serverID: "s1", type: .series))])
        let setup = try Setup(Self.show + [show]), log = setup.log
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        for title in [show, Self.show[4], Self.show[5]] { await log.change(title, .played(true)) }
        let dated = setup.bristol.transport.requests.filter { $0.url?.query()?.contains("datePlayed") == true }.map { $0.url!.lastPathComponent }
        #expect(setup.bristol.marks == ["POST show", "POST s1-2x3", "POST s1-2x4"] && dated == ["s1-2x3"])
    }

    // MARK: Home and downloads

    @Test func homeTakesItOnceAndSaysWhatFailed() async throws {
        let setup = try Setup(Self.show)
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        let home = HomeModel(cache: HomeCache(file: setup.folder.appending(path: "home.json")), titles: setup.log)
        let mark = try #require(PageRules.mark(season: 2, in: Self.show))
        await home.mark(mark, at: Self.made)
        #expect(home.watchedFeedback == 1 && home.watchedIssue == nil && setup.bristol.marks.count == 3)
        await home.mark(mark, undoing: Self.made)
        #expect(setup.holds(Self.show) && home.pendingTitleChanges().isEmpty)
        setup.edinburgh.faults.value[""] = 401
        await home.mark(mark)
        #expect(home.watchedIssueTitle == "Couldn’t Mark as Watched")
        #expect(home.watchedIssue == "Edinburgh didn’t save the change.")
        #expect(setup.edinburgh.transport.requests.filter { $0.httpMethod == "POST" }.count == 3, "a server that refuses the session was asked for each")
    }

    /// A download's own details go back too: offline, they are what Play and the lists go by.
    @Test func aDownloadGetsItsPlaceBack() throws {
        let store = DownloadStore(root: try scratchFolder(), freeSpace: { 1_000_000_000_000 })
        defer { try? FileManager.default.removeItem(at: store.root) }
        let item = Self.season[1].copies[0].item, before = try #require(item.userData)
        let manifest = DownloadManifest(itemID: item.id, serverID: "s1", sourceID: "ms", container: "mkv", total: 1)
        try store.create(manifest)
        store.saveItem(item, for: manifest)
        let file = SavedFile(store: store, manifest: manifest)
        file.saveChange(.played(true), at: Self.made)
        #expect(store.item(for: manifest)?.userData?.played == true)
        file.saveChange(.restored(before, at: Self.made), at: .now)
        #expect(store.item(for: manifest)?.userData == before)
        // Played offline since the mark: Undo leaves that.
        var played = item
        played.userData = UserData(playbackPositionTicks: 900 * PlaybackClock.tick,
            lastPlayedDate: Date(timeIntervalSince1970: (Self.made.timeIntervalSince1970 + 2).rounded()))
        store.saveItem(played, for: manifest)
        file.saveChange(.restored(before, at: Self.made), at: .now + 5)
        #expect(store.item(for: manifest)?.userData == played.userData)
    }
}
