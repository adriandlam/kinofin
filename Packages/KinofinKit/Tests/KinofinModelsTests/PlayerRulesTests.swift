import AVFoundation
import Foundation
import KinofinKit
@testable import KinofinModels
import KinofinTestSupport
import Testing

@Suite struct PlayerRulesTests {
    @Test func playbackStartsAFewSecondsBackAndReportsTheStartUntilTheSeekLands() {
        let tick = PlaybackClock.tick
        #expect(PlaybackClock.startTicks(.exact(600 * tick), rewind: 5) == 600 * tick)
        #expect(PlaybackClock.startTicks(.resume(600 * tick), rewind: 5) == 595 * tick)
        #expect(PlaybackClock.startTicks(.resume(3 * tick), rewind: 5) == 0)
        #expect(PlaybackClock.startTicks(.resume(nil)) == 0)
        #expect(PlaybackClock.opensOnKeyframe(.resume(600 * tick), at: 595 * tick, rewind: 5))
        #expect(!PlaybackClock.opensOnKeyframe(.resume(600 * tick), at: 600 * tick, rewind: 0))
        #expect(!PlaybackClock.opensOnKeyframe(.resume(600 * tick), at: 700 * tick, rewind: 5))
        #expect(!PlaybackClock.opensOnKeyframe(.exact(600 * tick), at: 600 * tick, rewind: 5))
        #expect(PlaybackClock.reportTicks(current: 0, start: 595 * tick, seekLanded: false) == 595 * tick)
        #expect(PlaybackClock.reportTicks(current: 700 * tick, start: 595 * tick, seekLanded: true) == 700 * tick)
        func near(_ place: Double) -> Bool {
            PlaybackClock.landsNear(place, from: 1_000, duration: 6_000, chapters: [600, 1_800])
        }
        #expect(near(2_000) && near(300) && near(0))
        #expect(!near(1_800) && !near(6_000) && !near(1_025) && !near(975))
        #expect(PlaybackClock.seekTarget(-4, duration: 100) == 0)
        #expect(PlaybackClock.seekTarget(150, duration: 100) == 99)
        #expect(PlaybackClock.seekTarget(150, duration: 0) == 150)
    }

    @Test func chaptersAndTimesReadAsTheMacReadsThem() {
        let chapters = [100.0, 200, 300]
        #expect(PlaybackClock.chapterTarget(from: 150, chapters: chapters, direction: 1) == 200)
        #expect(PlaybackClock.chapterTarget(from: 150, chapters: chapters, direction: -1) == 100)
        #expect(PlaybackClock.chapterTarget(from: 101, chapters: chapters, direction: -1) == 0)
        #expect(PlaybackClock.chapterTarget(from: 350, chapters: chapters, direction: 1) == nil)
        #expect(PlaybackClock.chapterTarget(from: 50, chapters: [], direction: -1) == nil)
        #expect(PlaybackClock.text(1_940) == "32:20")
        #expect(PlaybackClock.text(5_025) == "1:23:45")
        #expect(PlaybackClock.text(-3) == "0:00")
    }

    @Test func doubleTapsAddUpOneWayAndStartAgainTheOther() {
        var run = SeekRun.adding(10, to: nil)
        #expect(run == SeekRun(seconds: 10, presses: 1) && run.phrase == "10 seconds")
        run = SeekRun.adding(10, to: run)
        #expect(run == SeekRun(seconds: 20, presses: 2))
        run = SeekRun.adding(-10, to: run)
        #expect(run == SeekRun(seconds: -10, presses: 1) && run.phrase == "10 seconds")
        #expect(SeekRun(seconds: 1, presses: 1).phrase == "1 second")
    }

