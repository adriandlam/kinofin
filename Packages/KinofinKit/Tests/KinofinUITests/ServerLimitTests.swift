import AVFoundation
import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

@testable import KinofinUI

/// A server that limits internet speed and counts this Mac as outside, and a 30 Mbps HDR film.
@MainActor @Suite struct ServerLimitTests {
    private let copy: PlayableCopy = {
        let video = MediaStream(
            type: "Video", index: 0, codec: "hevc", videoRange: "HDR", videoRangeType: "HDR10", width: 3840,
            height: 2160)
        return PlayableCopy(
            serverID: "s1", serverName: "Bristol", itemID: "i1",
            source: MediaSource(id: "m1", container: "mkv", mediaStreams: [video], bitrate: 30_000_000))
    }()

    private func client() -> JellyfinClient {
        let transport = FakeTransport { request in
            guard Fixture.isPlaybackInfo(request) else { return (204, Data()) }
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any]
            let opens = (body?["DeviceProfile"] as? [String: Any])?["DirectPlayProfiles"] as? [[String: Any]]
            // mpv's profile names no container.
            let why = opens?.first?["Container"] == nil ? "" : "ContainerNotSupported,"
            let stream =
                "/videos/i1/master.m3u8?VideoCodec=hevc,h264&VideoBitrate=7360000"
                + "&TranscodeReasons=\(why)ContainerBitrateExceedsLimit"
            let source =
                #"{"Id":"m1","Container":"mkv","Bitrate":30000000,"SupportsDirectPlay":false,"TranscodingUrl":"\#(stream)"}"#
            return (200, Data(#"{"MediaSources":[\#(source)],"PlaySessionId":"ps1"}"#.utf8))
        }
        return JellyfinClient(
            baseURL: URL(string: "https://jellyfin.example.com")!,
            identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T", userID: "u1",
            transport: transport)
    }

    /// Original is the picture as it is: the server converted it, the menu said Original all the same, and the player asked
    /// to play it in SDR. In mpv, that of the file itself. A limit picked here is the choice of a conversion.
    @Test(arguments: [Engine.avPlayer, .mpv]) func originalIsNotConverted(engine: Engine) async throws {
        let prefs = Preferences(defaults: try #require(testDefaults(suiteName: "server-limit-\(UUID().uuidString)")))
        if engine == .mpv { prefs.engineSetting = .mpv }
        var opened: [URL] = []
        let model = PlayerModel(
            copy: copy, client: client(), start: .resume(nil), prefs: prefs,
            sleep: { _ in try await Task.sleep(for: .seconds(3_600)) },
            makePlayer: {
                opened.append($0)
                return AVPlayer()
            },
            mpv: {
                opened.append($0.url)
                return FakeEngine()
            })
        await model.start()
        #expect(model.engineKind == engine && model.question == nil && model.checkedQuality == .original)
        #expect(model.method == (engine == .mpv ? .directPlay : .directStream))
        #expect(opened.last?.query()?.contains("VideoBitrate") == false)
        await model.choose(.limit(4_000_000))
        #expect(model.method == .transcode)
        await model.stop()
    }
}
