import Foundation
import KinofinKit
import Testing

@testable import KinofinModels

@Suite struct PlayerPolicyTests {
    private let base = URL(string: "https://server.invalid")!
    private var tracks: [MediaStream] {
        var pgs = MediaStream(type: "Subtitle", index: 14, codec: "pgssub", language: "eng")
        pgs.isExternal = true
        return [
            MediaStream(type: "Audio", index: 6, codec: "aac", language: "por", isDefault: true),
            MediaStream(type: "Audio", index: 9, codec: "aac", language: "eng"),
            MediaStream(type: "Audio", index: 12, codec: "aac", language: "eng", displayTitle: "Audio Description"),
            MediaStream(type: "Subtitle", index: 13, codec: "subrip", language: "eng"),
            pgs,
        ]
    }

    @Test func openingTracksUseLanguageAndDescriptionUnlessAnExplicitTrackWasSent() {
        let prefs = TrackPrefs(audioLanguage: "eng", subtitleLanguage: "eng", subtitlesOn: true, showSDH: false)
        #expect(PlayerPolicy.tracks(tracks, prefs: prefs, audioDescription: true, requested: (nil, nil)) == .init(audio: 12, subtitle: 13))
        #expect(PlayerPolicy.tracks(tracks, prefs: prefs, audioDescription: false, requested: (nil, nil)) == .init(audio: 9, subtitle: 13))
        #expect(PlayerPolicy.tracks(tracks, prefs: prefs, audioDescription: true, requested: (6, -1)) == .init(audio: 6, subtitle: nil))
        #expect(PlayerPolicy.tracks(tracks, prefs: prefs, audioDescription: false, requested: (13, 99)) == .init(audio: 9, subtitle: 13))
    }

    /// Same as Audio is the audio that plays, not the one the defaults would have had; only for foreign audio, too.
    @Test func subtitlesNobodyPickedGoByTheAudioAskedFor() {
        var prefs = TrackPrefs(audioLanguage: "por", subtitleLanguage: nil, subtitlesOn: true, showSDH: false)
        func subtitle(audio: Int?) -> Int? { PlayerPolicy.tracks(tracks, prefs: prefs, audioDescription: false, requested: (audio, nil)).subtitle }
        #expect(subtitle(audio: nil) == nil && subtitle(audio: 9) == 13)
        (prefs.audioLanguage, prefs.subtitleLanguage, prefs.ownLanguage) = ("eng", "eng", "eng")
        #expect(subtitle(audio: nil) == nil && subtitle(audio: 6) == 13)
    }

    @Test func cancelledSelectionsRestoreTheLastTracksAndSuccessfulOnesCommitOnlyTheirChanges() {
        let before = TrackChoice(audio: 6, subtitle: 13)
        var change = PlayerPolicy.TrackChange()
        change.stage(before)
        change.stage(.init(audio: 9, subtitle: 13))
        let restored = change.takePrevious()
        #expect(restored == before && change.previous == nil)
        change.stage(before)
        let committed = change.commit(.init(audio: 9, subtitle: 13))
        #expect(committed.audio && !committed.subtitle && change.previous == nil)
        // One that couldn't be shown in the meantime is nobody's pick.
        change.stage(before)
        change.dropSubtitle()
        let refused = change.commit(.init(audio: 6, subtitle: nil))
        #expect(!refused.audio && !refused.subtitle)
    }

    @Test func directTrackSelectionMatchesExposedOptions() {
        #expect(PlayerPolicy.usesSourceTracks(.directPlay))
        #expect(!PlayerPolicy.usesSourceTracks(.directStream))
        #expect(AudioTrackMatch.audibleIndex(for: 9, streams: tracks, languages: ["pt-BR", "en-US"]) == 1)
        #expect(AudioTrackMatch.audibleIndex(for: 9, streams: tracks, languages: ["en-US", "pt-BR", "en-US"]) == 0)
        #expect(AudioTrackMatch.audibleIndex(for: 9, streams: tracks, languages: ["pt-BR", "fr-CA"]) == nil)
        #expect(AudioTrackMatch.audibleIndex(for: 9, streams: tracks, languages: ["pt-BR"]) == nil)
        #expect(PlayerPolicy.subtitleOption(13, in: tracks, optionCount: 1) == 0)
        #expect(PlayerPolicy.subtitleOption(13, in: tracks, optionCount: 2) == nil)
        #expect(PlayerPolicy.isPGS(14, in: tracks))
    }

