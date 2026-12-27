import AVFoundation
import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@testable import KinofinModels

/// A chosen style replaces whatever the line came with; following the system keeps it.
@Test func aChosenStyleReplacesTheLinesOwn() {
    let cue = SubtitleCue(text: AttributedString("A line"))
    #expect(cue.styled(nil) == cue)
    let styled = cue.styled(
        SubtitleStyle(size: .large, color: .yellow, background: .solid, edge: .outline, font: .serif))
    #expect(styled.size == 0.047 && styled.color == [1, 1, 1, 0] && styled.background == [1, 0, 0, 0])
    #expect(styled.outlined && !styled.shadowed && styled.font == .serif && styled.text == cue.text)
    #expect(cue.styled(SubtitleStyle(edge: .dropShadow)).shadowed)
}

private func words(_ cues: [SubtitleCue]) -> [String] { cues.map { String($0.text.characters) } }

/// The words in italics and in bold, a run each.
private func styled(_ cue: SubtitleCue?) -> [String] {
    (cue?.text.runs ?? AttributedString().runs).compactMap { run in
        guard let cue, let intent = run.inlinePresentationIntent else { return nil }
        let marks = (intent.contains(.emphasized) ? "i" : "") + (intent.contains(.stronglyEmphasized) ? "b" : "")
        return marks + ":" + String(cue.text[run.range].characters)
    }
}

