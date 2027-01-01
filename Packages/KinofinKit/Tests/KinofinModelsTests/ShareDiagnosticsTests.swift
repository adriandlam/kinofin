import AVFoundation
import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// Share Diagnostics beside Try Again, and what the report then says. The Mac's card is in `KinofinUITests`.
@MainActor @Suite struct ShareDiagnosticsTests {
    private let secret = "bristol.example.com"

    private func prefs() -> Preferences {
        Preferences(defaults: testDefaults(suiteName: "share-diagnostics-\(UUID())")!)
    }
    private func client(_ transport: any HTTPTransport) -> JellyfinClient {
        JellyfinClient(
            baseURL: URL(string: "https://\(secret)")!, identity: ClientIdentity(deviceID: "p", deviceName: "Phone"),
            token: "t0ken",
            userID: "u", transport: transport)
    }
    private func film(_ id: String, on server: String) -> BaseItem {
        var item = BaseItem(id: id, name: "The Long Voyage", serverID: server, type: "Movie")
        item.mediaSources = [
            MediaSource(
                id: id, container: "mkv", supportsDirectPlay: true,
                mediaStreams: [
                    MediaStream(type: "Video", index: 0, codec: "hevc"),
                    MediaStream(type: "Audio", index: 1, codec: "truehd"),
                ])
        ]
        return item
    }
    private func title(_ copies: [(id: String, server: String)]) -> MergedItem {
        MergedItem(
            id: copies[0].id, copies: copies.map { ItemCopy(serverID: $0.server, item: film($0.id, on: $0.server)) })
    }
    private func report(_ prefs: Preferences) -> String {
        DiagnosticsReport.text(
            app: "Kinofin", system: "iOS", servers: [], play: DiagnosticsReport.lastPlay(in: prefs.defaults), errors: []
        )
    }

    // MARK: When it is offered

    @Test func onlyTheSameThingFailingAgainOffersIt() {
        var failures = RepeatedFailure()
        func offers(_ names: Set<String>) -> Bool { failures.failed(names) }
        #expect(!offers(["bristol/a", "leeds/b"]), "the first time, there is one thing to do")
        #expect(offers(["leeds/b"]), "trying again ended on the other server's copy")
        #expect(offers(["leeds/b"]), "and every time after")
        #expect(!offers(["leeds/c"]), "another title")
        #expect(offers(["leeds/b"]), "which changes nothing for this one")
        failures.worked()
        #expect(!offers(["leeds/b"]), "something played in between")
        #expect(!offers([]) && !offers([]), "nothing is never the same thing")
    }

    /// Seconds that really played: neither a seek nor a clock standing still is one.
    @Test func aTitleHasPlayedAfterTenSecondsOfIt() {
        let session = PlaybackSession(prefs: prefs(), sleep: { _ in })
        var time = 1_200.0
        var told = 0
        session.position = { (time, 3_000) }
        session.onPlayed = { told += 1 }
        func play(_ seconds: Double) {
            for _ in 0..<Int(seconds * 4) {
                time += 0.25
                session.tick(held: false, speed: 1)
            }
        }
        session.tick(held: false, speed: 1)
        play(9)
        for to in [2_400.0, 600, 630, 630] {
            time = to
            session.tick(held: false, speed: 1)
        }
        #expect(told == 0)
        play(1)
        #expect(told == 1)
        play(30)
        #expect(told == 1, "once")
    }

