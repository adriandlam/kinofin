import Foundation
import KinofinKit

/// How fast a stream that hasn't played yet comes in. AVPlayer first fills a whole minute of one it thinks the link can't
/// carry: 90 s of spinner on a 3 Mbit/s line, with a 4 Mbps stream that would have kept stopping (2026-12-24). How long
/// the opening takes says nothing, as a server may be slow to start or convert a piece at a time. It sends nothing in
/// between, so only the seconds that arrive without a gap count, `KeepUpOffer.longStall` of them.
package struct OpeningPace {
    private var last: (bytes: Int64, at: Duration)?
    private var arriving = false
    private var bytes: Int64 = 0
    private var time = Duration.zero

    package init() {}

    /// The stream has moved `total` bytes by `now`, asked about once a second: its pace in bits per second, once known.
    package mutating func pace(total: Int64, now: Duration) -> Int? {
        defer { last = (total, now) }
        guard let last else { return nil }
        // The first second after a gap is only partly one of arriving.
        if arriving, total > last.bytes { (bytes, time) = (bytes + total - last.bytes, time + now - last.at) }
        arriving = total > last.bytes
        return time >= KeepUpOffer.longStall ? Int(Double(bytes) * 8 / (time / .seconds(1))) : nil
    }
}

/// What the link delivers while a title plays, read off the stream itself: one sample a tick (the bits that moved
/// over the 10 s of steady playback before it, from an engine that counts them), and the median of the last minute's
/// as the link's pace. Both players hold one, and a stall's step down fits to it.
///
/// A median, not the engine's own figure, because the server bursts the cache full at the opening and after every
/// seek, at whatever the link can take for a moment: mpv's fastest fill and AVPlayer's whole-session average both
/// carry that burst, read several times what the link sustains, and stepped down by one step at a time, a stall and a
/// reload each (owner, 2026-12-19: Original keeps shrinking by itself on a slow link, but from a better test than one
/// early sample). A tick taken while the cache was full reads the file's pace, not the link's, so a sample can only
/// be low: the step it leads to is a safe one, and the roomy offer brings the original back.
public struct LinkGauge: Equatable, Sendable {
    /// A minute of 10 s ticks: long enough to outvote one burst, short enough to follow a train into a tunnel.
    public static let window = 6

    public private(set) var samples: [Int] = []

    public init() {}

    /// A tick's delivered rate, bits per second; nothing moved is no sample.
    public mutating func add(_ bitsPerSecond: Int) {
        guard bitsPerSecond > 0 else { return }
        samples = Array((samples + [bitsPerSecond]).suffix(Self.window))
    }

    /// The link's pace; nil until a tick has been sampled.
    public var median: Int? {
        guard !samples.isEmpty else { return nil }
        let sorted = samples.sorted()
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }

    /// What a step down fits to: the lower of the stream's own deliveries and what the engine reckons, then what the
    /// server was remembered to stream at. A burst only inflates the engine's figure, so one under the median is a link
    /// that has slowed: a stream that keeps stalling has no steady tick to say so, and the fast minute before it
    /// walked quality down a step, a stall and a reload at a time.
    public func estimate(engine: Int?, remembered: Int?) -> Int? {
        [median, engine].compactMap { $0 }.min() ?? remembered
    }

    /// `AutomaticKeepUp.stepDown` with the gauge's estimate: the stall history decides whether, the link's pace how far.
    public func stepDown(
        starvedWaits: Int, longWait: Bool, manual: Bool, downloaded: Bool, current: Int, engine: Int?, remembered: Int?
    ) -> Int? {
        AutomaticKeepUp.stepDown(
            starvedWaits: starvedWaits, longWait: longWait, manual: manual, downloaded: downloaded, current: current,
            observed: estimate(engine: engine, remembered: remembered))
    }
}
