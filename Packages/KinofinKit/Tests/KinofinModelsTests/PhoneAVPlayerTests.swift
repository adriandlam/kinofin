import AVFoundation
import Foundation
import KinofinKit
@testable import KinofinModels
import KinofinTestSupport
import Synchronization
import Testing

/// The iPhone and iPad on the AVPlayer engine and text subtitles they share with the Mac.
@MainActor @Suite struct PhoneAVPlayerTests {
    private static let direct =
        #"{"MediaSources":[{"Id":"src","Container":"mp4","SupportsDirectPlay":true}],"PlaySessionId":"ps"}"#
    private static let converted =
        #"{"MediaSources":[{"Id":"src","Container":"mkv","SupportsDirectPlay":false,"TranscodingUrl":"/videos/movie/master.m3u8?VideoCodec=h264&TranscodeReasons=VideoCodecNotSupported"}],"PlaySessionId":"ps"}"#
    /// What Jellyfin 12.4 lists: subtitles with no word of the 10 s it stamps on them (jellyfin#16647).
    private nonisolated static let master = """
        #EXTM3U
        #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="English",DEFAULT=YES,FORCED=NO,AUTOSELECT=YES,URI="src/Subtitles/3/subtitles.m3u8?SegmentLength=30"
        #EXT-X-STREAM-INF:BANDWIDTH=3593000,CODECS="avc1.640028,mp4a.40.2",SUBTITLES="subs"
        main.m3u8?MediaSourceId=src
        """

    private func server(_ answer: String) -> FakeTransport {
        FakeTransport { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("PlaybackInfo") { return (200, Data(answer.utf8)) }
            return path.hasSuffix("master.m3u8") ? (200, Data(Self.master.utf8)) : (204, Data())
        }
    }

    private func model(
        _ transport: FakeTransport, player: AVPlayer, settings: UserDefaults? = nil, start: PlaybackStart = .resume(nil)
    ) throws -> TouchPlayerModel {
        let item = BaseItem(id: "movie", name: "The Long Voyage", serverID: "s", type: "Movie")
        let copy = PlayableCopy(
            serverID: "s", serverName: "Server", itemID: item.id, source: MediaSource(id: "src", container: "mp4"))
        let client = JellyfinClient(baseURL: URL(string: "https://server.invalid")!,
            identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "t", userID: "u", transport: transport)
        return TouchPlayerModel(copy: copy, item: item, client: client, start: start,
            prefs: Preferences(defaults: try settings ?? defaults()),
            sleep: { _ in try await Task.sleep(for: .seconds(3_600)) }, makePlayer: { _ in player }, makeMPV: nil)
    }

