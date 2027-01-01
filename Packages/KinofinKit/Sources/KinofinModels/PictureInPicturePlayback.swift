import CoreMedia

public enum PictureInPicturePlayback {
    /// `live`: a TV channel. iOS then shows its own live mark and no scrubber.
    public static func timeRange(duration: Double, live: Bool = false) -> CMTimeRange {
        if live { return CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity) }
        guard duration.isFinite, duration > 0 else { return .invalid }
        return CMTimeRange(start: .zero, duration: mediaTime(duration, duration: nil) ?? .invalid)
    }

    public static func mediaTime(_ seconds: Double, duration: Double?) -> CMTime? {
        guard seconds.isFinite else { return nil }
        let end = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? .infinity
        let time = CMTime(seconds: min(max(0, seconds), end), preferredTimescale: 60_000)
        return time.isNumeric ? time : nil
    }

    public static func skipOffset(_ interval: CMTime, step: Int) -> Double? {
        guard interval.isNumeric, interval.value != 0, step > 0 else { return nil }
        return Double(interval.value < 0 ? -step : step)
    }

    /// Keep the display aspect, including portrait video, and bound both axes for CPU rendering.
    public static func frameSize(width: Int, height: Int) -> (width: Int, height: Int)? {
        guard width > 0, height > 0 else { return nil }
        let scale = min(1, 960 / Double(max(width, height)))
        return (max(1, Int((Double(width) * scale).rounded())), max(1, Int((Double(height) * scale).rounded())))
    }

    /// mpv produces the frames. At the film's own speed all of them show; played faster, at most half as many again as the
    /// film has.
    public struct Cadence: Sendable {
        private let period: Double
        private var deadline = -Double.infinity

        public init(sourceFPS: Double?) {
            let fps = sourceFPS.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 60
            period = 1 / min(fps, 60)
        }

        public mutating func accept(at hostTime: Double) -> Bool {
            // Frames come a few milliseconds early or late. Counted from a late one, the next came too soon and was
            // dropped: a 24 fps film showed 16 to 20 a second. So there is a third of a frame's leeway, and only an
            // early frame or a gap moves the beat.
            guard hostTime >= deadline - period / 3 else { return false }
            deadline = (hostTime - deadline > period ? hostTime : min(hostTime, deadline)) + period
            return true
        }
    }
}
