import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// Two servers, one of them off: what goes on with the other, and with what is on this device.
@MainActor @Suite struct ServerAwayTests {
    private nonisolated static func film(_ name: String, on server: String, played day: TimeInterval) -> BaseItem {
        var film = BaseItem(id: name, name: name, serverID: server, type: .movie)
        film.providerIDs = ["Tmdb": name]
        film.userData = UserData(
            playbackPositionTicks: 600 * PlaybackClock.tick, lastPlayedDate: Date(timeIntervalSince1970: day * 86_400))
        return film
    }
    private nonisolated static func title(_ film: BaseItem) -> MergedItem {
        MergedItem(id: film.id, copies: [ItemCopy(serverID: film.serverID, item: film)])
    }
    private func server(_ id: String, _ transport: any HTTPTransport = FakeTransport { _ in (500, Data()) })
        -> SignedInServer
    {
        SignedInServer(
            id: id, name: id.capitalized,
            client: JellyfinClient(
                baseURL: URL(string: "https://\(id).example.com")!,
                identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "t", userID: "alex",
                transport: transport))
    }
    /// Home as saved, with `row` in Continue Watching.
    private func home(
        _ row: [MergedItem], in folder: URL, health: ServerHealth = ServerHealth(), _ fetch: @escaping HomeModel.Fetch
    ) -> HomeModel {
        let cache = HomeCache(file: folder.appending(path: "home.json"))
        cache.save(
            HomeSnapshot(
                hero: [], continueWatching: row, nextUp: [], recentMovies: [], recentShows: [], savedAt: .now))
        return HomeModel(cache: cache, health: health, fetch: fetch)
    }

    /// Resume Watching took the newest title, whose server was off, though another had one to go on with, or this device
    /// did, and failed without a word. `known`: the server answered a check a moment ago, so nothing says yet that it is off.
    @Test(arguments: [false, true]) func resumeWatchingPlaysWhatIsInReach(known: Bool) async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (newest, older) = (
            Self.film("Salt Road", on: "bristol", played: 2), Self.film("Kestrel", on: "leeds", played: 1)
        )
        let (leeds, isThere) = (Locked([older]), Locked(known))
        let check = GatedTransport(FakeTransport { _ in (200, Data()) })
        let health = ServerHealth(fetch: { request in
            guard request.url!.host()!.hasPrefix("bristol") else { return true }
            _ = try? await check.send(request)
            return isThere.value
        })
        let home = home([Self.title(newest)], in: folder, health: health) { servers in
            servers.map { server in
                var part = HomeSnapshotBuilder.ServerHome()
                part.resume = leeds.value
                return .init(serverID: server.id, outcome: server.id == "bristol" ? .unreachable : .home(part))
            }
        }
        health.setForeground(true)
        await home.replaceServers([server("bristol"), server("leeds")])
        await health.check()
        // Off by now, and its next check still on its way.
        isThere.value = false
        check.hold { _ in true }
        await home.refresh()
        #expect(home.continueWatching?.map(\.title) == ["Salt Road", "Kestrel"])
        #expect(home.failingIDs == (known ? [] : ["bristol"]))
        check.open()
        #expect(await home.resumed(underWay: []) { _ in false }?.title == "Kestrel")
        #expect(await home.resumed(underWay: []) { $0.title == "Salt Road" }?.title == "Salt Road")