    private func defaults() throws -> UserDefaults { try #require(testDefaults(suiteName: "phone-avplayer-\(UUID())")) }

    private func opens(_ transport: FakeTransport) -> Int {
        transport.requests.count { $0.url?.path.hasSuffix("PlaybackInfo") == true }
    }

    /// AirPlay, Picture in Picture and Now Playing follow the one AVPlayer. The engine's own layer never holds it: in the
    /// background that would pause the sound.
    @Test func aNewStreamGoesIntoTheSameAVPlayer() async throws {
        let transport = server(Self.converted)
        let player = AVPlayer(), settings = try defaults()
        let model = try model(transport, player: player, settings: settings)
        await model.start()
        let engine = try #require(model.engine)
        #expect(model.avPlayer === player && player.allowsExternalPlayback && player.currentItem == nil)
        await model.chooseQuality(.limit(4_000_000))
        await waitUntil { player.currentItem != nil }
        #expect(opens(transport) == 2 && model.engine === engine && model.avPlayer === player)
        #expect((engine.layer as? AVPlayerLayer)?.player == nil)
        await model.stop()
        #expect(model.engine == nil && player.currentItem == nil)
    }

    /// Each change of quality fetched the film's picture subtitles again, and none showed meanwhile.
    @Test(.timeLimit(.minutes(1))) func anotherQualityKeepsThePictureSubtitles() async throws {
        let track = #"{"Type":"Subtitle","Index":3,"Codec":"pgssub"}"#
        let source = #""Id":"src","MediaStreams":[\#(track)],"#
        let stream = server(Self.converted.replacing(#""Id":"src","#, with: source))
        let transport = FakeTransport { request in
            guard request.url?.pathExtension == "sup" else { return try stream.handle(request) }
            return (200, Fixture.data("picture-subtitle.sup"))
        }
        let model = try model(transport, player: AVPlayer())
        await model.start()
        model.select(subtitle: 3)
        await waitUntil { !model.extras.pgs.isEmpty }
        let before = opens(transport)
        await model.chooseQuality(.limit(4_000_000))
        #expect(opens(transport) == before + 1 && !model.extras.pgs.isEmpty)
        #expect(transport.requests.count { $0.url?.pathExtension == "sup" } == 1)
        await model.stop()
    }

    /// Asked for what comes before every segment, Jellyfin began at 0:00, and began again for the place. So the app asks
    /// for the place's own segment first, at Play and for another quality; of a file there is nothing to begin.
    @Test(arguments: [true, false]) func aConvertedFilmBeginsWhereItGoesOn(converts: Bool) async throws {
        let answer = (converts ? Self.converted : Self.direct)
            .replacingOccurrences(of: #""Id":"src""#, with: #""Id":"src","RunTimeTicks":1800000000"#)
        let segments = (0..<3).map { "#EXTINF:60.0, nodesc\nhls1/main/\($0).mp4?a=1\n" }.joined()
        let transport = FakeTransport { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("PlaybackInfo") { return (200, Data(answer.utf8)) }
            if path.hasSuffix("master.m3u8") { return (200, Data(Self.master.utf8)) }
            return path.hasSuffix("main.m3u8") ? (200, Data(("#EXTM3U\n" + segments).utf8)) : (206, Data([0]))
        }
        func begun() -> [URLRequest] { transport.requests.filter { $0.url?.path.contains("/hls1/main/") == true } }
        let model = try model(transport, player: AVPlayer(), start: .resume(150 * 10_000_000))
        await model.start()
        guard converts else {
            await model.stop()
            #expect(!transport.requests.contains { $0.url?.pathExtension == "m3u8" })
            return
        }
        await waitUntil { begun().count == 1 }
        await model.chooseQuality(.limit(4_000_000))
        await waitUntil { begun().count == 2 }
        #expect(begun().map(\.url?.lastPathComponent) == ["2.mp4", "2.mp4"])
        await model.stop()
    }

    private struct SubtitledFilm {
        let model: TouchPlayerModel
        let item: AVPlayerItem
        /// The one text track, which the server takes its time over, and how a stream is opened.
        let subtitle, opening: GatedTransport
    }

    /// A film playing as HLS with its subtitle picked. `answer`: what the server says to that once it is let. `listed`: the
    /// stream's playlist, where a file stands in for it otherwise.
    private func subtitledFilm(
        answer status: Int, settings: UserDefaults, listed: PlaylistAsset? = nil
    ) async throws -> SubtitledFilm {
        let subtitles = zip(2..., ["English", "French", "Spanish"]).map {
            #"{"Type":"Subtitle","Index":\#($0),"Codec":"subrip","DisplayTitle":"\#($1) - SRT"}"#
        }
        let tracks = #""MediaStreams":[{"Type":"Video","Index":0,"Codec":"hevc"},{"Type":"Audio","Index":1,"Codec":"aac"},"#
            + subtitles.joined(separator: ",") + "]"
        let answer = Data(
            Self.converted.replacing(#""Container":"mkv""#, with: #""Container":"mkv",\#(tracks)"#)
                .replacing("VideoCodec=h264", with: "VideoCodec=h264&SubtitleStreamIndex=2&SubtitleMethod=Hls").utf8)
        let source = try #require(JSONDecoder().decode(PlaybackInfo.self, from: answer).mediaSources.first)
        let subtitle = GatedTransport(FakeTransport { request in
            let path = request.url?.path ?? ""
            return path.hasSuffix("PlaybackInfo") ? (200, answer) : (path.hasSuffix("/Stream.vtt") ? status : 200, Data())
        })
        subtitle.hold { $0.url?.path.hasSuffix("/Subtitles/2/Stream.vtt") == true }
        let opening = GatedTransport(subtitle)
        let item = try listed?.item() ?? AVPlayerItem(url: fixtureFile("subtitles.mp4"))
        let player = StillPlayer(playerItem: item)
        item.select(nil, in: try #require(try await item.asset.loadMediaSelectionGroup(for: .legible)))
        let client = JellyfinClient(baseURL: URL(string: "https://server.invalid")!,
            identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "t", userID: "u", transport: opening)
        var players = [player]
        let model = TouchPlayerModel(
            copy: PlayableCopy(serverID: "s", serverName: "Server", itemID: "movie", source: source),
            item: BaseItem(id: "movie", name: "The Long Voyage", serverID: "s", type: "Movie"), client: client, start: .resume(nil),
            prefs: Preferences(defaults: settings), sleep: { _ in try await Task.sleep(for: .seconds(3_600)) },
            makePlayer: { _ in players.popLast() ?? AVPlayer() }, makeMPV: nil)
        model.requestedTracks = (nil, 2)
        await model.start()
        player.land()
        await subtitle.untilHeld()
        return SubtitledFilm(model: model, item: item, subtitle: subtitle, opening: opening)
    }

    /// The server reads the whole film to take its subtitles out, and AVPlayer holds the picture for lines it was told to
    /// show: it is told once the server has them, and not at all about ones the server can't make.
    @Test(arguments: [true, false]) func aStreamsSubtitlesWaitForTheServerAndThePictureDoesnt(has: Bool) async throws {
        let film = try await subtitledFilm(answer: has ? 200 : 500, settings: defaults()), model = film.model
        let group = try #require(try await film.item.asset.loadMediaSelectionGroup(for: .legible))
        func shown() -> AVMediaSelectionOption? { film.item.currentMediaSelection.selectedMediaOption(in: group) }
        #expect(model.isPlaying && model.subtitleIndex == 2 && shown() == nil && model.notice == nil)
        film.subtitle.open()
        await waitUntil { has ? shown() != nil : model.subtitleIndex == nil }
        #expect(shown() == (has ? group.defaultOption : nil))
        #expect(model.notice == (has ? nil : SubtitleTrackMatch.unavailable))
        await model.stop()
    }

    /// Off, and the same subtitle on again, each opened a whole new stream, for seconds of a picture that stood still. The
    /// one playing lists it. While the next stream is on its way, that one is asked for anew, as before.
    @Test func aStreamsOwnSubtitleGoesOffAndOnInIt() async throws {
        let settings = try defaults()
        let prefs = Preferences(defaults: settings)
        prefs.subtitlesOn = true
        let film = try await subtitledFilm(answer: 200, settings: settings)
        let model = film.model
        let group = try #require(try await film.item.asset.loadMediaSelectionGroup(for: .legible))
        func shown() -> AVMediaSelectionOption? { film.item.currentMediaSelection.selectedMediaOption(in: group) }
        film.subtitle.open()
        await waitUntil { shown() != nil }
        film.opening.hold { $0.url?.path.hasSuffix("PlaybackInfo") == true }
        model.select(subtitle: nil)
        await waitUntil { shown() == nil }
        #expect(model.subtitleIndex == nil && !prefs.subtitlesOn)
        model.select(subtitle: 2)
        await waitUntil { shown() == group.defaultOption }
        #expect(model.subtitleIndex == 2 && prefs.subtitlesOn && film.opening.held == 0 && model.isPlaying)
        let picking = Task { await model.chooseQuality(.limit(4_000_000)) }
        await waitUntil { film.opening.held == 1 }
        model.select(subtitle: nil)
        await waitUntil { film.opening.held == 2 }
        film.opening.open()
        await picking.value
        await model.stop()
    }

    /// Another language too, when the stream's playlist names it. One it doesn't name needs a stream of its own.
    @Test func aSubtitleTheStreamListsNeedsNoNewOne() async throws {
        let listed = PlaylistAsset(subtitles: [("English - SRT", "en"), ("French - SRT", "fr")], asked: "English - SRT")
        let film = try await subtitledFilm(answer: 200, settings: defaults(), listed: listed)
        let model = film.model
        let group = try #require(try await film.item.asset.loadMediaSelectionGroup(for: .legible))
        func shown() -> String? { film.item.currentMediaSelection.selectedMediaOption(in: group)?.extendedLanguageTag }
        film.subtitle.open()
        await waitUntil { shown() == "en" }
        film.opening.hold { $0.url?.path.hasSuffix("PlaybackInfo") == true }
        model.select(subtitle: 3)
        await waitUntil { shown() == "fr" }
        #expect(model.subtitleIndex == 3 && film.opening.held == 0 && model.isPlaying)
        model.select(subtitle: 4)
        await waitUntil { film.opening.held == 1 }
        #expect(film.opening.held == 1)
        film.opening.open()
        await model.stop()
    }

    /// Refused while another quality loads, the subtitle was taken for turned off by the person, for every film to come.
    @Test func aSubtitleRefusedDuringASwitchIsNotSavedAsOff() async throws {
        let settings = try defaults(), prefs = Preferences(defaults: settings)
        prefs.subtitlesOn = true
        let film = try await subtitledFilm(answer: 500, settings: settings), model = film.model
        film.opening.hold { $0.url?.path.hasSuffix("PlaybackInfo") == true }
        let picking = Task { await model.chooseQuality(.limit(4_000_000)) }
        await film.opening.untilHeld()
        film.subtitle.open()
        await waitUntil { model.subtitleIndex == nil }
        film.opening.open()
        await picking.value
        #expect(model.checkedQuality == .limit(4_000_000) && model.subtitleIndex == nil && prefs.subtitlesOn)
        await model.stop()
    }

    /// A converted stream's lines come stamped 10 s late and are shown when they are due; a file's own are on time.
    @Test(arguments: [true, false]) func onlyAConvertedStreamsSubtitlesAreMoved(converts: Bool) async throws {
        let transport = server(converts ? Self.converted : Self.direct)
        let item = AVPlayerItem(url: try fixtureFile("subtitles.mp4"))
        let model = try model(transport, player: StillPlayer(playerItem: item))
        await model.start()
        if converts { await waitUntil { model.subtitles.serverShift != 0 } }
        #expect(model.subtitles.serverShift == (converts ? -10 : 0) && model.subtitleOffset == 0)
        #expect(transport.requests.contains { $0.url?.path.hasSuffix("master.m3u8") == true } == converts)
        let output = try #require(item.outputs.compactMap { $0 as? AVPlayerItemLegibleOutput }.first)
        func hand(_ line: String, at seconds: Double) {
            model.subtitles.legibleOutput(
                output, didOutputAttributedStrings: [NSAttributedString(string: line)], nativeSampleBuffers: [],
                forItemTime: CMTime(seconds: seconds, preferredTimescale: 600))
        }
        hand("On time", at: StillPlayer.clock)
        hand("Ten seconds on", at: StillPlayer.clock + 10)
        #expect(model.cues.map { String($0.text.characters) } == [converts ? "Ten seconds on" : "On time"])
        await model.stop()
    }

    /// A downloaded title's own subtitle file is drawn by the clock and the person's delay: no server stamped it. Not in
    /// Picture in Picture or over AirPlay, where the app can't draw.
    @Test func aDownloadedFilesOwnLinesKeepTheirTimes() throws {
        let subtitles = TextSubtitles()
        let item = AVPlayerItem(url: try fixtureFile("subtitles.mp4"))
        let player = StillPlayer(playerItem: item)
        subtitles.attach(to: item, of: player)
        subtitles.serverShift = -10
        subtitles.file = OfflineSubtitle.parse("1\n00:01:39,000 --> 00:01:41,000\nA line\n", format: "srt")
        func shown() -> [String] { subtitles.cues.map { String($0.text.characters) } }
        #expect(shown() == ["A line"])
        subtitles.offset = 5
        #expect(shown() == [])
        subtitles.offset = 0
        #expect(shown() == ["A line"])
        subtitles.pictureInPicture = true
        #expect(shown() == [])
    }

    /// Following the system again in the middle of a title changes the lines AVPlayer had handed over in the style that
    /// was chosen, up to a minute of them.
    @Test func followingTheSystemAgainChangesTheLinesOnTheirWay() throws {
        let subtitles = TextSubtitles()
        let item = AVPlayerItem(url: try fixtureFile("subtitles.mp4"))
        subtitles.style = SubtitleStyle(color: .magenta)
        subtitles.attach(to: item, of: StillPlayer(playerItem: item))
        let output = try #require(item.outputs.compactMap { $0 as? AVPlayerItemLegibleOutput }.first)
        let color = NSAttributedString.Key(kCMTextMarkupAttribute_ForegroundColorARGB as String)
        subtitles.legibleOutput(
            output, didOutputAttributedStrings: [NSAttributedString(string: "A line", attributes: [color: [1.0, 1, 0, 1]])],
            nativeSampleBuffers: [], forItemTime: CMTime(seconds: StillPlayer.clock, preferredTimescale: 600))
        #expect(subtitles.cues.map(\.color) == [[1, 1, 0, 1]])
        subtitles.style = nil
        #expect(subtitles.cues.map(\.color) == [[1] + SubtitleStyle.system().color.rgb])
        #expect(subtitles.cues.map { String($0.text.characters) } == ["A line"])
    }

    /// Segments the server stopped serving: AVPlayer pauses on the last frame and says only this.
    @Test func aStreamThatStopsMidwayIsOpenedAgain() async throws {
        let transport = server(Self.direct)
        let item = AVPlayerItem(url: try fixtureFile("subtitles.mp4"))
        let player = StillPlayer(playerItem: item)
        let model = try model(transport, player: player)
        await model.start()
        var landed = false
        model.onNowPlayingChange = { if $0 { landed = true } }
        player.land()
        await waitUntil { landed }
        #expect(opens(transport) == 1 && !model.recovering)
        // `StillPlayer` never says it plays.
        model.session.played = true
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: item)
        #expect(model.recovering)
        await waitUntil { opens(transport) == 2 }
        await waitUntil { player.currentItem !== item }
        #expect(model.avPlayer === player)
        await model.stop()
    }
}

/// Stands at one moment, plays nothing, and lands its opening seek when told.
private final class StillPlayer: AVPlayer {
    nonisolated static let clock = 100.0
    private nonisolated let landing = Mutex<(@Sendable (Bool) -> Void)?>(nil)
    override func currentTime() -> CMTime { CMTime(seconds: Self.clock, preferredTimescale: 600) }
    override func play() {}
    override var rate: Float {
        get { 0 }
        set {}
    }
    override func seek(
        to time: CMTime, toleranceBefore: CMTime, toleranceAfter: CMTime, completionHandler: @escaping @Sendable (Bool) -> Void
    ) { landing.withLock { $0 = completionHandler } }
    func land() { landing.withLock { $0 }?(true) }
}
