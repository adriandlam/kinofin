import KinofinKit

/// When a sideways row goes back to its start, where a new first title stands: not from under somebody who is looking
/// through it. Home asks again whenever a title is added, every few minutes while several download.
@MainActor public final class RowReturn {
    /// Long enough to read what shows, or to look at one of its titles and come back.
    static let quiet = Duration.seconds(120)
    /// Off its start. A row that stands there has its new first title in sight, and nothing to wait for.
    public var isAway = false
    private var first: String?
    private var used: ContinuousClock.Instant?

    public init() {}

    /// A finger, a trackpad or an arrow moved the row.
    public func use() { used = .now }

    /// True once the row may go back for `new`. False for the first title it ever has, and when its view has gone
    /// meanwhile: it asks again as it is back. `held`: for whoever hears the screen or steps through it, which may have
    /// begun during the wait, a row never moves by itself.
    public func isDue(for new: String?, unless held: @MainActor () -> Bool = { false }) async -> Bool {
        guard let new, new != first else { return false }
        guard first != nil else {
            first = new
            return false
        }
        while isAway, let used, case let rest = used + Self.quiet * Waits.pace - .now, rest > .zero {
            do { try await Task.sleep(for: rest) } catch { return false }
        }
        first = new
        return !held()
    }
}
