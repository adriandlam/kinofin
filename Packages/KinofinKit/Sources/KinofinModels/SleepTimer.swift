import Foundation

/// Playback › Sleep Timer: after a while, or where the title ends, the sound fades and playback pauses on the frame.
/// It lasts the player's session: Up Next's next title keeps it, closing the player ends it.
public struct SleepTimer: Equatable, Sendable {
    public enum Choice: Hashable, Sendable {
        case minutes(Int), endOfTitle

        /// The menu's item; End of Episode or End of Movie, named for what is playing.
        public func title(movie: Bool) -> String {
            switch self {
            case .minutes(let count): "\(count) Minutes"
            case .endOfTitle: movie ? "End of Movie" : "End of Episode"
            }
        }
    }

    public static let choices: [Choice] = [15, 30, 45, 60, 90].map(Choice.minutes) + [.endOfTitle]
    /// A TV channel has no end. Nor does its player take over a film's timer that waits for one.
    public static func choices(live: Bool) -> [Choice] { live ? choices.filter { $0 != .endOfTitle } : choices }
    /// The sound fades out over the last seconds, so a sleeper isn't woken by it stopping.
    public static let fade: Double = 10

    public let choice: Choice
    /// When a timer in minutes runs out: the clock's time, so seeking doesn't move it.
    public let until: Date?

    public init(choice: Choice, until: Date?) { self.choice = choice; self.until = until }

    /// Try Again doesn't take along one that ran out while it waited: the title would pause the moment it opens.
    package var ranOut: Bool { until.map { $0 <= .now } ?? false }

    public static func deadline(_ choice: Choice?, now: Date) -> Date? {
        guard case .minutes(let minutes) = choice else { return nil }
        return now + Double(minutes) * 60
    }

    public func remaining(now: Date, time: Double, duration: Double, credits: Double?, sleepsAtEnd: Bool) -> Double? {
        if let until { return until.timeIntervalSince(now) }
        guard duration > 0 else { return nil }
        return (sleepsAtEnd ? duration - 1 : credits ?? duration - 1) - time
    }

    /// The volume's share with `left` seconds to go.
    public static func fade(left: Double) -> Float { Float(min(max(left / fade, 0), 1)) }
}
