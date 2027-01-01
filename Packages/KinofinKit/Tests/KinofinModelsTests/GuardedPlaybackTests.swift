import AVFoundation
import Foundation
import KinofinTestSupport
import Testing

@testable import KinofinKit
@testable import KinofinModels

private let header = ServerHeader(name: "CF-Access-Client-Id", value: "9f2c-a-long-secret")

/// A film as the iPhone plays it, over real connections, from a server that wants a header and shows a certificate of its
/// own. AVPlayer can be given neither: it asks the relay.
@MainActor @Suite struct GuardedPlaybackTests {
    private let item = BaseItem(id: "movie", name: "The Long Voyage", serverID: "s", type: "Movie")
    private func copy(_ source: MediaSource) -> PlayableCopy {
        PlayableCopy(serverID: "s", serverName: "Bristol", itemID: item.id, source: source)
    }
    private func client(_ url: URL, _ transport: any HTTPTransport = URLSessionTransport(timeout: 5)) -> JellyfinClient
    {
        JellyfinClient(
            baseURL: url, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "T1", userID: "u",
            transport: transport)
    }
    private func prefs() throws -> Preferences {
        Preferences(defaults: try #require(testDefaults(suiteName: "guarded-playback-\(UUID())")))
    }

    /// A Jellyfin whose one title is at `path`, and the player on it. `refusal`: what its login proxy says to everything,
    /// once it no longer takes the header.
    private func title(
        _ source: String, files: [String: SecureStubServer.File], under path: String,
        refusal: Locked<String?> = Locked(nil)
    ) async throws -> (SecureStubServer, TouchPlayerModel) {
        let info = #"{"MediaSources":[{"Id":"src","Container":"mp4",\#(source)}],"PlaySessionId":"ps"}"#
        let server = try await SecureStubServer.guarded(needs: header) { request in
            if let refusal = refusal.value { return .status(refusal) }
            let asked = request.path.split(separator: "?").first.map(String.init) ?? ""
            if asked.hasSuffix("/PlaybackInfo") {
                return .status("200 OK", headers: ["Content-Type": "application/json"], body: info)
            }
            guard asked.hasPrefix(path), let file = files[String(asked.dropFirst(path.count))] else {
                return .status("404 Not Found")
            }
            return .file(file)
        }
        let model = TouchPlayerModel(
            copy: copy(MediaSource(id: "src", container: "mp4")), item: item, client: client(server.url),
            start: .resume(nil), prefs: try prefs(),
            makePlayer: {
                let player = AVPlayer(url: $0)
                player.isMuted = true
                return player
            }, makeMPV: nil)
        return (server, model)
    }
    /// Two hours, as they are.
    private func film(refusal: Locked<String?> = Locked(nil)) async throws -> (SecureStubServer, TouchPlayerModel) {
        try await title(
            #""SupportsDirectPlay":true"#, files: ["stream": .init(silence: 7_200)], under: "/Videos/movie/",
            refusal: refusal)
    }
    private func address(_ model: TouchPlayerModel) throws -> URL {
        try #require((model.avPlayer?.currentItem?.asset as? AVURLAsset)?.url)
    }
    private func opened(_ server: SecureStubServer) -> Int {
        server.requests.count { $0.path.contains("/PlaybackInfo") }
    }
    private func reads(_ server: SecureStubServer) -> [SecureStubServer.Request] {
        server.requests.filter { $0.path.contains("/stream?") }
    }

    @Test(.timeLimit(.minutes(5))) func aFilePlaysAndSeeksAndLeavesNothingBehind() async throws {
        let (server, model) = try await film()
        await model.start()
        await waitUntil { model.time > 0.2 }
        let url = try address(model)
        #expect(url.host() == "127.0.0.1" && url.port != server.url.port && ServerRelay.made(url))
        let before = reads(server)
        model.seek(to: 6_000)
        await waitUntil { model.time > 6_000.2 }
        // It reads the parts it needs, as it does from the server itself, and not all that lies before the place.
        #expect(reads(server).count > before.count && reads(server).allSatisfy { $0.value("Range") != nil })
        #expect(server.sent < 6_000 * 192_000)
        #expect(server.requests.allSatisfy { $0.value(header.name) == header.value })
        // The proxy's cookie is as good as the header, and AVPlayer keeps those it gets in a file.
        #expect(HTTPCookieStorage.shared.cookies?.contains { $0.name == SecureStubServer.cookie } != true)
        // A TV would ask for the picture itself, at an address only this phone has.
        #expect(!model.airPlaysVideo && model.avPlayer?.allowsExternalPlayback == false)
        let relay = try #require(model.session.relays[server.url])
        await model.stop()
        #expect(model.session.relays.isEmpty)
        while !Task.isCancelled, await relay.listener != nil { await Task.yield() }
        await #expect(throws: URLError.self) { try await URLSession(configuration: .ephemeral).data(from: url) }
    }

    /// The playlists name their parts by relative address: those come through the relay too.
    @Test func aConvertedStreamPlaysAndSeeks() async throws {
        let files = try await ConvertedStream.files()
        let (server, model) = try await title(
            #""SupportsDirectPlay":false,"TranscodingUrl":"/videos/movie/master.m3u8?VideoCodec=h264""#, files: files,
            under: "/videos/movie/")
        await model.start()
        await waitUntil { model.time > 0.2 }
        #expect(try address(model).lastPathComponent == "master.m3u8" && ServerRelay.made(address(model)))
        model.seek(to: 9)
        await waitUntil { model.time > 9.2 }
        let parts = server.requests.filter { $0.path.contains("/hls1/main/") }
        #expect(parts.count > 2 && server.requests.allSatisfy { $0.value(header.name) == header.value })
        await model.stop()
    }

    /// Paused with the phone locked, iOS takes the relay's socket. Back in the app, or played from the lock screen, it
    /// listens again where it was, and the title plays on. With its connections broken as well AVPlayer sometimes gives up,
    /// as it does on a server's own, and the title is opened again at its place.
    @Test(.timeLimit(.minutes(5)), arguments: [false, true]) func afterALockedPhoneItPlaysOn(inFront: Bool) async throws
    {
        let (server, model) = try await film()
        await model.start()
        await waitUntil { model.time > 0.2 }
        model.togglePlayback()
        await waitUntil { !model.isPlaying && model.avPlayer?.rate == 0 }
        let relay = try #require(model.session.relays[server.url])
        let url = try address(model)
        let gone = await relay.listener
        gone?.cancel()
        // It lets go a moment later. Until then it still hears the relay's knock, and nothing would listen again.
        while let gone, gone.state != .cancelled { await Task.yield() }
        server.stop()
        try await server.start()
        if inFront { model.cameBack() } else { model.togglePlayback() }
        while !Task.isCancelled, await relay.listener === gone { await Task.yield() }
        // Somewhere it hasn't read yet.
        model.seek(to: 6_000)
        if inFront { model.togglePlayback() }
        await waitUntil { model.time > 6_000.2 }
        #expect(try address(model) == url && model.error == nil)
        await model.stop()
    }

    /// The proxy no longer takes the header, in whatever words: the film doesn't start, and the player says where that is
    /// put right, as Play does. It isn't a sign-in that ended.
    @Test(arguments: ["302 Found", "401 Unauthorized", "403 Forbidden"])
    func aRefusedHeaderSaysWhereItIsPutRight(refusal: String) async throws {
        let (server, model) = try await film(refusal: Locked(refusal))
        await model.start()
        #expect(model.error == "Can’t reach Bristol. See Settings › Servers.")
        #expect(opened(server) == 1)
        await model.stop()
    }

    /// It happens in the middle of a film. Asked again for a minute, as a server that is away is, some proxies lock the
    /// person out of all that is behind them.
    @Test func aRefusalUnderWayIsAskedOnce() async throws {
        let refusal = Locked<String?>(nil)
        let (server, model) = try await film(refusal: refusal)
        await model.start()
        await waitUntil { model.time > 0.2 }
        refusal.value = "302 Found"
        // Somewhere its player never gets. One that plays on before a busy Mac has asked is rightly kept, and asks nobody.
        model.freeze(time: 700, duration: 7_200, buffered: 720, chapters: [], playing: true, stops: false)
        model.streamFailed()
        await waitUntil { model.error != nil }
        #expect(model.error == "Can’t reach Bristol. See Settings › Servers.")
        // Not even once, where a report has heard the refusal first.
        #expect(opened(server) <= 2)
        await model.stop()
    }

    /// A downloaded film plays without its server, and tells it every ten seconds where it is. A proxy that no longer takes
    /// the header hears that once, and where the film is waits for the server.
    @Test(arguments: ["302 Found", "401 Unauthorized", "403 Forbidden", "407 Proxy Authentication Required"])
    func aRefusingProxyIsntToldOfAWholeFilm(refusal: String) async throws {
        let server = try await SecureStubServer.guarded { _ in .status(refusal) }
        ServerAccess.setHeaders([header], at: server.url)
        let session = PlaybackSession(prefs: try prefs(), sleep: { try await Task.sleep(for: $0) })
        var item = item
        item.runTimeTicks = 1_000 * PlaybackClock.tick
        let reporter = PlaybackReporter(
            client: client(server.url), copy: copy(MediaSource(id: "src", container: "mp4")), item: item,
            session: session, defaults: try prefs().defaults)
        var (position, waiting): (Int64, [Int64]) = (0, [])
        reporter.state = {
            .init(
                position: position, playing: true, volume: 1, muted: false,
                tracks: TrackChoice(audio: nil, subtitle: nil))
        }
        reporter.reported = { if case .progress(let ticks, _, _)? = $0 { waiting.append(ticks) } }
        reporter.begin(
            session: "ps", decision: .localFile(URL(filePath: "/film.mp4")), engine: .avPlayer, streams: [],
            position: 0,
            playing: true)
        await reporter.announce()
        let places = stride(from: Int64(100), to: 150, by: 10).map { $0 * PlaybackClock.tick }
        for place in places {
            position = place
            await reporter.progress(regular: true)
        }
        #expect(server.requests.map(\.path) == ["/Sessions/Playing", "/System/Info/Public"])
        #expect(waiting == places)
    }

    /// mpv fetches by itself as well: what the server converts, a subtitle picked under way, and the file itself with the
    /// subtitle beside it.
    @Test func whatMPVFetchesComesThroughTheRelayToo() async throws {
        let url = URL(string: "https://mpv-\(UUID().uuidString.lowercased()).example.com")!
        ServerAccess.setHeaders([header], at: url)
        defer { ServerAccess.setHeaders([], at: url) }
        let info = Data(
            #"""
            {"MediaSources":[{"Id":"src","Container":"mkv","Bitrate":7900000,"SupportsDirectPlay":false,
            "TranscodingUrl":"/Videos/movie/master.m3u8?TranscodeReasons=ContainerBitrateExceedsLimit",
            "MediaStreams":[{"Type":"Video","Index":0,"Codec":"h264"},{"Type":"Audio","Index":1,"Codec":"aac"},
            {"Type":"Subtitle","Index":2,"Codec":"subrip","DeliveryUrl":"/Videos/movie/src/Subtitles/2/0/Stream.srt"}]}],
            "PlaySessionId":"ps"}
            """#.utf8)
        let source = try #require(JSONDecoder().decode(PlaybackInfo.self, from: info).mediaSources.first)
        var (media, engines): ([MPVMedia], [FakeEngine]) = ([], [])
        let model = TouchPlayerModel(
            copy: copy(source), item: item,
            client: client(url, FakeTransport { Fixture.isPlaybackInfo($0) ? (200, info) : (204, Data()) }),
            start: .resume(nil), prefs: try prefs(),
            makePlayer: { _ in
                Issue.record("mpv plays all of it")
                return AVPlayer()
            },
            makeMPV: {
                media.append($0)
                engines.append(FakeEngine(answers: true))
                return engines[engines.count - 1]
            })
        await model.start()
        await waitUntil { engines.first?.playCount ?? 0 > 0 }
        model.select(subtitle: 2)
        await waitUntil { engines.first?.addedSubtitles[2] != nil }
        // Original picked in the menu is the file, over the server's own limit too.
        await model.chooseQuality(.original)
        #expect(media.map(\.url.lastPathComponent) == ["master.m3u8", "stream"] && media.last?.sidecars.count == 1)
        // The file opens with the picked tracks; a stream the server makes has no others.
        #expect(media.first?.picked == nil && media.last?.picked?.subtitle == 2)
        let fetched = media.flatMap { [$0.url] + $0.sidecars.values } + engines.flatMap { $0.addedSubtitles.values }
        #expect(fetched.count >= 4 && fetched.allSatisfy(ServerRelay.made))
        await model.stop()
    }
}
