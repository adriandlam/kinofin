import AVFoundation
import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

@testable import KinofinUI

/// A film called "hev1" (`RenamedFilm`), which the Mac had its server repackage. Over real connections.
@MainActor @Suite(.serialized) struct RenamedFilmMacTests {
    private func player(
        _ server: SecureStubServer, _ source: String, transport: any HTTPTransport = URLSessionTransport(timeout: 5),
        mpv: (@MainActor (MPVMedia) -> any PlaybackEngine)? = nil
    ) throws -> PlayerModel {
        PlayerModel(
            copy: PlayableCopy(
                serverID: "s", serverName: "Bristol", itemID: "movie",
                source: try JSONDecoder().decode(MediaSource.self, from: Data(source.utf8))),
            client: JellyfinClient(
                baseURL: server.url, identity: ClientIdentity(deviceID: "D", deviceName: "Mac"), token: "T1",
                userID: "u",
                transport: transport),
            start: .resume(nil),
            prefs: Preferences(defaults: try #require(testDefaults(suiteName: "renamed-mac-\(UUID())"))),
            makePlayer: {
                let player = AVPlayer.opening($0)
                player.isMuted = true
                return player
            }, mpv: mpv)
    }

    private func address(_ model: PlayerModel) -> URL? { (model.player?.currentItem?.asset as? AVURLAsset)?.url }

    @Test(.timeLimit(.minutes(3))) func itPlaysAsTheFileItIs() async throws {
        let source = Hev1Film.source(Hev1Film.streams())
        let server = try await Hev1Film().server(source)
        let model = try player(server, source)
        await model.start()
        await waitUntil { model.player?.currentItem?.presentationSize == CGSize(width: 128, height: 72) }
        let url = try #require(address(model))
        #expect(url.host() == "127.0.0.1" && url.port != server.url.port && url.lastPathComponent == "stream")
        #expect(model.method == .directPlay && model.engineKind == .avPlayer && model.error == nil)
        #expect(!server.requests.contains { $0.path.contains("m3u8") })
        // The place for AirPlay is where it was.
        #expect(model.airPlaysVideo && model.player?.allowsExternalPlayback == false)
        await model.stop()
    }

    /// AirPlay's list opens, and a TV that is picked there finds the film where it can come to: at its server, which
    /// repackages it. In the player the list is for.
    @Test(.timeLimit(.minutes(3))) func aTVGetsTheServersOwnAddress() async throws {
        let source = Hev1Film.source(Hev1Film.streams())
        let server = try await Hev1Film().server(source)
        let model = try player(server, source)
        await model.start()
        await waitUntil { model.player?.currentItem?.status == .readyToPlay }
        let here = try #require(model.player)
        model.airPlayOpens()
        await waitUntil { address(model)?.lastPathComponent == "master.m3u8" }
        #expect(address(model)?.port == server.url.port && model.player === here && here.allowsExternalPlayback)
        // Opened again, there is nothing to change.
        let asked = server.requests.count { $0.path.contains("/PlaybackInfo") }
        model.airPlayOpens()
        await Task.yield()
        #expect(server.requests.count { $0.path.contains("/PlaybackInfo") } == asked)
        await model.stop()
    }

    /// Its server had no answer as the list opened: the film plays on, and the list opened again asks again.
    @Test(.timeLimit(.minutes(3))) func aTVGetsItAtTheNextTry() async throws {
        struct Away: HTTPTransport {
            let refused = Locked<Int?>(nil), server = URLSessionTransport(timeout: 5)
            func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
                if let before = refused.value, request.url?.lastPathComponent == "PlaybackInfo" {
                    refused.value = before + 1
                    throw JellyfinError.server(status: 503)
                }
                return try await server.send(request)
            }
        }
        let source = Hev1Film.source(Hev1Film.streams())
        let server = try await Hev1Film().server(source)
        let away = Away()
        let model = try player(server, source, transport: away)
        await model.start()
        await waitUntil { model.player?.currentItem?.status == .readyToPlay }
        let film = address(model)
        away.refused.value = 0
        model.airPlayOpens()
        await waitUntil { away.refused.value == 1 }
        #expect(address(model) == film && model.error == nil)
        away.refused.value = nil
        await waitUntil {
            model.airPlayOpens()
            return address(model)?.lastPathComponent == "master.m3u8"
        }
        #expect(server.requests.count { $0.path.contains("/PlaybackInfo") } == 2, "once while it is on its way")
        await model.stop()
    }

    /// What looked right and doesn't open comes repackaged after all, before mpv gets its turn.
    @Test(.timeLimit(.minutes(3))) func oneThatFailsIsRepackaged() async throws {
        let film = try Hev1Film()
        let source = Hev1Film.source(Hev1Film.streams())
        let server = try await film.server(source, toPlayers: film.with(Array("avc1".utf8), at: film.tag))
        let model = try player(
            server, source,
            mpv: { _ in
                Issue.record("mpv plays it")
                return FakeEngine(answers: true)
            })
        await model.start()
        await waitUntil { address(model)?.lastPathComponent == "master.m3u8" }
        #expect(address(model)?.port == server.url.port && !model.session.renames && model.error == nil)
        await model.stop()
    }
}