    /// The player gives up, Try Again opens another that gives up as well: only then. The server that has the title
    /// says it can't play it, as in `tryAgainOpensTheTitleWhereItStopped`.
    @Test func theAlertOffersItOnceTryingAgainFailedToo() async throws {
        let prefs = prefs()
        let full = try JSONEncoder().encode(film("a", on: "bristol"))
        let server = SignedInServer(
            id: "bristol", name: "Bristol",
            client: client(FakeTransport { $0.httpMethod == "GET" ? (200, full) : (500, Data()) }))
        let playback = TouchPlayback()
        func play(_ title: MergedItem) async {
            await playback.play(
                title, explicit: nil, start: .resume(nil), servers: [server], down: [],
                display: DisplayCapabilities(supportsHDR: false, maxHeight: 1080), prefs: prefs)
        }
        func fail() async throws {
            let player = try #require(playback.player)
            await player.start()
            playback.gaveUp(try #require(player.error))
            await playback.close()
        }
        func tryAgain() async throws {
            let (retry, failed) = (try #require(playback.retry), playback.player)
            playback.problem = nil
            #expect(!playback.offersDiagnostics)
            retry()
            await waitUntil { playback.player != nil && playback.player !== failed }
        }
        let film = title([("a", "bristol")])
        await play(film)
        try await fail()
        #expect(playback.retry != nil && !playback.offersDiagnostics)
        try await tryAgain()
        try await fail()
        #expect(playback.retry != nil && playback.offersDiagnostics)

        // It played after all, and stops later: that is a first failure again.
        try await tryAgain()
        let player = try #require(playback.player)
        for second in 0...10 {
            player.freeze(
                time: Double(second), duration: 3_000, buffered: 60, chapters: [], playing: true, stops: false)
            player.session.tick(held: false, speed: 1)
        }
        try await fail()
        #expect(playback.retry != nil && !playback.offersDiagnostics)
    }

    /// No player at all, because its server gives no answer. Without Try Again there is no Share Diagnostics either.
    @Test func aTitleThatNeverGotAPlayerOffersItTheSameWay() async {
        let prefs = prefs()
        let playback = TouchPlayback()
        var canRetry = true
        playback.whyItCantPlay = { _ in ("Can’t reach Bristol.", canRetry) }
        func play(_ title: MergedItem) async {
            await playback.play(
                title, explicit: nil, start: .resume(nil), servers: [], down: [],
                display: DisplayCapabilities(supportsHDR: false, maxHeight: 1080), prefs: prefs)
        }
        await play(title([("a", "bristol")]))
        #expect(playback.retry != nil && !playback.offersDiagnostics)
        await play(title([("b", "leeds"), ("a", "bristol")]))
        #expect(playback.retry != nil && playback.offersDiagnostics)
        await play(title([("c", "bristol")]))
        #expect(playback.retry != nil && !playback.offersDiagnostics)
        canRetry = false
        await play(title([("c", "bristol")]))
        #expect(playback.problem != nil && playback.retry == nil && !playback.offersDiagnostics)
        // Not the title that played before it.
        #expect(report(prefs).contains("Playback: Starting, from minute 0\nFailed: no copy to play\n"))
    }

    /// Another title fails while the share sheet is up, in the same words: closing the sheet leaves that one's alert,
    /// and its Try Again.
    @Test func sharingEndsOnlyWhatWasShared() async {
        let prefs = prefs()
        let playback = TouchPlayback()
        playback.whyItCantPlay = { _ in ("Can’t reach Bristol.", true) }
        func fail(_ id: String) async -> Int {
            await playback.play(
                title([(id, "bristol")]), explicit: nil, start: .resume(nil), servers: [], down: [],
                display: DisplayCapabilities(supportsHDR: false, maxHeight: 1080), prefs: prefs)
            return playback.problems
        }
        let (shared, next) = (await fail("a"), await fail("b"))
        playback.finish(shared)
        #expect(playback.problem != nil && playback.retry != nil)
        playback.finish(next)
        #expect(playback.problem == nil && playback.retry == nil)
    }

    /// Another title is sent here, or started by Siri, while the alert is up: it plays, instead of waiting behind it.
    @Test func aNewPlayEndsTheLastProblem() async {
        let playback = TouchPlayback()
        await playback.play(
            title([("a", "bristol")]), explicit: nil, start: .resume(nil), servers: [], down: [],
            display: DisplayCapabilities(supportsHDR: false, maxHeight: 1080), prefs: prefs())
        #expect(playback.problem != nil)
        playback.open(title([("b", "bristol")]), finding: { [] }, play: { _, _ in })
        #expect(playback.problem == nil && playback.preparing != nil)
    }

    /// Somebody else uses the app now: the last person's failure is neither waiting for them nor their first.
    @Test func theNextPersonStartsWithoutTheLastOnesFailure() async {
        let prefs = prefs()
        let playback = TouchPlayback()
        playback.whyItCantPlay = { _ in ("Can’t reach Bristol.", true) }
        func play() async {
            await playback.play(
                title([("a", "bristol")]), explicit: nil, start: .resume(nil), servers: [], down: [],
                display: DisplayCapabilities(supportsHDR: false, maxHeight: 1080), prefs: prefs)
        }
        await play()
        await playback.forget()
        #expect(playback.problem == nil && playback.retry == nil)
        await play()
        #expect(playback.retry != nil && !playback.offersDiagnostics)
    }

    // MARK: What the report says

    /// AVPlayer's error and what lies beneath it by domain and number: their own words name the file and its server.
    @Test func anErrorIsReportedByDomainAndNumber() {
        func error(_ domain: String, _ code: Int, beneath: NSError? = nil) -> NSError {
            var info: [String: Any] = [
                NSLocalizedDescriptionKey: "https://\(secret)/Videos/The Long Voyage.mkv?api_key=t0ken"
            ]
            info[NSUnderlyingErrorKey] = beneath
            return NSError(domain: domain, code: code, userInfo: info)
        }
        let failed = error(
            AVFoundationErrorDomain, -11_800,
            beneath: error(NSOSStatusErrorDomain, -12_938, beneath: error(NSURLErrorDomain, -1_004)))
        #expect(
            PlaybackFailure.facts(failed)
                == "AVFoundationErrorDomain -11800, NSOSStatusErrorDomain -12938, NSURLErrorDomain -1004")
        #expect(PlaybackFailure.facts(JellyfinError.server(status: 500)) == "JellyfinError.server(status: 500)")
        #expect(PlaybackFailure.facts(JellyfinError.unreachable) == "JellyfinError.unreachable")
    }

    /// A title the server wouldn't start has no stream to describe: the report says what is known of its file and why,
    /// not how the title before it played. Nothing in it says which title or whose server.
    @Test func aTitleThatNeverOpenedIsInTheReport() async throws {
        let prefs = prefs()
        DiagnosticsReport.note(
            LastPlayback(engine: .mpv, method: .directPlay, video: "av1", minute: 12), in: prefs.defaults)
        let item = film("a", on: "bristol")
        let copy = PlayableCopy(
            serverID: "bristol", serverName: "Bristol", itemID: "a", source: try #require(item.mediaSources?.first))
        let model = TouchPlayerModel(
            copy: copy, item: item, client: client(Fixture.playbackServer(.fails)),
            start: .exact(62 * 60 * PlaybackClock.tick), prefs: prefs,
            makePlayer: { _ in AVPlayer() })
        await model.start()
        #expect(model.error != nil)
        let text = report(prefs)
        #expect(
            text.contains(
                "Playback: Starting, mkv, hevc, truehd, from minute 62\nFailed: JellyfinError.server(status: 500)\n"))
        for word in ["bristol", "Bristol", "Voyage", "t0ken"] { #expect(!text.contains(word)) }
        await model.stop()
    }

    /// One that opened keeps how, with the engine's reason beside it, whichever engine it was.
    @Test func aStreamThatGaveUpSaysWhyBesideHowItPlayed() async throws {
        let prefs = prefs()
        let item = film("a", on: "bristol")
        let copy = PlayableCopy(
            serverID: "bristol", serverName: "Bristol", itemID: "a", source: try #require(item.mediaSources?.first))
        let reporter = PlaybackReporter(
            client: client(FakeTransport { _ in (204, Data()) }), copy: copy, item: item,
            session: PlaybackSession(prefs: prefs, sleep: { _ in }), defaults: prefs.defaults)
        reporter.state = {
            .init(position: 0, playing: true, volume: 1, muted: false, tracks: TrackChoice(audio: 1, subtitle: nil))
        }
        let decision = PlaybackDecision.localFile(URL(filePath: "/nowhere.mkv"))
        reporter.begin(
            session: "one", decision: decision, engine: .mpv, streams: copy.source.mediaStreams, position: 0,
            playing: true)
        #expect(!report(prefs).contains("Failed"))
        reporter.noteFailed("mpv -13, loading failed", limit: nil)
        #expect(
            report(prefs).contains(
                "Playback: Direct Play, mpv, mkv, hevc, truehd, from minute 0\nFailed: mpv -13, loading failed\n"))
        // A stream that only stopped coming gives no reason. That it failed is still worth knowing.
        reporter.noteFailed(nil, limit: nil)
        #expect(report(prefs).contains("\nFailed: no error given\n"))
        reporter.begin(
            session: "two", decision: decision, engine: .mpv, streams: copy.source.mediaStreams, position: 0,
            playing: true)
        #expect(!report(prefs).contains("Failed"), "the next stream plays")
    }

    /// For a film kept as a folder the server sends whatever follows the last full stop of its name.
    @Test func onlyAContainerIsReportedAsOne() {
        func container(_ sent: String?) -> String? {
            LastPlayback(container: sent, streams: [], audio: nil, subtitle: nil, ticks: 0).container
        }
        for real in ["mkv", "MKV", "mov,mp4,m4a,3gp,3g2,mj2", "mpegts", "iso"] { #expect(container(real) == real) }
        for name in [" Strangelove (1964)", "Strangelove", "mkv,Strangelove", "", ","] {
            #expect(container(name) == nil)
        }
        #expect(container(nil) == nil)
    }

    /// The report ends with the log's last errors. A player that gives up names neither the title nor its server there,
    /// and a file that can't be read or saved not whose it is: the queue for Trakt has the account in its name.
    @Test func theLogNamesNothingEither() async throws {
        let name = UUID().uuidString
        let prefs = prefs()
        let item = film("a", on: "bristol")
        let model = TouchPlayerModel(
            copy: PlayableCopy(
                serverID: "bristol", serverName: "Bristol", itemID: "a",
                source: try #require(item.mediaSources?.first)),
            item: item, client: client(Fixture.playbackServer(.direct)), start: .resume(nil), prefs: prefs,
            sleep: { _ in try await Task.sleep(for: .seconds(3_600)) },
            makePlayer: { _ in AVPlayer(playerItem: FailedItem(named: name)) }, makeMPV: nil)
        await model.start()
        await waitUntil { model.error != nil }
        await model.stop()

        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let account = Data(name.utf8).base64EncodedString()
        let queue = folder.appending(path: "trakt-stops-\(account).json")
        try Data("[1,".utf8).write(to: queue)
        #expect(JSONFile<[Int]>(queue).load() == nil)
        try Data().write(to: queue)
        #expect(!JSONFile<[Int]>(queue.appending(path: "trakt-stops-\(account).json")).save([1]))

        let log = DiagnosticsReport.recentErrors(limit: .max)
        for line in ["player: The stream failed at 0.000000 s: ", "json-file: Set aside", "json-file: Couldn't save"] {
            #expect(log.contains { $0.contains(line) })
        }
        #expect(!log.contains { $0.contains(name) || $0.contains(account) })
    }

    /// All the way on the phone: AVPlayer can't open the file, the player gives up, and the report has AVPlayer's
    /// numbers.
    @Test func aFileAVPlayerCantOpenSaysWhy() async throws {
        let prefs = prefs()
        let item = film("a", on: "bristol")
        let source = try #require(item.mediaSources?.first)
        let model = TouchPlayerModel(
            copy: PlayableCopy(serverID: "bristol", serverName: "Bristol", itemID: "a", source: source), item: item,
            client: client(Fixture.playbackServer(.direct)), start: .resume(nil), prefs: prefs,
            sleep: { _ in try await Task.sleep(for: .seconds(3_600)) },
            makePlayer: { _ in AVPlayer(url: URL(filePath: "/The Long Voyage \(UUID()).mp4")) }, makeMPV: nil)
        await model.start()
        await waitUntil { model.error != nil }
        let play = try #require(DiagnosticsReport.lastPlay(in: prefs.defaults))
        #expect(play.engine == .avPlayer && play.method == .directPlay && play.container == "mkv")
        let why = try #require(play.failure)
        #expect(why.contains("ErrorDomain -") && !why.contains("Voyage"), "\(why)")
        await model.stop()
    }
}

/// AVPlayer's item once its file has failed, with an error whose own words name the file.
private final class FailedItem: AVPlayerItem {
    private let words: String

    init(named name: String) {
        words = "Couldn’t open https://bristol.example.com/Videos/\(name).mkv"
        super.init(asset: AVURLAsset(url: URL(filePath: "/nowhere.mp4")), automaticallyLoadedAssetKeys: nil)
    }

    override var error: (any Error)? {
        NSError(domain: AVFoundationErrorDomain, code: -11_800, userInfo: [NSLocalizedDescriptionKey: words])
    }
}
