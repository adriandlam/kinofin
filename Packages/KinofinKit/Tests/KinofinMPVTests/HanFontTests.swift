import CoreText
import Foundation
import KinofinKit
import KinofinModels
import KinofinTestSupport
import Libmpv
import Testing

@testable import KinofinMPV

// Chinese letters in subtitles that mpv draws.

private let words = "你好，這是龍鬱𠮷 A"

@Test func theFileHasTheSystemsOwnLetters() throws {
    let system = HanFont.system
    let data = try #require(HanFont.file(from: system, of: words.unicodeScalars.map(\.value)))
    let descriptor = try #require(CTFontManagerCreateFontDescriptorFromData(data as CFData))
    let made = CTFontCreateWithFontDescriptor(descriptor, 1000, nil)
    #expect(CTFontCopyFamilyName(made) as String == "PingFang SC")
    for letter in words {
        let (one, other) = (outline(letter, in: system), outline(letter, in: made))
        #expect(abs(one.advance - other.advance) <= 1, "\(letter)")
        #expect(
            one.box.isNull == other.box.isNull
                && (one.box.isNull || one.box.insetBy(dx: -1, dy: -1).contains(other.box)), "\(letter)")
        #expect(one.box.isNull || other.box.insetBy(dx: -1, dy: -1).contains(one.box), "\(letter)")
    }
}

private func outline(_ letter: Character, in font: CTFont) -> (advance: Double, box: CGRect) {
    let units = Array(String(letter).utf16)
    var (glyphs, advance) = ([CGGlyph](repeating: 0, count: units.count), CGSize.zero)
    #expect(CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count), "\(letter)")
    CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &advance, 1)
    return (advance.width, CTFontCreatePathForGlyph(font, glyphs[0], nil)?.boundingBoxOfPath ?? .null)
}

/// One frame of a styled subtitle with nothing but `word` in it, as mpv draws it. `letters` are in the folder it gets.
@MainActor private func drawn(_ word: String, letters: String?) async throws -> Data {
    let folder = try scratchFolder()
    let subtitle = folder.appending(path: "word.ass")
    // As high as the picture, which is 16 by 16.
    let line = try String(contentsOf: fixtureFile("sidecar.ass"), encoding: .utf8)
        .replacing("A test line", with: "{\\fs250}\(word)")
    try Data(line.utf8).write(to: subtitle)
    let (engine, recorder) = try engine(MPVMedia(url: fixtureFile("subtitles.mp4"), sidecars: [9: subtitle]))
    defer { engine.close() }
    engine.start(at: 3)
    await waitUntil { recorder.events.contains(.landed) }
    var track = MediaStream(type: .subtitle, index: 9)
    (track.codec, track.language) = ("ass", "chi")
    if let letters { engine.caches = try caches(with: letters) }
    // Without its stream the engine knows no language or format, and gives it no letters.
    let streams = letters == nil ? [] : [track]
    #expect(await engine.selectInPlace(audio: nil, subtitle: 9, streams: streams, changed: [.subtitle]))
    // On a busy Mac the picture is taken before mpv has read the file.
    await waitUntil { engine.property("sub-text") == word }
    var node = mpv_node()
    #expect(withArgv(["screenshot-raw", "subtitles", "bgra"]) { mpv_command_ret(engine.handle.mpv, &$0, &node) } >= 0)
    defer { mpv_free_node_contents(&node) }
    let list = try #require(node.u.list).pointee
    let data = try #require((0..<Int(list.num)).first { String(cString: list.keys[$0]!) == "data" })
    let bytes = list.values[data].u.ba.pointee
    return Data(bytes: bytes.data, count: bytes.size)
}

/// The film under the letters is never quite the same twice.
private func alike(_ one: Data, _ other: Data) -> Bool {
    one.count == other.count && zip(one, other).allSatisfy { abs(Int($0) - Int($1)) < 32 }
}

