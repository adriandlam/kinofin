import AVFoundation
import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// The crash report is assembled on the launch after a crash: what was playing has to outlive the process.
@Suite struct LastPlaybackTests {
    private func defaults() -> UserDefaults {
        let name = "kinofin-tests-lastplay-\(UUID().uuidString)"
        let defaults = testDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func theReportShowsTheLastPlaybackAfterARelaunch() {
        let defaults = defaults()
        let streams = [
            MediaStream(type: "Video", index: 0, codec: "hevc"), MediaStream(type: "Audio", index: 1, codec: "eac3"),
            MediaStream(type: "Subtitle", index: 2, codec: "subrip"),
            MediaStream(type: "Subtitle", index: 3, codec: "pgssub"),
        ]
        DiagnosticsReport.note(
            LastPlayback(
                engine: .mpv, method: .transcode, reasons: ["VideoCodecNotSupported"], streams: streams,
                audio: 1, subtitle: 3, ticks: 62 * 60 * PlaybackClock.tick + 20 * PlaybackClock.tick), in: defaults)

        // The next launch reads the same defaults, nothing else.
        let relaunched = DiagnosticsReport.lastPlay(in: defaults)
        #expect(
            relaunched
                == LastPlayback(
                    engine: .mpv, method: .transcode, reasons: ["VideoCodecNotSupported"], video: "hevc",
                    audio: "eac3", subtitle: "pgssub", minute: 62))
        let text = DiagnosticsReport.text(
            app: "Kinofin 1.0 (9)", system: "iOS 26.2", servers: [], play: relaunched, errors: [])
        #expect(
            text.contains(
                "Playback: Transcoding, mpv, hevc, eac3, subtitles pgssub, from minute 62\nWhy: The video format\n"))
    }

    /// What "it stutters" and "it's too dark" need: the picture, the bit rate, the limit and why this player.
    @Test func theReportHasThePictureAndWhyThisPlayer() {
        var video = MediaStream(
            type: "Video", index: 0, codec: "hevc", videoRangeType: "DOVIWithHDR10", width: 3840, height: 1608)
        video.bitDepth = 10
        func lines(_ play: LastPlayback) -> [Substring] {
            DiagnosticsReport.text(app: "Kinofin", system: "iOS", servers: [], play: play, errors: [])
                .split(separator: "\n", omittingEmptySubsequences: false)
        }
        let play = LastPlayback(
            engine: .mpv, method: .transcode, streams: [video], audio: nil, subtitle: nil, ticks: 0, bitrate: 62_400_000,
            limit: 8_000_000, choice: "Using the playback quality limit.")
        #expect(
            lines(play)[3...5] == [
                "Playback: Transcoding, mpv, hevc, from minute 0",
                "Picture: 3840x1608, Dolby Vision, HDR10, 10-bit, 62 Mbps, limited to 8.0 Mbps",
                "Player: Using the playback quality limit.",
            ])
        // Nothing known, nothing said, and nothing a server makes up.
        let bare = LastPlayback(engine: .mpv, streams: [], audio: nil, subtitle: nil, ticks: 0)
        #expect(bare.picture == nil && lines(bare)[4] == "")
        (video.videoRangeType, video.videoRange) = ("Unknown", "The Long Voyage")
        let strange = LastPlayback(engine: .mpv, streams: [video], audio: nil, subtitle: nil, ticks: 0)
        #expect(strange.picture == "3840x1608, 10-bit")
    }

    /// A Smaller download has its own picture and sound, and the server's numbers belong to the original: one that names
    /// a subtitle there is not the audio.
    @Test func aSubtitlesNumberIsNeverReportedAsTheAudio() {
        let streams = [
            MediaStream(type: "Video", index: 0, codec: "h264"), MediaStream(type: "Subtitle", index: 1, codec: "subrip"),
            MediaStream(type: "Audio", index: 2, codec: "aac"),
        ]
        let play = LastPlayback(
            engine: .avPlayer, method: .directPlay, reasons: [], streams: streams, audio: 1, subtitle: nil, ticks: 0)
        #expect(play.audio == "aac")
    }

    /// Settings can't be reached under the player, so most reports are sent after it closed.
    @Test func aClosedTitleStaysInTheReportMarkedClosed() {
        let defaults = defaults()
        let player = UUID()
        let streams = [
            MediaStream(type: "Video", index: 0, codec: "h264"), MediaStream(type: "Audio", index: 1, codec: "aac"),
        ]
        DiagnosticsReport.note(
            LastPlayback(
                engine: .avPlayer, method: .directPlay, reasons: [], streams: streams, audio: nil, subtitle: nil,
                ticks: 0, player: player), in: defaults)
        func report() -> String {
            DiagnosticsReport.text(
                app: "Kinofin", system: "iOS", servers: [], play: DiagnosticsReport.lastPlay(in: defaults), errors: [])
        }
        DiagnosticsReport.noteClosed(by: UUID(), in: defaults)
        #expect(report().contains("Playback: Direct Play, AVPlayer, h264, aac, from minute 0\n"), "another player's")
        DiagnosticsReport.noteClosed(by: player, in: defaults)
        #expect(report().contains("Playback (closed): Direct Play, AVPlayer, h264, aac, from minute 0\n"))
        #expect(!report().contains(player.uuidString))
    }

    @Test func aNoteSavedBeforeClosedWasKeptStillDecodes() throws {
        let defaults = defaults()
        defaults.set(
            Data(#"{"engine":"mpv","method":"DirectPlay","reasons":[],"video":"hevc","minute":3}"#.utf8),
            forKey: Preferences.Key.lastPlayback.rawValue)
        let play = try #require(DiagnosticsReport.lastPlay(in: defaults))
        #expect(play.summary == "Direct Play, mpv, hevc, from minute 3" && play.closed == nil)
    }

    @MainActor @Test func thePhonesPlayerMarksItsNoteClosed() async {
        let defaults = defaults()
        let transport = FakeTransport { request in
            guard request.url?.path.hasSuffix("PlaybackInfo") == true else { return (204, Data()) }
            let source = #"{"Id":"src","Container":"mp4","SupportsDirectPlay":true}"#
            return (200, Data(#"{"MediaSources":[\#(source)],"PlaySessionId":"ps"}"#.utf8))
        }
        let client = JellyfinClient(
            baseURL: URL(string: "https://server.invalid")!,
            identity: ClientIdentity(deviceID: "p", deviceName: "Phone"),
            token: "t", userID: "u", transport: transport)
        let source = MediaSource(id: "src", container: "mp4", supportsDirectPlay: true)
        let model = TouchPlayerModel(
            copy: PlayableCopy(serverID: "s", serverName: "Server", itemID: "movie", source: source),
            item: BaseItem(id: "movie", name: "Film", serverID: "s", type: "Movie"), client: client, start: .resume(nil),
            prefs: Preferences(defaults: defaults), sleep: { _ in try await Task.sleep(for: .seconds(3_600)) },
            makePlayer: { _ in AVPlayer() })
        await model.start()
        #expect(DiagnosticsReport.lastPlay(in: defaults) != nil)
        #expect(DiagnosticsReport.lastPlay(in: defaults)?.closed == nil)
        await model.stop()
        #expect(DiagnosticsReport.lastPlay(in: defaults)?.closed == true)
    }
}
