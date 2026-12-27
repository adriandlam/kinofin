import Foundation
import KinofinKit
import KinofinModels
import Testing

/// A log line pasted into a report names no server and carries no token: hosts go, and so do query strings.
@Test func diagnosticsLinesGiveNothingAway() {
    let line = #"Item m1 didn't load: Error Domain=NSURLErrorDomain NSErrorFailingURLStringKey=https://jellyfin.example.com:8920/Items/m1?userId=u1&api_key=SECRET"#
    #expect(DiagnosticsReport.scrub(line, hosts: []) == "Item m1 didn't load: Error Domain=NSURLErrorDomain NSErrorFailingURLStringKey=<server>/Items/m1")
    #expect(DiagnosticsReport.scrub(#"auth: MediaBrowser Client="Kinofin", Token="abc123""#, hosts: []) == #"auth: MediaBrowser Client="Kinofin", Token="<redacted>""#)
    #expect(DiagnosticsReport.scrub("stream /videos/i1/master.m3u8?VideoCodec=h264&api_key=SECRET started", hosts: []) == "stream /videos/i1/master.m3u8 started")
    #expect(DiagnosticsReport.scrub("jellyfin.example.com didn't answer. Why?", hosts: ["jellyfin.example.com"]) == "<server> didn't answer. Why?")
}

/// An error written with a `Logger` of its own, past `KinofinLog`, would be in no report.
@Test func everyErrorIsKeptForTheReport() throws {
    let others = try lines(in: "../../Sources", skipping: "KinofinLog.swift") { $0.contains("Logger(") }
    #expect(others.isEmpty, "\(others.joined(separator: "\n"))")
}

/// The report: this build and Mac, each server by number with its version, how the last title played and why, and
/// the errors.
@MainActor @Test func diagnosticsReadAsAReport() {
    let text = DiagnosticsReport.text(
        app: "Kinofin 0.1.0 (0.1.0)", system: "macOS Version 26.1 (Build 25B78)", servers: ["10.11.3", nil],
        play: LastPlayback(
            engine: .mpv, method: .transcode, reasons: ["VideoCodecNotSupported"], video: "hevc", audio: "eac3",
            subtitle: "pgssub", minute: 62), errors: ["10:21:03 library: Item m1 didn't load"])
    #expect(text == """
        Kinofin 0.1.0 (0.1.0)
        macOS Version 26.1 (Build 25B78)

        Server 1: Jellyfin 10.11.3, reachable
        Server 2: not reachable

        Playback: Transcoding, mpv, hevc, eac3, subtitles pgssub, from minute 62
        Why: The video format

        Recent errors:
        10:21:03 library: Item m1 didn't load

        """)
    let direct = LastPlayback(engine: .avPlayer, method: .directPlay, reasons: [])
    let quiet = DiagnosticsReport.text(app: "Kinofin", system: "macOS", servers: [], play: direct, errors: [])
    #expect(quiet.contains("Playback: Direct Play, AVPlayer, from minute 0\n\nRecent errors: none"))
    #expect(DiagnosticsReport.text(app: "Kinofin", system: "macOS", servers: [], play: nil, errors: []).contains("Playback: nothing yet"))
}
