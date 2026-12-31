import AVFoundation
import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

@testable import KinofinUI

@MainActor private func sleeper(type: ItemKind = "Episode") throws -> PlayerModel {
    let client = JellyfinClient(
        baseURL: URL(string: "https://jellyfin.example.com")!, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"),
        token: "T", userID: "u1", transport: FakeTransport { _ in (204, Data()) })
    let copy = PlayableCopy(serverID: "s1", serverName: "home", itemID: "e7", source: MediaSource(id: "m1", container: "mp4"))
    let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "kinofin-tests-\(UUID().uuidString)")))
    return PlayerModel(
        copy: copy, client: client, start: .resume(nil), item: BaseItem(id: "e7", name: "E7", serverID: "s1", type: type),
        prefs: prefs, sleep: { _ in try await Task.sleep(for: .seconds(3600)) }, makePlayer: { _ in AVPlayer() })
}

private let e8 = BaseItem(id: "e8", name: "E8", serverID: "s1", type: "Episode")

@MainActor @Test func sleepTimerUpdatesTheMenuAndPausesThePlayer() throws {
    let model = try sleeper()
    let start = Date(timeIntervalSinceReferenceDate: 0)
    model.freeze(time: 100, duration: 3000, buffered: 3000, chapters: [], playing: true, next: e8)
    var choices: [SleepTimer.Choice?] = []
    model.onSleepTimer = { choices.append($0?.choice) }
    model.setSleepTimer(.minutes(30), now: start)
    #expect(model.sleepLabel == "30 min")
    model.session.checkSleep(now: start + 30 * 60 - 5)
    #expect(model.sleepLabel == "1 min" && model.session.sleepFade == 0.5)
    model.session.checkSleep(now: start + 30 * 60)
    #expect(model.sleepLabel == nil && !model.isPlaying)
    #expect(choices == [.minutes(30), nil])
}

/// Off takes the timer and its fade away; a movie's ends at the end of the movie.
@MainActor @Test func sleepTimerOffAndNames() throws {
    let model = try sleeper(type: "Movie")
    let start = Date(timeIntervalSinceReferenceDate: 0)
    model.setSleepTimer(.minutes(15), now: start)
    model.session.checkSleep(now: start + 15 * 60 - 2)
    #expect(model.session.sleepFade < 1)
    model.perform(.sleep(nil))
    #expect(model.session.sleepTimer == nil && model.session.sleepFade == 1)
    model.perform(.sleep(.endOfTitle))
    #expect(model.sleepLabel == "End of Movie" && model.notice == "Sleep Timer: End of Movie")
    #expect(SleepTimer.Choice.endOfTitle.title(movie: true) == "End of Movie")
    #expect(SleepTimer.Choice.endOfTitle.title(movie: false) == "End of Episode")
    #expect(SleepTimer.choices.map { $0.title(movie: false) } == [
        "15 Minutes", "30 Minutes", "45 Minutes", "60 Minutes", "90 Minutes", "End of Episode",
    ])
}

@Test func noEndOfTitle() {
    #expect(SleepTimer.choices(live: true) == [15, 30, 45, 60, 90].map(SleepTimer.Choice.minutes))
    #expect(SleepTimer.choices(live: false) == SleepTimer.choices)
}
