import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Libmpv
import Testing

@testable import KinofinMPV

// mpv for real, without a picture: what it hands the app to draw, and what it draws itself.

/// Two lines at once until 0:20, then one from 0:30 to 0:40.
private let srt = """
    1
    00:00:00,000 --> 00:00:20,000
    {\\an8}<i>Harbour</i> Office

    2
    00:00:00,000 --> 00:00:20,000
    Keep the lamp lit
    until I’m back.

    3
    00:00:30,000 --> 00:00:40,000
    Whatever you hear.

    """

/// The film with `srt` as track 8 and an ASS file as track 9, landed at `seconds`, paused, with track 8 showing.
@MainActor private func film(at seconds: Double) async throws -> (MPVEngine, Recorder) {
    let text = try scratchFolder().appending(path: "lines.srt")
    try Data(srt.utf8).write(to: text)
    let (engine, recorder) = try engine(
        MPVMedia(url: fixtureFile("subtitles.mp4"), sidecars: [8: text, 9: fixtureFile("sidecar.ass")]))
    engine.start(at: seconds)
    await waitUntil { recorder.events.contains(.landed) }
    #expect(await pick(8, in: engine))
    return (engine, recorder)
}

@MainActor private func pick(_ index: Int?, in engine: MPVEngine) async -> Bool {
    await engine.selectInPlace(audio: nil, subtitle: index, streams: [], changed: [.subtitle])
}

@MainActor private func words(_ engine: MPVEngine) -> [String] { engine.cues.map { String($0.text.characters) } }

@MainActor @Test func theAppDrawsMPVsText() async throws {
    let (engine, _) = try await film(at: 10)
    defer { engine.close() }
    #expect(engine.property("sub-visibility") == "no" && engine.videoSize == CGSize(width: 16, height: 16))
    await waitUntil { engine.cues.count == 2 }
    #expect(words(engine) == ["Harbour Office", "Keep the lamp lit\nuntil I’m back."])
    #expect(engine.cues.map(\.top) == [true, false])
    #expect(engine.cues[0].text.runs.first?.inlinePresentationIntent == .emphasized)
    // Off and on again while paused.
    #expect(await pick(nil, in: engine))
    #expect(engine.cues.isEmpty)
    #expect(await pick(8, in: engine))
    await waitUntil { engine.cues.count == 2 }
}

/// A track inside the file makes mpv read again from before the picture; paused, its line still comes.
@MainActor @Test func aPausedFilmShowsTheTrackPicked() async throws {
    let (engine, _) = try await film(at: 10)
    defer { engine.close() }
    #expect(await pick(1, in: engine))
    await waitUntil { words(engine) == ["English line"] }
    #expect(await pick(2, in: engine))
    await waitUntil { words(engine) == ["French line"] }
}

@MainActor @Test func theDelayMovesTheLines() async throws {
    let (engine, _) = try await film(at: 25)
    defer { engine.close() }
    #expect(engine.cues.isEmpty)
    engine.setDelays(audio: 0, subtitle: -6)
    await waitUntil { words(engine) == ["Whatever you hear."] }
    engine.setDelays(audio: 0, subtitle: 6)
    await waitUntil { engine.cues.count == 2 }
    engine.setDelays(audio: 0, subtitle: 0)
    await waitUntil { engine.cues.isEmpty }
}

@MainActor @Test func aSeekTakesTheLineWithIt() async throws {
    let (engine, _) = try await film(at: 10)
    defer { engine.close() }
    await waitUntil { engine.cues.count == 2 }
    engine.seek(to: 25)
    await waitUntil { engine.cues.isEmpty }
    engine.play()
    engine.seek(to: 32)
    await waitUntil { words(engine) == ["Whatever you hear."] }
}

