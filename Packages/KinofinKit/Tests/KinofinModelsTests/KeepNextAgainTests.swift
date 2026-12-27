import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// Keep Next and an episode watched here: not fetched again while its server may not have heard, and back in its place
/// once it is marked as unwatched. A note of it kept in the settings left it out for good.
@MainActor @Suite struct KeepNextAgainTests {
    private let show = BaseItem(id: "show", name: "Harbour Lights", serverID: "s", type: .series)
    private let watched = Locked<Set<Int>>([])
    /// Those with a better file by now, which makes each a new item on the server.
    private let replaced = Locked<Set<Int>>([])
    private let gate: GatedTransport

    init() {
        gate = GatedTransport(FakeTransport { [watched, replaced] request in
            guard request.url?.path.hasSuffix("/Shows/show/Episodes") == true else { return (404, Data()) }
            let items = try (1...6).map { number in
                let (isWatched, isReplaced) = (watched.value.contains(number), replaced.value.contains(number))
                let episode = Self.episode(number, watched: isWatched, better: isReplaced)
                return try JSONSerialization.jsonObject(with: JSONEncoder().encode(episode))
            }
            let page: [String: Any] = ["Items": items, "TotalRecordCount": items.count]
            return (200, try JSONSerialization.data(withJSONObject: page))
        })
    }

    nonisolated private static func episode(_ number: Int, watched: Bool = false, better: Bool = false) -> BaseItem {
        let id = better ? "better\(number)" : "e\(number)"
        var item = BaseItem(id: id, name: "Episode \(number)", serverID: "s", type: .episode)
        (item.seriesID, item.parentIndexNumber, item.indexNumber) = ("show", 1, number)
        (item.runTimeTicks, item.userData) = (2_800 * PlaybackClock.tick, UserData(played: watched))
        item.mediaSources = [MediaSource(id: item.id, container: "mp4", supportsDirectPlay: true, size: 4_096)]
        return item
    }
    /// Remove When Watched is on. `stored`: what an older build noted.
    private func phone(stored: [String] = []) throws -> TouchDownloads {
        let defaults = try #require(testDefaults(suiteName: "keep-next-again-\(UUID())"))
        defaults.set(stored, forKey: "phoneWatchedDownloads")
        let model = TouchDownloads(
            store: DownloadStore(root: temporaryDirectory(), freeSpace: { 1_000_000_000_000 }), defaults: defaults,
            configuration: StubServer.configuration)
        // The files never come.
        let server = StubServer { _ in .init(body: Data(count: 4_096), chunk: 1, hold: Locked(true)) }
        model.servers = [SignedInServer(id: "s", name: "Bristol", client: JellyfinClient(baseURL: server.baseURL,
            identity: ClientIdentity(deviceID: "d", deviceName: "Phone"), token: "t", userID: "u", transport: gate))]
        model.removeWatched = true
        return model
    }
    /// The first episode, here and watched to the end.
    private func finish(on model: TouchDownloads, report: Task<Void, Never>? = nil) async {
        let file = MediaSource(id: "e1", container: "mp4")
        await model.playbackClosed(
            copy: PlayableCopy(serverID: "s", serverName: "Bristol", itemID: "e1", source: file), user: "u",
            ticks: 2_790 * PlaybackClock.tick, runtime: 2_800 * PlaybackClock.tick, credits: nil, report: report)
    }
    private func kept(_ model: TouchDownloads) -> Set<String> { Set(model.downloads.map(\.manifest.itemID)) }

    @Test(arguments: [false, true]) func anEpisodeMarkedAsUnwatchedComesAgain(notedByAnOlderBuild: Bool) async throws {
        let model = try phone(stored: notedByAnOlderBuild ? ["u/s/e1"] : [])
        if !notedByAnOlderBuild {
            model.add(items: [Self.episode(1)], serverID: "s")
            await finish(on: model)
            #expect(model.downloads.isEmpty)
        }
        // Its server had it as watched, and has it as unwatched again.
        await model.toggleKeep(true, show: show, serverID: "s")
        #expect(kept(model) == ["e1", "e2", "e3"])
    }

    @Test func itStaysAwayWhileItsReportIsOnTheWay() async throws {
        let model = try phone(), arrives = Locked(false)
        await model.toggleKeep(true, show: show, serverID: "s")
        #expect(kept(model) == ["e1", "e2", "e3"])
        let report = Task { while !arrives.value { try? await Task.sleep(for: .milliseconds(5)) } }
        await finish(on: model, report: report)
        await waitUntil { kept(model) == ["e2", "e3", "e4"] }
        await model.refill()
        #expect(kept(model) == ["e2", "e3", "e4"])
        watched.value = [1]
        arrives.value = true
        await report.value
        await model.refill()
        #expect(kept(model) == ["e2", "e3", "e4"])
        // Marked as unwatched, now that its server had heard: back without the app being opened again.
        watched.value = []
        for _ in 1...20 where !kept(model).contains("e1") { await model.refill() }
        #expect(kept(model).contains("e1"))
    }

    /// What happens to the first episode while the server is being asked: watched to the end, its last report sent, or
    /// marked as watched.
    enum Meanwhile: CaseIterable { case finished, sent, marked }

    /// Asked before the server had heard, and answered after: the answer still has it as unwatched.
    @Test(arguments: Meanwhile.allCases) func anOldAnswerDoesNotBringItBack(meanwhile: Meanwhile) async throws {
        let model = try phone()
        let last = StateChange(kind: .progress(ticks: 0, at: .now, finished: true), itemID: "e1", serverID: "s")
        let mark = StateChange(kind: .played(true), itemID: "e1", serverID: "s")
        if meanwhile == .sent { model.pendingChanges = { [last] } }
        await model.toggleKeep(true, show: show, serverID: "s")
        #expect(kept(model) == (meanwhile == .sent ? ["e2", "e3", "e4"] : ["e1", "e2", "e3"]))
        gate.hold { $0.url?.path.hasSuffix("/Episodes") == true }
        let asking = Task { await model.refill() }
        await gate.untilHeld()
        switch meanwhile {
        case .finished: await finish(on: model)
        case .sent: model.pendingChanges = { [] }
        case .marked: model.pendingChanges = { [mark] }
        }
        gate.open()
        await asking.value
        #expect(kept(model) == ["e2", "e3", "e4"])
    }

    /// Once the server has a better file of one that is here, that comes too: the show's page, Play and what is told to the
    /// server go by the new one alone. The old one goes with it when the episode is watched.
    @Test func aBetterFileOnTheServerComesToo() async throws {
        let model = try phone()
        await model.toggleKeep(true, show: show, serverID: "s")
        replaced.value = [2]
        await model.refill()
        #expect(kept(model) == ["e1", "e2", "better2", "e3"])
        watched.value = [1, 2]
        await model.refill()
        #expect(kept(model) == ["e3", "e4", "e5"])
    }
}
