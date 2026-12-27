import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// Play on a collection or a playlist goes through what its page shows, here and on another device. It asked the first
/// server alone, and could start a title from a library that is hidden.
@MainActor @Suite struct ListPlayTests {
    nonisolated private static func film(
        _ name: String, _ year: Int, on server: String, tmdb: String? = nil, watched: Bool = false
    ) -> BaseItem {
        var item = BaseItem(id: "\(name)-\(server)", name: name, serverID: server, type: .movie)
        (item.productionYear, item.providerIDs) = (year, tmdb.map { ["Tmdb": $0] })
        item.userData = UserData(played: watched)
        item.imageTags = ["Primary": "poster"]
        item.mediaSources = [MediaSource(id: item.id, container: "mp4", supportsDirectPlay: true)]
        return item
    }
    /// By year: one watched, one in a hidden library, one only Leeds has, another watched, one both have, one only
    /// Bristol has.
    nonisolated private static let bristol = [
        film("Early", 1999, on: "bristol", watched: true), film("Hidden", 2003, on: "bristol"),
        film("Seen", 2007, on: "bristol", watched: true), film("Shared", 2010, on: "bristol", tmdb: "9"),
        film("Late", 2012, on: "bristol"),
    ]
    nonisolated private static let leeds = [
        film("Middle", 2005, on: "leeds"), film("Shared", 2010, on: "leeds", tmdb: "9"),
    ]

