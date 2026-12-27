import CoreText
import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

private func options(_ style: SubtitleStyle) -> [String: String] {
    Dictionary(MPVOptions.subtitles(style).map { ($0.name, $0.value) }, uniquingKeysWith: { $1 })
}

@Test func mediumTranslucentNoEdge() {
    let o = options(SubtitleStyle())
    #expect(o["sub-font-size"] == "35")
    #expect(o["sub-border-style"] == "background-box")
    #expect(o["sub-back-color"] == "0.0/0.0/0.0/0.5")
    #expect(o["sub-outline-size"] == "0")
}

@Test func outlineWithoutBox() {
    let o = options(SubtitleStyle(background: .none, edge: .outline))
    #expect(o["sub-border-style"] == "outline-and-shadow")
    #expect(o["sub-outline-size"] == "1.65")
    #expect(o["sub-shadow-offset"] == "0")
}

@Test func shadowYieldsToBox() {
    let o = options(SubtitleStyle(background: .solid, edge: .dropShadow))
    #expect(o["sub-back-color"] == "0.0/0.0/0.0/1.0")
    #expect(o["sub-shadow-offset"] == "4")
    #expect(o["sub-outline-size"] == "0")
}

@Test func shadowWithoutBox() {
    let o = options(SubtitleStyle(background: .none, edge: .dropShadow))
    #expect(o["sub-shadow-offset"] == "2" && o["sub-back-color"] == "0.0/0.0/0.0/0.9")
    #expect(options(SubtitleStyle(size: .extraLarge))["sub-font-size"] == "71")
}

@Test func yellowText() {
    #expect(options(SubtitleStyle(color: .yellow))["sub-color"] == "1.0/1.0/0.0/1.0")
}

