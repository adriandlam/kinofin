import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

private func logItem(_ name: String, server: String = "s1", type: String = "Movie", favorite: Bool = false, resume: Int64 = 0) -> BaseItem {
    var item = BaseItem(id: "\(server)-\(name)", name: name, serverID: server, type: ItemKind(rawValue: type))
    item.providerIDs = ["Tmdb": name]
    item.userData = UserData(playbackPositionTicks: resume, isFavorite: favorite)
    return item
}
private func logTitle(_ items: BaseItem...) -> MergedItem {
    MergedItem(id: items[0].name, copies: items.map { ItemCopy(serverID: $0.serverID, item: $0) })
}
/// A server whose library holds `items`. `writes` answers a watched or favourite change: a status, or nil when the
/// server is away.
private func logTransport(_ items: [BaseItem] = [], writes: Locked<Int?> = Locked(204)) -> FakeTransport {
    FakeTransport { request in
        let path = request.url?.path ?? ""
        if path.hasPrefix("/UserPlayedItems/") || path.hasPrefix("/UserFavoriteItems/") {
            guard let status = writes.value else { throw JellyfinError.unreachable }
            return (status, Data())
        }
        var library = BaseItem(id: "movies", name: "Movies", serverID: "s1", type: "CollectionFolder")
        library.collectionType = "movies"
        let listed = path == "/UserViews" ? [library] : items
        let json: [String: Any] = ["Items": try listed.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) }, "TotalRecordCount": listed.count]
        return (200, try JSONSerialization.data(withJSONObject: json))
    }
}
private func logServer(_ id: String, user: String = "alex", transport: any HTTPTransport) -> SignedInServer {
    SignedInServer(id: id, name: id == "s1" ? "Bristol" : "Edinburgh", client: JellyfinClient(
        baseURL: URL(string: "https://\(id).example.com")!, identity: ClientIdentity(deviceID: "phone", deviceName: "iPhone"),
        token: "token-\(id)", userID: user, transport: transport))
}
private func logDefaults() -> UserDefaults {
    let name = "log-\(UUID().uuidString)"
    let defaults = testDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}
private func isWrite(_ request: URLRequest) -> Bool {
    request.url?.path.hasPrefix("/UserPlayedItems/") == true || request.url?.path.hasPrefix("/UserFavoriteItems/") == true
}

@MainActor @Suite struct TitleStateLogTests {
    /// A list is never told of a change: it shows it because it is read through the log, and asked for again while
    /// the servers still say otherwise it keeps showing it.
    @Test func aChangeShowsOnAListReadAfterItAndOutlastsAReload() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let gate = GatedTransport(logTransport([logItem("Arrival"), logItem("Cargo")]))
        let servers = [logServer("s1", transport: gate)]
        let log = TitleStateLog(folder: folder)
        log.replaceServers(servers)
        let grid = LibraryGridModel(kind: .movies, defaults: logDefaults(), cache: HomeCache(file: folder.appending(path: "home.json")))
        await grid.load(servers: servers, failing: [])
        func shown() -> [String] { grid.projectedItems(log.project).filter(\.isFavorite).map(\.title) }
        let arrival = try #require(grid.all.first { $0.title == "Arrival" })
        #expect(shown().isEmpty)