/// Where a letter can't be read mpv draws a box, and every box looks the same.
@MainActor @Test func mpvDrawsLettersAndNotBoxes() async throws {
    let (one, other) = (try await drawn("你", letters: "你我"), try await drawn("我", letters: "你我"))
    #expect(!alike(one, other))
    // Not in the file: libass goes on to the next font, which here has only a box.
    let (missing, another) = (try await drawn("龍", letters: "你我"), try await drawn("鬱", letters: "你我"))
    #expect(alike(missing, another) && !alike(missing, one))
}

/// Fails once mpv reads the system's own letters. Then `HanFont` can go.
@MainActor @Test func systemLettersStillNeedAFile() async throws {
    let (one, other) = (try await drawn("你", letters: nil), try await drawn("我", letters: nil))
    #expect(alike(one, other))
}

@Test func theFileIsMadeOnceAndAnOldOneGoes() async throws {
    let caches = try scratchFolder()
    let folder = caches.appending(path: KinofinInfo.bundleIdentifier).appending(path: "fonts")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("old".utf8).write(to: folder.appending(path: "PingFangSC-Regular Version 1.0.ttf"))
    #expect(await HanFont.folder(in: caches) == folder)
    let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    #expect(files == [HanFont.name])
    // There already: taken as it is.
    try Data("mark".utf8).write(to: folder.appending(path: HanFont.name))
    #expect(await HanFont.folder(in: caches) == folder)
    #expect(try Data(contentsOf: folder.appending(path: HanFont.name)) == Data("mark".utf8))
}

@Test(
    arguments: [
        ("ass", "eng", true), ("ssa", nil, true), ("subrip", "chi", true), ("subrip", "zh-Hant", true),
        ("subrip", "jpn", true), ("subrip", "eng", false), ("subrip", "kor", false), ("subrip", nil, false),
    ] as [(String, String?, Bool)])
func onlyTracksThatMayNeedThem(codec: String, language: String?, helps: Bool) {
    var track = MediaStream(type: .subtitle, index: 3)
    (track.codec, track.language) = (codec, language)
    #expect(HanFont.helps(track) == helps)
    #expect(!HanFont.helps(nil))
}

/// A caches folder with a small file there already, or the whole one would be made.
private func caches(with letters: String) throws -> URL {
    let caches = try scratchFolder()
    let folder = caches.appending(path: KinofinInfo.bundleIdentifier).appending(path: "fonts")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = HanFont.file(from: HanFont.system, of: letters.unicodeScalars.map(\.value))
    try #require(file).write(to: folder.appending(path: HanFont.name))
    return caches
}

@MainActor private func film(caches: URL) async throws -> (engine: MPVEngine, streams: [MediaStream]) {
    let media = try MPVMedia(url: fixtureFile("subtitles.mp4"), sidecars: [9: fixtureFile("sidecar.ass")])
    let (engine, recorder) = try engine(media)
    engine.caches = caches
    engine.start(at: 3)
    await waitUntil { recorder.events.contains(.landed) }
    var track = MediaStream(type: .subtitle, index: 9)
    (track.codec, track.language) = ("ass", "chi")
    return (engine, [track])
}

@MainActor @Test func aStyledTrackBringsTheLetters() async throws {
    let caches = try caches(with: "你")
    let (engine, streams) = try await film(caches: caches)
    defer { engine.close() }
    #expect(engine.property("sub-fonts-dir")?.hasPrefix(caches.path) != true)
    #expect(await engine.selectInPlace(audio: nil, subtitle: 9, streams: streams, changed: [.subtitle]))
    #expect(engine.property("sub-fonts-dir")?.hasPrefix(caches.path) == true)
    #expect(engine.property("current-tracks/sub/codec") == "ass" && engine.property("sub-visibility") == "yes")
}

/// Off, while the letters for the pick before are being made.
@MainActor @Test func aLaterPickStays() async throws {
    let (engine, streams) = try await film(caches: scratchFolder())
    defer { engine.close() }
    let styled = Task { await engine.selectInPlace(audio: nil, subtitle: 9, streams: streams, changed: [.subtitle]) }
    await waitUntil { engine.picks == 1 }
    #expect(await engine.selectInPlace(audio: nil, subtitle: nil, streams: streams, changed: [.subtitle]))
    _ = await styled.value
    #expect(engine.property("sid") == "no")
}
