import Foundation
import KinofinKit

public struct RemoteSkipState: Equatable, Sendable {
    public struct Notice: Equatable, Sendable {
        public let segment: MediaSegment
        public let expiresAt: Date
        public var pill: NowPlayingPill {
            .skipped(kind: segment.kind, startTicks: Int64((segment.start * 10_000_000).rounded()))
        }
    }

    private struct Sample: Equatable {
        let ticks: Int64
        let at: Date
    }
    private var previous: Sample?
    private var lastSeek: Date?
    private var suppressed: MediaSegment?
    private var enteredSuppressed = false
    public private(set) var notice: Notice?

    public init() {}

    public mutating func sentSeek(now: Date) { lastSeek = now; notice = nil }

    public mutating func receive(position: Int64, segments: [MediaSegment], now: Date, reportedAt: Date? = nil) {
        let sampleAt = reportedAt ?? now
        if let previous, sampleAt < previous.at { return }
        defer { previous = Sample(ticks: position, at: sampleAt) }
        let seconds = Double(position) / 10_000_000
        if let notice, now >= notice.expiresAt || seconds < notice.segment.end - 2 || seconds >= notice.segment.end + 30 {
            self.notice = nil
        }
        if let suppressed {
            if seconds >= suppressed.start && seconds < suppressed.end { enteredSuppressed = true }
            else if enteredSuppressed { self.suppressed = nil; enteredSuppressed = false }
        }
        guard let previous, lastSeek.map({ now.timeIntervalSince($0) > 3 }) ?? true else { return }
        // Where it would be had it only played on: players report every ten seconds, and a skip begins between two.
        let before = Double(previous.ticks) / 10_000_000 + sampleAt.timeIntervalSince(previous.at)
        // Ordinary progress across the end isn't a skip; allow two seconds of reporting jitter. And the time since once
        // more: a player at twice the speed gains as much, and the server adds some to the first list after a return.
        guard seconds - before > max(0, sampleAt.timeIntervalSince(previous.at)) + 2 else { return }
        let segment = segments.filter {
            ($0.kind == .intro || $0.kind == .recap) && $0.start.isFinite && $0.end.isFinite
                && $0.start >= 0 && $0.end > $0.start && $0.end < Double(Int64.max) / 10_000_000
                && before >= $0.start && before < $0.end && abs(seconds - $0.end) <= 2 && $0 != suppressed
        }.min { $0.end < $1.end }
        if let segment { notice = Notice(segment: segment, expiresAt: now.addingTimeInterval(8)) }
    }

    public func pill(position: Int64?, now: Date) -> NowPlayingPill? {
        guard let notice, now < notice.expiresAt, let position else { return nil }
        let seconds = Double(position) / 10_000_000
        guard seconds >= notice.segment.end - 2, seconds < notice.segment.end + 30 else { return nil }
        return notice.pill
    }

    public func suppresses(_ pill: NowPlayingPill?) -> Bool {
        guard let suppressed, let pill else { return false }
        switch pill {
        case .intro(let end), .recap(let end): return end == Int64((suppressed.end * 10_000_000).rounded())
        default: return false
        }
    }

    public mutating func watch(position: Int64?, now: Date) -> RemoteCommand? {
        guard pill(position: position, now: now) != nil, let notice else { return nil }
        suppressed = notice.segment
        self.notice = nil
        lastSeek = now
        return .seek(ticks: Int64((notice.segment.start * 10_000_000).rounded()))
    }
}
