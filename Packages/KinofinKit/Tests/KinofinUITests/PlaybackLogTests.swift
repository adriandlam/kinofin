import Foundation
import KinofinKit
import Testing

@testable import KinofinUI

/// The playback log line says how a title plays and what the stream is limited to, and never carries the token.
@Test func playbackSummaryNamesTheLimitsNotTheToken() throws {
    var source = MediaSource(id: "m1", container: "mkv")
    source.transcodingURL = "/videos/i1/master.m3u8?VideoCodec=h264&VideoBitrate=4000000&AudioBitrate=640000&MaxHeight=720&api_key=SECRET&TranscodeReasons=VideoCodecNotSupported"
    let decision = try #require(
        PlaybackDecision.decide(source, itemID: "i1", baseURL: URL(string: "https://jellyfin.example.com")!, token: "SECRET"))
    let line = PlayerModel.summary(decision, source: source, server: "s1")
    #expect(line.contains("transcode") && line.contains("VideoBitrate=4000000") && line.contains("MaxHeight=720") && line.contains("AudioBitrate=640000"))
    #expect(!line.contains("SECRET"))
}
