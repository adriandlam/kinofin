import Foundation
import KinofinModels
import KinofinTestSupport
import Testing

@testable import KinofinKit

private let second: Int64 = 10_000_000
private let episode = RemoteNowPlayingItem(
    id: "episode", name: "Chikhai Bardo", seriesName: "Severance", parentIndexNumber: 4, indexNumber: 7,
    runTimeTicks: 3_200 * second)

private func presentation(item: RemoteNowPlayingItem?, playing: Bool = true) -> NowPlayingPresentation {
    let target = RemoteTarget(name: "Living Room", deviceID: "tv", kind: .tv, sessions: [TargetSession(
        serverID: "server", session: RemoteSessionInfo(
            id: "session", userID: "owner", deviceID: "tv", deviceName: "Living Room", client: "Kinofin TV",
            nowPlayingItem: item))])
    return NowPlayingPresentation(
        target: target, targets: [], position: 1_920 * second, paused: false, playing: playing,
        volume: nil, controls: [.playPause, .seek, .stop], step: 10, issue: nil)
}

@Suite struct NowPlayingTests {
    @Test func anEpisodeSeparatesTheShowTheNumbersAndTheEpisodeName() {
        let value = presentation(item: episode)
        #expect(value.title == "Severance")
        #expect(value.episodeNumber == "S4, E7")
        #expect(presentation(item: RemoteNowPlayingItem(id: "e", name: "Holiday", seriesName: "Severance", parentIndexNumber: 0, indexNumber: 1)).episodeNumber == "Special 1")
        #expect(value.episodeName == "Chikhai Bardo")
        #expect(value.duration == 3_200 * second)
        #expect(value.deviceName == "Living Room" && value.glyph == "appletv")
    }

    @Test func aFilmShowsItsTitleAlone() {
        let value = presentation(item: RemoteNowPlayingItem(id: "film", name: "Arrival"))
        #expect(value.title == "Arrival")
        #expect(value.episodeNumber == nil && value.episodeName == nil)
    }