/// mpv hands every text format over as ASS. Its codes never show as words, and what the app draws keeps the italics, the
/// bold and a place at the top; the file's colours and fonts give way to the person's.
@Test func mpvsLinesReadAsAVPlayersDo() {
    func lines(_ ass: String) -> [SubtitleCue] { SubtitleCue.lines(ass: ass, system: SubtitleStyle()) }
    // Two at once, one of them on two rows.
    let both = lines("Keep the lamp lit\\Nuntil I’m back.\nWhatever you hear.")
    #expect(words(both) == ["Keep the lamp lit\nuntil I’m back.", "Whatever you hear."])
    let marked = lines(#"{\i1}Keep{\i0} the {\b1}lamp{\b0} {\i1}{\b1}lit{\r}."#)
    #expect(styled(marked.first) == ["i:Keep", "b:lamp", "ib:lit"])
    #expect(styled(lines(#"{\i1}Keep the\Nlamp lit"#).first) == ["i:Keep the\nlamp lit"])
    let sign = lines(#"{\an8}HARBOUR OFFICE"#)
    #expect(words(sign) == ["HARBOUR OFFICE"] && sign[0].top && !lines("HARBOUR OFFICE")[0].top)
    #expect(lines(#"{\an7\fad(200,200)\i1}Pier 4"#).map(\.top) == [true])
    #expect(words(lines(#"{\c&H00FFFF&\fnArial\fs20}Keep\hit{\c} lit"#)) == ["Keep it lit"])
    // Braces that hold no code are words, however the file wrote them.
    #expect(words(lines(#"\{sighs\} {laughs} \{{}ends"#)) == ["{sighs} {laughs} {ends"])
    #expect(lines("").isEmpty && lines(#"{\i1}{\i0}"#).isEmpty)
}

/// With no style chosen they come in the system's caption style, as AVPlayer's do; the default font is left to the view
/// (medium read "thick": owner, 2026-12-06).
@Test func mpvsLinesComeInTheSystemsStyle() {
    let line = SubtitleCue.lines(ass: "A line", system: SubtitleStyle(size: .large, color: .yellow, font: .serif))[0]
    #expect(line.size == 0.047 && line.color == [1, 1, 1, 0] && line.font == .serif)
    #expect(SubtitleCue.lines(ass: "A line", system: SubtitleStyle())[0].font == nil)
}

/// Jellyfin 10.11 writes `{\an8}` into the words of the WebVTT it serves for SRT and ASS; 12 writes a place.
@Test func aServedLinesPlaceIsNotReadOut() {
    let sign = SubtitleCue(NSAttributedString(string: #"{\an8}HARBOUR OFFICE"#))
    #expect(words([sign]) == ["HARBOUR OFFICE"] && sign.top)
    #expect(words([SubtitleCue(NSAttributedString(string: "{sighs} A line"))]) == ["{sighs} A line"])
}

/// A downloaded file's lines, whichever player has them.
@Test func aDownloadedFilesLinesKeepTheirItalicsAndPlace() {
    func lines(_ text: String, _ format: String) -> [SubtitleCue] {
        OfflineSubtitle.parse(text, format: format).map(\.cue)
    }
    let srt = lines("1\n00:00:01,000 --> 00:00:02,000\n{\\an8}<i>Keep the</i> lamp &lt;lit&gt;\n", "srt")
    #expect(words(srt) == ["Keep the lamp <lit>"])
    #expect(styled(srt.first) == ["i:Keep the"] && srt.first?.top == true)
    let row = #"Dialogue: 0,0:00:01.00,0:00:02.00,Default,,0,0,0,,{to do}{\an8\i1}Keep, the\Nlamp{\i0} lit"#
    let ass = lines(row, "ass")
    #expect(words(ass) == ["Keep, the\nlamp lit"])
    #expect(styled(ass.first) == ["i:Keep, the\nlamp"] && ass.first?.top == true)
}

/// mpv draws what the app can't: pictures, ASS in its own look, and everything in Picture in Picture.
@Test func whoDrawsMPVsSubtitles() {
    for codec in ["ass", "hdmv_pgs_subtitle", "dvd_subtitle", "dvb_subtitle", "xsub"] {
        #expect(SubtitleDrawing.mpvDraws(codec: codec, pictureInPicture: false), "\(codec)")
    }
    for codec in ["subrip", "webvtt", "mov_text", nil] {
        #expect(!SubtitleDrawing.mpvDraws(codec: codec, pictureInPicture: false))
        #expect(SubtitleDrawing.mpvDraws(codec: codec, pictureInPicture: true))
    }
}

/// A 2.39:1 film filling an iPhone's 2.17:1 screen: mpv would draw its pictures a tenth larger than when it is fitted. A
/// 16:9 one is as tall as the screen either way, and mpv sizes ASS right by itself.
@Test func fillScreenDoesNotEnlargeMPVsPictures() {
    func scale(_ codec: String?, fills: Bool = true, film: Double) -> Double {
        SubtitleDrawing.mpvScale(codec: codec, fills: fills, screen: 874.0 / 402, film: film)
    }
    #expect(abs(scale("hdmv_pgs_subtitle", film: 2.39) - 0.91) < 0.001)
    #expect(scale("hdmv_pgs_subtitle", film: 16.0 / 9) == 1 && scale("hdmv_pgs_subtitle", film: 0) == 1)
    #expect(scale("hdmv_pgs_subtitle", fills: false, film: 2.39) == 1 && scale("ass", film: 2.39) == 1)
}

/// A Blu-ray line on a 16:9 film on an iPad's 4:3 screen: fitted, with Fill Screen, which moves it and never enlarges it,
/// and lifted clear of the controls.
@Test func aPictureSubtitleKeepsItsSizeWhenThePictureFillsTheScreen() {
    let line = PGSImage(x: 1080, y: 900, width: 400, height: 60, rgba: [])
    let sign = PGSImage(x: 760, y: 90, width: 400, height: 60, rgba: [])
    let set = PGSDisplaySet(start: 0, end: nil, screenWidth: 1920, screenHeight: 1080, images: [line, sign])
    func rounded(_ r: CGRect) -> [Double] {
        [r.minX, r.minY, r.width, r.height].map { (Double($0) * 10).rounded() / 10 }
    }
    let fitted = CGRect(x: 0, y: 129, width: 1024, height: 576)
    let filled = CGRect(x: 0, y: 0, width: 1024, height: 768)
    #expect(rounded(set.frame(of: line, on: fitted, fitted: 576)) == [576, 609, 213.3, 32])
    // The same size, its middle where the enlarged picture has it.
    #expect(rounded(set.frame(of: line, on: filled, fitted: 576)) == [632.9, 645.3, 213.3, 32])
    // The lines at the bottom move up; a sign at the top stays.
    #expect(rounded(set.frame(of: line, on: fitted, fitted: 576, lift: 80)) == [576, 529, 213.3, 32])
    #expect(set.frame(of: sign, on: fitted, fitted: 576, lift: 80) == set.frame(of: sign, on: fitted, fitted: 576))
}

/// A line looks the same whichever player has the title, so the app draws it: on time or late, styled or not. Not in
/// Picture in Picture or on a TV over AirPlay, where only AVPlayer can.
@MainActor @Test func theAppDrawsTextSubtitlesWhereItCan() {
    func output(_ subtitles: TextSubtitles) -> AVPlayerItemLegibleOutput? {
        let item = AVPlayerItem(url: URL(string: "https://jellyfin.example.com/video.m3u8")!)
        subtitles.attach(to: item, of: AVPlayer())
        return item.outputs.compactMap { $0 as? AVPlayerItemLegibleOutput }.first
    }
    let subtitles = TextSubtitles(), first = output(subtitles)
    #expect(first?.suppressesPlayerRendering == true)
    subtitles.offset = 2
    subtitles.pictureInPicture = true
    #expect(first?.suppressesPlayerRendering == false)
    // A server whose stamps are ten seconds off: AVPlayer would draw every line that late.
    subtitles.serverShift = -10
    #expect(first?.suppressesPlayerRendering == true)
    subtitles.serverShift = 0
    // The next stream opens there too.
    #expect(output(subtitles)?.suppressesPlayerRendering == false)
    subtitles.pictureInPicture = false
    #expect(output(subtitles)?.suppressesPlayerRendering == true)
}

/// AVPlayer calls at no moment that passes while the main thread is busy, nor at one a seek skips, as here. The clock's
/// next tick shows the line all the same, and takes it away when its end was missed.
@MainActor @Test func aLineWhoseMomentWasMissedShowsAtTheNextTick() async throws {
    let subtitles = TextSubtitles()
    let player = AVPlayer(url: try fixtureFile("subtitles.mp4"))
    let item = try #require(player.currentItem)
    subtitles.attach(to: item, of: player)
    let output = try #require(item.outputs.compactMap { $0 as? AVPlayerItemLegibleOutput }.first)
    // The film's own lines stay out of it.
    item.remove(output)
    await waitUntil { item.status == .readyToPlay }
    func hand(_ lines: [String], at seconds: Double) {
        subtitles.legibleOutput(
            output, didOutputAttributedStrings: lines.map(NSAttributedString.init(string:)), nativeSampleBuffers: [],
            forItemTime: CMTime(seconds: seconds, preferredTimescale: 600))
    }
    hand(["French line"], at: 2)
    hand([], at: 4)
    for (seconds, shown) in [(1, []), (3, ["French line"]), (5, [])] as [(Int64, [String])] {
        await player.seek(to: CMTime(value: seconds, timescale: 1), toleranceBefore: .zero, toleranceAfter: .zero)
        subtitles.clockMoved()
        #expect(subtitles.cues.map { String($0.text.characters) } == shown)
    }
}

/// The style reaches the item AVPlayer plays, and leaves it when the system is followed again.
@MainActor @Test func theStyleReachesThePlayerItem() throws {
    let subtitles = TextSubtitles()
    let item = AVPlayerItem(url: URL(string: "https://jellyfin.example.com/video.m3u8")!)
    subtitles.attach(to: item, of: AVPlayer())
    #expect(item.textStyleRules == nil)
    subtitles.style = SubtitleStyle(color: .yellow)
    let rule = try #require(item.textStyleRules?.first)
    #expect(
        rule.textMarkupAttributes[kCMTextMarkupAttribute_ForegroundColorARGB as String] as? [Double] == [1, 1, 1, 0])
    subtitles.style = nil
    #expect(item.textStyleRules == nil)
}

/// In Picture in Picture and over AirPlay AVPlayer draws the style, at the size the phone's own lines have.
@MainActor @Test func thePhonesStyleReachesThePlayerItemAtItsSize() {
    let subtitles = TextSubtitles(scale: SubtitleStyle.touchScale)
    let item = AVPlayerItem(url: URL(string: "https://jellyfin.example.com/video.m3u8")!)
    subtitles.style = SubtitleStyle(size: .extraLarge)
    subtitles.attach(to: item, of: AVPlayer())
    let size = kCMTextMarkupAttribute_BaseFontSizePercentageRelativeToVideoHeight as String
    let share = item.textStyleRules?.first?.textMarkupAttributes[size] as? Double
    #expect(abs((share ?? 0) - 8.37) < 0.001)
}
