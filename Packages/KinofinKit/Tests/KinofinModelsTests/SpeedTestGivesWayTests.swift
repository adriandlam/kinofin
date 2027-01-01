import AVFoundation
import Foundation
import KinofinKit
import KinofinTestSupport
import Synchronization
import Testing

@testable import KinofinModels

/// AVPlayer judges the line while it opens a film, and had an MP4 begin over a second later at 10 Mbit/s with the
/// server's speed test beside it. Only mpv's films go by that test.
@MainActor @Suite struct SpeedTestGivesWayTests {
    private let speed = ServerSpeed()

    private func open(
        _ container: String, _ range: String = "SDR", over line: TestedLine, nightAudio: Bool = false,
        speed: ServerSpeed? = nil, listed: Int? = nil
    ) async throws -> (model: TouchPlayerModel, servers: [String: JellyfinClient]) {
        let speed = speed ?? self.speed
        line.film.withLock { $0 = (container, range) }
        let client = JellyfinClient(
            baseURL: URL(string: "https://jellyfin.invalid")!,
            identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "secret", transport: line)
        let defaults = testDefaults(suiteName: "gives-way-\(UUID())")!
        defaults.set(nightAudio, forKey: Preferences.Key.nightAudio.rawValue)
        let info = try JSONDecoder().decode(PlaybackInfo.self, from: line.answer(mpv: true))
        var source = try #require(info.mediaSources.first)
        source.bitrate = listed ?? source.bitrate
        let model = TouchPlayerModel(
            copy: PlayableCopy(serverID: "bristol", serverName: "Bristol", itemID: "i1", source: source),
            item: BaseItem(id: "i1", name: "Title", serverID: "bristol", type: "Movie"), client: client,
            start: .resume(nil), prefs: Preferences(defaults: defaults), makePlayer: { _ in AVPlayer() },
            makeMPV: { _ in FakeEngine(answers: true) })
        speed.path = "wifi"
        model.serverSpeed = speed
        await model.start()
        return (model, ["bristol": client])
    }

    /// Not once it has closed either: a page opened then shared the line with the test, it read 6 of 10 Mbit/s, and the
    /// next film came converted for nothing (measured on a Mac, 2026-12-27).
    @Test(arguments: [("mp4", "SDR"), ("mkv", "HDR")])
    func aFilmForAVPlayerIsNotTested(container: String, range: String) async throws {
        let line = TestedLine(runsOn: true)
        let (model, servers) = try await open(container, range, over: line)
        #expect(model.engineKind == .avPlayer)
        #expect(!speed.callOff("bristol", servers["bristol"]!), "nothing is being tested")
        await waitUntil { line.calledOff.withLock { $0 } == 1 }
        await model.stop()
        #expect(line.asked.withLock { $0 } == 1 && speed.rates(for: servers).isEmpty)

        line.runsOn.withLock { $0 = false }
        let (next, same) = try await open("mkv", over: line)
        #expect(next.engineKind == .mpv && !speed.rates(for: same).isEmpty, "the next film makes its own")
        await next.stop()
    }

    /// A subtitle only mpv draws, picked during the film: tested then, beside what loads already, the line would read low
    /// and the film come lighter.
    @Test func aFilmThatPlaysAsItIsGoesOnSoInMPV() async throws {
        let line = TestedLine(runsOn: true)
        let (model, servers) = try await open("mp4", over: line)
        await waitUntil { line.calledOff.withLock { $0 } == 1 }
        model.select(subtitle: 2)
        await waitUntil { model.engineKind == .mpv }
        #expect(model.method == .directPlay && line.asked.withLock { $0 } == 1)
        #expect(!speed.callOff("bristol", servers["bristol"]!), "nothing is being tested")
        await model.stop()
    }

    @Test func mpvsFilmIsTestedAsItOpens() async throws {
        let line = TestedLine()
        let (model, servers) = try await open("mkv", over: line)
        #expect(model.engineKind == .mpv && !speed.rates(for: servers).isEmpty)
        await model.stop()
        #expect(line.asked.withLock { $0 } == 1 && line.calledOff.withLock { $0 } == 0)
    }

    /// The line carried far more than the film needs when it was last tested: the film plays without a test, which it
    /// waited for, and so it does after a launch. One that steps down all the same has the next one tested. Where the
    /// server limits what it sends, such a film is the file as it is too, tested or not.
    @Test(arguments: [false, true]) func aFilmFarUnderTheLastReadingIsNotTested(isLimited: Bool) async throws {
        let line = TestedLine(isLimited: isLimited)
        let prefs = Preferences(defaults: testDefaults(suiteName: "last-reading-\(UUID())")!)
        // Each after a launch of its own.
        func play() async throws -> TouchPlayerModel {
            try await open("mkv", over: line, speed: ServerSpeed(prefs: prefs)).model
        }
        for _ in 1...2 {
            let model = try await play()
            #expect(model.method == .directPlay && line.asked.withLock { $0 } == 1)
            await model.stop()
        }
        let slow = try await play()
        let engine = try #require(slow.engine as? FakeEngine)
        engine.send(.time(700, duration: 3_000, buffered: 700))
        for state in [EngineState.waiting(nil), .playing, .waiting(nil)] { engine.send(.state(state)) }
        await waitUntil { slow.notice == TouchPlayerModel.lowered }
        await slow.stop()
        #expect(line.asked.withLock { $0 } == 1)
        let next = try await play()
        #expect(line.asked.withLock { $0 } == 2)
        await next.stop()
    }