    /// (owner, 2026-12-23: a double tap "opens the media controls instead of just skipping")
    @Test func aDoubleTapOnASideOnlySkips() {
        var taps = PictureTaps()
        let start = ContinuousClock.now
        func tap(_ x: Double, _ after: Double) -> PictureTaps.Act? { taps.tap(x: x, width: 844, at: start + .seconds(after)) }
        #expect(tap(100, 0) == .wait)
        #expect(tap(120, 0.2) == .skip(-1))
        #expect(tap(100, 0.9) == .skip(-1))  // the run goes on
        #expect(tap(700, 1) == .wait)  // the other side starts its own
        #expect(tap(700, 1.4) == .wait)  // too late for a double tap: another single one
        #expect(tap(700, 1.6) == .skip(1))
        #expect(tap(700, 2.6) == .wait)
        #expect(tap(422, 2.7) == .controls)  // the middle acts at once, and a double tap there counts once
        #expect(tap(422, 2.9) == nil)
        #expect(tap(422, 3.3) == .controls)
    }

    @Test func gesturesActByWhereTheFingerIs() {
        #expect(PlayerGestures.doubleTapDirection(x: 1, width: 844) == -1)
        #expect(PlayerGestures.dragTarget(x: 843, width: 844) == .volume)
        #expect(PlayerGestures.doubleTapDirection(x: 100, width: 844) == -1)
        #expect(PlayerGestures.doubleTapDirection(x: 700, width: 844) == 1)
        #expect(PlayerGestures.doubleTapDirection(x: 422, width: 844) == nil)
        #expect(PlayerGestures.doubleTapDirection(x: 10, width: 0) == nil)
        #expect(PlayerGestures.dragTarget(x: 100, width: 844) == .brightness)
        #expect(PlayerGestures.dragTarget(x: 700, width: 844) == .volume)
        #expect(PlayerGestures.dragTarget(x: 422, width: 844) == .close)
        // Up is more; a drag the picture's height runs the whole range, and stops at either end.
        #expect(PlayerGestures.level(from: 0.5, dragged: -195, height: 390) == 1)
        #expect(PlayerGestures.level(from: 0.5, dragged: 97.5, height: 390) == 0.25)
        #expect(PlayerGestures.level(from: 0.2, dragged: 390, height: 390) == 0)
        #expect(PlayerGestures.isVertical(dx: 2, dy: 20) && !PlayerGestures.isVertical(dx: 20, dy: 20))
        #expect(!PlayerGestures.isVertical(dx: 0, dy: 8))
        #expect(PlayerGestures.closes(dragged: 130, predicted: 130) && PlayerGestures.closes(dragged: 60, predicted: 300))
        #expect(!PlayerGestures.closes(dragged: 60, predicted: 100))
        #expect(PlayerGestures.holdRate == 2)
    }

    @Test func compactPlaybackControlsStayClearOfEdgesAndPills() {
        #expect(PlayerGestures.sidePadding(leading: 0, trailing: 0) == 16)
        #expect(PlayerGestures.sidePadding(leading: 59, trailing: 59) == 0)
        #expect(PlayerGestures.sidePadding(leading: 59, trailing: 8) == 8)
        #expect(PlayerPills.skipBottomPadding(controlsShown: true, separateBarHeight: nil) == 100)
        #expect(PlayerPills.skipBottomPadding(controlsShown: false, separateBarHeight: nil) == 13)
        #expect(PlayerPills.skipBottomPadding(controlsShown: true, separateBarHeight: 64) == 128)
        #expect(!PlayerPills.feedbackVisible(controlsShown: true, separateBars: false, accessibilityKeepsControls: false))
        #expect(PlayerPills.feedbackVisible(controlsShown: true, separateBars: false, accessibilityKeepsControls: true))
        #expect(!PlayerSpinner.showsPlayPause(inSeparateBar: false, loading: true))
        #expect(PlayerSpinner.showsPlayPause(inSeparateBar: true, loading: true))
    }

    @Test func sharedSpeedAndBitrateLabels() {
        #expect(PlaybackClock.speedLabel(1) == "1×")
        #expect(PlaybackClock.speedLabel(1.25) == "1.25×")
        #expect(KeepUpOffer.bitrateLabel(683_000) == "683 kbps")
        #expect(KeepUpOffer.bitrateLabel(1_500_000) == "1.5 Mbps")
        #expect(KeepUpOffer.bitrateLabel(8_000_000) == "8 Mbps")
    }

