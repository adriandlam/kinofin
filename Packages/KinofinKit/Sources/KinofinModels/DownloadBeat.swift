import Foundation

/// How often a running download reaches the screen. URLSession calls many times a second, and each write to
/// the observed list redraws every view that reads it.
public enum DownloadBeat {
    /// Bytes and the free-space check.
    public static let progress: TimeInterval = 1
    /// The time left, so its words don't flicker.
    public static let estimate: TimeInterval = 5

    public static func due(since last: Date?, now: Date, every: TimeInterval) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last) >= every
    }
}

/// A download's speed over about the last fifteen seconds; none until ten seconds are measured.
public struct DownloadSpeed: Sendable {
    public static let window: TimeInterval = 15
    public static let least: TimeInterval = 10
    private var samples: [(at: Date, bytes: Int64)]

    public init(at: Date, bytes: Int64) { samples = [(at, bytes)] }

    public mutating func add(_ bytes: Int64, at: Date) {
        // After a break the speed is measured afresh: counted in, a server away for minutes made hours of the last seconds.
        if let last = samples.last, at.timeIntervalSince(last.at) >= Self.window { samples = [] }
        samples.append((at, bytes))
        // The oldest kept sample is the last one at or before the window's start, so the span covers the window.
        while samples.count > 2, at.timeIntervalSince(samples[1].at) >= Self.window { samples.removeFirst() }
    }

    /// Whether bytes came within the window.
    public func isMoving(at now: Date) -> Bool {
        samples.last.map { now.timeIntervalSince($0.at) < Self.window } ?? false
    }

    /// Bytes a second, or nil before ten seconds.
    public var rate: Double? {
        guard let first = samples.first, let last = samples.last else { return nil }
        let span = last.at.timeIntervalSince(first.at)
        guard span >= Self.least else { return nil }
        return Double(max(last.bytes - first.bytes, 0)) / span
    }
}
