import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit

/// The delay moves 100 ms a step on its grid, stops a minute either way, and reads as a time later or earlier.
@Test func theSubtitleDelayMovesInSteps() {
    #expect(SubtitleSync.stepped(0, by: 1) == 0.1)
    #expect(SubtitleSync.stepped(0.1, by: -1) == 0)
    // Three steps of 0.1 aren't 0.3 in binary: the grid is counted in steps, so back again is exactly on time.
    #expect(SubtitleSync.stepped(SubtitleSync.stepped(0, by: 3), by: -3) == 0)
    #expect(SubtitleSync.stepped(0, by: 3) == 0.3)
    #expect(SubtitleSync.stepped(59.98, by: 5) == 60 && SubtitleSync.stepped(-60, by: -1) == -60)
}

/// Lips are off by less than a tenth of a second, so the audio moves in 50 ms steps, on a grid of its own.
@Test func theAudioDelayMovesInHalfTheSteps() {
    func audio(_ offset: Double, by steps: Int) -> Double {
        SubtitleSync.stepped(offset, by: steps, step: SubtitleSync.audioStep)
    }
    #expect(audio(0, by: 1) == 0.05 && audio(0.05, by: 1) == 0.1 && audio(0, by: 3) == 0.15)
    #expect(audio(audio(0, by: 3), by: -3) == 0)
    // Where the slider is let go.
    #expect(audio(0.13, by: 0) == 0.15 && audio(-0.06, by: 0) == -0.05)
    #expect(audio(59.98, by: 5) == 60)
}

/// A delay saved when a step was 50 ms can sit between two of today's: a press goes to the next one, not 150 ms on.
@Test func anOldDelayStepsToTheNextTenth() {
    #expect(SubtitleSync.stepped(0.25, by: 1) == 0.3 && SubtitleSync.stepped(0.25, by: -1) == 0.2)
    #expect(SubtitleSync.stepped(-0.25, by: 1) == -0.2 && SubtitleSync.stepped(-0.25, by: -1) == -0.3)
    #expect(SubtitleSync.stepped(0.05, by: -1) == 0 && SubtitleSync.stepped(0.05, by: 1) == 0.1)
}

/// A show's delay is its own on each server, and a film's its own; on time takes no room in the defaults.
@Test func theSubtitleDelayIsRememberedPerShow() throws {
    let name = "kinofin-tests-\(UUID().uuidString)"
    let defaults = try #require(testDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let prefs = Preferences(defaults: defaults)
    let show = SubtitleSync.key(serverID: "s1", seriesID: "t1", itemID: "e7")
    #expect(show == SubtitleSync.key(serverID: "s1", seriesID: "t1", itemID: "e8"))
    #expect(show != SubtitleSync.key(serverID: "s2", seriesID: "t1", itemID: "e7"))
    #expect(SubtitleSync.key(serverID: "s1", seriesID: nil, itemID: "m1") == "s1/m1")
    #expect(prefs.subtitleOffset(for: show) == 0)
    prefs.setSubtitleOffset(-0.3, for: show)
    #expect(prefs.subtitleOffset(for: show) == -0.3 && prefs.subtitleOffset(for: "s1/m1") == 0)
    prefs.setSubtitleOffset(0, for: show)
    #expect(defaults.dictionary(forKey: Preferences.Key.subtitleOffsets.rawValue)?.isEmpty == true)
}

/// A delay saved before the server's 10 s lag was corrected made up for that lag, and stacked on the correction
/// (owner, 2026-12-06: still out of sync): it is not read.
@Test func aDelaySavedBeforeTheServerShiftIsIgnored() throws {
    let name = "kinofin-tests-\(UUID().uuidString)"
    let defaults = try #require(testDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    defaults.set(["s1/show": -9.0], forKey: "subtitleOffsets")
    #expect(Preferences(defaults: defaults).subtitleOffset(for: "s1/show") == 0)
}

