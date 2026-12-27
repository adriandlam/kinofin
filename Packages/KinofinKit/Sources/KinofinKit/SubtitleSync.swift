import Foundation

/// The subtitle delay (the player's Subtitles panel): 100 ms a step, a minute at most either way, remembered for a show
/// (a film: for the title) on each server, since two servers' files needn't be cut alike. The panel's slider reaches
/// 5 s; its − and + buttons, and Z and X, go on to the limit.
public enum SubtitleSync {
    public static let step = 0.1
    /// The audio delay's step, half as long: lips a tenth of a second out are already seen to be.
    public static let audioStep = 0.05
    public static let limit = 60.0
    public static let sliderRange = -5.0...5.0

    /// `offset` moved `steps` steps. Counted in whole steps, so stepping back lands exactly on time.
    public static func stepped(_ offset: Double, by steps: Int, step: Double = SubtitleSync.step) -> Double {
        let most = Int((limit / step).rounded())
        let here = offset / step
        // A delay saved when a step was 50 ms can sit between two (0.25): a press goes to the next step, not past it.
        let between = abs(here - here.rounded()) > 0.25
        let start = !between || steps == 0 ? here.rounded() : here.rounded(steps > 0 ? .down : .up)
        let moved = min(max(Int(start) + steps, -most), most)
        // Divided, not multiplied: 3 / 10 is the Double 0.3, where 3 * 0.1 is 0.30000000000000004.
        return Double(moved) / (1 / step).rounded()
    }

    public static func key(serverID: String, seriesID: String?, itemID: String) -> String { "\(serverID)/\(seriesID ?? itemID)" }

    /// Seconds to move the subtitles a Jellyfin HLS stream carries, read from its master playlist: each WebVTT segment
    /// says where its lines fall with `X-TIMESTAMP-MAP=MPEGTS:<n>`, and AVPlayer shows them n / 90,000 s late. That
    /// suits MPEG-TS segments, but Kinofin's are fMP4 (`DeviceProfile`), which start at 0. Jellyfin 12.4 stamps every
    /// segment 900,000 (10 s late; jellyfin#16647); a server with the fix (jellyfin#17299) names its stamp in the
    /// subtitle URI, 0 for fMP4. 0 when the stream has no subtitles.
    public static func servedShift(masterPlaylist: String) -> Double {
        guard
            let line = masterPlaylist.split(whereSeparator: \.isNewline).first(where: {
                $0.hasPrefix("#EXT-X-MEDIA:") && $0.contains("TYPE=SUBTITLES")
            }),
            let uri = line.firstMatch(of: /URI="([^"]*)"/)?.1
        else { return 0 }
        let stamp = URLComponents(string: String(uri))?.queryItems?
            .first { $0.name.caseInsensitiveCompare("VttTimestampMapMpegts") == .orderedSame }?.value
        return -(stamp.flatMap(Double.init) ?? 900_000) / 90_000
    }
}

/// What text subtitles show when they are moved in time. AVPlayer hands over what is on screen from each moment on
/// (an empty list when a line ends), ahead of its time when asked; each is due at its own time plus the delay.
public struct CueTimeline<Cue: Sendable>: Sendable {
    private struct Change: Sendable {
        let at: Double
        let cues: [Cue]
    }

    /// How far behind the newest change one can still be owed: lines come up to the delay's limit ahead of their
    /// time and are shown up to the limit after it.
    private static var kept: Double { SubtitleSync.limit * 2 + 30 }
    private var changes: [Change] = []

    public init() {}

    public var count: Int { changes.count }

    /// What is on screen from `time` on. One from before those held (a skip back) replaces what was to come.
    public mutating func add(at time: Double, _ cues: [Cue]) {
        changes.removeAll { $0.at >= time || $0.at < time - Self.kept }
        changes.append(Change(at: time, cues: cues))
    }

    /// A seek: nothing from before it shows after it.
    public mutating func flush() { changes = [] }

    /// Every cue still owed, as `change` makes it.
    public mutating func restyle(_ change: (Cue) -> Cue) {
        changes = changes.map { Change(at: $0.at, cues: $0.cues.map(change)) }
    }

    /// What is on screen at `now`, the cues `offset` seconds late.
    public func shown(at now: Double, offset: Double) -> [Cue] {
        changes.last { $0.at + offset <= now }?.cues ?? []
    }

    /// The times after `now` at which what is shown changes.
    public func changes(after now: Double, offset: Double) -> [Double] {
        changes.map { $0.at + offset }.filter { $0 > now }
    }
}
