import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// A mark, made here or on another device, asks the servers it was made on for the rows it can change. It asked every
/// server for all of Home: 13 questions with four libraries, 234 with thirty on each of three.
@MainActor @Suite final class OneMarkTests {
    private let folder = temporaryDirectory()
    private let clock = Locked(Date(timeIntervalSince1970: 1_800_000_000))
    deinit { try? FileManager.default.removeItem(at: folder) }
    private var cache: HomeCache { HomeCache(file: folder.appending(path: "home.json")) }

    private func signedIn(_ servers: [Jellyfin], as user: String = "alex") -> [SignedInServer] {
        servers.map { server in
            SignedInServer(
                id: server.id, name: server.id,
                client: JellyfinClient(
                    baseURL: URL(string: "https://\(server.id).example.com")!,
                    identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "t", userID: user,
                    transport: server.gate))
        }
    }
    /// Home over these servers, with all of it in and nothing asked since.
    private func home(_ servers: [Jellyfin], shelvesWithin limit: Duration = .seconds(10)) async -> HomeModel {
        let home = HomeModel(
            cache: cache, now: { [clock] in clock.value },
            fetch: { await HomeSnapshotBuilder.fetch($0, within: limit) })
        await home.replaceServers(signedIn(servers))
        await home.refresh()
        for server in servers { server.asked.value = [] }
        return home
    }
    /// What all of Home would be now, asked for anew, its servers in the order `home` has them.
    private func whole(like home: HomeModel, _ servers: [Jellyfin]) async throws -> HomeSnapshot {
        let shown = try #require(home.snapshot)
        var order: [String] = []
        for library in shown.libraries ?? [] where !order.contains(library.serverID) { order.append(library.serverID) }
        let asked = servers.map(\.asked.value)
        let clients = signedIn(servers)
        let answers = await HomeSnapshotBuilder.fetch(
            order.compactMap { id in
                clients.first { $0.id == id }.map { .init(id: id, client: $0.client) }
            })
        for (server, asked) in zip(servers, asked) { server.asked.value = asked }
        var builder = HomeSnapshotBuilder()
        let all = builder.combine(answers, servers: order, silent: [], previous: nil, savedAt: shown.savedAt)
        var whole = try #require(all)
        whole.spotlightAccounts = shown.spotlightAccounts
        return whole
    }
    /// Marked here, as a tile or a page does, and Home told.
    private func mark(_ title: MergedItem, _ watched: Bool, in home: HomeModel) async {
        let before = home.revision
        #expect(await home.markWatched(title, watched))
        await waitUntil { home.revision > before && !home.isRefreshing }
    }
    private func unwatchedFilm(in home: HomeModel) throws -> MergedItem {
        try #require(home.snapshot?.recentMovies.first { !$0.isPlayed })
    }
    /// How often each server was asked for the newest of a library.
    private func newest(_ servers: [Jellyfin]) -> [Int] {
        servers.map { server in server.asked.value.count { $0 == "Latest" } }
    }
    private func film(_ film: MergedItem, in home: HomeModel) -> MergedItem? {
        home.snapshot?.recentMovies.first { $0.id == film.id }
    }
    /// The films and shows of Recently Added, by the ID of each copy.
    private func listed(in home: HomeModel) -> Set<String> {
        let shelves = home.snapshot.map { $0.recentMovies + $0.recentShows } ?? []
        return Set(shelves.flatMap(\.copies).map(\.item.id))
    }

    /// A film Recently Added lists: Continue Watching, Next Up, and the watched and unwatched newest of its library. An
    /// episode whose show is on no shelf: the first two. However many servers there are.
    @Test(arguments: [1, 3]) func aMarkAsksForWhatItCanChange(count: Int) async throws {
        let server = Jellyfin("s1", [30, 30, 30, 30])
        let others = [Jellyfin("s2", [9, 5]), Jellyfin("s3", [9, 5])]
        let servers = [server] + others.prefix(count - 1)
        let home = await home(servers)
        let title = try #require(
            home.snapshot?.recentMovies.first { $0.copies.map(\.serverID) == ["s1"] && !$0.isPlayed })
        await mark(title, true, in: home)
        #expect(server.asked.value.sorted() == ["Latest", "Latest", "NextUp", "Resume"])
        #expect(film(title, in: home)?.isPlayed == true && home.snapshot?.hero.contains { $0.id == title.id } == false)
        #expect(try await home.snapshot == whole(like: home, servers))

