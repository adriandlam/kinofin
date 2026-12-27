import Foundation
import KinofinKit
@testable import KinofinModels
import Testing

@Suite struct CrashReportsTests {
    private func store() -> CrashReportStore {
        CrashReportStore(directory: URL.temporaryDirectory.appending(path: "kinofin-tests-crash-\(UUID())"))
    }

    @Test func theStoreKeepsTheNewestFewAndDropsTheOldest() throws {
        let store = store()
        defer { store.removeAll() }
        for second in [5.0, 1, 4, 2, 3] {
            store.save(Data("\(Int(second))".utf8), at: Date(timeIntervalSince1970: second))
        }
        let kept = try store.saved.map { String(decoding: try Data(contentsOf: $0), as: UTF8.self) }
        #expect(kept == ["3", "4", "5"])
        store.removeAll()
        #expect(store.saved.isEmpty)
    }

    /// The note from the launch after the crash, whatever has played or launched since the report came.
    @Test func thePlaybackOfTheCrashedRunIsKeptWithItsReport() {
        let store = store()
        defer { store.removeAll() }
        #expect(store.play == nil)
        let crashed = LastPlayback(engine: .mpv, method: .transcode, reasons: [], video: "hevc", minute: 62)
        store.save(Data("{}".utf8), play: crashed)
        #expect(CrashReportStore(directory: store.directory).play == crashed)
        #expect(store.saved.count == 1, "the note isn't a payload")
        store.removeAll()
        #expect(store.play == nil)
    }

    @Test func theReportIsTheDiagnosticsThenEachPayloadScrubbed() async {
        let payload = Data(#"{"exceptionReason": "GET https://home.example.com/Items?api_key=SECRET failed"}"#.utf8)
        let text = await CrashReports.text(diagnostics: "Kinofin 1.0 (1)\niOS 26.2\n", payloads: [payload, Data("{}".utf8)])
        #expect(text.hasPrefix("Kinofin 1.0 (1)\niOS 26.2\n"))
        #expect(text.contains("Crash report 1 of 2:\n{\"exceptionReason\": \"GET <server>/Items failed\"}"))
        #expect(text.contains("Crash report 2 of 2:\n{}"))
        #expect(!text.contains("SECRET") && !text.contains("home.example.com"))
    }

    @Test func escapedAddressesBareIPsAndSavedHostsAreScrubbed() async {
        let payload = Data(#"{"reason": "https:\/\/away.example.net\/Items failed; 192.168.1.5:8096 refused; media.lan down"}"#.utf8)
        let text = await CrashReports.text(diagnostics: "", payloads: [payload], hosts: ["media.lan"])
        #expect(!text.contains("away.example.net") && !text.contains("192.168.1.5") && !text.contains("media.lan"))
        #expect(text.contains("<address>:8096"))
    }

    /// A link has no attachment, so the report is the mail's text. Too long for a mail site, it loses its oldest errors.
    @Test func withoutMailTheReportIsInTheMailsText() throws {
        func body(_ link: URL) throws -> String {
            let items = try #require(URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems)
            #expect(items.first == URLQueryItem(name: "subject", value: "Kinofin feedback 1.0"))
            return try #require(items.last?.value)
        }
        let short = SupportMail.mailto(subject: "Kinofin feedback 1.0", text: "Kinofin & more\n\nRecent errors: none\n")
        #expect(short.absoluteString.hasPrefix("mailto:support@kinofin.com?subject=Kinofin%20feedback%201.0&body=%0D%0A"))
        #expect(try body(short) == "\r\n\r\nKinofin & more\r\n\r\nRecent errors: none\r\n")

        let errors = (1...20).map { "10:21:\($0) library: " + String(repeating: "é ", count: 100) }
        let long = SupportMail.mailto(
            subject: "Kinofin feedback 1.0", text: "Kinofin\n\nRecent errors:\n" + errors.joined(separator: "\n") + "\n")
        #expect(long.absoluteString.count <= 6_000)
        let left = try body(long)
        #expect(left.hasPrefix("\r\n\r\nKinofin\r\n\r\nRecent errors:\r\n10:21:1"))
        #expect(left.contains(errors[19]) && !left.contains(errors[0]))

        // Some mail apps read a "+" as a space. A line too long by itself goes, and there may be no errors to drop.
        #expect(SupportMail.mailto(subject: "a", text: "HDR10+").absoluteString.hasSuffix("HDR10%2B"))
        let huge = String(repeating: "x", count: 9_000)
        #expect(try body(SupportMail.mailto(subject: "Kinofin feedback 1.0", text: "Recent errors:\n" + huge))
            == "\r\n\r\nRecent errors:")
        #expect(try body(SupportMail.mailto(subject: "Kinofin feedback 1.0", text: huge)) == "\r\n\r\n" + huge)
    }
}