    @Test(arguments: [Engine.avPlayer, .mpv])
    func convertedStreamUsesTheChosenSourceAndEnglishTrack(_ engine: Engine) throws {
        let source = MediaSource(id: "wanted", container: "mkv",
            transcodingURL: "/Videos/title/master.m3u8?AudioStreamIndex=6&VideoCodec=h264", mediaStreams: tracks)
        let copy = PlayableCopy(serverID: "s", serverName: "Server", itemID: "title", source: source)
        let info = PlaybackInfo(mediaSources: [MediaSource(id: "other", container: "mp4"), source], playSessionID: "play")
        let (matched, decision) = try #require(PlayerPolicy.stream(info, copy: copy, baseURL: base, token: "t", engine: engine, audio: 9, original: false))
        #expect(matched.id == source.id && decision.method == .transcode)
        let query = try #require(URLComponents(url: decision.url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(query.filter { $0.name == "AudioStreamIndex" }.map(\.value) == ["9"])
        #expect(query.contains { $0.name == "ApiKey" })
    }

    @Test func aLimitFromSettingsOnlyCapsAConversion() {
        let configured = Quality.limit(8_000_000)
        let quality = PlayerPolicy.quality(configured: configured, picked: nil, automatic: 10_000_000)
        #expect(quality == configured)
        #expect(PlayerPolicy.conversionLimit(quality: quality, method: .directStream) == nil)
        #expect(PlayerPolicy.conversionLimit(quality: quality, method: .transcode) == 8_000_000)
        #expect(PlayerPolicy.forcedLimit(quality: quality, picked: nil, automatic: 10_000_000) == 8_000_000)
        #expect(PlayerPolicy.quality(configured: configured, picked: .original, automatic: 1_000_000) == .original)
        #expect(PlayerPolicy.convertsToKeepUp(automatic: true, cap: 8_000_000, bitrate: 20_000_000))
        #expect(!PlayerPolicy.convertsToKeepUp(automatic: true, cap: 8_000_000, bitrate: 5_000_000))
        #expect(!PlayerPolicy.convertsToKeepUp(automatic: false, cap: 8_000_000, bitrate: 20_000_000))
    }

    @Test func playFromUsesPictureAndLinkAcrossServersAndHonorsAnExplicitPick() {
        let sharp = copy("a", bitrate: 20_000_000, width: 3840)
        let smooth = copy("b", bitrate: 5_000_000, width: 1920)
        let speeds = ["a": 10_000_000, "b": 10_000_000]
        let screen = DisplayCapabilities(supportsHDR: true, maxHeight: 2160)
        func choose(_ setting: String, explicit: PlayableCopy? = nil, down: Set<String> = []) -> PlayableCopy? {
            CopyRule.playbackCopy([sharp, smooth], explicit: explicit, display: screen, unreachable: down,
                setting: setting, speeds: speeds, remembered: speeds)
        }
        #expect(choose(CopyRule.best) == sharp)
        #expect(choose(CopyRule.automatic) == smooth)
        #expect(choose("a") == sharp)
        #expect(choose("a", down: ["a"]) == smooth)
        #expect(choose(CopyRule.automatic, explicit: sharp) == sharp)
    }

