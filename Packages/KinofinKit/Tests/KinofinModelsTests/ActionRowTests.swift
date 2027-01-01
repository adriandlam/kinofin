import Testing

@testable import KinofinModels

/// The round buttons beside Play and a request's status, 54 points and a gap of 12 each.
@Suite struct ActionRowTests {
    /// A status with its time (152 points at its smallest) keeps More and the trailer beside it on every iPhone: three
    /// circles' room where there is some, theirs where there isn't. Only much wider words send them to a second row.
    @Test(arguments: [(369.0, 152.0, 198.0), (358, 152, 198), (343, 152, 132), (288, 152, 132), (288, 157, nil)])
    func aStatusKeepsTheOthersBesideIt(row: Double, primary: Double, side: Double?) {
        #expect(ActionRow.side(row: row, primary: primary, circle: 66, count: 2) == side)
    }

    /// The trailer comes after its page, and three on a page are never given less than their own.
    @Test func whatComesLaterMovesNothing() {
        for row in stride(from: 288.0, through: 440, by: 1) {
            let sides = [1, 2, 3].map { ActionRow.side(row: row, primary: 160, circle: 66, count: $0) }
            #expect(sides[0] == sides[1])
            #expect(sides[2] == (row >= 358 ? 198 : nil))
        }
    }
}
