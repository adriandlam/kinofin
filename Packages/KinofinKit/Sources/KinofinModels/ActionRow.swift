/// A title page's round buttons beside Play or a request's status.
public enum ActionRow {
    /// The room for `count` of them, each `circle` wide with its gap: three's on every page, so Play is as wide on
    /// each, and just their own before they go to a second row (owner, 2026-12-31). Nil: they go there. Never less than
    /// two's, as a request's trailer comes after its page: More would move from under the finger, and the trailer to
    /// there.
    public static func side(row: Double, primary: Double, circle: Double, count: Int) -> Double? {
        [max(count, 3), max(count, 2)].lazy.map { Double($0) * circle }.first { primary + $0 <= row }
    }
}