        server.asked.value = []
        let listed = listed(in: home)
        let old = try #require(
            server.titles.first { $0.show.map(listed.contains) == false && !server.isWatched($0.id) })
        await mark(MergedItem(serverID: "s1", item: try server.item(old.id)), true, in: home)
        #expect(server.asked.value.sorted() == ["NextUp", "Resume"])
        #expect(try await home.snapshot == whole(like: home, servers))

        // Said by the server, an episode comes with its season. Whose that is, is one more question.
        server.asked.value = []
        server.leave(old.id)
        await home.titlesChanged(["s1": server.word(old.id)])
        #expect(server.asked.value.sorted() == ["Items", "NextUp", "Resume"])
        #expect(home.snapshot?.continueWatching.first?.representative.id == old.id)
        #expect(try await home.snapshot == whole(like: home, servers))
        #expect(others.allSatisfy { $0.asked.value.isEmpty })
    }

    /// A server says that titles were added, and not where: all of Home that it gives, and nothing of the others, each
    /// in its place. What was heard while nobody saw Home is asked for at the next return, however lately Home was
    /// asked.
    @Test func newTitlesAskTheirServerAlone() async throws {
        let servers = [Jellyfin("s1", [9, 5], seed: 1), Jellyfin("s2", [9, 5], seed: 2)]
        let home = await home(servers)
        // Nobody says a word of this one: it stands for what was added.
        servers[1].leave(servers[1].titles[3].id)
        servers[1].mark(servers[1].titles[4].id, !servers[1].isWatched(servers[1].titles[4].id))
        await home.titlesChanged(["s2": .all])
        #expect(newest(servers) == [0, 4] && servers[0].asked.value.isEmpty)
        #expect(try await home.snapshot == whole(like: home, servers))

        await home.refresh(unlessFresh: true)
        #expect(newest(servers) == [0, 4])
        home.note(["s2": .all])
        for _ in 0..<2 {
            await home.refresh(unlessFresh: true)
            #expect(newest(servers) == [4, 8])
        }
    }

    /// A library hidden in Settings isn't asked for its newest: a film that had just come there stood on Home for a
    /// moment. Once it shows again, its server is asked, and no other.
    @Test func aHiddenLibraryIsNotAskedForItsNewest() async throws {
        let servers = [Jellyfin("s1", [9, 5], seed: 1), Jellyfin("s2", [9, 5], seed: 2)]
        let home = await home(servers)
        let all = try #require(home.snapshot)
        let hidden = Locked<Set<LibraryID>>([LibraryID(server: "s2", item: "l0")])
        home.hidden = { hidden.value }
        await home.refresh()
        #expect(newest(servers) == [4, 2])
        #expect(home.snapshot?.recentMovies.flatMap(\.copies).contains { $0.serverID == "s2" } == false)
        #expect(home.snapshot?.recentShows == all.recentShows)

        for server in servers { server.asked.value = [] }
        await home.askForShown()
        #expect(servers.allSatisfy { $0.asked.value.isEmpty })
        hidden.value = []
        await home.askForShown()
        #expect(servers[0].asked.value.isEmpty && home.snapshot?.recentMovies == all.recentMovies)
        servers[1].asked.value = []
        await home.askForShown()
        #expect(servers[1].asked.value.isEmpty)
    }

    /// The same while its server is away: the others were asked for all of Home, over and over, until it was back.
    @Test func aLibraryShownAgainWaitsForItsServer() async throws {
        let servers = [Jellyfin("s1", [9, 5], seed: 1), Jellyfin("s2", [9, 5], seed: 2)]
        let home = await home(servers)
        func copies() -> Int? { home.snapshot?.recentMovies.flatMap(\.copies).count }
        let all = copies()
        let hidden = Locked<Set<LibraryID>>([LibraryID(server: "s2", item: "l0")])
        home.hidden = { hidden.value }
        await home.refresh()
        #expect(copies() == 9)
        servers[1].fault.value = 403
        await home.refresh()
        #expect(home.failingIDs == ["s2"])

        for server in servers { server.asked.value = [] }
        hidden.value = []
        await home.askForShown()
        #expect(servers.allSatisfy { $0.asked.value.isEmpty })
        servers[1].fault.value = nil
        await home.refresh(unlessFresh: false, only: "s2")
        #expect(servers[0].asked.value.isEmpty && copies() == 18 && all == 18)
    }

    /// One whose newest had no answer as it was shown again stayed away until a pull, or a return a minute later. It is
    /// asked for once more at the next return, however soon.
    @Test func aLibraryShownAgainIsAskedForOnceMore() async throws {
        let server = Jellyfin("s1", [9, 5])
        let home = await home([server])
        func films() -> Int? { home.snapshot?.recentMovies.count }
        let hidden = Locked<Set<LibraryID>>([LibraryID(server: "s1", item: "l0")])
        home.hidden = { hidden.value }
        await home.refresh()
        #expect(films() == 0)
        server.refused.value = "l0"
        hidden.value = []
        await home.askForShown()
        #expect(films() == 0)

        server.refused.value = nil
        server.asked.value = []
        for _ in 0..<2 { await home.refresh(unlessFresh: true) }
        #expect(films() == 9 && newest([server]) == [4])
    }

    /// What a server said behind another app, while all of Home was being asked for already: the return waited for that
    /// answer, which lacks it, and left it at that.
    @Test func aReturnDuringARefreshAsksForWhatItLacks() async throws {
        let servers = [Jellyfin("s1", [9, 5], seed: 1), Jellyfin("s2", [9, 5], seed: 2)]
        let home = await home(servers)
        servers[1].gate.hold { _ in true }
        let whole = Task { await home.refresh() }
        await servers[1].gate.untilHeld()
        home.note(["s2": .all])
        let back = Task.immediate { await home.refresh(unlessFresh: true) }
        servers[1].gate.open()
        await whole.value
        await back.value
        #expect(newest(servers) == [4, 8])
    }

    /// Both servers that have it, and not the third.
    @Test func aFilmOnTwoServersAsksBoth() async throws {
        let servers = [
            Jellyfin("s1", [9, 5], seed: 1), Jellyfin("s2", [9, 5], seed: 2), Jellyfin("s3", [0, 5], seed: 3),
        ]
        let home = await home(servers)
        let title = try unwatchedFilm(in: home)
        #expect(title.copies.count == 2)
        await mark(title, true, in: home)
        #expect(servers.map(\.asked.value.count) == [4, 4, 0])
        #expect(film(title, in: home)?.copies.count { $0.item.userData?.played == true } == 2)
    }

    /// Whatever is marked, wherever, Home is then the one a whole refresh would bring: the same titles in the same order,
    /// each with the same copies. Two servers with some of the same titles, more of them than a shelf holds.
    @Test(arguments: 0..<6) func homeIsWhatAWholeRefreshShows(seed: Int) async throws {
        var dice = Dice(seed: seed)
        let servers = ["s1", "s2"].enumerated().map { place, id in
            Jellyfin(id, [30, 26, 7, 24].map { Int.random(in: ($0 / 2)...$0, using: &dice) }, seed: seed * 2 + place)
        }
        let home = await home(servers)
        var listed: Set<String> = []
        for _ in 0..<40 {
            listed.formUnion(self.listed(in: home))
            let server = servers.randomElement(using: &dice)!
            let title = server.titles.randomElement(using: &dice)!
            let id = Int.random(in: 0..<5, using: &dice) == 0 ? title.show ?? title.id : title.id
            let watched = server.isWatched(id)
            let kind = Int.random(in: 0..<4, using: &dice)
            // An old title on no shelf until it is marked as unwatched joins its own with the next whole Home.
            if watched, kind != 1, !listed.contains(title.show ?? title.id) { continue }
            switch kind {
            case 0:
                await mark(MergedItem(serverID: server.id, item: try server.item(id)), !watched, in: home)
            case 1:
                // As Home has it, with every server's copy.
                let shown = home.snapshot.map { $0.continueWatching + $0.recentMovies + $0.recentShows } ?? []
                let title = try #require(shown.randomElement(using: &dice))
                await mark(title, !title.isPlayed, in: home)
            case 2:
                server.mark(id, !watched)
                await home.titlesChanged([server.id: server.word(id)])
            default:
                server.leave(title.id)
                await home.titlesChanged([server.id: server.word(title.id)])
            }
            #expect(try await home.snapshot == whole(like: home, servers))
        }
        #expect(servers.allSatisfy { !$0.asked.value.contains("UserViews") }, "all of Home was asked for")
    }

    /// Marked by mistake, a film older than the twenty newest watched ones leaves Recently Added. Undo brings it back.
    @Test func anUndoneMarkBringsItsFilmBack() async throws {
        let server = Jellyfin("s1", [60, 5])
        let films = server.titles.filter { $0.show == nil }.sorted { $0.day > $1.day }
        for (place, film) in films.enumerated() { server.mark(film.id, place < 20) }
        let home = await home([server])
        let before = home.snapshot?.recentMovies
        let last = try #require(before?.last)
        await mark(last, true, in: home)
        #expect(film(last, in: home) == nil)
        await mark(last, false, in: home)
        #expect(home.snapshot?.recentMovies == before)
    }

    /// As when a sync marks a library: what comes while a question is on its way is asked about in the next one.
    @Test func manyInARowAreAskedAboutTogether() async throws {
        let server = Jellyfin("s1", [30, 30, 30, 30])
        let home = await home([server])
        server.gate.hold { $0.url?.path == "/UserItems/Resume" }
        let words = server.titles.filter { $0.show == nil }.map { film in
            server.mark(film.id, true)
            return Task { await home.titlesChanged(["s1": server.word(film.id)]) }
        }
        await server.gate.untilHeld()
        server.gate.open()
        for word in words { await word.value }
        #expect(words.count == 60 && server.asked.value.count { $0 == "Resume" } <= 3)
        #expect(!server.asked.value.contains("UserViews"))
        #expect(try await home.snapshot == whole(like: home, [server]))
    }

    /// Made while all of Home is on its way, a mark may not be in it: it is asked about afterwards.
    @Test func aMarkDuringAWholeRefreshIsNotLost() async throws {
        let server = Jellyfin("s1", [9, 5])
        let home = await home([server])
        let title = try unwatchedFilm(in: home)
        server.gate.hold { $0.url?.path == "/Shows/NextUp" }
        let refresh = Task { await home.refresh() }
        await server.gate.untilHeld()
        await waitUntil { server.asked.value.count { $0 == "Latest" } == 4 }
        #expect(await home.markWatched(title, true))
        server.gate.open()
        await refresh.value
        await waitUntil { server.asked.value.count { $0 == "Resume" } == 2 && !home.isRefreshing }
        #expect(server.asked.value.count { $0 == "UserViews" } == 1 && film(title, in: home)?.isPlayed == true)
        #expect(try await home.snapshot == whole(like: home, [server]))
    }

    /// It is kept for the next launch, and is no newer than the last whole Home: coming back a minute after that one asks
    /// for all of it, whatever was marked meanwhile. So does the next launch.
    @Test func homeIsAsOldAsItsLastWholeAnswer() async throws {
        let server = Jellyfin("s1", [9, 5])
        let home = await home([server])
        let title = try unwatchedFilm(in: home)
        let since = clock.value
        clock.value += 50
        await mark(title, true, in: home)
        await home.saved()
        #expect(home.snapshot?.savedAt == since && cache.load()?.savedAt == since)
        clock.value += 20
        server.asked.value = []
        await home.refresh(unlessFresh: true)
        #expect(server.asked.value.contains("UserViews") && home.snapshot?.savedAt == clock.value)

        await mark(title, false, in: home)
        await home.saved()
        let next = HomeModel(cache: cache, now: { [clock] in clock.value })
        #expect(next.snapshot == home.snapshot && film(title, in: next)?.isPlayed == false)
        await next.replaceServers(signedIn([server]))
        server.asked.value = []
        await next.refresh(unlessFresh: true)
        #expect(server.asked.value.contains("UserViews"))
    }

    /// All of Home is asked for before there is one, for a word that names nothing, and for a collection, whose films
    /// nobody here knows.
    @Test func allOfHomeIsAskedForWhenNobodyKnowsWhatChanged() async throws {
        let server = Jellyfin("s1", [9, 5])
        let early = HomeModel(cache: cache)
        await early.replaceServers(signedIn([server]))
        await early.titlesChanged(["s1": server.word(server.titles[0].id)])
        #expect(server.asked.value.contains("UserViews") && early.snapshot?.recentMovies.count == 9)

        let home = await home([server])
        await home.titlesChanged(["s1": .init()])
        #expect(server.asked.value.count { $0 == "UserViews" } == 1)
        let films = BaseItem(id: "box", name: "The Harbour Collection", serverID: "s1", type: .boxSet)
        await mark(MergedItem(serverID: "s1", item: films), true, in: home)
        #expect(server.asked.value.count { $0 == "UserViews" } == 2)
    }

    /// Chosen while a mark's answer is on its way, the next person sees nothing of it. Nor are they asked about it alone:
    /// their first Home is a whole one.
    @Test func anAnswerAfterSwitchUserChangesNothing() async throws {
        let server = Jellyfin("s1", [9, 5])
        let home = await home([server])
        let title = try unwatchedFilm(in: home)
        server.gate.hold { $0.url?.path == "/UserItems/Resume" }
        #expect(await home.markWatched(title, true))
        await server.gate.untilHeld()
        await home.replaceServers(signedIn([server], as: "robin"))
        server.gate.open()
        try await Task.sleep(for: .milliseconds(100))
        #expect(home.snapshot == nil && cache.load() == nil && !home.isRefreshing)
        server.asked.value = []
        await home.titlesChanged(["s1": server.word(title.representative.id)])
        #expect(server.asked.value.contains("UserViews") && film(title, in: home)?.isPlayed == true)
    }

    /// The connection drops as the mark is through (0), or its server refuses the account (403) or the session (401) then.
    /// Home stays as it was, but for a session that ended: its titles go, and the other server's stay.
    @Test(arguments: [0, 403, 401]) func noAnswerToAMark(status: Int) async throws {
        let servers = [Jellyfin("s1", [9, 5], seed: 1), Jellyfin("s2", [9, 5], seed: 2)]
        let home = await home(servers)
        let before = home.snapshot
        let title = try unwatchedFilm(in: home)
        let mine = title.copies[0].item.id
        func theirs() -> [BaseItem] {
            (home.snapshot?.recentMovies ?? []).flatMap(\.copies).filter { $0.serverID == "s1" }.map(\.item)
        }
        servers[0].mark(mine, true)
        servers[0].fault.value = status
        await home.titlesChanged(["s1": servers[0].word(mine)])
        if status == 401 {
            #expect(home.signedOutIDs == ["s1"] && theirs().isEmpty && home.snapshot?.recentMovies.count == 9)
        } else {
            #expect(home.snapshot == before && home.refusedIDs == (status == 403 ? ["s1"] : []))
        }
        servers[0].fault.value = nil
        await home.refresh()
        #expect(home.failingIDs.isEmpty && theirs().count == 9)
        #expect(theirs().first { $0.id == mine }?.userData?.played == true)
    }

    /// After a film, or back in the app: what is under way is right while the newest are still on their way, over the Home
    /// that is up, and nothing is asked for twice. A film another device watched meanwhile isn't lost. The same after a mark.
    @Test func continueWatchingDoesNotWaitForTheNewest() async throws {
        let servers = [Jellyfin("s1", [9, 5], seed: 1), Jellyfin("s2", [9, 5], seed: 2)]
        let home = await home(servers)
        let before = try #require(home.snapshot)
        let title = try unwatchedFilm(in: home)
        try #require(title.copies.count == 2)
        let stopped = title.copies[0].item.id
        servers[0].leave(stopped)
        servers[1].mark(title.copies[1].item.id, true)
        for server in servers { server.gate.hold { $0.url?.path == "/Items/Latest" } }
        let refresh = Task { await home.refresh() }
        await waitUntil { home.snapshot?.continueWatching.first?.representative.id == stopped }
        #expect(home.isRefreshing && home.snapshot?.recentMovies == before.recentMovies)
        #expect(home.snapshot?.recentShows == before.recentShows && home.snapshot?.savedAt == before.savedAt)
        for server in servers { server.gate.open() }
        await refresh.value
        #expect(servers.allSatisfy { Set($0.asked.value.filter { $0 != "Latest" && $0 != "Items" }).count == 3 })
        #expect(servers.allSatisfy { $0.asked.value.count { $0 == "Resume" } == 1 })
        #expect(try await home.snapshot == whole(like: home, servers))

        // An episode of a show that is on a shelf, watched elsewhere: its season, the shelf and the show come in turn.
        let listed = listed(in: home)
        let episode = try #require(servers[0].titles.first { $0.show.map(listed.contains) == true })
        servers[0].leave(episode.id)
        servers[0].gate.hold { $0.url?.path == "/Items/Latest" }
        let told = Task { await home.titlesChanged(["s1": servers[0].word(episode.id)]) }
        await waitUntil { home.snapshot?.continueWatching.first?.representative.id == episode.id }
        #expect(home.isRefreshing)
        servers[0].gate.open()
        await told.value
        #expect(try await home.snapshot == whole(like: home, servers))
    }

    /// At launch the saved Home is up. What is under way joins it as each server says so, and the rest stays as saved: the
    /// order of the row, and a title's pictures, which are its first server's, whichever answers first.
    @Test(arguments: [0, 1]) func continueWatchingJoinsTheSavedHome(first: Int) async throws {
        // The same films and some of the same shows, and each has shows of its own.
        let servers = [Jellyfin("s1", [9, 8], seed: 1), Jellyfin("s2", [9, 5, 0, 8], seed: 2)]
        _ = await home(servers)
        let stopped = servers[first].titles[0].id
        servers[first].leave(stopped)
        servers[first].gate.hold { $0.url?.path == "/Items/Latest" }
        servers[1 - first].gate.hold { $0.url?.path != "/UserViews" }
        let home = HomeModel(cache: cache, now: { [clock] in clock.value })
        let saved = try #require(home.snapshot)
        await home.replaceServers(signedIn(servers))
        let refresh = Task { await home.refresh() }
        await waitUntil { home.snapshot?.continueWatching.first?.representative.id == stopped }
        #expect(home.isRefreshing && home.snapshot?.continueWatching.dropFirst() == saved.continueWatching[...])
        #expect(Set(saved.continueWatching.flatMap(\.copies).map(\.serverID)).count == 2)
        #expect(home.snapshot?.recentMovies == saved.recentMovies && home.snapshot?.recentShows == saved.recentShows)
        #expect(home.snapshot?.libraries == saved.libraries)
        for server in servers { server.gate.open() }
        await refresh.value
        #expect(try await home.snapshot == whole(like: home, servers))
    }

    /// Somebody chosen again has their own Home up at once, and none of it is held any more. It doesn't lose its newest to
    /// what is under way.
    @Test func whoIsChosenAgainKeepsTheirNewest() async throws {
        let server = Jellyfin("s1", [9, 5])
        let home = await home([server])
        let theirs = try #require(home.snapshot)
        await home.replaceServers(signedIn([server], as: "robin"))
        await home.refresh()
        await home.replaceServers(signedIn([server]))
        #expect(home.snapshot == theirs)
        let stopped = try unwatchedFilm(in: home).representative.id
        server.leave(stopped)
        server.gate.hold { $0.url?.path == "/Items/Latest" }
        let refresh = Task { await home.refresh() }
        await server.gate.untilHeld(4)
        try await Task.sleep(for: .milliseconds(50))
        #expect(home.snapshot?.recentMovies == theirs.recentMovies)
        server.gate.open()
        await refresh.value
        #expect(home.snapshot?.continueWatching.first?.representative.id == stopped)
    }

    /// The first Home comes whole: Continue Watching alone would jump down as the newest come in above it. And what was
    /// asked for the last person says nothing to the next.
    @Test func continueWatchingAloneIsNoFirstHome() async throws {
        let server = Jellyfin("s1", [9, 5])
        server.leave(server.titles[0].id)
        let home = HomeModel(cache: cache)
        await home.replaceServers(signedIn([server]))
        server.gate.hold { $0.url?.path == "/Items/Latest" }
        let first = Task { await home.refresh() }
        await server.gate.untilHeld(4)
        try await Task.sleep(for: .milliseconds(50))
        #expect(home.snapshot == nil)
        server.gate.open()
        await first.value
        #expect(home.snapshot?.continueWatching.first?.representative.id == server.titles[0].id)

        server.gate.hold { $0.url?.path == "/UserItems/Resume" }
        let second = Task { await home.refresh() }
        await server.gate.untilHeld()
        await home.replaceServers(signedIn([server], as: "robin"))
        server.gate.open()
        await second.value
        try await Task.sleep(for: .milliseconds(50))
        #expect(home.snapshot == nil)
    }

    /// Shows that come later than Home waits for join where their server stands. They put its copies first, and films
    /// changed to its pictures.
    @Test func aLateShelfMovesNothingElse() async throws {
        let servers = [Jellyfin("s1", [9, 5], seed: 1), Jellyfin("s2", [9, 5], seed: 2)]
        servers[1].gate.hold { $0.url?.query()?.contains("parentId=l1&") == true }
        let home = await home(servers, shelvesWithin: .milliseconds(200))
        let films = try #require(home.snapshot?.recentMovies)
        #expect(films.first?.copies.map(\.serverID) == ["s1", "s2"])
        servers[1].gate.open()
        await waitUntil { home.snapshot?.recentShows.contains { $0.copies.contains { $0.serverID == "s2" } } == true }
        #expect(home.snapshot?.recentMovies == films)
    }

    /// Shows its server still hadn't answered with when a film was marked aren't lost to the mark. Nor does the next mark
    /// ask for the films again, which had come in time.
    @Test func aShelfStillOnItsWayJoins() async throws {
        let server = Jellyfin("s1", [9, 5])
        server.gate.hold { $0.url?.query()?.contains("parentId=l1&") == true }
        let home = await home([server], shelvesWithin: .milliseconds(200))
        await waitUntil { home.snapshot?.recentMovies.isEmpty == false }
        let title = try unwatchedFilm(in: home)
        await mark(title, true, in: home)
        await waitUntil { film(title, in: home)?.isPlayed == true }
        #expect(home.snapshot?.recentShows.isEmpty == true)
        server.gate.open()
        await waitUntil { home.snapshot?.recentShows.count == 5 }
        #expect(try await home.snapshot == whole(like: home, [server]))
        server.asked.value = []
        await mark(try #require(home.snapshot?.recentShows.first), true, in: home)
        #expect(server.asked.value.count { $0 == "Latest" } == 2)
    }
}