    @Test func subtitlesStayWithThePictureAndClearOverlappingControls() {
        #expect(!SubtitleDrawing.showsOnDevice(externalVideo: true))
        #expect(SubtitleDrawing.showsOnDevice(externalVideo: false))
        #expect(PlayerGestures.subtitleLift(spaceBelow: 100) == 0)
        #expect(PlayerGestures.subtitleLift(spaceBelow: 40) == 40)
        #expect(PlayerGestures.subtitleLift(spaceBelow: 0) == 80)
        // The Up Next card is taller than the controls it stands in for.
        #expect(PlayerGestures.subtitleLift(spaceBelow: 40, clearing: 190) == 150)
        #expect(PlayerGestures.subtitleLift(spaceBelow: 40, clearing: 0) == 0)
        // mpv's lift: a quarter in landscape as before, nothing over the 5% in portrait, where the controls are below.
        #expect(abs(PlayerGestures.subtitleLiftShare(pictureHeight: 402, spaceBelow: 0) - 0.249) < 0.001)
        #expect(PlayerGestures.subtitleLiftShare(pictureHeight: 226, spaceBelow: 324) == 0.05)
        #expect(PlayerGestures.subtitleLiftShare(pictureHeight: 0, spaceBelow: 0) == 0.25)
    }

    /// A playlist goes from one show to another: the card names the show then, and the time left of one begun.
    @Test func upNextNamesAnotherShowAndTheTimeLeft() {
        func episode(_ id: String, of show: String) -> BaseItem {
            var item = BaseItem(id: id, name: id, serverID: "s", type: "Episode")
            item.seriesID = show; item.seriesName = "Show \(show)"; item.runTimeTicks = 40 * 60 * PlaybackClock.tick
            return item
        }
        var next = episode("b", of: "2")
        #expect(PlayerPills.upNextShow(next, after: episode("a", of: "2")) == nil)
        #expect(PlayerPills.upNextShow(next, after: episode("a", of: "1")) == "Show 2")
        #expect(EpisodeLabels.length(next) == "40 min")
        next.userData = UserData(playbackPositionTicks: 28 * 60 * PlaybackClock.tick)
        #expect(EpisodeLabels.length(next) == "12 min left")
    }

    @Test func upNextAnnouncesTheEpisodeAndWhetherPlaybackWillStart() {
        // Another season's episode says so: "1." alone reads as this season's first.
        func episode(_ season: Int, _ number: Int?) -> BaseItem {
            var item = BaseItem(id: "\(season)", name: "Pilot", serverID: "s", type: "Episode")
            (item.seriesID, item.parentIndexNumber, item.indexNumber) = ("show", season, number)
            return item
        }
        #expect(PlayerPills.upNextTitle(episode(1, 4), after: episode(1, 2)) == "4. Pilot")
        #expect(PlayerPills.upNextTitle(episode(2, 1), after: episode(1, 5)) == "S2, E1 Pilot")
        #expect(PlayerPills.upNextTitle(episode(2, nil), after: episode(1, 5)) == "Pilot")
        #expect(PlayerPills.upNextAnnouncement(title: "Pilot", asksStillWatching: false, countdown: 8) == "Up Next in 8 seconds, Pilot")
        #expect(PlayerPills.upNextAnnouncement(title: "Pilot", asksStillWatching: true, countdown: nil) == "Still watching?")
        #expect(PlayerPills.upNextAnnouncement(title: "Pilot", asksStillWatching: false, countdown: nil) == "Up Next, Pilot")
    }

    @Test func rotationPrefersTheActiveApplicationWindowOverAnExternalDisplay() {
        #expect(PlayerWindowSelection.preferredIndex(in: [(false, true, true), (true, true, false), (true, true, true)]) == 2)
        #expect(PlayerWindowSelection.preferredIndex(in: [(false, true, true), (true, false, false)]) == 1)
        #expect(PlayerWindowSelection.preferredIndex(in: [(false, true, true)]) == nil)
    }