        gate.hold(isWrite)
        let change = Task { await log.change(arrival, .favorite(true)) }
        await gate.untilHeld()
        #expect(shown() == ["Arrival"], "the list waited on the server")
        await grid.load(servers: servers, failing: [], force: true)
        #expect(shown() == ["Arrival"], "the list asked for again took the change back off")
        gate.open()
        #expect(await change.value == .sent)
        #expect(shown() == ["Arrival"] && log.waiting.isEmpty)
    }

    /// Two servers with one provider's list have the same channel IDs, and another channel's heart.
    @Test func aChannelsHeart() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (one, other) = (logTransport(), logTransport())
        let log = TitleStateLog(folder: folder)
        log.replaceServers([logServer("s1", transport: one), logServer("s2", transport: other)])
        func channel(on server: String) -> BaseItem {
            BaseItem(id: "news", name: "Harbour News", serverID: server, type: .channel)
        }
        let news = MergedItem(serverID: "s1", item: channel(on: "s1"))
        #expect(await log.change(news, .favorite(true)) == .sent)
        #expect(one.requests.filter(isWrite).count == 1 && other.requests.isEmpty)
        #expect(log.shown(channel(on: "s1"), server: "s1").userData?.isFavorite == true)
        #expect(log.shown(channel(on: "s2"), server: "s2").userData?.isFavorite != true)
        #expect(log.newFavorites.isEmpty, "the Favorites grid is of movies and shows")
    }

    /// From the first mark until the app quit, every title of every list was taken apart and put together again whenever a
    /// list was read. Now only those a change is about, or a place that waits for its server, and each shows what it did.
    @Test func onlyWhatAChangeIsAboutIsMadeAnew() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let servers = ["s1", "s2"].map { logServer($0, transport: logTransport()) }
        let log = TitleStateLog(folder: folder)
        log.replaceServers(servers)
        var pilot = logItem("Pilot", type: "Episode")
        pilot.seriesID = "s1-Harbour"
        let marked = logTitle(logItem("Arrival"), logItem("Arrival", server: "s2"))
        let show = logTitle(logItem("Harbour", type: "Series"))
        let waiting = logTitle(logItem("Cargo", server: "s2"))
        let others = (0..<5).map { logTitle(logItem("Other \($0)", resume: Int64($0))) }
        let all = others + [marked, logTitle(pilot), show, waiting]
        await log.change(marked, .played(true))
        await log.change(show, .played(true))
        await log.wait(.progress(ticks: 600, at: .now, finished: false), itemID: "s2-Cargo", server: servers[1])

        // The same list of copies in memory, not one like it.
        func isItself(_ title: MergedItem, _ other: MergedItem) -> Bool {
            func place(_ title: MergedItem) -> UnsafePointer<ItemCopy>? {
                title.copies.withUnsafeBufferPointer { $0.baseAddress }
            }
            return place(title) == place(other)
        }
        let copyByCopy = all.map { title in
            MergedItem(
                id: title.id,
                copies: title.copies.map {
                    ItemCopy(serverID: $0.serverID, item: log.shown($0.item, server: $0.serverID))
                })
        }
        for shown in [log.shown(all), all.map { log.shown($0) }] {
            #expect(zip(shown, all).filter { isItself($0, $1) }.map(\.0) == others)
            #expect(shown == copyByCopy)
            #expect(shown[5...7].allSatisfy(\.isPlayed) && shown[8].resumeTicks == 600)
        }
        // The next change is seen by a list that has been read already.
        await log.change(others[0], .favorite(true))
        #expect(log.shown(all)[0].isFavorite && !isItself(log.shown(all)[0], all[0]))
    }

    /// A favourite for a server that's away waits in that account's queue: lists show it, the next launch too, and
    /// it goes when the server answers.
    @Test func aChangeWaitingForItsServerShowsUntilItIsSent() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let writes = Locked<Int?>(nil)
        let transport = logTransport(writes: writes)
        let item = logTitle(logItem("Arrival"))
        let log = TitleStateLog(folder: folder)
        log.replaceServers([logServer("s1", transport: transport)])
        #expect(await log.change(item, .favorite(true)) == .waiting)
        #expect(log.project(item).isFavorite && log.waiting.map(\.serverID) == ["s1"])

        let relaunched = TitleStateLog(folder: folder)
        relaunched.replaceServers([logServer("s1", user: "sam", transport: transport)])
        #expect(!relaunched.project(item).isFavorite, "another person on the server was shown this one's change")
        relaunched.replaceServers([logServer("s1", transport: transport)])
        #expect(relaunched.project(item).isFavorite)
        writes.value = 204
        await relaunched.flush(excluding: [])
        #expect(relaunched.waiting.isEmpty && relaunched.project(item).isFavorite)
        #expect(transport.requests.last?.url?.path == "/UserFavoriteItems/s1-Arrival")
    }

    /// A film tells its server where it is every ten seconds: with a mark waiting for another one, each time drew every list
    /// again.
    @Test func aReportDrawsNothingAgainWhileAMarkWaits() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let servers = [
            logServer("s1", transport: logTransport(writes: Locked(nil))), logServer("s2", transport: logTransport()),
        ]
        let log = TitleStateLog(folder: folder)
        log.replaceServers(servers)
        let arrival = logTitle(logItem("Arrival"))
        _ = await log.change(arrival, .favorite(true))
        let before = log.revision
        #expect(log.shown(arrival).isFavorite && log.waiting.count == 1)
        for _ in 0..<3 { await log.wait(nil, itemID: "s2-Cargo", server: servers[1]) }
        #expect(log.revision == before && log.shown(arrival).isFavorite)
        // Gone with the person who made it, and there again as they come back.
        log.replaceServers([])
        #expect(!log.shown(arrival).isFavorite && log.waiting.isEmpty)
        log.replaceServers(servers)
        #expect(log.shown(arrival).isFavorite && log.waiting.count == 1)
    }

    /// A mark is in the queue's file while its copies are still being looked for. A Home refresh ending then sent it, and it
    /// sent itself again: Jellyfin's Trakt plugin counts each.
    @Test func aMarkOnItsWayIsNotSentByARefreshToo() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let transport = logTransport([logItem("Arrival")])
        let gate = GatedTransport(transport)
        let log = TitleStateLog(folder: folder)
        log.replaceServers([logServer("s1", transport: gate)])
        gate.hold { $0.url?.path.hasPrefix("/Items/") == true }
        let mark = Task { await log.change(logTitle(logItem("Arrival")), .played(true)) }
        await gate.untilHeld()
        await log.flush(excluding: [])
        gate.open()
        #expect(await mark.value == .sent)
        #expect(log.waiting.isEmpty && transport.requests.filter(isWrite).count == 1)
    }

    /// The Mac's lists: a position that couldn't reach its server shows over what the server last said, and
    /// `project` alone (the iPhone's) leaves it off.
    @Test func shownCarriesAPositionWaitingForItsServer() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let server = logServer("s1", transport: logTransport())
        let item = logItem("Arrival")
        let title = logTitle(item)
        let log = TitleStateLog(folder: folder)
        log.replaceServers([server])
        #expect(log.shown(title) == title && log.shown([title]) == [title])
        await log.wait(.progress(ticks: 900, at: Date(timeIntervalSince1970: 1_800_000_000), finished: false), itemID: item.id, server: server)
        #expect(log.shown(title).copies[0].item.userData?.playbackPositionTicks == 900)
        #expect(log.shown([title]).map { $0.copies[0].item.userData?.playbackPositionTicks } == [900])
        #expect(log.shown(item, server: "s1").userData?.playbackPositionTicks == 900)
        #expect(log.project(title).copies[0].item.userData?.playbackPositionTicks == 0)
    }

    /// A mark on a show says nothing of an episode its server added later: each new one had a tick and stood in no row,
    /// until Kinofin was quit. One that waits for its server marks all that is there when it lands.
    @Test func anEpisodeAddedAfterItsShowWasMarkedIsUnwatched() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let writes = Locked<Int?>(nil)
        let log = TitleStateLog(folder: folder)
        log.replaceServers([logServer("s1", transport: logTransport(writes: writes))])
        let show = logItem("Harbour Lights", type: "Series")
        func episode(_ added: Date?) -> BaseItem {
            var episode = logItem("Pilot", type: "Episode")
            (episode.seriesID, episode.dateCreated) = (show.id, added)
            return episode
        }
        func watched(_ added: Date?) -> Bool? { log.project(episode(added), server: "s1").userData?.played }
        await log.change(logTitle(show), .played(true), skipping: ["s1"], away: ["s1"])
        #expect(log.waiting.count == 1 && watched(.now - 60) == true && watched(.now + 60) == true)
        writes.value = 204
        await log.change(logTitle(show), .played(true))
        #expect(log.waiting.isEmpty)
        #expect(watched(.now - 60) == true && watched(nil) == true && watched(.now + 60) == false)
        // Recently Added has the show as new as its newest episode.
        var there = show
        there.dateCreated = .now - 60
        #expect(log.project(logTitle(there)).isPlayed)
        there.dateCreated = .now + 60
        #expect(!log.project(logTitle(there)).isPlayed)
        // Any other list has it under the day the server first saw it.
        (there.dateCreated, there.dateLastMediaAdded) = (.now - 600, .now - 60)
        #expect(log.project(logTitle(there)).isPlayed)
        there.dateLastMediaAdded = .now + 60
        #expect(!log.project(logTitle(there)).isPlayed)
    }

    /// A server that says no: the change comes back off every list, and the caller is told, with the words to say.
    @Test func aRefusedChangeIsReportedAndRolledBack() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let gate = GatedTransport(logTransport(writes: Locked(400)))
        let item = logTitle(logItem("Arrival", resume: 600))
        let log = TitleStateLog(folder: folder)
        log.replaceServers([logServer("s1", transport: gate)])

        gate.hold(isWrite)
        let watched = Task { await log.change(item, .played(true)) }
        await gate.untilHeld()
        #expect(log.project(item).isPlayed && log.project(item).resumeTicks == nil)
        gate.open()
        guard case .refused(let failure?) = await watched.value else { Issue.record("the refusal wasn't reported"); return }
        #expect(failure.title == "Couldn’t Mark as Watched" && failure.message == "Bristol didn’t save the change.")
        #expect(log.project(item) == item && log.waiting.isEmpty)

        #expect(await log.change(item, .favorite(true)) == .refused(nil))
        #expect(log.project(item) == item && log.newFavorites.filter(\.isFavorite).isEmpty && log.waiting.isEmpty)
    }

    /// A watched mark is in the queue's file before its server answers, so quitting during a slow send doesn't lose
    /// it; once the server takes it, or says no, it waits no more.
    @Test func aWatchedMarkIsSavedBeforeItIsSent() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let writes = Locked<Int?>(204)
        let gate = GatedTransport(logTransport(writes: writes))
        let servers = [logServer("s1", transport: gate)]
        let item = logTitle(logItem("Arrival"))
        let log = TitleStateLog(folder: folder)
        log.replaceServers(servers)
        /// What the next launch would find waiting.
        func onDisk() -> [StateChange] {
            let relaunched = TitleStateLog(folder: folder)
            relaunched.replaceServers(servers)
            return relaunched.waiting
        }

        gate.hold(isWrite)
        let marking = Task { await log.change(item, .played(true)) }
        await gate.untilHeld()
        #expect(onDisk().map(\.itemID) == ["s1-Arrival"] && onDisk().map(\.kind) == [.played(true)], "quitting now would lose the mark")
        gate.open()
        #expect(await marking.value == .sent)
        #expect(onDisk().isEmpty && log.waiting.isEmpty)

        writes.value = 400
        guard case .refused = await log.change(item, .played(true)) else { Issue.record("the refusal wasn't reported"); return }
        #expect(onDisk().isEmpty && log.waiting.isEmpty)
    }

    /// A place from a flight outlasts a no that passes: a 403 for an account outside its hours, and the 404 a proxy gives
    /// for a server that is off. One that lasts ends it: the title is gone, or the account may keep no places.
    @Test(arguments: [403, 404]) func aPlaceOutlastsARefusalThatPasses(status: Int) async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let lasts = Locked(false)
        let server = logServer("s1", transport: FakeTransport { request in
            switch request.url?.path {
            case "/System/Info/Public" where lasts.value || status == 403:
                (200, Data(#"{"Id":"s1","ServerName":"Bristol","Version":"12.4.0"}"#.utf8))
            case "/Users/Me" where lasts.value: (200, Data(#"{"Policy":{}}"#.utf8))
            default: (status, Data())
            }
        })
        let log = TitleStateLog(folder: folder)
        log.replaceServers([server])
        await log.wait(.progress(ticks: 900, at: .now, finished: false), itemID: "film", server: server)
        await log.flush(excluding: [])
        #expect(log.waiting.count == 1)
        lasts.value = true
        await log.flush(excluding: [])
        #expect(log.waiting.isEmpty)
    }

    /// It is there before the other servers are searched for more copies too, and before the change ahead of it is done: a
    /// server that was off took twenty seconds, and quitting meanwhile lost the mark with nothing said.
    @Test(arguments: [StateChange.Kind.played(true), .favorite(true)])
    func aChangeIsSavedBeforeItsOtherCopiesAreLookedFor(_ kind: StateChange.Kind) async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let gate = GatedTransport(logTransport())
        let servers = [logServer("s1", transport: gate), logServer("s2", transport: gate)]
        let log = TitleStateLog(folder: folder)
        log.replaceServers(servers)
        func onDisk() -> [StateChange] {
            let relaunched = TitleStateLog(folder: folder)
            relaunched.replaceServers(servers)
            return relaunched.waiting
        }
        gate.hold { !isWrite($0) }
        let first = Task { await log.change(logTitle(logItem("Arrival")), kind) }
        await gate.untilHeld()
        let second = Task { await log.change(logTitle(logItem("Cargo")), kind) }
        await waitUntil { onDisk().count == 2 }
        #expect(onDisk().map(\.itemID) == ["s1-Arrival", "s1-Cargo"] && onDisk().allSatisfy { $0.kind == kind }, "quitting now would lose them")
        gate.open()
        #expect(await [first.value, second.value] == [.sent, .sent])
        #expect(onDisk().isEmpty && log.waiting.isEmpty)
    }

    /// One write after another: the second tap shows at once and is what the server is left with.
    @Test func twoQuickWatchedTogglesEndInTheLastState() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let transport = logTransport()
        let gate = GatedTransport(transport)
        let item = logTitle(logItem("Arrival"))
        let log = TitleStateLog(folder: folder)
        log.replaceServers([logServer("s1", transport: gate)])
        gate.hold(isWrite)
        let on = Task { await log.change(item, .played(true)) }
        await gate.untilHeld()
        let off = Task { await log.change(item, .played(false)) }
        await waitUntil { !log.project(item).isPlayed }
        #expect(gate.held == 1, "the second write didn't wait for the first")
        gate.open()
        #expect(await on.value == .sent)
        #expect(await off.value == .sent)
        #expect(!log.project(item).isPlayed)
        #expect(transport.requests.filter(isWrite).map(\.httpMethod) == ["POST", "DELETE"])
    }

    /// The Mac's rule, on every device: a title just made a favourite is in an open Favorites list, in its place,
    /// and one taken out leaves it.
    @Test func aNewFavouriteJoinsAnOpenFavoritesList() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let servers = [logServer("s1", transport: logTransport([logItem("Arrival", favorite: true), logItem("Cargo", favorite: true)]))]
        let log = TitleStateLog(folder: folder)
        log.replaceServers(servers)
        let grid = LibraryGridModel(kind: .favorites, defaults: logDefaults(), cache: HomeCache(file: folder.appending(path: "home.json")))
        grid.choice = GridChoice(sort: .title, ascending: true)
        await grid.load(servers: servers, failing: [])
        func shown() -> [String] { grid.projectedItems(log.project, adding: log.newFavorites).map(\.title) }
        #expect(shown() == ["Arrival", "Cargo"])
        await log.change(logTitle(logItem("Badlands")), .favorite(true))
        #expect(shown() == ["Arrival", "Badlands", "Cargo"])
        // One the list has already, there under another server's ID for it.
        await log.change(MergedItem(id: "another", copies: logTitle(logItem("Cargo")).copies), .favorite(true))
        #expect(shown() == ["Arrival", "Badlands", "Cargo"])
        // An episode is a favourite too, but Favorites lists movies and shows.
        await log.change(logTitle(logItem("Pilot", type: "Episode")), .favorite(true))
        await log.change(try #require(grid.all.first), .favorite(false))
        #expect(shown() == ["Badlands", "Cargo"])
        await log.change(logTitle(logItem("Badlands")), .favorite(false))
        #expect(shown() == ["Cargo"])
    }

    /// The Mac kept one queue for everyone: each change in it goes to the person in use on its server, once, and one
    /// for a server nobody is signed in to stays until somebody is.
    @Test func theMacsSharedQueueIsAdoptedByAccount() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shared = folder.appending(path: "state-queue.json")
        let at = Date(timeIntervalSince1970: 2_000_000_000)
        let old = [StateChange(kind: .favorite(true), itemID: "s1-Arrival", serverID: "s1"),
            StateChange(kind: .progress(ticks: 900, at: at, finished: false), itemID: "s2-Arrival", serverID: "s2"),
            StateChange(kind: .played(true), itemID: "s3-Arrival", serverID: "s3")]
        #expect(JSONFile<[StateChange]>(shared).save(old))
        let away = FakeTransport { _ in throw JellyfinError.unreachable }
        let log = TitleStateLog(folder: folder)
        log.replaceServers([logServer("s1", transport: away), logServer("s2", transport: away)])
        #expect(log.waiting == Array(old.prefix(2)))
        #expect(log.project(logTitle(logItem("Arrival"))).isFavorite)
        #expect(StateQueue.read(shared) == [old[2]])

        let other = TitleStateLog(folder: folder)
        other.replaceServers([logServer("s1", user: "sam", transport: away)])
        #expect(other.waiting.isEmpty, "the shared queue was adopted twice")
        other.replaceServers([logServer("s1", transport: away), logServer("s3", transport: away)])
        #expect(other.waiting == [old[0], old[2]])
        #expect(!FileManager.default.fileExists(atPath: shared.path))
    }

    /// Undo after Mark as Watched sends the opposite flag, which restores only an unstarted film or episode: a show's
    /// change reaches every episode, and a half-watched title would lose its place. Those get no Undo.
    @Test func undoOnlyWhereItRestores() {
        func merged(_ type: String, resume: Int64? = nil, played: Bool = false) -> MergedItem {
            var item = BaseItem(id: "i1", name: "T", serverID: "s1", type: ItemKind(rawValue: type))
            item.userData = UserData(playbackPositionTicks: resume ?? 0, played: played)
            return MergedItem(id: "i1", copies: [ItemCopy(serverID: "s1", item: item)])
        }
        #expect(TitleStateLog.canUndo(merged("Movie"), marking: true))
        #expect(TitleStateLog.canUndo(merged("Episode", played: true), marking: false))
        #expect(!TitleStateLog.canUndo(merged("Movie", resume: 600 * 10_000_000), marking: true))
        #expect(!TitleStateLog.canUndo(merged("Series"), marking: true))
        #expect(!TitleStateLog.canUndo(merged("Season"), marking: false))
    }
}
