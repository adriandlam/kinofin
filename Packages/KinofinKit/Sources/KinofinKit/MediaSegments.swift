import Foundation

/// A stretch of an episode the server knows: intro, credits, recap, preview, ads. Times in seconds.
public struct MediaSegment: Decodable, Equatable, Sendable {
    public enum Kind: String, Decodable, Sendable {
        case intro = "Intro", outro = "Outro", recap = "Recap", preview = "Preview", commercial = "Commercial"
        case unknown = "Unknown"

        public init(from decoder: any Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }

    public let kind: Kind
    public let start: Double
    public let end: Double

    public init(kind: Kind, start: Double, end: Double) {
        self.kind = kind
        self.start = start
        self.end = end
    }

    enum CodingKeys: String, CodingKey { case kind = "Type", start = "StartTicks", end = "EndTicks" }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(Kind.self, forKey: .kind)
        start = Double(try c.decode(Int64.self, forKey: .start)) / 10_000_000
        end = Double(try c.decode(Int64.self, forKey: .end)) / 10_000_000
    }
}

extension MediaSegment {
    /// Intros and credits read from an episode's chapter names, for a server that has found none itself. Only a name
    /// that says it outright, and only at a length such a thing has: a first chapter called "Opening" is often the
    /// first scene. A chapter runs until the next begins, the last to the end.
    public static func named(_ chapters: [Chapter], duration: Double) -> [MediaSegment] {
        let starts = chapters.map { Double($0.startPositionTicks) / 10_000_000 }
        return chapters.enumerated().compactMap { index, chapter in
            guard let kind = kind(named: chapter.name ?? "") else { return nil }
            let end = index + 1 < starts.count ? starts[index + 1] : duration
            let length = end - starts[index]
            guard length >= 10, length <= (kind == .outro ? 600 : 200) else { return nil }
            return MediaSegment(kind: kind, start: starts[index], end: end)
        }
    }

    static func kind(named name: String) -> Kind? {
        let name = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let names: [(Kind, Set<String>)] = [
            (.intro, ["intro", "opening", "op", "opening credits", "opening theme", "theme song", "title sequence"]),
            (.outro, ["credits", "end credits", "closing credits", "ending", "ed", "ending theme", "outro"]),
            (.recap, ["recap", "previously", "previously on"]),
            (.preview, ["preview", "next episode", "next time"]),
        ]
        return names.first { $0.1.contains(name) }?.0
    }
}

public enum SegmentAction: Equatable, Sendable {
    /// Skipped without asking; the player says so and offers to go back.
    case skip(to: Double, kind: MediaSegment.Kind)
    /// A Skip button while the segment lasts.
    case offer(to: Double, kind: MediaSegment.Kind)
}

/// What to do at each moment of an episode: intros and credits skip by themselves when their setting is
/// on, once each; recaps, previews and ads are only offered. Never seeks into the last second, where the end would
/// fire.
public struct SegmentPlan: Sendable {
    private let segments: [MediaSegment]
    private let duration: Double
    private let skipIntros: Bool
    private let skipCredits: Bool
    private var skipped: Set<Int> = []

    public init(_ segments: [MediaSegment], duration: Double, skipIntros: Bool, skipCredits: Bool) {
        self.duration = duration
        let limit = duration > 1 ? duration - 1 : .infinity
        self.segments = segments
            .map { MediaSegment(kind: $0.kind, start: $0.start, end: min($0.end, limit)) }
            .filter { $0.end > $0.start && $0.kind != .unknown }
            .sorted { $0.start < $1.start }
        self.skipIntros = skipIntros
        self.skipCredits = skipCredits
    }

    /// `followed`: an episode with another after it. After the credits of a film or a show's last episode there is
    /// often one more scene, so theirs wait to be asked.
    public mutating func action(at time: Double, followed: @autoclosure () -> Bool = true) -> SegmentAction? {
        for (i, segment) in segments.enumerated() where segment.start <= time && time < segment.end {
            let automatic = segment.kind == .intro ? skipIntros : segment.kind == .outro ? skipCredits && followed() : false
            guard automatic else { return .offer(to: segment.end, kind: segment.kind) }
            if skipped.insert(i).inserted { return .skip(to: segment.end, kind: segment.kind) }
        }
        return nil
    }

    /// Where the closing credits begin, for Up Next. Credits that end well before the episode does (a false
    /// detection, or a scene after them) aren't the end of it.
    public var outroStart: Double? { segments.first { $0.kind == .outro && Self.closes(end: $0.end, duration: duration) }?.start }

    /// A segment ending this close to the end closes the episode.
    public static func closes(end: Double, duration: Double) -> Bool { end >= duration - 30 }
}
