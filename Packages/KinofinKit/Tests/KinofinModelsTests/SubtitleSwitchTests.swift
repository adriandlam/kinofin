import AVFoundation
import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// TestFlight build 7, 2026-12-17: "switching subtitles freezes the frame". In mpv a text track is its own file from
/// the server, so neither the cache nor the stream is given up for it.
@MainActor @Suite struct SubtitleSwitchTests {
    /// 2 and 3 are text, 4 is PGS. Direct play, or a conversion whose picture is the server's.
    private func start(
        converted: Bool, picked: Int = 2, through: (FakeTransport) -> any HTTPTransport = { $0 }
    ) async throws -> (TouchPlayerModel, FakeEngine, FakeTransport) {
        let served = #""SupportsDirectPlay":false,"TranscodingUrl":"/Videos/m1/master.m3u8?VideoBitrate=3000000&TranscodeReasons=ContainerBitrateExceedsLimit""#
        let how = converted ? served : #""SupportsDirectPlay":true"#
        func subtitle(_ index: Int, _ codec: String) -> String {
            let delivery = converted ? #","DeliveryUrl":"/Videos/i1/m1/Subtitles/\#(index)/0/Stream.\#(codec)?ApiKey=secret""# : ""
            return #"{"Type":"Subtitle","Index":\#(index),"Codec":"\#(codec)"\#(delivery)}"#
        }
        let fixture = Data(#"""
            {"MediaSources":[{"Id":"m1","Container":"mkv","Bitrate":7900000,\#(how),"MediaStreams":[
            {"Type":"Video","Index":0,"Codec":"h264"},{"Type":"Audio","Index":1,"Codec":"truehd"},
            \#(subtitle(2, "ass")),\#(subtitle(3, "srt")),\#(subtitle(4, "pgssub"))]}],"PlaySessionId":"p"}
            """#.utf8)
        let transport = FakeTransport { $0.url?.path.hasSuffix("/PlaybackInfo") == true ? (200, fixture) : (204, Data()) }
        let source = try #require(JSONDecoder().decode(PlaybackInfo.self, from: fixture).mediaSources.first)
        let client = JellyfinClient(
            baseURL: URL(string: "https://jellyfin.example.com")!,
            identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "secret",
            transport: through(transport))
        let engine = FakeEngine(answers: true)
        let model = TouchPlayerModel(copy: PlayableCopy(serverID: "s", serverName: "Home", itemID: "i1", source: source),
            item: BaseItem(id: "i1", name: "Title", serverID: "s", type: "Movie"), client: client, start: .resume(nil),
            prefs: Preferences(defaults: testDefaults(suiteName: "kinofin-tests-subtitle-switch-\(UUID())")!),
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) }, makePlayer: { _ in AVPlayer() }, makeMPV: { _ in engine })
        model.requestedTracks = (nil, picked)
        await model.start()
        try #require(model.engine === engine && model.method == (converted ? .transcode : .directPlay))
        await waitUntil { engine.playCount > 0 }
        return (model, engine, transport)
    }

    private func opens(_ transport: FakeTransport) -> Int {
        transport.requests.filter { $0.url?.path.hasSuffix("/PlaybackInfo") == true }.count
    }

    /// The server has been told that this one shows.
    private func reports(_ transport: FakeTransport, subtitle: Int) -> Bool {
        transport.requests.contains {
            let body = String(decoding: $0.httpBody ?? Data(), as: UTF8.self)
            return $0.url?.path.hasPrefix("/Sessions/Playing") == true
                && body.contains(#""SubtitleStreamIndex":\#(subtitle)"#)
        }
    }

    @Test(arguments: [false, true])
    func anotherTextTrackIsAFileAndNothingReopens(converted: Bool) async throws {
        let (model, engine, transport) = try await start(converted: converted)
        let before = opens(transport)
        engine.subtitleLoads = [3: true]
        model.select(subtitle: 3)
        await waitUntil { engine.selectedSubtitle == 3 }
        #expect(engine.addedSubtitles[3]?.absoluteString == "https://jellyfin.example.com/Videos/i1/m1/Subtitles/3/0/Stream.srt?ApiKey=secret")
        await waitUntil { reports(transport, subtitle: 3) }
        model.select(subtitle: nil)
        await waitUntil { engine.subtitlePicks.last == .some(nil) }
        #expect(opens(transport) == before && !engine.closed && model.notice == nil)
        await model.stop()
    }

    /// Picked while the stream is being asked for again, a track isn't looked for in the one that stopped: the next
    /// stream is asked for with it.
    @Test func aPickWhileReconnectingIsInTheNextStream() async throws {
        let (model, engine, transport) = try await start(converted: false)
        model.streamFailed()
        model.select(subtitle: 3)
        await waitUntil { engine.closed && !model.recovering }
        #expect(model.subtitleIndex == 3 && engine.addedSubtitles.isEmpty && model.notice == nil)
        let asked = transport.requests.last { $0.url?.path.hasSuffix("/PlaybackInfo") == true }?.httpBody
        #expect(String(decoding: asked ?? Data(), as: UTF8.self).contains(#""SubtitleStreamIndex":3"#))
        await model.stop()
    }

    @Test func theLastPickWinsAndOffStaysOff() async throws {
        let (model, engine, _) = try await start(converted: false)
        model.select(subtitle: 3)
        await waitUntil { engine.addedSubtitles[3] != nil }
        engine.subtitleLoads[2] = true
        model.select(subtitle: 2)
        await waitUntil { engine.selectedSubtitle == 2 && engine.addedSubtitles[2] != nil }
        engine.subtitlePicks = []
        engine.subtitleLoads[3] = true
        for _ in 0..<50 { await Task.yield() }
        #expect(engine.subtitlePicks.isEmpty && model.subtitleIndex == 2)

        engine.subtitleLoads[3] = nil
        model.select(subtitle: 3)
        for _ in 0..<50 { await Task.yield() }
        model.select(subtitle: nil)
        await waitUntil { engine.subtitlePicks.count == 1 }
        engine.subtitleLoads[3] = true
        for _ in 0..<50 { await Task.yield() }
        #expect(engine.subtitlePicks == [nil] && model.subtitleIndex == nil && model.notice == nil)
        await model.stop()
    }

    @Test func aFileThatFailsFallsBackToTheTrackInsideThenSaysSo() async throws {
        let (model, engine, transport) = try await start(converted: false)
        let before = opens(transport)
        engine.subtitleLoads = [3: false, 2: false]
        model.select(subtitle: 3)
        await waitUntil { engine.selectedSubtitle == 3 }
        #expect(model.notice == nil && model.subtitleIndex == 3)
        engine.missingSubtitles = [2]
        model.select(subtitle: 2)
        await waitUntil { model.notice != nil }
        #expect(model.notice == SubtitleTrackMatch.unavailable && model.subtitleIndex == nil)
        #expect(opens(transport) == before)
        await model.stop()
    }

    /// Converted: the stream is asked for again once, and what it can't show either is unticked.
    @Test func aConvertedStreamReopensOnceWhenTheFileFails() async throws {
        let (model, engine, transport) = try await start(converted: true)
        let before = opens(transport)
        engine.subtitleLoads = [3: false]
        engine.missingSubtitles = [3]
        model.select(subtitle: 3)
        await waitUntil { model.notice != nil }
        #expect(engine.closed && opens(transport) == before + 1)
        #expect(model.notice == SubtitleTrackMatch.unavailable && model.subtitleIndex == nil)
        await model.stop()
    }

    /// Converted, the picture plays while the server takes the track out of the film, and the lines come when it has. A
    /// stream opened with the track waited 20 s for it before the picture, and then had no subtitles.
    @Test func aConvertedStreamPlaysWhileItsTrackComes() async throws {
        let (model, engine, transport) = try await start(converted: true)
        let before = opens(transport)
        await waitUntil { engine.addedSubtitles[2] != nil }
        #expect(engine.playCount == 1 && engine.subtitlePicks.isEmpty && model.subtitleIndex == 2)
        engine.subtitleLoads = [2: true]
        await waitUntil { engine.selectedSubtitle == 2 }
        #expect(opens(transport) == before && model.notice == nil)
        await model.stop()
    }

    /// mpv asks once, and a proxy gives up on a server that is silent for a minute or two: the lines went off while the
    /// server was still taking them out, with words that weren't true, and the film was opened again for nothing. They
    /// are waited for, as in Apple's player. Picked anew meanwhile, they are waited for once.
    @Test func linesTheServerIsStillTakingOutAreWaitedFor() async throws {
        var gate: GatedTransport?
        let (model, engine, transport) = try await start(converted: true) {
            gate = GatedTransport($0)
            return gate!
        }
        let before = opens(transport)
        gate?.hold { $0.url?.pathExtension == "vtt" }
        engine.subtitleLoads = [3: false]
        model.select(subtitle: 3)
        await gate?.untilHeld()
        #expect(model.subtitleIndex == 3 && model.notice == nil)
        model.select(subtitle: nil)
        model.select(subtitle: 3)
        await gate?.untilHeld(2)
        engine.subtitleLoads = [3: true]
        gate?.open()
        await waitUntil { engine.selectedSubtitle == 3 }
        for _ in 0..<50 { await Task.yield() }
        #expect(engine.subtitlePicks == [3] && model.subtitleIndex == 3 && model.notice == nil)
        #expect(opens(transport) == before && !engine.closed)
        await model.stop()
    }

    /// The server isn't asked on for a film that was closed: it would read it for up to half an hour more. On both.
    @Test func aClosedFilmsLinesAreNotWaitedFor() async throws {
        var proxy: FakeTransport?
        weak var closed: TouchPlayerModel?
        do {
            let (model, engine, _) = try await start(converted: true) { server in
                proxy = FakeTransport { $0.url?.pathExtension == "vtt" ? (504, Data()) : try server.handle($0) }
                return proxy!
            }
            closed = model
            engine.subtitleLoads = [3: false]
            model.select(subtitle: 3)
            await waitUntil { proxy?.requests.contains { $0.url?.pathExtension == "vtt" } == true }
            await model.stop()
        }
        await waitUntil { closed == nil }
    }

    @Test(arguments: [(2, 4), (4, 2)])
    func aPictureTrackOnAConvertedStreamReopensIt(from: Int, to: Int) async throws {
        let (model, engine, transport) = try await start(converted: true, picked: from)
        let before = opens(transport)
        model.select(subtitle: to)
        await waitUntil { opens(transport) > before }
        #expect(engine.addedSubtitles[4] == nil)
        await model.stop()
    }

    @Test func aPictureTrackInTheFileSwitchesInPlace() async throws {
        let (model, engine, transport) = try await start(converted: false)
        let before = opens(transport)
        model.select(subtitle: 4)
        await waitUntil { engine.selectedSubtitle == 4 }
        #expect(engine.addedSubtitles.isEmpty && opens(transport) == before)
        await model.stop()
    }

    /// Apple's player on an MP4: 2 is text and 4 PGS, 5 a text file beside it (`text`: the server's answer to that).
    /// Direct play, or a conversion; `made` is every player asked for. `repackages`: with 5 on, the film comes as a
    /// stream to a player that takes no text files, and mpv is there to play it instead.
    private func startApple(
        converted: Bool, picked: Int? = 2, pgs: Int = 204, text: Int = 200, repackages: Bool = false,
        first: AVPlayer = AVPlayer(),
        next: @escaping @MainActor () -> AVPlayer = { AVPlayer() }
    ) async throws -> (TouchPlayerModel, FakeTransport, () -> [URL]) {
        let served = #""SupportsDirectPlay":false,"TranscodingUrl":"/Videos/m1/master.m3u8?TranscodeReasons=VideoBitrateNotSupported""#
        let how = converted ? served : #""SupportsDirectPlay":true"#
        let fixture = Data(#"""
            {"MediaSources":[{"Id":"m1","Container":"mp4","Bitrate":7900000,\#(how),"MediaStreams":[
            {"Type":"Video","Index":0,"Codec":"h264"},{"Type":"Audio","Index":1,"Codec":"aac"},
            {"Type":"Subtitle","Index":2,"Codec":"srt"},{"Type":"Subtitle","Index":4,"Codec":"pgssub"},
            {"Type":"Subtitle","Index":5,"Codec":"subrip","IsExternal":true}]}],
            "PlaySessionId":"p"}
            """#.utf8)
        // Each pick is a session of its own: "p", and "p4" with the picture track.
        let picture = Data(
            String(decoding: fixture, as: UTF8.self)
                .replacing(#""PlaySessionId":"p""#, with: #""PlaySessionId":"p4""#).utf8)
        let stream = Data(
            String(decoding: fixture, as: UTF8.self).replacing(
                how, with: served.replacing("VideoBitrateNotSupported", with: "SubtitleCodecNotSupported")
            ).utf8)
        let transport = FakeTransport {
            if let path = $0.url?.path, path.hasSuffix("/Stream.srt") {
                return (text, Data("1\n00:00:00,000 --> 00:10:00,000\nTrack \(path.dropLast(11).last!)\n".utf8))
            }
            guard $0.url?.path.hasSuffix("/PlaybackInfo") == true
            else { return ($0.url?.pathExtension == "sup" ? pgs : 204, Data()) }
            let body = String(decoding: $0.httpBody ?? Data(), as: UTF8.self)
            if repackages, body.contains(#""SubtitleStreamIndex":5"#), !Self.takesTextFiles($0) { return (200, stream) }
            return (200, body.contains(#""SubtitleStreamIndex":4"#) ? picture : fixture)
        }
        let source = try #require(JSONDecoder().decode(PlaybackInfo.self, from: fixture).mediaSources.first)
        let client = JellyfinClient(baseURL: URL(string: "https://jellyfin.example.com")!,
            identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "secret", transport: transport)
        let made = Made()
        let mpv: @MainActor (MPVMedia) -> any PlaybackEngine = { _ in FakeEngine(answers: true) }
        let model = TouchPlayerModel(copy: PlayableCopy(serverID: "s", serverName: "Home", itemID: "i1", source: source),
            item: BaseItem(id: "i1", name: "Title", serverID: "s", type: "Movie"), client: client, start: .resume(nil),
            prefs: Preferences(defaults: testDefaults(suiteName: "kinofin-tests-subtitle-apple-\(UUID())")!),
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) },
            makePlayer: {
                made.urls.append($0)
                return made.urls.count == 1 ? first : next()
            }, makeMPV: repackages ? mpv : nil)
        model.requestedTracks = (nil, picked)
        await model.start()
        try #require((model.avPlayer != nil || repackages) && model.method == (converted ? .transcode : .directPlay))
        return (model, transport, { made.urls })
    }

    @MainActor private final class Made { var urls: [URL] = [] }

    private nonisolated static func takesTextFiles(_ request: URLRequest) -> Bool {
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        let profiles = (body?["DeviceProfile"] as? [String: Any])?["SubtitleProfiles"] as? [[String: String]] ?? []
        return profiles.contains { $0["Method"] == "External" && $0["Format"] != "pgssub" }
    }

    /// Answers nothing, so an item stays loading, as one does while the server starts converting.
    private final class Silence: NSObject, AVAssetResourceLoaderDelegate {
        func resourceLoader(
            _ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest
        ) -> Bool { true }
        @MainActor func player() -> AVPlayer {
            let asset = AVURLAsset(url: URL(string: "silence://stream/master.m3u8")!)
            asset.resourceLoader.setDelegate(self, queue: .main)
            return AVPlayer(playerItem: AVPlayerItem(asset: asset))
        }
    }

    /// Landed and paused: a still picture, not a wait. An `AVPlayer` with nothing to play only ever waits.
    private func pause(_ model: TouchPlayerModel) async {
        await waitUntil { model.isPlaying }
        model.togglePlayback()
        await waitUntil { !model.isBuffering }
    }

    /// The sessions the server was told have stopped, and whether each report said where.
    private func stops(_ transport: FakeTransport, in requests: [URLRequest]? = nil) -> [String] {
        (requests ?? transport.requests).filter { $0.url?.path == "/Sessions/Playing/Stopped" }.compactMap {
            let body = $0.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            return body?["PositionTicks"] == nil ? nil : body?["PlaySessionId"] as? String
        }
    }

    /// Known gap (b): a picture track in a file Apple's player plays as it is reopened the stream, and the frame stood
    /// still. The app draws PGS itself over the same picture, so only the bitmaps are asked for; Off the same way back.
    @Test func aPictureTrackInAFileApplePlaysIsDrawnOverIt() async throws {
        let (model, transport, made) = try await startApple(converted: false, picked: -1)
        let player = try #require(model.avPlayer)
        let before = opens(transport)
        model.select(subtitle: 4)
        await waitUntil { transport.requests.contains { $0.url?.path.hasSuffix("/Subtitles/4/Stream.sup") == true } }
        for _ in 0..<20 { await Task.yield() }
        #expect(model.subtitleIndex == 4 && opens(transport) == before && model.avPlayer === player)
        #expect(made().count == 1)
        model.select(subtitle: nil)
        for _ in 0..<20 { await Task.yield() }
        #expect(model.subtitleIndex == nil && opens(transport) == before && model.avPlayer === player)
        await model.stop()
    }

    /// The film was opened again for a text track that was in it all along, and went from Apple's player to mpv.
    @Test func aTextTrackInAFileApplePlaysIsPickedInIt() async throws {
        let film = AVPlayer(url: try fixtureFile("subtitles.mp4"))
        let item = try #require(film.currentItem)
        let (model, transport, made) = try await startApple(converted: false, picked: -1, first: film)
        let group = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
        let before = opens(transport)
        func shown() -> String? { item.currentMediaSelection.selectedMediaOption(in: group)?.extendedLanguageTag }
        await waitUntil { shown() == nil }
        model.select(subtitle: 2)
        await waitUntil { shown() == "en" }
        // The app draws the picture track, so the file shows none beside it.
        model.select(subtitle: 4)
        await waitUntil { shown() == nil }
        model.select(subtitle: 2)
        await waitUntil { shown() == "en" }
        model.select(subtitle: nil)
        await waitUntil { shown() == nil }
        #expect(model.subtitleIndex == nil && opens(transport) == before)
        #expect(made().count == 1 && model.avPlayer === film)
        await model.stop()
    }

    /// A picture track the server can't hand over went off without a word. A text track's words, as on the Mac.
    @Test func aPictureTrackTheServerHasntGotSaysSo() async throws {
        let (model, _, _) = try await startApple(converted: false, picked: 4, pgs: 404)
        await waitUntil { model.subtitleIndex == nil }
        #expect(model.notice == SubtitleTrackMatch.unavailable)
        await model.stop()
    }

    /// For a text file beside an MP4 the server repackaged the film, or mpv opened it. The film plays on as it is, and
    /// the app draws the lines: also those inside it that Apple's player doesn't list. Off takes them away.
    @Test(arguments: [2, 5]) func textApplesPlayerDoesntShowIsDrawnOverTheFile(index: Int) async throws {
        let (model, transport, made) = try await startApple(converted: false, picked: index)
        func lines() -> [String]? { model.subtitles.file?.map(\.text) }
        await waitUntil { lines() == ["Track \(index)"] }
        let before = opens(transport)
        model.select(subtitle: nil)
        #expect(lines() == nil)
        model.select(subtitle: 7 - index)
        await waitUntil { lines() == ["Track \(7 - index)"] }
        #expect(opens(transport) == before && made().count == 1 && model.method == .directPlay)
        await model.stop()
    }

    /// Opened with its text, an SDR film is mpv's as before: it starts sooner there.
    @Test func anSDRFilmOpenedWithItsTextStaysWithMPV() async throws {
        let (model, _, _) = try await startApple(converted: false, picked: 5, repackages: true)
        #expect(model.engineKind == .mpv && model.subtitleIndex == 5)
        await model.stop()
    }

    @Test func aTextFileTheServerHasntGotSaysSo() async throws {
        let (model, _, _) = try await startApple(converted: false, picked: 5, text: 404)
        await waitUntil { model.subtitleIndex == nil }
        #expect(model.notice == SubtitleTrackMatch.unavailable && model.subtitles.file == nil)
        await model.stop()
    }

    /// Nor does one picked during the film stay with Apple's player: only mpv's lines follow into Picture in Picture.
    @Test func aTextFilePickedBesideAnSDRFilmGoesToMPV() async throws {
        let (model, transport, _) = try await startApple(converted: false, picked: nil, repackages: true)
        let before = opens(transport)
        model.select(subtitle: 5)
        await waitUntil { model.engineKind == .mpv }
        #expect(opens(transport) > before && model.subtitleIndex == 5 && model.subtitles.file == nil)
        await model.stop()
    }

    /// The window shows what AVPlayer draws, so these lines aren't in it. The film goes on in it as it is: asked for again
    /// the server had it repackaged for nothing, and an HDR one asked to be played in SDR.
    @Test func aFilmWithLinesDrawnOverItGoesOnInPictureInPicture() async throws {
        let (model, transport, made) = try await startApple(converted: false, picked: 5)
        await waitUntil { model.subtitles.file != nil }
        let before = opens(transport)
        model.pictureInPicture = true
        model.pictureInPicture = false
        for _ in 0..<20 { await Task.yield() }
        #expect(opens(transport) == before && made().count == 1 && model.subtitles.file != nil)
        await model.stop()
    }

    /// Known gap (a): the new stream loads in a player of its own (`preroll`) while the old one plays on, and the same
    /// AVPlayer takes the item over, so Picture in Picture and AirPlay keep their player.
    @Test func aConvertedStreamIsLoadedBesideTheOldOne() async throws {
        let (model, transport, made) = try await startApple(converted: true)
        let player = try #require(model.avPlayer)
        await pause(model)
        let before = opens(transport)
        model.select(subtitle: 4)
        await waitUntil { made().count == 2 }
        await waitUntil { reports(transport, subtitle: 4) }
        #expect(opens(transport) == before + 1 && model.avPlayer === player && model.subtitleIndex == 4)
        #expect(made().last?.path.hasSuffix("/master.m3u8") == true)
        await model.stop()
    }

    /// Nothing moves on screen to keep, and the waiting stream holds the link the new one needs.
    @Test func aWaitingStreamIsReplacedAtOnce() async throws {
        let (model, transport, made) = try await startApple(converted: true)
        await waitUntil { model.isPlaying }
        try #require(model.isBuffering)
        model.select(subtitle: 4)
        await waitUntil { stops(transport) == ["p"] }
        #expect(made().count == 1 && model.subtitleIndex == 4)
        await model.stop()
    }

    @Test func theOldStreamsTroubleLeavesTheOneLoadingAlone() async throws {
        let silence = Silence()
        let (model, transport, made) = try await startApple(converted: true, next: silence.player)
        await waitUntil { model.isPlaying }
        // As a stream that broke down reads: paused, with nobody having pressed pause.
        model.freeze(time: 0, duration: 0, buffered: 0, chapters: [], playing: false, stops: false)
        model.select(subtitle: 4)
        await waitUntil { made().count == 2 }
        let before = opens(transport)
        model.streamFailed()
        model.streamFailed()
        for _ in 0..<50 { await Task.yield() }
        #expect(!model.recovering && model.error == nil && opens(transport) == before)
        // The next stream replaces the broken one at once, and plays.
        model.select(subtitle: 2)
        func starts() -> [URLRequest] { transport.requests.filter { $0.url?.path == "/Sessions/Playing" } }
        await waitUntil { starts().count == 2 }
        let body = starts().last?.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        #expect(made().count == 2 && body?["IsPaused"] as? Bool == false)
        await model.stop()
    }

    /// A later pick, or a close, leaves a conversion nobody will watch: the server is told, and that the report has no
    /// say on where the title is.
    @Test(arguments: [false, true])
    func aStreamDroppedWhileLoadingIsStopped(closing: Bool) async throws {
        let silence = Silence()
        let (model, transport, made) = try await startApple(converted: true, next: silence.player)
        await pause(model)
        model.select(subtitle: 4)
        await waitUntil { made().count == 2 }
        if closing { await model.stop() } else { model.select(subtitle: 2) }
        await waitUntil { stops(transport).contains("p4") }
        #expect(stops(transport) == (closing ? ["p", "p4"] : ["p4"]))
        let failed = transport.requests.filter { String(decoding: $0.httpBody ?? Data(), as: UTF8.self).contains(#""Failed":true"#) }
        #expect(stops(transport, in: failed) == ["p4"])
        await model.stop()
    }

    /// A title whose file mpv plays as it is, and whose lighter stream is Apple's, but with `subtitle` in ASS. `next`: the
    /// players made.
    private func startFile(
        subtitle: String = "subrip", next: @escaping @MainActor () -> AVPlayer, engines: @escaping @MainActor () -> FakeEngine
    ) async throws -> (TouchPlayerModel, FakeTransport) {
        func answer(_ how: String, _ session: String) -> Data {
            Data(#"""
                {"MediaSources":[{"Id":"m1","Container":"mkv","Bitrate":30000000,\#(how),"MediaStreams":[
                {"Type":"Video","Index":0,"Codec":"h264"},{"Type":"Audio","Index":1,"Codec":"truehd"},
                {"Type":"Subtitle","Index":2,"Codec":"\#(subtitle)"}]}],"PlaySessionId":"\#(session)"}
                """#.utf8)
        }
        let file = answer(#""SupportsDirectPlay":true"#, "file")
        let lighter = answer(
            #""SupportsDirectPlay":false,"TranscodingUrl":"/Videos/m1/master.m3u8?TranscodeReasons=ContainerBitrateExceedsLimit""#, "lighter")
        let transport = FakeTransport {
            guard $0.url?.path.hasSuffix("/PlaybackInfo") == true else { return (204, Data()) }
            let asked = String(decoding: $0.httpBody ?? Data(), as: UTF8.self)
            // 2 Mbps is the stream the server can't make.
            if asked.contains(#""MaxStreamingBitrate":2000000"#) { return (500, Data()) }
            return (200, asked.contains(#""MaxStreamingBitrate":4000000"#) ? lighter : file)
        }
        let source = try #require(JSONDecoder().decode(PlaybackInfo.self, from: file).mediaSources.first)
        let client = JellyfinClient(baseURL: URL(string: "https://jellyfin.example.com")!,
            identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "secret", transport: transport)
        let model = TouchPlayerModel(copy: PlayableCopy(serverID: "s", serverName: "Home", itemID: "i1", source: source),
            item: BaseItem(id: "i1", name: "Title", serverID: "s", type: "Movie"), client: client, start: .resume(nil),
            prefs: Preferences(defaults: testDefaults(suiteName: "kinofin-tests-quality-\(UUID())")!),
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) }, makePlayer: { _ in next() }, makeMPV: { _ in engines() })
        model.requestedTracks = (nil, 2)
        await model.start()
        return (model, transport)
    }

    /// Owner, 2026-12-19: "When someone selects a quality, we shouldn't immediately cut streaming." From the file in mpv
    /// to a lighter stream in Apple's player, mpv plays on while that loads.
    @Test func theFilePlaysOnWhileALighterStreamLoads() async throws {
        let silence = Silence()
        let engine = FakeEngine(answers: true)
        var made = 0
        let (model, transport) = try await startFile(next: { made += 1; return silence.player() }, engines: { engine })
        try #require(model.engine === engine && model.method == .directPlay)
        await waitUntil { engine.playCount > 0 && model.isPlaying }
        let picking = Task { await model.chooseQuality(.limit(4_000_000)) }
        await waitUntil { made == 1 }
        for _ in 0..<50 { await Task.yield() }
        #expect(!engine.closed && model.engine === engine && model.avPlayer == nil && model.isPlaying && !model.showsSpinner
            && model.isSwitching)
        #expect(stops(transport).isEmpty)
        // Closed before it was ready: the server is told about both.
        await model.stop()
        await picking.value
        await waitUntil { stops(transport).count == 2 }
        #expect(stops(transport).sorted() == ["file", "lighter"])
    }

    /// And back: the file opens in mpv, unheard, and takes over once it stands where playback is.
    @Test func aLighterStreamPlaysOnWhileTheFileOpens() async throws {
        var engines: [FakeEngine] = []
        let (model, _) = try await startFile(next: { StillPlayer() }, engines: {
            engines.append(FakeEngine(answers: true))
            if engines.count == 2 { engines[1].holdsLanding = true }
            return engines[engines.count - 1]
        })
        await waitUntil { model.isPlaying }
        let picking = Task { await model.chooseQuality(.original) }
        await waitUntil { engines.count == 2 && engines[1].startAt != nil }
        for _ in 0..<50 { await Task.yield() }
        #expect(!engines[0].closed && model.engine === engines[0] && engines[1].playCount == 0)
        // Changed while it loads, which only the one playing hears.
        model.setVolume(0.3)
        model.setSubtitleOffset(0.5)
        engines[1].onEvent?(.landed)
        await picking.value
        await waitUntil { engines[1].playCount == 1 }
        #expect(engines[0].closed && model.engine === engines[1] && model.isPlaying && !model.isBuffering)
        #expect(engines[1].volume == 0.3 && engines[1].subtitleDelay == 0.5)
        // The switch's spinner ends at the handover: left up, it stays over the new picture.
        #expect(!model.isSwitching)
        await model.stop()
        #expect(engines[1].closed)
    }

    /// "From lower quality seems like smaller subtitle styling than original" (owner, 2026-12-21). ASS keeps its style, so
    /// mpv plays the lighter stream too, the track beside it as its own file, and goes on with the delay, Off and the next
    /// track as at Original. Over AirPlay the TV draws the server's plain words.
    @Test func aLowerQualityKeepsASSInMPV() async throws {
        var engines: [FakeEngine] = []
        let (model, transport) = try await startFile(subtitle: "ass", next: { StillPlayer() }, engines: {
            engines.append(FakeEngine(answers: true))
            engines[engines.count - 1].subtitleLoads = [2: true]
            return engines[engines.count - 1]
        })
        await waitUntil { model.isPlaying }
        model.setSubtitleOffset(0.5)
        await model.chooseQuality(.limit(4_000_000))
        try #require(engines.count == 2)
        #expect(model.engine === engines[1] && model.method == .transcode && model.avPlayer == nil)
        #expect(model.engineReason == "These subtitles keep their own style.")
        await waitUntil { engines[1].selectedSubtitle == 2 }
        #expect(engines[1].addedSubtitles[2]?.absoluteString == "https://jellyfin.example.com/Videos/i1/m1/Subtitles/2/0/Stream.ass?ApiKey=secret")
        #expect(engines[1].subtitleDelay == 0.5)
        let before = opens(transport)
        model.select(subtitle: nil)
        await waitUntil { engines[1].subtitlePicks.last == .some(nil) }
        model.select(subtitle: 2)
        await waitUntil { engines[1].selectedSubtitle == 2 }
        #expect(opens(transport) == before && !engines[1].closed)
        await model.setAirPlayVideo(true)
        #expect(model.engineKind == .avPlayer && model.avPlayer != nil && engines[1].closed)
        await model.stop()
    }

    /// Words are drawn by the app over either player: the line showing is always the one of the player on screen.
    @Test func theLinesFollowThePlayerThatHasTheTitle() async throws {
        var engines: [FakeEngine] = []
        let (model, _) = try await startFile(next: { StillPlayer() }, engines: {
            engines.append(FakeEngine(answers: true))
            return engines[engines.count - 1]
        })
        await waitUntil { model.isPlaying }
        func shown() -> [String] { model.cues.map { String($0.text.characters) } }
        engines[0].cues = SubtitleCue.lines(ass: "From the file")
        engines[0].videoSize = CGSize(width: 1920, height: 804)
        #expect(shown() == ["From the file"] && model.videoSize.height == 804)
        await model.chooseQuality(.limit(4_000_000))
        #expect(model.engineKind == .avPlayer && shown().isEmpty && model.videoSize == .zero)
        model.subtitles.file = OfflineSubtitle.parse("00:00:00,000 --> 00:00:09,000\nFrom the lighter stream", format: "srt")
        #expect(shown() == ["From the lighter stream"])
        // The Picture in Picture window has none of the app's lines: Apple's player draws its own there, and back.
        model.pictureInPicture = true
        #expect(shown().isEmpty)
        model.pictureInPicture = false
        #expect(shown() == ["From the lighter stream"])
        await model.chooseQuality(.original)
        #expect(model.engine === engines[1] && shown().isEmpty)
        engines[1].cues = SubtitleCue.lines(ass: "From the file again")
        #expect(shown() == ["From the file again"])
        await model.stop()
    }

    /// A stream the server couldn't open ends the switch too: its spinner left up would stay over the old picture.
    @Test func aStreamThatDoesntOpenEndsTheSwitch() async throws {
        let engine = FakeEngine(answers: true)
        let (model, _) = try await startFile(next: { StillPlayer() }, engines: { engine })
        await waitUntil { model.isPlaying }
        await model.chooseQuality(.limit(2_000_000))
        #expect(!model.isSwitching && model.engine === engine && !engine.closed)
        await model.stop()
    }

    /// Paused stays paused, and a later pick drops the stream still loading.
    @Test func aLaterPickDropsTheStreamStillLoading() async throws {
        var engines: [FakeEngine] = []
        let (model, _) = try await startFile(next: { StillPlayer() }, engines: {
            engines.append(FakeEngine(answers: true))
            if engines.count == 2 { engines[1].holdsLanding = true }
            return engines[engines.count - 1]
        })
        await waitUntil { model.isPlaying }
        model.togglePlayback()
        await waitUntil { !model.isPlaying }
        let first = Task { await model.chooseQuality(.original) }
        await waitUntil { engines.count == 2 && engines[1].startAt != nil }
        await model.chooseQuality(.original)
        await first.value
        #expect(engines.count == 3 && engines[0].closed && engines[1].closed && model.engine === engines[2])
        for _ in 0..<50 { await Task.yield() }
        #expect(engines[2].playCount == 0 && !model.isPlaying)
        await model.stop()
    }

    /// Shown already as AirPlay starts, the same: from the file, or from a lighter stream the app draws it over.
    @Test(arguments: [false, true]) func aPictureTrackShowingFollowsToTheTV(converted: Bool) async throws {
        let (model, transport, _) = try await startApple(converted: converted, picked: 4)
        let before = opens(transport)
        await model.setAirPlayVideo(true)
        #expect(opens(transport) == before + 1)
        await model.setAirPlayVideo(false)
        #expect(opens(transport) == before + 2)
        // A text track the player shows goes along by itself.
        let film = AVPlayer(url: try fixtureFile("subtitles.mp4"))
        let (words, wordsTransport, _) = try await startApple(converted: converted, picked: 2, first: film)
        let open = opens(wordsTransport)
        await words.setAirPlayVideo(true)
        #expect(opens(wordsTransport) == open)
        await model.stop()
        await words.stop()
    }

    /// On a TV nothing is drawn over the picture, so the server has to draw the track in.
    @Test func aPictureTrackOverAirPlayReopensTheStream() async throws {
        let (model, transport, _) = try await startApple(converted: false, picked: -1)
        await model.setAirPlayVideo(true)
        let before = opens(transport)
        model.select(subtitle: 4)
        await waitUntil { opens(transport) == before + 1 }
        await model.stop()
    }

    @Test func whichPicksAreMadeInTheFileThatPlays() {
        var streams = [(2, "mov_text"), (3, "srt"), (4, "pgssub"), (5, "dvdsub")]
            .map { MediaStream(type: "Subtitle", index: $0.0, codec: $0.1) }
        streams[1].isExternal = true
        func inFile(_ from: Int?, _ to: Int?, _ method: PlayMethod = .directPlay, draws: Bool = true) -> Bool {
            PlayerPolicy.switchesInFile(from: from, to: to, in: streams, method: method, drawsText: draws)
        }
        #expect(inFile(nil, 4) && inFile(4, nil) && inFile(nil, nil))
        #expect(inFile(nil, 2) && inFile(2, 4) && inFile(2, nil) && inFile(nil, 3) && inFile(3, 2))
        // Text beside the file isn't in it: in Picture in Picture nobody draws it. VobSub isn't drawn here, and a
        // converted stream may have PGS burned in.
        #expect(!inFile(nil, 3, draws: false) && inFile(nil, 2, draws: false) && !inFile(nil, 5))
        #expect(!inFile(nil, 4, .transcode) && !inFile(nil, 2, .directStream))
    }

    @Test func whichPicksReopenAConvertedStream() {
        let streams = [(2, "ass"), (3, "subrip"), (4, "pgssub"), (5, "dvdsub")].map { MediaStream(type: "Subtitle", index: $0.0, codec: $0.1) }
        func reopens(_ from: Int?, _ to: Int?, _ reasons: [String] = ["VideoCodecNotSupported"]) -> Bool {
            PlayerPolicy.subtitleReopens(from: from, to: to, in: streams, reasons: reasons)
        }
        #expect(!reopens(2, 3) && !reopens(nil, 2) && !reopens(3, nil))
        #expect(reopens(2, 4) && reopens(5, 2) && reopens(4, nil) && reopens(nil, 5))
        // Burned in, whatever its format; a track the server doesn't list.
        #expect(reopens(2, nil, ["SubtitleCodecNotSupported"]) && reopens(2, 9))
    }

    /// What a server's playlist names of a film's subtitles, and what AVPlayer makes of it (Jellyfin 12.4): of two with the
    /// same name only the first.
    @Test func whichPicksAreMadeInTheStreamThatPlays() {
        let tracks = [
            (0, "subrip", "German - SUBRIP - External"), (4, "subrip", "English - SUBRIP"),
            (5, "subrip", "English - SUBRIP"), (7, "mov_text", "SDH - English"), (8, "ass", "Signs - English - ASS"),
            (9, "pgssub", "English - PGSSUB"),
        ]
        let streams = tracks.map { MediaStream(type: .subtitle, index: $0.0, codec: $0.1, displayTitle: $0.2) }
        let all = Set(tracks.dropLast().map(\.2))
        func inStream(_ to: Int?, asked: Int? = nil, names: Set<String>? = nil) -> Bool {
            PlayerPolicy.switchesInStream(to: to, asked: asked, names: names ?? all, in: streams)
        }
        #expect(inStream(0) && inStream(7) && inStream(nil))
        #expect(!inStream(4) && !inStream(5) && !inStream(8) && !inStream(9) && !inStream(3))
        // The one it was asked for with, whatever its name. Nothing where none is listed: one is drawn into the picture.
        #expect(inStream(5, asked: 5) && inStream(nil, asked: 5, names: []))
        #expect(!inStream(nil, names: []) && !inStream(0, names: []))
    }

    /// A converted stream's lines are stamped 10 s late by Jellyfin 12.4 (jellyfin#16647): moved back on the phone as on
    /// the Mac, without touching the delay the person chose. A server that names its stamp, or a file played as it is,
    /// needs nothing.
    @Test(arguments: [("", false, -10.0), ("&VttTimestampMapMpegts=0", false, 0), ("", true, 0)])
    func aStreamsSubtitlesAreMovedBackByTheServersLag(query: String, direct: Bool, shift: Double) async throws {
        let how = direct ? #""SupportsDirectPlay":true"#
            : #""SupportsDirectPlay":false,"TranscodingUrl":"/Videos/m1/master.m3u8?TranscodeReasons=ContainerNotSupported""#
        let fixture = Data(#"""
            {"MediaSources":[{"Id":"m1","Container":"mp4","Bitrate":7900000,\#(how),"MediaStreams":[
            {"Type":"Video","Index":0,"Codec":"h264"},{"Type":"Audio","Index":1,"Codec":"aac"},
            {"Type":"Subtitle","Index":2,"Codec":"srt"}]}],"PlaySessionId":"p"}
            """#.utf8)
        let master = Data("""
            #EXTM3U
            #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="English",URI="m1/Subtitles/2/subtitles.m3u8?SegmentLength=30\(query)"
            #EXT-X-STREAM-INF:BANDWIDTH=3593000,SUBTITLES="subs"
            main.m3u8
            """.utf8)
        let transport = FakeTransport { request in
            if request.url?.path.hasSuffix("/PlaybackInfo") == true { return (200, fixture) }
            return request.url?.path.hasSuffix("/master.m3u8") == true ? (200, master) : (204, Data())
        }
        let source = try #require(JSONDecoder().decode(PlaybackInfo.self, from: fixture).mediaSources.first)
        let client = JellyfinClient(baseURL: URL(string: "https://jellyfin.example.com")!,
            identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "secret", transport: transport)
        let model = TouchPlayerModel(copy: PlayableCopy(serverID: "s", serverName: "Home", itemID: "i1", source: source),
            item: BaseItem(id: "i1", name: "Title", serverID: "s", type: "Movie"), client: client, start: .resume(nil),
            prefs: Preferences(defaults: testDefaults(suiteName: "kinofin-tests-subtitle-shift-\(UUID())")!),
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) }, makePlayer: { _ in AVPlayer() }, makeMPV: nil)
        model.requestedTracks = (nil, 2)
        await model.start()
        try #require(model.avPlayer != nil && (model.method == .directPlay) == direct)
        func asked() -> Bool { transport.requests.contains { $0.url?.path.hasSuffix("/master.m3u8") == true } }
        if !direct { await waitUntil { asked() } }
        if shift != 0 { await waitUntil { model.subtitles.serverShift != 0 } } else { for _ in 0..<50 { await Task.yield() } }
        #expect(model.subtitles.serverShift == shift && model.subtitleOffset == 0 && asked() == !direct)
        await model.stop()
    }
}

private final class StillPlayer: AVPlayer {
    override func currentTime() -> CMTime { .zero }
}