    @MainActor @Test func switchControlKeepsTimedControlsAvailableWithoutVoiceOver() {
        let controls = TouchControlsVisibility(shown: false)
        controls.pin(true, .voiceOver)
        controls.hide()
        #expect(controls.shown)
    }

    @Test func pillsSayWhatTheMacSays() {
        #expect(SkipLabels.title(.intro) == "Skip Intro" && SkipLabels.title(.recap) == "Skip Recap")
        #expect(SkipLabels.title(.outro) == "Skip Credits" && SkipLabels.title(.preview) == "Skip Preview")
        #expect(SkipLabels.title(.commercial) == "Skip Ad")
        #expect(SkipLabels.skipped(.intro) == "Intro skipped" && SkipLabels.watch(.intro) == "Watch Intro")
        #expect(SkipLabels.skipped(.outro) == "Credits skipped" && SkipLabels.watch(.outro) == "Watch Credits")
        #expect(PlayerPills.showsKeepUp(skipOffered: false, upNext: false, panelOpen: false, pill: false))
        #expect(!PlayerPills.showsKeepUp(skipOffered: true, upNext: false, panelOpen: false, pill: false))
        #expect(!PlayerPills.showsKeepUp(skipOffered: false, upNext: false, panelOpen: false, pill: true))
        // The keep-up card shows top right, on Back's line (owner, 2026-12-06: "should be top right"). It waits under
        // the Skip button, Up Next and a panel as before, and under the pill that now shares its corner.
        #expect(!PlayerPills.showsKeepUp(skipOffered: false, upNext: true, panelOpen: false, pill: false))
        #expect(!PlayerPills.showsKeepUp(skipOffered: false, upNext: false, panelOpen: true, pill: false))
        #expect(PlayerControlsTiming.idle == .seconds(3) && PlayerControlsTiming.glance == .seconds(1.5))
    }

    @Test func anIntroSkipsItselfOnceAndARecapCountsDown() {
        var skips = SkipOffers(plan: SegmentPlan(
            [MediaSegment(kind: .intro, start: 10, end: 40), MediaSegment(kind: .recap, start: 100, end: 160)],
            duration: 3_000, skipIntros: true, skipCredits: true))
        #expect(skips.check(at: 9, held: false, speed: 1, skipRecaps: true) == .none)
        #expect(skips.check(at: 10, held: false, speed: 1, skipRecaps: true) == .skipped(to: 40, kind: .intro))
        // Back into it: once is enough.
        #expect(skips.check(at: 11, held: false, speed: 1, skipRecaps: true) == .none && skips.offer == nil)
        _ = skips.check(at: 99.5, held: false, speed: 1, skipRecaps: true)
        #expect(skips.check(at: 100, held: false, speed: 1, skipRecaps: true) == .none)
        #expect(skips.offer == .offer(to: 160, kind: .recap) && skips.left == SkipOffers.countdown)
        _ = skips.check(at: 101, held: false, speed: 1, skipRecaps: true)
        _ = skips.check(at: 102, held: false, speed: 1, skipRecaps: true)
        #expect(skips.left == 3)
        // Held (the timeline, a panel): the seconds wait.
        _ = skips.check(at: 103, held: true, speed: 1, skipRecaps: true)
        #expect(skips.left == 3)
        // At 2× the video's clock runs twice as fast as the watcher's.
        _ = skips.check(at: 104, held: false, speed: 2, skipRecaps: true)
        #expect(skips.left == 2.5)
        _ = skips.check(at: 105.5, held: false, speed: 1, skipRecaps: true)
        #expect(skips.check(at: 106, held: false, speed: 1, skipRecaps: true) == .none && skips.left == 0.5)
        #expect(skips.check(at: 106.5, held: false, speed: 1, skipRecaps: true) == .countdownEnded)
        #expect(skips.take() == 160 && skips.offer == nil && skips.left == nil)
    }