        // Nothing on the other: the download part way through, and with none of those why not.
        leeds.value = []
        await home.refresh()
        let saved = Self.title(Self.film("Harbour", on: "bristol", played: 1))
        #expect(await home.resumed(underWay: [saved]) { $0.title == "Harbour" }?.title == "Harbour")
        #expect(await home.resumed(underWay: [saved]) { _ in false } == nil)
        #expect(await home.whyNothingResumes() == "Can’t reach Bristol.")
        health.setForeground(false)
    }

    /// The only server missed one request of Home, its connection still waking, and is there: Resume Watching said that
    /// nothing was started, or played an old download. It plays what the server then says was watched last.
    @Test func resumeWatchingWaitsForAServerThatOnlyMissedHome() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let check = GatedTransport(FakeTransport { _ in (200, Data()) })
        let health = ServerHealth(fetch: { (try? await check.send($0)) != nil })
        let answers = Locked(false)
        let saved = Self.title(Self.film("Salt Road", on: "bristol", played: 2))
        let home = home([saved], in: folder, health: health) { servers in
            var part = HomeSnapshotBuilder.ServerHome()
            part.resume = [Self.film("Kestrel", on: "bristol", played: 3)]
            return servers.map { .init(serverID: $0.id, outcome: answers.value ? .home(part) : .unreachable) }
        }
        health.setForeground(true)
        await home.replaceServers([server("bristol")])
        await health.check()
        check.hold { _ in true }
        await home.refresh()
        #expect(home.failingIDs.isEmpty)
        answers.value = true
        check.open()
        let old = Self.title(Self.film("Harbour", on: "bristol", played: 1))
        #expect(await home.resumed(underWay: [old]) { $0.title == "Harbour" }?.title == "Kestrel")
        health.setForeground(false)
    }

    /// No server at all: Home shows the downloads part way through, the one watched last first. Resume Watching went by the
    /// row from before, and started another.
    @Test func resumeWatchingWithNoServerPlaysWhatHomeShowsFirst() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let saltRoad = Self.title(Self.film("Salt Road", on: "bristol", played: 2))
        let home = home([saltRoad], in: folder) { $0.map { .init(serverID: $0.id, outcome: .unreachable) } }
        await home.replaceServers([server("bristol")])
        await home.refresh()
        #expect(home.isOffline && home.continueWatching?.map(\.title) == ["Salt Road"])
        let here = [Self.title(Self.film("Harbour", on: "bristol", played: 3)), saltRoad]
        #expect(await home.resumed(underWay: here) { _ in true }?.title == "Harbour")
        // One that was only started elsewhere, and is here to be gone on with.
        #expect(await home.resumed(underWay: []) { _ in true }?.title == "Salt Road")
    }

    @Test func resumeWatchingSaysThatNothingIsStarted() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = home([], in: folder) { $0.map { .init(serverID: $0.id, outcome: .home(.init())) } }
        await home.replaceServers([server("leeds")])
        await home.refresh()
        #expect(await home.resumed(underWay: []) { _ in false } == nil)
        #expect(await home.whyNothingResumes() == "Nothing is in Continue Watching.")
    }

    /// Home as saved has one row for what is under way and what is next. With all of it taken for the first, the next
    /// episodes went as soon as a server gave the one and not the other.
    @Test func nextEpisodesStayWhileTheirServerDoesNotGiveThem() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var next = BaseItem(id: "e7", name: "Night", serverID: "leeds", type: .episode)
        (next.seriesID, next.seriesName, next.parentIndexNumber, next.indexNumber) = ("show", "Harbour Lights", 4, 7)
        let film = Self.film("Kestrel", on: "leeds", played: 1)
        var further = film
        further.userData?.playbackPositionTicks = 700 * PlaybackClock.tick
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let list = Data(#"{"Items":"#.utf8) + (try encoder.encode([further])) + Data(#","TotalRecordCount":1}"#.utf8)
        let transport = FakeTransport { request in
            switch request.url?.path {
            case "/UserItems/Resume": (200, list)
            case "/Shows/NextUp": (500, Data())
            default: (200, Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8))
            }
        }
        let home = home([Self.title(film), Self.title(next)], in: folder) { await HomeSnapshotBuilder.fetch($0) }
        await home.replaceServers([server("leeds", transport)])
        await home.refresh()
        #expect(home.continueWatching?.first?.resumeTicks == 700 * PlaybackClock.tick)
        #expect(home.continueWatching?.map(\.representative.id) == ["Kestrel", "e7"])
    }

    /// An episode sent to this iPad by one server while the other is known to be off, which was asked for the show and for
    /// the episode. And one sent by a server whose last check failed: it is there, or nothing had come.
    @Test(arguments: [["bristol"], ["bristol", "leeds"]] as [Set<String>])
    func anIPadThatIsPlayedToAsksNoServerThatIsAway(down: Set<String>) async throws {
        var show = BaseItem(id: "show", name: "Harbour Lights", serverID: "leeds", type: .series)
        show.providerIDs = ["Tmdb": "603"]
        var episode = BaseItem(id: "e7", name: "Night", serverID: "leeds", type: .episode)
        (episode.seriesID, episode.seriesName, episode.parentIndexNumber, episode.indexNumber) = (
            "show", show.name, 4, 7
        )
        episode.mediaSources = [
            MediaSource(
                id: "e7", container: "mp4", supportsDirectPlay: true,
                mediaStreams: [MediaStream(type: .video, index: 0, codec: "h264", width: 1920, height: 1080)])
        ]
        let (one, whole) = (try JSONEncoder().encode(episode), try JSONEncoder().encode(show))
        let leeds = FakeTransport { request in
            switch request.url?.path {
            case "/Items/e7": (200, one)
            case "/Items/show": (200, whole)
            case "/Shows/show/Episodes": (200, Data(#"{"Items":["#.utf8) + one + Data(#"],"TotalRecordCount":1}"#.utf8))
            default: (200, Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8))
            }
        }
        let bristol = FakeTransport { _ in throw JellyfinError.unreachable }
        let playback = TouchPlayback()
        await playback.receive(
            RemotePlay(itemIDs: ["e7"]), from: "leeds", servers: [server("bristol", bristol), server("leeds", leeds)],
            down: down, display: DisplayCapabilities(supportsHDR: false, maxHeight: 2160),
            prefs: Preferences(defaults: try #require(testDefaults(suiteName: "server-away-\(UUID())"))))
        #expect(playback.player?.copy.itemID == "e7" && playback.problem == nil)
        #expect(bristol.requests.isEmpty)
        await playback.close()
    }
}