    /// Its place starts over with every report, its file is a placeholder without streams, and nobody has watched it.
    @Test func aChannelHasNoTimesVersionOrWatchedMark() throws {
        let sessions = try JellyfinJSON.decoder.decode(
            [RemoteSessionInfo].self, from: Fixture.data("livetv-sessions-playing.json"))
        let session = TargetSession(serverID: "server", session: try #require(sessions.first))
        let target = RemoteTarget(name: "Den", deviceID: "mac", kind: .mac, sessions: [session])
        let value = NowPlayingPresentation(
            target: target, targets: [], position: 7 * second, paused: false, playing: true, volume: nil,
            controls: [.playPause, .stop, .displayContent, .audio, .subtitle], step: 10, issue: nil,
            version: CaptionFacts(["SD", "Open Films"]), menuHeader: "SD, Direct Play, Open Films")
        #expect(value.isLive && value.title == "Harbour News" && value.playing)
        #expect(value.position == nil && value.duration == nil)
        #expect(value.version == nil && value.menuHeader == nil && !value.allTracks.available)
        #expect(value.menu == [.showOn("Den"), .stop] && !value.watched)
        #expect(!presentation(item: episode).isLive && presentation(item: episode).menu.contains(.watched(false)))
    }

    @Test func missingEpisodeNumbersDoNotInventThem() {
        let value = presentation(item: RemoteNowPlayingItem(id: "episode", name: "Pilot", seriesName: "Severance"))
        #expect(value.title == "Severance" && value.episodeName == "Pilot")
        #expect(value.episodeNumber == nil)
    }

    @Test func anIdleTargetHasOnlyItsDeviceAndTheNothingPlayingLine() {
        let value = presentation(item: nil)
        #expect(value.deviceName == "Living Room" && value.glyph == "appletv")
        #expect(value.title == "Nothing Playing" && !value.playing)
        #expect(value.episodeNumber == nil && value.episodeName == nil && value.duration == nil)
        #expect(value.controls.isEmpty && value.menu.isEmpty)
    }

    @Test func anOptimisticStopHidesTheOldItemAndItsControls() {
        let value = presentation(item: episode, playing: false)
        #expect(!value.playing && value.title == "Nothing Playing")
        #expect(value.controls.isEmpty && value.menu.isEmpty)
    }

    @Test func eachIssueHasAQuietLine() {
        #expect(NowPlayingPresentation.issueLine(.reconnecting(serverID: "s", name: "Edinburgh")) == "Reconnecting to Edinburgh…")
        #expect(NowPlayingPresentation.issueLine(.noServerReachable) == "Can’t reach your servers")
        #expect(NowPlayingPresentation.issueLine(.targetDidNotRespond(deviceID: "tv", name: "Living Room")) == "Living Room didn’t respond")
        #expect(NowPlayingPresentation.issueLine(.queuedPlayExpired(deviceID: "tv", name: "Living Room")) == "Living Room didn’t open")
    }

    @Test func episodeMenuItemsRequireBothAShowAndTheCorrespondingControl() {
        #expect(NowPlayingPresentation.menuItems(item: episode, controls: [.previousTrack, .nextTrack, .stop]) == [.previousEpisode, .watched(false), .stop])
        #expect(NowPlayingPresentation.menuItems(item: episode, controls: [.nextTrack]) == [.watched(false)])
        #expect(NowPlayingPresentation.menuItems(item: episode, controls: []) == [.watched(false)])
        #expect(NowPlayingPresentation.menuItems(item: RemoteNowPlayingItem(id: "film", name: "Arrival"), controls: [.previousTrack, .nextTrack, .stop]) == [.watched(false), .stop])
        #expect(NowPlayingPresentation.menuItems(item: nil, controls: [.playPause, .seek, .stop]) == [.stop])
    }

    @Test func menuItemsCarryTheirCommandAndTheirLabel() {
        #expect(NowPlayingMenuItem.previousEpisode.command(itemID: "i") == .previousTrack)
        #expect(NowPlayingMenuItem.stop.command(itemID: "i") == .stop)
        #expect(NowPlayingMenuItem.previousEpisode.label == "Previous Episode")
        #expect(NowPlayingMenuItem.stop.label == "Stop")
    }

    @Test func stepLabelsAndSymbolsFollowTheSettingWithAnUnnumberedFallback() {
        #expect(NowPlayingPresentation.stepLabel(forward: false, seconds: 10) == "Back 10 seconds")
        #expect(NowPlayingPresentation.stepLabel(forward: true, seconds: 30) == "Forward 30 seconds")
        #expect(NowPlayingPresentation.stepSymbol(forward: false, seconds: 10) == "gobackward.10")
        #expect(NowPlayingPresentation.stepSymbol(forward: true, seconds: 30) == "goforward.30")
        #expect(NowPlayingPresentation.stepSymbol(forward: true, seconds: 12) == "goforward")
    }
}

@Suite struct PlaybackTimeTests {
    @Test func elapsedTimeUsesMinutesBelowAnHourAndHoursAboveIt() {
        #expect(PlaybackTime.elapsed(1_940 * second) == "32:20")
        #expect(PlaybackTime.elapsed(3_723 * second) == "1:02:03")
        #expect(PlaybackTime.elapsed(3_600 * second) == "1:00:00")
        #expect(PlaybackTime.elapsed(0) == "0:00")
        #expect(PlaybackTime.elapsed(-second) == "0:00")
        #expect(PlaybackTime.elapsed(second - 1) == "0:00")
    }

    @Test func remainingTimeUsesATrueMinusAndNeverGoesBelowZero() {
        #expect(PlaybackTime.remaining(position: 1_940 * second, duration: 3_180 * second) == "−20:40")
        #expect(PlaybackTime.remaining(position: 0, duration: 3_723 * second) == "−1:02:03")
        #expect(PlaybackTime.remaining(position: 4_000 * second, duration: 3_180 * second) == "−0:00")
        #expect(PlaybackTime.remaining(position: -second, duration: 60 * second) == "−1:00")
        #expect(PlaybackTime.remaining(position: 0, duration: 0) == "−0:00")
    }

    @Test func anUnknownPositionOrDurationUsesAnUnknownTime() {
        #expect(PlaybackTime.elapsed(nil) == "—:—")
        #expect(PlaybackTime.remaining(position: 0, duration: nil) == "—:—")
        #expect(PlaybackTime.remaining(position: nil, duration: 60 * second) == "—:—")
    }
}

@Suite struct ScrubTests {
    @Test func aDragConvertsToTicksAndBackWithoutChangingItsFraction() {
        let duration = 200 * second
        let ticks = ScrubPosition.ticks(x: 90, width: 300, duration: duration)
        #expect(ticks == 60 * second)
        #expect(ScrubPosition.x(ticks: ticks, duration: duration, width: 300) == 90)
        #expect(ScrubPosition.fraction(ticks: ticks, duration: duration) == 0.3)
    }

