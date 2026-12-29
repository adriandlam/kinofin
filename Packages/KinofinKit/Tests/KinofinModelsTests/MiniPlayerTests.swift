import Foundation
import KinofinKit
import KinofinModels
import Testing

@Suite struct MiniPlayerTests {
    @Test func waitingWinsOverPlayingAndExpiresWithoutInventingPlayback() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let target = RemoteTarget(name: "Living Room", deviceID: "tv", kind: .tv, sessions: [])
        let targets = RememberedTargets.join([], live: [target])
        var film = BaseItem(id: "film", name: "Night Ferry", serverID: "s", type: "Movie")
        film.runTimeTicks = 6_000
        let item = MergedItem(id: "film", copies: [ItemCopy(serverID: "s", item: film)])
        var queued = QueuedPlay()
        let request = QueuedPlay.Request(deviceID: "tv", item: item)
        queued.enqueue(request, now: date)
        let playing = NowPlayingPresentation(target: RemoteTarget(name: "Den", deviceID: "mac", kind: .mac, sessions: []), targets: [], position: 0,
            paused: false, playing: true, volume: nil, controls: [], step: 10, issue: nil, requestedTitle: "Other Film")
        let value = try #require(NowPlayingPresentation.miniPlayer(playing: playing, queued: queued, targets: targets, at: date))
        #expect(value.title == "Night Ferry" && value.miniPlayerDetail == "Waiting for Living Room")
        #expect(value.waiting && value.glyph == "appletv" && value.controls.isEmpty)
        #expect(value.miniPlayerAccessibilityLabel == "Waiting for Living Room, Night Ferry")
        #expect(value.cancelPlayLabel == "Cancel Play on Living Room")
        #expect(NowPlayingPresentation.miniPlayer(playing: nil, queued: queued, targets: targets, at: date.addingTimeInterval(120)) == nil)
        #expect(NowPlayingPresentation.miniPlayer(playing: playing, queued: QueuedPlay(), targets: targets, at: date) == playing)
        let started = try #require(NowPlayingPresentation.miniPlayer(playing: nil, queued: QueuedPlay(), starting: request, targets: targets, at: date))
        #expect(!started.waiting && started.title == value.title && started.miniPlayerDetail == "Living Room")
        #expect(started.starting && !value.starting && !playing.starting)
        #expect(started.position == 0 && started.duration == 6_000)
        #expect(started.miniPlayerAccessibilityLabel == "Living Room, Night Ferry. Loading")
    }
    @Test(arguments: [false, true]) func waitingAndPlayingHaveTheSameFirstLineForFilmsAndEpisodes(episode: Bool) throws {
        let date = Date(timeIntervalSince1970: 0)
        let name = episode ? "Don't Do Anything Rash" : "Night Ferry"
        let series = episode ? "Harbour Lights" : nil
        var item = BaseItem(id: "item", name: name, serverID: "s", type: episode ? "Episode" : "Movie")
        item.seriesName = series
        var target = RemoteTarget(name: "Living Room", deviceID: "tv", kind: .tv, sessions: [])
        let targets = RememberedTargets.join([], live: [target])
        var queue = QueuedPlay()
        queue.enqueue(.init(deviceID: "tv", item: MergedItem(id: "item", copies: [ItemCopy(serverID: "s", item: item)])), now: date)
        let waiting = try #require(NowPlayingPresentation.miniPlayer(playing: nil, queued: queue, targets: targets, at: date))
        target.sessions = [TargetSession(serverID: "s", session: RemoteSessionInfo(id: "session", userID: "u", deviceID: "tv", deviceName: "Living Room", client: "Kinofin TV",
            nowPlayingItem: RemoteNowPlayingItem(id: "item", name: name, seriesName: series)))]
        let playing = NowPlayingPresentation(target: target, targets: targets, position: 0, paused: false, playing: true,
            volume: nil, controls: [.playPause], step: 10, issue: nil)
        let ordinary = try #require(NowPlayingPresentation.miniPlayer(playing: playing, queued: QueuedPlay(), targets: targets, at: date))
        #expect(waiting.title == ordinary.title)
        #expect(waiting.title == (episode ? "Harbour Lights" : "Night Ferry"))
    }
}
