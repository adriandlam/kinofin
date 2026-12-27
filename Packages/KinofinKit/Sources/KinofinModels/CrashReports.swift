import Foundation
import KinofinKit
import MetricKit
import Observation

/// Crash reports, sent only by the person's own choice (owner, 2026-12-14): no analytics, no SDK, no server of ours.
/// MetricKit hands the app the system's own crash diagnostics; they're kept here until the next launch asks once
/// whether to mail them, and go either way.
public enum CrashReports {
    public static let title = "Kinofin Quit Unexpectedly"
    public static let message = "You can send a report to the developer to help fix the problem. It contains the "
        + "crash’s call stack, the device model, the app, system and server versions, how the last title played and "
        + "recent errors. No titles, names, addresses or accounts."
    public static let decline = "Don’t Send"
    public static let send = "Send Report…"

    /// The attachment: the diagnostics text (already scrubbed), then each of MetricKit's payloads as it gave them, with
    /// any address or token an exception's reason might quote scrubbed the same way. Off the main thread: a payload has
    /// thousands of lines, and each is searched for every name.
    @concurrent public static func text(diagnostics: String, payloads: [Data], hosts: [String] = []) async -> String {
        var parts = [diagnostics]
        for (index, payload) in payloads.enumerated() {
            let json = String(decoding: payload, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
                .map { DiagnosticsReport.scrub(String($0), hosts: hosts) }.joined(separator: "\n")
            parts.append("Crash report \(index + 1) of \(payloads.count):\n\(json)\n")
        }
        return parts.joined(separator: "\n")
    }
}

/// The payloads kept for asking about, oldest dropped past `limit`: a crash loop leaves a few, not hundreds.
public struct CrashReportStore: Sendable {
    public static let limit = 3
    let directory: URL
    private var playFile: URL { directory.appending(path: "playback") }

    public init(directory: URL = ApplicationData.directory.appending(path: "Crash Reports")) {
        self.directory = directory
    }

    /// Oldest first: names start with the time saved, in milliseconds, zero-padded.
    public var saved: [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// How playback stood in the run that crashed: kept with the payloads, as a report can wait past the launch it
    /// came on, and what plays meanwhile writes its own note.
    public var play: LastPlayback? {
        (try? Data(contentsOf: playFile)).flatMap { try? JSONDecoder().decode(LastPlayback.self, from: $0) }
    }

    public func save(_ json: Data, play: LastPlayback? = nil, at date: Date = .now) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = String(format: "%015lld-", Int64(date.timeIntervalSince1970 * 1000)) + UUID().uuidString + ".json"
        try? json.write(to: directory.appending(path: name), options: .atomic)
        if let play { try? JSONEncoder().encode(play).write(to: playFile, options: .atomic) }
        for old in saved.dropLast(Self.limit) { try? FileManager.default.removeItem(at: old) }
    }

    public func removeAll() { try? FileManager.default.removeItem(at: directory) }
}

/// Subscribes to MetricKit at launch and holds the reports to ask about.
///
/// MetricKit reports on its own schedule: usually on the launch after a crash, sometimes a day late, and on a sideloaded
/// install perhaps never. That's accepted (owner, 2026-12-14): a crash handler of our own would be far more code to
/// trust than a report that sometimes doesn't come.
@MainActor @Observable public final class CrashReporter: NSObject {
    public static let shared = CrashReporter()
    /// The payloads to ask about; empty when there's nothing to ask.
    public private(set) var pending: [Data] = []
    /// What the crash report says played. Read when the root view makes this, before anything can play: by the time
    /// Send is tapped another title may have written its own note.
    public var play: LastPlayback? { savedPlay ?? playAtLaunch }
    @ObservationIgnored private var savedPlay: LastPlayback?
    @ObservationIgnored private nonisolated let playAtLaunch = DiagnosticsReport.lastPlay()
    @ObservationIgnored nonisolated let store = CrashReportStore()
    @ObservationIgnored private var started = false

    nonisolated static var enabled: Bool {
        UserDefaults.standard.object(forKey: Preferences.Key.askCrashReports.rawValue) as? Bool ?? Preferences.Default.askCrashReports
    }

    public func start() {
        guard !started else { return }
        started = true
        MXMetricManager.shared.add(self)
        refresh()
    }

    /// Asked once, answered either way, or the switch turned off: the reports go.
    public func discard() {
        store.removeAll()
        pending = []
    }

    private func refresh() {
        let saved = store.saved
        guard Self.enabled, !saved.isEmpty else {
            if !Self.enabled { discard() }
            return
        }
        savedPlay = store.play
        pending = saved.compactMap { try? Data(contentsOf: $0) }
    }
}

extension CrashReporter: MXMetricManagerSubscriber {
    /// Hangs and the rest come in the same payloads; only those with a crash are kept. Delivered at launch as a rule, so
    /// asking as they arrive is still asking at launch.
    public nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        guard Self.enabled else { return }
        for payload in payloads where !(payload.crashDiagnostics ?? []).isEmpty {
            store.save(payload.jsonRepresentation(), play: playAtLaunch)
        }
        Task { @MainActor in self.refresh() }
    }
}

/// Mail to support: the subjects, the attachment's file and the link used when Mail isn't set up.
public enum SupportMail {
    public static let diagnosticsFilename = "Kinofin Diagnostics.txt"
    public static let crashFilename = "Kinofin Crash Report.txt"
    public static var version: String { KinofinInfo.version }
    public static var feedbackSubject: String { "Kinofin feedback \(version)" }
    public static var crashSubject: String { "Kinofin crash report \(version)" }

    /// A link can't carry a file, so `text` is in the mail itself, under room for the person's own words. Gmail's site
    /// takes an address of 8,000 characters and refuses one of 12,000 (measured 2026-12-24), and the browser's address
    /// is up to a quarter longer than the link. The oldest errors go first.
    public static func mailto(subject: String, text: String) -> URL {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        func link() -> URL {
            var parts = URLComponents()
            parts.scheme = "mailto"
            parts.path = KinofinInfo.supportEmail
            parts.queryItems = [
                URLQueryItem(name: "subject", value: subject),
                URLQueryItem(name: "body", value: "\r\n\r\n" + lines.joined(separator: "\r\n")),
            ]
            // Left as it is, a "+" can arrive as a space: "HDR10 ".
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacing("+", with: "%2B")
            return parts.url!
        }
        while link().absoluteString.count > 6_000, let errors = lines.firstIndex(of: "Recent errors:"),
            errors + 1 < lines.count
        {
            lines.remove(at: errors + 1)
        }
        return link()
    }

    /// `text` as a file in the temporary folder, for attaching.
    public static func file(_ text: String, named name: String) -> URL {
        let url = URL.temporaryDirectory.appending(path: name)
        try? Data(text.utf8).write(to: url, options: .atomic)
        return url
    }
}
