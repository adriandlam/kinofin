import Foundation
import Libavcodec
import Metal
import KinofinKit
import KinofinTestSupport
import KinofinModels
import QuartzCore
import Testing
import VideoToolbox

@testable import KinofinMPV

// Headless: no picture, no sound. Each plays the ten-minute subtitles.mp4 fixture by file URL.

@MainActor func engine(_ media: MPVMedia? = nil, video: Bool = false) throws -> (MPVEngine, Recorder) {
    let engine = MPVEngine(
        try media ?? MPVMedia(url: fixtureFile("subtitles.mp4")), video: video, isMetered: { false })
    let recorder = Recorder()
    engine.onEvent = { recorder.events.append($0) }
    return (engine, recorder)
}

@MainActor final class Recorder {
    var events: [EngineEvent] = []
}

/// iOS has no trust store gnutls can read: without this file mpv refuses every https stream there.
@Test func rootCertificatesShip() throws {
    let roots = try #require(MPVEngine.roots)
    #expect(try String(contentsOfFile: roots, encoding: .utf8).contains("ISRG Root X1"))
}

// gnutls, by name: Swift can't import its headers, as one of them is C++.
private struct Key { var bytes: UnsafeMutablePointer<UInt8>?, count: UInt32 }
@_silgen_name("gnutls_cipher_self_test") private func cipherTest(_ flags: UInt32, _ cipher: Int32) -> Int32
@_silgen_name("gnutls_mac_self_test") private func macTest(_ flags: UInt32, _ mac: Int32) -> Int32
@_silgen_name("gnutls_cipher_init") private func makeCipher(
    _ cipher: UnsafeMutablePointer<OpaquePointer?>, _ kind: Int32, _ key: UnsafePointer<Key>,
    _ start: UnsafePointer<Key>
) -> Int32
@_silgen_name("gnutls_cipher_encrypt") private func encrypt(
    _ cipher: OpaquePointer?, _ bytes: UnsafeMutablePointer<UInt8>, _ count: Int
) -> Int32
@_silgen_name("gnutls_cipher_deinit") private func endCipher(_ cipher: OpaquePointer?)

