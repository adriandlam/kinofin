import AVFoundation
import Foundation
import KinofinKit
@testable import KinofinModels
import KinofinTestSupport
import Testing

@MainActor @Suite struct PhonePlayerPanelsTests {
    private func fixture(time: Double = 2_975, autoplay: Bool = false) -> (TouchPlayerModel, Preferences, [BaseItem]) {
        let defaults = testDefaults(suiteName: "panels-\(UUID())")!
        defaults.set(autoplay, forKey: Preferences.Key.autoplayNext.rawValue)
        let prefs = Preferences(defaults: defaults)
        var episodes = (1...5).map { n in
            var item = BaseItem(id: "e\(n)", name: "Episode \(n)", serverID: "s", type: "Episode")
            item.seriesID = "series"; item.seriesName = "Harbour Lights"; item.parentIndexNumber = 1; item.indexNumber = n
            item.runTimeTicks = 3_000 * PlaybackClock.tick
            return item
        }
        episodes[0].userData = UserData(played: true)
        let item = episodes[1]
        let client = JellyfinClient(baseURL: URL(string: "https://server.invalid")!, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"),
            token: "t", userID: "u", transport: FakeTransport { _ in (404, Data()) })
        let model = TouchPlayerModel(copy: PlayableCopy(serverID: "s", serverName: "Server", itemID: item.id, source: MediaSource(id: "src", container: "mp4")),
            item: item, client: client, start: .resume(nil), prefs: prefs)
        model.freeze(time: time, duration: 3_000, buffered: 3_000, chapters: [], playing: true)
        model.freezePanels(episodes: episodes, streams: [])
        return (model, prefs, episodes)
    }
    @Test func nextAppearsThirtySecondsBeforeEndWithoutAutoplay() {
        let (model, _, episodes) = fixture()
        model.session.updateUpNext()
        #expect(model.upNext?.id == episodes[2].id)
        #expect(!model.countingDown)
    }
    @Test func knownCreditsShowTheCardEarlier() {
        let (model, _, _) = fixture(time: 2_700)
        model.session.use([MediaSegment(kind: .outro, start: 2_700, end: 3_000)])
        model.session.updateUpNext()
        #expect(model.upNext != nil)
    }
    @Test func seekingBackHidesAndCancelStaysDismissed() {
        let (model, _, _) = fixture()
        model.session.updateUpNext()
        model.freeze(time: 2_900, duration: 3_000, buffered: 3_000, chapters: [], playing: true)
        model.session.updateUpNext()
        #expect(model.upNext == nil)
        model.freeze(time: 2_980, duration: 3_000, buffered: 3_000, chapters: [], playing: true)
        model.session.updateUpNext()
        #expect(model.upNext != nil)
        model.session.cancelUpNext(); model.session.updateUpNext()
        #expect(model.upNext == nil)
    }
    @Test func remoteNextWithoutTheCardCountsAsInputAndHandsOffWithZero() {
        let (model, _, episodes) = fixture(time: 100)
        model.session.unattended = PlayerSessionRules.unattendedLimit
        var played: (String, Int)?
        model.playEpisode = { played = ($0.id, $2) }
        model.remote(.subtitle(1), from: "another server")
        #expect(model.asksStillWatching)
        model.remote(.nextTrack, from: "s")
        #expect(played?.0 == episodes[2].id && played?.1 == 0)
        #expect(model.session.attended && !model.asksStillWatching && model.upNext == nil)
    }
    @Test func recapCountsAtTheSpeedOfAHold() {
        let (model, _, _) = fixture(time: 10)
        model.session.use([MediaSegment(kind: .recap, start: 11, end: 30)])
        model.checkSegments()
        model.freeze(time: 11, duration: 3_000, buffered: 3_000, chapters: [], playing: true, holding: true)
        model.checkSegments()
        model.freeze(time: 12, duration: 3_000, buffered: 3_000, chapters: [], playing: true, holding: true)
        model.checkSegments()
        #expect(model.skipLeft == SkipOffers.countdown - 0.5)
    }
    @Test func subtitleDelayStepsReportWhetherTheyMoved() {
        let (model, _, _) = fixture()
        #expect(model.stepSubtitleOffset(by: 1) && model.subtitleOffset > 0)
        model.scrubbing = true
        model.finishTimelineScrub(at: nil)
        #expect(!model.scrubbing)
    }
    @Test func delayAndSpeedAreRememberedInPlayerMemory() {
        let (model, prefs, _) = fixture()
        model.setSubtitleOffset(0.31); model.setSpeed(1.31)
        let saved = PlayerMemory(preferences: prefs).changes(for: model.syncKey)
        #expect(model.subtitleOffset == 0.3 && saved.subtitleOffset == 0.3)
        #expect(model.speed == 1.25 && saved.speed == 1.25)
    }
    @Test func recoveryDoesNotMistakeAShortStreamForAnEnd() {
        #expect(PlayerSessionRules.endsEarly(at: 2_000, runtime: 3_000))
        #expect(!PlayerSessionRules.endsEarly(at: 2_970, runtime: 3_000))
        #expect(!PlayerSessionRules.endsEarly(at: 0, runtime: 0))
        #expect(PlayerSessionRules.recoveryWindow == .seconds(60))
    }
}