    /// Bristol and Leeds, each with its part of the collection "Fleet", and Bristol with a playlist of all it has. Two
    /// devices, one in the den and one in the loft, are open on the servers in `room`.
    private static func backend(room: Locked<[String]> = Locked([]), client: String = "Kinofin") -> FakeTransport {
        FakeTransport { request in
            let path = request.url!.path, server = request.url!.host()!.prefix { $0 != "." }
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let films = server == "bristol" ? Self.bristol : Self.leeds
            if path == "/Sessions" {
                let open = ["Den", "Loft"].filter { _ in room.value.contains(String(server)) }.map { name in
                    #"""
                    {"Id":"\#(name.lowercased())-\#(server)","DeviceId":"\#(name.lowercased())","DeviceName":"\#(name)",
                    "UserId":"alex","Client":"\#(client)","SupportsRemoteControl":true,
                    "Capabilities":{"SupportedCommands":["Play","PlayState"]}}
                    """#
                }
                return (200, Data("[\(open.joined(separator: ","))]".utf8))
            }
            if let film = films.first(where: { path == "/Items/\($0.id)" }) {
                return (200, try JSONEncoder().encode(film))
            }
            guard path.hasSuffix("/Items") else { return path.contains("/Sessions/") ? (204, Data()) : (404, Data()) }
            let term = query.first { $0.name == "searchTerm" }?.value
            let list = path == "/Playlists/evening/Items"
                || query.contains { $0.name == "parentId" && $0.value == "fleet-\(server)" }
            let found = films.filter { term.map($0.name.contains) ?? list }
            let items = try found.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) }
            let page: [String: Any] = ["Items": items, "TotalRecordCount": items.count]
            return (200, try JSONSerialization.data(withJSONObject: page))
        }
    }
    private func servers(
        of user: String = "alex", _ transport: (_ server: String) -> any HTTPTransport
    ) -> [SignedInServer] {
        ["bristol", "leeds"].map { id in
            SignedInServer(id: id, name: id.capitalized, client: JellyfinClient(
                baseURL: URL(string: "https://\(id).example.com")!,
                identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "t-\(id)", userID: user,
                transport: transport(id)))
        }
    }
    /// The first page of a server's part of "Fleet" is asked for.
    nonisolated private static func asksForFleet(_ request: URLRequest, on server: String = "") -> Bool {
        request.url?.query()?.contains("parentId=fleet-\(server)") == true
    }
    private let fleet = MergedItem(id: "fleet", copies: ["bristol", "leeds"].map {
        ItemCopy(serverID: $0, item: BaseItem(id: "fleet-\($0)", name: "Fleet", serverID: $0, type: .boxSet))
    })
    private let late = MergedItem(serverID: "bristol", item: film("Late", 2012, on: "bristol"))
    private let evening = MergedItem(
        serverID: "bristol", item: BaseItem(id: "evening", name: "Rainy Evening", serverID: "bristol", type: .playlist))
    /// As the app sets it up: a library of Bristol's is hidden, with these in it.
    private func hiding(_ items: String...) -> @MainActor ([MergedItem]) -> [MergedItem] {
        let library = LibraryID(server: "bristol", item: "library")
        let visibility = LibraryVisibility(hidden: [library], members: [library: Set(items)])
        return { visibility.items($0) }
    }

    private func plays(
        _ list: MergedItem, on servers: [SignedInServer]? = nil,
        hiding shown: @escaping @MainActor ([MergedItem]) -> [MergedItem], down: Set<String> = []
    ) async throws -> TouchPlayback {
        let playback = TouchPlayback(), backend = Self.backend()
        playback.shown = shown
        await playback.play(
            list, explicit: nil, start: .resume(nil), servers: servers ?? self.servers { _ in backend }, down: down,
            display: DisplayCapabilities(supportsHDR: false, maxHeight: 1080),
            prefs: Preferences(defaults: try #require(testDefaults(suiteName: "list-play-\(UUID())"))))
        return playback
    }

    @Test func aCollectionPlaysEveryServersTitlesByYearWithoutTheHiddenOnes() async throws {
        let playback = try await plays(fleet, hiding: hiding("Hidden-bristol"))
        let player = try #require(playback.player)
        #expect(player.item.id == "Middle-leeds" && player.copy.serverID == "leeds")
        let queue = try #require(player.queue)
        #expect(queue.map(\.id) == ["Seen-bristol", "Shared-bristol", "Late-bristol"])
        // Up Next's picture comes from its own server, and so does the next title, not from the one playing.
        let pictures = [player.artworkRequest, player.artworkRequest(for: queue[0])].compactMap(\.self)
        #expect(pictures.map { $0.url?.host() } == ["leeds.example.com", "bristol.example.com"])
        #expect(pictures.last?.value(forHTTPHeaderField: "Authorization")?.contains("t-bristol") == true)
        player.playEpisode?(queue[2], false, 0)
        await waitUntil { playback.player.map { $0 !== player } == true }
        #expect(playback.player?.item.id == "Late-bristol" && playback.player?.copy.serverID == "bristol")
        await playback.close()
        // With Bristol away it is what Leeds has.
        let without = try await plays(fleet, hiding: { $0 }, down: ["bristol"])
        #expect(without.player?.item.id == "Middle-leeds" && without.player?.queue?.map(\.id) == ["Shared-leeds"])
        await without.close()
    }

    @Test func aPlaylistPlaysWithoutTheHiddenTitles() async throws {
        let playback = try await plays(evening, hiding: hiding("Hidden-bristol"))
        #expect(playback.player?.item.id == "Shared-bristol" && playback.player?.queue?.map(\.id) == ["Late-bristol"])
        await playback.close()
        let nothing = try await plays(evening, hiding: { _ in [] })
        #expect(nothing.player == nil && nothing.problem == "There’s nothing in “Rainy Evening” to play.")
        let away = try await plays(evening, hiding: { $0 }, down: ["bristol"])
        #expect(away.player == nil && away.problem == "“Rainy Evening” can’t be played right now.")

        // The lines that leave them out, here, on another device and for Siri, are in the app, which these tests don't
        // build. Siri can start it with no window to say whose hidden libraries count.
        for words in [
            "(playback.shown, remote.shown) = (shown, shown)",
            "if let signedIn { browsePreferences.select(signedIn.currentPerson) }",
        ] {
            #expect(try lines(in: "../../../../App-iOS", skipping: nil) { $0.contains(words) }.count == 1)
        }
    }

    /// A server that is off held up the start for ten seconds. Once another has a title to start with, it gets as long
    /// as it does when a show is played.
    @Test func aCollectionStartsWithoutAServerThatDoesNotAnswer() async throws {
        let backend = Self.backend(), asleep = SilentTransport()
        let playback = try await plays(
            fleet, on: servers { $0 == "bristol" ? backend : asleep as any HTTPTransport },
            hiding: hiding("Hidden-bristol"))
        #expect(playback.player?.item.id == "Shared-bristol" && playback.player?.queue?.map(\.id) == ["Late-bristol"])
        #expect(asleep.waitedOut == 0)
        await playback.close()
    }

    /// A slow one is waited for as long as nothing has come that can start: all that Bristol has is hidden, or the
    /// device isn't signed in to Bristol.
    @Test(arguments: [false, true]) func theServerWithTheOnlyTitlesToStartIsWaitedFor(away: Bool) async throws {
        let backend = Self.backend(room: Locked(["leeds"])), slow = GatedTransport(backend)
        slow.hold { Self.asksForFleet($0, on: "leeds") }
        let servers = servers { _ in slow }
        let starts: Task<String?, any Error>
        if away {
            let remote = try await self.remote(servers), den = try #require(remote.targets.first?.target)
            starts = Task {
                _ = await remote.playFromLibrary(fleet, on: den)
                await waitUntil { !sent(backend).isEmpty }
                await remote.setActive(false)
                return sent(backend).last
            }
        } else {
            starts = Task {
                let playback = try await plays(
                    fleet, on: servers, hiding: { $0.filter { $0.copies.contains { $0.serverID == "leeds" } } })
                defer { Task { await playback.close() } }
                return playback.player?.item.id
            }
        }
        await slow.untilHeld()
        try await Task.sleep(for: PageBuilder.showPatience + .milliseconds(500))
        slow.open()
        #expect(try await starts.value == (away ? "den-leeds Middle-leeds,Shared-leeds" : "Middle-leeds"))
    }

    private func remote(
        _ servers: [SignedInServer], now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3_600)) }
    ) async throws -> RemoteModel {
        let remote = RemoteModel(
            servers: servers, open: FakeSockets().open, sleep: sleep, now: now,
            defaults: try #require(testDefaults(suiteName: "list-play-remote-\(UUID())")))
        await remote.setActive(true)
        return remote
    }
    /// The Plays sent so far: to which session, and the titles in them.
    private func sent(_ backend: FakeTransport) -> [String] {
        let plays = backend.requests.filter { $0.httpMethod == "POST" && $0.url?.path.hasSuffix("/Playing") == true }
        return plays.map { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
            return request.url!.pathComponents[2] + " " + (query?.first { $0.name == "itemIds" }?.value ?? "")
        }
    }

    /// What the device in the den is sent: the title Play starts here, through a server it is signed in to, and what
    /// follows it there.
    @Test(arguments: [
        ("Kinofin", ["bristol", "leeds"], "den-leeds Middle-leeds,Shared-leeds"),
        ("Kinofin", ["bristol"], "den-bristol Shared-bristol,Late-bristol"),
        ("Jellyfin Web", ["bristol"], "den-bristol Shared-bristol,Late-bristol"),
    ])
    func anotherDevicePlaysTheSame(client: String, room: [String], play: String) async throws {
        let backend = Self.backend(room: Locked(room), client: client)
        let remote = try await remote(servers { _ in backend }), target = try #require(remote.targets.first?.target)
        remote.shown = { _ in [] }
        #expect(await remote.playFromLibrary(fleet, on: target) == .unavailable)
        #expect(remote.playIssue?.message == "There’s nothing in “Fleet” to play." && sent(backend).isEmpty)
        remote.shown = hiding("Hidden-bristol")
        #expect(await remote.playFromLibrary(fleet, on: target) == .sent)
        await waitUntil { !sent(backend).isEmpty }
        #expect(sent(backend) == [play])
        await remote.setActive(false)
    }

    /// The last press wins on the device it is for: a list whose titles came in later took the place of the film
    /// pressed after it, and pressed twice it started twice. A press for another device leaves it alone.
    @Test(arguments: [
        ("film", ["den-bristol Late-bristol"]), ("list", ["den-bristol Shared-bristol,Late-bristol"]), ("stop", []),
        ("loft", ["loft-bristol Late-bristol", "den-bristol Shared-bristol,Late-bristol"]),
    ])
    func aListStillAskedForMakesWayForALaterPress(press: String, plays: [String]) async throws {
        let backend = Self.backend(room: Locked(["bristol"])), gate = GatedTransport(backend)
        let remote = try await remote(servers { _ in gate })
        remote.shown = hiding("Hidden-bristol")
        let den = try #require(remote.targets.first?.target), loft = try #require(remote.targets.last?.target)
        gate.hold { Self.asksForFleet($0) }
        let list = Task { await remote.playFromLibrary(fleet, on: den) }
        await gate.untilHeld(2)
        var again: Task<RemoteModel.PlayDisposition, Never>?
        switch press {
        case "film": #expect(await remote.playFromLibrary(late, on: den) == .sent)
        case "loft": #expect(await remote.playFromLibrary(late, on: loft) == .sent)
        case "stop": remote.command(.stop, for: den)
        default:
            again = Task { await remote.playFromLibrary(fleet, on: den) }
            await gate.untilHeld(4)
        }
        gate.open()
        #expect(await list.value == (press == "loft" ? .sent : .unavailable))
        #expect(await again?.value != .unavailable && remote.playIssue == nil)
        await waitUntil { sent(backend).count >= plays.count }
        #expect(sent(backend) == plays)
        await remote.setActive(false)
    }

    /// Switch User while a list's titles are on their way: the last person's Play went out with the next one's sign-in.
    /// It is dropped without a word. A server that has just said who it is brings new clients too, and leaves the Play
    /// alone.
    @Test(arguments: [("sam", []), ("alex", ["den-bristol Shared-bristol,Late-bristol"])])
    func aListStillAskedForEndsWithItsPerson(next: String, plays: [String]) async throws {
        let backend = Self.backend(room: Locked(["bristol"]))
        let gate = GatedTransport(backend)
        let remote = try await remote(servers { _ in gate })
        let den = try #require(remote.targets.first?.target)
        remote.shown = hiding("Hidden-bristol")
        gate.hold { Self.asksForFleet($0) }
        let list = Task { await remote.playFromLibrary(fleet, on: den) }
        await gate.untilHeld(2)
        await remote.replaceServers(servers(of: next) { _ in gate })
        gate.open()
        #expect(await list.value == (plays.isEmpty ? .unavailable : .sent) && remote.playIssue == nil)
        await waitUntil { sent(backend).count >= plays.count }
        #expect(sent(backend) == plays)
        await remote.setActive(false)
    }

    /// So does a film whose files are still asked for: a browser has to be told which one to play.
    @Test func aFilmStillAskedForMakesWayToo() async throws {
        let backend = Self.backend(room: Locked(["bristol"]), client: "Jellyfin Web"), gate = GatedTransport(backend)
        let remote = try await remote(servers { _ in gate }), den = try #require(remote.targets.first?.target)
        remote.shown = hiding("Hidden-bristol")
        gate.hold { $0.url?.path == "/Items/Late-bristol" }
        let film = Task { await remote.playFromLibrary(late, on: den) }
        await gate.untilHeld()
        #expect(await remote.playFromLibrary(fleet, on: den) == .sent)
        gate.open()
        #expect(await film.value == .unavailable)
        await waitUntil { !sent(backend).isEmpty }
        #expect(sent(backend) == ["den-bristol Shared-bristol,Late-bristol"])
        await remote.setActive(false)
    }

    /// And a film that waits for a closed device makes way for a list as it is pressed: it started when the device
    /// opened before the list's titles were in.
    @Test func aFilmWaitingForADeviceMakesWayForAListPressedAfterIt() async throws {
        let room = Locked(["bristol"]), backend = Self.backend(room: room), gate = GatedTransport(backend)
        let remote = try await remote(servers { _ in gate })
        remote.shown = hiding("Hidden-bristol")
        room.value = []
        await remote.refreshSessions()
        let den = try #require(remote.targets.first?.target)
        #expect(await remote.playFromLibrary(late, on: den) == .queued)
        gate.hold { Self.asksForFleet($0) }
        let list = Task { await remote.playFromLibrary(fleet, on: den) }
        await gate.untilHeld(2)
        room.value = ["bristol"]
        await remote.refreshSessions()
        gate.open()
        // Middle would be first, and only Leeds has it: known once the device is open.
        #expect(await list.value == .sent)
        await waitUntil { !sent(backend).isEmpty }
        #expect(sent(backend) == ["den-bristol Shared-bristol,Late-bristol"])
        await remote.setActive(false)
    }

    /// Which servers a closed device is signed in to shows only as it opens: signed in to Bristol alone, it was waited
    /// on for two minutes with Leeds's film, and then said not to have opened. It gets the first it has that isn't
    /// watched, once Leeds has had its few seconds, and by Try Again too. So it does beside a show of Leeds's, which
    /// nothing follows, and when all that it has comes before Leeds's film.
    @Test(arguments: [
        ("leeds", "Fleet", false, "den-leeds Middle-leeds,Shared-leeds"),
        ("bristol", "Fleet", false, "den-bristol Shared-bristol,Late-bristol"),
        ("bristol", "Fleet", true, "den-bristol Shared-bristol,Late-bristol"),
        ("bristol", "a show first", false, "den-bristol Shared-bristol,Late-bristol"),
        ("bristol", "up to Leeds’s", false, "den-bristol Early-bristol"),
    ])
    func aClosedDevicePlaysTheFirstTitleItHas(
        opensOn server: String, list: String, tooLate: Bool, play: String
    ) async throws {
        let room = Locked(["bristol", "leeds"]), clock = Locked(Date(timeIntervalSince1970: 1_800_000_000))
        let expires = Locked(false), settles = Locked(false)
        let backend = Self.backend(room: room)
        let remote = try await remote(servers { _ in backend }, now: { clock.value }) { wait in
            let end = clock.value + wait / .seconds(1)
            if wait == .seconds(120) { expires.value = true }
            if wait == .seconds(5) { settles.value = true }
            while clock.value < end { try await Task.sleep(for: .milliseconds(5)) }
        }
        let all = hiding("Hidden-bristol")
        let show = MergedItem(
            serverID: "leeds", item: BaseItem(id: "show", name: "Harbour Lights", serverID: "leeds", type: .series))
        remote.shown = switch list {
        case "a show first": { [show] + all($0) }
        case "up to Leeds’s": { all($0).filter { ["Early", "Middle"].contains($0.title) } }
        default: all
        }
        room.value = []
        await remote.refreshSessions()
        let den = try #require(remote.targets.first?.target)
        #expect(await remote.playFromLibrary(fleet, on: den) == .queued)
        let first = list == "a show first" ? show.title : "Middle"
        #expect(remote.miniPlayerPresentation(at: clock.value)?.title == first)
        if tooLate {
            await waitUntil { expires.value }
            clock.value += 120
            await waitUntil { remote.queuedPlayRetry != nil }
            remote.queuedPlayRetry?()
        }
        room.value = [server]
        await remote.refreshSessions()
        if server == "bristol" {
            #expect(remote.queuedPlay.pending != nil && sent(backend).isEmpty)
            await waitUntil { settles.value }
            clock.value += 5
        }
        await waitUntil { !sent(backend).isEmpty }
        #expect(sent(backend) == [play] && remote.issues.isEmpty)
        await remote.setActive(false)
    }
}
