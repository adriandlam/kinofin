import AVFoundation
import Foundation
import KinofinKit
import KinofinTestSupport
import Synchronization
import Testing

@testable import KinofinModels

/// A server that hangs once a stream has loaded: AVPlayer's seek in it waits for good. Each of these takes the 15 seconds
/// a stream gets beside the one it replaces.
@MainActor @Suite struct HungSeekTests {
    /// The Mac's new stream takes over all the same, and is sought to its place again. The switch never ended.
    @Test func aStreamWhoseSeekHangsTakesOverInTheEnd() async throws {
        let file = try fixtureFile("subtitles.mp4")
        let next = Hung.player(file)
        let engine = AVPlayerEngine(player: AVPlayer(url: file), subtitles: TextSubtitles(), make: { _ in next })
        var landings = 0
        engine.onEvent = { if $0 == .landed { landings += 1 } }
        engine.start(at: 30)
        await waitUntil { landings == 1 }
        var done = false
        let replacing = Task {
            await engine.replace(with: file, at: 60)
            done = true
        }
        await waitUntil { done }
        #expect(done && engine.player === next && engine.currentTime == nil && landings == 1)
        next.end(true)
        await waitUntil { landings == 2 }
        if !done { next.end(true) }
        await replacing.value
        engine.close()
    }

    /// The iPhone's was let go of already, but nobody watched it from there: the spinner stayed. It is asked for again, and
    /// not called one that Apple's player can't open. The next ones hang too, in the player there is, and in the end that is
    /// said. Paused, nothing is asked until Play is pressed.
    @Test(arguments: [true, false]) func aStreamThatNeverLandsIsAskedForAgainOnTheIPhone(plays: Bool) async throws {
        let file = try fixtureFile("subtitles.mp4")
        let transport = Fixture.playbackServer(.direct)
        let client = JellyfinClient(
            baseURL: URL(string: "https://server.invalid")!,
            identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "t", userID: "u",
            transport: transport)
        let gone = Mutex(false)
        var players = [Hung.player(file), AVPlayer(url: file)]
        let model = TouchPlayerModel(
            copy: PlayableCopy(
                serverID: "s", serverName: "Bristol", itemID: "i1", source: MediaSource(id: "m1", container: "mp4")),
            item: BaseItem(id: "i1", name: "The Long Voyage", serverID: "s", type: "Movie"), client: client,
            start: .resume(nil), prefs: Preferences(defaults: try #require(testDefaults(suiteName: "hung-\(UUID())"))),
            sleep: { wait in
                if [KeepUpOffer.stallLimit, PlayerSessionRules.retryInterval].contains(wait), gone.withLock({ $0 }) {
                    return
                }
                try await Task.sleep(for: .seconds(3_600))
            },
            makePlayer: { _ in players.popLast() ?? AVPlayer() }, makeMPV: { _ in FakeEngine(answers: true) })
        await model.start()
        await waitUntil { model.session.played && !model.isBuffering }
        if !plays {
            model.togglePlayback()
            await waitUntil { !model.isPlaying && !model.isBuffering }
        }
        gone.withLock { $0 = true }
        await model.chooseQuality(.limit(4_000_000))
        if !plays {
            for _ in 0..<100 { await Task.yield() }
            #expect(Fixture.limits(asked: transport.requests).count == 2 && model.isBuffering && model.error == nil)
            model.togglePlayback()
        }
        await waitUntil { model.error != nil }
        #expect(Fixture.limits(asked: transport.requests).count == 5 && model.engineKind == .avPlayer)
        await model.stop()
    }
}

/// Seeks only when told, or when its item's seeks are cancelled.
private final class Hung: AVPlayer {
    private nonisolated let waiting = Mutex<[@Sendable (Bool) -> Void]>([])

    static func player(_ file: URL) -> Hung {
        let item = Item(url: file)
        let player = Hung(playerItem: item)
        item.player = player
        return player
    }

    nonisolated func end(_ landed: Bool) {
        let ended = waiting.withLock { waiting in
            defer { waiting = [] }
            return waiting
        }
        for end in ended { end(landed) }
    }

    override func seek(
        to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime,
        completionHandler: @escaping @Sendable (Bool) -> Void
    ) { waiting.withLock { $0.append(completionHandler) } }

    /// It waits for its seek first.
    override func play() {}

    /// Asked for again, the stream hangs as well.
    override func replaceCurrentItem(with item: AVPlayerItem?) {
        let file = (currentItem?.asset as? AVURLAsset)?.url
        super.replaceCurrentItem(with: item == nil ? nil : file.map { AVPlayerItem(url: $0) })
    }

    private final class Item: AVPlayerItem {
        weak var player: Hung?
        override func cancelPendingSeeks() { player?.end(false) }
    }
}
