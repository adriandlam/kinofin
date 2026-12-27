import Foundation

/// Settings › Playback › Quality. There is no Auto: Jellyfin sends one stream at one bitrate, so the person's choice
/// plays (owner, 2026-12-06: "should we remove auto then?"). Original still steps down by itself on a link that keeps
/// stalling (owner, 2026-12-19: `LinkGauge`).
public enum Quality: Hashable, Sendable {
    /// The original, whatever the connection.
    case original
    /// At most this many bits per second, and only when the server converts the file anyway.
    case limit(Int)

    /// As Settings stores it: zero Original, else the limit. The Auto saved before (below zero) reads as Original.
    public init(stored: Int) { self = stored <= 0 ? .original : .limit(stored) }

    public var stored: Int {
        switch self {
        case .original: 0
        case .limit(let bits): bits
        }
    }
}

/// What a connection to a server carries, in bits per second, and the lighter stream that fits it. Jellyfin sends one
/// stream at one bitrate, so nothing adapts as an HLS ladder would: Kinofin remembers what playback saw each server
/// carry. The Mac offers a lighter stream at the start; when playback keeps stalling, every player steps down by
/// itself (owner, 2026-12-19: `LinkGauge`) and may offer the original back.
public enum LinkSpeed {
    /// The bitrates a conversion is asked for, highest first.
    public static let steps = [80, 60, 40, 30, 20, 15, 12, 8, 6, 4, 3, 2, 1].map { $0 * 1_000_000 }

    /// What a link measured at `measured` plays without stopping to wait: four fifths of it, the rest left for the
    /// scenes that weigh more than the file's average and for whatever else is using the connection.
    public static func budget(_ measured: Int) -> Int { measured / 5 * 4 }

    /// What a server is remembered to stream at, with playback's latest `sample` in: a quarter of the way to it, so
    /// one slow evening moves it and doesn't replace it.
    public static func remember(_ old: Int?, _ sample: Int) -> Int { old.map { ($0 * 3 + sample) / 4 } ?? sample }

    /// What to offer at a title's start, from what the server is remembered to stream at: a stream that fits, when
    /// `rate` is under seven tenths of the `bitrate` it would send; nil when it keeps up.
    public static func startOffer(bitrate: Int, rate: Int) -> Int? {
        rate * 10 < bitrate * 7 ? lower(than: bitrate, observed: rate) : nil
    }

    /// "3.2 Mbps" under 10, "23 Mbps" over.
    public static func text(_ bits: Int) -> String {
        let mbit = Double(bits) / 1_000_000
        return (mbit < 10 ? String(format: "%.1f", mbit) : String(Int(mbit.rounded()))) + " Mbps"
    }

    /// The least one offer goes to from above it: a watchable 1080p. A link seen at 2.4 Mbit/s offered 1 Mbps (owner,
    /// 2026-12-06); a second offer, once that one stalls too, can go under it.
    public static let floor = 4_000_000

    /// What a title starts at when a speed test read `measured`: what fits, not under `floor`. The test is short and can
    /// read far under the line: a show came at 0.7 Mbps over one that carries ten or more (owner, 2026-12-23). On a line
    /// that really is that slow, playback steps down by itself.
    public static func start(_ measured: Int) -> Int { max(budget(measured), floor) }

    /// After playback has kept stopping to wait: the step under what was playing that fits what the link was seen
    /// to carry meanwhile, not under `floor`. nil at the last step.
    public static func lower(than current: Int, observed: Int?) -> Int? {
        let fit = steps.first { $0 < current && $0 <= (observed.map(budget) ?? current) }
        return current > floor ? max(fit ?? floor, floor) : fit
    }
}