/// https is decrypted by the chip and not in plain C, and rightly: gnutls's own known answers, for AES-128 and AES-256
/// in GCM and CBC and for SHA-1, SHA-256 and SHA-384. In C a MB takes 20 ms of processor on a fast core of a Mac and 70 on
/// a slow one, the chip 0.7 and 3.
@Test func httpsIsReadWithTheChipsOwnCode() throws {
    _ = MPVEngine.chipsCrypto
    for cipher: Int32 in [10, 11, 4, 5] { #expect(cipherTest(0, cipher) == 0) }
    for mac: Int32 in [3, 6, 7] { #expect(macTest(0, mac) == 0) }

    var secret = [UInt8](repeating: 7, count: 32)
    var film = [UInt8](repeating: 3, count: 1 << 20)
    var cipher: OpaquePointer?
    let made = secret.withUnsafeMutableBufferPointer { bytes in
        var (key, start) = (Key(bytes: bytes.baseAddress, count: 32), Key(bytes: bytes.baseAddress, count: 12))
        return makeCipher(&cipher, 11, &key, &start)
    }
    try #require(made == 0)
    defer { endCipher(cipher) }
    let quickest = (0..<5).map { _ in
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        #expect(encrypt(cipher, &film, film.count) == 0)
        return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start
    }.min()!
    #expect(quickest < 10_000_000)
}

@MainActor @Test func startsPausedThenLandsAtStart() async throws {
    let (engine, recorder) = try engine()
    defer { engine.close() }
    engine.start(at: 30)
    await waitUntil { recorder.events.contains(.landed) }
    #expect(abs((engine.currentTime ?? 0) - 30) < 0.5)
    #expect(!recorder.events.contains(.state(.playing)))
    engine.play()
    await waitUntil { recorder.events.contains(.state(.playing)) }
}

/// `hdr10.mkv` has keyframes at 0 and 2 s, `subtitles.mp4` in ten minutes only at 0: there the place counts after all.
@MainActor @Test(arguments: [("hdr10.mkv", 3.0, 2.0), ("subtitles.mp4", 9, 0), ("subtitles.mp4", 300, 300)])
func aResumedTitleOpensOnTheKeyframeBefore(file: String, place: Double, lands: Double) async throws {
    var media = MPVMedia(url: try fixtureFile(file))
    media.onKeyframe = true
    let (engine, recorder) = try engine(media)
    defer { engine.close() }
    engine.start(at: place)
    await waitUntil { recorder.events.contains(.landed) }
    #expect(abs(try #require(engine.currentTime) - lands) < 0.1)
    #expect(recorder.events.count { $0 == .landed } == 1)
    engine.seek(to: lands + 1)
    await waitUntil { recorder.events.contains(.jumped) }
    #expect(abs(try #require(engine.currentTime) - lands - 1) < 0.1)
}

/// The same for a jump on the timeline.
@MainActor @Test(arguments: [("hdr10.mkv", 3.0, 2.0), ("subtitles.mp4", 9, 0), ("subtitles.mp4", 300, 300)])
func aJumpOnTheTimelineEndsOnTheKeyframeBefore(file: String, place: Double, lands: Double) async throws {
    let (engine, recorder) = try engine(MPVMedia(url: fixtureFile(file)))
    defer { engine.close() }
    engine.start(at: 0)
    await waitUntil { recorder.events.contains(.landed) }
    engine.seek(near: place)
    await waitUntil { recorder.events.contains(.jumped) }
    #expect(abs(try #require(engine.currentTime) - lands) < 0.1)
    #expect(recorder.events.count { $0 == .jumped } == 1)
}

/// Sought while it opens, it lands where it was sought to.
@MainActor @Test func aSeekWhileAResumedTitleOpensWins() async throws {
    var media = MPVMedia(url: try fixtureFile("subtitles.mp4"))
    media.onKeyframe = true
    let (engine, recorder) = try engine(media)
    defer { engine.close() }
    engine.start(at: 300)
    engine.seek(to: 60)
    await waitUntil { recorder.events.contains(.landed) }
    #expect(abs(try #require(engine.currentTime) - 60) < 0.5)
}

@MainActor @Test func seekReportsJump() async throws {
    let (engine, recorder) = try engine()
    defer { engine.close() }
    engine.start(at: 0)
    await waitUntil { recorder.events.contains(.landed) }
    engine.seek(to: 90)
    await waitUntil { recorder.events.contains(.jumped) }
    #expect(abs((engine.currentTime ?? 0) - 90) < 0.5)
}

/// A chapter or the timeline touched while the title still opens. mpv refuses that seek, and the film started where it
/// would have.
@MainActor @Test func aSeekMadeWhileATitleOpensIsWhereItLands() async throws {
    let (engine, recorder) = try engine()
    defer { engine.close() }
    engine.start(at: 0)
    engine.seek(to: 90)
    await waitUntil { recorder.events.contains(.landed) }
    #expect(abs((engine.currentTime ?? 0) - 90) < 0.5)
    #expect(!recorder.events.contains(.jumped))
}

@MainActor @Test func endIsReported() async throws {
    let (engine, recorder) = try engine()
    defer { engine.close() }
    engine.start(at: 598)
    await waitUntil { recorder.events.contains(.landed) }
    engine.play()
    await waitUntil { recorder.events.contains(.ended) }
}

/// A file that failed is paused, as AVPlayer's is: mpv went on saying that it plays.
@MainActor @Test func badURLFails() async throws {
    let (engine, recorder) = try engine(MPVMedia(url: URL(filePath: "/nonexistent.mkv")))
    defer { engine.close() }
    engine.start(at: 0)
    engine.play()
    await waitUntil { recorder.events.contains(.failed) }
    #expect(engine.failure == "mpv -13, loading failed" && engine.property("pause") == "yes")
}

/// The next stream in the same engine has no clock until it lands: the old one's passed for its landing.
@MainActor @Test func theNextStreamHasNoClockUntilItLands() async throws {
    let (engine, recorder) = try engine()
    defer { engine.close() }
    engine.start(at: 30)
    await waitUntil { recorder.events.contains(.landed) }
    recorder.events = []
    engine.replace(with: try fixtureFile("subtitles.mp4"), at: 60)
    #expect(engine.currentTime == nil)
    await waitUntil { recorder.events.contains(.landed) }
    #expect(abs((engine.currentTime ?? 0) - 60) < 0.5)
}

@MainActor @Test func delaysAndRateReachMPV() async throws {
    let (engine, _) = try engine()
    defer { engine.close() }
    engine.setDelays(audio: 0.25, subtitle: -0.5)
    engine.rate = 1.5
    engine.volume = 0.4
    #expect(engine.property("audio-delay") == "0.250000")
    #expect(engine.property("sub-delay") == "-0.500000")
    #expect(engine.property("speed") == "1.500000")
    #expect(engine.property("volume") == "40.000000")
}

@MainActor @Test func sidecarIsAddedAndSelectable() async throws {
    let sidecar = try fixtureFile("sidecar.ass")
    let (engine, recorder) = try engine(MPVMedia(url: try fixtureFile("subtitles.mp4"), sidecars: [9: sidecar]))
    defer { engine.close() }
    engine.start(at: 0)
    await waitUntil { recorder.events.contains(.landed) }
    #expect(await engine.selectInPlace(audio: nil, subtitle: 9, streams: [], changed: ["Subtitle"]))
    let tracks = try JSONDecoder().decode([MPVTrack].self, from: Data((engine.property("track-list") ?? "").utf8))
    let names = [sidecar.path, sidecar.absoluteString]
    let external = try #require(tracks.first { $0.externalFilename.map(names.contains) ?? false })
    #expect(engine.property("sid") == String(external.id))
}

/// A pick during play: the file is added without being shown, then selected, with the delay already set. Once each.
@MainActor @Test func aSubtitleAddedDuringPlayIsSelectable() async throws {
    let (engine, recorder) = try engine()
    defer { engine.close() }
    engine.setDelays(audio: 0, subtitle: 0.5)
    engine.start(at: 0)
    await waitUntil { recorder.events.contains(.landed) }
    engine.play()
    let file = try fixtureFile("sidecar.ass"), before = engine.property("sid")
    async let first = engine.addSubtitle(9, from: file)
    async let second = engine.addSubtitle(9, from: file)
    #expect(await first)
    #expect(await second)
    #expect(await engine.addSubtitle(9, from: file))
    #expect(engine.property("sid") == before)
    #expect(await engine.selectInPlace(audio: nil, subtitle: 9, streams: [], changed: ["Subtitle"]))
    let tracks = try JSONDecoder().decode([MPVTrack].self, from: Data((engine.property("track-list") ?? "").utf8))
    let added = tracks.filter { $0.externalFilename == file.path }
    #expect(added.count == 1 && engine.property("sid") == added.first.map { String($0.id) })
    #expect(engine.property("sub-delay") == "0.500000")
    #expect(!recorder.events.contains(.jumped))
}

@MainActor @Test func aSubtitleThatCantLoadSaysSo() async throws {
    let (engine, recorder) = try engine()
    defer { engine.close() }
    engine.start(at: 0)
    await waitUntil { recorder.events.contains(.landed) }
    #expect(!(await engine.addSubtitle(9, from: URL(filePath: "/nonexistent.srt"))))
    #expect(!(await engine.selectInPlace(audio: nil, subtitle: 9, streams: [], changed: ["Subtitle"])))
    #expect(engine.property("sid") == "no")
    // Closed while one loads: whoever waits is let go.
    async let waiting = engine.addSubtitle(10, from: try fixtureFile("sidecar.ass"))
    await Task.yield()
    engine.close()
    _ = try await waiting
}

@MainActor @Test func mismatchedAudioIndicesSwitchAndAFailedChoiceKeepsTheCurrentTrack() async throws {
    let (engine, recorder) = try engine(MPVMedia(url: try fixtureFile("mpv-audio-switch.mkv")))
    defer { engine.close() }
    engine.start(at: 0)
    await waitUntil { recorder.events.contains(.landed) }
    let streams = [
        MediaStream(type: "Audio", index: 6, language: "por"),
        MediaStream(type: "Audio", index: 9, language: "eng"),
        MediaStream(type: "Audio", index: 12, language: "fra"),
    ]
    #expect(engine.property("aid") == "1")
    #expect(await engine.selectInPlace(audio: 9, subtitle: nil, streams: streams, changed: ["Audio"]))
    #expect(engine.property("aid") == "2")
    #expect(!(await engine.selectInPlace(audio: 12, subtitle: nil, streams: streams, changed: ["Audio"])))
    #expect(engine.property("aid") == "2")
}

/// The tracks it opens with are chosen before anything is read. Chosen once it has landed, mpv read all of it again.
@MainActor @Test func aFilmOpensWithThePickedTracks() async throws {
    let streams = [
        MediaStream(type: "Audio", index: 6, language: "por"), MediaStream(type: "Audio", index: 9, language: "eng"),
    ]
    var film = MPVMedia(url: try fixtureFile("mpv-audio-switch.mkv"))
    // 12: not in the file. mpv's own choice plays, and the player says that there is no such sound.
    for (audio, plays) in [(9, "2"), (12, "1")] {
        film.picked = (audio, nil, streams)
        let (engine, recorder) = try engine(film)
        defer { engine.close() }
        engine.start(at: 0)
        await waitUntil { recorder.events.contains(.landed) }
        #expect(engine.property("aid") == plays)
        // Changed since, a new address for the film opens with that one.
        #expect(await engine.selectInPlace(audio: 6, subtitle: nil, streams: streams, changed: ["Audio"]))
        recorder.events = []
        engine.replace(with: film.url, at: 0)
        await waitUntil { recorder.events.contains(.landed) }
        #expect(engine.property("aid") == "1")
    }
    var texts = MPVMedia(url: try fixtureFile("subtitles.mp4"))
    texts.picked = (nil, 2, [MediaStream(type: "Subtitle", index: 1), MediaStream(type: "Subtitle", index: 2)])
    let (engine, recorder) = try engine(texts)
    defer { engine.close() }
    engine.start(at: 0)
    await waitUntil { recorder.events.contains(.landed) }
    #expect(engine.property("sid") == "2")
}

/// Closed while it chooses them: mpv is gone, and its hook isn't answered.
@MainActor @Test func closedWhileItsTracksAreChosen() async throws {
    var film = MPVMedia(url: try fixtureFile("mpv-audio-switch.mkv"))
    film.picked = (9, nil, [])
    for _ in 0..<20 {
        let (engine, _) = try engine(film)
        engine.start(at: 0)
        await waitUntil { engine.property("track-list/count") != "0" }
        engine.close()
    }
}

@MainActor @Test func styleReachesMPV() async throws {
    let (engine, _) = try engine()
    defer { engine.close() }
    engine.setSubtitleStyle(SubtitleStyle(size: .large))
    #expect(engine.property("sub-font-size") == "53.000000")
}

@MainActor @Test func closeWhileOpeningIsQuiet() async throws {
    let (engine, recorder) = try engine()
    engine.start(at: 0)
    engine.close()
    let heard = recorder.events.count
    try await Task.sleep(for: .seconds(1))
    #expect(recorder.events.count == heard)
    // Calls after close reach nothing.
    engine.play()
    engine.seek(to: 10)
    #expect(engine.property("pause") == nil)
}

/// load-scripts=no leaves mpv's built-in Lua scripts running (LuaJIT under hardened runtime; ytdl_hook would hand a
/// failed stream's URL and header to yt-dlp). A script that runs answers script-message-to; none may.
@MainActor @Test func noBuiltInScriptRuns() async throws {
    let (engine, _) = try engine()
    defer { engine.close() }
    for script in [
        "stats", "console", "ytdl_hook", "select", "commands", "positioning", "context_menu", "auto_profiles",
    ] {
        #expect(engine.command("script-message-to", script, "probe") < 0, "\(script) runs")
    }
}

/// Guards against someone switching the dependency to MPVKit-GPL.
@Test func buildIsLGPL() {
    #expect(String(cString: avcodec_license()).hasPrefix("LGPL"))
}

@MainActor @Test func drawableFollowsBounds() {
    let layer = MPVLayer()
    layer.contentsScale = 2
    layer.bounds = CGRect(x: 0, y: 0, width: 640, height: 360)
    #expect(layer.drawableSize == CGSize(width: 1280, height: 720))
    layer.bounds.size.width = 640.4
    #expect(layer.drawableSize == CGSize(width: 1281, height: 720))
}

/// MoltenVK asks for EDR from mpv's render thread; it must land on main.
@MainActor @Test func edrFromAnotherThreadLandsOnMain() async {
    nonisolated(unsafe) let layer = MPVLayer()
    Thread.detachNewThread { layer.wantsExtendedDynamicRangeContent = true }
    await waitUntil { layer.wantsExtendedDynamicRangeContent }
}

/// MoltenVK sets the layer up from mpv's video thread, and Core Animation would commit that as the thread ends, laying
/// out UIKit's views off main (the Sully crash, 2026-12-18). Each setting lands on main, nothing is set on the thread
/// it came from, and no size of MoltenVK's reaches the picture.
@MainActor @Test func settingsFromTheVideoThreadLandOnMain() async {
    nonisolated(unsafe) let layer = MPVLayer()
    layer.bounds = CGRect(x: 0, y: 0, width: 640, height: 360)
    let onThread = await withCheckedContinuation { (done: CheckedContinuation<[String], Never>) in
        Thread.detachNewThread {
            layer.pixelFormat = .rgba16Float
            layer.maximumDrawableCount = 2
            // The size it read a moment ago, and the one it tears a swapchain down with.
            layer.drawableSize = CGSize(width: 320, height: 180)
            layer.drawableSize = CGSize(width: 1, height: 1)
            layer.framebufferOnly = false
            layer.setNeedsDisplay()  // with every frame it shows
            done.resume(returning: ["\(layer.pixelFormat.rawValue)", "\(layer.maximumDrawableCount)", "\(layer.framebufferOnly)"])
        }
    }
    #expect(onThread == ["\(MTLPixelFormat.bgr10a2Unorm.rawValue)", "3", "true"])
    #expect(!layer.needsDisplay())
    await waitUntil { layer.pixelFormat == .rgba16Float && layer.maximumDrawableCount == 2 && !layer.framebufferOnly }
    #expect(layer.drawableSize == CGSize(width: 640, height: 360))
    #expect(layer.device != nil)
}

/// A fully pulled-down Notification Center backgrounds the app on iOS 27, and iOS refuses drawing there: the picture
/// is dropped (no video track: nothing decoded or drawn) while the sound plays on, and comes back on return; Picture
/// in Picture starting meanwhile brings it back too. The two-second mkv has sound to play on.
@MainActor @Test func thePictureDropsForTheBackgroundAndTheSoundPlaysOn() async throws {
    let (engine, recorder) = try engine(MPVMedia(url: try fixtureFile("mpv-audio-switch.mkv")))
    defer { engine.close() }
    // Whether a frame is up each time that is said.
    var up: [Bool] = []
    engine.onEvent = {
        recorder.events.append($0)
        if $0 == .picture(true) { up.append(engine.property("video-frame-info/interlaced") != nil) }
    }
    engine.start(at: 0)
    await waitUntil { recorder.events.contains(.landed) }
    let track = try #require(engine.property("vid"))
    #expect(track != "no")
    // Held by size, which the sound alone never fills: by time while the picture is gone.
    // And not by bytes as well: under that many mpv never rests, and three minutes of sound always are.
    func ahead() -> [String?] {
        ["cache-secs", "demuxer-hysteresis-secs", "demuxer-hysteresis-bytes"].map(engine.property)
    }
    let whole = ahead()
    engine.play()
    engine.setPictureShown(false)
    #expect(engine.property("vid") == "no" && ahead() == ["180.000000", "60.000000", "0"])
    await waitUntil { (engine.currentTime ?? 0) > 0.3 }
    #expect(engine.property("pause") == "no")
    engine.setPictureShown(true)
    #expect(recorder.events.last == .picture(false))
    await waitUntil { !up.isEmpty }
    #expect(engine.property("vid") == track && !recorder.events.contains(.ended) && ahead() == whole)
    engine.setPictureShown(false)
    await waitUntil { engine.property("video-frame-info/interlaced") == nil }
    try await Task.sleep(for: .milliseconds(50))
    engine.setPictureShown(true)
    await waitUntil { up.count > 1 }
    try await Task.sleep(for: .milliseconds(50))
    #expect(up == [true, true], "once for each return")
    engine.setPictureShown(false)
    #if os(iOS)
    engine.setPictureInPictureActive(true)
    await waitUntil { engine.property("vid") == track }
    #endif
    // Back in the app after the film was closed meanwhile.
    engine.close()
    engine.setPictureShown(false)
    engine.setPictureShown(true)
}

/// For the picture's return mpv throws away all it has loaded and reads the film again. Ten seconds of sound, decoded while
/// the picture is gone, are no part of that, and mpv plays them on instead of stopping until its buffer is full. A channel
/// comes back as it did.
@MainActor @Test(arguments: [false, true]) func theSoundIsReadyForThePicturesReturn(isLive: Bool) async throws {
    var film = MPVMedia(url: try fixtureFile("mpv-forty-seconds.mkv"))
    film.isLive = isLive
    let (engine, recorder) = try engine(film)
    defer { engine.close() }
    // As on an iPhone.
    for (name, value) in MPVEngine.soundAhead { engine.command("set", name, value) }
    func told() -> [String?] { ["ad-queue-max-samples", "cache-pause"].map(engine.property) }
    func plays(to seconds: Double) async throws {
        await waitUntil { (engine.currentTime ?? 0) > seconds }
        try #require((engine.currentTime ?? 0) > seconds)
    }
    engine.start(at: 0)
    engine.play()
    try await plays(to: 0.2)
    #expect(recorder.events.contains(.landed) && told() == ["4800", "yes"])
    engine.setPictureShown(false)
    try await plays(to: 0.6)
    #expect(told() == [isLive ? "4800" : "100000000", "yes"])
    if !isLive { await waitUntil { (engine.soundDecoded ?? 0) > 9 } }
    let decoded = try #require(engine.soundDecoded)
    engine.setPictureShown(true)
    #expect(told() == ["4800", isLive ? "yes" : "no"] && engine.property("vid") == "1")
    guard !isLive else { return }
    // Before that sound is over it stops as ever again: a second before, eight at this speed.
    engine.rate = 8
    await waitUntil { engine.property("cache-pause") == "yes" }
    #expect((decoded - 8..<decoded).contains(engine.currentTime ?? 0))
    // So it does after a jump, which throws the sound away.
    for leaves in [true, false] {
        engine.rate = 1
        // Left again right after a return, mpv may say nothing of the sound for a moment, and the film comes back as it did.
        await waitUntil {
            engine.setPictureShown(false)
            guard (engine.soundDecoded ?? 0) > (engine.currentTime ?? 0) + 5 else { return false }
            engine.setPictureShown(true)
            return engine.property("cache-pause") == "no"
        }
        if leaves { engine.setPictureShown(false) } else { engine.seek(to: 30) }
        #expect(engine.property("cache-pause") == "yes")
    }
}

/// Another decoder has none of what the old one had decoded ahead: the sound would be silent for as long.
@MainActor @Test(arguments: [false, true]) func lessLoudSoundsLoseNoneOfTheSound(pictureIsBack: Bool) async throws {
    let (engine, recorder) = try engine(MPVMedia(url: try fixtureFile("mpv-forty-seconds.mkv")))
    defer { engine.close() }
    for (name, value) in MPVEngine.soundAhead { engine.command("set", name, value) }
    engine.start(at: 0)
    engine.play()
    await waitUntil { (engine.currentTime ?? 0) > 0.2 }
    engine.setReduceLoudSounds(true)
    engine.setPictureShown(false)
    await waitUntil { (engine.soundDecoded ?? 0) > 5 }
    if pictureIsBack { engine.setPictureShown(true) }
    #expect(!recorder.events.contains(.jumped))
    engine.setReduceLoudSounds(false)
    await waitUntil { recorder.events.contains(.jumped) }
    #expect((engine.currentTime ?? 40) < 4)
}

/// The next episode starting in the background: dropped before the file is open, the picture is never decoded, the
/// sound lands and plays, and the return brings the picture.
@MainActor @Test func aTitleStartedInTheBackgroundHasNoPictureUntilTheReturn() async throws {
    let (engine, recorder) = try engine(MPVMedia(url: try fixtureFile("mpv-audio-switch.mkv")))
    defer { engine.close() }
    engine.setPictureShown(false)
    engine.start(at: 0)
    await waitUntil { recorder.events.contains(.landed) }
    #expect(engine.property("vid") == "no")
    #expect(engine.property("current-vo") == nil)
    engine.play()
    await waitUntil { (engine.currentTime ?? 0) > 0.3 }
    engine.setPictureShown(true)
    await waitUntil { engine.property("vid") == "1" && engine.property("dwidth") != nil }
    #expect(!recorder.events.contains(.ended) && !recorder.events.contains(.failed))
}

/// Radio among the channels: nothing is on its way back.
@MainActor @Test func soundAloneMissesNoPicture() async throws {
    let sound = SecureStubServer.File(silence: 5)
    let radio = try scratchFolder().appending(path: "radio.wav")
    try sound.read(0..<sound.count).write(to: radio)
    let (engine, recorder) = try engine(MPVMedia(url: radio))
    defer { engine.close() }
    engine.setPictureShown(false)
    engine.start(at: 0)
    // Before mpv knows what is in it, and after.
    engine.setPictureShown(true)
    await waitUntil { recorder.events.contains(.landed) }
    engine.setPictureShown(false)
    engine.setPictureShown(true)
    #expect(!recorder.events.contains(.picture(false)) && engine.property("aid") == "1")
}

/// The same for a file with no sound: its tracks are only known once it is open, and it must not end or fail there.
@MainActor @Test func aFileWithoutSoundStartedInTheBackgroundKeepsItsPicture() async throws {
    let (engine, recorder) = try engine()
    defer { engine.close() }
    engine.setPictureShown(false)
    engine.start(at: 0)
    await waitUntil { recorder.events.contains(.landed) || recorder.events.contains(.failed) }
    #expect(engine.property("vid") == "1")
    #expect(!recorder.events.contains(.ended) && !recorder.events.contains(.failed))
}

/// A file with no sound keeps its picture in the background: with no track left, mpv would be at its end at once, and
/// the title marked watched and closed.
@MainActor @Test func aFileWithoutSoundKeepsItsPicture() async throws {
    let (engine, recorder) = try engine()
    defer { engine.close() }
    engine.start(at: 0)
    await waitUntil { recorder.events.contains(.landed) }
    #expect(engine.property("aid") == "no")
    let track = engine.property("vid")
    engine.setPictureShown(false)
    #expect(engine.property("vid") == track && track != "no")
    try await Task.sleep(for: .milliseconds(300))
    #expect(!recorder.events.contains(.ended))
}

/// The pinned FFmpeg has no dynaudnorm (nor loudnorm or acompressor), so it is the Dolby decoder's own compression.
@MainActor @Test func reduceLoudSoundsIsDolbyCompression() async throws {
    let (engine, _) = try engine()
    defer { engine.close() }
    #expect(engine.property("ad-lavc-ac3drc") == "0.000000")
    engine.setReduceLoudSounds(true)
    #expect(engine.property("ad-lavc-ac3drc") == "1.000000")
    engine.setReduceLoudSounds(false)
    #expect(engine.property("ad-lavc-ac3drc") == "0.000000")
}

/// mpv's cache speed falls to nothing once the cache is full: the fastest it was seen to fill is what the link carries.
@Test func theFastestCacheSpeedIsTheLinks() {
    #expect(MPVEngine.fastest(nil, bytesPerSecond: 0) == nil)
    #expect(MPVEngine.fastest(nil, bytesPerSecond: 1_000_000) == 8_000_000)
    #expect(MPVEngine.fastest(8_000_000, bytesPerSecond: 500_000) == 8_000_000)
    #expect(MPVEngine.fastest(8_000_000, bytesPerSecond: 0) == 8_000_000)
    #expect(MPVEngine.fastest(8_000_000, bytesPerSecond: 2_000_000) == 16_000_000)
}

/// Once playback waits for the cache, what it fills at from then is the link now: the fastest before may be a link
/// since gone slow, and a lighter stream is offered from it.
@Test func aWaitStartsTheFastestAfresh() {
    #expect(MPVEngine.fastest(40_000_000, bytesPerSecond: 250_000, afresh: true) == 2_000_000)
    #expect(MPVEngine.fastest(40_000_000, bytesPerSecond: 0, afresh: true) == 40_000_000)
    #expect(MPVEngine.fastest(nil, bytesPerSecond: 0, afresh: true) == nil)
}

/// A wait for the cache holds until 5 s are loaded, not mpv's 1 s: on a link barely slower than the stream that was
/// about 1.6 s of play and 2.7 s of waiting over and over. Safe only because bytes arriving keep the stall watchdog
/// from ending a longer wait.
@MainActor @Test func aCacheWaitBanksFiveSeconds() throws {
    let (engine, _) = try engine()
    defer { engine.close() }
    #expect(engine.property("cache-pause-wait") == "5.000000")
}

/// A dropped connection redials from where it stopped instead of ending the stream, on the Mac as on the phone. mpv
/// knows no such protocol, so nothing is reached.
@MainActor @Test func aDroppedConnectionRedials() throws {
    let (engine, _) = try engine(MPVMedia(url: URL(string: "nowhere://server/film.mkv")!))
    defer { engine.close() }
    engine.start(at: 0)
    #expect(engine.property("stream-lavf-o")?.contains("reconnect=1") == true)
}

/// How far ahead mpv reads its way through a file, past which it asks the server for the place itself. With an MP4's
/// room, a 22 MB MKV was loaded whole before its first picture, and a jump of 25 MB waited for all of it (walk,
/// 2026-12-25). A conversion comes in pieces, each its own.
@MainActor
@Test(
    arguments: [
        ("film.mkv", false, 2_097_152), ("film.mp4", true, 67_108_864), ("master.m3u8", true, 131_072),
    ])
func onlyAnMP4IsReadWithMuchRoom(file: String, mp4: Bool, bytes: Int) throws {
    let (engine, _) = try engine(MPVMedia(url: URL(string: "nowhere://server/\(file)")!, isMP4: mp4))
    defer { engine.close() }
    engine.start(at: 0)
    #expect(engine.property("stream-buffer-size") == "\(bytes)")
}

/// Told to start at 0, mpv jumped there once a film was open: it read the index at its end, then its beginning again.
@MainActor @Test func aFilmFromItsBeginningIsToldNoPlace() throws {
    let (engine, _) = try engine(MPVMedia(url: URL(string: "nowhere://server/film.mkv")!))
    defer { engine.close() }
    engine.start(at: 0)
    #expect(engine.property("start") == "none")
    engine.replace(with: URL(string: "nowhere://server/other.mkv")!, at: 60)
    #expect(engine.property("start")?.contains("60") == true)
    // The next one's beginning, not the last one's place.
    engine.replace(with: URL(string: "nowhere://server/film.mkv")!, at: 0)
    #expect(engine.property("start") == "none")
}

/// The cache is held by size, not by 60 s: a pause on a slow link banks minutes, and a 4K remux's 60 s no longer
/// overflows mpv's 150 MiB default. Back skips (undoing Skip Intro) play from the 256 MiB kept behind. In RAM only:
/// with cache-on-disk the byte caps bound just metadata, and a whole remux could land on disk.
@MainActor @Test func theCacheIsHeldBySize() throws {
    let (engine, _) = try engine()
    defer { engine.close() }
    #expect(engine.property("demuxer-max-bytes") == "1073741824")
    #expect(engine.property("demuxer-max-back-bytes") == "268435456")
    #expect(Double(engine.property("cache-secs") ?? "") ?? 0 >= 3600)
    #expect(engine.property("cache-on-disk") == "no")
    // Under what it holds, or it would never rest between two bursts.
    #expect(engine.property("demuxer-hysteresis-bytes") == "1048576000")
}

/// On a phone's hotspot a film stopped early has cost all that was loaded ahead of it. Asked for each opening, and also
/// when the film was opened out of sight first, with little ahead.
@MainActor @Test func onAHotspotLessIsLoadedAhead() throws {
    var isMetered = true
    var film = MPVMedia(url: URL(string: "http://127.0.0.1:9/film.mkv")!)
    film.loadsAhead = 16 << 20
    let engine = MPVEngine(film, video: false, isMetered: { isMetered })
    defer { engine.close() }
    func held() -> [Int?] {
        ["demuxer-max-bytes", "demuxer-hysteresis-bytes"].map { engine.property($0).flatMap(Int.init) }
    }
    engine.start(at: 0)
    #expect(held()[0] == 16 << 20)
    engine.play()
    #expect(held() == [256 << 20, 232 << 20])
    isMetered = false
    engine.start(at: 60)
    #expect(held() == [1 << 30, 1000 << 20])
}

/// A channel's line that dropped comes back as another stream, which the model asks for. A film's is the same file, and
/// mpv waits ten minutes for it.
@MainActor @Test(arguments: [true, false]) func redialsForASecond(isLive: Bool) throws {
    var media = MPVMedia(url: URL(string: "http://127.0.0.1:9/stream")!)
    media.isLive = isLive
    let engine = MPVEngine(media, video: false, isMetered: { false })
    defer { engine.close() }
    engine.start(at: 0)
    let options = engine.property("stream-lavf-o")?.split(separator: ",").map(String.init) ?? []
    #expect(
        Set(options)
            == Set(
                ["reconnect=1", "reconnect_streamed=1", "reconnect_delay_max=\(isLive ? 1 : 600)"]
                    + (isLive ? [] : ["initial_request_size=65536"])))
}

/// An untouched DVD rip or a 1080i recording showed comb lines on movement: mpv leaves frames marked interlaced as they
/// are unless it is told otherwise.
@MainActor @Test func interlacedFramesAreDeinterlaced() throws {
    let (engine, _) = try engine()
    defer { engine.close() }
    #expect(engine.property("deinterlace") == "auto")
}

/// On a phone a film in 1080p is enlarged the cheap way, one far smaller with mpv's filter, and so is any on a TV or a
/// monitor on a cable.
@Test(arguments: [
    (CGSize(width: 1920, height: 1080), CGSize(width: 2622, height: 1206), 3.0, false, "bilinear"),
    (CGSize(width: 1920, height: 804), CGSize(width: 2622, height: 1206), 3.0, false, "bilinear"),
    (CGSize(width: 1920, height: 1080), CGSize(width: 2622, height: 1206), 3.0, true, "bilinear"),
    (CGSize(width: 1280, height: 720), CGSize(width: 2622, height: 1206), 3.0, false, "lanczos"),
    (CGSize(width: 1280, height: 720), CGSize(width: 1206, height: 2622), 3.0, false, "bilinear"),
    (CGSize(width: 854, height: 480), CGSize(width: 1792, height: 828), 2.0, false, "lanczos"),
    (CGSize(width: 1280, height: 720), CGSize(width: 1920, height: 1080), 1.0, false, "lanczos"),
    (CGSize(width: 1920, height: 1080), CGSize(width: 3840, height: 2160), 2.0, false, "lanczos"),
    (CGSize.zero, CGSize(width: 2622, height: 1206), 3.0, false, "bilinear"),
])
func onlyAFarSmallerFilmKeepsMPVsFilter(film: CGSize, screen: CGSize, scale: Double, fills: Bool, filter: String) {
    #expect(MPVEngine.enlarging(film, to: screen, scale: scale, fills: fills) == filter)
}

/// The next stream waits ready beside the one playing, at the moment that one has reached by then, and says nothing of
/// its own until it takes over. The old one's sound is gone before that.
@MainActor @Test func theNextStreamWarmsUpBesideTheOldOne() async throws {
    let (old, oldEvents) = try engine()
    old.start(at: 30)
    await waitUntil { oldEvents.events.contains(.landed) }
    old.play()
    let (next, heard) = try engine()
    defer { next.close() }
    var asks = 0
    let state = await next.warmUp(
        at: {
            asks += 1
            return asks == 1 ? 30 : 34
        }, while: { true })
    #expect(state == .ready && abs((next.currentTime ?? 0) - 34) < 0.5)
    #expect(heard.events.isEmpty && next.property("pause") == "yes")
    #expect(old.property("pause") == "no")
    let closing = ContinuousClock.now
    await old.closeAndWait()
    #expect(ContinuousClock.now - closing < .seconds(1))
}

/// Opened on the keyframe before, it goes on to the film's own place, beside a film that stands still too.
@MainActor @Test func theNextStreamOpensOnAKeyframeAndTakesOverAtTheFilmsPlace() async throws {
    var media = MPVMedia(url: try fixtureFile("hdr10.mkv"))
    media.onKeyframe = true
    let (next, _) = try engine(media)
    defer { next.close() }
    #expect(await next.warmUp(at: { 3 }, while: { true }) == .ready)
    #expect(abs((next.currentTime ?? 0) - 3) < 0.1)
}

/// Taking over before it was ready, or just as it was, it lands where the film is by then. Only that is told.
@MainActor @Test(arguments: [false, true]) func aStreamThatTakesOverLateCatchesUp(landed: Bool) async throws {
    let (next, heard) = try engine()
    defer { next.close() }
    next.start(at: 30)
    if landed { await waitUntil { heard.events.contains(.landed) } }
    heard.events = []
    next.catchUp { 45 }
    await waitUntil { heard.events.contains(.landed) }
    #expect(abs((next.currentTime ?? 0) - 45) < 0.5)
    #expect(!heard.events.contains { if case .time(let time, _, _) = $0 { time < 45 } else { false } })
}

@MainActor @Test func aStreamThatCannotOpenFailsItsWarmUp() async throws {
    let (next, _) = try engine(MPVMedia(url: URL(filePath: "/nonexistent.mkv")))
    defer { next.close() }
    #expect(await next.warmUp(at: { 0 }, while: { true }) == .failed)
}

/// A Mac that decodes no H.264 is a virtual one, without the chip's decoders.
@MainActor @Test(.enabled(if: VTIsHardwareDecodeSupported(kCMVideoCodecType_H264))) func theChipMayDecodeVP9() throws {
    let (engine, _) = try engine()
    defer { engine.close() }
    #expect(VTIsHardwareDecodeSupported(kCMVideoCodecType_VP9))
}

/// Not on a virtual Mac, such as GitHub's: Apple's driver there crashes as MoltenVK hands it a picture (2026-12-27).
private let hasRealGPU = MTLCreateSystemDefaultDevice().map { !$0.name.contains("Paravirtual") } ?? false

/// mpv's real output, one at a time: two that start in the same moment can find MoltenVK half set up, and one fails.
@MainActor @Suite(.serialized, .enabled(if: hasRealGPU)) struct MPVPictureTests {
    /// Drawn for real into a layer that isn't on screen yet: without a size it would never land.
    @Test func itWarmsUpBeforeItsLayerIsOnScreen() async throws {
        let next = MPVEngine(MPVMedia(url: try fixtureFile("subtitles.mp4")))
        let began = ContinuousClock.now
        #expect(await next.warmUp(at: { 30 }, while: { true }) == .ready)
        #expect(ContinuousClock.now - began < .seconds(5) && next.property("current-vo") == "gpu-next")
        await next.closeAndWait()
    }

    /// With no folder for them, mpv compiled its shaders again at the start of every film.
    @Test func itsShadersAreKeptForTheNextFilm() async throws {
        let (engine, recorder) = try engine(video: true)
        let folder = try #require(engine.property("gpu-shader-cache-dir"))
        engine.command("set", "ao", "null")
        engine.layer.bounds.size = CGSize(width: 640, height: 360)
        engine.start(at: 30)
        await waitUntil { recorder.events.contains(.landed) }
        await engine.closeAndWait()
        #expect(try !FileManager.default.contentsOfDirectory(atPath: folder).isEmpty)
    }

    /// Turned, a phone kept mpv's picture at the size from before.
    @Test func aPictureFollowsItsLayersSize() async throws {
        let (engine, recorder) = try engine(video: true)
        engine.command("set", "ao", "null")
        func drawn() -> [String?] { [engine.property("osd-dimensions/w"), engine.property("osd-dimensions/h")] }
        engine.layer.bounds.size = CGSize(width: 640, height: 360)
        engine.start(at: 30)
        await waitUntil { recorder.events.contains(.landed) }
        #expect(drawn() == ["640", "360"])
        // And back: it looks once by itself as it lands, which may be what sees the first.
        for (width, height) in [(360, 640), (640, 360)] {
            engine.layer.bounds.size = CGSize(width: width, height: height)
            await waitUntil { drawn() == ["\(width)", "\(height)"] && engine.property("seeking") == "no" }
        }
        #expect(engine.property("dwidth") == engine.property("dheight"), "the film's square is still one")
        // Paused, mpv seeks to where it is to draw again: no jump to tell of.
        try await Task.sleep(for: .milliseconds(100))
        #expect(!recorder.events.contains(.jumped))
        // A seek asked for in the same moment is one, and it lands.
        for round in 1...12 {
            recorder.events = []
            engine.layer.bounds.size = CGSize(width: 360 + round, height: 640)
            engine.seek(to: Double(30 + round))
            engine.fitPicture()
            // Told, there and drawn: the redraw may tell of the seek before a second time.
            await waitUntil {
                recorder.events.contains(.jumped) && abs((engine.currentTime ?? 0) - Double(30 + round)) < 0.5
                    && drawn() == ["\(360 + round)", "640"]
            }
        }
        await engine.closeAndWait()
    }

    /// `vo-passes` lists what mpv does to a frame. With its own mapping a bright scene was a third too dark.
    @Test func anHDRFilmIsLeftToTheScreen() async throws {
        let (engine, recorder) = try engine(MPVMedia(url: fixtureFile("hdr10.mkv")), video: true)
        engine.command("set", "ao", "null")
        engine.layer.bounds.size = CGSize(width: 640, height: 360)
        engine.start(at: 2)
        await waitUntil { recorder.events.contains(.landed) && engine.property("vo-passes")?.contains("desc") == true }
        let passes = try #require(engine.property("vo-passes"))
        #expect(engine.property("video-target-params/gamma") == "pq")
        #expect(!passes.contains("peak detection") && !passes.contains("tone map"), "\(passes)")
        await engine.closeAndWait()
    }

    /// On an iPhone every film is drawn in one pass, on an iPad every one that is larger than its screen: each pass more is
    /// paid for by the battery. A filter mpv doesn't know would go unnoticed, so it is asked back.
    @Test(arguments: [(true, 64), (true, 640), (false, 64)])
    func aFrameIsDrawnInOnePass(phone: Bool, width: Int) async throws {
        let (engine, recorder) = try engine(MPVMedia(url: fixtureFile("hdr10.mkv")), video: true)
        engine.command("set", "ao", "null")
        for (name, value) in MPVEngine.filters(phone: phone) {
            engine.command("set", name, value)
            #expect(engine.property(name) == value)
        }
        // The film has 128 by 72 points.
        engine.layer.bounds.size = CGSize(width: width, height: width * 9 / 16)
        engine.start(at: 2)
        await waitUntil { recorder.events.contains(.landed) && engine.property("vo-passes")?.contains("desc") == true }
        let passes = try #require(engine.property("vo-passes"))
        let frame = try JSONSerialization.jsonObject(with: Data(passes.utf8)) as? [String: [[String: Any]]]
        #expect(frame?["fresh"]?.count == 1, "\(passes)")
        await engine.closeAndWait()
    }

    /// Turned while a stream that took over late seeks to where the film is by then: the redraw joins that seek and one
    /// restart tells of both. Kept quiet as the redraw's, the player loaded for ever.
    @Test func aLateStreamLandsThoughItsLayerChangesMeanwhile() async throws {
        let (next, heard) = try engine(video: true)
        next.command("set", "ao", "null")
        // As slow a seek as one over a network.
        next.command("set", "vf", "lavfi=[scale=4000:4000:flags=lanczos]")
        next.command("set", "hr-seek-framedrop", "no")
        next.layer.bounds.size = CGSize(width: 640, height: 360)
        next.start(at: 30)
        var asked = 0
        next.catchUp {
            asked += 1
            return 560
        }
        await waitUntil { asked == 2 }
        next.layer.bounds.size = CGSize(width: 360, height: 640)
        next.fitPicture()
        await waitUntil { heard.events.contains(.landed) }
        #expect(abs((next.currentTime ?? 0) - 560) < 0.5)
        await next.closeAndWait()
    }
}

/// Settings' Volume Boost and Night Audio, on the Mac as on iPhone.
@MainActor @Test func audioSettingsReachMPV() async throws {
    let (engine, _) = try engine()
    defer { engine.close() }
    engine.setVolumeBoost(.twoHundred)
    #expect(engine.property("volume-max").flatMap(Double.init) == 200)
    engine.setNightAudio(true)
    #expect(engine.property("ad-lavc-ac3drc") == "1.000000")
}
