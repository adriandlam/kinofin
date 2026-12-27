import Foundation
import KinofinKit

public enum ScrubRate: Double, Equatable, Sendable {
    case full = 1, half = 0.5, quarter = 0.25

    public init(distanceBelowTrack: Double) {
        self = distanceBelowTrack <= 60 ? .full : distanceBelowTrack <= 140 ? .half : .quarter
    }

    public var announcement: String { label ?? "Full-Speed Scrubbing" }

    public var label: String? {
        switch self {
        case .full: nil
        case .half: "Half-Speed Scrubbing"
        case .quarter: "Quarter-Speed Scrubbing"
        }
    }
}

public struct ScrubDrag: Equatable, Sendable {
    public private(set) var rate: ScrubRate = .full
    public private(set) var position: Int64
    private var precise: Double
    private var travel: Double = 0

    public init(position: Int64) { self.position = position; precise = Double(position) }

    public mutating func move(travel: Double, distanceBelowTrack: Double, width: Double, duration: Int64?) {
        guard let duration, duration > 0, width.isFinite, width > 0, travel.isFinite, distanceBelowTrack.isFinite else { return }
        rate = ScrubRate(distanceBelowTrack: distanceBelowTrack)
        guard travel != self.travel else { position = min(max(position, 0), duration); return }
        precise = min(max(precise + (travel - self.travel) / width * Double(duration) * rate.rawValue, 0), Double(duration))
        self.travel = travel
        position = precise >= Double(duration) ? duration : Int64(precise.rounded(.down))
    }
}

public enum ScrubPreview {
    public enum Picture: Equatable, Sendable { case frame, lastFrame, picture }

    public static func picture(dragging: Bool, frameAvailable: Bool, lastFrameAvailable: Bool) -> Picture {
        guard dragging else { return .picture }
        return frameAvailable ? .frame : lastFrameAvailable ? .lastFrame : .picture
    }

    public static func chapter(at ticks: Int64, in chapters: [Chapter]) -> String? {
        chapters.filter { $0.startPositionTicks <= ticks }.max { $0.startPositionTicks < $1.startPositionTicks }?.name
    }
}