/// ASS keeps its own look, so mpv draws it, and Picture in Picture shows mpv's frames alone.
@MainActor @Test func mpvDrawsWhatTheAppCannot() async throws {
    let (engine, _) = try await film(at: 3)
    defer { engine.close() }
    await waitUntil { engine.cues.count == 2 }
    #expect(await pick(9, in: engine))
    #expect(engine.property("sub-visibility") == "yes" && engine.cues.isEmpty)
    #expect(await pick(8, in: engine))
    #expect(engine.property("sub-visibility") == "no")
    await waitUntil { engine.cues.count == 2 }
    engine.inPictureInPicture = true
    #expect(engine.property("sub-visibility") == "yes" && engine.cues.isEmpty)
    engine.inPictureInPicture = false
    #expect(engine.property("sub-visibility") == "no" && engine.cues.count == 2)
}

/// The background's sound plays on without a picture; the film keeps its shape and its lines for the return.
@MainActor @Test func theLinesGoOnWithoutThePicture() async throws {
    let text = try scratchFolder().appending(path: "lines.srt")
    try Data(srt.utf8).write(to: text)
    let (engine, recorder) = try engine(MPVMedia(url: fixtureFile("mpv-audio-switch.mkv"), sidecars: [8: text]))
    defer { engine.close() }
    engine.start(at: 0)
    await waitUntil { recorder.events.contains(.landed) }
    #expect(await pick(8, in: engine))
    engine.setPictureShown(false)
    engine.play()
    await waitUntil { (engine.currentTime ?? 0) > 0.3 }
    #expect(engine.cues.count == 2 && engine.videoSize == CGSize(width: 32, height: 32))
}

/// Fill Screen enlarges the picture and leaves the lines mpv draws as they were, whole and on the screen.
@MainActor @Test func fillScreenLeavesMPVsLinesAlone() async throws {
    let (engine, _) = try engine()
    defer { engine.close() }
    for fills in [true, false] {
        engine.setFills(fills)
        #expect(engine.property("panscan") == (fills ? "1.000000" : "0.000000"))
        for option in ["sub-ass-force-margins", "stretch-image-subs-to-screen"] {
            #expect(engine.property(option) == (fills ? "yes" : "no"), "\(option)")
        }
    }
    // At Bottom a line stays where the file puts it; the controls lift it from there.
    engine.setSubtitlePosition(0.05)
    #expect(engine.property("sub-pos") == "100.000000")
    engine.setSubtitlePosition(0.25)
    #expect(engine.property("sub-pos") == "80.000000")
}

/// Picture in Picture shows mpv's own frames and nothing of the app's: the lines have to be in them.
@Test func aFrameForPictureInPictureHasTheSubtitles() async throws {
    let (without, with) = (try await frame(subtitle: "no"), try await frame(subtitle: "3"))
    #expect(without.count == 640 * 360 * 4 && without != with)
    #expect(stride(from: 3, to: with.count, by: 4).allSatisfy { with[$0] == 255 }, "opaque")
}

/// The film at two seconds as Picture in Picture draws it, with the ASS file as its third track.
private func frame(subtitle: String) async throws -> [UInt8] {
    let mpv = try #require(mpv_create())
    defer { mpv_terminate_destroy(mpv) }
    for (name, value) in [
        ("config", "no"), ("vo", "libmpv"), ("ao", "null"), ("pause", "yes"), ("start", "2"), ("sid", subtitle),
        ("sub-files", try fixtureFile("sidecar.ass").path(percentEncoded: false)),
    ] { mpv_set_option_string(mpv, name, value) }
    mpv_initialize(mpv)
    let context = try #require(MPVFrame.context(for: mpv))
    defer { mpv_render_context_free(context) }
    _ = withArgv(["loadfile", try fixtureFile("subtitles.mp4").path(percentEncoded: false)]) { mpv_command(mpv, &$0) }
    var pixels: [UInt8] = []
    // The first frame, and those drawn again soon after it.
    var left = 200
    while left > 0 {
        try await Task.sleep(for: .milliseconds(20))
        left -= 1
        guard mpv_render_context_update(context) & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue) != 0 else { continue }
        if pixels.isEmpty { left = 15 }
        pixels = [UInt8](repeating: 0, count: 640 * 360 * 4)
        #expect(pixels.withUnsafeMutableBytes { MPVFrame.draw(context, into: $0.baseAddress!, width: 640, height: 360, rowBytes: 640 * 4) })
    }
    return pixels
}