    @Test func resumeUsesFreshMergedProgressAndPlaybackUsesTheChosenCopiesMetadata() {
        var first = BaseItem(id: "title", name: "Same title", serverID: "a", type: "Movie")
        first.userData = UserData(playbackPositionTicks: 900, lastPlayedDate: Date(timeIntervalSince1970: 100))
        var second = first
        second.serverID = "b"
        second.userData = UserData(playbackPositionTicks: 700, lastPlayedDate: Date(timeIntervalSince1970: 200))
        let item = MergedItem(id: "merged", copies: [ItemCopy(serverID: "a", item: first), ItemCopy(serverID: "b", item: second)])
        #expect(PlayerPolicy.item(for: copy("b", bitrate: 1_000_000, width: 1920), in: item.copies)?.serverID == "b")
        #expect(PlayerPolicy.resume(in: item, explicit: nil) == 700)
        #expect(PlayerPolicy.resume(in: item, explicit: 0) == 0)
        #expect(PlayerPolicy.resume(in: item, explicit: 500, fromBeginning: true) == nil)
    }

    @Test func theHDRGuardPicksAPlayableAlternativeBeforeAsking() throws {
        let hdr = copy("a", bitrate: 50_000_000, width: 3840, hdr: true)
        let sdr = copy("b", bitrate: 10_000_000, width: 1920)
        let decision = PlaybackDecision.localFile(base)
        guard case .fallBack(let chosen, _) = PlayerPolicy.hdrPlan(copy: hdr, alternatives: [sdr], decision: decision, losesHDR: true, device: .mac) else {
            Issue.record("Expected a fallback")
            return
        }
        #expect(chosen == sdr)
    }

    @Test func waitsAfterASeekDoNotCountAndOldWaitsExpire() {
        let now = ContinuousClock.now
        var seeked: ContinuousClock.Instant? = now
        var stalls = [now - .seconds(121)]
        #expect(!AutomaticKeepUp.record(.starved, at: now, afterSeek: &seeked, stalls: &stalls))
        #expect(seeked == nil)
        #expect(!AutomaticKeepUp.record(.start, at: now, afterSeek: &seeked, stalls: &stalls))
        #expect(AutomaticKeepUp.record(.cautious, at: now, afterSeek: &seeked, stalls: &stalls))
        #expect(stalls.isEmpty)
        #expect(AutomaticKeepUp.record(.starved, at: now, afterSeek: &seeked, stalls: &stalls))
        #expect(stalls == [now])
        #expect(AutomaticKeepUp.rate(from: (100_000, 2), to: (600_000, 4)) == 2_000_000)
    }

    @Test func theServerGetsTheResumePositionUntilTheSeekLands() {
        let ticks = PlaybackClock.tick
        let start = PlaybackClock.startTicks(.resume(600 * ticks), rewind: 5)
        #expect(PlaybackClock.reportTicks(current: 0, start: start, seekLanded: false) == 595 * ticks)
        #expect(PlaybackClock.reportTicks(current: 0, start: start, seekLanded: false, seekingTo: 610) == 610 * ticks)
        #expect(PlaybackClock.reportTicks(current: 650 * ticks, start: start, seekLanded: true) == 650 * ticks)
    }

    @Test func reportsWaitForStartedAndCoalesceWhileSending() {
        var gate = PlayerPolicy.Progress()
        let premature = gate.begin(session: "old")
        gate.announcedSession = "old"
        let first = gate.begin(session: "old")
        let concurrent = gate.begin(session: "old")
        let coalesced = gate.next(session: "old")
        gate.announcedSession = nil
        let newBeforeStarted = gate.next(session: "new")
        gate.end()
        gate.announcedSession = "new"
        let new = gate.begin(session: "new")
        #expect(!premature && first && !concurrent && coalesced && !newBeforeStarted && new)
        let original = PlaybackReport(itemID: "title", mediaSourceID: "src", playSessionID: "new", positionTicks: 0,
            isPaused: false, playMethod: .transcode, audioStreamIndex: 6)
        let report = PlayerPolicy.update(original, position: 600, playing: false, volume: 0.25, muted: true,
            tracks: .init(audio: 9, subtitle: 13))
        #expect(report.positionTicks == 600 && report.isPaused && report.isMuted && report.volumeLevel == 25)
        #expect(report.audioStreamIndex == 9 && report.subtitleStreamIndex == 13)
    }