    @Test func aJumpIntoARecapOnlyOffersIt() {
        var skips = SkipOffers(plan: SegmentPlan([MediaSegment(kind: .recap, start: 100, end: 160)], duration: 3_000,
            skipIntros: true, skipCredits: true))
        _ = skips.check(at: 20, held: false, speed: 1, skipRecaps: true)
        _ = skips.check(at: 120, held: false, speed: 1, skipRecaps: true)
        #expect(skips.offer == .offer(to: 160, kind: .recap) && skips.left == nil)
        _ = skips.check(at: 170, held: false, speed: 1, skipRecaps: true)
        #expect(skips.offer == nil)
    }

    @Test func keepUpOffersSayWhatTheMacsCardSays() {
        let stalls = KeepUpOffer(limit: 8_000_000, sdr: false)
        #expect(stalls.text == "Playback keeps stopping to load" && stalls.button == "Play at 8 Mbps")
        #expect(stalls.symbol == "wifi.exclamationmark")
        #expect(KeepUpOffer(limit: 12_000_000, sdr: true).button == "Play at 12 Mbps in SDR")
        // No server, no number, and nothing about the line now: nobody has measured it (2026-12-25).
        #expect(KeepUpOffer(limit: 8_000_000, sdr: false, why: .start).text == "Playback may stop to load")
        let roomy = KeepUpOffer(limit: nil, sdr: false, why: .roomy)
        #expect(roomy.text == "Your connection is fast enough now")
        #expect(roomy.button == "Play in Original" && roomy.symbol == "wifi")
        #expect(KeepUpOffer.bitrateLabel(1_500_000) == "1.5 Mbps")
        let now = ContinuousClock.now
        let old = now - .seconds(200)
        let recent = now - .seconds(30)
        #expect(KeepUpOffer.starvedWaits([old, recent], now: now, starved: true) == [recent, now])
        #expect(KeepUpOffer.starvedWaits([recent], now: now, starved: false) == [recent])
    }

    @Test func theLinkOnlyChoosesBetweenCopiesOfEqualPicture() {
        func copy(_ id: String, server: String, hdr: Bool, width: Int, bitrate: Int) -> PlayableCopy {
            PlayableCopy(serverID: server, serverName: server, itemID: id, source: MediaSource(
                id: id, container: "mp4", mediaStreams: [MediaStream(type: "Video", index: 0, videoRangeType: hdr ? "HDR10" : "SDR",
                    width: width, height: width * 9 / 16)], bitrate: bitrate))
        }
        let heavy = copy("heavy", server: "bristol", hdr: false, width: 1920, bitrate: 30_000_000)
        let light = copy("light", server: "edinburgh", hdr: false, width: 1920, bitrate: 8_000_000)
        let hdr = copy("hdr", server: "bristol", hdr: true, width: 3840, bitrate: 60_000_000)
        let rates = ["bristol": 10_000_000, "edinburgh": 10_000_000]
        let fits = { (c: PlayableCopy) in CopyRule.fits(c, rate: rates[c.serverID]) }
        let sdrPhone = DisplayCapabilities(supportsHDR: false, maxHeight: 1179)
        #expect(CopyChoice.defaultCopy([heavy, light], display: sdrPhone, unreachable: [], fits: fits)?.id == light.id)
        // HDR scores first: an HDR phone keeps the 4K HDR copy on a slow link.
        let hdrPhone = DisplayCapabilities(supportsHDR: true, maxHeight: 1179)
        #expect(CopyChoice.defaultCopy([heavy, light, hdr], display: hdrPhone, unreachable: [], fits: fits)?.id == hdr.id)
        #expect(CopyRule.fits(heavy, rate: nil) && CopyRule.fits(light, rate: 10_000_000))
        #expect(!CopyRule.fits(heavy, rate: 10_000_000))
    }
}

