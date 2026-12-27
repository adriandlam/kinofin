import Foundation
@testable import KinofinKit
import KinofinModels
import KinofinTestSupport
import Testing

private func copy(hdr: Bool, container: String = "mkv") -> PlayableCopy {
    let video = MediaStream(type: "Video", index: 0, videoRange: hdr ? "HDR" : "SDR", videoRangeType: hdr ? "HDR10" : "SDR", width: 3840, height: 2160)
    return PlayableCopy(serverID: "s1", serverName: "edinburgh", itemID: "i1", source: MediaSource(id: "m1", container: container, mediaStreams: [video]))
}

private let direct = PlaybackDecision(url: URL(string: "https://jellyfin.example.com/Videos/i1/stream")!, method: .directPlay)
private let reencode = PlaybackDecision(
    url: URL(string: "https://jellyfin.example.com/videos/i1/master.m3u8")!, method: .transcode, reasons: ["SubtitleCodecNotSupported"])

private func reason(
    _ decision: PlaybackDecision = direct, copy c: PlayableCopy = copy(hdr: false), subtitle: String? = nil,
    audio: String? = "aac", audioOffset: Double = 0, limited: Bool = false, showsHDR: Bool = false, multichannel: Bool = true
) -> String? {
    EngineChoice.mpvReason(
        decision: decision, copy: c, subtitle: subtitle.map { MediaStream(type: "Subtitle", index: 2, codec: $0) },
        audio: audio.map { MediaStream(type: "Audio", index: 1, codec: $0, channels: 8) }, audioOffset: audioOffset,
        limited: limited, showsHDR: showsHDR, multichannel: multichannel)
}

@Test func assKeepsItsStyle() {
    #expect(reason(subtitle: "ass") == "These subtitles keep their own style.")
}

@Test func reencodeGoesToMPV() {
    #expect(reason(reencode) == "The video plays as it is, without converting.")
    // Until a lower quality has it converted after all. Its subtitles keep their style either way.
    #expect(EngineChoice.kept(reason(reencode), method: .transcode) == nil)
    #expect(EngineChoice.kept(reason(reencode), method: .directPlay) == reason(reencode))
    #expect(EngineChoice.kept(reason(subtitle: "ass"), method: .transcode) == reason(subtitle: "ass"))
}

@Test func hdrNeedsADisplayAndAVerifiedBuild() {
    let hdr = copy(hdr: true)
    let lossless = PlaybackDecision(
        url: URL(string: "https://jellyfin.example.com/videos/i1/master.m3u8")!, method: .directStream, reasons: ["AudioCodecNotSupported"])
    // Every rule that picks mpv, each blocked by HDR mpv can't show, so the guard can't slip below one of them.
    #expect(reason(reencode, copy: hdr, showsHDR: false) == nil)
    #expect(reason(copy: hdr, subtitle: "ass", showsHDR: false) == nil)
    #expect(reason(lossless, copy: hdr, audio: "truehd", showsHDR: false) == nil)
    #expect(reason(copy: hdr, audioOffset: 0.1, showsHDR: false) == nil)
    #expect(reason(reencode, copy: hdr, showsHDR: true) == "The video plays as it is, without converting.")
    #expect(!EngineChoice.showsHDR(hdr, display: DisplayCapabilities(supportsHDR: false, maxHeight: 2160), verified: true))
    #expect(!EngineChoice.showsHDR(hdr, display: DisplayCapabilities(supportsHDR: true, maxHeight: 2160), verified: false))
    #expect(EngineChoice.showsHDR(hdr, display: DisplayCapabilities(supportsHDR: true, maxHeight: 2160), verified: true))
}

@Test func slowLinkNeverPicksMPV() {
    #expect(reason(subtitle: "ass", limited: true) == nil)
    #expect(reason(reencode, limited: true) == nil)
    #expect(reason(audioOffset: 0.1, limited: true) == nil)
}

@Test func losslessAudioOnlyWhereItCanBeHeard() {
    let audio = PlaybackDecision(
        url: URL(string: "https://jellyfin.example.com/videos/i1/master.m3u8")!, method: .directStream, reasons: ["AudioCodecNotSupported"])
    #expect(reason(audio, audio: "truehd", multichannel: false) == nil)
    #expect(reason(audio, audio: "truehd", multichannel: true) == "The audio plays as it is.")
}

@Test func audioOffsetPicksMPV() {
    #expect(reason(audioOffset: 0.1) == "This show’s audio delay needs mpv.")
}

@Test func plainFilesStayOnAVPlayer() {
    #expect(reason(copy: copy(hdr: false, container: "mp4"), subtitle: "srt", audio: "aac") == nil)
}

@Test func preferencesRememberEngineAndAudioOffset() throws {
    let name = "kinofin-tests-\(UUID().uuidString)"
    let defaults = try #require(testDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let prefs = Preferences(defaults: defaults)
    #expect(prefs.engineSetting == .automatic)
    prefs.engineSetting = .mpv
    #expect(prefs.engineSetting == .mpv)
    #expect(prefs.engine(for: "s1/show") == nil)
    prefs.setEngine(.mpv, for: "s1/show")
    #expect(prefs.engine(for: "s1/show") == .mpv && prefs.engine(for: "s1/other") == nil)
    prefs.setEngine(nil, for: "s1/show")
    #expect(prefs.engine(for: "s1/show") == nil)
    prefs.setAudioOffset(0.15, for: "s1/show")
    #expect(prefs.audioOffset(for: "s1/show") == 0.15)
    prefs.setAudioOffset(0, for: "s1/show")
    #expect(prefs.audioOffset(for: "s1/show") == 0)
    #expect(defaults.dictionary(forKey: "audioOffsets")?["s1/show"] == nil)
}