/// The same numbers for the same seed.
private struct Dice: RandomNumberGenerator {
    private var state: UInt64
    init(seed: Int) { state = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15 &+ 1 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

/// One server, which answers Home's questions by what has been watched there, as Jellyfin 10.11 does. A film or an
/// episode came each day, in an order of its own; its libraries hold films and shows in turn.
private final class Jellyfin: Sendable {
    struct Title: Sendable {
        let id: String, name: String, library: Int, day: Int
        /// The same on every server that has it.
        let tmdb: Int
        /// An episode's, of which there are three in one season.
        var show: String?
        var number = 1
        var season: String? { show.map { "\($0)-season" } }
    }
    private struct State: Sendable {
        /// When each was watched, or stopped halfway, in turn.
        var turn = 0, watched: [String: Int] = [:], left: [String: Int] = [:]
    }

    let id: String
    let titles: [Title]
    /// Everything with an ID: a title itself, and the episodes of a season and of a show.
    private let held: [String: [Title]]
    private let libraries: Int
    private let state = Locked(State())
    /// What it was asked for Home, in turn.
    let asked = Locked<[String]>([])
    /// What it answers Home's questions with instead: a status, or 0 for no answer.
    let fault = Locked<Int?>(nil)
    /// The library whose newest it has no answer for.
    let refused = Locked<String?>(nil)
    let gate: GatedTransport

    /// `counts`: how many films or shows each library has. Two servers have the same ones as far as both go.
    init(_ id: String, _ counts: [Int], seed: Int = 0) {
        var dice = Dice(seed: seed + 100)
        var titles: [Title] = []
        var days = Array(1...(1 + 3 * counts.reduce(0, +))).shuffled(using: &dice)
        for (library, count) in counts.enumerated() {
            for number in 0..<count {
                let key = "\(id)-\(library)-\(number)"
                let tmdb = library * 1000 + number * 10
                let isShow = library % 2 == 1
                let name = "\(isShow ? "Show" : "Film") \(library)-\(number)"
                for part in 1...(isShow ? 3 : 1) {
                    titles.append(
                        Title(
                            id: isShow ? "\(key)-\(part)" : key, name: name, library: library, day: days.removeLast(),
                            tmdb: tmdb + part, show: isShow ? key : nil, number: part))
                }
            }
        }
        (self.id, self.titles, libraries) = (id, titles, counts.count)
        held = titles.reduce(into: [:]) { held, title in
            for id in [title.id, title.show, title.season].compactMap(\.self) { held[id, default: []].append(title) }
        }
        let answer = Locked<(@Sendable (URLRequest) throws -> (Int, Data))?>(nil)
        gate = GatedTransport(FakeTransport { try answer.value!($0) })
        // Some of it is watched already.
        for title in titles where Int.random(in: 0..<3, using: &dice) == 0 { mark(title.id, true) }
        answer.value = { [self] in try self.answer($0) }
    }

    func isWatched(_ id: String) -> Bool {
        let watched = state.value.watched
        return held[id]!.allSatisfy { watched[$0.id] != nil }
    }
    func mark(_ id: String, _ watched: Bool) {
        var now = state.value
        for title in held[id] ?? [] {
            now.turn += 1
            now.watched[title.id] = watched ? now.turn : nil
            now.left[title.id] = nil
        }
        state.value = now
    }
    func leave(_ id: String) {
        var now = state.value
        now.turn += 1
        now.left[id] = now.turn
        state.value = now
    }
    /// What its socket says of a change: each title, and what it is in.
    func word(_ id: String) -> HomeSnapshotBuilder.Changed {
        .init(titles: Set(held[id]!.map(\.id)), folders: Set(held[id]!.map { $0.season ?? "folder" }))
    }
    func item(_ id: String) throws -> BaseItem {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(BaseItem.self, from: Data(json(id, state.value).utf8))
    }

    private func answer(_ request: URLRequest) throws -> (Int, Data) {
        let path = request.url!.path.split(separator: "/").map(String.init)
        let now = state.value
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(items.map { ($0.name, $0.value ?? "") }) { $1 }
        func page(_ list: [String]) -> (Int, Data) {
            (200, Data(#"{"Items":[\#(list.joined(separator: ","))],"TotalRecordCount":\#(list.count)}"#.utf8))
        }
        switch path[0] {
        case "System": return (200, Data(#"{"Id":"\#(id)","ServerName":"Bristol","Version":"10.11.0"}"#.utf8))
        case "UserPlayedItems":
            mark(path[1], request.httpMethod == "POST")
            return (200, Data())
        case "UserItems" where path.count == 3:
            return (200, Data(#"{"PlaybackPositionTicks":0,"Played":false,"IsFavorite":false}"#.utf8))
        // A title by itself, and a search for the other servers' copies of it.
        case "Items" where path.count == 2 && path[1] != "Latest":
            return held[path[1]] == nil ? (404, Data()) : (200, Data(json(path[1], now).utf8))
        case "Items" where query["searchTerm"] != nil: return page([])
        default: break
        }
        asked.value.append(path.last!)
        if let fault = fault.value {
            guard fault > 0 else { throw JellyfinError.unreachable }
            return (fault, Data())
        }
        switch path.last! {
        case "UserViews":
            return page(
                (0..<libraries).map { library in
                    let kind = library % 2 == 0 ? "movies" : "tvshows"
                    return #"{"Id":"l\#(library)","Name":"Library \#(library)","ServerId":"\#(id)","#
                        + #""Type":"CollectionFolder","CollectionType":"\#(kind)"}"#
                })
        case "Resume": return page(now.left.sorted { $0.value > $1.value }.prefix(20).map { json($0.key, now) })
        case "NextUp":
            let begun = Dictionary(grouping: titles.filter { $0.show != nil && now.watched[$0.id] != nil }) { $0.show! }
            let next = begun.compactMap { show, seen -> (turn: Int, id: String)? in
                let last = seen.map(\.number).max()!
                let turn = seen.compactMap { now.watched[$0.id] }.max()!
                return held[show]!.first { $0.number > last }.map { (turn, $0.id) }
            }
            return page(next.sorted { $0.turn > $1.turn }.prefix(20).map { json($0.id, now) })
        case "Latest" where query["parentId"] == refused.value: return (500, Data())
        case "Latest":
            let theirs = titles.filter { title in
                "l\(title.library)" == query["parentId"]
                    && (now.watched[title.id] != nil) == (query["isPlayed"] == "true")
            }
            // Several new episodes come as their show.
            var order: [String] = []
            var groups: [String: [String]] = [:]
            for title in theirs.sorted(by: { $0.day > $1.day }) {
                let key = title.show ?? title.id
                if groups[key] == nil { order.append(key) }
                groups[key, default: []].append(title.id)
            }
            let list = order.prefix(20).map { json(groups[$0]!.count == 1 ? groups[$0]![0] : $0, now) }
            return (200, Data("[\(list.joined(separator: ","))]".utf8))
        default:
            let ids = (query["ids"] ?? "").split(separator: ",").map(String.init)
            return page(ids.filter { held[$0] != nil }.map { json($0, now) })
        }
    }

    private func json(_ id: String, _ now: State) -> String {
        func day(_ day: Int) -> String {
            Date(timeIntervalSince1970: 1_700_000_000 + Double(day) * 86_400).formatted(.iso8601)
        }
        let theirs = held[id]!
        let title = theirs[0]
        let days = theirs.map(\.day)
        let isOne = title.id == id
        let type = title.show == nil ? "Movie" : isOne ? "Episode" : id == title.show ? "Series" : "Season"
        let unwatched = theirs.count { now.watched[$0.id] == nil }
        let last = theirs.map { max(now.watched[$0.id] ?? 0, now.left[$0.id] ?? 0) }.max()!
        var data = [#""Played":\#(unwatched == 0)"#, #""IsFavorite":false"#]
        data.append(#""PlaybackPositionTicks":\#(isOne && now.left[id] != nil ? 100 : 0)"#)
        if !isOne { data.append(#""UnplayedItemCount":\#(unwatched)"#) }
        if last > 0 { data.append(#""LastPlayedDate":"\#(day(5000 + last))""#) }
        var fields = [#""Id":"\#(id)","ServerId":"\#(self.id)","Type":"\#(type)","Name":"\#(title.name)""#]
        fields.append(
            #""ProductionYear":2019,"ProviderIds":{"Tmdb":"\#(type)\#(title.tmdb)"},"BackdropImageTags":["b"]"#)
        fields.append(#""DateCreated":"\#(day(days.min()!))","UserData":{\#(data.joined(separator: ","))}"#)
        if let show = title.show, let season = title.season {
            if type == "Series" {
                fields.append(#""DateLastMediaAdded":"\#(day(days.max()!))""#)
            } else {
                fields.append(#""SeriesId":"\#(show)","SeriesName":"\#(title.name)","SeasonId":"\#(season)""#)
                fields.append(#""ParentIndexNumber":1,"IndexNumber":\#(title.number)"#)
            }
        }
        return "{\(fields.joined(separator: ","))}"
    }
}
