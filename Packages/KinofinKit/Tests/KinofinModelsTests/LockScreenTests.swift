import Foundation
import KinofinKit
@testable import KinofinModels
import KinofinTestSupport
import MediaPlayer
import Testing

@MainActor @Suite struct LockScreenTests {
    private func title(_ id: String, _ type: ItemKind, number: Int? = nil) -> BaseItem {
        var item = BaseItem(id: id, name: id, serverID: "s", type: type)
        if let number { (item.seriesID, item.parentIndexNumber, item.indexNumber) = ("show", 1, number) }
        item.mediaSources = [MediaSource(id: id, container: "mp4", supportsDirectPlay: true)]
        return item
    }

    private func client(_ answer: @escaping @Sendable (URLRequest) -> (Int, Data)) -> JellyfinClient {
        JellyfinClient(
            baseURL: URL(string: "https://server.invalid")!, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"),
            token: "t", userID: "u", transport: FakeTransport(answer))
    }

    @Test func anEpisodeHasPreviousAndNextAndAFilmTheSkips() {
        let center = MPRemoteCommandCenter.shared()
        let (film, episode) = (title("film", .movie), title("e1", .episode, number: 1))
        func offered(_ item: BaseItem, queued: Bool = false, next: BaseItem?) -> [Bool] {
            SystemNowPlaying.offer(for: item, queued: queued, next: next)
            return [
                center.skipBackwardCommand, center.skipForwardCommand, center.previousTrackCommand, center.nextTrackCommand,
            ].map(\.isEnabled)
        }
        #expect(offered(episode, next: title("e2", .episode, number: 2)) == [false, false, true, true])
        // The last one, and any other until the list of episodes is here.
        #expect(offered(episode, next: nil) == [false, false, true, false])
        #expect(offered(film, next: nil) == [true, true, false, false])
        #expect(offered(film, queued: true, next: film) == [false, false, true, true])
    }

    /// The list of episodes comes after the Lock Screen was first told of the title, and nothing else would tell it.
    @Test func theLockScreenHearsWhenTheEpisodesAreHere() async throws {
        let season = [title("e1", .episode, number: 1), title("e2", .episode, number: 2)]
        let list = String(decoding: try JSONEncoder().encode(season), as: UTF8.self)
        let page = Data(#"{"Items":\#(list),"TotalRecordCount":2}"#.utf8)
        let copy = PlayableCopy(serverID: "s", serverName: "Bristol", itemID: "e1", source: season[0].mediaSources![0])
        let model = TouchPlayerModel(
            copy: copy, item: season[0], client: client { _ in (200, page) }, start: .resume(nil),
            prefs: Preferences(defaults: testDefaults(suiteName: "lock-screen-\(UUID())")!))
        var next: [String?] = []
        model.onNowPlayingChange = { [unowned model] _ in next.append(model.nextEpisode?.id) }
        await model.loadEpisodes()
        #expect(next == ["e2"])
    }

    /// Between two titles nothing plays, and iOS suspends an app off screen that plays nothing: it is held until the
    /// next one plays, or the player is closed.
    @Test(arguments: [true, false]) func theAppStaysAwakeUntilTheNextTitlePlays(plays: Bool) async throws {
        let entries = [title("a", .movie), title("b", .movie)]
        let answers = try entries.map { try JSONEncoder().encode($0) }
        let playback = TouchPlayback()
        await playback.play(
            MergedItem(id: "a", copies: [ItemCopy(serverID: "s", item: entries[0])]), explicit: nil, start: .resume(0),
            servers: [SignedInServer(id: "s", name: "Bristol", client: client { request in
                (200, answers[request.url?.path.hasSuffix("/Items/b") == true ? 1 : 0])
            })],
            down: [], display: DisplayCapabilities(supportsHDR: false, maxHeight: 1080),
            queue: [ItemCopy(serverID: "s", item: entries[1])])
        var (held, letGo) = (0, 0)
        playback.staysAwake = { held += 1; return { letGo += 1 } }
        playback.player?.remote(.nextTrack, from: "s")
        await waitUntil { playback.player?.item.id == "b" }
        for _ in 0..<20 { await Task.yield() }
        #expect(held == 1 && letGo == 0)
        if plays {
            playback.player?.freeze(time: 1, duration: 3_000, buffered: 60, chapters: [], playing: true)
        } else {
            await playback.close()
        }
        await waitUntil { letGo == 1 }
        #expect(held == 1 && letGo == 1)
        await playback.close()
    }
}
