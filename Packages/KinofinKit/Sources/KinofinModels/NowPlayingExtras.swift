import KinofinKit

public enum NowPlayingPill: Equatable, Sendable {
    case intro(endTicks: Int64), recap(endTicks: Int64), nextEpisode
    case skipped(kind: MediaSegment.Kind, startTicks: Int64)

    public var title: String {
        switch self {
        case .intro: "Skip Intro"
        case .recap: "Skip Recap"
        case .nextEpisode: "Next Episode"
        case .skipped(let kind, _): SkipLabels.skipped(kind)
        }
    }

    public var watchLabel: String? {
        guard case .skipped(let kind, _) = self else { return nil }
        return kind == .recap ? "Watch Recap" : "Watch Intro"
    }

    public var command: RemoteCommand {
        switch self {
        case .intro(let end), .recap(let end): .seek(ticks: end)
        case .nextEpisode: .nextTrack
        case .skipped(_, let start): .seek(ticks: start)
        }
    }
}

public enum NowPlayingExtras {
    public static func picture(for item: BaseItem?, hideSpoilers: Bool) -> ImageRef? {
        guard let item else { return nil }
        // A channel's logo: it has no backdrop.
        if item.type == .channel { return item.image(.primary, maxWidth: 1280) }
        guard item.type == .episode else { return item.image(.backdrop, maxWidth: 1280) }
        if hideSpoilers {
            guard let show = item.parentBackdropItemID, let tag = item.parentBackdropImageTags?.first else { return nil }
            return ImageRef(serverID: item.serverID, itemID: show, kind: .backdrop, tag: tag, maxWidth: 1280)
        }
        return item.image(.primary, maxWidth: 1280)
    }

    public static func pill(
        item: BaseItem?, position: Int64?, segments: [MediaSegment]?, controls: Set<TargetControl>, isMoving: Bool = false
    ) -> NowPlayingPill? {
        guard !isMoving, let item, let position, position >= 0 else { return nil }
        let seconds = Double(position) / 10_000_000
        let eligible = (segments ?? []).filter {
            guard $0.start.isFinite, $0.end.isFinite, $0.start >= 0, $0.end > $0.start,
                seconds >= $0.start, seconds < $0.end
            else { return false }
            switch $0.kind {
            case .intro, .recap: return controls.contains(.seek)
            case .outro: return item.type == .episode && controls.contains(.nextTrack)
            default: return false
            }
        }
        guard let segment = eligible.min(by: { $0.end < $1.end }) else { return nil }
        let end = segment.end * 10_000_000
        let ticks = end >= Double(Int64.max) ? Int64.max : Int64(end.rounded())
        switch segment.kind {
        case .intro: return .intro(endTicks: ticks)
        case .recap: return .recap(endTicks: ticks)
        case .outro: return .nextEpisode
        default: return nil
        }
    }

    public static func chapterStarts(_ chapters: [Chapter], duration: Int64?) -> [Int64] {
        guard let duration, duration > 0 else { return [] }
        return Set(chapters.map(\.startPositionTicks).filter { $0 > 0 && $0 < duration }).sorted()
    }

    public static func chapterPositions(_ chapters: [Chapter], duration: Int64?, width: Double, thumb: Int64?) -> [Double] {
        guard width.isFinite, width > 0 else { return [] }
        let thumbX = thumb.map { ScrubPosition.x(ticks: $0, duration: duration, width: width) }
        return chapterStarts(chapters, duration: duration).map { ScrubPosition.x(ticks: $0, duration: duration, width: width) }
            // Clear of the 16 pt knob.
            .filter { x in thumbX.map { abs(x - $0) > 8.5 } ?? true }
    }

    /// One feedback per drag update, even when it crosses several starts. At a start the new chapter owns the thumb.
    public static func crossesChapter(from: Int64?, to: Int64?, chapters: [Chapter], duration: Int64?) -> Bool {
        guard let from, let to, from != to else { return false }
        return chapterStarts(chapters, duration: duration).contains { min(from, to) < $0 && $0 <= max(from, to) }
    }
}
