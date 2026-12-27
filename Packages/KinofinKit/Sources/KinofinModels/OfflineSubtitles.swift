import Foundation

/// Text sidecars saved by DownloadStore. SRT/WebVTT and ASS/SSA share one timed representation.
public struct OfflineSubtitle: Equatable, Sendable {
    public let start: Double
    public let end: Double
    /// As the file has it. Made into its cue when it is due: a film's fifteen hundred at once held the main thread for
    /// 60 ms at Play, on an old iPhone three times that.
    private let written: String, isASS: Bool
    /// The line as mpv would hand it over: the same file looks the same in either player.
    var cue: SubtitleCue {
        // Braces with no code in them are the maker's notes in ASS.
        SubtitleCue(ass: isASS ? written.replacingOccurrences(of: #"\{[^\\}]*\}"#, with: "", options: .regularExpression)
            : written.replacingOccurrences(of: "<([ib])>", with: #"{\\$1\1}"#, options: .regularExpression)
                .replacingOccurrences(of: "</([ib])>", with: #"{\\$1\0}"#, options: .regularExpression)
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">"))
    }
    public var text: String { String(cue.text.characters) }
    public static func parse(_ text: String, format: String) -> [Self] {
        func time(_ value: String) -> Double? {
            let parts = value.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".").split(separator: ":").compactMap { Double($0) }
            guard (2...3).contains(parts.count) else { return nil }
            return parts.reduce(0) { $0 * 60 + $1 }
        }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        var cues: [Self] = []
        if ["ass", "ssa"].contains(format.lowercased()) {
            for line in lines where line.hasPrefix("Dialogue:") {
                let fields = line.dropFirst(9).split(separator: ",", maxSplits: 9, omittingEmptySubsequences: false).map(String.init)
                guard fields.count == 10, let start = time(fields[1]), let end = time(fields[2]), end > start else { continue }
                cues.append(Self(start: start, end: end, written: fields[9], isASS: true))
            }
        } else {
            for i in lines.indices where lines[i].contains("-->") {
                let stamps = lines[i].components(separatedBy: "-->")
                guard stamps.count == 2, let start = time(stamps[0]), let stamp = stamps[1].split(separator: " ").first,
                    let end = time(String(stamp)), end > start else { continue }
                // A blank line ends the cue, spaces or not: one with spaces would take in the next cue.
                let body = lines.dropFirst(i + 1).prefix { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: "\n")
                cues.append(Self(start: start, end: end, written: body, isASS: false))
            }
        }
        return cues.sorted { $0.start < $1.start }
    }
}
