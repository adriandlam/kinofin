import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// Play on a show, from its tile or from a page still loading, went by its server alone. An episode watched on a plane,
/// which the server hadn't been told of yet, started over, and its first report took the mark that waited.
@MainActor @Suite struct PlayOverUnsentMarksTests {
    nonisolated private static let show = BaseItem(
        id: "lights", name: "Harbour Lights", serverID: "bristol", type: .series)
    private let title = MergedItem(serverID: "bristol", item: show)
    /// By its server three of them are watched.
    nonisolated private static func episode(_ number: Int) -> BaseItem {
        var episode = BaseItem(id: "e\(number)", name: "Part \(number)", serverID: "bristol", type: .episode)
        (episode.seriesID, episode.seriesName) = (show.id, show.name)
        (episode.parentIndexNumber, episode.indexNumber) = (1, number)
        episode.runTimeTicks = 3_000 * PlaybackClock.tick
        episode.mediaSources = [MediaSource(id: episode.id, container: "mp4", supportsDirectPlay: true)]
        episode.userData = UserData(played: number < 4)
        return episode
    }

    /// Signed in to Bristol, which has five episodes and a TV open on it.
    @MainActor private struct Setup {
        let transport = FakeTransport { request in
            guard request.httpMethod == "GET" else { return (204, Data()) }
            let path = request.url!.path
            let episodes = (1...5).map(episode)
            if path == "/Sessions" {
                let tv = #"""
                    [{"Id":"1","DeviceId":"tv","DeviceName":"TV","UserId":"alex","Client":"Kinofin",
                    "SupportsRemoteControl":true,"Capabilities":{"SupportedCommands":["Play","PlayState"]}}]
                    """#
                return (200, Data(tv.utf8))
            }
            if let one = ([show] + episodes).first(where: { path == "/Items/\($0.id)" }) {
                return (200, try JSONEncoder().encode(one))
            }
            let list = path == "/Shows/lights/Episodes" ? episodes : []
            let items = try list.map { try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)) }
            let page: [String: Any] = ["Items": items, "TotalRecordCount": items.count]
            return (200, try JSONSerialization.data(withJSONObject: page))
        }
        let gate: GatedTransport
        let bristol: SignedInServer
        let folder: URL
        let home: HomeModel
        let playback = TouchPlayback()

        init() async throws {
            gate = GatedTransport(transport)
            let phone = ClientIdentity(deviceID: "p", deviceName: "Phone")
            let client = JellyfinClient(
                baseURL: URL(string: "https://bristol.example.com")!, identity: phone, token: "t", userID: "alex",
                transport: gate)
            bristol = SignedInServer(id: "bristol", name: "Bristol", client: client)
            folder = try scratchFolder()
            home = HomeModel(cache: HomeCache(file: folder.appending(path: "home.json")), fetch: { _ in [] })
            await home.replaceServers([bristol])
            playback.pendingChanges = { [home] in home.pendingTitleChanges() }
        }
        /// What was watched here waits for Bristol; nil, it has gone out.
        func wait(_ kind: StateChange.Kind?, for episode: String) async {
            await home.titles.wait(kind, itemID: episode, server: bristol)
        }
        func play(_ title: MergedItem) async throws {
            let defaults = try #require(testDefaults(suiteName: "unsent-marks-\(UUID())"))
            let display = DisplayCapabilities(supportsHDR: false, maxHeight: 1080)
            await playback.play(
                title, explicit: nil, start: .resume(nil), servers: [bristol], down: [], display: display,
                prefs: Preferences(defaults: defaults))
        }
    }

    /// `here`: what was done here. The next one from there plays, here and on the TV, and what waits goes on waiting.
    @Test(arguments: [("watched", "e5", 0.0), ("begun", "e5", 895), ("show unwatched", "e1", 0)])
    func aShowGoesOnFromWhatWasDoneHere(here: String, next: String, at time: Double) async throws {
        let setup = try await Setup()
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        switch here {
        case "watched": await setup.wait(.progress(ticks: 0, at: .now, finished: true), for: "e4")
        case "begun":
            await setup.wait(.progress(ticks: 900 * PlaybackClock.tick, at: .now, finished: false), for: "e5")
        default:
            await setup.home.titles.change(title, .played(false), skipping: ["bristol"], away: ["bristol"])
        }
        try await setup.play(title)
        #expect(setup.playback.player?.item.id == next && setup.playback.player?.time == time)
        await setup.playback.close()
        #expect(setup.home.pendingTitleChanges().count == 1)

        let defaults = try #require(testDefaults(suiteName: "unsent-marks-\(UUID())"))
        let remote = RemoteModel(servers: [setup.bristol], open: FakeSockets().open, defaults: defaults)
        remote.pendingChanges = { setup.home.pendingTitleChanges() }
        await remote.setActive(true)
        let tv = try #require(remote.targets.first?.target)
        #expect(await remote.playFromLibrary(title, on: tv) == .sent)
        func sent() -> URL? { setup.transport.requests.compactMap(\.url).first { $0.path == "/Sessions/1/Playing" } }
        await waitUntil { sent() != nil }
        #expect(sent()?.query()?.contains("itemIds=\(next)") == true)
        await remote.setActive(false)
        // It is told in the iPhone's part, which these tests don't build.
        let app = "../../Sources/KinofinTouch"
        #expect(try lines(in: app, skipping: nil) { $0.contains("remote.pendingChanges = ") }.count == 1)
    }

    /// The mark goes out while Bristol is being asked: it isn't in the answer, and no longer waits.
    @Test func aMarkThatGoesOutMeanwhileStillCounts() async throws {
        let setup = try await Setup()
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        await setup.wait(.progress(ticks: 0, at: .now, finished: true), for: "e4")
        setup.gate.hold { $0.url!.path == "/Shows/lights/Episodes" }
        let playing = Task { try await setup.play(title) }
        await setup.gate.untilHeld()
        await setup.wait(nil, for: "e4")
        setup.gate.open()
        try await playing.value
        #expect(setup.playback.player?.item.id == "e5" && setup.home.pendingTitleChanges().isEmpty)
        await setup.playback.close()
    }

    /// Marks still on their way count in the order they were made: a show's for all its episodes, and an episode's own,
    /// made since, over that.
    @Test func marksOnTheirWayKeepTheirOrder() async throws {
        let setup = try await Setup()
        defer { try? FileManager.default.removeItem(at: setup.folder) }
        let titles = setup.home.titles
        setup.gate.hold { _ in true }
        var marks = [Task { await titles.change(title, .played(true)) }]
        await waitUntil { titles.pending.count == 1 }
        let episodes = (1...8).map { MergedItem(serverID: "bristol", item: Self.episode($0)) }
        for (index, episode) in episodes.dropLast().enumerated() {
            marks.append(Task { await titles.change(episode, .played(false)) })
            await waitUntil { titles.pending.count == index + 2 }
        }
        let watched = episodes.filter { PageRules.applying(titles.pending, to: $0).isPlayed }
        #expect(watched.map(\.id) == episodes.suffix(1).map(\.id))
        setup.gate.open()
        for mark in marks { _ = await mark.value }
    }
}