    @Test func positionsAndDragsClampAtBothEnds() {
        let duration = 200 * second
        #expect(ScrubPosition.ticks(x: -20, width: 300, duration: duration) == 0)
        #expect(ScrubPosition.ticks(x: 400, width: 300, duration: duration) == duration)
        #expect(ScrubPosition.x(ticks: -second, duration: duration, width: 300) == 0)
        #expect(ScrubPosition.x(ticks: 300 * second, duration: duration, width: 300) == 300)
        #expect(ScrubPosition.ticks(x: 300, width: 300, duration: .max) == .max)
    }

    @Test func anUnknownOrZeroDurationCannotBeScrubbed() {
        for duration in [nil, 0, -1] as [Int64?] {
            #expect(ScrubPosition.ticks(x: 50, width: 100, duration: duration) == nil)
            #expect(ScrubPosition.x(ticks: second, duration: duration, width: 100) == 0)
        }
        #expect(ScrubPosition.ticks(x: 50, width: 0, duration: second) == nil)
        #expect(ScrubPosition.ticks(x: .infinity, width: 100, duration: second) == nil)
    }

    @Test func relativeScrubbingMovesFromTheStartingPositionByTheFingersTravel() {
        let duration = 200 * second
        #expect(ScrubPosition.ticks(start: 80 * second, travel: 30, width: 300, duration: duration) == 100 * second)
        #expect(ScrubPosition.ticks(start: 80 * second, travel: -30, width: 300, duration: duration) == 60 * second)
        let ticks = ScrubPosition.ticks(start: 80 * second, travel: 30, width: 300, duration: duration)
        #expect(ScrubPosition.x(ticks: ticks, duration: duration, width: 300)
            - ScrubPosition.x(ticks: 80 * second, duration: duration, width: 300) == 30)
    }

    @Test func noHorizontalTravelKeepsTheExactStartingPosition() {
        #expect(ScrubPosition.ticks(start: 80 * second, travel: 0, width: 300, duration: 200 * second) == 80 * second)
        let start = Int64.max - 1
        #expect(ScrubPosition.ticks(start: start, travel: 0, width: 300, duration: Int64.max) == start)
    }

    @Test func relativeScrubbingClampsAtBothEnds() {
        #expect(ScrubPosition.ticks(start: 80 * second, travel: -400, width: 300, duration: 200 * second) == 0)
        #expect(ScrubPosition.ticks(start: 80 * second, travel: 400, width: 300, duration: 200 * second) == 200 * second)
        #expect(ScrubPosition.ticks(start: 0, travel: 300, width: 300, duration: .max) == .max)
    }

    @Test func relativeScrubbingNeedsAKnownPositionAPositiveDurationAndAFiniteTrack() {
        for duration in [nil, 0, -1] as [Int64?] {
            #expect(ScrubPosition.ticks(start: second, travel: 30, width: 300, duration: duration) == nil)
        }
        #expect(ScrubPosition.ticks(start: nil, travel: 30, width: 300, duration: second) == nil)
        #expect(ScrubPosition.ticks(start: 0, travel: 30, width: 0, duration: second) == nil)
        #expect(ScrubPosition.ticks(start: 0, travel: .infinity, width: 300, duration: second) == nil)
        #expect(ScrubPosition.ticks(start: 0, travel: 30, width: .infinity, duration: second) == nil)
    }

    @Test func accessibilityStepsUseTheSettingAndClampToTheDuration() {
        #expect(ScrubPosition.step(from: 30 * second, seconds: 10, forward: false, duration: 60 * second) == 20 * second)
        #expect(ScrubPosition.step(from: 5 * second, seconds: 10, forward: false, duration: 60 * second) == 0)
        #expect(ScrubPosition.step(from: 55 * second, seconds: 10, forward: true, duration: 60 * second) == 60 * second)
        #expect(ScrubPosition.step(from: 0, seconds: 10, forward: true, duration: nil) == nil)
    }
}