/// What is on screen when: each cue is due at its own time plus the delay, a negative one before its time.
@Test func cuesAreShownLateOrEarly() {
    var timeline = CueTimeline<String>()
    timeline.add(at: 2, ["one"])
    timeline.add(at: 4, [])
    timeline.add(at: 6, ["two"])
    // On time.
    #expect(timeline.shown(at: 1.9, offset: 0) == [] && timeline.shown(at: 2, offset: 0) == ["one"])
    #expect(timeline.shown(at: 4, offset: 0) == [] && timeline.shown(at: 6.5, offset: 0) == ["two"])
    // Half a second late.
    #expect(timeline.shown(at: 2.4, offset: 0.5) == [] && timeline.shown(at: 2.5, offset: 0.5) == ["one"])
    #expect(timeline.shown(at: 4.4, offset: 0.5) == ["one"] && timeline.shown(at: 4.5, offset: 0.5) == [])
    // Half a second early: AVPlayer hands a cue over ahead of its time, so it is known by then.
    #expect(timeline.shown(at: 1.5, offset: -0.5) == ["one"] && timeline.shown(at: 3.5, offset: -0.5) == [])
    // When what is shown next changes.
    #expect(timeline.changes(after: 2.2, offset: 0.5) == [2.5, 4.5, 6.5])
    #expect(timeline.changes(after: 5, offset: -0.5) == [5.5])
}

/// A skip back hands over cues from before the ones held: those ahead of it are no longer coming, as far as it knows.
/// A seek empties it, so nothing from before the seek shows after it.
@Test func aSeekForgetsTheCuesHeld() {
    var timeline = CueTimeline<String>()
    timeline.add(at: 10, ["late"])
    timeline.add(at: 12, [])
    timeline.add(at: 3, ["early"])
    #expect(timeline.shown(at: 11, offset: 0) == ["early"])
    #expect(timeline.changes(after: 0, offset: 0) == [3])
    timeline.flush()
    #expect(timeline.shown(at: 11, offset: 0) == [] && timeline.changes(after: 0, offset: 0) == [])
    // And it doesn't grow with the film: cues long past are let go.
    for second in 0..<2000 { timeline.add(at: Double(second), ["\(second)"]) }
    #expect(timeline.count < 400)
    #expect(timeline.shown(at: 1999 + 60, offset: 60) == ["1999"] && timeline.shown(at: 1999, offset: 60) == ["1939"])
}

/// Jellyfin 12.4 stamps every HLS subtitle segment 10 s on (`X-TIMESTAMP-MAP=MPEGTS:900000`), right for MPEG-TS
/// segments but not the fMP4 ones Kinofin asks for, so AVPlayer showed each line 10 s late (jellyfin#16647). A server
/// with the fix (jellyfin#17299) names the stamp in the master playlist's subtitle URI; one without stamps 900000.
@Test func theServedSubtitlesLagIsReadFromTheMasterPlaylist() {
    func master(_ query: String) -> String {
        """
        #EXTM3U
        #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="English - SUBRIP",DEFAULT=YES,FORCED=NO,AUTOSELECT=YES,URI="m1/Subtitles/2/subtitles.m3u8?SegmentLength=30&ApiKey=T\(query)",LANGUAGE="eng"
        #EXT-X-STREAM-INF:BANDWIDTH=3593000,AVERAGE-BANDWIDTH=3593000,VIDEO-RANGE=SDR,CODECS="avc1.640028,mp4a.40.2",RESOLUTION=1918x802,FRAME-RATE=23.976,SUBTITLES="subs"
        main.m3u8?DeviceId=D&MediaSourceId=m1&SegmentContainer=mp4
        """
    }
    #expect(SubtitleSync.servedShift(masterPlaylist: master("")) == -10)
    #expect(SubtitleSync.servedShift(masterPlaylist: master("&VttTimestampMapMpegts=0")) == 0)
    #expect(SubtitleSync.servedShift(masterPlaylist: master("&vtttimestampmapmpegts=450000")) == -5)
    // No subtitles in the stream (Off, or PGS drawn here): nothing to move.
    #expect(SubtitleSync.servedShift(masterPlaylist: "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nmain.m3u8") == 0)
}

/// Moved back by the server's lag, a line handed over at item time 12 is due at 2.
@Test func aServerLagMovesTheCuesBack() {
    var timeline = CueTimeline<String>()
    timeline.add(at: 12, ["line"])
    timeline.add(at: 14, [])
    #expect(timeline.shown(at: 1.9, offset: -10) == [] && timeline.shown(at: 2, offset: -10) == ["line"])
    #expect(timeline.shown(at: 4, offset: -10) == [])
}