@Test func fontsResolveToRealFamilies() {
    #expect(MPVOptions.fontFamily(.rounded) == "Arial Rounded MT Bold")
    for font in SubtitleStyle.Font.allCases { #expect(!MPVOptions.fontFamily(font).hasPrefix("."), "\(font)") }
    // The system's monospaced face is hidden too, and its stand-in must still be monospaced.
    let mono = CTFontCreateWithName(MPVOptions.fontFamily(.monospaced) as CFString, 20, nil)
    #expect(CTFontGetSymbolicTraits(mono).contains(.traitMonoSpace))
    #expect(options(SubtitleStyle(font: .rounded))["sub-font"] == "Arial Rounded MT Bold")
}

/// Font attachments take ff-index 3 and 4, so mpv's ids and Jellyfin's indexes part ways; a sidecar is known by its URL.
@Test func jellyfinIndexFindsMPVTrack() throws {
    let tracks = try JSONDecoder().decode([MPVTrack].self, from: Fixture.data("mpv-track-list.json"))
    let sidecar = URL(string: "https://jellyfin.example.com/Videos/i1/m1/Subtitles/9/0/Stream.ass")!
    #expect(MPVTrack.id(for: 5, type: "sub", sidecars: [:], in: tracks) == 1)
    #expect(MPVTrack.id(for: 6, type: "sub", sidecars: [:], in: tracks) == 2)
    #expect(MPVTrack.id(for: 9, type: "sub", sidecars: [9: sidecar], in: tracks) == 3)
    #expect(MPVTrack.id(for: 9, type: "sub", sidecars: [:], in: tracks) == nil)
    #expect(MPVTrack.id(for: 3, type: "sub", sidecars: [:], in: tracks) == nil)
    #expect(MPVTrack.id(for: 2, type: "audio", sidecars: [:], in: tracks) == 2)
}

@Test func explicitAudioUsesFFIndexThenEmbeddedOrderThenLanguage() throws {
    let tracks = try JSONDecoder().decode([MPVTrack].self, from: Fixture.data("mpv-audio-mismatched-indices.json"))
    let streams = [
        MediaStream(type: "Video", index: 0),
        MediaStream(type: "Audio", index: 6, language: "por"),
        MediaStream(type: "Audio", index: 9, language: "eng"),
        MediaStream(type: "Audio", index: 12, language: "eng"),
        MediaStream(type: "Audio", index: 15, language: "fra"),
    ]
    #expect(MPVTrack.audioID(for: 6, streams: streams, in: tracks) == 1)
    #expect(MPVTrack.audioID(for: 9, streams: streams, in: tracks) == 2)
    #expect(MPVTrack.audioID(for: 12, streams: streams, in: tracks) == 2)
    #expect(MPVTrack.audioID(for: 15, streams: streams, in: tracks) == nil)
    #expect(MPVTrack.audioID(for: 2, streams: streams, in: tracks) == 2)
}

/// An embedded subtitle whose ff-index differs is found by its place, as audio is; one stored beside the video never is.
@Test func embeddedSubtitleIsFoundByPlace() throws {
    let tracks = try JSONDecoder().decode([MPVTrack].self, from: Fixture.data("mpv-track-list.json"))
    var beside = MediaStream(type: "Subtitle", index: 12)
    beside.isExternal = true
    let streams = [beside, MediaStream(type: "Subtitle", index: 10), MediaStream(type: "Subtitle", index: 11), MediaStream(type: "Subtitle", index: 14)]
    func id(_ index: Int, _ sidecars: [Int: URL] = [:]) -> Int? {
        MPVTrack.subtitleID(for: index, streams: streams, sidecars: sidecars, in: tracks)
    }
    #expect(id(10) == 1 && id(11) == 2)
    #expect(id(12) == nil && id(14) == nil)
    #expect(id(5) == 1)
    let file = URL(string: "https://jellyfin.example.com/Videos/i1/m1/Subtitles/9/0/Stream.ass")!
    #expect(id(10, [10: file]) == 3)
}

/// Three audio tracks and three picture subtitles inside the file. Jellyfin numbers the files stored beside a video
/// before the file's own tracks, and mpv counts only inside the file: one .srt beside a film played its commentary for
/// the main audio. Files numbered after the tracks move nothing.
@Test(arguments: [(before: 0, after: 0), (1, 0), (2, 0), (0, 1), (0, 2), (1, 1)])
func filesBesideTheVideoDontMoveItsTracks(before: Int, after: Int) throws {
    let kinds: [StreamKind] = ["Video", "Audio", "Audio", "Audio", "Subtitle", "Subtitle", "Subtitle"]
    let tracks = try JSONDecoder().decode([MPVTrack].self, from: Data(#"""
        [{"id": 1, "type": "video", "ff-index": 0},
         {"id": 1, "type": "audio", "ff-index": 1}, {"id": 2, "type": "audio", "ff-index": 2},
         {"id": 3, "type": "audio", "ff-index": 3}, {"id": 1, "type": "sub", "ff-index": 4},
         {"id": 2, "type": "sub", "ff-index": 5}, {"id": 3, "type": "sub", "ff-index": 6}]
        """#.utf8))
    let end = before + kinds.count
    let streams = (0..<end + after).map { index in
        var stream = MediaStream(type: (before..<end).contains(index) ? kinds[index - before] : "Subtitle", index: index)
        stream.isExternal = !(before..<end).contains(index)
        return stream
    }
    func subtitle(_ index: Int, _ streams: [MediaStream]) -> Int? {
        MPVTrack.subtitleID(for: before + index, streams: streams, sidecars: [:], in: tracks)
    }
    #expect((1...3).map { MPVTrack.audioID(for: before + $0, streams: streams, in: tracks) } == [1, 2, 3])
    #expect((4...6).map { subtitle($0, streams) } == [1, 2, 3])
    // A download marks the text tracks it saved as files of their own, though they keep their numbers inside the file.
    var saved = streams
    saved[before + 4].isExternal = true
    #expect((5...6).map { subtitle($0, saved) } == [2, 3])
}

@Test func avAudioUsesLanguageThenOrderWhenOptionCountsDiffer() {
    let streams = [
        MediaStream(type: "Audio", index: 6, language: "por"),
        MediaStream(type: "Audio", index: 9, language: "eng"),
        MediaStream(type: "Audio", index: 12, language: "fre"),
    ]
    #expect(AudioTrackMatch.audibleIndex(for: 9, streams: streams, languages: ["en-US", "pt-BR"]) == 0)
    #expect(AudioTrackMatch.audibleIndex(for: 12, streams: streams, languages: ["fr-CA", "pt-BR"]) == 0)
    #expect(AudioTrackMatch.audibleIndex(for: 9, streams: streams, languages: ["pt-BR", nil]) == 1)
    #expect(AudioTrackMatch.audibleIndex(for: 9, streams: streams, languages: [nil, nil, nil]) == 1)
    #expect(AudioTrackMatch.audibleIndex(for: 9, streams: streams, languages: ["pt-BR"]) == nil)
}

/// mpv may keep a local sidecar as a path rather than a file URL.
@Test func fileSidecarMatchesByPath() throws {
    let url = URL(filePath: "/tmp/sidecar.ass")
    let tracks = try JSONDecoder().decode(
        [MPVTrack].self, from: Data(#"[{"id":4,"type":"sub","ff-index":0,"external-filename":"/tmp/sidecar.ass"}]"#.utf8))
    #expect(MPVTrack.id(for: 9, type: "sub", sidecars: [9: url], in: tracks) == 4)
}