@Suite struct PlaybackFailureTests {
    @Test func aServerRefusingTheFileSaysSoWithItsCode() {
        let http = PlaybackFailure.httpStatus(logStatus: -12938, comment: "HTTP 404: File Not Found")
        #expect(http == 404)
        #expect(PlaybackFailure.text(server: "Home", landed: true, code: -12938, http: http)
            == "Home couldn’t find this title’s file.\nError \u{2212}12938, HTTP 404")
        #expect(PlaybackFailure.message(server: "Home", landed: true, http: 403) == "Home refused this title.")
        #expect(PlaybackFailure.message(server: "Home", landed: true, http: 502) == "Home had a problem sending this title.")
    }

    @Test func anOutageStillReadsAsLostTheConnection() {
        #expect(PlaybackFailure.httpStatus(logStatus: -1009, comment: "The Internet connection appears to be offline.") == nil)
        #expect(PlaybackFailure.text(server: "Home", landed: true, code: -1009, http: nil) == "Lost the connection to Home.\nError \u{2212}1009")
        #expect(PlaybackFailure.text(server: "Home", landed: false, code: nil, http: nil) == "Home couldn’t send this title.")
    }
}

@Suite struct PlayerSpinnerTests {
    /// AVPlayer's pause for breath has two seconds: on a slow line it stood for 80, with film loaded and nothing moving.
    @Test func aWaitWithTheVideoAheadLoadedSpinsOnlyIfItLasts() {
        #expect(PlayerSpinner.decide(waiting: true, opening: false, seeking: false, at: 120, loadedThrough: 150)
            == .after(.seconds(2)))
        #expect(PlayerSpinner.decide(waiting: false, opening: false, seeking: false, at: 120, loadedThrough: nil) == .hidden)
    }

    @Test func theOpeningAndASeekPastWhatsLoadedSpinAtOnce() {
        #expect(PlayerSpinner.decide(waiting: true, opening: true, seeking: false, at: 0, loadedThrough: 30) == .now)
        #expect(PlayerSpinner.decide(waiting: true, opening: false, seeking: true, at: 900, loadedThrough: nil) == .now)
        // A seek inside what's loaded lands at once: no spinner.
        #expect(PlayerSpinner.decide(waiting: true, opening: false, seeking: true, at: 130, loadedThrough: 150) == .hidden)
    }

    @Test func aStallSpinsOnlyOnceItHasLastedHalfASecond() {
        #expect(PlayerSpinner.decide(waiting: true, opening: false, seeking: false, at: 149.6, loadedThrough: 150) == .after(PlayerSpinner.delay))
        #expect(PlayerSpinner.decide(waiting: true, opening: false, seeking: false, at: 200, loadedThrough: nil) == .after(PlayerSpinner.delay))
        #expect(PlayerSpinner.delay == .milliseconds(500))
    }
}

@MainActor @Suite struct TouchPlayerModelTests {
    @Test func playWithThisIPhoneChosenOpensThePhonesPlayer() async throws {
        let defaults = try #require(testDefaults(suiteName: "touch-play-\(UUID())"))
        var asked: [(String, Int64?)] = []
        let remote = RemoteModel(servers: [], open: FakeSockets().open, defaults: defaults,
            playHere: { _, item, _, start, _, _ in asked.append((item.id, start)) })
        let item = LibraryMerger.merge([[ItemCopy(serverID: "bristol", item: BaseItem(id: "m", name: "Film", serverID: "bristol", type: "Movie"))]])[0]
        #expect(remote.destination == .phone)
        #expect(await remote.playFromLibrary(item, startPositionTicks: 0) == .phone)
        #expect(asked.count == 1 && asked.first?.1 == 0)
    }

    @Test func playWithTheChosenDeviceGoneAwayPlaysOnThisIPhone() async throws {
        let defaults = try #require(testDefaults(suiteName: "touch-play-gone-\(UUID())"))
        // Remembered from last time, and not on any server now.
        defaults.set("living-room", forKey: Preferences.Key.lastRemoteDestination.rawValue)
        var asked: [String] = []
        let remote = RemoteModel(servers: [], open: FakeSockets().open, defaults: defaults,
            playHere: { _, item, _, _, _, _ in asked.append(item.id) })
        #expect(remote.destination == .target(deviceID: "living-room") && remote.destinationTarget == nil)
        let item = LibraryMerger.merge([[ItemCopy(serverID: "bristol", item: BaseItem(id: "m", name: "Film", serverID: "bristol", type: "Movie"))]])[0]
        #expect(await remote.playFromLibrary(item) == .phone)
        #expect(asked == [item.id])
    }

