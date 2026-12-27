// Adapted from Loupe, the maintainer's own earlier app.
import Foundation
import KinofinKit

@MainActor public final class FrameMeter {
    public init() {}
    public private(set) var stats = FrameStats()
    /// Called once per display refresh, after recording.
    public var onFrame: ((_ frameDuration: TimeInterval) -> Void)?

    public func record(timestamp: TimeInterval, frameDuration: TimeInterval) {
        stats.record(timestamp: timestamp, frameDuration: frameDuration)
        onFrame?(frameDuration)
    }

    public func reset() { stats.reset() }
}
