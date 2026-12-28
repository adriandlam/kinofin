import Foundation

/// Home's spotlight: each title stays a while, then the next comes on its own, round to the first after the last.
/// The clock stops while anything holds it (a finger, another tab, scrolled away, a film over it, the background, VoiceOver,
/// Reduce Motion) and goes on once nothing does. A finger let go, or a swipe to another title, starts that title's time over.
public struct SpotlightTimer: Equatable, Sendable {
    public typealias Instant = ContinuousClock.Instant

    public enum Hold: Hashable, Sendable {
        case touch, press, hidden, offscreen, player, background, voiceOver, reduceMotion
    }

    /// How long a title stays before the next.
    public static let dwell: Duration = .seconds(8)

    public private(set) var index: Int
    public private(set) var count: Int
    public private(set) var holds: Set<Hold> = []
    /// Time the title was shown before the clock last stopped.
    private var shown: Duration = .zero
    /// When the clock last started; nil while something holds it.
    private var since: Instant?

    public init(count: Int, index: Int = 0, at now: Instant) {
        self.count = count
        self.index = min(max(index, 0), max(count - 1, 0))
        since = now
    }

    public static func index(at offset: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let remainder = offset % count
        return remainder < 0 ? remainder + count : remainder
    }

    /// One title, or none, never moves.
    public var isRunning: Bool { since != nil && count > 1 }

    public func elapsed(at now: Instant) -> Duration { shown + (since.map { now - $0 } ?? .zero) }

    /// How full the current title's capsule is, 0 to 1.
    public func progress(at now: Instant) -> Double { min(max(elapsed(at: now) / Self.dwell, 0), 1) }

    /// When the next title comes; nil while held.
    public var deadline: Instant? {
        guard let since, count > 1 else { return nil }
        return since + (Self.dwell - shown)
    }

    public mutating func hold(_ hold: Hold, _ on: Bool, at now: Instant) {
        if on {
            guard holds.insert(hold).inserted else { return }
            if let since { shown += now - since; self.since = nil }
        } else {
            guard holds.remove(hold) != nil else { return }
            if hold == .touch || hold == .press { shown = .zero }
            if holds.isEmpty { since = now }
        }
    }

    /// A swipe landed on `index`: its time starts over, once nothing holds the clock.
    public mutating func show(_ index: Int, at now: Instant) {
        guard index != self.index, (0..<count).contains(index) else { return }
        self.index = index
        shown = .zero
        since = holds.isEmpty ? now : nil
    }

    /// The clock's turn: past the dwell, the next title, the first after the last. True when it moved.
    @discardableResult public mutating func tick(at now: Instant) -> Bool {
        guard let deadline, now >= deadline else { return false }
        index = Self.index(at: index + 1, count: count)
        shown = .zero
        since = now
        return true
    }

    /// Waits for each deadline, then calls `turn`. For a `.task(id:)` on the deadline, but it looks at the clock again
    /// itself: SwiftUI passes on two changes of an id in one frame and drops the rest. At a launch (the titles come, the
    /// app is in front, the spotlight is on screen) that could be the clock's last start: its bar filled, and the first
    /// title stood there for good (2026-12-24).
    @MainActor public static func wait(for deadline: () -> Instant?, turn: () -> Void) async {
        while !Task.isCancelled {
            // Held, or started again since without a word: known once the frame is out.
            if deadline() == nil { try? await Task.sleep(for: .seconds(1)) }
            guard let next = deadline() else { return }
            try? await Task.sleep(until: next, clock: .continuous)
            if !Task.isCancelled { turn() }
        }
    }

    /// Home refreshed with a different number of titles: the current one stays if it still exists.
    public mutating func update(count: Int, at now: Instant) {
        guard count != self.count else { return }
        self.count = count
        guard index >= count else { return }
        index = max(count - 1, 0)
        shown = .zero
        since = holds.isEmpty ? now : nil
    }
}
