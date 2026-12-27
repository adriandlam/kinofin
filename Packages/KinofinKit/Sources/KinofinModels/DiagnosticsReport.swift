import Foundation
import KinofinKit
import Network
import Synchronization

/// Copy Diagnostics (the Mac's Help menu) and Share Diagnostics (iOS's Settings › Help, and once a title or a server's
/// address has failed again): what a bug report needs, as plain text, with nothing in it that finds or opens a server.
public enum DiagnosticsReport {
    /// The button wherever it is, and what the share sheet calls the report.
    public static let share = String(localized: "Share Diagnostics…")
    public static let name = String(localized: "Kinofin Diagnostics")

    /// How the last title played, from UserDefaults: a crash report is put together on the next launch, so a note kept
    /// in memory is gone by then (TestFlight build 9, 2026-12-18: "Playback: nothing yet" for a crash mid-film).
    public static func lastPlay(in defaults: UserDefaults = .standard) -> LastPlayback? {
        defaults.data(forKey: Preferences.Key.lastPlayback.rawValue)
            .flatMap { try? JSONDecoder().decode(LastPlayback.self, from: $0) }
    }

    /// Written as each play session begins (a title, or a new stream for the same title).
    public static func note(_ play: LastPlayback, in defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(play), forKey: Preferences.Key.lastPlayback.rawValue)
    }

    /// Playback ended on purpose: the note stays, for a report sent after the player closed, and says so, so the title
    /// isn't blamed for a later crash. Only the player that wrote it: on the Mac the next episode's has written its own
    /// by the time the last one's picture has faded and it stops.
    public static func noteClosed(by player: UUID, in defaults: UserDefaults) {
        guard var play = lastPlay(in: defaults), play.player == player else { return }
        play.closed = true
        note(play, in: defaults)
    }

    /// The app and system lines, each server's version by number, how the last title played and why, the recent errors.
    /// `access`: what else is known of each server.
    public static func text(
        app: String, system: String, servers: [String?], access: [String] = [], play: LastPlayback?, errors: [String]
    ) -> String {
        var lines = [app, system, ""]
        // By number: a server's own name is often its machine's.
        for (number, version) in servers.enumerated() {
            lines.append("Server \(number + 1): " + (version.map { "Jellyfin \($0), reachable" } ?? "not reachable")
                + (number < access.count ? access[number] : ""))
        }
        if !servers.isEmpty { lines.append("") }
        if let play {
            lines.append("Playback\(play.closed == true ? " (closed)" : ""): " + play.summary)
            let picture = [play.picture, play.limit.map { "limited to " + LinkSpeed.text($0) }].compactMap { $0 }
            if !picture.isEmpty { lines.append("Picture: " + picture.joined(separator: ", ")) }
            if let choice = play.choice { lines.append("Player: " + choice) }
            let why = play.method == .directPlay ? [] : PlaybackDecision.reasonText(play.reasons)
            if !why.isEmpty { lines.append("Why: " + why.joined(separator: ", ")) }
            if let failure = play.failure { lines.append("Failed: " + failure) }
        } else {
            lines.append("Playback: nothing yet")
        }
        lines.append("")
        lines.append(errors.isEmpty ? "Recent errors: none" : "Recent errors:")
        lines += errors
        return lines.joined(separator: "\n") + "\n"
    }

    /// That a server needs more than Jellyfin's sign-in, never what: a header's name can tell whose it is.
    static func access(to server: URL) -> String {
        (ServerAccess.trusted(at: server) == nil ? "" : ", own certificate")
            + (ServerAccess.headers(at: server).isEmpty ? "" : ", custom headers")
    }

    /// The play method as the player's info panel says it.
    public static func method(_ method: PlayMethod?) -> String {
        method.map(PlayerInfoWords.playback) ?? "Starting"
    }

    /// Every address a server was looked for at in this run, for each report of this run to leave out. It may never have
    /// been saved, and nothing in a line says that "nas" is one.
    private static let asked = Mutex<Set<String>>([])
    static func hide(_ addresses: [URL]) { asked.withLock { $0.formUnion(addresses.flatMap(ServerAddress.names)) } }

    /// A URL keeps only its path: its host names a server, its query can carry a token. Tokens anywhere else go too,
    /// and so does any of `hosts` named on its own, as a whole word: a server called "media" leaves "multimedia" alone.
    public static func scrub(_ line: String, hosts: [String]) -> String {
        // JSON (MetricKit's crash payloads) escapes "/" as "\/": unescape first so the URL rule still sees "://".
        var s = line.replacingOccurrences(of: "\\/", with: "/")
        s = s.replacing(/[A-Za-z][A-Za-z0-9+.\-]*:\/\/[^\s\/"'<>]+/, with: "<server>")
        s = s.replacing(/\?[\w.\-]+=[^\s"'<>]*/, with: "")
        s = s.replacing(/(?i)(api_?key|access_?token|token)(["']?\s*[:=]\s*["']?)[^\s"',&]+/) { "\($0.1)\($0.2)<redacted>" }
        // The longest first: a path is often a word of the host, and would take it apart. In JSON a line break is "\n",
        // and that n no part of the word after it.
        for host in hosts.sorted(by: { $0.count > $1.count }) where !host.isEmpty {
            s = s.replacingOccurrences(
                of: "(?:(?<!\\w)|(?<=\\\\[nrt]))\(NSRegularExpression.escapedPattern(for: host))(?!\\w)",
                with: "<server>", options: [.regularExpression, .caseInsensitive])
        }
        // A bare IPv4 address left over (an error quoting "192.168.1.5:8096" without a scheme).
        s = s.replacing(/\b(?:\d{1,3}\.){3}\d{1,3}\b/, with: "<address>")
        // And an IPv6 one, however it is spelled. A time has colons too, so each is asked whether it is an address.
        return s.replacing(/(^|\W)([0-9A-Fa-f:]*:[0-9A-Fa-f:]*[0-9A-Fa-f])(?!\w)/) {
            IPv6Address(String($0.2)) == nil ? "\($0.0)" : "\($0.1)<address>"
        }
    }

    /// This run's last `limit` errors from Kinofin's own log. Earlier runs' need more than an app may read.
    public static func recentErrors(limit: Int = 20) -> [String] {
        KinofinLog.errors.suffix(limit).map {
            "\($0.date.formatted(date: .omitted, time: .standard)) \($0.category): \($0.text)"
        }
    }

    public static var app: String {
        let info = Bundle.main.infoDictionary
        let version = KinofinInfo.version
        return "Kinofin \(version) (\(info?["CFBundleVersion"] as? String ?? version))"
    }

    /// "Mac16,1, macOS Version 26.2 (Build …)" or "iPhone18,1, iOS 26.2 (Build …)": what a device can decode, and how
    /// much memory it has, goes by its model.
    public static var system: String {
        let version = ProcessInfo.processInfo.operatingSystemVersionString
        #if os(macOS)
        return "\(model("hw.model")), macOS \(version)"
        #else
        return "\(model("hw.machine")), iOS \(version.replacingOccurrences(of: "Version ", with: ""))"
        #endif
    }

    private static func model(_ name: String) -> String {
        var (bytes, size) = ([UInt8](repeating: 0, count: 64), 64)
        sysctlbyname(name, &bytes, &size, nil, 0)
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }

    /// Each server asked for its version, 3 s at most: one that doesn't answer is written down as not reachable
    /// rather than holding up the report. None is fine: whoever can't sign in has none. `hosts`: every address the
    /// servers were reached at, scrubbed from the log.
    public static func make(
        servers: [JellyfinClient], hosts: [String], play: LastPlayback? = lastPlay(),
        log: @Sendable () -> [String] = { recentErrors() }
    ) async -> String {
        let errors = log()
        var versions = [String?](repeating: nil, count: servers.count)
        await withTaskGroup(of: (Int, String?).self) { group in
            for (index, client) in servers.enumerated() {
                group.addTask {
                    await withTaskGroup(of: String?.self) { race in
                        race.addTask { try? await client.publicInfo().version }
                        race.addTask {
                            try? await Task.sleep(for: .seconds(3))
                            return nil
                        }
                        let first = await race.next() ?? nil
                        race.cancelAll()
                        return (index, first)
                    }
                }
            }
            for await (index, version) in group { versions[index] = version }
        }
        let names = Array(asked.withLock { $0 }.union(hosts))
        return text(app: app, system: system, servers: versions, access: servers.map { access(to: $0.baseURL) }, play: play,
            errors: errors.map { scrub($0, hosts: names) })
    }
}

/// What a crash report needs to know about the stream that was playing, and nothing that names the title, the server
/// or the person: the engine and why that one, how the server served it, the file's container and codecs by their server
/// names, its picture, the minute it started at, and why it failed.
public struct LastPlayback: Codable, Equatable, Sendable {
    /// Both nil for a title that never opened.
    public var engine: Engine?
    public var method: PlayMethod?
    public var reasons: [String]
    public var container: String?
    public var video: String?
    public var audio: String?
    /// The subtitle stream's codec ("subrip", "pgssub"); nil with subtitles off.
    public var subtitle: String?
    public var minute: Int
    /// The player was closed on purpose. Optional, as `player` is, so notes saved before it still decode.
    public var closed: Bool?
    /// Which player wrote it, made up for each one; never in the report.
    public var player: UUID?
    /// Why it couldn't play, or play on, by domain and number (`PlaybackFailure.facts`); nil while nothing is wrong.
    public var failure: String?
    /// The file's picture and bit rate: "3840x2160, HDR10, 10-bit, 62 Mbps".
    public var picture: String?
    /// The bit rate the stream was to stay under.
    public var limit: Int?
    /// Why this player, or why this stream, as Playback Info says it.
    public var choice: String?

    public init(
        engine: Engine? = nil, method: PlayMethod? = nil, reasons: [String] = [], container: String? = nil,
        video: String? = nil, audio: String? = nil, subtitle: String? = nil, minute: Int = 0, failure: String? = nil
    ) {
        (self.engine, self.method, self.reasons) = (engine, method, reasons)
        (self.video, self.audio, self.subtitle, self.minute, self.failure) = (video, audio, subtitle, minute, failure)
        self.container = container.flatMap { sent in
            let names = sent.lowercased().split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            return Self.containers.isSuperset(of: names) ? sent : nil
        }
    }

    /// The server's names for them, and files' own. A film kept as a folder has neither: Jellyfin then sends whatever
    /// follows the last full stop of the folder's name, " Strangelove (1964)", so nothing else is taken for one.
    private static let containers: Set<String> = [
        "mkv", "matroska", "webm", "mp4", "m4v", "m4a", "mov", "3gp", "3g2", "mj2", "avi", "divx", "ts", "mts", "m2ts",
        "mpegts", "mpg", "mpeg", "vob", "iso", "wmv", "asf", "flv", "ogg", "ogv", "ogm", "rm", "rmvb", "wtv", "strm",
    ]

    /// From what the player opened: the chosen audio and subtitle tracks by stream index, the start in ticks.
    public init(
        engine: Engine? = nil, method: PlayMethod? = nil, reasons: [String] = [], container: String? = nil,
        streams: [MediaStream], audio: Int?, subtitle: Int?, ticks: Int64, player: UUID? = nil, bitrate: Int? = nil,
        limit: Int? = nil, choice: String? = nil
    ) {
        // A Smaller download has tracks of its own, so the number can belong to a subtitle there.
        let audioStream = streams.first { $0.index == audio && $0.type == .audio } ?? streams.first { $0.type == .audio }
        let video = streams.first { $0.type == .video }
        self.init(
            engine: engine, method: method, reasons: reasons, container: container,
            video: video?.codec, audio: audioStream?.codec,
            subtitle: streams.first { $0.index == subtitle && $0.type == .subtitle }?.codec,
            minute: Int((Double(ticks) / Double(PlaybackClock.tick) / 60).rounded()))
        (self.player, self.limit, self.choice) = (player, limit, choice)
        picture = [
            video.flatMap { video in video.width.flatMap { width in video.height.map { "\(width)x\($0)" } } },
            video.flatMap(MediaWording.dynamicRange), video?.bitDepth.map { "\($0)-bit" }, bitrate.map(LinkSpeed.text),
        ].compactMap { $0 }.joined(separator: ", ").nilIfEmpty
    }

    /// "Direct Play, mpv, mkv, hevc, eac3, subtitles pgssub, from minute 62".
    public var summary: String {
        var parts = [DiagnosticsReport.method(method)]
        parts += [engine.map(PlayerInfoWords.engine), container, video, audio].compactMap { $0 }
        if let subtitle { parts.append("subtitles \(subtitle)") }
        parts.append("from minute \(minute)")
        return parts.joined(separator: ", ")
    }
}
