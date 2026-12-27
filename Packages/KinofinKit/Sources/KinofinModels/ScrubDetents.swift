/// The thumb follows the drag, with a small chapter detent and one tap per mark per drag.
public struct ScrubDetents: Sendable {
    private var visited: Set<Double> = []

    public init() {}

    /// A detent at either end, which buzzes rigid where a chapter's is a selection tick.
    public static func isEdge(_ value: Double, duration: Double) -> Bool { value <= 0 || value >= duration }

    public mutating func position(_ raw: Double, duration: Double, width: Double,
        chapters: [Double]) -> (value: Double, tap: Bool) {
        guard width > 0, duration > 0 else { return (raw, false) }
        if raw <= 0 || raw >= duration {
            let edge = raw <= 0 ? 0 : duration
            return (edge, visited.insert(edge).inserted)
        }
        let distance = 5 * duration / width
        guard let chapter = chapters.filter({ $0 > 0 && $0 < duration })
            .min(by: { abs($0 - raw) < abs($1 - raw) }), abs(chapter - raw) <= distance
        else { return (raw, false) }
        return (chapter, visited.insert(chapter).inserted)
    }
}
