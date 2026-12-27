import Foundation
import KinofinKit
import KinofinModels
import Testing

/// The sentences for KinofinKit's errors and values live in KinofinModels; these assertions came with them from the
/// KinofinKit tests that throw the errors (ServerAddressTests, SeerrClientTests, SubtitleSyncTests,
/// PlaybackDecisionTests).
@Suite struct KitWordsTests {
    @Test func unsupportedMessage() {
        #expect(
            JellyfinError.unsupportedVersion(ServerVersion(10, 9, 11)).message
                == "Kinofin needs Jellyfin 10.10 or later. This server runs 10.9.11.")
    }

    @Test func untrustedCertificate() {
        #expect(JellyfinError.untrustedCertificate.message == "This server’s certificate isn’t trusted.")
        // Kinofin asks about a Jellyfin server's certificate only, so Seerr's says what else to do.
        #expect(
            SeerrError.untrustedCertificate.message
                == "Seerr’s certificate isn’t trusted. Use its http:// address at home, or give it a trusted certificate.")
    }

    @Test func seerrFailures() {
        #expect(SeerrError.signInRefused.message == "Seerr didn’t accept that username and password. Check them and try again.")
        #expect(SeerrError.sessionRejected.message.contains("Sign in again in Settings › Integrations."))
        #expect(SeerrError.permissionDenied.message.contains("Ask your Seerr admin for access."))
        #expect(SeerrError.unreachable.message == "Seerr isn’t reachable. Check its address in Settings › Integrations.")
        #expect(SeerrError.server(status: 200).message.contains("couldn’t read Seerr’s response"))
        #expect(SeerrError.server(status: 503).message.contains("Try again in a moment."))
    }

    @Test func theSubtitleDelayReadsAsATime() {
        #expect(SubtitleSync.label(0) == "On time")
        #expect(SubtitleSync.label(SubtitleSync.stepped(0, by: 3)) == "300 ms later")
        #expect(SubtitleSync.label(SubtitleSync.stepped(0, by: -15)) == "1,500 ms earlier")
        #expect(SubtitleSync.label(-60) == "60,000 ms earlier")
        // The audio's step is half as long, and is never rounded to a tenth or to none.
        #expect(SubtitleSync.label(SubtitleSync.stepped(0, by: 1, step: SubtitleSync.audioStep)) == "50 ms later")
        #expect(SubtitleSync.label(SubtitleSync.stepped(0, by: -3, step: SubtitleSync.audioStep)) == "150 ms earlier")
    }

    /// A text subtitle sent beside the video as WebVTT (SubtitleMethod=Hls) is no conversion, so the panel never says
    /// the subtitles are burned in (the decision itself: PlaybackDecisionTests.subtitlesBesideTheVideoAreNoConversion).
    @Test func subtitlesBesideTheVideoAreNotCalledBurnedIn() throws {
        var source = MediaSource(id: "m1", container: "mkv", supportsTranscoding: true)
        source.transcodingURL = "/videos/i1/master.m3u8?VideoCodec=hevc&SubtitleMethod=Hls&TranscodeReasons=ContainerNotSupported,SubtitleCodecNotSupported"
        let base = try #require(URL(string: "https://jellyfin.example.com"))
        let decision = try #require(PlaybackDecision.decide(source, itemID: "i1", baseURL: base, token: "T"))
        #expect(!PlaybackDecision.reasonText(decision.reasons).contains("Subtitles burned in"))
    }
}