    @Test func watchedUsesCreditsOrNinetyPercentAndIgnoresBriefPlayback() {
        var source = MediaSource(id: "src", container: "mp4")
        source.runTimeTicks = 600 * PlaybackClock.tick
        let copy = PlayableCopy(serverID: "s", serverName: "Server", itemID: "title", source: source)
        let now = Date(timeIntervalSince1970: 0)
        func watched(_ seconds: Double, credits: Double? = nil) -> StateChange.Kind? {
            PlayerPolicy.watched(ticks: PlaybackClock.ticks(seconds), item: nil, copy: copy, credits: credits.map(PlaybackClock.ticks), at: now)
        }
        #expect(watched(20) == nil)
        #expect(watched(60) == .progress(ticks: PlaybackClock.ticks(60), at: now, finished: false))
        #expect(watched(540) == .progress(ticks: 0, at: now, finished: true))
        #expect(watched(500, credits: 495) == .progress(ticks: 0, at: now, finished: true))
    }

    @Test func nextEpisodeIgnoresAnotherFileForTheCurrentEpisode() {
        let first = episode("first", number: 1)
        let sameEpisode = episode("second-file", number: 1)
        let next = episode("next", number: 2)
        #expect(PlayerPolicy.episode(first, in: [first, sameEpisode, next])?.id == next.id)
    }

    @Test func nextShowsBeforeCountingDownAndHidesAfterSeekingBack() {
        func next(at time: Double, showing: Bool, sleeping: Bool = false) -> PlayerPolicy.Next {
            PlayerPolicy.upNext(at: time, duration: 100, credits: nil, countdown: 10, isEpisode: true, showing: showing,
                hasNext: true, dismissed: false, sleepsAtEnd: sleeping)
        }
        #expect(next(at: 70, showing: false) == .show(countDown: false))
        #expect(next(at: 90, showing: true) == .countDown)
        #expect(next(at: 60, showing: true) == .hide)
        #expect(next(at: 95, showing: false, sleeping: true) == .none)
        #expect(!PlayerPolicy.canCountDown(autoplay: true, hasNext: true, countingDown: false, asksStillWatching: true))
    }

    /// Finding the next one goes through every episode, and this is asked ten times a second.
    @Test func theNextEpisodeIsLookedForOnlyWhenThereIsSomethingToDo() {
        var looked = 0
        func hasNext(_ answer: Bool) -> Bool {
            looked += 1
            return answer
        }
        func next(at time: Double, dismissed: Bool = false, last: Bool = false) -> PlayerPolicy.Next {
            PlayerPolicy.upNext(
                at: time, duration: 100, credits: 90, countdown: 5, isEpisode: true, showing: false,
                hasNext: hasNext(!last), dismissed: dismissed, sleepsAtEnd: false)
        }
        #expect((0..<90).allSatisfy { next(at: Double($0)) == .none })
        #expect(next(at: 95, dismissed: true) == .none)
        #expect(looked == 0)
        #expect(next(at: 95) == .show(countDown: true))
        #expect(next(at: 95, last: true) == .none)
        #expect(looked == 2)
    }

    /// Ten seconds of countdown are five of the title's at half speed, and twenty at double: it ends as the title does.
    @Test func theCountdownEndsWithTheTitleAtAnySpeed() {
        func next(at time: Double, speed: Double) -> PlayerPolicy.Next {
            PlayerPolicy.upNext(at: time, duration: 100, credits: nil, countdown: 10, isEpisode: true, showing: true,
                hasNext: true, dismissed: false, sleepsAtEnd: false, speed: speed)
        }
        #expect(next(at: 94.5, speed: 0.5) == .none && next(at: 95, speed: 0.5) == .countDown)
        #expect(next(at: 80, speed: 2) == .countDown && next(at: 75, speed: 2) == .stopCounting)
    }

    /// In a playlist: an episode's credits lead on, a film's may have a scene after them.
    @Test func aFilmsCreditsAreNotLeftBeforeTheyEnd() {
        func next(at time: Double, episode: Bool, showing: Bool = true) -> PlayerPolicy.Next {
            PlayerPolicy.upNext(at: time, duration: 100, credits: 60, countdown: 10, isEpisode: episode, showing: showing,
                hasNext: true, dismissed: false, sleepsAtEnd: false)
        }
        #expect(next(at: 60, episode: true, showing: false) == .show(countDown: true))
        #expect(next(at: 60, episode: false, showing: false) == .show(countDown: false))
        #expect(next(at: 89, episode: false) == .none && next(at: 90, episode: false) == .countDown)
    }