    @Test func theServerHearsTheStartAndTheStopWhereThePhoneResumed() async throws {
        let transport = FakeTransport { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/PlaybackInfo") {
                return (200, Data(#"{"MediaSources":[{"Id":"src","Container":"mp4","SupportsDirectPlay":true}],"PlaySessionId":"ps"}"#.utf8))
            }
            if path.hasPrefix("/Sessions/Playing") { return (204, Data()) }
            return (404, Data())
        }
        let client = JellyfinClient(baseURL: URL(string: "https://bristol.example.com")!,
            identity: ClientIdentity(deviceID: "phone", deviceName: "Phone"), token: "token", userID: "user", transport: transport)
        var item = BaseItem(id: "movie", name: "The Long Voyage", serverID: "bristol", type: "Movie")
        item.runTimeTicks = 6_000 * PlaybackClock.tick
        let copy = PlayableCopy(serverID: "bristol", serverName: "Bristol", itemID: "movie",
            source: MediaSource(id: "src", container: "mp4", supportsDirectPlay: true))
        let prefs = Preferences(defaults: testDefaults(suiteName: "touch-player-\(UUID())")!)
        let model = TouchPlayerModel(copy: copy, item: item, client: client, start: .resume(600 * PlaybackClock.tick), prefs: prefs,
            sleep: { _ in try await Task.sleep(for: .seconds(3_600)) }, makePlayer: { _ in AVPlayer() })
        await model.start()
        await model.stop()
        func body(_ suffix: String) throws -> [String: Any] {
            let request = try #require(transport.requests.last { $0.url?.path == "/Sessions/Playing\(suffix)" })
            let data = try #require(request.httpBody)
            let object = try JSONSerialization.jsonObject(with: data)
            return try #require(object as? [String: Any])
        }
        #expect(try body("")["PositionTicks"] as? Int64 == 595 * PlaybackClock.tick)
        let stopped = try body("/Stopped")
        #expect(stopped["PositionTicks"] as? Int64 == 595 * PlaybackClock.tick && stopped["PlaySessionId"] as? String == "ps")
        #expect(model.title == "The Long Voyage" && model.episodeLine == nil)
    }
}

@Suite struct PlayerAuditFixTests {
    @Test func escapeCancelsUpNextBeforeItClosesThePlayer() {
        #expect(PlayerEscape.action(sheet: true, panel: true, upNext: true) == .closeSheet)
        #expect(PlayerEscape.action(sheet: false, panel: true, upNext: true) == .closePanel)
        #expect(PlayerEscape.action(sheet: false, panel: false, upNext: true) == .cancelUpNext)
        #expect(PlayerEscape.action(sheet: false, panel: false, upNext: false) == .closePlayer)
    }
    @Test func aHoldNeverBecomesALevelDragAndPinchesSnap() {
        #expect(PlayerGestures.startsLevelDrag(dx: 0, dy: 40, holding: false))
        #expect(!PlayerGestures.startsLevelDrag(dx: 0, dy: 40, holding: true))
        #expect(PlayerGestures.zoomsToFill(magnification: 1.2, fills: false))
        #expect(!PlayerGestures.zoomsToFill(magnification: 0.8, fills: true))
        #expect(PlayerGestures.zoomsToFill(magnification: 1.0, fills: true))
        #expect(PlayerGestures.zoomNotice(fills: true) == "Fill Screen" && PlayerGestures.zoomNotice(fills: false) == "Fit to Screen")
    }
    @Test func arrowKeysStepTheSystemVolumeInSixteenths() {
        #expect(PlayerGestures.adjustedVolume(0.5, direction: 1) == 0.5625)
        #expect(PlayerGestures.adjustedVolume(0.98, direction: 1) == 1)
        #expect(PlayerGestures.adjustedVolume(0.02, direction: -1) == 0)
    }
    @Test func theScrubPreviewStaysOverTheFingerInsideTheTimeline() {
        #expect(PlayerPictureGeometry.previewOffset(at: 200, timelineWidth: 400, previewWidth: 220) == 0)
        #expect(PlayerPictureGeometry.previewOffset(at: 0, timelineWidth: 400, previewWidth: 220) == -90)
        #expect(PlayerPictureGeometry.previewOffset(at: 400, timelineWidth: 400, previewWidth: 220) == 90)
    }
    @Test func skipWordsCountProperlyAndTheLiftFollowsTheText() {
        #expect(SkipLabels.countdownValue(0.4) == "skips in 1 second")
        #expect(SkipLabels.countdownValue(4.2) == "skips in 5 seconds")
        #expect(SkipLabels.countdownValue(nil) == "")
        #expect(PlayerPills.skipBottomPadding(controlsShown: true, separateBarHeight: nil, timesLine: 30) == 114)
    }
    @Test func playbackInfoReadsAsSentences() {
        #expect(PlayerInfoWords.engine(.avPlayer) == "AVPlayer" && PlayerInfoWords.engine(.mpv) == "mpv")
        #expect(DiagnosticsReport.method(nil) == "Starting" && DiagnosticsReport.method(.directPlay) == "Direct Play")
        #expect(DiagnosticsReport.method(.directStream) == "Direct Stream" && DiagnosticsReport.method(.transcode) == "Transcoding")
        #expect(PlayerInfoWords.why(method: .transcode, reasons: ["VideoCodecNotSupported", "AudioCodecNotSupported"])
            == "The video format and the audio format")
        #expect(PlayerInfoWords.track(MediaStream(type: "Audio", index: 0, codec: "pcm_s24le", language: "eng", channels: 2)) == "English, PCM Stereo")
        #expect(PlayerInfoWords.track(MediaStream(type: "Subtitle", index: 1, codec: "mov_text", language: "eng")) == "English, Timed Text")
        #expect(PlayerInfoWords.track(MediaStream(type: "Subtitle", index: 1, codec: "dvd_subtitle", language: "eng")) == "English, VobSub")
        #expect(PlayerInfoWords.playback(.directStream) == "Direct Stream" && PlayerInfoWords.playback(.transcode) == "Transcoding")
        #expect(NowPlayingVersion.menuHeader(copy: PlayableCopy(serverID: "s", serverName: "Home", itemID: "i",
            source: MediaSource(id: "src", container: "mkv")), playMethod: "Transcode")?.contains("Transcoding") == true)
    }
}