    /// A light film isn't tested. One that was replaced by a larger file since its page was read is.
    @Test(arguments: [3_000_000, 8_000_000])
    func aFilmGoesByWhatItsServerSaysItWeighs(bitrate: Int) async throws {
        let line = TestedLine(bitrate: bitrate)
        let (model, _) = try await open("mkv", over: line, listed: 3_000_000)
        #expect(model.engineKind == .mpv && line.asked.withLock { $0 } == (bitrate > LinkSpeed.floor ? 1 : 0))
        await model.stop()
    }

    /// Asked about for mpv alone, a film the server fails over there was given up on. AVPlayer plays it repackaged.
    @Test func aFilmRefusedForMPVPlaysInAVPlayer() async throws {
        let (model, _) = try await open("mkv", over: TestedLine(refusesMPV: true))
        #expect(model.engineKind == .avPlayer && model.method != .directPlay && model.error == nil)
        await model.stop()
    }

    /// Night Audio is mpv's, so an MP4 goes by the test too.
    @Test func anMP4InMPVKeepsItsTest() async throws {
        let line = TestedLine(runsOn: true)
        let (model, servers) = try await open("mp4", over: line, nightAudio: true)
        #expect(model.engineKind == .mpv && line.asked.withLock { $0 } == 1 && line.calledOff.withLock { $0 } == 0)
        #expect(speed.callOff("bristol", servers["bristol"]!), "it is still under way")
        await model.stop()
    }

    /// Play is pressed and the phone put away: a test it slept through read a hundredth of the line, and the film came
    /// lighter for nothing.
    @Test func aTestThePhoneSleptThroughIsMadeAgain() async {
        let time = Mutex(ContinuousClock.now)
        let speed = ServerSpeed(now: { time.withLock { $0 } })
        let servers = [
            "bristol": JellyfinClient(
                baseURL: URL(string: "https://jellyfin.invalid")!,
                identity: ClientIdentity(deviceID: "p", deviceName: "Phone"), token: "secret", transport: TestedLine())
        ]
        speed.path = "wifi"
        speed.start(servers)
        time.withLock { $0 += .seconds(3600) }
        #expect(await speed.rates(for: servers, waitingUntil: .now + .seconds(30)).isEmpty)
        speed.start(servers)
        #expect(await !speed.rates(for: servers, waitingUntil: .now + .seconds(30)).isEmpty)
    }
}

/// A film's server. Its speed test is over at once or, with `runsOn`, only when it is called off: how the film plays is
/// then said with the test under way.
private final class TestedLine: BitrateTestTransport {
    let film = Mutex((container: "mp4", range: "SDR"))
    let runsOn: Mutex<Bool>
    let asked = Mutex(0)
    let calledOff = Mutex(0)

    /// Its server sends no film as it is over the internet.
    let isLimited: Bool
    /// It fails over what is asked for mpv.
    let refusesMPV: Bool
    let bitrate: Int

    init(runsOn: Bool = false, isLimited: Bool = false, refusesMPV: Bool = false, bitrate: Int = 8_000_000) {
        self.runsOn = Mutex(runsOn)
        (self.isLimited, self.refusesMPV, self.bitrate) = (isLimited, refusesMPV, bitrate)
    }

    /// mpv gets the file; AVPlayer too, if it is an MP4 and the subtitle isn't on.
    func answer(mpv: Bool, subtitle: Bool = false) -> Data {
        let film = film.withLock { $0 }
        let unplayed = subtitle ? "SubtitleCodecNotSupported" : "ContainerNotSupported"
        let reason = isLimited ? "ContainerBitrateExceedsLimit" : unplayed
        return Data(
            #"""
            {"MediaSources":[{"Id":"m1","Container":"\#(film.container)","Bitrate":\#(bitrate),
            "SupportsDirectPlay":\#(!isLimited && (mpv || film.container == "mp4" && !subtitle)),
            "TranscodingUrl":"/Videos/m1/master.m3u8?TranscodeReasons=\#(reason)",
            "MediaStreams":[{"Type":"Video","Index":0,"Codec":"hevc","VideoRange":"\#(film.range)"},
            {"Type":"Audio","Index":1,"Codec":"aac"},
            {"Type":"Subtitle","Index":2,"Codec":"ass","IsExternal":true}]}],"PlaySessionId":"p"}
            """#.utf8)
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        while runsOn.withLock({ $0 }), asked.withLock({ $0 }) == 0 { await Task.yield() }
        let said = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        let known = Fixture.isPlaybackInfo(request)
        // Only mpv's profile takes the subtitles inside a file.
        let mpv = said.contains("Embed")
        let status = !known ? 204 : refusesMPV && mpv ? 500 : 200
        return (
            known ? answer(mpv: mpv, subtitle: said.contains(#""SubtitleStreamIndex":2"#)) : Data(),
            HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        )
    }

    func bitrateTestChunks(_ request: URLRequest) -> AsyncThrowingStream<Int, any Error> {
        asked.withLock { $0 += 1 }
        return AsyncThrowingStream { continuation in
            continuation.onTermination = { [weak self] in
                if case .cancelled = $0 { self?.calledOff.withLock { $0 += 1 } }
            }
            guard !runsOn.withLock({ $0 }) else { return }
            continuation.yield(2_000_000)
            continuation.finish()
        }
    }
}