    @Test func creditsNeedARealDurationBeforeTheyCanEndTheTitle() {
        #expect(!PlayerPolicy.rollsIntoNext(kind: .outro, end: 100, duration: 0))
        #expect(PlayerPolicy.rollsIntoNext(kind: .outro, end: 99, duration: 100))
        #expect(!PlayerPolicy.rollsIntoNext(kind: .intro, end: 99, duration: 100))
    }

    @Test func chapterStartsKeepTheirNamesAndOnlyEpisodesUseThemAsSegments() {
        let chapters = [Chapter(startPositionTicks: 0), Chapter(startPositionTicks: PlaybackClock.ticks(2), name: "Intro Start")]
        #expect(PlayerPolicy.chapters(chapters).map(\.start) == [0, 2])
        #expect(PlayerPolicy.chapters(chapters).last?.name == "Intro Start")
        var film = BaseItem(id: "f", name: "Film", serverID: "s", type: "Movie")
        film.chapters = chapters
        #expect(PlayerPolicy.namedSegments(film, duration: 100, hasServerSegments: false).isEmpty)
    }

    @Test func scrobbleFollowsPlaybackAndClampsPercent() {
        #expect(PlayerPolicy.scrobble(playing: true, wasPlaying: false, landed: false, waiting: false) == nil)
        #expect(PlayerPolicy.scrobble(playing: true, wasPlaying: false, landed: true, waiting: true) == nil)
        #expect(PlayerPolicy.scrobble(playing: true, wasPlaying: false, landed: true, waiting: false) == .start)
        #expect(PlayerPolicy.scrobble(playing: false, wasPlaying: true, landed: true, waiting: false) == .pause)
        #expect(PlayerPolicy.percent(time: 110, duration: 100) == 100)
    }

    @Test func openingFailuresUseTheExistingWording() {
        #expect(PlaybackFailure.opening(JellyfinError.unauthorized, server: "Home") == "Sign in to Home again to play this.")
        #expect(PlaybackFailure.opening(JellyfinError.unreachable, server: "Home") == "Can’t reach Home.")
    }

    /// An outage lasts a minute by the clock. A stop further on, or long after the last ask (the phone slept), starts
    /// another, with a minute of its own.
    @Test func anOutageIsOnePlaceAndOneMinute() {
        let now = ContinuousClock.now
        var outage = StreamOutage(at: 700, now: now)
        outage.noteAsk(answered: false, now: now + .seconds(30))
        #expect(outage.goesOn(now: now + .seconds(59)) && !outage.goesOn(now: now + .seconds(60)))
        #expect(outage.includes(705, now: now + .seconds(89)))
        #expect(!outage.includes(715, now: now + .seconds(31)) && !outage.includes(705, now: now + .seconds(90)))
    }

    @Test func aSleepTimerSetDuringCreditsWaitsForTheEnd() {
        let timer = SleepTimer(choice: .endOfTitle, until: nil)
        #expect(timer.remaining(now: .now, time: 85, duration: 100, credits: 80, sleepsAtEnd: true) == 14)
        #expect(timer.remaining(now: .now, time: 75, duration: 100, credits: 80, sleepsAtEnd: false) == 5)
    }

    private func copy(_ server: String, bitrate: Int, width: Int, hdr: Bool = false) -> PlayableCopy {
        PlayableCopy(serverID: server, serverName: server, itemID: "title", source: MediaSource(id: "src", container: "mp4",
            mediaStreams: [MediaStream(type: "Video", index: 0, videoRangeType: hdr ? "HDR10" : "SDR", width: width)],
            bitrate: bitrate))
    }

    private func episode(_ id: String, number: Int) -> BaseItem {
        var item = BaseItem(id: id, name: id, serverID: "s", type: "Episode")
        item.parentIndexNumber = 1
        item.indexNumber = number
        return item
    }
}
