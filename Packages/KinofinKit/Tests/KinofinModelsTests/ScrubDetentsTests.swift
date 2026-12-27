import KinofinModels
import Testing

@Test func aDragSnapsAndTapsOnceAtEachMarkAndEdge() {
    var drag = ScrubDetents()
    func step(_ raw: Double) -> (value: Double, tap: Bool) {
        drag.position(raw, duration: 100, width: 200, chapters: [0, 25, 75, 100])
    }
    #expect(step(23) == (25, true))
    #expect(step(27) == (25, false))
    #expect(step(40) == (40, false))
    #expect(step(25) == (25, false))
    #expect(step(74) == (75, true))
    #expect(step(100) == (100, true))
    #expect(step(100) == (100, false))
    #expect(step(0) == (0, true))
}
