// Adapted from Loupe, the maintainer's own earlier app.
import Foundation

/// Counts display refreshes and the ones the main thread missed.
public struct FrameStats: Sendable, Equatable {
    public init() {}
    public private(set) var frames = 0
    public private(set) var dropped = 0
    private var previous: TimeInterval?

    public mutating func record(timestamp: TimeInterval, frameDuration: TimeInterval) {
        frames += 1
        defer { previous = timestamp }
        guard let previous, frameDuration > 0 else { return }
        let gap = timestamp - previous
        if gap > 1.5 * frameDuration { dropped += Int((gap / frameDuration).rounded()) - 1 }
    }

    public mutating func reset() { self = FrameStats() }
}