@Suite struct AutomaticKeepUpTests {
    @Test func aRepeatedOrLongStallStepsDownUntilTheLowestLimit() {
        #expect(AutomaticKeepUp.stepDown(starvedWaits: 1, longWait: false, manual: false, downloaded: false,
            current: 60_000_000, observed: nil) == nil)
        #expect(AutomaticKeepUp.stepDown(starvedWaits: 2, longWait: false, manual: false, downloaded: false,
            current: 60_000_000, observed: nil) == 40_000_000)
        #expect(AutomaticKeepUp.stepDown(starvedWaits: 0, longWait: true, manual: false, downloaded: false,
            current: 40_000_000, observed: 11_000_000) == 8_000_000)
        #expect(AutomaticKeepUp.stepDown(starvedWaits: 2, longWait: false, manual: false, downloaded: false,
            current: 2_000_000, observed: 800_000) == 1_000_000)
        #expect(AutomaticKeepUp.stepDown(starvedWaits: 2, longWait: false, manual: false, downloaded: false,
            current: 4_000_000, observed: 800_000) == 1_000_000, "under every step, the lowest at once")
        #expect(AutomaticKeepUp.stepDown(starvedWaits: 2, longWait: true, manual: false, downloaded: false,
            current: 1_000_000, observed: nil) == nil)
    }

    @Test func aManualChoiceOrDownloadKeepsItsQuality() {
        #expect(AutomaticKeepUp.stepDown(starvedWaits: 2, longWait: true, manual: true, downloaded: false,
            current: 60_000_000, observed: nil) == nil)
        #expect(AutomaticKeepUp.stepDown(starvedWaits: 2, longWait: true, manual: false, downloaded: true,
            current: 60_000_000, observed: nil) == nil)
    }
}
