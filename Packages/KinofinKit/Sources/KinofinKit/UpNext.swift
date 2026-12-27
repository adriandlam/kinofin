import Foundation

/// When Up Next starts and what it plays.
public enum UpNext {
    /// The credits' start, or 30 s before the end when the server doesn't know them.
    public static func start(duration: Double, outroStart: Double?) -> Double {
        outroStart ?? max(duration - 30, 0)
    }

    /// When the countdown starts: with the credits, or, not knowing them, so that it ends with the episode (the card
    /// shows first, from `start`).
    public static func countdownStart(duration: Double, outroStart: Double?, countdown: Double) -> Double {
        outroStart ?? max(duration - countdown, 0)
    }

    /// The episode after `current`: by season, then number. Specials (season 0) only lead to the next special.
    /// `directly`, for a list that may have gaps (only what is downloaded): the next number or a season's first, never a
    /// later one.
    public static func next(after current: BaseItem, in episodes: [BaseItem], directly: Bool = false) -> BaseItem? {
        let run = run(of: current, in: episodes)
        guard let at = run.firstIndex(where: { $0.id == current.id }), at + 1 < run.count else { return nil }
        let next = run[at + 1]
        guard directly else { return next }
        let (season, last) = (current.parentIndexNumber ?? 0, current.indexNumberEnd ?? current.indexNumber ?? 0)
        let place = (next.parentIndexNumber ?? 0, next.indexNumber ?? 0)
        return place == (season, last + 1) || place == (season + 1, 1) ? next : nil
    }

    /// The episode before `current`, the same way.
    public static func previous(before current: BaseItem, in episodes: [BaseItem]) -> BaseItem? {
        let run = run(of: current, in: episodes)
        guard let at = run.firstIndex(where: { $0.id == current.id }), at > 0 else { return nil }
        return run[at - 1]
    }

    private static func run(of current: BaseItem, in episodes: [BaseItem]) -> [BaseItem] {
        let special = (current.parentIndexNumber ?? 0) == 0
        return episodes
            .filter { (($0.parentIndexNumber ?? 0) == 0) == special }
            .sorted { ($0.parentIndexNumber ?? 0, $0.indexNumber ?? 0) < ($1.parentIndexNumber ?? 0, $1.indexNumber ?? 0) }
    }
}
